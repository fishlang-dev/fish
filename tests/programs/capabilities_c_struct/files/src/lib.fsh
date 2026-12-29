@c
export class Pair {
  x: i32;
  y: i32;
  constructor(x: i32, y: i32) { this.x = x; this.y = y; }
}
export function make(): Pair {
  return new Pair(1 as i32, 2 as i32);
}
