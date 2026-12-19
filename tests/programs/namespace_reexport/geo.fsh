export * from "./area.fsh";
export * as base from "./base.fsh";
export type Point = { x: i64; y: i64 };
export const LIMIT = 7;
export function make(x: i64, y: i64): Point {
  return { x, y };
}
