import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { analyze } from "./analysis.fsh";
import { newSession } from "./compilation.fsh";
import { CompileError, locate, sourceOf } from "./diag.fsh";
import { fix, MARKER, type Edit } from "./migrate.fsh";
import { parse, type ClassMember, type Expr, type Param, type PropertyName, type Stmt, type TypeNode, type TypeParam } from "./parser.fsh";
import { typedModes } from "./sketch.fsh";
import { RULES } from "./suppress.fsh";
import { changedConsts, sources } from "./survey.fsh";

// `fishc port --skeleton`: a `.fsh` file written for each TypeScript file of a project, with the
// lint's automatic fixes, consts changed later made `let`, and the ownership sketch's borrows on
// parameters. The files are then checked together as written, and each body the checker refuses
// becomes `todo()` with the refusal, until every file checks; a refusal outside any body leaves its
// top-level statement as comments.

// `whole` when the top-level statement was commented out rather than a body replaced.
export type Stubbed = { line: usize; name: string; refusal: string; whole: boolean };
// `unchecked` says why the file's check stopped short: an error in std, a package, or a place no
// replacement reaches.
export type Skeleton = { file: string; to: string; fixed: usize; stubbed: Stubbed[]; unchecked?: string };
export type Port = { files: usize; unparsed: string[]; skeletons: Skeleton[] };

// A body that can become `todo()`: `block` for braces, else an arrow's expression.
type Holder = { name: string; start: usize; end: usize; block: boolean };
type Failure = { file: string; offset: usize; message: string };

// The rules the lint's fixes apply here: A5 and A6 are the sketch's to decide.
const FIXED = RULES.filter((r) => r !== "A5" && r !== "A6");

// Writes the skeleton of every TypeScript file under `dir`, beside it or at the same place under
// `out`. Throws before writing anything when a file it would write is already there.
/** @throws {Error | IoError} */
export function skeleton(dir: string, out: string | undefined): Port {
  let paths = sources(dir);
  paths.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  let port: Port = { files: paths.length, unparsed: [], skeletons: [] };
  let targets: string[] = [];
  for (const path of paths) {
    const to = resolve(join(out ?? dir, relative(dir, path).replace(/\.(tsx|mts|ts)$/, ".fsh")));
    if (existsSync(to)) throw new Error(`'${relative(process.cwd(), to)}' is already there; move it, or write the skeleton elsewhere with -o <dir>`);
    targets.push(to);
  }
  let texts = new Map<string, string>();
  for (let i: usize = 0; i < paths.length; i++) {
    const file = relative(dir, paths[i]!);
    try {
      const made = skeletonText(paths[i]!, readFileSync(paths[i]!, "utf8").replace(/^﻿/, ""));
      texts.set(targets[i]!, made.text);
      port.skeletons.push({ file, to: targets[i]!, fixed: made.fixed, stubbed: [] });
    } catch (_e) {
      port.unparsed.push(file);
    }
  }
  for (const s of port.skeletons) {
    mkdirSync(dirname(s.to), { recursive: true });
    writeFileSync(s.to, texts.get(s.to)!);
  }
  for (let i: usize = 0; i < port.skeletons.length; i++) settle(port, i, texts);
  return port;
}

// The file's text with the fixes made: the sketch's borrows and the changed consts first, on the
// text as written, then the lint's fixes over that. Throws when the file doesn't parse.
/** @throws {CompileError} */
function skeletonText(path: string, src: string): { text: string; fixed: usize } {
  let ids: { last: usize } = { last: 0 };
  const program = parse(src, ids);
  let edits: Edit[] = [];
  for (const at of changedConsts(path, program)) if (src.slice(at as i64, (at + 5) as i64) === "const") edits.push({ start: at, end: at + 5, text: "let" });
  let fixed: usize = edits.length;
  for (const t of typedModes(src, program)) {
    edits.push({ start: t.start, end: t.start, text: `${t.mode}<` });
    edits.push({ start: t.end, end: t.end, text: `> ${MARKER}` });
    fixed++;
  }
  // Applied from the end, so each edit's offsets still hold.
  edits.sort((a, b) => (a.start > b.start ? -1 : a.start < b.start ? 1 : 0));
  let text = src;
  for (const e of edits) text = text.slice(0, e.start as i64) + e.text + text.slice(e.end as i64);
  const linted = fix(text, undefined, [...FIXED]);
  return { text: linted.text, fixed: fixed + linted.fixed };
}

// Checks the `i`th skeleton until it checks clean, replacing what each error lands in, in whichever
// skeleton that is.
/** @throws {IoError} */
function settle(port: Mut<Port>, i: usize, texts: Mut<Map<string, string>>) {
  const entry = port.skeletons[i]!.to;
  for (;;) {
    const failed = failure(entry, texts.get(entry)!);
    if (failed === undefined) return;
    const owner = port.skeletons.findIndex((s) => s.to === failed.file);
    const text = texts.get(failed.file);
    const done = text === undefined ? undefined : stubbed(text!, failed.offset, failed.message);
    if (owner < 0 || done === undefined) {
      port.skeletons[i]!.unchecked = failed.message;
      return;
    }
    texts.set(failed.file, done.text);
    writeFileSync(failed.file, done.text);
    port.skeletons[owner as usize]!.stubbed.push(done.stub);
  }
}

// The first error checking the skeleton at `entry`, with the skeletons it imports, gives, and the
// file it is in.
function failure(entry: string, text: string): Failure | undefined {
  try {
    analyze(newSession(), text, entry);
    return undefined;
  } catch (e) {
    if (!(e instanceof CompileError)) return { file: "", offset: 0, message: `fishc failed checking it: ${e instanceof Error ? e.message : "an internal error"}` };
    const at = sourceOf(text, entry, e.start, e.sources);
    const file = at.file === entry ? entry : resolve(dirname(entry), at.file);
    return { file, offset: at.offset, message: `${e.code} ${e.message.replace(/\s+/g, " ")}` };
  }
}

// `text` with the innermost body holding `offset` made `todo()`, or else the top-level statement
// holding it commented out; undefined when neither changes anything.
function stubbed(text: string, offset: usize, message: string): { text: string; stub: Stubbed } | undefined {
  let ids: { last: usize } = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(text, ids);
  } catch (_e) {
    return undefined;
  }
  let holders: Holder[] = [];
  for (const st of program) holdersOf(text, st, holders);
  let inner: Holder | undefined = undefined;
  for (const h of holders) if (h.start <= offset && offset < h.end && (inner === undefined || h.end - h.start < inner.end - inner.start)) inner = { ...h };
  if (inner !== undefined) {
    const line = locate(text, inner.start).line;
    const indent = /^[ \t]*/.exec(text.slice(text.lastIndexOf("\n", inner.start as i64) + 1, inner.start as i64))![0]!;
    const call = `todo(${JSON.stringify(message)})`;
    const stub = inner.block ? `{\n${indent}  ${call};\n${indent}}` : call;
    const now = text.slice(0, inner.start as i64) + stub + text.slice(inner.end as i64);
    if (text.slice(inner.start as i64, inner.end as i64) !== stub && parses(now)) return { text: now, stub: { line, name: inner.name, refusal: message, whole: false } };
  }
  for (const st of program) {
    if (offset < st.start || offset >= st.end) continue;
    const written = text.slice(st.start as i64, st.end as i64);
    const commented = `// todo: ${message}\n${written.split("\n").map((l) => `// ${l}`).join("\n")}`;
    return { text: text.slice(0, st.start as i64) + commented + text.slice(st.end as i64), stub: { line: locate(text, st.start).line, name: written.split("\n")[0]!.trim().slice(0, 60), refusal: message, whole: true } };
  }
  return undefined;
}

function parses(text: string): boolean {
  try {
    let ids: { last: usize } = { last: 0 };
    parse(text, ids);
    return true;
  } catch (_e) {
    return false;
  }
}

// The bodies a top-level statement holds: its function's, its class's members', or the functions
// its `const` binds.
function holdersOf(text: string, st: Ref<Stmt>, out: Mut<Holder[]>): void {
  switch (st.kind) {
    case "export":
      holdersOf(text, st.body, out);
      return;
    case "exportDefault":
      if (st.declaration !== undefined) holdersOf(text, st.declaration!, out);
      return;
    case "function":
      if (st.body !== undefined) braced(text, st.name !== "" ? st.name : "default", signatureEnd(st.start, st.typeParams, st.params, st.returnType), st.end, out);
      return;
    case "class":
      for (const m of st.members) member(text, st.name !== undefined ? st.name! : "default", m, out);
      return;
    case "let":
      for (const d of st.declarations) {
        const init: Ref<Expr | undefined> = d.init;
        if (d.target.kind !== "ident" || init === undefined) continue;
        if (init.kind === "function") braced(text, d.target.name, signatureEnd(init.start, init.typeParams, init.params, init.returnType), init.end, out);
        else if (init.kind === "arrow") {
          if (!Array.isArray(init.body)) {
            const body: Ref<Expr> = init.body;
            out.push({ name: d.target.name, start: body.start, end: body.end, block: false });
          } else {
            const arrow = text.indexOf("=>", signatureEnd(init.start, init.typeParams, init.params, init.returnType) as i64);
            if (arrow >= 0) braced(text, d.target.name, (arrow as usize) + 2, init.end, out);
          }
        }
      }
      return;
    default:
      return;
  }
}

function member(text: string, owner: string, m: Ref<ClassMember>, out: Mut<Holder[]>) {
  let from = m.start;
  for (const d of m.decorators) if (d.end > from) from = d.end;
  if (m.kind === "method" && m.body !== undefined) braced(text, `${owner}.${nameOf(m.name)}`, signatureEnd(from, m.typeParams, m.params, m.returnType), m.end, out);
  else if (m.kind === "constructor" && m.body !== undefined) braced(text, `${owner}.constructor`, signatureEnd(from, [], m.params, undefined), m.end, out);
  else if ((m.kind === "get" || m.kind === "set") && m.body !== undefined) braced(text, `${owner}.${m.kind} ${nameOf(m.name)}`, signatureEnd(from, [], m.params, m.returnType), m.end, out);
}

function nameOf(k: Ref<PropertyName>): string {
  return typeof k === "string" ? k : "[computed]";
}

// A braced body: from its first `{` at or after `from`, through `end`.
function braced(text: string, name: string, from: usize, end: usize, out: Mut<Holder[]>) {
  const open = text.indexOf("{", from as i64);
  if (open >= 0 && (open as usize) < end) out.push({ name, start: open as usize, end, block: true });
}

// Where a function's signature ends, as far as its type parameters, parameters and return type go.
function signatureEnd(start: usize, typeParams: Ref<TypeParam[]>, params: Ref<Param[]>, returnType: Ref<TypeNode | undefined>): usize {
  let at = start;
  for (const t of typeParams) if (t.end > at) at = t.end;
  for (const p of params) if (p.end > at) at = p.end;
  if (returnType !== undefined && returnType.end > at) at = returnType.end;
  return at;
}

function plural(n: usize, one: string, many: string): string {
  return `${n} ${n === 1 ? one : many}`;
}

export function formatPort(p: Ref<Port>): string {
  let bodies: usize = 0;
  let whole: usize = 0;
  let fixed: usize = 0;
  for (const s of p.skeletons) {
    fixed += s.fixed;
    for (const t of s.stubbed) {
      if (t.whole) whole++;
      else bodies++;
    }
  }
  let out = [`fishc port --skeleton: wrote ${plural(p.skeletons.length, "file", "files")} with ${plural(fixed, "fix", "fixes")}; ${plural(bodies, "body", "bodies")} left as todo(), ${plural(whole, "statement", "statements")} commented out`];
  if (p.unparsed.length > 0) out.push(`${plural(p.unparsed.length, "file", "files")} of ${p.files} couldn't be read or parsed, so weren't written: ${p.unparsed.join(", ")}`);
  for (const s of p.skeletons) {
    const shown = relative(process.cwd(), s.to);
    for (const t of s.stubbed) out.push(`${shown}:${t.line}: ${t.whole ? "commented out" : "todo()"} ${t.name}: ${t.refusal}`);
    if (s.unchecked !== undefined) out.push(`${shown}: not checked through: ${s.unchecked!}`);
  }
  out.push(`each borrow the sketch added is marked ${MARKER}; 'fishc lint' lists what is left to change`);
  return out.join("\n");
}
