// case: tuple_rest_functions_and_methods
// expect: a:1
// expect: 0
// expect: p:2:true
// expect: x:0 x:9
// expect: v:4
// expect: r:3
// expect: B:k:7 C:c:2
// expect: spread:42 p:5:false
// Tuple-typed rest parameters on top-level functions, methods, constructors, and with spreads.
function takePair(...args: [string, i64]): string {
  const [s, n] = args;
  return `${s}:${n}`;
}

function takeEmpty(...args: []): usize {
  return args.length;
}

function withLead(prefix: string, ...args: [i64, boolean]): string {
  return `${prefix}:${args[0]}:${args[1]}`;
}

function takeOpt(...args: [string, i64?]): string {
  return `${args[0]}:${args[1] ?? 0}`;
}

function takeVar(...args: [string, ...i64[]]): string {
  return `${args[0]}:${args.length}`;
}

function takeReadonly(...args: readonly [string, i64]): string {
  return `${args[0]}:${args[1]}`;
}

class Box {
  label: string;
  constructor(...args: [string, i64]) {
    this.label = `${args[0]}:${args[1]}`;
  }
  fmt(...args: [string, i64]): string {
    return `${this.label}:${args[0]}:${args[1]}`;
  }
}

function main() {
  console.log(takePair("a", 1));
  console.log(takeEmpty());
  console.log(withLead("p", 2, true));
  console.log(takeOpt("x"), takeOpt("x", 9));
  console.log(takeVar("v", 1, 2, 3));
  console.log(takeReadonly("r", 3));
  const b = new Box("B", 0);
  const c = new Box("c", 2);
  console.log(`B:${b.fmt("k", 7).slice(4)} C:${c.label}`);
  const pair: [string, i64] = ["spread", 42];
  const tail: [i64, boolean] = [5, false];
  console.log(takePair(...pair), withLead("p", ...tail));
}
// case: tuple_rest_arrows_and_function_types
// expect: a:1 b:2 c:3 d:4 e:5 f:6 g:7
// expect: cap:z:9 lead:8:true 0
// expect: g=1 d=2
// Tuple-typed rest parameters on arrows, function types, function values, and interface methods.
type PairFn = (...args: [string, i64]) => string;

function takePair(...args: [string, i64]): string {
  const [s, n] = args;
  return `${s}:${n}`;
}

function takePos(s: string, n: i64): string {
  return `${s}:${n}`;
}

const topRest: PairFn = (...args) => `${args[0]}:${args[1]}`;
const topPos: PairFn = (s, n) => `${s}:${n}`;
const topToPos: (s: string, n: i64) => string = (...args: [string, i64]) =>
  `${args[0]}:${args[1]}`;

function apply(f: PairFn, s: string, n: i64): string {
  return f(s, n);
}

interface Formatter {
  fmt(...args: [string, i64]): string;
}

class MyFmt implements Formatter {
  fmt(...args: [string, i64]): string {
    return `${args[0]}=${args[1]}`;
  }
}

function useFmt<F extends Formatter>(f: F): string {
  return f.fmt("g", 1);
}

function useDyn(f: Dyn<Formatter>): string {
  return f.fmt("d", 2);
}

function main() {
  const arrow = (...args: [string, i64]): string => `${args[0]}:${args[1]}`;
  const fnFromRest: PairFn = takePair;
  const fnFromPos: PairFn = takePos;
  const posFromRest: (s: string, n: i64) => string = takePair;
  console.log(
    arrow("a", 1),
    fnFromRest("b", 2),
    fnFromPos("c", 3),
    posFromRest("d", 4),
    topRest("e", 5),
    topPos("f", 6),
    apply((...args: [string, i64]) => `${args[0]}:${args[1]}`, "g", 7),
  );
  const prefix = "cap";
  const cap = (...args: [string, i64]): string => `${prefix}:${args[0]}:${args[1]}`;
  const withLead = (p: string, ...args: [i64, boolean]): string =>
    `${p}:${args[0]}:${args[1]}`;
  const empty = (...args: []): usize => args.length;
  console.log(cap("z", 9), withLead("lead", 8, true), empty());
  console.log(useFmt(new MyFmt()), useDyn(new MyFmt()));
}
// case: tuple_rest_wrong_count_few
// error: type '[string, i64]' has 2 elements, but this literal has 1
function takePair(...args: [string, i64]): string { return `${args[0]}:${args[1]}`; }
function main() { takePair("a"); }
// case: tuple_rest_wrong_count_many
// error: type '[string, i64]' has 2 elements, but this literal has 3
function takePair(...args: [string, i64]): string { return `${args[0]}:${args[1]}`; }
function main() { takePair("a", 1, true); }
// case: tuple_rest_wrong_element_type
// error: type 'i64' is not assignable to type 'string'
function takePair(...args: [string, i64]): string { return `${args[0]}:${args[1]}`; }
function main() { takePair(1, "a"); }
// case: tuple_rest_non_tuple_e0408
// error: a rest parameter takes an array of the values, as in '...args: i64[]'
function bad(...args: i64): void {}
function main() {}
// case: tuple_rest_fn_type_non_tuple_e0408
// error: a rest parameter takes an array of the values, as in '...args: string[]'
type Bad = (...args: string) => void;
function main() {}
