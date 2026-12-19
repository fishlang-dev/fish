import type { S } from "./s.fsh";
export type A = { tag: "a"; kids: Exclude<S, { tag: "b" }>[] };
