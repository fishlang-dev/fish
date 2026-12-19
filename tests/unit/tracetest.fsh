// `fishc trace-to-test`'s reading of OTLP JSON and the test file it writes.
import { replaysOf, testFile } from "../../src/tracetest.fsh";

function same(got: string, want: string): void {
  assert(
    got === want,
    `got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`,
  );
}

function span(
  id: string,
  parent: string,
  name: string,
  kind: string,
  start: string,
  attributes: string,
): string {
  return `{"traceId":"0af7651916cd43dd8448eb211c80319c","spanId":"${id}",${parent === "" ? "" : `"parentSpanId":"${parent}",`}"name":"${name}","kind":${kind},"startTimeUnixNano":"${start}","endTimeUnixNano":"9","attributes":[${attributes}]}`;
}

function str(key: string, value: string): string {
  return `{"key":"${key}","value":{"stringValue":${JSON.stringify(value)}}}`;
}

function trace(spans: string[]): string {
  return `{"resourceSpans":[{"resource":{"attributes":[]},"scopeSpans":[{"scope":{"name":"fish"},"spans":[${spans.join(",")}]}]}]}`;
}

// Spans out of order, as a collector receives them: children end, and are sent, first.
const recorded = trace([
  span(
    "03",
    "02",
    "SELECT",
    "3",
    "300",
    [
      str("db.system", "sqlite"),
      str("db.query.text", "select * from users where id = ?"),
    ].join(","),
  ),
  span("02", "01", "lookup", "1", "200", ""),
  span(
    "04",
    "01",
    "INSERT",
    "3",
    "400",
    str("db.query.text", "insert into audit values (?)"),
  ),
  span(
    "01",
    "ffffffffffffffff",
    "GET",
    "2",
    "100",
    [
      str("http.request.method", "GET"),
      str("url.path", "/users/7"),
      str("url.query", "full=1"),
      `{"key":"http.response.status_code","value":{"intValue":"200"}}`,
      `{"key":"http.request.header.accept","value":{"arrayValue":{"values":[{"stringValue":"application/json"}]}}}`,
    ].join(","),
  ),
  span(
    "11",
    "",
    "POST /items",
    '"SPAN_KIND_SERVER"',
    "1000",
    [
      str("url.full", "http://api.test/items"),
      `{"key":"http.status_code","value":{"intValue":201}}`,
      str("http.request.body", '{"n":1}'),
    ].join(","),
  ),
  span("21", "", "GET", "2", "2000", ""),
  span("31", "04", "GET", "2", "450", str("url.path", "/downstream")),
]);

test("each server span without a parent in the file is a request, in the order they started", () => {
  const found = replaysOf(recorded);
  assert(found.replays.length === 2, String(found.replays.length));
  assert(found.skipped === 1, String(found.skipped));
  const first = found.replays[0].clone();
  same(first.method, "GET");
  same(first.path, "/users/7?full=1");
  same(first.status, "200");
  same(JSON.stringify(first.headers), '[["accept","application/json"]]');
  same(first.tree, "GET\n  lookup\n    SELECT\n  INSERT\n    GET\n");
  same(
    JSON.stringify(first.queries),
    '["select * from users where id = ?","insert into audit values (?)"]',
  );
  const second = found.replays[1].clone();
  same(second.method, "POST");
  same(second.path, "/items");
  same(second.status, "201");
  same(second.body, '{"n":1}');
  same(second.tree, "POST\n");
});

test("a file that isn't an OTLP trace is refused", () => {
  let said = "";
  try {
    replaysOf('{"spans":[]}');
  } catch (e) {
    said = e.message;
  }
  assert(said.includes("resourceSpans"), said);
});

test("the test file replays each request and asserts its status, spans and queries", () => {
  const found = replaysOf(recorded);
  const text = testFile(found.replays, "../src/main.fsh", "app");
  assert(text.includes('import { app } from "../src/main.fsh";'), text);
  assert(text.includes('test("GET /users/7?full=1", async () => {'), text);
  assert(
    text.includes(
      'const res = await client.fetch("/users/7?full=1", { method: "GET", headers: [["accept", "application/json"]] });',
    ),
    text,
  );
  assert(text.includes("expect(res.status).toBe(200);"), text);
  assert(
    text.includes(
      'expect(spanTree(spans)).toBe("GET\\n  lookup\\n    SELECT\\n  INSERT\\n    GET\\n");',
    ),
    text,
  );
  assert(
    text.includes(
      'expect(dbQueries(spans)).toEqual(["select * from users where id = ?", "insert into audit values (?)"]);',
    ),
    text,
  );
  assert(text.includes('body: "{\\"n\\":1}"'), text);
  assert(text.includes("expect(dbQueries(spans)).toHaveLength(0);"), text);
});

test("two requests to one target get names of their own", () => {
  const twice = trace([
    span("01", "", "GET", "2", "1", str("url.path", "/")),
    span("02", "", "GET", "2", "2", str("url.path", "/")),
  ]);
  const text = testFile(replaysOf(twice).replays, "./main.fsh", "app");
  assert(
    text.includes('test("GET /", async') &&
      text.includes('test("GET / (2)", async'),
    text,
  );
});
