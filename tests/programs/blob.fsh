// case: blob_parts
// expect: 12 text/plain héllo world
// expect: 97,98
// expect: 0 true
// expect: true
// A Blob joins strings as UTF-8, bytes and other Blobs, and keeps its type in lower case, or ""
// when the type holds a character outside U+0020 to U+007E, as the File API does.
async function main(): Promise<void> {
  const b = new Blob(["héllo ", new TextEncoder().encode("wor"), new Blob(["ld"])], { type: "Text/Plain" });
  const text = await b.text();
  console.log(b.size, b.type, text);
  const ab = new Blob(["ab"]);
  const bytes = await ab.bytes();
  console.log(bytes.join(","));
  const empty = new Blob();
  console.log(empty.size, empty.type === "");
  console.log(new Blob([], { type: "text/é" }).type === "");
}
// case: blob_slice
// expect: 4 x/y orld
// expect: 3 bcd
// expect: 0 12 0 2
// slice counts a negative position from the end and keeps both within the size; an end before
// the start gives an empty Blob, and the slice's type is the one given, or "".
async function main(): Promise<void> {
  const b = new Blob(["hello world!"], { type: "text/plain" });
  const s = b.slice(-5, -1, "X/Y");
  const st = await s.text();
  console.log(s.size, s.type, st);
  const mid = new Blob(["abcde"]).slice(1, 4);
  const mt = await mid.text();
  console.log(mid.size, mt + mid.type);
  console.log(b.slice(3, 1).size, b.slice().size, b.slice(100).size, b.slice(-100, 2).size);
}
// case: blob_from_body
// expect: text/plain;charset=utf-8 2 hi
// expect: application/json 7 {"a":1}
// expect: true 3
// expect: image/png 4 body
// expect: streamed 6
// Response.blob() and Request.blob() read the body into a Blob typed by its Content-Type header.
async function* chunks(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("str");
  yield new TextEncoder().encode("eam");
}

async function main(): Promise<void> {
  const res = new Response("hi");
  const a = await res.blob();
  const at = await a.text();
  console.log(a.type, a.size, at);
  const json = Response.json({ a: 1 });
  const j = await json.blob();
  const jt = await j.text();
  console.log(j.type, j.size, jt);
  const raw = new Response(new TextEncoder().encode("abc"));
  const r = await raw.blob();
  console.log(r.type === "", r.size);
  let headers = new Headers();
  headers.set("Content-Type", "IMAGE/PNG");
  const req = new Request("http://localhost/up", { method: "POST", body: "body", headers: headers });
  const q = await req.blob();
  const qt = await q.text();
  console.log(q.type, q.size, qt);
  const streamed = new Response(ReadableStream.from(chunks()));
  const s = await streamed.blob();
  console.log("streamed", s.size);
}
// case: blob_own_class
// expect: mine 3
// A program's own Blob keeps its name.
class Blob {
  size: i64 = 3;
}

function main() {
  console.log("mine", new Blob().size);
}
