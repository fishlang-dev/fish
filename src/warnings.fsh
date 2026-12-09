import { bodyOf, type Arenas, type InstanceId, type LocalId, type Instance, type Body } from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import type { Type } from "./typing.fsh";
import { cancelHazards } from "./cancels.fsh";
import { CompileError } from "./diag.fsh";
import { isTrue } from "./flow.fsh";
import { walk, type AnyNode, type NodeSet } from "./nodes.fsh";
import { nodeIdOf } from "./walk.fsh";
import type { Declarator, Expr, ObjectProp, Param, Pattern, Span, Stmt } from "./parser.fsh";
import { stdModuleAt, textAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";

// What the compiler reports without failing the build: variables and parameters nothing reads,
// statements control can never reach, calls that block an async function's thread, and state an
// await's cancellation could leave half-changed.

// Marks every node of a tree a macro made as `generated`, which no warning points into: their
// author can't change them.
export function markGenerated(generated: Mut<Tables["generated"]>, root: AnyNode) {
  walk(root, (n) => {
    const id = nodeIdOf(n);
    if (id >= 0) generated.add({ id: id as usize });
  });
}

// The warnings for a checked program, in source order. `required` says whether a body's parameters
// are a signature's to decide, as an export's, an override's or an interface method's are.
// `declarations` are the `let` statements and parameters that declare a name, as the checker met
// them; every other node an instance's `locals` holds is a use of one. `broken`, `continued` and
// `exhaustive` are the checker's: the targets a `break` leaves, the loops a `continue` repeats and
// the switches whose cases cover what they test.
export function warnings(tables: Ref<Tables>, compiled: Ref<InstanceId[]>, required: (b: Ref<Body>) => boolean, signed: (b: Ref<Body>) => boolean, mustUse: (t: Type) => string | undefined, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>): CompileError[] {
  let used = new Set<LocalId>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    for (const at of i.locals.ids()) if (!tables.declarations.has(at)) used.add(i.locals.getById(at)!);
    if (i.captures !== undefined) for (const from of i.captures.values()) if (from !== "this") used.add(from);
    if (i.envs !== undefined) for (const e of i.envs.values()) for (const l of e.env) used.add(l);
    if (i.made !== undefined) {
      const lists = [...i.made.values()];
      for (const list of lists) for (const e of list) for (const l of e.env) used.add(l);
    }
  }
  // By where the name is written, since a generic body's instances, and a body checked again,
  // each declare it anew: it is unused only when no declaration of it is used.
  let found = new Map<usize, { name: string; what: string; used: boolean }>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (inStd(tables, b.start) || tables.generated.has(b)) continue;
    for (const [node, lid] of i.locals) {
      if (!tables.declarations.has(node.id)) continue;
      const l = tables.arenas.localOf(lid);
      // A `using` binding holds its value to the end of its scope, which is its use.
      if (l.using === true) continue;
      // A parameter with a default is bound by the body's first statements, under its name.
      const param = l.param || tables.prologues.hasId(node.id);
      if (param && required(b)) continue;
      const at = l.param ? paramPattern(node) : variable(node);
      if (at === undefined || at.kind !== "ident" || tables.generated.has(at) || tables.generated.hasId(node.id) || !warnable(at.name)) continue;
      const what = param ? "parameter" : "variable";
      const seen = found.get(at.start);
      let entry = seen !== undefined ? seen : { name: at.name, what, used: false };
      entry.used = entry.used || used.has(lid);
      found.set(at.start, entry);
    }
  }
  let unreachable = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (!inStd(tables, b.start) && !tables.generated.has(b)) unreachableIn(tables, b.body, i, broken, continued, exhaustive, unreachable);
  }
  let all: CompileError[] = [];
  for (const [start, e] of found) if (!e.used) all.push(new CompileError("W0001", `unused ${e.what} '${e.name}'; if it's intentional, name it '_${e.name}'`, start, start + e.name.length));
  all = all.concat([...unreachable.values()]);
  all = all.concat(blockingCalls(tables, compiled));
  all = all.concat(deprecatedCalls(tables, compiled));
  all = all.concat(unusedThrows(tables, compiled, signed));
  all = all.concat(unusedResults(tables, compiled, mustUse));
  all = all.concat(rustBorrows(tables, compiled));
  all = all.concat(cancelHazards(tables, compiled));
  all.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  return all;
}

// A name `_` starts is meant to go unused, as in Rust and TypeScript; one that isn't an
// identifier is a variable the compiler made.
function warnable(name: string): boolean {
  return /^[A-Za-z$][\w$]*$/.test(name) && name !== "this";
}

// The pattern a parameter declares: of the nodes a name is declared by, only a parameter has no kind.
function paramPattern(node: Ref<Expr | Stmt | Param | ObjectProp>): Ref<Pattern> | undefined {
  return "kind" in node ? undefined : node.pattern;
}

// The name a `let` declares. A nested function is a `const` of the arrow it became, spanning the
// whole function, and is no variable.
function variable(s: Ref<Expr | Stmt | Param | ObjectProp>): Ref<Pattern> | undefined {
  if (!("kind" in s) || s.kind !== "let") return undefined;
  const d: Ref<Declarator> = s.declarations[0]!;
  if (d.init !== undefined && d.init.kind === "arrow" && d.init.start === d.target.start) return undefined;
  return d.target;
}

// Reports the first statement after one control never passes, once per such run, in these
// statements and the blocks inside them.
function unreachableIn(tables: Ref<Tables>, stmts: Ref<Stmt[]>, i: Ref<Instance>, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>, out: Mut<Map<usize, CompileError>>) {
  for (let k: usize = 0; k < stmts.length; k++) {
    const s: Ref<Stmt> = stmts[k]!;
    unreachableInBlocks(tables, s, i, broken, continued, exhaustive, out);
    const why = leaves(tables.arenas, s, i, broken, continued, exhaustive);
    if (why === undefined) continue;
    for (let j = k + 1; j < stmts.length; j++) {
      const x: Ref<Stmt> = stmts[j]!;
      if (HOISTED.has(x.kind) || (x.kind === "let" && variable(x) === undefined) || tables.generated.has(x)) continue;
      if (x.start < STD_BASE) out.set(x.start, new CompileError("W0002", `unreachable code after ${why}`, x.start, x.end));
      break;
    }
    return;
  }
}

// Declarations that stand anywhere in their block, as TypeScript's hoisting allows.
const HOISTED = new Set(["empty", "function", "typeAlias", "interface", "class", "enum", "declare"]);

// What leaves a statement for good: a jump, a call typed `never`, or a compound statement every
// path of which leaves, as `alwaysReturns` in flow.fsh decides but with `break` and `continue`
// leaving too, since neither falls through to the next statement. A `break` of the statement
// itself, as of a loop or a labeled block, lets control reach what follows.
function leaves(arenas: Ref<Arenas>, s: Ref<Stmt>, i: Ref<Instance>, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>): string | undefined {
  switch (s.kind) {
    case "return":
    case "throw":
    case "break":
    case "continue":
      return `'${s.kind}'`;
    case "expr": {
      if (s.expr.kind !== "call") return undefined;
      const t = i.types.get(s.expr);
      const callee = arenas.instanceOf(i.calls.get(s.expr));
      const returns = t !== undefined ? t : callee !== undefined ? callee.returns : undefined;
      return returns === "never" ? "a call that never returns" : undefined;
    }
    case "if":
      if (s.else === undefined) return undefined;
      return listLeaves(arenas, s.then, i, broken, continued, exhaustive) !== undefined && listLeaves(arenas, s.else, i, broken, continued, exhaustive) !== undefined ? "an 'if' whose branches all leave" : undefined;
    case "block":
    case "unsafe":
      return listLeaves(arenas, s.body, i, broken, continued, exhaustive);
    case "labeled":
      return broken.has(s) ? undefined : leaves(arenas, s.body, i, broken, continued, exhaustive);
    case "try": {
      const block = listLeaves(arenas, s.block, i, broken, continued, exhaustive) !== undefined && (s.handler === undefined || listLeaves(arenas, s.handler, i, broken, continued, exhaustive) !== undefined);
      return block || (s.finalizer !== undefined && listLeaves(arenas, s.finalizer, i, broken, continued, exhaustive) !== undefined) ? "a 'try' every path of which leaves" : undefined;
    }
    case "while":
      return isTrue(s.cond) && !broken.has(s) ? LOOP : undefined;
    case "for":
      return (s.test === undefined || isTrue(s.test)) && !broken.has(s) ? LOOP : undefined;
    case "doWhile":
      // A `continue` skips the rest of the body to test the condition.
      return !broken.has(s) && (isTrue(s.cond) || (listLeaves(arenas, s.body, i, broken, continued, exhaustive) !== undefined && !continued.has(s))) ? LOOP : undefined;
    case "switch":
      // Every case falls through to the last body, so it decides, provided some case runs.
      if (s.cases.length === 0 || broken.has(s) || !(s.cases.some((c) => c.test === undefined) || exhaustive.has(s))) return undefined;
      return listLeaves(arenas, s.cases[s.cases.length - 1]!.body, i, broken, continued, exhaustive) !== undefined ? "a 'switch' whose cases all leave" : undefined;
    default:
      return undefined;
  }
}

const LOOP = "a loop nothing breaks out of";

// What leaves the first statement of these that leaves, after which the rest can't run.
function listLeaves(arenas: Ref<Arenas>, stmts: Ref<Stmt[]>, i: Ref<Instance>, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>): string | undefined {
  for (const s of stmts) {
    const why = leaves(arenas, s, i, broken, continued, exhaustive);
    if (why !== undefined) return why;
  }
  return undefined;
}

// Reports unreachable code in the statement lists directly inside a statement.
function unreachableInBlocks(tables: Ref<Tables>, s: Ref<Stmt>, i: Ref<Instance>, broken: Ref<NodeSet<Stmt>>, continued: Ref<NodeSet<Stmt>>, exhaustive: Ref<NodeSet<Stmt>>, out: Mut<Map<usize, CompileError>>): void {
  switch (s.kind) {
    case "if":
      unreachableIn(tables, s.then, i, broken, continued, exhaustive, out);
      if (s.else !== undefined) unreachableIn(tables, s.else, i, broken, continued, exhaustive, out);
      return;
    case "block":
    case "unsafe":
    case "comptime":
    case "while":
    case "doWhile":
    case "for":
    case "forOf":
    case "forIn":
      unreachableIn(tables, s.body, i, broken, continued, exhaustive, out);
      return;
    case "labeled":
      unreachableInBlocks(tables, s.body, i, broken, continued, exhaustive, out);
      return;
    case "try":
      unreachableIn(tables, s.block, i, broken, continued, exhaustive, out);
      if (s.handler !== undefined) unreachableIn(tables, s.handler, i, broken, continued, exhaustive, out);
      if (s.finalizer !== undefined) unreachableIn(tables, s.finalizer, i, broken, continued, exhaustive, out);
      return;
    case "switch":
      for (const c of s.cases) unreachableIn(tables, c.body, i, broken, continued, exhaustive, out);
      return;
    default:
      return;
  }
}

// Each call a user's async function or async arrow makes that blocks the thread it runs on, by
// where the call is written: of a function `@blocking` marks, or of sync functions that reach one.
// An async `main`'s own calls of a marked function are left out.
function blockingCalls(tables: Ref<Tables>, compiled: Ref<InstanceId[]>): CompileError[] {
  // Each instance's chain of calls to a blocking function; empty for none, and while being found.
  let chains = new Map<InstanceId, string[]>();
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
    if (b.async !== true || inStd(tables, b.start) || tables.generated.has(b) || tables.blockingTasks.has(b.start)) continue;
    // A program's async `main` blocks nothing else by calling a blocking function itself, as it
    // starts before any other task; what it calls that blocks still warns.
    const entry = b.name === "main" && b.closure === undefined && b.owner === undefined;
    blockingIn(tables, id, entry, chains, out);
  }
  return [...out.values()];
}

// The blocking calls an async body makes, and those of the sync closures written in it.
function blockingIn(tables: Ref<Tables>, id: InstanceId, entry: boolean, chains: Mut<Map<InstanceId, string[]>>, out: Mut<Map<usize, CompileError>>): void {
  const i = tables.arenas.instanceOf(id);
  for (const at of i.calls.ids()) {
    const callee = i.calls.getById(at)!;
    // A closure written here is looked into on its own, at its calls.
    const c = bodyOf(tables.arenas, tables.arenas.instanceOf(callee)).closure;
    if (c !== undefined && c.parent === id) continue;
    let chain = chainOf(tables, callee, chains);
    const span = i.calls.spanById(at);
    if (chain.length === 0 || (entry && chain.length === 1) || span === undefined || inStd(tables, span.start) || tables.generated.hasId(at)) continue;
    // Named as written: std may run a call by another name, as `readFileSync(p, "utf8")` runs
    // `readFileSyncText`.
    const written = /^[\w$.]+(?=\s*(<.*>)?\s*\()/.exec(textAt(tables.files, span));
    if (written !== null) chain[0] = written[0];
    out.set(span.start, new CompileError("W0004", blockingMessage(chain), span.start, span.end));
  }
  for (const c of inlineClosures(tables, id)) blockingIn(tables, c, entry, chains, out);
}

// The calls by which running an instance reaches a blocking function, from its own name to that
// function's. Empty when it reaches none, and for an async function or a generator, whose call
// only makes a future or a generator.
function chainOf(tables: Ref<Tables>, id: InstanceId, chains: Mut<Map<InstanceId, string[]>>): string[] {
  const known = chains.get(id);
  if (known !== undefined) return [...known];
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
  if (b.blocking === true) {
    chains.set(id, [b.name]);
    return [b.name];
  }
  chains.set(id, []);
  if (b.async === true || b.generator === true || tables.blockingTasks.has(b.start)) return [];
  // std marks what of its own blocks: a sync std function that isn't marked, like 'Bun.spawn'
  // looking a command up on PATH, blocks only as briefly as any call does. Its overload
  // signatures, lowered to functions named with a space, are looked through to the implementation.
  if (inStd(tables, b.start) && !b.name.includes(" ")) return [];
  const i = tables.arenas.instanceOf(id);
  let found: string[] = [];
  for (const at of i.calls.ids()) {
    if (found.length === 0) found = chainOf(tables, i.calls.getById(at)!, chains);
  }
  for (const c of inlineClosures(tables, id)) {
    if (found.length === 0) found = chainOf(tables, c, chains);
  }
  // A closure is named for the function it is written in, which the chain already names, and an
  // overload signature lowered to a function of its own, by a name with a space, for its
  // implementation.
  if (found.length > 0 && b.closure === undefined && !b.name.includes(" ")) found.unshift(b.name);
  chains.set(id, [...found]);
  return found;
}

// The sync closures written directly in a body, which run on its thread unless `spawnBlocking`
// runs them.
function inlineClosures(tables: Ref<Tables>, id: InstanceId): InstanceId[] {
  let out: InstanceId[] = [];
  const i = tables.arenas.instanceOf(id);
  if (i.inner === undefined) return out;
  for (const c of i.inner) {
    const x = tables.arenas.instanceOf(c);
    const b = bodyOf(tables.arenas, x);
    if (x.retired === true || b.closure === undefined || b.closure.parent !== id) continue;
    if (b.async !== true && b.generator !== true && !tables.blockingTasks.has(b.start)) out.push(c);
  }
  return out;
}

// Each call, `new`, accessor read and setter write of a function, method, constructor or accessor
// a JSDoc `@deprecated` tag marks, by where it is written, outside std and what macros made.
function deprecatedCalls(tables: Ref<Tables>, compiled: Ref<InstanceId[]>): CompileError[] {
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    for (const at of i.calls.ids()) {
      const span = i.calls.spanById(at);
      if (span !== undefined && !tables.generated.hasId(at)) deprecatedUse(tables, i.calls.getById(at)!, span, out);
    }
    for (const [e, callee] of i.setters) {
      const written: Ref<Expr> = e;
      if (!tables.generated.has(written)) deprecatedUse(tables, callee, { start: written.start, end: written.end }, out);
    }
  }
  return [...out.values()];
}

// Refuses the first call, `new`, accessor read or setter write of an `@unstable` declaration from
// a package other than the one declaring it, std's included, unless the using package enables the
// feature in its fish.toml. std's own uses, and what macros made, are std's and the macro's.
/** @throws {CompileError} */
export function refuseUnstable(tables: Ref<Tables>, compiled: Ref<InstanceId[]>): void {
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    for (const at of i.calls.ids()) {
      const span = i.calls.spanById(at);
      if (span !== undefined && !tables.generated.hasId(at)) unstableUse(tables, i.calls.getById(at)!, span);
    }
    for (const [e, callee] of i.setters) {
      const written: Ref<Expr> = e;
      if (!tables.generated.has(written)) unstableUse(tables, callee, { start: written.start, end: written.end });
    }
  }
}

/** @throws {CompileError} */
function unstableUse(tables: Ref<Tables>, callee: InstanceId, at: Span): void {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
  if (b.unstable === undefined || inStd(tables, at.start)) return;
  const user = tables.files.findLast((f) => at.start >= f.base);
  const owner = inStd(tables, b.start) ? undefined : tables.files.findLast((f) => b.start >= f.base);
  if (user === undefined || (owner !== undefined && owner!.pkg === user!.pkg)) return;
  const { name, feature, note } = b.unstable;
  if (user!.unstable !== undefined && user!.unstable!.includes(feature)) return;
  throw new CompileError("E0912", `'${name}' is unstable${note !== "" ? `: ${note}` : ""}; to use it, enable its feature in fish.toml with unstable = ["${feature}"] under [package]`, at.start, at.end, { message: `'${name}' is marked unstable here`, start: b.start, end: b.end });
}

function deprecatedUse(tables: Ref<Tables>, callee: InstanceId, at: Span, out: Mut<Map<usize, CompileError>>): void {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
  if (b.deprecated === undefined || inStd(tables, at.start)) return;
  const { name, note } = b.deprecated;
  const message = `'${name}' is deprecated${note !== "" ? `: ${note}` : ""}`;
  out.set(at.start, new CompileError("W0006", message, at.start, at.end, { message: `'${name}' is marked deprecated here`, start: b.start, end: b.end }));
}

// Each `throws` clause, or JSDoc `@throws` tag, of a function no instance of which raises an error
// to its caller. One `signed` says others must match keeps its clause: an export's, an interface
// method's, an override's and an overridden method's, as Java's IDEs leave those alone.
function unusedThrows(tables: Ref<Tables>, compiled: Ref<InstanceId[]>, signed: (b: Ref<Body>) => boolean): CompileError[] {
  // By where the clause is written, since a generic body's instances and a class's copies share it.
  let found = new Map<usize, { name: string; at: Span; doc: boolean; raises: boolean }>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (b.throws === undefined || inStd(tables, b.start) || tables.generated.has(b)) continue;
    if (b.foreign === true || b.js !== undefined || b.rust !== undefined || b.comptime !== undefined || b.abstract === true || b.signature === true) continue;
    if ((b.closure !== undefined && b.closure!.made === true) || signed(b)) continue;
    const [start, end] = [b.throws!.start, b.throws!.end];
    const seen = found.get(start);
    const name = b.closure !== undefined && b.closure!.self === undefined ? "this closure" : `'${b.name}'`;
    let entry = seen !== undefined ? seen : { name, at: { start, end }, doc: start < b.start, raises: false };
    entry.raises = entry.raises || i.raises.size > 0;
    found.set(start, entry);
  }
  let out: CompileError[] = [];
  for (const e of found.values()) {
    if (e.raises) continue;
    const fix = e.doc ? "remove the '@throws' tag" : "remove the 'throws' clause";
    out.push(new CompileError("W0007", `${e.name} declares that it throws, but nothing in it can throw; ${fix}`, e.at.start, e.at.end));
  }
  return out;
}

// Each expression statement whose call, `new` or awaited call gives what `@mustUse` marks, as a
// function, method or class, and drops it. `void` before it drops it on purpose, as in TypeScript.
function unusedResults(tables: Ref<Tables>, compiled: Ref<InstanceId[]>, mustUse: (t: Type) => string | undefined): CompileError[] {
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (inStd(tables, b.start) || tables.generated.has(b)) continue;
    walk({ of: "stmts", node: b.body }, (n) => {
      if (n.of !== "stmt" || n.node.kind !== "expr" || tables.discarded.has(n.node) || tables.generated.has(n.node)) return;
      const awaited = n.node.expr.kind === "unary" && n.node.expr.op === "await";
      const e: Ref<Expr> = n.node.expr.kind === "unary" && n.node.expr.op === "await" ? n.node.expr.operand : n.node.expr;
      if (e.kind !== "call" && e.kind !== "new") return;
      // A closure's calls are its own instance's, looked into on their own.
      const callee = tables.arenas.instanceOf(i.calls.get(e));
      if (callee === undefined) return;
      const called = bodyOf(tables.arenas, callee);
      const gives = awaited ? callee.returns : i.types.get(e) ?? callee.returns;
      const typeNote = mustUse(gives);
      const note = called.mustUse ?? typeNote;
      if (note === undefined) return;
      const what = called.mustUse !== undefined ? `the result of '${called.name}'` : e.kind === "new" ? `this new '${tables.typing.show(gives)}'` : `the '${tables.typing.show(gives)}' '${called.name}' gives`;
      out.set(e.start, new CompileError("W0008", `${what} is dropped, but '@mustUse' says to use it${note !== "" ? `: ${note}` : ""}; use it, or write 'void' before the call to drop it on purpose`, e.start, e.end));
    });
  }
  return [...out.values()];
}

// A parameter typed like Rust's `&T`: TypeScript reads the leading '&' as an intersection of one
// type, so the parameter takes its argument owned, which shows only at the caller's next use.
function rustBorrows(tables: Ref<Tables>, compiled: Ref<InstanceId[]>): CompileError[] {
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
    if (inStd(tables, b.start) || tables.generated.has(b)) continue;
    for (const p of b.params) {
      if (p.type === undefined || out.has(p.type.start)) continue;
      const before = textAt(tables.files, { start: p.pattern.end, end: p.type.start });
      if (!before.trimEnd().endsWith("&")) continue;
      const amp = p.pattern.end + (before.lastIndexOf("&") as usize);
      const written = textAt(tables.files, { start: p.type.start, end: p.type.end });
      out.set(p.type.start, new CompileError("W0011", `'&${written}' is an intersection of one type, so this parameter takes '${written}' owned; to borrow it, write 'Ref<${written}>', or 'Mut<${written}>' for Rust's '&mut'`, amp, p.type.end));
    }
  }
  return [...out.values()];
}

// Whether an offset is in std: its prelude, or one of its modules.
function inStd(tables: Ref<Tables>, offset: usize): boolean {
  return offset >= STD_BASE || stdModuleAt(tables.files, offset) !== undefined;
}

function blockingMessage(chain: Ref<string[]>): string {
  const called = chain[0]!;
  const fix = "call it inside 'spawnBlocking(() => ...)' to run it on the blocking pool";
  if (chain.length === 1) return `'${called}' blocks the thread this async function runs on; ${fix}`;
  return `'${called}' blocks the thread this async function runs on, by calling '${chain[chain.length - 1]!}' (${chain.join(" -> ")}); ${fix}`;
}
