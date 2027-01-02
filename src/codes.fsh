import { liftsExplained } from "./lifts.fsh";

// Every diagnostic's code, as 'fishc explain' looks it up. A code names a kind of error, not one
// place that raises it, and keeps its meaning once given: new kinds take new numbers. Numbered
// by area:
//   E00xx syntax, lexing and editions
//   E01xx types: mismatches, inference, generics, unions, numbers and type-level functions
//   E02xx ownership and borrows: moves, borrows, lifetimes, mutability and copies
//   E03xx async and threads: await, lazy promises, Send, shared values, locks and Promise APIs
//   E04xx names and declarations: unknown and duplicate names, the top level, main, parameters
//   E05xx calls and members: argument counts, unknown members, std APIs and callbacks
//   E06xx control flow and errors: returns, throws, jumps, generators and match
//   E07xx classes, interfaces and enums
//   E08xx forms Fish doesn't support yet, and TypeScript forms Fish leaves out
//   E09xx modules, packages, manifests and lockfiles
//   E10xx interop: unsafe, C functions, libraries, Rust crates, JS packages and raw pointers
//   E11xx comptime, macros, decorators, quotes, tests and tags
//   W0xxx warnings
// A wrong argument count is E0501 for a function the program declares, and E0504 with the rest
// of a built-in's argument rules, since a built-in's message says what it takes.
// A code's one-line title, and for the common ones a longer explanation with a program that
// fails with the code and one that compiles.
export type Explained = {
  title: string;
  long?: { text: string; example?: string; fixed?: string };
};

export const CODES: Record<string, Explained> = {
  E0001: {
    title: "syntax error",
    long: {
      text: `The parser expected one thing and found another: a missing bracket, comma or operand, or a keyword in the wrong place. The message says what it expected and what it found.

TypeScript reports a syntax error here too. Fish parses all of TypeScript's syntax, plus 'match', '|>' and 'comptime', so code that parses as TypeScript parses here too.

To fix it, look at the caret and just before it for what is missing or extra.`,
      example: `function main() {
  console.log(1 +);
}`,
      fixed: `function main() {
  console.log(1 + 2);
}`,
    },
  },
  E0002: {
    title:
      "malformed token: an unterminated literal or comment, a bad escape, or an unexpected character",
  },
  E0003: { title: "invalid assignment or destructuring target" },
  E0004: { title: "a form written where it isn't allowed" },
  E0005: { title: "malformed edition directive" },
  E0006: {
    title: "a file in the TS-compat edition, which Fish doesn't compile",
  },
  E0007: {
    title:
      "a form only Fish has, which 'fishc check --portable' refuses since Bun can't run it",
  },

  E0101: {
    title: "mismatched types",
    long: {
      text: `A value's type doesn't fit where it is used: a string where a number is wanted, an object missing a field its type requires, a function whose parameters differ.

TypeScript reports the same mismatch as 'Type X is not assignable to type Y'. Fish has no 'any' to get around it, and its numbers have sized types, so an 'f64' doesn't fit an 'i64' either.

To fix it, give a value of the declared type, convert it, as in 'String(n)' or 'x as i64', or change the declaration.`,
      example: `function main() {
  const n: i64 = "five";
  console.log(n);
}`,
      fixed: `function main() {
  const n: i64 = 5;
  console.log(n);
}`,
    },
  },
  E0102: {
    title: "a condition that isn't a boolean",
    long: {
      text: `An 'if', a loop, '!', '&&' and '||' take a boolean. Fish has no truthiness: 0, "" and null aren't false, and a number or a string is never a condition.

In TypeScript, any value is truthy or falsy, so 'if (count)' means 'count !== 0' and 'if (name)' means the string isn't empty.

To fix it, write the comparison you mean: 'count !== 0', 's.length > 0', 'x !== null'.`,
      example: `function main() {
  const count = 3;
  if (count) console.log("some");
}`,
      fixed: `function main() {
  const count = 3;
  if (count !== 0) console.log("some");
}`,
    },
  },
  E0103: { title: "an operator applied to types it doesn't take" },
  E0104: {
    title: "a type that has to be written, since Fish can't work it out",
    long: {
      text: `Fish works a value's type out from what it is given, but some declarations give it nothing to work from: an empty array, a 'let' with no value, a function that calls itself, a generic call whose arguments don't say its type argument.

TypeScript would infer 'any' or 'never[]' for some of these. Fish needs a concrete type for every value, since it lays each one out in memory.

To fix it, write the type, as in 'const xs: string[] = []' or 'function f(n: i64): i64', or pass the type argument, as in 'JSON.parse<Point>(text)'.`,
      example: `function main() {
  const xs = [];
  console.log(xs.length);
}`,
      fixed: `function main() {
  const xs: string[] = [];
  console.log(xs.length);
}`,
    },
  },
  E0105: { title: "cannot find type" },
  E0106: { title: "wrong number of type arguments" },
  E0107: { title: "a type argument that doesn't satisfy its constraint" },
  E0108: {
    title:
      "an Option used without checking it, or checked when it is never empty",
    long: {
      text: `A value whose type includes 'null', an Option, is used as if it were there: an operator applied to it, or a method called on it. Or the opposite: '!', '?.' or '??' on a value that can never be null.

TypeScript with 'strictNullChecks' reports the first as 'Object is possibly null'; Fish always checks.

To fix it, check the value first with 'if (x !== null)', give a default with '??', or read through it with '?.'.`,
      example: `function main() {
  const m = new Map<string, i64>();
  const n = m.get("a");
  console.log(n + 1);
}`,
      fixed: `function main() {
  const m = new Map<string, i64>();
  const n = m.get("a");
  console.log((n ?? 0) + 1);
}`,
    },
  },
  E0109: {
    title: "a union used without narrowing it to one member",
    long: {
      text: `A value whose type is a union is used in a way only some of its members allow, such as assigning a field one member lacks.

TypeScript reports much the same thing. A Fish union is a tagged value that holds one member at a time, and narrowing says which; reading a field one member lacks is 'no such property', E0502, as in TypeScript.

To fix it, narrow the value first with 'typeof', 'instanceof', a comparison of a shared field, or 'match', then use it in that branch.`,
      example: `type Circle = { kind: "circle"; r: i64 };
type Square = { kind: "square"; side: i64 };
function grow(s: Mut<Circle | Square>) {
  s.r = 2;
}
function main() {
  let c: Circle | Square = { kind: "circle", r: 1 };
  grow(c);
}`,
      fixed: `type Circle = { kind: "circle"; r: i64 };
type Square = { kind: "square"; side: i64 };
function grow(s: Mut<Circle | Square>) {
  if (s.kind === "circle") s.r = 2;
}
function main() {
  let c: Circle | Square = { kind: "circle", r: 1 };
  grow(c);
}`,
    },
  },
  E0110: { title: "a number that doesn't fit its type" },
  E0111: { title: "a conversion between number types that has to be written" },
  E0112: { title: "a comparison between types that can't be equal" },
  E0113: { title: "a type or instance that would never end" },
  E0114: { title: "invalid type-level expression" },
  E0115: {
    title:
      "an interface or generic function type where a concrete type is needed",
  },
  E0116: { title: "a built-in type given the wrong type arguments" },
  E0117: { title: "a tuple's length or element index doesn't match" },
  E0118: { title: "a 'void' used as a value" },
  E0119: { title: "a value that can't be looped over or spread" },
  E0120: { title: "a computed key that isn't known while compiling" },

  E0201: {
    title: "use of a moved value",
    long: {
      text: `Assigning an array, an object or a class instance to another variable, or passing it to a function that takes it owned, moves it: the new owner has it, and the old name can't be used any more. Numbers, booleans and strings are copied instead, strings cheaply, since they share their text until one is changed.

In TypeScript, both names would refer to the same object, and a change through one would show through the other. Fish gives each value one owner, which is how it frees memory without a garbage collector.

To fix it, use the value through its new owner, borrow it instead (a parameter typed 'Ref<T>' or 'Mut<T>' borrows its argument), or hand over a copy with '.clone()'.`,
      example: `function main() {
  const a = [1, 2, 3];
  const b = a;
  console.log(a.length, b.length);
}`,
      fixed: `function main() {
  const a = [1, 2, 3];
  const b = a.clone();
  console.log(a.length, b.length);
}`,
    },
  },
  E0202: {
    title: "cannot move out of a borrowed value",
    long: {
      text: `A value is moved out of something that only borrows it: a field read out of a 'Ref' parameter, an element out of a borrowed array, a part of 'this' in a method that borrows 'this'. Moving it would leave the owner with a hole.

In TypeScript, reading a field gives another reference to the same object, so this is never an issue there.

To fix it, hand over a copy with '.clone()', borrow the part instead of moving it, or take the whole value owned.`,
      example: `class Bag {
  items: string[] = [];
}
function take(b: Ref<Bag>): string[] {
  return b.items;
}
function main() {
  const b = new Bag();
  console.log(take(b).length);
}`,
      fixed: `class Bag {
  items: string[] = [];
}
function take(b: Ref<Bag>): string[] {
  return b.items.clone();
}
function main() {
  const b = new Bag();
  console.log(take(b).length);
}`,
    },
  },
  E0203: {
    title: "conflicting borrows",
    long: {
      text: `A value is used while something else borrows it in a way that rules that use out: changed while it is borrowed, or borrowed mutably twice at once, as when the same value is passed as two 'Mut' arguments.

In TypeScript, two references to one object can both change it, and the result depends on the order of the changes. Fish allows many shared borrows or one mutable borrow at a time, which rules out that whole class of bug, and data races with it.

To fix it, end the first borrow before the second use, pass a copy, or restructure so one place makes the change.`,
      example: `type P = { x: i64 };
function two(a: Mut<P>, b: Mut<P>): i64 {
  return a.x + b.x;
}
function main() {
  let p: P = { x: 1 };
  console.log(two(p, p));
}`,
      fixed: `type P = { x: i64 };
function two(a: Mut<P>, b: Mut<P>): i64 {
  return a.x + b.x;
}
function main() {
  let p: P = { x: 1 };
  let q: P = { x: 2 };
  console.log(two(p, q));
}`,
    },
  },
  E0204: {
    title: "a borrowed value doesn't live long enough",
    long: {
      text: `A borrow is kept longer than the value it borrows lives: a reference to a block's local kept after the block, or a reference to a temporary kept after its statement.

In TypeScript, an object lives as long as anything refers to it, so this can't happen there. Fish frees a value when its owner's scope ends, so a reference can't outlive it.

To fix it, declare the value in an outer scope so it lives long enough, or keep an owned copy instead of a borrow.`,
      example: `function main() {
  let outer: string[] = [];
  const o: Mut<string[]> = outer;
  let h = { m: o };
  {
    let x: string[] = ["a"];
    const m: Mut<string[]> = x;
    h = { m: m };
  }
  h.m.push("b");
  console.log(h.m.length);
}`,
      fixed: `function main() {
  let outer: string[] = [];
  let x: string[] = ["a"];
  const o: Mut<string[]> = outer;
  let h = { m: o };
  {
    const m: Mut<string[]> = x;
    h = { m: m };
  }
  h.m.push("b");
  console.log(h.m.length);
}`,
    },
  },
  E0205: {
    title: "a variable used before it is assigned",
    long: {
      text: `A variable is read before every path that reaches the read has given it a value.

TypeScript reports the same thing as 'Variable is used before being assigned'.

To fix it, give the variable a value where it is declared, or on every branch before the read.`,
      example: `function main() {
  let n: i64;
  console.log(n);
}`,
      fixed: `function main() {
  let n: i64 = 0;
  console.log(n);
}`,
    },
  },
  E0206: {
    title: "cannot change a value through a shared reference",
    long: {
      text: `Something is changed through a shared reference, a 'Ref<T>' or a method's 'this' that is read-only. A shared reference only reads what it points at.

In TypeScript, a parameter can change the object it is given. Fish says in a function's signature whether it changes what it borrows, so callers know.

To fix it, take the value as 'Mut<T>' (or declare 'this: Mut<this>' on a method) so it may change it, and pass it a value that can be changed.`,
      example: `class Counter {
  n: i64 = 0;
}
function bump(c: Ref<Counter>) {
  c.n += 1;
}
function main() {
  let c = new Counter();
  bump(c);
  console.log(c.n);
}`,
      fixed: `class Counter {
  n: i64 = 0;
}
function bump(c: Mut<Counter>) {
  c.n += 1;
}
function main() {
  let c = new Counter();
  bump(c);
  console.log(c.n);
}`,
    },
  },
  E0207: {
    title: "cannot change a constant",
    long: {
      text: `A 'const' is assigned to, or a field of a 'const' is changed. A Fish 'const' is deeply immutable: nothing it holds can change.

In TypeScript, 'const' only stops the name from being reassigned, and the object it holds can still change.

To fix it, declare it with 'let' when it changes.`,
      example: `class Counter {
  n: i64 = 0;
}
function main() {
  const c = new Counter();
  c.n = 1;
  console.log(c.n);
}`,
      fixed: `class Counter {
  n: i64 = 0;
}
function main() {
  let c = new Counter();
  c.n = 1;
  console.log(c.n);
}`,
    },
  },
  E0208: { title: "cannot assign to a read-only property" },
  E0209: { title: "invalid lifetime" },
  E0210: {
    title: "a closure that captures a value in a way its use can't allow",
  },
  E0211: { title: "not possible through a Dyn" },
  E0212: { title: "a change that would only reach a temporary copy" },
  E0213: { title: "a value that can't be cloned" },
  E0214: {
    title: "a value with a '[Symbol.dispose]' method taken apart or copied",
    long: {
      text: `A class's '[Symbol.dispose]' method runs once, on the whole instance, when it is dropped. So an instance of such a class is only ever moved as a whole: a field can't be moved out of it, which would leave the disposer a value with a hole in it, and nothing may copy it behind its back.

Rust has the same rule for a type that implements Drop (its E0509). TypeScript has no moves, so the question never comes up there.

To fix it, clone the field you need, as in 'c.log.clone()', or give the class a method that hands out what you want and leaves the instance whole.`,
      example: `class Conn {
  log: string[];
  constructor() { this.log = ["opened"]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(this.log.length); }
}
export function keep(log: string[]) { console.log(log.length); }
function main() {
  const c = new Conn();
  keep(c.log);
}`,
      fixed: `class Conn {
  log: string[];
  constructor() { this.log = ["opened"]; }
  [Symbol.dispose](this: Mut<this>): void { console.log(this.log.length); }
}
export function keep(log: string[]) { console.log(log.length); }
function main() {
  const c = new Conn();
  keep(c.log.clone());
}`,
    },
  },
  E0215: {
    title: "a 'using' or 'await using' binding moved or assigned to",
    long: {
      text: `A 'using' declaration ties a value to its scope: the value's '[Symbol.dispose]()' method runs when that scope ends, on every way out. An 'await using' declaration does the same with the value's 'async [Symbol.asyncDispose]()' method, which it awaits there. So the value never leaves the binding. Passing it by value, returning it, storing it, or capturing it in a closure that holds it would move it to somewhere that outlives the scope, and assigning to the binding would replace it before the scope ends.

In TypeScript a 'using' binding can't be assigned to either, but a second reference to its value can escape the scope and be used after the value is disposed. Fish refuses the escape.

To fix it, lend the value: take a 'Ref<T>' or a 'Mut<T>' where it is passed. If the value has to outlive the scope, declare it with 'const' or 'let', which let it move.`,
      example: `class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log("closed"); }
}
function show(c: Conn) { console.log(c.name); }
function main() {
  using c = new Conn("db");
  show(c);
}`,
      fixed: `class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log("closed"); }
}
function show(c: Ref<Conn>) { console.log(c.name); }
function main() {
  using c = new Conn("db");
  show(c);
}`,
    },
  },

  E0301: {
    title: "async-only code outside an async function",
    long: {
      text: `'await', 'for await', 'spawn' and the timers run on Fish's async runtime, which runs inside an async function.

TypeScript reports a top-level 'await' outside a module, or one in a plain function, much the same way.

To fix it, make the function 'async', and 'main' too when the program awaits from it.`,
      example: `async function work(): Promise<i64> {
  return 1;
}
function main() {
  const n = await work();
  console.log(n);
}`,
      fixed: `async function work(): Promise<i64> {
  return 1;
}
async function main() {
  const n = await work();
  console.log(n);
}`,
    },
  },
  E0302: {
    title: "a Promise that is never awaited",
    long: {
      text: `An async function's call gives a Promise that does nothing until it is awaited: Fish's promises are lazy, so a call nobody awaits never runs.

In TypeScript, calling an async function starts it at once, and not awaiting it lets it run in the background.

To fix it, 'await' the call, or start it on its own with 'spawn(...)' when it should run alongside.`,
      example: `async function work() {
  console.log("working");
}
async function main() {
  work();
}`,
      fixed: `async function work() {
  console.log("working");
}
async function main() {
  await work();
}`,
    },
  },
  E0303: {
    title: "a value that can't cross to another thread",
    long: {
      text: `A value that can't safely cross to another thread is given to something that may run there: a 'spawn'ed task, a 'shared' value, a 'Channel'. A borrow of a local or a 'Cell' would let two threads reach the same memory without a lock, and a '@rust.local' Rust value stays on the thread that made it. A top-level 'const' is one value for the whole program, so one holding a 'Cell' or an 'Rc' can't be read by what a task, a timer or a server's handler runs.

TypeScript runs on one thread, so it has no such rule; Fish's runtime runs tasks on every core.

To fix it, give the task owned values (clone what it needs), and use 'Atomic', 'Lock' or 'shared' for state threads share.`,
      example: `async function first(xs: Ref<string[]>): Promise<string> {
  return xs[0];
}
async function main() {
  const names = ["a"];
  const name = await spawn(first(names));
  console.log(name);
}`,
      fixed: `async function first(xs: string[]): Promise<string> {
  return xs[0];
}
async function main() {
  const names = ["a"];
  const name = await spawn(first(names.clone()));
  console.log(name, names.length);
}`,
    },
  },
  E0304: {
    title:
      "a shared value or lock used in a way other tasks could see half done",
  },
  E0305: { title: "invalid use of a Promise, a task or the Promise API" },
  E0306: {
    title:
      "a task that can throw, spawned where its group can't pass the error on",
    long: {
      text: `A task spawned with 'group.spawn' can throw, but it is spawned somewhere other than the body of the closure given to 'taskGroup': inside a nested closure, or through a group handed to another function. A task's error surfaces where the group is awaited, as part of what the group's closure throws, and only that closure's own body, spawning into its own group, can say so.

TypeScript has no task groups; 'Promise.all' rejects with the first error whichever function built its list.

To fix it, spawn the task in the body of the closure given to 'taskGroup' (a loop or a branch there is fine), or catch the error inside the task with try/catch so it throws nothing.`,
      example: `class Refused {
  why: string;
  constructor(why: string) {
    this.why = why;
  }
}
async function save(n: i64): Promise<void> throws Refused {
  if (n > 1) throw new Refused("too many");
}
async function main() throws Refused {
  const ns = [0, 1];
  await taskGroup(async (group) => {
    ns.forEach((n) => group.spawn(save(n)));
  });
}`,
      fixed: `class Refused {
  why: string;
  constructor(why: string) {
    this.why = why;
  }
}
async function save(n: i64): Promise<void> throws Refused {
  if (n > 1) throw new Refused("too many");
}
async function main() throws Refused {
  const ns = [0, 1];
  await taskGroup(async (group) => {
    for (const n of ns) group.spawn(save(n));
  });
}`,
    },
  },

  E0401: {
    title: "cannot find name",
    long: {
      text: `A name is used that nothing in scope declares: a typo, a missing import, or a variable from another function.

TypeScript reports the same thing as 'Cannot find name'.

To fix it, check the spelling (the message suggests a near match when there is one), import the name, or declare it.`,
      example: `function main() {
  const total = 1;
  console.log(totl);
}`,
      fixed: `function main() {
  const total = 1;
  console.log(total);
}`,
    },
  },
  E0402: {
    title: "a name defined twice",
    long: {
      text: `Two declarations give the same name in one scope: two variables, two members of a class, two types.

TypeScript reports the same thing as 'Cannot redeclare' or 'Duplicate identifier'.

To fix it, rename one of them, or remove the one you don't need.`,
      example: `function main() {
  let a = 1;
  let a = 2;
  console.log(a);
}`,
      fixed: `function main() {
  let a = 1;
  let b = 2;
  console.log(a + b);
}`,
    },
  },
  E0403: { title: "a name used before its declaration" },
  E0404: {
    title: "something at the top level that only belongs in a function",
  },
  E0405: { title: "invalid or missing main()" },
  E0406: { title: "a declaration that needs its value where it is declared" },
  E0407: { title: "a name that is reserved" },
  E0408: { title: "invalid parameter list" },
  E0409: { title: "a local declaration that uses what it can't reach" },
  E0410: { title: "invalid overload signatures" },
  E0411: {
    title: "an invalid 'using' or 'await using' declaration",
    long: {
      text: `A 'using' declaration keeps one value to the end of its scope and runs the value's '[Symbol.dispose]()' method there. So it binds one plain name, its value is an instance of a class that declares '[Symbol.dispose]()', and it sits in a block of a function: a 'for' head ends with each pass of its loop, and with no block the program wrote.

An 'await using' declaration awaits the value's 'async [Symbol.asyncDispose]()' method there instead, so its class declares that one, and it sits where an 'await' at the end of its scope could: in an async function that is no generator, outside a match arm and a 'try' with a 'finally'. Straight in a 'switch' case it is refused as TypeScript refuses it, since a case's statements are no scope of their own.

TypeScript asks the same of the value, except that it also takes 'null' and 'undefined', which dispose nothing, and lets 'await using' fall back to '[Symbol.dispose]()'. Fish refuses those: handle the null first, and declare a value that has only '[Symbol.dispose]()' with 'using'.

To fix it, give the class a '[Symbol.dispose]()' method, or declare the value with 'const' when nothing has to run at the end of the scope.`,
      example: `class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
}
function main() {
  using c = new Conn("db");
  console.log(c.name);
}`,
      fixed: `class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log("closed"); }
}
function main() {
  using c = new Conn("db");
  console.log(c.name);
}`,
    },
  },

  E0412: {
    title:
      "a way out of an 'await using' scope where its disposer can't be awaited",
    long: {
      text: `An 'await using' declaration awaits its value's 'async [Symbol.asyncDispose]()' method on each ordinary way out of its scope: the scope's end, a 'return', a 'break' or 'continue' that leaves it, and an error thrown through it. Fish writes that 'await' where the way out is, so the way out has to be a place an 'await' can stand.

A 'return', 'break' or 'continue' inside a 'try' that has a 'finally' is no such place yet. Neither is one where another variable of the same name hides the binding, nor one written straight after a label with no block around it.

The ordinary ways out are the only ones that await the disposer. When the task panics, or its Promise is dropped before it finishes, nothing is awaited: the value is dropped like any other, which runs its '[Symbol.dispose]()' method when its class declares one too. A class whose release must not be skipped declares both: the awaited one stands in for the other on an ordinary way out, and the other runs alone on a panic or a drop.

To fix it, leave the scope from outside the 'try': keep what the 'try' worked out in a variable, and return it after the 'try'.`,
      example: `class Conn {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> { console.log("closed"); }
}
async function work(): Promise<i64> {
  await using c = new Conn();
  try {
    return 1;
  } finally {
    console.log("done");
  }
}
async function main() {
  const n = await work();
  console.log(n);
}`,
      fixed: `class Conn {
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> { console.log("closed"); }
}
async function work(): Promise<i64> {
  await using c = new Conn();
  let n = 0;
  try {
    n = 1;
  } finally {
    console.log("done");
  }
  return n;
}
async function main() {
  const n = await work();
  console.log(n);
}`,
    },
  },

  E0501: {
    title: "wrong number of arguments",
    long: {
      text: `A function is called with more or fewer arguments than its parameters take.

TypeScript reports the same thing as 'Expected N arguments, but got M'.

To fix it, pass one argument per required parameter, or make a parameter optional with '?' or a default.`,
      example: `function add(a: i64, b: i64): i64 {
  return a + b;
}
function main() {
  console.log(add(1));
}`,
      fixed: `function add(a: i64, b: i64): i64 {
  return a + b;
}
function main() {
  console.log(add(1, 2));
}`,
    },
  },
  E0502: {
    title: "no such property or method",
    long: {
      text: `A field or method is used that the value's type doesn't have, or that Fish's std doesn't provide for it yet.

TypeScript reports the same thing as 'Property x does not exist on type T'.

To fix it, check the spelling (the message suggests a near match when there is one), or add the field or method to the type.`,
      example: `function main() {
  const p = { x: 1, y: 2 };
  console.log(p.z);
}`,
      fixed: `function main() {
  const p = { x: 1, y: 2 };
  console.log(p.y);
}`,
    },
  },
  E0503: {
    title:
      "a value called that isn't a function, or a function used without calling it",
  },
  E0504: { title: "invalid arguments to a built-in function" },
  E0505: { title: "'?.' on something that is always there" },
  E0506: { title: "a callback that doesn't fit what it is given to" },
  E0507: { title: "no overload matches" },
  E0508: { title: "invalid use of a regex" },
  E0509: { title: "a type that can't be read from or written to JSON" },
  E0510: { title: "a value that can't be printed or formatted" },
  E0511: {
    title: "invalid typed route handler",
    long: {
      text: `A handler given to a Router says its types: a second parameter is the type the request's body is read as from JSON, and a written return type that isn't a Response is what the handler answers with, as JSON or, for a type with 'intoResponse()', as the response it makes. A StateRouter's handler takes the router's state second and the body third. Such a handler takes at most those parameters, writes the body's type, and takes no body on a GET route, since a GET request carries none.

Hono and Express handlers read the body themselves, with 'await c.req.json()' or a body parser, and nothing checks it against a type.

To fix it, take the request alone or the request and the body, write the body's type, and add a route that reads a body with 'post', 'put' or 'patch'.`,
      example: `type NewUser = { name: string };
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users", async (_req, body: NewUser): Promise<NewUser> => body);
}`,
      fixed: `type NewUser = { name: string };
async function main(): Promise<void> {
  let app = new Router();
  app.post("/users", async (_req, body: NewUser): Promise<NewUser> => body);
}`,
    },
  },
  E0512: { title: "a router client of something that isn't a router in sight" },
  E0513: {
    title:
      "a route that never runs, or whose requests only the order of routes decides",
  },
  E0514: {
    title:
      "request data reaching the text of an SQL query, a shell command or raw HTML",
    long: {
      text: `A value read from a request, its URL, headers, parameters or body, reaches a place that reads text as code: the SQL text of a query std:sqlite, bun:sqlite, std:postgres or std:mysql runs, a transaction's too, the command 'execSync' or 'spawnSync("sh", ["-c", command])' gives a shell (seen only where the shell, its options and the array are literals in the call), or the markup 'Html.raw' takes as it is. Whoever sends the request then decides what the query, the command or the page does. Data is followed through variables, concatenation, templates, arrays, objects, the functions it is passed to and the closures that capture it. A value whose type can hold no text, such as a number parsed from the request, or one chosen from literals, holds none of it.

TypeScript checks no such thing; injection there is found by review, linters or at run time.

To fix it, pass the value as a bound parameter ('?' or '$1', with the value in the parameters), run a program with 'execFileSync(file, args)', which passes each argument without a shell, or escape text for HTML with std:xml's 'escapeXml' or by writing it in JSX. For a value the program has checked itself, as against an allowlist or a pattern, 'trusted(value, reason)' gives it back marked as safe.`,
      example: `function page(req: Ref<Request>): Html {
  return Html.raw("<p>" + req.path + "</p>");
}
function main() {
  console.log(page(new Request("http://localhost/hi")).toString());
}`,
      fixed: `import { escapeXml } from "std:xml";
function page(req: Ref<Request>): Html {
  return Html.raw("<p>" + escapeXml(req.path) + "</p>");
}
function main() {
  console.log(page(new Request("http://localhost/hi")).toString());
}`,
    },
  },
  E0515: { title: "an API version whose response changed with no converter" },
  E0516: { title: "an invalid topology file" },
  E0517: {
    title: "a JSX link or form that no route serves",
    long: {
      text: `An '<a>' whose href, or a '<form>' whose action, is written from the site's root, as a string or a template, is checked against the routes the program adds to std's Router once every body is checked. The path, its query and fragment left out, must reach a route for the method the link is followed with: GET for a link, the form's method for a form, GET when it names none. A value a template computes stands for any segment. A path 'static', 'docs', 'openapi' or 'ws' serves counts as a route. A form posting to a handler that says its body's type submits only that type's fields, a hidden input aside, and, when every field is written in the form, each field the type requires. Nothing is checked while a route's router, path or prefix is only known when the program runs.

TypeScript checks no such thing: a link to a route that was renamed is found by clicking it.

To fix it, link to a path a route serves, with the method it answers, and name the form's fields as the handler's body type does. A path written as a variable is not checked.`,
      example: `function link(): Html {
  return <a href="/user/1">me</a>;
}
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response("user " + req.param("id")));
  console.log(link().toString());
}`,
      fixed: `function link(): Html {
  return <a href="/users/1">me</a>;
}
async function main(): Promise<void> {
  let app = new Router();
  app.get("/users/:id", async (req) => new Response("user " + req.param("id")));
  console.log(link().toString());
}`,
    },
  },

  E0601: {
    title: "a path that ends without giving a value",
    long: {
      text: `A function says it returns a value, but some path through its body reaches the end without returning one.

TypeScript reports the same thing as 'Function lacks ending return statement and return type does not include undefined' (TS2366); its 'noImplicitReturns' option is stricter still.

To fix it, return a value on every path, often by adding a final 'return' or an 'else'.`,
      example: `function sign(n: i64): i64 {
  if (n > 0) return 1;
  if (n < 0) return -1;
}
function main() {
  console.log(sign(2));
}`,
      fixed: `function sign(n: i64): i64 {
  if (n > 0) return 1;
  if (n < 0) return -1;
  return 0;
}
function main() {
  console.log(sign(2));
}`,
    },
  },
  E0602: {
    title: "an error thrown where it isn't handled or declared",
    long: {
      text: `An error can be thrown somewhere that doesn't handle it or declare it. In Fish, errors are values a function's type states: a function that can throw says 'throws E' after its return type, and its callers catch the error or declare it in turn.

In TypeScript, any function may throw anything, and nothing in its type says so.

To fix it, declare it, as in 'function f(): i64 throws Error', or catch it with try/catch.`,
      example: `function half(n: i64): i64 {
  if (n % 2 !== 0) throw new Error("odd");
  return n / 2;
}
function main() {
  console.log(half(4));
}`,
      fixed: `function half(n: i64): i64 throws Error {
  if (n % 2 !== 0) throw new Error("odd");
  return n / 2;
}
function main() {
  try {
    console.log(half(4));
  } catch (e) {
    console.log(e.message);
  }
}`,
    },
  },
  E0603: { title: "a catch that can never run" },
  E0604: { title: "a jump with nowhere to go" },
  E0605: { title: "a return that doesn't fit where it is" },
  E0606: { title: "invalid use of a generator or 'yield'" },
  E0607: {
    title:
      "a match that doesn't cover every case, or a pattern that can't match",
  },
  E0608: { title: "a switch with more than one default" },
  E0610: {
    title: "a '@constantTime' function depends on a secret in control flow, indexing, or variable-time work",
  },
  E0611: {
    title: "a '@signalSafe' function performs an operation that is not async-signal-safe",
  },
  E0612: {
    title: "a verified contract could not be proved or was refuted by the SMT solver",
  },
  E0613: {
    title: "a '@noalloc' function allocates on the heap",
    long: {
      text: `A function marked '@noalloc' must not perform heap allocation directly or through any
function it calls. Heap allocations include heap-backed 'new' expressions (such as 'Map', 'Set',
or 'Array'), dynamic array literals, string concatenation or interpolation, growing collection
methods such as 'push', closures, bigint operations, and 'Dyn' boxing. Stack-allocated value types
such as plain object literals, tuples, 'FixedArray', 'Atomic', 'Cell', and plain value classes
with non-allocating constructors are permitted.

To fix it, keep data in stack primitives, tuples, plain value objects, or 'FixedArray', or move
allocation out of the '@noalloc' function and pass pre-allocated buffers by 'Ref' or 'Mut'.`,
      example: `@noalloc
function build(n: i64): i64[] {
  return [n, n + 1];
}

function main() {
  console.log(build(1).length);
}`,
      fixed: `@noalloc
function sum(a: i64, b: i64): i64 {
  return a + b;
}

function main() {
  console.log(sum(1, 2));
}`,
    },
  },
  E0609: {
    title: "a '@noPanic' function may panic",
    long: {
      text: `A function marked '@noPanic' is proven unable to panic, by reasoning about the range of
each integer it computes. Every place codegen guards with a panic has to be shown unreachable: an
overflowing '+', '-', '*', '**' or unary '-', a shift by a negative amount or by the type's width
or more, a division or remainder by zero or of the least value by -1, an index outside its array,
'!' on undefined, an 'assert' that may fail, and an 'as' to a refinement or a union member. The
proof holds for debug builds, where overflow panics, so the mark means the same in release.

A '@noPanic' function may call only other '@noPanic' functions, each proven on its own, and std's
integer 'wrapping', 'checked' and 'saturating' methods, 'Math.min' and 'Math.max'. An 'await' must
be of a '@noPanic' async function's promise.

What the language calls by itself counts too: a '[Symbol.dispose]' as a value is dropped or
overwritten, an 'equals' behind '===', a 'from' that wraps an error, the first read of a 'lazy'
const. These can't be marked, so each is proven where it runs. A value whose disposer can't be
proven may still pass through, as long as it is returned or handed on rather than dropped.
A parameter only read can be taken as a 'Ref', which drops nothing.

Reading a top-level const made on its first read, since it couldn't be computed while compiling,
is refused by 'fishc build'; 'fishc check' doesn't compute consts, so it doesn't report it.

What a check proved is forgotten once the value is changed or lent as 'Mut'.

The ranges come from integer types, 'Range<min, max>' refinements, constants, conditions checked
on the way, and array lengths compared against. Running out of memory or stack isn't a panic and
isn't covered.

Rust has no built-in check like this; crates such as 'no-panic' get the same guarantee from the
linker after optimizing.

To fix it, check the value first, so the condition narrows its range, or use a 'wrapping',
'checked' or 'saturating' method where overflow is expected.`,
      example: `@noPanic
function add(a: u8, b: u8): u8 {
  return a + b;
}

function main() {
  console.log(add(1, 2));
}`,
      fixed: `@noPanic
function add(a: u8, b: u8): u8 {
  return a.saturatingAdd(b);
}

function main() {
  console.log(add(1, 2));
}`,
    },
  },
  E0701: { title: "invalid use of an abstract class or member" },
  E0702: { title: "a class that doesn't implement what it says it does" },
  E0703: { title: "a constructor that doesn't set up its object first" },
  E0704: { title: "a subclass that conflicts with the class it extends" },
  E0705: { title: "invalid getter or setter" },
  E0706: { title: "invalid static member" },
  E0707: { title: "invalid enum" },
  E0708: { title: "'this' or 'super' where there is none" },
  E0709: { title: "a private or protected member used from outside" },
  E0710: {
    title:
      "a '[Symbol.dispose]' or '[Symbol.asyncDispose]' method that can't be a disposer, or one called by hand",
    long: {
      text: `A class's '[Symbol.dispose]' method is its disposer: Fish runs it exactly once, when an instance is dropped, before the instance's fields are. That is at the end of the scope that owns it, when it is overwritten, when what holds it is dropped, and when a panic unwinds past it.

Nothing calls a disposer with arguments or reads what it gives, so it takes no parameters and no type parameters, returns nothing, and can't be static, async or a generator. A drop has nowhere to send an error, so it declares no 'throws'. It borrows the instance, as 'this: Mut<this>' or read-only, and never takes it over with 'Own<this>', since the drop goes on to free the fields.

Calling it by hand, as in 'x[Symbol.dispose]()', is an error too: the drop would run it a second time. In TypeScript the call is how a value is disposed early; in Fish, end the value instead, by letting it go out of scope or moving it into a function.

A class's 'async [Symbol.asyncDispose]' method is its async disposer, which an 'await using' declaration awaits on each ordinary way out of its scope. It is async and returns 'Promise<void>', takes no parameters or type parameters, borrows the instance, and can't be static or a generator. It may declare 'throws': the function the scope is in takes the error. Nothing but 'await using' awaits it, so a call by hand is an error here too, and a drop never runs it: a panic, or a Promise dropped before it finishes, runs '[Symbol.dispose]()' alone, when the class declares that too.`,
      example: `class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log("closed " + this.name); }
}
function main() {
  const c = new Conn("db");
  c[Symbol.dispose]();
}`,
      fixed: `class Conn {
  name: string;
  constructor(name: string) { this.name = name; }
  [Symbol.dispose](this: Mut<this>): void { console.log("closed " + this.name); }
}
function end(c: Conn) { console.log("ending " + c.name); }
function main() {
  const c = new Conn("db");
  end(c);
  console.log("after");
}`,
    },
  },

  E0801: {
    title: "a form Fish doesn't support yet",
    long: {
      text: `The code uses a form that parses, since Fish parses all of TypeScript, but that Fish doesn't compile yet. The message names the form, and usually what to write instead.

In TypeScript, the form is valid.

To fix it, rewrite it with what the message suggests. The help line under the error names the feature that will lift the form and what to write until then, as the list below does for every form. Running 'fishc survey' over a TypeScript project lists the forms it uses that Fish doesn't support yet.`,
      example: `function main() {
  const last = (1, 2);
  console.log(last);
}`,
      fixed: `function main() {
  const last = 2;
  console.log(last);
}`,
    },
  },
  E0802: {
    title: "a TypeScript form Fish leaves out",
    long: {
      text: `The code uses a TypeScript form that Fish leaves out on purpose, such as 'var', or changing a string in place.

In TypeScript, the form is valid.

To fix it, write it the way the message says: 'let' or 'const' for 'var', a new string for a changed one. 'fishc lint' finds these forms in TypeScript code and fixes many of them.`,
      example: `function main() {
  var n = 1;
  console.log(n);
}`,
      fixed: `function main() {
  let n = 1;
  console.log(n);
}`,
    },
  },

  E0803: { title: "a form the js target doesn't compile yet" },
  E0804: { title: "a form the C backend doesn't compile yet" },

  E0901: { title: "cannot find the file or package an import names" },
  E0902: { title: "an import of a name its module doesn't export" },
  E0903: { title: "an import that crosses a package's boundary" },
  E0904: { title: "a manifest that isn't valid TOML" },
  E0905: { title: "invalid manifest" },
  E0906: { title: "a dependency that can't be resolved or verified" },
  E0907: { title: "an import that clashes with another name in its file" },
  E0908: { title: "a Node built-in Fish doesn't have, or uses differently" },
  E0909: { title: "a source file larger than the compiler takes" },
  E0910: {
    title: "a dependency using a capability it doesn't state or isn't granted",
    long: {
      text: `A dependency may only reach outside the program, to files, the network, other processes, C or unsafe code, when its own fish.toml lists that capability and the program's fish.toml grants it. What a package reaches itself is charged to it: in its functions, in a static method it calls on a type it was given, and in what its macros write.

What a package's functions return is trusted, as any library's is: the program chooses what to do with it. So is a macro that only stands around a function of the program's: it may log, time, check the arguments, answer for a body that failed, or return or throw first, and then the body never runs. What it calls after the body may throw too, so a caller that tries again runs the body again.

A macro is charged for what the program's own function does when it takes the body apart, runs it in a loop or more than once, has a 'throw' of its own or gives another result after it, changes what it works with, or, in a class that acts, adds members or uses 'this'.

To fix it, grant the capability if the package should have it, have the macro keep the body whole and in one place, or move the code that acts into a function without the macro.`,
    },
  },
  E0911: {
    title:
      "an import of data Fish can't embed: JSON that isn't valid, text that isn't UTF-8, a name from an embedded file, an OpenAPI document it can't read, or another type",
  },
  E0912: {
    title:
      "a use of another package's unstable API whose feature isn't enabled",
  },
  E0913: {
    title:
      "an import of 'build:' with no build script, or a build script that failed",
  },
  E0914: {
    title:
      "an isolated or sandboxed module using unsafe code, FFI, raw pointers, or an ungranted ambient capability",
    long: {
      text: `A module compiled with '--sandbox' or marked isolated in fish.toml runs without ambient authority. It may not use 'unsafe' blocks or expressions, 'declare function', '@c' structs, raw pointers ('Ptr', 'MutPtr', 'ptrOf', 'mutPtrOf', 'nullPtr'), 'rust:' crates, 'npm:'/'pkg:' packages, 'std:ffi', or ambient host capabilities (filesystem, network, process spawning, environment variables, process control, OS metadata, stdio, runtime introspection, or nested execution engines) unless explicitly granted.

To fix it, pass any needed authority explicitly as typed capability parameters (such as interfaces or closures from the host), or explicitly grant the capability with '--allow-cap <name>' or in fish.toml.`,
    },
  },
  E0915: {
    title: "an import that violates a declared module boundary in fish.toml",
    long: {
      text: `A package's fish.toml declares module boundaries under [boundaries] that restrict which layers may reach which other layers, directly or transitively. An import in this package crosses a forbidden boundary.

The error names the source layer, the target layer, the violated rule, and the exact import chain from the source file to the forbidden target.

To fix it, remove or invert the offending import, move shared types or helpers into an allowed lower layer, or update the [boundaries] rules in fish.toml.`,
    },
  },

  E1001: { title: "an operation that needs 'unsafe'" },
  E1002: { title: "invalid C function declaration" },
  E1003: { title: "a function a library can't export to C" },
  E1004: { title: "invalid Rust crate declaration or use" },
  E1005: { title: "a value that can't cross between Fish and JS" },
  E1006: { title: "invalid use of a raw pointer" },
  E1007: { title: "invalid C struct" },

  E1101: { title: "comptime code that failed while compiling" },
  E1102: { title: "invalid comptime parameter or block" },
  E1103: { title: "invalid macro" },
  E1104: { title: "invalid decorator or derive" },
  E1105: { title: "invalid quote" },
  E1106: { title: "invalid test" },
  E1107: { title: "invalid tagged template" },
  E1108: { title: "invalid @durable function" },
  E1109: {
    title: "a sql template that doesn't fit the schema fish.toml names",
  },
  E1110: { title: "a JSX class the stylesheet fish.toml names doesn't define" },
  E1111: { title: "a zod schema with no Fish type" },
  E1112: {
    title:
      "a directory Router.static can't embed: one not named in place, outside the package, not listed under [comptime] reads, or too large",
  },
  E1120: {
    title:
      "a message catalog std:i18n can't read, or a translation that doesn't fit the source's messages",
  },
  E1121: {
    title:
      "a type assertion that doesn't hold: 'expectType' given a type other than 'true'",
  },
  E1122: {
    title:
      "a '// fish-expect-error' comment whose error doesn't happen, or that names no error code",
  },
  E1123: {
    title:
      "a frontend router.frontend can't bundle or serve: an entry that can't be read, one of Node's own modules imported, or too large",
  },
  E1124: {
    title:
      "a 'fishc eval' file whose default export isn't a value a configuration format can write",
  },
  E1125: {
    title:
      "an invalid @memo function: one that isn't a plain top-level function with typed parameters, or that does I/O, reads the clock or randomness, or uses state other code shares",
  },
  E1126: {
    title:
      "an invalid @states union: one that isn't a type alias of a union of classes its file declares",
  },
  E1127: {
    title:
      "an invalid @client island: must decorate a non-generic synchronous component function with JSON-serializable props",
  },
  E1128: {
    title:
      "an invalid @kernel function: one with unsupported GPU parameter or return types, heap allocation, strings, closures, exceptions, syscalls, or recursion",
  },

  W0001: {
    title: "unused binding",
    long: {
      text: `A variable or parameter is declared and never used. It is a warning, so the program still builds.

TypeScript reports the same thing with 'noUnusedLocals' and 'noUnusedParameters'.

To fix it, remove it, or name it with a leading '_' when it is unused on purpose.`,
      example: `function main() {
  const unused = 1;
  console.log(2);
}`,
      fixed: `function main() {
  const _unused = 1;
  console.log(2);
}`,
    },
  },
  W0002: { title: "unreachable code" },
  W0013: {
    title: "unused import",
    long: {
      text: `A file imports a name that nothing in it uses: no expression, type or decorator names it, and
the file doesn't export it again. A type-only import, 'import type' or 'import { type T }', and an
import for its side effects alone, 'import "./setup"', are never warned about. It is a warning, so
the program still builds.

TypeScript reports the same thing with 'noUnusedLocals'.

To fix it, remove the name from the import, or the whole import when it names nothing else.`,
      example: `import { basename, dirname } from "node:path";

function main() {
  console.log(basename("/tmp/a.txt"));
}`,
      fixed: `import { basename } from "node:path";

function main() {
  console.log(basename("/tmp/a.txt"));
}`,
    },
  },
  W0014: {
    title: "a 'let' that could be a 'const'",
    long: {
      text: `A 'let' is never assigned again, no field of it is written, and nothing borrows it mutably or
calls a method on it that changes it, so 'const' could declare it. A 'const' says at the
declaration that the value never changes, which a reader of a 'let' has to check by reading every
use. It is a style warning, so it warns only where the program turns it on: a
'// fish-warn prefer-const' comment turns it on for the rest of the file, and
'@warn("prefer-const")' on a function, a method or a class for the whole declaration. It is a
warning, so the program still builds.

It doesn't warn where 'const' would give the variable another type, as a 'let' of a string literal
holds any string and a 'const' of one only that string.

ESLint's 'prefer-const' and Rust's 'unused_mut' are the same lint.

To fix it, declare the variable with 'const'.`,
      example: `// fish-warn prefer-const
function main() {
  let total = 1 + 2;
  console.log(total);
}`,
      fixed: `// fish-warn prefer-const
function main() {
  const total = 1 + 2;
  console.log(total);
}`,
    },
  },
  W0015: {
    title: "a private member or file-local declaration nothing uses",
    long: {
      text: `A function, class, type, interface or enum that its file neither exports nor names anywhere
outside its own declaration can't be reached, and neither can a '#x' or 'private' field its class
never reads, or a private method it never calls. What a macro writes, a test names and a derive
reads counts as a use. It is a warning, so the program still builds.

A name that starts with '_' is meant to go unused and isn't warned about, and neither is 'main'.

TypeScript's 'noUnusedLocals' and Rust's 'dead_code' are the same lint; turn it off as 'dead-code'.

To fix it, remove the declaration, or export it when another file is meant to use it.`,
      example: `function helper(): i64 {
  return 1;
}
function main() {
  console.log(2);
}`,
      fixed: `function main() {
  console.log(2);
}`,
    },
  },
  W0016: {
    title: "a value overwritten before anything reads it",
    long: {
      text: `A 'let' or an '=' gives a variable a value that every path from there assigns again before
anything reads it, so the value is never used and the work computing it is wasted. It often means
a read was meant to come between the two, or the second assignment was meant for another variable.
It is a warning, so the program still builds.

A value still unread where the function returns, throws or ends isn't warned about here, and
neither is a variable a closure captures, since the closure may read it at any time.

Rust's 'unused_assignments' and ESLint's 'no-useless-assignment' are the same lint; turn it off as
'dead-store'.

To fix it, remove the first assignment, or read the value before assigning again.`,
      example: `function main() {
  let total = 0;
  total = 1 + 2;
  console.log(total);
}`,
      fixed: `function main() {
  const total = 1 + 2;
  console.log(total);
}`,
    },
  },
  W0017: {
    title: "a regex pattern whose quantifiers nest or overlap",
    long: {
      text: `A regex pattern that leaves Fish's own matcher repeats a part that itself repeats, as '(a+)+',
or has quantifiers that can match the same characters one after the other or as two options of
one repeat, as '\\d+\\d+' and '(\\w|\\d)+'. The same text then has many ways to match, and when
a match fails a backtracking matcher tries every one of them: exponentially many for a nested
repeat, so a few dozen characters can hang the program. Fish's own matcher runs in linear time,
so a regex it runs never warns; the pattern warns where a backtracking one may run it: a regex's
'.source', a string given to a JS package, and a string a file exports. It is a warning, so the
program still builds.

ESLint's 'regexp/no-super-linear-backtracking' and the 'safe-regex' check are the same lint; turn
it off as 'regex-blowup'.

To fix it, write the pattern so each character has one way to match: '(a+)+' is 'a+', and
'(\\w|\\d)+' is '\\w+'.`,
      example: `export const NAME = "^(a+)+$";
function main() {
  console.log(NAME);
}`,
      fixed: `export const NAME = "^a+$";
function main() {
  console.log(NAME);
}`,
    },
  },
  W0018: {
    title: "changes to a copy of a Map's value that are lost",
    long: {
      text: `'let p = m.get(key)' gives a copy of the value the Map holds, where TypeScript gives the
value itself. This one is changed and then neither read nor put back, so the changes go nowhere.
It is a warning, so the program still builds; turn it off as 'lost-copy'.

To fix it, change the value where the Map holds it, or put the copy back with 'set'.`,
      example: `type Player = { score: i64 };

function main() {
  let players = new Map<string, Player>();
  players.set("ada", { score: 1 });
  let ada = players.get("ada")!;
  ada.score = 5;
  console.log(players.get("ada")!.score);
}`,
      fixed: `type Player = { score: i64 };

function main() {
  let players = new Map<string, Player>();
  players.set("ada", { score: 1 });
  players.get("ada")!.score = 5;
  console.log(players.get("ada")!.score);
}`,
    },
  },
  W0022: {
    title: "a change a closure that took its copy earlier doesn't see",
    long: {
      text: `An async arrow, a timer's callback and a closure kept to run later each take their own copy of
a number, a string or another value that copies, when they are made. In TypeScript they read the
variable itself, so a change made to it afterwards reaches them. Here it doesn't, and something
after this change runs such a closure. It is a warning, so the program still builds; turn it off as
'stale-copy'.

Once an async closure has been called, only what it reads after its first 'await' warns, as
TypeScript's has read the rest by then.

To fix it, keep the value in an 'Atomic', or a 'Lock' for one that isn't an integer or a boolean, in
a 'shared' value: the closure holds a 'clone()' of it, so both use the same one. Write 'move' before
the closure if it is meant to keep the value it had.`,
      example: `async function main(): Promise<void> {
  let count: i64 = 0;
  const report = async () => console.log(count);
  count = 5;
  await report();
}`,
      fixed: `async function main(): Promise<void> {
  const state = shared({ count: new Atomic(0) });
  const seen = state.clone();
  const report = async () => console.log(seen.count.load());
  state.count.store(5);
  await report();
}`,
    },
  },
  // Given by a js build alone, so it has no example another build warns about.
  W0023: {
    title: "functions a js build leaves running",
    long: {
      text: `'Promise.race' and 'Promise.any' give the first result, and 'Promise.all' fails with the first
error, as do 'withTimeout' and others of std's that use them. A native build then drops the other
functions, which stops each at the 'await' it is waiting on. JavaScript has no way to stop one, so in
a module '--target js' writes each runs to its end: what it does after its 'await' still happens, its
'finally' runs when it ends, the program ends only after it does, and an error it throws by then is
lost, as with any JavaScript promise. It is a warning, so the module is still written; turn it off as
'unstopped'.

If what such a function does later mustn't happen, have it check for that itself after each 'await',
as with a flag in an object it was given that the caller sets once it stops waiting, or await the
functions one at a time.`,
    },
  },
  W0003: { title: "a route left out of the OpenAPI document" },
  W0005: {
    title: "a reference-counted type that can hold itself",
    long: {
      text: `In a file in the reference-counted edition, '// @fish-edition rc', a field of one of the file's
types leads back to that type, so objects can hold each other in a cycle. Reference counting never
frees a cycle: each object in it keeps the next one's count above zero. It is a warning, so the
program still builds.

To fix it, make one link of the cycle a 'Weak', which reaches the object through 'upgrade()' without
keeping it alive, as a child's link to its parent usually is.`,
      example: `// @fish-edition rc
class Node {
  next: Node | null = null;
}`,
      fixed: `// @fish-edition rc
class Node {
  next: Weak<Node> = new Weak<Node>();
}`,
    },
  },
  // Raised by 'fishc db check' from a plan, never while compiling, so it has no example to build.
  W0019: {
    title:
      "a query that reads a whole table: a filter no index serves, or no filter",
  },
  W0011: {
    title: "a parameter typed like Rust's '&T'",
    long: {
      text: `A parameter's type starts with '&', as Rust writes a borrow. In TypeScript a leading '&' starts
an intersection, and an intersection of one type is that type, so the parameter takes its argument
owned: the caller's value moves into the call and can't be used after it. It is a warning, so the
program still builds.

To fix it, write the borrow Fish's way: 'Ref<T>' for Rust's '&T', 'Mut<T>' for '&mut T'.`,
      example: `function len(xs: &string[]): usize {
  return xs.length;
}`,
      fixed: `function len(xs: Ref<string[]>): usize {
  return xs.length;
}`,
    },
  },
  W0006: {
    title: "a use of a deprecated declaration",
    long: {
      text: `A call, 'new', or accessor use reaches a function, method, constructor or accessor whose JSDoc
comment has a '@deprecated' tag, or a class whose JSDoc does. The warning repeats the tag's note,
which usually names what to use instead. It is a warning, so the program still builds.

TypeScript's editors strike such uses through and report them as deprecated.

To fix it, use what the note suggests.`,
      example: `/** @deprecated use 'total' */
function sum(a: i64, b: i64): i64 { return a + b; }
function total(a: i64, b: i64): i64 { return a + b; }

function main() {
  console.log(sum(1, 2));
}`,
      fixed: `/** @deprecated use 'total' */
function sum(a: i64, b: i64): i64 { return a + b; }
function total(a: i64, b: i64): i64 { return a + b; }

function main() {
  console.log(total(1, 2));
}`,
    },
  },
  W0010: {
    title: "a binding shadowing an outer one",
    long: {
      text: `A binding is declared with the name of one from an outer scope that is still in reach, so the
inner one hides it until its scope ends. It warns only where the program turns it on: a
'// fish-warn shadow' comment turns it on for the rest of the file, and '@warn("shadow")' on a
function, a method or a class for the whole declaration. A name starting with '_' never warns.
It is a warning, so the program still builds.

ESLint's 'no-shadow' and Clippy's 'shadow_unrelated' are the same lint.

To fix it, rename one of the two.`,
      example: `// fish-warn shadow
function main() {
  const total = 3;
  for (let i = 0; i < 2; i++) {
    const total = i * 2;
    console.log(total);
  }
  console.log(total);
}`,
      fixed: `// fish-warn shadow
function main() {
  const total = 3;
  for (let i = 0; i < 2; i++) {
    const doubled = i * 2;
    console.log(doubled);
  }
  console.log(total);
}`,
    },
  },
  W0009: {
    title: "a suppression that turns nothing off",
    long: {
      text: `A '// fish-ignore-next-line <name>' comment, which turns a warning off on the line after it, or an
'@allow("<name>")' on a function, a method or a class, which turns it off in the whole declaration,
names a warning that isn't given there, or a name that is no warning or 'fishc lint' rule. A
warning is named as 'unused', 'unreachable', 'blocking', 'rc-cycle', 'deprecated',
'unused-throws', 'must-use', 'unused-import', 'prefer-const', 'dead-code', 'dead-store', 'regex-blowup', 'lost-copy', 'stale-copy', 'deep-copy', 'external-date', 'int-division' or 'sequential-promise', or by its code, as 'W0001'; a lint rule by its id, as 'R3'. It is a
warning, so the program still builds.

ESLint reports the same with '--report-unused-disable-directives'.

To fix it, remove the suppression, or the name it no longer needs.`,
      example: `function main() {
  // fish-ignore-next-line unused
  console.log(1);
}`,
      fixed: `function main() {
  console.log(1);
}`,
    },
  },
  W0008: {
    title: "a dropped value '@mustUse' marks",
    long: {
      text: `A call's result is dropped, as a statement of its own, when '@mustUse' marks the function or
method called, or the class of what it gives. The mark's note, as in '@mustUse("check the
status")', says why it matters. It is a warning, so the program still builds.

Rust's '#[must_use]' is the same mark.

To fix it, use the result, or write 'void' before the call to drop it on purpose.`,
      example: `@mustUse("it doesn't change n")
function doubled(n: i64): i64 {
  return n * 2;
}

function main() {
  let n = 3;
  doubled(n);
  console.log(n);
}`,
      fixed: `@mustUse("it doesn't change n")
function doubled(n: i64): i64 {
  return n * 2;
}

function main() {
  let n = 3;
  n = doubled(n);
  console.log(n);
}`,
    },
  },
  W0007: {
    title: "a throws clause nothing in the function can throw",
    long: {
      text: `A function or method declares what it throws, with a 'throws' clause or a JSDoc '@throws' tag,
but no 'throw' in it and no call it makes can raise an error to its caller. Every caller still has to
catch or pass on an error that never comes. It is a warning, so the program still builds.

A clause others must match is left alone: an exported function's, an interface method's, an
override's and that of a method an override replaces.

To fix it, remove the clause.`,
      example: `function half(n: i64): i64 throws string {
  return n / 2;
}

function main() {
  try {
    console.log(half(4));
  } catch {
    console.log("unreached");
  }
}`,
      fixed: `function half(n: i64): i64 {
  return n / 2;
}

function main() {
  console.log(half(4));
}`,
    },
  },
  W0004: {
    title: "a blocking call in an async function",
    long: {
      text: `An async function calls a function that blocks its thread until it returns, directly or through
sync functions that call it. While it blocks, no other task scheduled on that thread runs. std
marks its blocking functions with '@blocking': the '*Sync' file system, zlib, password and
child_process functions and 'sleepSync'. A program may mark its own, including a C function a
'declare function' names. It is a warning, so the program still builds.

An async 'main' calling a blocking function itself doesn't warn: it runs before any task it
starts, so there is nothing yet to hold up. A sync function it calls that blocks still warns.

Node and Bun don't report this; Rust's async runtimes give the same advice.

To fix it, run the call on the blocking pool with 'spawnBlocking', which nothing inside warns
about, or call the async version of the function.`,
      example: `import { readFileSync } from "node:fs";

async function load(): Promise<u8[]> throws IoError {
  return readFileSync("config.toml");
}

async function main() throws IoError {
  const text = await load();
  console.log(text.length);
}`,
      fixed: `import { readFileSync } from "node:fs";

async function load(): Promise<u8[]> throws IoError {
  return await spawnBlocking(() => readFileSync("config.toml"));
}

async function main() throws IoError {
  const text = await load();
  console.log(text.length);
}`,
    },
  },
  W0021: { title: "a message one locale's catalog has and another lacks" },
  // Given by a js build alone, as W0023 is.
  W0024: {
    title: "an export the js target leaves out of the module",
    long: {
      text: `A module '--target js' writes for a program with a 'main' gives JavaScript the names the program
exports. One it can't give, such as a generic function, whose every type of argument has an instance
of its own, or a function using what only the native runtime has, is left out, and the program itself
still runs. The message says why. It is a warning, so the module is still written; turn it off as
'js-export'. A library, built with '--lib', is refused instead, since its exports are all it is for.

To give JavaScript the name, export what the message suggests, as one function for each type.`,
    },
  },
  W0025: {
    title: "a binding that implicitly deep-copies a value read through a reference",
    long: {
      text: `A 'const' or 'let' binding initialized from a non-Copy value read through a 'Ref<T>' or
'Mut<T>' reference deep-copies the value unless it is bound as 'Ref<T>'. It is a warning, so the
program still builds; turn it off as 'deep-copy'.

To fix it, annotate the binding with 'Ref<T>' to borrow instead of copying, or call '.clone()' if
an owned copy is intended.`,
      example: `class Bag {
  items: i64[];
  constructor(items: i64[]) { this.items = items; }
  view(this: Ref<this>): Ref<Bag> { return this; }
  total(this: Ref<this>): i64 {
    const items = this.view().items;
    return items.length as i64;
  }
}

function main() {
  const b = new Bag([1, 2, 3]);
  console.log(b.total());
}`,
      fixed: `class Bag {
  items: i64[];
  constructor(items: i64[]) { this.items = items; }
  view(this: Ref<this>): Ref<Bag> { return this; }
  total(this: Ref<this>): i64 {
    const items: Ref<i64[]> = this.view().items;
    return items.length as i64;
  }
}

function main() {
  const b = new Bag([1, 2, 3]);
  console.log(b.total());
}`,
    },
  },
  W0026: {
    title: "new Date(text) given text from outside the program",
    long: {
      text: `In Fish, 'new Date(text)' panics when 'text' is not a valid ISO 8601 or HTTP date, where
JavaScript returns an Invalid Date. Passing text that came from a request, a file, or the
environment can crash the program on malformed input. It is a warning, so the program still builds;
turn it off as 'external-date'.

To fix it, parse the text with 'Date.parse(text)', check for null, and pass the timestamp to
'new Date(ms)'.`,
      example: `function main() {
  const raw = process.env.START_AT ?? "";
  const d = new Date(raw);
  console.log(d.toISOString());
}`,
      fixed: `function main() {
  const raw = process.env.START_AT ?? "";
  const ms = Date.parse(raw);
  if (ms === null) return;
  const d = new Date(ms);
  console.log(d.toISOString());
}`,
    },
  },
  W0027: {
    title: "a whole-number division whose result is used as a decimal",
    long: {
      text: `Dividing two integers in Fish gives a whole number, dropping the fractional part before it is
scaled, formatted with 'toFixed', 'toPrecision' or 'toExponential', converted with 'as number' or
'as f64', or passed to 'Math.round', 'Math.ceil' or 'Math.floor'. For example, '((1 / 3) * 100).toFixed(1)'
evaluates to "0.0" instead of "33.3". It is a warning, so the program still builds; turn it off as
'int-division'.

To keep the fractional part, convert the operands to 'f64' before dividing.`,
      example: `function pct(done: i64, total: i64): string {
  return ((done / total) * 100).toFixed(1);
}`,
      fixed: `function pct(done: i64, total: i64): string {
  return (((done as f64) / (total as f64)) * 100).toFixed(1);
}`,
    },
  },
  W0028: {
    title: "a promise kept and awaited only after other async work",
    long: {
      text: `In JavaScript, calling an async function starts it immediately, so storing two promises and
awaiting them afterwards runs them at once. In Fish, futures are lazy and do not start until
awaited, so awaiting a stored promise after another promise is made or other work is awaited
runs them one after the other instead. It is a warning, so the program still builds; turn it off
as 'sequential-promise'.

To run them together, pass them to 'Promise.all([...])' or start the call eagerly with 'spawn(...)'.`,
      example: `async function pair(): Promise<i64[]> {
  const a = load(1);
  const b = load(2);
  return [await a, await b];
}`,
      fixed: `async function pair(): Promise<i64[]> {
  return await Promise.all([load(1), load(2)]);
}`,
    },
  },
  W0029: {
    title: "a value mutated through one name while still used through another",
    long: {
      text: `Two names point to the same object or collection, and one of them mutates it while the other
name is still read or mutated afterwards. In TypeScript this creates hidden shared-state bugs;
in Fish, assignment moves ownership so the same code is rejected.

To fix it, copy the value before mutating (with spread syntax, '.slice()', 'structuredClone()',
or '.clone()'), or finish reading through the first name before handing ownership to the second.`,
      example: `function bump(items: number[]): number {
  const alias = items;
  alias.push(1);
  return items.length;
}`,
      fixed: `function bump(items: number[]): number {
  const copy = items.slice();
  copy.push(1);
  return items.length + copy.length;
}`,
    },
  },
  W0030: {
    title: "a value used or mutated after being handed off or transferred",
    long: {
      text: `A resource or value is read or mutated after being closed, disposed, destroyed, released,
transferred (such as via 'postMessage(..., [buf])'), sent, or stored into a container and then
mutated through the old name. After a handoff the value may be detached, closed, or owned by
the receiver.

To fix it, stop using the variable after handing it off, clone it before storing or sending it,
or reassign the variable to a fresh value before reusing it.`,
      example: `function sendBuf(worker: Worker, buf: ArrayBuffer): number {
  worker.postMessage(buf, [buf]);
  return buf.byteLength;
}`,
      fixed: `function sendBuf(worker: Worker, buf: ArrayBuffer): number {
  const len = buf.byteLength;
  worker.postMessage(buf, [buf]);
  return len;
}`,
    },
  },
  W0031: {
    title: "a collection mutated while being iterated over",
    long: {
      text: `A collection is mutated inside a 'for...of', 'for...in', or array callback ('forEach', 'map',
'filter', etc.) that is iterating over the same collection (or an alias of it). Mutating while
iterating can skip elements, loop forever, or violate borrow rules when ported to Fish.

To fix it, iterate over a shallow copy ('items.slice()' or '[...items]'), or collect changes into
a separate array and apply them after the loop.`,
      example: `function duplicate(items: number[]) {
  for (const x of items) {
    items.push(x);
  }
}`,
      fixed: `function duplicate(items: number[]) {
  for (const x of items.slice()) {
    items.push(x);
  }
}`,
    },
  },
  W0020: {
    title: "a database query inside a loop over query results",
    long: {
      text: `A query to std:sqlite or std:postgres is made inside a loop over the rows another query returned:
a 'for...of' over them, a counting 'for' whose test reads them, or a callback given to one of
their array methods such as 'map' or 'forEach'. It runs once per row, so a page of 100 rows makes
101 round trips to the database, the N+1 query problem. It is a warning, so the program still
builds. A query made by a function the loop calls isn't followed.

ORMs such as Rails' Bullet and Django's tooling report the same pattern at runtime.

To fix it, fetch the related rows together: a join, or one query with 'IN (...)' over the ids,
grouped in the program afterwards. In GraphQL resolvers, batch the lookups with a DataLoader.`,
      example: `import { Database, RowError, SqliteError } from "std:sqlite";

type User = { id: i64; name: string };
type Post = { title: string };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open("blog.db");
  const users = await db.query<User>("select id, name from users");
  for (const u of users) {
    const posts = await db.query<Post>("select title from posts where author = ?", [u.id]);
    console.log(u.name, posts.length);
  }
}`,
      fixed: `import { Database, RowError, SqliteError } from "std:sqlite";

type Count = { name: string; posts: i64 };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open("blog.db");
  const counts = await db.query<Count>(
    "select users.name, count(posts.author) as posts from users left join posts on posts.author = users.id group by users.id",
  );
  for (const c of counts) console.log(c.name, c.posts);
}`,
    },
  },
  W0012: {
    title: "state left half-changed if a future is cancelled at an await",
    long: {
      text: `An async function changes state that outlives its future, through 'this' or a parameter it
borrows or shares, before an 'await', and changes it again after. A future is cancelled by being
dropped at the await it waits on, as 'Promise.race', a timeout or an aborted task drops it, and
then only the first change happens: a connection taken from a pool and never put back, a count
raised and never lowered. It is a warning, so the program still builds.

A change after the await that uses what the await gave, such as appending the bytes a read
returned, doesn't warn: it consumes the result rather than completing the first change. Nor does
a change in a branch that returns before the await.

Rust's async code has the same hazard, which its documentation calls cancel safety; Node and Bun
don't cancel promises.

To fix it, make both changes on one side of the await, or undo the first with a 'using' guard,
whose disposal runs when the future is dropped.`,
      example: `async function work(gauge: shared<{ inside: Atomic<i64> }>): Promise<void> {
  gauge.inside.add(1);
  await sleep(10);
  gauge.inside.sub(1);
}

async function main() {
  await work(shared({ inside: new Atomic(0) }));
}`,
      fixed: `class Inside {
  gauge: shared<{ inside: Atomic<i64> }>;
  constructor(gauge: shared<{ inside: Atomic<i64> }>) {
    this.gauge = gauge;
    this.gauge.inside.add(1);
  }
  [Symbol.dispose](): void {
    this.gauge.inside.sub(1);
  }
}

async function work(gauge: shared<{ inside: Atomic<i64> }>): Promise<void> {
  using _inside = new Inside(gauge.clone());
  await sleep(10);
}

async function main() {
  await work(shared({ inside: new Atomic(0) }));
}`,
    },
  },
};

// What 'fishc explain' prints for `code`, or undefined when no code is that.
export function explain(code: string): string | undefined {
  const name = code.toUpperCase();
  const found = CODES[name];
  if (found === undefined) return undefined;
  const head = `${name}: ${found.title}`;
  if (found.long === undefined)
    return `${head}\n\nThis code has no longer explanation yet; its message says what went wrong and what to change.`;
  const indent = (text: string) =>
    text
      .split("\n")
      .map((line) => `    ${line}`)
      .join("\n");
  const fails = name.startsWith("W") ? "warns" : "fails";
  const lifts = name === "E0801" ? `\n\n${liftsExplained()}` : "";
  // One that takes several packages to show has no program here.
  const { text, example, fixed } = found.long;
  if (example === undefined || fixed === undefined) return `${head}\n\n${text}`;
  return `${head}\n\n${text}\n\nFor example, this ${fails}:\n\n${indent(example)}\n\nand this compiles:\n\n${indent(fixed)}${lifts}`;
}

// The explanation of `code` without its examples, in markdown, as an editor's hover shows it, or
// undefined for a code 'fishc explain' doesn't know.
export function explainShort(code: string): string | undefined {
  const name = code.toUpperCase();
  const found = CODES[name];
  if (found === undefined) return undefined;
  const head = `**${name}**: ${found.title}`;
  return found.long === undefined ? head : `${head}\n\n${found.long.text}`;
}

// What 'fishc explain' prints with no code: every code and its title, one per line, in order.
export function explainAll(): string {
  let codes = Object.keys(CODES);
  codes.sort();
  return codes.map((code) => `${code}: ${CODES[code]!.title}`).join("\n");
}
