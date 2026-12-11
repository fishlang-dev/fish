// `fishc trace-to-test`: an exported OTLP trace turned into `test()` blocks, one per request a
// server span recorded, each replaying the request through `testClient` with spans kept in memory
// and asserting the status, the span tree and the database queries the trace holds.
import { dig, member } from "./breaking.fsh";

// A span as the file gives it: its start as a decimal string of nanoseconds, and each attribute's
// value as text.
type TracedSpan = {
  id: string;
  parent: string;
  name: string;
  kind: i64;
  start: string;
  attributes: Map<string, string>;
};

// A request to replay: its target path with any query, its headers, its body ("" for none), the
// status it got, and the tree and queries std:trace's spanTree and dbQueries give for its spans.
export type Replay = {
  method: string;
  path: string;
  headers: [string, string][];
  body: string;
  status: string;
  tree: string;
  queries: string[];
};

function text(v: Ref<Json> | undefined): string {
  if (v === undefined) return "";
  if (typeof v === "string") return `${v}`;
  if (typeof v === "number") return String(v);
  if (typeof v === "boolean") return v ? "true" : "false";
  return "";
}

// An OTLP AnyValue as text: an array gives its first value, as a header attribute holds its values.
function valueText(v: Ref<Json> | undefined): string {
  if (v === undefined) return "";
  for (const key of ["stringValue", "intValue", "boolValue", "doubleValue"]) {
    const x = member(v, key);
    if (x !== undefined) return text(x);
  }
  const values = dig(v, "arrayValue values");
  if (values !== undefined && Array.isArray(values) && values.length > 0)
    return valueText(values[0]);
  return "";
}

// OTLP's kind, written as its number or, by some exporters, its enum name.
function kindOf(v: Ref<Json> | undefined): i64 {
  const k = text(v);
  const names = [
    "SPAN_KIND_UNSPECIFIED",
    "SPAN_KIND_INTERNAL",
    "SPAN_KIND_SERVER",
    "SPAN_KIND_CLIENT",
    "SPAN_KIND_PRODUCER",
    "SPAN_KIND_CONSUMER",
  ];
  const named = names.indexOf(k);
  if (named >= 0) return named;
  return /^[0-9]$/.test(k) ? (k.charCodeAt(0) as i64) - 48 : 0;
}

function spansOf(doc: Ref<Json>): TracedSpan[] {
  let out: TracedSpan[] = [];
  const resources = member(doc, "resourceSpans");
  if (resources === undefined || !Array.isArray(resources)) return out;
  for (const r of resources) {
    for (const scopes of [
      member(r, "scopeSpans"),
      member(r, "instrumentationLibrarySpans"),
    ]) {
      if (scopes === undefined || !Array.isArray(scopes)) continue;
      for (const scope of scopes) {
        const spans = member(scope, "spans");
        if (spans === undefined || !Array.isArray(spans)) continue;
        for (const s of spans) {
          let attributes = new Map<string, string>();
          const list = member(s, "attributes");
          if (list !== undefined && Array.isArray(list))
            for (const a of list)
              attributes.set(
                text(member(a, "key")),
                valueText(member(a, "value")),
              );
          out.push({
            id: text(member(s, "spanId")),
            parent: text(member(s, "parentSpanId")),
            name: text(member(s, "name")),
            kind: kindOf(member(s, "kind")),
            start: text(member(s, "startTimeUnixNano")).padStart(24, "0"),
            attributes: attributes,
          });
        }
      }
    }
  }
  out.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  return out;
}

// The span at `at` and those under it as std:trace's spanTree writes them.
function treeLines(spans: Ref<TracedSpan[]>, at: usize, depth: usize): string {
  let out = "  ".repeat(depth) + spans[at].name + "\n";
  for (let j: usize = 0; j < spans.length; j++)
    if (spans[j].parent === spans[at].id) out += treeLines(spans, j, depth + 1);
  return out;
}

// The spans under the one at `at`, itself included, in the order they started.
function subtree(spans: Ref<TracedSpan[]>, at: usize): usize[] {
  let inside: usize[] = [at];
  for (let j: usize = 0; j < spans.length; j++) {
    let p = spans[j].parent.clone();
    // A file whose parents loop climbs no further than it has spans.
    for (let hops: usize = 0; p !== "" && p !== spans[at].id; hops++) {
      const up = spans.findIndex((s) => s.id === p);
      p =
        up < 0 || hops >= spans.length ? "" : spans[up as usize].parent.clone();
    }
    if (p !== "" && j !== at) inside.push(j);
  }
  inside.sort((a, b) => (a < b ? -1 : 1));
  return inside;
}

// The target a server span records: url.path and url.query, the older http.target, or url.full's
// path; "" when it records none.
function targetOf(attributes: Ref<Map<string, string>>): string {
  const path = attributes.get("url.path") ?? "";
  if (path !== "") {
    const query = attributes.get("url.query") ?? "";
    return query === "" ? path : `${path}?${query}`;
  }
  const target = attributes.get("http.target") ?? "";
  if (target !== "") return target;
  const full = attributes.get("url.full") ?? attributes.get("http.url") ?? "";
  const scheme = full.indexOf("://");
  if (scheme < 0) return "";
  const slash = full.indexOf("/", scheme + 3);
  return slash < 0 ? "/" : full.slice(slash);
}

// Each request the trace's server spans recorded, in the order they started: a server span whose
// parent isn't in the file, so a downstream service's span under a caller's is left to its caller.
// Spans that record no path are counted in `skipped`.
export function replaysOf(json: string): {
  replays: Replay[];
  skipped: usize;
} throws Error {
  let doc: Json = null;
  try {
    doc = JSON.parse(json);
  } catch (e) {
    throw new Error(`it isn't JSON: ${e.message}`);
  }
  if (member(doc, "resourceSpans") === undefined)
    throw new Error(
      "it has no 'resourceSpans'; give a trace exported as OTLP JSON",
    );
  const spans = spansOf(doc);
  let replays: Replay[] = [];
  let skipped: usize = 0;
  for (let i: usize = 0; i < spans.length; i++) {
    const s: Ref<TracedSpan> = spans[i];
    if (s.kind !== 2 || spans.some((p) => p.id === s.parent)) continue;
    const path = targetOf(s.attributes);
    if (path === "") {
      skipped++;
      continue;
    }
    const inside = subtree(spans, i);
    let queries: string[] = [];
    for (const j of inside) {
      const q =
        spans[j].attributes.get("db.query.text") ??
        spans[j].attributes.get("db.statement") ??
        "";
      if (q !== "") queries.push(q);
    }
    let headers: [string, string][] = [];
    for (const [k, v] of s.attributes)
      if (k.startsWith("http.request.header."))
        headers.push([k.slice(20), v.clone()]);
    const method = (
      s.attributes.get("http.request.method") ??
      s.attributes.get("http.method") ??
      s.name.split(" ")[0]
    ).toUpperCase();
    // The replayed request's span is serve's, named by its method alone, as other servers' may not be.
    const lines = treeLines(spans, i, 0);
    replays.push({
      method: method.clone(),
      path: path,
      headers: headers,
      body: s.attributes.get("http.request.body") ?? "",
      status:
        s.attributes.get("http.response.status_code") ??
        s.attributes.get("http.status_code") ??
        "",
      tree: method + lines.slice(lines.indexOf("\n")),
      queries: queries,
    });
  }
  return { replays: replays, skipped: skipped };
}

// The test file: `app` is the module to import, as the file's import writes it, and `factory` the
// function it exports giving the Router.
export function testFile(
  replays: Ref<Replay[]>,
  app: string,
  factory: string,
): string {
  let out = `// Requests replayed from an OTLP trace by 'fishc trace-to-test': each asserts the status, the spans
// and the database queries the trace recorded.
import { expect } from "std:test";
import { testClient } from "std:testclient";
import { configureTracing, dbQueries, spanTree, takeSpans } from "std:trace";
import { ${factory} } from ${JSON.stringify(app)};
`;
  let names = new Set<string>();
  for (const r of replays) {
    let name = `${r.method} ${r.path}`;
    for (let n = 2; names.has(name); n++) name = `${r.method} ${r.path} (${n})`;
    names.add(name);
    let init = `method: ${JSON.stringify(r.method)}`;
    if (r.headers.length > 0)
      init += `, headers: [${r.headers.map(([k, v]) => `[${JSON.stringify(k)}, ${JSON.stringify(v)}]`).join(", ")}]`;
    if (r.body !== "") init += `, body: ${JSON.stringify(r.body)}`;
    out += `
test(${JSON.stringify(name)}, async () => {
  configureTracing({ exporter: "memory" });
  const client = testClient(${factory}());
  const res = await client.fetch(${JSON.stringify(r.path)}, { ${init} });
`;
    if (/^[1-5][0-9][0-9]$/.test(r.status))
      out += `  expect(res.status).toBe(${r.status});\n`;
    out += `  const spans = takeSpans();
  expect(spanTree(spans)).toBe(${JSON.stringify(r.tree)});
`;
    out +=
      r.queries.length === 0
        ? "  expect(dbQueries(spans)).toHaveLength(0);\n"
        : `  expect(dbQueries(spans)).toEqual([${r.queries.map((q) => JSON.stringify(q)).join(", ")}]);\n`;
    out += "});\n";
  }
  return out;
}
