import { a } from "./a.fsh";
console.log("b");
export function b(): i64 {
  return 2;
}
export function viaB(): i64 {
  return a();
}
