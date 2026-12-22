import { existsSync } from "node:fs";

function look(): boolean {
  return existsSync("/");
}

const found = look();

export function one(): string {
  const made = { found };
  return String(made.found);
}
