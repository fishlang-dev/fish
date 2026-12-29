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
  // An input object's errors show the field at fault, and printing each level would print the
  // levels below it again.
  const shown =
    v.kind === "object" && types.kindOf(named) === "INPUT_OBJECT"
      ? ""
      : gqlPrintLiteral(v);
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
  const shown =
    v instanceof Map && types.kindOf(named) === "INPUT_OBJECT"
      ? ""
      : JSON.stringify(v);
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

// The usages of one variable in places alike in type and default, which an operation finds right
// or wrong together: what the operation numbered op found, as GQL_FITS, GQL_UNDEFINED or the
// place of the variable whose type is wrong for them.
class GqlUse {
  name: string = "";
  type: string = "";
  defaulted: boolean = false;
  op: i64 = -1;
  found: i64 = 0;
}

const GQL_FITS: i64 = -1;
const GQL_UNDEFINED: i64 = -2;

// How much text a document's errors may hold. Each operation repeats the errors of the variables
// in the fragments it shares, so they can outgrow the document many times over.
const GQL_MAX_ERROR_TEXT: usize = 1048576;

// A ...Fragment spread in a definition, and the type it was spread into.
class GqlSpread {
  name: string = "";
  parent: string = "";
  start: i64 = 0;
}

// The first field with a response key: its name, and its name and arguments together.
type GqlSeen = { name: string; signature: string };

class GqlValidator {
  errors: GqlError[] = [];
  text: usize = 0;
  usages: GqlUsage[] = [];
  spreads: GqlSpread[] = [];

  fail(this: Mut<this>, message: string, start: i64) {
    if (this.full()) return;
    this.text += message.length;
    this.errors.push(new GqlError(message, start));
  }

  full(this: Ref<this>): boolean {
    return this.text > GQL_MAX_ERROR_TEXT;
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
    let seen = new Map<string, GqlSeen>();
    this.setInto(doc, types, index, type, seen);
  }

  setInto(
    this: Mut<this>,
    doc: Ref<GqlDocument>,
    types: Ref<GqlTypes>,
    index: i64,
    type: string,
    seen: Mut<Map<string, GqlSeen>>,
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
          else if (on === type) this.setInto(doc, types, s.set, on, seen);
          // ponytail: a fragment on another type keeps its own response keys, so fields merged
          // across types aren't checked against each other; the spec's full overlap rule if
          // conflicting abstract selections show up.
          else this.set(doc, types, s.set, on);
        }
        continue;
      }
      this.field(doc, types, s, type, seen);
    }
  }

  field(
    this: Mut<this>,
    doc: Ref<GqlDocument>,
    types: Ref<GqlTypes>,
    s: Ref<GqlSelection>,
    type: string,
    seen: Mut<Map<string, GqlSeen>>,
  ): void {
    let signature = s.name.clone();
    for (const a of s.args)
      signature += " " + a.name + ":" + gqlPrintLiteral(a.value);
    const other = seen.get(s.key);
    if (other !== undefined) {
      if (other.name !== s.name)
        this.fail(
          'Fields "' +
            s.key +
            '" conflict because "' +
            other.name +
            '" and "' +
            s.name +
            '" are different fields. Use different aliases on the fields to fetch both if this was intentional.',
          s.start,
        );
      else if (other.signature !== signature)
        this.fail(
          'Fields "' +
            s.key +
            '" conflict because they have differing arguments. Use different aliases on the fields to fetch both if this was intentional.',
          s.start,
        );
    } else {
      seen.set(s.key.clone(), { name: s.name.clone(), signature });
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
    let names = new Set<string>();
    for (const a of s.args) {
      if (names.has(a.name))
        this.fail(
          'There can be only one argument named "' + a.name + '".',
          a.start,
        );
      names.add(a.name.clone());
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
      if (gqlNonNull(d.type) && !d.hasDefault && !names.has(d.name))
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
    let seen = new Set<string>();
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
      if (seen.has(d.name))
        this.fail(
          'The directive "@' +
            d.name +
            '" can only be used once at this location.',
          d.start,
        );
      seen.add(d.name.clone());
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

// What one walk of a definition's selection set gave: its variable usages with the place in the
// document's uses of each, those places once each, and the places of the fragments it spreads.
class GqlDefinitionUse {
  usages: GqlUsage[] = [];
  use: usize[] = [];
  uses: usize[] = [];
  spreads: usize[] = [];
}

// What the walk just made found, its spreads added to every definition's.
function gqlDefinitionUse(
  v: Mut<GqlValidator>,
  doc: Ref<GqlDocument>,
  uses: Mut<GqlUse[]>,
  places: Mut<Map<string, usize>>,
  allSpreads: Mut<GqlSpread[]>,
): GqlDefinitionUse {
  let out = new GqlDefinitionUse();
  let seen = new Set<usize>();
  for (const u of v.usages) {
    const key = u.name + " " + u.type + (u.defaulted ? " =" : "");
    const place = places.get(key) ?? uses.length;
    if (place === uses.length) {
      let use = new GqlUse();
      use.name = u.name.clone();
      use.type = u.type.clone();
      use.defaulted = u.defaulted;
      uses.push(use);
      places.set(key, place);
    }
    out.use.push(place);
    if (!seen.has(place)) out.uses.push(place);
    seen.add(place);
  }
  for (const sp of v.spreads) {
    const at = doc.named.get(sp.name);
    if (at !== undefined) out.spreads.push(at[0] as usize);
    allSpreads.push(sp.clone());
  }
  out.usages = v.usages.clone();
  return out;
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
  let names = new Set<string>();
  for (const op of doc.operations) {
    if (op.name.length === 0 && doc.operations.length > 1)
      v.fail(
        "This anonymous operation must be the only defined operation.",
        op.start,
      );
    if (op.name.length > 0 && names.has(op.name))
      v.fail(
        'There can be only one operation named "' + op.name + '".',
        op.start,
      );
    names.add(op.name.clone());
  }
  let uses: GqlUse[] = [];
  let places = new Map<string, usize>();
  let fragmentUses: GqlDefinitionUse[] = [];
  let allSpreads: GqlSpread[] = [];
  let fragmentNames = new Set<string>();
  for (const f of doc.fragments) {
    if (fragmentNames.has(f.name))
      v.fail('There can be only one fragment named "' + f.name + '".', f.start);
    fragmentNames.add(f.name.clone());
    v.directives(f.directives, "FRAGMENT_DEFINITION", types);
    v.usages = [];
    v.spreads = [];
    if (v.composite(types, f.on, f.start, f.name))
      v.set(doc, types, f.set, f.on);
    fragmentUses.push(gqlDefinitionUse(v, doc, uses, places, allSpreads));
  }
  let anyFragVar = false;
  for (const u of fragmentUses) {
    if (u.uses.length > 0) {
      anyFragVar = true;
      break;
    }
  }
  const GQL_MAX_OPERATIONS: usize = 4096;
  if (doc.operations.length > GQL_MAX_OPERATIONS) {
    v.fail(
      "Document exceeds maximum of " +
        String(GQL_MAX_OPERATIONS as i64) +
        " operations.",
      doc.operations[GQL_MAX_OPERATIONS].start,
    );
    return v.errors;
  }
  // The last operation to reach each fragment, and whether any operation reached it.
  let reachedBy: i64[] = doc.fragments.map((_f) => -1);
  let usedFragment: boolean[] = doc.fragments.map((_f) => false);
  let usedQueue: usize[] = [];
  for (let o: usize = 0; o < doc.operations.length; o++) {
    if (v.full()) break;
    const op: Ref<GqlOperation> = doc.operations[o];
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
    const own = gqlDefinitionUse(v, doc, uses, places, allSpreads);
    // Follows spreads to fragments this operation reaches when any fragment uses variables.
    let reached: usize[] = [];
    for (const at of own.spreads) {
      if (!usedFragment[at]) {
        usedFragment[at] = true;
        usedQueue.push(at);
      }
      if (!anyFragVar || reachedBy[at] === (o as i64)) continue;
      reachedBy[at] = o as i64;
      reached.push(at);
    }
    if (anyFragVar) {
      for (let i: usize = 0; i < reached.length; i++) {
        for (const at of fragmentUses[reached[i]].spreads) {
          if (reachedBy[at] === (o as i64)) continue;
          reachedBy[at] = o as i64;
          reached.push(at);
        }
      }
    }
    gqlVariables(v, op, o as i64, own, reached, fragmentUses, uses, types);
  }
  for (let i: usize = 0; i < usedQueue.length; i++) {
    for (const at of fragmentUses[usedQueue[i]].spreads) {
      if (usedFragment[at]) continue;
      usedFragment[at] = true;
      usedQueue.push(at);
    }
  }
  // Spreads, in operations and fragments alike: their targets, types and cycles.
  for (const s of allSpreads) {
    const at = doc.named.get(s.name);
    if (at === undefined) {
      v.fail('Unknown fragment "' + s.name + '".', s.start);
      continue;
    }
    const on = doc.fragments[at[0] as usize].on.clone();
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
  const cyclic = gqlCycles(fragmentUses);
  for (const f of doc.fragments) {
    const at = (doc.named.get(f.name) ?? [0])[0] as usize;
    if (!usedFragment[at])
      v.fail('Fragment "' + f.name + '" is never used.', f.start);
    if (cyclic[at])
      v.fail('Cannot spread fragment "' + f.name + '" within itself.', f.start);
  }
  if (v.full())
    v.errors.push(
      new GqlError(
        "Too many validation errors, error limit reached. Validation aborted.",
        -1,
      ),
    );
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
  let keys = new Set<string>();
  let names: string[] = [];
  let starts: i64[] = [];
  let visited = new Set<string>();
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
      if (keys.has(s.key)) continue;
      keys.add(s.key.clone());
      names.push(s.name.clone());
      starts.push(s.start);
    } else if (s.kind === "inline") {
      if (s.on.length > 0 && !types.possible(s.on).includes(root)) continue;
      stack.push(s.set);
      stack.push(0);
    } else {
      if (visited.has(s.name)) continue;
      visited.add(s.name.clone());
      for (const place of doc.named.get(s.name) ?? []) {
        const f: Ref<GqlFragment> = doc.fragments[place as usize];
        if (!types.possible(f.on).includes(root)) continue;
        stack.push(f.set);
        stack.push(0);
      }
    }
  }
  if (keys.size > 1)
    v.fail(which + " must select only one top level field.", starts[1]);
  for (let i: usize = 0; i < names.length && !v.full(); i++) {
    if (names[i].startsWith("__"))
      v.fail(
        which + " must not select an introspection top level field.",
        starts[i],
      );
  }
}

// Whether each fragment reaches itself through its spreads: Tarjan's strongly connected components
// in one walk, on a stack of its own, a fragment being in a cycle when its component holds another
// or it spreads itself.
function gqlCycles(uses: Ref<GqlDefinitionUse[]>): boolean[] {
  let cyclic: boolean[] = uses.map((_u) => false);
  // The order each fragment was met in, from 1, and the earliest one still open it reaches.
  let met: i64[] = uses.map((_u) => 0);
  let low: i64[] = uses.map((_u) => 0);
  let next: usize[] = uses.map((_u): usize => 0);
  let open: boolean[] = uses.map((_u) => false);
  let count: i64 = 0;
  let component: usize[] = [];
  for (let from: usize = 0; from < uses.length; from++) {
    if (met[from] > 0) continue;
    let path: usize[] = [from];
    while (path.length > 0) {
      const at = path[path.length - 1];
      if (met[at] === 0) {
        count++;
        met[at] = count;
        low[at] = count;
        open[at] = true;
        component.push(at);
      }
      if (next[at] < uses[at].spreads.length) {
        const to = uses[at].spreads[next[at]];
        next[at] += 1;
        if (to === at) cyclic[at] = true;
        if (met[to] === 0) path.push(to);
        else if (open[to] && met[to] < low[at]) low[at] = met[to];
        continue;
      }
      path.pop();
      if (path.length > 0) {
        const parent = path[path.length - 1];
        if (low[at] < low[parent]) low[parent] = low[at];
      }
      if (low[at] < met[at]) continue;
      const alone = component[component.length - 1] === at;
      while (open[at]) {
        const member = component.pop()!;
        open[member] = false;
        if (!alone) cyclic[member] = true;
      }
    }
  }
  return cyclic;
}

// Checks the variables of operation op, numbered number: its definitions, then their usages in its
// own selections and in each fragment it reaches.
function gqlVariables(
  v: Mut<GqlValidator>,
  op: Ref<GqlOperation>,
  number: i64,
  own: Ref<GqlDefinitionUse>,
  reached: Ref<usize[]>,
  fragmentUses: Ref<GqlDefinitionUse[]>,
  uses: Mut<GqlUse[]>,
  types: Ref<GqlTypes>,
) {
  if (v.full()) return;
  let defined = new Map<string, usize>();
  for (let i: usize = 0; i < op.variables.length; i++)
    if (!defined.has(op.variables[i].name))
      defined.set(op.variables[i].name.clone(), i);
  let used = new Set<string>();
  gqlFindUses(op, number, own, defined, used, uses);
  for (const at of reached)
    gqlFindUses(op, number, fragmentUses[at], defined, used, uses);
  for (let i: usize = 0; i < op.variables.length && !v.full(); i++) {
    const d: Ref<GqlVariable> = op.variables[i];
    if (defined.get(d.name) !== i)
      v.fail(
        'There can be only one variable named "$' + d.name + '".',
        d.start,
      );
    const kind = types.kindOf(gqlNamed(d.type));
    if (kind === "")
      v.fail('Unknown type "' + gqlNamed(d.type) + '".', d.start);
    else if (kind !== "SCALAR" && kind !== "ENUM" && kind !== "INPUT_OBJECT")
      v.fail(
        'Variable "$' + d.name + '" cannot be non-input type "' + d.type + '".',
        d.start,
      );
    else if (d.hasDefault) v.value(d.value, d.type, false, types);
    if (!used.has(d.name))
      v.fail(
        'Variable "$' +
          d.name +
          '" is never used' +
          (op.name.length > 0 ? ' in operation "' + op.name + '"' : "") +
          ".",
        d.start,
      );
  }
  gqlUsageErrors(v, op, own, uses);
  for (const at of reached) gqlUsageErrors(v, op, fragmentUses[at], uses);
}

// Finds how the operation's variables fit each use of a definition it reaches, once each.
function gqlFindUses(
  op: Ref<GqlOperation>,
  number: i64,
  from: Ref<GqlDefinitionUse>,
  defined: Ref<Map<string, usize>>,
  used: Mut<Set<string>>,
  uses: Mut<GqlUse[]>,
) {
  for (const place of from.uses) {
    if (uses[place].op === number) continue;
    uses[place].op = number;
    const at = defined.get(uses[place].name);
    if (at === undefined) {
      uses[place].found = GQL_UNDEFINED;
      continue;
    }
    used.add(uses[place].name.clone());
    const d: Ref<GqlVariable> = op.variables[at];
    const defaulted =
      (d.hasDefault && d.value.kind !== "null") || uses[place].defaulted;
    uses[place].found = gqlUsable(d.type, uses[place].type, defaulted)
      ? GQL_FITS
      : (at as i64);
  }
}

// The errors gqlFindUses found in a definition, at each usage in order.
function gqlUsageErrors(
  v: Mut<GqlValidator>,
  op: Ref<GqlOperation>,
  from: Ref<GqlDefinitionUse>,
  uses: Ref<GqlUse[]>,
) {
  if (from.uses.every((place) => uses[place].found === GQL_FITS)) return;
  for (let i: usize = 0; i < from.usages.length && !v.full(); i++) {
    const u: Ref<GqlUsage> = from.usages[i];
    const found = uses[from.use[i]].found;
    if (found === GQL_FITS) continue;
    if (found === GQL_UNDEFINED) {
      v.fail(
        'Variable "$' +
          u.name +
          '" is not defined' +
          (op.name.length > 0 ? ' by operation "' + op.name + '"' : "") +
          ".",
        u.start,
      );
      continue;
    }
    v.fail(
      'Variable "$' +
        u.name +
        '" of type "' +
        op.variables[found as usize].type +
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
