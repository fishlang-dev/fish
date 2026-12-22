import { existsSync } from "node:fs";

function look(): boolean {
  console.log("looked");
  return existsSync("/");
}

namespace Kept {
  export const found = look();
}

export function one(): i64 {
  return 1;
}
