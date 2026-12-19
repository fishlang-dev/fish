// case: match_arms_name_their_members
// expect: true false true
// expect: true
// Each arm's literal is the member it names, as it is in a `return` of its own.
type A = { v: string; kids: string[] };
type B = { v: string };
function one(i: i64): A | B { return match (i) { case 0 => ({ v: "a", kids: [] }), case _ => ({ v: "b" }) }; }
function block(i: i64): A | B { return match (i) { case 0 => { return { v: "a", kids: [] }; }, case _ => { return { v: "b" }; } }; }
function side(c: boolean): A | B { return c ? match (1) { case 1 => ({ v: "a", kids: [] }), case _ => ({ v: "b" }) } : { v: "c" }; }
function main() {
  console.log("kids" in one(0), "kids" in one(1), "kids" in block(0));
  console.log("kids" in side(true));
}
