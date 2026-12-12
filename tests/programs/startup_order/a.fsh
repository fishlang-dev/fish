import { b } from "./b.fsh";
console.log("a");
export function a(): i64 {
  return 1;
}
export function viaA(): i64 {
  return b();
}
