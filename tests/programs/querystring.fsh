// case: querystring_parse
// expect: {"a":["1","2","3"],"b":"x y","c":"","":["v",""],"€":"%zzA","d":"�"}
// expect: 3
// expect: {"a":"1","b":"2:3"}
// expect: {"a":"1","b":"2"}
// expect: {} 0
// parse reads '+' as a space and percent escapes as UTF-8, keeps a malformed escape, gathers a
// repeated key into an array, skips empty pieces, and takes other separators and maxKeys.
import querystring from "node:querystring";
import { parse } from "querystring";
function main() {
  const q = querystring.parse("a=1&b=x+y&a=2&a=3&&c&=v&=&%E2%82%AC=%zz%41&d=%FF");
  console.log(JSON.stringify(q));
  const a = q["a"];
  if (a !== null && typeof a !== "string") console.log(a.length);
  console.log(JSON.stringify(parse("a:1;b:2:3", ";", ":")));
  console.log(JSON.stringify(parse("a=1&&b=2&c=3", "&", "=", { maxKeys: 3 })));
  console.log(JSON.stringify(parse("")), Object.keys(parse("&&")).length);
}
// case: querystring_stringify
// expect: a=x%20y&b=5&c=true&d=1&d=2&f=&g=1.5&h=!'()*-._~%E2%82%AC%26%3D
// expect: b=x%20y&b=z&c=7&d=&e=4&f=2.5&g=&h=false&i=1&i=2
// expect: w:1e%2B21;n:;t:true;t:false
// stringify writes Node's escaping, one pair per array element and none for an empty array,
// numbers as JavaScript writes them with non-finite ones empty, and takes other separators.
import { stringify, encode } from "node:querystring";
function main() {
  console.log(stringify({ a: "x y", b: 5, c: true, d: ["1", "2"], f: null, g: 1.5, h: "!'()*-._~€&=" }));
  const none: string[] = [];
  const n: f64 = 4;
  const ints: i64[] = [1, 2];
  console.log(encode({ a: none, b: ["x y", "z"], c: 7n, d: "", e: n, f: 2.5, g: null, h: false, i: ints }));
  console.log(stringify({ w: 1e21, n: Number.NaN, t: [true, false] }, ";", ":"));
}
// case: querystring_escape
// expect: a%20b%26%C3%BC a b+%zz
// expect: k=%C3%A9t%C3%A9
// escape is encodeURIComponent's; unescape leaves '+' and keeps a malformed escape; a value
// parsed and written again comes back the same.
import { escape, unescape, parse, stringify } from "std:querystring";
function main() {
  console.log(escape("a b&ü"), unescape("a%20b+%zz"));
  const v = parse("k=%C3%A9t%C3%A9")["k"];
  if (typeof v === "string") console.log(stringify({ k: v }));
}
