// Every `fishc lint` rule, as `fishc lint --list` and `fishc lint --explain <rule>` show it: the
// migration rules in `src/migrate.fsh`, then the ownership rules `src/needless.fsh` applies to
// native files. An auto rule's hits are fixed by `--fix`, a guided one's are for a person to
// rewrite, and a reject rule's need a redesign, as Fish has nothing like the construct.
export type LintRule = {
  id: string;
  kind: "auto" | "guided" | "reject" | "note";
  title: string;
  text: string;
  example: string;
  fixed: string;
};

export const LINT_RULES: LintRule[] = [
  {
    id: "A1",
    kind: "auto",
    title: "var becomes const or let",
    text: `'var' is scoped to its function and hoisted, which Fish's block-scoped bindings aren't. The fix makes it 'const' when nothing assigns it again, else 'let'. Where the difference in scoping could matter, as when it is used before its declaration or outside its block, the hit is guided instead, saying why.`,
    example: `var count = 0;
var name = "fish";
count += 1;`,
    fixed: `let count = 0;
const name = "fish";
count += 1;`,
  },
  {
    id: "A2",
    kind: "auto",
    title: "null and undefined unions become Option",
    text: `Fish has one way to say a value may be absent: 'Option<T>', written 'T | null' or 'T | undefined' as in TypeScript. A union with null or undefined becomes an Option of the other members, while optional '?' on parameters and fields stays optional so callers can omit them.`,
    example: `function greet(title: string | null | undefined, name?: string) {}`,
    fixed: `function greet(title: Option<string>, name?: string) {}`,
  },
  {
    id: "A3",
    kind: "auto",
    title: "== and != become === and !==",
    text: `Fish has no loose equality and no coercions between types, so '==' and '!=' are written '===' and '!=='. Comparing with null still asks whether an Option is absent.`,
    example: `if (a == b) {}`,
    fixed: `if (a === b) {}`,
  },
  {
    id: "A4",
    kind: "auto",
    title: "a top-level let counter becomes a const Atomic",
    text: `A Fish program's top level holds no mutable bindings, since any task on any thread could change one. A top-level 'let' holding an integer, changed only by '++', '--', '+=' or '-=' and otherwise read, becomes a const 'Atomic', updated with 'add' and 'sub' and read with 'load()'.`,
    example: `let hits = 0;
function hit() { hits++; }
function shown(): i64 { return hits; }`,
    fixed: `const hits = new Atomic(0);
function hit() { hits.add(1); }
function shown(): i64 { return hits.load(); }`,
  },
  {
    id: "A5",
    kind: "auto",
    title: "an object parameter only read becomes a Ref borrow",
    text: `In Fish a parameter typed as an object takes ownership of what is passed, so the caller can't use it afterwards. A parameter the function only reads through its fields, or passes on, is borrowed instead, as 'Ref<T>', marked '/* fish: review */' for you to confirm and then remove. A marker still in the file is reported under this rule until it is removed.`,
    example: `function area(r: Rect): number { return r.w * r.h; }`,
    fixed: `function area(r: Ref<Rect> /* fish: review */): number { return r.w * r.h; }`,
  },
  {
    id: "A6",
    kind: "auto",
    title: "an object parameter changed becomes a Mut borrow",
    text: `As for A5, but for a parameter whose fields the function changes: it is borrowed mutably, as 'Mut<T>', so the change is seen by the caller, as it was in TypeScript. The marker asks you to confirm it, and is reported under this rule until it is removed.`,
    example: `function grow(r: Rect) { r.w += 1; }`,
    fixed: `function grow(r: Mut<Rect> /* fish: review */) { r.w += 1; }`,
  },
  {
    id: "A7",
    kind: "auto",
    title: "a method changing its object takes this: Mut<this>",
    text: `A Fish method borrows its object read-only unless it says otherwise. A method that changes its object's fields takes 'this: Mut<this>' as its first parameter, marked for review; one returning 'this' to chain returns 'Mut<this>'.`,
    example: `class Counter {
  n: i64 = 0;
  bump() { this.n++; }
}`,
    fixed: `class Counter {
  n: i64 = 0;
  bump(this: Mut<this> /* fish: review */) { this.n++; }
}`,
  },
  {
    id: "A8",
    kind: "auto",
    title: "JSON.parse(s) as T becomes JSON.parse<T>(s)",
    text: `A cast doesn't check anything in TypeScript, but Fish's 'JSON.parse<T>' checks the text against T while parsing, and throws when it doesn't fit. The type moves from the cast into the call.`,
    example: `const user = JSON.parse(text) as User;`,
    fixed: `const user = JSON.parse<User>(text);`,
  },
  {
    id: "A9",
    kind: "auto",
    title: "function expressions become arrow functions",
    text: `Fish's closures are arrow functions; a function expression is one only when it doesn't use its own 'this', 'arguments' or 'new.target', isn't a generator and doesn't call itself by name. Such an expression becomes an arrow function.`,
    example: `const double = function (x: i64) { return x * 2; };`,
    fixed: `const double = (x: i64) => { return x * 2; };`,
  },
  {
    id: "A10",
    kind: "auto",
    title: "a relative .ts import names the file's .fsh name",
    text: `A ported file's Fish name ends in '.fsh', and an import names the file it means. A relative import of a '.ts' file names its '.fsh' file instead, and 'fishc lint --fix' renames a linted '.ts' file to its '.fsh' name. When both files are there, which one to import is yours to choose, and the hit is guided.`,
    example: `import { parse } from "./parse.ts";`,
    fixed: `import { parse } from "./parse.fsh";`,
  },
  {
    id: "A11",
    kind: "auto",
    title:
      "a dictionary read gets '!' when tsconfig.json doesn't check indexed access",
    text: `With 'noUncheckedIndexedAccess' off in tsconfig.json, TypeScript takes a dictionary's entry as there when it is read. Fish reads it as an Option, so a TS-compat file's read that isn't tested, defaulted or written gets '!', which panics when the entry is missing.`,
    example: `function count(d: Record<string, i64>, k: string) { return d[k] + 1; }`,
    fixed: `function count(d: Record<string, i64>, k: string) { return d[k]! + 1; }`,
  },
  {
    id: "A12",
    kind: "auto",
    title: "an import through tsconfig.json's paths names the path",
    text: `Fish doesn't read tsconfig.json's 'paths', so a TS-compat file's import of a name 'paths' maps is written as the relative path it names.`,
    example: `import { db } from "@app/db";`,
    fixed: `import { db } from "./src/db";`,
  },
  {
    id: "A13",
    kind: "auto",
    title: "a data-only interface becomes a type alias",
    text: `In Fish, an interface is a polymorphic trait for classes to implement and cannot be held directly in a Map or array as a concrete record. An interface with only fields that no class implements and nothing merges with or extends into a non-data interface becomes a 'type' alias instead; an 'extends' between data-only interfaces becomes an intersection.`,
    example: `interface Todo {
  id: number;
  title: string;
  done?: boolean;
}`,
    fixed: `type Todo = {
  id: number;
  title: string;
  done?: boolean;
};`,
  },
  {
    id: "A14",
    kind: "auto",
    title: "new Date(text) becomes Date.parse(text) with a null check",
    text: `In JavaScript, 'new Date(text)' gives an Invalid Date when 'text' can't be parsed, whereas in Fish it panics. When 'text' isn't written as a literal in the code, parse it with 'Date.parse(text)', check for null, and pass the timestamp to 'new Date(ms)'. Where the next statement checks 'isNaN(d.getTime())' or 'Number.isNaN(d.getTime())', 'fishc lint --fix' rewrites it automatically.`,
    example: `const d = new Date(input);
if (isNaN(d.getTime())) return null;
return d.toISOString();`,
    fixed: `const dMs = Date.parse(input);
if (dMs === null) return null;
const d = new Date(dMs);
return d.toISOString();`,
  },
  {
    id: "A15",
    kind: "auto",
    title:
      "32-bit bitwise truncation and wrapping shifts become std:math helpers",
    text: `In JavaScript, bitwise operators truncate numbers to 32-bit integers and wrap left shifts at 32 bits, whereas Fish runs bitwise operators at 64 bits and panics on signed integer overflow. 'x | 0', '0 | x', '~~x' and 'x >>> 0' become 'toInt32(x)' and 'toUint32(x)' from 'std:math' under 'fishc lint --fix'. Non-constant or overflowing left shifts ('<<', '<<=') are guided to 'shl32(x, n)' when 32-bit wrapping is intended; flag-joining 'a | b' and small constant bitmasks like '1 << 3' are left alone.`,
    example: `function djb2(s: string): i64 {
  let h: i64 = 5381;
  for (let i: usize = 0; i < s.length; i++) {
    h = ((h << 5) + h + s.charCodeAt(i)) | 0;
  }
  return h >>> 0;
}`,
    fixed: `import { shl32, toInt32, toUint32 } from "std:math";
function djb2(s: string): i64 {
  let h: i64 = 5381;
  for (let i: usize = 0; i < s.length; i++) {
    h = toInt32(shl32(h, 5) + h + (s.charCodeAt(i) as i64));
  }
  return toUint32(h);
}`,
  },
  {
    id: "A16",
    kind: "auto",
    title:
      "truthiness tests, .filter(Boolean) and || fallbacks become explicit comparisons",
    text: `Fish has no implicit truthiness: conditions and '!' take booleans, and '||' takes two booleans. Using the checker's type for each expression, 'fishc lint --fix' and 'fishc port' rewrite 'if (t)', 'if (!t)', 'while (t)', 't ? a : b', '!!t', '.filter(Boolean)' and 'x || d' into explicit comparisons ('!== null', '.length > 0', '!== 0', '=== true') or nullish coalescing ('??').`,
    example: `function label(name: string, freq: Record<string, i64>, w: string): string {
  if (!name) return "empty";
  const count = freq[w] || 0;
  return \`\${name}: \${count}\`;
}`,
    fixed: `function label(name: string, freq: Record<string, i64>, w: string): string {
  if (name.length === 0) return "empty";
  const count = freq[w] ?? 0;
  return \`\${name}: \${count}\`;
}`,
  },
  {
    id: "G1",
    kind: "guided",
    title: "any: choose a concrete type",
    text: `'any' turns type checking off, which Fish doesn't do. Choose a concrete type, a union, 'unknown' narrowed with 'typeof' or 'instanceof' before use, or the dynamic 'Json' value for data whose shape is only known while running.`,
    example: `function show(v: any) { console.log(v.name); }`,
    fixed: `function show(v: { name: string }) { console.log(v.name); }`,
  },
  {
    id: "G2",
    kind: "guided",
    title: "a promise dropped un-awaited",
    text: `A Fish future runs only when it is awaited, so a call whose promise is dropped does nothing. Add 'await', or wrap the call in 'spawn()' to run it on its own.`,
    example: `async function main() {
  save(data);
}`,
    fixed: `async function main() {
  await save(data);
}`,
  },
  {
    id: "G3",
    kind: "guided",
    title: "a number used as a count or an index",
    text: `A Fish 'number' is a 64-bit float, as in JavaScript, but counting and indexing are integer work. Make a count 'i64', and an index 'usize'.`,
    example: `let total: number = 0;
for (let i = 0; i < xs.length; i++) total += xs[i];`,
    fixed: `let total: i64 = 0;
for (let i: usize = 0; i < xs.length; i++) total += xs[i];`,
  },
  {
    id: "G4",
    kind: "guided",
    title: "class extends with the base used as a type",
    text: `Fish embeds a base class in its subclass, so a subclass can't stand in where its base is expected. When the base is also used as a type, extract an interface for what the classes share, and have each class implement it.`,
    example: `class Shape { area(): f64 { return 0; } }
class Square extends Shape { side: f64 = 1; area(): f64 { return this.side * this.side; } }
function total(shapes: Shape[]) {}`,
    fixed: `interface Shape { area(): f64; }
class Square implements Shape { side: f64 = 1; area(): f64 { return this.side * this.side; } }
function total(shapes: Shape[]) {}`,
  },
  {
    id: "G5",
    kind: "guided",
    title: "instanceof a class others extend",
    text: `Fish has no subclass checks while running, so 'instanceof' can't tell a subclass from its base. Give the events a discriminant field and narrow on it, or 'match' on an interface or an enum instead.`,
    example: `if (event instanceof ClickEvent) handle(event);`,
    fixed: `if (event.kind === "click") handle(event);`,
  },
  {
    id: "G6",
    kind: "guided",
    title: "an object read as a dictionary",
    text: `Indexing an object with a string key, or testing a key with 'in' that isn't written as a literal, reads the object as a dictionary, which a Fish object isn't: its fields are fixed when it is declared. Declare it as one, '{ [k: string]: T }' or 'Record<string, T>', or use a 'Map<string, T>'.`,
    example: `const prices = { apple: 1, pear: 2 };
const p = prices[name];`,
    fixed: `const prices = new Map<string, i64>([["apple", 1], ["pear", 2]]);
const p = prices.get(name);`,
  },
  {
    id: "G8",
    kind: "guided",
    title: "isNaN after parsing",
    text: `Parsing a number gives an 'Option' in Fish rather than NaN, so checking 'isNaN' afterwards tests nothing. 'match' on the parsed Option, or compare it with null.`,
    example: `const n = parseInt(s);
if (isNaN(n)) return;`,
    fixed: `const n = parseInt(s);
if (n === null) return;`,
  },
  {
    id: "G10",
    kind: "guided",
    title: "an async callback passed to forEach",
    text: `'forEach' doesn't wait for an async callback, and a Fish future that isn't awaited doesn't run. Use 'for...of' with 'await', or spawn a task for each item.`,
    example: `urls.forEach(async (u) => { await fetch(u); });`,
    fixed: `for (const u of urls) await fetch(u);`,
  },
  {
    id: "G11",
    kind: "guided",
    title: "a value aliased and changed from two names",
    text: `Two names holding one object, changed through one while the other is still used, is what Fish's ownership refuses: an assignment moves the value. Share it as 'shared<T>' across tasks or 'Rc<T>' in one thread, give one name its own '.clone()', put the file in the reference-counted edition, or restructure so one name is used at a time.`,
    example: `const b = a;
b.count++;
console.log(a.count);`,
    fixed: `let b = a.clone();
b.count++;
console.log(a.count);`,
  },
  {
    id: "G12",
    kind: "guided",
    title: "DisposableStack and Symbol.dispose outside a class",
    text: `Fish disposes through a class's own methods: '[Symbol.dispose]()', which runs when an instance is dropped, and 'async [Symbol.asyncDispose]()', which an 'await using' declaration awaits. 'DisposableStack', a call of either method by hand, and either member on an object literal or an interface aren't in Fish yet; give a class the method and let its instance go out of scope.`,
    example: `const stack = new DisposableStack();
stack.defer(() => file.close());`,
    fixed: `class Closing {
  constructor(public file: File) {}
  [Symbol.dispose]() { this.file.close(); }
}
using closing = new Closing(file);`,
  },
  {
    id: "G13",
    kind: "guided",
    title: "an untyped parameter when tsconfig.json allows implicit any",
    text: `With 'noImplicitAny' off in tsconfig.json, TypeScript gives a parameter with no type 'any'. Fish has no 'any', so a TS-compat file's untyped parameter needs the type it takes, except where a callback's parameters are typed from their use.`,
    example: `function twice(x) { return x * 2; }`,
    fixed: `function twice(x: i64) { return x * 2; }`,
  },
  {
    id: "G14",
    kind: "guided",
    title: "child_process exec runs a shell command; prefer execFile",
    text: `'exec' passes its command string to the platform shell, which interprets metacharacters, quoting and pipelines and risks shell injection when values are interpolated. Use 'execFile(file, args)' to run the executable directly with an argument array, or put '// fish-ignore-next-line G14' above the call when shell syntax is intended.`,
    example: `import { exec } from "node:child_process";
const { stdout } = await exec(\`git log -n \${count}\`);`,
    fixed: `import { execFile } from "node:child_process";
const { stdout } = await execFile("git", ["log", "-n", \`\${count}\`]);`,
  },
  {
    id: "G15",
    kind: "guided",
    title: "whole-number division whose result is used as a decimal",
    text: `In TypeScript every '/' is floating-point division, whereas in Fish '/' between integers drops the fractional part. When the quotient is then scaled (for example '* 100'), formatted with 'toFixed', 'toPrecision' or 'toExponential', converted with 'as number' or 'as f64', or passed to 'Math.round', 'Math.ceil' or 'Math.floor', convert to 'f64' before dividing.`,
    example: `function pct(done: number, total: number): string {
  return ((done / total) * 100).toFixed(1);
}`,
    fixed: `function pct(done: i64, total: i64): string {
  return (((done as f64) / (total as f64)) * 100).toFixed(1);
}`,
  },
  {
    id: "R1",
    kind: "reject",
    title: "eval and new Function",
    text: `'eval' and 'new Function' run code made while the program runs, and a native binary has no compiler to run it. Write the code itself, or choose among functions with a Map or a switch.`,
    example: `const f = new Function("a", "b", "return a + b");`,
    fixed: `const f = (a: i64, b: i64) => a + b;`,
  },
  {
    id: "R2",
    kind: "reject",
    title: "prototype edits and Object.defineProperty",
    text: `Prototype edits and 'Object.defineProperty' change a type after it is declared, and Fish types have fixed layouts. Declare the field or method on the class, or wrap the value in a class that has it.`,
    example: `Point.prototype.length = function () { return Math.hypot(this.x, this.y); };`,
    fixed: `class Point {
  x: f64 = 0;
  y: f64 = 0;
  length(): f64 { return Math.hypot(this.x, this.y); }
}`,
  },
  {
    id: "R3",
    kind: "reject",
    title: "delete on an object not declared as a dictionary",
    text: `'delete' removes a field, and Fish objects have fixed layouts. Make the field an Option and set it to null, or keep the entries in a dictionary, '{ [k: string]: T }', or a Map.`,
    example: `delete user.token;`,
    fixed: `user.token = null;`,
  },
  {
    id: "R5",
    kind: "reject",
    title: "the arguments object",
    text: `The 'arguments' object isn't in Fish. Take the arguments as a rest parameter, as in '...args: T[]'.`,
    example: `function sum() { let t = 0; for (const a of arguments) t += a; return t; }`,
    fixed: `function sum(...args: i64[]): i64 { let t: i64 = 0; for (const a of args) t += a; return t; }`,
  },
  {
    id: "R6",
    kind: "reject",
    title: "Symbol",
    text: `'Symbol' is runtime reflection, which Fish doesn't have beyond a '[Symbol.iterator]' method and a class's '[Symbol.dispose]' and '[Symbol.asyncDispose]' methods. Use a string or an enum for a key, and an interface for a protocol.`,
    example: `const ID = Symbol("id");
obj[ID] = 1;`,
    fixed: `enum Key { Id }
const keys = new Map<Key, i64>([[Key.Id, 1]]);`,
  },
  {
    id: "R7",
    kind: "reject",
    title: "declaration merging and module augmentation",
    text: `Declaration merging and module augmentation reopen a type after it is declared, and Fish types are closed. Give everything in one declaration, or declare a new name that extends the old one.`,
    example: `interface User { name: string; }
interface User { age: i64; }`,
    fixed: `interface User { name: string; age: i64; }`,
  },
  {
    id: "O1",
    kind: "auto",
    title: "a needless clone",
    text: `A native file's '.clone()' of a value that isn't used afterwards, or whose copy is only read, copies for nothing: the value can be moved or borrowed as it is. The fix removes the clone, and is kept only when the program still checks with it made.`,
    example: `const names = load();
show(names.clone());`,
    fixed: `const names = load();
show(names);`,
  },
  {
    id: "O2",
    kind: "auto",
    title: "a mutable borrow nothing changes through",
    text: `A 'Mut<T>' parameter that nothing changes through asks callers for a mutable borrow they needn't give, which stops them reading the value elsewhere meanwhile. The fix takes it as a 'Ref<T>', kept only when the program still checks with it made.`,
    example: `function total(xs: Mut<i64[]>): i64 { let t: i64 = 0; for (const x of xs) t += x; return t; }`,
    fixed: `function total(xs: Ref<i64[]>): i64 { let t: i64 = 0; for (const x of xs) t += x; return t; }`,
  },
  {
    id: "O3",
    kind: "auto",
    title: "a loop over a clone of what it only reads",
    text: `A 'for...of' loop over '.clone()' of a value it only reads copies the whole collection to look at it. The fix loops over the value itself, kept only when the program still checks with it made.`,
    example: `for (const user of users.clone()) console.log(user.name);`,
    fixed: `for (const user of users) console.log(user.name);`,
  },
  {
    id: "C1",
    kind: "guided",
    title: "awaits in a row that don't depend on one another",
    text: `Awaiting calls one after another runs them one at a time, though none reads what an earlier one gave. Started together under 'Promise.all', they run at once and the whole takes as long as the slowest. The hint is given only when the program still checks with them joined.`,
    example: `const user = await loadUser(id);
const orders = await loadOrders(id);`,
    fixed: `const [user, orders] = await Promise.all([loadUser(id), loadOrders(id)]);`,
  },
  {
    id: "C2",
    kind: "guided",
    title: "a promise kept and awaited only after other async work",
    text: `In JavaScript, storing a call's promise starts it right away, so creating another promise or awaiting other work before awaiting it runs them at once. Fish futures are lazy and do not start until awaited, so the same code runs one after the other. Wrap them in 'Promise.all([...])' or start the call eagerly with 'spawn(...)'.`,
    example: `const a = load(1);
const b = load(2);
return [await a, await b];`,
    fixed: `return await Promise.all([load(1), load(2)]);`,
  },
  {
    id: "N1",
    kind: "note",
    title: "=== or !== between objects, arrays or instances",
    text: `In TypeScript, '===' and '!==' between objects, arrays or instances ask whether two names hold the same object. In Fish they compare contents by value instead. This note changes nothing; when code needs reference identity, wrap the value in 'Rc<T>' and check 'Rc.ptrEq(a, b)'.`,
    example: `function same(a: Node, b: Node): boolean {
  return a === b;
}`,
    fixed: `function same(a: Ref<Rc<Node>>, b: Ref<Rc<Node>>): boolean {
  return Rc.ptrEq(a, b);
}`,
  },
];

// What `fishc lint --list` prints: each rule's id, kind and title, one to a line.
export function ruleList(): string {
  return LINT_RULES.map(
    (r) => `${r.id.padEnd(4)} ${r.kind.padEnd(6)} ${r.title}`,
  ).join("\n");
}

// What `fishc lint --explain <rule>` prints, or undefined for an id that isn't a rule.
export function explainRule(id: string): string | undefined {
  const name = id.toUpperCase();
  const r = LINT_RULES.find((r) => r.id === name);
  if (r === undefined) return undefined;
  const indent = (text: string) =>
    text
      .split("\n")
      .map((line) => `    ${line}`)
      .join("\n");
  const after =
    r.kind === "auto"
      ? "and 'fishc lint --fix' makes it"
      : r.kind === "note"
        ? "and when identity is what you want, Fish takes"
        : "and Fish takes, for one";
  return `${r.id} (${r.kind}): ${r.title}\n\n${r.text}\n\nFor example, the lint finds this:\n\n${indent(r.example)}\n\n${after}:\n\n${indent(r.fixed)}`;
}
