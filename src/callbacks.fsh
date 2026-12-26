// Which of a function's parameters take a closure its body does nothing with but call, and the
// closure a call through one runs. Instances of a function that differ only in such closures are
// one function to codegen and one check to the checker, so both decide it here.
import {
  bodyOf,
  statementsOf,
  type Arenas,
  type InstanceId,
  type LocalId,
  sameFunction,
} from "./arenas.fsh";
import { walk, walkWhile, type AnyNode } from "./nodes.fsh";
import type { Expr, Param } from "./parser.fsh";
import { type Typing } from "./typing.fsh";

// What a closure parameter's uses in one instance come to: whether each is a call of it or a
// hand-over to a plain function, and the instances it is handed to with the place each takes it.
export type Uses = { ok: boolean; to: [InstanceId, usize][] };

// What `callbacksOnlyCalled` found: the parameters, the instances each is handed to, and whether
// an instance it needed wasn't ready to read, so the answer may grow once it is.
export type OnlyCalled = {
  at: Set<usize>;
  to: Map<usize, InstanceId[]>;
  waiting: boolean;
};

// The parameters of a plain function holding a closure that its body only calls, or hands on to
// a plain function that does the same with it, itself included; one read anywhere else, a nested
// function's included, is used some other way. `ready` says which instances' tables are complete;
// `known` keeps the answers settled, by instance and place, for a caller asking about many.
export function callbacksOnlyCalled(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  i: InstanceId,
  ready: (j: InstanceId) => boolean,
  known: Mut<Map<string, Uses>>,
): OnlyCalled {
  let found = new Map<string, Uses>();
  let waiting = false;
  let todo: [InstanceId, usize][] = [];
  if (plainFunction(arenas, i))
    for (
      let k: usize = 0;
      k < bodyOf(arenas, arenas.instanceOf(i)).params.length;
      k++
    )
      todo.push([i, k]);
  while (todo.length > 0) {
    const [t, j] = todo.pop()!;
    const key = `${t}:${j}`;
    if (found.has(key) || known.has(key)) continue;
    let uses: Uses = { ok: false, to: [] };
    if (!ready(t)) waiting = true;
    else uses = usesOf(arenas, typing, t, j);
    for (const [u, m] of uses.to) todo.push([u, m]);
    found.set(key, uses);
  }
  // A closure handed to a place that uses it some other way is used that way too.
  let failed = new Set<string>();
  for (const [key, uses] of found) if (!uses.ok) failed.add(key);
  let changed = true;
  while (changed) {
    changed = false;
    for (const [key, uses] of found) {
      if (failed.has(key)) continue;
      const lost = uses.to.some(([u, m]) => {
        const at = `${u}:${m}`;
        return failed.has(at) || known.get(at)?.ok === false;
      });
      if (lost) {
        failed.add(key);
        changed = true;
      }
    }
  }
  let out: OnlyCalled = {
    at: new Set<usize>(),
    to: new Map<usize, InstanceId[]>(),
    waiting,
  };
  const params = bodyOf(arenas, arenas.instanceOf(i)).params.length;
  for (let k: usize = 0; k < params; k++) {
    const key = `${i}:${k}`;
    const uses = found.has(key) ? found.get(key) : known.get(key);
    if (uses === undefined || failed.has(key) || !uses.ok) continue;
    out.at.add(k);
    out.to.set(
      k,
      uses.to.map(([u]) => u),
    );
  }
  if (!waiting)
    for (const [key, uses] of found)
      known.set(key, { ok: !failed.has(key), to: [...uses.to] });
  return out;
}

// Whether `i` is a plain function, the kind whose closure parameters can be taken as an address and
// code: not a method, closure, generator, async, foreign, comptime or `main`, with no comptime or
// rest parameter.
function plainFunction(arenas: Ref<Arenas>, i: InstanceId): boolean {
  const b = bodyOf(arenas, arenas.instanceOf(i));
  return !(
    b.self !== undefined ||
    b.closure !== undefined ||
    b.generator === true ||
    b.async === true ||
    b.foreign === true ||
    b.rust !== undefined ||
    b.js !== undefined ||
    b.comptime !== undefined ||
    arenas.instanceOf(i).symbol === "main" ||
    b.params.some((p) => p.comptime || p.rest)
  );
}

// The uses of the parameter at `k` of the plain function `i`: not ok unless it holds a closure and
// every use is a call of it or a hand-over to a plain function.
function usesOf(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  i: InstanceId,
  k: usize,
): Uses {
  let to: [InstanceId, usize][] = [];
  const no: Uses = { ok: false, to: [] };
  if (!plainFunction(arenas, i)) return no;
  const b = bodyOf(arenas, arenas.instanceOf(i));
  if (k >= b.params.length) return no;
  const p: Ref<Param> = b.params[k]!;
  if (p.pattern.kind !== "ident" || p.optional || p.default !== undefined)
    return no;
  const get2 = arenas.instanceOf(i).locals.get(p);
  if (get2 === undefined) return no;
  const part = arenas.localOf(get2!).type;
  if (typing.kindOf(part) !== "closure") return no;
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
  for (const st of statementsOf(arenas, arenas.instanceOf(i))) {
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
      // Comptime code runs the closure while compiling, so what it gives is this instance's alone.
      if (
        (n.of === "stmt" && n.node.kind === "comptime") ||
        (n.of === "expr" && n.node.kind === "comptime")
      ) {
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
            ? captures(arenas, inner, get2!)
            : holdsName(n, name)
        )
          uses++;
        return false;
      }
      if (
        (e.kind === "call" || e.kind === "new") &&
        computedFrom(arenas, arenas.instanceOf(i).calls.get(e), e.args, name)
      )
        uses++;
      if (e.kind === "call") {
        const target = arenas.instanceOf(i).calls.get(e);
        const spread = e.args.some((a) => a.kind === "spread");
        if (isIt(e.callee) && !spread) {
          calls++;
          if (target !== undefined) runs.add(target);
        }
        let j: usize = 0;
        for (const a of e.args) {
          // A function's own copy of a body for one instance is another function's body.
          if (
            isIt(a) &&
            !spread &&
            target !== undefined &&
            (sameFunction(arenas, target, i) ||
              bodyOf(arenas, arenas.instanceOf(target)).copyOf === undefined)
          ) {
            calls++;
            to.push([target, j]);
          }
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
  // A parameter nothing uses is only dropped, which its pair does as well.
  return { ok: uses === calls && runs.size <= 1 && plain, to };
}

// Whether a call of `target` names `name` in an argument computed while compiling.
function computedFrom(
  arenas: Ref<Arenas>,
  target: InstanceId | undefined,
  args: Ref<Expr[] | null>,
  name: string,
): boolean {
  if (target === undefined || args === null) return false;
  const params = bodyOf(arenas, arenas.instanceOf(target)).params;
  for (let j: usize = 0; j < args.length && j < params.length; j++)
    if (params[j]!.comptime && holdsName({ of: "expr", node: args[j]! }, name))
      return true;
  return false;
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

// The closure's body a call of the parameter `p` runs, in `i`, or in a function `i` hands it on
// to when `i` doesn't call it itself.
export function calledThrough(
  arenas: Ref<Arenas>,
  i: InstanceId,
  p: Ref<Param>,
): InstanceId | undefined {
  const first = arenas.instanceOf(i).locals.get(p);
  if (first === undefined) return undefined;
  let seen = new Set<string>();
  let todo: [InstanceId, LocalId][] = [[i, first!]];
  while (todo.length > 0) {
    const [at, param] = todo.shift()!;
    const key = `${at}:${param}`;
    if (seen.has(key)) continue;
    seen.add(key);
    let found: InstanceId | undefined = undefined;
    for (const st of statementsOf(arenas, arenas.instanceOf(at))) {
      walkWhile({ of: "stmt", node: st }, (n) => {
        if (found !== undefined) return false;
        if (n.of !== "expr" || n.node.kind !== "call") return true;
        const target = arenas.instanceOf(at).calls.get(n.node);
        if (target === undefined) return true;
        if (arenas.instanceOf(at).locals.get(n.node.callee) === param) {
          found = target;
          return false;
        }
        let j: usize = 0;
        for (const a of n.node.args) {
          const into = bodyOf(arenas, arenas.instanceOf(target)).params;
          if (
            j < into.length &&
            arenas.instanceOf(at).locals.get(a) === param
          ) {
            const there = arenas.instanceOf(target).locals.get(into[j]!);
            if (there !== undefined) todo.push([target, there!]);
          }
          j++;
        }
        return true;
      });
    }
    if (found !== undefined) return found;
  }
  return undefined;
}
