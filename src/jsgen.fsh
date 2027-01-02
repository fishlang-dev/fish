// `--target js`: a checked program as one JavaScript module and the `.d.ts` that types its exports.
// Each instance the program reaches from `main`, and from the entry file's exports, becomes a
// function, or a member of the class its owner becomes, so a generic function's instances keep the
// arithmetic of their own types. What JavaScript runs as Fish does, strings, arrays, Maps, Sets,
// Math, closures, generators and promises, is written as it was; integers go through `$fsh`
// (`src/jsruntime.fsh`). A form that needs the native runtime is refused at its span.
import {
  NEW_TARGET,
  bodyOf,
  type BodyId,
  type InstanceId,
  type LocalId,
  type Instance,
  type Body,
} from "./arenas.fsh";
import type { Checked } from "./check.fsh";
import {
  catalogued,
  CompileError,
  locate,
  sourceOf,
  startOf,
  type Source,
} from "./diag.fsh";
import { fileIndexAt, writtenError, type SourceFile } from "./program.fsh";
import { JS_ONLY, suppressed, type Suppression } from "./suppress.fsh";
import type {
  Declarator,
  Expr,
  ObjectProp,
  Param,
  Pattern,
  PropertyName,
  Span,
  Stmt,
} from "./parser.fsh";
import { STD_BASE } from "./std.fsh";
import {
  floatEquality,
  leftOutOf,
  type ExportedStatic,
  type ModuleValue,
  type Tables,
} from "./compilation.fsh";
import {
  ASYNC_DISPOSE,
  ASYNC_ITERATOR,
  DISPOSE,
  ITERATOR,
  idOf,
  isFloat,
  isInteger,
  range as integerRange,
  literalText,
  range as rangeOf,
  refinementWants,
  type BrandType,
  type Hole,
  type Refinement,
  type ClassType,
  type Field,
  type Method,
  isNumeric,
  type Integer,
  type ObjectType,
  type UnionType,
  type ArrayType,
  type Type,
  type Typing,
  shortened,
  undigested,
  takenFrom,
} from "./typing.fsh";
import { integerMethod } from "./context.fsh";
import { SHOW, jsMethods, jsRuntime, jsValues, usedOf } from "./jsruntime.fsh";
import { placeName } from "./comptime.fsh";
import { brief, jsonFieldsOf } from "./emit.fsh";
import { jsonReadAs, keyWants, membersRead } from "./rendering.fsh";
import { category } from "./narrow.fsh";
import { lowerInstance, type Hir } from "./hir.fsh";
import { START_UP, awaitsAtTop, awaitsUnder, madeConst } from "./startup.fsh";
import { statementsOf } from "./arenas.fsh";
import { walkWhile } from "./nodes.fsh";
import type { AnyNode } from "./walk.fsh";

export type JsOptions = {
  src: string;
  file: string;
  sources: Source[];
  release: boolean;
  library: boolean;
};
// `warnings`: what the module does that a native build wouldn't.
export type JsModule = { js: string; dts: string; warnings: CompileError[] };

// The checked program as a module and its declarations.
/** @throws {CompileError} */
export function jsModule(checked: Checked, options: JsOptions): JsModule {
  let held: Checked = checked;
  let left: LeftOut[] = [];
  for (;;) {
    let emitter = new JsEmitter(held, options, left);
    try {
      return emitter.module();
    } catch (e) {
      const name = emitter.trying;
      if (options.library || name === undefined || e.code !== "E0803") throw e;
      left.push({ name: name!, warning: leftOutOf(name!, e) });
      held = checkedOf(emitter);
    }
  }
}

function checkedOf(emitter: JsEmitter): Checked {
  return emitter.checked;
}

// An export only whose own code the js target refuses, which a program with a `main` is written
// without.
type LeftOut = { name: string; warning: CompileError };

// How an integer type is held in JavaScript: a number, or a BigInt.
type Held = "number" | "big";

// The integer types held as BigInts: those wider than a double holds exactly, and `bigint`.
export function heldAs(t: Integer | "bigint"): Held {
  return t === "u64" || t === "i128" || t === "u128" || t === "bigint"
    ? "big"
    : "number";
}

const IDENTIFIER = /^[A-Za-z_$][\w$]*$/;

// A name as JavaScript can declare it: one that isn't an identifier, as a pattern's made-up
// binding is, takes `fallback`.
export function jsName(name: string, fallback: string): string {
  return IDENTIFIER.test(name) && !name.startsWith("$fsh") ? name : fallback;
}

// A private name as JavaScript can write it: one of a subclass's own, kept apart from its base's by
// the class after `@`, stays apart, as does an overload's signature, whose name has spaces.
function privateName(name: string): string {
  if (!name.startsWith("#")) return name;
  const rest = name.slice(1).replace("@", "$fsh_");
  return `#${rest.replace(/[^\w$\u{80}-\u{10ffff}]/gu, "$")}`;
}

const WELL_KNOWN_SYMBOL_KEYS = new Set<string>([
  ITERATOR,
  ASYNC_ITERATOR,
  DISPOSE,
  ASYNC_DISPOSE,
]);

// The unbracketed JS expression for a well-known or global-registry symbol key, e.g.
// `Symbol.iterator` or `Symbol.for("k")`.
function symbolKeyExpr(name: string): string | undefined {
  if (WELL_KNOWN_SYMBOL_KEYS.has(name)) return name.slice(1, -1);
  if (name.startsWith("[Symbol.for:") && name.endsWith("]"))
    return `Symbol.for(${name.slice(12, -1)})`;
  return undefined;
}

// Formats a compile-time symbol member name for JS/TS output: well-known symbols pass through
// as `[Symbol.iterator]` etc.; `[Symbol.for:"k"]` becomes `[Symbol.for("k")]`; internal
// `[Symbol#id]` keys are quoted as strings so emitted JS/TS stays syntactically valid.
function symbolMemberSyntax(name: string): string | undefined {
  const expr = symbolKeyExpr(name);
  return expr !== undefined ? `[${expr}]` : undefined;
}

// A member's name after `.`: one that isn't an identifier is read with brackets, a string in them
// unless it is a well-known or global-registry symbol.
export function memberText(name: string, optional: boolean): string {
  const shown = privateName(name);
  if (IDENTIFIER.test(shown) || shown.startsWith("#"))
    return `${optional ? "?." : "."}${shown}`;
  const sym = symbolMemberSyntax(shown);
  if (sym !== undefined) return `${optional ? "?." : ""}${sym}`;
  return `${optional ? "?." : ""}[${JSON.stringify(shown)}]`;
}

// The name another class's body, or code in none, reads a class's private member by: one its class
// lends, on its prototype, where nothing that prints or lists an instance finds it. The space keeps
// it from any name a program writes with a dot.
const lentName = (className: string, name: string): string =>
  `${className} ${privateName(name)}`;

// A function's name as its file writes it, where linking told it from a built-in's or another file's.
const shownAs = (name: string): string => name.replace(/-fsh\d+$/, "");

// A method's name as a class body declares it: a well-known or global-registry symbol as computed.
function declaredName(name: string): string {
  const shown = privateName(name);
  const sym = symbolMemberSyntax(shown);
  if (sym !== undefined) return sym;
  if (IDENTIFIER.test(shown) || shown.startsWith("#")) return shown;
  return JSON.stringify(shown);
}

type Slot = {
  names: string[];
  given: string[];
  read: string;
  write: (value: string) => string;
};

type Member = {
  name: string;
  static: boolean;
  accessor: "get" | "set" | undefined;
};

// How a class member is declared, read from its body's name: `C.m`, `C.static m`, `C.get x`.
export function memberOf(bodyName: string): Member | undefined {
  // A quoted accessor's name may hold a dot of its own, which the search from the end would stop at.
  const quoted = /^\S*?\.(static )?(get|set) (.*\..*)$/.exec(bodyName);
  if (quoted !== null) {
    const accessor: "get" | "set" = quoted[2] === "get" ? "get" : "set";
    return { name: quoted[3]!, static: quoted[1] !== undefined, accessor };
  }
  const m =
    /\.(static )?((?:get|set) )?(#?[\w$]+(?:@[\w$]+)?|\[[^\]]*\])$/.exec(
      bodyName,
    );
  if (m === null) return namedOddly(bodyName);
  const accessor =
    m[2] === "get " ? "get" : m[2] === "set " ? "set" : undefined;
  return { name: m[3]!, static: m[1] !== undefined, accessor };
}

// A member whose name is no identifier, as an overload's signature `C.f overload 1` and a quoted
// `C.a-b` are: what follows the class's name, whose type arguments may hold any character.
function namedOddly(bodyName: string): Member | undefined {
  let depth = 0;
  for (let i: usize = 0; i < bodyName.length; i++) {
    const c = bodyName[i]!;
    if (c === "<") depth++;
    else if (c === ">" && (i === 0 || bodyName[i - 1]! !== "=")) depth--;
    if (c !== "." || depth !== 0) continue;
    let name = bodyName.slice((i as i64) + 1);
    const isStatic = name.startsWith("static ");
    if (isStatic) name = name.slice(7);
    // `get overload 1` is a signature of a method named `get`.
    const accessor = /^[gs]et overload \d+$/.test(name)
      ? undefined
      : name.startsWith("get ")
        ? "get"
        : name.startsWith("set ")
          ? "set"
          : undefined;
    if (accessor !== undefined) name = name.slice(4);
    return { name, static: isStatic, accessor };
  }
  return undefined;
}

// The id of what a place is a field or an element of, or its own.
function rootOf(e: Ref<Expr>): usize {
  return e.kind === "member" || e.kind === "index" || e.kind === "nonNull"
    ? rootOf(e.kind === "nonNull" ? e.expr : e.object)
    : e.id;
}

// What `x!` is written of: a target of an assignment, which the '!' says nothing about.
function unmarked(e: Ref<Expr>): Ref<Expr> {
  return e.kind === "nonNull" ? unmarked(e.expr) : e;
}

// An expression's text where a member of it is read: `2.toFixed()` would end the number at the dot.
const dotted = (text: string): string =>
  /^\d+$/.test(text) ? `(${text})` : text;

// A member of a union as a check at run time tells it from the others: the union's own member, and
// the type it is held as, which is one of its own members where it is a union that holds itself.
type Leaf = { member: Type; held: Type };

// A type the module's code tests a value against or reads JSON as, with the type as written, whose
// order an object's fields keep; or, `leaves`, the members of the union it is.
// A `kept` one keeps the template literal types JSON is read without, for a type predicate's check.
type Shape = { type: Type; written: Type; leaves: boolean; kept: boolean };

// A template literal type as the helpers in `src/jsruntime.fsh` read one.
function patternShape(quasis: Ref<string[]>, holes: Ref<Hole[]>): string {
  const read = holes.map((h): string => {
    if (h === "string") return '"s"';
    if (!isInteger(h)) return '"n"';
    const [min, max] = rangeOf(h);
    return `[${min}n, ${max}n]`;
  });
  return `["pat", ${JSON.stringify(quasis)}, [${read.join(", ")}]]`;
}

// A name exported, or a namespace of them, whose own names are in `inner`.
type ExportNode = {
  value: ModuleValue | undefined;
  inner: Map<string, ExportNode>;
};

function exportTree(values: Ref<ModuleValue[]>): Map<string, ExportNode> {
  let out = new Map<string, ExportNode>();
  for (const v of values) placed(out, v.name.split("::"), 0, v);
  return out;
}

function placed(
  tree: Mut<Map<string, ExportNode>>,
  path: Ref<string[]>,
  at: usize,
  v: Ref<ModuleValue>,
): void {
  const name = path[at]!;
  const last = at + 1 === path.length;
  let node = tree.get(name) ?? {
    value: undefined,
    inner: new Map<string, ExportNode>(),
  };
  if (last) node.value = structuredClone(v);
  else placed(node.inner, path, at + 1, v);
  tree.set(name, node);
}

// Words JavaScript keeps from a declaration, which an export may still be named.
const RESERVED = new Set<string>(
  "arguments await break case catch class const continue debugger default delete do else enum eval export extends false finally for function if implements import in instanceof interface let new null package private protected public return static super switch this throw true try typeof var void while with yield".split(
    " ",
  ),
);

// The name a declaration gives an export named `name`, which JavaScript may keep for itself.
const declarable = (name: string): string =>
  IDENTIFIER.test(name) && !RESERVED.has(name)
    ? name
    : `$${name.replace(/[^\w$]/g, "_")}`;

// What the `.d.ts` calls each class and named type, the names it uses, and those it has yet to
// declare.
type Declared = {
  names: Map<string, string>;
  taken: Set<string>;
  queue: Type[];
};

// A member's name as a type writes it.
function memberKey(name: string): string {
  if (IDENTIFIER.test(name)) return name;
  const sym = symbolMemberSyntax(name);
  if (sym !== undefined) return sym;
  return JSON.stringify(name);
}

const typeKey = (t: Type): string => (typeof t === "string" ? t : `${idOf(t)}`);

// The JavaScript operators an integer operator becomes, by the `$fsh` helper it goes through.
const ARITHMETIC = new Set<string>(["+", "-", "*", "/", "%", "**"]);
const BITWISE = new Set<string>(["&", "|", "^"]);
const SHIFTS = new Set<string>(["<<", ">>", ">>>"]);

// The built-in methods whose result holds what their receiver, or argument, still holds, which Fish
// copies out of it; and with them those that change nothing they are called on.
const GIVES = new Set<string>([
  "at",
  "slice",
  "concat",
  "flat",
  "filter",
  "toSorted",
  "toReversed",
  "toSpliced",
  "with",
  "find",
  "findLast",
  "get",
  "keys",
  "values",
  "entries",
  "from",
]);
const READS = new Set<string>([
  ...GIVES,
  "map",
  "flatMap",
  "reduce",
  "reduceRight",
  "some",
  "every",
  "forEach",
  "findIndex",
  "findLastIndex",
  "includes",
  "indexOf",
  "lastIndexOf",
  "join",
  "has",
  "clone",
]);

// The expressions giving a value that stays where it is, `a = b` giving what `a` now holds.
const PLACES = new Set<string>([
  "ident",
  "member",
  "index",
  "this",
  "topic",
  "assign",
  "destructure",
]);

// The expression a `!`, a cast or a `satisfies` reads.
function under<A extends Lifetime>(e: Ref<Expr, A>): Ref<Expr, A> {
  return e.kind === "nonNull" ||
    e.kind === "as" ||
    e.kind === "satisfies" ||
    e.kind === "assertion"
    ? under(e.expr)
    : e;
}

const words = (list: string): Set<string> => new Set(list.split(" "));

// The names JavaScript gives a meaning of its own that is Fish's too, each with the members of it a
// program may read. Any other name that isn't the program's or std's is the native runtime's.
const GLOBALS = new Map<string, Set<string>>([
  ["undefined", words("")],
  ["NaN", words("")],
  ["Infinity", words("")],
  ["isNaN", words("")],
  ["isFinite", words("")],
  ["Boolean", words("")],
  ["Error", words("")],
  ["Set", words("")],
  ["RegExp", words("")],
  [
    "Math",
    words(
      "E LN10 LN2 LOG10E LOG2E PI SQRT1_2 SQRT2 abs acos acosh asin asinh atan atan2 atanh cbrt ceil clz32 cos cosh exp expm1 f16round floor fround hypot imul log log10 log1p log2 max min pow random round sign sin sinh sqrt tan tanh trunc",
    ),
  ],
  [
    "Number",
    words(
      "EPSILON MAX_SAFE_INTEGER MAX_VALUE MIN_SAFE_INTEGER MIN_VALUE NEGATIVE_INFINITY NaN POSITIVE_INFINITY isFinite isInteger isNaN isSafeInteger parseFloat parseInt",
    ),
  ],
  ["Object", words("entries fromEntries is keys values")],
  ["Array", words("from isArray of")],
  ["String", words("fromCharCode fromCodePoint raw")],
  ["BigInt", words("asIntN asUintN")],
  ["Map", words("groupBy")],
  ["Date", words("UTC now parse")],
  ["JSON", words("parse stringify")],
  ["Promise", words("all allSettled any race reject resolve")],
  ["Symbol", words("asyncIterator for iterator keyFor")],
  ["performance", words("now timeOrigin")],
  [
    "console",
    words(
      "assert count countReset debug dir error group groupCollapsed groupEnd info log table time timeEnd timeLog trace warn",
    ),
  ],
]);

// The methods of a built-in type that JavaScript has too, or `helped` runs, by how the emitter names the type.
const METHODS = new Map<string, Set<string>>([
  [
    "string",
    words(
      "at charAt charCodeAt codePointAt concat endsWith includes indexOf isWellFormed lastIndexOf localeCompare match matchAll normalize padEnd padStart repeat replace replaceAll search slice split startsWith substring toLowerCase toString toUpperCase toWellFormed trim trimEnd trimStart",
    ),
  ],
  ["number", words("toExponential toFixed toLocaleString toPrecision toString")],
  ["bigint", words("toString")],
  ["symbol", words("toString valueOf")],
  [
    "Array",
    words(
      "at concat copyWithin entries every fill filter find findIndex findLast findLastIndex flat flatMap forEach includes indexOf join keys lastIndexOf map pop push reduce reduceRight reserve reverse shift shrinkToFit slice some sort splice toReversed toSorted toSpliced toString unshift values with",
    ),
  ],
  [
    "Map",
    words(
      "clear delete entries forEach get getOrInsert getOrInsertComputed has keys set update values",
    ),
  ],
  [
    "Set",
    words(
      "add clear delete difference entries forEach has intersection isDisjointFrom isSubsetOf isSupersetOf keys symmetricDifference union values",
    ),
  ],
  ["RegExp", words("exec test toString")],
]);

// A generator stepped by hand: the function that does, the local holding it, and where.
type Stepped = { by: InstanceId; local: LocalId | undefined; at: Span };

class JsEmitter {
  checked: Checked;
  src: string;
  file: string;
  sources: Source[];
  release: boolean;
  library: boolean;
  current: InstanceId = 0 as InstanceId;
  // Each function's and class's module-level name, and every name taken.
  names = new Map<InstanceId, string>();
  classNames = new Map<usize, string>();
  taken = new Set<string>(["$fsh", ...RESERVED]);
  // The classes reached, bases first, and the members of each, by class.
  classOrder: ClassType[] = [];
  members = new Map<usize, InstanceId[]>();
  // Each class's constructors where it has several, one per set of closures given: JavaScript has
  // one, told which by its first argument.
  constructors = new Map<InstanceId, usize>();
  // The private members code outside their class's body reads, by class.
  lentPrivates = new Map<usize, Set<string>>();
  // Each method's name in its class: its member name, or one made for a generic method's later
  // instances, which an override of the same instance takes from its base. `methodKeys` has each by its
  // class and instance, and `methodCounts` how many names each member has.
  methodNames = new Map<InstanceId, string>();
  methodKeys = new Map<string, string>();
  methodCounts = new Map<string, usize>();
  queue: InstanceId[] = [];
  reached = new Set<InstanceId>();
  texts = new Map<InstanceId, string>();
  // Where the program first calls each of std's functions, which is where one refused is reported.
  calledAt = new Map<InstanceId, Span>();
  classesByName = new Map<string, ClassType>();
  // Each emitted instance's typed tree, which its types, locals and calls are read from, and its
  // place in `hirs` by instance.
  hirs: Hir[] = [];
  hirAt = new Map<InstanceId, usize>();
  // The types values are tested against and JSON is read and written as, by their places in the
  // module's table, and whether anything is tested, read and written.
  shapes: Shape[] = [];
  shapeAt = new Map<string, usize>();
  // Whether the shapes being made are `kept` ones.
  private kept: boolean = false;
  told = false;
  readsJson = false;
  mixed: boolean | undefined = undefined;
  // The static members given to their classes so far.
  attached = new Set<InstanceId>();
  writesJson = false;
  // Whether a helper of `jsValues` is called, whether a Map or Set is keyed by what it holds, and
  // whether anything is copied.
  valued = false;
  keyed = false;
  clones = false;
  // Whether an object is printed.
  shows = false;
  // Whether a class has private members, which only an instance its constructor made has.
  hides = false;
  // Whether JavaScript calls what the module exports, giving values it made.
  open = false;
  // Whether a function it gets from there is one it may call, and the types looked into for one,
  // going out to it or coming in.
  leaks = false;
  opened = new Set<string>();
  // What each copy written is of. One of what the program never changes can't be told from what it
  // copies, so it is taken out once every change is known: the fields assigned, and the types
  // changed in another way.
  copied: Type[][] = [];
  fieldsWritten = new Set<string>();
  changedTypes = new Set<string>();
  copyMark: string;
  // The calls read in place, whose result needs no copy, those of them that so give what is still
  // held elsewhere, and the expressions read where an empty value may be `undefined`.
  peeked = new Set<usize>();
  sharing = new Set<usize>();
  loose = new Set<usize>();
  // The functions of std's that the program's code calls, those each of std's calls, and the first
  // name each holds that only the native runtime has.
  live = new Set<InstanceId>();
  calledBy = new Map<InstanceId, InstanceId[]>();
  lacking = new Map<InstanceId, string>();
  // The functions of std's that leave others running, and the program's calls of std's functions.
  leaving = new Set<InstanceId>();
  stdCalls: { id: InstanceId; start: usize; end: usize }[] = [];
  warnings: CompileError[];
  // Each generator with a `finally` that `next` is called on in the functions being emitted.
  stepped: Stepped[] = [];
  // The names the function being emitted declares.
  scope = new Set<string>();
  // The names that mean something else in the module, and the locals named apart from what the value
  // they are given reads: a local of either is named by its number.
  meant = new Set<string>();
  renamed = new Set<LocalId>();
  // The type each part of an object or array written out goes into, where the whole goes into one.
  wanted = new Map<usize, Type>();
  // Each `typeof` compared with the name of a type that is no number's.
  apartFrom = new Set<usize>();
  // How each type whose values print by more than JavaScript knows of them is printed, by its place.
  looks: string[] = [];
  lookAt = new Map<string, usize>();
  // Whether what is being written runs inside one whose error `from` converts, which leaves its own be.
  within = false;

  // The exports left out, and the one whose code is being emitted, after all that `main` runs.
  without: string[];
  trying: string | undefined = undefined;

  constructor(checked: Checked, options: Ref<JsOptions>, left: Ref<LeftOut[]>) {
    this.without = left.map((l) => l.name);
    this.warnings = [
      ...checked.tables.leftOut,
      ...left.map((l) => l.warning.clone()),
    ];
    const overflowChecks = checked.tables.session.build?.overflowChecks;
    this.checked = checked;
    this.src = options.src;
    this.file = options.file;
    this.sources = [...options.sources];
    this.release = !(overflowChecks ?? !options.release);
    this.library = options.library;
    let mark = "$fsh.clone@";
    while (
      options.src.includes(mark) ||
      options.sources.some((s) => s.src.includes(mark))
    )
      mark = `${mark}@`;
    this.copyMark = mark;
    for (const name of GLOBALS.keys()) this.meant.add(name);
    this.meant.add("globalThis");
  }

  inst(id: InstanceId): Ref<Instance> {
    return this.checked.tables.arenas.instanceOf(id)!;
  }

  bodyAt(id: InstanceId): Ref<Body> {
    return bodyOf(
      this.checked.tables.arenas,
      this.checked.tables.arenas.instanceOf(id)!,
    );
  }

  // The typed tree of an instance entered.
  hir(id: InstanceId): Ref<Hir> {
    return this.hirs[this.hirAt.get(id)!]!;
  }

  // Lowers an instance to its typed tree, before its body is taken out to be emitted.
  enter(this: Mut<this>, id: InstanceId): void {
    if (this.hirAt.has(id)) return;
    this.hirAt.set(id, this.hirs.length);
    this.hirs.push(lowerInstance(this.checked.tables.arenas, id));
  }

  typeOf(e: Ref<Expr>): Type | undefined {
    return this.hir(this.current).typeOf(e.id);
  }

  // A type with what JavaScript holds the same way taken off: references, brands, literals and
  // recursive aliases, and a union of what is held as one primitive, as numeric literals are.
  plain(t: Type | undefined): Type | undefined {
    let at = t;
    for (let i = 0; i < 16; i++) {
      if (at === undefined || typeof at === "string") return at;
      const r = this.checked.tables.typing.rec(at);
      if (r.kind === "ref") at = r.to;
      else if (r.kind === "brand") at = r.base;
      else if (r.kind === "recursive") at = r.of;
      else if (r.kind === "literal") {
        const v = r.value;
        return typeof v === "string"
          ? "string"
          : typeof v === "boolean"
            ? "boolean"
            : "i64";
      } else if (r.kind === "union") {
        const first = this.plain(r.members[0]);
        return typeof first === "string" &&
          first !== "null" &&
          r.members.every((m) => this.plain(m) === first)
          ? first
          : at;
      } else return at;
    }
    return at;
  }

  integer(t: Type | undefined): Integer | "bigint" | undefined {
    const p = this.plain(t);
    if (p === undefined) return undefined;
    if (p === "bigint") return "bigint";
    return isInteger(p) ? p : undefined;
  }

  kind(t: Type | undefined): string | undefined {
    const p = this.plain(t);
    return p === undefined || typeof p === "string"
      ? undefined
      : this.checked.tables.typing.kindOf(p);
  }

  // Whether JavaScript shares a value of the type, or a part of it, where Fish has its own.
  shared(t: Type | undefined): boolean {
    const p = this.plain(t);
    if (p === undefined || typeof p === "string") return false;
    return this.checked.tables.typing.holdsPart(p, (u) => this.holds(u));
  }

  // An object, an instance or a collection, which holds others.
  holds(t: Type): boolean {
    const kind =
      typeof t === "string" ? undefined : this.checked.tables.typing.kindOf(t);
    return (
      kind === "object" ||
      kind === "class" ||
      kind === "array" ||
      kind === "fixed" ||
      kind === "map"
    );
  }

  // Whether a value may be an integer JavaScript holds as a BigInt, and is no `bigint`.
  wide(t: Type | undefined): boolean {
    if (t === undefined) return false;
    const all = this.membersOf(this.stripped(t));
    return (
      all.some((m) => this.numbered(m) === 2) &&
      !all.some((m) => this.plain(m) === "bigint")
    );
  }

  // What a type is held as, where it isn't empty.
  inside(this: Mut<this>, t: Type | undefined): Type | undefined {
    const some = this.present(t);
    return this.plain(some);
  }

  // The types of what a value of the type holds.
  partsOf(this: Mut<this>, t: Type | undefined): Type[] {
    const p = this.inside(t);
    if (p === undefined || typeof p === "string") return [];
    const r = this.checked.tables.typing.rec(p);
    if (r.kind === "array" || r.kind === "fixed") return [r.element];
    if (r.kind === "map") return [r.key, r.value];
    if (r.kind === "object" || r.kind === "class")
      return r.fields.map((f) => f.type);
    return [p];
  }

  lent(t: Type | undefined): boolean {
    return (
      t !== undefined && this.checked.tables.typing.recOf(t)?.kind === "ref"
    );
  }

  // `text` copied, if anything of the types is changed anywhere in the program.
  copy(
    this: Mut<this>,
    text: string,
    types: Type[],
    printed: boolean = false,
  ): string {
    const kept = types.filter((t) => !this.lent(t) && this.shared(t));
    if (kept.length === 0) return text;
    this.copied.push(kept);
    return `${this.copyMark}${this.copied.length - 1}${printed ? "p" : ""}(${text})`;
  }

  // The copies of `text` that could be told from what they copy, as calls, and the others gone.
  settled(this: Mut<this>, text: string): string {
    const parts = text.split(this.copyMark);
    let out = parts[0]!;
    for (let i: usize = 1; i < parts.length; i++) {
      const part = parts[i]!;
      const end = part.indexOf("(");
      const types =
        this.copied[parseInt(part.slice(0, end))! as usize]!.slice();
      const changes = types.some((t) => this.changes(t));
      const copies = part.slice(0, end).endsWith("p")
        ? "$fsh.kept"
        : "$fsh.clone";
      out += `${changes ? copies : ""}${part.slice(end)}`;
    }
    return out;
  }

  // Whether the program changes a value of the type, or a part of one, once it is made.
  changes(this: Mut<this>, t: Type): boolean {
    let parts: Type[] = [];
    this.checked.tables.typing.holdsPart(t, (u) => {
      if (this.holds(u)) parts.push(u);
      return false;
    });
    for (const u of parts) {
      const key = this.lowKey(u);
      if (this.changedTypes.has(key)) return true;
      const r = this.checked.tables.typing.recOf(u);
      if (
        r !== undefined &&
        (r.kind === "object" || r.kind === "class") &&
        r.fields.some((f) => this.fieldsWritten.has(f.name))
      )
        return true;
    }
    return false;
  }

  lowKey(this: Mut<this>, t: Type): string {
    const typing: Mut<Typing> = this.checked.tables.typing;
    return typeKey(typing.lower(t));
  }

  // Notes a value of the type, and every part of it, as changed.
  changesAll(this: Mut<this>, t: Type): void {
    let parts: Type[] = [];
    this.checked.tables.typing.holdsPart(
      t,
      (u) => {
        if (this.holds(u)) parts.push(u);
        return false;
      },
      true,
    );
    for (const u of parts) this.changesOf(u);
  }

  changesOf(this: Mut<this>, t: Type): void {
    const key = this.lowKey(t);
    this.changedTypes.add(key);
  }

  // Notes a member or element being written. One a constructor gives its own instance is part of
  // making it.
  writes(this: Mut<this>, target: Ref<Expr>): void {
    if (target.kind === "member") {
      const made =
        target.object.kind === "this" &&
        this.bodyAt(this.current).self?.constructor === true;
      if (!made) this.fieldsWritten.add(target.name);
    } else if (target.kind === "index") {
      const type = this.typeOf(target.object);
      const held = this.inside(type);
      if (held !== undefined) this.changesOf(held!);
    }
  }

  // Whether what an expression gives is still held where it was read from: it isn't made there, nor
  // moved out of its place.
  held(e: Ref<Expr>): boolean {
    const at = under(e);
    if (this.inst(this.current).consumes.has(at.id)) return false;
    return (
      this.sharing.has(at.id) ||
      (at.kind !== "call" &&
        at.kind !== "new" &&
        at.kind !== "array" &&
        at.kind !== "object")
    );
  }

  // Notes that `e` is only read where it is written, so a call it ends in, whose result Fish copies,
  // may give what is still held elsewhere.
  peek(this: Mut<this>, e: Ref<Expr>): void {
    const at = under(e);
    if (at.kind === "call") this.peeked.add(at.id);
    else if (at.kind === "member" || at.kind === "index") this.peek(at.object);
  }

  // Whether functions given to a built-in method take no value of their own that they could change.
  borrows(list: Ref<Expr[]>): boolean {
    return list.every((a) => {
      const r = this.checked.tables.typing.recOf(this.typeOf(a) ?? "void");
      if (r === undefined || (r.kind !== "closure" && r.kind !== "function"))
        return true;
      return r.params.every((p) => this.lent(p) || !this.shared(p));
    });
  }

  empties(t: Type | undefined): boolean {
    return (
      t !== undefined &&
      (t === "null" || this.checked.tables.typing.isOption(t!))
    );
  }

  // An empty value is `null` in the module, though JavaScript's own methods, chains and left out
  // fields give `undefined`.
  nulled(e: Ref<Expr>, text: string): string {
    return this.empties(this.typeOf(e)) && !this.loose.has(e.id)
      ? `(${text} ?? null)`
      : text;
  }

  // `e` where `undefined` does as well as `null`.
  /** @throws {CompileError} */
  either(this: Mut<this>, e: Ref<Expr>): string {
    this.loose.add(e.id);
    return this.expr(e);
  }

  // A field of a class that may be left out, which then holds nothing. An object's type no longer
  // says which of its fields may be.
  leavesOut(this: Mut<this>, object: Type | undefined, name: string): boolean {
    const p = this.inside(object);
    if (p === undefined || typeof p === "string") return false;
    const r = this.checked.tables.typing.rec(p);
    return (
      r.kind === "class" &&
      r.fields.some((f) => f.name === name && f.optional !== undefined)
    );
  }

  place(at: Ref<Span>): string {
    const start = startOf(this.sources, at.start, at.end);
    const where = sourceOf(this.src, this.file, start, this.sources);
    const { line, col } = locate(where.src, where.offset);
    return JSON.stringify(`${where.file}:${line}:${col}`);
  }

  refused(name: string, at: Ref<Span>, args: string[] = []): CompileError {
    return catalogued("E0803", `jsgen.${name}`, args, at.start, at.end);
  }

  // The function being emitted, or the one the closures being emitted are written in.
  outermost(): InstanceId {
    let at = this.current;
    for (;;) {
      const parent = this.bodyAt(at).closure?.parent;
      if (parent === undefined) return at;
      at = parent!;
    }
  }

  // A form refused at its span. A class's members are all emitted, so in one of std's functions
  // the program calls none of the code of, it panics where it would run instead.
  /** @throws {CompileError} */
  unmeant(
    this: Mut<this>,
    name: string,
    at: Ref<Span>,
    args: string[],
  ): string {
    const error = this.refused(name, at, args);
    const holder = this.outermost();
    if (this.bodyAt(holder).start < STD_BASE || this.live.has(holder))
      throw error;
    if (!this.lacking.has(holder)) this.lacking.set(holder, error.message);
    return `$fsh.panic(${JSON.stringify(error.message)}, ${this.place(at)})`;
  }

  // Notes a Promise call whose functions JavaScript lets go on once nothing waits for them: a
  // warning there, or for std's own at each of the program's calls that come to it.
  goesOn(this: Mut<this>, name: string, at: Ref<Span>): void {
    const holder = this.outermost();
    if (this.ofStd(holder)) this.leaving.add(holder);
    else this.warnUnstopped(name, at);
  }

  // Whether a function is std's, in the part every program has or in one of its modules.
  ofStd(id: InstanceId): boolean {
    const start = this.bodyAt(id).start;
    if (start >= STD_BASE) return true;
    const files: Ref<SourceFile[]> = this.checked.tables.files;
    const i = fileIndexAt(files, start);
    return i >= 0 && files[i as usize]!.std;
  }

  warnUnstopped(this: Mut<this>, name: string, at: Ref<Span>): void {
    if (this.warnings.some((w) => w.start === at.start && w.end === at.end))
      return;
    this.warnings.push(
      catalogued("W0023", "warnings.unstopped", [name], at.start, at.end),
    );
  }

  // The warnings of the program's calls of std's functions that leave others running.
  leavingCalls(this: Mut<this>): void {
    const calls = this.stdCalls.map((c) => ({ ...c }));
    for (const { id, start, end } of calls) {
      let seen = new Set<InstanceId>([id]);
      let left: InstanceId[] = [id];
      while (left.length > 0) {
        const next = left.pop()!;
        if (this.leaving.has(next)) {
          const name = this.bodyAt(id).name.replace(/^__/, "");
          this.warnUnstopped(name, { start, end });
          break;
        }
        for (const to of this.calledBy.get(next) ?? [])
          if (!seen.has(to)) {
            seen.add(to);
            left.push(to);
          }
      }
    }
  }

  // The warnings no comment or `@allow` turns off, and one for each of those that turned none off.
  warned(this: Ref<this>): CompileError[] {
    let found: CompileError[] = [];
    for (const w of this.warnings)
      found.push(writtenError(this.checked.tables.files, w.clone()));
    found.sort((a, b) => (a.start as i64) - (b.start as i64));
    let off: Suppression[] = [];
    for (const s of this.checked.tables.suppressions ?? [])
      if (s.names.some((n) => JS_ONLY.has(n))) off.push(s.clone());
    const { kept, unused } = suppressed(
      found,
      (w) => w.code,
      off,
      (n) => JS_ONLY.has(n),
    );
    let out = [...kept, ...unused];
    for (let i: usize = 0; i < out.length; i++)
      out[i]!.sources = [...this.sources];
    return out;
  }

  // Notes a call of a function of std's, which refuses what `unmeant` let stand in one that the
  // program's code now reaches.
  /** @throws {CompileError} */
  calls(this: Mut<this>, id: InstanceId, at: Ref<Span>): void {
    if (!this.ofStd(id)) return;
    const holder = this.outermost();
    if (this.ofStd(holder)) {
      let from = this.calledBy.get(holder) ?? [];
      from.push(id);
      this.calledBy.set(holder, from);
    } else this.stdCalls.push({ id, start: at.start, end: at.end });
    if (this.bodyAt(id).start < STD_BASE || this.live.has(id)) return;
    if (this.bodyAt(holder).start >= STD_BASE && !this.live.has(holder)) return;
    let left: InstanceId[] = [id];
    while (left.length > 0) {
      const next = left.pop()!;
      if (this.live.has(next)) continue;
      this.live.add(next);
      const lacks = this.lacking.get(next);
      if (lacks !== undefined) {
        const from: Span = this.calledAt.get(this.current) ?? {
          start: at.start,
          end: at.end,
        };
        const name = this.bodyAt(next).name.replace(/^__/, "");
        throw this.refused("inStd", from, [lacks, name]);
      }
      left.push(...(this.calledBy.get(next) ?? []));
    }
  }

  // Whether a const is made by its first read, or by start-up: one comptime computes in a native
  // build, or a `lazy` one.
  madeOnce(id: InstanceId): boolean {
    const body = this.bodyAt(id);
    return (
      body.comptime === "const" ||
      (body.comptime === undefined && body.name.startsWith("lazy "))
    );
  }

  // Whether a const's value is awaited, as start-up makes it.
  pausing(id: InstanceId): boolean {
    return awaitsAtTop(statementsOf(this.checked.tables.arenas, this.inst(id)));
  }

  // The names a function, and the closures in it, declares.
  declares(this: Mut<this>, id: InstanceId): void {
    let names: string[] = [];
    for (const p of this.bodyAt(id).params)
      walkWhile({ of: "param", node: p }, (n) => {
        if (n.of === "pattern" && n.node.kind === "ident")
          names.push(n.node.name);
        return true;
      });
    walkWhile(
      {
        of: "stmts",
        node: statementsOf(this.checked.tables.arenas, this.inst(id)),
      },
      (n) => {
        if (n.of === "pattern" && n.node.kind === "ident")
          names.push(n.node.name);
        return true;
      },
    );
    for (const name of names) this.scope.add(name);
  }

  // Whether a type is a generic function's own, which each call of it makes an instance of.
  generic(t: Type | undefined): boolean {
    const r =
      t !== undefined ? this.checked.tables.typing.recOf(t!) : undefined;
    return r !== undefined && r.kind === "closure" && r.generic !== undefined;
  }

  // The type of the local a name reads.
  heldBy(id: usize): Type | undefined {
    const local = this.hir(this.current).localOf(id);
    return local !== undefined
      ? this.checked.tables.arenas.localOf(local!)!.type
      : undefined;
  }

  // Whether running a disposer does nothing the rest of the program could see: it calls nothing, can't
  // panic and changes only `this`'s own fields. With `losing`, whether going on with an async
  // function whose result nothing waits for does nothing: it only sleeps and ends.
  quiet(id: InstanceId, losing: boolean): boolean {
    const at = this.inst(id);
    if (this.emitting(id) || at.setters.ids().length > 0) return false;
    let calm = true;
    for (const s of statementsOf(this.checked.tables.arenas, at))
      walkWhile({ of: "stmt", node: s }, (n) => {
        if (n.of === "stmt" && n.node.kind === "throw" && !losing) calm = false;
        if (n.of !== "expr" || !calm) return calm;
        const e = n.node;
        switch (e.kind) {
          case "int":
          case "float":
          case "bigint":
          case "null":
          case "bool":
          case "string":
          case "ident":
          case "this":
          case "conditional":
          case "array":
          case "object":
            break;
          case "template":
            calm = losing;
            break;
          case "member":
            // A getter runs code of its own.
            calm = at.calls.getById(e.id) === undefined;
            break;
          case "binary":
            calm =
              /^([<>]=?|[!=]==?|&&|\|\||\?\?)$/.test(e.op) &&
              at.calls.getById(e.id) === undefined;
            break;
          case "unary":
            // A Promise it was given may do anything.
            calm =
              e.op === "!" ||
              (losing && e.op === "await" && e.operand.kind === "call");
            break;
          case "assign":
            calm =
              !losing &&
              e.op === "=" &&
              e.target.kind === "member" &&
              e.target.object.kind === "this";
            break;
          case "call":
            calm = losing && this.idles(at, e);
            break;
          case "new": {
            const target = at.calls.getById(e.id);
            calm =
              losing &&
              target !== undefined &&
              this.bodyAt(target!).start >= STD_BASE;
            break;
          }
          default:
            calm = false;
        }
        return calm;
      });
    return calm;
  }

  // Whether an instance's body is out, being emitted, as its own or one of its closures is.
  emitting(id: InstanceId): boolean {
    let at = this.current;
    while (at !== id) {
      // An export is looked at before any instance is emitted.
      if ((at as usize) === 0) return false;
      const parent = this.bodyAt(at).closure?.parent;
      if (parent === undefined) return false;
      at = parent!;
    }
    return true;
  }

  // Whether a Promise written as a call does nothing past its first wait that the program could see.
  idles(at: Ref<Instance>, x: Ref<Expr>): boolean {
    if (x.kind !== "call") return false;
    const target = at.calls.getById(x.id);
    if (target === undefined)
      return (
        x.callee.kind === "ident" && /^(sleep|yieldNow)$/.test(x.callee.name)
      );
    return this.bodyAt(target!).async === true && this.quiet(target!, true);
  }

  // Whether a Promise written as a call is an async function's that never waits, so awaiting it runs
  // it to its end at once.
  atOnce(at: Ref<Instance>, x: Ref<Expr>): boolean {
    const target = x.kind === "call" ? at.calls.getById(x.id) : undefined;
    if (target === undefined || this.emitting(target!)) return false;
    const body = this.bodyAt(target!);
    if (body.async !== true || body.generator === true) return false;
    const of = this.inst(target!);
    let waits = false;
    for (const s of statementsOf(this.checked.tables.arenas, of))
      walkWhile({ of: "stmt", node: s }, (n) => {
        if (n.of === "stmt" && n.node.kind === "forOf" && n.node.await)
          waits = true;
        if (n.of !== "expr" || waits) return !waits;
        const e = n.node;
        if (e.kind === "function" || e.kind === "arrow") return false;
        if (e.kind === "unary" && e.op === "await")
          waits = !this.atOnce(of, e.operand);
        return !waits;
      });
    return !waits;
  }

  // An instance made here, which JavaScript drops without running its disposer: refused unless the
  // program couldn't tell.
  /** @throws {CompileError} */
  disposes(this: Mut<this>, c: ClassType, at: Ref<Span>): string | undefined {
    const named = this.disposing(c);
    return named === undefined
      ? undefined
      : this.unmeant("disposers", at, [named!]);
  }

  // The class whose disposer an instance would miss running, or undefined for one that wouldn't.
  disposing(c: ClassType): string | undefined {
    let of: ClassType | undefined = c;
    while (of !== undefined) {
      const r = this.checked.tables.typing.rec(of!);
      const named = r.generic?.name ?? r.name;
      const disposes = r.disposes === true;
      const base = r.base;
      const disposer = this.checked.tables.disposers.get(of!);
      if (
        disposes &&
        (disposer === undefined ||
          !this.quiet(disposer!, false) ||
          // Setting one lent to it changes what it was lent.
          r.fields.some((f) => this.lent(f.type)))
      )
        return named;
      of = base;
    }
    return undefined;
  }

  // Whether dropping a generator of the type may run a `finally` it stopped inside.
  finalizes(t: Type | undefined): boolean {
    const typing: Ref<Typing> = this.checked.tables.typing;
    return (
      t !== undefined &&
      typing.holdsPart(
        t!,
        (u) => {
          const r = typing.recOf(u);
          return (
            r !== undefined && r.kind === "generator" && r.finalizes === true
          );
        },
        true,
      )
    );
  }

  // `g.next()` on a generator with a `finally`, which native code runs as `g` goes out of scope and
  // JavaScript doesn't, so the function must close it.
  steps(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): void {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member" || callee.name !== "next") return;
    if (this.inUser() === false) return;
    if (!this.finalizes(this.typeOf(callee.object))) return;
    this.stepped.push({
      by: this.current,
      local: this.inst(this.current).locals.getById(callee.object.id),
      at: { start: e.start, end: e.end },
    });
  }

  // Refuses a generator stepped in the function just emitted that a way out of it leaves unclosed.
  /** @throws {CompileError} */
  endsSteps(this: Mut<this>, id: InstanceId): void {
    const stepped = this.stepped.clone();
    this.stepped = stepped.filter((s) => s.by !== id);
    const left = stepped.find(
      (s) => s.by === id && (s.local === undefined || !this.closed(s.local!)),
    );
    if (left !== undefined) throw this.refused("droppedGenerators", left!.at);
  }

  // Whether a generator held by a local of the function is closed on every way out of its scope once
  // it is used: by a `return()` or a `for...of` beside its declaration with nothing leaving before
  // it, or by the `finally` of a `try` there. Closing it in other ways is refused all the same.
  closed(local: LocalId): boolean {
    const at = this.inst(this.current);
    const list = statementsOf(this.checked.tables.arenas, at);
    for (const p of this.bodyAt(this.current).params)
      if (at.locals.getById(p.id) === local)
        return this.closesFrom(list, 0, local);
    // What follows its declaration in a list of statements, or undefined in one without it.
    const seek = (l: Ref<Stmt[]>): boolean | undefined => {
      for (let i: usize = 0; i < l.length; i++)
        if (l[i]!.kind === "let" && at.locals.getById(l[i]!.id) === local)
          return this.closesFrom(l, i + 1, local);
      return undefined;
    };
    let closes = seek(list);
    walkWhile({ of: "stmts", node: list }, (n) => {
      if (closes !== undefined || n.of === "func" || n.of === "classNode")
        return false;
      if (n.of === "switchCase") closes = seek(n.node.body);
      if (n.of !== "stmt") return true;
      const s = n.node;
      switch (s.kind) {
        case "block":
        case "while":
        case "doWhile":
        case "for":
        case "forOf":
        case "forIn":
          closes = seek(s.body);
          break;
        case "if":
          closes = seek(s.then);
          if (s.else !== undefined) closes ??= seek(s.else!);
          break;
        case "try":
          closes = seek(s.block);
          if (s.handler !== undefined) closes ??= seek(s.handler!);
          if (s.finalizer !== undefined) closes ??= seek(s.finalizer!);
          break;
        default:
          break;
      }
      return true;
    });
    return closes === true;
  }

  closesFrom(list: Ref<Stmt[]>, from: usize, local: LocalId): boolean {
    let open = false;
    // Once closed it stays so, whatever is asked of it, until it is given another generator.
    let done = false;
    for (let i = from; i < list.length; i++) {
      const s: Ref<Stmt> = list[i]!;
      if (s.kind === "try" && s.finalizer !== undefined) {
        const last: Ref<Stmt[]> = s.finalizer!;
        const k = last.findIndex((x) => this.closing(x, local));
        if (k >= 0) {
          let leaves = false;
          for (let j: usize = 0; j <= (k as usize); j++)
            if (this.exits(last[j]!, local)) leaves = true;
          if (leaves) return false;
          done = true;
          continue;
        }
      }
      if (
        (s.kind === "forOf" && this.isLocal(s.right, local)) ||
        this.drains(list, i, local)
      ) {
        done = true;
        continue;
      }
      if (
        (done || !open) &&
        s.kind === "expr" &&
        s.expr.kind === "assign" &&
        s.expr.op === "=" &&
        this.isLocal(s.expr.target, local)
      ) {
        done = false;
        open = false;
        continue;
      }
      if (done ? !this.regiven(s, local) : !open && !this.uses(s, local))
        continue;
      if (done || this.exits(s, local)) return false;
      open = true;
      done = this.closing(s, local);
    }
    return done || !open;
  }

  // Whether the statement at `i` steps the local to its end: `while (r.done === false)`, or `!r.done`,
  // where `r` is only ever given what the local's `next` gives, and nothing leaves the loop early.
  drains(list: Ref<Stmt[]>, i: usize, local: LocalId): boolean {
    const loop: Ref<Stmt> = list[i]!;
    if (loop.kind !== "while" && loop.kind !== "for") return false;
    const cond: Ref<Expr | undefined> =
      loop.kind === "while" ? loop.cond : loop.test;
    if (cond === undefined) return false;
    const read: Ref<Expr> | undefined =
      cond.kind === "unary" && cond.op === "!"
        ? cond.operand
        : cond.kind === "binary" &&
            cond.op === "===" &&
            cond.right.kind === "bool" &&
            !cond.right.value
          ? cond.left
          : undefined;
    if (read === undefined || read.kind !== "member" || read.name !== "done")
      return false;
    const at = this.inst(this.current);
    const step = at.locals.getById(read.object.id);
    if (step === undefined) return false;
    const steps = (e: Ref<Expr | undefined>): boolean =>
      e !== undefined &&
      e.kind === "call" &&
      e.callee.kind === "member" &&
      e.callee.name === "next" &&
      this.isLocal(e.callee.object, local);
    let made = false;
    let only = !this.exits(loop, local);
    walkWhile({ of: "stmts", node: list }, (n) => {
      if (n.of === "stmt") {
        const s = n.node;
        if (s.kind === "let" && at.locals.getById(s.id) === step)
          made = steps(s.declarations[0]!.init);
        if (s.kind === "break" && at.jumps.getById(s.id)?.id === loop.id)
          only = false;
      } else if (n.of === "expr") {
        const e = n.node;
        if (e.kind === "assign" && at.locals.getById(rootOf(e.target)) === step)
          if (e.target.kind !== "ident" || e.op !== "=" || !steps(e.value))
            only = false;
        if (e.kind === "destructure") only = false;
      }
      return only;
    });
    return made && only;
  }

  // Whether a statement gives the local another generator somewhere in it.
  regiven(s: Ref<Stmt>, local: LocalId): boolean {
    let hit = false;
    walkWhile({ of: "stmt", node: s }, (n) => {
      if (n.of === "expr")
        if (n.node.kind === "assign" || n.node.kind === "destructure")
          hit = true;
      return !hit;
    });
    return hit && this.uses(s, local);
  }

  // Whether an expression is the local itself.
  isLocal(e: Ref<Expr>, local: LocalId): boolean {
    return (
      e.kind === "ident" &&
      this.inst(this.current).locals.getById(e.id) === local &&
      !this.lent(this.checked.tables.arenas.localOf(local)!.type)
    );
  }

  // Whether a statement names the local, in a closure too.
  uses(s: Ref<Stmt>, local: LocalId): boolean {
    const name = this.checked.tables.arenas.localOf(local)!.name;
    let hit = false;
    walkWhile({ of: "stmt", node: s }, (n) => {
      if (n.of === "expr" && n.node.kind === "ident" && n.node.name === name)
        hit = true;
      return !hit;
    });
    return hit;
  }

  // Whether a statement always calls the local's `return()`.
  closing(s: Ref<Stmt>, local: LocalId): boolean {
    if (s.kind !== "expr" && s.kind !== "let") return false;
    const at = this.inst(this.current);
    let hit = false;
    walkWhile({ of: "stmt", node: s }, (n) => {
      if (n.of !== "expr" || hit) return !hit;
      const e = n.node;
      if (e.kind === "call" && e.callee.kind === "member")
        if (
          e.callee.name === "return" &&
          at.locals.getById(e.callee.object.id) === local
        )
          hit = true;
      if (e.kind === "binary") return !/^(&&|\|\||\?\?)$/.test(e.op);
      if (e.kind === "assign") return e.op === "=";
      return (
        e.kind !== "conditional" &&
        e.kind !== "arrow" &&
        e.kind !== "function" &&
        !((e.kind === "call" || e.kind === "member") && e.optional)
      );
    });
    return hit;
  }

  // Whether a statement may end anywhere but at its own end, or give the local another generator. An
  // error the local's own calls raise ends it.
  exits(s: Ref<Stmt>, local: LocalId): boolean {
    const at = this.inst(this.current);
    let caught: Span[] = [];
    let hit = false;
    walkWhile({ of: "stmt", node: s }, (n) => {
      if (hit) return false;
      if (n.of !== "expr" && n.of !== "stmt")
        return n.of !== "func" && n.of !== "classNode";
      const x: Span =
        n.of === "expr"
          ? { start: n.node.start, end: n.node.end }
          : { start: n.node.start, end: n.node.end };
      const id = n.of === "expr" ? n.node.id : n.node.id;
      let raises = at.raises.getById(id) !== undefined;
      if (n.of === "stmt") {
        const t = n.node;
        if (t.kind === "return") hit = true;
        if (t.kind === "throw") raises = true;
        if (t.kind === "break" || t.kind === "continue") {
          const to = at.jumps.getById(id);
          if (to === undefined || to.start < s.start || to.end > s.end)
            hit = true;
        }
        if (t.kind === "try" && t.handler !== undefined)
          if (t.block.length > 0)
            caught.push({
              start: t.block[0]!.start,
              end: t.block[t.block.length - 1]!.end,
            });
      } else {
        const e = n.node;
        if (e.kind === "arrow" || e.kind === "function") return false;
        if (e.kind === "yield") hit = true;
        if (e.kind === "assign" && at.locals.getById(e.target.id) === local)
          hit = true;
        if (e.kind === "destructure") hit = true;
        if (
          e.kind === "call" &&
          e.callee.kind === "member" &&
          at.locals.getById(e.callee.object.id) === local
        )
          raises = false;
      }
      if (raises && !caught.some((c) => c.start <= x.start && x.end <= c.end))
        hit = true;
      return !hit;
    });
    return hit;
  }

  fresh(this: Mut<this>, wanted: string): string {
    const base = jsName(wanted.replace(/[^\w$]/g, "_"), "f");
    let name = base;
    let n = 2;
    while (this.taken.has(name)) {
      name = `${base}$${n}`;
      n++;
    }
    this.taken.add(name);
    return name;
  }

  // A local's name in the module. A closure's binding for a capture is named as the variable it
  // captures, which JavaScript's own scoping then reaches.
  localName(id: LocalId): string {
    let at = id;
    let holder = this.current;
    for (let depth = 0; depth < 64 && this.inUser() !== undefined; depth++) {
      const captures = this.inst(holder).captures === undefined ? undefined : this.inst(holder).captures.clone();
      if (captures === undefined) break;
      const outer = captures!.get(at);
      if (outer === undefined || outer === "this") break;
      const parent = this.bodyAt(holder).closure?.parent;
      if (parent === undefined) break;
      at = outer as LocalId;
      holder = parent!;
    }
    const name = this.checked.tables.arenas.localOf(at)!.name;
    return this.renamed.has(at)
      ? `$v${at}`
      : this.meant.has(name)
        ? this.ownName(name)
        : jsName(name === "%" ? "$topic" : name, `$v${at}`);
  }

  // The name of a binding of the program's that hides what the module means by it. It goes by the name
  // alone, since a call of a nested function that captures nothing holds no local.
  // A std file's own name may hold a hyphen, which JavaScript's can't.
  ownName(name: string): string {
    return this.meant.has(name) ? `$v_${name.replace(/-/g, "_")}` : name;
  }

  // Names a local apart where the value it is given reads another of its name, which JavaScript's own
  // `let` hides from there on.
  apart(this: Mut<this>, local: LocalId, given: Ref<Expr>): void {
    const name = this.checked.tables.arenas.localOf(local)!.name;
    const other = (id: LocalId | "this" | undefined) =>
      id !== undefined &&
      id !== "this" &&
      id !== local &&
      this.checked.tables.arenas.localOf(id as LocalId)!.name === name;
    const hir = this.hir(this.current);
    let hit = false;
    walkWhile({ of: "expr", node: given }, (n) => {
      if (n.of === "objectProp" && n.node.kind === "shorthand")
        hit = hit || other(hir.localOf(n.node.id));
      if (n.of !== "expr") return !hit;
      const x = n.node;
      if (x.kind === "ident") hit = hit || other(hir.localOf(x.id));
      if (x.kind !== "arrow" && x.kind !== "function") return !hit;
      const run = hir.callOf(x.id);
      const captures = run !== undefined ? this.inst(run).captures : undefined;
      if (captures !== undefined)
        for (const from of captures.values()) hit = hit || other(from);
      return false;
    });
    if (hit) this.renamed.add(local);
  }

  // Whether the instance being emitted is the program's own, or undefined before any is.
  inUser(): boolean | undefined {
    if ((this.current as usize) === 0) return undefined;
    return this.bodyAt(this.current).start < STD_BASE;
  }

  // The module-level name of a function, reaching it.
  /** @throws {CompileError} */
  functionName(this: Mut<this>, id: InstanceId, at: Ref<Span>): string {
    this.reach(id, at);
    const known = this.names.get(id);
    if (known !== undefined) return known;
    const wanted = this.madeOnce(id)
      ? `${this.bodyAt(id).name.replace(/^lazy /, "")}$const`
      : undigested(this.inst(id).symbol);
    const name = this.fresh(wanted);
    this.names.set(id, name);
    return name;
  }

  /** @throws {CompileError} */
  reach(this: Mut<this>, id: InstanceId, at: Ref<Span>): void {
    if (this.reached.has(id)) return;
    if (this.bodyAt(id).foreign === true)
      throw this.refused(
        this.bodyAt(id).rust !== undefined ? "rustFunctions" : "cFunctions",
        at,
      );
    if (this.bodyAt(id).js !== undefined) throw this.refused("npmPackages", at);
    const owner = this.bodyAt(id).self?.type;
    const ofStd = this.bodyAt(id).start >= STD_BASE;
    this.reached.add(id);
    this.noteCaller(id, ofStd, at);
    if (owner !== undefined) {
      this.reachClass(owner, at);
      return;
    }
    this.queue.push(id);
  }

  // Where a function of std's is reported when it's refused: at the program's call that reached it.
  noteCaller(
    this: Mut<this>,
    id: InstanceId,
    ofStd: boolean,
    at: Ref<Span>,
  ): void {
    const caller = this.calledAt.get(this.current);
    if (caller !== undefined) this.calledAt.set(id, caller!);
    else if (ofStd && this.inUser() !== false)
      this.calledAt.set(id, { start: at.start, end: at.end });
  }

  // A class reached: its base first, then every member it compiles, since a call through its
  // base runs an override nothing names.
  /** @throws {CompileError} */
  reachClass(this: Mut<this>, c: ClassType, at: Ref<Span>): string {
    const key = idOf(c);
    const known = this.classNames.get(key);
    if (known !== undefined) return known;
    if (this.checked.tables.typing.rec(c).rust !== undefined)
      throw this.refused("rustTypes", at);
    if (
      this.checked.tables.typing
        .rec(c)
        .fields.some((f) => f.name === "#embedded base")
    )
      throw this.refused("mapSetClasses", at);
    const base = this.checked.tables.typing.rec(c).base;
    const wanted =
      this.checked.tables.typing.rec(c).generic?.name ??
      this.checked.tables.typing.rec(c).name;
    if (base !== undefined) this.reachClass(base!, at);
    const name = this.fresh(wanted);
    this.classNames.set(key, name);
    this.classOrder.push(c);
    const jsonDefaults = this.checked.tables.jsonDefaults.get(c);
    if (jsonDefaults !== undefined) {
      for (const id of jsonDefaults.values()) this.functionName(id, at);
    }
    let own: InstanceId[] = [];
    const all = [...this.checked.instances];
    for (const id of all) {
      const x = this.inst(id);
      const body = this.bodyAt(id);
      if (
        x.retired === true ||
        !x.concrete ||
        body.closure !== undefined ||
        body.abstract === true ||
        body.template === true ||
        body.comptime !== undefined
      )
        continue;
      const self = body.self?.type;
      if (self === undefined || idOf(self) !== key) continue;
      own.push(id);
    }
    // What an exported class's members are called by from JavaScript takes the plain names.
    const lent = own.filter((id) =>
      this.checked.tables.exportedMembers.has(id),
    );
    const rest = own.filter((id) => !lent.includes(id));
    // A base's method copied for `super` to call shares its name with the override it is kept beside.
    own = [
      ...lent,
      ...rest.filter((id) => this.bodyAt(id).copyOf === undefined),
      ...rest.filter((id) => this.bodyAt(id).copyOf !== undefined),
    ];
    for (const id of own) {
      const m = memberOf(this.bodyAt(id).name);
      if (this.bodyAt(id).self!.constructor || m === undefined) continue;
      const slot = `${m.static ? "static " : ""}${m.accessor !== undefined ? m.accessor! : ""} ${m.name}`;
      const instance = `${slot} ${this.instanceKey(id)}`;
      let known: string | undefined = undefined;
      let count = this.methodCounts.get(`${key} ${slot}`) ?? 0;
      const overridden = this.methodKeys.has(`${key} ${instance}`);
      let above = overridden ? undefined : base;
      while (above !== undefined) {
        known = known ?? this.methodKeys.get(`${idOf(above)} ${instance}`);
        if (count === 0)
          count = this.methodCounts.get(`${idOf(above)} ${slot}`) ?? 0;
        above = this.checked.tables.typing.rec(above).base;
      }
      const named =
        known ??
        (count === 0
          ? m.name
          : `${m.name.replace(/[^\w$]/g, "_")}$${count + 1}`);
      this.methodCounts.set(
        `${key} ${slot}`,
        known === undefined ? count + 1 : count,
      );
      if (!overridden) this.methodKeys.set(`${key} ${instance}`, named);
      this.methodNames.set(id, named);
    }
    const made = own.filter((id) => this.bodyAt(id).self!.constructor);
    if (made.length > 1)
      for (const [i, id] of made.entries())
        this.constructors.set(id, i as usize);
    for (const id of own) {
      if (this.reached.has(id)) continue;
      const ofStd = this.bodyAt(id).start >= STD_BASE;
      this.reached.add(id);
      this.noteCaller(id, ofStd, at);
      this.queue.push(id);
    }
    this.members.set(key, own);
    return name;
  }

  // Which of a method's instances one is: what its own type parameters stand for in it.
  instanceKey(id: InstanceId): string {
    let own = new Set<string>();
    for (const p of this.bodyAt(id).typeParams ?? []) own.add(p.name);
    let out: string[] = [];
    for (const [name, t] of this.inst(id).bindings)
      if (name.startsWith("#") || own.has(name) || name === NEW_TARGET)
        out.push(typeKey(t));
    return out.join(",");
  }

  /** @throws {CompileError} */
  module(this: Mut<this>): JsModule {
    const none: Span = { start: 0, end: 0 };
    const all = [...this.checked.instances];
    let main: InstanceId | undefined = undefined;
    for (const id of all) {
      const owner = this.bodyAt(id).self?.type;
      if (owner !== undefined) {
        const named = this.checked.tables.typing.rec(owner!).name;
        this.classesByName.set(named, owner!);
        this.meant.add(
          this.checked.tables.typing.rec(owner!).generic?.name ?? named,
        );
        continue;
      }
      if (this.ofStd(id) && this.bodyAt(id).closure === undefined)
        this.meant.add(undigested(this.inst(id).symbol));
      if (
        this.inst(id).symbol === "main" &&
        this.bodyAt(id).closure === undefined
      )
        main = id;
    }
    let values: ModuleValue[] = [];
    for (const v of this.checked.tables.moduleValues)
      if (
        !this.without.some((n) => v.name === n || v.name.startsWith(`${n}::`))
      )
        values.push(structuredClone(v));
    // What JavaScript may change is told first, as what `main` runs is written by it too.
    for (const v of values) this.opensExport(v);
    this.open = values.length > 0;
    const mainName =
      main !== undefined && !this.library
        ? this.functionName(main!, none)
        : undefined;
    this.drain();
    for (const v of values) {
      this.trying = v.name;
      this.reachExport(v);
      this.drain();
    }
    const exports = exportTree(values);
    let entries: string[] = [];
    let made: string[] = [];
    let exported: string[] = [];
    for (const [name, node] of exports) {
      this.trying = name;
      let shown = this.exportText(name, node, entries, "");
      if (shown === undefined) continue;
      if (!IDENTIFIER.test(shown!)) {
        const held = this.fresh(name);
        made.push(`const ${held} = ${shown!};`);
        shown = held;
      }
      exported.push(
        `${shown!} as ${IDENTIFIER.test(name) ? name : JSON.stringify(name)}`,
      );
    }
    this.trying = undefined;
    const written = this.settled(
      [...this.texts.values(), ...entries, ...made].join("\n"),
    );
    this.clones = this.valued || written.includes("$fsh.clone(");
    let shapes: string[] = [];
    // Writing a shape may add the shapes of its parts.
    for (let i: usize = 0; i < this.shapes.length; i++) {
      this.kept = this.shapes[i]!.kept;
      shapes.push(this.shapeText({ ...this.shapes[i]! }));
      this.kept = false;
    }
    let out: string[] = [
      jsRuntime(
        this.release,
        shapes.length > 0,
        this.told || this.readsJson || this.tells(),
        this.told,
        this.readsJson,
        this.writesJson,
        this.clones,
      ),
    ];
    if (shapes.length > 0) out.push(`$fsh.types([${shapes.join(", ")}]);`);
    const order = [...this.classOrder];
    this.hides = order.some((c) => this.keepsPrivate(c));
    for (const c of order) out.push(this.classText(c));
    for (const [id, text] of this.texts)
      if (this.bodyAt(id).self === undefined) out.push(text);
    out.push(...entries);
    if (exported.length > 0) out.push(`export { ${exported.join(", ")} };`);
    if (mainName !== undefined) out.push(`$fsh.main(${mainName});`);
    // Consts are made in the order starting up makes them, so those only exported come after it.
    out.push(...made);
    const js = this.settled(`${out.join("\n")}\n`);
    const looks =
      this.looks.length > 0 ? `\n$fsh.looks = [${this.looks.join(", ")}];` : "";
    const shown = `${this.valued ? jsValues(this.keyed) : ""}${this.shows || js.includes("$fsh.kept(") ? SHOW : ""}${looks}`;
    const helpers = `${shown}${jsMethods(js + shown)}`;
    const start = out[0]!.length as i64;
    const rest = `${helpers}${js.slice(start)}`;
    this.leavingCalls();
    return {
      js: `${usedOf(out[0]!, rest)}${rest}`,
      dts: this.declarations(exports),
      warnings: this.warned(),
    };
  }

  opensExport(this: Mut<this>, v: Ref<ModuleValue>): void {
    if (v.kind === "function" || v.kind === "const") this.opensAll(v.id);
    if (v.kind !== "class") return;
    this.opens(v.type, true);
    for (const s of this.staticsOf(v.type)) this.opensAll(s.id);
  }

  /** @throws {CompileError} */
  reachExport(this: Mut<this>, v: Ref<ModuleValue>): void {
    const written = (this.checked.tables.moduleExports ?? []).find(
      (e) => e.name === v.name,
    );
    const at: Span =
      written !== undefined
        ? { start: written.at.start, end: written.at.end }
        : { start: 0, end: 0 };
    if (v.kind === "function" || v.kind === "const") {
      if (v.kind === "const" && !this.library && this.late(v.id))
        throw this.refused("exportAwaited", at);
      this.functionName(v.id, at);
    }
    if (v.kind === "function") for (const id of v.signatures) this.enter(id);
    if (v.kind !== "class") return;
    this.reachClass(v.type, at);
    // JavaScript drops one it makes without running its disposer too.
    const disposing =
      this.exportedConstructor(v.type) !== undefined
        ? this.disposing(v.type)
        : undefined;
    if (disposing !== undefined)
      throw this.refused("disposers", at, [disposing!]);
    for (const s of this.staticsOf(v.type))
      if (!s.signature) this.functionName(s.id, at);
  }

  // Whether start-up waits before it makes a const, which then has no value as the module loads.
  late(id: InstanceId): boolean {
    const run = this.checked.instances.find(
      (i) => this.bodyAt(i).name === START_UP,
    );
    if (run === undefined) return false;
    const name = this.bodyAt(id).name;
    let waits = false;
    for (const s of statementsOf(this.checked.tables.arenas, this.inst(run!))) {
      if (awaitsUnder({ of: "stmt", node: s })) waits = true;
      if (madeConst(s) === name) return waits;
    }
    return false;
  }

  opensAll(this: Mut<this>, id: InstanceId): void {
    this.enter(id);
    const count = this.bodyAt(id).params.length;
    for (let k: usize = 0; k < count; k++) {
      const local = this.hir(id).localOf(this.bodyAt(id).params[k]!.id);
      if (local === undefined) continue;
      const t = this.checked.tables.arenas.localOf(local!)!.type;
      this.opens(t, false);
    }
    const returns = this.inst(id).returns;
    this.opens(returns, true);
  }

  // Notes what JavaScript gives and gets as changed, since it may change it, and whether it gets a
  // function. `out` is whether the value goes out to it.
  opens(this: Mut<this>, given: Type, out: boolean): void {
    let left: [Type, boolean][] = [[given, out]];
    while (left.length > 0) {
      const [t, way] = left.pop()!;
      const key = `${way ? "out" : "in"} ${typeKey(t)}`;
      if (this.opened.has(key)) continue;
      this.opened.add(key);
      const parts = this.checked.tables.typing.partsOf(t, true);
      for (const u of parts) {
        if (this.holds(u)) this.changesOf(u);
        const r = this.checked.tables.typing.recOf(u);
        if (r === undefined) continue;
        if (r.kind === "closure" || r.kind === "function") {
          if (way) this.leaks = true;
          for (const p of r.params) left.push([p, !way]);
          left.push([r.returns, way]);
        } else if (r.kind === "interface")
          for (const m of r.methods) {
            if (way) this.leaks = true;
            for (const p of m.params) left.push([p, !way]);
            left.push([m.returns, way]);
          }
        else if (r.kind === "dyn") left.push([r.of, way]);
        else if (r.kind === "future") left.push([r.gives, way]);
        else if (r.kind === "generator") left.push([r.yields, way]);
      }
    }
  }

  // The JavaScript for what a name exports, or undefined for a type, which is only declared. A
  // function whose tuples need noting gets an entry of its own that notes them first.
  /** @throws {CompileError} */
  exportText(
    this: Mut<this>,
    name: string,
    node: Ref<ExportNode>,
    entries: Mut<string[]>,
    pad: string,
  ): string | undefined {
    const v: Ref<ModuleValue | undefined> = node.value;
    if (v === undefined) {
      let parts: string[] = [];
      for (const [inner, held] of node.inner) {
        const text = this.exportText(inner, held, entries, `${pad}  `);
        if (text !== undefined)
          parts.push(`${pad}  ${JSON.stringify(inner)}: ${text!},\n`);
      }
      return parts.length > 0 ? `{\n${parts.join("")}${pad}}` : undefined;
    }
    switch (v.kind) {
      case "function": {
        const inner = this.names.get(v.id)!;
        const body = this.entry(v.id, inner);
        if (body === undefined) return inner;
        const entry = this.fresh(name);
        entries.push(`function ${entry}(...$v) ${body!}`);
        return entry;
      }
      case "const": {
        // The program's own never changes, so JavaScript gets one it may change.
        const type = this.inst(v.id).returns;
        return this.copy(`${this.names.get(v.id)!}()`, [type]);
      }
      case "enum": {
        let parts: string[] = [];
        for (const [m, t] of v.members) {
          const value = this.literal(t)!;
          parts.push(`${JSON.stringify(m)}: ${value}`);
          // TypeScript's enums name their numbers too.
          if (/^-?\d+$/.test(value))
            parts.push(`${JSON.stringify(value)}: ${JSON.stringify(m)}`);
        }
        return `{ ${parts.join(", ")} }`;
      }
      case "class": {
        const own = this.classNames.get(idOf(v.type))!;
        // A static member is a function of its own, which only JavaScript reaches through the class.
        const statics = this.staticsOf(v.type);
        for (const s of statics) {
          if (s.signature || this.attached.has(s.id)) continue;
          this.attached.add(s.id);
          const owner = this.classNames.get(idOf(s.owner))!;
          const given = this.attachedText(s);
          const other = statics.find(
            (o) =>
              s.of === "get" &&
              o.of === "set" &&
              o.name === s.name &&
              idOf(o.owner) === idOf(s.owner),
          );
          const as =
            s.of === "const" || s.of === "get"
              ? `get: ${given}${other !== undefined ? `, set: ${this.attachedText(other)}` : ""}`
              : s.of === "set"
                ? `set: ${given}`
                : `value: ${given}`;
          if (other !== undefined) this.attached.add(other.id);
          entries.push(
            `Object.defineProperty(${owner}, ${JSON.stringify(s.name)}, { ${as} });`,
          );
        }
        const given = this.exportedConstructor(v.type);
        const which =
          given !== undefined ? this.constructors.get(given!) : undefined;
        // The class takes which of its constructors to run first, which JavaScript's `new` leaves out.
        return which === undefined
          ? own
          : `new Proxy(${own}, { construct: ($c, $v, $n) => Reflect.construct($c, [${which}, ...$v], $n) })`;
      }
      case "type":
        return undefined;
    }
  }

  // A static member as JavaScript calls it.
  attachedText(this: Mut<this>, s: Ref<ExportedStatic>): string throws CompileError {
    const text = this.names.get(s.id)!;
    if (s.of === "const") {
      const type = this.inst(s.id).returns;
      const own = this.copy(`${text}()`, [type]);
      return own === `${text}()` ? text : `() => ${own}`;
    }
    const body = this.entry(s.id, text);
    return body === undefined ? text : `(...$v) => ${body!}`;
  }

  // The public static members of an exported class and its bases.
  staticsOf(c: ClassType): ExportedStatic[] {
    return this.checked.tables.exportedStatics
      .filter((s) => this.checked.tables.typing.isSubclass(c, s.owner))
      .map((s) => ({ ...s }));
  }

  exportedConstructor(c: ClassType): InstanceId | undefined {
    for (const id of this.members.get(idOf(c)) ?? [])
      if (
        this.bodyAt(id).self!.constructor &&
        this.checked.tables.exportedMembers.has(id)
      )
        return id;
    return undefined;
  }

  // The body of what JavaScript calls for an exported function, `inner`, given its arguments as
  // `$v`, or undefined where it can call the function itself.
  entry(this: Mut<this>, id: InstanceId, inner: string): string | undefined throws CompileError {
    this.enter(id);
    const first = `${this.exactClasses(id, false)}${this.takes(id, false)}${this.notes(id, false)}`;
    // JavaScript calls an async function to start it.
    const starts =
      this.bodyAt(id).async === true && this.bodyAt(id).generator !== true;
    if (first === "" && !starts) return undefined;
    const run = `${inner}(...$v)`;
    return `{\n${first}  return ${starts ? `$fsh.go(${run})` : run};\n}`;
  }

  // The type of each parameter, undefined for one that is a pattern.
  paramTypes(id: InstanceId): (Type | undefined)[] {
    return this.bodyAt(id).params.map((p) => {
      const local = this.hir(id).localOf(p.id);
      return local === undefined
        ? undefined
        : this.checked.tables.arenas.localOf(local!)!.type;
    });
  }

  // What comes first in a member of the program's own or a closure that an export may hand to
  // JavaScript.
  leaked(this: Mut<this>, id: InstanceId): string throws CompileError {
    const body = this.bodyAt(id);
    const own =
      body.start < STD_BASE &&
      !/\.(static )?((get|set) )?#/.test(body.name) &&
      this.checked.tables.moduleValues.some((v) => v.kind !== "type");
    if (!own) return "";
    const called =
      this.checked.tables.exportedMembers.has(id) ||
      (this.leaks && this.bodyAt(id).closure !== undefined);
    return `${called ? this.exactClasses(id, true) : ""}${called ? this.takes(id, true) : ""}${this.notes(id, true)}`;
  }

  // Rejects JavaScript callers passing a subclass where an exact base class is expected, since
  // concrete-class parameters dispatch statically to the base's methods.
  exactClasses(this: Mut<this>, id: InstanceId, named: boolean): string throws CompileError {
    let out = "";
    const pad = named ? "    " : "  ";
    const rests = this.bodyAt(id).params.map((p) => p.rest);
    const locals = this.bodyAt(id).params.map((p) =>
      this.hir(id).localOf(p.id),
    );
    const spans: Span[] = this.bodyAt(id).params.map((p) => ({
      start: p.start,
      end: p.end,
    }));
    const params = this.paramTypes(id);
    for (let i: usize = 0; i < params.length; i++) {
      const p = params[i];
      if (p === undefined) continue;
      const isRest = rests[i] === true;
      const baseType =
        isRest && this.kind(p) === "array"
          ? this.checked.tables.typing.rec(p as ArrayType).element
          : p;
      const inner = this.inside(baseType);
      if (this.lent(baseType) || this.kind(inner) !== "class") continue;
      const cls = inner as ClassType;
      const name = this.reachClass(cls, spans[i]!);
      const shown = JSON.stringify(
        `expected an instance of ${this.shownName(cls)}, not a subclass`,
      );
      const check = (x: string): string =>
        `if (${x} instanceof ${name} && globalThis.Object.getPrototypeOf(${x}) !== ${name}.prototype) throw new globalThis.TypeError(${shown});\n`;
      if (isRest && !named) {
        out += `${pad}for (let $i = ${i}; $i < $v.length; $i++) ${check("$v[$i]")}`;
      } else if (isRest) {
        const arg = this.localName(locals[i]!);
        out += `${pad}for (const $fshEl of ${arg}) ${check("$fshEl")}`;
      } else {
        const arg = named ? this.localName(locals[i]!) : `$v[${i}]`;
        out += `${pad}${check(arg)}`;
      }
    }
    return out;
  }

  // What gives a function its own copy of each value handed over to it, which JavaScript still holds
  // where Fish would have moved it, and of what each function it is given gives back. A value it is
  // lent is shared. `named` is as in `notes`.
  // ponytail: one it only reads is copied too; leave those out if calls with large arrays are slow.
  takes(this: Mut<this>, id: InstanceId, named: boolean): string {
    let out = "";
    const pad = named ? "    " : "  ";
    const rests = this.bodyAt(id).params.map((p) => p.rest);
    const locals = this.bodyAt(id).params.map((p) =>
      this.hir(id).localOf(p.id),
    );
    const types = this.paramTypes(id);
    for (const [i, t] of types.entries()) {
      if (t === undefined || this.lent(t)) continue;
      const rest = !named && rests[i as usize]!;
      const at = named
        ? this.localName(locals[i as usize]!)
        : rest
          ? "$v[$i]"
          : `$v[${i}]`;
      const given = this.inside(t);
      const gives = this.givesBack(given);
      const text =
        gives !== undefined
          ? this.copy("$f(...$a)", [gives!])
          : this.copy(at, [t!]);
      if (text === at || text === "$f(...$a)") continue;
      const own =
        gives !== undefined
          ? `(($f) => $f && ((...$a) => ${text}))(${at})`
          : text;
      out += rest
        ? `${pad}for (let $i = ${i}; $i < $v.length; $i++) $v[$i] = ${own};\n`
        : `${pad}${at} = ${own};\n`;
    }
    return out;
  }

  // What a function of the type gives, undefined where it isn't one.
  givesBack(t: Type | undefined): Type | undefined {
    if (t === undefined) return undefined;
    const typing: Ref<Typing> = this.checked.tables.typing;
    const r = typing.recOf(t);
    if (r === undefined) return undefined;
    if (r.kind === "closure" || r.kind === "function") return r.returns;
    if (r.kind !== "dyn") return undefined;
    const face = typing.rec(r.of);
    return face.methods.length === 1 && face.methods[0]!.name === "call"
      ? face.methods[0]!.returns
      : undefined;
  }

  // What notes the tuples a JavaScript caller gives an exported function, where the program tells
  // them from arrays: read from its arguments, or in a class's member, `named`, by their names.
  notes(this: Mut<this>, id: InstanceId, named: boolean): string {
    if (!this.tells()) return "";
    let out = "";
    const params: Ref<Param[]> = this.bodyAt(id).params;
    const rests = params.map((p) => p.rest);
    const locals = params.map((p) => this.hir(id).localOf(p.id));
    for (const [i, local] of locals.entries()) {
      if (local === undefined) continue;
      const t = this.checked.tables.arenas.localOf(local!)!.type;
      const typing: Ref<Typing> = this.checked.tables.typing;
      if (!typing.holdsPart(t, (u) => this.isTuple(u), true)) continue;
      this.told = true;
      const given = named
        ? this.localName(local!)
        : rests[i as usize]!
          ? `$v.slice(${i})`
          : `$v[${i}]`;
      out += `${named ? "    " : "  "}$fsh.note(${given}, ${this.shape(t, t)});\n`;
    }
    return out;
  }

  // Whether instances of a class have private fields, methods or accessors, its own or a base's.
  keepsPrivate(c: ClassType): boolean {
    const r = this.checked.tables.typing.rec(c);
    if (r.fields.some((f) => f.name.startsWith("#"))) return true;
    const own = this.members.get(idOf(c)) ?? [];
    const found = own.some((id) => {
      const m = memberOf(this.bodyAt(id).name);
      return m !== undefined && !m.static && m.name.startsWith("#");
    });
    return found || (r.base !== undefined && this.keepsPrivate(r.base!));
  }

  // Every function reached, emitted in turn. One of std's that is refused is reported where the
  // program first calls it.
  /** @throws {CompileError} */
  drain(this: Mut<this>): void {
    while (this.queue.length > 0) {
      const id = this.queue.shift()!;
      try {
        const text = this.instanceText(id);
        this.texts.set(id, text);
      } catch (e) {
        const at = this.calledAt.get(id);
        if (at !== undefined && e.start >= STD_BASE) {
          const name = this.bodyAt(id).name.replace(/^__/, "");
          throw catalogued(
            e.code,
            "jsgen.inStd",
            [e.message, name],
            at!.start,
            at!.end,
          );
        }
        throw e;
      }
    }
  }

  classText(c: ClassType): string {
    const r = this.checked.tables.typing.rec(c);
    const name = this.classNames.get(idOf(c))!;
    const base =
      r.base !== undefined ? this.classNames.get(idOf(r.base!)) : undefined;
    let lines: string[] = [
      `class ${name}${base !== undefined ? ` extends ${base}` : ""} {`,
    ];
    let inherited = new Set<string>();
    if (r.base !== undefined) {
      const base = this.checked.tables.typing.rec(r.base!);
      for (const f of base.fields) inherited.add(f.name);
    }
    // The name it prints by, where the module's is another.
    const shown = this.shownName(c);
    if (
      name !== shown &&
      !(this.members.get(idOf(c)) ?? []).some((id) =>
        /^static.* name$/.test(this.bodyAt(id).name.replace(/^.*\./, "")),
      )
    )
      lines.push(`  static name = ${JSON.stringify(shown)};`);
    for (const f of r.fields)
      if (f.name.startsWith("#") && !inherited.has(f.name))
        lines.push(`  ${privateName(f.name)};`);
    lines.push(...this.fieldOrder(c, inherited));
    for (const lent of this.lentPrivates.get(idOf(c)) ?? new Set<string>()) {
      const own = privateName(lent);
      const shown = JSON.stringify(lentName(name, lent));
      lines.push(`  get ${shown}() {\n    return this.${own};\n  }`);
      lines.push(`  set ${shown}($v) {\n    this.${own} = $v;\n  }`);
    }
    const own = this.members.get(idOf(c));
    let several: string[] = [];
    if (own !== undefined) {
      for (const id of own!) {
        const text = this.texts.get(id);
        if (text === undefined) continue;
        if (this.constructors.has(id)) several.push(text!);
        else lines.push(text!);
      }
    }
    if (several.length > 0)
      lines.push(
        `  constructor($fshWhich, ...$fshGiven) {\n    switch ($fshWhich) {\n${several.join("\n")}\n    }\n  }`,
      );
    // What a copy of an instance takes of the private fields its class alone can reach.
    let hidden: string[] = [];
    const above = r.base !== undefined && this.keepsPrivate(r.base!);
    for (const line of lines.slice(1))
      if (/^  #[^\s(]+;$/.test(line)) hidden.push(line.slice(2, -1));
    if (this.clones && this.keepsPrivate(c))
      lines.push(
        `  $fsh_copy($o, $f) {\n${above ? "    super.$fsh_copy($o, $f);\n" : ""}${hidden.map((h) => `    this.${h} = $f($o.${h});\n`).join("")}  }`,
      );
    lines.push("}");
    const text = lines.join("\n");
    // A base with nothing private is made blank for a subclass that has something.
    if (!this.clones || !this.hides) return text;
    const blank = `    if (arguments[0] === $fsh.BLANK) {\n${base !== undefined ? "      super($fsh.BLANK);\n" : ""}      return;\n    }\n`;
    return text.replace(
      /^  constructor\(.*\) \{\n/m,
      (head) => `${head}${blank}`,
    );
  }

  // The name instances of a class print by, as native code writes it.
  shownName(c: ClassType): string {
    const r = this.checked.tables.typing.rec(c);
    return shownAs(r.generic?.name ?? r.name).replace(/[@<].*$/, "");
  }

  // The declarations that give a class's instances their fields in the order they are written, which
  // is how they print, where its constructor sets them in another.
  fieldOrder(c: ClassType, inherited: Ref<Set<string>>): string[] {
    const names = this.checked.tables.typing
      .rec(c)
      .fields.map((f) => f.name)
      .filter((n) => !n.startsWith("#") && !inherited.has(n));
    let accessors = new Set<string>();
    let above = this.checked.tables.typing.rec(c).base;
    while (above !== undefined) {
      for (const id of this.members.get(idOf(above)) ?? []) {
        const b = this.bodyAt(id);
        if (b.self !== undefined && b.accessor !== undefined)
          accessors.add(this.methodNames.get(id) ?? b.name);
      }
      above = this.checked.tables.typing.rec(above).base;
    }
    if (names.some((n) => accessors.has(n)))
      return names.map(
        (n) =>
          `  ${symbolMemberSyntax(n) ?? (IDENTIFIER.test(n) ? n : JSON.stringify(n))};`,
      );
    const plainNames = names.filter((n) => IDENTIFIER.test(n));
    for (const id of this.members.get(idOf(c)) ?? []) {
      if (!this.bodyAt(id).self!.constructor) continue;
      let set: string[] = [];
      for (const m of (this.texts.get(id) ?? "").matchAll(
        /\bthis\.([\w$]+) = /g,
      ))
        if (plainNames.includes(m[1]!) && !set.includes(m[1]!)) set.push(m[1]!);
      const written = plainNames.filter((n) => set.includes(n));
      if (set.some((n, i) => n !== written[i as usize]!))
        return plainNames.map((n) => `  ${n};`);
    }
    return [];
  }

  // One instance's function, or its class member, as JavaScript.
  /** @throws {CompileError} */
  instanceText(this: Mut<this>, id: InstanceId): string {
    const outer = this.current;
    const within = this.within;
    this.enter(id);
    this.current = id;
    this.within = false;
    try {
      const member = this.bodyAt(id).self !== undefined;
      const constant = this.madeOnce(id);
      // Start-up gives one that awaits its value, and a library runs none.
      if (constant && this.pausing(id)) {
        if (this.library) throw this.refused("awaitedConsts", this.bodyAt(id));
        return `const ${this.names.get(id)!} = $fsh.once();`;
      }
      const header = constant
        ? `const ${this.names.get(id)!} = $fsh.once(function ()`
        : this.header(id);
      this.scope.clear();
      this.declares(id);
      const statements = this.takeBody(id);
      let text = "";
      try {
        text = this.block(statements, member ? "    " : "  ");
      } finally {
        this.putBody(id, statements);
      }
      const lead = member ? this.leaked(id) : "";
      this.endsSteps(id);
      const pad = member ? "  " : "";
      if (this.constructors.has(id))
        return `${pad}${header}\n${lead}${text}    }\n    return;\n  }`;
      const body = this.bodyAt(id);
      if (body.name === START_UP && body.closure === undefined)
        text = `  try {\n${text}  } catch (e) {\n    $fsh.starts(e, ${this.place(body)});\n  }\n`;
      if (body.async === true && body.generator !== true && !constant)
        return `${pad}${header} {\n${lead}${pad}  return $fsh.lazy(async () => {\n${text}${pad}  });\n${pad}}`;
      return `${pad}${header} {\n${lead}${text}${pad}}${constant ? ");" : ""}`;
    } finally {
      this.current = outer;
      this.within = within;
    }
  }

  // A body's statements, taken out while they are emitted, so reading them borrows nothing of the
  // emitter that the emitting changes.
  takeBody(this: Mut<this>, id: InstanceId): Stmt[] {
    const tree = this.bodyAt(id).tree;
    return this.checked.tables.arenas.takeTree(tree);
  }

  putBody(this: Mut<this>, id: InstanceId, statements: Stmt[]): void {
    const tree = this.bodyAt(id).tree;
    this.checked.tables.arenas.setTree(tree, statements);
  }

  /** @throws {CompileError} */
  header(id: InstanceId): string {
    const body = this.bodyAt(id);
    const params = this.params(id);
    const prefix = `${body.async === true && body.generator === true ? "async " : ""}`;
    const star = body.generator === true ? "*" : "";
    if (body.self === undefined)
      return `${prefix}function${star} ${this.names.get(id)!}(${params})`;
    if (body.self!.constructor) {
      const which = this.constructors.get(id);
      return which === undefined
        ? `constructor(${params})`
        : `case ${which}: {\n    let [${params}] = $fshGiven;\n    {`;
    }
    const m = memberOf(body.name)!;
    const name = declaredName(this.methodNames.get(id) ?? m.name);
    return `${m.static ? "static " : ""}${prefix}${m.accessor !== undefined ? `${m.accessor} ` : ""}${star}${name}(${params})`;
  }

  /** @throws {CompileError} */
  params(id: InstanceId): string {
    let out: string[] = [];
    const count = this.bodyAt(id).params.length;
    for (let i: usize = 0; i < count; i++) {
      const p: Ref<Param> = this.bodyAt(id).params[i]!;
      if (p.comptime) throw this.refused("comptimeParams", p);
      const local = this.hir(id).localOf(p.id);
      if (local === undefined) throw this.refused("paramForm", p);
      if (this.lendsScalar(local!))
        throw this.refused("mutableScalarBorrows", p);
      const t = this.checked.tables.arenas.localOf(local!)!.type;
      const left = !p.rest && this.empties(t) ? " = null" : "";
      out.push(`${p.rest ? "..." : ""}${this.localName(local!)}${left}`);
    }
    return out.join(", ");
  }

  // Whether a local is a `Mut` of what JavaScript passes as a copy.
  lendsScalar(local: LocalId): boolean {
    const t = this.checked.tables.arenas.localOf(local)!.type;
    if (typeof t === "string" || this.checked.tables.typing.kindOf(t) !== "ref")
      return false;
    const r = this.checked.tables.typing.rec(t);
    return r.kind === "ref" && r.mutable && this.byValue(r.to);
  }

  // Whether JavaScript passes a value of the type as a copy, so a borrow of it can't change it.
  byValue(t: Type): boolean {
    const p = this.plain(t);
    if (p === undefined || typeof p === "string") return true;
    const kind = this.checked.tables.typing.kindOf(p);
    return kind === "union" || kind === "literal";
  }

  /** @throws {CompileError} */
  block(this: Mut<this>, list: Ref<Stmt[]>, pad: string): string {
    let out = "";
    for (const s of list) out += this.statement(s, pad);
    return out;
  }

  /** @throws {CompileError} */
  statement(this: Mut<this>, s: Ref<Stmt>, pad: string): string {
    if (this.inst(this.current).unreached?.has(s) === true) return "";
    const inner = `${pad}  `;
    switch (s.kind) {
      case "expr":
        return `${pad}${this.expr(s.expr)};\n`;
      case "let": {
        // A const start-up makes: its value, made once, made here.
        const making = madeConst(s);
        if (making !== undefined) {
          const c = this.checked.instances.find(
            (i) =>
              this.bodyAt(i).name === making &&
              this.bodyAt(i).comptime === "const",
          );
          if (c === undefined) return "";
          const name = this.functionName(c!, s);
          return this.pausing(c!)
            ? `${pad}${name}.set(${this.value(s.declarations[0]!.init!)});\n`
            : `${pad}${name}();\n`;
        }
        if (s.keyword === "using" || s.keyword === "await using")
          throw this.refused("using", s);
        const keyword = s.keyword === "const" ? "const" : "let";
        let parts: string[] = [];
        const own = this.hir(this.current).localOf(s.id);
        const none =
          own !== undefined &&
          this.empties(this.checked.tables.arenas.localOf(own!)!.type);
        for (const d of s.declarations)
          parts.push(
            `${this.declarator(s, d)}${none && d.init === undefined ? " = null" : ""}`,
          );
        return `${pad}${keyword} ${parts.join(", ")};\n`;
      }
      case "return":
        return `${pad}return${s.value !== undefined ? ` ${this.value(s.value!)}` : this.empties(this.inst(this.current).returns) ? " null" : ""};\n`;
      case "if": {
        let text = `${pad}if (${this.expr(s.cond)}) {\n${this.block(s.then, inner)}${pad}}`;
        if (s.else !== undefined)
          text += ` else {\n${this.block(s.else!, inner)}${pad}}`;
        return `${text}\n`;
      }
      case "while":
        return `${pad}while (${this.expr(s.cond)}) {\n${this.block(s.body, inner)}${pad}}\n`;
      case "doWhile":
        return `${pad}do {\n${this.block(s.body, inner)}${pad}} while (${this.expr(s.cond)});\n`;
      case "for": {
        const first: Ref<Stmt | undefined> = s.init;
        let init = "";
        // `i = 0, j = 9` is a block of the two.
        if (first !== undefined && first.kind === "block") {
          let parts: string[] = [];
          for (const x of first.body)
            parts.push(this.statement(x, "").trim().replace(/;$/, ""));
          init = parts.join(", ");
        } else if (first !== undefined)
          init = this.statement(first, "").trim().replace(/;$/, "");
        const test = s.test === undefined ? "" : this.expr(s.test!);
        const update = s.update === undefined ? "" : this.expr(s.update!);
        return `${pad}for (${init}; ${test}; ${update}) {\n${this.block(s.body, inner)}${pad}}\n`;
      }
      case "forOf":
      case "forIn": {
        const left: Ref<Stmt | Pattern> = s.left;
        let head: string;
        // The loop a `yield*` became, which JavaScript's own sends into and ends as Fish's does.
        const only: Ref<Stmt> | undefined =
          s.body.length === 1 ? s.body[0]! : undefined;
        const delegates =
          only !== undefined &&
          only.kind === "expr" &&
          only.expr.kind === "yield" &&
          only.expr.value?.kind === "ident" &&
          only.expr.value.name === "%";
        if (left.kind === "let") {
          const named = this.hir(this.current).localOf(left.id);
          if (named !== undefined) this.apart(named, s.right);
          head = `${left.keyword === "let" ? "let" : "const"} ${this.declarator(left, left.declarations[0]!)}`;
        } else if (left.kind === "ident") head = this.pattern(left);
        else throw this.refused("patternLoops", { start: s.start, end: s.end });
        const local =
          left.kind === "let"
            ? this.hir(this.current).localOf(left.id)
            : undefined;
        const own =
          local !== undefined &&
          !this.lent(this.checked.tables.arenas.localOf(local!)!.type);
        if (!own) this.peek(s.right);
        const given = own
          ? this.gathered(s.right)
          : s.kind === "forOf"
            ? this.iterated(s.right)
            : this.expr(s.right);
        if (delegates) return `${pad}yield* ${this.stepping(s, given)};\n`;
        // Leaving a loop over a lent async generator leaves it to its owner.
        const over =
          s.await &&
          this.kind(this.pointee(this.typeOf(s.right))) === "generator"
            ? `$fsh.lent(${given})`
            : given;
        return `${pad}for ${s.await ? "await " : ""}(${head} ${s.kind === "forOf" ? "of" : "in"} ${this.stepping(s, over)}) {\n${this.block(s.body, inner)}${pad}}\n`;
      }
      case "switch": {
        const disc = this.expr(s.discriminant);
        const stripped = this.stripped(this.typeOf(s.discriminant) ?? "void");
        const mayBeNull =
          this.empties(stripped) ||
          this.checked.tables.typing.isUnknown(stripped) ||
          s.cases.some((c) => {
            const test: Ref<Expr | undefined> = c.test;
            return (
              test !== undefined &&
              (test.kind === "null" ||
                (test.kind === "ident" && test.name === "undefined"))
            );
          });
        const discType = this.typeOf(s.discriminant);
        const discBig = this.hasBigInt(discType);
        const discNum = this.hasNumber(discType);
        const mixedBig = s.cases.some((c) => {
          if (c.test === undefined) return false;
          const ct = this.typeOf(c.test!);
          return (
            (discBig && this.hasNumber(ct)) || (discNum && this.hasBigInt(ct))
          );
        });
        const baseDisc = mayBeNull ? `(${disc} ?? null)` : disc;
        const discExpr = mixedBig
          ? this.normalizeSwitch(baseDisc, discType)
          : baseDisc;
        let text = `${pad}switch (${discExpr}) {\n`;
        for (const c of s.cases) {
          let caseExpr = "";
          if (c.test !== undefined) {
            caseExpr = this.expr(c.test!);
            if (mixedBig)
              caseExpr = this.normalizeSwitch(caseExpr, this.typeOf(c.test!));
          }
          text +=
            c.test !== undefined
              ? `${inner}case ${caseExpr}: {\n`
              : `${inner}default: {\n`;
          text += `${this.block(c.body, `${inner}  `)}${inner}}\n`;
        }
        return `${text}${pad}}\n`;
      }
      case "labeled":
        return `${pad}${s.label}:\n${this.statement(s.body, pad)}`;
      case "break":
      case "continue":
        return `${pad}${s.kind}${s.label !== undefined ? ` ${s.label}` : ""};\n`;
      case "throw":
        const raised = this.value(s.value);
        return `${pad}throw ${this.thrown(s.id, s, raised)};\n`;
      case "try": {
        const hasHandler =
          s.handler !== undefined &&
          this.inst(this.current).caught.get(s) !== undefined;
        if (!hasHandler && s.finalizer === undefined)
          return this.block(s.block, pad);
        let text = `${pad}try {\n${this.block(s.block, inner)}${pad}}`;
        if (hasHandler) {
          const param: Ref<Pattern | undefined> = s.param;
          const caught = this.hir(this.current).localOf(s.id);
          const named =
            caught !== undefined
              ? this.localName(caught)
              : param !== undefined && param.kind === "ident"
                ? jsName(param.name, "$e")
                : "$e";
          let head = `${inner}$fsh.pass(${named});\n`;
          if (
            caught === undefined &&
            param !== undefined &&
            param.kind !== "ident"
          )
            head += `${inner}let ${this.pattern(param!)} = $e;\n`;
          text += ` catch (${named}) {\n${head}${this.block(s.handler!, inner)}${pad}}`;
        }
        if (s.finalizer === undefined) return `${text}\n`;
        if (hasHandler) text = `${pad}try {\n${text}\n${pad}}`;
        // A panic passes a `finally` by, and one that returns or continues would end it. A generator
        // the panic closes isn't passed by it, and runs its own, as natively.
        const over = `$fshOver${s.start}`;
        const last = this.block(s.finalizer!, `${inner}  `);
        return `${pad}{\n${pad}let ${over} = false;\n${text} catch ($e) {\n${inner}${over} = $e instanceof $fsh.Panic;\n${inner}throw $e;\n${pad}} finally {\n${inner}if (!${over}) {\n${last}${inner}}\n${pad}}\n${pad}}\n`;
      }
      case "block":
        return `${pad}{\n${this.block(s.body, inner)}${pad}}\n`;
      case "empty":
      case "typeAlias":
      case "interface":
      case "class":
      case "enum":
      case "comptime":
        return "";
      case "debugger":
        return `${pad}debugger;\n`;
      case "unsafe":
        throw this.refused("unsafeBlocks", s);
      default:
        throw this.refused("statementKind", { start: s.start, end: s.end }, [
          s.kind,
        ]);
    }
  }

  /** @throws {CompileError} */
  declarator(this: Mut<this>, s: Ref<Stmt>, d: Ref<Declarator>): string {
    const local = this.hir(this.current).localOf(s.id);
    if (local !== undefined && d.init !== undefined) this.apart(local, d.init!);
    const target =
      d.target.kind === "ident" && local !== undefined
        ? this.localName(local!)
        : this.pattern(d.target);
    return d.init !== undefined ? `${target} = ${this.value(d.init!)}` : target;
  }

  // What a reference refers to, or undefined for a type that is none.
  pointee(t: Type | undefined): Type | undefined {
    const r =
      t !== undefined ? this.checked.tables.typing.recOf(t!) : undefined;
    return r !== undefined && r.kind === "ref" ? r.to : undefined;
  }

  // The `from` that wraps the error raised at a node, by its name in the module.
  /** @throws {CompileError} */
  wrapper(this: Mut<this>, id: usize, at: Ref<Span>): string | undefined {
    const via = this.inst(this.current).raises.getById(id)?.via;
    if (via === undefined) return undefined;
    this.calls(via!, at);
    return this.functionName(via!, at);
  }

  // A thrown value as what the function throws.
  /** @throws {CompileError} */
  thrown(this: Mut<this>, id: usize, at: Ref<Span>, text: string): string {
    const wrap = this.wrapper(id, at);
    return wrap === undefined ? text : `${wrap}(${text})`;
  }

  // Where the error an expression raises is noted, if it may raise one: at itself, or at the place a
  // compound assignment or an update reads through a getter.
  /** @throws {CompileError} */
  raisedAt(this: Mut<this>, e: Ref<Expr>): usize | undefined {
    const at = this.inst(this.current);
    const own = at.raises.getById(e.id);
    const target =
      e.kind === "assign"
        ? unmarked(e.target).id
        : e.kind === "update"
          ? unmarked(e.operand).id
          : undefined;
    const read = target === undefined ? undefined : at.raises.getById(target!);
    if (read === undefined) return own === undefined ? undefined : e.id;
    if (own !== undefined && own!.via !== read!.via)
      throw this.refused("twoErrors", { start: e.start, end: e.end });
    return target;
  }

  // An expression that raises, its own error made by `wrap` the one the function throws. One written
  // `inside` another so converted marks what it throws, for that one to leave be.
  raising(text: string, wrap: string | undefined, inside: boolean): string {
    const body = this.bodyAt(this.current);
    const rest = `${wrap ?? "undefined"}${inside ? ", true" : ""}`;
    const async = body.async === true ? "async " : "";
    if (body.generator === true && /\byield\b/.test(text))
      return `(yield* $fsh.${async === "" ? "viaYield" : "viaYieldAsync"}((${async}function* () { return ${text}; }).call(this), ${rest}))`;
    return async !== "" && /\bawait\b/.test(text)
      ? `(await $fsh.viaAsync(async () => ${text}, ${rest}))`
      : `$fsh.via(() => ${text}, ${rest})`;
  }

  // What a loop goes over, the error stepping its generator raises converted as a call's is.
  /** @throws {CompileError} */
  stepping(this: Mut<this>, s: Ref<Stmt>, text: string): string {
    if (s.kind !== "forOf") return text;
    const by = this.inst(this.current).iterators?.getById(s.id)?.id;
    if (by === undefined && this.kind(this.typeOf(s.right)) !== "generator")
      return text;
    const wrap = this.wrapper(by ?? s.right.id, {
      start: s.right.start,
      end: s.right.end,
    });
    return wrap === undefined
      ? text
      : `$fsh.${s.await ? "viaEachAsync" : "viaEach"}(${text}, ${wrap})`;
  }

  /** @throws {CompileError} */
  pattern(this: Mut<this>, p: Ref<Pattern>): string {
    switch (p.kind) {
      case "ident": {
        const local = this.hir(this.current).localOf(p.id);
        return local !== undefined
          ? this.localName(local)
          : jsName(p.name, "$_");
      }
      case "object": {
        let parts: string[] = [];
        for (const prop of p.props)
          parts.push(`${this.key(prop.key)}: ${this.pattern(prop.value)}`);
        if (p.rest !== undefined) parts.push(`...${this.pattern(p.rest!)}`);
        return `{ ${parts.join(", ")} }`;
      }
      case "array": {
        let parts: string[] = [];
        for (const e of p.elements)
          parts.push(e === undefined ? "" : this.pattern(e!));
        if (p.rest !== undefined) parts.push(`...${this.pattern(p.rest!)}`);
        return `[${parts.join(", ")}]`;
      }
      case "default":
        return `${this.pattern(p.target)} = ${this.value(p.value)}`;
      case "expr":
        return this.target(p.expr);
      default:
        throw this.refused("matchPatterns", { start: p.start, end: p.end });
    }
  }

  /** @throws {CompileError} */
  key(this: Mut<this>, k: Ref<PropertyName>): string {
    // `__proto__: x` would set the object's prototype.
    if (k === "__proto__") return `["__proto__"]`;
    if (typeof k === "string") {
      const sym = symbolMemberSyntax(k);
      if (sym !== undefined) return sym;
      return IDENTIFIER.test(k) ? k : JSON.stringify(k);
    }
    return `[${this.expr(k)}]`;
  }

  // An expression read as a value that goes somewhere: one of a type that copies, read from where it
  // lives, is copied as Fish copies one, unless it is lent. Any other is moved.
  /** @throws {CompileError} */
  value(this: Mut<this>, e: Ref<Expr>): string {
    const text = this.expr(e);
    const at = under(e);
    if (!PLACES.has(at.kind)) return text;
    const read = this.plain(this.typeOf(e));
    if (read === undefined || this.lent(this.givenBy(e))) return text;
    const made =
      at.kind === "ident" && this.hir(this.current).callOf(at.id) !== undefined;
    return made || this.checked.tables.typing.isCopy(read!)
      ? this.copy(text, [read!])
      : text;
  }

  // An array, Map or object whose parts go somewhere else: they are copied where it keeps them.
  /** @throws {CompileError} */
  gathered(this: Mut<this>, e: Ref<Expr>): string {
    const base = under(e);
    if (base.kind === "call") this.peeked.add(base.id);
    const text = this.iterated(e);
    if (!this.held(e) || this.lent(this.givenBy(e))) return text;
    const type = this.typeOf(e);
    const parts = this.partsOf(type);
    return this.copy(text, parts);
  }

  /** @throws {CompileError} */
  args(this: Mut<this>, list: Ref<Expr[]>, packed: boolean = false): string {
    let out: string[] = [];
    for (const [i, a] of list.entries()) {
      // The array the checker packed a rest parameter's arguments into.
      if (packed && (i as usize) === list.length - 1) {
        const text = a.kind === "array" ? this.expr(a) : this.gathered(a);
        if (text !== "[]")
          out.push(a.kind === "array" ? text.slice(1, -1) : `...${text}`);
        continue;
      }
      out.push(
        a.kind === "spread"
          ? `...${this.gathered(a.value)}`
          : this.checked.tables.spreadArgs.has(a)
            ? `...${this.gathered(a)}`
            : this.value(a),
      );
    }
    return out.join(", ");
  }

  // Whether a call's last argument is the array of what its rest parameter takes.
  packs(e: Ref<Expr>, target: InstanceId | undefined): boolean {
    if (this.checked.tables.packed.has(e)) return true;
    if (!this.checked.tables.tagCalls.has(e) || target === undefined)
      return false;
    const params: Ref<Param[]> = this.bodyAt(target!).params;
    return params.length > 0 && params[params.length - 1]!.rest;
  }

  // The class whose body the code being emitted is in, a closure's being that of what holds it.
  holder(): ClassType | undefined {
    let at = this.current;
    for (let depth = 0; depth < 64; depth++) {
      const parent = this.bodyAt(at).closure?.parent;
      if (parent === undefined) break;
      at = parent!;
    }
    return this.bodyAt(at).self?.type;
  }

  // The name a private member is read by: its own in its class's body, and one its class lends in
  // a subclass's copy of an inherited method, or a static method, which JavaScript keeps out.
  /** @throws {CompileError} */
  privately(
    this: Mut<this>,
    name: string,
    owner: ClassType,
    at: Ref<Span>,
  ): string {
    const inside = this.holder();
    if (inside !== undefined && idOf(inside!) === idOf(owner)) return name;
    const shown = this.reachClass(owner, at);
    let lent = this.lentPrivates.get(idOf(owner)) ?? new Set<string>();
    lent.add(name);
    this.lentPrivates.set(idOf(owner), lent);
    return lentName(shown, name);
  }

  // The name `o.f` is read by.
  /** @throws {CompileError} */
  memberName(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): string {
    if (!e.name.startsWith("#")) return e.name;
    const run =
      this.hir(this.current).callOf(e.id) ??
      this.hir(this.current).setterOf(e.id);
    let owner = run !== undefined ? this.bodyAt(run!).self?.type : undefined;
    const there = this.present(this.typeOf(e.object));
    const held = this.plain(there);
    const typing: Ref<Typing> = this.checked.tables.typing;
    if (owner === undefined && held !== undefined && typeof held !== "string") {
      if (typing.kindOf(held) !== "class") return e.name;
      // The class highest up holding a field of the name is the one declaring it.
      let at: ClassType | undefined = held as ClassType;
      for (let depth = 0; depth < 64 && at !== undefined; depth++) {
        const r = typing.rec(at!);
        if (r.fields.some((f) => f.name === e.name)) owner = at;
        at = r.base;
      }
    }
    return owner === undefined
      ? e.name
      : this.privately(e.name, owner!, { start: e.start, end: e.end });
  }

  /** @throws {CompileError} */
  expr(this: Mut<this>, e: Ref<Expr>): string {
    const raised =
      e.kind === "ident" || e.kind === "this" ? undefined : this.raisedAt(e);
    if (raised === undefined) return this.tagged(e);
    // A `throw` converts what it throws itself.
    const wrap =
      e.kind === "throw"
        ? undefined
        : this.wrapper(raised!, { start: e.start, end: e.end });
    const inside = this.within;
    if (wrap === undefined && !inside) return this.tagged(e);
    this.within = true;
    const text = this.tagged(e);
    this.within = inside;
    return this.raising(text, wrap, inside);
  }

  // What an expression is written as, any tuples it makes noted.
  /** @throws {CompileError} */
  tagged(this: Mut<this>, e: Ref<Expr>): string {
    const text = this.written(e);
    if (!this.tells()) return text;
    if (
      e.kind === "call" &&
      e.callee.kind === "member" &&
      e.callee.name === "entries" &&
      this.givesPairs(e.callee.object)
    )
      return this.kind(this.typeOf(e)) === "array"
        ? `[...$fsh.pairs(${text})]`
        : `$fsh.pairs(${text})`;
    // What `Promise.all` gives.
    return e.kind === "unary" &&
      e.op === "await" &&
      this.isTuple(this.typeOf(e))
      ? `$fsh.tag(${text})`
      : text;
  }

  // Whether `entries` read from it is JavaScript's own, whose pairs are tuples.
  givesPairs(this: Mut<this>, e: Ref<Expr>): boolean {
    const held = this.present(this.typeOf(e));
    const kind = this.kind(held);
    return (
      kind === "map" ||
      kind === "array" ||
      kind === "fixed" ||
      (e.kind === "ident" &&
        e.name === "Object" &&
        this.hir(this.current).localOf(e.id) === undefined)
    );
  }

  // A value looped over or spread, a Map giving its pairs as tuples.
  /** @throws {CompileError} */
  iterated(this: Mut<this>, e: Ref<Expr>): string {
    const text = this.expr(e);
    const p = this.plain(this.typeOf(e));
    if (!this.tells() || p === undefined || typeof p === "string") return text;
    const r = this.checked.tables.typing.rec(p);
    return r.kind === "map" && !r.set ? `$fsh.pairs(${text})` : text;
  }

  isTuple(t: Type | undefined): boolean {
    const p = this.plain(t);
    if (p === undefined || typeof p === "string") return false;
    const r = this.checked.tables.typing.rec(p);
    return r.kind === "object" && r.tuple === true;
  }

  // What is printed as `$fsh.show` has it, where that isn't as JavaScript prints it: an object, whose
  // fields print in the order of their names, an error, and what `look` says more of. With `held`,
  // what is printed after it may change it, and with `all`, no part of it is left out.
  printed(
    this: Mut<this>,
    text: string,
    t: Type,
    held: boolean,
    all: string,
  ): string | undefined {
    const look = this.look(t);
    const typing: Ref<Typing> = this.checked.tables.typing;
    const found = typing.holdsPart(
      t,
      (u) => {
        const kind = this.kind(u);
        return (
          (kind === "object" && !this.isTuple(u)) ||
          kind === "dyn" ||
          (kind === "class" && this.prints(this.plain(u) as ClassType))
        );
      },
      true,
    );
    if (!found && look === 0) return undefined;
    this.shows = true;
    const flags =
      all !== ""
        ? `, ${look}, ${held}, ${all}`
        : held
          ? `, ${look}, true`
          : look > 0
            ? `, ${look}`
            : "";
    return `$fsh.show(${text}${flags})`;
  }

  // Whether a class is one of std's errors, a subclass of one, or std's Date, which print as
  // JavaScript's own.
  prints(c: ClassType): boolean {
    const name = this.shownName(c);
    if (name === "Error" || name === "Date") return true;
    const base = this.checked.tables.typing.rec(c).base;
    return base !== undefined && this.prints(base);
  }

  // The place, from 1, of what printing a type needs to know that its value doesn't say: which
  // numbers are f32s, which BigInts are integers of a fixed width, and which fields are left out
  // where they are empty. 0 where it holds none of them.
  look(this: Mut<this>, type: Type): usize {
    const t = this.plain(type);
    if (t === undefined) return 0;
    const key = typeKey(t);
    const known = this.lookAt.get(key);
    if (known !== undefined) return known;
    const typing: Ref<Typing> = this.checked.tables.typing;
    const says = typing.holdsPart(
      t,
      (u) =>
        this.numbered(u) > 0 ||
        this.fieldsLeft(u).some(
          (f) => f.optional !== undefined || this.empties(f.type),
        ),
      true,
    );
    if (!says) return 0;
    this.looks.push("");
    const at = this.looks.length;
    this.lookAt.set(key, at);
    let numbers: usize = 0;
    let [elements, names]: [Type[], Type[]] = [[], []];
    let fields = new Map<string, Type[]>();
    let left = new Set<string>();
    let kept = new Set<string>();
    // A union prints as whichever member it holds, told by what JavaScript has it as.
    const members = this.membersOf(t);
    const whole =
      members.filter((m) => this.fieldsLeft(m).length > 0).length === 1;
    for (const m of members) {
      const held = this.plain(m)!;
      const n = this.numbered(held);
      if (n > 0) numbers = n === numbers || numbers === 0 ? n : 3;
      const kind = this.kind(held);
      const inner = this.partsOf(held);
      if (kind === "map") {
        names.push(inner[0]!);
        elements.push(inner[1]!);
      } else if (kind === "array" || kind === "fixed") elements.push(inner[0]!);
      for (const f of this.fieldsLeft(held)) {
        if (f.optional !== undefined) left.add(f.name);
        else if (whole && this.empties(f.type)) kept.add(f.name);
        const types: Type[] = fields.get(f.name)?.slice() ?? [];
        fields.set(f.name, [...types, f.type]);
      }
    }
    const element = this.lookOfAny(elements);
    const name = this.lookOfAny(names);
    let inside: string[] = [];
    for (const [f, types] of fields) {
      const inner = this.lookOfAny(types);
      if (inner > 0) inside.push(`[${JSON.stringify(f)}]: ${inner}`);
    }
    let parts: string[] = [];
    if (numbers > 0) parts.push(`n: ${numbers}`);
    if (element > 0) parts.push(`e: ${element}`);
    if (name > 0) parts.push(`k: ${name}`);
    if (inside.length > 0) parts.push(`f: { ${inside.join(", ")} }`);
    if (left.size > 0) parts.push(`o: ${JSON.stringify([...left])}`);
    if (kept.size > 0) parts.push(`z: ${JSON.stringify([...kept])}`);
    this.looks[at - 1] = `{ ${parts.join(", ")} }`;
    return at;
  }

  // `look` for what a union's members each hold in one place, which may be any of `types`.
  lookOfAny(this: Mut<this>, types: Ref<Type[]>): usize {
    if (types.length === 0) return 0;
    if (types.length === 1) return this.look(types[0]!);
    // An `unknown` is taken by its members, since it holds only the types the program gives one.
    let members: Type[] = [];
    for (const t of types) members.push(...this.membersOf(this.plain(t)!));
    const any = this.checked.tables.typing.unionType(members);
    return this.look(any);
  }

  // 1 for an f32, 2 for an integer JavaScript holds as a BigInt, and 0 for any other type.
  numbered(t: Type): usize {
    const p = this.plain(t);
    if (p === "f32") return 1;
    const n = this.integer(p);
    return n !== undefined && n !== "bigint" && heldAs(n) === "big" ? 2 : 0;
  }

  // The fields of an object or an instance as they were written, which says which may be left out.
  fieldsLeft(t: Type): Field[] {
    const p = this.plain(t);
    const kind = this.kind(p);
    if (kind === "object")
      return this.checked.tables.typing.fieldsAsWritten(p as ObjectType);
    if (kind !== "class") return [];
    const base = this.checked.tables.typing.rec(p as ClassType).base;
    const inherited: Field[] = base !== undefined ? this.fieldsLeft(base) : [];
    const own = this.checked.tables.typing.fieldsAsWritten(p as ClassType);
    return [...inherited, ...own];
  }

  // Text of a value JavaScript would write an f32 in as the double it is.
  spelled(e: Ref<Expr>, text: string): string {
    return this.floats(this.typeOf(e)) ? `$fsh.short(${text})` : text;
  }

  // Whether a value may be an f32, or an array of them.
  floats(t: Type | undefined): boolean {
    if (t === undefined) return false;
    return this.membersOf(this.stripped(t)).some((m) => {
      const p = this.plain(m)!;
      if (p === "f32") return true;
      const r = this.checked.tables.typing.recOf(p);
      return (
        r !== undefined &&
        (r.kind === "array" || r.kind === "fixed") &&
        this.floats(r.element)
      );
    });
  }

  isDict(t: Type | undefined): boolean {
    const r = this.checked.tables.typing.recOf(this.plain(t) ?? "void");
    return r !== undefined && r.kind === "map" && r.dict === true;
  }

  // Whether `t` holds a dictionary, an object with an index signature, held as a Map.
  holdsDict(t: Type): boolean {
    const typing: Ref<Typing> = this.checked.tables.typing;
    return typing.holdsPart(t, (u) => this.isDict(u), true);
  }

  // What tells `$fsh.show` to take the whole of the print's argument at `i`, where Node doesn't print
  // the start of it alone: 1 for a table, or one `dir` is told how to print, `true` for one written
  // as JSON, whose fields keep their order, or a question for a format known when it runs.
  wholly(
    e: Ref<Extract<Expr, { kind: "call" }>>,
    i: usize,
    format: string,
  ): string {
    const name = e.callee.kind === "member" ? e.callee.name : "log";
    if (name === "table" || (name === "dir" && e.args.length > 1)) return "1";
    const first: Ref<Expr> = e.args[0]!;
    if (i === 0) return "";
    if (
      first.kind === "string" &&
      !e.args.some((a) => this.checked.tables.spreadArgs.has(a))
    ) {
      const codes = (first.value.match(/%[sdifjoOc%]/g) ?? []).filter(
        (c) => c !== "%%",
      );
      return i <= codes.length && codes[i - 1]! === "%j" ? "true" : "";
    }
    return first.kind === "ident" && this.plain(this.typeOf(first)) === "string"
      ? `${format}.includes("%j")`
      : format.includes("%j")
        ? "true"
        : "";
  }

  // A dictionary as the object it prints as, its values that are dictionaries too, or `undefined` for
  // any other value and for one that holds a dictionary deeper in. With `held`, one that what is
  // printed after it may change.
  dictText(
    this: Mut<this>,
    text: string,
    t: Type,
    held: boolean,
    all: string,
  ): string | undefined {
    const some = this.present(t);
    if (this.empties(t) && some !== undefined && !this.empties(some)) {
      const inner = this.dictText("$fshX", some, held, all);
      return inner === undefined
        ? undefined
        : `(($fshX) => ($fshX == null ? null : ${inner!}))(${text})`;
    }
    const at = this.plain(t);
    const r = this.checked.tables.typing.recOf(at ?? "void");
    if (r === undefined || r.kind !== "map" || r.dict !== true)
      return undefined;
    const value = r.value;
    if (!this.holdsDict(value)) {
      const shown =
        this.printed(text, at!, held, all) ??
        (held ? this.copy(text, [value], all === "") : text);
      return `globalThis.Object.fromEntries(${shown})`;
    }
    const inner = this.dictText("$fshX", value, held, all);
    return inner === undefined
      ? undefined
      : `globalThis.Object.fromEntries([...${text}].map(([$fshK, $fshX]) => [$fshK, ${inner!}]))`;
  }

  // The typed array `t` is, which JavaScript has as an array of its elements.
  typedName(t: Type | undefined): string | undefined {
    if (t === undefined || typeof t === "string") return undefined;
    const r = this.checked.tables.typing.rec(t);
    return r.kind === "array" ? r.typed : undefined;
  }

  // Whether a union of the program holds both a tuple and an array, which JavaScript has as arrays
  // alike, so each tuple is noted as it is made.
  tells(this: Mut<this>): boolean {
    if (this.mixed === undefined) {
      const typing: Ref<Typing> = this.checked.tables.typing;
      this.mixed = typing.typeIds().some((t) => {
        if (typing.kindOf(t) !== "union") return false;
        const leaves = this.leaves(t);
        return (
          leaves.some((l) => this.kind(l.held) === "array") &&
          leaves.some((l) => this.isTuple(l.held))
        );
      });
    }
    return this.mixed === true;
  }

  // `Array.isArray(v)`, which only a `T[]` is in Fish.
  /** @throws {CompileError} */
  arrayTest(this: Mut<this>, v: Ref<Expr>): string {
    const text = this.expr(v);
    const leaves = this.leaves(this.typeOf(v)!);
    if (!leaves.some((l) => this.kind(l.held) === "array"))
      return `(${text}, false)`;
    return leaves.some((l) => this.isTuple(l.held))
      ? `$fsh.array(${text})`
      : `Array.isArray(${text})`;
  }

  /** @throws {CompileError} */
  written(this: Mut<this>, e: Ref<Expr>): string {
    switch (e.kind) {
      case "int": {
        const t = this.integer(this.typeOf(e));
        if (t !== undefined && heldAs(t!) === "big") return `${e.value}n`;
        const float = this.plain(this.typeOf(e));
        if (float === "f32") return `${Math.fround(e.value as f64)}`;
        if (isFloat(float ?? "i64")) return `${e.value}`;
        if (e.value > 9007199254740991n) throw this.refused("wideIntegers", e);
        return `${e.value}`;
      }
      case "float":
        return `${this.single(e) ? Math.fround(e.value) : e.value}`;
      case "bigint":
        return `${e.value}n`;
      case "null":
        return "null";
      case "this":
        return "this";
      case "super":
        return "super";
      case "regex":
        return `/${e.pattern}/${e.flags}`;
      case "bool":
        return e.value ? "true" : "false";
      case "string":
        return JSON.stringify(e.value);
      case "template": {
        let text = "`";
        for (let i: usize = 0; i < e.raw.length; i++) {
          // Text with no escapes in it, or `String.raw`'s, whose backslashes are its own.
          text +=
            e.raw[i]! === e.quasis[i]!
              ? e.quasis[i]!.replace(/\\|`|\$\{/g, (c) => `\\${c}`)
              : e.raw[i]!;
          if (i < e.exprs.length) {
            const part = this.expr(e.exprs[i]!);
            text += `\${${this.spelled(e.exprs[i]!, part)}}`;
          }
        }
        return `${text}\``;
      }
      case "ident": {
        const text = this.ident(e);
        // One narrowed to a number JavaScript holds another way than what it was given, by its value.
        const type = this.plain(this.typeOf(e)) ?? "void";
        const held = this.numbered(type);
        const local = this.heldBy(e.id);
        if (local === undefined || !isNumeric(type)) return text;
        const all = this.membersOf(this.stripped(local));
        const other = all.some(
          (m) =>
            isNumeric(this.plain(m) ?? "void") &&
            (this.numbered(m) === 2) !== (held === 2),
        );
        if (!other || type === "bigint") return text;
        return `globalThis.${held === 2 ? "BigInt" : "Number"}(${text})`;
      }
      case "spread":
        return `...${this.expr(e.value)}`;
      case "array": {
        let parts: string[] = [];
        const whole = this.givenBy(e);
        const list = this.inside(whole);
        const element = list !== undefined ? this.elementOf(list) : undefined;
        for (const x of e.elements)
          if (x !== undefined && element !== list) this.hand(x!, element);
        for (const x of e.elements) {
          if (x === undefined) {
            parts.push("");
            continue;
          }
          const element: Ref<Expr> = x!;
          parts.push(
            element.kind === "spread"
              ? `...${this.gathered(element.value)}`
              : this.value(element),
          );
        }
        return `[${parts.join(", ")}]`;
      }
      case "object":
        return this.object(e);
      case "arrow":
      case "function":
        return this.closure(e);
      case "member":
        return this.member(e);
      case "index": {
        const [object, index] = this.indexing(e);
        const given = this.present(this.typeOf(e.object));
        const held = this.kind(given);
        const checked = held === "array" || held === "fixed";
        if (checked || this.plain(given) === "string") {
          const text = this.indexed(e.object, object, index, e);
          return this.open ? this.nulled(e, text) : text;
        }
        return this.nulled(e, `${object}${e.optional ? "?." : ""}[${index}]`);
      }
      case "call":
        return this.call(e);
      case "new":
        return this.made(e);
      case "instantiation":
        return this.expr(e.expr);
      case "nonNull": {
        const inner = this.either(e.expr);
        if (e.narrows !== undefined)
          return this.narrowed(
            e,
            e.expr,
            "the implementation returned a value this overload signature doesn't declare",
          );
        const array = takenFrom(e);
        if (array !== undefined)
          return `(${this.expr(array)}.length === 0 ? $fsh.some(null, ${JSON.stringify(e.reason!)}, ${this.place(e)}) : ${inner})`;
        const t = this.typeOf(e.expr);
        if (
          e.redundant === true ||
          t === undefined ||
          (t !== "null" && !this.checked.tables.typing.isOption(t!))
        )
          return inner;
        return `$fsh.some(${inner}, ${JSON.stringify(e.reason ?? "called `Option::unwrap()` on a `None` value")}, ${this.place(e)})`;
      }
      case "throw":
        const raised = this.value(e.value);
        return `$fsh.raise(${this.thrown(e.id, e, raised)})`;
      case "unary":
        return this.unary(e);
      case "update":
        return this.update(e);
      case "binary":
        return this.binary(e);
      case "conditional":
        return `(${this.expr(e.cond)} ? ${this.value(e.then)} : ${this.value(e.else)})`;
      case "assign":
        return this.assign(e);
      case "pipe":
        return `(($topic) => ${this.value(e.body)})(${this.value(e.value)})`;
      case "topic":
        return "$topic";
      case "destructure":
        return `(${this.pattern(e.pattern)} = ${this.value(e.value)})`;
      case "sequence": {
        let parts: string[] = [];
        for (const x of e.exprs) parts.push(this.expr(x));
        return `(${parts.join(", ")})`;
      }
      case "yield": {
        const text = `(yield${e.delegate ? "*" : ""}${e.value !== undefined ? ` ${this.value(e.value!)}` : ""})`;
        return this.nulled(e, text);
      }
      case "as":
      case "satisfies":
      case "assertion":
        if (this.inst(this.current).refinedAs?.has(e) === true)
          return this.refined(e, e.expr);
        if (e.kind !== "satisfies" && this.narrowsAs(e, e.expr))
          return this.narrowed(
            e,
            e.expr,
            `'as ${this.checked.tables.typing.show(this.typeOf(e)!)}' failed: union held another member`,
          );
        return this.converted(e.expr, this.typeOf(e), {
          start: e.start,
          end: e.end,
        });
      case "match":
        throw this.refused("match", e);
      case "comptime":
        throw this.refused("comptime", e);
      case "unsafe":
        throw this.refused("unsafeExpressions", e);
      case "class":
        throw this.refused("classExpressions", e);
      case "tagged":
        throw this.refused("taggedTemplates", e);
      default:
        throw this.refused("expressionKind", { start: e.start, end: e.end }, [
          e.kind,
        ]);
    }
  }

  // Whether an expression gives an f32, which JavaScript holds as a double rounded to one.
  single(e: Ref<Expr>): boolean {
    return this.plain(this.typeOf(e)) === "f32";
  }

  // A type without the null an optional chain reads through.
  present(this: Mut<this>, t: Type | undefined): Type | undefined {
    if (t === undefined || !this.checked.tables.typing.isOption(t!)) return t;
    const rest = this.membersOf(t!).filter((m) => m !== "null");
    return this.checked.tables.typing.unionType(rest);
  }

  // Whether an expression may give nothing because a link of the optional chain it ends was null.
  chained(e: Ref<Expr>): boolean {
    const t = this.typeOf(e);
    return t !== undefined && this.checked.tables.typing.isOption(t!);
  }

  // `xs[i]`, or a string's unit at i, checked against the length. In an optional chain the index
  // runs only where there is something to index; one that pauses can't, so it is left unchecked.
  indexed(of: Ref<Expr>, object: string, index: string, at: Ref<Expr>): string {
    const place = this.place({ start: at.start, end: at.end });
    if (!this.chained(of)) return `$fsh.at(${object}, ${index}, ${place})`;
    if (/\b(?:await|yield)\b/.test(index))
      return `(${object}?.[${index}] ?? null)`;
    return `(($fshO) => ($fshO == null ? null : $fsh.at($fshO, ${index}, ${place})))(${object})`;
  }

  // What a type is held as: references, recursive types and brands that check nothing taken off.
  stripped(t: Type): Type {
    const typing: Ref<Typing> = this.checked.tables.typing;
    let at = t;
    while (typeof at !== "string") {
      const r = typing.rec(at);
      if (r.kind === "ref") at = r.to;
      else if (r.kind === "recursive") at = r.of;
      else if (r.kind === "brand" && r.refine === undefined) at = r.base;
      else if (r.kind === "param" && r.concrete !== undefined) at = r.concrete;
      else break;
    }
    return at;
  }

  // A union's members, or the type itself.
  membersOf(t: Type): Type[] {
    const r = this.checked.tables.typing.recOf(t);
    return r !== undefined && r.kind === "union" ? r.members.slice() : [t];
  }

  leaves(type: Type): Leaf[] {
    let out: Leaf[] = [];
    const members = this.membersOf(this.stripped(type));
    for (const member of members)
      for (const held of this.membersOf(this.stripped(member)))
        out.push({ member, held: this.stripped(held) });
    return out;
  }

  // The place of a type's shape in the module's table.
  shape(
    this: Mut<this>,
    type: Type,
    written: Type,
    leaves: boolean = false,
  ): usize {
    let t = type;
    // A recursive type's block is read as JSON as a type of its own. A union's leaves are counted as
    // it is held.
    while (!leaves) {
      const read = this.kept
        ? this.checked.tables.typing.lowerKeepingBrands(t, true)
        : jsonReadAs(this.checked.tables.typing, t);
      const next = this.stripped(read);
      if (next === t) break;
      t = next;
    }
    const w = this.stripped(written);
    const key = `${typeKey(t)} ${typeKey(w)} ${leaves ? "leaves" : this.kept ? "kept" : ""}`;
    const known = this.shapeAt.get(key);
    if (known !== undefined) return known;
    const at = this.shapes.length;
    this.shapeAt.set(key, at);
    this.shapes.push({ type: t, written: w, leaves, kept: this.kept });
    return at;
  }

  // A shape as the helpers in `src/jsruntime.fsh` read one.
  shapeText(this: Mut<this>, s: Shape): string {
    const t = s.type;
    if (s.leaves) {
      const found = this.leaves(t);
      let [at, names]: [usize[], string[]] = [[], []];
      for (const l of found) {
        at.push(this.shape(l.held, l.held));
        names.push(brief(this.checked.tables.typing.show(l.member)));
      }
      return `[[${at.join(", ")}], ${JSON.stringify(names)}]`;
    }
    if (typeof t === "string") return JSON.stringify(t);
    const r = this.checked.tables.typing.rec(t);
    const spelled = this.checked.tables.typing.recOf(s.written);
    switch (r.kind) {
      case "literal": {
        const value = this.literal(t)!;
        return `["lit", ${value}, ${JSON.stringify(value)}]`;
      }
      case "brand": {
        const refine: Ref<Refinement> = r.refine!;
        const what = refinementWants(refine, r.base);
        const float = isFloat(r.base);
        const bound = (n: bigint | undefined) =>
          n === undefined
            ? "undefined"
            : r.base === "f32"
              ? `$fsh.cast(${n}n, "bigint", "f32", "")`
              : float
                ? `${n}`
                : `${n}n`;
        const [lo, hi] = [
          bound(refine.range?.min ?? refine.minLength),
          bound(refine.range?.max ?? refine.maxLength),
        ];
        return `["ref", ${this.shape(r.base, r.base)}, ${lo}, ${hi}, ${JSON.stringify(what)}]`;
      }
      case "pattern":
        return patternShape(r.quasis, r.holes);
      case "union": {
        const typing: Mut<Typing> = this.checked.tables.typing;
        const members = membersRead(typing, t as UnionType);
        const all = this.membersOf(s.written);
        let at: usize[] = [];
        // Written as JSON, a value held as one of several objects, or as an f32 or another number,
        // is asked which it is.
        let several: usize = 0;
        for (const m of members) {
          const low = this.checked.tables.typing.lower(m);
          const as = all.find(
            (x) => this.checked.tables.typing.lower(x) === low,
          );
          at.push(this.shape(m, as ?? m));
          const held = this.plain(m);
          if (typeof held !== "string") several++;
          else if (held === "f32") several = 2;
        }
        if (this.writesJson && several > 1) this.told = true;
        return `["or", [${at.join(", ")}], ${JSON.stringify(this.checked.tables.typing.show(t))}]`;
      }
      case "array": {
        const as =
          spelled !== undefined && spelled.kind === "array"
            ? spelled.element
            : r.element;
        return `["arr", ${this.shape(r.element, as)}]`;
      }
      case "fixed": {
        const as =
          spelled !== undefined && spelled.kind === "fixed"
            ? spelled.element
            : r.element;
        return `["fix", ${this.shape(r.element, as)}, ${r.size}]`;
      }
      case "map": {
        const as =
          spelled !== undefined && spelled.kind === "map"
            ? spelled.value
            : r.value;
        const key = this.shape(r.key, r.key);
        return r.set
          ? `["set", ${key}]`
          : `["map", ${key}, ${this.shape(r.value, as)}, ${JSON.stringify(keyWants(this.checked.tables.typing, r.key))}${r.dict === true ? ", true" : ""}]`;
      }
      case "object": {
        const fields = this.checked.tables.typing.fieldsAsWritten(
          t as Exclude<Type, string> as ObjectType,
        );
        // The fields as the type was spelled there, which says which empty ones are left off.
        const spelt =
          spelled !== undefined && spelled.kind === "object"
            ? this.checked.tables.typing.fieldsAsWritten(
                s.written as Exclude<Type, string> as ObjectType,
              )
            : fields.slice();
        if (r.tuple !== true) {
          let as = spelt.slice();
          const typing: Ref<Typing> = this.checked.tables.typing;
          const order =
            typing.declaredOrder(s.written) ?? typing.declaredOrder(t);
          if (order !== undefined)
            as.sort((a, b) => order.indexOf(a.name) - order.indexOf(b.name));
          const strict =
            r.strict === true ||
            (spelled !== undefined &&
              spelled.kind === "object" &&
              spelled.strict === true);
          return `["obj", [${this.objectFields(fields, as)}]${strict ? ", true" : ""}]`;
        }
        const required = r.required;
        let as = new Map<string, Type>();
        for (const f of spelt) as.set(f.name, f.type);
        const rest = fields.find((f) => f.name === "...")?.type;
        const restAs = as.get("...") ?? rest;
        let fixed = fields.filter((f) => /^\d/.test(f.name));
        fixed.sort((a, b) => parseInt(a.name)! - parseInt(b.name)!);
        const at = fixed.map((f) =>
          this.shape(f.type, as.get(f.name) ?? f.type),
        );
        let last = fields.filter((f) => f.name.startsWith("-"));
        last.sort((a, b) => parseInt(a.name)! - parseInt(b.name)!);
        const after = last.map((f) =>
          this.shape(f.type, as.get(f.name) ?? f.type),
        );
        const tail =
          rest !== undefined
            ? `, ${this.shape(this.elementOf(rest!), this.elementOf(restAs!))}${after.length > 0 ? `, [${after.join(", ")}]` : ""}`
            : "";
        return `["tup", [${at.join(", ")}], ${required ?? fixed.length}${tail}]`;
      }
      case "class": {
        const c = t as Exclude<Type, string> as ClassType;
        if (r.date === true) return `["in", "Date"]`;
        const name = this.classNames.get(idOf(c));
        const held = name !== undefined ? `, () => ${name}` : "";
        if (s.kept && held === "") return `"any"`;
        if (!this.readsJson && !this.writesJson) return `["cls", []${held}]`;
        if (r.raw === true) return `["cls", []${held}, true]`;
        const toJson = this.checked.tables.toJsons.get(c);
        let via = "";
        if (toJson !== undefined && this.writesJson) {
          const toJsonId = toJson.id;
          const toJsonReturns = toJson.returns;
          const mname = this.methodNames.get(toJsonId) ?? "toJSON";
          via = `, [${JSON.stringify(mname)}, ${this.shape(toJsonReturns, toJsonReturns)}]`;
        }
        if (via !== "" && !this.readsJson) {
          const ctor = held !== "" ? held : ", void 0";
          return `["cls", []${ctor}, false${via}]`;
        }
        const as =
          spelled !== undefined && spelled.kind === "class"
            ? (s.written as Exclude<Type, string> as ClassType)
            : c;
        const fields = jsonFieldsOf(
          this.checked.tables.typing,
          as,
          true,
          true,
          this.checked.tables.jsonDefaults,
        );
        let parts: string[] = [];
        for (const f of fields) {
          const flags =
            this.fieldFlags(f.type, f.omit === true) +
            (f.skip === true ? 4 : 0);
          const fallback =
            f.fallback !== undefined
              ? `, ${JSON.stringify(f.fallback!)}`
              : f.defaultFn !== undefined && this.names.has(f.defaultFn!)
                ? `, () => ${this.names.get(f.defaultFn!)!}()`
                : "";
          parts.push(
            `[${JSON.stringify(f.name)}, ${this.shape(f.type, f.type)}, ${flags}, ${JSON.stringify(f.prop!)}${fallback}]`,
          );
        }
        const strict = r.strict === true;
        if (via !== "") {
          const ctor = held !== "" ? held : ", void 0";
          return `["cls", [${parts.join(", ")}]${ctor}, false${via}${strict ? ", true" : ""}]`;
        }
        if (strict) {
          const ctor = held !== "" ? held : ", void 0";
          return `["cls", [${parts.join(", ")}]${ctor}, false, void 0, true]`;
        }
        return `["cls", [${parts.join(", ")}]${held}]`;
      }
      case "regex":
        return `["in", "RegExp"]`;
      case "future":
        return `["in", "Promise"]`;
      case "closure":
      case "function":
        return `"function"`;
      default:
        return `"any"`;
    }
  }

  elementOf(t: Type): Type {
    const r = this.checked.tables.typing.recOf(t);
    return r !== undefined && r.kind === "array" ? r.element : t;
  }

  // An object's fields, in the order they were written.
  objectFields(
    this: Mut<this>,
    fields: Ref<Field[]>,
    written: Ref<Field[]>,
  ): string {
    const as = written.length === fields.length ? written : fields;
    let parts: string[] = [];
    for (const w of as) {
      const f = fields.find((x) => x.name === w.name);
      if (f === undefined) continue;
      const flags = this.fieldFlags(f.type, w.optional !== undefined);
      parts.push(
        `[${JSON.stringify(f.name)}, ${this.shape(f.type, w.type)}, ${flags}]`,
      );
    }
    return parts.join(", ");
  }

  // 1 for a field JSON must have, 2 for one written `f?`, which is left off when it is empty.
  fieldFlags(this: Mut<this>, t: Type, optional: boolean): usize {
    const typing: Mut<Typing> = this.checked.tables.typing;
    const low = typing.lower(t);
    const needed: usize =
      typing.isOption(low) || (optional && low === "null") ? 0 : 1;
    return optional ? needed + 2 : needed;
  }

  // Which of a type's leaves are one of `type`, as `are` says of each, with the literals of `type` a
  // value held as another may equal. Undefined where every leaf is.
  asked(
    this: Mut<this>,
    whole: Type,
    are: Ref<boolean[]>,
    type: Type,
    numbers: boolean = false,
    told: string = "",
  ): string | undefined {
    const leaves = this.leaves(whole);
    let flags = "";
    let open = new Set<string>();
    for (const [i, l] of leaves.entries()) {
      const yes = are[i as usize]!;
      flags += yes ? "1" : "0";
      if (!yes) open.add(category(this.checked.tables.typing, l.held));
    }
    if (open.size === 0 && told === "") return undefined;
    let equal: usize[] = [];
    for (const l of this.leaves(type))
      if (
        (this.checked.tables.typing.kindOf(l.held) === "literal" ||
          (numbers && isInteger(l.held))) &&
        open.has(category(this.checked.tables.typing, l.held))
      )
        equal.push(this.shape(l.held, l.held));
    return `["${flags}", [${equal.join(", ")}]${told}]`;
  }

  // What tells for each leaf of `whole` whether a value held as it is one of each type's parts, where
  // only its value does: all of a list's, each by any of its own.
  traits(this: Mut<this>, whole: Type, types: Ref<Type[][]>): string {
    if (types.length === 0) return "";
    let all: string[] = [];
    for (const l of this.leaves(whole)) {
      let each: string[] = [];
      for (const parts of types) {
        let any: string[] = [];
        for (const t of this.checked.tables.typing.traitsOf(l.held, parts)) {
          if (t.kind === "refine") {
            const r: Ref<Refinement> = t.refine;
            const bound = (n: bigint | undefined) =>
              n === undefined ? "undefined" : `${n}n`;
            any.push(
              `["ref", 0, ${bound(r.range?.min ?? r.minLength)}, ${bound(r.range?.max ?? r.maxLength)}]`,
            );
          } else if (t.kind === "literal")
            any.push(`["lit", ${this.literal(t.type)!}]`);
          else if (t.kind === "inside") {
            this.kept = true;
            any.push(`["in", ${this.shape(t.type, t.type)}]`);
            this.kept = false;
          } else any.push(patternShape(t.quasis, t.holes));
        }
        if (any.length > 0) each.push(`[${any.join(", ")}]`);
      }
      all.push(`[${each.join(", ")}]`);
    }
    return `, [${all.join(", ")}]`;
  }

  // The same, for a type predicate's type. With `numbers`, so does a number one of its integers has.
  gives(
    this: Mut<this>,
    whole: Type,
    type: Type,
    unknown: boolean,
    numbers: boolean = false,
    told: string = "",
  ): string | undefined {
    const held = this.leaves(type).map((l) => l.held);
    const pointed = this.checked.tables.typing.unionType(held);
    let are: boolean[] = [];
    for (const l of this.leaves(whole)) {
      const typing: Mut<Typing> = this.checked.tables.typing;
      are.push(
        typing.fits(l.held, pointed) ||
          typing.fits(l.member, type) ||
          (unknown && typing.unknownGives(l.held, pointed)),
      );
    }
    return this.asked(whole, are, type, numbers, told);
  }

  // The union, or the base of a brand, an `as` reads a member out of, unless it only widens.
  narrowsAs(this: Mut<this>, e: Ref<Expr>, inner: Ref<Expr>): boolean {
    const [from, to] = [this.givenBy(inner), this.typeOf(e)];
    if (from === undefined || to === undefined) return false;
    const whole = this.stripped(from!);
    if (this.checked.tables.typing.kindOf(whole) !== "union")
      return (
        (whole === "string" || isNumeric(whole)) &&
        this.membersOf(this.stripped(to!)).some(
          (m) => this.checked.tables.typing.kindOf(m) === "literal",
        )
      );
    return !this.checked.tables.typing.fits(whole, to!);
  }

  // The type an operand reaches its cast as.
  givenBy(e: Ref<Expr>): Type | undefined {
    return (
      this.hir(this.current).coercionOf(e.id) ??
      this.wanted.get(e.id) ??
      this.typeOf(e)
    );
  }

  // Notes the type a part of a value written out goes into, which makes an object an instance.
  hand(this: Mut<this>, e: Ref<Expr>, t: Type | undefined): void {
    if (t === undefined) return;
    if (e.kind === "object" || e.kind === "array") this.wanted.set(e.id, t);
    else if (e.kind === "conditional") {
      this.hand(e.then, t);
      this.hand(e.else, t);
    }
  }

  // A union's value read as some of its members, checked to be one. One cast to a number is
  // converted from whichever number it holds.
  /** @throws {CompileError} */
  narrowed(
    this: Mut<this>,
    e: Ref<Expr>,
    inner: Ref<Expr>,
    reason: string,
    refining: boolean = false,
  ): string {
    const text = this.expr(inner);
    const from = this.givenBy(inner)!;
    const to = this.typeOf(e)!;
    const place = this.place({ start: e.start, end: e.end });
    const number = this.checked.tables.typing.numberIn(this.plain(to)!);
    const kept = this.membersOf(to);
    const inside = this.membersOf(this.stripped(to));
    let are: boolean[] = [];
    for (const l of this.leaves(from)) {
      const unfolded = this.checked.tables.typing.unfold(l.member);
      are.push(
        kept.includes(l.member) ||
          inside.includes(l.member) ||
          inside.includes(l.held) ||
          kept.includes(unfolded) ||
          (!refining &&
            (this.checked.tables.typing.fits(l.held, to) ||
              (number !== undefined &&
                this.checked.tables.typing.castsTo(l.held, number)))),
      );
    }
    const asked = this.asked(from, are, to);
    if (asked !== undefined) this.told = true;
    const one =
      asked === undefined
        ? text
        : `$fsh.narrow(${text}, ${this.shape(from, from, true)}, ${asked}, ${JSON.stringify(reason)}, ${place})`;
    if (
      refining ||
      number === undefined ||
      !this.checked.tables.typing.castConverts(this.stripped(from), number)
    )
      return one;
    const held = this.leaves(from).map((l) => l.held);
    const float = held.find((t) => isFloat(this.plain(t)!));
    const lost =
      float !== undefined && isInteger(number)
        ? held.find((t) => this.wraps(t, number as Integer))
        : undefined;
    if (lost !== undefined)
      throw this.refused("castOfNumbers", { start: e.start, end: e.end }, [
        this.checked.tables.typing.show(this.plain(float)!),
        this.checked.tables.typing.show(this.plain(lost)!),
        this.checked.tables.typing.show(number),
      ]);
    this.told = true;
    const big = kept.includes("bigint");
    return `$fsh.num(${one}, ${float !== undefined}, ${JSON.stringify(number)}, ${place}, ${big})`;
  }

  // Whether `t` is an integer held as a JavaScript number that a cast to `to` may wrap, where a
  // float of the same value, which JavaScript can't tell from it, would stop at the nearest `to`.
  wraps(t: Type, to: Integer): boolean {
    const r = this.checked.tables.typing.recOf(t);
    const plain = this.plain(t)!;
    if (!isInteger(plain) || heldAs(plain) === "big") return false;
    let [lo, hi] = integerRange(plain);
    if (r?.kind === "literal" && typeof r.value === "bigint")
      [lo, hi] = [r.value, r.value];
    const [least, most] = integerRange(to);
    return lo < least || hi > most;
  }

  // A type predicate's call, its answer checked against the argument it narrows, as native code
  // checks one: a wrong answer would have what follows read the value as a type it isn't.
  /** @throws {CompileError} */
  predicated(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    text: string,
  ): string {
    const n = this.inst(this.current).predicates?.get(e);
    if (n === undefined) return text;
    let proven: Type[][] = [];
    for (const p of n.proves ?? []) proven.push(p.slice());
    let rest: Type[][] = [];
    if (n.leaves !== undefined) rest.push(n.leaves.slice());
    const {
      index,
      type,
      yes,
      no,
      receiver,
      left,
      forgets,
      converts,
      converted,
      wider,
      said: written,
    } = n!;
    const typing: Ref<Typing> = this.checked.tables.typing;
    const target = this.hir(this.current).callOf(e.id)!;
    const about = `the type predicate '${shortened(this.bodyAt(target).name)}' said `;
    const named = `'${brief(written ?? typing.show(type))}'`;
    const place = this.place(e);
    if (receiver !== undefined) {
      const { holds, place: of, held } = receiver!;
      if (holds ? !no : !yes) return text;
      const reason = `${about}'${of}' ${holds ? "is not" : "is"} ${named}, but it holds a '${brief(held)}'`;
      const said = this.typeOf(e) !== "boolean" ? `(${text}, true)` : text;
      return `(${said} === ${holds} ? ${holds} : $fsh.panic(${JSON.stringify(reason)}, ${place}))`;
    }
    const arg: Ref<Expr> | undefined =
      index < e.args.length ? e.args[index]! : undefined;
    if (arg === undefined || (arg.kind !== "ident" && arg.kind !== "member"))
      return text;
    if (this.inst(this.current).consumes.has(arg.id) === true) return text;
    const local =
      arg.kind === "ident" ? this.hir(this.current).localOf(arg.id) : undefined;
    const own =
      local !== undefined
        ? this.checked.tables.arenas.localOf(local!)!.type
        : this.typeOf(arg);
    if (own === undefined) return text;
    const whole = this.stripped(own!);
    const union = typing.kindOf(whole) === "union";
    // Any other type is one narrowing changes nothing of, but for what it holds.
    if (
      !union &&
      !isNumeric(whole) &&
      whole !== "string" &&
      proven.length + rest.length === 0
    )
      return text;
    const unknown = typing.isUnknown(whole);
    const saysYes = this.traits(whole, proven);
    const saysNo = this.traits(whole, rest);
    const gives = yes
      ? this.gives(
          whole,
          type,
          unknown || converts === true || wider === true,
          converts === true,
          saysYes,
        )
      : undefined;
    const remains =
      no &&
      left !== undefined &&
      (unknown ||
        !union ||
        forgets === true ||
        converted === true ||
        rest.length > 0);
    const leaves = remains
      ? this.gives(
          whole,
          left!,
          unknown || converted === true,
          converted === true,
          saysNo,
        )
      : undefined;
    const lost =
      no && !remains && union
        ? (this.gives(whole, type, unknown) ?? this.every(whole))
        : undefined;
    if (gives === undefined && leaves === undefined && lost === undefined)
      return text;
    this.told = true;
    const asserts = this.typeOf(e) !== "boolean";
    const answer = asserts ? `(${text}, true)` : text;
    const said = JSON.stringify(`${about}'${placeName(arg)}'`);
    return `$fsh.said(${answer}, ${this.expr(arg)}, ${this.shape(whole, whole, true)}, ${gives ?? "undefined"}, ${lost ?? "undefined"}, ${leaves ?? "undefined"}, ${said}, ${JSON.stringify(named)}, ${place})`;
  }

  // A question every leaf answers yes.
  every(whole: Type): string {
    return `["${"1".repeat(this.leaves(whole).length)}", []]`;
  }

  // The callback of a `filter` or `find` that keeps some of a union's members, its answers checked
  // against the elements it keeps.
  keeping(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callback: string,
  ): string {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member" || e.args.length !== 1) return callback;
    const method = callee.name;
    if (method !== "filter" && method !== "find" && method !== "findLast")
      return callback;
    const array = this.plain(this.typeOf(callee.object));
    const result = this.plain(this.typeOf(e));
    if (this.kind(array) !== "array" || result === undefined) return callback;
    const element = this.elementOf(array!);
    const kept = method === "filter" ? this.elementOf(result!) : result!;
    let keeps: Type[] = [];
    for (const m of this.membersOf(kept))
      keeps.push(this.checked.tables.typing.unboxed(m));
    let are: boolean[] = [];
    for (const l of this.leaves(element)) {
      const own = this.checked.tables.typing.unboxed(l.member);
      are.push(keeps.includes(own) || keeps.includes(l.held));
    }
    const told = this.inst(this.current).keptBy?.get(e);
    const tests = told !== undefined ? this.traits(element, told.proves!) : "";
    const asked = this.asked(element, are, kept, false, tests);
    const union =
      this.checked.tables.typing.kindOf(this.stripped(element)) === "union";
    if (asked === undefined || (!union && asked.endsWith("[]]")))
      return callback;
    const named =
      told !== undefined
        ? told.type
        : method === "filter"
          ? kept
          : this.checked.tables.typing.unionType(
              keeps.filter((m) => m !== "null"),
            );
    const about = `the type predicate given to '${method}' said an element is a '${this.checked.tables.typing.show(named)}', but it is a`;
    this.told = true;
    return `$fsh.sure(${callback}, ${this.shape(element, element, true)}, ${asked}, ${JSON.stringify(about)}, ${this.place(e)})`;
  }

  // `JSON.parse<T>(s)`: the text read as a T by the helpers, which throw the JsonError native code
  // does. Reading builds a class's instance, so the classes T holds are reached here.
  /** @throws {CompileError} */
  parsedJson(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const type = this.inst(this.current).spelled?.get(e) ?? this.typeOf(e)!;
    let classes: ClassType[] = [];
    const variant = this.checked.tables.typing.holdsPart(type, (u) => {
      const kind = this.checked.tables.typing.kindOf(u);
      if (kind === "class") classes.push(u as ClassType);
      return kind === "variant";
    });
    if (variant) throw this.refused("dataVariants", e);
    for (const c of classes) {
      if (this.checked.tables.typing.rec(c).date === true) continue;
      const never = this.disposes(c, e);
      if (never !== undefined) return never!;
      this.reachClass(c, e);
    }
    const failure = this.inst(this.current).raises.get(e)!.from;
    const failed = this.reachClass(failure as ClassType, e);
    this.readsJson = true;
    return `$fsh.json(${this.args(e.args)}, ${this.shape(type, type)}, ${failed})`;
  }

  // `x as T`: a number converted to another numeric type, or the value as it is.
  /** @throws {CompileError} */
  converted(
    this: Mut<this>,
    inner: Ref<Expr>,
    to: Type | undefined,
    at: Ref<Span>,
  ): string {
    const text = this.expr(inner);
    const from = this.plain(this.typeOf(inner));
    const target = this.plain(to);
    if (from === undefined || target === undefined || from === target)
      return text;
    const numeric = (t: Type) => isInteger(t) || isFloat(t) || t === "bigint";
    if (from === "boolean" && numeric(target!))
      return this.integer(target) !== undefined &&
        heldAs(target as Integer | "bigint") === "big"
        ? `(${text} ? 1n : 0n)`
        : `(${text} ? 1 : 0)`;
    if (!numeric(from!) || !numeric(target!)) return text;
    const same = (t: Type): string =>
      isFloat(t) ? "float" : heldAs(t as Integer | "bigint");
    if (isFloat(from!) && target === "f64") return text;
    if (same(from!) === "number" && target === "f64") return text;
    return `$fsh.cast(${text}, ${JSON.stringify(from)}, ${JSON.stringify(target)}, ${this.place(at)})`;
  }

  // `x as B & Range<1, 100>` and the like: x made its base, then checked, once, where the `as` is.
  /** @throws {CompileError} */
  refined(this: Mut<this>, e: Ref<Expr>, inner: Ref<Expr>): string {
    // Once the instance is lowered, only its spelled type still names the refinement.
    const type = this.inst(this.current).spelled?.get(e) ?? this.typeOf(e)!;
    const shown = this.checked.tables.typing.show(type);
    const text =
      e.kind !== "satisfies" && this.narrowsAs(e, inner)
        ? this.narrowed(
            e,
            inner,
            `'as ${shown}' failed: union held another member`,
            true,
          )
        : this.expr(inner);
    const typing: Ref<Typing> = this.checked.tables.typing;
    const b = typing.rec(type as Exclude<Type, string> as BrandType);
    const r: Ref<Refinement> = b.refine!;
    const base = this.plain(b.base);
    const to = typeof base === "string" ? base : "string";
    const given = this.plain(
      this.hir(this.current).coercionOf(inner.id) ?? this.typeOf(inner),
    );
    const from = typeof given === "string" ? given : to;
    const bound = (n: bigint | undefined) =>
      n === undefined ? "undefined" : `${n}n`;
    const reason = `'as ${typing.show(type)}' failed: the value is not ${refinementWants(r, b.base)}`;
    return `$fsh.refined(${text}, ${JSON.stringify(from)}, ${JSON.stringify(to)}, ${bound(r.range?.min ?? r.minLength)}, ${bound(r.range?.max ?? r.maxLength)}, ${JSON.stringify(reason)}, ${this.place({ start: e.start, end: e.end })})`;
  }

  /** @throws {CompileError} */
  ident(this: Mut<this>, e: Ref<Extract<Expr, { kind: "ident" }>>): string {
    const read = this.hir(this.current).callOf(e.id);
    if (read !== undefined && this.madeOnce(read!)) {
      const name = this.functionName(read!, e);
      this.calls(read!, e);
      return `${name}()`;
    }
    if (this.checked.tables.jsExports.has(e))
      throw this.refused("npmPackages", e);
    const local = this.hir(this.current).localOf(e.id);
    if (local !== undefined) return this.localName(local!);
    const literal = this.literal(this.typeOf(e));
    if (literal !== undefined) return literal!;
    // Unbound globals shadowed by a later local in the same block (e.g. `Math.abs(y); const Math = 3;`)
    // must refer to `globalThis.<name>` rather than the hoisted/TDZ local binding.
    if (
      GLOBALS.has(e.name) &&
      e.name !== "undefined" &&
      this.typeOf(e) === undefined &&
      this.scope.has(e.name)
    )
      return `globalThis.${e.name}`;
    // A nested function, or a name in code a generic body's type arguments never run.
    if (this.scope.has(e.name)) return this.ownName(e.name);
    // A generic function named as a value, whose every call names the instance it runs.
    if (this.generic(this.typeOf(e))) return "undefined";
    // A function nothing compiled is named only where a type argument leaves nothing to run.
    if (this.declaredFunction(e.name)) return "undefined";
    return e.name === "undefined" ? "null" : this.global(e, e.name);
  }

  // Whether a function is written with this name and a body at the top level, compiled or not.
  declaredFunction(name: string): boolean {
    for (let i: usize = 1; i <= this.checked.tables.arenas.bodyCount(); i++) {
      const b = this.checked.tables.arenas.bodyOf(i as BodyId);
      if (
        b.name === name &&
        b.owner === undefined &&
        b.closure === undefined &&
        b.comptime === undefined &&
        b.foreign !== true
      )
        return true;
    }
    return false;
  }

  // A name nothing in the program or std declares, as JavaScript's own. The one place that decides
  // which of them mean in JavaScript what they mean in Fish.
  /** @throws {CompileError} */
  global(this: Mut<this>, at: Ref<Span>, name: string): string {
    if (GLOBALS.has(name)) return name;
    if (name === "sleep" || name === "yieldNow") return `$fsh.${name}`;
    const c = this.classesByName.get(name);
    if (c !== undefined) return this.reachClass(c!, at);
    return this.unmeant("native", at, [name]);
  }

  // How `METHODS` names a built-in type, or undefined for any other.
  builtIn(t: Type | undefined): string | undefined {
    const p = this.plain(t);
    if (p === "string") return "string";
    const n = this.integer(p);
    if (n !== undefined) return heldAs(n!) === "big" ? "bigint" : "number";
    if (isFloat(p ?? "void")) return "number";
    const r = p !== undefined ? this.checked.tables.typing.recOf(p) : undefined;
    if (r === undefined) return undefined;
    if (r.kind === "array" || r.kind === "fixed") return "Array";
    if (r.kind === "map") return r.set ? "Set" : "Map";
    return r.kind === "regex" ? "RegExp" : undefined;
  }

  // A call of a built-in type's method JavaScript's hasn't; undefined where it has it.
  /** @throws {CompileError} */
  method(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    _args: string,
  ): string | undefined {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member") return undefined;
    const held = this.present(this.typeOf(callee.object));
    const on = this.builtIn(held);
    if (on === undefined) return undefined;
    const name = callee.name;
    if (!METHODS.get(on)!.has(name))
      return this.unmeant("native", e, [`${on}.${name}`]);
    return undefined;
  }

  // A literal type's value, as an enum member or a constant read gives it.
  literal(t: Type | undefined): string | undefined {
    if (t === undefined || typeof t === "string") return undefined;
    const r = this.checked.tables.typing.rec(t);
    if (r.kind !== "literal") return undefined;
    return typeof r.value === "string"
      ? JSON.stringify(r.value)
      : literalText(r.value);
  }

  /** @throws {CompileError} */
  member(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): string {
    const newTarget = this.inst(this.current).newTargets?.get(e);
    if (typeof newTarget === "string") return JSON.stringify(newTarget);
    if (
      e.object.kind === "ident" &&
      this.hir(this.current).localOf(e.object.id) === undefined
    ) {
      const literal = this.literal(this.typeOf(e));
      const owner =
        this.literal(this.typeOf(e)) !== undefined
          ? this.enumOwned(this.typeOf(e))
          : false;
      if (literal !== undefined && owner) return literal!;
    }
    // Only read here, unless a getter runs.
    if (
      !this.shared(this.typeOf(e)) &&
      this.hir(this.current).callOf(e.id) === undefined
    )
      this.peek(e.object);
    const element = this.element(e);
    if (element !== undefined) return element;
    const text = this.field(e);
    const object = this.typeOf(e.object);
    const holder = this.inside(object);
    if (e.name === "capacity" && this.kind(holder) === "array")
      throw this.refused("capacity", e);
    const held = this.present(object);
    const left = this.leavesOut(object, e.name);
    return e.optional ||
      this.chained(e.object) ||
      this.kind(held) !== "class" ||
      left
      ? this.nulled(e, text)
      : text;
  }

  // `o.f`, which reads a member and can be assigned to.
  /** @throws {CompileError} */
  field(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): string {
    const object: Ref<Expr> = e.object;
    if (
      object.kind === "ident" &&
      this.typeOf(object) === undefined &&
      this.hir(this.current).localOf(object.id) === undefined
    ) {
      const members = GLOBALS.get(object.name);
      if (members !== undefined && !members.has(e.name))
        return this.unmeant("native", e, [`${object.name}.${e.name}`]);
    }
    const read = this.hir(this.current).callOf(e.id);
    if (read !== undefined) this.calls(read!, e);
    const name = this.memberName(e);
    return `${dotted(this.either(e.object))}${memberText(name, e.optional || this.chained(e.object))}`;
  }

  // An expression something is assigned to.
  /** @throws {CompileError} */
  target(this: Mut<this>, written: Ref<Expr>): string {
    const e = unmarked(written);
    this.writes(e);
    if (e.kind === "member") return this.field(e);
    // What a `Mut` of a number lends would keep its value.
    if (e.kind === "ident") {
      const local = this.hir(this.current).localOf(e.id);
      if (local !== undefined && this.lendsScalar(local!))
        throw this.refused("mutableScalarBorrows", {
          start: e.start,
          end: e.end,
        });
      return this.ident(e);
    }
    return this.expr(e);
  }

  // The tuple a value of the type is, which the module holds as an array.
  tuple(this: Mut<this>, t: Type | undefined): ObjectType | undefined {
    const held = this.present(t);
    const p = this.plain(held);
    if (p === undefined || typeof p === "string") return undefined;
    const r = this.checked.tables.typing.rec(p);
    return r.kind === "object" && r.tuple === true
      ? (p as ObjectType)
      : undefined;
  }

  // How many elements a tuple always has first, and how many it may, where some can be left out.
  optionals(t: ObjectType): [usize, usize] | undefined {
    const typing: Ref<Typing> = this.checked.tables.typing;
    const count = typing.elementsOf(t).length;
    const required = typing.rec(t).required ?? count;
    return required < count ? [required, count] : undefined;
  }

  // A tuple's part read where its name isn't the element's place: the rest, one after the rest, an
  // element that may be left out, and the length where one may be.
  /** @throws {CompileError} */
  element(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): string | undefined {
    const t = this.tuple(this.typeOf(e.object));
    if (t === undefined) return undefined;
    const name = e.name;
    if (name === "...") {
      const typing: Ref<Typing> = this.checked.tables.typing;
      const [first, last] = [
        typing.elementsOf(t).length,
        typing.tailOf(t).length,
      ];
      return `$fsh.rest(${this.expr(e.object)}, ${first}, ${last})`;
    }
    const chain = e.optional || this.chained(e.object) ? "?." : ".";
    if (/^-\d+$/.test(name)) return `${this.expr(e.object)}${chain}at(${name})`;
    const may = this.optionals(t);
    if (may === undefined) return undefined;
    const [required, count] = may;
    if (name === "length")
      return `$fsh.tup(${this.expr(e.object)}, ${required}, ${count})${chain}length`;
    if (!/^\d+$/.test(name) || !this.chained(e)) return undefined;
    return `(${this.field(e)} ?? null)`;
  }

  // What `xs[i]` reads, and at which index: past a tuple's first elements, the tuple itself.
  /** @throws {CompileError} */
  indexing(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
  ): [string, string] {
    const of: Ref<Expr> = e.object;
    const index = this.expr(e.index);
    const t =
      of.kind === "member" && of.name === "..."
        ? this.tuple(this.typeOf(of.object))
        : undefined;
    if (t === undefined || of.kind !== "member") return [this.expr(of), index];
    const first = this.checked.tables.typing.elementsOf(t).length;
    return [this.expr(of.object), `${first} + ${index}`];
  }

  // A tuple written out, as the array it is.
  /** @throws {CompileError} */
  tupleText(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    t: ObjectType,
  ): string {
    let parts: string[] = [];
    for (const p of e.props) {
      if (p.kind !== "property") continue;
      const text = this.value(p.value);
      if (p.key !== "...") parts.push(text);
      else if (p.value.kind !== "array") parts.push(`...${text}`);
      else if (text !== "[]") parts.push(text.slice(1, -1));
    }
    const list = `[${parts.join(", ")}]`;
    const text = this.tells() ? `$fsh.tag(${list})` : list;
    const may = this.optionals(t);
    return may === undefined ? text : `$fsh.tup(${text}, ${may[0]}, ${may[1]})`;
  }

  enumOwned(t: Type | undefined): boolean {
    if (t === undefined || typeof t === "string") return false;
    const r = this.checked.tables.typing.rec(t);
    return r.kind === "literal" && r.owner !== undefined;
  }

  /** @throws {CompileError} */
  object(this: Mut<this>, e: Ref<Extract<Expr, { kind: "object" }>>): string {
    const t = this.tuple(this.typeOf(e));
    if (t !== undefined) return this.tupleText(e, t);
    let parts: string[] = [];
    let spread = false;
    const whole = this.givenBy(e);
    const made = this.inside(whole);
    const kind = this.kind(made);
    const held = this.partsOf(made);
    const fields: Field[] = made !== undefined ? this.fieldsLeft(made!) : [];
    let seen = new Set<string>();
    for (const p of e.props) {
      if (p.kind === "property")
        this.hand(
          p.value,
          kind === "map" ? held[1] : fields.find((f) => f.name === p.key)?.type,
        );
      spread = spread || p.kind === "spread";
      // A field given `undefined` is one left out, unless it takes the place of another's.
      if (p.kind === "property" && !spread && this.isUndefined(p.value))
        continue;
      if (p.kind === "spread") {
        parts.push(this.spreadProperty(p, seen));
        this.recordSpreadFields(p.value, seen);
      } else {
        parts.push(this.property(p));
        if (p.kind === "shorthand") seen.add(p.name);
        else if (p.kind === "property" && typeof p.key === "string")
          seen.add(p.key);
      }
    }
    const text = `{ ${parts.join(", ")} }`;
    if (kind === "class") {
      const c = this.reachClass(made as ClassType, e);
      // An instance's fields print in the order the class declares them.
      const names = fields.map((f) => f.name);
      const order = e.props.map((p) =>
        p.kind === "spread"
          ? -1
          : names.indexOf(
              p.kind === "shorthand"
                ? p.name
                : typeof p.key === "string"
                  ? p.key.clone()
                  : "",
            ),
      );
      const ordered = order.every(
        (n, i) => n >= 0 && (i === 0 || n > order[(i - 1) as usize]!),
      );
      return `globalThis.Object.setPrototypeOf(${ordered ? text : `$fsh.inOrder(${text}, ${JSON.stringify(names)})`}, ${c}.prototype)`;
    }
    return kind === "map" || this.kind(this.typeOf(e)) === "map"
      ? `$fsh.dict(${text})`
      : `(${text})`;
  }

  // Whether an expression is `undefined`, as written.
  isUndefined(e: Ref<Expr>): boolean {
    return (
      e.kind === "ident" &&
      e.name === "undefined" &&
      this.hir(this.current).localOf(e.id) === undefined
    );
  }

  /** @throws {CompileError} */
  property(this: Mut<this>, p: Ref<ObjectProp>): string {
    switch (p.kind) {
      case "property":
        return `${this.key(p.key)}: ${this.isUndefined(p.value) ? "undefined" : this.value(p.value)}`;
      case "shorthand": {
        const local = this.hir(this.current).localOf(p.id);
        if (local === undefined)
          return `${this.key(p.name)}: ${this.global({ start: p.start, end: p.end }, p.name)}`;
        const t = this.checked.tables.arenas.localOf(local!)!.type;
        const text = this.localName(local!);
        const copies = !this.lent(t) && this.checked.tables.typing.isCopy(t);
        return `${this.key(p.name)}: ${copies ? this.copy(text, [t]) : text}`;
      }
      case "spread": {
        const text = this.gathered(p.value);
        const type = this.typeOf(p.value);
        return `...${this.publicPart(text, type)}`;
      }
      default:
        throw this.refused("objectMethods", { start: p.start, end: p.end });
    }
  }

  // Spread a value, dropping optional fields whose runtime value is undefined or null when an
  // earlier property or spread already provided that field.
  /** @throws {CompileError} */
  spreadProperty(
    this: Mut<this>,
    p: Ref<Extract<ObjectProp, { kind: "spread" }>>,
    seen: Ref<Set<string>>,
  ): string {
    const text = this.gathered(p.value);
    const type = this.typeOf(p.value);
    const base = this.publicPart(text, type);
    if (type === undefined || seen.size === 0) return `...${base}`;
    const held = this.present(type);
    const at = this.plain(held);
    if (at === undefined) return `...${base}`;
    const fields: Field[] =
      this.kind(at) === "class"
        ? this.checked.tables.typing
            .allFields(at as ClassType)
            .filter((f) => (f.access ?? "public") === "public")
        : this.fieldsLeft(at);
    const spelled = this.inst(this.current).spelled?.get(p.value) ?? type;
    let optionalOver: string[] = [];
    for (const f of fields) {
      if (
        seen.has(f.name) &&
        this.checked.tables.typing.isOptionalField(spelled, f.name)
      )
        optionalOver.push(f.name);
    }
    if (optionalOver.length === 0) return `...${base}`;
    const checks = optionalOver
      .map((name) => {
        const key = JSON.stringify(name);
        return `if ($fshR[${key}] === undefined || $fshR[${key}] === null) delete $fshR[${key}];`;
      })
      .join(" ");
    return `...(($fshS) => { const $fshR = { ...$fshS }; ${checks} return $fshR; })(${base})`;
  }

  private recordSpreadFields(
    this: Mut<this>,
    value: Ref<Expr>,
    seen: Mut<Set<string>>,
  ): void {
    const type = this.typeOf(value);
    if (type === undefined) return;
    const held = this.present(type);
    const at = this.plain(held);
    if (at === undefined) return;
    const fields: Field[] =
      this.kind(at) === "class"
        ? this.checked.tables.typing
            .allFields(at as ClassType)
            .filter((f) => (f.access ?? "public") === "public")
        : this.fieldsLeft(at);
    for (const f of fields) seen.add(f.name);
  }

  // What a spread takes of a value: of an instance, the fields marked neither private nor protected.
  /** @throws {CompileError} */
  publicPart(this: Mut<this>, text: string, type: Type | undefined): string {
    const held = this.present(type);
    const at = this.plain(held);
    const fields: Field[] =
      this.kind(at) === "class"
        ? this.checked.tables.typing.allFields(at as ClassType)
        : [];
    let left: string[] = [];
    for (const f of fields)
      if ((f.access ?? "public") !== "public" && !f.name.startsWith("#")) {
        const name = this.key(f.name);
        left.push(`${name}: $fsh${left.length}`);
      }
    return left.length === 0
      ? text
      : `(({ ${left.join(", ")}, ...$fshX }) => $fshX)(${text} ?? {})`;
  }

  // An arrow or function expression, written in place from its closure's instance.
  /** @throws {CompileError} */
  closure(this: Mut<this>, e: Ref<Expr>): string {
    const id = this.hir(this.current).callOf(e.id);
    if (id === undefined)
      throw this.refused("functionForm", { start: e.start, end: e.end });
    const outer = this.current;
    // What it copies, which the variable it copies may outrun.
    const kept = this.keptBy(id!);
    const within = this.within;
    this.enter(id!);
    this.current = id!;
    this.within = false;
    try {
      if (this.bodyAt(id!).generator === true)
        throw this.refused("generatorExpressions", {
          start: e.start,
          end: e.end,
        });
      const lazy = this.bodyAt(id!).async === true;
      this.declares(id!);
      if (e.kind === "function" && e.name !== undefined)
        this.scope.add(e.name!);
      const params = this.params(id!);
      const statements = this.takeBody(id!);
      let text = "";
      try {
        text = this.block(statements, "    ");
      } finally {
        this.putBody(id!, statements);
      }
      this.endsSteps(id!);
      if (lazy) text = `  return $fsh.lazy(async () => {\n${text}  });\n`;
      text = `${this.leaked(id!)}${text}`;
      const made =
        e.kind === "function"
          ? `(function ${e.name !== undefined ? this.ownName(e.name!) : ""}(${params}) {\n${text}  })`
          : `((${params}) => {\n${text}  })`;
      return kept.length === 0
        ? made
        : `((${kept.map((k) => k[0]).join(", ")}) => ${made})(${kept.map((k) => k[1]).join(", ")})`;
    } finally {
      this.current = outer;
      this.within = within;
    }
  }

  // The variables a closure holds its own of, by value, that may change once it is made, with what
  // each is made of.
  keptBy(this: Mut<this>, id: InstanceId): [string, string][] {
    let out: [string, string][] = [];
    const captures = this.inst(id).captures === undefined ? undefined : this.inst(id).captures.clone();
    const type = this.inst(id).closure;
    if (captures === undefined || type === undefined) return out;
    const fields = this.checked.tables.typing
      .rec(type!)
      .fields.map((f) => f.type);
    let found: LocalId[] = [];
    const own = this.inst(this.current);
    let i: usize = 0;
    for (const from of captures!.values()) {
      const field = i < fields.length ? fields[i]! : "void";
      i++;
      if (from === "this" || this.lent(field)) continue;
      const local = from as LocalId;
      if (
        this.checked.tables.arenas.localOf(local)!.mutable ||
        (own.captures !== undefined && own.captures!.has(local)) ||
        (own.assigned !== undefined && own.assigned!.has(local)) ||
        (own.mutated !== undefined && own.mutated!.has(local))
      )
        found.push(local);
    }
    for (const local of found) {
      const name = this.localName(local);
      const t = this.checked.tables.arenas.localOf(local)!.type;
      const copies = this.checked.tables.typing.isCopy(t);
      out.push([name, copies ? this.copy(name, [t]) : name]);
    }
    return out;
  }

  /** @throws {CompileError} */
  call(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const text = this.called(e);
    return this.predicated(e, text);
  }

  /** @throws {CompileError} */
  called(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    if (this.checked.tables.dynamicRegexCalls.has(e)) {
      const p = this.expr(e.args[0]!);
      const f = e.args.length > 1 ? this.expr(e.args[1]!) : undefined;
      return f !== undefined && f !== '""'
        ? `new RegExp(${p}, ${f})`
        : `new RegExp(${p})`;
    }
    const callee: Ref<Expr> = e.callee;
    if (callee.kind === "super") {
      const run = this.hir(this.current).callOf(e.id);
      const given = this.args(e.args, this.packs(e, run));
      return `super(${this.constructing(run, given)})`;
    }
    if (this.checked.tables.printCalls.has(e)) {
      let parts: string[] = [];
      let texts: string[] = [];
      let wide: boolean[] = [];
      for (const a of e.args) {
        this.peek(a);
        texts.push(this.expr(a));
      }
      for (let i: usize = 0; i < e.args.length; i++) {
        const a: Ref<Expr> = e.args[i]!;
        const type = this.typeOf(a) ?? "void";
        const written = this.inst(this.current).spelled?.getById(a.id) ?? type;
        const inside = this.checked.tables.typing.holdsPart(
          written,
          (u) => this.typedName(u) !== undefined,
          true,
        );
        // Only where the value itself is one is it told from an array.
        const itself = this.typedName(this.plain(written));
        if (
          inside &&
          (itself === undefined ||
            itself === "Buffer" ||
            itself === "ArrayBuffer")
        )
          throw this.refused("typedPrints", { start: a.start, end: a.end });
        // Printed as it is before what comes after it runs.
        const held = texts.slice((i + 1) as i64).some((x) => /[(=]/.test(x));
        const all = this.wholly(e, i, texts[0]!);
        const dict = this.dictText(texts[i]!, written, held, all);
        if (dict === undefined && this.holdsDict(written))
          throw this.refused("recordPrints", { start: a.start, end: a.end });
        const numPair = this.ambiguousNumbers(written, true, true);
        if (numPair !== undefined)
          throw this.refused("printNumbers", { start: a.start, end: a.end }, [
            this.checked.tables.typing.show(numPair[0]),
            this.checked.tables.typing.show(numPair[1]),
          ]);
        if (this.checked.tables.spreadArgs.has(a)) {
          const listed = this.plain(written) ?? type;
          const element = this.elementOf(listed);
          const each =
            element === listed
              ? held
                ? "$fsh.show($v, 0, true)"
                : "$v"
              : this.numbered(element) === 2
                ? "$fsh.text($v)"
                : (this.printed("$v", element, held, all) ??
                  (held ? this.copy("$v", [element], true) : "$v"));
          if (each.startsWith("$fsh.show(")) this.shows = true;
          parts.push(
            each === "$v"
              ? `...${texts[i]!}`
              : `...[...${texts[i]!}].map(($v) => ${each})`,
          );
          continue;
        }
        const shown =
          this.numbered(type) === 2
            ? undefined
            : this.plain(type) === "f32"
              ? `$fsh.short(${texts[i]!})`
              : this.printed(texts[i]!, written, held, all);
        const text =
          dict !== undefined
            ? dict!
            : shown !== undefined
              ? shown
              : itself !== undefined
                ? `globalThis.${itself}.from(${texts[i]!})`
                : held
                  ? this.copy(texts[i]!, [this.plain(type) ?? type], all === "")
                  : texts[i]!;
        const t = this.integer(this.typeOf(a));
        const big = t !== undefined && t !== "bigint" && heldAs(t!) === "big";
        wide.push(big);
        parts.push(big ? `$fsh.text(${text})` : text);
      }
      // A wide integer given as text is what `%d` prints, rather than the double nearest it.
      if (
        wide.length === parts.length &&
        wide.includes(true) &&
        (e.args[0]!.kind === "string" ||
          this.plain(this.typeOf(e.args[0]!)) === "string")
      )
        parts[0] = `$fsh.format(${parts[0]!}, [${wide.slice(1).join(", ")}])`;
      return `console.${callee.kind === "member" ? callee.name : "log"}(${parts.join(", ")})`;
    }
    const asserted = this.checked.tables.asserts.get(e);
    if (asserted !== undefined) {
      const message =
        e.args.length > 1 ? `() => ${this.value(e.args[1]!)}` : "undefined";
      return `$fsh.check(${this.expr(e.args[0]!)}, ${message}, ${JSON.stringify(asserted)}, ${this.place(e)})`;
    }
    const said = this.checked.tables.panics.get(e);
    if (said !== undefined) {
      const message =
        e.args.length === 0
          ? JSON.stringify(said === "" ? "explicit panic" : said)
          : said === ""
            ? this.value(e.args[0]!)
            : `${JSON.stringify(`${said}: `)} + ${this.value(e.args[0]!)}`;
      return `$fsh.panic(${message}, ${this.place(e)})`;
    }
    const parsed = this.checked.tables.parses.get(e);
    if (parsed !== undefined)
      return `$fsh.parse(${this.place(e)}, ${JSON.stringify(parsed)}, ${this.args(e.args)})`;
    if (this.checked.tables.stringBuilds.has(e))
      return `${this.expr(callee)}(...${this.expr(e.args[0]!)})`;
    this.refuseNative(e);
    if (this.checked.tables.integerCalls.has(e) && callee.kind === "member") {
      const named = integerMethod(callee.name);
      const t = this.integer(this.typeOf(callee.object));
      if (named !== undefined && t !== undefined) {
        const [family, op] = named;
        const rhs = e.args.length > 0 ? this.value(e.args[0]!) : "undefined";
        const call = `$fsh.intOp(${JSON.stringify(family)}, ${JSON.stringify(op)}, ${this.value(callee.object)}, ${rhs}, ${JSON.stringify(t)}, ${this.place(e)})`;
        return family === "overflowing" && this.tells()
          ? `$fsh.tag(${call})`
          : call;
      }
    }
    if (
      this.checked.tables.integerConversions.has(e) &&
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      e.args.length === 1
    )
      return `$fsh.intConv(${JSON.stringify(callee.name)}, ${this.value(e.args[0]!)}, ${JSON.stringify(callee.object.name)}, ${this.place(e)})`;
    if (this.checked.tables.kindTests.get(e) === "Array")
      return this.arrayTest(e.args[0]!);
    if (this.checked.tables.kindTests.get(e) === "Error") {
      const kinds = this.classesNamed("Error", e);
      return `(${this.args(e.args)} instanceof $fsh.any(${kinds.join(", ")}))`;
    }
    if (this.checked.tables.combinedCalls.has(e)) return this.combined(e);
    if (callee.kind === "ident" && callee.name === "fill length")
      return this.checked.tables.lengthChecks.has(e)
        ? `$fsh.count(${this.args(e.args)}, "invalid array length", ${this.place(e)})`
        : this.args(e.args);
    if (
      this.checked.tables.maths.has(e) &&
      this.integer(this.typeOf(e)) !== undefined &&
      e.args.some((a) => this.checked.tables.spreadArgs.has(a)) &&
      callee.kind === "member"
    )
      return `$fsh.most(${JSON.stringify(callee.name)}, [${this.args(e.args)}], ${this.place(e)})`;
    const target = this.hir(this.current).callOf(e.id);
    if (target !== undefined) this.calls(target!, e);
    // An Error captures JS stack frames in dev mode and formats them with its name and message.
    if (target !== undefined && this.bodyAt(target!).start >= STD_BASE) {
      const named = this.bodyAt(target!).name;
      if (named === "__stackCapture" || named === "__stackCaptureFrom")
        return this.release ? "[]" : "$fsh.stack()";
      if (named === "__stackShort") return "false";
      if (named === "__stackText") {
        const [name, message, frames] = [
          this.expr(e.args[0]!),
          this.expr(e.args[1]!),
          this.expr(e.args[2]!),
        ];
        return `$fsh.stackText(${name}, ${message}, ${frames})`;
      }
    }
    const json = this.checked.tables.jsonCalls.get(e);
    if (json === "parse") return this.parsedJson(e);
    if (json === "stringify") return this.writtenJson(e);
    if (this.checked.tables.kindTests.get(e) === "RawJSON") {
      const members = this.leaves(this.givenBy(e.args[0]!)!);
      const raw = members.find((m) => {
        const r = this.checked.tables.typing.recOf(m.held);
        return r !== undefined && r.kind === "class" && r.raw === true;
      });
      const x = this.value(e.args[0]!);
      return raw === undefined
        ? `(${x}, false)`
        : `(${x} instanceof ${this.reachClass(raw.held as Exclude<Type, string> as ClassType, e)})`;
    }
    const big = this.checked.tables.maths.has(e) ? this.bigMath(e) : undefined;
    if (big !== undefined) return big;
    const mem = this.checked.tables.memCalls.get(e);
    if (mem !== undefined) return this.moved(e, mem!);
    const hint = this.checked.tables.hintCalls.get(e);
    if (hint !== undefined)
      return hint === "assume" ? "void 0" : this.value(e.args[0]!);
    if (target === undefined && callee.kind === "member" && json === undefined)
      this.marks(e, callee);
    else if (target !== undefined && callee.kind === "member") {
      const self = this.bodyAt(target!).self === undefined ? undefined : this.bodyAt(target!).self.clone();
      if (
        self !== undefined &&
        !self!.mutable &&
        self!.owned !== true &&
        !this.lent(this.typeOf(e))
      )
        this.peek(callee.object);
    }
    const listed = this.args(e.args, this.packs(e, target));
    const args =
      callee.kind === "ident" &&
      callee.name === "String" &&
      target === undefined &&
      e.args.length === 1
        ? this.spelled(e.args[0]!, listed)
        : listed;
    const open = e.optional ? "?.(" : "(";
    if (target === undefined) {
      const on =
        callee.kind === "member"
          ? this.present(this.typeOf(callee.object))
          : undefined;
      if (
        callee.kind === "member" &&
        callee.name === "charCodeAt" &&
        this.plain(on) === "string"
      ) {
        const text = this.expr(callee.object);
        const unit = this.indexed(callee.object, text, args, e);
        return `${unit}${this.chained(callee.object) ? "?." : "."}charCodeAt(0)`;
      }
      if (
        callee.kind === "member" &&
        callee.name === "clone" &&
        e.args.length === 0
      ) {
        const text = this.expr(callee.object);
        // What a Dyn holds may have a `clone` of its own.
        return this.kind(on) === "dyn"
          ? `(($v) => ($v?.clone !== undefined ? $v.clone() : $fsh.clone($v)))(${text})`
          : `$fsh.clone(${text})`;
      }
      if (this.kind(this.typeOf(callee)) === "variant")
        throw this.refused("dataVariants", e);
      if (
        callee.kind === "ident" &&
        callee.name === "sleep" &&
        e.args.length > 1 &&
        this.hir(this.current).localOf(callee.id) === undefined
      )
        return this.unmeant("native", e, ["AbortSignal"]);
      if (this.kind(on) === "generator") this.steps(e);
      const method = this.method(e, args);
      if (method !== undefined) return method!;
      // Numbers sort by size, where JavaScript's own order is of their text.
      const sorts =
        callee.kind === "member" &&
        (callee.name === "sort" || callee.name === "toSorted") &&
        e.args.length === 0 &&
        this.sortsNumbers(on);
      const given = sorts
        ? `${open}($a, $b) => ($a < $b ? -1 : $a > $b ? 1 : 0))`
        : `${open}${this.keeping(e, args)})`;
      const plain = this.builtin(e, given);
      const called = this.present(this.typeOf(callee));
      return this.kind(on) === "dyn" || this.kind(called) === "dyn"
        ? this.startedBy(e, plain)
        : plain;
    }
    if (
      this.bodyAt(target!).closure !== undefined ||
      this.inst(this.current).envs?.has(callee) === true ||
      this.inst(this.current).envs?.has(e) === true
    ) {
      const run = `${this.expr(callee)}${open}${args})`;
      return this.startedBy(e, run);
    }
    const selfType = this.bodyAt(target!).self?.type;
    const constructs = this.bodyAt(target!).self?.constructor === true;
    if (selfType !== undefined && !constructs) {
      const m = memberOf(this.bodyAt(target!).name);
      const owner = this.reachClass(selfType!, e);
      this.reach(target!, e);
      const own = this.methodNames.get(target!) ?? m?.name ?? "";
      const name = memberText(
        own.startsWith("#") ? this.privately(own, selfType!, e) : own,
        (callee.kind === "member" || callee.kind === "index") &&
          (callee.optional || this.chained(callee.object)),
      );
      // The base's method as this class has it, a copy of its own, or what an overload's
      // signature stands for, which is its own class's whatever a subclass declares.
      const inside = this.holder();
      if (
        callee.kind === "member" &&
        inside !== undefined &&
        idOf(inside!) === idOf(selfType!) &&
        // No subclass declares a private method again, and a prototype holds none.
        !own.startsWith("#") &&
        (callee.object.kind === "super" ||
          (callee.object.kind === "this" &&
            / overload \d+$/.test(this.bodyAt(this.current).name)))
      )
        return `${owner}.prototype${name}.call(${this.receiver(callee.object, target!, "this")}${args === "" ? "" : `, ${args}`})`;
      if (m !== undefined && m.static) return `${owner}${name}${open}${args})`;
      if (callee.kind === "member") {
        const object = this.either(callee.object);
        const on = this.receiver(
          callee.object,
          target!,
          object === "super" ? "this" : object,
        );
        // The base's own method, on a copy of `this`.
        if (object === "super" && on !== "this")
          return `super${name}.call(${on}${args === "" ? "" : `, ${args}`})`;
        const text = `${dotted(object === "super" ? object : on)}${name}${open}${args})`;
        return callee.optional || e.optional || this.chained(callee.object)
          ? this.nulled(e, text)
          : text;
      }
      if (callee.kind === "index") {
        const object = this.expr(callee.object);
        return `${this.receiver(callee.object, target!, object)}${name}${open}${args})`;
      }
      throw this.refused("methodCalls", e);
    }
    if (
      callee.kind === "ident" &&
      this.hir(this.current).localOf(callee.id) !== undefined &&
      !this.generic(this.heldBy(callee.id))
    )
      return `${this.expr(callee)}${open}${args})`;
    if (this.generic(this.typeOf(callee)))
      return `${this.functionName(target!, e)}${open}${args})`;
    return `${this.functionName(target!, e)}${open}${args})`;
  }

  // The object a method is called on: a copy of its own for one that takes over a value that
  // copies, unless the value was only just made.
  receiver(
    this: Mut<this>,
    e: Ref<Expr>,
    run: InstanceId,
    text: string,
  ): string {
    const self = this.bodyAt(run).self!.clone();
    if (self.owned !== true || !this.checked.tables.typing.isCopy(self.type))
      return text;
    const at = under(e);
    const made = at.kind === "new" || at.kind === "call";
    const given = this.present(this.typeOf(at));
    return made && !this.lent(given) ? text : this.copy(text, [self.type]);
  }

  sortsNumbers(array: Type | undefined): boolean {
    const p = this.plain(array);
    if (p === undefined || typeof p === "string") return false;
    const r = this.checked.tables.typing.rec(p);
    if (r.kind !== "array") return false;
    const element = this.plain(r.element);
    return (
      typeof element === "string" &&
      (element === "bigint" || isNumeric(element))
    );
  }

  // A constructor's arguments, after which of its class's it is where there are several.
  constructing(run: InstanceId | undefined, args: string): string {
    const which = run === undefined ? undefined : this.constructors.get(run!);
    if (which === undefined) return args;
    return args === "" ? `${which}` : `${which}, ${args}`;
  }

  // std:mem's `take`, `replace` and `swap`, which put a value where another was.
  /** @throws {CompileError} */
  moved(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    mem: "take" | "replace" | "swap",
  ): string {
    for (const [i, a] of e.args.entries()) {
      const place = unmarked(a);
      if (place.kind !== "ident" || (i > 0 && mem !== "swap")) continue;
      const local = this.hir(this.current).localOf(place.id);
      if (local === undefined) continue;
      const t = this.checked.tables.arenas.localOf(local!)!.type;
      if (
        typeof t !== "string" &&
        this.checked.tables.typing.kindOf(t) === "ref"
      )
        throw this.refused("borrowAssignments", e);
    }
    // Each place's object and index run once, in the order written, and are the parameters.
    const a = this.slot(e.args[0]!, "A");
    if (mem !== "swap")
      return `((${[...a.names, "$fshNew", `$fshOld = ${a.read}`].join(", ")}) => (${a.write("$fshNew")}, $fshOld))(${[...a.given, this.value(e.args[1]!)].join(", ")})`;
    const b = this.slot(e.args[1]!, "B");
    return `((${[...a.names, ...b.names, `$fshA = ${a.read}`, `$fshB = ${b.read}`].join(", ")}) => (${a.write("$fshB")}, ${b.write("$fshA")}, undefined))(${[...a.given, ...b.given].join(", ")})`;
  }

  // A place read and then written: `given` is its object and index, for parameters called `names`.
  /** @throws {CompileError} */
  slot(this: Mut<this>, written: Ref<Expr>, tag: string): Slot {
    const e = unmarked(written);
    this.writes(e);
    if (e.kind === "member") {
      const own = this.memberName(e);
      const at = `$fshO${tag}${memberText(own, false)}`;
      return {
        names: [`$fshO${tag}`],
        given: [this.expr(e.object)],
        read: at,
        write: (v: string) => `${at} = ${v}`,
      };
    }
    if (e.kind === "index") {
      const held = this.kind(this.typeOf(e.object));
      const [object, index] = this.indexing(e);
      const at = `$fshO${tag}[$fshK${tag}]`;
      const place = this.place(e);
      return {
        names: [`$fshO${tag}`, `$fshK${tag}`],
        given: [object, index],
        read:
          held === "array" || held === "fixed"
            ? `$fsh.at($fshO${tag}, $fshK${tag}, ${place})`
            : at,
        write: (v: string) => `${at} = ${v}`,
      };
    }
    const name = this.target(e);
    return {
      names: [],
      given: [],
      read: name,
      write: (v: string) => `${name} = ${v}`,
    };
  }

  // A call of a value typed as giving nothing, which starts an async function given as one.
  startedBy(e: Ref<Expr>, text: string): string {
    const t = this.typeOf(e);
    return t === undefined || t === "void" || t === "null"
      ? `$fsh.start(${text})`
      : text;
  }

  // `Promise.all` and the others, which start what they are given when awaited. Native code ends one as
  // soon as its answer is known, dropping the promises still waiting and starting no more, where
  // JavaScript's go on. A call that never waits is run to its end before the next is started, so only
  // one that would be seen to go on after a wait is refused.
  /** @throws {CompileError} */
  combined(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member") return this.unmeant("native", e, ["select"]);
    const name = callee.name;
    const list: Ref<Expr> = e.args[0]!;
    let turns = "";
    // Which of them JavaScript would let go on once nothing waits for them.
    let on = "";
    if (name !== "allSettled" && list.kind === "array") {
      const at = this.inst(this.current);
      const typing: Ref<Typing> = this.checked.tables.typing;
      let throws: boolean[] = [];
      let now: boolean[] = [];
      let idle: boolean[] = [];
      for (const x of list.elements) {
        const r = x === undefined ? undefined : typing.recOf(this.typeOf(x!)!);
        throws.push(
          r === undefined ||
            (r.kind !== "future" && r.kind !== "handle") ||
            r.throws !== undefined,
        );
        now.push(x !== undefined && this.atOnce(at, x!));
        idle.push(x !== undefined && this.idles(at, x!));
      }
      const early = name !== "all" || throws.includes(true);
      let goes: boolean[] = now.map((_n) => false);
      for (let i: usize = 0; i < now.length; i++)
        for (let j: usize = 0; j < now.length; j++) {
          if (i === j || now[j] || idle[j] || (name === "all" && !throws[i]))
            continue;
          // One that ends as it starts keeps those after it from starting.
          if (now[i] && i < j && (name !== "any" || !throws[i])) continue;
          goes[j] = true;
        }
      if (goes.includes(true)) on = `[${goes.join(", ")}]`;
      if (early && now.includes(true)) turns = `, [${now.join(", ")}]`;
    } else if (name === "race" || name === "any") on = "true";
    if (on !== "") this.goesOn(`Promise.${name}`, e);
    // An `any` that every one fails throws std's own AggregateError.
    const made = this.checked.tables.typing.recOf(this.typeOf(e)!);
    const failed =
      name === "any" && made !== undefined && made.kind === "future"
        ? made.throws
        : undefined;
    if (failed !== undefined) {
      const c = this.reachClass(
        failed as Exclude<Type, string> as ClassType,
        e,
      );
      turns = `${turns === "" ? ", undefined" : turns}, (es) => new ${c}(es)`;
      if (on !== "") turns = `${turns}, ${on}`;
    } else if (on !== "")
      turns = `${turns === "" ? ", undefined" : turns}, undefined, ${on}`;
    return `$fsh.join(${JSON.stringify(name)}, ${this.args(e.args)}${turns})`;
  }

  // Whether `t` or any type nested in it contains a union of numeric types JavaScript holds alike
  // (`bigint` beside a wide fixed-width integer when `big`, or `f32` beside `f64` when `float`).
  private ambiguousNumbers(
    t: Type,
    big: boolean,
    float: boolean,
  ): [Type, Type] | undefined {
    let pair: [Type, Type] | undefined = undefined;
    const _ = this.checked.tables.typing.holdsPart(
      t,
      (u) => {
        const members = this.membersOf(u);
        if (members.length < 2) return false;
        if (big) {
          const wide = members.find((m) => this.numbered(m) === 2);
          const bi = members.find((m) => this.plain(m) === "bigint");
          if (wide !== undefined && bi !== undefined) {
            pair = [bi, this.plain(wide) ?? wide];
            return true;
          }
        }
        if (float) {
          const f32 = members.find((m) => this.plain(m) === "f32");
          const f64 = members.find((m) => this.plain(m) === "f64");
          if (f32 !== undefined && f64 !== undefined) {
            pair = [this.plain(f32) ?? f32, this.plain(f64) ?? f64];
            return true;
          }
        }
        return false;
      },
      true,
    );
    return pair;
  }

  // `JSON.stringify(x, keys, indent)`: x written by its type, as native code writes it. JavaScript's
  // own writes the names, the empty fields and the Maps as it holds them, and no BigInt.
  /** @throws {CompileError} */
  writtenJson(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string {
    const x: Ref<Expr> = e.args[0]!;
    const type = this.inst(this.current).spelled?.get(x) ?? this.givenBy(x)!;
    const held = this.plain(type);
    if (e.args.length === 1 && (held === "string" || held === "boolean"))
      return `JSON.stringify(${this.args(e.args)})`;
    const numPair = this.ambiguousNumbers(type, false, true);
    if (numPair !== undefined)
      throw this.refused("jsonNumbers", { start: x.start, end: x.end }, [
        this.checked.tables.typing.show(numPair[0]),
        this.checked.tables.typing.show(numPair[1]),
      ]);
    this.writesJson = true;
    this.peek(x);
    const rest = e.args.slice(1).map((a) => this.value(a));
    return `$fsh.stringify(${this.expr(x)}, ${[`${this.shape(type, type)}`, ...rest].join(", ")})`;
  }

  // `Math.min`, `max`, `abs` or `sign` of what JavaScript holds as BigInts, which its own refuse,
  // `Math.floor`, `trunc`, `round` or `ceil` of an integer (already whole), and float `Math` calls
  // taking a BigInt-held integer.
  /** @throws {CompileError} */
  bigMath(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string | undefined {
    if (e.callee.kind !== "member") return undefined;
    const name = e.callee.name;
    const t = this.integer(this.typeOf(e));
    if (name === "imul" || name === "clz32") {
      const hasBig = e.args.some((a) => {
        const at = this.integer(this.typeOf(a));
        return at !== undefined && heldAs(at!) === "big";
      });
      const converted = e.args.map((a) => {
        const at = this.integer(this.typeOf(a));
        if (at !== undefined && heldAs(at!) === "big")
          return name === "imul"
            ? `Number(BigInt.asIntN(32, ${this.value(a)}))`
            : `Number(BigInt.asUintN(32, ${this.value(a)}))`;
        return this.value(a);
      });
      const call = `Math.${name}(${converted.join(", ")})`;
      if (t === "u32" || t === "usize") return `((${call}) >>> 0)`;
      if (t === "u64" || t === "u128") return `BigInt((${call}) >>> 0)`;
      if (t === "i128") return `BigInt(${call})`;
      if (t === "u8") return `((${call}) & 255)`;
      if (t === "i8") return `(((${call}) << 24) >> 24)`;
      if (t === "u16") return `((${call}) & 65535)`;
      if (t === "i16") return `(((${call}) << 16) >> 16)`;
      if (t === undefined && this.single(e)) return `$fsh.f32(${call})`;
      return hasBig ? call : undefined;
    }
    if (
      t !== undefined &&
      (name === "floor" ||
        name === "ceil" ||
        name === "round" ||
        name === "trunc")
    )
      return `(${this.value(e.args[0]!)})`;
    if (
      t === undefined &&
      this.plain(this.typeOf(e)) === "f64" &&
      e.args.some((a) => {
        const at = this.integer(this.typeOf(a));
        return at !== undefined && heldAs(at!) === "big";
      })
    ) {
      const converted = e.args.map((a) => {
        const at = this.integer(this.typeOf(a));
        return at !== undefined && heldAs(at!) === "big"
          ? `Number(${this.value(a)})`
          : this.value(a);
      });
      return `Math.${name}(${converted.join(", ")})`;
    }
    if (t === undefined || heldAs(t) !== "big") return undefined;
    const args = this.args(e.args);
    if (name === "min" || name === "max")
      return `[${args}].reduce(($a, $b) => ($b ${name === "max" ? ">" : "<"} $a ? $b : $a))`;
    if (name === "sign")
      return `(($v) => ($v > 0n ? 1n : $v < 0n ? -1n : 0n))(${args})`;
    if (name === "abs")
      return `(($v) => ($v < 0n ? $fsh.ar("-", 0n, $v, ${JSON.stringify(t)}, ${this.place(e)}, "negate") : $v))(${args})`;
    return undefined;
  }

  // Notes what a built-in method changes, or that it only reads what it is called on.
  marks(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): void {
    const type = this.typeOf(callee.object);
    const on = this.inside(type);
    if (on === undefined || !this.holds(on!)) return;
    if (!READS.has(callee.name)) this.changesOf(on!);
    else if (
      this.borrows(e.args) &&
      (GIVES.has(callee.name) || !this.shared(this.typeOf(e)))
    )
      this.peek(callee.object);
  }

  // A call of one of JavaScript's own functions, `given` its arguments.
  /** @throws {CompileError} */
  builtin(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    given: string,
  ): string {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member") {
      const text = `${this.expr(callee)}${given}`;
      return this.nulled(e, text);
    }
    const name = callee.name;
    const type = this.typeOf(callee.object);
    const inside = this.inside(type);
    const on = this.kind(inside);
    const own =
      callee.object.kind === "ident" &&
      this.hir(this.current).localOf(callee.object.id) === undefined &&
      (callee.object.name === "Object" || callee.object.name === "Array");
    const text =
      this.helped(e, callee, on, given) ??
      `${dotted(this.either(callee.object))}${memberText(this.memberName(callee), callee.optional || this.chained(callee.object))}${given}`;
    if (name === "fill" || name === "copyWithin") {
      const parts = this.partsOf(this.typeOf(callee.object));
      if (!parts.some((t) => this.shared(t))) return text;
      this.valued = true;
      return `$fsh.apart(${text})`;
    }
    const listed = name === "keys" || name === "values" || name === "entries";
    const all = listed && on === "map" ? `$fsh.listed(${text})` : text;
    if (!GIVES.has(name)) return this.nulled(e, all);
    const from =
      own && e.args.length === 1
        ? this.held(e.args[0]!)
        : (on === "array" || on === "fixed" || on === "map") &&
          this.held(callee.object);
    if (from && this.peeked.has(e.id)) this.sharing.add(e.id);
    if (!from || this.peeked.has(e.id)) return this.nulled(e, all);
    const whole = name === "at" || name === "get" || name.startsWith("find");
    const result = this.typeOf(e) ?? "void";
    const parts = whole ? [result] : this.partsOf(result);
    const copied = this.copy(all, parts);
    return this.nulled(e, copied);
  }

  // A Map's or an array's method that JavaScript lacks, or ends in an error of its own where Fish
  // panics, as a call of a helper that takes the object first.
  /** @throws {CompileError} */
  helped(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    on: string | undefined,
    given: string,
  ): string | undefined {
    const name = callee.name;
    const listed = on === "array" || on === "fixed";
    const folds = name === "reduce" || name === "reduceRight";
    const map =
      name === "update" ||
      name === "getOrInsert" ||
      name === "getOrInsertComputed";
    const listing =
      (name === "keys" || name === "values" || name === "entries") &&
      this.isDict(this.typeOf(callee.object)) &&
      !callee.optional &&
      !this.chained(callee.object);
    if (listing) return `$fsh.ordered(${this.either(callee.object)}).${name}()`;
    const chained = callee.optional || this.chained(callee.object);
    // An f32's text, or an array's of them.
    const writes =
      !chained &&
      (name === "join" || (name === "toString" && e.args.length === 0)) &&
      this.floats(this.typeOf(callee.object));
    const sorts =
      (name === "sort" || name === "toSorted") && e.args.length === 1;
    const built = this.builtIn(this.typeOf(callee.object));
    const toFixed =
      name === "toFixed" && e.args.length === 1 && built === "number";
    const toPrecision =
      name === "toPrecision" && e.args.length === 1 && built === "number";
    const toExponential =
      name === "toExponential" && e.args.length === 1 && built === "number";
    const toRadix =
      name === "toString" &&
      e.args.length === 1 &&
      (built === "number" || built === "bigint");
    const bigAsN =
      !chained &&
      callee.object.kind === "ident" &&
      callee.object.name === "BigInt" &&
      this.hir(this.current).localOf(callee.object.id) === undefined &&
      (name === "asIntN" || name === "asUintN") &&
      e.args.length === 2;
    if (
      !writes &&
      !toFixed &&
      !toPrecision &&
      !toExponential &&
      !toRadix &&
      !bigAsN &&
      !(on === "map" && map) &&
      !(
        listed &&
        (sorts ||
          name === "reserve" ||
          name === "shrinkToFit" ||
          name === "with" ||
          (folds && e.args.length === 1))
      )
    )
      return undefined;
    const object = this.either(callee.object);
    if (writes) return `${this.spelled(callee.object, object)}.${name}${given}`;
    const args = given.slice((given.indexOf("(") + 1) as i64, -1);
    if (name === "shrinkToFit") return `(void ${object})`;
    if (chained && /\b(?:await|yield)\b/.test(args))
      throw this.refused("chainedHelpers", e, [name]);
    const place = this.place(e);
    if (bigAsN) return `$fsh.${name}(${args}, ${place})`;
    const held = chained ? "$fshO" : object;
    const text = toFixed
      ? `$fsh.toFixed(${held}, ${args}, ${place})`
      : toPrecision
        ? `$fsh.toPrecision(${held}, ${args}, ${place})`
        : toExponential
          ? `$fsh.toExponential(${held}, ${args}, ${place})`
          : toRadix
            ? `$fsh.toRadix(${held}, ${args}, ${place}${this.floats(this.typeOf(callee.object)) ? ", true" : ""})`
            : sorts
              ? `$fsh.sorted(${held}${name === "sort" ? "" : ".slice()"}, ${args})`
              : folds
                ? `$fsh.full(${held}, ${place}).${name}(${args})`
                : name === "with" || name === "reserve"
                  ? `$fsh.${name}(${held}, ${args}, ${place})`
                  : `$fsh.${name}(${held}, ${args}${this.checked.tables.entryUpdates.has(e) ? `, ${place}` : ""})`;
    return chained
      ? `(($fshO) => ($fshO == null ? null : ${text}))(${object})`
      : text;
  }

  // The calls only the native runtime can make.
  /** @throws {CompileError} */
  refuseNative(e: Ref<Expr>): void {
    const t: Ref<Tables> = this.checked.tables;
    const at: Span = { start: e.start, end: e.end };
    if (t.jsCalls.has(e) || t.jsStatics.has(e))
      throw this.refused("npmPackages", at);
    if (t.bitCalls.has(e)) throw this.refused("bits", at);
    if (t.floatBits.has(e)) throw this.refused("floatBits", at);
    if (
      t.maths.has(e) &&
      e.kind === "call" &&
      e.callee.kind === "member" &&
      e.callee.name === "fma"
    )
      throw this.refused("native", at, ["Math.fma"]);
    if (t.simdCalls.has(e)) throw this.refused("simd", at);
    if (t.fileCalls.has(e) || t.syncFileCalls.has(e))
      throw this.refused("files", at);
    if (
      t.joinCalls.has(e) ||
      t.abortCalls.has(e) ||
      t.groupCalls.has(e) ||
      t.blockingRuns.has(e)
    )
      throw this.refused("threads", at);
    if (t.inspectCalls.has(e)) throw this.refused("inspect", at);
    if (t.formatCalls.has(e)) throw this.refused("native", at, ["format"]);
    if (t.dbgTexts.has(e)) throw this.refused("dbg", at);
    if (t.sameValues.has(e)) throw this.refused("sameValue", at);
  }

  /** @throws {CompileError} */
  made(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>): string {
    if (this.checked.tables.jsNews.has(e)) throw this.refused("npmPackages", e);
    const target = this.hir(this.current).callOf(e.id);
    const args =
      e.args !== undefined ? this.args(e.args!, this.packs(e, target)) : "";
    if (target !== undefined) {
      const selfType = this.bodyAt(target!).self?.type;
      if (
        selfType !== undefined &&
        this.bodyAt(target!).self?.constructor === true
      ) {
        const never = this.disposes(selfType!, e);
        if (never !== undefined) return never!;
        const name = this.reachClass(selfType!, e);
        this.reach(target!, e);
        this.calls(target!, e);
        const given = this.constructing(target, args);
        return `new ${name}(${given})`;
      }
    }
    const kind = this.kind(this.typeOf(e));
    if (kind === "interior") {
      if (e.callee.kind === "ident" && e.callee.name === "Lock") {
        return `({ _v: ${args}, update(f) { return f(this._v); }, read(f) { return f(this._v); }, get() { return this._v; }, set(v) { this._v = v; } })`;
      }
      if (e.callee.kind === "ident" && e.callee.name === "Atomic") {
        return `({ _v: ${args}, load() { return this._v; }, store(v) { this._v = v; }, add(d) { const p = this._v; this._v += d; return p; }, sub(d) { const p = this._v; this._v -= d; return p; } })`;
      }
      throw this.refused("cells", e);
    }
    if (kind === "shared" || kind === "handle" || kind === "block")
      throw this.refused("cells", e);
    if (kind === "map") {
      const key = this.partsOf(this.typeOf(e))[0]!;
      const from = e.args !== undefined && e.args!.length === 1;
      const given = from ? this.gathered(e.args![0]!) : args;
      if (!this.shared(key)) return `new ${this.expr(e.callee)}(${given})`;
      this.valued = true;
      this.keyed = true;
      return `new $fsh.${this.expr(e.callee)}(${given})`;
    }
    return `new ${this.expr(e.callee)}(${args})`;
  }

  /** @throws {CompileError} */
  unary(this: Mut<this>, e: Ref<Extract<Expr, { kind: "unary" }>>): string {
    if (e.op === "delete") this.writes(e.operand);
    const operand =
      e.op === "typeof" || e.op === "delete"
        ? this.either(e.operand)
        : this.value(e.operand);
    const t = this.integer(this.typeOf(e));
    if (e.op === "+") return operand;
    if (e.op === "-" && t !== undefined) {
      const zero = heldAs(t!) === "big" ? "0n" : "0";
      return `$fsh.ar("-", ${zero}, ${operand}, ${JSON.stringify(t)}, ${this.place(e)}, "negate")`;
    }
    if (e.op === "~" && t !== undefined)
      return `$fsh.not(${operand}, ${JSON.stringify(t)}, ${this.place(e)})`;
    if (e.op === "typeof") {
      const held = this.integer(this.typeOf(e.operand));
      if (held !== undefined && held !== "bigint" && heldAs(held!) === "big")
        return `"number"`;
      const all = this.membersOf(
        this.stripped(this.typeOf(e.operand) ?? "void"),
      );
      if (
        !this.apartFrom.has(e.id) &&
        all.some((m) => this.numbered(m) === 2) &&
        all.some((m) => this.plain(m) === "bigint")
      )
        throw this.refused("bigTypeof", e);
      const stripped = this.stripped(this.typeOf(e.operand) ?? "void");
      const empty =
        this.empties(stripped) ||
        this.checked.tables.typing.isUnknown(stripped)
          ? '$v === null ? "undefined" : '
          : "";
      const wide = this.wide(this.typeOf(e.operand))
        ? 'typeof $v === "bigint" ? "number" : '
        : "";
      if (empty !== "" || wide !== "")
        return `(($v) => (${empty}${wide}typeof $v))(${operand})`;
      return `(typeof ${operand})`;
    }
    if (e.op === "await") return `(await $fsh.go(${operand}))`;
    if (e.op === "void" || e.op === "delete") return `(${e.op} ${operand})`;
    return `(${e.op}${operand})`;
  }

  // A JavaScript target the value goes into, and how to read it again: `x`, `o.f` or `o[i]`.
  /** @throws {CompileError} */
  update(this: Mut<this>, e: Ref<Extract<Expr, { kind: "update" }>>): string {
    const t = this.integer(this.typeOf(e.operand));
    // An element is read through a call, which '++' can't take.
    const single = this.single(e.operand);
    if (t === undefined && (single || unmarked(e.operand).kind === "index"))
      return this.changed(
        e.operand,
        (old: string) =>
          single
            ? `$fsh.f32(${old} ${e.op === "++" ? "+" : "-"} 1)`
            : `${e.op}${old}`,
        !e.prefix,
      );
    if (t === undefined)
      return e.prefix
        ? `(${e.op}${this.target(e.operand)})`
        : `(${this.target(e.operand)}${e.op})`;
    const one = heldAs(t!) === "big" ? "1n" : "1";
    const op = e.op === "++" ? "+" : "-";
    const named = JSON.stringify(t);
    const place = this.place(e);
    const fast = this.release && (t === "i64" || t === "isize");
    const step = (old: string) =>
      fast
        ? `$fsh.${op === "+" ? "sadd" : "ssub"}(${old}, ${one}, ${place})`
        : `$fsh.ar("${op}", ${old}, ${one}, ${named}, ${place})`;
    return this.changed(e.operand, step, !e.prefix);
  }

  // A target changed through `step`, which reads it: an update or a compound assignment. A member
  // or element goes through `$fsh.upd`, so its object and key run once.
  // `jsName` gives no local a name starting with `$fsh`, so these parameters hide none.
  /** @throws {CompileError} */
  changed(
    this: Mut<this>,
    written: Ref<Expr>,
    step: (old: string) => string,
    post: boolean,
  ): string {
    const target = unmarked(written);
    this.writes(target);
    if (this.through(target)) throw this.unassigned(target);
    if (target.kind === "member") {
      const own = this.memberName(target);
      const object = this.expr(target.object);
      // Only code in the class's body can name a private field, so no helper changes one.
      if (own.startsWith("#")) {
        const at = `${object === "this" ? object : "$fshO"}${memberText(own, false)}`;
        const text = post
          ? `(($fshOld) => (${at} = ${step("$fshOld")}, $fshOld))(${at})`
          : `(${at} = ${step(at)})`;
        return object === "this" ? text : `(($fshO) => ${text})(${object})`;
      }
      const keyArg = symbolKeyExpr(own) ?? JSON.stringify(own);
      return `$fsh.upd(${object}, ${keyArg}, ($fshOld) => ${step("$fshOld")}, ${post ? "true" : "false"})`;
    }
    if (target.kind === "index") {
      const held = this.kind(this.typeOf(target.object));
      const [object, index] = this.indexing(target);
      if (held === "array" || held === "fixed")
        return `(($fshO, $fshK) => $fsh.upd($fshO, $fsh.ix($fshO, $fshK, ${this.place(target)}), ($fshOld) => ${step("$fshOld")}, ${post ? "true" : "false"}))(${object}, ${index})`;
      return `$fsh.upd(${object}, ${index}, ($fshOld) => ${step("$fshOld")}, ${post ? "true" : "false"})`;
    }
    const name = this.target(target);
    if (post)
      return `(($fshOld) => (${name} = ${step("$fshOld")}, $fshOld))(${name})`;
    return `(${name} = ${step(name)})`;
  }

  /** @throws {CompileError} */
  binary(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): string {
    const newTarget = this.inst(this.current).newTargets?.get(e);
    if (typeof newTarget === "boolean") return newTarget ? "true" : "false";
    const op = e.op;
    if (op === "===" || op === "!==" || op === "==" || op === "!=")
      return this.equality(e);
    if (op === "instanceof")
      return `(${this.expr(e.left)} instanceof ${this.className(e.right)})`;
    if (op === "in" && this.kind(this.typeOf(e.right)) !== "map") {
      const own = this.checked.tables.ownKeyTests.has(e);
      const answers = this.checked.tables.keyTests.get(e);
      let held = false;
      if (answers !== undefined)
        for (const [t, answer] of answers!)
          if (answer === "both" && this.kind(t) === "object") held = true;
      return `$fsh.has(${this.value(e.left)}, ${this.value(e.right)}, ${own}, ${held})`;
    }
    const t = this.integer(this.typeOf(e));
    const operand = this.integer(this.typeOf(e.left));
    if (op === "??") this.loose.add(e.left.id);
    const left = this.value(e.left);
    if (this.inst(this.current).unrun?.has(e.right) === true) return left;
    const right = this.value(e.right);
    if (t !== undefined && ARITHMETIC.has(op)) {
      if (this.release && (t === "i64" || t === "isize") && op !== "**") {
        const helper =
          op === "+"
            ? "sadd"
            : op === "-"
              ? "ssub"
              : op === "*"
                ? "smul"
                : op === "/"
                  ? "sdiv"
                  : "srem";
        return `$fsh.${helper}(${left}, ${right}, ${this.place(e)})`;
      }
      return `$fsh.ar("${op}", ${left}, ${right}, ${JSON.stringify(t)}, ${this.place(e)})`;
    }
    if (t !== undefined && BITWISE.has(op))
      return `$fsh.bit("${op}", ${left}, ${right}, ${JSON.stringify(t)}, ${this.place(e)})`;
    if (operand !== undefined && SHIFTS.has(op))
      return `$fsh.sh("${op}", ${left}, ${right}, ${JSON.stringify(operand)}, ${this.place(e)})`;
    if (BITWISE.has(op) && this.plain(this.typeOf(e)) === "boolean")
      return `((${left} ${op} ${right}) !== 0)`;
    if (ARITHMETIC.has(op) && this.single(e))
      return `$fsh.f32(${left} ${op} ${right})`;
    if (op === "+")
      return `(${this.spelled(e.left, left)} + ${this.spelled(e.right, right)})`;
    return `(${left} ${op} ${right})`;
  }

  // The classes a name is the program's or std's name of, reached: a generic class's instances are
  // classes of their own.
  /** @throws {CompileError} */
  classesNamed(this: Mut<this>, name: string, at: Ref<Span>): string[] {
    const c = this.classesByName.get(name);
    if (c !== undefined) return [this.reachClass(c!, at)];
    let all: string[] = [];
    for (const of of [...this.classesByName.values()])
      if (this.checked.tables.typing.rec(of).generic?.name === name)
        all.push(this.reachClass(of, at));
    return all;
  }

  // A class named on the right of `instanceof`, by the name it has in the module.
  /** @throws {CompileError} */
  className(this: Mut<this>, e: Ref<Expr>): string {
    if (
      e.kind === "ident" &&
      this.hir(this.current).localOf(e.id) === undefined
    ) {
      const all = this.classesNamed(e.name, e);
      if (all.length > 0)
        return all.length === 1 ? all[0]! : `$fsh.any(${all.join(", ")})`;
    }
    return this.expr(e);
  }

  /** @throws {CompileError} */
  equality(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): string {
    const negated = e.op === "!==" || e.op === "!=";
    if (
      e.right.kind === "string" &&
      e.right.value !== "number" &&
      e.right.value !== "bigint"
    )
      this.apartFrom.add(e.left.id);
    const empty = (x: Ref<Expr>) =>
      x.kind === "null" || this.isUndefined(x) || this.typeOf(x) === "null";
    if (empty(e.left) || empty(e.right))
      return `(${this.either(e.left)} ${negated ? "!=" : "=="} ${this.either(e.right)})`;
    if (this.variant(e.left) || this.variant(e.right))
      throw this.refused("compoundComparisons", e);
    const lInt = this.integer(this.typeOf(e.left));
    const rInt = this.integer(this.typeOf(e.right));
    if (
      lInt !== undefined &&
      rInt !== undefined &&
      heldAs(lInt!) !== heldAs(rInt!)
    ) {
      const left = this.expr(e.left);
      const right = this.expr(e.right);
      const a = heldAs(lInt!) === "big" ? left : `BigInt(${left})`;
      const b = heldAs(rInt!) === "big" ? right : `BigInt(${right})`;
      return `(${a} ${negated ? "!==" : "==="} ${b})`;
    }
    const lt = this.typeOf(e.left);
    const rt = this.typeOf(e.right);
    const mixedNumBig =
      (this.hasBigInt(lt) && this.hasNumber(rt)) ||
      (this.hasBigInt(rt) && this.hasNumber(lt));
    const floats = floatEquality(this.checked.tables, e);
    if (
      floats !== "eq" ||
      this.compound(lt) ||
      this.compound(rt) ||
      mixedNumBig
    ) {
      this.valued = true;
      const types = [lt, rt];
      const by = this.fields(types[0]!, types[1]!, []);
      const rest =
        by !== "0"
          ? `, "${floats}", ${by}`
          : floats !== "eq"
            ? `, "${floats}"`
            : "";
      return `${negated ? "!" : ""}$fsh.equal(${this.expr(e.left)}, ${this.expr(e.right)}${rest})`;
    }
    return `(${this.expr(e.left)} ${negated ? "!==" : "==="} ${this.expr(e.right)})`;
  }

  // Normalizes JS number-held integers to BigInt in a switch that mixes BigInt and number cases.
  normalizeSwitch(expr: string, t: Type | undefined): string {
    const intT = this.integer(t);
    if (intT !== undefined)
      return heldAs(intT!) === "big" ? expr : `BigInt(${expr})`;
    if (!this.hasNumber(t)) return expr;
    return `(($fshV) => (typeof $fshV === "number" && Number.isInteger($fshV) ? BigInt($fshV) : $fshV))(${expr})`;
  }

  // Whether a type (or any member of a union) may be represented as a JS BigInt.
  hasBigInt(t: Type | undefined): boolean {
    const p = this.plain(t);
    if (p === undefined) return false;
    return this.membersOf(p!).some((m) => {
      const pm = this.plain(m);
      if (pm === undefined) return false;
      const v = pm!;
      return (
        v === "bigint" ||
        this.checked.tables.typing.isUnknown(v) ||
        (isInteger(v) && heldAs(v) === "big")
      );
    });
  }

  // Whether a type (or any member of a union) may be represented as a JS number.
  hasNumber(t: Type | undefined): boolean {
    const p = this.plain(t);
    if (p === undefined) return false;
    return this.membersOf(p!).some((m) => {
      const pm = this.plain(m);
      if (pm === undefined) return false;
      const v = pm!;
      return (
        isFloat(v) ||
        this.checked.tables.typing.isUnknown(v) ||
        (isInteger(v) && heldAs(v) === "number")
      );
    });
  }

  // Whether a value of the type may be an object, an array or an instance, which Fish compares by
  // what it holds and JavaScript by identity.
  compound(t: Type | undefined): boolean {
    const p = this.plain(t);
    return (
      p !== undefined &&
      this.membersOf(p!).some((m) => this.holds(this.plain(m)!))
    );
  }

  // Whether a value may be an enum's member holding data.
  variant(e: Ref<Expr>): boolean {
    const p = this.plain(this.typeOf(e));
    return (
      p !== undefined &&
      this.membersOf(p!).some((m) => this.kind(m) === "variant")
    );
  }

  // The one object, array or instance type a value of the type may be.
  only(t: Type | undefined): Type | undefined {
    const p = this.plain(t);
    if (p === undefined) return undefined;
    const held = this.membersOf(p!).filter((m) => this.holds(this.plain(m)!));
    return held.length === 1 ? this.plain(held[0]!) : undefined;
  }

  // The fields a comparison of two types reads, as a value written with a wider type holds more: an
  // object of them, an array of its elements', `1` for those of the whole again, `2` where the types
  // have no value in common, or `0` for any the values have.
  /** @throws {CompileError} */
  fields(
    this: Mut<this>,
    t: Type | undefined,
    u: Type | undefined,
    within: Type[],
  ): string {
    const a = this.only(t);
    const b = this.only(u);
    if (a === undefined || b === undefined) return "0";
    // ponytail: only a type holding itself is followed all the way down, not two holding each other.
    if (within.length > 0 && within[0]! === a) return "1";
    if (this.tuple(a!) !== undefined || within.includes(a!)) return "0";
    const kind = this.kind(a);
    const inner = [...within, a!];
    if (kind !== this.kind(b)) return "0";
    if (kind === "array" || kind === "fixed") {
      const x = this.partsOf(a)[0]!;
      const y = this.partsOf(b)[0]!;
      const by = this.fields(x, y, inner);
      return by === "0" ? "0" : `[${by}]`;
    }
    if (kind !== "object") return "0";
    const [left, right] = [this.fieldsOf(a!), this.fieldsOf(b!)];
    let out: string[] = [];
    // A field one type lacks isn't read where the other type fits it, or where it must be there, and
    // is compared as empty where it may be.
    const typing: Mut<Typing> = this.checked.tables.typing;
    const fits = typing.fits(a!, b!) || typing.fits(b!, a!);
    let [more, others] = [false, false];
    for (const [name, x] of left) {
      let y: Type | undefined = undefined;
      for (const [other, type] of right) if (other === name) y = type;
      if (y === undefined && (fits || !this.empties(x))) more = true;
      else
        out.push(`${this.key(name)}: ${this.fields(x, y ?? x, inner.slice())}`);
    }
    for (const [name, y] of right)
      if (!left.some((f) => f[0] === name)) {
        if (!fits && this.empties(y)) out.push(`${this.key(name)}: 0`);
        else others = true;
      }
    return more && others && !fits ? "2" : `{ ${out.join(", ")} }`;
  }

  fieldsOf(t: Type): [string, Type][] {
    const r = this.checked.tables.typing.recOf(t);
    if (r === undefined || r.kind !== "object") return [];
    return r.fields.map((f): [string, Type] => [f.name, f.type]);
  }

  // Whether a target is a mutable reference written through, rather than pointed elsewhere.
  through(target: Ref<Expr>): boolean {
    return (
      this.lent(this.typeOf(target)) &&
      this.hir(this.current).coercionOf(target.id) !== undefined
    );
  }

  // The refusal of an assignment to what a borrow points to.
  unassigned(target: Ref<Expr>): CompileError {
    const span = { start: target.start, end: target.end };
    return this.byValue(this.typeOf(target)!)
      ? this.refused("mutableScalarBorrows", span)
      : this.refused("borrowAssignments", span);
  }

  /** @throws {CompileError} */
  assign(this: Mut<this>, e: Ref<Extract<Expr, { kind: "assign" }>>): string {
    const target = unmarked(e.target);
    if (this.through(target)) {
      const type = this.plain(this.typeOf(target))!;
      if (e.op !== "=" || !this.holds(type)) throw this.unassigned(target);
      this.changesAll(type);
      this.valued = true;
      return `$fsh.become(${this.expr(target)}, ${this.value(e.value)})`;
    }
    const op = e.op;
    const t = this.integer(this.typeOf(target));
    if (
      op !== "=" &&
      op !== "&&=" &&
      op !== "||=" &&
      op !== "??=" &&
      t !== undefined
    ) {
      const bare = op.slice(0, -1);
      const value = this.value(e.value);
      const place = this.place(e);
      const named = JSON.stringify(t);
      const fast =
        this.release &&
        (t === "i64" || t === "isize") &&
        ARITHMETIC.has(bare) &&
        bare !== "**"
          ? bare === "+"
            ? "sadd"
            : bare === "-"
              ? "ssub"
              : bare === "*"
                ? "smul"
                : bare === "/"
                  ? "sdiv"
                  : "srem"
          : undefined;
      const helper = ARITHMETIC.has(bare)
        ? "ar"
        : BITWISE.has(bare)
          ? "bit"
          : "sh";
      return this.changed(
        target,
        (old: string) =>
          fast !== undefined
            ? `$fsh.${fast}(${old}, ${value}, ${place})`
            : `$fsh.${helper}("${bare}", ${old}, ${value}, ${named}, ${place})`,
        false,
      );
    }
    if (this.single(target) && ARITHMETIC.has(op.slice(0, -1))) {
      const value = this.value(e.value);
      return this.changed(
        target,
        (old: string) => `$fsh.f32(${old} ${op.slice(0, -1)} ${value})`,
        false,
      );
    }
    let left: string;
    if (
      op === "??=" &&
      (target.kind === "index" || target.kind === "member") &&
      !target.optional &&
      this.kind(this.typeOf(target.object)) === "map"
    ) {
      const obj = this.expr(target.object);
      const key =
        target.kind === "index"
          ? this.value(target.index)
          : JSON.stringify(target.name);
      const val = this.value(e.value);
      return `(($fshM, $fshK) => { let $fshV = $fshM.get($fshK); if ($fshV == null) { $fshV = ${val}; $fshM.set($fshK, $fshV); } return $fshV; })(${obj}, ${key})`;
    }
    if (target.kind === "index") {
      this.writes(target);
      const held = this.kind(this.typeOf(target.object));
      const [object, index] = this.indexing(target);
      if (held === "array" || held === "fixed") {
        const place = this.place(target);
        // The value runs outside any function made here, where an `await` in it may pause.
        if (op === "=")
          return `$fsh.put(${object}, ${index}, ${this.value(e.value)}, ${place})`;
        const given = this.value(e.value);
        return `(($fshO, $fshK) => ($fshO[$fsh.ix($fshO, $fshK, ${place})] ${op} ${op === "+=" ? this.spelled(e.value, given) : given}))(${object}, ${index})`;
      }
      left = `${object}[${index}]`;
    } else {
      const t =
        target.kind === "member"
          ? this.tuple(this.typeOf(target.object))
          : undefined;
      const may = t !== undefined ? this.optionals(t!) : undefined;
      if (may !== undefined && target.kind === "member" && op === "=") {
        this.writes(target);
        return `$fsh.set(${this.expr(target.object)}, ${target.name}, ${this.value(e.value)}, ${may[0]}, ${may[1]})`;
      }
      left = this.target(target);
    }
    let value = this.value(e.value);
    if (op === "+=" && !this.single(target))
      value = this.spelled(e.value, value);
    // A field left out is `undefined`, as JSON and printing leave that out and write `null`.
    if (target.kind === "member" && op === "=") {
      const object = this.typeOf(target.object);
      const held = this.inside(object);
      if (this.kind(held) === "object" && this.isUndefined(e.value))
        value = "undefined";
      else if (
        this.empties(this.typeOf(e.value)) &&
        this.leavesOut(object, target.name)
      )
        value = `(${value} ?? undefined)`;
    }
    return `(${left} ${op} ${value})`;
  }

  // The `.d.ts` for the exports, and each class or recursive type they name without exporting it.
  /** @throws {CompileError} */
  declarations(exports: Ref<Map<string, ExportNode>>): string {
    let out: Declared = {
      names: new Map<string, string>(),
      taken: new Set<string>(),
      queue: [],
    };
    this.nameExports(exports, "", out);
    let lines = this.declared(exports, "", out);
    let apart: string[] = [];
    for (let i: usize = 0; i < out.queue.length; i++) {
      const t = out.queue[i]!;
      const name = out.names.get(typeKey(t))!;
      const r = this.checked.tables.typing.recOf(t);
      if (r?.kind === "class")
        apart.push(
          ...this.declaredClass(name, "declare ", t as ClassType, false, out),
        );
      else apart.push(`type ${name} = ${this.tsType(t, out, true)};`);
    }
    // Without a list of its own, a declaration file exports all it declares.
    if (
      lines.length === 0 ||
      (apart.length > 0 && !lines.some((l) => l.startsWith("export {")))
    )
      lines.push("export {};");
    return `${[...apart, ...lines].join("\n")}\n`;
  }

  // Names the classes and types exported, as the declarations say them.
  nameExports(
    tree: Ref<Map<string, ExportNode>>,
    path: string,
    out: Mut<Declared>,
  ): void {
    for (const [name, node] of tree) {
      const shown = `${path}${declarable(name)}`;
      out.taken.add(shown);
      const v: Ref<ModuleValue | undefined> = node.value;
      if (v === undefined) this.nameExports(node.inner, `${shown}.`, out);
      else if (v.kind === "class" || v.kind === "type") {
        const key = typeKey(v.type);
        const held = this.checked.tables.typing.recOf(v.type)?.kind;
        const named =
          held === "class" ? v.kind === "class" : typeof v.type !== "string";
        if (named && !out.names.has(key)) out.names.set(key, shown);
      }
    }
  }

  // The name a declaration gives a class or recursive type no export does.
  dtsName(t: Type, wanted: string, out: Mut<Declared>): string {
    const known = out.names.get(typeKey(t));
    if (known !== undefined) return known;
    let name = declarable(wanted.replace(/[^\w$]/g, "_"));
    while (out.taken.has(name)) name = `${name}$`;
    out.taken.add(name);
    out.names.set(typeKey(t), name);
    out.queue.push(t);
    return name;
  }

  /** @throws {CompileError} */
  declared(
    tree: Ref<Map<string, ExportNode>>,
    path: string,
    out: Mut<Declared>,
  ): string[] {
    let lines: string[] = [];
    let renamed: string[] = [];
    for (const [name, node] of tree) {
      const own = declarable(name);
      const word = own === name ? "export " : "";
      const start = `${word}${path === "" ? "declare " : ""}`;
      if (own !== name)
        renamed.push(
          `${own} as ${IDENTIFIER.test(name) ? name : JSON.stringify(name)}`,
        );
      const v: Ref<ModuleValue | undefined> = node.value;
      if (v === undefined) {
        lines.push(`${start}namespace ${own} {`);
        for (const l of this.declared(node.inner, `${path}${own}.`, out))
          lines.push(`  ${l}`);
        lines.push("}");
        continue;
      }
      switch (v.kind) {
        case "function":
          for (const id of v.signatures.length > 0 ? v.signatures : [v.id])
            lines.push(`${start}function ${own}${this.signature(id, out)};`);
          break;
        case "const":
          lines.push(
            `${start}const ${own}: ${this.tsType(this.inst(v.id).returns, out)};`,
          );
          break;
        case "enum":
          lines.push(
            `${start}enum ${own} { ${v.members.map(([m, t]) => `${memberKey(m)} = ${this.literal(t)!}`).join(", ")} }`,
          );
          break;
        case "class": {
          const first = out.names.get(typeKey(v.type))!;
          if (first === `${path}${own}`)
            lines.push(...this.declaredClass(own, start, v.type, true, out));
          else lines.push(`${start}const ${own}: typeof ${first};`);
          break;
        }
        case "type":
          lines.push(`${word}type ${own} = ${this.tsType(v.type, out, true)};`);
          break;
      }
    }
    if (renamed.length > 0) lines.push(`export { ${renamed.join(", ")} };`);
    return lines;
  }

  // A function's parameters and result.
  signature(id: InstanceId, out: Mut<Declared>, constructs = false): string {
    let params: string[] = [];
    const count = this.bodyAt(id).params.length;
    let taken = new Set<string>();
    for (let i: usize = 0; i < count; i++) {
      const p: Ref<Param> = this.bodyAt(id).params[i]!;
      const rest = p.rest;
      const optional = p.optional || this.checked.tables.defaulted.has(p);
      const local = this.hir(id).localOf(p.id);
      const held =
        local !== undefined
          ? this.checked.tables.arenas.localOf(local!)
          : undefined;
      // A parameter with a default is held under a name of its own until it is known to be given.
      const written = (held?.name ?? "").replace(/ given$/, "");
      const usable =
        IDENTIFIER.test(written) &&
        !RESERVED.has(written) &&
        !taken.has(written);
      const shown = usable ? written : `arg${i}`;
      taken.add(shown);
      const type = held !== undefined ? this.tsType(held!.type, out) : "never";
      params.push(
        `${rest ? "..." : ""}${shown}${optional && !rest ? "?" : ""}: ${type}`,
      );
    }
    if (constructs) return `(${params.join(", ")})`;
    const returns = this.inst(id).returns;
    const shown = this.tsType(returns, out);
    const held = this.kind(returns);
    const result =
      this.bodyAt(id).async === true &&
      held !== "future" &&
      held !== "generator"
        ? `Promise<${shown}>`
        : shown;
    return `(${params.join(", ")}): ${result}`;
  }

  // A class by its public fields, and, where an export gives it, the members JavaScript may call.
  declaredClass(
    name: string,
    start: string,
    c: ClassType,
    exported: boolean,
    out: Mut<Declared>,
  ): string[] {
    const r = this.checked.tables.typing.rec(c);
    const base = r.base;
    const own = this.members.get(idOf(c)) ?? [];
    const members: InstanceId[] = [...own].filter((id) =>
      this.checked.tables.exportedMembers.has(id),
    );
    let inherited = new Set<string>();
    if (base !== undefined) {
      const above = this.checked.tables.typing.rec(base!);
      for (const f of above.fields) inherited.add(f.name);
    }
    const over =
      base !== undefined ? ` extends ${this.tsType(base!, out)}` : "";
    let lines: string[] = [`${start}class ${name}${over} {`];
    for (const f of r.fields)
      if (
        !f.name.startsWith("#") &&
        !inherited.has(f.name) &&
        (f.access === undefined || f.access === "public")
      )
        lines.push(`  ${this.tsField(f, out)};`);
    for (const x of this.checked.tables.exportedStatics) {
      if (idOf(x.owner) !== idOf(c)) continue;
      const shown = memberKey(x.name);
      if (x.of === "const")
        lines.push(
          `  static readonly ${shown}: ${this.tsType(this.inst(x.id).returns, out)};`,
        );
      else if (x.of !== "function" || !x.overloaded)
        lines.push(
          `  static ${this.memberText(x.of, shown, this.signature(x.id, out))};`,
        );
    }
    const made = exported ? this.exportedConstructor(c) : undefined;
    // A class extending this one is declared too, which a private constructor would refuse.
    if (made === undefined)
      lines.push(
        `  ${members.length > 0 ? "protected" : "private"} constructor();`,
      );
    else {
      const several = [...(this.bodyAt(made!).overloads ?? [])];
      const ids = own.filter((id) => several.includes(this.inst(id).body));
      for (const id of ids.length > 0 ? ids : [made!])
        lines.push(`  constructor${this.signature(id, out, true)};`);
    }
    for (const id of members) {
      const m = memberOf(this.bodyAt(id).name);
      if (
        m === undefined ||
        this.bodyAt(id).self?.constructor === true ||
        (this.bodyAt(id).overloads ?? []).length > 0 ||
        m.name.startsWith("__")
      )
        continue;
      const shown = memberKey(m.name.replace(/ overload \d+$/, ""));
      lines.push(
        `  ${this.memberText(m.accessor ?? "function", shown, this.signature(id, out))};`,
      );
    }
    lines.push("}");
    return lines;
  }

  // A method's or accessor's declaration, of which TypeScript's setters give no result.
  memberText(
    of: ExportedStatic["of"],
    name: string,
    signature: string,
  ): string {
    if (of === "function") return `${name}${signature}`;
    return `${of} ${name}${of === "set" ? signature.slice(0, signature.lastIndexOf("): ") + 1) : signature}`;
  }

  // A field as a type writes it: one that may be empty may be left out, as reading it gives the same.
  tsField(f: Ref<Field>, out: Mut<Declared>): string {
    const r = this.checked.tables.typing.recOf(f.type);
    const empty =
      r !== undefined && r.kind === "union" && r.members.includes("null");
    return `${memberKey(f.name)}${empty ? "?" : ""}: ${this.tsType(f.type, out)}`;
  }

  // How TypeScript names a type a declaration gives: sized numbers as `number`, or `bigint` for
  // those held as BigInts, and the rest structurally, save a class, and a type that is exported or
  // holds itself, which are named. `whole`: the type itself, though it has a name.
  tsType(t: Type, out: Mut<Declared>, whole = false): string {
    const typing: Ref<Typing> = this.checked.tables.typing;
    const written = typing.recOf(t);
    if (written !== undefined) {
      if (written.kind === "ref") return this.tsType(written.to, out, whole);
      if (!whole && out.names.has(typeKey(t)))
        return out.names.get(typeKey(t))!;
      if (written.kind === "recursive")
        return typing.recOf(written.of)?.kind === "class"
          ? this.tsType(written.of, out)
          : this.dtsName(written.of, written.name, out);
      const itself = typing.recOf(typing.tiedBy(t) ?? "never");
      if (!whole && itself?.kind === "recursive")
        return this.dtsName(t, itself.name, out);
      if (typing.isUnknown(t)) return "unknown";
      if (written.kind === "brand") return this.tsType(written.base, out);
      if (written.kind === "literal" && written.owner === undefined)
        return this.literal(t)!;
      if (
        written.kind === "union" &&
        this.plain(t) !== "boolean" &&
        written.members.every((m) => {
          const l = typing.recOf(m);
          return l?.kind === "literal" && l.owner === undefined;
        })
      )
        return written.members.map((m) => this.literal(m)!).join(" | ");
    }
    const p = this.plain(t) ?? "never";
    if (typeof p === "string") {
      if (isFloat(p)) return "number";
      if (p === "bigint") return "bigint";
      if (isInteger(p)) return heldAs(p) === "big" ? "bigint" : "number";
      return p;
    }
    const r = typing.rec(p);
    switch (r.kind) {
      case "array":
      case "fixed":
        return `${this.wrapped(this.tsType(r.element, out))}[]`;
      case "object": {
        if (r.tuple === true) {
          const tuple = p as ObjectType;
          const elements = typing.elementsOf(tuple);
          const required = r.required ?? elements.length;
          let parts: string[] = [];
          for (const [i, x] of elements.entries()) {
            const text = this.tsType(x, out);
            parts.push(
              (i as usize) < required ? text : `${this.wrapped(text)}?`,
            );
          }
          if (r.rest !== undefined)
            parts.push(`...${this.wrapped(this.tsType(r.rest!, out))}[]`);
          for (const x of typing.tailOf(tuple)) parts.push(this.tsType(x, out));
          return `[${parts.join(", ")}]`;
        }
        const parts = r.fields.map((f) => this.tsField(f, out));
        return `{ ${parts.join("; ")} }`;
      }
      case "union": {
        let parts: string[] = [];
        for (const m of r.members) {
          const text = m === "null" ? "null | undefined" : this.tsType(m, out);
          if (!parts.includes(text)) parts.push(text);
        }
        return parts.join(" | ");
      }
      case "map":
        return r.set
          ? `Set<${this.tsType(r.key, out)}>`
          : `Map<${this.tsType(r.key, out)}, ${this.tsType(r.value, out)}>`;
      case "class":
        return this.dtsName(p, this.classNames.get(idOf(p)) ?? r.name, out);
      case "closure":
      case "function":
        return this.tsFunction(r.params, r.returns, r.rest === true, out);
      case "dyn": {
        const promised = typing.promiseElement(r.of);
        if (promised !== undefined)
          return `Promise<${this.tsType(promised!, out)}>`;
        const face = typing.rec(r.of);
        if (face.methods.length === 1 && face.methods[0]!.name === "call") {
          const call: Ref<Method> = face.methods[0]!;
          return this.tsFunction(
            call.params,
            call.returns,
            call.rest === true,
            out,
          );
        }
        return this.tsType(r.of, out);
      }
      case "interface": {
        const promised = typing.promiseElement(p);
        if (promised !== undefined)
          return `Promise<${this.tsType(promised!, out)}>`;
        let parts = r.fields.map((f) => this.tsField(f, out));
        for (const m of r.methods) {
          const text = this.tsFunction(
            m.params,
            m.returns,
            m.rest === true,
            out,
          );
          parts.push(`${memberKey(m.name)}: ${text}`);
        }
        return `{ ${parts.join("; ")} }`;
      }
      case "future":
        return `Promise<${this.tsType(r.gives, out)}>`;
      case "generator": {
        const ends =
          r.returns !== undefined ? this.tsType(r.returns!, out) : "void";
        const sent =
          r.sends !== undefined ? this.tsType(r.sends!, out) : "unknown";
        return `${r.async === true ? "Async" : ""}Generator<${this.tsType(r.yields, out)}, ${ends}, ${sent}>`;
      }
      default:
        return "unknown";
    }
  }

  tsFunction(
    params: Ref<Type[]>,
    returns: Type,
    rest: boolean,
    out: Mut<Declared>,
  ): string {
    let parts: string[] = [];
    for (let i: usize = 0; i < params.length; i++) {
      const spread = rest && i + 1 === params.length;
      parts.push(
        `${spread ? "..." : ""}arg${i}: ${this.tsType(params[i]!, out)}`,
      );
    }
    return `((${parts.join(", ")}) => ${this.tsType(returns, out)})`;
  }

  wrapped(text: string): string {
    return text.includes(" ") ? `(${text})` : text;
  }
}
