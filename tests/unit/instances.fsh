// Instances and bodies are made whole, with empty tables, even where a function reads only a few
// of their fields.
import { join } from "std:path";
import {
  Arenas,
  type BodyId,
  type InstanceId,
  emptyTables,
} from "../../src/arenas.fsh";
import { unreached } from "../../src/check.fsh";
import { CompileError } from "../../src/diag.fsh";
import { compile } from "../../src/main.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { checkedSource, checkedSourceKeeping } from "../../src/queries.fsh";
import type { Expr } from "../../src/parser.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import {
  Typing,
  TypeMap,
  digest,
  type ClassType,
  type Type,
  shortened,
} from "../../src/typing.fsh";
import { read, root } from "./support.fsh";
import { symbolIn, symbolNames } from "../../src/emit.fsh";

function program(name: string): string {
  return join(root(), "tests", "programs", name);
}

// The IR of `src`, compiled as `file`; a compile error fails the test.
function compiled(src: string, file: string): string {
  try {
    return compile(cachedSession(), src, file);
  } catch (e) {
    assert(false, `${file}: ${e.message}`);
    return "";
  }
}

// How many times `re` matches `ir`.
function count(ir: string, matches: string[] | null): usize {
  return matches === null ? 0 : matches.length;
}

// Monomorphization compiles each generic function once per distinct set of type arguments,
// however many calls share it, and never compiles a definition check.
test("one function per instance", () => {
  const file = program("generics.fsh");
  const ir = compiled(read(file), file);
  // identity runs on i64 (three calls, one explicit), boolean, and two object shapes.
  const identity = count(
    ir,
    ir.match(/^define .*@"fsh\.identity#[0-9a-z.]+"/gm),
  );
  assert(identity === 4, `${identity} instances of identity`);
  const first = count(ir, ir.match(/^define .*@"fsh\.first#[0-9a-z.]+"/gm));
  assert(first === 2, `${first} instances of first`);
  const getX = count(ir, ir.match(/^define .*@"fsh\.getX#[0-9a-z.]+"/gm));
  assert(getX === 3, `${getX} instances of getX`);
  assert(
    !ir.includes('@"fsh.identity"('),
    "the definition check of identity is called",
  );
});

// A function given a different closure by each caller, which it only calls or hands on to
// itself, is compiled once for all of them; one that uses it any other way is not.
test("one instance for every closure a callback parameter is given", () => {
  const file = program("callback_shared.fsh");
  const parts = read(file).split(/^\/\/ case: .*$/m);
  const ir = compiled(parts[1], file);
  const defined = count(ir, ir.match(/^define .*@"fsh\.walk#[0-9a-z.]+"/gm));
  assert(defined === 1, `${defined} instances of walk`);
  let named = new Set<string>();
  for (const m of ir.matchAll(/@("fsh\.walk[^"]*")/g)) named.add(m[1]);
  assert(named.size === 1, `walk is named ${named.size} ways`);
  const kept = compiled(
    `
function keep(f: () => i64): i64 { const g = f; return g(); }
function main() {
  const a = 1;
  const b = 2;
  console.log(keep(() => a), keep(() => b));
}`,
    file,
  );
  const keeps = count(kept, kept.match(/^define .*@"fsh\.keep#[0-9a-z.]+"/gm));
  assert(keeps === 2, `${keeps} instances of keep, which keeps its closure`);
  const storedInObject = compiled(
    `
function keep(f: () => i64): i64 { const r = f(); const _o = { f }; return r; }
function main() {
  const a = 1;
  const b = 2;
  console.log(keep(() => a), keep(() => b));
}`,
    file,
  );
  const stored = count(
    storedInObject,
    storedInObject.match(/^define .*@"fsh\.keep#[0-9a-z.]+"/gm),
  );
  assert(
    stored === 2,
    `${stored} instances of keep, which stores its closure in an object`,
  );
  // One IR shape, two drops: a string and an Rc are both a pointer.
  const results = compiled(
    `
function run(f: () => void): void { f(); }
function main() {
  run(() => "a".repeat(2));
  run(() => new Rc<i64>(1));
}`,
    file,
  );
  const runs = count(
    results,
    results.match(/^define .*@"fsh\.run#[0-9a-z.]+"/gm),
  );
  assert(
    runs === 2,
    `${runs} instances of run, whose closures drop different results`,
  );
});

// A callback parameter is told apart from another binding of its name, so a shadowing binding
// neither stops the sharing nor makes a parameter that is never called look only called.
test("a binding shadowing a callback parameter is not the parameter", () => {
  const file = program("callback_shared.fsh");
  const parts = read(file).split(/^\/\/ case: .*$/m);
  const names = [...read(file).matchAll(/^\/\/ case: (.*)$/gm)].map(
    (m) => m[1],
  );
  let shadowed: usize = 0;
  for (let k: usize = 0; k < names.length; k++) {
    if (!names[k]!.startsWith("callback_shared_shadowed_")) continue;
    shadowed++;
    const ir = compiled(parts[k + 1]!, file);
    const defined = count(ir, ir.match(/^define .*@"fsh\.walk#[0-9a-z]+"\(/gm));
    assert(defined === 1, `${names[k]}: ${defined} instances of walk`);
  }
  assert(shadowed === 5, `${shadowed} shadowing cases`);
  const uncalled = compiled(
    `
function run(n: i64, f: (x: i64) => i64): i64 {
  let t = 0;
  {
    const f = (x: i64) => x * 2 + n;
    t = f(n);
  }
  return t;
}
function main() {
  const k = 5;
  const s = "x".repeat(3);
  console.log(run(1, (x) => x + k), run(2, (x) => x + (s.length as i64)));
}`,
    file,
  );
  const runs = count(
    uncalled,
    uncalled.match(/^define .*@"fsh\.run#[0-9a-z]+"\(/gm),
  );
  assert(
    runs === 1,
    `${runs} instances of run, whose parameter is never called`,
  );
});

// Two instances share code only when every part of their sharing key agrees: the callback's
// parameter types and thrown type, the instance's own throws, its non-callback type bindings,
// and its other parameters' types.
test("sharing key separates instances when callee params, throws, bindings, or other params differ", () => {
  const file = program("callback_shared.fsh");
  // Callee parameter types: a closure taking x: i64 vs one taking no parameters.
  const calleeParams = compiled(
    `
function run(f: (x: i64) => i64): i64 { return f(1); }
function main() {
  const a = 1;
  const b = 2;
  console.log(run((x) => x + a), run(() => b));
}`,
    file,
  );
  const byCalleeParams = count(
    calleeParams,
    calleeParams.match(/^define .*@"fsh\.run#[0-9a-z.]+"/gm),
  );
  assert(
    byCalleeParams === 2,
    `${byCalleeParams} instances of run with different callee parameter counts`,
  );
  // Instance throws: different thrown types on a throwing generic function.
  const instThrows = compiled(
    `
class ErrA extends Error {}
class ErrB extends Error {}
function run<E>(f: () => i64 throws E): i64 throws E { return f(); }
function main() {
  const a = 1;
  const b = 2;
  try {
    console.log(run<ErrA>((): i64 throws ErrA => { if (a < 0) throw new ErrA("a"); return a; }));
  } catch (_e) {}
  try {
    console.log(run<ErrB>((): i64 throws ErrB => { if (b < 0) throw new ErrB("b"); return b; }));
  } catch (_e) {}
}`,
    file,
  );
  const byInstThrows = count(
    instThrows,
    instThrows.match(/^define .*@"fsh\.run#[0-9a-z.]+"/gm),
  );
  assert(
    byInstThrows === 2,
    `${byInstThrows} instances of run with different instance throws`,
  );
  // Non-callback type bindings: T only appears inside the body, not in params or return.
  const byBindingsIr = compiled(
    `
function pick<T>(f: () => i64): i64 {
  const _xs: T[] = [];
  return f();
}
function main() {
  const a = 1;
  const b = 2;
  console.log(pick<i64>(() => a), pick<string>(() => b));
}`,
    file,
  );
  const byBindings = count(
    byBindingsIr,
    byBindingsIr.match(/^define .*@"fsh\.pick#[0-9a-z.]+"/gm),
  );
  assert(
    byBindings === 2,
    `${byBindings} instances of pick with different type bindings`,
  );
  // Other parameter types: a non-shared closure parameter alongside a shared callback.
  const byOtherParamIr = compiled(
    `
function pair(f: () => i64, g: () => i64): i64 {
  const h = g;
  return f() + h();
}
function main() {
  const a = 1;
  const b = 2;
  const c = 3;
  const d = "xy";
  console.log(pair(() => a, () => c), pair(() => b, () => d.length as i64));
}`,
    file,
  );
  const byOtherParam = count(
    byOtherParamIr,
    byOtherParamIr.match(/^define .*@"fsh\.pair#[0-9a-z.]+"/gm),
  );
  assert(
    byOtherParam === 2,
    `${byOtherParam} instances of pair with different non-shared parameter types`,
  );
});

// A body with no code, named `name`, owned by `owner`.
function body(arenas: Mut<Arenas>, name: string, owner?: ClassType): BodyId {
  return arenas.addBody({
    id: 0,
    start: 0,
    end: 0,
    name,
    params: [],
    body: [],
    returnType: undefined,
    owner,
  }).bodyId;
}

// An instance of `of` named `symbol`, with empty tables.
function instance(arenas: Mut<Arenas>, of: BodyId, symbol: string): InstanceId {
  return arenas.addInstance({
    body: of,
    symbol,
    bindings: new Map<string, Type>(),
    concrete: true,
    depth: 0,
    returns: "void",
    ...emptyTables(false),
  }).id;
}

// An instance named `symbol` of a body named `m`.
function made(arenas: Mut<Arenas>, symbol: string): InstanceId {
  const of = body(arenas, "m");
  return instance(arenas, of, symbol);
}

// Two instances whose symbols read alike, as classes made from arguments shown the same way, get
// names of their own in the IR, each by a digest of its whole symbol and a count when those are
// the same too, so a name doesn't depend on which was made first; one alone keeps its symbol.
test("instances that read alike get symbols of their own", () => {
  let arenas = new Arenas();
  const a = made(arenas, "Box<T>.get");
  const b = made(arenas, "Box<T>.get");
  const c = made(arenas, "Box<U>.get");
  const names = symbolNames(arenas, new Typing());
  const got = [
    symbolIn(arenas, arenas.instanceOf(a), names),
    symbolIn(arenas, arenas.instanceOf(b), names),
    symbolIn(arenas, arenas.instanceOf(c), names),
  ].join(" ");
  assert(
    got ===
      '@"fsh.Box<T>.get~r07hia" @"fsh.Box<T>.get~r07hia.2" @"fsh.Box<U>.get"',
    got,
  );
});

// An abstract member's signature and a template are checked but never compiled, so no compiled
// code may call one: every Fish symbol a program's IR names is one it defines.
test("abstract classes compile no call to what isn't compiled", () => {
  const file = program("abstract.fsh");
  let cases: string[] = [];
  for (const c of read(file)
    .split(/^\/\/ case: .*$/m)
    .slice(1))
    if (!/^\/\/ error:/m.test(c)) cases.push(c);
  assert(cases.length > 5, `only ${cases.length} cases`);
  let missing: string[] = [];
  for (const src of cases) {
    const ir = compiled(src, file);
    let defined = new Set<string>();
    for (const m of ir.matchAll(/^(?:define [^@]*)?@("fsh\.[^"]+")(?: =|\()/gm))
      defined.add(m[1]);
    for (const m of ir.matchAll(/@("fsh\.[^"]+")/g))
      if (!defined.has(m[1])) missing.push(m[1]);
  }
  assert(missing.length === 0, missing.join(", "));
});

// Once copies of `this` are refused, no program makes a value of an abstract class for '==='
// to compare, so the net under them is tested directly: a comparison reaching an `equals`
// that isn't compiled, through an object holding the class, is refused at its span.
test("a comparison can't reach an equals that isn't compiled", () => {
  let typing = new Typing();
  const shape = typing.classType("Shape");
  let r = typing.rec(shape);
  r.abstract = true;
  typing.setRec(shape, r);
  let arenas = new Arenas();
  const equalsBody = body(arenas, "Shape.equals", shape);
  const equals = instance(arenas, equalsBody, "Shape.equals");
  const entries: (readonly [ClassType, InstanceId])[] = [[shape, equals]];
  const equalities = new TypeMap<ClassType, InstanceId>(entries);
  const left: Expr = { id: 1, kind: "ident", name: "a", start: 10, end: 20 };
  const right: Expr = { id: 2, kind: "ident", name: "b", start: 10, end: 20 };
  const compare: Expr = {
    id: 3,
    kind: "binary",
    op: "===",
    left: left.clone(),
    right: right.clone(),
    start: 10,
    end: 20,
  };
  const held = typing.objectType([{ name: "s", type: shape }]);
  let tables = emptyTables(false);
  tables.types.set(left, held);
  tables.types.set(right, held);
  tables.types.set(compare, "boolean");
  const checkBody = body(arenas, "check");
  const caller = arenas.addInstance({
    body: checkBody,
    symbol: "check",
    bindings: new Map<string, Type>(),
    concrete: true,
    depth: 0,
    returns: "void",
    ...tables,
  }).id;
  const compiled = [caller];
  let shown = "";
  try {
    unreached(typing, equalities, arenas, compiled, (i) => i.id === equals);
  } catch (e) {
    if (e instanceof CompileError) {
      assert(
        e.message.includes(
          "abstract class 'Shape' can't reach 'Shape.equals' to compare them",
        ) &&
          e.start === 10 &&
          e.end === 20,
        `${e.message} at ${e.start}-${e.end}`,
      );
      shown = e.message;
    } else assert(false, e.message);
  }
  assert(
    shown !== "",
    "a comparison reaching an equals that isn't compiled is let through",
  );
  try {
    unreached(typing, equalities, arenas, compiled, (_i) => false);
  } catch (e) {
    assert(false, `refused with nothing dropped: ${e.message}`);
  }
});

// The sorted symbols of identity's instances in `ir`.
function symbols(ir: string): string[] {
  let found: string[] = [];
  for (const m of ir.matchAll(/^define .*@"(fsh\.identity#[0-9a-z.]+)"/gm))
    found.push(m[1]);
  return found.toSorted();
}

// An instance's symbol is its name and the FNV-1a digest of its type arguments, so it is the same
// in every compilation and every program, and differs when the arguments do.
test("instance symbols are stable and tell type arguments apart", () => {
  assert(
    digest("") === 0xcbf29ce484222325n.toString(36).slice(-6),
    `digest("") is ${digest("")}`,
  );
  assert(
    digest("a") === 0xaf63dc4c8601ec8cn.toString(36).slice(-6),
    `digest("a") is ${digest("a")}`,
  );
  const file = program("generics.fsh");
  const here = symbols(compiled(read(file), file));
  const other = symbols(compiled(read(file), file));
  assert(
    other.join(" ") === here.join(" "),
    `${other.join(" ")} against ${here.join(" ")}`,
  );
  assert(new Set<string>(here.clone()).size === 4, here.join(" "));
  let numbered: string[] = [];
  for (const s of here) if (/#\w+\.\d+$/.test(s)) numbered.push(s);
  assert(numbered.length === 0, numbered.join(" "));
});

test("a long type argument list is hashed whole, past the angle brackets its text holds", () => {
  const name = `C<{ op: ">=" | "<"; f: () => ${"x".repeat(200)} }>.m`;
  assert(/^C<#\w+>\.m$/.test(shortened(name)), shortened(name));
});

// How many statements the arena holds for `named` once a program's check has ended.
function statementsOf(named: string, plain: boolean): usize {
  const src = `
function unused<T>(x: T): T { return x; }
function used<T>(x: T): T { return x; }
function main() { console.log(used(1)); }`;
  let session = cachedSession();
  if (plain) session.plain = true;
  let looked: string[] = [];
  let count: usize = 0;
  try {
    const { checked } = checkedSource(
      newCompilation(session),
      program("class.fsh"),
      src,
      false,
      looked,
    );
    const arenas: Ref<Arenas> = checked.tables.arenas;
    for (let b: usize = 1; b <= arenas.bodyCount(); b++) {
      const body = arenas.bodyOf(b as BodyId);
      if (body.name === named) count += arenas.treeOf(body.tree).length;
    }
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
  return count;
}

// A build that checks once lets go of the bodies it never compiles; one checked again keeps them.
test("a plain check keeps the statements of only the bodies it compiles", () => {
  assert(statementsOf("main", true) === 1, "main lost its body");
  assert(statementsOf("used", true) === 1, "a called generic lost its body");
  assert(statementsOf("unused", true) === 0, "an uncalled generic is held");
  assert(statementsOf("unused", false) === 1, "a kept check lost a body");
});

// A generic class's instances read the statements of its definition, each body with its own
// signature.
test("a generic class's instances share its members' statements", () => {
  const src = `
class Box<T> {
  item: T;
  constructor(item: T) { this.item = item; }
  get(): Ref<T> { return this.item; }
}
function main() { console.log(new Box(1).get(), new Box("a").get()); }`;
  let looked: string[] = [];
  try {
    const { checked } = checkedSource(
      newCompilation(cachedSession()),
      program("class.fsh"),
      src,
      false,
      looked,
    );
    const arenas: Ref<Arenas> = checked.tables.arenas;
    let bodies = 0;
    let trees = new Set<usize>();
    for (let b: usize = 1; b <= arenas.bodyCount(); b++) {
      const body = arenas.bodyOf(b as BodyId);
      if (!body.name.startsWith("Box") || !body.name.endsWith(".get")) continue;
      bodies++;
      trees.add(body.tree);
    }
    assert(bodies > 2, `${bodies} bodies of get`);
    assert(trees.size === 1, `${trees.size} copies of its statements`);
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
});

// The program as written loses its bodies before any body is checked in a build that checks once.
// What still reads it, its marks and its classes' lifetimes, reads the same, and nothing a rebuild
// could start from is given back.
test("a plain check warns as a kept one does, and gives no parts to check again from", () => {
  const src = `
@allow("unused")
function quiet(): void { const spare = 1; }
function loud(): void { const heard = 1; }
class View<A extends Lifetime> {
  text: Ref<string, A>;
  constructor(text: Ref<string, A>) { this.text = text; }
  @allow("unused")
  size(): usize { const spare = 1; return this.text.length; }
  count(): usize { const heard = 1; return this.text.length; }
}
function main() {
  quiet();
  loud();
  const text = "abc";
  const view = new View(text);
  console.log(view.size() + view.count());
}`;
  let warned: string[][] = [];
  for (const plain of [false, true]) {
    let session = cachedSession();
    if (plain) session.plain = true;
    let looked: string[] = [];
    try {
      const { checked, parts } = checkedSourceKeeping(
        newCompilation(session),
        program("class.fsh"),
        src,
        false,
        looked,
        new Map<string, string>(),
        false,
      );
      assert((parts === undefined) === plain, "the parts kept");
      warned.push(checked.warnings.map((w) => `${w.start}: ${w.message}`));
    } catch (e) {
      assert(false, (e as { message: string }).message);
    }
  }
  assert(
    warned[0].length === 2 && warned[0].join("\n") === warned[1].join("\n"),
    `kept:\n${warned[0].join("\n")}\n--- plain\n${warned[1].join("\n")}`,
  );
});
