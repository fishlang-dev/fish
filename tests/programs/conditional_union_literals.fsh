// case: conditional_literals_name_their_members
// expect: true false true
// expect: 0 none
// Each side of a `?:` is the member it names, as it is in a `return` of its own.
type A = { v: string; kids: string[] };
type B = { v: string };
function one(c: boolean): A | B { return c ? { v: "a", kids: [] } : { v: "b" }; }
function deep(n: i64): A | B { return n === 0 ? { v: "z" } : n === 1 ? { v: "a", kids: [] } : { v: "b" }; }
function main() {
  console.log("kids" in one(true), "kids" in one(false), "kids" in deep(1));
  const x: A | B = deep(1);
  const y: A | B = deep(0);
  console.log("kids" in x ? `${x.kids.length}` : "none", "kids" in y ? "kids" : "none");
}
// case: conditional_literals_in_a_field
// expect: true false true
// So is one written as a field's value.
type A = { v: string; kids: string[] };
type B = { v: string };
type H = { x: A | B };
function held(c: boolean): H { return { x: c ? { v: "a", kids: [] } : { v: "b" } }; }
function deep(c: boolean): { h: H } { return { h: { x: c ? { v: "a", kids: [] } : { v: "b" } } }; }
function main() { console.log("kids" in held(true).x, "kids" in held(false).x, "kids" in deep(true).h.x); }
