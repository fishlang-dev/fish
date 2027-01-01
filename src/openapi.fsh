// The OpenAPI 3.1 document of the routes a checked program adds to std's routers. A handler that
// says its types has its body and what it answers with described as the JSON those types read
// and write; one that doesn't is listed with a response nothing describes. The document is built
// as compact JSON text, its members in a fixed order, so the same program gives the same text.
import { basename, dirname, relative, resolve } from "std:path";
import type { LocalId } from "./arenas.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import { findManifest } from "./manifest.fsh";
import type { Route, RouteRow, RouterAuth, Tables } from "./compilation.fsh";
import {
  copyField,
  isFloat,
  jsonAttributes,
  literalText,
  tupleElements,
  tupleTail,
  type ClassType,
  type Field,
  type ObjectType,
  type UnionType,
  type VariantType,
  type Type,
  type Typing,
} from "./typing.fsh";
import {
  analyzeRouteResponses,
  statusDescription,
  type RouteResponse,
} from "./responses.fsh";
import { templated } from "./routeclient.fsh";
import { loadManifest } from "./workspace.fsh";

// A route the document leaves out, and why: the end of the key of the warning saying so, and its
// arguments.
export type LeftOut = {
  start: usize;
  end: usize;
  reason: string;
  args: string[];
};

// A route behind a middleware the compiler can't inspect for auth and that wasn't marked by hand.
export type OpaqueMiddleware = {
  start: usize;
  end: usize;
  method: string;
  path: string;
};

// The warning that a route sits behind an unmarked opaque middleware.
export function opaqueAuthWarning(o: Ref<OpaqueMiddleware>): CompileError {
  return catalogued(
    "W0003",
    "openapi.opaqueMiddleware",
    [o.method.toUpperCase(), o.path],
    o.start,
    o.end,
  );
}

// The warning that a route is left out of a generated client, or else of the OpenAPI document.
export function leftOutWarning(l: Ref<LeftOut>, client: boolean): CompileError {
  return catalogued(
    "W0003",
    `openapi.leftOut${client ? "Client" : "Document"}${l.reason}`,
    [...l.args],
    l.start,
    l.end,
  );
}

// The operations an OpenAPI path has, and those a route for every method stands for.
const OPERATIONS = [
  "get",
  "put",
  "post",
  "delete",
  "options",
  "head",
  "patch",
  "trace",
];
const EVERY = ["get", "post", "put", "patch", "delete"];

function member(key: string, value: string): string {
  return `${JSON.stringify(key)}:${value}`;
}

// A literal type's value as JSON writes it.
function literalJson(typing: Ref<Typing>, t: Type): string | undefined {
  if (typeof t === "string") return undefined;
  const r = typing.rec(t);
  if (r.kind !== "literal") return undefined;
  return typeof r.value === "string"
    ? JSON.stringify(r.value)
    : literalText(r.value);
}

// The fields of a class JSON writes, its base's among them, under their `@json.rename` keys and
// without those `@json.skip` leaves out; one with a `@json.default` may be left out.
export function classFields(typing: Ref<Typing>, c: ClassType): Field[] {
  const r = typing.rec(c);
  let out: Field[] = [];
  if (r.base !== undefined)
    for (const f of classFields(typing, r.base!)) out.push(copyField(f));
  for (const f of typing.fieldsAsWritten(c)) {
    const a = jsonAttributes(r, f.name);
    let field = copyField(f);
    if (a !== undefined) {
      if (a.skip === true) continue;
      if (a.key !== undefined) field.name = a.key;
      if (
        (a.fallback !== undefined || a.computed !== undefined) &&
        field.optional === undefined
      )
        field.optional = "added";
    }
    out.push(field);
  }
  return out;
}

// What a form gives each field of a body of type `t`, one per line: its kind (s a string, n a
// number, b a boolean, in upper case an array of them), then the key JSON reads the field from.
// Undefined when `t` isn't an object of such fields, so no form can give one.
export function formShape(typing: Ref<Typing>, t: Type): string | undefined {
  if (typeof t === "string") return undefined;
  const r = typing.rec(t);
  let fields: Field[] = [];
  if (r.kind === "class") fields = classFields(typing, t as ClassType);
  else if (r.kind === "object" && r.tuple !== true)
    fields = typing.fieldsAsWritten(t as ObjectType);
  else return undefined;
  let out = "";
  for (const f of fields) {
    if (f.name.startsWith("#")) continue;
    let kind = formScalar(typing, f.type);
    if (kind === undefined && typeof f.type !== "string") {
      const of = typing.rec(f.type);
      if (of.kind === "array") {
        const element = formScalar(typing, of.element);
        if (element !== undefined) kind = element.toUpperCase();
      }
    }
    if (kind === undefined) return undefined;
    out += `${kind}${f.name}\n`;
  }
  return out;
}

// The kind `formShape` gives a field of type `t` holding one value.
function formScalar(typing: Ref<Typing>, t: Type): string | undefined {
  if (typeof t === "string") {
    if (t === "string") return "s";
    if (t === "boolean") return "b";
    if (
      t === "void" ||
      t === "null" ||
      t === "never" ||
      t === "bigint" ||
      t === "symbol"
    )
      return undefined;
    return "n";
  }
  const r = typing.rec(t);
  switch (r.kind) {
    case "brand":
      return formScalar(typing, r.base);
    case "ref":
      return formScalar(typing, r.to);
    case "pattern":
      return "s";
    case "literal":
      return typeof r.value === "string"
        ? "s"
        : typeof r.value === "boolean"
          ? "b"
          : "n";
    case "union": {
      let kind: string | undefined = undefined;
      // An optional field's type holds null; a form leaving the field out gives it.
      for (const m of r.members) {
        if (m === "null") continue;
        const each = formScalar(typing, m);
        if (each === undefined || (kind !== undefined && kind !== each))
          return undefined;
        kind = each;
      }
      return kind;
    }
    default:
      return undefined;
  }
}

// An object's schema, its properties by name. A field written `name?: T` is left out while it is
// empty, so it isn't required and is never null.
function objectSchema(
  typing: Ref<Typing>,
  fields: Ref<Field[]>,
  components: Mut<Map<string, string>>,
  strict = false,
  bounds = false,
): string {
  let props: { name: string; schema: string; optional: boolean }[] = [];
  for (const f of fields) {
    if (f.name.startsWith("#")) continue;
    const optional = f.optional !== undefined;
    props.push({
      name: f.name,
      schema: schemaOf(typing, f.type, components, optional, bounds),
      optional,
    });
  }
  props.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  let properties: string[] = [];
  let required: string[] = [];
  for (const p of props) {
    properties.push(member(p.name, p.schema));
    if (!p.optional) required.push(JSON.stringify(p.name));
  }
  return `{"type":"object","properties":{${properties.join(",")}}${required.length > 0 ? `,"required":[${required.join(",")}]` : ""}${strict ? `,"additionalProperties":false` : ""}}`;
}

// Natural numeric bounds for bounded integer types when `bounds` is enabled (for `fake<T>`).
function intBounds(t: string): { min?: bigint; max?: bigint } {
  switch (t) {
    case "u8":
      return { min: 0n, max: 255n };
    case "i8":
      return { min: -128n, max: 127n };
    case "u16":
      return { min: 0n, max: 65535n };
    case "i16":
      return { min: -32768n, max: 32767n };
    case "u32":
      return { min: 0n, max: 4294967295n };
    case "u64":
    case "usize":
      return { min: 0n };
    default:
      return {};
  }
}

// Adds refinement bounds (`minimum`, `maximum`, `minLength`, `maxLength`) to a primitive schema.
function withConstraints(
  base: string,
  min?: bigint,
  max?: bigint,
  minLength?: bigint,
  maxLength?: bigint,
): string {
  if (
    min === undefined &&
    max === undefined &&
    minLength === undefined &&
    maxLength === undefined
  )
    return base;
  if (!base.startsWith("{") || !base.endsWith("}")) return base;
  let extra: string[] = [];
  if (min !== undefined) extra.push(member("minimum", `${min}`));
  if (max !== undefined) extra.push(member("maximum", `${max}`));
  if (minLength !== undefined) extra.push(member("minLength", `${minLength}`));
  if (maxLength !== undefined) extra.push(member("maxLength", `${maxLength}`));
  const inner = base.slice(1, -1);
  return inner === ""
    ? `{${extra.join(",")}}`
    : `{${inner},${extra.join(",")}}`;
}

// The JSON Schema of the text JSON.stringify writes for a `t`. A class, and a type that holds
// itself, is described once under its name in `components` and referred to where it is used,
// which is also what ends a walk over a type holding itself. `present` describes a value that is
// there, an optional field's or element's, which is never written as null.
export function schemaOf(
  typing: Ref<Typing>,
  t: Type,
  components: Mut<Map<string, string>>,
  present = false,
  bounds = false,
): string {
  if (typeof t === "string") {
    if (t === "string" || t === "boolean" || t === "null")
      return `{"type":"${t}"}`;
    if (isFloat(t)) return `{"type":"number"}`;
    // Nothing JSON writes: a handler's types are refused before they reach here.
    if (t === "void" || t === "never" || t === "bigint" || t === "symbol")
      return "{}";
    if (bounds) {
      const b = intBounds(t);
      return withConstraints(`{"type":"integer"}`, b.min, b.max);
    }
    return `{"type":"integer"}`;
  }
  // std's Date is written as an ISO 8601 date-time string, not as an object schema.
  if (typing.kindOf(t) === "class" && typing.rec(t as ClassType).date === true)
    return `{"type":"string","format":"date-time"}`;
  // A type reaching itself through an array or a Map holds itself with nothing between.
  if (typing.kindOf(t) !== "class" && typing.tiedBy(t) === undefined)
    return shapeOf(typing, t, components, present, bounds);
  return kept(typing, typing.show(t), t, components, bounds);
}

// A reference to the schema of `t` kept under `shown`, which is made the first time it is asked for.
function kept(
  typing: Ref<Typing>,
  shown: string,
  t: Exclude<Type, string>,
  components: Mut<Map<string, string>>,
  bounds = false,
): string {
  // ponytail: two types showing as one name share a schema; qualify the names if a program needs both.
  const name = shown.replace(/[^A-Za-z0-9._-]/g, "_");
  if (!components.has(name)) {
    // Held before it is made, so a use of the type inside itself refers to it.
    components.set(name, "");
    const schema = shapeOf(typing, t, components, false, bounds);
    components.set(name, schema);
  }
  return `{"$ref":"#/components/schemas/${name}"}`;
}

// The schema of a type's own shape, each type inside it described by `schemaOf`.
function shapeOf(
  typing: Ref<Typing>,
  t: Exclude<Type, string>,
  components: Mut<Map<string, string>>,
  present: boolean,
  bounds = false,
): string {
  const r = typing.rec(t);
  switch (r.kind) {
    case "brand": {
      let cur: Type = t;
      let min: bigint | undefined = undefined;
      let max: bigint | undefined = undefined;
      let minLength: bigint | undefined = undefined;
      let maxLength: bigint | undefined = undefined;
      while (typeof cur !== "string") {
        const cr = typing.rec(cur);
        if (cr.kind === "ref") {
          cur = cr.to;
          continue;
        }
        if (cr.kind !== "brand") break;
        if (cr.refine !== undefined) {
          if (cr.refine.range !== undefined) {
            if (min === undefined || cr.refine.range.min > min!)
              min = cr.refine.range.min;
            if (max === undefined || cr.refine.range.max < max!)
              max = cr.refine.range.max;
          }
          if (cr.refine.minLength !== undefined) {
            if (minLength === undefined || cr.refine.minLength > minLength!)
              minLength = cr.refine.minLength;
          }
          if (cr.refine.maxLength !== undefined) {
            if (maxLength === undefined || cr.refine.maxLength < maxLength!)
              maxLength = cr.refine.maxLength;
          }
        }
        cur = cr.base;
      }
      if (bounds && typeof cur === "string") {
        const b = intBounds(cur);
        if (b.min !== undefined && (min === undefined || b.min > min!))
          min = b.min;
        if (b.max !== undefined && (max === undefined || b.max < max!))
          max = b.max;
      }
      const base = schemaOf(typing, cur, components, present, false);
      return withConstraints(base, min, max, minLength, maxLength);
    }
    case "ref":
      return schemaOf(typing, r.to, components, present, bounds);
    case "param":
      return r.concrete !== undefined
        ? schemaOf(typing, r.concrete!, components, present, bounds)
        : "{}";
    case "literal":
      return `{"const":${typeof r.value === "string" ? JSON.stringify(r.value) : literalText(r.value)}}`;
    case "pattern":
      return `{"type":"string"}`;
    case "array":
      return `{"type":"array","items":${schemaOf(typing, r.element, components, false, bounds)}}`;
    case "fixed":
      return `{"type":"array","items":${schemaOf(typing, r.element, components, false, bounds)},"minItems":${r.size},"maxItems":${r.size}}`;
    case "map":
      return `{"type":"object","additionalProperties":${schemaOf(typing, r.value, components, false, bounds)}}`;
    case "class":
      if (r.date === true) return `{"type":"string","format":"date-time"}`;
      return objectSchema(
        typing,
        classFields(typing, t as ClassType),
        components,
        r.strict === true,
        bounds,
      );
    case "recursive": {
      // What it stands for is kept under a name of its own, or else under the alias's.
      const of = r.of;
      if (
        typeof of === "string" ||
        typing.kindOf(of) === "class" ||
        typing.tiedBy(of) !== undefined
      )
        return schemaOf(typing, of, components, false, bounds);
      return kept(typing, r.name, of, components, bounds);
    }
    case "union": {
      // A union of literals, as a C-like enum is, lists its values. Null is listed last, whatever
      // order the union keeps its members in.
      let values: string[] = [];
      let members: string[] = [];
      let nullable = false;
      for (const m of typing.membersAsWritten(t as UnionType)) {
        if (m === "null") {
          nullable = !present;
          continue;
        }
        const value = literalJson(typing, m);
        if (value !== undefined) values.push(value);
        members.push(schemaOf(typing, m, components, false, bounds));
      }
      if (nullable) members.push(`{"type":"null"}`);
      if (members.length === 1) return members[0]!;
      if (values.length === members.length)
        return `{"enum":[${values.join(",")}]}`;
      return `{"anyOf":[${members.join(",")}]}`;
    }
    case "object": {
      const fields = typing.fieldsAsWritten(t as ObjectType);
      if (r.tuple !== true)
        return objectSchema(
          typing,
          fields,
          components,
          r.strict === true,
          bounds,
        );
      const required = r.required;
      const rest = typing.restAsWritten(t as ObjectType);
      const elements = tupleElements(fields.clone());
      let items: string[] = [];
      for (let i: usize = 0; i < elements.length; i++)
        items.push(
          schemaOf(
            typing,
            elements[i]!,
            components,
            required !== undefined && i >= required,
            bounds,
          ),
        );
      // JSON Schema has no items after the rest's, so they are among what the rest may hold.
      const tail = tupleTail(fields);
      const least =
        (required !== undefined ? required : items.length) + tail.length;
      const after =
        rest !== undefined && tail.length > 0
          ? `{"anyOf":[${[rest, ...tail].map((u) => schemaOf(typing, u, components, false, bounds)).join(",")}]}`
          : rest !== undefined
            ? schemaOf(typing, rest, components, false, bounds)
            : "false";
      return `{"type":"array","prefixItems":[${items.join(",")}],"minItems":${least},"items":${after}}`;
    }
    case "variant": {
      // A data enum's member is its name alone, or an object of its name and what it holds.
      const fields = typing.fieldsAsWritten(t as VariantType);
      if (fields.length === 0) return `{"const":${JSON.stringify(r.member)}}`;
      let held: string[] = [];
      for (const f of fields)
        held.push(schemaOf(typing, f.type, components, false, bounds));
      const value =
        held.length === 1
          ? held[0]!
          : `{"type":"array","prefixItems":[${held.join(",")}],"minItems":${held.length},"items":false}`;
      return `{"type":"object","properties":{${member(r.member, value)}},"required":[${JSON.stringify(r.member)}]}`;
    }
    default:
      return "{}";
  }
}

// Each mount path reaching `router`, giving its full prefix and the chain of routers from
// outermost to innermost so middleware attached to any ancestor applies to the route.
function mountChainsOf(
  router: LocalId,
  mounts: Ref<Route[]>,
  depth: usize,
): { prefix: string; routers: LocalId[] }[] | undefined {
  let out: { prefix: string; routers: LocalId[] }[] = [];
  let mounted = false;
  for (const m of mounts) {
    if (m.child !== router) continue;
    mounted = true;
    if (m.router === undefined || m.path === undefined || depth > 16)
      return undefined;
    const outer = mountChainsOf(m.router!, mounts, depth + 1);
    if (outer === undefined) return undefined;
    for (const c of outer) {
      let routers = c.routers.slice();
      routers.push(router);
      out.push({ prefix: `${c.prefix}/${m.path!}`, routers });
    }
  }
  return mounted ? out : [{ prefix: "", routers: [router] }];
}

// The prefixes a router's routes are served under: none of its own for a router mounted nowhere,
// and nothing for one mounted where the table can't follow.
// ponytail: a mount is taken to hold every route of its router, though std's holds only those
// added before it; compare the calls' order if a program adds routes after mounting.
export function prefixesOf(
  router: LocalId,
  mounts: Ref<Route[]>,
  depth: usize,
): string[] | undefined {
  const chains = mountChainsOf(router, mounts, depth);
  if (chains === undefined) return undefined;
  let out: string[] = [];
  for (const c of chains!) out.push(c.prefix);
  return out;
}

// A route's request body: JSON, and a form too when the body's type is fields a form gives.
function requestBody(
  typing: Ref<Typing>,
  body: Type,
  components: Mut<Map<string, string>>,
): string {
  const schema = `{"schema":${schemaOf(typing, body, components)}}`;
  let content = [member("application/json", schema)];
  if (formShape(typing, body) !== undefined) {
    content.push(member("application/x-www-form-urlencoded", schema));
    content.push(member("multipart/form-data", schema));
  }
  return `{"required":true,"content":{${content.join(",")}}}`;
}

// Registers a security scheme in `schemes` under a deterministic, collision-free name and returns
// the chosen name. Two entries with the same definition share one scheme name.
function registerScheme(
  schemes: Mut<Map<string, string>>,
  baseName: string,
  def: string,
): string {
  const existing = schemes.get(baseName);
  if (existing === undefined) {
    schemes.set(baseName, def);
    return baseName;
  }
  if (existing! === def) return baseName;
  let i: usize = 2;
  while (true) {
    const candidate = `${baseName}${i}`;
    const held = schemes.get(candidate);
    if (held === undefined) {
      schemes.set(candidate, def);
      return candidate;
    }
    if (held! === def) return candidate;
    i++;
  }
}

// Security definition and default scheme name for a single auth entry.
function schemeFor(
  a: Ref<RouterAuth>,
): { base: string; def: string } | undefined {
  switch (a.kind) {
    case "bearer":
      return {
        base: a.scheme ?? "bearerAuth",
        def: `{"type":"http","scheme":"bearer"}`,
      };
    case "basic":
      return {
        base: a.scheme ?? "basicAuth",
        def: `{"type":"http","scheme":"basic"}`,
      };
    case "apiKeyHeader": {
      const name = a.name ?? "X-API-Key";
      return {
        base: a.scheme ?? "apiKeyAuth",
        def: `{"type":"apiKey","in":"header","name":${JSON.stringify(name)}}`,
      };
    }
    case "apiKeyQuery": {
      const name = a.name ?? "api_key";
      return {
        base: a.scheme ?? "apiKeyQuery",
        def: `{"type":"apiKey","in":"query","name":${JSON.stringify(name)}}`,
      };
    }
    case "session": {
      const name = a.name ?? "sid";
      return {
        base: a.scheme ?? "sessionAuth",
        def: `{"type":"apiKey","in":"cookie","name":${JSON.stringify(name)}}`,
      };
    }
    default:
      return undefined;
  }
}

// Resolves the OpenAPI `security` array JSON, whether the operation can answer 401/403, and
// whether any unmarked opaque middleware sits in front of `routers`.
function resolveAuth(
  routers: Ref<LocalId[]>,
  authByRouter: Ref<Map<LocalId, RouterAuth[][]>>,
  securitySchemes: Mut<Map<string, string>>,
): { security: string | undefined; protected: boolean; opaque: boolean } {
  let groups: string[][] = [];
  let isProtected = false;
  let opaque = false;
  for (const r of routers) {
    const calls = authByRouter.get(r);
    if (calls === undefined) continue;
    for (const callEntries of calls!) {
      let alternatives: string[] = [];
      for (const entry of callEntries) {
        if (entry.kind === "opaque") {
          opaque = true;
          continue;
        }
        if (entry.kind === "none") continue;
        if (entry.kind === "authz") {
          isProtected = true;
          continue;
        }
        const made = schemeFor(entry);
        if (made === undefined) continue;
        isProtected = true;
        const name = registerScheme(securitySchemes, made!.base, made!.def);
        if (!alternatives.includes(name)) alternatives.push(name);
      }
      if (alternatives.length > 0) groups.push(alternatives);
    }
  }
  if (groups.length === 0)
    return { security: undefined, protected: isProtected, opaque };
  // Build the Cartesian product of stacked middleware groups so a single `apiKeyAuth` with both
  // header and query becomes OR alternatives while stacked auth middlewares become AND objects.
  let combos: string[][] = [[]];
  for (const g of groups) {
    let next: string[][] = [];
    for (const c of combos) {
      for (const alt of g) {
        let merged = c.slice();
        if (!merged.includes(alt)) merged.push(alt);
        next.push(merged);
      }
    }
    combos = next;
  }
  let reqs: string[] = [];
  let seen = new Set<string>();
  for (const combo of combos) {
    let names = combo.slice();
    names.sort();
    let entries: string[] = [];
    for (const n of names) entries.push(member(n, "[]"));
    const obj = `{${entries.join(",")}}`;
    if (!seen.has(obj)) {
      seen.add(obj);
      reqs.push(obj);
    }
  }
  return {
    security: `[${reqs.join(",")}]`,
    protected: isProtected,
    opaque,
  };
}

const VALIDATION_ISSUE_SCHEMA = `{"type":"object","properties":{"expected":{"type":"string"},"message":{"type":"string"},"path":{"type":"string"}},"required":["expected","message","path"]}`;
const PROBLEM_DETAILS_SCHEMA = `{"type":"object","properties":{"detail":{"type":"string"},"errors":{"type":"array","items":{"$ref":"#/components/schemas/ValidationIssue"}},"status":{"type":"integer"},"title":{"type":"string"},"truncated":{"type":"boolean"},"type":{"type":"string"}},"required":["detail","status","title","type"]}`;

function problemDetailsRef(components: Mut<Map<string, string>>): string {
  if (!components.has("ValidationIssue"))
    components.set("ValidationIssue", VALIDATION_ISSUE_SCHEMA);
  if (!components.has("ProblemDetails"))
    components.set("ProblemDetails", PROBLEM_DETAILS_SCHEMA);
  return `{"$ref":"#/components/schemas/ProblemDetails"}`;
}

type StatusMedia = { media: string; schema: string };
type StatusEntry = {
  status: i64;
  description: string;
  content: StatusMedia[];
};

function addStatusEntry(
  entries: Mut<StatusEntry[]>,
  status: i64,
  media: string | undefined,
  schema: string | undefined,
): void {
  let idx: i64 = -1;
  for (let i: usize = 0; i < entries.length; i++) {
    if (entries[i]!.status === status) {
      idx = i as i64;
      break;
    }
  }
  if (idx < 0) {
    let content: StatusMedia[] = [];
    if (media !== undefined && schema !== undefined)
      content.push({ media: media!, schema: schema! });
    entries.push({ status, description: statusDescription(status), content });
    return;
  }
  if (media === undefined || schema === undefined) return;
  let existing: Mut<StatusEntry> = entries[idx as usize]!;
  for (let j: usize = 0; j < existing.content.length; j++) {
    if (existing.content[j]!.media === media!) {
      if (existing.content[j]!.schema !== schema!)
        existing.content[j]!.schema =
          `{"anyOf":[${existing.content[j]!.schema},${schema!}]}`;
      return;
    }
  }
  existing.content.push({ media: media!, schema: schema! });
}

function jsonSchemaForTypes(
  typing: Ref<Typing>,
  types: Ref<Type[]>,
  components: Mut<Map<string, string>>,
): string {
  let schemas: string[] = [];
  for (const t of types) {
    const s = schemaOf(typing, t, components);
    if (!schemas.includes(s)) schemas.push(s);
  }
  if (schemas.length === 0) return "{}";
  if (schemas.length === 1) return schemas[0]!;
  return `{"anyOf":[${schemas.join(",")}]}`;
}

function addAnalyzedResponse(
  typing: Ref<Typing>,
  entries: Mut<StatusEntry[]>,
  r: Ref<RouteResponse>,
  components: Mut<Map<string, string>>,
): void {
  if (r.kind === "empty") {
    addStatusEntry(entries, r.status, undefined, undefined);
  } else if (r.kind === "text") {
    addStatusEntry(entries, r.status, "text/plain", `{"type":"string"}`);
  } else {
    addStatusEntry(
      entries,
      r.status,
      "application/json",
      jsonSchemaForTypes(typing, r.types, components),
    );
  }
}

// One route's operation: its security requirements, path parameters, the body it reads and what
// it answers with.
function operationOf(
  tables: Ref<Tables>,
  typing: Ref<Typing>,
  route: Ref<Route>,
  params: Ref<string[]>,
  components: Mut<Map<string, string>>,
  security: string | undefined,
  isProtected: boolean,
): string {
  let parts: string[] = [];
  if (security !== undefined) parts.push(member("security", security!));
  if (params.length > 0) {
    let named: string[] = [];
    for (const p of params)
      named.push(
        `{"name":${JSON.stringify(p)},"in":"path","required":true,"schema":{"type":"string"}}`,
      );
    parts.push(member("parameters", `[${named.join(",")}]`));
  }
  if (route.body !== undefined)
    parts.push(
      member("requestBody", requestBody(typing, route.body!, components)),
    );
  const analyzed = analyzeRouteResponses(tables, route);
  let entries: StatusEntry[] = [];
  let hasDefault = false;
  if (route.response === undefined) {
    for (const r of analyzed.byStatus)
      addAnalyzedResponse(typing, entries, r, components);
    if (analyzed.hasUnknown || analyzed.byStatus.length === 0)
      hasDefault = true;
  } else if (route.response === "void") {
    addStatusEntry(entries, 204, undefined, undefined);
    for (const r of analyzed.byStatus)
      addAnalyzedResponse(typing, entries, r, components);
  } else {
    addStatusEntry(
      entries,
      200,
      "application/json",
      schemaOf(typing, route.response!, components),
    );
    for (const r of analyzed.byStatus)
      addAnalyzedResponse(typing, entries, r, components);
  }
  if (route.body !== undefined)
    addStatusEntry(
      entries,
      400,
      "application/problem+json",
      problemDetailsRef(components),
    );
  if (isProtected) {
    addStatusEntry(entries, 401, "text/plain", `{"type":"string"}`);
    addStatusEntry(entries, 403, "text/plain", `{"type":"string"}`);
  }
  if (route.body !== undefined)
    addStatusEntry(
      entries,
      415,
      "application/problem+json",
      problemDetailsRef(components),
    );
  entries.sort((a, b) =>
    a.status < b.status ? -1 : a.status > b.status ? 1 : 0,
  );
  let responses: string[] = [];
  for (const e of entries) {
    if (e.content.length === 0) {
      responses.push(
        member(
          `${e.status}`,
          `{"description":${JSON.stringify(e.description)}}`,
        ),
      );
    } else {
      let media = e.content.slice();
      media.sort((a, b) =>
        a.media < b.media ? -1 : a.media > b.media ? 1 : 0,
      );
      let contentParts: string[] = [];
      for (const m of media)
        contentParts.push(member(m.media, `{"schema":${m.schema}}`));
      responses.push(
        member(
          `${e.status}`,
          `{"description":${JSON.stringify(e.description)},"content":{${contentParts.join(",")}}}`,
        ),
      );
    }
  }
  if (hasDefault)
    responses.push(
      member("default", `{"description":"the handler's own response"}`),
    );
  parts.push(member("responses", `{${responses.join(",")}}`));
  return `{${parts.join(",")}}`;
}

// An operation a route stands for: its method in lower case, its path as OpenAPI writes it, the
// parameters the path names, the router mount chain from outermost to innermost, and its span.
export type Operation = {
  method: string;
  path: string;
  params: string[];
  route: Route;
  routers: LocalId[];
  start: usize;
  end: usize;
};

function knownRowsAt(
  rows: Ref<RouteRow[]>,
  start: usize,
  end: usize,
): { known: RouteRow[]; hasUnknown: boolean } {
  let known: RouteRow[] = [];
  let hasUnknown = false;
  for (const row of rows) {
    if (row.start !== start || row.end !== end) continue;
    if (row.unknown === true) hasUnknown = true;
    else known.push({ ...row });
  }
  return { known, hasUnknown };
}

// The operations of the routes `tables` holds, in the order their routes are written, a mounted
// router's under its prefix, the first route for a method and path standing for it as the first is
// the one that runs; and the routes left out. With `channels`, the typed WebSocket channels instead,
// which OpenAPI has no operation for.
export function operationsOf(
  tables: Ref<Tables>,
  channels = false,
): {
  operations: Operation[];
  left: LeftOut[];
} {
  let routes: { start: usize; end: usize; route: Route }[] = [];
  let mounts: Route[] = [];
  for (const [node, route] of [...tables.routes]) {
    if (route.mount) mounts.push({ ...route });
    else if ((route.channel === true) === channels)
      routes.push({ start: node.start, end: node.end, route: { ...route } });
  }
  routes.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  let operations: Operation[] = [];
  let taken = new Set<string>();
  let left: LeftOut[] = [];
  for (const r of routes) {
    const route: Ref<Route> = r.route;
    const method = route.method;
    const chains =
      route.router !== undefined
        ? mountChainsOf(route.router!, mounts, 0)
        : undefined;
    if (!channels) {
      const foundRows = knownRowsAt(tables.routeTable, r.start, r.end);
      const useResolved =
        foundRows.known.length > 0 &&
        (route.path === undefined ||
          method === undefined ||
          chains === undefined ||
          (chains!.length === 1 && chains![0]!.prefix === ""));
      if (useResolved) {
        const routers: LocalId[] =
          chains !== undefined && chains!.length === 1
            ? chains![0]!.routers.slice()
            : route.router !== undefined
              ? [route.router!]
              : [];
        for (const row of foundRows.known) {
          if (
            row.method !== "ALL" &&
            !OPERATIONS.includes(row.method.toLowerCase())
          ) {
            left.push({
              start: r.start,
              end: r.end,
              reason: "Operation",
              args: [row.method],
            });
            continue;
          }
          const methods =
            row.method === "ALL" ? EVERY.slice() : [row.method.toLowerCase()];
          const at = templated(row.path);
          for (const m of methods) {
            const key = `${m} ${at.path}`;
            if (taken.has(key)) continue;
            taken.add(key);
            operations.push({
              method: m,
              path: at.path,
              params: at.params.clone(),
              route: { ...route, method: row.method, path: row.path },
              routers: routers.slice(),
              start: r.start,
              end: r.end,
            });
          }
        }
        if (foundRows.hasUnknown)
          left.push({ start: r.start, end: r.end, reason: "Path", args: [] });
        continue;
      }
    }
    const why =
      route.path === undefined
        ? "Path"
        : method === undefined
          ? "Method"
          : route.router === undefined
            ? "Router"
            : chains === undefined
              ? "Prefix"
              : method !== "ALL" && !OPERATIONS.includes(method.toLowerCase())
                ? "Operation"
                : undefined;
    if (why !== undefined) {
      let args: string[] = [];
      if (why === "Operation") args.push(method!);
      left.push({ start: r.start, end: r.end, reason: why, args });
    }
    if (why !== undefined || method === undefined || chains === undefined)
      continue;
    const methods = method === "ALL" ? EVERY.slice() : [method.toLowerCase()];
    for (const chain of chains!) {
      const at = templated(`${chain.prefix}/${route.path!}`);
      for (const m of methods) {
        const key = `${m} ${at.path}`;
        if (taken.has(key)) continue;
        taken.add(key);
        operations.push({
          method: m,
          path: at.path,
          params: at.params.clone(),
          route: { ...route },
          routers: chain.routers.slice(),
          start: r.start,
          end: r.end,
        });
      }
    }
  }
  return { operations, left };
}

// The title and version the document of the program at `file` carries: its package's name and
// version, or the file's name and 0.0.0 for a file in no package or one whose manifest doesn't read.
export function infoOf(file: string): { title: string; version: string } {
  const manifest = findManifest(dirname(resolve(file)));
  if (manifest !== undefined) {
    try {
      const pkg = loadManifest(manifest!);
      return { title: pkg.name, version: pkg.version };
    } catch (_e) {}
  }
  return { title: basename(file), version: "0.0.0" };
}

// Where a dev build of the program at `file` writes a test for a request whose handler panicked
// under serve: its package's root, then on a line of its own the entry's path from there, which
// the test imports `app` from. Empty when the entry, `src`, exports no `app`.
export function panicTestsPlace(file: string, src: string): string {
  if (!/export\s+(async\s+)?(function\s+app\s*[(<]|const\s+app\b)/.test(src))
    return "";
  const entry = resolve(file);
  const manifest = findManifest(dirname(entry));
  const root = manifest !== undefined ? dirname(manifest!) : dirname(entry);
  return root + "\n" + relative(root, entry).replaceAll("\\", "/");
}

// The document of the routes `tables` holds, as compact JSON, the routes it leaves out, and the
// routes sitting behind unmarked opaque middleware: its paths in the order their routes are first
// written.
export function openapiOf(
  tables: Ref<Tables>,
  title: string,
  version: string,
): { document: string; left: LeftOut[]; opaque: OpaqueMiddleware[] } {
  const typing: Ref<Typing> = tables.typing;
  const found = operationsOf(tables);
  // Group recorded `router.use(...)` entries by router in source order.
  let authCalls: { start: usize; entries: RouterAuth[] }[] = [];
  for (const [_id, entries] of tables.routerAuth) {
    if (entries.length === 0) continue;
    let copy: RouterAuth[] = [];
    for (const e of entries) copy.push({ ...e });
    authCalls.push({ start: entries[0]!.start, entries: copy });
  }
  authCalls.sort((a, b) =>
    a.start < b.start ? -1 : a.start > b.start ? 1 : 0,
  );
  let authByRouter = new Map<LocalId, RouterAuth[][]>();
  for (const call of authCalls) {
    const router = call.entries[0]!.router;
    let list = authByRouter.get(router);
    if (list === undefined) authByRouter.set(router, [call.entries.clone()]);
    else {
      list!.push(call.entries.clone());
      authByRouter.set(router, list!);
    }
  }
  let paths: string[] = [];
  let components = new Map<string, string>();
  let securitySchemes = new Map<string, string>();
  let opaque: OpaqueMiddleware[] = [];
  let opaqueSeen = new Set<string>();
  let texts: string[] = [];
  for (const o of found.operations) {
    if (!paths.includes(o.path)) paths.push(o.path);
    const auth = resolveAuth(o.routers, authByRouter, securitySchemes);
    if (auth.opaque) {
      const key = `${o.method} ${o.path}`;
      if (!opaqueSeen.has(key)) {
        opaqueSeen.add(key);
        opaque.push({
          start: o.start,
          end: o.end,
          method: o.method,
          path: o.path,
        });
      }
    }
    texts.push(
      member(
        o.method,
        operationOf(
          tables,
          typing,
          o.route,
          o.params,
          components,
          auth.security,
          auth.protected,
        ),
      ),
    );
  }
  let items: string[] = [];
  for (const path of paths) {
    let own: string[] = [];
    for (let i: usize = 0; i < texts.length; i++)
      if (found.operations[i]!.path === path) own.push(texts[i]!);
    items.push(member(path, `{${own.join(",")}}`));
  }
  let top = [
    member("openapi", `"3.1.0"`),
    member(
      "info",
      `{${member("title", JSON.stringify(title))},${member("version", JSON.stringify(version))}}`,
    ),
    member("paths", `{${items.join(",")}}`),
  ];
  let componentParts: string[] = [];
  if (components.size > 0) {
    let names = [...components.keys()];
    names.sort();
    let schemas: string[] = [];
    for (const n of names) schemas.push(member(n, components.get(n)!));
    componentParts.push(member("schemas", `{${schemas.join(",")}}`));
  }
  if (securitySchemes.size > 0) {
    let names = [...securitySchemes.keys()];
    names.sort();
    let schemes: string[] = [];
    for (const n of names) schemes.push(member(n, securitySchemes.get(n)!));
    componentParts.push(member("securitySchemes", `{${schemes.join(",")}}`));
  }
  if (componentParts.length > 0)
    top.push(member("components", `{${componentParts.join(",")}}`));
  return { document: `{${top.join(",")}}`, left: found.left, opaque };
}

// A standalone JSON Schema 2020-12 document for `t`, titled `title`, as compact JSON: the types
// `schemaOf` keeps by name go under `$defs`, in name order.
export function jsonSchemaOf(
  typing: Ref<Typing>,
  t: Type,
  title?: string,
  bounds = false,
): string {
  let components = new Map<string, string>();
  const root = inDefs(schemaOf(typing, t, components, false, bounds));
  let top = [
    member("$schema", `"https://json-schema.org/draft/2020-12/schema"`),
  ];
  if (title !== undefined) top.push(member("title", JSON.stringify(title)));
  if (root !== "{}") top.push(root.slice(1, -1));
  if (components.size > 0) {
    let names = [...components.keys()];
    names.sort();
    let defs: string[] = [];
    for (const n of names) defs.push(member(n, inDefs(components.get(n)!)));
    top.push(member("$defs", `{${defs.join(",")}}`));
  }
  return `{${top.join(",")}}`;
}

// A JSON Schema document for `std:test`'s `fake<T>()`, including bounded integer ranges and
// refinement constraints so generated values always satisfy `T`.
export function fakeSchemaOf(typing: Ref<Typing>, t: Type): string {
  return jsonSchemaOf(typing, t, undefined, true);
}

// A tool's schema as std:mcp lists it: `jsonSchemaOf` with no title, whose root says it describes
// an object even when it only refers to an object under `$defs`, as a class's root and a recursive
// type's do, since MCP's inputSchema and outputSchema roots must say so.
export function toolSchemaOf(typing: Ref<Typing>, t: Type): string {
  const doc = jsonSchemaOf(typing, t);
  const schema = member(
    "$schema",
    `"https://json-schema.org/draft/2020-12/schema"`,
  );
  const prefix = `{${schema},"$ref":"#/$defs/`;
  if (!doc.startsWith(prefix)) return doc;
  const name = doc.slice(
    prefix.length as i64,
    doc.indexOf(`"`, prefix.length as i64),
  );
  // ponytail: a property spelled as the definition's name could match first; parse the document if one does.
  if (
    doc.indexOf(
      `${member(name, "")}{"type":"object"`,
      doc.indexOf(`"$defs":`),
    ) < 0
  )
    return doc;
  return `{${schema},"type":"object"${doc.slice((schema.length + 1) as i64)}`;
}

// `schema`'s references pointed at `$defs` rather than an OpenAPI document's components. An
// unescaped `{"$ref":"` only begins a reference: inside a JSON string its quotes are escaped.
function inDefs(schema: string): string {
  return schema.replaceAll(
    `{"$ref":"#/components/schemas/`,
    `{"$ref":"#/$defs/`,
  );
}
