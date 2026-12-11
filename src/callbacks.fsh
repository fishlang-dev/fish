// Which of a function's parameters take a closure its body does nothing with but call, and the
// closure a call through one runs. Instances of a function that differ only in such closures are
// one function to codegen and one check to the checker, so both decide it here.
import {
  bodyOf,
  type Arenas,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import { walk, walkWhile, type AnyNode } from "./nodes.fsh";
import type { Expr, Param } from "./parser.fsh";
import { type Typing } from "./typing.fsh";

// The parameters of a plain function holding a closure that its body only calls, or hands on
// to the same function at the same place; one read anywhere else, a nested function's included,
// is used some other way.
export function callbacksOnlyCalled(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  i: InstanceId,
): Set<usize> {
  const b = bodyOf(arenas, arenas.instanceOf(i));
  let at = new Set<usize>();
  if (
    b.self !== undefined ||
    b.closure !== undefined ||
    b.generator === true ||
    b.async === true ||
    b.foreign === true ||
    b.rust !== undefined ||
    b.js !== undefined ||
    b.exported === true ||
    b.comptime !== undefined ||
    arenas.instanceOf(i).symbol === "main"
  )
    return at;
  if (b.params.some((p) => p.comptime || p.rest)) return at;
  let kAt: usize = 0;
  for (const p of b.params) {
    const k = kAt;
    kAt++;
    if (p.pattern.kind !== "ident" || p.optional || p.default !== undefined)
      continue;
    const get2 = arenas.instanceOf(i).locals.get(p)!;
    const part = arenas.localOf(get2).type;
    if (typing.kindOf(part) !== "closure") continue;
    const name = p.pattern.name;
    // A name is the parameter only where the check bound it there; an unbound one counts as some
    // other use, so a name the check didn't see never makes a closure look only called.
    const isIt = (e: Ref<Expr>): boolean =>
      arenas.instanceOf(i).locals.get(e) === get2;
    let uses = 0;
    let calls = 0;
    // A generic function value runs another instance for each type it is called with.
    let runs = new Set<InstanceId>();
    // A nested arrow is checked as a closure of its own, which uses the parameter by capturing it.
    for (const st of b.body) {
      walkWhile({ of: "stmt", node: st }, (n) => {
        if (
          n.of === "objectProp" &&
          n.node.kind === "shorthand" &&
          n.node.name === name
        ) {
          const l = arenas.instanceOf(i).locals.get(n.node);
          if (l === undefined || l === get2) uses++;
        }
        if (n.of === "stmt" && n.node.kind === "function") {
          if (holdsName(n, name)) uses++;
          return false;
        }
        if (n.of !== "expr") return true;
        const e = n.node;
        if (e.kind === "ident" && e.name === name) {
          const l = arenas.instanceOf(i).locals.get(e);
          if (l === undefined || l === get2) uses++;
        }
        if (e.kind === "arrow" || e.kind === "function") {
          const inner = arenas.instanceOf(i).calls.get(e);
          if (
            inner !== undefined
              ? captures(arenas, inner, get2)
              : holdsName(n, name)
          )
            uses++;
          return false;
        }
        if (e.kind === "call") {
          const target = arenas.instanceOf(i).calls.get(e);
          const spread = e.args.some((a) => a.kind === "spread");
          if (isIt(e.callee) && !spread) {
            calls++;
            if (target !== undefined) runs.add(target);
          }
          let j: usize = 0;
          for (const a of e.args) {
            if (
              isIt(a) &&
              j === (k as usize) &&
              !spread &&
              target !== undefined &&
              sameFunction(arenas, target, i)
            )
              calls++;
            j++;
          }
        }
        return true;
      });
    }
    // A call through the pair passes an environment and builds no frame, so it can only run a
    // plain closure: a generic function value's instance takes no environment.
    const plain = [...runs].every((r) => {
      const called = bodyOf(arenas, arenas.instanceOf(r));
      return (
        called.closure !== undefined &&
        called.async !== true &&
        called.generator !== true
      );
    });
    if (uses > 0 && uses === calls && runs.size <= 1 && plain)
      at.add(k as usize);
  }
  return at;
}

export function sameFunction(
  arenas: Ref<Arenas>,
  a: InstanceId,
  b: InstanceId,
): boolean {
  const x = bodyOf(arenas, arenas.instanceOf(a));
  const y = bodyOf(arenas, arenas.instanceOf(b));
  return x.name === y.name && x.start === y.start;
}

// Whether the closure `c` captures the binding `of` of the body it is written in.
function captures(arenas: Ref<Arenas>, c: InstanceId, of: LocalId): boolean {
  const held = arenas.instanceOf(c).captures;
  if (held === undefined) return false;
  for (const from of held.values())
    if (from !== "this" && from === of) return true;
  return false;
}

// Whether `name` is read anywhere under `n`, for code whose bindings this body's check doesn't hold.
function holdsName(n: AnyNode, name: string): boolean {
  let found = false;
  walk(n, (m) => {
    if (m.of === "expr" && m.node.kind === "ident" && m.node.name === name)
      found = true;
    if (
      m.of === "objectProp" &&
      m.node.kind === "shorthand" &&
      m.node.name === name
    )
      found = true;
  });
  return found;
}

// The closure's body a call of the parameter `p` runs, in `i`.
export function calledThrough(
  arenas: Ref<Arenas>,
  i: InstanceId,
  p: Ref<Param>,
): InstanceId | undefined {
  let found: InstanceId | undefined = undefined;
  const param = arenas.instanceOf(i).locals.get(p);
  if (param === undefined) return undefined;
  const body2 = bodyOf(arenas, arenas.instanceOf(i)).body;
  for (const st of body2) {
    walkWhile({ of: "stmt", node: st }, (n) => {
      if (found !== undefined) return false;
      if (
        n.of === "expr" &&
        n.node.kind === "call" &&
        arenas.instanceOf(i).locals.get(n.node.callee) === param
      ) {
        const target = arenas.instanceOf(i).calls.get(n.node);
        if (target !== undefined) found = target;
      }
      return true;
    });
  }
  return found;
}
