// Index checks a `for` loop's condition proves, so codegen leaves them out: in
// `for (let i = 0; i < xs.length; i++) { ... xs[i] ... }` each `xs[i]` in the body reads below the
// length the condition has just read.
import type { Arenas, InstanceId, LocalId } from "./arenas.fsh";
import type { Expr, Stmt } from "./parser.fsh";
import { forEachChild, nodeIdOf, type AnyNode } from "./nodes.fsh";
import type { Hir } from "./hir.fsh";

type Locals = Hir;

// A counting loop's variable `i`, the array `xs` its condition compares it with, and the integer
// literal `i` starts at, if it starts at one.
export type Counting = {
  i: LocalId;
  xs: LocalId;
  from: bigint | undefined;
};

type Proof = {
  i: LocalId;
  xs: LocalId;
  lent: Set<usize>;
  ok: boolean;
  found: usize[];
};

function isLocal(e: Ref<Expr>, locals: Ref<Locals>, id: LocalId): boolean {
  return e.kind === "ident" && locals.localOf(e.id) === id;
}

// The shape `for (let i = ...; i < xs.length; i++)` or `i += 1`, or undefined for any other loop.
export function counting(
  s: Ref<Stmt>,
  locals: Ref<Locals>,
): Counting | undefined {
  if (
    s.kind !== "for" ||
    s.init === undefined ||
    s.test === undefined ||
    s.update === undefined
  )
    return undefined;
  const init: Ref<Stmt> = s.init!;
  if (
    init.kind !== "let" ||
    init.keyword !== "let" ||
    init.declarations.length !== 1 ||
    init.declarations[0]!.target.kind !== "ident"
  )
    return undefined;
  const i = locals.localOf(init.id);
  const test: Ref<Expr> = s.test!;
  if (
    i === undefined ||
    test.kind !== "binary" ||
    test.op !== "<" ||
    !isLocal(test.left, locals, i)
  )
    return undefined;
  const right: Ref<Expr> = test.right;
  if (
    right.kind !== "member" ||
    right.name !== "length" ||
    right.optional ||
    right.object.kind !== "ident"
  )
    return undefined;
  const xs = locals.localOf(right.object.id);
  const update: Ref<Expr> = s.update!;
  const counts =
    (update.kind === "update" &&
      update.op === "++" &&
      isLocal(update.operand, locals, i)) ||
    (update.kind === "assign" &&
      update.op === "+=" &&
      isLocal(update.target, locals, i) &&
      update.value.kind === "int" &&
      update.value.value === 1n);
  if (xs === undefined || xs === i || !counts) return undefined;
  const start: Ref<Expr | undefined> = init.declarations[0]!.init;
  const from =
    start !== undefined && start.kind === "int" ? start.value : undefined;
  return { i, xs, from };
}

// Whether a closure made in the body of the instance `at` captures `xs`: one capturing a loop's
// array could change its length when the loop's body calls it. Read from what the check recorded,
// as codegen takes the body's statements out of the arena while it lowers them.
export function captured(
  arenas: Ref<Arenas>,
  at: InstanceId,
  xs: LocalId,
): boolean {
  const inner = arenas.instanceOf(at).inner === undefined ? undefined : arenas.instanceOf(at).inner.clone();
  if (inner === undefined) return false;
  for (const c of inner) {
    const held = arenas.instanceOf(c).captures === undefined ? undefined : arenas.instanceOf(c).captures.clone();
    if (held === undefined) continue;
    for (const from of held.values())
      if (from !== "this" && from === xs) return true;
  }
  return false;
}

// The ids of the expressions in the instance `at` that lend `xs` to a nested function capturing it,
// which they do without naming it: a call or use of one by name, and a call one makes of itself.
export function lending(
  arenas: Ref<Arenas>,
  at: InstanceId,
  xs: LocalId,
): Set<usize> {
  const instance = arenas.instanceOf(at);
  let found = new Set<usize>();
  if (instance.envs !== undefined)
    for (const id of instance.envs!.ids())
      if (instance.envs!.getById(id)!.env.includes(xs)) found.add(id);
  if (instance.captures !== undefined && instance.captures!.has(xs))
    for (const id of instance.calls.ids())
      if (instance.calls.getById(id) === at) found.add(id);
  return found;
}

// The ids of the `xs[i]` in `s`'s body its condition proves. They hold while `i` can't be
// negative and no closure can change `xs`, which the caller has seen to, and nothing in the body
// assigns `i` or lends it, nor reaches `xs` but to index it or read its length. A body with a
// closure proves nothing, as the closure may run once the loop has ended, and neither does one
// holding any of `lent`, the expressions `lending` gave.
export function proven(
  s: Ref<Stmt>,
  locals: Ref<Locals>,
  loop: Ref<Counting>,
  lent: Set<usize>,
): usize[] {
  const none: usize[] = [];
  if (s.kind !== "for") return none;
  let proof: Proof = {
    i: loop.i,
    xs: loop.xs,
    lent,
    ok: true,
    found: [],
  };
  for (const t of s.body) visit({ of: "stmt", node: t }, locals, proof);
  return proof.ok ? proof.found : none;
}

// `i` read as an operand or an index, which can't lend it.
function readsCounter(
  e: Ref<Expr>,
  locals: Ref<Locals>,
  proof: Ref<Proof>,
): boolean {
  return isLocal(e, locals, proof.i);
}

function visit(n: AnyNode, locals: Ref<Locals>, proof: Mut<Proof>): void {
  if (!proof.ok) return;
  // Any kind of node can name the array or the counter, as a shorthand property does. The uses
  // that change neither are passed over below, before they are visited.
  const id = nodeIdOf(n);
  const named = id > 0 ? locals.localOf(id as usize) : undefined;
  if (named !== undefined && (named === proof.xs || named === proof.i)) {
    proof.ok = false;
    return;
  }
  if (n.of === "expr") {
    const e = n.node;
    if (
      e.kind === "function" ||
      e.kind === "arrow" ||
      e.kind === "class" ||
      proof.lent.has(e.id)
    ) {
      proof.ok = false;
      return;
    }
    if (
      e.kind === "member" &&
      e.name === "length" &&
      isLocal(e.object, locals, proof.xs)
    )
      return;
    if (e.kind === "index") {
      if (readsCounter(e.index, locals, proof)) {
        if (isLocal(e.object, locals, proof.xs) && !e.optional)
          proof.found.push(e.id);
        else visit({ of: "expr", node: e.object }, locals, proof);
        return;
      }
      if (isLocal(e.object, locals, proof.xs)) {
        visit({ of: "expr", node: e.index }, locals, proof);
        return;
      }
    }
    if (e.kind === "binary") {
      if (!readsCounter(e.left, locals, proof))
        visit({ of: "expr", node: e.left }, locals, proof);
      if (!readsCounter(e.right, locals, proof))
        visit({ of: "expr", node: e.right }, locals, proof);
      return;
    }
  }
  forEachChild(n, (c) => visit(c, locals, proof));
}
