// Build scripts: the entry package's `build.fsh`, checked as a program of its own and its
// `build()` run in the comptime interpreter, as macros are, giving the Fish source of the module
// `build:`. It reads files only through std:comptime, so the package's `[comptime] reads` says
// what it may read, and what it read keys the check as any comptime read does.
import { readFileSync } from "std:fs";
import { expanded, sourced } from "./analysis.fsh";
import { bodyOf, type InstanceId } from "./arenas.fsh";
import { check, type Checked } from "./check.fsh";
import { comptimeCall, type ComptimeHost } from "./comptime.fsh";
import {
  newCompilation,
  type BuildScriptRun,
  type Compilation,
  type ScriptSettings,
  type Session,
  type Tables,
} from "./compilation.fsh";
import { CompileError, copyNames, formatError } from "./diag.fsh";
import { readsOf } from "./manifest.fsh";
import { load, type Loaded } from "./modules.fsh";
import type { Span, Stmt } from "./parser.fsh";

// `buildScriptSource` as a session holds it, which can't throw: what reading or running the script
// throws becomes the error the import reports.
export function runBuildScript(
  from: ScriptSettings,
  script: string,
  at: Span,
): BuildScriptRun {
  const start = at.start;
  const end = at.end;
  try {
    return buildScriptSource(from, script, at);
  } catch (e) {
    return {
      error: new CompileError(
        "E0913",
        `the build script '${script}' couldn't run: ${(e as Error).message}`,
        start,
        end,
      ),
      looked: [script],
    };
  }
}

// Runs the build script at `script` for a file importing `build:` at `at`, in a session of its
// own with the importing build's target and flags.
/** @throws {Error | IoError} */
export function buildScriptSource(
  from: ScriptSettings,
  script: string,
  at: Span,
): BuildScriptRun {
  const text = readFileSync(script, "utf8");
  let compilation = newCompilation(scriptSession(from));
  compilation.reads = readsOf(script);
  let looked: string[] = [];
  let loaded: Loaded | undefined = undefined;
  try {
    loaded = load(compilation, script, text);
  } catch (e) {
    for (const f of compilation.looked) looked.push(f);
    if (e instanceof CompileError)
      return { error: failed(e, script, text, at), looked };
    throw e;
  }
  for (const f of compilation.looked) looked.push(f);
  let l: Loaded = loaded!;
  const found = buildDeclaration(l.modules[0]!.statements);
  if (found === undefined)
    return {
      error: new CompileError(
        "E0913",
        `the build script '${script}' exports no 'function build(): string', which gives the source of 'build:'`,
        at.start,
        at.end,
      ),
      looked,
    };
  if (!found!.plain) return { error: shapeError(script, at), looked };
  const start = found!.start;
  let program: Stmt[] = [];
  try {
    program = expanded(compilation, l, false);
  } catch (e) {
    if (e instanceof CompileError)
      return {
        error: failed(
          sourced(e, copyNames(compilation.names), l.sources),
          script,
          text,
          at,
        ),
        looked,
      };
    throw e;
  }
  let checked: Checked | undefined = undefined;
  try {
    checked = check(compilation, program, false, true, true);
  } catch (e) {
    return {
      error: failed(
        sourced(e as CompileError, undefined, l.sources),
        script,
        text,
        at,
      ),
      looked,
    };
  }
  let host = new ScriptHost(checked!);
  const id = host.instanceAt(start);
  if (
    id === undefined ||
    host.tables.arenas.instanceOf(id!).returns !== "string"
  )
    return { error: shapeError(script, at), looked };
  try {
    const value = comptimeCall(host, id!, [], { start, end: start + 1 });
    if (typeof value === "string") return { text: value, looked };
    return { error: shapeError(script, at), looked };
  } catch (e) {
    return {
      error: failed(
        sourced(e as CompileError, undefined, l.sources),
        script,
        text,
        at,
      ),
      looked,
    };
  }
}

// A session for the script: the importing build's target, flags and comptime limits, and caches
// of its own.
function scriptSession(from: ScriptSettings): Session {
  return {
    locking: { locked: from.locked, offline: from.offline },
    engineHook: false,
    std: { kept: [], times: [], parses: 0, last: 0 },
    build: from.build,
    comptimeSteps: from.comptimeSteps,
    comptimeDepth: from.comptimeDepth,
  };
}

// Where the script's exported `build` starts, and whether it is a plain function taking nothing.
function buildDeclaration(
  statements: Ref<Stmt[]>,
): { start: usize; plain: boolean } | undefined {
  for (const s of statements) {
    if (
      s.kind !== "export" ||
      s.body.kind !== "function" ||
      s.body.name !== "build" ||
      s.body.body === undefined
    )
      continue;
    const f: Ref<Stmt> = s.body;
    if (f.kind !== "function") continue;
    return {
      start: f.start,
      plain:
        f.params.length === 0 &&
        f.typeParams.length === 0 &&
        !f.async &&
        !f.generator &&
        !f.macro,
    };
  }
  return undefined;
}

function shapeError(script: string, at: Ref<Span>): CompileError {
  return new CompileError(
    "E0913",
    `the build script '${script}' must export 'function build(): string', which takes nothing and gives the source of 'build:'`,
    at.start,
    at.end,
  );
}

// The script's own error, rendered against its own files, at the import that ran it.
function failed(
  e: Ref<CompileError>,
  script: string,
  text: string,
  at: Ref<Span>,
): CompileError {
  return new CompileError(
    "E0913",
    `the build script '${script}' failed:\n\n${formatError(e, script, text)}`,
    at.start,
    at.end,
  );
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
    for (const id of this.instances)
      if (
        bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)).start ===
        start
      )
        return id;
    return undefined;
  }
}
