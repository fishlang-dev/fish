import type { T } from "./t.fsh";
import type { B } from "./b.fsh";
export type S = B | Exclude<T, { tag: "c" }>;
