// Tests for incremental unit emission and overlapped clang execution while codegen runs.
import assert from "std:assert";
import { spawnSync } from "std:child_process";
import { existsSync, mkdtempSync, rmSync, statSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  cachedSession,
  objectPath,
  StreamingClangPool,
  type Unit,
} from "../../src/mathlib.fsh";
import {
  STD_GROUP,
  StreamUnits,
  writtenSymbolKey,
  type EmittedUnit,
  type UnitSink,
} from "../../src/streamunits.fsh";
import { codegenCheckedWithSink } from "../../src/codegen.fsh";
import { analyze } from "../../src/analysis.fsh";
import { newSession } from "../../src/compilation.fsh";

class CollectingSink implements UnitSink {
  units: EmittedUnit[];
  constructor() {
    this.units = [];
  }
  onUnit(this: Mut<this>, u: EmittedUnit): void {
    this.units.push(u);
  }
}

function drainInto(
  su: Mut<StreamUnits>,
  events: Mut<string[]>,
  units: Mut<EmittedUnit[]>,
): void {
  for (const u of su.takeReady()) {
    events.push(`flush:${u.name}`);
    units.push(u.clone());
  }
}

test("StreamUnits flushes std and file units incrementally before later groups are emitted", () => {
  let events: string[] = [];
  let units: EmittedUnit[] = [];
  let su = new StreamUnits({
    stdKeys: new Set<string>(["fsh.std_fn"]),
    ownKeys: new Set<string>(["fsh.a1", "fsh.a2", "fsh.b1", "fsh.main"]),
    limit: 120 as usize,
    unwind: false,
    fold: false,
    resolveDecl: (k: string): string | undefined => {
      if (k === "fsh.b1") return 'declare void @"fsh.b1"()';
      if (k === "fsh.a1") return 'declare void @"fsh.a1"()';
      return undefined;
    },
    resolveType: (_n: string): string | undefined => undefined,
  });

  su.beginGroup(STD_GROUP);
  events.push("emit:std");
  su.addInstanceOutput(
    [
      'define internal void @"fsh.std_fn"() {\nentry:\n  ret void\n}',
      'define internal void @"fsh.std_glue"() {\nentry:\n  call void @"fsh.std_fn"()\n  ret void\n}',
    ],
    [],
    [],
    [],
  );
  drainInto(su, events, units);
  su.finishGroup();
  drainInto(su, events, units);

  su.beginGroup("a.fsh");
  events.push("emit:a1");
  su.addInstanceOutput(
    [
      'define internal void @"fsh.a1"() {\nentry:\n  call void @"fsh.std_fn"()\n  call void @"fsh.b1"()\n  ret void\n}',
    ],
    [],
    [],
    [],
  );
  drainInto(su, events, units);
  events.push("emit:a2");
  su.addInstanceOutput(
    [
      'define internal void @"fsh.a2"() {\nentry:\n  call void @"fsh.a1"()\n  ret void\n}',
    ],
    [],
    [],
    [],
  );
  drainInto(su, events, units);
  su.finishGroup();
  drainInto(su, events, units);

  su.beginGroup("b.fsh");
  events.push("emit:b1");
  su.addInstanceOutput(
    ['define internal void @"fsh.b1"() {\nentry:\n  ret void\n}'],
    [],
    [],
    [],
  );
  drainInto(su, events, units);
  su.finishGroup();
  drainInto(su, events, units);

  events.push("emit:program");
  const res = su.finishProgram(
    [
      'define internal void @"fsh.main"() {\nentry:\n  call void @"fsh.a1"()\n  call void @"fsh.a2"()\n  ret void\n}',
    ],
    [],
    [],
    [],
    [],
  );
  drainInto(su, events, units);

  assert(res.splitMode, "expected split mode");
  assert(
    res.flushedCount === 5,
    `expected 5 flushed units (std, std-2, file-a.fsh, file-a.fsh_2, file-b.fsh), got ${res.flushedCount}`,
  );
  const idxFlushStd = events.indexOf("flush:std");
  const idxFlushStd2 = events.indexOf("flush:std-2");
  const idxEmitA1 = events.indexOf("emit:a1");
  const idxFlushA = events.indexOf("flush:file-a.fsh");
  const idxFlushA2 = events.indexOf("flush:file-a.fsh_2");
  const idxEmitB1 = events.indexOf("emit:b1");
  const idxFlushB = events.indexOf("flush:file-b.fsh");
  const idxEmitProg = events.indexOf("emit:program");
  assert(idxFlushStd >= 0 && idxFlushStd < idxFlushStd2, events.join(", "));
  assert(idxFlushStd2 >= 0 && idxFlushStd2 < idxEmitA1, events.join(", "));
  assert(idxFlushA >= 0 && idxFlushA < idxFlushA2, events.join(", "));
  assert(idxFlushA2 >= 0 && idxFlushA2 < idxEmitB1, events.join(", "));
  assert(idxFlushB >= 0 && idxFlushB < idxEmitProg, events.join(", "));

  const aUnit = units.find((u) => u.name === "file-a.fsh")!;
  assert(
    aUnit.text.includes('declare void @"fsh.b1"()'),
    `missing forward decl in a.fsh:\n${aUnit.text}`,
  );
  assert(
    aUnit.text.includes('declare void @"fsh.std_fn"()'),
    `missing std decl in a.fsh:\n${aUnit.text}`,
  );
});

test("std glue referencing program symbols is deferred to program while pure std glue stays in std", () => {
  let units: EmittedUnit[] = [];
  let su = new StreamUnits({
    stdKeys: new Set<string>(["fsh.std_map"]),
    ownKeys: new Set<string>(["fsh.user_cb", "fsh.main"]),
    limit: 0 as usize,
    unwind: false,
    fold: false,
    resolveDecl: (k: string): string | undefined => {
      if (k === "fsh.user_cb") return 'declare void @"fsh.user_cb"()';
      return undefined;
    },
    resolveType: (_n: string): string | undefined => undefined,
  });

  su.addInitialGlobal("@fsh.tls.slot = internal thread_local global i64 0");

  su.beginGroup(STD_GROUP);
  su.addInstanceOutput(
    [
      'define internal void @"fsh.std_map"() {\nentry:\n  %t = load i64, ptr @fsh.tls.slot\n  call void @"fsh.glue_pure"()\n  call void @"fsh.glue_thunk"()\n  ret void\n}',
      'define internal void @"fsh.glue_pure"() {\nentry:\n  ret void\n}',
      'define internal void @"fsh.glue_thunk"() {\nentry:\n  call void @"fsh.user_cb"()\n  ret void\n}',
    ],
    ['@.str.1 = private unnamed_addr constant [3 x i8] c"hi\\00"'],
    [],
    [],
  );
  su.finishGroup();
  for (const u of su.takeReady()) units.push(u.clone());

  su.beginGroup("user.fsh");
  su.addInstanceOutput(
    ['define internal void @"fsh.user_cb"() {\nentry:\n  ret void\n}'],
    [],
    [],
    [],
  );
  su.finishGroup();
  for (const u of su.takeReady()) units.push(u.clone());

  const res = su.finishProgram(
    [
      'define internal void @"fsh.main"() {\nentry:\n  call void @"fsh.std_map"()\n  ret void\n}',
    ],
    [],
    [],
    [],
    [],
  );
  for (const u of su.takeReady()) units.push(u.clone());

  const stdUnit = units.find((u) => u.name === "std")!;
  assert(
    stdUnit.text.includes('define void @"fsh.std_map"()'),
    `std_map should be defined in std:\n${stdUnit.text}`,
  );
  assert(
    stdUnit.text.includes('define void @"fsh.glue_pure"()'),
    `pure std glue should stay in std:\n${stdUnit.text}`,
  );
  assert(
    !stdUnit.text.includes('define void @"fsh.glue_thunk"()') &&
      stdUnit.text.includes('declare void @"fsh.glue_thunk"()'),
    `program-referencing glue must be declared (not defined) in std:\n${stdUnit.text}`,
  );
  assert(
    stdUnit.text.includes("@fsh.tls.slot = external thread_local global i64"),
    `thread_local global must be external in std:\n${stdUnit.text}`,
  );
  assert(
    res.program.includes('define void @"fsh.glue_thunk"()'),
    `deferred glue must be defined in program:\n${res.program}`,
  );
  assert(
    res.program.includes("@fsh.tls.slot = thread_local global i64 0"),
    `thread_local global must be defined in program:\n${res.program}`,
  );
});

test("shared generic deduplication rewrites later units and preserves already-flushed references", () => {
  let units: EmittedUnit[] = [];
  let su = new StreamUnits({
    stdKeys: new Set<string>(["fsh.std_id#111111", "fsh.std_id#222222"]),
    ownKeys: new Set<string>([
      "fsh.caller_early",
      "fsh.keep#aaaaaa",
      "fsh.keep#bbbbbb",
      "fsh.merge#aaaaaa",
      "fsh.merge#bbbbbb",
      "fsh.main",
    ]),
    limit: 0 as usize,
    unwind: false,
    fold: false,
    resolveDecl: (k: string): string | undefined => {
      if (k === "fsh.keep#bbbbbb") return 'declare i64 @"fsh.keep#bbbbbb"(i64)';
      return undefined;
    },
    resolveType: (_n: string): string | undefined => undefined,
  });

  su.beginGroup(STD_GROUP);
  su.addInstanceOutput(
    [
      'define internal i64 @"fsh.std_id#111111"(i64 %x) {\nentry:\n  ret i64 %x\n}',
      'define internal i64 @"fsh.std_id#222222"(i64 %x) {\nentry:\n  ret i64 %x\n}',
    ],
    [],
    [],
    [],
  );
  su.finishGroup();
  for (const u of su.takeReady()) units.push(u.clone());

  su.beginGroup("early.fsh");
  su.addInstanceOutput(
    [
      'define internal i64 @"fsh.caller_early"(i64 %x) {\nentry:\n  %r = call i64 @"fsh.keep#bbbbbb"(i64 %x)\n  ret i64 %r\n}',
    ],
    [],
    [],
    [],
  );
  su.finishGroup();
  for (const u of su.takeReady()) units.push(u.clone());

  su.beginGroup("gen.fsh");
  su.addInstanceOutput(
    [
      'define internal i64 @"fsh.keep#aaaaaa"(i64 %x) {\nentry:\n  ret i64 %x\n}',
      'define internal i64 @"fsh.keep#bbbbbb"(i64 %x) {\nentry:\n  ret i64 %x\n}',
      'define internal i64 @"fsh.merge#aaaaaa"(i64 %x) {\nentry:\n  ret i64 %x\n}',
      'define internal i64 @"fsh.merge#bbbbbb"(i64 %x) {\nentry:\n  ret i64 %x\n}',
    ],
    [],
    [],
    [],
  );
  su.finishGroup();
  for (const u of su.takeReady()) units.push(u.clone());

  const res = su.finishProgram(
    [
      'define internal i64 @"fsh.main"() {\nentry:\n  %a = call i64 @"fsh.merge#bbbbbb"(i64 7)\n  ret i64 %a\n}',
    ],
    [],
    [],
    [],
    [],
  );
  for (const u of su.takeReady()) units.push(u.clone());

  const stdUnit = units.find((u) => u.name === "std")!;
  assert(
    stdUnit.text.includes('define i64 @"fsh.std_id#111111"') &&
      stdUnit.text.includes('define i64 @"fsh.std_id#222222"'),
    `std instances must not merge:\n${stdUnit.text}`,
  );
  const genUnit = units.find((u) => u.name === "file-gen.fsh")!;
  assert(
    genUnit.text.includes('define i64 @"fsh.keep#aaaaaa"') &&
      genUnit.text.includes('define i64 @"fsh.keep#bbbbbb"'),
    `already-referenced symbol must be preserved:\n${genUnit.text}`,
  );
  assert(
    genUnit.text.includes('define i64 @"fsh.merge#aaaaaa"') &&
      !genUnit.text.includes("fsh.merge#bbbbbb"),
    `unreferenced duplicate generic must merge:\n${genUnit.text}`,
  );
  assert(
    res.program.includes('call i64 @"fsh.merge#aaaaaa"(i64 7)') &&
      !res.program.includes("fsh.merge#bbbbbb"),
    `later unit must rewrite calls to merged symbol:\n${res.program}`,
  );
  assert(
    writtenSymbolKey("fsh.foo<Box<i64>>#abc123") === "fsh.foo",
    writtenSymbolKey("fsh.foo<Box<i64>>#abc123"),
  );
});

test("deferUntilBytes stays single-module below threshold and streams once exceeded", () => {
  let small = new StreamUnits({
    stdKeys: new Set<string>(),
    ownKeys: new Set<string>(["fsh.a", "fsh.main"]),
    limit: 50 as usize,
    unwind: false,
    fold: false,
    deferUntilBytes: 100000 as usize,
  });
  small.beginGroup("a.fsh");
  small.addInstanceOutput(
    ['define internal void @"fsh.a"() {\nentry:\n  ret void\n}'],
    [],
    [],
    [],
  );
  small.finishGroup();
  assert(small.takeReady().length === 0, "no ready units below threshold");
  const smallRes = small.finishProgram(
    [
      'define internal void @"fsh.main"() {\nentry:\n  call void @"fsh.a"()\n  ret void\n}',
    ],
    [],
    [],
    [],
    [],
  );
  assert(!smallRes.splitMode, "expected single-module mode below threshold");
  assert(small.takeReady().length === 0, "no units should flush below threshold");
  assert(
    smallRes.program.includes('define internal void @"fsh.a"()') &&
      smallRes.program.includes('define internal void @"fsh.main"()'),
    smallRes.program,
  );

  let big = new StreamUnits({
    stdKeys: new Set<string>(),
    ownKeys: new Set<string>(["fsh.a", "fsh.b", "fsh.main"]),
    limit: 50 as usize,
    unwind: false,
    fold: false,
    deferUntilBytes: 60 as usize,
  });
  big.beginGroup("a.fsh");
  big.addInstanceOutput(
    ['define internal void @"fsh.a"() {\nentry:\n  ret void\n}'],
    [],
    [],
    [],
  );
  big.finishGroup();
  assert(big.takeReady().length === 0, "still below threshold after a.fsh");
  big.beginGroup("b.fsh");
  big.addInstanceOutput(
    ['define internal void @"fsh.b"() {\nentry:\n  ret void\n}'],
    [],
    [],
    [],
  );
  big.finishGroup();
  const ready = big.takeReady();
  assert(
    ready.length === 2,
    `expected 2 flushed units after crossing threshold, got ${ready.length}`,
  );
  const bigRes = big.finishProgram(
    ['define internal void @"fsh.main"() {\nentry:\n  ret void\n}'],
    [],
    [],
    [],
    [],
  );
  assert(bigRes.splitMode, "expected split mode once threshold crossed");
});

test("StreamingClangPool overlaps clang execution, respects limits, and matches objectPath cache keys", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-stream-pool-"));
    const prevCache = process.env.FISH_CACHE_DIR;
    process.env.FISH_CACHE_DIR = join(dir, "cache");
    try {
      let session = cachedSession();
      const u1: Unit = {
        name: "unit-one",
        args: ["-x", "ir", "-", "-O0", "-funwind-tables"],
        stdin:
          'define i64 @"stream_test_one"(i64 %x) {\nentry:\n  %y = add i64 %x, 1\n  ret i64 %y\n}\n',
        inputs: [],
      };
      const u2: Unit = {
        name: "unit-two",
        args: ["-x", "ir", "-", "-O0", "-funwind-tables"],
        stdin:
          'define i64 @"stream_test_two"(i64 %x) {\nentry:\n  %y = add i64 %x, 2\n  ret i64 %y\n}\n',
        inputs: [],
      };

      const expected1 = objectPath(session, u1);
      const expected2 = objectPath(session, u2);

      let pool = new StreamingClangPool({ cores: 2 as usize });
      const idx1 = pool.submit(session, u1, true);
      assert(idx1 === 0, `expected idx 0, got ${idx1}`);
      assert(
        pool.stats().overlapped >= 1,
        "clang should start immediately while streaming",
      );
      const idx2 = pool.submit(session, u2, true);
      assert(idx2 === 1, `expected idx 1, got ${idx2}`);
      const objs = pool.finish();
      assert(objs.length === 2, `expected 2 objects, got ${objs.length}`);
      assert(objs[0]! === expected1, `${objs[0]!} !== ${expected1}`);
      assert(objs[1]! === expected2, `${objs[1]!} !== ${expected2}`);
      assert(
        existsSync(objs[0]!) && statSync(objs[0]!).size > 0,
        "first object missing or empty",
      );
      assert(
        existsSync(objs[1]!) && statSync(objs[1]!).size > 0,
        "second object missing or empty",
      );

      let pool2 = new StreamingClangPool({ cores: 1 as usize, budget: 1 });
      pool2.submit(session, u1, true);
      pool2.submit(session, u2, true);
      const objs2 = pool2.finish();
      assert(
        objs2[0]! === expected1 && objs2[1]! === expected2,
        "cache key mismatch",
      );
      assert(
        pool2.stats().cached === 2 && pool2.stats().started === 0,
        `expected 2 cached and 0 started, got ${pool2.stats().cached}/${pool2.stats().started}`,
      );
    } finally {
      if (prevCache === undefined) delete process.env.FISH_CACHE_DIR;
      else process.env.FISH_CACHE_DIR = prevCache;
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, e.message);
  }
});

test("StreamingClangPool reports clang errors cleanly and abort() cleans up in-flight jobs", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-stream-err-"));
    const prevCache = process.env.FISH_CACHE_DIR;
    process.env.FISH_CACHE_DIR = join(dir, "cache");
    try {
      let session = cachedSession();
      const bad: Unit = {
        name: "bad-ir",
        args: ["-x", "ir", "-", "-O0"],
        stdin: "this is not valid llvm ir !!!\n",
        inputs: [],
      };
      let pool = new StreamingClangPool({ cores: 1 as usize });
      pool.submit(session, bad, true);
      const workDir = pool.work.clone();
      let threw = false;
      try {
        pool.finish();
      } catch (e) {
        threw = e.message.includes("clang failed building bad-ir");
      }
      assert(threw, "expected clang failure error");
      assert(
        workDir === "" || !existsSync(workDir),
        `work dir not cleaned: ${workDir}`,
      );

      let pool2 = new StreamingClangPool({ cores: 1 as usize });
      const good: Unit = {
        name: "abort-unit",
        args: ["-x", "ir", "-", "-O0"],
        stdin: 'define void @"abort_fn"() {\nentry:\n  ret void\n}\n',
        inputs: [],
      };
      pool2.submit(session, good, true);
      const work2 = pool2.work.clone();
      pool2.abort();
      pool2.abort();
      assert(
        work2 === "" || !existsSync(work2),
        `aborted work dir not cleaned: ${work2}`,
      );
    } finally {
      if (prevCache === undefined) delete process.env.FISH_CACHE_DIR;
      else process.env.FISH_CACHE_DIR = prevCache;
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, e.message);
  }
});

test("codegenCheckedWithSink streaming emits deterministic units that compile cleanly with clang", () => {
  try {
    const src = [
      "function id<T>(x: T): T {",
      "  return x;",
      "}",
      "function apply(f: (n: i64) => i64, x: i64): i64 {",
      "  return f(x);",
      "}",
      "function main(): i32 {",
      "  const a = id<i64>(20);",
      "  const b = apply((n: i64) => n + 2, a);",
      "  return b as i32;",
      "}",
      "",
    ].join("\n");

    const runOnce = (): {
      units: EmittedUnit[];
      program: string;
      flushed: usize;
    } => {
      const analyzed = analyze(newSession(), src, "stream_parity.fsh");
      let sink: Dyn<UnitSink> = new CollectingSink();
      const done = codegenCheckedWithSink(
        analyzed.checked,
        {
          src,
          file: "stream_parity.fsh",
          release: false,
          panic: "abort",
          stream: {
            limit: (2 * 1024 * 1024) as usize,
            unwind: false,
            fold: false,
            forceSplit: false,
            deferUntilBytes: 0 as usize,
          },
        },
        sink,
      );
      assert(done.streamed !== undefined, "expected streamed result");
      assert(done.streamed!.splitMode, "expected split mode");
      return {
        units: done.streamed!.units,
        program: done.streamed!.program,
        flushed: done.streamed!.flushedCount,
      };
    };

    const r1 = runOnce();
    const r2 = runOnce();
    assert(r1.flushed >= 1, `expected >= 1 flushed unit, got ${r1.flushed}`);
    assert(
      r1.units.length === r2.units.length,
      "unit count must be deterministic",
    );
    assert(
      r1.program === r2.program,
      "program unit text must be deterministic",
    );
    for (let i: usize = 0; i < r1.units.length; i++) {
      assert(
        r1.units[i]!.name === r2.units[i]!.name &&
          r1.units[i]!.text === r2.units[i]!.text,
        `unit ${i} differed between runs`,
      );
    }

    const dir = mkdtempSync(join(tmpdir(), "fish-stream-e2e-"));
    const prevCache = process.env.FISH_CACHE_DIR;
    process.env.FISH_CACHE_DIR = join(dir, "cache");
    try {
      let session = cachedSession();
      let pool = new StreamingClangPool();
      const args = ["-x", "ir", "-", "-O0", "-funwind-tables"];
      for (const u of r1.units) {
        pool.submit(
          session,
          { name: u.name, args: [...args], stdin: u.text, inputs: [] },
          true,
        );
      }
      pool.submit(
        session,
        { name: "program", args: [...args], stdin: r1.program, inputs: [] },
        false,
      );
      const objs = pool.finish();
      assert(objs.length === r1.units.length + 1, "expected object per unit");
      for (const o of objs) {
        assert(existsSync(o) && statSync(o).size > 0, `missing object ${o}`);
      }
      const nm = spawnSync("nm", [objs[objs.length - 1]!]);
      assert(nm.status === 0, "nm failed on program object");
      const syms = new TextDecoder().decode(nm.stdout);
      assert(
        syms.includes("main"),
        `expected main symbol in program object:\n${syms}`,
      );
    } finally {
      if (prevCache === undefined) delete process.env.FISH_CACHE_DIR;
      else process.env.FISH_CACHE_DIR = prevCache;
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, e.message);
  }
});

test("chained generic merges and copiedGlobals referencing merged symbols rewrite transitively", () => {
  let units: EmittedUnit[] = [];
  let su = new StreamUnits({
    stdKeys: new Set<string>(),
    ownKeys: new Set<string>([
      "fsh.leaf#aaaaaa",
      "fsh.leaf#bbbbbb",
      "fsh.leaf#cccccc",
      "fsh.wrap#aaaaaa",
      "fsh.wrap#bbbbbb",
      "fsh.wrap#cccccc",
      "fsh.main",
    ]),
    limit: 0 as usize,
    unwind: false,
    fold: false,
  });

  su.beginGroup("chain.fsh");
  su.addInstanceOutput(
    [
      'define internal i64 @"fsh.leaf#cccccc"(i64 %x) {\nentry:\n  ret i64 %x\n}',
      'define internal i64 @"fsh.leaf#bbbbbb"(i64 %x) {\nentry:\n  ret i64 %x\n}',
      'define internal i64 @"fsh.leaf#aaaaaa"(i64 %x) {\nentry:\n  ret i64 %x\n}',
      'define internal i64 @"fsh.wrap#cccccc"(i64 %x) {\nentry:\n  %r = call i64 @"fsh.leaf#cccccc"(i64 %x)\n  ret i64 %r\n}',
      'define internal i64 @"fsh.wrap#bbbbbb"(i64 %x) {\nentry:\n  %r = call i64 @"fsh.leaf#bbbbbb"(i64 %x)\n  ret i64 %r\n}',
      'define internal i64 @"fsh.wrap#aaaaaa"(i64 %x) {\nentry:\n  %r = call i64 @"fsh.leaf#aaaaaa"(i64 %x)\n  ret i64 %r\n}',
    ],
    [
      '@.tbl = private unnamed_addr constant [2 x ptr] [ptr @"fsh.wrap#cccccc", ptr @"fsh.leaf#bbbbbb"]',
    ],
    [],
    [],
  );
  su.finishGroup();
  for (const u of su.takeReady()) units.push(u.clone());

  const res = su.finishProgram(
    [
      'define internal ptr @"fsh.main"() {\nentry:\n  %a = call i64 @"fsh.wrap#cccccc"(i64 1)\n  %b = call i64 @"fsh.wrap#bbbbbb"(i64 %a)\n  ret ptr @.tbl\n}',
    ],
    [],
    [],
    [],
    [],
  );

  const chainUnit = units.find((u) => u.name === "file-chain.fsh")!;
  assert(
    chainUnit.text.includes('define i64 @"fsh.leaf#aaaaaa"') &&
      chainUnit.text.includes('define i64 @"fsh.wrap#aaaaaa"') &&
      !chainUnit.text.includes("#bbbbbb") &&
      !chainUnit.text.includes("#cccccc"),
    `chained merges left duplicates:\n${chainUnit.text}`,
  );
  assert(
    res.program.includes('call i64 @"fsh.wrap#aaaaaa"(i64 1)') &&
      res.program.includes('[ptr @"fsh.wrap#aaaaaa", ptr @"fsh.leaf#aaaaaa"]') &&
      !res.program.includes("#bbbbbb") &&
      !res.program.includes("#cccccc"),
    `copiedGlobals and later calls must rewrite transitively:\n${res.program}`,
  );
});

test("streaming program with dropping lazy constant declares madeDrop in early units and compiles cleanly", () => {
  try {
    const src = [
      "function makeItems(): string[] {",
      '  return ["alpha", "beta"];',
      "}",
      "const ITEMS: string[] = makeItems();",
      "function countItems(): i64 {",
      "  return ITEMS.length as i64;",
      "}",
      "function main(): i32 {",
      "  return countItems() as i32;",
      "}",
      "",
    ].join("\n");

    const analyzed = analyze(newSession(), src, "stream_lazy_const.fsh");
    let sink: Dyn<UnitSink> = new CollectingSink();
    const done = codegenCheckedWithSink(
      analyzed.checked,
      {
        src,
        file: "stream_lazy_const.fsh",
        release: false,
        panic: "abort",
        stream: {
          limit: (2 * 1024 * 1024) as usize,
          unwind: false,
          fold: false,
          forceSplit: false,
          deferUntilBytes: 0 as usize,
        },
      },
      sink,
    );
    assert(done.streamed !== undefined && done.streamed!.splitMode, "expected split mode");

    const dir = mkdtempSync(join(tmpdir(), "fish-stream-const-"));
    const prevCache = process.env.FISH_CACHE_DIR;
    process.env.FISH_CACHE_DIR = join(dir, "cache");
    try {
      let session = cachedSession();
      let pool = new StreamingClangPool();
      const args = ["-x", "ir", "-", "-O0", "-funwind-tables"];
      for (const u of done.streamed!.units) {
        pool.submit(
          session,
          { name: u.name, args: [...args], stdin: u.text, inputs: [] },
          true,
        );
      }
      pool.submit(
        session,
        {
          name: "program",
          args: [...args],
          stdin: done.streamed!.program,
          inputs: [],
        },
        false,
      );
      const objs = pool.finish();
      assert(objs.length === done.streamed!.units.length + 1, "expected all objects compiled");
      for (const o of objs) {
        assert(existsSync(o) && statSync(o).size > 0, `missing object ${o}`);
      }
    } finally {
      if (prevCache === undefined) delete process.env.FISH_CACHE_DIR;
      else process.env.FISH_CACHE_DIR = prevCache;
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, e.message);
  }
});

test("StreamingClangPool propagates error cleanly when another job is concurrently in flight", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-stream-multi-err-"));
    const prevCache = process.env.FISH_CACHE_DIR;
    process.env.FISH_CACHE_DIR = join(dir, "cache");
    try {
      let session = cachedSession();
      let pool = new StreamingClangPool({ cores: 2 as usize });
      const good: Unit = {
        name: "concurrent-good",
        args: ["-x", "ir", "-", "-O0", "-funwind-tables"],
        stdin: 'define i64 @"concurrent_good_fn"(i64 %x) {\nentry:\n  ret i64 %x\n}\n',
        inputs: [],
      };
      const bad: Unit = {
        name: "concurrent-bad",
        args: ["-x", "ir", "-", "-O0"],
        stdin: "invalid llvm ir @@@\n",
        inputs: [],
      };
      const queued: Unit = {
        name: "concurrent-queued",
        args: ["-x", "ir", "-", "-O0", "-funwind-tables"],
        stdin: 'define i64 @"concurrent_queued_fn"(i64 %x) {\nentry:\n  ret i64 %x\n}\n',
        inputs: [],
      };
      pool.submit(session, good, true);
      pool.submit(session, bad, true);
      pool.submit(session, queued, true);
      const workDir = pool.work.clone();
      let threw = false;
      try {
        pool.finish();
      } catch (e) {
        threw = e.message.includes("clang failed building concurrent-bad");
      }
      assert(threw, "expected error for concurrent-bad");
      assert(
        workDir === "" || !existsSync(workDir),
        `work dir not cleaned after multi-job failure: ${workDir}`,
      );
    } finally {
      if (prevCache === undefined) delete process.env.FISH_CACHE_DIR;
      else process.env.FISH_CACHE_DIR = prevCache;
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, e.message);
  }
});
