import { relative } from "std:path";
import type { Compilation } from "./compilation.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import type { Loaded, Module } from "./modules.fsh";
import { renameIn } from "./scoping.fsh";
import { nextId, respanFunc, type Ids } from "./nodes.fsh";
import {
  parse,
  type Expr,
  type Func,
  type Param,
  type Span,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";

// Top-level `fuzz("name", (data) => { ... })` blocks: left out of a normal build, lifted into
// functions of their own file for `fishc fuzz`, `fishc check`, and the language server, and driven
// by a generated `LLVMFuzzerTestOneInput` harness under libFuzzer.

type Body = Extract<Expr, { kind: "arrow" | "function" }>;

// `throws` is whether the target declares what it throws: that throw is how it rejects an input.
export type FuzzTarget = {
  name: string;
  module: { file: string; path: string };
  index: usize;
  throws: boolean;
};

type Found = { name: string; start: usize; end: usize; throws: boolean };

function isByteSlice(t: Ref<TypeNode>): boolean {
  if (t.kind === "array")
    return (
      t.element.kind === "ref" &&
      t.element.name === "u8" &&
      t.element.args.length === 0
    );
  if (t.kind === "ref") return t.name === "Uint8Array" && t.args.length === 0;
  return false;
}

function isBytesType(t: Ref<TypeNode>): boolean {
  if (isByteSlice(t)) return true;
  return (
    t.kind === "ref" &&
    t.name === "Ref" &&
    t.args.length === 1 &&
    isByteSlice(t.args[0]!)
  );
}

// The fuzz target a top-level statement is, or undefined when it isn't a `fuzz(...)` call.
/** @throws {CompileError} */
export function fuzzOf(s: Ref<Stmt>): Found | undefined {
  if (
    s.kind !== "expr" ||
    s.expr.kind !== "call" ||
    s.expr.callee.kind !== "ident" ||
    s.expr.callee.name !== "fuzz"
  )
    return undefined;
  const args: Ref<Expr[]> = s.expr.args;
  if (
    args.length !== 2 ||
    s.expr.typeArgs.length > 0 ||
    s.expr.optional ||
    args[0]!.kind !== "string"
  )
    throw catalogued("E1106", "fuzz.shape", [], s.expr.start, s.expr.end);
  const name: Ref<Expr> = args[0]!;
  const body: Ref<Expr> = args[1]!;
  if (name.kind !== "string") return undefined;
  if (body.kind !== "arrow" && body.kind !== "function")
    throw catalogued("E1106", "fuzz.shape", [], s.expr.start, s.expr.end);
  if (body.async)
    throw catalogued("E1106", "fuzz.async", [], body.start, body.end);
  if (body.kind === "function" && body.generator)
    throw catalogued("E1106", "fuzz.shape", [], body.start, body.end);
  if (body.typeParams.length > 0 || body.params.length !== 1)
    throw catalogued("E1106", "fuzz.shape", [], body.start, body.end);
  const param: Ref<Param> = body.params[0]!;
  if (
    param.pattern.kind !== "ident" ||
    param.rest ||
    param.optional ||
    param.default !== undefined ||
    param.comptime
  )
    throw catalogued("E1106", "fuzz.shape", [], param.start, param.end);
  if (param.type !== undefined && !isBytesType(param.type!))
    throw catalogued("E1106", "fuzz.parameter", [], param.start, param.end);
  if (/[\n\r]/.test(name.value))
    throw catalogued("E1106", "fuzz.nameLine", [], name.start, name.end);
  return {
    name: name.value,
    start: name.start,
    end: name.end,
    throws: body.kind === "arrow" && body.throws !== undefined,
  };
}

// Leaves every file's fuzz targets out, as a normal build does before checking.
/** @throws {CompileError} */
export function stripFuzz(loaded: Mut<Loaded>) {
  for (let at: usize = 0; at < loaded.modules.length; at++) {
    const m: Mut<Module> = loaded.modules[at]!;
    let targets: boolean[] = [];
    for (const s of m.statements) targets.push(fuzzOf(s) !== undefined);
    if (!targets.includes(true)) continue;
    let kept: Stmt[] = [];
    m.statements.reverse();
    for (let i: usize = 0; m.statements.length > 0; i++) {
      const s = m.statements.pop()!;
      if (!targets[i]!) kept.push(s);
    }
    m.statements = kept;
    m.stripped = true;
  }
}

// The function a fuzz target is lifted into. Linking renames a qualified name only up to its first
// dot, so the symbol holds none.
export function fuzzSymbol(name: string): string {
  return `fuzz ${JSON.stringify(name).replaceAll(".", "\\u002e")}`;
}

// Turns each fuzz target of the files at `paths`, in that order, into a function of its own file,
// `fuzz "name"`, which no program can write. Names are unique across the files.
/** @throws {CompileError | Error} */
export function liftFuzz(
  compilation: Mut<Compilation>,
  modules: Mut<Module[]>,
  paths: Ref<string[]>,
): FuzzTarget[] {
  let targets: FuzzTarget[] = [];
  for (const path of paths) {
    const at = modules.findIndex((m) => m.path === path);
    if (at < 0) continue;
    const module: Mut<Module> = modules[at as usize]!;
    let symbols: (string | undefined)[] = [];
    for (const s of module.statements) {
      const found = fuzzOf(s);
      if (found === undefined) {
        symbols.push(undefined);
        continue;
      }
      const name = found.name;
      const twin = targets.find((t) => t.name === name);
      if (twin !== undefined)
        throw catalogued(
          "E1106",
          "fuzz.sameName",
          [name, twin.module.file],
          found.start,
          found.end,
        );
      targets.push({
        name,
        module: { file: module.file, path: module.path },
        index: targets.length,
        throws: found.throws,
      });
      const symbol = fuzzSymbol(name);
      compilation.names.madeUp.set(symbol, `the fuzz target '${name}'`);
      symbols.push(symbol);
    }
    let statements: Stmt[] = [];
    module.statements.reverse();
    for (let i: usize = 0; module.statements.length > 0; i++) {
      const s = module.statements.pop()!;
      const symbol = symbols[i];
      if (symbol === undefined) statements.push(s);
      else statements.push(liftedFuzz(compilation.ids, symbol, s));
    }
    module.statements = statements;
  }
  return targets;
}

/** @throws {CompileError | Error} */
function liftedFuzz(ids: Mut<Ids>, name: string, s: Stmt): Func {
  const at: Span = { start: s.start, end: s.end };
  let call = s;
  if (call.kind === "expr" && call.expr.kind === "call") {
    const body = call.expr.args.pop();
    if (
      body !== undefined &&
      (body.kind === "arrow" || body.kind === "function")
    )
      return lifted(ids, name, body, at);
  }
  throw new Error(
    "internal error: a fuzz target is no longer a call of 'fuzz'",
  );
}

/** @throws {CompileError | Error} */
function lifted(ids: Mut<Ids>, name: string, body: Body, at: Ref<Span>): Func {
  let parsed = parse("function f(data: u8[]): void throws Error {}", ids);
  const made = parsed.shift();
  if (made === undefined || made.kind !== "function")
    throw new Error(
      "internal error: a fuzz target's function didn't parse as one",
    );
  let placed = respanFunc(made, at);
  const defaultParam = placed.params.shift()!;
  let b = body;
  if (b.kind === "function") {
    let param = b.params.shift()!;
    if (param.type === undefined) param.type = defaultParam.type;
    return { ...placed, id: nextId(ids), name, params: [param], body: b.body };
  }
  if (b.throws !== undefined) placed.throws = b.throws;
  let param = b.params.shift()!;
  if (param.type === undefined) param.type = defaultParam.type;
  let statements: Stmt[] = [];
  if (Array.isArray(b.body)) statements = b.body;
  else {
    const start = b.body.start;
    const end = b.body.end;
    statements = [{ id: nextId(ids), kind: "expr", expr: b.body, start, end }];
  }
  return {
    ...placed,
    id: nextId(ids),
    name,
    params: [param],
    body: statements,
  };
}

// The harness's imports and C declarations before the entry point is appended.
export function fuzzHarnessImports(dir: string, files: string[]): string {
  const imports = files.map((f) => {
    const rel = relative(dir, f);
    const spec =
      rel.startsWith("./") || rel.startsWith("../") ? rel : `./${rel}`;
    return `import ${JSON.stringify(spec)};`;
  });
  return [
    "// @fish-edition native",
    ...imports,
    "declare function abort(): void;",
    "",
  ].join("\n");
}

// The libFuzzer entry point calling `target`: copies libFuzzer's buffer into a fresh owned byte
// array, runs the target, and aborts on any uncaught Error so libFuzzer saves the reproducing
// input. A target declaring what it throws rejects an input by throwing it, which isn't a crash.
// Fish panics abort directly via @fsh_panic_abort = 1.
/** @throws {CompileError} */
export function fuzzHarnessMain(
  ids: Mut<Ids>,
  target: Ref<FuzzTarget>,
  modules: Ref<Module[]>,
): Stmt[] {
  const placeholder = "__fuzz_target";
  const caught = target.throws
    ? "catch (_e) {}"
    : `catch (e) {
    console.error(\`Error: \${e.message}\`);
    unsafe { abort(); }
  }`;
  const text = `export function LLVMFuzzerTestOneInput(data: Ptr<u8>, size: usize): i32 {
  let bytes = new Uint8Array(size);
  if (size > 0) {
    unsafe { fsh_rt_bytes_copy(mutPtrOf(bytes[0]), data, size as i64); }
  }
  try {
    ${placeholder}(bytes);
  } ${caught}
  return 0;
}
`;
  let made = parse(text, ids);
  const idx = modules.findIndex((m) => m.path === target.module.path);
  const realName = `${fuzzSymbol(target.name)}-fsh${idx}`;
  renameIn(ids, made, (name) => (name === placeholder ? realName : undefined));
  return made;
}

// Quotes an argument for a printable shell replay hint when it contains whitespace or shell chars.
export function shellQuote(arg: string): string {
  if (arg !== "" && /^[A-Za-z0-9._/@:+-]+$/.test(arg)) return arg;
  return "'" + arg.replaceAll("'", "'\\''") + "'";
}

function hexByte(b: u8): string {
  const digits = "0123456789abcdef";
  const hi = ((b as usize) >> 4) & 15;
  const lo = (b as usize) & 15;
  return (
    digits.slice(hi as i64, (hi + 1) as i64) +
    digits.slice(lo as i64, (lo + 1) as i64)
  );
}

// Formats the saved crash artifact for the terminal: path, length, hex preview, and UTF-8 preview.
export function formatReproducer(
  target: Ref<FuzzTarget>,
  artifactPath: string,
  sample: Ref<u8[]>,
  totalBytes: usize,
  replayHint: string,
): string {
  const limit: usize = 256;
  const shown = sample.length < limit ? sample.length : limit;
  let hex: string[] = [];
  for (let i: usize = 0; i < shown; i++) hex.push(hexByte(sample[i]!));
  const suffix =
    totalBytes > shown ? ` ... (${totalBytes - shown} more bytes)` : "";
  const preview =
    shown === 0
      ? `""`
      : JSON.stringify(new TextDecoder().decode(sample.slice(0, shown as i64)));
  return [
    `FAIL ${target.module.file} > ${target.name}`,
    `  reproducing input: ${artifactPath} (${totalBytes} byte${totalBytes === 1 ? "" : "s"})`,
    `  hex:  ${hex.length === 0 ? "(empty)" : hex.join(" ")}${suffix}`,
    `  text: ${preview}${suffix}`,
    `  replay: ${replayHint}`,
  ].join("\n");
}
