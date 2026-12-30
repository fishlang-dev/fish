// `fishc lint`'s ownership rules over a native file: a clone nothing needs, a mutable borrow
// nothing changes through, and a loop over a clone of what it only reads. The move checker records
// where each may apply as it walks the file's bodies; a hit is kept only when the program still
// checks with its edit made. Then its concurrency rule: awaits in a row that could run together
// under `Promise.all`, kept when the program checks written that way.
import { replace } from "std:mem";
import { resolve } from "std:path";
import { CompileError } from "./diag.fsh";
import { message } from "./messages.fsh";
import { cachedSession } from "./mathlib.fsh";
import { forEachChild, walk, type AnyNode, type Ids } from "./nodes.fsh";
import { parse, type Declarator, type Expr, type Stmt } from "./parser.fsh";
import { Queries } from "./queries.fsh";
import type { CloneSite, OwnershipLint, Session } from "./compilation.fsh";
import type { Edit, Hit } from "./migrate.fsh";

// The text a clone's edit removes, as the call is written.
const CLONE = /^\s*\??\.\s*clone\s*\(\s*\)$/;

// Every ownership rule's hit in the file at `path`, whose text is `src`, in `manifest`'s package
// when it has one: only `rules`' when given. Each carries the edit that fixes it, checked to leave
// a program that still checks. Throws the check's error when the file doesn't check as it is.
/** @throws {CompileError | Error | IoError} */
export function needless(
  path: string,
  manifest: string | undefined,
  src: string,
  rules: Ref<string[] | undefined>,
): Hit[] {
  let shared: Session | undefined = undefined;
  return needlessIn(shared, path, manifest, src, rules);
}

/** @throws {CompileError | Error | IoError} */
export function needlessIn(
  shared: Mut<Session | undefined>,
  path: string,
  manifest: string | undefined,
  src: string,
  rules: Ref<string[] | undefined>,
): Hit[] {
  const entry = resolve(path);
  let session =
    replace<Session | undefined>(shared, undefined) ?? cachedSession();
  session.checkCache = false;
  session.ownership = {
    clones: new Map<usize, CloneSite>(),
    loops: new Map<usize, CloneSite>(),
    params: new Map<usize, usize>(),
    needed: new Set<usize>(),
    changed: new Set(),
  };
  let found: Hit[] = [];
  const wanted = (rule: string): boolean =>
    rules === undefined || rules.includes(rule);
  {
    let looked: string[] = [];
    let kept = new Queries(
      entry,
      manifest,
      new Map<string, string>(),
      true,
    ).checked(session, looked, undefined);
    const lint: Ref<OwnershipLint | undefined> =
      kept.checked.tables.session.ownership;
    if (lint !== undefined) {
      // Only this file's sites: the program's other files, and std, start past its text.
      for (const [start, site] of lint.clones) {
        if (
          lint.needed.has(start) ||
          site.end > src.length ||
          !CLONE.test(src.slice(site.cut as i64, site.end as i64)) ||
          !wanted("O1")
        )
          continue;
        found.push({
          rule: "O1",
          action: "auto",
          start,
          end: site.end,
          edits: [{ start: site.cut, end: site.end, text: "" }],
          message: message("needless.clone", [site.name]),
          key: "needless.clone",
          args: [site.name],
        });
      }
      for (const [start, end] of lint.params) {
        if (
          lint.needed.has(start) ||
          end > src.length ||
          src.slice(start as i64, (start + 3) as i64) !== "Mut" ||
          !wanted("O2")
        )
          continue;
        found.push({
          rule: "O2",
          action: "auto",
          start,
          end,
          edits: [{ start, end: start + 3, text: "Ref" }],
          message: message("needless.mutParameter", []),
          key: "needless.mutParameter",
          args: [],
        });
      }
      for (const [start, site] of lint.loops) {
        if (
          site.end > src.length ||
          !CLONE.test(src.slice(site.cut as i64, site.end as i64)) ||
          !wanted("O3")
        )
          continue;
        found.push({
          rule: "O3",
          action: "auto",
          start,
          end: site.end,
          edits: [{ start: site.cut, end: site.end, text: "" }],
          message: message("needless.loopClone", [site.name]),
          key: "needless.loopClone",
          args: [site.name],
        });
      }
    }
    let back = kept.checked.tables.session;
    back.ownership = undefined;
    shared = back;
  }
  const hits = confirmed(entry, manifest, src, found, shared);
  let out = wanted("C1")
    ? hits.concat(concurrentAwaits(entry, manifest, src, shared))
    : hits;
  if (wanted("G14")) out = out.concat(shellExecIn(src));
  return out;
}

function isChildProcessModule(specifier: string): boolean {
  return (
    specifier === "node:child_process" ||
    specifier === "std:child_process" ||
    specifier === "child_process"
  );
}

// A G14 hit, guided, for each call to `exec(...)` imported from `node:child_process`,
// `std:child_process`, or `child_process`, steering callers toward `execFile(file, args)`.
export function shellExecHits(program: Ref<Stmt[]>): Hit[] {
  let direct = new Set<string>();
  let namespaces = new Set<string>();
  for (const s of program) {
    if (s.kind !== "import" || !isChildProcessModule(s.module)) continue;
    if (s.named !== undefined)
      for (const sp of s.named)
        if (sp.name === "exec") direct.add(sp.alias ?? sp.name);
    if (s.namespace !== undefined) namespaces.add(s.namespace);
    if (s.default !== undefined) namespaces.add(s.default);
  }
  if (direct.size === 0 && namespaces.size === 0) return [];
  let found: Hit[] = [];
  walk({ of: "stmts", node: program }, (n) => {
    if (n.of !== "expr" || n.node.kind !== "call") return;
    const e = n.node;
    const isDirect = e.callee.kind === "ident" && direct.has(e.callee.name);
    const isMember =
      e.callee.kind === "member" &&
      e.callee.name === "exec" &&
      e.callee.object.kind === "ident" &&
      namespaces.has(e.callee.object.name);
    if (!isDirect && !isMember) return;
    const dynamic = e.args.length > 0 && e.args[0]!.kind !== "string";
    const key = dynamic ? "needless.shellExecDynamic" : "needless.shellExec";
    found.push({
      rule: "G14",
      action: "guided",
      start: e.start,
      end: e.end,
      message: message(key, []),
      key,
      args: [],
    });
  });
  return found;
}

/** @throws {CompileError} */
function shellExecIn(src: string): Hit[] {
  if (!src.includes("child_process")) return [];
  let ids: Ids = { last: 0 };
  return shellExecHits(parse(src, ids));
}

// One `const` or `let` binding a single name to an awaited call, with the names the call reads.
type Awaited = {
  keyword: string;
  name: string;
  call: string;
  reads: string[];
  start: usize;
  end: usize;
};

// A C1 hit, guided, for each run of two or more awaited declarations in a row where no call reads
// a name an earlier one binds, and the program still checks with the run as one `Promise.all`; the
// trial is how a borrow two lazy futures can't hold at once rules a run out. `--fix` leaves them, as
// running the calls together changes their order.
/** @throws {CompileError | Error | IoError} */
function concurrentAwaits(
  entry: string,
  manifest: string | undefined,
  src: string,
  shared: Mut<Session | undefined>,
): Hit[] {
  if (!src.includes("await")) return [];
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  let runs: Awaited[][] = [];
  runsIn({ of: "stmts", node: program }, src, runs);
  let found: Hit[] = [];
  for (const run of runs) {
    const first: Ref<Awaited> = run[0]!;
    const last: Ref<Awaited> = run[run.length - 1]!;
    const names = run.map((a) => a.name).join(", ");
    const together = `${first.keyword} [${names}] = await Promise.all([${run.map((a) => a.call).join(", ")}]);`;
    // ponytail: a run that doesn't check together is dropped whole; try its prefixes if that hides real hits.
    if (
      !checks(
        entry,
        manifest,
        src.slice(0, first.start as i64) +
          together +
          src.slice(last.end as i64),
        shared,
      )
    )
      continue;
    const args = [
      `${run.length}`,
      `${first.keyword} [${names}] = await Promise.all([...])`,
    ];
    found.push({
      rule: "C1",
      action: "guided",
      start: first.start,
      end: first.end,
      message: message("needless.concurrentAwaits", args),
      key: "needless.concurrentAwaits",
      args,
    });
  }
  return found;
}

// Gathers into `out` the runs of every statement list at or under `n`.
function runsIn(n: AnyNode, src: string, out: Mut<Awaited[][]>): void {
  if (n.of === "stmts") {
    let run: Awaited[] = [];
    for (const s of n.node) {
      const a = awaitedOf(s, src);
      const joins =
        a !== undefined &&
        run.length > 0 &&
        a.keyword === run[0]!.keyword &&
        !a.reads.some((r) => run.some((b) => b.name === r));
      if (!joins) {
        if (run.length > 1) out.push(run);
        run = [];
      }
      if (a !== undefined) run.push(a);
    }
    if (run.length > 1) out.push(run);
  }
  forEachChild(n, (c) => runsIn(c, src, out));
}

// `s` as an awaited declaration, when it is one: a `const` or `let` of one name, with no type
// written, set to `await` of a call.
function awaitedOf(s: Ref<Stmt>, src: string): Awaited | undefined {
  if (
    s.kind !== "let" ||
    (s.keyword !== "const" && s.keyword !== "let") ||
    s.declarations.length !== 1
  )
    return undefined;
  const d: Ref<Declarator> = s.declarations[0]!;
  if (d.target.kind !== "ident" || d.type !== undefined || d.init === undefined)
    return undefined;
  const init: Ref<Expr> = d.init!;
  if (
    init.kind !== "unary" ||
    init.op !== "await" ||
    init.operand.kind !== "call"
  )
    return undefined;
  let reads: string[] = [];
  walk({ of: "expr", node: init.operand }, (n) => {
    if (n.of === "expr" && n.node.kind === "ident") reads.push(n.node.name);
  });
  return {
    keyword: s.keyword,
    name: d.target.name,
    call: src.slice(init.operand.start as i64, init.operand.end as i64),
    reads,
    start: s.start,
    end: s.end,
  };
}

// `src` with every hit's edits made.
export function withEdits(src: string, hits: Ref<Hit[]>): string {
  let edits: Edit[] = [];
  for (const h of hits)
    if (h.edits !== undefined)
      for (const e of h.edits)
        edits.push({ start: e.start, end: e.end, text: e.text });
  edits.sort((a, b) => (a.start > b.start ? -1 : a.start < b.start ? 1 : 0));
  let text = src;
  for (const e of edits)
    text = text.slice(0, e.start as i64) + e.text + text.slice(e.end as i64);
  return text;
}

// The hits whose edits leave a program that checks: all of them when they do together, else
// bisected in halves so passing groups are confirmed in O(log n) checks.
/** @throws {Error | IoError} */
function confirmed(
  entry: string,
  manifest: string | undefined,
  src: string,
  hits: Hit[],
  shared: Mut<Session | undefined>,
): Hit[] {
  if (hits.length === 0) return hits;
  if (checks(entry, manifest, withEdits(src, hits), shared)) return hits;
  if (hits.length === 1) return [];
  const mid = hits.length >> 1;
  const left = confirmed(
    entry,
    manifest,
    src,
    hits.slice(0, mid as i64),
    shared,
  );
  const right = confirmed(entry, manifest, src, hits.slice(mid as i64), shared);
  return left.concat(right);
}

// Whether the program at `entry` checks with `text` in place of that file's.
/** @throws {Error | IoError} */
function checks(
  entry: string,
  manifest: string | undefined,
  text: string,
  shared: Mut<Session | undefined>,
): boolean {
  let open = new Map<string, string>();
  open.set(entry, text);
  let session =
    replace<Session | undefined>(shared, undefined) ?? cachedSession();
  session.checkCache = false;
  session.ownership = undefined;
  let looked: string[] = [];
  const queries = new Queries(entry, manifest, open, true);
  try {
    let prepared = queries.prepared(session, looked);
    let saved = cachedSession();
    saved.checkCache = false;
    saved.std = replace(prepared.compilation.session.std, saved.std);
    shared = saved;
    queries.checkedPrepared(prepared);
    return true;
  } catch (e) {
    if (e instanceof CompileError) return false;
    throw e;
  }
}
