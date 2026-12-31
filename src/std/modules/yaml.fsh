// std:yaml: YAML 1.2 read into a typed value and written back in block style.
// The parser is fishc's own (src/yaml.fsh), whose source comes before this in the module.

// A string YAML reads back as the same string without quotes.
function __yamlPlain(s: string): boolean {
  return (
    /^[A-Za-z_][A-Za-z0-9_./-]*$/.test(s) &&
    !/^(true|false|null|yes|no|on|off|y|n)$/i.test(s)
  );
}

function __yamlScalar(v: Ref<Json>): string {
  if (v === null) return "null";
  if (typeof v === "boolean") return v ? "true" : "false";
  if (typeof v === "number") return String(v);
  if (typeof v === "string") return __yamlPlain(v) ? v : JSON.stringify(v);
  if (Array.isArray(v)) return "[]";
  if (v instanceof Map) return "{}";
  return "null";
}

function __yamlNested(v: Ref<Json>): boolean {
  if (Array.isArray(v)) return v.length > 0;
  if (v instanceof Map) return v.size > 0;
  return false;
}

// Block-style YAML, each line indented by `indent`, matching `fishc eval --format yaml`.
function __yamlLines(v: Ref<Json>, indent: string): string[] {
  let out: string[] = [];
  const inner = `${indent}  `;
  if (v instanceof Map && v.size > 0) {
    for (const [k, x] of v.entries()) {
      const key = __yamlPlain(k) ? k : JSON.stringify(k);
      if (!__yamlNested(x)) out.push(`${indent}${key}: ${__yamlScalar(x)}`);
      else {
        out.push(`${indent}${key}:`);
        for (const line of __yamlLines(x, inner)) out.push(line);
      }
    }
  } else if (Array.isArray(v) && v.length > 0) {
    for (const x of v) {
      if (!__yamlNested(x)) {
        out.push(`${indent}- ${__yamlScalar(x)}`);
        continue;
      }
      const lines = __yamlLines(x, inner);
      out.push(`${indent}- ${lines[0]!.slice(inner.length as i64)}`);
      for (let i: usize = 1; i < lines.length; i++) out.push(lines[i]!);
    }
  } else out.push(`${indent}${__yamlScalar(v)}`);
  return out;
}

// Read a single YAML document into T.
export function parse<T>(text: string): T throws YamlError {
  const doc = parseYaml(text);
  try {
    return JSON.parse<T>(JSON.stringify(doc));
  } catch (e) {
    throw new YamlError(e.message, 0);
  }
}

// Read all YAML documents in a stream into T[].
export function parseAll<T>(text: string): T[] throws YamlError {
  const docs = parseYamlAll(text);
  let out: T[] = [];
  for (const doc of docs) {
    try {
      out.push(JSON.parse<T>(JSON.stringify(doc)));
    } catch (e) {
      throw new YamlError(e.message, 0);
    }
  }
  return out;
}

// Format a value as block-style YAML.
export function stringify<T>(value: Ref<T>): string {
  try {
    const json: Json = JSON.parse(JSON.stringify(value));
    return `${__yamlLines(json, "").join("\n")}\n`;
  } catch (_e) {
    return "null\n";
  }
}

// Format multiple values as a multi-document YAML stream.
export function stringifyAll<T>(docs: Ref<T[]>): string {
  if (docs.length === 0) return "";
  let parts: string[] = [];
  for (const doc of docs) parts.push(stringify(doc));
  return parts.join("---\n");
}
