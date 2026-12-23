import type { Database } from "std:sqlite";
import { KEY } from "./word.fsh";

const MAKE = "make";

type Route = { [KEY]: string; static: boolean };

interface Listed {
  [Symbol.iterator](): Generator<i64>;
}

interface Makes {
  static [MAKE](): string;
}

class Numbers {
  *[Symbol.iterator](): Generator<i64> {
    yield 1;
    yield 2;
  }

  [Symbol.dispose](): void {}

  static make(): string {
    return "made";
  }
}

export function shown(): string {
  const route: Route = { path: "a", static: true };
  return `${route.path} ${route.static}`;
}

function each(numbers: Ref<Listed>): void {
  for (const n of numbers) console.log(n);
}

export function listed(): void {
  each(new Numbers());
}

function made<T extends Makes>(): string {
  return T.make();
}

export function make(base: Ref<Database> | null = null): string {
  return made<Numbers>();
}
