export type Json = null | boolean | i64 | i32 | string | Json[];
export function mine(): Json {
  return [1234568, 7 as i32, "a", [100]];
}
