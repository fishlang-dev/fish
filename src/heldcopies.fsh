import {
  bodyOf,
  statementsOf,
  type GetterChange,
  type Instance,
  type InstanceId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import { patternNames } from "./flow.fsh";
import { someNode, walk, walkWhile } from "./nodes.fsh";
import type { Declarator, Expr, Pattern, Stmt } from "./parser.fsh";
import type { Type, Typing } from "./typing.fsh";

// A change made to what a getter gives, for the result of the call making it, loses nothing when
// the getter makes that value. When it gives a copy of something still held, as
// `return this.rows.get(k)!` does, TypeScript changes what is held and the change is lost here.
// What each getter returns is followed once every body is checked, through whatever it calls; a
// value this can't follow counts as held.

// The methods and functions that give a new collection, whatever its elements are.
const MAKES = new Set([
  "assign",
  "concat",
  "entries",
  "filter",
  "flat",
  "flatMap",
  "from",
  "fromEntries",
  "keys",
  "map",
  "of",
  "parse",
  "slice",
  "splice",
  "toReversed",
  "toSorted",
  "toSpliced",
  "union",
  "values",
  "with",
]);

const FOLDS = new Set(["reduce", "reduceRight"]);

// `made` and `held` hold what was found of each question asked, named by a string, `open` those
// being answered and `boxed` every function a Dyn of the program may run. A question met while it
// is being answered is taken to hold nothing, and `assumed` names it: if it turns out otherwise,
// what was found from it is asked again.
type Search = {
  made: Set<string>;
  held: Set<string>;
  open: string[];
  assumed: Set<string>;
  boxed: InstanceId[];
};

// A body an expression is in, and whether its `this` and its arguments are values nothing else
// holds. `made` names any of them that is one by itself. `caller` is the body making the change,
// whose variables live on after it.
type Place = {
  id: InstanceId;
  given: boolean;
  made: string[];
  caller: boolean;
};

// `outer` is the bodies a closure's or a nested function's is written in, the outermost first.
type Frame = Place & { outer: Place[] };

/** @throws {CompileError} */
export function refuseHeldCopies(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): void {
  let changing: InstanceId[] = [];
  for (const id of compiled)
    if (tables.arenas.instanceOf(id).getterChanges !== undefined)
      changing.push(id);
  if (changing.length === 0) return;
  let s: Search = {
    made: new Set<string>(),
    held: new Set<string>(),
    open: [],
    assumed: new Set<string>(),
    boxed: [],
  };
  for (const id of compiled) {
    const dyns = tables.arenas.instanceOf(id).dyns === undefined ? undefined : tables.arenas.instanceOf(id).dyns.clone();
    if (dyns === undefined) continue;
    for (const at of dyns.keys()) {
      const table = dyns.get(at)!;
      for (const m of table.methods) if (m !== undefined) s.boxed.push(m);
    }
  }
  let first: CompileError | undefined = undefined;
  for (const id of changing) {
    const i = tables.arenas.instanceOf(id);
    const f: Frame = {
      id,
      given: false,
      made: [],
      caller: true,
      outer: [],
    };
    // A call on a getter's result that gives a mutable reference to a different type (a part of
    // the object) mutates a part that may have been copied in from something held.
    let mutParts = new Set<usize>();
    walk({ of: "stmts", node: statementsOf(tables.arenas, i) }, (n) => {
      if (n.of !== "expr" || n.node.kind !== "call") return;
      const callee: Ref<Expr> = n.node.callee;
      if (callee.kind !== "member") return;
      if (!i.getterChanges!.has(callee.object.id)) return;
      const ret = i.types.getById(n.node.id);
      if (ret === undefined || !tables.typing.holdsMut(ret)) return;
      const on = i.types.getById(callee.object.id);
      if (
        on === undefined ||
        pointed(tables.typing, ret) !== pointed(tables.typing, on)
      )
        mutParts.add(callee.object.id);
    });
    walk({ of: "stmts", node: statementsOf(tables.arenas, i) }, (n) => {
      if (n.of !== "expr") return;
      const change = i.getterChanges!.get(n.node.id);
      if (change === undefined) return;
      if (makes(tables, s, f, n.node, mutParts.has(n.node.id))) return;
      if (first === undefined || change.start < first!.start)
        first = lost(change);
    });
  }
  if (first !== undefined) throw first!;
}

function lost(c: Ref<GetterChange>): CompileError {
  return catalogued(
    "E0212",
    c.settable ? "expr.mutateThroughAccessor" : "expr.mutateThroughGetter",
    [c.name, c.getter],
    c.start,
    c.end,
  );
}

// What is known of `key`, if anything: otherwise it is open until `settle` is told.
function asked(s: Mut<Search>, key: string): boolean | undefined {
  if (s.held.has(key)) return false;
  if (s.made.has(key)) return true;
  if (s.open.includes(key)) {
    s.assumed.add(key);
    return true;
  }
  s.open.push(key);
  return undefined;
}

function settle(s: Mut<Search>, key: string, made: boolean): boolean {
  s.open.pop();
  if (made) s.made.add(key);
  else {
    s.held.add(key);
    if (s.assumed.has(key)) s.made.clear();
  }
  return made;
}

// The frame a call from `f` runs the function `id` in.
function called(
  tables: Ref<Tables>,
  f: Ref<Frame>,
  id: InstanceId,
  given: boolean,
  made: string[],
): Frame {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
  let outer: Place[] = [];
  if (b.closure !== undefined || b.env !== undefined) {
    let around = f.outer.map((p) => p.clone());
    around.push(placeOf(f));
    if (b.closure !== undefined) {
      // One written elsewhere captures what isn't known here.
      const parent = b.closure!.parent;
      const at = around.findIndex((p) => p.id === parent);
      if (at >= 0) outer = around.slice(0, at + 1);
    } else {
      // The functions nested in one body call one another.
      const own = bodyOf(tables.arenas, tables.arenas.instanceOf(f.id));
      if (own.env !== undefined) around.pop();
      outer = around;
    }
  }
  return { id, given, made, caller: false, outer };
}

function placeOf(f: Ref<Frame>): Place {
  return { id: f.id, given: f.given, made: f.made.slice(), caller: f.caller };
}

function keyOf(f: Ref<Frame>): string {
  let key = `${f.id} ${f.given} ${f.made.join()}`;
  for (const p of f.outer) key += `<${p.id} ${p.given} ${p.made.join()}`;
  return key;
}

// The instance of the closure `e` written in the body of `i`, if it is found.
function closureOf(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  start: usize,
): InstanceId | undefined {
  if (i.inner === undefined) return undefined;
  for (const c of i.inner!) {
    const inner = tables.arenas.instanceOf(c);
    if (inner.retired !== true && bodyOf(tables.arenas, inner).start === start)
      return c;
  }
  return undefined;
}

// Whether nothing else holds what `e` gives. With `deep`, nor any part of it.
function makes(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  e: Ref<Expr>,
  deep: boolean,
): boolean {
  const i = tables.arenas.instanceOf(f.id);
  const type = i.types.getById(e.id);
  if (type !== undefined && unshared(tables.typing, type)) return true;
  const below = deep && partsShared(tables.typing, type);
  switch (e.kind) {
    case "nonNull":
    case "as":
    case "satisfies":
    case "assertion":
    case "unsafe":
      return makes(tables, s, f, e.expr, below);
    case "unary":
      return e.op !== "await" || makes(tables, s, f, e.operand, below);
    case "conditional":
      return (
        makes(tables, s, f, e.then, below) && makes(tables, s, f, e.else, below)
      );
    case "binary":
      return (
        makes(tables, s, f, e.left, below) &&
        makes(tables, s, f, e.right, below)
      );
    case "match":
      for (const arm of e.arms) {
        if (arm.body.kind === "block") {
          if (!returnsMade(tables, s, f, arm.body.body, below)) return false;
          continue;
        }
        if (makes(tables, s, f, arm.body, below)) continue;
        // What the arm binds is part of the subject.
        const body: Ref<Expr> =
          arm.body.kind === "nonNull" ? arm.body.expr : arm.body;
        if (
          body.kind !== "ident" ||
          !patternNames(arm.pattern).includes(body.name) ||
          !makes(tables, s, f, e.subject, true)
        )
          return false;
      }
      return true;
    case "assign":
      return makes(tables, s, f, e.value, below);
    case "this": {
      if (f.made.includes("this")) return true;
      if (bodyOf(tables.arenas, i).closure === undefined) return f.given;
      return (
        f.outer.length > 0 &&
        (f.outer[0].given || f.outer[0].made.includes("this"))
      );
    }
    case "ident":
      return holdsMade(tables, s, f, e.name, below);
    case "int":
    case "float":
    case "bigint":
    case "bool":
    case "string":
    case "null":
    case "template":
    case "regex":
    case "throw":
      return true;
    case "array":
      if (below)
        for (const x of e.elements)
          if (
            x !== undefined &&
            !makes(tables, s, f, x.kind === "spread" ? x.value : x, true)
          )
            return false;
      return true;
    case "object":
      if (below)
        for (const p of e.props) {
          if (p.kind === "property" || p.kind === "spread") {
            if (!makes(tables, s, f, p.value, true)) return false;
          } else if (
            p.kind !== "shorthand" ||
            !holdsMade(tables, s, f, p.name, true)
          )
            return false;
        }
      return true;
    case "new": {
      if (!below) return true;
      const target = i.calls.getById(e.id);
      if (target === undefined) return allMade(tables, s, f, e.args ?? []);
      const made = madeParams(tables, s, f, target, e.args ?? [], true);
      return keepsMade(tables, s, f, target, "this", false, made, true);
    }
    case "arrow":
    case "function":
      return closureMakes(tables, s, f, e, false, []);
    case "index":
      return makes(tables, s, f, e.object, true);
    case "member": {
      const target = i.calls.getById(e.id);
      if (target === undefined) {
        const on = i.types.getById(e.object.id);
        // What an interface's property gives is up to the class behind it.
        if (
          on !== undefined &&
          tables.typing.kindOf(pointed(tables.typing, on)) === "dyn"
        )
          return false;
        return makes(tables, s, f, e.object, true);
      }
      return (
        givesMade(tables, s, called(tables, f, target, false, []), below) ||
        (makes(tables, s, f, e.object, true) &&
          givesMade(tables, s, called(tables, f, target, true, []), below))
      );
    }
    case "call":
      return callMakes(tables, s, f, e, below);
    default:
      return false;
  }
}

function callMakes(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  e: Ref<Extract<Expr, { kind: "call" }>>,
  below: boolean,
): boolean {
  const i = tables.arenas.instanceOf(f.id);
  const target = i.calls.getById(e.id);
  const callee: Ref<Expr> = e.callee;
  // std:mem's functions have no body that says what they do.
  if (tables.memCalls.has(e)) return allMade(tables, s, f, e.args);
  if (callee.kind !== "member") {
    if (target !== undefined) {
      if (givesMade(tables, s, called(tables, f, target, false, []), below))
        return true;
      const made = madeParams(tables, s, f, target, e.args, false);
      return (
        made.length > 0 &&
        givesMade(tables, s, called(tables, f, target, false, made), below)
      );
    }
    // A builtin such as `structuredClone`, rather than a callable held in a variable.
    return (
      callee.kind === "ident" &&
      i.types.getById(callee.id) === undefined &&
      (callee.name === "structuredClone" || allMade(tables, s, f, e.args))
    );
  }
  if (callee.name === "clone") return true;
  const on = i.types.getById(callee.object.id);
  // A class or a namespace, as `Array`, holds nothing itself.
  const named = on === undefined && callee.object.kind === "ident";
  if (target !== undefined) {
    if (givesMade(tables, s, called(tables, f, target, false, []), below))
      return true;
    const receiver = named || makes(tables, s, f, callee.object, true);
    const made = madeParams(tables, s, f, target, e.args, receiver);
    return (
      made.length > 0 &&
      givesMade(tables, s, called(tables, f, target, false, made), below)
    );
  }
  const through = on === undefined ? undefined : pointed(tables.typing, on);
  const kind = tables.typing.kindOf(through);
  // Any class met as the interface may be the one called.
  if (kind === "dyn") {
    let any = false;
    for (let k: usize = 0; k < s.boxed.length; k++) {
      const m = s.boxed[k];
      const name = bodyOf(tables.arenas, tables.arenas.instanceOf(m)).name;
      if (name.slice(name.lastIndexOf(".") + 1) !== callee.name) continue;
      any = true;
      if (!givesMade(tables, s, called(tables, f, m, false, []), below))
        return false;
    }
    return any;
  }
  // A callable held in a field runs what isn't known here.
  if (kind === "class" || kind === "object") return false;
  if (!below && MAKES.has(callee.name)) {
    if (callee.name !== "assign") return true;
    return e.args.length > 0 && makes(tables, s, f, e.args[0], false);
  }
  // What these give holds what their function gives.
  const folds = FOLDS.has(callee.name);
  const by: usize =
    folds || callee.name === "map" || callee.name === "flatMap"
      ? 0
      : callee.name === "from"
        ? 1
        : e.args.length;
  if (by < e.args.length && nested(e.args[by])) {
    const parts =
      by === 0
        ? partsMade(tables, s, f, callee.object)
        : partsMade(tables, s, f, e.args[0]);
    if (!folds) return closureMakes(tables, s, f, e.args[by], parts, []);
    const first = closureOf(tables, i, e.args[0].start);
    if (first === undefined) return false;
    const params = bodyOf(
      tables.arenas,
      tables.arenas.instanceOf(first),
    ).params.clone();
    return (
      (e.args.length > 1 ? makes(tables, s, f, e.args[1], below) : parts) &&
      closureMakes(
        tables,
        s,
        f,
        e.args[0],
        parts,
        params.length > 0 ? patternNames(params[0].pattern) : [],
      )
    );
  }
  return (
    (named || makes(tables, s, f, callee.object, true)) &&
    allMade(tables, s, f, e.args)
  );
}

// Whether nothing else holds a part of what `e` gives, whatever holds the value itself.
function partsMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  e: Ref<Expr>,
): boolean {
  const type = tables.arenas.instanceOf(f.id).types.getById(e.id);
  return (
    (type !== undefined &&
      !partsShared(tables.typing, pointed(tables.typing, type))) ||
    makes(tables, s, f, e, true)
  );
}

function allMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  args: Ref<Expr[]>,
): boolean {
  for (const a of args)
    if (!makes(tables, s, f, a.kind === "spread" ? a.value : a, true))
      return false;
  return true;
}

// The parameters of `target` (and `"this"`, when `receiver` is true) whose arguments are made.
function madeParams(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  target: InstanceId,
  args: Ref<Expr[]>,
  receiver: boolean,
  selfName?: string,
): string[] {
  let made: string[] = [];
  const targetInst = tables.arenas.instanceOf(target);
  if (receiver && bodyOf(tables.arenas, targetInst).closure === undefined)
    made.push("this");
  const params = bodyOf(tables.arenas, targetInst).params.clone();
  let spread = false;
  for (let k: usize = 0; k < args.length && k < params.length; k++) {
    const arg: Ref<Expr> = args[k];
    if (arg.kind === "spread") {
      spread = true;
      break;
    }
    if (params[k].rest === true) {
      let allRest = true;
      for (let j: usize = k; j < args.length; j++) {
        const next: Ref<Expr> = args[j];
        const a: Ref<Expr> = next.kind === "spread" ? next.value : next;
        if (
          (selfName === undefined || rootOf(a) !== selfName) &&
          !makes(tables, s, f, a, true)
        ) {
          allRest = false;
          break;
        }
      }
      if (allRest)
        for (const n of patternNames(params[k].pattern)) made.push(n);
      break;
    }
    if (
      (selfName !== undefined && rootOf(arg) === selfName) ||
      makes(tables, s, f, arg, true)
    )
      for (const n of patternNames(params[k].pattern)) made.push(n);
  }
  if (
    spread &&
    (selfName !== undefined
      ? othersMade(tables, s, f, args, selfName)
      : allMade(tables, s, f, args))
  ) {
    for (const p of params)
      for (const n of patternNames(p.pattern))
        if (!made.includes(n)) made.push(n);
  }
  return made;
}

// Whether what the closure `e`, written in the body of `f`, gives is made by it. `given` says
// whether what it is called with is made, and `made` names any of its parameters that is anyway.
function closureMakes(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  e: Ref<Expr>,
  given: boolean,
  made: string[],
): boolean {
  const c = closureOf(tables, tables.arenas.instanceOf(f.id), e.start);
  return (
    c !== undefined &&
    givesMade(tables, s, called(tables, f, c, given, made), true)
  );
}

// Whether everything the function of `f` returns is made by it, or by its caller for the call.
// One with no body to read isn't followed.
function givesMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Frame,
  below: boolean,
): boolean {
  const i = tables.arenas.instanceOf(f.id);
  if (unshared(tables.typing, i.returns)) return true;
  const b = bodyOf(tables.arenas, i);
  if (b.generator === true) return !below;
  if (b.foreign === true || b.js !== undefined || b.rust !== undefined)
    return false;
  const key = `${keyOf(f)} gives ${below}`;
  const known = asked(s, key);
  if (known !== undefined) return known;
  const statements = statementsOf(tables.arenas, i);
  const made = returnsMade(tables, s, f, statements, below);
  return settle(s, key, made);
}

function returnsMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  body: Ref<Stmt[]>,
  below: boolean,
): boolean {
  let any = false;
  let all = true;
  walkWhile({ of: "stmts", node: body }, (n) => {
    if (n.of === "expr" && nested(n.node)) return false;
    if (
      all &&
      n.of === "stmt" &&
      n.node.kind === "return" &&
      n.node.value !== undefined
    ) {
      any = true;
      all = makes(tables, s, f, n.node.value!, below);
    }
    return all;
  });
  return any && all;
}

function nested(e: Ref<Expr>): boolean {
  return e.kind === "arrow" || e.kind === "function" || e.kind === "class";
}

// Whether every value the variable `name` is given is one nothing else holds.
function holdsMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  name: string,
  below: boolean,
): boolean {
  if (f.caller) return false;
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(f.id));
  const captured = b.env !== undefined && b.env!.includes(name);
  const param =
    !captured && b.params.some((p) => patternNames(p.pattern).includes(name));
  const local = !captured && !param && declares(tables, f.id, name);
  if (param && !f.given && !f.made.includes(name)) return false;
  // A name declared here may be read where it still means the variable around it.
  if (!param && (!local || f.outer.some((p) => declares(tables, p.id, name)))) {
    if (f.outer.length === 0) return false;
    const last = f.outer[f.outer.length - 1].clone();
    const around: Frame = {
      id: last.id,
      given: last.given,
      made: last.made.slice(),
      caller: last.caller,
      outer: f.outer.slice(0, -1),
    };
    if (!holdsMade(tables, s, around, name, below)) return false;
    if (!local) return true;
  }
  // A variable given a value made from its own is as its other values are.
  const key = `${keyOf(f)} holds ${below} ${name}`;
  const known = asked(s, key);
  if (known !== undefined) return known;
  const made = writesMade(tables, s, f, name, below);
  return settle(s, key, made);
}

// Whether the function `id`, called from `f`, puts only values nothing else holds into `name`, its
// `this`, a parameter or a variable around it.
function keepsMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  id: InstanceId,
  name: string,
  given: boolean,
  made: Ref<string[]>,
  below: boolean,
): boolean {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
  if (
    b.foreign === true ||
    b.js !== undefined ||
    b.rust !== undefined ||
    b.abstract === true
  )
    return false;
  let knownMade = made.slice();
  if (!knownMade.includes(name)) knownMade.push(name);
  const run = called(tables, f, id, given, knownMade);
  const key = `${keyOf(run)} into ${below} ${name}`;
  const known = asked(s, key);
  if (known !== undefined) return known;
  const result = writesMade(tables, s, run, name, below);
  return settle(s, key, result);
}

// Whether a body declares the variable `name` in a statement of its own.
function declares(tables: Ref<Tables>, id: InstanceId, name: string): boolean {
  const i = tables.arenas.instanceOf(id);
  let found = false;
  walkWhile({ of: "stmts", node: statementsOf(tables.arenas, i) }, (n) => {
    if (found || (n.of === "expr" && nested(n.node))) return false;
    if (n.of === "stmt" && n.node.kind === "let")
      found = n.node.declarations.some((d) =>
        patternNames(d.target).includes(name),
      );
    else if (n.of === "matchArm")
      found = patternNames(n.node.pattern).includes(name);
    return !found;
  });
  return found;
}

// Whether everything the body of `f`, and each closure written in it, puts into the variable
// `name`, or with `below` into a part of it, is a value nothing else holds.
function writesMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  name: string,
  below: boolean,
): boolean {
  const i = tables.arenas.instanceOf(f.id);
  let all = true;
  // The name of each variable declared here, by where its value starts.
  let named = new Map<usize, string>();
  // Inline closures passed to a callee that only calls them with made values.
  let madeClosures = new Set<usize>();
  walkWhile({ of: "stmts", node: statementsOf(tables.arenas, i) }, (n) => {
    if (!all) return false;
    if (n.of === "expr" && nested(n.node)) {
      const c = closureOf(tables, i, n.node.start);
      // One not found can't be followed.
      if (c === undefined) all = !changes(n.node, name);
      else if (
        !bodyOf(tables.arenas, tables.arenas.instanceOf(c)).params.some((p) =>
          patternNames(p.pattern).includes(name),
        )
      ) {
        const own = named.get(n.node.start);
        const given =
          madeClosures.has(n.node.start) ||
          (own !== undefined && givenMade(tables, s, f, own));
        const run = called(tables, f, c, given, []);
        all = writesMade(tables, s, run, name, below);
      }
      return false;
    }
    if (n.of === "stmt") {
      const st = n.node;
      if (st.kind === "let") {
        for (const d of st.declarations) {
          if (d.init !== undefined && d.target.kind === "ident")
            named.set(d.init!.start, d.target.name);
          if (
            below &&
            d.init !== undefined &&
            rootOf(d.init!) === name &&
            lends(tables, i, d)
          )
            all = false;
          if (!all || !patternNames(d.target).includes(name)) continue;
          if (d.init !== undefined)
            all = makes(
              tables,
              s,
              f,
              d.init!,
              below || d.target.kind !== "ident",
            );
        }
      } else if (st.kind === "forOf" || st.kind === "forIn") {
        const left: Ref<Stmt | Pattern> = st.left;
        if (
          left.kind === "let" &&
          left.declarations.some((d) => patternNames(d.target).includes(name))
        )
          all = makes(tables, s, f, st.right, true);
        if (below && st.mutable === true && rootOf(st.right) === name)
          all = false;
      }
      return true;
    }
    if (n.of === "matchArm") {
      // What a pattern binds is part of a subject the arm doesn't hold, so it isn't followed.
      if (patternNames(n.node.pattern).includes(name)) all = false;
      return true;
    }
    if (n.of !== "expr") return true;
    const e = n.node;
    if (e.kind === "destructure") {
      if (patternNames(e.pattern).includes(name)) all = false;
    } else if (e.kind === "assign") {
      if (rootOf(e.target) === name && (below || e.target.kind === "ident")) {
        all = makes(tables, s, f, e.value, below || e.target.kind !== "ident");
        const setter = i.setters.getById(e.target.id);
        if (all && setter !== undefined)
          all = keepsMade(tables, s, f, setter, "this", true, ["this"], true);
      }
    } else if (e.kind === "call") {
      all = callKeeps(tables, s, f, e, name, below);
      if (all) noteClosureArgs(tables, s, f, i, e, madeClosures);
    } else if (e.kind === "new" && e.args !== undefined)
      all = lentMade(tables, s, f, e, e.args!, name, true, below);
    else if (e.kind === "object" || e.kind === "array") {
      // One holding a reference to the variable may change it later.
      const type = i.coercions.getById(e.id) ?? i.types.getById(e.id);
      if (type !== undefined && tables.typing.holdsMut(type))
        all = !someNode(
          { of: "expr", node: e },
          (m) =>
            (m.of === "expr" &&
              m.node.kind === "ident" &&
              m.node.name === name) ||
            (m.of === "objectProp" &&
              m.node.kind === "shorthand" &&
              m.node.name === name),
        );
    }
    return true;
  });
  return all;
}

// Whether the closure in the variable `name` is only ever called, and only with values nothing
// else holds.
function givenMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  name: string,
): boolean {
  const key = `${keyOf(f)} given ${name}`;
  const known = asked(s, key);
  if (known !== undefined) return known;
  const i = tables.arenas.instanceOf(f.id);
  let all = true;
  let calls: usize = 0;
  let uses: usize = 0;
  walkWhile({ of: "stmts", node: statementsOf(tables.arenas, i) }, (n) => {
    if (!all) return false;
    if (n.of === "objectProp" && n.node.kind === "shorthand")
      all = n.node.name !== name;
    if (n.of !== "expr") return all;
    const e = n.node;
    if (nested(e)) {
      const c = closureOf(tables, i, e.start);
      all =
        c !== undefined &&
        givenMade(tables, s, called(tables, f, c, false, []), name);
      return false;
    }
    if (e.kind === "ident" && e.name === name) uses++;
    if (
      e.kind === "call" &&
      e.callee.kind === "ident" &&
      e.callee.name === name
    ) {
      calls++;
      all = allMade(tables, s, f, e.args);
    }
    return all;
  });
  return settle(s, key, all && calls === uses);
}

// Whether a call puts only made values into the variable `name`, which it may be a method of, be
// lent or run inside.
function callKeeps(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  e: Ref<Extract<Expr, { kind: "call" }>>,
  name: string,
  below: boolean,
): boolean {
  const i = tables.arenas.instanceOf(f.id);
  const target = i.calls.getById(e.id);
  const callee: Ref<Expr> = e.callee;
  if (target !== undefined) {
    const env = bodyOf(tables.arenas, tables.arenas.instanceOf(target)).env === undefined ? undefined : bodyOf(tables.arenas, tables.arenas.instanceOf(target)).env.clone();
    if (env !== undefined && env!.includes(name))
      if (!keepsMade(tables, s, f, target, name, false, [name], below))
        return false;
  }
  const on =
    callee.kind === "super"
      ? "this"
      : callee.kind === "member"
        ? rootOf(callee.object)
        : undefined;
  const object =
    callee.kind === "member" ? i.types.getById(callee.object.id) : undefined;
  if (below && on === name) {
    if (target !== undefined) {
      const made = madeParams(tables, s, f, target, e.args, true, name);
      if (!keepsMade(tables, s, f, target, "this", false, made, true))
        return false;
    } else {
      if (
        object !== undefined &&
        tables.typing.kindOf(pointed(tables.typing, object)) === "dyn"
      )
        return false;
      for (const a of e.args) {
        if (nested(a) && !leavesMade(tables, s, f, a)) return false;
        if (rootOf(a) !== name && !makes(tables, s, f, a, true)) return false;
      }
    }
  }
  const receiver =
    callee.kind !== "member" ||
    on === name ||
    (object === undefined && callee.object.kind === "ident") ||
    partsMade(tables, s, f, callee.object);
  return lentMade(tables, s, f, e, e.args, name, receiver, below);
}

// Whether a closure given to a method of a made value puts only made values into its parameters,
// which may be parts of that value.
function leavesMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  e: Ref<Expr>,
): boolean {
  const c = closureOf(tables, tables.arenas.instanceOf(f.id), e.start);
  if (c === undefined) return false;
  for (const p of bodyOf(tables.arenas, tables.arenas.instanceOf(c)).params)
    for (const name of patternNames(p.pattern))
      if (!keepsMade(tables, s, f, c, name, true, [name], true)) return false;
  return true;
}

// Records inline closure arguments of `e` that the callee only calls with made values.
function noteClosureArgs(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  i: Ref<Instance>,
  e: Ref<Extract<Expr, { kind: "call" }>>,
  out: Mut<Set<usize>>,
): void {
  if (!e.args.some((a) => nested(a))) return;
  const target = i.calls.getById(e.id);
  const callee: Ref<Expr> = e.callee;
  if (target === undefined) {
    if (callee.kind === "member" && partsMade(tables, s, f, callee.object))
      for (const a of e.args) if (nested(a)) out.add(a.start);
    return;
  }
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(target));
  if (
    b.foreign === true ||
    b.js !== undefined ||
    b.rust !== undefined ||
    b.abstract === true
  )
    return;
  const receiver =
    callee.kind === "member" &&
    ((i.types.getById(callee.object.id) === undefined &&
      callee.object.kind === "ident") ||
      makes(tables, s, f, callee.object, true));
  const made = madeParams(tables, s, f, target, e.args, receiver);
  const targetFrame = called(tables, f, target, false, made);
  for (let k: usize = 0; k < e.args.length && k < b.params.length; k++) {
    if (e.args[k].kind === "spread" || b.params[k].rest === true) break;
    if (!nested(e.args[k])) continue;
    const pat: Ref<Pattern> = b.params[k].pattern;
    if (pat.kind === "ident" && givenMade(tables, s, targetFrame, pat.name))
      out.add(e.args[k].start);
  }
}

function othersMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  args: Ref<Expr[]>,
  name: string,
): boolean {
  for (const a of args)
    if (
      rootOf(a) !== name &&
      !makes(tables, s, f, a.kind === "spread" ? a.value : a, true)
    )
      return false;
  return true;
}

// Whether the function the call or `new` `e` runs puts only made values into the variable `name`,
// when one of `args` lends it. `receiver` says whether what it is called on is made.
function lentMade(
  tables: Ref<Tables>,
  s: Mut<Search>,
  f: Ref<Frame>,
  e: Ref<Extract<Expr, { kind: "call" | "new" }>>,
  args: Ref<Expr[]>,
  name: string,
  receiver: boolean,
  below: boolean,
): boolean {
  const i = tables.arenas.instanceOf(f.id);
  if (!args.some((a) => passes(tables, i, a, name))) return true;
  // What it gives may keep the reference, to change the variable through later.
  const gives = i.types.getById(e.id);
  if (gives !== undefined && tables.typing.holdsMut(gives)) return false;
  const target = i.calls.getById(e.id);
  const others = receiver && othersMade(tables, s, f, args, name);
  if (e.kind === "call" && tables.memCalls.has(e)) return others;
  if (target === undefined) {
    const callee: Ref<Expr> = e.callee;
    const on =
      callee.kind === "member"
        ? i.types.getById(callee.object.id)
        : i.types.getById(callee.id);
    const kind =
      on === undefined
        ? undefined
        : tables.typing.kindOf(pointed(tables.typing, on));
    // The value `reduce` starts from is moved into it, and only what it gives is read again.
    if (kind === "array" && callee.kind === "member" && FOLDS.has(callee.name))
      return true;
    // A callable held in a variable or a field, or a method of an interface.
    if (callee.kind !== "member" && on !== undefined) return false;
    if (kind === "dyn" || kind === "class" || kind === "object") return false;
    return others;
  }
  const hasThis =
    e.kind === "new" ||
    e.callee.kind === "member" ||
    e.callee.kind === "super";
  const made = madeParams(
    tables,
    s,
    f,
    target,
    args,
    hasThis && receiver,
    name,
  );
  const params = bodyOf(tables.arenas, tables.arenas.instanceOf(target)).params.clone();
  for (let k: usize = 0; k < args.length; k++) {
    if (!passes(tables, i, args[k], name)) continue;
    if (!below && args[k].kind !== "ident") continue;
    if (k >= params.length) return false;
    const pattern: Ref<Pattern> = params[k].pattern;
    if (pattern.kind !== "ident") return false;
    if (!keepsMade(tables, s, f, target, pattern.name, false, made, below))
      return false;
  }
  return true;
}

// Whether an argument may be a reference to the variable `name`, or to a part of it.
function passes(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  a: Ref<Expr>,
  name: string,
): boolean {
  if (rootOf(a) !== name) return false;
  const type = i.types.getById(a.id);
  if (type === undefined) return true;
  return a.kind === "call"
    ? tables.typing.kindOf(type) === "ref"
    : typeof type !== "string" || a.kind === "ident";
}

// Whether a declaration keeps a reference to what it is initialized from, to change it through.
function lends(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  d: Ref<Declarator>,
): boolean {
  const type = i.types.getById(d.init!.id);
  if (type === undefined || typeof type === "string") return false;
  return (
    (d.type !== undefined && !unshared(tables.typing, type)) ||
    tables.typing.kindOf(type) === "ref"
  );
}

// Whether a closure may change the variable `name`.
function changes(e: Ref<Expr>, name: string): boolean {
  return someNode({ of: "expr", node: e }, (n) => {
    if (n.of !== "expr") return false;
    const x = n.node;
    if (x.kind === "assign") return rootOf(x.target) === name;
    if (x.kind === "destructure") return patternNames(x.pattern).includes(name);
    if (x.kind !== "call") return false;
    return (
      (x.callee.kind === "member" && rootOf(x.callee.object) === name) ||
      x.args.some((a) => rootOf(a) === name)
    );
  });
}

// The variable, or `this`, a place is reached from.
function rootOf(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "this") return "this";
  if (e.kind === "member" || e.kind === "index") return rootOf(e.object);
  if (e.kind === "nonNull" || e.kind === "as") return rootOf(e.expr);
  // A method may give back what it is called on.
  if (e.kind === "call" && e.callee.kind === "member")
    return rootOf(e.callee.object);
  return undefined;
}

// Whether no change to a value of this type could be lost: nothing changes it in place, or every
// copy of it is the same one.
function unshared(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return true;
  const r = typing.recRef(t);
  if (r.kind === "ref") return unshared(typing, r.to);
  if (r.kind === "union") {
    for (const m of r.members) if (!unshared(typing, m)) return false;
    return true;
  }
  return r.kind === "literal" || r.kind === "shared" || r.kind === "block";
}

// Whether a value has parts a change could be lost from.
function partsShared(typing: Ref<Typing>, t: Type | undefined): boolean {
  if (t === undefined || typeof t === "string") return true;
  const r = typing.recRef(t);
  if (r.kind === "array") return !unshared(typing, r.element);
  if (r.kind === "map")
    return !unshared(typing, r.key) || !unshared(typing, r.value);
  return true;
}

function pointed(typing: Ref<Typing>, t: Type): Type {
  if (typeof t === "string") return t;
  const r = typing.recRef(t);
  return r.kind === "ref" ? r.to : t;
}
