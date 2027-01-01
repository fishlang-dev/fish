// Extract variable and inline variable: borrowing vs moving, precedence parenthesization,
// shorthand properties, and refusals for side effects, double moves, and evaluation order.
import { join } from "std:path";
import {
  applyTextEdits,
  extractableVar,
  extractVariable,
  inlineableVar,
  inlineVariable,
} from "../../src/extract.fsh";
import { removed, scratch, write } from "./support.fsh";

const CART = `class Cart {
  items: string[];
  total: i64;
  constructor() {
    this.items = [];
    this.total = 0;
  }
}

function countItems(items: Ref<string[]>): i64 {
  return items.length as i64;
}

function keepCart(c: Cart): i64 {
  const all = [c];
  return all.length as i64;
}

function keepList(list: Ref<Cart[]>): i64 {
  return list.length as i64;
}
`;

function extractedVar(src: string, pick: string): string {
  const dir = scratch("fish-extract-var-");
  const file = join(dir, "main.fsh");
  write(file, src);
  const start = src.indexOf(pick);
  assert(start >= 0, `'${pick}' isn't in the source`);
  const end = start + (pick.length as i64);
  let made = "";
  try {
    const got = extractVariable(
      file,
      src,
      new Map<string, string>(),
      start as usize,
      end as usize,
    );
    if (typeof got === "string") made = `refused: ${got}`;
    else
      made =
        src.slice(0, got.insertAt as i64) +
        got.declaration +
        src.slice(got.insertAt as i64, got.start as i64) +
        got.replacement +
        src.slice(got.end as i64);
  } catch (e) {
    assert(false, e.message);
  }
  removed(dir);
  return made;
}

function inlinedVar(src: string, pick: string, occurrence: usize = 0): string {
  const dir = scratch("fish-inline-var-");
  const file = join(dir, "main.fsh");
  write(file, src);
  let pos: i64 = -1;
  let from: i64 = 0;
  for (let i: usize = 0; i <= occurrence; i++) {
    pos = src.indexOf(pick, from);
    assert(pos >= 0, `'${pick}' (occurrence ${i}) isn't in the source`);
    from = pos + 1;
  }
  const end = pos + (pick.length as i64);
  let made = "";
  try {
    const got = inlineVariable(
      file,
      src,
      new Map<string, string>(),
      pos as usize,
      end as usize,
    );
    if (typeof got === "string") made = `refused: ${got}`;
    else made = applyTextEdits(src, got.edits);
  } catch (e) {
    assert(false, e.message);
  }
  removed(dir);
  return made;
}

function has(got: string, want: string) {
  assert(got.includes(want), `expected '${want}' in:\n${got}`);
}

test(
  "extract variable pulls an expression into a fresh const with proper indentation",
  () => {
    const src = `function compute(a: i64, b: i64): i64 {
  const value = 1;
  if (a > 0) {
    return a * 2 + b + value;
  }
  return 0;
}
`;
    const got = extractedVar(src, "a * 2 + b");
    has(got, "    const value2 = a * 2 + b;\n    return value2 + value;");
  },
  { timeout: 120_000, leaks: false },
);

test(
  "extract variable borrows shared, borrows mutably, or moves as the surrounding code needs",
  () => {
    const shared = extractedVar(
      `${CART}
function main(): i64 {
  let cart = new Cart();
  const n = countItems(cart.items);
  return n + cart.total;
}
`,
      "cart.items",
    );
    has(
      shared,
      "  const value: Ref<string[]> = cart.items;\n  const n = countItems(value);",
    );

    const mutable = extractedVar(
      `${CART}
function main(): i64 {
  let cart = new Cart();
  cart.items.push("apple");
  return cart.items.length as i64;
}
`,
      "cart.items",
    );
    has(
      mutable,
      '  const value: Mut<string[]> = cart.items;\n  value.push("apple");',
    );

    const moved = extractedVar(
      `${CART}
function main(): i64 {
  const n = keepCart(new Cart());
  return n;
}
`,
      "new Cart()",
    );
    has(moved, "  const value = new Cart();\n  const n = keepCart(value);");
  },
  { timeout: 120_000, leaks: false },
);

test(
  "extract variable refuses short-circuit/branch side effects, assignment targets, loop conditions, and braceless bodies",
  () => {
    const branchSrc = `function side(n: i64): i64 {
  console.log(n);
  return n;
}

function main(flag: boolean): i64 {
  const a = flag ? side(1) : 0;
  const b = flag && side(2) > 0;
  let x = 1;
  x = 2;
  while (x < 5) {
    x++;
  }
  const f = (k: i64) => k + 1;
  if (flag) return a + f(x);
  return b ? 1 : 0;
}
`;
    has(
      extractedVar(branchSrc, "side(1)"),
      "refused: can't extract a side-effecting expression across a branch",
    );
    has(
      extractedVar(branchSrc, "side(2)"),
      "refused: can't extract a side-effecting expression across a branch",
    );
    has(
      extractedVar(branchSrc, "x < 5"),
      "refused: can't extract a variable from a loop condition",
    );
    has(
      extractedVar(branchSrc, "k + 1"),
      "refused: can't extract a variable from an expression-bodied arrow function",
    );
    has(
      extractedVar(branchSrc, "a + f(x)"),
      "refused: select an expression inside a statement block",
    );

    const assignStart = branchSrc.indexOf("x = 2;") as usize;
    assert(
      !extractableVar(branchSrc, assignStart, assignStart + 1),
      "assignment target should not be extractable",
    );
    const pureStart = branchSrc.indexOf("k + 1") as usize;
    assert(
      !extractableVar(branchSrc, pureStart, pureStart + 5),
      "expression-bodied arrow should not be extractable",
    );
  },
  { timeout: 120_000, leaks: false },
);

test(
  "inline variable substitutes single and multiple pure uses, parenthesizes by precedence, and expands shorthand properties",
  () => {
    const precSrc = `function calc(a: i64, b: i64): i64 {
  const sum = a + b;
  const diff = 10 - sum;
  return sum * 2 + diff;
}
`;
    // Trigger from declaration name `sum`.
    const fromDecl = inlinedVar(precSrc, "sum", 0);
    has(fromDecl, "  const diff = 10 - (a + b);\n  return (a + b) * 2 + diff;");
    assert(!fromDecl.includes("const sum"), "declaration should be removed");

    // Trigger from reference `sum`.
    const fromRef = inlinedVar(precSrc, "sum", 1);
    assert(
      fromRef === fromDecl,
      "inlining from reference should match inlining from declaration",
    );

    const shorthandSrc = `function make(a: i64): { x: i64 } {
  const x = a + 1;
  return { x };
}
`;
    const expanded = inlinedVar(shorthandSrc, "x", 0);
    has(expanded, "  return { x: a + 1 };");
    assert(!expanded.includes("const x"), "declaration should be removed");

    const singleMoveSrc = `${CART}
function main(): i64 {
  const c = new Cart();
  return keepCart(c);
}
`;
    const moved = inlinedVar(singleMoveSrc, "c", 1);
    has(moved, "  return keepCart(new Cart());");
  },
  { timeout: 120_000, leaks: false },
);

test(
  "inline variable refuses let, unused, exported, side-effect repetition, and double moves",
  () => {
    const basicRefusals = `export const PUB = 42;

function main(): i64 {
  let m = 1;
  m = 2;
  const unused = 99;
  return m + PUB;
}
`;
    has(
      inlinedVar(basicRefusals, "PUB", 0),
      "refused: exported variables can't be inlined",
    );
    has(
      inlinedVar(basicRefusals, "m", 1),
      "refused: only 'const' variables can be inlined",
    );
    has(
      inlinedVar(basicRefusals, "unused", 0),
      "refused: the variable has no uses to inline",
    );
    assert(
      !inlineableVar(
        basicRefusals,
        basicRefusals.indexOf("PUB") as usize,
        (basicRefusals.indexOf("PUB") as usize) + 3,
      ),
      "exported const should not be inlineable",
    );

    const sideEffectSrc = `function step(n: i64): i64 {
  console.log(n);
  return n;
}

function main(): i64 {
  const v = step(1);
  return v + v;
}
`;
    has(
      inlinedVar(sideEffectSrc, "v", 0),
      "refused: inlining would repeat a side effect",
    );

    const doubleMoveSrc = `${CART}
function main(): i64 {
  const c = new Cart();
  const arr = [c];
  return keepList(arr) + keepList(arr);
}
`;
    has(
      inlinedVar(doubleMoveSrc, "arr", 0),
      "refused: inlining would move a value more than once",
    );
  },
  { timeout: 120_000, leaks: false },
);

test(
  "inline variable refuses evaluation order changes across mutations, side effects, branches, loops, and closures",
  () => {
    const mutReadSrc = `function main(): i64 {
  let n = 1;
  const x = n + 1;
  n = 10;
  return x;
}
`;
    has(
      inlinedVar(mutReadSrc, "x", 0),
      "refused: inlining would change evaluation order because a variable it reads is modified",
    );

    const arrMutSrc = `function main(): usize {
  let arr = [1, 2];
  const len = arr.length;
  arr.push(3);
  return len;
}
`;
    has(
      inlinedVar(arrMutSrc, "len", 0),
      "refused: inlining would change evaluation order because a variable it reads is modified",
    );

    const reorderSideEffects = `function step(n: i64): i64 {
  console.log(n);
  return n;
}

function main(): i64 {
  const a = step(1);
  step(2);
  return a;
}
`;
    has(
      inlinedVar(reorderSideEffects, "a", 0),
      "refused: inlining would change evaluation order",
    );

    const branchSideEffect = `function step(n: i64): i64 {
  console.log(n);
  return n;
}

function main(flag: boolean): i64 {
  const a = step(1);
  if (flag) {
    return a;
  }
  return 0;
}
`;
    has(
      inlinedVar(branchSideEffect, "a", 0),
      "refused: inlining into a branch would change evaluation order",
    );

    const loopSideEffect = `function step(n: i64): i64 {
  console.log(n);
  return n;
}

function main(): i64 {
  const a = step(1);
  let total = 0;
  for (let i: i64 = 0; i < 3; i++) {
    total += a;
  }
  return total;
}
`;
    has(
      inlinedVar(loopSideEffect, "a", 0),
      "refused: inlining into a loop would change evaluation order",
    );

    const closureMut = `function main(): i64 {
  let n = 1;
  const x = n + 1;
  const f = () => x;
  n = 10;
  return f();
}
`;
    has(
      inlinedVar(closureMut, "x", 0),
      "refused: inlining into a closure would change evaluation order",
    );
  },
  { timeout: 120_000, leaks: false },
);

test(
  "inline variable refuses shadowing by non-let bindings, mutations through Mut<T> params, and optional-chain or logical-assign branches",
  () => {
    const paramShadowSrc = `function main(): i64 {
  const x = 1;
  const y = x + 1;
  const f = (x: i64) => y + x;
  return f(10);
}
`;
    has(
      inlinedVar(paramShadowSrc, "y", 0),
      "refused: inlining would be shadowed by a later declaration",
    );

    const mutParamSrc = `function bump(arr: Mut<i64[]>): usize {
  const len = arr.length;
  arr.push(9);
  return len;
}
`;
    has(
      inlinedVar(mutParamSrc, "len", 0),
      "refused: inlining would change evaluation order because a variable it reads is modified",
    );

    const optChainInlineSrc = `function step(n: i64): i64 {
  console.log(n);
  return n;
}

function main(xs: i64[] | undefined, cur: i64 | undefined): i64 {
  const a = step(1);
  let fallback = cur;
  fallback ??= a;
  const b = step(2);
  const picked = xs?.[b as usize];
  return (fallback ?? 0) + (picked ?? 0);
}
`;
    has(
      inlinedVar(optChainInlineSrc, "a", 0),
      "refused: inlining into a branch would change evaluation order",
    );
    has(
      inlinedVar(optChainInlineSrc, "b", 0),
      "refused: inlining into a branch would change evaluation order",
    );

    const optChainExtractSrc = `function step(n: i64): i64 {
  console.log(n);
  return n;
}

function main(xs: i64[] | undefined, fn: ((n: i64) => i64) | undefined): i64 {
  const a = xs?.[step(1) as usize] ?? 0;
  const b = fn?.(step(2)) ?? 0;
  return a + b;
}
`;
    has(
      extractedVar(optChainExtractSrc, "step(1)"),
      "refused: can't extract a side-effecting expression across a branch",
    );
    has(
      extractedVar(optChainExtractSrc, "step(2)"),
      "refused: can't extract a side-effecting expression across a branch",
    );
  },
  { timeout: 120_000, leaks: false },
);
