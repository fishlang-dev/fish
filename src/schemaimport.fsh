// `fishc schema import`: a JSON Schema (Draft 7 or 2020-12) turned into exported Fish type
// declarations, reusing the schema-to-type conversion in `apiclient.fsh` and refusing `oneOf`,
// `patternProperties`, and unrepresentable `$ref` cycles with the JSON pointer path and reason.
import { member } from "./breaking.fsh";
import {
  docComment,
  KEYWORDS,
  pointerAt,
  safe,
  TAKEN,
  text,
  Types,
} from "./apiclient.fsh";

const ROOT_KEYWORDS = [
  "$ref",
  "type",
  "properties",
  "additionalProperties",
  "items",
  "prefixItems",
  "enum",
  "const",
  "anyOf",
  "allOf",
  "oneOf",
  "patternProperties",
];

function escapePointer(segment: string): string {
  return segment.replaceAll("~", "~0").replaceAll("/", "~1");
}

function oneLine(s: string): string {
  return s.replace(/\s+/g, " ").trim();
}

// A PascalCase Fish identifier derived from a title or filename stem; empty when none can be made.
function pascalName(raw: string): string {
  let out = "";
  for (const word of raw.split(/[^A-Za-z0-9$]+/)) {
    if (word === "") continue;
    out += word.charAt(0).toUpperCase() + word.slice(1);
  }
  if (out === "") return "";
  return /^[0-9]/.test(out) ? `_${out}` : out;
}

function stemOf(from: string): string {
  const slash = Math.max(from.lastIndexOf("/"), from.lastIndexOf("\\"));
  const base = slash >= 0 ? from.slice(slash + 1) : from;
  if (/\.schema\.json$/i.test(base)) return base.slice(0, -12);
  if (/\.json$/i.test(base)) return base.slice(0, -5);
  return base;
}

function validTypeName(name: string): boolean {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name) && !KEYWORDS.has(name);
}

function reserveName(raw: string, used: Mut<Set<string>>): string {
  let id = safe(raw);
  if (TAKEN.has(id)) id = `${id}Schema`;
  while (used.has(id)) id = `${id}_`;
  used.add(id);
  return id;
}

function hasRootSchema(doc: Ref<Json>): boolean {
  for (const k of ROOT_KEYWORDS)
    if (member(doc, k) !== undefined) return true;
  return false;
}

// Whether `doc` is purely `{ "$ref": "..." }` (plus metadata / `$defs` / `definitions`).
function isPureRef(doc: Ref<Json>): string | undefined {
  const ref = text(member(doc, "$ref"));
  if (ref === "") return undefined;
  for (const k of ROOT_KEYWORDS)
    if (k !== "$ref" && member(doc, k) !== undefined) return undefined;
  return ref;
}

// Validates a schema node for unsupported constructs (`oneOf`, `patternProperties`, external or
// unresolved `$ref`) and unrepresentable `$ref` cycles.
//
// `unguarded` holds the chain of named JSON pointers reached without crossing an object property,
// array item, tuple element, or `additionalProperties` map: a cycle within `unguarded` produces a
// circular type alias (or infinite `allOf` merge) that Fish rejects with E0113.
// `inlining` holds the chain of unnamed local JSON pointers currently being expanded inline: any
// cycle within `inlining` expands infinitely because the target has no Fish type name.
function checkNode(
  doc: Ref<Json>,
  node: Ref<Json>,
  path: string,
  named: Ref<Set<string>>,
  unguarded: Ref<string[]>,
  inlining: Ref<string[]>,
  unguardedOnly: boolean,
): string | undefined {
  if (!(node instanceof Map)) return undefined;
  if (member(node, "oneOf") !== undefined)
    return `at ${path}: 'oneOf' is not supported because exclusive-exactly-one validation has no clean Fish union type; use 'anyOf' if a union is intended`;
  if (member(node, "patternProperties") !== undefined)
    return `at ${path}: 'patternProperties' is not supported because regex-keyed maps have no clean Fish type; use 'additionalProperties' for a uniform Map<string, T> or explicit 'properties'`;
  const ref = text(member(node, "$ref"));
  if (ref !== "") {
    if (ref !== "#" && !ref.startsWith("#/"))
      return `at ${path}: external '$ref' '${ref}' is not supported; inline the schema or move it into '$defs'`;
    const target = pointerAt(doc, ref);
    if (target === undefined)
      return `at ${path}: '$ref' '${ref}' does not resolve to a schema in this document`;
    if (named.has(ref)) {
      const at = unguarded.indexOf(ref);
      if (at >= 0) {
        const cycle = unguarded.slice(at).concat([ref]).join(" -> ");
        return `at ${path}: circular '$ref' cycle (${cycle}) has no clean Fish type; break the cycle through an object property, array, or map`;
      }
      if (unguarded.length > 0) {
        const next = unguarded.concat([ref]);
        const problem = checkNode(
          doc,
          target!,
          ref,
          named,
          next,
          inlining,
          true,
        );
        if (problem !== undefined) return problem;
      }
    } else {
      const at = inlining.indexOf(ref);
      if (at >= 0) {
        const cycle = inlining.slice(at).concat([ref]).join(" -> ");
        return `at ${path}: circular '$ref' cycle (${cycle}) through an unnamed schema has no clean Fish type; move the recursive schema into '$defs'`;
      }
      const nextInline = inlining.concat([ref]);
      const problem = checkNode(
        doc,
        target!,
        ref,
        named,
        unguarded,
        nextInline,
        unguardedOnly,
      );
      if (problem !== undefined) return problem;
    }
    return undefined;
  }
  const all = member(node, "allOf");
  if (all !== undefined && Array.isArray(all)) {
    for (let i: usize = 0; i < all.length; i++) {
      const problem = checkNode(
        doc,
        all[i]!,
        `${path}/allOf/${i}`,
        named,
        unguarded,
        inlining,
        unguardedOnly,
      );
      if (problem !== undefined) return problem;
    }
  }
  const any = member(node, "anyOf");
  if (any !== undefined && Array.isArray(any)) {
    for (let i: usize = 0; i < any.length; i++) {
      const problem = checkNode(
        doc,
        any[i]!,
        `${path}/anyOf/${i}`,
        named,
        unguarded,
        inlining,
        unguardedOnly,
      );
      if (problem !== undefined) return problem;
    }
  }
  if (unguardedOnly) return undefined;
  const properties = member(node, "properties");
  if (properties !== undefined && properties instanceof Map) {
    for (const [name, prop] of properties) {
      const problem = checkNode(
        doc,
        prop,
        `${path}/properties/${escapePointer(name)}`,
        named,
        [],
        inlining,
        false,
      );
      if (problem !== undefined) return problem;
    }
  }
  const rest = member(node, "additionalProperties");
  if (rest !== undefined && rest instanceof Map) {
    const problem = checkNode(
      doc,
      rest,
      `${path}/additionalProperties`,
      named,
      [],
      inlining,
      false,
    );
    if (problem !== undefined) return problem;
  }
  const items = member(node, "items");
  if (items !== undefined) {
    if (Array.isArray(items)) {
      for (let i: usize = 0; i < items.length; i++) {
        const problem = checkNode(
          doc,
          items[i]!,
          `${path}/items/${i}`,
          named,
          [],
          inlining,
          false,
        );
        if (problem !== undefined) return problem;
      }
    } else if (items instanceof Map) {
      const problem = checkNode(
        doc,
        items,
        `${path}/items`,
        named,
        [],
        inlining,
        false,
      );
      if (problem !== undefined) return problem;
    }
  }
  const prefixed = member(node, "prefixItems");
  if (prefixed !== undefined && Array.isArray(prefixed)) {
    for (let i: usize = 0; i < prefixed.length; i++) {
      const problem = checkNode(
        doc,
        prefixed[i]!,
        `${path}/prefixItems/${i}`,
        named,
        [],
        inlining,
        false,
      );
      if (problem !== undefined) return problem;
    }
  }
  return undefined;
}

type NamedDef = { pointer: string; name: string; schema: Json };

// Fish type declarations for the JSON Schema `doc`, read from `from`, or why it is refused.
export function schemaImportSource(
  doc: Json,
  from: string,
  explicitName?: string,
): { source: string } | { problem: string } {
  if (!(doc instanceof Map))
    return { problem: "isn't a JSON Schema: it isn't a JSON object" };
  if (explicitName !== undefined && !validTypeName(explicitName!))
    return {
      problem: `'--name' takes a valid Fish type name, not '${explicitName!}'`,
    };

  let defs: NamedDef[] = [];
  let defPointers = new Map<string, string>();
  let used = new Set<string>();

  const title = text(member(doc, "title")).trim();
  const derivedRoot = (() => {
    if (explicitName !== undefined) return explicitName!;
    const fromTitle = title !== "" ? pascalName(title) : "";
    if (fromTitle !== "") {
      let id = fromTitle;
      if (TAKEN.has(id)) id = `${id}Schema`;
      if (KEYWORDS.has(id)) id = `${id}_`;
      return id;
    }
    const fromFile = pascalName(stemOf(from));
    if (fromFile !== "") {
      let id = fromFile;
      if (TAKEN.has(id)) id = `${id}Schema`;
      if (KEYWORDS.has(id)) id = `${id}_`;
      return id;
    }
    return "Root";
  })();

  // Collect `$defs` (Draft 2020-12) and `definitions` (Draft 7).
  const collectDefs = (section: string): void => {
    const bag = member(doc, section);
    if (bag === undefined || !(bag instanceof Map)) return;
    for (const [k, s] of bag) {
      const ptr = `#/${section}/${escapePointer(k)}`;
      defs.push({ pointer: ptr, name: k, schema: s.clone() });
    }
  };
  collectDefs("$defs");
  collectDefs("definitions");

  const pureRef = isPureRef(doc);
  const rootHasBody = hasRootSchema(doc);
  // Emit a root type when the root has schema keywords, when `--name` was given, or when there are
  // no definitions at all. Skip a redundant alias when root is purely `$ref` to a definition with
  // the same name and no explicit `--name` was requested.
  let emitRoot = explicitName !== undefined || rootHasBody || defs.length === 0;
  if (
    emitRoot &&
    explicitName === undefined &&
    pureRef !== undefined &&
    defs.some((d) => d.pointer === pureRef! && safe(d.name) === derivedRoot)
  )
    emitRoot = false;

  let types = new Types(doc.clone());
  types.docs = true;
  let namedPointers = new Set<string>();

  if (emitRoot) {
    used.add(derivedRoot);
    types.refs.set("#", derivedRoot);
    namedPointers.add("#");
  }
  for (const d of defs) {
    const id = reserveName(d.name, used);
    defPointers.set(d.pointer, id);
    types.refs.set(d.pointer, id);
    namedPointers.add(d.pointer);
  }

  // Validate root and every definition before emitting anything.
  if (rootHasBody || emitRoot) {
    const problem = checkNode(
      doc,
      doc,
      "#",
      namedPointers,
      emitRoot ? ["#"] : [],
      [],
      false,
    );
    if (problem !== undefined) return { problem };
  }
  for (const d of defs) {
    const problem = checkNode(
      doc,
      d.schema,
      d.pointer,
      namedPointers,
      [d.pointer],
      [],
      false,
    );
    if (problem !== undefined) return { problem };
  }

  let blocks: string[] = [];
  for (const d of defs) {
    const id = defPointers.get(d.pointer)!;
    const desc = text(member(d.schema, "description")).trim();
    const prefix = desc !== "" ? `${docComment(desc)}\n` : "";
    blocks.push(`${prefix}export type ${id} = ${types.of(d.schema, 0)};\n`);
  }
  if (emitRoot) {
    const desc = text(member(doc, "description")).trim();
    const prefix = desc !== "" ? `${docComment(desc)}\n` : "";
    blocks.push(`${prefix}export type ${derivedRoot} = ${types.of(doc, 0)};\n`);
  }

  const heading = `// Types from ${oneLine(from)}, as \`fishc schema import ${oneLine(from)}\` wrote them.\n`;
  return { source: `${heading}\n${blocks.join("\n")}` };
}
