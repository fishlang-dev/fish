// Shared in-process compiler session for CLI-shaped unit tests.
// Keeps parsed std sections warm across sequential compile, check, and analyze calls
// (using Session.std.eager = true) while constructing a fresh Session and Compilation
// for each call so per-program errors, warnings, flags, and caches never leak.
import { mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { analyze, sourced } from "../../src/analysis.fsh";
import type { Checked } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";

export type Panic = "unwind" | "abort";
export type Profiling = boolean | "heap" | "trace" | "copies";
import {
  buildFor,
  newCompilation,
  newSession,
  type BuildFlag,
  type BuildInfo,
  type Session,
} from "../../src/compilation.fsh";
import {
  CompileError,
  copyNames,
  formatError,
  type Source,
} from "../../src/diag.fsh";
import type { Stmt } from "../../src/parser.fsh";
import { checkedSource } from "../../src/queries.fsh";
import { removed, scratch } from "./support.fsh";

export type StdCache = {
  kept: Stmt[][];
  times: usize[];
  parses: usize;
  last: usize;
  eager?: boolean;
};

export type InProcessOptions = {
  file?: string;
  release?: boolean;
  panic?: Panic;
  library?: boolean;
  leaks?: boolean;
  debug?: boolean;
  profile?: Profiling;
  triple?: string;
  flags?: BuildFlag[];
  overflowChecks?: boolean;
  engineHook?: boolean;
  checkCache?: boolean;
  comptimeSteps?: i64;
  comptimeDepth?: i64;
  layoutSeed?: u64;
};

export type InProcessCompileResult = {
  ok: boolean;
  ir: string;
  warnings: CompileError[];
  warningText: string;
  error?: CompileError;
  errorText: string;
  stdParsesDelta: usize;
};

export type InProcessCheckResult = {
  ok: boolean;
  warnings: CompileError[];
  warningText: string;
  error?: CompileError;
  errorText: string;
  stdParsesDelta: usize;
};

export type InProcessAnalyzeResult = {
  ok: boolean;
  checked?: Checked;
  sources: Source[];
  warnings: CompileError[];
  warningText: string;
  error?: CompileError;
  errorText: string;
  stdParsesDelta: usize;
};

function emptyStdCache(): StdCache {
  return { kept: [], times: [], parses: 0, last: 0, eager: true };
}

function cloneStdCache(std: Ref<StdCache>): StdCache {
  return {
    kept: std.kept.clone(),
    times: std.times.clone(),
    parses: std.parses,
    last: std.last,
    eager: true,
  };
}

function formatWarnings(
  warnings: Ref<CompileError[]>,
  file: string,
  src: string,
): string {
  let out = "";
  for (const w of warnings) out += `${formatError(w, file, src, "warning")}\n`;
  return out;
}

function writeProjectFiles(
  dir: string,
  files: Ref<[string, string][]>,
): void throws IoError {
  for (const [rel, content] of files) {
    const dest = join(dir, rel);
    mkdirSync(dirname(dest), { recursive: true });
    writeFileSync(dest, content);
  }
}

export class InProcessSession {
  #std: StdCache;

  constructor() {
    this.#std = emptyStdCache();
  }

  // Total number of std section parses performed across this session so far.
  stdParses(this: Ref<this>): usize {
    return this.#std.parses;
  }

  // Number of std sections currently cached in this session.
  stdKeptSections(this: Ref<this>): usize {
    let count: usize = 0;
    for (const section of this.#std.kept) if (section.length > 0) count++;
    return count;
  }

  // Drops all cached std sections so the next call parses std from scratch.
  resetStd(this: Mut<this>): void {
    this.#std = emptyStdCache();
  }

  #makeSession(
    this: Ref<this>,
    opts: Ref<InProcessOptions | undefined>,
    plain: boolean,
  ): Session {
    let session = newSession();
    session.std = cloneStdCache(this.#std);
    session.plain = plain;
    session.checkCache =
      opts !== undefined && opts!.checkCache !== undefined
        ? opts!.checkCache
        : false;
    if (opts !== undefined) {
      if (opts!.engineHook === true) session.engineHook = true;
      if (opts!.comptimeSteps !== undefined)
        session.comptimeSteps = opts!.comptimeSteps;
      if (opts!.comptimeDepth !== undefined)
        session.comptimeDepth = opts!.comptimeDepth;
      if (opts!.layoutSeed !== undefined) session.layoutSeed = opts!.layoutSeed;
      const release = opts!.release === true;
      const triple = opts!.triple ?? "";
      let flags: BuildFlag[] = [];
      if (opts!.flags !== undefined)
        for (const f of opts!.flags!)
          flags.push({ name: f.name, value: f.value });
      if (
        release ||
        triple !== "" ||
        flags.length > 0 ||
        opts!.overflowChecks !== undefined
      ) {
        const info: BuildInfo = {
          triple,
          release,
          flags,
          overflowChecks: opts!.overflowChecks,
        };
        session.build = buildFor(info, undefined, release);
      }
    }
    return session;
  }

  #absorbStd(this: Mut<this>, std: Mut<StdCache>): void {
    this.#std = {
      kept: std.kept.splice(0),
      times: std.times.splice(0),
      parses: std.parses,
      last: std.last,
      eager: true,
    };
  }

  // Compiles `source` to LLVM IR in process using a fresh compilation seeded with kept std.
  compile(
    this: Mut<this>,
    source: string,
    opts?: InProcessOptions,
  ): InProcessCompileResult {
    const file =
      opts !== undefined && opts!.file !== undefined ? opts!.file! : "main.fsh";
    const release = opts !== undefined && opts!.release === true;
    const panic: Panic =
      opts !== undefined && opts!.panic !== undefined ? opts!.panic! : "unwind";
    const library = opts !== undefined && opts!.library === true;
    const leaks = opts !== undefined && opts!.leaks === true;
    const debug = opts !== undefined && opts!.debug === true;
    const profile: Profiling =
      opts !== undefined && opts!.profile !== undefined ? opts!.profile! : false;
    const beforeParses = this.#std.parses;

    try {
      let session = this.#makeSession(opts, true);
      session.build = buildFor(session.build, undefined, release);
      let looked: string[] = [];
      let made = checkedSource(
        newCompilation(session),
        file,
        source,
        library ? new Set<string>() : false,
        looked,
      );
      const sources = [...made.loaded.sources];
      const names = copyNames(made.checked.tables.names);
      let done = (() => {
        try {
          return codegenChecked(made.checked, {
            src: source,
            file,
            release,
            panic,
            library,
            sources,
            leaks,
            profile,
            debug,
            keep: false,
          });
        } catch (e) {
          if (e instanceof CompileError)
            throw sourced(e, names, made.loaded.sources);
          throw e;
        }
      })();
      this.#absorbStd(done.checked.tables.session.std);
      const warningText = formatWarnings(done.checked.warnings, file, source);
      return {
        ok: true,
        ir: done.ir.join("\n"),
        warnings: done.checked.warnings,
        warningText,
        errorText: "",
        stdParsesDelta: this.#std.parses - beforeParses,
      };
    } catch (e) {
      if (e instanceof CompileError) {
        const errorText = formatError(e, file, source, "error");
        return {
          ok: false,
          ir: "",
          warnings: [],
          warningText: "",
          error: e,
          errorText,
          stdParsesDelta: 0,
        };
      }
      return {
        ok: false,
        ir: "",
        warnings: [],
        warningText: "",
        errorText: e.message,
        stdParsesDelta: 0,
      };
    }
  }

  // Compiles an existing file on disk to LLVM IR in process.
  compileFile(
    this: Mut<this>,
    file: string,
    opts?: InProcessOptions,
  ): InProcessCompileResult {
    let source = "";
    try {
      source = readFileSync(file, "utf8");
    } catch (e) {
      return {
        ok: false,
        ir: "",
        warnings: [],
        warningText: "",
        errorText: `can't read ${file}: ${e.message}`,
        stdParsesDelta: 0,
      };
    }
    const merged: InProcessOptions =
      opts === undefined ? { file } : { ...opts!, file };
    return this.compile(source, merged);
  }

  // Writes a multi-file project to a temporary directory, compiles it to LLVM IR, and cleans up.
  compileProject(
    this: Mut<this>,
    files: Ref<[string, string][]>,
    entry = "main.fsh",
    opts?: InProcessOptions,
  ): InProcessCompileResult {
    const dir = scratch("fish-inproc-compile-");
    try {
      writeProjectFiles(dir, files);
      return this.compileFile(join(dir, entry), opts);
    } catch (e) {
      return {
        ok: false,
        ir: "",
        warnings: [],
        warningText: "",
        errorText: e.message,
        stdParsesDelta: 0,
      };
    } finally {
      removed(dir);
    }
  }

  // Typechecks `source` as a full program (or library when `opts.library` is true) in process.
  check(
    this: Mut<this>,
    source: string,
    opts?: InProcessOptions,
  ): InProcessCheckResult {
    const file =
      opts !== undefined && opts!.file !== undefined ? opts!.file! : "main.fsh";
    const library = opts !== undefined && opts!.library === true;
    const beforeParses = this.#std.parses;

    try {
      const session = this.#makeSession(opts, true);
      let looked: string[] = [];
      let made = checkedSource(
        newCompilation(session),
        file,
        source,
        library ? new Set<string>() : false,
        looked,
      );
      this.#absorbStd(made.checked.tables.session.std);
      const warningText = formatWarnings(made.checked.warnings, file, source);
      return {
        ok: true,
        warnings: made.checked.warnings,
        warningText,
        errorText: "",
        stdParsesDelta: this.#std.parses - beforeParses,
      };
    } catch (e) {
      if (e instanceof CompileError) {
        const errorText = formatError(e, file, source, "error");
        return {
          ok: false,
          warnings: [],
          warningText: "",
          error: e,
          errorText,
          stdParsesDelta: 0,
        };
      }
      return {
        ok: false,
        warnings: [],
        warningText: "",
        errorText: e.message,
        stdParsesDelta: 0,
      };
    }
  }

  // Typechecks an existing file on disk in process.
  checkFile(
    this: Mut<this>,
    file: string,
    opts?: InProcessOptions,
  ): InProcessCheckResult {
    let source = "";
    try {
      source = readFileSync(file, "utf8");
    } catch (e) {
      return {
        ok: false,
        warnings: [],
        warningText: "",
        errorText: `can't read ${file}: ${e.message}`,
        stdParsesDelta: 0,
      };
    }
    const merged: InProcessOptions =
      opts === undefined ? { file } : { ...opts!, file };
    return this.check(source, merged);
  }

  // Writes a multi-file project to a temporary directory, typechecks it, and cleans up.
  checkProject(
    this: Mut<this>,
    files: Ref<[string, string][]>,
    entry = "main.fsh",
    opts?: InProcessOptions,
  ): InProcessCheckResult {
    const dir = scratch("fish-inproc-check-");
    try {
      writeProjectFiles(dir, files);
      return this.checkFile(join(dir, entry), opts);
    } catch (e) {
      return {
        ok: false,
        warnings: [],
        warningText: "",
        errorText: e.message,
        stdParsesDelta: 0,
      };
    } finally {
      removed(dir);
    }
  }

  // Runs `analyze` in process (tests lifted, no `main` required, optional virtual file reader).
  analyze(
    this: Mut<this>,
    source: string,
    opts?: InProcessOptions,
    read?: (path: string) => string | undefined,
  ): InProcessAnalyzeResult {
    const file =
      opts !== undefined && opts!.file !== undefined ? opts!.file! : "main.fsh";
    const beforeParses = this.#std.parses;

    try {
      const session = this.#makeSession(opts, false);
      let made = analyze(session, source, file, read);
      this.#absorbStd(made.checked.tables.session.std);
      const warningText = formatWarnings(made.checked.warnings, file, source);
      const warnings = made.checked.warnings.map((w) => w.clone());
      return {
        ok: true,
        checked: made.checked,
        sources: made.sources,
        warnings,
        warningText,
        errorText: "",
        stdParsesDelta: this.#std.parses - beforeParses,
      };
    } catch (e) {
      if (e instanceof CompileError) {
        const errorText = formatError(e, file, source, "error");
        return {
          ok: false,
          sources: [],
          warnings: [],
          warningText: "",
          error: e,
          errorText,
          stdParsesDelta: 0,
        };
      }
      return {
        ok: false,
        sources: [],
        warnings: [],
        warningText: "",
        errorText: e.message,
        stdParsesDelta: 0,
      };
    }
  }

  // Runs `analyze` on an existing file on disk in process.
  analyzeFile(
    this: Mut<this>,
    file: string,
    opts?: InProcessOptions,
  ): InProcessAnalyzeResult {
    let source = "";
    try {
      source = readFileSync(file, "utf8");
    } catch (e) {
      return {
        ok: false,
        sources: [],
        warnings: [],
        warningText: "",
        errorText: `can't read ${file}: ${e.message}`,
        stdParsesDelta: 0,
      };
    }
    const merged: InProcessOptions =
      opts === undefined ? { file } : { ...opts!, file };
    return this.analyze(source, merged);
  }
}

const SHARED_SESSION = lazy(
  () => new Lock<InProcessSession>(new InProcessSession()),
);

export function compileInProcess(
  source: string,
  opts?: InProcessOptions,
): InProcessCompileResult {
  return SHARED_SESSION.update((s) => s.compile(source, opts));
}

export function compileFileInProcess(
  file: string,
  opts?: InProcessOptions,
): InProcessCompileResult {
  return SHARED_SESSION.update((s) => s.compileFile(file, opts));
}

export function compileProjectInProcess(
  files: Ref<[string, string][]>,
  entry = "main.fsh",
  opts?: InProcessOptions,
): InProcessCompileResult {
  return SHARED_SESSION.update((s) => s.compileProject(files, entry, opts));
}

export function checkInProcess(
  source: string,
  opts?: InProcessOptions,
): InProcessCheckResult {
  return SHARED_SESSION.update((s) => s.check(source, opts));
}

export function checkFileInProcess(
  file: string,
  opts?: InProcessOptions,
): InProcessCheckResult {
  return SHARED_SESSION.update((s) => s.checkFile(file, opts));
}

export function checkProjectInProcess(
  files: Ref<[string, string][]>,
  entry = "main.fsh",
  opts?: InProcessOptions,
): InProcessCheckResult {
  return SHARED_SESSION.update((s) => s.checkProject(files, entry, opts));
}

export function analyzeInProcess(
  source: string,
  opts?: InProcessOptions,
  read?: (path: string) => string | undefined,
): InProcessAnalyzeResult {
  return SHARED_SESSION.update((s) => s.analyze(source, opts, read));
}

export function analyzeFileInProcess(
  file: string,
  opts?: InProcessOptions,
): InProcessAnalyzeResult {
  return SHARED_SESSION.update((s) => s.analyzeFile(file, opts));
}

export function sharedStdParses(): usize {
  return SHARED_SESSION.update((s) => s.stdParses());
}

export function resetSharedSession(): void {
  SHARED_SESSION.update((s) => {
    s.resetStd();
  });
}
