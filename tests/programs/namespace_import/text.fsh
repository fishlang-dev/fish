export namespace Text {
  function lower(s: string): string {
    return s.toLowerCase();
  }
  export function slug(s: string): string {
    return lower(s).replaceAll(" ", "-");
  }
  export namespace Shapes {
    export type Point = { x: i64; y: i64 };
    export const LIMIT = 7;
    export function make(x: i64, y: i64): Point {
      return { x, y };
    }
  }
}
