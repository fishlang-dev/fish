// expectType<T>() and the Equal<A, B> utility type: type assertions checked while compiling.
// case: expect_type_holds
// expect: done
type Point = { x: i64; y: i64 };
class Box {
  value: i64 = 0;
}
function main() {
  expectType<Equal<Point, { y: i64; x: i64 }>>();
  expectType<Equal<Pick<Point, "x">, { x: i64 }>>();
  expectType<Equal<i64[], Array<i64>>>();
  expectType<Equal<Equal<i64, string>, false>>();
  expectType<Equal<"a" | "b", "b" | "a">>();
  expectType<Equal<Box, Box>>();
  expectType<true>();
  console.log("done");
}
// case: expect_type_different_types
// error: expect_type_different_types.fsh:3:14: error[E1121]: the type assertion fails: 'i64' and 'string' are different types
function main() {
  expectType<Equal<i64, string>>();
}
// case: expect_type_wider_is_not_equal
// error: error[E1121]: the type assertion fails: '{ x: i64 }' and '{ x: i64; y: i64 }' are different types
function main() {
  expectType<Equal<{ x: i64 }, { x: i64; y: i64 }>>();
}
// case: expect_type_not_true
// error: expect_type_not_true.fsh:3:14: error[E1121]: the type assertion fails: 'expectType' takes 'true', like 'expectType<Equal<A, B>>()', but its type argument is 'false'
function main() {
  expectType<false>();
}
// case: expect_type_without_a_type
// error: error[E0504]: 'expectType' takes one type argument and no arguments, like 'expectType<Equal<A, B>>()'
function main() {
  expectType();
}
// case: expect_type_declared_by_the_program
// expect: mine
function expectType<T>(): void {
  console.log("mine");
}
function main() {
  expectType<false>();
}
// case: equal_as_a_value_type
// expect: true
// expect: false
function main() {
  const yes: Equal<string, string> = true;
  const no: Equal<string, i64> = false;
  console.log(yes);
  console.log(no);
}
