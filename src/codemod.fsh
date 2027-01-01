// `fishc codemod`: a macro function run over each file's statements, what it gives written back in
// the formatter's style with the file's comments kept, or shown as a diff.

import { lstatSync, readFileSync, realpathSync, statSync } from "std:fs";
import { relative } from "std:path";
import { sourced } from "./analysis.fsh";
import type { InstanceId } from "./arenas.fsh";
import { check } from "./check.fsh";
import {
  macroCompilation,
  newCompilation,
  type Categories,
  type Compilation,
  type Free,
  type Quote,
  type Session,
  type Tables,
  type Value,
} from "./compilation.fsh";
import { AstValues, comptimeCall, ComptimeHost } from "./comptime.fsh";
import { CompileError, copyNames, formatError, type Source } from "./diag.fsh";
import {
  expandMacros,
  givenValues,
  MacroHost,
  macroFunctions,
  macroInstance,
  macroProgram,
} from "./macros.fsh";
import { respanned } from "./expand.fsh";
import { fishFiles, rewrite } from "./fmt.fsh";
import type { Comment, Token } from "./lexer.fsh";
import { flatten, load } from "./modules.fsh";
import { shiftSpansStmts, type Ids } from "./nodes.fsh";
import {
  parseWithComments,
  type Param,
  type Span,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { format, printOnce, programShape } from "./printer.fsh";
import { built } from "./quote.fsh";
import { cloneFunc, cloneStmt } from "./rebuild.fsh";
import { diffHunks } from "./std/modules/diff.fsh";
import type { Type } from "./typing.fsh";
import { unquoteStmt } from "./unquote.fsh";

export const SIGNATURE =
  "export macro function transform(file: AstStmt[]): AstStmt[]";

// The transform, checked: the instance to call, what a statement's value is typed as, the length
// of its file's text, and the program's files, the transform's first, for showing an error in it.
export type Transform = {
  compilation: Compilation;
  host: MacroHost;
  id: InstanceId;
  element: Type;
  site: Span;
  length: usize;
  sources: Source[];
};

// The transform in `file`, checked as a round of macros is.
/** @throws {CompileError | Error | IoError} */
export function loadTransform(session: Session, file: string): Transform {
  const src = readFileSync(file, "utf8");
  let compilation = newCompilation(session);
  let loaded = load(compilation, file, src);
  let start: usize | undefined = undefined;
  for (const m of loaded.modules)
    if (m.base === 0) start = declaredAt(m.statements);
  if (start === undefined) throw new Error(`'${file}' has no '${SIGNATURE}'`);
  try {
    expandMacros(compilation, loaded, false, (round, macros) =>
      check(round, macros, false, true),
    );
    const program = flatten(compilation, loaded);
    const macros = macroFunctions(program);
    let name: string | undefined = undefined;
    for (const [n, m] of macros) if (m.start === start) name = n.clone();
    const found = name !== undefined ? macros.get(name!) : undefined;
    if (found === undefined)
      throw new Error(
        "internal error: the transform isn't among the macros linked",
      );
    const macro = cloneFunc(found!);
    const checked = check(
      macroCompilation(compilation),
      macroProgram(program, macros, new Set<usize>(), []),
      false,
      true,
    );
    compilation.ids.last = checked.tables.ids.last;
    const host = new MacroHost(checked);
    const id = macroInstance(host, macro);
    if (id === undefined)
      throw new Error("internal error: the transform has no checked instance");
    const element = elementOf(host, id!, macro.params[0]!);
    let sources: Source[] = [{ base: 0, src: src.clone(), file: file.clone() }];
    for (const x of loaded.sources)
      sources.push({ base: x.base, src: x.src.clone(), file: x.file.clone() });
    return {
      compilation,
      host,
      id: id!,
      element,
      site: { start: macro.start, end: macro.end },
      length: src.length,
      sources,
    };
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(e, copyNames(compilation.names), loaded.sources);
    throw e;
  }
}

// Where the file's `export macro function transform(file: AstStmt[]): AstStmt[]` starts.
function declaredAt(statements: Ref<Stmt[]>): usize | undefined {
  for (const s of statements) {
    if (s.kind !== "export") continue;
    const f: Ref<Stmt> = s.body;
    if (
      f.kind === "function" &&
      f.macro &&
      f.name === "transform" &&
      f.params.length === 1 &&
      isStatements(f.params[0]!.type) &&
      isStatements(f.returnType)
    )
      return f.start;
  }
  return undefined;
}

function isStatements(t: Ref<TypeNode | undefined>): boolean {
  if (t === undefined || t.kind !== "array") return false;
  const e: Ref<TypeNode> = t.element;
  return e.kind === "ref" && e.name === "AstStmt" && e.args.length === 0;
}

// The type of an element of the transform's parameter, as checked.
/** @throws {Error} */
function elementOf(
  host: Ref<MacroHost>,
  id: InstanceId,
  param: Ref<Param>,
): Type {
  const local = host.tables.arenas.instanceOf(id).locals.get(param);
  if (local === undefined)
    throw new Error("internal error: the transform's parameter has no local");
  const t = host.tables.arenas.localOf(local!).type;
  if (typeof t === "string")
    throw new Error("internal error: the transform's parameter isn't an array");
  const r = host.tables.typing.rec(t);
  if (r.kind !== "array")
    throw new Error("internal error: the transform's parameter isn't an array");
  return r.element;
}

// A statement as the value the transform takes, every node keeping its own span.
/** @throws {CompileError} */
function statementValue(tables: Mut<Tables>, s: Stmt, t: Type): Value {
  const types: Categories = { AstExpr: t, AstStmt: t, AstType: t };
  let quote: Quote = {
    tree: { of: "stmt", node: s },
    category: "AstStmt",
    holes: [],
    asExpressions: new Set(),
    names: new Set(),
    listed: new Set(),
    lists: new Set(),
  };
  let values = new AstValues([], [], [], [], { start: 0, end: 0 });
  let scope = new Map<string, string>();
  let free: Free = new Map();
  return built<Value, AstValues>(
    tables,
    quote,
    types,
    undefined,
    values,
    scope,
    free,
  );
}

// `src`, the text of `file` with `\n` line endings, as the transform leaves it and formatted, or
// undefined when the program it gives is the one it was given. The file is parsed with its spans
// moved past the transform's text, so a node one of the transform's quotes makes, spanned at the
// quote, falls in the spaces printed before the file's text, where the printer reads nothing of it.
// The transform's other files sit past FILE_SPAN, beyond the file's text.
/** @throws {CompileError | Error} */
export function transformed(
  t: Mut<Transform>,
  src: string,
  file: string,
): string | undefined {
  let parsed = parsedIn(src, file, t.compilation.ids);
  const before = programShape(parsed.program);
  const by = t.length + 1;
  shiftSpansStmts(parsed.program, by);
  let comments: Comment[] = [];
  for (const c of parsed.comments)
    comments.push({
      kind: c.kind,
      text: c.text.clone(),
      start: c.start + by,
      end: c.end + by,
    });
  const element = t.element;
  let items: Value[] = [];
  for (const s of parsed.program)
    items.push(statementValue(t.host.tables, cloneStmt(s), element));
  const id = t.id;
  const site: Span = { start: t.site.start, end: t.site.end };
  const whole: Value = { kind: "array", items };
  let given: Value = null;
  try {
    let comptime = new ComptimeHost(t.host.tables);
    given = comptimeCall(comptime, id, [whole], site);
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(e, copyNames(t.compilation.names), t.sources);
    throw e;
  }
  let after: Stmt[] = [];
  for (const v of givenValues(given))
    after.push(unquoteStmt(t.compilation.ids, v));
  if (programShape(after) === before) return undefined;
  const text = respanned(after, `${" ".repeat(by)}${src}`);
  return format(printOnce(after, text, comments, t.compilation.ids));
}

// `src` parsed, an error in it shown against `file`.
/** @throws {CompileError | Error} */
function parsedIn(
  src: string,
  file: string,
  ids: Mut<Ids>,
): { program: Stmt[]; comments: Comment[]; tokens: Token[] } {
  try {
    return parseWithComments(src, ids);
  } catch (e) {
    if (e instanceof CompileError)
      e.sources = [{ base: 0, src: src.clone(), file: file.clone() }];
    throw e;
  }
}

// A unified diff from `before` to `after`, the text of `path`, with three lines of context; ""
// when they hold the same lines.
export function unifiedDiff(
  path: string,
  before: string,
  after: string,
): string {
  const hunks = diffHunks(before, after, 3);
  if (hunks.length === 0) return "";
  let parts: string[] = [`--- a/${path}\n+++ b/${path}\n`];
  for (const h of hunks) {
    parts.push(
      `@@ -${h.oldStart},${h.oldCount} +${h.newStart},${h.newCount} @@\n`,
    );
    for (const l of h.lines) {
      const prefix = l.kind === "add" ? "+" : l.kind === "remove" ? "-" : " ";
      parts.push(`${prefix}${l.line}\n`);
      if (l.noNewline === true) parts.push("\\ No newline at end of file\n");
    }
  }
  return parts.join("");
}

function shown(path: string): string {
  const near = relative(process.cwd(), path);
  return near !== "" ? near : path;
}

// Runs the transform in `transformFile` over the files `paths` name, a directory standing for its
// `.fsh` files, rewriting each one it changes, or with `dryRun` printing the diff instead. A file it
// leaves as it was is left byte for byte. Gives the exit code: 1 when a file couldn't be read,
// parsed, transformed or written, else 0.
/** @throws {CompileError | Error | IoError} */
export function codemodPaths(
  session: Session,
  transformFile: string,
  paths: string[],
  dryRun: boolean,
): i64 {
  let t = loadTransform(session, transformFile);
  let code = 0;
  let problems: string[] = [];
  let files: string[] = [];
  for (const path of paths) {
    if (lstatSync(path, { throwIfNoEntry: false }) === undefined)
      problems.push(`fishc codemod: can't find '${path}'`);
    else if (
      statSync(path, { throwIfNoEntry: false })?.isDirectory() === true
    ) {
      for (const f of fishFiles(path, problems)) files.push(f);
    } else files.push(path);
  }
  if (problems.length > 0) code = 1;
  for (const p of problems) console.error(p);
  let seen = new Set<string>();
  seen.add(realpathSync(transformFile));
  let changed: usize = 0;
  let total: usize = 0;
  for (const file of files) {
    let real = "";
    let bytes: Buffer = Buffer.alloc(0);
    let src = "";
    try {
      real = realpathSync(file);
      if (seen.has(real)) continue;
      bytes = readFileSync(real);
      src = new TextDecoder("utf-8", { fatal: true })
        .decode(bytes)
        .replace(/\r\n?/g, "\n");
    } catch (e) {
      console.error(
        `fishc codemod: can't read '${shown(file)}': ${(e as { message: string }).message}`,
      );
      code = 1;
      continue;
    }
    seen.add(real);
    total++;
    let out: string | undefined = undefined;
    try {
      out = transformed(t, src, shown(file));
    } catch (e) {
      if (e instanceof CompileError)
        console.error(formatError(e, shown(file), src));
      else
        console.error(
          `fishc codemod: '${shown(file)}' was left as it was: ${(e as { message: string }).message}`,
        );
      code = 1;
      continue;
    }
    if (out === undefined) continue;
    changed++;
    if (dryRun) {
      process.stdout.write(unifiedDiff(shown(file), src, out!));
      continue;
    }
    const failed = rewrite(real, out!, bytes);
    if (failed !== undefined) {
      console.error(`fishc codemod: can't write '${shown(file)}': ${failed!}`);
      code = 1;
    } else console.log(`rewrote ${shown(file)}`);
  }
  console.log(
    `${dryRun ? "would change" : "changed"} ${changed} of ${total} file${total === 1 ? "" : "s"}`,
  );
  return code;
}
