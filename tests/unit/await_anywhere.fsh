import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string, expectedStdout: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-await-anywhere-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name}: warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name}: stderr`);
    same(text(ran.stdout), expectedStdout, `${name}: stdout`);
  } catch (e) {
    assert(false, `${name}: ${e.message}`);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function expectCheckError(
  name: string,
  src: string,
  substrings: string[],
): void {
  let dir = "";
  let caught = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-await-anywhere-err-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    try {
      checkProgram(cachedSession(), program);
    } catch (e) {
      if (e instanceof CompileError) caught = e.message;
      else caught = e.message;
    }
  } catch (e) {
    assert(false, `${name}: setup failed: ${e.message}`);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  assert(caught !== "", `${name}: expected compile error, but check succeeded`);
  for (const sub of substrings) {
    assert(
      caught.includes(sub),
      `${name}: expected error containing '${sub}', got: ${caught}`,
    );
  }
}

test("short-circuiting ??, &&, ||, ?:, ?., and logical assignment with await", () => {
  runProgram(
    "short_circuit_await",
    `
class Cache {
  items: Map<string, string> = new Map();
  get(id: string): string | undefined {
    const v = this.items.get(id);
    if (v === undefined) return undefined;
    return v.clone();
  }
}

class Greeter {
  prefix: string;
  constructor(prefix: string) {
    this.prefix = prefix;
  }
  greet(name: string): string {
    return \`\${this.prefix}:\${name}\`;
  }
  record(out: Mut<string[]>, msg: string): void {
    out.push(\`\${this.prefix}:\${msg}\`);
  }
}

async function load(log: Mut<string[]>, id: string): Promise<string> {
  log.push(\`load:\${id}\`);
  await sleep(1);
  return \`loaded:\${id}\`;
}

async function checkBool(log: Mut<string[]>, tag: string, val: boolean): Promise<boolean> {
  log.push(\`bool:\${tag}\`);
  await sleep(1);
  return val;
}

async function makeStr(log: Mut<string[]>, tag: string): Promise<string> {
  log.push(\`str:\${tag}\`);
  await sleep(1);
  return tag;
}

async function makeIdx(log: Mut<string[]>, idx: i64): Promise<i64> {
  log.push(\`idx:\${idx}\`);
  await sleep(1);
  return idx;
}

async function main(): Promise<void> {
  let log: string[] = [];
  let cache = new Cache();
  cache.items.set("hit", "cached");

  // ?? short-circuits on hit, evaluates on miss
  const v1 = cache.get("hit") ?? (await load(log, "hit"));
  const v2 = cache.get("miss") ?? (await load(log, "miss"));
  console.log(\`nullish:\${v1},\${v2}\`);

  // && short-circuits on false, evaluates on true
  const a1 = false && (await checkBool(log, "and-skip", true));
  const a2 = true && (await checkBool(log, "and-run", true));
  const a3 = (await checkBool(log, "and-l1", false)) && (await checkBool(log, "and-r1", true));
  const a4 = (await checkBool(log, "and-l2", true)) && (await checkBool(log, "and-r2", false));
  console.log(\`and:\${a1},\${a2},\${a3},\${a4}\`);

  // || short-circuits on true, evaluates on false
  const o1 = true || (await checkBool(log, "or-skip", false));
  const o2 = false || (await checkBool(log, "or-run", true));
  const o3 = (await checkBool(log, "or-l1", true)) || (await checkBool(log, "or-r1", false));
  console.log(\`or:\${o1},\${o2},\${o3}\`);

  // ?: only runs the taken branch, including union/optional branch types
  const c1 = true ? (await makeStr(log, "then")) : (await makeStr(log, "else-skip"));
  const c2 = false ? (await makeStr(log, "then-skip")) : (await makeStr(log, "else"));
  const c3: string | undefined = true ? (await makeStr(log, "opt-yes")) : undefined;
  const c4: string | undefined = false ? (await makeStr(log, "opt-no")) : undefined;
  console.log(\`cond:\${c1},\${c2},\${c3 ?? "none"},\${c4 ?? "none"}\`);

  // ?. skips argument await when base is undefined, runs when defined
  const gNone: Greeter | undefined = undefined;
  const gSome: Greeter | undefined = new Greeter("hi");
  const m1 = gNone?.greet(await makeStr(log, "opt-skip"));
  const m2 = gSome?.greet(await makeStr(log, "opt-run"));
  gNone?.record(log, await makeStr(log, "void-skip"));
  gSome?.record(log, await makeStr(log, "void-run"));
  const arrNone: i64[] | undefined = undefined;
  const arrSome: i64[] | undefined = [10, 20, 30];
  const ix1 = arrNone?.[await makeIdx(log, 1)];
  const ix2 = arrSome?.[await makeIdx(log, 2)];
  console.log(\`chain:\${m1 ?? "none"},\${m2 ?? "none"},\${ix1 ?? -1},\${ix2 ?? -1}\`);

  // ??=, &&=, ||= with await
  let slot: string | undefined = "kept";
  slot ??= await makeStr(log, "assign-skip");
  let empty: string | undefined = undefined;
  empty ??= await makeStr(log, "assign-run");
  let flag = false;
  flag &&= await checkBool(log, "and-assign-skip", true);
  flag ||= await checkBool(log, "or-assign-run", true);
  console.log(\`assign:\${slot},\${empty ?? "none"},\${flag}\`);

  console.log(\`log:\${log.join("|")}\`);
}
`,
    "nullish:cached,loaded:miss\n" +
      "and:false,true,false,false\n" +
      "or:true,true,true\n" +
      "cond:then,else,opt-yes,none\n" +
      "chain:none,hi:opt-run,-1,30\n" +
      "assign:kept,assign-run,true\n" +
      "log:load:miss|bool:and-run|bool:and-l1|bool:and-l2|bool:and-r2|bool:or-run|bool:or-l1|str:then|str:else|str:opt-yes|str:opt-run|str:void-run|hi:void-run|idx:2|str:assign-run|bool:or-assign-run\n",
  );
});

test("await after calls, assignments, updates, and nested expressions preserves left-to-right order", () => {
  runProgram(
    "effects_before_await",
    `
function step(log: Mut<string[]>, tag: string, val: i64): i64 {
  log.push(tag);
  return val;
}

async function stepAsync(log: Mut<string[]>, tag: string, val: i64): Promise<i64> {
  log.push(\`start:\${tag}\`);
  await sleep(1);
  log.push(\`end:\${tag}\`);
  return val;
}

function combine(a: i64, b: i64, c: i64): i64 {
  return a * 100 + b * 10 + c;
}

async function main(): Promise<void> {
  let log: string[] = [];

  // Call before await in argument list
  const r1 = combine(
    step(log, "s1", 1),
    await stepAsync(log, "a1", 2),
    await stepAsync(log, "a2", 3),
  );
  console.log(\`r1:\${r1}\`);

  // Binary expression mixing calls and awaits
  const r2 =
    step(log, "b1", 10) +
    (await stepAsync(log, "b2", 20)) +
    step(log, "b3", 30) +
    (await stepAsync(log, "b4", 40));
  console.log(\`r2:\${r2}\`);

  // Assignment and update before await
  let y: i64 = 0;
  let x: i64 = 0;
  x = (y = step(log, "assign-y", 5)) + (await stepAsync(log, "after-assign", 7));
  console.log(\`xy:\${x},\${y}\`);

  // Index update before await
  let arr: i64[] = [0, 0, 0];
  let idx: i64 = 0;
  arr[idx++] = await stepAsync(log, "elem0", 11);
  arr[idx++] = await stepAsync(log, "elem1", 22);
  console.log(\`arr:\${arr[0]},\${arr[1]},\${idx}\`);

  // Nested pause inside a call before another pause
  const r3 = combine(
    step(log, "outer", 4),
    combine(
      step(log, "inner1", 1),
      await stepAsync(log, "innerA", 2),
      step(log, "inner2", 3),
    ),
    await stepAsync(log, "outerA", 5),
  );
  console.log(\`r3:\${r3}\`);

  // Object and array literals with effects before await
  const obj = { a: step(log, "oa", 1), b: await stepAsync(log, "ob", 2) };
  const list = [step(log, "la", 3), await stepAsync(log, "lb", 4)];
  console.log(\`lit:\${obj.a},\${obj.b},\${list[0]},\${list[1]}\`);

  console.log(\`log:\${log.join("|")}\`);
}
`,
    "r1:123\n" +
      "r2:100\n" +
      "xy:12,5\n" +
      "arr:11,22,2\n" +
      "r3:1635\n" +
      "lit:1,2,3,4\n" +
      "log:s1|start:a1|end:a1|start:a2|end:a2|b1|start:b2|end:b2|b3|start:b4|end:b4|assign-y|start:after-assign|end:after-assign|start:elem0|end:elem0|start:elem1|end:elem1|outer|inner1|start:innerA|end:innerA|inner2|start:outerA|end:outerA|oa|start:ob|end:ob|la|start:lb|end:lb\n",
  );
});

test("runtime-optional parameters, sequence expressions, and indexed logical assignment with await", () => {
  runProgram(
    "optional_params_seq_and_indexed_assign",
    `
class Box {
  label: string;
  constructor(label: string) {
    this.label = label;
  }
  format(suffix: string): string {
    return \`\${this.label}-\${suffix}\`;
  }
}

async function fetchStr(log: Mut<string[]>, tag: string): Promise<string> {
  log.push(\`fetch:\${tag}\`);
  await sleep(1);
  return tag;
}

async function fetchBool(log: Mut<string[]>, tag: string, v: boolean): Promise<boolean> {
  log.push(\`bool:\${tag}\`);
  await sleep(1);
  return v;
}

function note(log: Mut<string[]>, tag: string): void {
  log.push(tag);
}

async function useOptionalParams(
  log: Mut<string[]>,
  val: string | undefined,
  box: Box | undefined,
  slot: string | undefined,
): Promise<string> {
  const a = val ?? (await fetchStr(log, "fallback"));
  const b = box?.format(await fetchStr(log, "sfx"));
  let s = slot;
  s ??= await fetchStr(log, "fill");
  return \`\${a}|\${b ?? "none"}|\${s ?? "none"}\`;
}

async function main(): Promise<void> {
  let log: string[] = [];

  const p1 = await useOptionalParams(log, "given", new Box("B"), "kept");
  const p2 = await useOptionalParams(log, undefined, undefined, undefined);
  console.log(\`p1:\${p1}\`);
  console.log(\`p2:\${p2}\`);

  // Direct sequence expression statement with discarded effect and discarded branch before await
  let seqDone = false;
  note(log, "seq-eff"),
    (true && (await fetchBool(log, "seq-br", true))),
    (seqDone = await fetchBool(log, "seq-end", true));
  console.log(\`seqDone:\${seqDone}\`);

  // Sequence expressions in for-loop update with effects and short-circuiting branches before await
  let seqCount = 0;
  for (
    let i = 0;
    i < 2;
    note(log, \`seq-\${i}\`), (i === 1 && (await fetchBool(log, "seq-and", true))), seqCount++, i++
  ) {
    log.push(\`iter:\${i}\`);
  }
  console.log(\`seqCount:\${seqCount}\`);

  // Indexed logical assignment evaluates index side effect exactly once
  let slots: (string | undefined)[] = ["present", undefined];
  let idx: i64 = 0;
  slots[idx++] ??= await fetchStr(log, "slot0-skip");
  slots[idx++] ??= await fetchStr(log, "slot1-fill");
  console.log(\`slots:\${slots[0] ?? "none"},\${slots[1] ?? "none"},\${idx}\`);

  console.log(\`log:\${log.join("|")}\`);
}
`,
    "p1:given|B-sfx|kept\n" +
      "p2:fallback|none|fill\n" +
      "seqDone:true\n" +
      "seqCount:2\n" +
      "slots:present,slot1-fill,2\n" +
      "log:fetch:sfx|fetch:fallback|fetch:fill|seq-eff|bool:seq-br|bool:seq-end|iter:0|seq-0|iter:1|seq-1|bool:seq-and|fetch:slot1-fill\n",
  );
});

test("while, do-while, and for loop conditions and updates with await, break, continue, and labels", () => {
  runProgram(
    "pausing_loops_await",
    `
async function checkLt(n: i64, limit: i64): Promise<boolean> {
  await sleep(1);
  return n < limit;
}

async function inc(n: i64): Promise<i64> {
  await sleep(1);
  return n + 1;
}

async function main(): Promise<void> {
  // while with await condition + continue + break
  let w = 0;
  let wOut: i64[] = [];
  while (await checkLt(w, 6)) {
    w++;
    if (w === 2) continue;
    if (w === 5) break;
    wOut.push(w);
  }
  console.log(\`while:\${wOut.join(",")}\`);

  // do-while with await condition + continue (must still run condition!)
  let d = 0;
  let dOut: i64[] = [];
  do {
    d++;
    if (d === 2) continue;
    dOut.push(d);
  } while (await checkLt(d, 4));
  console.log(\`do:\${dOut.join(",")}\`);

  // for with await in init, test, and update + continue + break
  let fOut: i64[] = [];
  for (let i = await inc(-1); await checkLt(i, 6); i = await inc(i)) {
    if (i === 1) continue;
    if (i === 4) break;
    fOut.push(i);
  }
  console.log(\`for:\${fOut.join(",")}\`);

  // labeled loop with continue outer and break outer
  let lOut: string[] = [];
  let row = 0;
  outer: while (await checkLt(row, 4)) {
    const r = row;
    row++;
    for (let col = 0; await checkLt(col, 3); col = await inc(col)) {
      if (r === 1 && col === 1) continue outer;
      if (r === 3 && col === 0) break outer;
      lOut.push(\`\${r}-\${col}\`);
    }
  }
  console.log(\`labeled:\${lOut.join(",")}\`);
}
`,
    "while:1,3,4\n" +
      "do:1,3,4\n" +
      "for:0,2,3\n" +
      "labeled:0-0,0-1,0-2,1-0,2-0,2-1,2-2\n",
  );
});

test("yield in short-circuiting expressions, after calls, and in loop conditions", () => {
  runProgram(
    "yield_anywhere",
    `
function step(log: Mut<string[]>, tag: string, v: i64): i64 {
  log.push(tag);
  return v;
}

function* gen(): Generator<i64, string, i64> {
  let log: string[] = [];

  // ?? with yield (hit skips yield, miss yields)
  const a: i64 | undefined = 10;
  const b: i64 | undefined = undefined;
  const r1 = a ?? (yield 1);
  const r2 = b ?? (yield 2);

  // && and || with yield
  const c1 = false && (yield 3) > 0;
  const c2 = true && (yield 4) > 0;
  const c3 = true || (yield 5) > 0;
  const c4 = false || (yield 6) > 0;

  // ?: with yield
  const t1 = true ? (yield 7) : (yield 8);
  const t2 = false ? (yield 9) : (yield 10);

  // call before yield
  const sum = step(log, "before", 100) + (yield 11);

  // while loop with yield in condition
  let count = 0;
  while ((yield 20 + count) > 0) {
    count++;
  }

  return \`\${r1},\${r2},\${c1},\${c2},\${c3},\${c4},\${t1},\${t2},\${sum},\${count},\${log.join("|")}\`;
}

function main(): void {
  let it = gen();
  let yielded: i64[] = [];
  // Inputs sent back for each yield:
  // yield 2 -> 20
  // yield 4 -> 1 (>0 true)
  // yield 6 -> 0 (>0 false)
  // yield 7 -> 70
  // yield 10 -> 100
  // yield 11 -> 5
  // yield 20 -> 1 (loop iter 1)
  // yield 21 -> 1 (loop iter 2)
  // yield 22 -> 0 (loop ends)
  const inputs: i64[] = [0, 20, 1, 0, 70, 100, 5, 1, 1, 0];
  let idx: usize = 0;
  let result = "";
  while (true) {
    const step = it.next(inputs[idx]!);
    idx++;
    if (step.done) {
      result = step.value;
      break;
    }
    yielded.push(step.value);
  }
  console.log(\`yielded:\${yielded.join(",")}\`);
  console.log(\`result:\${result}\`);
}
`,
    "yielded:2,4,6,7,10,11,20,21,22\n" +
      "result:10,20,false,true,true,false,70,100,105,2,before\n",
  );
});

test("borrow checking across pauses in short-circuit expressions", () => {
  expectCheckError(
    "borrow_temp_in_short_circuit",
    `
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
async function readBox(b: Ref<Box>): Promise<i64> {
  await sleep(1);
  return b.v;
}
async function main(): Promise<void> {
  const cond = true;
  const x = cond && (await readBox(new Box(1))) > 0;
  console.log(x);
}
`,
    ["the awaited Promise would keep borrowing this temporary"],
  );

  expectCheckError(
    "mutate_while_borrowed_across_short_circuit",
    `
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
async function change(f: () => void): Promise<i64> {
  await sleep(1);
  f();
  return 1;
}
async function main(): Promise<void> {
  let b = new Box(1);
  const r: Ref<Box> = b;
  const cond = true;
  const x = cond ? (await change(() => { b.v = 2; })) : 0;
  console.log(r.v, x);
}
`,
    ["borrow"],
  );
});
