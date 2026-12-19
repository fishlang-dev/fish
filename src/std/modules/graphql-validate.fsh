// A document checked against the schema's types by the spec's validation rules, and input values,
// written or given as variables, coerced to the types they are given for.

// A type as GraphQL writes it, as "[Int!]!", taken apart.
function gqlNonNull(t: string): boolean {
  return t.endsWith("!");
}

function gqlNullable(t: string): string {
  return t.endsWith("!") ? t.slice(0, (t.length as i64) - 1) : t.clone();
}

function gqlIsList(t: string): boolean {
  return t.startsWith("[");
}

// A list type's item type.
function gqlItem(t: string): string {
  const n = gqlNullable(t);
  return n.slice(1, (n.length as i64) - 1);
}

function gqlNamed(t: string): string {
  return t.replaceAll("[", "").replaceAll("]", "").replaceAll("!", "");
}

// A value coerced for an input, or why it can't be.
class GqlCoerced {
  ok: boolean = true;
  value: Json = null;
  message: string = "";
}

function gqlBad(message: string): GqlCoerced {
  let c = new GqlCoerced();
  c.ok = false;
  c.message = message;
  return c;
}

function gqlGood(value: Json): GqlCoerced {
  let c = new GqlCoerced();
  c.value = value;
  return c;
}

function gqlPrintLiteral(v: Ref<GqlValue>): string {
  if (v.kind === "variable") return "$" + v.text;
  if (v.kind === "string") return JSON.stringify(v.text);
  if (v.kind === "list") {
    let parts: string[] = [];
    for (const x of v.items) parts.push(gqlPrintLiteral(x));
    return "[" + parts.join(", ") + "]";
  }
  if (v.kind === "object") {
    let parts: string[] = [];
    for (let i: usize = 0; i < v.keys.length; i++)
      parts.push(v.keys[i] + ": " + gqlPrintLiteral(v.items[i]));
    return "{ " + parts.join(", ") + " }";
  }
  return v.text.clone();
}

const GQL_INT_MAX: f64 = 2147483647;
const GQL_INT_MIN: f64 = -2147483648;

// A written value as an input of type t takes it. With known false, as validation runs before
// variables are given, a variable stands for any value; otherwise vars holds the coerced ones and
// a variable not given is null.
function gqlLiteral(
  v: Ref<GqlValue>,
  t: string,
  vars: Ref<Map<string, Json>>,
  known: boolean,
  types: Ref<GqlTypes>,
): GqlCoerced {
  if (v.kind === "variable") {
    if (!known) return gqlGood(null);
    const got = vars.get(v.text);
    if (got === undefined) return gqlGood(null);
    return gqlGood(got.clone());
  }
  const shown = gqlPrintLiteral(v);
  if (v.kind === "null")
    return gqlNonNull(t)
      ? gqlBad('Expected value of type "' + t + '", found null.')
      : gqlGood(null);
  if (gqlIsList(t)) {
    const item = gqlItem(t);
    let out: Json[] = [];
    if (v.kind === "list") {
      for (const x of v.items) {
        const c = gqlLiteral(x, item, vars, known, types);
        if (!c.ok) return c;
        out.push(c.value);
      }
    } else {
      const c = gqlLiteral(v, item, vars, known, types);
      if (!c.ok) return c;
      out.push(c.value);
    }
    return gqlGood(out);
  }
  const named = gqlNamed(t);
  if (named === "Int") {
    if (v.kind !== "int")
      return gqlBad("Int cannot represent non-integer value: " + shown);
    const n = parseFloat(v.text) ?? 0;
    if (n > GQL_INT_MAX || n < GQL_INT_MIN)
      return gqlBad(
        "Int cannot represent non 32-bit signed integer value: " + shown,
      );
    return gqlGood(n);
  }
  if (named === "Float") {
    if (v.kind !== "int" && v.kind !== "float")
      return gqlBad("Float cannot represent non numeric value: " + shown);
    return gqlGood(parseFloat(v.text) ?? 0);
  }
  if (named === "String") {
    if (v.kind !== "string")
      return gqlBad("String cannot represent a non string value: " + shown);
    return gqlGood(v.text.clone());
  }
  if (named === "Boolean") {
    if (v.kind !== "boolean")
      return gqlBad("Boolean cannot represent a non boolean value: " + shown);
    return gqlGood(v.text === "true");
  }
  if (named === "ID") {
    if (v.kind !== "string" && v.kind !== "int")
      return gqlBad(
        "ID cannot represent a non-string and non-integer value: " + shown,
      );
    return gqlGood(v.text.clone());
  }
  const at = types.at(named);
  if (at >= 0) {
    const def: Ref<GqlTypeDef> = types.types[at as usize];
    if (def.kind === "ENUM") {
      if (v.kind !== "enum")
        return gqlBad(
          'Enum "' +
            named +
            '" cannot represent non-enum value: ' +
            shown +
            ".",
        );
      if (!def.values.includes(v.text))
        return gqlBad(
          'Value "' + v.text + '" does not exist in "' + named + '" enum.',
        );
      return gqlGood(v.text.clone());
    }
    if (def.kind === "INPUT_OBJECT" && v.kind === "object")
      return gqlObjectLiteral(v, def, vars, known, types);
  }
  return gqlBad('Expected value of type "' + t + '", found ' + shown + ".");
}

// An input object written in a document, its fields coerced and its defaults filled in. A field
// given by a variable that wasn't given is left out, as the spec has it.
function gqlObjectLiteral(
  v: Ref<GqlValue>,
  def: Ref<GqlTypeDef>,
  vars: Ref<Map<string, Json>>,
  known: boolean,
  types: Ref<GqlTypes>,
): GqlCoerced {
  for (const k of v.keys) {
    let found = false;
    for (const d of def.inputs) if (d.name === k) found = true;
    if (!found)
      return gqlBad(
        'Field "' + k + '" is not defined by type "' + def.name + '".',
      );
  }
  let out = new Map<string, Json>();
  for (const d of def.inputs) {
    const i = v.keys.indexOf(d.name);
    let present = false;
    let value: Json = null;
    if (i >= 0) {
      const x: Ref<GqlValue> = v.items[i as usize];
      if (x.kind === "variable" && !known) continue;
      const c = gqlLiteral(x, d.type, vars, known, types);
      if (!c.ok) return c;
      present = x.kind !== "variable" || vars.has(x.text);
      value = c.value;
    }
    const field = gqlField(out, d, present, value, def.name);
    if (!field.ok) return field;
  }
  return gqlGood(out);
}

// An input field put in its object: given, its default, null, or left out, or why it can't be.
function gqlField(
  out: Mut<Map<string, Json>>,
  d: Ref<GqlArgDef>,
  present: boolean,
  value: Json,
  type: string,
): GqlCoerced {
  if (present) {
    if (value === null && gqlNonNull(d.type))
      return gqlBad('Expected value of type "' + d.type + '", found null.');
    out.set(d.name.clone(), value);
    return gqlGood(null);
  }
  if (d.hasDefault) out.set(d.name.clone(), d.value.clone());
  else if (gqlNonNull(d.type))
    return gqlBad(
      'Field "' +
        type +
        "." +
        d.name +
        '" of required type "' +
        d.type +
        '" was not provided.',
    );
  else if (!d.optional) out.set(d.name.clone(), null);
  return gqlGood(null);
}

// A variable's given JSON value as its type takes it.
function gqlInput(v: Ref<Json>, t: string, types: Ref<GqlTypes>): GqlCoerced {
  if (v === null)
    return gqlNonNull(t)
      ? gqlBad('Expected non-nullable type "' + t + '" not to be null.')
      : gqlGood(null);
  if (gqlIsList(t)) {
    const item = gqlItem(t);
    let out: Json[] = [];
    if (Array.isArray(v)) {
      for (const x of v) {
        const c = gqlInput(x, item, types);
        if (!c.ok) return c;
        out.push(c.value);
      }
    } else {
      const c = gqlInput(v, item, types);
      if (!c.ok) return c;
      out.push(c.value);
    }
    return gqlGood(out);
  }
  const named = gqlNamed(t);
  const shown = JSON.stringify(v);
  if (named === "Int") {
    if (typeof v === "number" && Number.isInteger(v)) {
      if (v > GQL_INT_MAX || v < GQL_INT_MIN)
        return gqlBad(
          "Int cannot represent non 32-bit signed integer value: " + shown,
        );
      return gqlGood(v);
    }
    return gqlBad("Int cannot represent non-integer value: " + shown);
  }
  if (named === "Float") {
    if (typeof v === "number") return gqlGood(v);
    return gqlBad("Float cannot represent non numeric value: " + shown);
  }
  if (named === "String") {
    if (typeof v === "string") return gqlGood(v.clone());
    return gqlBad("String cannot represent a non string value: " + shown);
  }
  if (named === "Boolean") {
    if (typeof v === "boolean") return gqlGood(v);
    return gqlBad("Boolean cannot represent a non boolean value: " + shown);
  }
  if (named === "ID") {
    if (typeof v === "string") return gqlGood(v.clone());
    if (typeof v === "number" && Number.isInteger(v)) return gqlGood(shown);
    return gqlBad("ID cannot represent value: " + shown);
  }
  const at = types.at(named);
  if (at >= 0) {
    const def: Ref<GqlTypeDef> = types.types[at as usize];
    if (def.kind === "ENUM") {
      if (typeof v !== "string")
        return gqlBad(
          'Enum "' +
            named +
            '" cannot represent non-string value: ' +
            shown +
            ".",
        );
      if (!def.values.includes(v.clone()))
        return gqlBad(
          'Value "' + v + '" does not exist in "' + named + '" enum.',
        );
      return gqlGood(v.clone());
    }
    if (def.kind === "INPUT_OBJECT") {
      if (!(v instanceof Map))
        return gqlBad('Expected type "' + named + '" to be an object.');
      for (const [k, _x] of v) {
        let found = false;
        for (const d of def.inputs) if (d.name === k) found = true;
        if (!found)
          return gqlBad(
            'Field "' + k + '" is not defined by type "' + named + '".',
          );
      }
      let out = new Map<string, Json>();
      for (const d of def.inputs) {
        const x = v.get(d.name);
        let value: Json = null;
        if (x !== undefined && x !== null) {
          const c = gqlInput(x, d.type, types);
          if (!c.ok) return c;
          value = c.value;
        }
        const field = gqlField(out, d, x !== undefined, value, named);
        if (!field.ok) return field;
      }
      return gqlGood(out);
    }
  }
  return gqlBad('Expected type "' + named + '".');
}

// Whether a variable of type given may be used where type wanted is, a default at either end
// letting a nullable variable stand for a non-null place.
function gqlUsable(given: string, wanted: string, defaulted: boolean): boolean {
  if (gqlNonNull(wanted) && !gqlNonNull(given)) {
    if (!defaulted) return false;
    return gqlCompatible(given, gqlNullable(wanted));
  }
  return gqlCompatible(given, wanted);
}

function gqlCompatible(given: string, wanted: string): boolean {
  if (gqlNonNull(wanted)) {
    if (!gqlNonNull(given)) return false;
    return gqlCompatible(gqlNullable(given), gqlNullable(wanted));
  }
  if (gqlNonNull(given)) return gqlCompatible(gqlNullable(given), wanted);
  if (gqlIsList(wanted)) {
    if (!gqlIsList(given)) return false;
    return gqlCompatible(gqlItem(given), gqlItem(wanted));
  }
  if (gqlIsList(given)) return false;
  return given === wanted;
}

// A variable used in a definition: where, the type its place wants, and whether the place has a
// default of its own.
class GqlUsage {
  name: string = "";
  type: string = "";
  defaulted: boolean = false;
  start: i64 = 0;
}

// A ...Fragment spread in a definition, and the type it was spread into.
class GqlSpread {
  name: string = "";
  parent: string = "";
  start: i64 = 0;
}

class GqlValidator {
  errors: GqlError[] = [];
  usages: GqlUsage[] = [];
  spreads: GqlSpread[] = [];

  fail(this: Mut<this>, message: string, start: i64) {
    this.errors.push(new GqlError(message, start));
  }

  // Checks a definition's selection set of type `type` and every set inside it, but not the
  // fragments it spreads, which are checked once on their own.
  set(
    this: Mut<this>,
    doc: Ref<GqlDocument>,
    types: Ref<GqlTypes>,
    index: i64,
    type: string,
  ): void {
    let keys: string[] = [];
    let signatures: string[] = [];
    this.setInto(doc, types, index, type, keys, signatures);
  }

  setInto(
    this: Mut<this>,
    doc: Ref<GqlDocument>,
    types: Ref<GqlTypes>,
    index: i64,
    type: string,
    keys: Mut<string[]>,
    signatures: Mut<string[]>,
  ): void {
    for (const s of doc.sets[index as usize]) {
      this.directives(
        s.directives,
        s.kind === "field"
          ? "FIELD"
          : s.kind === "spread"
            ? "FRAGMENT_SPREAD"
            : "INLINE_FRAGMENT",
        types,
      );
      if (s.kind === "spread") {
        let sp = new GqlSpread();
        sp.name = s.name.clone();
        sp.parent = type.clone();
        sp.start = s.start;
        this.spreads.push(sp);
        continue;
      }
      if (s.kind === "inline") {
        const on = s.on.length > 0 ? s.on.clone() : type.clone();
        if (this.composite(types, on, s.start, "")) {
          if (!types.overlap(on, type))
            this.fail(
              'Fragment cannot be spread here as objects of type "' +
                type +
                '" can never be of type "' +
                on +
                '".',
              s.start,
            );
          else if (on === type)
            this.setInto(doc, types, s.set, on, keys, signatures);
          // ponytail: a fragment on another type keeps its own response keys, so fields merged
          // across types aren't checked against each other; the spec's full overlap rule if
          // conflicting abstract selections show up.
          else this.set(doc, types, s.set, on);
        }
        continue;
      }
      this.field(doc, types, s, type, keys, signatures);
    }
  }

  field(
    this: Mut<this>,
    doc: Ref<GqlDocument>,
    types: Ref<GqlTypes>,
    s: Ref<GqlSelection>,
    type: string,
    keys: Mut<string[]>,
    signatures: Mut<string[]>,
  ): void {
    let signature = s.name.clone();
    for (const a of s.args)
      signature += " " + a.name + ":" + gqlPrintLiteral(a.value);
    const seen = keys.indexOf(s.key);
    if (seen >= 0) {
      const other = signatures[seen as usize].clone();
      const name = other.split(" ")[0];
      if (name !== s.name)
        this.fail(
          'Fields "' +
            s.key +
            '" conflict because "' +
            name +
            '" and "' +
            s.name +
            '" are different fields. Use different aliases on the fields to fetch both if this was intentional.',
          s.start,
        );
      else if (other !== signature)
        this.fail(
          'Fields "' +
            s.key +
            '" conflict because they have differing arguments. Use different aliases on the fields to fetch both if this was intentional.',
          s.start,
        );
    } else {
      keys.push(s.key.clone());
      signatures.push(signature);
    }
    if (s.name === "__typename") {
      if (s.args.length > 0)
        this.fail(
          'Unknown argument "' +
            s.args[0].name +
            '" on field "' +
            type +
            '.__typename".',
          s.args[0].start,
        );
      if (s.set >= 0)
        this.fail(
          'Field "__typename" must not have a selection since type "String!" has no subfields.',
          s.start,
        );
      return;
    }
    const def = types.field(type, s.name);
    if (def === null) {
      this.fail(
        'Cannot query field "' + s.name + '" on type "' + type + '".',
        s.start,
      );
      return;
    }
    this.args(s, def, type, types);
    const named = gqlNamed(def.type);
    const kind = types.kindOf(named);
    const leaf = kind === "SCALAR" || kind === "ENUM";
    if (leaf && s.set >= 0)
      this.fail(
        'Field "' +
          s.name +
          '" must not have a selection since type "' +
          def.type +
          '" has no subfields.',
        s.start,
      );
    if (!leaf && s.set < 0)
      this.fail(
        'Field "' +
          s.name +
          '" of type "' +
          def.type +
          '" must have a selection of subfields. Did you mean "' +
          s.name +
          ' { ... }"?',
        s.start,
      );
    if (!leaf && s.set >= 0) this.set(doc, types, s.set, named);
  }

  args(
    this: Mut<this>,
    s: Ref<GqlSelection>,
    def: Ref<GqlFieldDef>,
    type: string,
    types: Ref<GqlTypes>,
  ) {
    let names: string[] = [];
    for (const a of s.args) {
      if (names.includes(a.name))
        this.fail(
          'There can be only one argument named "' + a.name + '".',
          a.start,
        );
      names.push(a.name.clone());
      let found = false;
      for (const d of def.args) {
        if (d.name !== a.name) continue;
        found = true;
        this.value(a.value, d.type, d.hasDefault, types);
      }
      if (!found)
        this.fail(
          'Unknown argument "' +
            a.name +
            '" on field "' +
            type +
            "." +
            s.name +
            '".',
          a.start,
        );
    }
    for (const d of def.args) {
      if (gqlNonNull(d.type) && !d.hasDefault && !names.includes(d.name))
        this.fail(
          'Field "' +
            s.name +
            '" argument "' +
            d.name +
            '" of type "' +
            d.type +
            '" is required, but it was not provided.',
          s.start,
        );
    }
  }

  // Checks a written value against its type, recording the variables it uses.
  value(
    this: Mut<this>,
    v: Ref<GqlValue>,
    type: string,
    defaulted: boolean,
    types: Ref<GqlTypes>,
  ): void {
    if (v.kind === "variable") {
      let u = new GqlUsage();
      u.name = v.text.clone();
      u.type = type.clone();
      u.defaulted = defaulted;
      u.start = v.start;
      this.usages.push(u);
      return;
    }
    if (v.kind === "list" && gqlIsList(type)) {
      for (const x of v.items) this.value(x, gqlItem(type), false, types);
      return;
    }
    const at = gqlIsList(type) ? -1 : types.at(gqlNamed(type));
    if (
      v.kind === "object" &&
      at >= 0 &&
      types.types[at as usize].kind === "INPUT_OBJECT"
    ) {
      const def: Ref<GqlTypeDef> = types.types[at as usize];
      for (let i: usize = 0; i < v.keys.length; i++) {
        let found = false;
        for (const d of def.inputs) {
          if (d.name !== v.keys[i]) continue;
          found = true;
          this.value(v.items[i], d.type, d.hasDefault, types);
        }
        if (!found)
          this.fail(
            'Field "' +
              v.keys[i] +
              '" is not defined by type "' +
              def.name +
              '".',
            v.items[i].start,
          );
      }
      for (const d of def.inputs) {
        if (gqlNonNull(d.type) && !d.hasDefault && !v.keys.includes(d.name))
          this.fail(
            'Field "' +
              def.name +
              "." +
              d.name +
              '" of required type "' +
              d.type +
              '" was not provided.',
            v.start,
          );
      }
      return;
    }
    const none = new Map<string, Json>();
    const c = gqlLiteral(v, type, none, false, types);
    if (!c.ok) this.fail(c.message, v.start);
  }

  directives(
    this: Mut<this>,
    ds: Ref<GqlDirective[]>,
    location: string,
    types: Ref<GqlTypes>,
  ) {
    let seen: string[] = [];
    for (const d of ds) {
      if (d.name !== "skip" && d.name !== "include") {
        this.fail(
          d.name === "deprecated" || d.name === "specifiedBy"
            ? 'Directive "@' + d.name + '" may not be used on ' + location + "."
            : 'Unknown directive "@' + d.name + '".',
          d.start,
        );
        continue;
      }
      if (
        location !== "FIELD" &&
        location !== "FRAGMENT_SPREAD" &&
        location !== "INLINE_FRAGMENT"
      ) {
        this.fail(
          'Directive "@' + d.name + '" may not be used on ' + location + ".",
          d.start,
        );
        continue;
      }
      if (seen.includes(d.name))
        this.fail(
          'The directive "@' +
            d.name +
            '" can only be used once at this location.',
          d.start,
        );
      seen.push(d.name.clone());
      let given = false;
      for (const a of d.args) {
        if (a.name !== "if") {
          this.fail(
            'Unknown argument "' + a.name + '" on directive "@' + d.name + '".',
            a.start,
          );
          continue;
        }
        given = true;
        this.value(a.value, "Boolean!", false, types);
      }
      if (!given)
        this.fail(
          'Directive "@' +
            d.name +
            '" argument "if" of type "Boolean!" is required, but it was not provided.',
          d.start,
        );
    }
  }

  // Whether a fragment's type condition names an object, interface or union type.
  composite(
    this: Mut<this>,
    types: Ref<GqlTypes>,
    on: string,
    start: i64,
    fragment: string,
  ): boolean {
    const kind = types.kindOf(on);
    if (kind === "") {
      this.fail('Unknown type "' + on + '".', start);
      return false;
    }
    if (kind !== "OBJECT" && kind !== "INTERFACE" && kind !== "UNION") {
      this.fail(
        fragment.length > 0
          ? 'Fragment "' +
              fragment +
              '" cannot condition on non composite type "' +
              on +
              '".'
          : 'Fragment cannot condition on non composite type "' + on + '".',
        start,
      );
      return false;
    }
    return true;
  }
}

// A definition's variable usages and spreads, as one walk of its selection set gave them.
class GqlDefinitionUse {
  usages: GqlUsage[] = [];
  spreads: GqlSpread[] = [];
}

// Every problem the spec's validation finds in doc, against types whose operation roots are
// named by query, mutation and subscription ("" when the schema has none).
export function validateGraphql(
  doc: Ref<GqlDocument>,
  types: Ref<GqlTypes>,
  query: string,
  mutation: string,
  subscription: string,
): GqlError[] {
  let v = new GqlValidator();
  let names: string[] = [];
  for (const op of doc.operations) {
    if (op.name.length === 0 && doc.operations.length > 1)
      v.fail(
        "This anonymous operation must be the only defined operation.",
        op.start,
      );
    if (op.name.length > 0 && names.includes(op.name))
      v.fail(
        'There can be only one operation named "' + op.name + '".',
        op.start,
      );
    names.push(op.name.clone());
  }
  let fragmentNames: string[] = [];
  let fragmentUses: GqlDefinitionUse[] = [];
  let allSpreads: GqlSpread[] = [];
  for (const f of doc.fragments) {
    if (fragmentNames.includes(f.name))
      v.fail('There can be only one fragment named "' + f.name + '".', f.start);
    fragmentNames.push(f.name.clone());
    v.directives(f.directives, "FRAGMENT_DEFINITION", types);
    v.usages = [];
    v.spreads = [];
    if (v.composite(types, f.on, f.start, f.name))
      v.set(doc, types, f.set, f.on);
    let use = new GqlDefinitionUse();
    use.usages = v.usages.clone();
    use.spreads = v.spreads.clone();
    for (const sp of v.spreads) allSpreads.push(sp.clone());
    fragmentUses.push(use);
  }
  let used: string[] = [];
  for (const op of doc.operations) {
    const root =
      op.kind === "query"
        ? query.clone()
        : op.kind === "mutation"
          ? mutation.clone()
          : subscription.clone();
    v.directives(op.directives, op.kind.toUpperCase(), types);
    if (root.length === 0) {
      v.fail(
        "Schema is not configured to execute " + op.kind + " operation.",
        op.start,
      );
      continue;
    }
    if (op.kind === "subscription") gqlSingleField(v, doc, types, op, root);
    v.usages = [];
    v.spreads = [];
    v.set(doc, types, op.set, root);
    let usages = v.usages.clone();
    let spreads = v.spreads.clone();
    for (const sp of v.spreads) allSpreads.push(sp.clone());
    // Follows the spreads to every fragment the operation reaches, gathering their variables.
    let reached: string[] = [];
    let i: usize = 0;
    while (i < spreads.length) {
      const sp = spreads[i].clone();
      i++;
      const at = fragmentNames.indexOf(sp.name);
      if (at < 0) continue;
      if (reached.includes(sp.name)) continue;
      reached.push(sp.name.clone());
      if (!used.includes(sp.name)) used.push(sp.name.clone());
      for (const u of fragmentUses[at as usize].usages) usages.push(u.clone());
      for (const s of fragmentUses[at as usize].spreads)
        spreads.push(s.clone());
    }
    gqlVariables(v, op, usages, types);
  }
  // Spreads, in operations and fragments alike: their targets, types and cycles.
  for (const s of allSpreads) {
    const at = fragmentNames.indexOf(s.name);
    if (at < 0) {
      v.fail('Unknown fragment "' + s.name + '".', s.start);
      continue;
    }
    const on = doc.fragments[at as usize].on.clone();
    const kind = types.kindOf(on);
    if (
      (kind === "OBJECT" || kind === "INTERFACE" || kind === "UNION") &&
      !types.overlap(on, s.parent)
    )
      v.fail(
        'Fragment "' +
          s.name +
          '" cannot be spread here as objects of type "' +
          s.parent +
          '" can never be of type "' +
          on +
          '".',
        s.start,
      );
  }
  for (let i: usize = 0; i < doc.fragments.length; i++) {
    const f: Ref<GqlFragment> = doc.fragments[i];
    if (!used.includes(f.name))
      v.fail('Fragment "' + f.name + '" is never used.', f.start);
    if (gqlCycles(f.name, fragmentNames, fragmentUses))
      v.fail('Cannot spread fragment "' + f.name + '" within itself.', f.start);
  }
  return v.errors;
}

// The spec's single root field rule: a subscription selects one root field, and not an
// introspection one, counted as CollectFields counts them with no variables given.
function gqlSingleField(
  v: Mut<GqlValidator>,
  doc: Ref<GqlDocument>,
  types: Ref<GqlTypes>,
  op: Ref<GqlOperation>,
  root: string,
) {
  const none = new Map<string, Json>();
  let keys: string[] = [];
  let names: string[] = [];
  let starts: i64[] = [];
  let visited: string[] = [];
  // Each entry is a set and the next item of it to look at.
  let stack: i64[] = [op.set, 0];
  const which =
    op.name.length > 0
      ? 'Subscription "' + op.name + '"'
      : "Anonymous Subscription";
  while (stack.length > 0) {
    const item = stack.pop()!;
    const set = stack.pop()!;
    const list: Ref<GqlSelection[]> = doc.sets[set as usize];
    if (item >= (list.length as i64)) continue;
    stack.push(set);
    stack.push(item + 1);
    const s: Ref<GqlSelection> = list[item as usize];
    if (!gqlIncluded(s.directives, none, types)) continue;
    if (s.kind === "field") {
      if (keys.includes(s.key)) continue;
      keys.push(s.key.clone());
      names.push(s.name.clone());
      starts.push(s.start);
    } else if (s.kind === "inline") {
      if (s.on.length > 0 && !types.possible(s.on).includes(root)) continue;
      stack.push(s.set);
      stack.push(0);
    } else {
      if (visited.includes(s.name)) continue;
      visited.push(s.name.clone());
      for (const f of doc.fragments) {
        if (f.name !== s.name || !types.possible(f.on).includes(root)) continue;
        stack.push(f.set);
        stack.push(0);
      }
    }
  }
  if (keys.length > 1)
    v.fail(which + " must select only one top level field.", starts[1]);
  for (let i: usize = 0; i < names.length; i++) {
    if (names[i].startsWith("__"))
      v.fail(
        which + " must not select an introspection top level field.",
        starts[i],
      );
  }
}

// Whether fragment name reaches itself through its spreads.
function gqlCycles(
  name: string,
  names: Ref<string[]>,
  uses: Ref<GqlDefinitionUse[]>,
): boolean {
  let stack: string[] = [name.clone()];
  let seen: string[] = [];
  while (stack.length > 0) {
    const n = stack.pop()!;
    const at = names.indexOf(n);
    if (at < 0) continue;
    for (const s of uses[at as usize].spreads) {
      if (s.name === name) return true;
      if (!seen.includes(s.name)) {
        seen.push(s.name.clone());
        stack.push(s.name.clone());
      }
    }
  }
  return false;
}

function gqlVariables(
  v: Mut<GqlValidator>,
  op: Ref<GqlOperation>,
  usages: Ref<GqlUsage[]>,
  types: Ref<GqlTypes>,
) {
  const opName = op.name.length > 0 ? ' by operation "' + op.name + '"' : "";
  let defined: string[] = [];
  for (const d of op.variables) {
    if (defined.includes(d.name))
      v.fail(
        'There can be only one variable named "$' + d.name + '".',
        d.start,
      );
    defined.push(d.name.clone());
    const kind = types.kindOf(gqlNamed(d.type));
    if (kind === "")
      v.fail('Unknown type "' + gqlNamed(d.type) + '".', d.start);
    else if (kind !== "SCALAR" && kind !== "ENUM" && kind !== "INPUT_OBJECT")
      v.fail(
        'Variable "$' + d.name + '" cannot be non-input type "' + d.type + '".',
        d.start,
      );
    else if (d.hasDefault) v.value(d.value, d.type, false, types);
    let usedHere = false;
    for (const u of usages) if (u.name === d.name) usedHere = true;
    if (!usedHere)
      v.fail(
        'Variable "$' +
          d.name +
          '" is never used' +
          (op.name.length > 0 ? ' in operation "' + op.name + '"' : "") +
          ".",
        d.start,
      );
  }
  for (const u of usages) {
    const at = defined.indexOf(u.name);
    if (at < 0) {
      v.fail(
        'Variable "$' + u.name + '" is not defined' + opName + ".",
        u.start,
      );
      continue;
    }
    const d: Ref<GqlVariable> = op.variables[at as usize];
    const defaulted = (d.hasDefault && d.value.kind !== "null") || u.defaulted;
    if (!gqlUsable(d.type, u.type, defaulted))
      v.fail(
        'Variable "$' +
          u.name +
          '" of type "' +
          d.type +
          '" used in position expecting type "' +
          u.type +
          '".',
        u.start,
      );
  }
}

// The operation's variables as the request gives them, defaults filled in, or the errors.
export function gqlCoerceVariables(
  op: Ref<GqlOperation>,
  given: Ref<Json>,
  errors: Mut<GqlError[]>,
  types: Ref<GqlTypes>,
): Map<string, Json> {
  let out = new Map<string, Json>();
  const none = new Map<string, Json>();
  for (const d of op.variables) {
    let present = false;
    let value: Json = null;
    if (given instanceof Map) {
      const g = given.get(d.name);
      if (g !== undefined) {
        present = true;
        value = g.clone();
      }
    }
    if (!present && d.hasDefault) {
      const c = gqlLiteral(d.value, d.type, none, true, types);
      out.set(d.name.clone(), c.value);
      continue;
    }
    if (!present) {
      if (gqlNonNull(d.type))
        errors.push(
          new GqlError(
            'Variable "$' +
              d.name +
              '" of required type "' +
              d.type +
              '" was not provided.',
            d.start,
          ),
        );
      continue;
    }
    if (value === null && gqlNonNull(d.type)) {
      errors.push(
        new GqlError(
          'Variable "$' +
            d.name +
            '" of non-null type "' +
            d.type +
            '" must not be null.',
          d.start,
        ),
      );
      continue;
    }
    const c = gqlInput(value, d.type, types);
    if (!c.ok) {
      errors.push(
        new GqlError(
          'Variable "$' +
            d.name +
            '" got invalid value ' +
            JSON.stringify(value) +
            "; " +
            c.message,
          d.start,
        ),
      );
      continue;
    }
    out.set(d.name.clone(), c.value);
  }
  return out;
}

// A field's arguments as its definition takes them: given, variables', or defaults. Validation
// has checked the written ones, so what can still fail is a variable left out or null.
export function gqlCoerceArgs(
  s: Ref<GqlSelection>,
  def: Ref<GqlFieldDef>,
  vars: Ref<Map<string, Json>>,
  types: Ref<GqlTypes>,
): Map<string, Json> throws GqlError {
  let out = new Map<string, Json>();
  for (const d of def.args) {
    let written: i64 = -1;
    for (let i: usize = 0; i < s.args.length; i++)
      if (s.args[i].name === d.name) written = i as i64;
    let present = false;
    let value: Json = null;
    if (written >= 0) {
      const a: Ref<GqlArg> = s.args[written as usize];
      if (a.value.kind === "variable") {
        const got = vars.get(a.value.text);
        if (got !== undefined) {
          present = true;
          value = got.clone();
        }
      } else {
        present = true;
        const c = gqlLiteral(a.value, d.type, vars, true, types);
        if (!c.ok)
          throw new GqlError(
            'Argument "' + d.name + '" has invalid value: ' + c.message,
            a.start,
          );
        value = c.value;
      }
    }
    if (!present && d.hasDefault) {
      out.set(d.name.clone(), d.value.clone());
      continue;
    }
    if (!present) {
      if (gqlNonNull(d.type))
        throw new GqlError(
          'Argument "' +
            d.name +
            '" of required type "' +
            d.type +
            '" was not provided.',
          s.start,
        );
      continue;
    }
    if (value === null && gqlNonNull(d.type))
      throw new GqlError(
        'Argument "' +
          d.name +
          '" of non-null type "' +
          d.type +
          '" must not be null.',
        s.start,
      );
    out.set(d.name.clone(), value);
  }
  return out;
}

// Whether @skip and @include let a selection in.
export function gqlIncluded(
  ds: Ref<GqlDirective[]>,
  vars: Ref<Map<string, Json>>,
  types: Ref<GqlTypes>,
): boolean {
  for (const d of ds) {
    if (d.args.length === 0) continue;
    const c = gqlLiteral(d.args[0].value, "Boolean!", vars, true, types);
    const on = c.value === true;
    if (d.name === "skip" && on) return false;
    if (d.name === "include" && !on) return false;
  }
  return true;
}
