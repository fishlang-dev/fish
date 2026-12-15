// `@memo function f(...)`: a top-level function whose results are cached by its arguments, in a
// std:cache Cache of a size limit, lowered as its file loads so the import it needs is loaded
// with the file's own. The body is compiled as a function of its own, which the checker then
// holds to depending on its arguments alone: it may not do I/O, read the clock or randomness, or
// use state other code shares, directly or through what it calls.
import { bodyOf, statementsOf, type InstanceId } from "./arenas.fsh";
import type { Compilation, Tables } from "./compilation.fsh";
import { recOf } from "./context.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import { message } from "./messages.fsh";
import { nextId, respanStmt, walkWhile, type Ids } from "./nodes.fsh";
import {
  parse,
  type Expr,
  type Func,
  type ObjectProp,
  type Span,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import type { Type } from "./typing.fsh";
import type { AnyNode } from "./walk.fsh";
import { markGenerated } from "./warnings.fsh";

// The name a `@memo` function's own body is compiled under.
const INNER = "__memo_";
// The entries a cache keeps unless `@memo({ max: n })` says otherwise.
const DEFAULT_MAX = 1024;

function memoError(key: string, at: Ref<Span>): CompileError {
  return catalogued("E1125", key, [], at.start, at.end);
}

function isMemo(d: Ref<Expr>): boolean {
  const callee: Ref<Expr> = d.kind === "call" ? d.callee : d;
  return callee.kind === "ident" && callee.name === "memo";
}

function memoIndex(f: Ref<Func>): i64 {
  if (f.decorators === undefined) return -1;
  return f.decorators.findIndex((d) => isMemo(d));
}

function memoized(s: Ref<Stmt>): boolean {
  if (s.kind === "function") return memoIndex(s) >= 0;
  return (
    s.kind === "export" && s.body.kind === "function" && memoIndex(s.body) >= 0
  );
}

// Whether the file has a `memo` of its own, a macro it declares or a name it imports, which its
// decorators then mean.
function ownsMemo(statements: Ref<Stmt[]>): boolean {
  for (const s of statements) {
    if (s.kind === "function" && s.name === "memo") return true;
    if (
      s.kind === "export" &&
      s.body.kind === "function" &&
      s.body.name === "memo"
    )
      return true;
    if (
      s.kind === "import" &&
      s.named !== undefined &&
      s.named.some((n) => (n.alias ?? n.name) === "memo")
    )
      return true;
  }
  return false;
}

// Each `@memo` function in a file's statements, as a file loads: its body under a name of its own,
// and in its place a function of its name and signature that answers from the cache.
/** @throws {CompileError} */
export function lowerMemos(
  cx: Mut<Compilation>,
  statements: Mut<Stmt[]>,
  text: string,
  base: usize,
): void {
  if (!statements.some((s) => memoized(s)) || ownsMemo(statements)) return;
  let out: Stmt[] = [];
  let first: Span | undefined = undefined;
  statements.reverse();
  while (statements.length > 0) {
    const s = statements.pop()!;
    if (!memoized(s)) {
      out.push(s);
      continue;
    }
    const exported = s.kind === "export";
    const f = funcOf(s);
    if (f === undefined) continue;
    if (first === undefined) first = { start: f.start, end: f.start };
    let made = lowered(cx, f!, exported, text, base);
    while (made.length > 0) out.push(made.shift()!);
  }
  if (first !== undefined)
    out.unshift(
      respanStmt(
        parsedOne(`import { Cache as __MemoCache } from "std:cache";`, cx.ids),
        first!,
      ),
    );
  while (out.length > 0) statements.push(out.shift()!);
}

function funcOf(s: Stmt): Func | undefined {
  if (s.kind === "function") return s;
  if (s.kind === "export" && s.body.kind === "function") return s.body;
  return undefined;
}

// One `@memo` function lowered: what answers from its cache, then its own body.
/** @throws {CompileError} */
function lowered(
  cx: Mut<Compilation>,
  f: Func,
  exported: boolean,
  text: string,
  base: usize,
): Stmt[] {
  let out = answering(cx, f, exported, text, base);
  const index = memoIndex(f) as usize;
  const kept: Expr[] = f.decorators!.filter((_d, k) => (k as usize) !== index);
  out.push({
    ...f,
    id: nextId(cx.ids),
    name: `${INNER}${f.name}`,
    decorators: kept.length > 0 ? kept : undefined,
  });
  return out;
}

// The type a `@memo` function's key checks as a Map's, its cache, and the function of its name
// answering from the cache.
/** @throws {CompileError} */
function answering(
  cx: Mut<Compilation>,
  f: Ref<Func>,
  exported: boolean,
  text: string,
  base: usize,
): Stmt[] {
  const index = memoIndex(f) as usize;
  const at: Ref<Expr> = f.decorators![index]!;
  const span: Span = { start: at.start, end: at.end };
  const max = maxOf(at);
  if (f.body === undefined) throw memoError("memo.target", span);
  if (f.typeParams.length > 0) throw memoError("memo.generic", span);
  if (f.async || f.generator) throw memoError("memo.async", span);
  const source = (n: Ref<TypeNode>): string =>
    text.slice((n.start - base) as i64, (n.end - base) as i64);
  const returns: Ref<TypeNode | undefined> = f.returnType;
  if (returns === undefined) throw memoError("memo.returns", span);
  if (
    refType(returns, "Ref") ||
    refType(returns, "Mut") ||
    source(returns) === "void"
  )
    throw memoError("memo.returns", { start: returns.start, end: returns.end });
  let names: string[] = [];
  let written: string[] = [];
  let keys: string[] = [];
  for (const p of f.params) {
    const t: Ref<TypeNode | undefined> = p.type;
    if (
      p.pattern.kind !== "ident" ||
      t === undefined ||
      p.optional ||
      p.rest ||
      p.default !== undefined
    )
      throw memoError("memo.params", { start: p.start, end: p.end });
    if (refType(t, "Mut"))
      throw memoError("memo.mutParam", { start: t.start, end: t.end });
    names.push(p.pattern.name);
    written.push(`${p.pattern.name}: ${source(t)}`);
    // A key is owned: a lent parameter's is a clone of what it lends.
    if (t.kind === "ref" && t.name === "Ref" && t.args.length === 1)
      keys.push(source(t.args[0]!));
    else keys.push(source(t));
  }
  const name = f.name;
  const inner = `${INNER}${name}`;
  cx.names.madeUp.set(inner, `'${name}'`);
  const key =
    keys.length === 0
      ? "string"
      : keys.length === 1
        ? keys.join("")
        : `[${keys.join(", ")}]`;
  const made =
    keys.length === 0
      ? `""`
      : keys.length === 1
        ? `${names.join("")}.clone()`
        : `[${names.map((n) => `${n}.clone()`).join(", ")}]`;
  const result = source(returns);
  const throwing = f.throws !== undefined ? ` throws ${source(f.throws!)}` : "";
  const signature = written.join(", ");
  const keysAt: Span =
    f.params.length === 0
      ? span.clone()
      : { start: f.params[0]!.start, end: f.params[f.params.length - 1]!.end };
  let out: Stmt[] = [];
  out.push(
    respanStmt(
      parsedOne(`type __MemoKeys_${name} = Map<${key}, boolean>;`, cx.ids),
      keysAt,
    ),
  );
  out.push(
    respanStmt(
      parsedOne(
        `const __memoCache_${name} = lazy(() => new __MemoCache<${key}, [${result}]>({ max: ${max} }));`,
        cx.ids,
      ),
      span,
    ),
  );
  const answer = `${exported ? "export " : ""}function ${name}(${signature}): ${result}${throwing} {
  const __memoKey: ${key} = ${made};
  const __memoHit = __memoCache_${name}.get(__memoKey.clone());
  if (__memoHit !== undefined) return __memoHit[0];
  const __memoValue = ${inner}(${names.join(", ")});
  const __memoKept: [${result}] = [__memoValue.clone()];
  __memoCache_${name}.set(__memoKey, __memoKept);
  return __memoValue;
}`;
  out.push(respanStmt(parsedOne(answer, cx.ids), span));
  for (const s of out) markGenerated(cx.generated, { of: "stmt", node: s });
  return out;
}

function refType(t: Ref<TypeNode>, name: string): boolean {
  return t.kind === "ref" && t.name === name && t.args.length === 1;
}

// The size `@memo({ max: n })` gives its cache, a whole number above 0 written in place.
/** @throws {CompileError} */
function maxOf(at: Ref<Expr>): string {
  if (at.kind !== "call") return `${DEFAULT_MAX}`;
  const options: Ref<Expr> | undefined =
    at.args.length === 1 ? at.args[0] : undefined;
  if (
    options === undefined ||
    options.kind !== "object" ||
    options.props.length !== 1
  )
    throw memoError("memo.options", { start: at.start, end: at.end });
  const p: Ref<ObjectProp> = options.props[0]!;
  if (
    p.kind !== "property" ||
    p.key !== "max" ||
    p.value.kind !== "int" ||
    p.value.value < 1n
  )
    throw memoError("memo.options", { start: at.start, end: at.end });
  return `${p.value.value}`;
}

// The one statement `text` holds, parsed.
/** @throws {CompileError} */
function parsedOne(text: string, ids: Mut<Ids>): Stmt {
  let parsed = parse(text, ids);
  return parsed.pop()!;
}

// What a function does that its arguments don't decide, where it does it, and the function its
// caller called to get there, which `via` names when that isn't where it is written.
type Effect = { what: string; at: Span; via: string | undefined };

// Refuses the first `@memo` function whose body, or what it calls, does I/O, reads the clock or
// randomness, or uses state other code shares.
/** @throws {CompileError} */
export function checkMemos(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): void {
  let seen = new Map<InstanceId, Effect[]>();
  // The functions answering from a cache, whose own bodies are each checked as they come.
  let wrappers = new Set<string>();
  for (const id of compiled) {
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
    if (b.name.startsWith(INNER) && b.closure === undefined)
      wrappers.add(b.name.slice(INNER.length as i64));
  }
  for (const id of compiled) {
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
    if (!b.name.startsWith(INNER) || b.closure !== undefined) continue;
    const found = effectOf(tables, id, wrappers, seen);
    if (found === undefined) continue;
    const e = found!;
    if (e.via === undefined)
      throw catalogued(
        "E1125",
        "memo.impure",
        [b.name, e.what],
        e.at.start,
        e.at.end,
      );
    throw catalogued(
      "E1125",
      "memo.impureThrough",
      [b.name, e.via!, e.what],
      e.at.start,
      e.at.end,
    );
  }
}

// What running an instance does that its arguments don't decide, or undefined for nothing. A call
// cycle is taken to add nothing.
function effectOf(
  tables: Ref<Tables>,
  id: InstanceId,
  wrappers: Ref<Set<string>>,
  seen: Mut<Map<InstanceId, Effect[]>>,
): Effect | undefined {
  const known = seen.get(id);
  if (known !== undefined)
    return known.length === 0 ? undefined : known[0]!.clone();
  seen.set(id, []);
  const found = ownEffect(tables, id, wrappers, seen);
  if (found !== undefined) seen.set(id, [found!.clone()]);
  return found;
}

function ownEffect(
  tables: Ref<Tables>,
  id: InstanceId,
  wrappers: Ref<Set<string>>,
  seen: Mut<Map<InstanceId, Effect[]>>,
): Effect | undefined {
  const i = tables.arenas.instanceOf(id);
  const b = bodyOf(tables.arenas, i);
  const span: Span = { start: b.start, end: b.end };
  if (b.foreign === true || b.js !== undefined || b.rust !== undefined)
    return {
      what: message("memo.outside", [i.symbol.replace(/#.*$/, "")]),
      at: span,
      via: undefined,
    };
  // An async function's call only makes its future, which a plain function can't await.
  if (b.async === true) return undefined;
  const written = walkEffect(tables, id, {
    of: "stmts",
    node: statementsOf(tables.arenas, i),
  });
  if (written !== undefined) return written;
  if (b.closure !== undefined && b.closure.value !== undefined) {
    const valued = walkEffect(tables, id, {
      of: "expr",
      node: b.closure.value!,
    });
    if (valued !== undefined) return valued;
  }
  for (const at of i.calls.ids()) {
    const callee = i.calls.getById(at)!;
    const c = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
    const site = i.calls.spanById(at);
    if (
      site === undefined ||
      (wrappers.has(c.name) && c.owner === undefined && c.closure === undefined)
    )
      continue;
    const reached = effectOf(tables, callee, wrappers, seen);
    if (reached === undefined) continue;
    // A closure written here is part of this body, and a function outside Fish names itself.
    const direct =
      (c.closure !== undefined && c.closure.parent === id) ||
      c.foreign === true ||
      c.js !== undefined ||
      c.rust !== undefined;
    return {
      what: reached!.what,
      at: site!,
      via: direct
        ? reached!.via
        : tables.arenas.instanceOf(callee).symbol.replace(/#.*$/, ""),
    };
  }
  for (const [e, callee] of i.setters) {
    const reached = effectOf(tables, callee, wrappers, seen);
    const written: Ref<Expr> = e;
    if (reached !== undefined)
      return {
        what: reached!.what,
        at: { start: written.start, end: written.end },
        via: tables.arenas.instanceOf(callee).symbol.replace(/#.*$/, ""),
      };
  }
  if (i.inner !== undefined) {
    for (const c of i.inner) {
      const x = tables.arenas.instanceOf(c);
      if (x.retired === true || bodyOf(tables.arenas, x).closure?.parent !== id)
        continue;
      const reached = effectOf(tables, c, wrappers, seen);
      if (reached !== undefined) return reached;
    }
  }
  return undefined;
}

// The first expression under `root` that does what its arguments don't decide.
function walkEffect(
  tables: Ref<Tables>,
  id: InstanceId,
  root: AnyNode,
): Effect | undefined {
  const i = tables.arenas.instanceOf(id);
  let found: Effect[] = [];
  walkWhile(root, (n) => {
    if (n.of !== "expr") return true;
    const e: Ref<Expr> = n.node;
    const receiver =
      e.kind === "call" && e.callee.kind === "member"
        ? i.types.get(e.callee.object)
        : undefined;
    const what = exprEffect(tables, receiver, e);
    if (what !== undefined)
      found.push({
        what: what!,
        at: { start: e.start, end: e.end },
        via: undefined,
      });
    return found.length === 0;
  });
  return found.shift();
}

// What an expression does that its arguments don't decide, given the type of a called method's
// receiver.
function exprEffect(
  tables: Ref<Tables>,
  receiver: Type | undefined,
  e: Ref<Expr>,
): string | undefined {
  const clock = tables.clocks.get(e);
  if (clock !== undefined)
    return message(
      clock === "Math.random" ? "memo.readsRandom" : "memo.readsClock",
      [],
    );
  if (
    tables.printCalls.has(e) ||
    tables.consoleCalls.has(e) ||
    tables.consoleGroups.has(e) ||
    tables.fileCalls.has(e) ||
    tables.syncFileCalls.has(e) ||
    tables.timerSets.has(e) ||
    tables.timerCalls.has(e) ||
    tables.dbgTexts.has(e)
  )
    return message("memo.doesIo", []);
  if (
    tables.jsCalls.has(e) ||
    tables.jsNews.has(e) ||
    tables.jsStatics.has(e) ||
    tables.jsEvaluations.has(e)
  )
    return message("memo.javascript", []);
  if (e.kind !== "call" || e.callee.kind !== "member") return undefined;
  const held = recOf(tables.typing, receiver);
  const r = held?.kind === "ref" ? recOf(tables.typing, held.to) : held;
  if (r?.kind === "interior" || r?.kind === "block")
    return message("memo.shares", [r.which]);
  return undefined;
}
