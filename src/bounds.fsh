// Index checks a `for` loop's condition proves, so codegen leaves them out: in
// `for (let i = 0; i < xs.length; i++) { ... xs[i] ... }` each `xs[i]` in the body reads below the
// length the condition has just read.
import type { LocalId } from "./arenas.fsh";
import type { Expr, Stmt } from "./parser.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import type { Hir } from "./hir.fsh";

type Locals = Hir;

// A counting loop's variable `i`, the array `xs` its condition compares it with, and the integer
// literal `i` starts at, if it starts at one.
export type Counting = {
  i: LocalId;
  xs: LocalId;
  name: string;
  from: bigint | undefined;
};

type Proof = { i: LocalId; xs: LocalId; ok: boolean; found: usize[] };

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
  return { i, xs, name: right.object.name, from };
}

// Whether a closure anywhere in `whole`, a function's body, names `name`: one naming a loop's
// array could change its length when the loop's body calls it.
export function captured(whole: Ref<Stmt[]>, name: string): boolean {
  let named = { name, found: false };
  for (const t of whole) captures({ of: "stmt", node: t }, false, named);
  return named.found;
}

// The ids of the `xs[i]` in `s`'s body its condition proves. They hold while `i` can't be
// negative and no closure can change `xs`, which the caller has seen to, and nothing in the body
// assigns `i` or lends it, nor reaches `xs` but to index it or read its length. A body with a
// closure proves nothing, as the closure may run once the loop has ended.
export function proven(
  s: Ref<Stmt>,
  locals: Ref<Locals>,
  loop: Ref<Counting>,
): usize[] {
  const none: usize[] = [];
  if (s.kind !== "for") return none;
  let proof: Proof = { i: loop.i, xs: loop.xs, ok: true, found: [] };
  for (const t of s.body) visit({ of: "stmt", node: t }, locals, proof);
  return proof.ok ? proof.found : none;
}

// Whether a closure under `n` names `named.name`, `inside` saying whether `n` is in one.
function captures(
  n: AnyNode,
  inside: boolean,
  named: Mut<{ name: string; found: boolean }>,
): void {
  if (named.found) return;
  let within = inside;
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "function" || e.kind === "arrow" || e.kind === "class")
      within = true;
    if (within && e.kind === "ident" && e.name === named.name) {
      named.found = true;
      return;
    }
  }
  forEachChild(n, (c) => captures(c, within, named));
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
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "function" || e.kind === "arrow" || e.kind === "class") {
      proof.ok = false;
      return;
    }
    if (e.kind === "ident") {
      if (isLocal(e, locals, proof.xs) || isLocal(e, locals, proof.i))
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
