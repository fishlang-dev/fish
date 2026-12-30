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
  if (token === "null") return by.includes("=null");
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

// One classified change reported by `fishc openapi diff`.
export type DiffChange = {
  breaking: boolean;
  category: string;
  route: string;
  location: string;
  before: string;
  after: string;
  message: string;
};

// The breaking and non-breaking changes between two OpenAPI documents.
export type OpenapiDiff = {
  breaking: DiffChange[];
  nonBreaking: DiffChange[];
};

const HTTP_METHODS = [
  "get",
  "put",
  "post",
  "delete",
  "options",
  "head",
  "patch",
  "trace",
];

type ParamSpec = {
  key: string;
  loc: string;
  name: string;
  required: boolean;
  places: Map<string, Place>;
};

type BodySpec = {
  present: boolean;
  required: boolean;
  media: Map<string, Map<string, Place>>;
};

type ResponseSpec = {
  status: string;
  media: Map<string, Map<string, Place>>;
};

type OperationSpec = {
  route: string;
  params: ParamSpec[];
  body: BodySpec;
  responses: ResponseSpec[];
};

// Follows a local `$ref` of the form `#/components/<section>/<name>` when `obj` is one.
function resolveComponent<A extends Lifetime>(
  doc: Ref<Json, A>,
  obj: Ref<Json, A>,
  section: string,
): Ref<Json, A> {
  if (!(obj instanceof Map)) return obj;
  const named = member(obj, "$ref");
  if (named === undefined || typeof named !== "string") return obj;
  const ref = `${named}`;
  const prefix = `#/components/${section}/`;
  if (!ref.startsWith(prefix)) return obj;
  const target = dig(doc, `components ${section} ${ref.slice(prefix.length as i64)}`);
  return target !== undefined ? target : obj;
}

function isTrue(v: Ref<Json> | undefined): boolean {
  if (v === undefined) return false;
  return v === true;
}

// Records what `schema` says at `at` and every nested place inside it, handling local `$ref`
// cycles, OpenAPI 3.0 `nullable`, OpenAPI 3.1 type arrays, `anyOf`, `oneOf` and `allOf`.
function walkRich(
  doc: Ref<Json>,
  schema: Ref<Json>,
  at: string,
  places: Mut<Map<string, Place>>,
  refs: Ref<string[]>,
): void {
  const none: string[] = [];
  if (!(schema instanceof Map)) {
    add(places, at, schema === true ? ["*"] : none, none, none);
    return;
  }
  const nullable = isTrue(member(schema, "nullable"));
  if (nullable) add(places, at, ["null"], none, none);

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
      walkRich(doc, target, at, places, inside);
    } else {
      // Cycle detected: record a stable token for the recursive reference without looping.
      const t = target instanceof Map ? member(target, "type") : undefined;
      const token =
        t !== undefined && typeof t === "string"
          ? `${t}`
          : ref.slice(prefix.length as i64);
      add(places, at, [token], none, none);
    }
    return;
  }

  let handledComposite = false;
  const anyOf = member(schema, "anyOf");
  if (anyOf !== undefined && Array.isArray(anyOf)) {
    for (const m of anyOf) walkRich(doc, m, at, places, refs);
    handledComposite = true;
  }
  const oneOf = member(schema, "oneOf");
  if (oneOf !== undefined && Array.isArray(oneOf)) {
    for (const m of oneOf) walkRich(doc, m, at, places, refs);
    handledComposite = true;
  }
  const allOf = member(schema, "allOf");
  if (allOf !== undefined && Array.isArray(allOf)) {
    for (const m of allOf) walkRich(doc, m, at, places, refs);
    handledComposite = true;
  }
  if (handledComposite) return;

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

  const rawType = member(schema, "type");
  let types: string[] = [];
  if (rawType !== undefined && typeof rawType === "string") {
    types.push(`${rawType}`);
  } else if (rawType !== undefined && Array.isArray(rawType)) {
    for (const t of rawType) if (typeof t === "string") types.push(`${t}`);
  }

  if (types.length === 0) {
    // A schema with `properties` or `items` but no explicit `type`.
    if (
      member(schema, "properties") !== undefined ||
      member(schema, "additionalProperties") !== undefined
    ) {
      types.push("object");
    } else if (
      member(schema, "items") !== undefined ||
      member(schema, "prefixItems") !== undefined
    ) {
      types.push("array");
    } else {
      add(places, at, ["*"], none, none);
      return;
    }
  }

  for (const type of types) {
    if (type === "object") {
      let names: string[] = [];
      const properties = member(schema, "properties");
      if (properties !== undefined && properties instanceof Map) {
        for (const [name, s] of properties) {
          names.push(name);
          walkRich(doc, s, `${at}.${name}`, places, refs);
        }
      }
      const rest = member(schema, "additionalProperties");
      if (rest !== undefined) walkRich(doc, rest, `${at}{}`, places, refs);
      add(places, at, ["object"], names, strings(member(schema, "required")));
    } else if (type === "array") {
      const prefixed = member(schema, "prefixItems");
      if (prefixed !== undefined && Array.isArray(prefixed)) {
        let i: usize = 0;
        for (const s of prefixed) {
          walkRich(doc, s, `${at}[${i}]`, places, refs);
          i++;
        }
      }
      const items = member(schema, "items");
      if (items !== undefined) walkRich(doc, items, `${at}[]`, places, refs);
      add(places, at, ["array"], none, none);
    } else {
      add(places, at, [type], none, none);
    }
  }
}

function collectParams(
  doc: Ref<Json>,
  list: Ref<Json> | undefined,
  byKey: Mut<Map<string, ParamSpec>>,
  order: Mut<string[]>,
): void {
  if (list === undefined || !Array.isArray(list)) return;
  const none: string[] = [];
  for (const raw of list) {
    const p = resolveComponent(doc, raw, "parameters");
    if (!(p instanceof Map)) continue;
    const nameVal = member(p, "name");
    const inVal = member(p, "in");
    if (
      nameVal === undefined ||
      typeof nameVal !== "string" ||
      inVal === undefined ||
      typeof inVal !== "string"
    )
      continue;
    const name = `${nameVal}`;
    const loc = `${inVal}`;
    const key = `${loc}.${name}`;
    const required = loc === "path" || isTrue(member(p, "required"));
    let places = new Map<string, Place>();
    const schema = member(p, "schema");
    if (schema !== undefined) walkRich(doc, schema, "", places, none);
    else add(places, "", ["*"], none, none);
    if (!order.includes(key)) order.push(key);
    byKey.set(key, { key, loc, name, required, places });
  }
}

function extractMedia(
  doc: Ref<Json>,
  container: Ref<Json>,
): Map<string, Map<string, Place>> {
  let out = new Map<string, Map<string, Place>>();
  const content = member(container, "content");
  if (content === undefined || !(content instanceof Map)) return out;
  const none: string[] = [];
  for (const [mediaType, entry] of content) {
    let places = new Map<string, Place>();
    const schema = member(entry, "schema");
    if (schema !== undefined) walkRich(doc, schema, "", places, none);
    else add(places, "", ["*"], none, none);
    out.set(mediaType, places);
  }
  return out;
}

function extractOperations(doc: Ref<Json>): OperationSpec[] {
  let ops: OperationSpec[] = [];
  const paths = member(doc, "paths");
  if (paths === undefined || !(paths instanceof Map)) return ops;
  for (const [path, item] of paths) {
    if (!(item instanceof Map)) continue;
    const pathParams = member(item, "parameters");
    for (const [method, rawOp] of item) {
      if (!HTTP_METHODS.includes(method.toLowerCase())) continue;
      if (!(rawOp instanceof Map)) continue;
      const route = `${method.toUpperCase()} ${path}`;

      let paramMap = new Map<string, ParamSpec>();
      let paramOrder: string[] = [];
      collectParams(doc, pathParams, paramMap, paramOrder);
      collectParams(doc, member(rawOp, "parameters"), paramMap, paramOrder);
      let params: ParamSpec[] = [];
      for (const k of paramOrder) {
        const found = paramMap.get(k);
        if (found !== undefined) {
          params.push({
            key: found.key,
            loc: found.loc,
            name: found.name,
            required: found.required,
            places: found.places.clone(),
          });
        }
      }

      let body: BodySpec = {
        present: false,
        required: false,
        media: new Map<string, Map<string, Place>>(),
      };
      const rawBody = member(rawOp, "requestBody");
      if (rawBody !== undefined) {
        const resolvedBody = resolveComponent(doc, rawBody, "requestBodies");
        body.present = true;
        body.required = isTrue(member(resolvedBody, "required"));
        body.media = extractMedia(doc, resolvedBody);
      }

      let responses: ResponseSpec[] = [];
      const rawResponses = member(rawOp, "responses");
      if (rawResponses !== undefined && rawResponses instanceof Map) {
        for (const [status, rawRes] of rawResponses) {
          const resolvedRes = resolveComponent(doc, rawRes, "responses");
          responses.push({
            status,
            media: extractMedia(doc, resolvedRes),
          });
        }
      }

      ops.push({ route, params, body, responses });
    }
  }
  return ops;
}

function pushChange(
  breaking: Mut<DiffChange[]>,
  nonBreaking: Mut<DiffChange[]>,
  change: DiffChange,
): void {
  if (change.breaking) breaking.push(change);
  else nonBreaking.push(change);
}

function comparePlaces(
  route: string,
  baseLocation: string,
  request: boolean,
  oldPlaces: Ref<Map<string, Place>>,
  newPlaces: Ref<Map<string, Place>>,
  breaking: Mut<DiffChange[]>,
  nonBreaking: Mut<DiffChange[]>,
): void {
  for (const [at, old] of oldPlaces) {
    const fresh = newPlaces.get(at);
    if (fresh === undefined) continue;
    const loc = at === "" ? baseLocation : `${baseLocation}${at}`;

    let narrowed = false;
    for (const t of old.accepts)
      if (!accepted(t, fresh.accepts)) narrowed = true;
    let widened = false;
    for (const t of fresh.accepts)
      if (!accepted(t, old.accepts)) widened = true;

    const beforeStr = accepting(old.accepts);
    const afterStr = accepting(fresh.accepts);

    if (request) {
      if (narrowed) {
        pushChange(breaking, nonBreaking, {
          breaking: true,
          category: "narrowed-request",
          route,
          location: loc,
          before: beforeStr,
          after: afterStr,
          message: `type narrowed (${beforeStr} -> ${afterStr})`,
        });
      } else if (widened) {
        pushChange(breaking, nonBreaking, {
          breaking: false,
          category: "widened-request",
          route,
          location: loc,
          before: beforeStr,
          after: afterStr,
          message: `type widened (${beforeStr} -> ${afterStr})`,
        });
      }
      if (old.accepts.includes("object") && fresh.accepts.includes("object")) {
        for (const name of fresh.required) {
          if (!old.required.includes(name)) {
            const existed = old.props.includes(name);
            pushChange(breaking, nonBreaking, {
              breaking: true,
              category: "narrowed-request",
              route,
              location: `${loc}.${name}`,
              before: existed ? "optional" : "none",
              after: "required",
              message: existed
                ? "field became required (optional -> required)"
                : "new required field (none -> required)",
            });
          }
        }
        for (const name of old.props) {
          if (!fresh.props.includes(name)) {
            const wasReq = old.required.includes(name);
            pushChange(breaking, nonBreaking, {
              breaking: true,
              category: "narrowed-request",
              route,
              location: `${loc}.${name}`,
              before: wasReq ? "required" : "optional",
              after: "removed",
              message: `field removed (${wasReq ? "required" : "optional"} -> removed)`,
            });
          }
        }
        for (const name of fresh.props) {
          if (!old.props.includes(name) && !fresh.required.includes(name)) {
            pushChange(breaking, nonBreaking, {
              breaking: false,
              category: "widened-request",
              route,
              location: `${loc}.${name}`,
              before: "none",
              after: "optional",
              message: "optional field added (none -> optional)",
            });
          }
        }
        for (const name of old.required) {
          if (fresh.props.includes(name) && !fresh.required.includes(name)) {
            pushChange(breaking, nonBreaking, {
              breaking: false,
              category: "widened-request",
              route,
              location: `${loc}.${name}`,
              before: "required",
              after: "optional",
              message: "field became optional (required -> optional)",
            });
          }
        }
      }
    } else {
      if (widened) {
        pushChange(breaking, nonBreaking, {
          breaking: true,
          category: "widened-response",
          route,
          location: loc,
          before: beforeStr,
          after: afterStr,
          message: `type widened (${beforeStr} -> ${afterStr})`,
        });
      } else if (narrowed) {
        pushChange(breaking, nonBreaking, {
          breaking: false,
          category: "narrowed-response",
          route,
          location: loc,
          before: beforeStr,
          after: afterStr,
          message: `type narrowed (${beforeStr} -> ${afterStr})`,
        });
      }
      if (old.accepts.includes("object") && fresh.accepts.includes("object")) {
        for (const name of old.props) {
          if (!fresh.props.includes(name)) {
            const wasReq = old.required.includes(name);
            pushChange(breaking, nonBreaking, {
              breaking: true,
              category: "widened-response",
              route,
              location: `${loc}.${name}`,
              before: wasReq ? "required" : "optional",
              after: "removed",
              message: `response field removed (${wasReq ? "required" : "optional"} -> removed)`,
            });
          }
        }
        for (const name of old.required) {
          if (fresh.props.includes(name) && !fresh.required.includes(name)) {
            pushChange(breaking, nonBreaking, {
              breaking: true,
              category: "widened-response",
              route,
              location: `${loc}.${name}`,
              before: "required",
              after: "optional",
              message: "response field became optional (required -> optional)",
            });
          }
        }
        for (const name of fresh.props) {
          if (!old.props.includes(name)) {
            const isReq = fresh.required.includes(name);
            pushChange(breaking, nonBreaking, {
              breaking: false,
              category: "narrowed-response",
              route,
              location: `${loc}.${name}`,
              before: "none",
              after: isReq ? "required" : "optional",
              message: `response field added (none -> ${isReq ? "required" : "optional"})`,
            });
          }
        }
        for (const name of fresh.required) {
          if (old.props.includes(name) && !old.required.includes(name)) {
            pushChange(breaking, nonBreaking, {
              breaking: false,
              category: "narrowed-response",
              route,
              location: `${loc}.${name}`,
              before: "optional",
              after: "required",
              message: "response field became required (optional -> required)",
            });
          }
        }
      }
    }
  }
}

// Compares two parsed OpenAPI documents and classifies every breaking and non-breaking change.
export function diffOpenapiDocs(
  beforeDoc: Ref<Json>,
  afterDoc: Ref<Json>,
): OpenapiDiff {
  const oldOps = extractOperations(beforeDoc);
  const newOps = extractOperations(afterDoc);
  let breaking: DiffChange[] = [];
  let nonBreaking: DiffChange[] = [];

  for (const oldOp of oldOps) {
    const newOp = newOps.find((o) => o.route === oldOp.route);
    if (newOp === undefined) {
      pushChange(breaking, nonBreaking, {
        breaking: true,
        category: "removed-route",
        route: oldOp.route,
        location: "route",
        before: "present",
        after: "removed",
        message: "route removed (present -> removed)",
      });
      continue;
    }

    // Parameters.
    for (const oldP of oldOp.params) {
      const newP = newOp.params.find((p) => p.key === oldP.key);
      if (newP === undefined) {
        pushChange(breaking, nonBreaking, {
          breaking: true,
          category: "narrowed-request",
          route: oldOp.route,
          location: `param ${oldP.key}`,
          before: oldP.required ? "required" : "optional",
          after: "removed",
          message: `parameter removed (${oldP.required ? "required" : "optional"} -> removed)`,
        });
        continue;
      }
      if (!oldP.required && newP.required) {
        pushChange(breaking, nonBreaking, {
          breaking: true,
          category: "narrowed-request",
          route: oldOp.route,
          location: `param ${oldP.key}`,
          before: "optional",
          after: "required",
          message: "parameter became required (optional -> required)",
        });
      } else if (oldP.required && !newP.required) {
        pushChange(breaking, nonBreaking, {
          breaking: false,
          category: "widened-request",
          route: oldOp.route,
          location: `param ${oldP.key}`,
          before: "required",
          after: "optional",
          message: "parameter became optional (required -> optional)",
        });
      }
      comparePlaces(
        oldOp.route,
        `param ${oldP.key}`,
        true,
        oldP.places,
        newP.places,
        breaking,
        nonBreaking,
      );
    }
    for (const newP of newOp.params) {
      const oldP = oldOp.params.find((p) => p.key === newP.key);
      if (oldP !== undefined) continue;
      if (newP.required) {
        pushChange(breaking, nonBreaking, {
          breaking: true,
          category: "narrowed-request",
          route: oldOp.route,
          location: `param ${newP.key}`,
          before: "none",
          after: "required",
          message: "new required parameter (none -> required)",
        });
      } else {
        pushChange(breaking, nonBreaking, {
          breaking: false,
          category: "widened-request",
          route: oldOp.route,
          location: `param ${newP.key}`,
          before: "none",
          after: "optional",
          message: "optional parameter added (none -> optional)",
        });
      }
    }

    // Request body.
    if (!oldOp.body.present && newOp.body.present) {
      if (newOp.body.required) {
        pushChange(breaking, nonBreaking, {
          breaking: true,
          category: "narrowed-request",
          route: oldOp.route,
          location: "body",
          before: "none",
          after: "required",
          message: "request body became required (none -> required)",
        });
      } else {
        pushChange(breaking, nonBreaking, {
          breaking: false,
          category: "widened-request",
          route: oldOp.route,
          location: "body",
          before: "none",
          after: "optional",
          message: "optional request body added (none -> optional)",
        });
      }
    } else if (oldOp.body.present && !newOp.body.present) {
      pushChange(breaking, nonBreaking, {
        breaking: false,
        category: "widened-request",
        route: oldOp.route,
        location: "body",
        before: oldOp.body.required ? "required" : "optional",
        after: "none",
        message: `request body removed (${oldOp.body.required ? "required" : "optional"} -> none)`,
      });
    } else if (oldOp.body.present && newOp.body.present) {
      if (!oldOp.body.required && newOp.body.required) {
        pushChange(breaking, nonBreaking, {
          breaking: true,
          category: "narrowed-request",
          route: oldOp.route,
          location: "body",
          before: "optional",
          after: "required",
          message: "request body became required (optional -> required)",
        });
      } else if (oldOp.body.required && !newOp.body.required) {
        pushChange(breaking, nonBreaking, {
          breaking: false,
          category: "widened-request",
          route: oldOp.route,
          location: "body",
          before: "required",
          after: "optional",
          message: "request body became optional (required -> optional)",
        });
      }
      for (const [mediaType, oldPlaces] of oldOp.body.media) {
        const newPlaces = newOp.body.media.get(mediaType);
        const baseLoc =
          mediaType === "application/json" ? "body" : `body (${mediaType})`;
        if (newPlaces === undefined) {
          pushChange(breaking, nonBreaking, {
            breaking: true,
            category: "narrowed-request",
            route: oldOp.route,
            location: baseLoc,
            before: mediaType,
            after: "removed",
            message: `request media type removed (${mediaType} -> removed)`,
          });
        } else {
          comparePlaces(
            oldOp.route,
            baseLoc,
            true,
            oldPlaces,
            newPlaces,
            breaking,
            nonBreaking,
          );
        }
      }
    }

    // Responses.
    for (const oldR of oldOp.responses) {
      const newR = newOp.responses.find((r) => r.status === oldR.status);
      if (newR === undefined) {
        pushChange(breaking, nonBreaking, {
          breaking: true,
          category: "widened-response",
          route: oldOp.route,
          location: `response ${oldR.status}`,
          before: oldR.status,
          after: "removed",
          message: `response status removed (${oldR.status} -> removed)`,
        });
        continue;
      }
      for (const [mediaType, oldPlaces] of oldR.media) {
        const newPlaces = newR.media.get(mediaType);
        const baseLoc =
          mediaType === "application/json"
            ? `response ${oldR.status}`
            : `response ${oldR.status} (${mediaType})`;
        if (newPlaces === undefined) {
          pushChange(breaking, nonBreaking, {
            breaking: true,
            category: "widened-response",
            route: oldOp.route,
            location: baseLoc,
            before: mediaType,
            after: "removed",
            message: `response media type removed (${mediaType} -> removed)`,
          });
        } else {
          comparePlaces(
            oldOp.route,
            baseLoc,
            false,
            oldPlaces,
            newPlaces,
            breaking,
            nonBreaking,
          );
        }
      }
    }
    for (const newR of newOp.responses) {
      const oldR = oldOp.responses.find((r) => r.status === newR.status);
      if (oldR !== undefined) continue;
      pushChange(breaking, nonBreaking, {
        breaking: true,
        category: "widened-response",
        route: oldOp.route,
        location: `response ${newR.status}`,
        before: "none",
        after: newR.status,
        message: `new response status added (none -> ${newR.status})`,
      });
    }
  }

  for (const newOp of newOps) {
    if (oldOps.find((o) => o.route === newOp.route) !== undefined) continue;
    pushChange(breaking, nonBreaking, {
      breaking: false,
      category: "added-route",
      route: newOp.route,
      location: "route",
      before: "none",
      after: "present",
      message: "route added (none -> present)",
    });
  }

  return { breaking, nonBreaking };
}

/** @throws {JsonError} */
export function diffOpenapi(before: string, after: string): OpenapiDiff {
  return diffOpenapiDocs(JSON.parse(before), JSON.parse(after));
}

function formatChangeLine(c: Ref<DiffChange>): string {
  const kind = c.breaking ? "breaking" : "non-breaking";
  const target = c.location === "route" ? c.route : `${c.route} ${c.location}`;
  return `  ${kind} [${c.category}]: ${target}: ${c.message}`;
}

export function formatOpenapiDiff(
  diff: Ref<OpenapiDiff>,
  oldLabel: string,
  newLabel: string,
): string {
  if (diff.breaking.length === 0 && diff.nonBreaking.length === 0)
    return `no changes between ${oldLabel} and ${newLabel}`;
  let lines: string[] = [];
  if (diff.breaking.length === 0) {
    lines.push(
      `no breaking changes (${diff.nonBreaking.length} non-breaking):`,
    );
    for (const c of diff.nonBreaking) lines.push(formatChangeLine(c));
    return lines.join("\n");
  }
  lines.push(
    `${diff.breaking.length} breaking change${diff.breaking.length === 1 ? "" : "s"}:`,
  );
  for (const c of diff.breaking) lines.push(formatChangeLine(c));
  if (diff.nonBreaking.length > 0) {
    lines.push(
      `${diff.nonBreaking.length} non-breaking change${diff.nonBreaking.length === 1 ? "" : "s"}:`,
    );
    for (const c of diff.nonBreaking) lines.push(formatChangeLine(c));
  }
  return lines.join("\n");
}

function changeJson(c: Ref<DiffChange>): string {
  return `{"category":${JSON.stringify(c.category)},"route":${JSON.stringify(c.route)},"location":${JSON.stringify(c.location)},"before":${JSON.stringify(c.before)},"after":${JSON.stringify(c.after)},"message":${JSON.stringify(c.message)}}`;
}

export function openapiDiffJson(diff: Ref<OpenapiDiff>): string {
  let breaking: string[] = [];
  for (const c of diff.breaking) breaking.push(changeJson(c));
  let nonBreaking: string[] = [];
  for (const c of diff.nonBreaking) nonBreaking.push(changeJson(c));
  return `{"breakingCount":${diff.breaking.length},"nonBreakingCount":${diff.nonBreaking.length},"breaking":[${breaking.join(",")}],"nonBreaking":[${nonBreaking.join(",")}]}`;
}
