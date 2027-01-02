// Every check of a program passes through here: the clean path, and the kept one a rebuild takes.
// A `Queries` holds what one program is checked with and the check the last run of it kept, so a
// rebuild whose files all read as they did is not checked again, and one after an edit checks only
// the bodies that changed. `fishc build`, `fishc check` and `fishc watch` all drive it; the
// language server holds one per program, and the cache on disk reads and writes one here.
import type { Reads } from "./reads.fsh";
import {
  MANIFEST,
  readableFiles,
  readsOf,
  sqlSchemaOf,
  stylesheetOf,
} from "./manifest.fsh";
import { LOCKFILE } from "./dependencies.fsh";
import { readFileSync, realpathSync } from "std:fs";
import { join, resolve } from "std:path";
import type { InstanceId } from "./arenas.fsh";
import { runStartUp } from "./startup.fsh";
import { expanded, sourced } from "./analysis.fsh";
import {
  checkKeeping,
  checkKeepingAsync,
  recheckKept,
  type Checked,
  type CheckerParts,
} from "./check.fsh";
import {
  newCompilation,
  partEnd,
  partStart,
  stageEnd,
  stageStart,
  stopAfter,
  type Compilation,
  type Session,
  type SqlSchemaFile,
} from "./compilation.fsh";
import {
  CHECK_FORMAT,
  checkKey,
  checkPath,
  compilerDigest,
  readCheck,
  writeCheck,
  writtenWarnings,
  type Envelope,
} from "./checkcache.fsh";
import {
  CompileError,
  compileErrors,
  copyNames,
  type Source,
} from "./diag.fsh";
import {
  classified,
  type Changed,
  type Edit,
  type Replaced,
} from "./edits.fsh";
import {
  composedMoves,
  keptText,
  loadedContents,
  reloaded,
  spillFrom,
  takenBodies,
  textIn,
  unchanged,
  type Kept,
} from "./incremental.fsh";
import { load, type Loaded, type Module } from "./modules.fsh";
import { enforceBoundaries } from "./boundaries.fsh";
import { withMissingImports, type ImportSource } from "./completion.fsh";
import { frameShape } from "./layout.fsh";
import { movedStmt } from "./nodes.fsh";
import type { Stmt } from "./parser.fsh";
import { liftBenches } from "./benches.fsh";
import { liftFuzz } from "./fuzz.fsh";
import { liftTests } from "./tests.fsh";
import { FILE_SPAN } from "./program.fsh";
import { attachStdImage } from "./std_image.fsh";
import { topologyFileOf } from "./topology.fsh";

// What one program is checked with: everything a check of it needs that is not the check itself.
// A kept check is passed in and handed back rather than held here, since it is an owned value
// whose every move is a copy of the checker's tables; whoever generates from one keeps it.
// A program loaded and keyed, not yet checked.
export type Prepared = {
  compilation: Compilation;
  loaded: Loaded;
  contents: Map<string, string | undefined>;
  key: string;
};

export class Queries {
  entry: string;
  manifest: string | undefined;
  open: Map<string, string>;
  editing: boolean;

  // `entry` is the program's entry file, `manifest` its package's, which a build may read, and
  // `open` the text of any file an editor holds unsaved, by path, which is read before the disk.
  // `editing` checks as an editor needs it rather than as a build does: the package's tests are
  // lifted into the program, so an error inside a `test` block is reported, and the entry needs
  // no `main`, since it may be a file another imports.
  constructor(
    entry: string,
    manifest: string | undefined,
    open: Map<string, string>,
    editing = false,
  ) {
    this.entry = entry;
    this.manifest = manifest;
    this.open = open;
    this.editing = editing;
  }

  // The program checked: `kept`, when every file it read still reads as it did; that check with
  // the edited bodies checked again, where they can be; or the program checked afresh.
  /** @throws {CompileError | Error | IoError} */
  checked(
    this: Ref<this>,
    session: Session,
    looked: Mut<string[]>,
    kept: Kept | undefined,
  ): Kept {
    return checkedFrom(
      session,
      this.entry,
      looked,
      kept,
      this.manifest,
      this.open,
      this.editing,
    );
  }

  // The program loaded and keyed, for a build to look for its output before it checks.
  /** @throws {CompileError | Error | IoError} */
  prepared(this: Ref<this>, session: Session, looked: Mut<string[]>): Prepared {
    return preparedFrom(
      session,
      this.entry,
      looked,
      this.manifest,
      this.open,
      this.editing,
    );
  }

  // What `prepared` loaded, checked afresh.
  /** @throws {CompileError | Error | IoError} */
  checkedPrepared(this: Ref<this>, prepared: Prepared): Kept {
    return checkedPrepared(prepared, this.editing, this.open);
  }

  /** @throws {CompileError | Error | IoError} */
  async checkedPreparedAsync(
    this: Ref<this>,
    prepared: Prepared,
  ): Promise<Kept> {
    return await checkedPreparedAsync(prepared, this.editing, this.open);
  }
}

// The program checked: `kept`'s, given `session`, when every file it read reads as it did, or else
// loaded and checked afresh.
/** @throws {CompileError | Error | IoError} */
function checkedFrom(
  session: Session,
  file: string,
  looked: Mut<string[]>,
  kept: Kept | undefined,
  manifest: string | undefined,
  open: Ref<Map<string, string>>,
  editing: boolean,
): Kept {
  if (kept !== undefined) {
    let reused = kept;
    reused.checked.tables.session = session;
    const comparing = partStart(reused.checked.tables.session);
    const same = unchanged(reused.contents, open);
    partEnd(reused.checked.tables.session, "reload compare", comparing);
    if (same) {
      for (const f of reused.contents.keys()) looked.push(f);
      reused.carried++;
      reused.rechecked = new Set<InstanceId>();
      return reused;
    }
    let { done, session: back } = rechecked(reused, open);
    if (done !== undefined) {
      let carried = done;
      for (const f of carried.contents.keys()) looked.push(f);
      carried.carried++;
      return carried;
    }
    return checkedAfresh(back!, file, looked, manifest, open, editing);
  }
  return checkedAfresh(session, file, looked, manifest, open, editing);
}

// The program loaded and checked afresh, with what to keep of it.
/** @throws {CompileError | Error | IoError} */
function checkedAfresh(
  session: Session,
  file: string,
  looked: Mut<string[]>,
  manifest: string | undefined,
  open: Ref<Map<string, string>>,
  editing: boolean,
): Kept {
  return checkedPrepared(
    preparedFrom(session, file, looked, manifest, open, editing),
    editing,
    open,
  );
}

// The program loaded, with every file it read and the key they give its check: "" when the cache
// is off. A build looks for its output under that key before deciding to check at all.
/** @throws {CompileError | Error | IoError} */
function preparedFrom(
  session: Session,
  file: string,
  looked: Mut<string[]>,
  manifest: string | undefined,
  open: Ref<Map<string, string>>,
  editing: boolean,
): Prepared {
  const manifestText =
    manifest !== undefined ? textIn(open, manifest!) : undefined;
  const src = textIn(open, file);
  let compilation = newCompilation(session);
  attachStdImage(compilation.session);
  // An editor's file may be half written: its syntax errors are reported with the rest's check.
  if (editing) compilation.syntax = [];
  let loaded = loadedFrom(
    compilation,
    file,
    src !== undefined ? src! : readFileSync(file, "utf8"),
    looked,
    open,
  );
  stopAfter(compilation.session, "parse");
  enforceBoundaries(loaded);
  // Every file the load read, which is what the cached check is keyed by.
  let contents = loadedContents(loaded, looked, manifest, manifestText, open);
  // The files comptime may read, in every package the program's files are in, key it too,
  // whichever of them it reads.
  let reads: (Reads | undefined)[] = [];
  if (compilation.reads !== undefined) reads.push(compilation.reads!.clone());
  if (compilation.readsAt !== undefined)
    for (const r of compilation.readsAt!)
      if (r.reads !== undefined) reads.push(r.reads!.clone());
  for (const path of readableFiles(reads))
    contents.set(path, textIn(open, path));
  // So does every package's manifest and lockfile: a grant or a stated capability changed there
  // changes what the check allows.
  if (loaded.fish !== undefined) {
    for (const p of loaded.fish!) {
      for (const name of [MANIFEST, LOCKFILE]) {
        const path = join(p.dir, name);
        if (!contents.has(path)) contents.set(path, textIn(open, path));
      }
    }
  }
  // So does the schema `sql` templates are checked against.
  if (compilation.sql !== undefined)
    contents.set(compilation.sql!.path, textIn(open, compilation.sql!.path));
  if (compilation.css !== undefined)
    contents.set(compilation.css!.path, textIn(open, compilation.css!.path));
  if (compilation.topology !== undefined)
    contents.set(compilation.topology!.path, compilation.topology!.text);
  // std:build's text is made from the build's target and flags rather than read, and std:i18n's
  // from whichever locale files there are, so each keys too.
  let entry = file;
  for (const m of loaded.modules)
    if (m.path === "std:build" || m.path === "std:i18n")
      entry = `${entry}\0${m.src}`;
  const key = cached(compilation.session)
    ? checkKey(compilerDigest(), entry, editing, false, contents)
    : "";
  return { compilation, loaded, contents, key };
}

// The program `prepared` loaded, checked.
/** @throws {CompileError | Error | IoError} */
function checkedPrepared(
  prepared: Prepared,
  editing: boolean,
  open: Ref<Map<string, string>>,
): Kept {
  let { compilation, loaded, contents, key } = prepared;
  const reachableOnly = compilation.session.reachableOnly === true;
  // The check on disk is noted, but what is checked here is kept for a rebuild or an editor, which
  // need the checked program itself; only `fishc check` takes the warnings a hit gives instead.
  const found = key !== "" ? readCheck(checkPath(key), key) : undefined;
  noteCache(
    compilation.session,
    found !== undefined ? "cache hit" : "cache miss",
  );
  let made = checkedLoaded(compilation, loaded, false, editing, open);
  if (key !== "" && found === undefined && !reachableOnly)
    kept(key, made.checked);
  return {
    checked: made.checked,
    parts: made.parts,
    loaded: made.loaded,
    contents,
    carried: 0,
  };
}

// Compiler check pipeline; async only to await parallel move-check workers.
@allow("blocking")
/** @throws {CompileError | Error | IoError} */
async function checkedPreparedAsync(
  prepared: Prepared,
  editing: boolean,
  open: Ref<Map<string, string>>,
): Promise<Kept> {
  let { compilation, loaded, contents, key } = prepared;
  const reachableOnly = compilation.session.reachableOnly === true;
  const found = key !== "" ? readCheck(checkPath(key), key) : undefined;
  noteCache(
    compilation.session,
    found !== undefined ? "cache hit" : "cache miss",
  );
  let made = await checkedLoadedAsync(
    compilation,
    loaded,
    false,
    editing,
    open,
  );
  if (key !== "" && found === undefined && !reachableOnly)
    kept(key, made.checked);
  return {
    checked: made.checked,
    parts: made.parts,
    loaded: made.loaded,
    contents,
    carried: 0,
  };
}

// Whether this run may read and write cached checks. `FISH_NO_CHECK_CACHE` turns it off, which
// `--no-check-cache` sets, so a build can be made to check whatever the cache holds.
function cached(session: Ref<Session>): boolean {
  return (
    session.checkCache !== false &&
    process.env.FISH_NO_CHECK_CACHE === undefined
  );
}

// What the check stage's line says about the cache, when a run is timing itself.
function noteCache(session: Mut<Session>, note: string): void {
  if (session.timings !== undefined) session.timings!.notes.set("check", note);
}

// Writes the check for `key` to the cache: its envelope and its warnings, which `fishc check` gives
// back for an unchanged program. A cache that cannot be written is not a failure.
function kept(key: string, checked: Ref<Checked>): void {
  const envelope: Envelope = {
    format: CHECK_FORMAT,
    key,
    instances: checked.tables.arenas.instanceCount(),
    bodies: checked.tables.arenas.bodyCount(),
    classes: checked.tables.arenas.classCount(),
    entries: 0,
  };
  writeCheck(checkPath(key), envelope, writtenWarnings(checked.warnings));
}

// The kept program checked again after edits to its own files, or the session back, for a build
// afresh. A kept check holds what every body read of the others, so it stands only while an edit
// changes nothing another body can see. The program is checked afresh when:
// - a file other than its own package's changed: a dependency's code is held to its capabilities
//   by a walk of the whole program,
// - an edit changed anything outside the bodies of functions, methods and accessors, a signature
//   among it, names a part of std its file didn't or stops naming one, or adds or drops an
//   object's getter,
// - an edited body is one a macro or comptime ran, declares a type, adds routes a link or the
//   API document reads or classes the stylesheet keeps the rules of,
// - an edited body, checked again, comes out giving, throwing or borrowing something else, only
//   calling other closures than before, or, for an async function or a generator, keeping something
//   else in its frame, or it changes which parameters are inferred to be borrowed.
/** @throws {CompileError | IoError} */
function rechecked(
  kept: Kept,
  open: Ref<Map<string, string>>,
): { done: Kept | undefined; session: Session | undefined } {
  let k = kept;
  let edits: [usize, string][] = [];
  let fresh = false;
  const reading = partStart(k.checked.tables.session);
  for (const [f, text] of k.contents) {
    const now = textIn(open, f);
    if (now === text) continue;
    const index = k.loaded.modules.findIndex((m) => m.path === f);
    if (index < 0 || now === undefined) fresh = true;
    else edits.push([index as usize, now!]);
  }
  partEnd(k.checked.tables.session, "reload read", reading);
  const classifying = partStart(k.checked.tables.session);
  let classes: Edit[] = [];
  for (const [index, now] of edits) {
    const edit = classified(k.loaded.modules[index]!.src, now);
    if (
      edit.fallback !== undefined ||
      (k.loaded.macroFiles ?? []).includes(index) ||
      k.loaded.modules[index]!.pkg !== k.loaded.modules[0]!.pkg ||
      edit.changed.some((c) => c.name === "constructor")
    )
      fresh = true;
    classes.push(edit);
  }
  partEnd(k.checked.tables.session, "reload classify", classifying);
  if (fresh) return spent(k);
  const started = stageStart(k.checked.tables.session);
  let bodies: Replaced[] = [];
  let at: usize = 0;
  for (const [index, now] of edits) {
    const edit: Ref<Edit> = classes[at]!;
    at++;
    const base = k.loaded.modules[index]!.base;
    const file = k.loaded.modules[index]!.file;
    const before = k.loaded.modules[index]!.src;
    // A changed body is named in the program as its file's link names it.
    let wanted: { owner: string | undefined; name: string }[] = [];
    for (const c of edit.changed)
      wanted.push(
        c.owner !== undefined
          ? {
              owner: uniqueIn(k.loaded, index, c.owner!),
              name: c.name,
            }
          : {
              owner: undefined,
              name: uniqueIn(k.loaded, index, c.name),
            },
      );
    let r = reloaded(k, index, now);
    if (r.fallback !== undefined) return spent(k);
    let taken = takenBodies(r.statements, wanted, k.checked.tables.prologues);
    if (taken === undefined) return spent(k);
    // The entry has no source of its own until a kept check maps its positions.
    const known = k.loaded.sources.findIndex((x) => x.base === base);
    if (known < 0) k.loaded.sources.unshift({ base, src: before, file });
    const s: usize = known < 0 ? 0 : (known as usize);
    const mapped: Ref<[usize, usize, usize][] | undefined> =
      k.loaded.sources[s]!.moves;
    const was: [usize, usize, usize][] | undefined =
      mapped !== undefined ? [...mapped!] : undefined;
    let moves = composedMoves(was, before.length, edit.moves);
    let spill = spillFrom(was, before.length);
    // Each body read again is put past every position the kept check holds, mapped to where it is.
    let found = taken;
    while (found.length > 0) {
      let body = found.shift()!;
      const ci = wanted.findIndex(
        (w) => w.owner === body.owner && w.name === body.name,
      );
      const c: Ref<Changed> = edit.changed[ci as usize]!;
      const by = (spill as i64) - (c.start as i64);
      let moved: Stmt[] = [];
      if (
        k.loaded.startUp !== undefined &&
        body.owner === undefined &&
        body.name === "main"
      )
        moved.push(
          movedStmt(
            runStartUp(
              k.checked.tables.ids,
              k.loaded.startUp === "async",
              { start: base + c.start, end: base + c.start },
            ),
            by,
          ),
        );
      while (body.statements.length > 0)
        moved.push(movedStmt(body.statements.shift()!, by));
      moves.push([spill, spill + (c.end - c.start), c.start]);
      spill = spill + (c.end - c.start) + 1;
      bodies.push({ owner: body.owner, name: body.name, statements: moved });
    }
    if (spill >= (FILE_SPAN as usize)) return spent(k);
    const held = k.checked.tables.files.findIndex((x) => x.base === base);
    if (held >= 0)
      k.checked.tables.files[held as usize]!.src = keptText(now, moves);
    k.loaded.sources[s]!.src = now;
    k.loaded.sources[s]!.moves = moves;
    k.contents.set(k.loaded.modules[index]!.path, now);
    // Recompute unused-declaration (W0015) warnings for this edited module, mapping spans back
    // into kept-position space so diag.fsh's `moves` translation locates them accurately.
    let keptWarnings: CompileError[] = [];
    if (k.checked.tables.editionWarnings !== undefined)
      for (const w of k.checked.tables.editionWarnings!)
        if (
          !(
            w.code === "W0015" &&
            w.start >= base &&
            w.start < base + (FILE_SPAN as usize)
          )
        )
          keptWarnings.push(w.clone());
    for (const w of r.unused) {
      let mapped = w.clone();
      mapped.start = unmovePos(mapped.start, base, k.loaded.sources[s]!.moves!);
      mapped.end = unmovePos(mapped.end, base, k.loaded.sources[s]!.moves!);
      keptWarnings.push(mapped);
    }
    k.checked.tables.editionWarnings =
      keptWarnings.length > 0 ? keptWarnings : undefined;
  }
  if (k.parts === undefined) return spent(k);
  let { checked, parts, loaded, contents } = k;
  let done = recheckedSourced(
    checked,
    parts!,
    bodies,
    loaded.sources,
    loaded.modules,
    open,
  );
  if (done.fallback !== undefined) {
    let { tables } = done.checked;
    return { done: undefined, session: tables.session };
  }
  for (let i: usize = 0; i < done.checked.warnings.length; i++)
    done.checked.warnings[i]!.sources = [...loaded.sources];
  stageEnd(done.checked.tables.session, "check", started);
  stopAfter(done.checked.tables.session, "check");
  return {
    done: {
      checked: done.checked,
      parts: done.parts,
      loaded,
      contents,
      carried: k.carried,
      emitted: k.emitted,
      rechecked: done.rechecked,
      units: k.units,
    },
    session: undefined,
  };
}

// The name a top-level declaration of the file at `index` has in the program.
function uniqueIn(loaded: Ref<Loaded>, index: usize, written: string): string {
  if (loaded.links === undefined) return written;
  const d = loaded.links![index]!.own.get(written);
  return d !== undefined ? d.unique : written;
}

// A kept program given up on: its session, for a build afresh.
function spent(kept: Kept): {
  done: Kept | undefined;
  session: Session | undefined;
} {
  let { checked } = kept;
  let { tables } = checked;
  return { done: undefined, session: tables.session };
}

// The program whose entry is `file`, with text `src`, loaded and checked, with each warning given
// its files. `looked` is given the files it read or looked for, whether or not they load.
/** @throws {CompileError | Error | IoError} */
export function checkedSource(
  compilation: Compilation,
  file: string,
  src: string,
  taken: Set<string> | false,
  looked: Mut<string[]>,
): { checked: Checked; loaded: Loaded } {
  let none = new Map<string, string>();
  let made = checkedSourceKeeping(
    compilation,
    file,
    src,
    taken,
    looked,
    none,
    false,
  );
  return { checked: made.checked, loaded: made.loaded };
}

/** @throws {CompileError | Error | IoError} */
export async function checkedSourceAsync(
  compilation: Compilation,
  file: string,
  src: string,
  taken: Set<string> | false,
  looked: Mut<string[]>,
): Promise<{ checked: Checked; loaded: Loaded }> {
  let none = new Map<string, string>();
  let made = await checkedSourceKeepingAsync(
    compilation,
    file,
    src,
    taken,
    looked,
    none,
    false,
  );
  return { checked: made.checked, loaded: made.loaded };
}

// `checkedSource`, giving back what the checker kept besides its tables as well.
/** @throws {CompileError | Error | IoError} */
export function checkedSourceKeeping(
  compilation: Compilation,
  file: string,
  src: string,
  taken: Set<string> | false,
  looked: Mut<string[]>,
  open: Ref<Map<string, string>>,
  editing: boolean,
): { checked: Checked; loaded: Loaded; parts: CheckerParts | undefined } {
  let program = compilation;
  let modules = loadedFrom(program, file, src, looked, open);
  stopAfter(program.session, "parse");
  return checkedLoaded(program, modules, taken, editing, open);
}

// Compiler check pipeline; async only to await parallel move-check workers.
@allow("blocking")
/** @throws {CompileError | Error | IoError} */
export async function checkedSourceKeepingAsync(
  compilation: Compilation,
  file: string,
  src: string,
  taken: Set<string> | false,
  looked: Mut<string[]>,
  open: Ref<Map<string, string>>,
  editing: boolean,
): Promise<{ checked: Checked; loaded: Loaded; parts: CheckerParts | undefined }> {
  let program = compilation;
  let modules = loadedFrom(program, file, src, looked, open);
  stopAfter(program.session, "parse");
  return await checkedLoadedAsync(program, modules, taken, editing, open);
}

// Compiler check pipeline; async only to await parallel move-check workers.
@allow("blocking")
/** @throws {CompileError | Error | IoError} */
export async function checkedLoadedAsync(
  compilation: Compilation,
  loaded: Loaded,
  taken: Set<string> | false,
  editing: boolean,
  open: Ref<Map<string, string>>,
): Promise<{ checked: Checked; loaded: Loaded; parts: CheckerParts | undefined }> {
  let program = compilation;
  attachStdImage(program.session);
  let modules = loaded;
  const library = taken !== false;
  let syntax: CompileError[] = [];
  while (program.syntax !== undefined && program.syntax!.length > 0)
    syntax.push(program.syntax!.shift()!);
  let statements: Stmt[];
  try {
    if (editing) {
      const first = modules.modules[0]!.pkg;
      let own: string[] = [];
      for (const m of modules.modules)
        if (m.pkg === first && !m.path.startsWith("std:")) own.push(m.path);
      liftTests(program, modules.modules, own);
      liftFuzz(program, modules.modules, own);
      liftBenches(program, modules.modules, own);
    }
    statements = expanded(program, modules, library);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(
        withSyntax(syntax, e),
        copyNames(program.names),
        modules.sources,
      );
    throw e;
  }
  try {
    let { checked, parts } = await checkedProgramAsync(
      program,
      statements,
      taken,
      modules.sources,
      editing,
      syntax,
    );
    for (let i: usize = 0; i < checked.warnings.length; i++)
      checked.warnings[i]!.sources = [...modules.sources];
    return { checked, loaded: modules, parts };
  } catch (e) {
    if (e instanceof CompileError)
      throw withMissingImports(e, moduleSources(modules.modules), open);
    throw e;
  }
}

// The program loaded, then expanded and checked. Apart from the load so that whatever drives a
// check can read the files it holds, and so key it, before deciding to check at all.
/** @throws {CompileError | Error | IoError} */
export function checkedLoaded(
  compilation: Compilation,
  loaded: Loaded,
  taken: Set<string> | false,
  editing: boolean,
  open: Ref<Map<string, string>>,
): { checked: Checked; loaded: Loaded; parts: CheckerParts | undefined } {
  let program = compilation;
  attachStdImage(program.session);
  let modules = loaded;
  const library = taken !== false;
  let syntax: CompileError[] = [];
  while (program.syntax !== undefined && program.syntax!.length > 0)
    syntax.push(program.syntax!.shift()!);
  let statements: Stmt[];
  try {
    // An editor checks the package's tests too, so an error inside a `test` block is reported;
    // a build leaves them out.
    if (editing) {
      const first = modules.modules[0]!.pkg;
      let own: string[] = [];
      for (const m of modules.modules)
        if (m.pkg === first && !m.path.startsWith("std:")) own.push(m.path);
      liftTests(program, modules.modules, own);
      liftFuzz(program, modules.modules, own);
      liftBenches(program, modules.modules, own);
    }
    statements = expanded(program, modules, library);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(
        withSyntax(syntax, e),
        copyNames(program.names),
        modules.sources,
      );
    throw e;
  }
  try {
    let { checked, parts } = checkedProgram(
      program,
      statements,
      taken,
      modules.sources,
      editing,
      syntax,
    );
    for (let i: usize = 0; i < checked.warnings.length; i++)
      checked.warnings[i]!.sources = [...modules.sources];
    return { checked, loaded: modules, parts };
  } catch (e) {
    if (e instanceof CompileError)
      throw withMissingImports(e, moduleSources(modules.modules), open);
    throw e;
  }
}

function moduleSources(modules: Ref<Module[]>): ImportSource[] {
  let out: ImportSource[] = [];
  for (const m of modules) out.push({ path: m.path, base: m.base, src: m.src });
  return out;
}

// The schema the package holding `file` names under `[sql] schema`, its text from the open
// documents before the disk.
function schemaFile(
  file: string,
  held: Ref<Map<string, string>>,
  stylesheet = false,
): SqlSchemaFile | undefined {
  let named = stylesheet ? stylesheetOf(file) : sqlSchemaOf(file);
  if (named === undefined) return undefined;
  const open = held.get(named!.path);
  if (open !== undefined) named!.text = open;
  return named;
}

// The program's files loaded, timed as the parse stage.
/** @throws {CompileError | Error | IoError} */
function loadedFrom(
  compilation: Mut<Compilation>,
  file: string,
  src: string,
  looked: Mut<string[]>,
  open: Ref<Map<string, string>>,
): Loaded {
  const started = stageStart(compilation.session);
  // The loader keeps the reader, so it owns the texts it answers from rather than borrowing the
  // holder's: a copy of a handful of open documents against a program's whole parse.
  let held = new Map<string, string>();
  for (const [path, text] of open) held.set(path, text);
  compilation.reads = readsOf(file);
  compilation.sql = schemaFile(file, held);
  compilation.css = schemaFile(file, held, true);
  compilation.topology = topologyFileOf(file);
  try {
    return load(compilation, file, src, move (path): string | undefined => {
      let out = held.get(resolve(path));
      if (out === undefined) {
        try {
          out = held.get(realpathSync(path));
        } catch (_e) {}
      }
      return out;
    });
  } finally {
    stageEnd(compilation.session, "parse", started);
    for (const f of compilation.looked) looked.push(f);
  }
}

// `checkKeeping` and `recheckKept`, their errors given the program's files. Each is a function of
// its own so that the checked program is returned straight from the call: kept in a local across
// the `try` and unwrapped after it, as `made!`, every array and map in it would be copied while
// the original stayed alive beside the copy, the whole checked program held twice.
// The syntax errors loading kept fail the check after it, with whatever it found besides.
/** @throws {CompileError} */
function checkedSourced(
  compilation: Compilation,
  program: Stmt[],
  taken: Set<string> | false,
  sources: Ref<Source[]>,
  module: boolean,
  syntax: CompileError[],
): { checked: Checked; parts: CheckerParts | undefined } {
  const clean = syntax.length === 0;
  try {
    if (clean) return checkKeeping(compilation, program, taken, false, module);
    checkKeeping(compilation, program, taken, false, module);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(withSyntax(syntax, e), undefined, sources);
    throw e;
  }
  throw sourced(withSyntax(syntax, undefined), undefined, sources);
}

// The syntax errors, then the errors of `e` when there is one, as one error; the names the check's
// messages are shown with are kept.
function withSyntax(
  syntax: CompileError[],
  e: CompileError | undefined,
): CompileError {
  let all = syntax;
  if (e === undefined)
    return all.length === 1 ? all.shift()! : compileErrors(all);
  const many = e!.errors.length > 0;
  if (many) for (const x of e!.errors) all.push(x.clone());
  else all.push(e!.clone());
  if (all.length === 1) return all.shift()!;
  let out = compileErrors(all);
  out.names = copyNames(e!.names);
  out.borrows = e!.borrows.map((b) => ({ ...b }));
  return out;
}

/** @throws {CompileError} */
function recheckedSourced(
  checked: Checked,
  parts: CheckerParts,
  bodies: Replaced[],
  sources: Ref<Source[]>,
  modules: Ref<Module[]>,
  open: Ref<Map<string, string>>,
): {
  checked: Checked;
  parts: CheckerParts;
  fallback: string | undefined;
  rechecked: Set<InstanceId>;
} {
  try {
    return recheckKept(checked, parts, bodies, frameShape);
  } catch (e) {
    if (e instanceof CompileError)
      throw withMissingImports(
        sourced(e, undefined, sources),
        moduleSources(modules),
        open,
      );
    throw e;
  }
}

/** @throws {CompileError} */
async function checkedSourcedAsync(
  compilation: Compilation,
  program: Stmt[],
  taken: Set<string> | false,
  sources: Ref<Source[]>,
  module: boolean,
  syntax: CompileError[],
): Promise<{ checked: Checked; parts: CheckerParts | undefined }> {
  const clean = syntax.length === 0;
  try {
    if (clean)
      return await checkKeepingAsync(compilation, program, taken, false, module);
    await checkKeepingAsync(compilation, program, taken, false, module);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(withSyntax(syntax, e), undefined, sources);
    throw e;
  }
  throw sourced(withSyntax(syntax, undefined), undefined, sources);
}

// `check` of a whole program, timed as the check stage, its errors given the program's files.
/** @throws {CompileError} */
export function checkedProgram(
  compilation: Compilation,
  program: Stmt[],
  taken: Set<string> | false,
  sources: Ref<Source[]>,
  module = false,
  syntax: CompileError[] = [],
): { checked: Checked; parts: CheckerParts | undefined } {
  const started = stageStart(compilation.session);
  let done = checkedSourced(
    compilation,
    program,
    taken,
    sources,
    module,
    syntax,
  );
  stageEnd(done.checked.tables.session, "check", started);
  stopAfter(done.checked.tables.session, "check");
  return done;
}

// Compiler check pipeline; async only to await parallel move-check workers.
@allow("blocking")
/** @throws {CompileError} */
export async function checkedProgramAsync(
  compilation: Compilation,
  program: Stmt[],
  taken: Set<string> | false,
  sources: Ref<Source[]>,
  module = false,
  syntax: CompileError[] = [],
): Promise<{ checked: Checked; parts: CheckerParts | undefined }> {
  const started = stageStart(compilation.session);
  let done = await checkedSourcedAsync(
    compilation,
    program,
    taken,
    sources,
    module,
    syntax,
  );
  stageEnd(done.checked.tables.session, "check", started);
  stopAfter(done.checked.tables.session, "check");
  return done;
}

// Maps a position in `now` coordinates back to kept-position space using the inverse of `moves`,
// mirroring `movedOffset`'s two-pass stretch lookup.
function unmovePos(
  pos: usize,
  base: usize,
  moves: Ref<[usize, usize, usize][]>,
): usize {
  if (pos < base) return pos;
  const off = pos - base;
  for (const [a, b, x] of moves)
    if (b > a && off >= x && off < x + (b - a)) return base + a + (off - x);
  for (const [a, b, x] of moves)
    if (b > a && off === x + (b - a)) return base + b;
  return pos;
}
