// What `fishc openapi --diff` reports: the changes from a saved OpenAPI document to a program's own
// that break a client written against the saved one. It reads the subset of OpenAPI 3.1 that
// `openapiOf` writes: JSON request and response bodies, `$ref`s into `components.schemas`, `anyOf`,
// `enum`, `const`, objects, arrays and tuples.

// What a schema says at one place in a body, merged over the members of an `anyOf`: the values it
// accepts (`string`, `integer`, `=<json>` for a constant, `*` for anything), an object's
// properties, and those it requires.
type Place = { accepts: string[]; props: string[]; required: string[] };

// A document's routes, as `<METHOD> <path>`, those that read a JSON body and those that answer
// with one, and what each body says at each place, keyed `<route> body<at>` and
// `<route> response<at>`, `<at>` being `.name` for a property, `[]` for an array's items, `[i]`
// for a tuple's and `{}` for a map's values.
type Contract = {
  routes: string[];
  bodies: string[];
  answers: string[];
  places: Map<string, Place>;
};

export function member(v: Ref<Json>, key: string): Ref<Json> | undefined {
  if (!(v instanceof Map)) return undefined;
  for (const [k, x] of v) if (k === key) return x;
  return undefined;
}

// The value at a space-separated path of keys, since a key such as `application/json` holds a slash.
export function dig(v: Ref<Json>, path: string): Ref<Json> | undefined {
  const space = path.indexOf(" ");
  const next = member(v, space < 0 ? path : path.slice(0, space));
  if (next === undefined || space < 0) return next;
  return dig(next, path.slice(space + 1));
}

function strings(v: Ref<Json> | undefined): string[] {
  let out: string[] = [];
  if (v !== undefined && Array.isArray(v))
    for (const x of v) if (typeof x === "string") out.push(x);
  return out;
}

function add(
  places: Mut<Map<string, Place>>,
  at: string,
  accepts: Ref<string[]>,
  props: Ref<string[]>,
  required: Ref<string[]>,
): void {
  const was = places.get(at);
  let p: Place =
    was === undefined
      ? { accepts: [], props: [], required: [] }
      : {
          accepts: was.accepts.clone(),
          props: was.props.clone(),
          required: was.required.clone(),
        };
  for (const a of accepts) if (!p.accepts.includes(a)) p.accepts.push(a);
  for (const a of props) if (!p.props.includes(a)) p.props.push(a);
  for (const a of required) if (!p.required.includes(a)) p.required.push(a);
  places.set(at, p);
}

// Records what `schema` says at `at` and every place inside it. `refs` are the components the walk
// is inside, so a type holding itself ends where it comes round again.
function walk(
  doc: Ref<Json>,
  schema: Ref<Json>,
  at: string,
  places: Mut<Map<string, Place>>,
  refs: Ref<string[]>,
): void {
  const none: string[] = [];
  if (!(schema instanceof Map)) {
    // `true` accepts anything and `false`, a tuple's `items`, nothing.
    add(places, at, schema === true ? ["*"] : none, none, none);
    return;
  }
  const named = member(schema, "$ref");
  if (named !== undefined && typeof named === "string") {
    const ref = `${named}`;
    const prefix = "#/components/schemas/";
    const target = ref.startsWith(prefix)
      ? dig(doc, `components schemas ${ref.slice(prefix.length as i64)}`)
      : undefined;
    if (target === undefined) add(places, at, ["*"], none, none);
    else if (!refs.includes(ref)) {
      let inside = refs.clone();
      inside.push(ref);
      walk(doc, target, at, places, inside);
    }
    return;
  }
  const anyOf = member(schema, "anyOf");
  if (anyOf !== undefined && Array.isArray(anyOf)) {
    for (const m of anyOf) walk(doc, m, at, places, refs);
    return;
  }
  const constant = member(schema, "const");
  if (constant !== undefined) {
    add(places, at, [`=${JSON.stringify(constant)}`], none, none);
    return;
  }
  const values = member(schema, "enum");
  if (values !== undefined && Array.isArray(values)) {
    let tokens: string[] = [];
    for (const v of values) tokens.push(`=${JSON.stringify(v)}`);
    add(places, at, tokens, none, none);
    return;
  }
  const type = member(schema, "type");
  if (type === undefined || typeof type !== "string") {
    add(places, at, ["*"], none, none);
    return;
  }
  if (type === "object") {
    let names: string[] = [];
    const properties = member(schema, "properties");
    if (properties !== undefined && properties instanceof Map) {
      for (const [name, s] of properties) {
        names.push(name);
        walk(doc, s, `${at}.${name}`, places, refs);
      }
    }
    const rest = member(schema, "additionalProperties");
    if (rest !== undefined) walk(doc, rest, `${at}{}`, places, refs);
    add(places, at, ["object"], names, strings(member(schema, "required")));
    return;
  }
  if (type === "array") {
    // ponytail: a tuple's or fixed array's length isn't compared; compare minItems and maxItems if a change of length needs reporting.
    const prefixed = member(schema, "prefixItems");
    if (prefixed !== undefined && Array.isArray(prefixed)) {
      let i: usize = 0;
      for (const s of prefixed) {
        walk(doc, s, `${at}[${i}]`, places, refs);
        i++;
      }
    }
    const items = member(schema, "items");
    if (items !== undefined) walk(doc, items, `${at}[]`, places, refs);
    add(places, at, ["array"], none, none);
    return;
  }
  add(places, at, [type], none, none);
}

function contract(doc: Ref<Json>): Contract {
  let out: Contract = {
    routes: [],
    bodies: [],
    answers: [],
    places: new Map<string, Place>(),
  };
  const paths = member(doc, "paths");
  if (paths === undefined || !(paths instanceof Map)) return out;
  const none: string[] = [];
  for (const [path, item] of paths) {
    if (!(item instanceof Map)) continue;
    for (const [method, op] of item) {
      const route = `${method.toUpperCase()} ${path}`;
      out.routes.push(route);
      const body = dig(op, "requestBody content application/json schema");
      if (body !== undefined) {
        out.bodies.push(route);
        walk(doc, body, `${route} body`, out.places, none);
      }
      const answer = dig(op, "responses 200 content application/json schema");
      if (answer !== undefined) {
        out.answers.push(route);
        walk(doc, answer, `${route} response`, out.places, none);
      }
    }
  }
  return out;
}

// Whether a value `token` stands for is among those `by` accepts.
function accepted(token: string, by: Ref<string[]>): boolean {
  if (by.includes("*") || by.includes(token)) return true;
  if (token === "integer") return by.includes("number");
  if (!token.startsWith("=")) return false;
  const v = token.slice(1);
  if (v.startsWith('"')) return by.includes("string");
  if (v === "true" || v === "false") return by.includes("boolean");
  if (v === "null") return by.includes("null");
  return by.includes("number") || (by.includes("integer") && !/[.eE]/.test(v));
}

function accepting(tokens: Ref<string[]>): string {
  if (tokens.includes("*")) return "anything";
  if (tokens.length === 0) return "nothing";
  let out: string[] = [];
  for (const t of tokens) out.push(t.startsWith("=") ? t.slice(1) : t);
  return out.join(" | ");
}

// The changes from the document `before` to `after` that break a client of `before`: a route
// removed, a request body or field newly required, a request value narrowed so that one `before`
// accepted is refused, and a response body or field removed. Each is one line, in the order of
// `before`'s routes.
/** @throws {JsonError} */
export function breakingChanges(before: string, after: string): string[] {
  const was = contract(JSON.parse(before));
  const now = contract(JSON.parse(after));
  let out: string[] = [];
  for (const route of was.routes) {
    if (!now.routes.includes(route)) out.push(`removed route: ${route}`);
    else if (!was.bodies.includes(route) && now.bodies.includes(route))
      out.push(`newly required request body: ${route}`);
    if (
      now.routes.includes(route) &&
      was.answers.includes(route) &&
      !now.answers.includes(route)
    )
      out.push(`removed response body: ${route}`);
  }
  for (const [at, old] of was.places) {
    const space = at.indexOf(" ", at.indexOf(" ") + 1);
    const request = at.slice(space + 1).startsWith("body");
    const fresh = now.places.get(at);
    if (fresh === undefined) continue;
    if (request) {
      let narrowed = false;
      for (const t of old.accepts)
        if (!accepted(t, fresh.accepts)) narrowed = true;
      if (narrowed)
        out.push(
          `narrowed request type: ${at} accepted ${accepting(old.accepts)}, now ${accepting(fresh.accepts)}`,
        );
      for (const name of fresh.required)
        if (!old.required.includes(name))
          out.push(`newly required request field: ${at}.${name}`);
    } else
      for (const name of old.props)
        if (!fresh.props.includes(name))
          out.push(`removed response field: ${at}.${name}`);
  }
  return out;
}
