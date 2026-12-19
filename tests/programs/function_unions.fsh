// case: function_unions_narrowed
// expect: static /a
// expect: dynamic 2
// expect: dynamic /long 8
type Req = { path: string; n: i64 };
type Res = { status: i64; body: string };
type Route = string | ((req: Req) => Res);

function serve(route: Route, req: Req): Res {
  if (typeof route === "function") return route(req);
  return { status: 200, body: "static " + route };
}

function main() {
  console.log(serve("/a", { path: "/x", n: 1 }).body);
  console.log(serve((r) => ({ status: 201, body: "dynamic " + r.n }), { path: "/x", n: 2 }).body);
  const prefix = "dynamic " + "";
  const route: Route = (r) => ({ status: 202, body: prefix + r.path + " " + ((r.path.length as i64) + r.n) });
  console.log(serve(route, { path: "/long", n: 3 }).body);
}
// case: function_unions_not_function
// expect: text
// expect: 11
function run(h: string | ((n: i64) => i64)): void {
  if (typeof h !== "function") console.log(h);
  else console.log(h(10));
}
function main() {
  run("text");
  run((n) => n + 1);
}
// case: function_unions_typeof_value
// expect: string function
// expect: str fn
function kind(h: string | ((n: i64) => i64)): string {
  return typeof h;
}
function main() {
  console.log(kind("a"), kind((n) => n));
  let v: string | ((n: i64) => i64) = "a";
  let out = "";
  switch (typeof v) {
    case "function":
      out = "fn";
      break;
    default:
      out = "str";
  }
  v = (n) => n * 2;
  switch (typeof v) {
    case "function":
      out = out + " fn";
      break;
    default:
      out = out + " str";
  }
  console.log(out);
}
// case: function_unions_not_object
// expect: false true
class Box {
  n: i64 = 1;
}
function test(x: Box | ((n: i64) => i64)): string {
  return `${typeof x === "object"} ${typeof x === "function"}`;
}
function main() {
  console.log(test((n) => n));
}
// case: function_unions_reassigned
// expect: 5
// expect: plain
function main() {
  let h: string | ((n: i64) => i64) = "plain";
  h = (n) => n + 4;
  if (typeof h === "function") console.log(h(1));
  h = "plain";
  if (typeof h === "function") console.log("function");
  else console.log(h);
}
