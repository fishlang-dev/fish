// A program loaded, its macros expanded and its files linked, as every compile and check starts.
import { writtenError } from "./program.fsh";
import { checkCapabilities, packagesOf } from "./capabilities.fsh";
import { checkIsolation, checkManifestIsolation } from "./isolation.fsh";
import { check, type Checked } from "./check.fsh";
import {
  newCompilation,
  stageEnd,
  stageStart,
  type Compilation,
  type Session,
} from "./compilation.fsh";
import {
  CompileError,
  copyNames,
  errorIn,
  named,
  type Names,
  type Source,
} from "./diag.fsh";
import { expandMacros, runLints } from "./macros.fsh";
import { sqlSchemaOf, stylesheetOf } from "./manifest.fsh";
import { flatten, load, type Loaded, type Module } from "./modules.fsh";
import { withMissingImports, type ImportSource } from "./completion.fsh";
import type { Stmt } from "./parser.fsh";
import { liftBenches, stripBenches } from "./benches.fsh";
import { liftFuzz, stripFuzz } from "./fuzz.fsh";
import { liftTests, stripTests } from "./tests.fsh";
import { topologyFileOf } from "./topology.fsh";
import { noUses, unusedIn, usesIn, type Uses } from "./deadcode.fsh";
import { blowupsIn } from "./redos.fsh";

// Checks the program whose entry is `file`, with text `src`, without building it, its package's
// tests included. The file may be one another imports, so it needs no `main`. `read` reads the
// files it imports before the disk. It compiles within `session`, whose caches it uses.
/** @throws {CompileError | Error | IoError} */
export function analyze(
  session: Session,
  src: string,
  file: string,
  read?: (path: string) => string | undefined,
): { checked: Checked; sources: Source[] } {
  let compilation = newCompilation(session);
  compilation.sql = sqlSchemaOf(file);
  compilation.css = stylesheetOf(file);
  compilation.topology = topologyFileOf(file);
  compilation.tests = true;
  let loaded = load(compilation, file, src, read);
  let program: Stmt[];
  try {
    const first = loaded.modules[0]!.pkg;
    let own: string[] = [];
    for (const m of loaded.modules)
      if (m.pkg === first && !m.path.startsWith("std:")) own.push(m.path);
    liftTests(compilation, loaded.modules, own);
    liftFuzz(compilation, loaded.modules, own);
    liftBenches(compilation, loaded.modules, own);
    program = expanded(compilation, loaded, false);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(e, copyNames(compilation.names), loaded.sources);
    throw e;
  }
  try {
    return {
      checked: check(compilation, program, false, false, true),
      sources: loaded.sources,
    };
  } catch (e) {
    if (e instanceof CompileError) {
      let files: ImportSource[] = [];
      for (const m of loaded.modules)
        files.push({ path: m.path, base: m.base, src: m.src });
      throw withMissingImports(
        sourced(e, undefined, loaded.sources),
        files,
        new Map<string, string>(),
      );
    }
    throw e;
  }
}

// The program's files with their macros expanded, linked into one program. Tests not lifted
// already are left out.
/** @throws {CompileError | Error} */
export function expanded(
  compilation: Mut<Compilation>,
  loaded: Mut<Loaded>,
  library: boolean,
): Stmt[] {
  let started = stageStart(compilation.session);
  // What the program's own files name, tests included, before tests are left out of a build.
  let uses: Uses[] = [];
  for (const m of loaded.modules) {
    let u = noUses();
    if (own(loaded, m))
      usesIn(
        { of: "stmts", node: m.statements },
        compilation.generated,
        loaded.sources,
        u,
      );
    uses.push(u);
  }
  stripTests(loaded);
  stripFuzz(loaded);
  stripBenches(loaded);
  const sandboxNoFs =
    compilation.session.sandbox !== undefined &&
    compilation.session.sandbox!.enabled &&
    !compilation.session.sandbox!.allowed.includes("fs");
  const rootIsolatedNoFs =
    loaded.fish !== undefined &&
    loaded.fish!.length > 0 &&
    loaded.fish![0]!.manifest.isolated === true &&
    !loaded.fish![0]!.manifest.capabilities.includes("fs");
  if (sandboxNoFs || rootIsolatedNoFs) {
    compilation.reads = undefined;
    compilation.readsAt = undefined;
  }
  expandMacros(compilation, loaded, library, (round, macros) =>
    check(round, macros, false, true),
  );
  let linted = runLints(compilation, loaded, library, (round, lints) =>
    check(round, lints, false, true),
  );
  if (linted.length > 0) {
    let all: CompileError[] =
      compilation.editionWarnings !== undefined
        ? compilation.editionWarnings!.map((w) => w.clone())
        : [];
    linted.reverse();
    while (linted.length > 0) all.push(linted.pop()!);
    compilation.editionWarnings = all;
  }
  // After macros, so what a dependency's own macros write is held to its capabilities too.
  checkCapabilities(loaded);
  if (compilation.session.sandbox !== undefined)
    checkIsolation(loaded, compilation.session.sandbox!);
  checkManifestIsolation(loaded);
  compilation.packages = packagesOf(loaded);
  deadCode(compilation, loaded, uses);
  stageEnd(compilation.session, "macros", started);
  started = stageStart(compilation.session);
  const program = flatten(compilation, loaded, library);
  stageEnd(compilation.session, "check", started);
  return program;
}

// Whether a file is the program's own: in the entry's package, and none of std's, a JS package's
// or a Rust crate's.
function own(loaded: Ref<Loaded>, m: Ref<Module>): boolean {
  return (
    m.pkg === loaded.modules[0]!.pkg &&
    !m.path.startsWith("std:") &&
    !m.path.startsWith("pkg:") &&
    !m.path.startsWith("rust:") &&
    m.owner === undefined
  );
}

// Warns about the program's own declarations nothing names, adding to what its files named before
// macros ran what they name after, and about its regex literals that can backtrack without end.
function deadCode(
  compilation: Mut<Compilation>,
  loaded: Ref<Loaded>,
  before: Mut<Uses[]>,
): void {
  let all: CompileError[] =
    compilation.editionWarnings !== undefined
      ? compilation.editionWarnings!.map((w) => w.clone())
      : [];
  const count = all.length;
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    if (i >= before.length || !own(loaded, m)) continue;
    let u: Mut<Uses> = before[i]!;
    usesIn(
      { of: "stmts", node: m.statements },
      compilation.generated,
      loaded.sources,
      u,
    );
    for (const w of unusedIn(m, compilation.generated, loaded.sources, u))
      all.push(w.clone());
    for (const w of blowupsIn(m, compilation.regex)) {
      // One in a quote is met wherever its macro is applied.
      const e = writtenError(compilation.files, w.clone());
      if (!all.some((x) => x.code === e.code && x.start === e.start))
        all.push(e);
    }
  }
  if (all.length > count) compilation.editionWarnings = all;
}

// A compile error given the program's other files to render against, and, when it was thrown
// before a check named it, the names its compilation made up.
export function sourced(
  e: CompileError,
  names: Names | undefined,
  sources: Ref<Source[]>,
): CompileError {
  let out = names === undefined ? e : named(e, names);
  const i = sources.findIndex((s) => s.made !== undefined);
  if (i >= 0) out = errorIn(sources[i as usize]!.made!, out);
  out.sources = [...sources];
  return out;
}
