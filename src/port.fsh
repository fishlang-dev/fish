import {
  existsSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  writeFileSync,
} from "std:fs";
import { dirname, join, relative, resolve } from "std:path";
import { analyze } from "./analysis.fsh";
import { CompileError, locate, sourceOf } from "./diag.fsh";
import { fixBuffers } from "./fix.fsh";
import { findManifest } from "./manifest.fsh";
import { cachedSession } from "./mathlib.fsh";
import { stdReplacement } from "./deps.fsh";
import {
  fix,
  MARKER,
  projectInterfaceScopes,
  type Edit,
  type InterfaceScope,
} from "./migrate.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import {
  parse,
  type ClassMember,
  type Declarator,
  type Expr,
  type Param,
  type PropertyName,
  type Stmt,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import { migrateCli } from "./port_cli.fsh";
import {
  migrateProjectWholeNumbers,
  migrateWholeNumbers,
  type NumberFile,
} from "./port_numbers.fsh";
import {
  migrateProjectSharedState,
  migrateSharedState,
  type StateFile,
} from "./port_state.fsh";
import { migratePackages } from "./port_std.fsh";
import {
  rewriteTruthinessInText,
  truthinessStepFromError,
} from "./port_truthiness.fsh";
import { typedModes } from "./sketch.fsh";
import { migrateRoutes, ROUTE_METHODS } from "./routes.fsh";
import { isTestFile, portSuite, type Suite } from "./suites.fsh";
import { RULES } from "./suppress.fsh";
import { changedConsts, sources } from "./survey.fsh";

// `fishc port --skeleton`: a `.fsh` file written for each TypeScript file of a project, with Hono,
// Express, Fastify and Koa routes written as Router handlers, the lint's automatic fixes, consts changed later made `let`, and the ownership sketch's borrows on
// parameters. The files are then checked together as written, and each body the checker refuses
// becomes `todo()` with the refusal, until every file checks; a refusal outside any body leaves its
// top-level statement as comments. `fishc port --tests` writes a project's Jest, Vitest and bun:test
// files the same way, after `portSuite` makes them Fish tests, and keeps the original of each test
// body it makes `todo()` as comments under it.

export type StubCause = {
  file: string;
  line: usize;
  name: string;
};

// `whole` when a declaration or class member was commented out rather than a body replaced.
export type Stubbed = {
  line: usize;
  name: string;
  refusal: string;
  whole: boolean;
  cause?: StubCause;
};
// `unchecked` says why the file's check stopped short: an error in std, a package, or a place no
// replacement reaches.
// `guided` counts the `// port:` comments written in a test file.
export type Skeleton = {
  file: string;
  to: string;
  fixed: usize;
  guided: usize;
  stubbed: Stubbed[];
  unchecked?: string;
};
export type Port = {
  tests: boolean;
  files: usize;
  unparsed: string[];
  skeletons: Skeleton[];
};

// A body that can become `todo()`: `block` for braces, else an arrow's expression.
type Holder = { name: string; start: usize; end: usize; block: boolean };
type Failure = { file: string; offset: usize; message: string };
type RemovedSymbol = {
  kind: string;
  owner: string;
  name: string;
  file: string;
  root: StubCause;
};
type RemovedSpec = {
  kind: string;
  owner: string;
  name: string;
};
type StubResult = {
  text: string;
  stub: Stubbed;
  removed: RemovedSpec[];
};

// The rules the lint's fixes apply here: A5 and A6 are the sketch's to decide.
function fixedRules(): string[] {
  return RULES.filter((r) => r !== "A5" && r !== "A6");
}

// Writes the skeleton of every TypeScript file under `dir` but its tests, beside it or at the same
// place under `out`. Throws before writing anything when a file it would write is already there.
/** @throws {Error | IoError} */
export function skeleton(dir: string, out: string | undefined): Port {
  return ported(dir, out, false);
}

// Writes every test file under `dir` as Fish tests, as `skeleton` writes the rest.
/** @throws {Error | IoError} */
export function portTests(dir: string, out: string | undefined): Port {
  return ported(dir, out, true);
}

function scopesForPaths(paths: Ref<string[]>): Map<string, InterfaceScope> {
  let parsed: { path: string; program: Stmt[] }[] = [];
  for (const path of paths) {
    try {
      const written = readFileSync(path, "utf8").replace(/^﻿/, "");
      let ids: { last: usize } = { last: 0 };
      parsed.push({ path: resolve(path), program: parse(written, ids) });
    } catch (_e) {}
  }
  return projectInterfaceScopes(parsed);
}

/** @throws {Error | IoError} */
function ported(dir: string, out: string | undefined, tests: boolean): Port {
  const allSources = sources(dir);
  let paths = allSources.filter((p) => isTestFile(relative(dir, p)) === tests);
  paths.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  const scopes = scopesForPaths(allSources);
  let port: Port = { tests, files: paths.length, unparsed: [], skeletons: [] };
  let targets: string[] = [];
  for (const path of paths) {
    const to = resolve(
      join(out ?? dir, relative(dir, path).replace(/\.(tsx|mts|ts)$/, ".fsh")),
    );
    if (existsSync(to))
      throw new Error(
        `'${relative(process.cwd(), to)}' is already there; move it, or write the skeleton elsewhere with -o <dir>`,
      );
    targets.push(to);
  }
  let texts = new Map<string, string>();
  for (let i: usize = 0; i < paths.length; i++) {
    const file = relative(dir, paths[i]!);
    try {
      const written = readFileSync(paths[i]!, "utf8").replace(/^﻿/, "");
      const suite: Suite = tests
        ? portSuite(written)
        : { text: written, rewritten: 0, guided: 0 };
      const scope = scopes.get(resolve(paths[i]!));
      const made = skeletonText(
        paths[i]!,
        suite.text,
        scope === undefined ? undefined : scope.clone(),
        true,
      );
      texts.set(targets[i]!, made.text);
      port.skeletons.push({
        file,
        to: targets[i]!,
        fixed: made.fixed + suite.rewritten,
        guided: suite.guided + made.guided,
        stubbed: [],
      });
    } catch (_e) {
      port.unparsed.push(file);
    }
  }
  let stateFiles: StateFile[] = [];
  for (const s of port.skeletons) {
    stateFiles.push({ path: s.to, text: texts.get(s.to)! });
  }
  const migrated = migrateProjectSharedState(stateFiles);
  for (let i: usize = 0; i < migrated.length; i++) {
    texts.set(migrated[i]!.path, migrated[i]!.text);
    port.skeletons[i]!.fixed += migrated[i]!.count;
    port.skeletons[i]!.guided += migrated[i]!.guided;
  }
  let numberFiles: NumberFile[] = [];
  for (const s of port.skeletons) {
    numberFiles.push({ path: s.to, text: texts.get(s.to)! });
  }
  const numbered = migrateProjectWholeNumbers(numberFiles);
  for (let i: usize = 0; i < numbered.length; i++) {
    texts.set(numbered[i]!.path, numbered[i]!.text);
    port.skeletons[i]!.fixed += numbered[i]!.count;
    port.skeletons[i]!.guided += numbered[i]!.guided;
  }
  for (const s of port.skeletons) {
    mkdirSync(dirname(s.to), { recursive: true });
    writeFileSync(s.to, texts.get(s.to)!);
  }
  let removed: RemovedSymbol[] = [];
  for (let i: usize = 0; i < port.skeletons.length; i++)
    settle(port, i, texts, removed);
  return port;
}

// The file's text with the fixes made: the sketch's borrows and the changed consts first, on the
// text as written, then the lint's fixes over that. Throws when the file doesn't parse.
/** @throws {CompileError} */
export function skeletonText(
  path: string,
  written: string,
  interfaces?: InterfaceScope,
  skipSharedState: boolean = false,
): { text: string; fixed: usize; guided: usize } {
  let ids: { last: usize } = { last: 0 };
  const routes = migrateRoutes(written, parse(written, ids));
  const cli = migrateCli(routes.text, parse(routes.text, ids));
  const pkgs = migratePackages(cli.text, parse(cli.text, ids));
  const src = pkgs.text;
  const program = parse(src, ids);
  let edits: Edit[] = [];
  for (const at of changedConsts(path, program))
    if (src.slice(at as i64, (at + 5) as i64) === "const")
      edits.push({ start: at, end: at + 5, text: "let" });
  let fixed: usize = edits.length + routes.count + cli.count + pkgs.count;
  for (const t of typedModes(src, program)) {
    edits.push({ start: t.start, end: t.start, text: `${t.mode}<` });
    edits.push({ start: t.end, end: t.end, text: `> ${MARKER}` });
    fixed++;
  }
  // Applied from the end, so each edit's offsets still hold.
  edits.sort((a, b) => (a.start > b.start ? -1 : a.start < b.start ? 1 : 0));
  let text = src;
  for (const e of edits)
    text = text.slice(0, e.start as i64) + e.text + text.slice(e.end as i64);
  const linted = fix(text, undefined, fixedRules(), undefined, interfaces);
  const state = skipSharedState
    ? { text: linted.text, count: 0 as usize, guided: 0 as usize }
    : migrateSharedState(siblingFshPath(path), linted.text);
  const nums = skipSharedState
    ? { text: state.text, count: 0 as usize, guided: 0 as usize }
    : migrateWholeNumbers(siblingFshPath(path), state.text);
  return {
    text: nums.text,
    fixed: fixed + linted.fixed + state.count + nums.count,
    guided: cli.guided + pkgs.guided + state.guided + nums.guided,
  };
}

function cloneCause(c: Ref<StubCause>): StubCause {
  return { file: c.file, line: c.line, name: c.name };
}

function sameCause(
  a: Ref<StubCause>,
  file: string,
  line: usize,
  name: string,
): boolean {
  return a.file === file && a.line === line && a.name === name;
}

// Links a checker failure to the earlier commented-out class member, declaration, or import that
// removed the missing symbol, resolving transitively to the root stub.
function causeOf(
  file: string,
  message: string,
  removed: Ref<RemovedSymbol[]>,
): StubCause | undefined {
  if (removed.length === 0) return undefined;
  const noMember =
    /'([^']+)' has no (?:field|method|static property|static method) '([^']+)'/.exec(
      message,
    );
  if (noMember !== null) {
    const owner = noMember[1]!.replace(/<.*$/, "");
    const memberName = noMember[2]!;
    for (const r of removed)
      if (r.kind === "member" && r.owner === owner && r.name === memberName)
        return cloneCause(r.root);
  }
  const noProp =
    /property '([^']+)' does not exist on (?:type )?'(?:typeof )?([^']+)'/.exec(
      message,
    );
  if (noProp !== null) {
    const memberName = noProp[1]!;
    const owner = noProp[2]!.replace(/<.*$/, "");
    for (const r of removed)
      if (r.kind === "member" && r.owner === owner && r.name === memberName)
        return cloneCause(r.root);
  }
  const noExport = /'([^']+)' has no export(?: named)? '([^']+)'/.exec(message);
  if (noExport !== null) {
    const mod = noExport[1]!;
    const sym = noExport[2]!;
    const resolvedMod = mod.startsWith(".")
      ? resolve(dirname(file), mod)
      : undefined;
    for (const r of removed) {
      if (r.kind !== "decl" || r.name !== sym) continue;
      if (
        resolvedMod === undefined ||
        r.file === resolvedMod! ||
        r.file === `${resolvedMod!}.fsh`
      )
        return cloneCause(r.root);
    }
  }
  const noDefault = /'([^']+)' has no (?:export a )?default export/.exec(
    message,
  );
  if (noDefault !== null) {
    const mod = noDefault[1]!;
    const resolvedMod = mod.startsWith(".")
      ? resolve(dirname(file), mod)
      : undefined;
    for (const r of removed) {
      if (r.kind !== "decl" || r.name !== "default") continue;
      if (
        resolvedMod === undefined ||
        r.file === resolvedMod! ||
        r.file === `${resolvedMod!}.fsh`
      )
        return cloneCause(r.root);
    }
  }
  const cannotFind = /cannot find (?:name|type|class) '([^']+)'/.exec(message);
  if (cannotFind !== null) {
    const sym = cannotFind[1]!;
    for (const r of removed)
      if (r.kind === "import" && r.file === file && r.name === sym)
        return cloneCause(r.root);
    for (const r of removed)
      if (r.kind === "decl" && r.file === file && r.name === sym)
        return cloneCause(r.root);
    for (const r of removed)
      if (r.kind === "decl" && r.name === sym) return cloneCause(r.root);
  }
  for (const r of removed) {
    if (
      r.kind === "member" &&
      r.name === "constructor" &&
      message.includes(`'${r.owner}'`) &&
      (message.includes("constructor") || message.includes("argument"))
    )
      return cloneCause(r.root);
  }
  return undefined;
}

// Checks the `i`th skeleton until it checks clean, first rewriting checker-diagnosed truthiness
// expressions in place, then replacing what each remaining error lands in, in whichever skeleton
// that is.
/** @throws {IoError} */
function settle(
  port: Mut<Port>,
  i: usize,
  texts: Mut<Map<string, string>>,
  removed: Mut<RemovedSymbol[]>,
) {
  const entry = port.skeletons[i]!.to;
  let truthySteps: usize = 0;
  for (;;) {
    const entryText = texts.get(entry)!;
    let failed: Failure | undefined = undefined;
    let caught: CompileError | undefined = undefined;
    try {
      analyze(cachedSession(), entryText, entry);
      return;
    } catch (e) {
      if (e instanceof CompileError) {
        const at = sourceOf(entryText, entry, e.start, e.sources);
        const file =
          at.file === entry ? entry : resolve(dirname(entry), at.file);
        failed = {
          file,
          offset: at.offset,
          message: `${e.code} ${e.message.replace(/\s+/g, " ")}`,
        };
        caught = e;
      } else {
        failed = {
          file: "",
          offset: 0,
          message: `fishc failed checking it: ${e instanceof Error ? e.message : "an internal error"}`,
        };
      }
    }
    if (caught !== undefined && truthySteps < 64) {
      const rewrote = truthinessStepFromError(entry, caught!, texts);
      if (rewrote !== undefined) {
        truthySteps++;
        writeFileSync(rewrote!.file, rewrote!.text);
        const ownerIdx = port.skeletons.findIndex(
          (s) => s.to === rewrote!.file,
        );
        if (ownerIdx >= 0)
          port.skeletons[ownerIdx as usize]!.fixed += rewrote!.fixed;
        continue;
      }
    }
    const owner = port.skeletons.findIndex((s) => s.to === failed!.file);
    const text = texts.get(failed!.file);
    const done =
      text === undefined
        ? undefined
        : stubbed(text!, failed!.offset, failed!.message, port.tests);
    if (owner < 0 || done === undefined) {
      port.skeletons[i]!.unchecked = failed!.message;
      return;
    }
    const rootCause = causeOf(failed!.file, failed!.message, removed);
    let stub = done.stub;
    if (rootCause !== undefined) stub.cause = cloneCause(rootCause!);
    const effectiveRoot: StubCause =
      rootCause !== undefined
        ? cloneCause(rootCause!)
        : { file: failed!.file, line: stub.line, name: stub.name };
    for (const r of done.removed)
      removed.push({
        kind: r.kind,
        owner: r.owner,
        name: r.name,
        file: failed!.file,
        root: cloneCause(effectiveRoot),
      });
    texts.set(failed!.file, done.text);
    writeFileSync(failed!.file, done.text);
    port.skeletons[owner as usize]!.stubbed.push(stub);
  }
}

// Replaces a single braced or expression body with `todo(...)`, returning the updated source and
// stub record if the replacement parses and changes the body.
function replaceHolderBody(
  text: string,
  inner: Ref<Holder>,
  message: string,
  keep: boolean,
): StubResult | undefined {
  const line = locate(text, inner.start).line;
  const indent = /^[ \t]*/.exec(
    text.slice(
      text.lastIndexOf("\n", inner.start as i64) + 1,
      inner.start as i64,
    ),
  )![0]!;
  const call = `todo(${JSON.stringify(message)})`;
  const was = text.slice(inner.start as i64, inner.end as i64);
  if (/^(\{\s*)?todo\(/.test(was)) return undefined;
  const kept =
    (keep || was.includes("// port:") || was.includes("// TODO(port):")) &&
    inner.block
      ? was
          .slice(1, -1)
          .split("\n")
          .filter((l) => l.trim() !== "")
          .map(
            (l) =>
              `\n${indent}  // ${l.startsWith(`${indent}  `) ? l.slice((indent.length + 2) as i64) : l.trim()}`,
          )
          .join("")
      : "";
  const stub = inner.block ? `{\n${indent}  ${call};${kept}\n${indent}}` : call;
  const now =
    text.slice(0, inner.start as i64) + stub + text.slice(inner.end as i64);
  if (!parses(now)) return undefined;
  return {
    text: now,
    stub: { line, name: inner.name, refusal: message, whole: false },
    removed: [],
  };
}

function inMemberSignature(m: Ref<ClassMember>, offset: usize): boolean {
  for (const d of m.decorators)
    if (d.start <= offset && offset < d.end) return true;
  if (m.kind === "method") {
    for (const tp of m.typeParams)
      if (tp.start <= offset && offset < tp.end) return true;
    for (const p of m.params)
      if (p.start <= offset && offset < p.end) return true;
    if (
      m.returnType !== undefined &&
      m.returnType!.start <= offset &&
      offset < m.returnType!.end
    )
      return true;
    if (
      m.throws !== undefined &&
      m.throws!.start <= offset &&
      offset < m.throws!.end
    )
      return true;
  } else if (m.kind === "constructor") {
    for (const p of m.params)
      if (p.start <= offset && offset < p.end) return true;
    if (
      m.throws !== undefined &&
      m.throws!.start <= offset &&
      offset < m.throws!.end
    )
      return true;
  } else if (m.kind === "get" || m.kind === "set") {
    for (const p of m.params)
      if (p.start <= offset && offset < p.end) return true;
    if (
      m.returnType !== undefined &&
      m.returnType!.start <= offset &&
      offset < m.returnType!.end
    )
      return true;
    if (
      m.throws !== undefined &&
      m.throws!.start <= offset &&
      offset < m.throws!.end
    )
      return true;
  }
  return false;
}

function memberDisplayName(owner: string, m: Ref<ClassMember>): string {
  if (m.kind === "field" || m.kind === "method")
    return `${owner}.${nameOf(m.name)}`;
  if (m.kind === "constructor") return `${owner}.constructor`;
  if (m.kind === "get" || m.kind === "set")
    return `${owner}.${m.kind} ${nameOf(m.name)}`;
  if (m.kind === "index") return `${owner}[index]`;
  return `${owner}.static`;
}

function removedFromMember(owner: string, m: Ref<ClassMember>): RemovedSpec[] {
  if (
    m.kind === "field" ||
    m.kind === "method" ||
    m.kind === "get" ||
    m.kind === "set"
  ) {
    const nm = nameOf(m.name);
    if (nm !== "[computed]") return [{ kind: "member", owner, name: nm }];
    return [];
  }
  if (m.kind === "constructor")
    return [{ kind: "member", owner, name: "constructor" }];
  return [];
}

function removedFromStmt(st: Ref<Stmt>, out: Mut<RemovedSpec[]>): void {
  switch (st.kind) {
    case "export":
      removedFromStmt(st.body, out);
      return;
    case "exportDefault":
      out.push({ kind: "decl", owner: "", name: "default" });
      if (st.declaration !== undefined) removedFromStmt(st.declaration!, out);
      return;
    case "class":
      if (st.name !== undefined)
        out.push({ kind: "decl", owner: "", name: st.name! });
      return;
    case "function":
      if (st.name !== "") out.push({ kind: "decl", owner: "", name: st.name });
      return;
    case "typeAlias":
    case "interface":
    case "enum":
      out.push({ kind: "decl", owner: "", name: st.name });
      return;
    case "let":
      for (const d of st.declarations)
        if (d.target.kind === "ident")
          out.push({ kind: "decl", owner: "", name: d.target.name });
      return;
    case "import":
      if (st.default !== undefined)
        out.push({ kind: "import", owner: "", name: st.default! });
      if (st.namespace !== undefined)
        out.push({ kind: "import", owner: "", name: st.namespace! });
      if (st.named !== undefined)
        for (const spec of st.named!)
          out.push({
            kind: "import",
            owner: "",
            name: spec.alias ?? spec.name,
          });
      return;
    default:
      return;
  }
}

// Isolates a failure inside a single class member so the surrounding class stays intact:
// body-bearing members get `todo(...)` when the error is not in their signature, and fields or
// signature-failing members are commented out in place with `// TODO(port): ...`.
function stubClassMember(
  text: string,
  st: Ref<Stmt>,
  offset: usize,
  message: string,
  keep: boolean,
): StubResult | undefined {
  const cls: Ref<Stmt> =
    st.kind === "export"
      ? st.body
      : st.kind === "exportDefault" && st.declaration !== undefined
        ? st.declaration!
        : st;
  if (cls.kind !== "class") return undefined;
  const owner = cls.name !== undefined ? cls.name! : "default";
  for (const m of cls.members) {
    if (offset < m.start || offset >= m.end) continue;
    // If the error is anchored on a method/constructor/accessor header (not its signature types)
    // and its body is not already `todo()`, try replacing just the body first.
    if (
      (m.kind === "method" ||
        m.kind === "constructor" ||
        m.kind === "get" ||
        m.kind === "set") &&
      m.body !== undefined &&
      !inMemberSignature(m, offset)
    ) {
      let bodyHolders: Holder[] = [];
      member(text, owner, m, bodyHolders);
      if (bodyHolders.length > 0) {
        const bodyDone = replaceHolderBody(
          text,
          bodyHolders[0]!,
          message,
          keep,
        );
        if (bodyDone !== undefined) return bodyDone;
      }
    }
    const indent = /^[ \t]*/.exec(
      text.slice(text.lastIndexOf("\n", m.start as i64) + 1, m.start as i64),
    )![0]!;
    const written = text.slice(m.start as i64, m.end as i64);
    const lines = written.split("\n");
    let commentedLines: string[] = [`// TODO(port): ${message}`];
    for (let li: usize = 0; li < lines.length; li++) {
      const l = lines[li]!;
      if (li === 0) {
        commentedLines.push(`${indent}// ${l}`);
      } else {
        const stripped = l.startsWith(indent)
          ? l.slice(indent.length as i64)
          : l;
        commentedLines.push(`${indent}// ${stripped}`);
      }
    }
    const commented = commentedLines.join("\n");
    const now =
      text.slice(0, m.start as i64) + commented + text.slice(m.end as i64);
    if (!parses(now)) return undefined;
    return {
      text: now,
      stub: {
        line: locate(text, m.start).line,
        name: memberDisplayName(owner, m),
        refusal: message,
        whole: true,
      },
      removed: removedFromMember(owner, m),
    };
  }
  return undefined;
}

// `text` with the innermost body holding `offset` made `todo()`, the braced body's lines kept under
// it as comments with `keep`, or a failing class member isolated in place, or else the top-level
// statement holding it commented out; undefined when none changes anything.
function stubbed(
  text: string,
  offset: usize,
  message: string,
  keep: boolean,
): StubResult | undefined {
  let ids: { last: usize } = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(text, ids);
  } catch (_e) {
    return undefined;
  }
  let holders: Holder[] = [];
  for (const st of program) holdersOf(text, st, holders);
  // The innermost body holding it that isn't already todo(), so a route handler's refusal stubs the
  // handler, and a refusal its stub doesn't settle stubs the body around it.
  let around = holders.filter((h) => h.start <= offset && offset < h.end);
  around.sort((x, y) =>
    x.end - x.start < y.end - y.start
      ? -1
      : x.end - x.start > y.end - y.start
        ? 1
        : 0,
  );
  for (const inner of around) {
    const done = replaceHolderBody(text, inner, message, keep);
    if (done !== undefined) return done;
  }
  for (const st of program) {
    if (offset < st.start || offset >= st.end) continue;
    const memberDone = stubClassMember(text, st, offset, message, keep);
    if (memberDone !== undefined) return memberDone;
    const written = text.slice(st.start as i64, st.end as i64);
    const stdNote =
      st.kind === "import" && message.includes("can't find the package")
        ? stdReplacement(st.module)
        : undefined;
    const header =
      stdNote !== undefined
        ? `// port: replaced by std: ${stdNote!}`
        : `// todo: ${message}`;
    const commented = `${header}\n${written
      .split("\n")
      .map((l) => `// ${l}`)
      .join("\n")}`;
    let rem: RemovedSpec[] = [];
    removedFromStmt(st, rem);
    return {
      text:
        text.slice(0, st.start as i64) + commented + text.slice(st.end as i64),
      stub: {
        line: locate(text, st.start).line,
        name: written.split("\n")[0]!.trim().slice(0, 60),
        refusal: message,
        whole: true,
      },
      removed: rem,
    };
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
      if (st.body === undefined) return;
      braced(
        text,
        st.name !== "" ? st.name : "default",
        signatureEnd(st.start, st.typeParams, st.params, st.returnType),
        st.end,
        out,
      );
      for (const s of st.body!) handlersOf(text, { of: "stmt", node: s }, out);
      return;
    case "expr":
      testHolders(text, st.expr, out);
      return;
    case "class":
      for (const m of st.members)
        member(text, st.name !== undefined ? st.name! : "default", m, out);
      return;
    case "let":
      for (const d of st.declarations) {
        const init: Ref<Expr | undefined> = d.init;
        if (d.target.kind !== "ident" || init === undefined) continue;
        if (init.kind === "function")
          braced(
            text,
            d.target.name,
            signatureEnd(
              init.start,
              init.typeParams,
              init.params,
              init.returnType,
            ),
            init.end,
            out,
          );
        else arrowHolder(text, d.target.name, init, out);
      }
      return;
    default:
      return;
  }
}

// The bodies of a test file's tests and hooks, those in its groups too, each named by its test.
function testHolders(text: string, e: Ref<Expr>, out: Mut<Holder[]>): void {
  if (e.kind !== "call") return;
  const callee: Ref<Expr> = e.callee;
  const kind =
    callee.kind === "ident"
      ? callee.name
      : callee.kind === "call"
        ? "test.each"
        : "";
  if (
    kind !== "test" &&
    kind !== "it" &&
    kind !== "describe" &&
    kind !== "test.each" &&
    kind !== "beforeAll" &&
    kind !== "beforeEach" &&
    kind !== "afterEach" &&
    kind !== "afterAll"
  )
    return;
  const first: Ref<Expr | undefined> = e.args[0];
  const name =
    first !== undefined && first.kind === "string"
      ? `${kind} ${JSON.stringify(first.value)}`
      : kind;
  for (const a of e.args) {
    if (a.kind === "arrow") {
      if (kind !== "describe") arrowHolder(text, name, a, out);
      else if (Array.isArray(a.body))
        for (const s of a.body)
          if (s.kind === "expr") testHolders(text, s.expr, out);
    } else if (a.kind === "function") {
      if (kind !== "describe")
        braced(
          text,
          name,
          signatureEnd(a.start, a.typeParams, a.params, a.returnType),
          a.end,
          out,
        );
      else
        for (const s of a.body)
          if (s.kind === "expr") testHolders(text, s.expr, out);
    }
  }
}

// An arrow function's body: braced, or its expression.
function arrowHolder(
  text: string,
  name: string,
  f: Ref<Expr>,
  out: Mut<Holder[]>,
) {
  if (f.kind !== "arrow") return;
  if (!Array.isArray(f.body)) {
    const body: Ref<Expr> = f.body;
    out.push({ name, start: body.start, end: body.end, block: false });
  } else {
    const arrow = text.indexOf(
      "=>",
      signatureEnd(f.start, f.typeParams, f.params, f.returnType) as i64,
    );
    if (arrow >= 0) braced(text, name, (arrow as usize) + 2, f.end, out);
  }
}

// The handlers of the route registrations a function makes, as in `app.get("/", async (req) => ...)`.
function handlersOf(text: string, n: AnyNode, out: Mut<Holder[]>): void {
  if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "call" && e.args.length === 2) {
      const callee: Ref<Expr> = e.callee;
      const path: Ref<Expr> = e.args[0]!;
      if (
        callee.kind === "member" &&
        ROUTE_METHODS.has(callee.name) &&
        path.kind === "string"
      )
        arrowHolder(text, `${callee.name} ${path.value}`, e.args[1]!, out);
    }
  }
  forEachChild(n, (c) => handlersOf(text, c, out));
}

function member(
  text: string,
  owner: string,
  m: Ref<ClassMember>,
  out: Mut<Holder[]>,
) {
  let from = m.start;
  for (const d of m.decorators) if (d.end > from) from = d.end;
  if (m.kind === "method" && m.body !== undefined)
    braced(
      text,
      `${owner}.${nameOf(m.name)}`,
      signatureEnd(from, m.typeParams, m.params, m.returnType),
      m.end,
      out,
    );
  else if (m.kind === "constructor" && m.body !== undefined)
    braced(
      text,
      `${owner}.constructor`,
      signatureEnd(from, [], m.params, undefined),
      m.end,
      out,
    );
  else if ((m.kind === "get" || m.kind === "set") && m.body !== undefined)
    braced(
      text,
      `${owner}.${m.kind} ${nameOf(m.name)}`,
      signatureEnd(from, [], m.params, m.returnType),
      m.end,
      out,
    );
}

function nameOf(k: Ref<PropertyName>): string {
  return typeof k === "string" ? k : "[computed]";
}

// A braced body: from its first `{` at or after `from`, through `end`.
function braced(
  text: string,
  name: string,
  from: usize,
  end: usize,
  out: Mut<Holder[]>,
) {
  const open = text.indexOf("{", from as i64);
  if (open >= 0 && (open as usize) < end)
    out.push({ name, start: open as usize, end, block: true });
}

// Where a function's signature ends, as far as its type parameters, parameters and return type go.
function signatureEnd(
  start: usize,
  typeParams: Ref<TypeParam[]>,
  params: Ref<Param[]>,
  returnType: Ref<TypeNode | undefined>,
): usize {
  let at = start;
  for (const t of typeParams) if (t.end > at) at = t.end;
  for (const p of params) if (p.end > at) at = p.end;
  if (returnType !== undefined && returnType.end > at) at = returnType.end;
  return at;
}

function plural(n: usize, one: string, many: string): string {
  return `${n} ${n === 1 ? one : many}`;
}

export function siblingFshPath(path: string): string {
  return path.replace(/\.(tsx|mts|ts)$/, ".fsh");
}

// A single TypeScript function ported to Fish syntax, ready to write into the sibling `.fsh` file.
export type PortedFunction = {
  name: string;
  text: string;
};

type FunctionTarget = {
  name: string;
  stmtIndex: usize;
  memberIndex: i64;
  text: string;
};

// Whether the cursor or selection `[start, end]` sits inside a TypeScript function or method that
// can be ported into a sibling `.fsh` file.
export function hasPortableFunction(
  src: string,
  start: usize,
  end: usize,
): boolean {
  let ids: { last: usize } = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(src, ids);
  } catch (_e) {
    return false;
  }
  return findFunctionTarget(src, program, start, end) !== undefined;
}

// Ports the TypeScript function or method covering `[start, end]` in `src` (at `path`) into Fish
// syntax, bringing along any local type declarations and imports it references that aren't already
// declared in `existing` (the sibling `.fsh` file's current text, if any).
export function portFunction(
  path: string,
  src: string,
  start: usize,
  end: usize,
  existing: string | undefined,
): PortedFunction | undefined {
  let ids: { last: usize } = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(src, ids);
  } catch (_e) {
    return undefined;
  }
  const target = findFunctionTarget(src, program, start, end);
  if (target === undefined) return undefined;
  const found = target!;
  let needed = new Set<string>();
  const st: Ref<Stmt> = program[found.stmtIndex]!;
  if (found.memberIndex >= 0) {
    const cls: Ref<Stmt> =
      st.kind === "export"
        ? st.body
        : st.kind === "exportDefault" && st.declaration !== undefined
          ? st.declaration!
          : st;
    if (cls.kind === "class") {
      const m: Ref<ClassMember> = cls.members[found.memberIndex as usize]!;
      collectReferenced({ of: "classMember", node: m }, needed);
    }
  } else {
    collectReferenced({ of: "stmt", node: st }, needed);
  }
  const already = declaredTopNames(existing);
  let included = new Set<usize>();
  // Transitively include local type/interface/enum declarations referenced by the function.
  let changed = true;
  while (changed) {
    changed = false;
    for (let i: usize = 0; i < program.length; i++) {
      if (i === found.stmtIndex || included.has(i)) continue;
      const top: Ref<Stmt> = program[i]!;
      const inner: Ref<Stmt> = top.kind === "export" ? top.body : top;
      if (
        inner.kind !== "typeAlias" &&
        inner.kind !== "interface" &&
        inner.kind !== "enum"
      )
        continue;
      if (!needed.has(inner.name) || already.has(inner.name)) continue;
      included.add(i);
      collectReferenced({ of: "stmt", node: top }, needed);
      changed = true;
    }
  }
  // Include import statements whose bindings the function or its local types reference.
  for (let i: usize = 0; i < program.length; i++) {
    if (i === found.stmtIndex || included.has(i)) continue;
    const top: Ref<Stmt> = program[i]!;
    if (top.kind !== "import") continue;
    let uses = false;
    if (
      top.default !== undefined &&
      needed.has(top.default!) &&
      !already.has(top.default!)
    )
      uses = true;
    if (
      top.namespace !== undefined &&
      needed.has(top.namespace!) &&
      !already.has(top.namespace!)
    )
      uses = true;
    if (top.named !== undefined) {
      for (const spec of top.named!) {
        const local = spec.alias ?? spec.name;
        if (needed.has(local) && !already.has(local)) uses = true;
      }
    }
    if (uses) included.add(i);
  }
  let parts: string[] = [];
  for (let i: usize = 0; i < program.length; i++) {
    if (!included.has(i)) continue;
    const top: Ref<Stmt> = program[i]!;
    parts.push(src.slice(top.start as i64, top.end as i64).trim());
  }
  parts.push(found.text.trim());
  const combined = parts.join("\n\n");
  let ported = combined;
  try {
    ported = skeletonText(path, combined).text;
  } catch (_e) {
    // Keep the raw combined text if a migration rule cannot rewrite an unsupported construct;
    // the checker will report the exact remaining errors on it.
  }
  return { name: found.name, text: ported };
}

function findFunctionTarget(
  src: string,
  program: Ref<Stmt[]>,
  start: usize,
  end: usize,
): FunctionTarget | undefined {
  for (let i: usize = 0; i < program.length; i++) {
    const st: Ref<Stmt> = program[i]!;
    if (start < st.start || end > st.end) continue;
    const inner: Ref<Stmt> =
      st.kind === "export"
        ? st.body
        : st.kind === "exportDefault" && st.declaration !== undefined
          ? st.declaration!
          : st;
    if (inner.kind === "function" && inner.body !== undefined) {
      return {
        name: inner.name !== "" ? inner.name : "default",
        stmtIndex: i,
        memberIndex: -1,
        text: src.slice(st.start as i64, st.end as i64),
      };
    }
    if (inner.kind === "let" && inner.declarations.length === 1) {
      const d: Ref<Declarator> = inner.declarations[0]!;
      const init: Ref<Expr | undefined> = d.init;
      if (
        d.target.kind === "ident" &&
        init !== undefined &&
        (init!.kind === "arrow" || init!.kind === "function")
      ) {
        return {
          name: d.target.name,
          stmtIndex: i,
          memberIndex: -1,
          text: src.slice(st.start as i64, st.end as i64),
        };
      }
    }
    if (inner.kind === "class") {
      for (let j: usize = 0; j < inner.members.length; j++) {
        const m: Ref<ClassMember> = inner.members[j]!;
        if (m.kind !== "method" || m.body === undefined) continue;
        if (start < m.start || end > m.end) continue;
        const raw = src.slice(m.start as i64, m.end as i64);
        const isAsync = m.modifiers.includes("async");
        const stripped = raw
          .replace(
            /^(?:(?:public|private|protected|static|override|abstract|readonly|async)\s+)+/,
            "",
          )
          .replace(/^\*\s*/, "");
        const prefix = `export ${isAsync ? "async " : ""}${m.generator ? "function* " : "function "}`;
        return {
          name: typeof m.name === "string" ? m.name : "method",
          stmtIndex: i,
          memberIndex: j as i64,
          text: prefix + stripped,
        };
      }
    }
  }
  return undefined;
}

function collectReferenced(n: AnyNode, out: Mut<Set<string>>): void {
  if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "ident") out.add(e.name);
  } else if (n.of === "typeNode") {
    const t: Ref<TypeNode> = n.node;
    if (t.kind === "ref") {
      const dot = t.name.indexOf(".");
      out.add(dot < 0 ? t.name : t.name.slice(0, dot));
    }
  }
  forEachChild(n, (c) => collectReferenced(c, out));
}

function declaredTopNames(src: string | undefined): Set<string> {
  let names = new Set<string>();
  if (src === undefined || src!.trim() === "") return names;
  let ids: { last: usize } = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(src!, ids);
  } catch (_e) {
    return names;
  }
  for (const st of program) {
    const inner: Ref<Stmt> =
      st.kind === "export"
        ? st.body
        : st.kind === "exportDefault" && st.declaration !== undefined
          ? st.declaration!
          : st;
    if (
      inner.kind === "typeAlias" ||
      inner.kind === "interface" ||
      inner.kind === "enum"
    ) {
      names.add(inner.name);
    } else if (inner.kind === "function" && inner.name !== "") {
      names.add(inner.name);
    } else if (inner.kind === "class" && inner.name !== undefined) {
      names.add(inner.name!);
    } else if (inner.kind === "let") {
      for (const d of inner.declarations)
        if (d.target.kind === "ident") names.add(d.target.name);
    } else if (inner.kind === "import") {
      if (inner.default !== undefined) names.add(inner.default!);
      if (inner.namespace !== undefined) names.add(inner.namespace!);
      if (inner.named !== undefined)
        for (const spec of inner.named!) names.add(spec.alias ?? spec.name);
    }
  }
  return names;
}

export function formatPort(p: Ref<Port>): string {
  let bodies: usize = 0;
  let whole: usize = 0;
  let fixed: usize = 0;
  let guided: usize = 0;
  for (const s of p.skeletons) {
    fixed += s.fixed;
    guided += s.guided;
    for (const t of s.stubbed) {
      if (t.whole) whole++;
      else bodies++;
    }
  }
  const guides = p.tests ? ` and ${plural(guided, "guide", "guides")}` : "";
  let out = [
    `fishc port ${p.tests ? "--tests" : "--skeleton"}: wrote ${plural(p.skeletons.length, "file", "files")} with ${plural(fixed, "fix", "fixes")}${guides}; ${plural(bodies, "body", "bodies")} left as todo(), ${plural(whole, "statement", "statements")} commented out`,
  ];
  if (p.unparsed.length > 0)
    out.push(
      `${plural(p.unparsed.length, "file", "files")} of ${p.files} couldn't be read or parsed, so weren't written: ${p.unparsed.join(", ")}`,
    );
  let printed = new Set<string>();
  for (let si: usize = 0; si < p.skeletons.length; si++) {
    const s: Ref<Skeleton> = p.skeletons[si]!;
    const shown = relative(process.cwd(), s.to);
    for (let ti: usize = 0; ti < s.stubbed.length; ti++) {
      const t: Ref<Stubbed> = s.stubbed[ti]!;
      if (t.cause !== undefined) continue;
      printed.add(`${si}:${ti}`);
      out.push(
        `${shown}:${t.line}: ${t.whole ? "commented out" : "todo()"} ${t.name}: ${t.refusal}`,
      );
      if (t.whole) {
        for (let csi: usize = 0; csi < p.skeletons.length; csi++) {
          const cs: Ref<Skeleton> = p.skeletons[csi]!;
          const cshown = relative(process.cwd(), cs.to);
          for (let cti: usize = 0; cti < cs.stubbed.length; cti++) {
            if (printed.has(`${csi}:${cti}`)) continue;
            const ct: Ref<Stubbed> = cs.stubbed[cti]!;
            if (ct.cause === undefined) continue;
            if (!sameCause(ct.cause!, s.to, t.line, t.name)) continue;
            printed.add(`${csi}:${cti}`);
            out.push(
              `  follows: ${cshown}:${ct.line}: ${ct.whole ? "commented out" : "todo()"} ${ct.name}: ${ct.refusal}`,
            );
          }
        }
      }
    }
    if (s.unchecked !== undefined)
      out.push(`${shown}: not checked through: ${s.unchecked!}`);
  }
  for (let si: usize = 0; si < p.skeletons.length; si++) {
    const s: Ref<Skeleton> = p.skeletons[si]!;
    const shown = relative(process.cwd(), s.to);
    for (let ti: usize = 0; ti < s.stubbed.length; ti++) {
      if (printed.has(`${si}:${ti}`)) continue;
      const t: Ref<Stubbed> = s.stubbed[ti]!;
      out.push(
        `${shown}:${t.line}: ${t.whole ? "commented out" : "todo()"} ${t.name}: ${t.refusal}`,
      );
    }
  }
  if (p.tests)
    out.push(
      "each guide is a '// port:' comment saying how Fish writes what the suite mocked or matched; 'fishc test' runs the tests, failing those left as todo()",
    );
  out.push(
    `each borrow the sketch added is marked ${MARKER}; 'fishc lint' lists what is left to change`,
  );
  return out.join("\n");
}

export const DEFAULT_CONVERGE_STEPS: usize = 20;

export type ConvergedBody = {
  line: usize;
  name: string;
  steps: usize;
};

export type RemainingBody = {
  line: usize;
  name: string;
  steps: usize;
  hitLimit: boolean;
  errors: string[];
};

export type ConvergedFile = {
  file: string;
  to: string;
  converged: ConvergedBody[];
  remaining: RemainingBody[];
  commented: Stubbed[];
  unchecked?: string;
};

export type ConvergeReport = {
  tests: boolean;
  files: usize;
  maxSteps: usize;
  unparsed: string[];
  results: ConvergedFile[];
};

function isTodoBody(text: string, h: Ref<Holder>): boolean {
  const body = text.slice(h.start as i64, h.end as i64);
  return /^(\{\s*)?todo\(/.test(body);
}

// Extracts all function/method/handler holders from `text`, assigning each a stable key
// `<name>#<occurrence>` so skeleton `todo()` bodies can be matched back to their translated source.
function keyedHolders(
  text: string,
): { key: string; holder: Holder; text: string }[] {
  let ids: { last: usize } = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(text, ids);
  } catch (_e) {
    return [];
  }
  let holders: Holder[] = [];
  for (const st of program) holdersOf(text, st, holders);
  let counts = new Map<string, usize>();
  let out: { key: string; holder: Holder; text: string }[] = [];
  for (const h of holders) {
    const occ = counts.get(h.name) ?? 0;
    counts.set(h.name, occ + 1);
    const key = `${h.name}#${occ}`;
    const body = text.slice(h.start as i64, h.end as i64);
    out.push({
      key,
      holder: { name: h.name, start: h.start, end: h.end, block: h.block },
      text: body,
    });
  }
  return out;
}

// Takes each `todo()` body left in the skeleton for `dir` (creating the skeleton first when the
// target `.fsh` files do not exist yet), restores the translated TypeScript body, and applies the
// auto-fixer's trial-verified borrow, move, and mutability fixes up to `maxSteps` steps per body
// until it compiles or stops improving.
/** @throws {Error | IoError} */
export function convergePort(
  dir: string,
  out: string | undefined,
  tests: boolean,
  maxSteps: usize = DEFAULT_CONVERGE_STEPS,
): ConvergeReport {
  const allSources = sources(dir);
  let paths = allSources.filter((p) => isTestFile(relative(dir, p)) === tests);
  paths.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  const scopes = scopesForPaths(allSources);

  let report: ConvergeReport = {
    tests,
    files: paths.length,
    maxSteps,
    unparsed: [],
    results: [],
  };
  let port: Port = { tests, files: paths.length, unparsed: [], skeletons: [] };
  let texts = new Map<string, string>();
  let translated = new Map<string, string>();
  let needsSettle: usize[] = [];

  for (let i: usize = 0; i < paths.length; i++) {
    const path = paths[i]!;
    const file = relative(dir, path);
    const to = resolve(
      join(out ?? dir, file.replace(/\.(tsx|mts|ts)$/, ".fsh")),
    );
    try {
      const written = readFileSync(path, "utf8").replace(/^﻿/, "");
      const suite: Suite = tests
        ? portSuite(written)
        : { text: written, rewritten: 0, guided: 0 };
      const scope = scopes.get(resolve(path));
      const made = skeletonText(
        path,
        suite.text,
        scope === undefined ? undefined : scope.clone(),
        true,
      );
      translated.set(to, made.text);
      const idx = port.skeletons.length;
      port.skeletons.push({
        file,
        to,
        fixed: made.fixed + suite.rewritten,
        guided: suite.guided + made.guided,
        stubbed: [],
      });
      if (existsSync(to)) {
        texts.set(to, readFileSync(to, "utf8"));
      } else {
        needsSettle.push(idx);
      }
    } catch (_e) {
      report.unparsed.push(file);
    }
  }

  let convergeStateFiles: StateFile[] = [];
  for (const s of port.skeletons) {
    convergeStateFiles.push({ path: s.to, text: translated.get(s.to)! });
  }
  const convergeMigrated = migrateProjectSharedState(convergeStateFiles);
  for (let i: usize = 0; i < convergeMigrated.length; i++) {
    translated.set(convergeMigrated[i]!.path, convergeMigrated[i]!.text);
    port.skeletons[i]!.fixed += convergeMigrated[i]!.count;
    port.skeletons[i]!.guided += convergeMigrated[i]!.guided;
  }
  let convergeNumberFiles: NumberFile[] = [];
  for (const s of port.skeletons) {
    convergeNumberFiles.push({ path: s.to, text: translated.get(s.to)! });
  }
  const convergeNumbered = migrateProjectWholeNumbers(convergeNumberFiles);
  for (let i: usize = 0; i < convergeNumbered.length; i++) {
    translated.set(convergeNumbered[i]!.path, convergeNumbered[i]!.text);
    port.skeletons[i]!.fixed += convergeNumbered[i]!.count;
    port.skeletons[i]!.guided += convergeNumbered[i]!.guided;
  }
  for (const idx of needsSettle) {
    const to = port.skeletons[idx]!.to;
    const text = translated.get(to)!;
    texts.set(to, text);
    mkdirSync(dirname(to), { recursive: true });
    writeFileSync(to, text);
  }

  let convergeRemoved: RemovedSymbol[] = [];
  for (const idx of needsSettle) settle(port, idx, texts, convergeRemoved);

  const projectRoot = realpathSync(resolve(out ?? dir));
  let canonToTarget = new Map<string, string>();
  for (const s of port.skeletons) {
    try {
      canonToTarget.set(realpathSync(s.to), s.to);
    } catch (_e) {
      canonToTarget.set(s.to, s.to);
    }
  }

  for (const sk of port.skeletons) {
    let commented: Stubbed[] = [];
    for (const st of sk.stubbed)
      if (st.whole) {
        let entry: Stubbed = {
          line: st.line,
          name: st.name,
          refusal: st.refusal,
          whole: st.whole,
        };
        if (st.cause !== undefined) entry.cause = cloneCause(st.cause!);
        commented.push(entry);
      }
    let fileResult: ConvergedFile = {
      file: sk.file,
      to: sk.to,
      converged: [],
      remaining: [],
      commented,
      unchecked: sk.unchecked,
    };

    const transText = translated.get(sk.to);
    if (transText === undefined) {
      report.results.push(fileResult);
      continue;
    }

    let transBodies = new Map<string, string>();
    for (const kh of keyedHolders(transText!)) transBodies.set(kh.key, kh.text);

    let realTo = sk.to;
    try {
      realTo = realpathSync(sk.to);
    } catch (_e) {
      realTo = sk.to;
    }
    const manifest = findManifest(dirname(realTo));

    let attempted = new Set<string>();
    let foundTodo = false;
    for (;;) {
      const currentText = texts.get(sk.to) ?? readFileSync(sk.to, "utf8");
      const currentHolders = keyedHolders(currentText);
      let nextKey = "";
      let nextName = "";
      let nextStart: usize = 0;
      let nextEnd: usize = 0;
      let hasNext = false;
      for (const kh of currentHolders) {
        if (attempted.has(kh.key)) continue;
        if (!isTodoBody(currentText, kh.holder)) continue;
        nextKey = kh.key;
        nextName = kh.holder.name;
        nextStart = kh.holder.start;
        nextEnd = kh.holder.end;
        hasNext = true;
        break;
      }
      if (!hasNext) break;
      foundTodo = true;
      attempted.add(nextKey);
      const line = locate(currentText, nextStart).line;
      const transBody = transBodies.get(nextKey);
      if (transBody === undefined) {
        fileResult.remaining.push({
          line,
          name: nextName,
          steps: 0,
          hitLimit: false,
          errors: ["matching translated body not found"],
        });
        continue;
      }

      const rawTrialText =
        currentText.slice(0, nextStart as i64) +
        transBody! +
        currentText.slice(nextEnd as i64);
      if (!parses(rawTrialText)) {
        fileResult.remaining.push({
          line,
          name: nextName,
          steps: 0,
          hitLimit: false,
          errors: ["translated body did not parse"],
        });
        continue;
      }
      const trialText = rewriteTruthinessInText(
        rawTrialText,
        realTo,
        false,
      ).text;

      let open = new Map<string, string>();
      open.set(realTo, trialText);
      const fixReport = fixBuffers(
        realTo,
        manifest,
        projectRoot,
        open,
        true,
        maxSteps,
      );
      if (fixReport.remaining.length === 0) {
        const finalEntry = fixReport.edited.get(realTo) ?? trialText;
        writeFileSync(sk.to, finalEntry);
        texts.set(sk.to, finalEntry);
        for (const [editedPath, editedText] of fixReport.edited) {
          if (editedPath === realTo) continue;
          writeFileSync(editedPath, editedText);
          const mapped = canonToTarget.get(editedPath);
          if (mapped !== undefined) texts.set(mapped!, editedText);
        }
        fileResult.converged.push({
          line,
          name: nextName,
          steps: fixReport.applied.length,
        });
      } else {
        let errs: string[] = [];
        for (const e of fixReport.remaining)
          errs.push(`${e.code} ${e.message.replace(/\s+/g, " ")}`);
        fileResult.remaining.push({
          line,
          name: nextName,
          steps: fixReport.applied.length,
          hitLimit: fixReport.hitLimit,
          errors: errs,
        });
      }
    }

    // If an existing `.fsh` had no `todo()` bodies but still fails to check, run the auto-fixer
    // over the file directly so ownership errors are converged too.
    if (!foundTodo) {
      const currentText = texts.get(sk.to) ?? readFileSync(sk.to, "utf8");
      let open = new Map<string, string>();
      open.set(realTo, currentText);
      const fixReport = fixBuffers(
        realTo,
        manifest,
        projectRoot,
        open,
        true,
        maxSteps,
      );
      if (fixReport.remaining.length === 0 && fixReport.applied.length > 0) {
        for (const [editedPath, editedText] of fixReport.edited) {
          writeFileSync(editedPath, editedText);
          const mapped = canonToTarget.get(editedPath);
          if (mapped !== undefined) texts.set(mapped!, editedText);
        }
        fileResult.converged.push({
          line: 1,
          name: sk.file,
          steps: fixReport.applied.length,
        });
      } else if (fixReport.remaining.length > 0) {
        let errs: string[] = [];
        for (const e of fixReport.remaining)
          errs.push(`${e.code} ${e.message.replace(/\s+/g, " ")}`);
        fileResult.remaining.push({
          line: 1,
          name: sk.file,
          steps: fixReport.applied.length,
          hitLimit: fixReport.hitLimit,
          errors: errs,
        });
      }
    }

    report.results.push(fileResult);
  }

  return report;
}

export function formatConverge(r: Ref<ConvergeReport>): string {
  let convergedCount: usize = 0;
  let remainingCount: usize = 0;
  let totalSteps: usize = 0;
  let commentedCount: usize = 0;
  for (const f of r.results) {
    convergedCount += f.converged.length;
    remainingCount += f.remaining.length;
    commentedCount += f.commented.length;
    for (const c of f.converged) totalSteps += c.steps;
  }
  const mode = r.tests ? "--tests --converge" : "--converge";
  const commentedNote =
    commentedCount > 0
      ? `, ${plural(commentedCount, "statement", "statements")} commented out`
      : "";
  let out = [
    `fishc port ${mode}: ${plural(r.results.length, "file", "files")}, ${plural(convergedCount, "body", "bodies")} converged (${plural(totalSteps, "fix step", "fix steps")}), ${plural(remainingCount, "body", "bodies")} remaining${commentedNote}`,
  ];
  if (r.unparsed.length > 0)
    out.push(
      `${plural(r.unparsed.length, "file", "files")} of ${r.files} couldn't be read or parsed, so weren't written: ${r.unparsed.join(", ")}`,
    );
  let printedCommented = new Set<string>();
  for (let fi: usize = 0; fi < r.results.length; fi++) {
    const f: Ref<ConvergedFile> = r.results[fi]!;
    const shown = relative(process.cwd(), f.to);
    for (const c of f.converged)
      out.push(
        `${shown}:${c.line}: converged ${c.name} (${plural(c.steps, "step", "steps")})`,
      );
    for (const rem of f.remaining) {
      const reason = rem.hitLimit
        ? `step limit ${r.maxSteps} reached`
        : "stopped improving";
      const detail =
        rem.errors.length > 0 ? rem.errors[0]! : "did not converge";
      out.push(
        `${shown}:${rem.line}: todo() ${rem.name} (${reason}, ${plural(rem.steps, "step", "steps")}): ${detail}`,
      );
    }
    for (let ci: usize = 0; ci < f.commented.length; ci++) {
      const t: Ref<Stubbed> = f.commented[ci]!;
      if (t.cause !== undefined) continue;
      printedCommented.add(`${fi}:${ci}`);
      out.push(`${shown}:${t.line}: commented out ${t.name}: ${t.refusal}`);
      for (let cfi: usize = 0; cfi < r.results.length; cfi++) {
        const cf: Ref<ConvergedFile> = r.results[cfi]!;
        const cshown = relative(process.cwd(), cf.to);
        for (let cci: usize = 0; cci < cf.commented.length; cci++) {
          if (printedCommented.has(`${cfi}:${cci}`)) continue;
          const ct: Ref<Stubbed> = cf.commented[cci]!;
          if (ct.cause === undefined) continue;
          if (!sameCause(ct.cause!, f.to, t.line, t.name)) continue;
          printedCommented.add(`${cfi}:${cci}`);
          out.push(
            `  follows: ${cshown}:${ct.line}: commented out ${ct.name}: ${ct.refusal}`,
          );
        }
      }
    }
    if (f.unchecked !== undefined)
      out.push(`${shown}: not checked through: ${f.unchecked!}`);
  }
  for (let fi: usize = 0; fi < r.results.length; fi++) {
    const f: Ref<ConvergedFile> = r.results[fi]!;
    const shown = relative(process.cwd(), f.to);
    for (let ci: usize = 0; ci < f.commented.length; ci++) {
      if (printedCommented.has(`${fi}:${ci}`)) continue;
      const t: Ref<Stubbed> = f.commented[ci]!;
      out.push(`${shown}:${t.line}: commented out ${t.name}: ${t.refusal}`);
    }
  }
  return out.join("\n");
}
