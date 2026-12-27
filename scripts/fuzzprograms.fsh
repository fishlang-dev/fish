// What scripts/comptimefuzz.fsh compares: a random well-typed program per seed, and the verdict on
// how it ended in the comptime interpreter and as a binary.
//
// A program is helpers `f0`, `f1`, ... over i64, each calling only the helpers before it, and a
// `run(): string` that builds its output in `out` from i64 arithmetic, comparisons, `if`, counted
// `for` loops and an `i64[]` it pushes to and indexes. Every loop is counted and nothing recurses,
// so every program ends; overflow, division by zero and indexing out of bounds make some of them
// panic, which both sides must agree on. Some integers pass through an `i64 | null`, by `held`, and
// some meet a float or an integer in an `unknown`, by `same`; `PARTS` compares one value held under
// two types, and `NULLS` passes nulls through what holds them.

const BIG = [
  "9223372036854775807",
  "(-9223372036854775807)",
  "4611686018427387904",
  "3037000500",
];
const OPS = ["+", "-", "*", "/", "%", "+", "-"];
const SHARED =
  "function held(v: i64 | null): i64 { return v ?? 0; }\n" +
  "function same(a: unknown, b: unknown): boolean { return a === b; }\n" +
  "function alike(a: i64 | f64, b: i64 | f64): boolean { return a === b; }\n" +
  "function left(a: unknown, b: i64 | f64 | string): boolean { return a === b; }\n" +
  "function right(a: i64 | f64 | string, b: unknown): boolean { return a === b; }\n";
// An unknown lent on as a union holding a number.
const LENT =
  'function read(n: Ref<f64 | string>): i64 { return typeof n === "number" ? (n as i64) : -1; }\n' +
  "function lent(v: Ref<unknown>): i64 {\n" +
  '  if (typeof v === "number" || typeof v === "string") return read(v);\n' +
  "  return -2;\n" +
  "}\n";
// A Map keyed by two enums that share a value.
const ENUMS =
  "enum First { One = 1, Two = 2 }\n" +
  "enum Second { One = 1, Three = 3 }\n" +
  "function shared(a: i64, b: i64): i64 {\n" +
  "  const k: First | Second = a > b ? First.One : Second.Three;\n" +
  "  let m = new Map<First | Second, i64>();\n" +
  "  m.set(First.One, 1);\n" +
  "  m.set(First.Two, 2);\n" +
  "  m.set(k, 3);\n" +
  "  m.set(Second.One, 4);\n" +
  "  return (m.size as i64) * 100 + (m.get(First.One) ?? 0) * 10 + (m.get(k) ?? 0);\n" +
  "}\n";
// Two classes alike but for their names, and a Map keyed by both.
const KEYS =
  "@derive(Hash, Eq) class Left { constructor(public v: i64 | u8) {} }\n" +
  "@derive(Hash, Eq) class Right { constructor(public v: i64 | u8) {} }\n" +
  "function keyed(a: i64, b: i64): i64 {\n" +
  "  const small: u8 = 3;\n" +
  "  let m = new Map<Left | Right, i64>();\n" +
  "  m.set(new Left(a), 1);\n" +
  "  m.set(new Right(b), 2);\n" +
  "  m.set(new Left(small), 3);\n" +
  "  m.set(new Right(a), 4);\n" +
  "  return (m.size as i64) * 100 + (m.get(new Left(b)) ?? 0) * 10 + (m.get(new Right(b)) ?? 0);\n" +
  "}\n";
// Objects, tuples and members of unions holding one value under two types.
const PARTS =
  'function word(n: i64): "a" | "b" { return n % 2 === 0 ? "a" : "b"; }\n' +
  'function worded(a: i64, b: i64): boolean { return { q: word(a), n: b } === { q: "a", n: a }; }\n' +
  "function paired(a: i64, b: i64): boolean {\n" +
  '  const x: ["a" | "b", i64] = [word(a), a];\n' +
  "  const y: [string, i64] = [word(b), b];\n" +
  "  return x !== y;\n" +
  "}\n" +
  "function numbered(a: i64, b: i64): boolean {\n" +
  "  const x: { q: i64[] } | null = a % 3 === 0 ? null : { q: [a] };\n" +
  "  const y: { q: f64[]; r?: i64 } | null = b % 3 === 0 ? null : { q: [b as f64] };\n" +
  "  return x === y;\n" +
  "}\n";
// Nulls taken from a field, a Map and a pop into an array's elements, and a union of numbers tested.
const NULLS =
  "function whole(v: i64 | f64): boolean { return Number.isSafeInteger(v); }\n" +
  "function absent(a: i64, b: i64): i64 {\n" +
  "  const o: { v: i64 | null } = { v: a % 2 === 0 ? null : a % 100 };\n" +
  '  const m = new Map<string, i64 | null>([["k", b % 3 === 0 ? null : b % 100]]);\n' +
  '  let l: (i64 | null)[] = [o.v.clone(), null, m.get("k") ?? null];\n' +
  "  const last = l.pop();\n" +
  "  l.push(last);\n" +
  "  let n = whole(a) ? 1 : 2;\n" +
  "  for (const x of l) n = n * 3 + (x ?? 200);\n" +
  "  for (const v of m.values()) if (v === null) n++;\n" +
  "  const c: { l: (i64 | null)[] | null } = { l: a % 5 === 0 ? null : l };\n" +
  "  return n + (c.l?.[0] ?? 7);\n" +
  "}\n";
const PARTED = ["worded", "paired", "numbered"];
const EQUALS = ["same", "alike", "left", "right"];
const COMPARE = ["<", "<=", ">", ">=", "===", "!=="];

export class Writer {
  state: i64;
  fresh: i64 = 0;
  helpers: i64 = 0;
  inRun: boolean = false;
  // The i64 names in sight, innermost last; a loop's counter and a helper's parameters are read
  // but never assigned.
  names: string[] = [];
  assignable: boolean[] = [];

  constructor(seed: i64) {
    this.state = seed % 2147483648;
  }

  // A number from 0 to n - 1, from a 31-bit linear congruential sequence that can't overflow.
  roll(this: Mut<this>, n: i64): i64 {
    this.state = (this.state * 1103515245 + 12345) % 2147483648;
    return (this.state / 256) % n;
  }

  name(this: Mut<this>, prefix: string): string {
    this.fresh++;
    return `${prefix}${this.fresh}`;
  }

  literal(this: Mut<this>): string {
    const n = this.roll(41) - 20;
    return n < 0 ? `(${n})` : `${n}`;
  }

  index(this: Mut<this>, depth: i64): string {
    if (this.roll(16) !== 0) return `${this.roll(2)}`;
    return `((${this.int(depth - 1)} % 6) as usize)`;
  }

  int(this: Mut<this>, depth: i64): string {
    const k = depth <= 0 ? this.roll(4) : this.roll(16);
    if (k === 1 && this.names.length > 0)
      return this.names[this.roll(this.names.length as i64) as usize]!;
    if (k === 2 && this.roll(6) === 0)
      return BIG[this.roll(BIG.length as i64) as usize]!;
    if (k === 3 && this.inRun) return `xs[${this.index(depth)}]`;
    if (k >= 4 && k <= 6) {
      const a = this.int(depth - 1);
      const op = OPS[this.roll(OPS.length as i64) as usize]!;
      return `(${a} ${op} ${this.int(depth - 1)})`;
    }
    if (k === 7) return `(-${this.int(depth - 1)})`;
    if (k === 8) {
      const c = this.bool(depth - 1);
      const a = this.int(depth - 1);
      return `(${c} ? ${a} : ${this.int(depth - 1)})`;
    }
    if (k === 9 && this.helpers > 0) {
      const f = this.roll(this.helpers);
      const a = this.int(depth - 1);
      return `f${f}(${a}, ${this.int(depth - 1)})`;
    }
    if (k === 10 && this.inRun) return "(xs.length as i64)";
    if (k === 11) {
      const a = this.int(depth - 1);
      return this.roll(2) === 0 ? `held(-${a})` : `held(${a} - 1)`;
    }
    if (k === 12) {
      const a = this.int(depth - 1);
      return `keyed(${a}, ${this.int(depth - 1)})`;
    }
    if (k === 13) {
      const a = this.int(depth - 1);
      return this.roll(4) === 0 ? `lent(${a} as f64)` : `lent(${a})`;
    }
    if (k === 14) {
      const a = this.int(depth - 1);
      return `shared(${a}, ${this.int(depth - 1)})`;
    }
    if (k === 15) {
      const a = this.int(depth - 1);
      return `absent(${a}, ${this.int(depth - 1)})`;
    }
    return this.literal();
  }

  // Two values for one of `EQUALS`, the second often the first as another kind of number.
  pair(this: Mut<this>, depth: i64): string {
    const a = this.int(depth);
    const b = this.roll(2) === 0 ? a : this.int(depth);
    const [x, y] = [this.roll(2) === 0, this.roll(2) === 0];
    return `${x ? `(${a} as f64)` : a}, ${y ? `(${b} as f64)` : b}`;
  }

  bool(this: Mut<this>, depth: i64): string {
    const k = depth <= 0 ? this.roll(2) : this.roll(8);
    if (k === 0) return this.roll(2) === 0 ? "true" : "false";
    if (k === 3 || k === 4) {
      const a = this.bool(depth - 1);
      return `(${a} ${k === 3 ? "&&" : "||"} ${this.bool(depth - 1)})`;
    }
    if (k === 5) return `(!${this.bool(depth - 1)})`;
    if (k === 6)
      return `${EQUALS[this.roll(4) as usize]!}(${this.pair(depth - 1)})`;
    if (k === 7) {
      const a = this.int(depth - 1);
      const b = this.roll(2) === 0 ? a : this.int(depth - 1);
      return `${PARTED[this.roll(3) as usize]!}(${a}, ${b})`;
    }
    const a = this.int(depth);
    const op = COMPARE[this.roll(COMPARE.length as i64) as usize]!;
    return `(${a} ${op} ${this.int(depth)})`;
  }

  // `count` statements at `indent`, inside `loops` counted loops.
  block(this: Mut<this>, indent: string, count: i64, loops: i64): string {
    const mark = this.names.length;
    let out = "";
    for (let i = 0; i < count; i++) out += this.statement(indent, loops);
    while (this.names.length > mark) {
      this.names.pop();
      this.assignable.pop();
    }
    return out;
  }

  statement(this: Mut<this>, indent: string, loops: i64): string {
    const k = this.roll(this.inRun ? 10 : 6);
    let targets: string[] = [];
    for (let i = 0; i < this.names.length; i++)
      if (this.assignable[i]!) targets.push(this.names[i]!);
    if (k === 1 && targets.length > 0) {
      const v = targets[this.roll(targets.length as i64) as usize]!;
      const op = ["=", "+=", "-=", "=", "+=", "*="][this.roll(6) as usize]!;
      return `${indent}${v} ${op} ${this.int(2)};\n`;
    }
    if (k === 2) {
      const c = this.bool(2);
      const n = 1 + this.roll(3);
      const then = this.block(indent + "  ", n, loops);
      if (this.roll(2) === 0)
        return `${indent}if (${c}) {\n${then}${indent}}\n`;
      const m = 1 + this.roll(3);
      const otherwise = this.block(indent + "  ", m, loops);
      return `${indent}if (${c}) {\n${then}${indent}} else {\n${otherwise}${indent}}\n`;
    }
    if (k === 3 && loops < 2) {
      const i = this.name("i");
      const n = 2 + this.roll(5);
      this.names.push(i);
      this.assignable.push(false);
      const size = 1 + this.roll(3);
      const body = this.block(indent + "  ", size, loops + 1);
      this.names.pop();
      this.assignable.pop();
      return `${indent}for (let ${i} = 0; ${i} < ${n}; ${i}++) {\n${body}${indent}}\n`;
    }
    if (k === 6) return `${indent}xs.push(${this.int(2)});\n`;
    if (k === 7) {
      const at = this.index(2);
      return `${indent}xs[${at}] = ${this.int(2)};\n`;
    }
    if (k >= 8) {
      const a = this.int(3);
      return `${indent}out += \`\${${a}} \${${this.bool(2)}}\\n\`;\n`;
    }
    const v = this.name("v");
    const init = this.int(2);
    this.names.push(v);
    this.assignable.push(true);
    return `${indent}let ${v} = ${init};\n`;
  }

  helper(this: Mut<this>): string {
    this.names = ["a", "b"];
    this.assignable = [false, false];
    const size = 1 + this.roll(4);
    const body = this.block("  ", size, 0);
    const ret = this.int(3);
    const text = `function f${this.helpers}(a: i64, b: i64): i64 {\n${body}  return ${ret};\n}\n`;
    this.helpers++;
    return text;
  }

  run(this: Mut<this>): string {
    this.names = [];
    this.assignable = [];
    this.inRun = true;
    const first = this.literal();
    const size = 4 + this.roll(8);
    const body = this.block("  ", size, 0);
    this.inRun = false;
    return `function run(): string {\n  let out = "";\n  let xs: i64[] = [${first}, ${this.literal()}];\n${body}  out += \`\${xs.length}\\n\`;\n  return out;\n}\n`;
  }
}

// The program for `seed`, with its `main` printing `run()` computed at run time, or with
// `comptime` in the comptime interpreter while compiling.
export function program(seed: i64, comptime: boolean): string {
  let g = new Writer(seed);
  let out = `// seed: ${seed}\n${SHARED}${LENT}${KEYS}${ENUMS}${PARTS}${NULLS}`;
  const helpers = g.roll(4);
  for (let i = 0; i < helpers; i++) out += g.helper();
  out += g.run();
  return (
    out +
    `function main() { console.log(${comptime ? "comptime " : ""}run()); }\n`
  );
}

// How one side ended: `ok` with what it printed, `panic` with the reason, `limit` when the
// interpreter stopped at its step or depth limit, or `broken` with what went wrong otherwise.
export type Ending = { kind: string; text: string };

function lineAfter(text: string, marker: string): string {
  const at = text.indexOf(marker);
  if (at < 0) return "";
  const rest = text.slice(at + (marker.length as i64));
  const end = rest.indexOf("\n");
  return (end < 0 ? rest : rest.slice(0, end)).trim();
}

// A native run: exit 101 and the line after `panicked at <file>:<line>:<col>:` is a panic.
export function nativeEnding(
  code: i64,
  stdout: string,
  stderr: string,
): Ending {
  if (code === 0) return { kind: "ok", text: stdout };
  if (code === 101 && stderr.includes("panicked at ")) {
    const at = stderr.indexOf("panicked at ");
    return { kind: "panic", text: lineAfter(stderr.slice(at), "\n") };
  }
  return { kind: "broken", text: `exit ${code}: ${stderr.trim()}` };
}

// A comptime build that failed: a panic while compiling is the build's error naming it.
export function comptimeFailure(stderr: string): Ending {
  const reason = lineAfter(stderr, "this comptime code panicked: ");
  if (reason !== "") return { kind: "panic", text: reason };
  if (
    stderr.includes("this comptime code took more than") ||
    stderr.includes("this comptime code nests calls more than")
  )
    return { kind: "limit", text: "" };
  return { kind: "broken", text: stderr.trim() };
}

// What differs between the two endings, or "" when they agree.
export function difference(native: Ref<Ending>, comptime: Ref<Ending>): string {
  if (native.kind === comptime.kind && native.text === comptime.text) return "";
  return `native ${native.kind}: ${native.text.trim()}\ncomptime ${comptime.kind}: ${comptime.text.trim()}`;
}
