// Build scripts: the entry package's `build.fsh`, checked as a program of its own and its
// `build()` run in the comptime interpreter, as macros are, giving the Fish source of the module
// `build:`. It reads files only through std:comptime, so the package's `[comptime] reads` says
// what it may read, and what it read keys the check as any comptime read does.
import { readFileSync } from "node:fs";
import { expanded, sourced } from "./analysis.fsh";
import { bodyOf, type InstanceId } from "./arenas.fsh";
import { check, type Checked } from "./check.fsh";
import { comptimeCall, type ComptimeHost } from "./comptime.fsh";
import { buildFor, newCompilation, type Compilation, type Session, type Tables } from "./compilation.fsh";
import { CompileError, copyNames, formatError } from "./diag.fsh";
import { readsOf } from "./manifest.fsh";
import { load, type Loaded } from "./modules.fsh";
import type { Span, Stmt } from "./parser.fsh";

// What running a build script gave: the source it returned, or the error saying why it gave none,
// with every file loading it read or looked for either way, which a rebuild depends on.
export type BuildScriptRun = { text?: string; error?: CompileError; looked: string[] };

// Runs the build script at `script` for a file importing `build:` at `at`, in a session of its
// own with the importing build's target and flags.
/** @throws {Error | IoError} */
export function buildScriptSource(outer: Ref<Session>, script: string, at: Span): BuildScriptRun {
  const text = readFileSync(script, "utf8");
  let compilation = newCompilation(scriptSession(outer));
  compilation.reads = readsOf(script);
  let looked: string[] = [];
  let loaded: Loaded | undefined = undefined;
  try {
    loaded = load(compilation, script, text);
  } catch (e) {
    for (const f of compilation.looked) looked.push(f);
    if (e instanceof CompileError) return { error: failed(e, script, text, at), looked };
    throw e;
  }
  for (const f of compilation.looked) looked.push(f);
  let l: Loaded = loaded!;
  const found = buildDeclaration(l.modules[0]!.statements);
  if (found === undefined) return { error: new CompileError("E0911", `the build script '${script}' exports no 'function build(): string', which gives the source of 'build:'`, at.start, at.end), looked };
  if (!found!.plain) return { error: shapeError(script, at), looked };
  const start = found!.start;
  let program: Stmt[] = [];
  try {
    program = expanded(compilation, l, false);
  } catch (e) {
    if (e instanceof CompileError) return { error: failed(sourced(e, copyNames(compilation.names), l.sources), script, text, at), looked };
    throw e;
  }
  let checked: Checked | undefined = undefined;
  try {
    checked = check(compilation, program, false, true, true);
  } catch (e) {
    return { error: failed(sourced(e as CompileError, undefined, l.sources), script, text, at), looked };
  }
  let host = new ScriptHost(checked!);
  const id = host.instanceAt(start);
  if (id === undefined || host.tables.arenas.instanceOf(id!).returns !== "string") return { error: shapeError(script, at), looked };
  try {
    const value = comptimeCall(host, id!, [], { start, end: start + 1 });
    if (typeof value === "string") return { text: value, looked };
    return { error: shapeError(script, at), looked };
  } catch (e) {
    return { error: failed(sourced(e as CompileError, undefined, l.sources), script, text, at), looked };
  }
}

// A session for the script: the importing build's target, flags and comptime limits, and caches
// of its own.
function scriptSession(outer: Ref<Session>): Session {
  return {
    locking: { locked: outer.locking.locked, offline: outer.locking.offline },
    engineHook: false,
    std: { kept: [], times: [], parses: 0, last: 0 },
    build: outer.build === undefined ? undefined : buildFor(outer.build, undefined, outer.build!.release),
    comptimeSteps: outer.comptimeSteps,
    comptimeDepth: outer.comptimeDepth,
  };
}

// Where the script's exported `build` starts, and whether it is a plain function taking nothing.
function buildDeclaration(statements: Ref<Stmt[]>): { start: usize; plain: boolean } | undefined {
  for (const s of statements) {
    if (s.kind !== "export" || s.body.kind !== "function" || s.body.name !== "build" || s.body.body === undefined) continue;
    const f: Ref<Stmt> = s.body;
    if (f.kind !== "function") continue;
    return { start: f.start, plain: f.params.length === 0 && f.typeParams.length === 0 && !f.async && !f.generator && !f.macro };
  }
  return undefined;
}

function shapeError(script: string, at: Ref<Span>): CompileError {
  return new CompileError("E0911", `the build script '${script}' must export 'function build(): string', which takes nothing and gives the source of 'build:'`, at.start, at.end);
}

// The script's own error, rendered against its own files, at the import that ran it.
function failed(e: Ref<CompileError>, script: string, text: string, at: Ref<Span>): CompileError {
  return new CompileError("E0911", `the build script '${script}' failed:\n\n${formatError(e, script, text)}`, at.start, at.end);
}

// The checked script, as the host comptime runs its `build` in: every function in it is checked.
class ScriptHost implements ComptimeHost {
  tables: Tables;
  instances: InstanceId[];

  constructor(checked: Checked) {
    this.tables = checked.tables;
    this.instances = checked.instances;
  }

  ensureChecked(this: Mut<this>, _id: InstanceId): boolean {
    return true;
  }

  // The instance of the function written at `start`.
  instanceAt(this: Ref<this>, start: usize): InstanceId | undefined {
    for (const id of this.instances) if (bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)).start === start) return id;
    return undefined;
  }
}
