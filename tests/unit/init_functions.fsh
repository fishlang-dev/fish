// Initializer functions (`@init` on top-level `function` declarations):
// verifies single-file source ordering, multi-file import-graph topological ordering,
// invocation before `main()` and via `@llvm.global_ctors` in library builds,
// reachability of uncalled `@init` functions, compile-time refusal on invalid targets,
// and formatter round-tripping.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { checkProgram, compile } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { format } from "../../src/printer.fsh";
import { removed, same, scratch } from "./support.fsh";

function compiledIr(
  name: string,
  files: [string, string][],
  library = false,
): string {
  const dir = scratch("fish-init-");
  let entry = "";
  let entrySrc = "";
  try {
    for (let i: usize = 0; i < files.length; i++) {
      const [rel, src] = files[i]!;
      const full = join(dir, rel);
      writeFileSync(full, src);
      if (i === 0) {
        entry = full;
        entrySrc = src;
      }
    }
    const ir = compile(
      cachedSession(),
      entrySrc,
      entry,
      false,
      "unwind",
      library,
    );
    removed(dir);
    return ir;
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, `${name}: ${formatError(e, entry, entrySrc)}`);
    else assert(false, `${name}: ${(e as { message: string }).message}`);
    return "";
  }
}

function refuses(name: string, source: string, want: string): void {
  const dir = scratch("fish-init-err-");
  const program = join(dir, `${name}.fsh`);
  try {
    writeFileSync(program, source);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${program}: ${e.message}`);
  }
  let formatted: string[] = [];
  let count: usize = 0;
  try {
    const errors = checkProgram(cachedSession(), program);
    count = errors.length;
    for (const e of errors) formatted.push(formatError(e, program, source));
  } catch (e) {
    if (e instanceof CompileError) {
      count = 1;
      formatted.push(formatError(e, program, source));
    } else {
      removed(dir);
      assert(
        false,
        `${name}: unexpected error: ${(e as { message: string }).message}`,
      );
    }
  }
  const all = formatted.join("\n");
  removed(dir);
  assert(
    count > 0 && all.includes(want),
    `${name}: expected compile error containing:\n${want}\n--- got (${count} errors):\n${all}`,
  );
}

function extractFunction(ir: string, header: string): string {
  const start = ir.indexOf(header);
  assert(start >= 0, `expected '${header}' in IR`);
  const end = ir.indexOf("\n}\n", start);
  assert(end >= 0, `expected closing brace for '${header}' in IR`);
  return ir.slice(start, end + 2);
}

test("multiple @init functions in one file run in exact source order before main", () => {
  const ir = compiledIr("single_file_order", [
    [
      "main.fsh",
      `
@init
function firstInit(): void {
  console.log("first");
}

@init
function secondInit(): void {
  console.log("second");
}

@init
function thirdInit(): void {
  console.log("third");
}

function main(): void {
  console.log("main");
}
`,
    ],
  ]);

  const initBody = extractFunction(ir, 'define internal void @"fsh.init"()');
  const p1 = initBody.indexOf('call void @"fsh.firstInit"()');
  const p2 = initBody.indexOf('call void @"fsh.secondInit"()');
  const p3 = initBody.indexOf('call void @"fsh.thirdInit"()');
  assert(
    p1 >= 0 && p2 > p1 && p3 > p2,
    `expected firstInit -> secondInit -> thirdInit in fsh.init:\n${initBody}`,
  );

  const mainBody = extractFunction(ir, "define i32 @main(");
  const callInit = mainBody.indexOf('call void @"fsh.init"()');
  const callMain = mainBody.indexOf('call void @"fsh.main"()');
  assert(
    callInit >= 0 && callMain > callInit,
    `expected fsh.init before fsh.main in @main:\n${mainBody}`,
  );
});

test("multi-file @init functions run in import-graph topological order then source order", () => {
  const ir = compiledIr("multi_file_order", [
    [
      "main.fsh",
      `
import { bVal } from "./b.fsh";
import { cVal } from "./c.fsh";

@init
function mainInitFirst(): void {
  console.log("main1");
}

@init
function mainInitSecond(): void {
  console.log("main2");
}

function main(): void {
  console.log(bVal() + cVal());
}
`,
    ],
    [
      "b.fsh",
      `
import { aVal } from "./a.fsh";

@init
function bInit(): void {
  console.log("b");
}

export function bVal(): i64 {
  return aVal() + 1;
}
`,
    ],
    [
      "a.fsh",
      `
@init
function aInitFirst(): void {
  console.log("a1");
}

@init
function aInitSecond(): void {
  console.log("a2");
}

export function aVal(): i64 {
  return 10;
}
`,
    ],
    [
      "c.fsh",
      `
@init
function cInit(): void {
  console.log("c");
}

export function cVal(): i64 {
  return 20;
}
`,
    ],
  ]);

  const initBody = extractFunction(ir, 'define internal void @"fsh.init"()');
  const pa1 = initBody.indexOf('call void @"fsh.aInitFirst"()');
  const pa2 = initBody.indexOf('call void @"fsh.aInitSecond"()');
  const pb = initBody.indexOf('call void @"fsh.bInit"()');
  const pc = initBody.indexOf('call void @"fsh.cInit"()');
  const pm1 = initBody.indexOf('call void @"fsh.mainInitFirst"()');
  const pm2 = initBody.indexOf('call void @"fsh.mainInitSecond"()');
  assert(
    pa1 >= 0 && pa2 > pa1 && pb > pa2 && pc > pb && pm1 > pc && pm2 > pm1,
    `expected aInitFirst -> aInitSecond -> bInit -> cInit -> mainInitFirst -> mainInitSecond:\n${initBody}`,
  );
});

test("library build registers @init wrapper in @llvm.global_ctors", () => {
  const ir = compiledIr(
    "library_init",
    [
      [
        "lib.fsh",
        `
@init
function libSetup(): void {
  console.log("lib init");
}

export function answer(): i64 {
  return 42;
}
`,
      ],
    ],
    true,
  );
  assert(
    ir.includes('define internal void @"fsh.init"()'),
    `expected fsh.init definition in library IR`,
  );
  assert(
    ir.includes('call void @"fsh.libSetup"()'),
    `expected fsh.libSetup call in library IR`,
  );
  assert(
    ir.includes("@llvm.global_ctors = appending global") &&
      ir.includes('ptr @"fsh.init"'),
    `expected @llvm.global_ctors referencing fsh.init in library IR`,
  );
});

test("executable and library @init work with zero constant globals", () => {
  const exeIr = compiledIr("zero_const_exe", [
    [
      "main.fsh",
      `
@init
function emptyInit(): void {}

function main(): void {}
`,
    ],
  ]);
  const exeInit = extractFunction(exeIr, 'define internal void @"fsh.init"()');
  assert(
    exeInit.includes('call void @"fsh.emptyInit"()'),
    `expected emptyInit call in fsh.init:\n${exeInit}`,
  );
  const exeMain = extractFunction(exeIr, "define i32 @main(");
  assert(
    exeMain.includes('call void @"fsh.init"()'),
    `expected fsh.init call in @main:\n${exeMain}`,
  );

  const libIr = compiledIr(
    "zero_const_lib",
    [
      [
        "lib.fsh",
        `
@init
function emptyLibInit(): void {}

export function answer(): i64 {
  return 7;
}
`,
      ],
    ],
    true,
  );
  const libInit = extractFunction(libIr, 'define internal void @"fsh.init"()');
  assert(
    libInit.includes('call void @"fsh.emptyLibInit"()'),
    `expected emptyLibInit call in library fsh.init:\n${libInit}`,
  );
  assert(
    libIr.includes("@llvm.global_ctors = appending global") &&
      libIr.includes('ptr @"fsh.init"'),
    `expected @llvm.global_ctors referencing fsh.init in zero-const library IR`,
  );
});

test("program with no @init functions emits no fsh.init", () => {
  const ir = compiledIr("no_init", [
    [
      "main.fsh",
      `
function main(): void {}
`,
    ],
  ]);
  assert(
    !ir.includes('@"fsh.init"'),
    `expected no fsh.init in IR when program has no @init functions`,
  );
});

test("refuses @init on invalid targets and invalid signatures", () => {
  refuses(
    "init_params",
    `
@init
function bad(x: i64): void {
  const _ = x;
}
function main(): void {}
`,
    "'@init' function takes no parameters",
  );

  refuses(
    "init_non_void",
    `
@init
function bad(): i64 {
  return 1;
}
function main(): void {}
`,
    "'@init' function must return 'void'",
  );

  refuses(
    "init_async",
    `
@init
async function bad(): Promise<void> {}
function main(): void {}
`,
    "'@init' function can't be async",
  );

  refuses(
    "init_generator",
    `
@init
function* bad(): Generator<i64> {
  yield 1;
}
function main(): void {}
`,
    "'@init' function can't be a generator",
  );

  refuses(
    "init_generic",
    `
@init
function bad<T>(): void {}
function main(): void {}
`,
    "'@init' function can't be generic",
  );

  refuses(
    "init_throws",
    `
@init
function bad(): void throws Error {
  throw new Error("boom");
}
function main(): void {}
`,
    "'@init' function can't throw",
  );

  refuses(
    "init_nested",
    `
function main(): void {
  @init
  function inner(): void {}
  inner();
}
`,
    "'@init' marks a top-level function with a body",
  );

  refuses(
    "init_method",
    `
class Box {
  @init
  method(): void {}
}
function main(): void {}
`,
    "'@init' marks a top-level function with a body",
  );

  refuses(
    "init_class",
    `
@init
class Box {}
function main(): void {}
`,
    "'@init' marks a top-level function with a body",
  );

  refuses(
    "init_declare",
    `
@init
declare function ext_init(): void;
function main(): void {}
`,
    "'@init' marks a top-level function with a body",
  );

  refuses(
    "init_with_arg",
    `
@init(1)
function bad(): void {}
function main(): void {}
`,
    "'@init' takes no arguments",
  );

  refuses(
    "init_main",
    `
@init
function main(): void {}
`,
    "'@init' can't mark 'main'",
  );
});

test("formatter preserves @init on top-level and exported functions", () => {
  const src = `@init
function setup(): void {
  console.log("init");
}

@init
export function exportedSetup(): void {
  console.log("exported init");
}
`;
  const formatted = format(src);
  same(formatted, src, "format preserves @init functions");
  same(format(formatted), formatted, "format is idempotent with @init");
});
