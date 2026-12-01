import type { S } from "./s.fsh";
export type A = { tag: "a"; kids: Exclude<Extract<S, { tag: "b" } | { tag: "c" }>, { tag: "c" }>[] };
