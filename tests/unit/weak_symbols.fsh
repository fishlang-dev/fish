// Weak symbols (`@weak` on `declare function` and top-level `function` definitions):
// verifies LLVM IR linkage (`declare extern_weak`, `define weak`), null-presence checks,
// native Mach-O IR reader/emitter handling, compile-time refusal on invalid targets, and
// formatter round-tripping.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { Ir } from "../../src/irread.fsh";
import { objectOf } from "../../src/macho.fsh";
import { checkProgram, compile } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { format } from "../../src/printer.fsh";
import { removed, same, scratch } from "./support.fsh";

function compiledIr(name: string, src: string): string {
  const dir = scratch("fish-weak-");
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    const ir = compile(cachedSession(), src, file);
    removed(dir);
    return ir;
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, (e as { message: string }).message);
    return "";
  }
}

function refuses(name: string, source: string, want: string): void {
  const dir = scratch("fish-weak-err-");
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

test("@weak declare function emits declare extern_weak and supports null presence checks", () => {
  const ir = compiledIr(
    "weak_declare",
    `
@weak
declare function optional_hook(x: i64): i64;

function run(x: i64): i64 {
  if (optional_hook !== null) {
    return unsafe { optional_hook(x) };
  }
  if (null === optional_hook) {
    return x + 1;
  }
  return x;
}

function main(): void {
  const _ = run(41);
}
`,
  );
  assert(
    ir.includes('declare extern_weak i64 @"optional_hook"(i64)'),
    `expected declare extern_weak in IR:\n${ir}`,
  );
  assert(
    ir.includes('icmp ne ptr @"optional_hook", null'),
    `expected icmp ne null check in IR`,
  );
  assert(
    ir.includes('icmp eq ptr @"optional_hook", null'),
    `expected icmp eq null check in IR`,
  );
});

test("@weak on top-level function and exported function emits define weak", () => {
  const ir = compiledIr(
    "weak_define",
    `
@weak
function fallback(x: i64): i64 {
  return x + 1;
}

@weak
export function exportedFallback(x: i64): i64 {
  return x + 2;
}

function main(): void {
  const _ = fallback(1) + exportedFallback(2);
}
`,
  );
  assert(
    ir.includes('define weak i64 @"fsh.fallback"('),
    `expected define weak for fallback in IR`,
  );
  assert(
    ir.includes('define weak i64 @"fsh.exportedFallback"('),
    `expected define weak for exportedFallback in IR`,
  );
});

test("refuses @weak on invalid targets and invalid forms", () => {
  refuses(
    "weak_method",
    `
class Box {
  @weak
  method(): i64 {
    return 1;
  }
}
function main(): void {}
`,
    "'@weak' marks a top-level function or a 'declare function'",
  );

  refuses(
    "weak_class",
    `
@weak
class Box {}
function main(): void {}
`,
    "'@weak' marks a top-level function or a 'declare function'",
  );

  refuses(
    "weak_local_function",
    `
function main(): void {
  @weak
  function inner(): i64 {
    return 1;
  }
  const _ = inner();
}
`,
    "'@weak' marks a top-level function or a 'declare function'",
  );

  refuses(
    "weak_type_alias",
    `
@weak
type Num = i64;
function main(): void {}
`,
    "'@weak' marks a top-level function or a 'declare function'",
  );

  refuses(
    "weak_variable",
    `
@weak
const x: i64 = 1;
function main(): void {}
`,
    "'@weak' marks a top-level function or a 'declare function'",
  );

  refuses(
    "weak_with_arg",
    `
@weak("foo")
declare function bad_hook(): void;
function main(): void {}
`,
    "'@weak' takes no arguments",
  );

  refuses(
    "weak_and_probe",
    `
@weak
@probe
declare function bad_probe(x: i64): void;
function main(): void {}
`,
    "'@weak' and '@probe' can't mark the same declaration",
  );
});

test("formatter preserves @weak on declare function, top-level function, and export function", () => {
  const src = `@weak
declare function optional_hook(x: i64): i64;

@weak
function fallback(x: i64): i64 {
  return x + 1;
}

@weak
export function exportedFallback(x: i64): i64 {
  return x + 2;
}
`;
  const formatted = format(src);
  same(formatted, src, "format preserves @weak declarations and definitions");
  same(format(formatted), formatted, "format is idempotent with @weak");
});

test("native IR reader and Mach-O emitter accept weak definitions and extern_weak declarations", () => {
  const irText = `declare extern_weak i64 @"opt_hook"(i64)

define weak i64 @"default_hook"(i64 %x) {
entry:
  %has = icmp ne ptr @"opt_hook", null
  br i1 %has, label %call, label %done
call:
  %r = call i64 @"opt_hook"(i64 %x)
  ret i64 %r
done:
  ret i64 %x
}
`;
  const bytes = new TextEncoder().encode(irText);
  let ir = new Ir(bytes);
  const scanned = ir.scan();
  same(scanned.defines.length, 1 as usize, "one weak function scanned");
  const optId = ir.symbolNamed("opt_hook");
  const defId = ir.symbolNamed("default_hook");
  assert(ir.symWeak[optId as usize]!, "opt_hook marked weak");
  assert(!ir.symDefined[optId as usize]!, "opt_hook is undefined");
  assert(ir.symWeak[defId as usize]!, "default_hook marked weak");
  assert(ir.symDefined[defId as usize]!, "default_hook is defined");
  const obj = objectOf(irText);
  assert(obj.length > 0, "Mach-O object emitted for weak symbols");
});
