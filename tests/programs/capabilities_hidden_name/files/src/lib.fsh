import { read } from "./read.fsh";

function one(): i64 {
  return 1;
}

export function two(): i64 {
  return one() + 1;
}

export { read as one };
