// Thread-local statics (`@threadLocal` on top-level `let` declarations):
// verifies LLVM IR emission (`internal thread_local global` and exported
// `thread_local global`), constant/zero/null-pointer/fixed-array/struct
// initializers, `split.fsh` cross-unit `external thread_local global`
// preservation, arm64 Mach-O TLV section emission (`__thread_data`,
// `__thread_vars`, `__tlv_bootstrap`), compile-time refusals (outside
// `unsafe`, local variables, non-`let` targets, arguments, non-constant
// initializers), and formatter round-tripping.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { objectOf } from "../../src/macho.fsh";
import { checkProgram, compile } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { format } from "../../src/printer.fsh";
import { split } from "../../src/split.fsh";
import { removed, same, scratch } from "./support.fsh";

function compiledIr(
  name: string,
  files: [string, string][],
  library = false,
): string {
  const dir = scratch("fish-tls-");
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
  const dir = scratch("fish-tls-err-");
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

test("emits internal and exported thread_local globals with constant initializers", () => {
  const ir = compiledIr("basic_tls", [
    [
      "main.fsh",
      `
@threadLocal
let depth: i64 = 0;

@threadLocal
let seed: i64 = 42;

@threadLocal
let cursor: MutPtr<u8> = nullPtr<u8>();

@threadLocal
let scratchBuf: FixedArray<u8, 4> = FixedArray.filled(0);

@threadLocal
export let exportedSlot: i64 = 7;

function main(): void {
  unsafe {
    depth = depth + 1;
    seed += 1;
    const p = mutPtrOf(scratchBuf);
    cursor = p as MutPtr<u8>;
    exportedSlot = depth + seed;
    console.log(exportedSlot);
  }
}
`,
    ],
  ]);
  assert(
    ir.includes('@"fsh.tls.depth" = internal thread_local global i64 0'),
    `expected internal thread_local zeroinit global for depth:\n${ir}`,
  );
  assert(
    ir.includes('@"fsh.tls.seed" = internal thread_local global i64 42'),
    `expected internal thread_local constant global for seed:\n${ir}`,
  );
  assert(
    ir.includes('@"fsh.tls.cursor" = internal thread_local global ptr null'),
    `expected internal thread_local null ptr global for cursor:\n${ir}`,
  );
  assert(
    ir.includes(
      '@"fsh.tls.scratchBuf" = internal thread_local global [4 x i8]',
    ),
    `expected internal thread_local FixedArray global for scratchBuf:\n${ir}`,
  );
  assert(
    ir.includes('@"exportedSlot" = thread_local global i64 7'),
    `expected external thread_local global for exportedSlot:\n${ir}`,
  );
});

test("split preserves thread_local on promoted definitions and cross-unit declarations", () => {
  const ir = [
    '@"fsh.tls.slot" = internal thread_local global i64 42',
    "",
    'define internal i64 @"fsh.readerA"() {',
    "entry:",
    '  %v = load i64, ptr @"fsh.tls.slot"',
    "  ret i64 %v",
    "}",
    "",
    'define internal void @"fsh.writerB"(i64 %x) {',
    "entry:",
    '  store i64 %x, ptr @"fsh.tls.slot"',
    "  ret void",
    "}",
    "",
  ].join("\n");
  const groups = new Map<string, string[]>([["a.fsh", ['@"fsh.readerA"']]]);
  const halves = split([ir], [], ['@"fsh.readerA"', '@"fsh.writerB"'], groups);
  const part = halves.groups.get("a.fsh") ?? "";
  assert(
    halves.program.includes('@"fsh.tls.slot" = thread_local global i64 42'),
    `expected promoted thread_local definition in program:\n${halves.program}`,
  );
  assert(
    part.includes('@"fsh.tls.slot" = external thread_local global i64'),
    `expected external thread_local declaration in split group:\n${part}`,
  );
  assert(
    !part.includes('@"fsh.tls.slot" = external global'),
    `thread_local lost on external declaration:\n${part}`,
  );
});

test("arm64 Mach-O backend emits __thread_data, __thread_vars, and __tlv_bootstrap", () => {
  const ir = [
    "@tls_ext = thread_local global i64 42",
    "@tls_int = internal thread_local global i64 0",
    "define i64 @read_tls() {",
    "entry:",
    "  %a = load i64, ptr @tls_ext",
    "  %b = load i64, ptr @tls_int",
    "  %c = add i64 %a, %b",
    "  ret i64 %c",
    "}",
    "",
  ].join("\n");
  const obj = objectOf(new TextEncoder().encode(ir));
  const text = new TextDecoder().decode(obj);
  assert(
    text.includes("__thread_data"),
    "expected __thread_data section in Mach-O object",
  );
  assert(
    text.includes("__thread_vars"),
    "expected __thread_vars section in Mach-O object",
  );
  assert(
    text.includes("__tlv_bootstrap"),
    "expected __tlv_bootstrap symbol in Mach-O object",
  );
  assert(
    text.includes("_tls_ext$tlv$init"),
    "expected _tls_ext$tlv$init symbol in Mach-O object",
  );
  assert(
    text.includes("_tls_int$tlv$init"),
    "expected _tls_int$tlv$init symbol in Mach-O object",
  );
});

test("refuses reading or writing @threadLocal outside unsafe", () => {
  refuses(
    "tls_read_safe",
    `
@threadLocal
let depth: i64 = 0;

function main(): void {
  console.log(depth);
}
`,
    "unsafe",
  );

  refuses(
    "tls_write_safe",
    `
@threadLocal
let depth: i64 = 0;

function main(): void {
  depth = 1;
}
`,
    "unsafe",
  );
});

test("refuses @threadLocal on invalid targets and with arguments", () => {
  refuses(
    "tls_local_var",
    `
function main(): void {
  @threadLocal
  let x: i64 = 0;
  console.log(x);
}
`,
    "'@threadLocal' marks a top-level 'let' declaration",
  );

  refuses(
    "tls_on_function",
    `
@threadLocal
function helper(): void {}

function main(): void {}
`,
    "'@threadLocal' marks a top-level 'let' declaration",
  );

  refuses(
    "tls_on_class",
    `
@threadLocal
class Box {
  x: i64 = 0;
}

function main(): void {}
`,
    "'@threadLocal' marks a top-level 'let' declaration",
  );

  refuses(
    "tls_on_const",
    `
@threadLocal
const x: i64 = 0;

function main(): void {}
`,
    "'@threadLocal' marks a top-level 'let' declaration",
  );

  refuses(
    "tls_with_arg",
    `
@threadLocal(1)
let x: i64 = 0;

function main(): void {}
`,
    "'@threadLocal' takes no arguments",
  );
});

test("refuses @threadLocal with missing or non-constant initializers", () => {
  refuses(
    "tls_no_init",
    `
@threadLocal
let x: i64;

function main(): void {}
`,
    "compile-time constant initializer",
  );

  refuses(
    "tls_runtime_init",
    `
@threadLocal
let now: i64 = Date.now();

function main(): void {}
`,
    "compile-time constant initializer",
  );

  refuses(
    "tls_map_init",
    `
@threadLocal
let m: Map<string, i64> = new Map<string, i64>();

function main(): void {}
`,
    "compile-time constant initializer",
  );
});

test("formatter preserves @threadLocal on let and exported let", () => {
  const src = `@threadLocal
let depth: i64 = 0;

@threadLocal
export let exportedSlot: i64 = 7;

function main(): void {
  unsafe {
    depth = 1;
    exportedSlot = depth;
  }
}
`;
  same(format(src), src);

  const exportFirst = `export @threadLocal let exportedSlot: i64 = 7;\nfunction main(): void {}\n`;
  const formatted = format(exportFirst);
  assert(
    formatted.includes("@threadLocal\nexport let exportedSlot: i64 = 7;"),
    `expected canonical @threadLocal before export let, got:\n${formatted}`,
  );
  same(format(formatted), formatted);
});
