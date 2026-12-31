// Relational comparisons (<, <=, >, >=) and subtraction (-) on std Date values.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-date-cmp-sub-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, [], { env: { FISH_LEAKS: "1" } });
    const err = decode(ran.stderr);
    assert(
      ran.status === 0,
      `${name} exited with ${ran.status ?? -1}:\n${err}`,
    );
    same(err, "", `${name} stderr`);
    return decode(ran.stdout);
  } finally {
    removed(dir);
  }
}

function expectError(name: string, src: string, code: string): void {
  const dir = scratch(`fish-date-cmp-sub-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    let gotCode = "";
    let gotMsg = "";
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      if (e instanceof CompileError) {
        gotCode = e.code;
        gotMsg = e.message;
      } else {
        gotMsg = e.message;
      }
    }
    assert(
      gotCode !== "",
      `${name}: expected compile error ${code}, but succeeded`,
    );
    same(gotCode, code, `${name} error code (message: ${gotMsg})`);
  } finally {
    removed(dir);
  }
}

test("Date relational comparisons (<, <=, >, >=) and subtraction (-) execute accurately", () => {
  const out = runProgram(
    "compare_and_subtract",
    `
type Timestamp = Date;

function cmpRefs(a: Ref<Date>, b: Ref<Date>): string {
  return \`\${a < b} \${a <= b} \${a > b} \${a >= b} \${b - a}\`;
}

function cmpMut(a: Mut<Date>, b: Ref<Date>): i64 {
  const before = a < b;
  a.setTime(b.getTime());
  const equal = a <= b && a >= b && !(a < b) && !(a > b);
  return before && equal ? b - a : -1;
}

function main() {
  const early = new Date("2024-01-01T00:00:00.000Z");
  const sameEarly = new Date("2024-01-01T00:00:00.000Z");
  const late = new Date("2024-01-02T00:00:00.500Z");

  // Earlier vs later
  console.log(early < late, early <= late, early > late, early >= late);
  // Equal dates
  console.log(early < sameEarly, early <= sameEarly, early > sameEarly, early >= sameEarly);
  // Later vs earlier
  console.log(late < early, late <= early, late > early, late >= early);

  // Equality operators unchanged
  console.log(early === sameEarly, early === late, early !== late);

  // Subtraction yields i64 milliseconds (positive, zero, negative)
  const pos: i64 = late - early;
  const zero: i64 = early - sameEarly;
  const neg: i64 = early - late;
  console.log(pos, zero, neg);

  // Negative (pre-epoch), epoch, and extreme Date bounds
  const minD = new Date(-8640000000000000);
  const preEpoch = new Date(-1000);
  const epoch = new Date(0);
  const maxD = new Date(8640000000000000);
  console.log(minD < preEpoch, preEpoch < epoch, epoch < maxD, maxD - minD);

  // Temporaries, Ref<Date>, Mut<Date>, and type alias
  console.log(new Date(100) < new Date(200), new Date(500) - new Date(125));
  console.log(cmpRefs(early, late));
  let m = new Date(1000);
  console.log(cmpMut(m, late));
  const aliasA: Timestamp = new Date(10);
  const aliasB: Timestamp = new Date(25);
  console.log(aliasA < aliasB, aliasB - aliasA);

  // Operands are borrowed, not moved, so they remain usable afterward
  console.log(early.getTime(), late.getTime());

  // Left-to-right evaluation order preserved
  let order: string[] = [];
  const make = (tag: string, ms: i64): Date => {
    order.push(tag);
    return new Date(ms);
  };
  const r1 = make("L1", 10) > make("R1", 5);
  const r2 = make("L2", 20) - make("R2", 5);
  console.log(r1, r2, order.join(","));
}
`,
  );
  same(
    out,
    [
      "true true false false",
      "false true false true",
      "false false true true",
      "true false true",
      "86400500 0 -86400500",
      "true true true 17280000000000000",
      "true 375",
      "true true false false 86400500",
      "0",
      "true 15",
      "1704067200000 1704153600500",
      "true 15 L1,R1,L2,R2",
      "",
    ].join("\n"),
    "date compare and subtract output",
  );
});

test("invalid Date operator combinations and user-defined Date class are still refused", () => {
  expectError(
    "date_plus_date",
    `function main() { const x = new Date(1) + new Date(2); console.log(x); }`,
    "E0103",
  );
  expectError(
    "date_mul_date",
    `function main() { const x = new Date(1) * new Date(2); console.log(x); }`,
    "E0103",
  );
  expectError(
    "date_lt_i64",
    `function main() { const x = new Date(1) < 2; console.log(x); }`,
    "E0103",
  );
  expectError(
    "i64_lt_date",
    `function main() { const x = 2 < new Date(1); console.log(x); }`,
    "E0103",
  );
  expectError(
    "date_sub_i64",
    `function main() { const x = new Date(1) - 2; console.log(x); }`,
    "E0103",
  );
  expectError(
    "i64_sub_date",
    `function main() { const x = 2 - new Date(1); console.log(x); }`,
    "E0103",
  );
  expectError(
    "date_lt_option",
    `function f(a: Date, b: Date | null): boolean { return a < b; }`,
    "E0108",
  );
  expectError(
    "date_sub_option",
    `function f(a: Date, b: Date | null): i64 { return a - b; }`,
    "E0108",
  );
  expectError(
    "user_date_lt",
    `class Date { x: i64 = 0; }
function main() { const a = new Date(); const b = new Date(); console.log(a < b); }`,
    "E0103",
  );
  expectError(
    "user_date_sub",
    `class Date { x: i64 = 0; }
function main() { const a = new Date(); const b = new Date(); console.log(a - b); }`,
    "E0103",
  );
});
