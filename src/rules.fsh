// Every `fishc lint` rule's id, action and title, read by the lint and by `fishc survey`, which
// share the id namespace. The migration rules in `src/migrate.fsh` come first, then the ownership
// and concurrency rules `src/needless.fsh` applies to native files. A hit may still carry another
// action than its rule's, as a `var` whose scoping matters is guided. `lintOnly` marks a rule the
// survey doesn't count, as it needs the checker or a tsconfig to find.

export type Action = "reject" | "unsupported" | "guided" | "auto";
export type LintRule = {
  id: string;
  action: Action;
  title: string;
  lintOnly?: boolean;
};

export const LINT_RULES: LintRule[] = [
  {
    id: "R1",
    action: "reject",
    title:
      "eval and new Function: a native binary has no compiler to run code made at run time",
  },
  {
    id: "R2",
    action: "reject",
    title:
      "prototype edits and Object.defineProperty: Fish types have fixed layouts",
  },
  {
    id: "R3",
    action: "reject",
    title:
      "delete on an object not declared as a dictionary: Fish objects have fixed layouts; use an Option field, a dictionary type or a Map",
  },
  {
    id: "R5",
    action: "reject",
    title: "the arguments object: use rest parameters",
  },
  {
    id: "R6",
    action: "reject",
    title: "Symbol: Fish has no runtime reflection",
  },
  {
    id: "R7",
    action: "reject",
    title:
      "declaration merging and module augmentation: Fish types are closed after they are declared",
  },
  {
    id: "G1",
    action: "guided",
    title:
      "any: choose a concrete type, a union, unknown narrowed before use, or the dynamic Json value",
  },
  {
    id: "G2",
    action: "guided",
    title:
      "a promise dropped un-awaited: add await, or spawn() it to run on its own",
  },
  {
    id: "G3",
    action: "guided",
    title:
      "a number used as a count or an index: make it i64, or usize for an index",
  },
  {
    id: "G4",
    action: "guided",
    title:
      "class extends with the base used as a type: Fish embeds the base, so a polymorphic hierarchy becomes an interface",
  },
  {
    id: "G5",
    action: "guided",
    title:
      "instanceof a class others extend: match on an interface or an enum instead",
  },
  {
    id: "G6",
    action: "guided",
    title:
      "indexing an object not declared as a dictionary with a string key, or testing a key known only at run time with 'in': declare it '{ [k: string]: T }' or 'Record<string, T>', or use a Map",
  },
  {
    id: "G8",
    action: "guided",
    title: "isNaN after parsing: Fish's parsing gives an Option to check",
  },
  {
    id: "G10",
    action: "guided",
    title:
      "an async callback passed to forEach: use for...of with await, or spawned tasks",
  },
  {
    id: "G11",
    action: "guided",
    title:
      "a value aliased and changed from two names: the reference-counted edition for the file, Rc<T> in one thread, shared<T> across tasks, a .clone(), or restructuring",
  },
  {
    id: "G12",
    action: "guided",
    title:
      "DisposableStack, and Symbol.dispose and Symbol.asyncDispose beyond a class's methods: give a class a [Symbol.dispose]() method, which runs when an instance is dropped, or an async [Symbol.asyncDispose]() one for 'await using'",
  },
  {
    id: "G13",
    action: "guided",
    title:
      "a parameter with no type under tsconfig's noImplicitAny off: give it the type it takes",
    lintOnly: true,
  },
  {
    id: "G14",
    action: "guided",
    title:
      "child_process exec runs a command through a shell: prefer execFile(file, args)",
    lintOnly: true,
  },
  {
    id: "G15",
    action: "guided",
    title:
      "whole-number division whose result is used as a decimal: convert to f64 before dividing",
    lintOnly: true,
  },
  { id: "A1", action: "auto", title: "var: const or let" },
  { id: "A2", action: "auto", title: "null, undefined and ?: Option" },
  { id: "A3", action: "auto", title: "== and !=: === and !==" },
  {
    id: "A4",
    action: "auto",
    title: "a top-level let: a const holding an Atomic",
  },
  {
    id: "A5",
    action: "auto",
    title: "an object parameter only read: a Ref borrow",
    lintOnly: true,
  },
  {
    id: "A6",
    action: "auto",
    title: "an object parameter changed: a Mut borrow",
    lintOnly: true,
  },
  {
    id: "A7",
    action: "auto",
    title: "a method changing its object: this: Mut<this>",
    lintOnly: true,
  },
  { id: "A8", action: "auto", title: "JSON.parse(s) as T: JSON.parse<T>(s)" },
  { id: "A9", action: "auto", title: "function expressions: arrow functions" },
  {
    id: "A10",
    action: "auto",
    title: "a relative .ts import: the file's .fsh name",
    lintOnly: true,
  },
  {
    id: "A11",
    action: "auto",
    title:
      "an index read under tsconfig's noUncheckedIndexedAccess off: a '!' after it",
    lintOnly: true,
  },
  {
    id: "A12",
    action: "auto",
    title: "an import through a tsconfig path: the path it names",
    lintOnly: true,
  },
  {
    id: "A13",
    action: "auto",
    title: "a data-only interface: a type alias",
    lintOnly: true,
  },
  {
    id: "A14",
    action: "auto",
    title:
      "new Date(text) from non-literal text: Date.parse(text) with a null check",
    lintOnly: true,
  },
  {
    id: "A15",
    action: "auto",
    title:
      "32-bit bitwise truncation and wrapping shifts: toInt32, toUint32 and shl32 from std:math",
    lintOnly: true,
  },
  {
    id: "A16",
    action: "auto",
    title:
      "truthiness tests, .filter(Boolean), and || fallbacks: explicit comparisons or ??",
    lintOnly: true,
  },
  {
    id: "O1",
    action: "auto",
    title: "a needless clone: the value itself",
    lintOnly: true,
  },
  {
    id: "O2",
    action: "auto",
    title: "a mutable borrow nothing changes through: a Ref",
    lintOnly: true,
  },
  {
    id: "O3",
    action: "auto",
    title: "a loop over a clone of what it only reads: the value itself",
    lintOnly: true,
  },
  {
    id: "C1",
    action: "guided",
    title: "awaits in a row that don't depend on one another: Promise.all",
    lintOnly: true,
  },
  {
    id: "C2",
    action: "guided",
    title:
      "a promise kept and awaited only after other async work: Promise.all or spawn",
    lintOnly: true,
  },
  {
    id: "N1",
    action: "guided",
    title:
      "=== or !== between objects, arrays or instances: value equality in Fish; use Rc and Rc.ptrEq for identity",
    lintOnly: true,
  },
];

const ORDER = ["A", "G", "R", "O", "C", "N"];

// The ids as `fishc lint --rule` takes and lists them: auto, guided, then reject rules, then the
// ownership and concurrency rules.
export const RULES: string[] = ruleIds();

function ruleIds(): string[] {
  let ids: string[] = [];
  for (const group of ORDER)
    for (const r of LINT_RULES) if (r.id.startsWith(group)) ids.push(r.id);
  return ids;
}
