import { readFileSync, realpathSync } from "std:fs";
import { availableParallelism } from "std:os";
import { spawn, type ChildProcess } from "std:child_process";
import { dirname, join, relative } from "std:path";
import {
  emptySimCacheStats,
  hashBinary,
  hashSnapshotDir,
  hasPendingSnapshotWrites,
  isSimCacheDisabled,
  isSimCacheEligibleFile,
  readSimTestResult,
  SIM_TEST_CACHE_VERSION,
  simTestKey,
  writeSimTestResult,
  type SimCacheStats,
  type SimTestKeyInput,
  type SimTestResult,
} from "./simtestcache.fsh";
import type { Reporter } from "./coverage.fsh";
import {
  colorizeFailureOutput,
  enrichFailureOutput,
  githubStepSummary,
  shouldColorOutput,
  testReport,
  writeGithubStepSummary,
  type ReportFormat,
  type TestRecord,
  type TestStatus,
} from "./testreport.fsh";
import type { Compilation } from "./compilation.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import type { Target, TestImage } from "./target.fsh";
import { aliasedSpecifier, type PathAlias } from "./manifest.fsh";
import { examplesIn, exampleTest, type Example } from "./docs.fsh";
import {
  resolveSpecifier,
  shiftError,
  specifierOf,
  type Loaded,
  type Module,
} from "./modules.fsh";
import { renameIn } from "./scoping.fsh";
import {
  nextId,
  renumberExpr,
  respanFunc,
  Rewrites,
  shiftSpansStmts,
  type Ids,
} from "./nodes.fsh";
import {
  cloneExpr,
  clonePattern,
  cloneTypeNode,
  rebuiltStmts,
} from "./rebuild.fsh";
import {
  parse,
  parseWithComments,
  type Expr,
  type Func,
  type Param,
  type PropertyName,
  type Span,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";

// Top-level `test("name", () => { ... })` blocks, `test.each(cases)("name", (a, b) => { ... })`
// ones run once per case, and `property("name", (x: T, ...) => { ... })` ones run over inputs
// generated from their parameters' types: left out of a build, lifted into
// functions of their own file for `fishc test` and the language server, and run by a generated
// harness. `beforeAll`, `beforeEach`, `afterEach` and `afterAll` hooks are lifted the same way, and
// run around each test of their file.

type Body = Extract<Expr, { kind: "arrow" | "function" }>;
// `index` is the test's place in the harness's numbering; `module` is the file declaring it, by
// its name and its path.
// A test's `timeout` is the limit its options gave it, in milliseconds, or undefined for the run's.
// `leaks` is whether its end is checked for live allocations, running tasks and open files, which
// its options turn off with `leaks: false`.
// `release` is whether the test must be compiled in release mode even when `fishc test` runs in
// dev mode, turned on with `release: true`.
// A doc example's `expect` holds the stdout lines it must print, when it names any.
// `mark` is `skip` for a `test.skip`, or a test its file's `test.only` leaves out, and `todo` for a
// `test.todo`: such a test is reported, never run.
export type Test = {
  name: string;
  module: { file: string; path: string };
  index: usize;
  line?: usize;
  async: boolean;
  timeout: usize | undefined;
  leaks: boolean;
  release?: boolean;
  expect?: string[];
  mark?: string;
};

function lineAt(src: string, offset: usize): usize {
  const end = Math.min(offset as i64, src.length as i64) as usize;
  let line: usize = 1;
  for (let i: usize = 0; i < end; i++) if (src.charCodeAt(i) === 10) line++;
  return line;
}

// A top-level statement's test: its name, where the name is, whether its body is async, and the
// limit its options give it.
// `names` holds every test the statement declares: one, or one per case of a `test.each`. `mark` is
// `skip`, `only` or `todo` for `test.skip`, `test.only` and `test.todo`.
type Found = {
  name: string;
  names: string[];
  start: usize;
  end: usize;
  async: boolean;
  timeout: usize | undefined;
  leaks: boolean;
  release: boolean;
  property: boolean;
  each: boolean;
  mark?: string;
};

const TODO_SHAPE = `a test still to write is 'test.todo("name")', its name a string literal and nothing else`;

const MARKS = ["skip", "only", "todo"];

const HOOKS = ["beforeAll", "beforeEach", "afterEach", "afterAll"];

// Whether a file imports from "node:test", which names its hooks `before` and `after` and its
// groups `suite` as well as `describe`.
export function hasNodeTest(statements: Ref<Stmt[]>): boolean {
  for (const s of statements)
    if (s.kind === "import" && s.module === "node:test") return true;
  return false;
}

// A file's hook: which of `HOOKS` it is, the function it is lifted into, whether it is async, and
// the group it sits in, as `ungroup` gives it.
type Hook = { kind: string; symbol: string; async: boolean; group: string };

// Which hook a top-level statement is, and whether its body is async, or undefined when it isn't a
// call of one.
/** @throws {CompileError} */
export function hookOf(
  s: Ref<Stmt>,
  nodeTest = false,
): { kind: string; async: boolean } | undefined {
  if (
    s.kind !== "expr" ||
    s.expr.kind !== "call" ||
    s.expr.callee.kind !== "ident"
  )
    return undefined;
  const callee = s.expr.callee.name;
  const kind = HOOKS.includes(callee)
    ? callee
    : nodeTest && callee === "before"
      ? "beforeAll"
      : nodeTest && callee === "after"
        ? "afterAll"
        : undefined;
  if (kind === undefined) return undefined;
  const args: Ref<Expr[]> = s.expr.args;
  if (
    args.length !== 1 ||
    s.expr.typeArgs.length > 0 ||
    s.expr.optional ||
    !bare(args[0]!)
  )
    throw catalogued("E1106", "tests.hookShape", [], s.expr.start, s.expr.end);
  const body: Ref<Expr> = args[0]!;
  return {
    kind,
    async:
      body.kind === "arrow"
        ? body.async
        : body.kind === "function"
          ? body.async
          : false,
  };
}

// The test a top-level statement is, or undefined when it isn't a `test(...)` call.
/** @throws {CompileError} */
export function testOf(s: Ref<Stmt>): Found | undefined {
  // `it` is Jest's other name for `test`.
  if (
    s.kind === "expr" &&
    s.expr.kind === "call" &&
    s.expr.callee.kind === "call" &&
    s.expr.callee.callee.kind === "member" &&
    s.expr.callee.callee.name === "each" &&
    s.expr.callee.callee.object.kind === "ident" &&
    (s.expr.callee.callee.object.name === "test" ||
      s.expr.callee.callee.object.name === "it")
  )
    return eachOf(s);
  if (s.kind !== "expr" || s.expr.kind !== "call") return undefined;
  const callee: Ref<Expr> = s.expr.callee;
  const marked =
    callee.kind === "member" &&
    !callee.optional &&
    callee.object.kind === "ident" &&
    (callee.object.name === "test" || callee.object.name === "it") &&
    MARKS.includes(callee.name);
  if (
    !marked &&
    (callee.kind !== "ident" ||
      (callee.name !== "test" &&
        callee.name !== "it" &&
        callee.name !== "property"))
  )
    return undefined;
  const mark = callee.kind === "member" ? callee.name : undefined;
  const property = callee.kind === "ident" && callee.name === "property";
  const args: Ref<Expr[]> = s.expr.args;
  if (mark === "todo") return todoOf(s);
  const shaped =
    (args.length === 2 || args.length === 3) &&
    s.expr.typeArgs.length === 0 &&
    !s.expr.optional &&
    args[0]!.kind === "string" &&
    (property ? typedParams(args[1]!) : bare(args[1]!));
  if (!shaped)
    throw catalogued(
      "E1106",
      property ? "tests.propertyShape" : "tests.shape",
      [],
      s.expr.start,
      s.expr.end,
    );
  let options: Options = { timeout: undefined, leaks: true, release: false };
  if (args.length === 3) options = optionsOf(args[2]!);
  const name: Ref<Expr> = args[0]!;
  const body: Ref<Expr> = args[1]!;
  if (name.kind !== "string") return undefined;
  // `--list` and the report give each test one line.
  if (/[\n\r]/.test(name.value))
    throw catalogued("E1106", "tests.nameLine", [], name.start, name.end);
  // A property's harness awaits each run, which goes as a task of its own.
  const async =
    property ||
    (body.kind === "arrow"
      ? body.async
      : body.kind === "function"
        ? body.async
        : false);
  return {
    name: name.value,
    names: [name.value],
    start: name.start,
    end: name.end,
    async,
    timeout: options.timeout,
    leaks: options.leaks,
    release: options.release,
    property,
    each: false,
    mark,
  };
}

// A `test.todo("name")` statement's test, which has no body to run.
/** @throws {CompileError} */
function todoOf(s: Ref<Stmt>): Found | undefined {
  if (s.kind !== "expr" || s.expr.kind !== "call") return undefined;
  const args: Ref<Expr[]> = s.expr.args;
  if (args.length !== 1 || s.expr.typeArgs.length > 0 || s.expr.optional)
    throw new CompileError("E1106", TODO_SHAPE, s.expr.start, s.expr.end);
  const name: Ref<Expr> = args[0]!;
  if (name.kind !== "string")
    throw new CompileError("E1106", TODO_SHAPE, s.expr.start, s.expr.end);
  if (/[\n\r]/.test(name.value))
    throw catalogued("E1106", "tests.nameLine", [], name.start, name.end);
  return {
    name: name.value,
    names: [name.value],
    start: name.start,
    end: name.end,
    async: false,
    timeout: undefined,
    leaks: false,
    release: false,
    property: false,
    each: false,
    mark: "todo",
  };
}

// A `test.each(cases)(name, body)` statement's tests, one per case, each named by formatting the
// name with the case's values as Jest does. The names are known while compiling, so `--list` and a
// filter see every case, and so the values a name shows must be literals.
/** @throws {CompileError} */
function eachOf(s: Ref<Stmt>): Found | undefined {
  if (
    s.kind !== "expr" ||
    s.expr.kind !== "call" ||
    s.expr.callee.kind !== "call"
  )
    return undefined;
  const refused = catalogued(
    "E1106",
    "tests.eachShape",
    [],
    s.expr.start,
    s.expr.end,
  );
  const inner: Ref<Expr> = s.expr.callee;
  if (
    inner.kind !== "call" ||
    inner.args.length !== 1 ||
    inner.typeArgs.length > 0 ||
    inner.optional ||
    s.expr.typeArgs.length > 0 ||
    s.expr.optional
  )
    throw refused;
  const args: Ref<Expr[]> = s.expr.args;
  if (args.length !== 2 && args.length !== 3) throw refused;
  const table: Ref<Expr> = inner.args[0]!;
  const name: Ref<Expr> = args[0]!;
  const body: Ref<Expr> = args[1]!;
  if (
    table.kind !== "array" ||
    table.elements.length === 0 ||
    name.kind !== "string"
  )
    throw refused;
  if (body.kind !== "arrow" && body.kind !== "function") throw refused;
  if (body.kind === "function" && body.generator) throw refused;
  if (body.typeParams.length > 0) throw refused;
  for (const p of body.params)
    if (p.rest)
      throw catalogued("E1106", "tests.restParameter", [], p.start, p.end);
  let options: Options = { timeout: undefined, leaks: true, release: false };
  if (args.length === 3) options = optionsOf(args[2]!);
  if (/[\n\r]/.test(name.value))
    throw catalogued("E1106", "tests.nameLine", [], name.start, name.end);
  let names: string[] = [];
  for (let k: usize = 0; k < table.elements.length; k++) {
    const row: Ref<Expr | undefined> = table.elements[k];
    if (row === undefined)
      throw catalogued("E1106", "tests.caseHoles", [], table.start, table.end);
    if (row.kind === "spread")
      throw catalogued("E1106", "tests.caseSpread", [], row.start, row.end);
    let given: usize = 1;
    if (row.kind === "array") {
      for (const e of row.elements)
        if (e === undefined || e.kind === "spread")
          throw catalogued(
            "E1106",
            "tests.caseValuesWritten",
            [],
            row.start,
            row.end,
          );
      given = row.elements.length;
    }
    for (let i: usize = given; i < body.params.length; i++) {
      if (body.params[i]!.default === undefined)
        throw given === 1
          ? catalogued(
              "E1106",
              "tests.caseValue",
              [`${body.params.length}`],
              row.start,
              row.end,
            )
          : catalogued(
              "E1106",
              "tests.caseValues",
              [`${given}`, `${body.params.length}`],
              row.start,
              row.end,
            );
    }
    const named = caseName(name.value, row, k);
    if (named === undefined)
      throw catalogued("E1106", "tests.literalNames", [], row.start, row.end);
    if (names.includes(named!))
      throw catalogued(
        "E1106",
        "tests.sameCaseName",
        [named!],
        name.start,
        name.end,
      );
    names.push(named!);
  }
  return {
    name: names[0]!,
    names,
    start: name.start,
    end: name.end,
    async: body.async,
    timeout: options.timeout,
    leaks: options.leaks,
    release: options.release,
    property: false,
    each: true,
  };
}

// A case's test name: `%s %d %i %f %j %o %O %p` show the case's values in order, `%#` its index,
// `%$` its index from 1 and `%%` a percent, as Jest's `test.each` formats them; for an object case,
// `$key` shows that property. Undefined when a value a name shows isn't a literal.
function caseName(
  template: string,
  row: Ref<Expr>,
  k: usize,
): string | undefined {
  let out = "";
  let next: usize = 0;
  let i: i64 = 0;
  const n = template.length as i64;
  while (i < n) {
    const c = template.charAt(i);
    if (c === "$" && row.kind === "object") {
      let j = i + 1;
      while (j < n && /[A-Za-z0-9_]/.test(template.charAt(j))) j++;
      const key = template.slice(i + 1, j);
      const value = key === "" ? undefined : propertyShown(row, key);
      if (value === undefined && key !== "" && hasProperty(row, key))
        return undefined;
      out += value ?? template.slice(i, j);
      i = j;
      continue;
    }
    if (c !== "%" || i + 1 >= n || row.kind === "object") {
      out += c;
      i++;
      continue;
    }
    const d = template.charAt(i + 1);
    i += 2;
    if (d === "%") out += "%";
    else if (d === "#") out += String(k);
    else if (d === "$") out += String(k + 1);
    else if ("sdifjoOp".includes(d)) {
      const given: usize = row.kind === "array" ? row.elements.length : 1;
      if (next >= given) {
        out += `%${d}`;
        continue;
      }
      const value = valueShown(
        row,
        next,
        d !== "s" && d !== "d" && d !== "i" && d !== "f",
      );
      if (value === undefined) return undefined;
      out += value!;
      next++;
    } else out += `%${d}`;
  }
  return out;
}

// The case's value at `at` as a name shows it: an array case's element, or the case itself.
function valueShown(
  row: Ref<Expr>,
  at: usize,
  quoted: boolean,
): string | undefined {
  if (row.kind !== "array") return shown(row, quoted);
  const e: Ref<Expr | undefined> = row.elements[at];
  if (e === undefined) return undefined;
  return shown(e, quoted);
}

function hasProperty(row: Ref<Expr>, key: string): boolean {
  if (row.kind !== "object") return false;
  for (const p of row.props)
    if (p.kind === "property" && p.key === key) return true;
  return false;
}

// An object case's property, quoted as Jest's pretty-format shows it.
function propertyShown(row: Ref<Expr>, key: string): string | undefined {
  if (row.kind !== "object") return undefined;
  for (const p of row.props)
    if (p.kind === "property" && p.key === key) return shown(p.value, true);
  return undefined;
}

// A literal as a test name shows it, a string quoted when `quoted`; undefined for anything else.
function shown(e: Ref<Expr>, quoted: boolean): string | undefined {
  if (e.kind === "string") return quoted ? JSON.stringify(e.value) : e.value;
  if (e.kind === "template" && e.exprs.length === 0)
    return quoted ? JSON.stringify(e.quasis[0]!) : e.quasis[0]!;
  if (e.kind === "int") return String(e.value);
  if (e.kind === "bigint") return `${String(e.value)}n`;
  if (e.kind === "float") return String(e.value);
  if (e.kind === "bool") return e.value ? "true" : "false";
  if (e.kind === "null") return "null";
  if (
    e.kind === "unary" &&
    e.op === "-" &&
    (e.operand.kind === "int" ||
      e.operand.kind === "float" ||
      e.operand.kind === "bigint")
  ) {
    const v = shown(e.operand, quoted);
    return v === undefined ? undefined : `-${v!}`;
  }
  if (e.kind === "array") {
    let parts: string[] = [];
    for (const x of e.elements) {
      if (x === undefined) return undefined;
      const v = shown(x, true);
      if (v === undefined) return undefined;
      parts.push(v!);
    }
    return `[${parts.join(", ")}]`;
  }
  if (e.kind === "object") {
    let parts: string[] = [];
    for (const p of e.props) {
      if (p.kind !== "property") return undefined;
      const v = shown(p.value, true);
      if (v === undefined) return undefined;
      const key: Ref<PropertyName> = p.key;
      if (typeof key !== "string") return undefined;
      parts.push(`${JSON.stringify(key)}: ${v!}`);
    }
    return `{${parts.join(", ")}}`;
  }
  return undefined;
}

// Whether `e` is an arrow or a function that isn't a generator, each of whose parameters is a
// name with its type written.
function typedParams(e: Ref<Expr>): boolean {
  if (e.kind !== "arrow" && e.kind !== "function") return false;
  if (e.kind === "function" && e.generator) return false;
  if (e.typeParams.length > 0 || e.params.length === 0) return false;
  for (const p of e.params)
    if (
      p.pattern.kind !== "ident" ||
      p.type === undefined ||
      p.rest ||
      p.optional ||
      p.default !== undefined
    )
      return false;
  return true;
}

type Options = {
  timeout: usize | undefined;
  leaks: boolean;
  release: boolean;
};

// What a test's options give it, read while compiling so the harness knows every test's limit and
// checks before running any: `timeout: <ms>`, an integer literal, `leaks: false`, marking a test
// whose end may leave allocations live, tasks running or files open, and `release: true`, marking
// a test that must build in release mode even when `fishc test` runs in dev mode.
/** @throws {CompileError} */
function optionsOf(options: Ref<Expr>): Options {
  const refused = catalogued(
    "E1106",
    "tests.options",
    [],
    options.start,
    options.end,
  );
  if (options.kind !== "object" || options.props.length === 0) throw refused;
  let made: Options = { timeout: undefined, leaks: true, release: false };
  let seen: string[] = [];
  for (const p of options.props) {
    if (p.kind !== "property") throw refused;
    const key =
      p.key === "timeout"
        ? "timeout"
        : p.key === "leaks"
          ? "leaks"
          : p.key === "release"
            ? "release"
            : "";
    if (key === "" || seen.includes(key)) throw refused;
    seen.push(key);
    const value: Ref<Expr> = p.value;
    if (key === "timeout") {
      if (
        value.kind !== "int" ||
        value.value <= 0n ||
        value.value > 86_400_000n
      )
        throw refused;
      made.timeout = (Number(String(value.value)) ?? 0) as usize;
    } else if (key === "leaks") {
      if (value.kind !== "bool") throw refused;
      made.leaks = value.value;
    } else {
      if (value.kind !== "bool") throw refused;
      made.release = value.value;
    }
  }
  return made;
}

// Whether `e` is an arrow or a function that isn't a generator, taking no parameters.
function bare(e: Ref<Expr>): boolean {
  if (e.kind === "arrow")
    return e.params.length === 0 && e.typeParams.length === 0;
  if (e.kind === "function")
    return !e.generator && e.params.length === 0 && e.typeParams.length === 0;
  return false;
}

// Whether a statement is a `describe(...)` (or, in a node:test file, `suite(...)`) group, refused
// when it is malformed or holds anything but tests, hooks and other groups. Its body runs while
// the tests are collected, so it has no statements of its own.
/** @throws {CompileError} */
export function groupOf(s: Ref<Stmt>, nodeTest = false): boolean {
  if (
    s.kind !== "expr" ||
    s.expr.kind !== "call" ||
    s.expr.callee.kind !== "ident" ||
    (s.expr.callee.name !== "describe" &&
      !(nodeTest && s.expr.callee.name === "suite"))
  )
    return false;
  const args: Ref<Expr[]> = s.expr.args;
  if (
    args.length !== 2 ||
    s.expr.typeArgs.length > 0 ||
    s.expr.optional ||
    args[0]!.kind !== "string" ||
    !bare(args[1]!)
  )
    throw catalogued("E1106", "tests.groupShape", [], s.expr.start, s.expr.end);
  const name: Ref<Expr> = args[0]!;
  if (name.kind === "string" && /[\n\r]/.test(name.value))
    throw catalogued("E1106", "tests.groupNameLine", [], name.start, name.end);
  const body: Ref<Expr> = args[1]!;
  if (body.kind === "function") {
    if (body.async)
      throw catalogued(
        "E1106",
        "tests.groupShape",
        [],
        s.expr.start,
        s.expr.end,
      );
    groupMembers(body.body, nodeTest);
  } else if (body.kind === "arrow") {
    if (body.async || !Array.isArray(body.body))
      throw catalogued(
        "E1106",
        "tests.groupShape",
        [],
        s.expr.start,
        s.expr.end,
      );
    groupMembers(body.body, nodeTest);
  }
  return true;
}

/** @throws {CompileError} */
function groupMembers(statements: Ref<Stmt[]>, nodeTest = false): void {
  for (const t of statements) {
    if (
      !groupOf(t, nodeTest) &&
      testOf(t) === undefined &&
      hookOf(t, nodeTest) === undefined
    )
      throw catalogued("E1106", "tests.groupHolds", [], t.start, t.end);
  }
}

// Puts the tests and hooks of each group in a file's statements in its place, each test's name led
// by its groups' names, as Jest's full names are. Gives the group each statement then sits in: ""
// at the top level, and inside groups the place of each in the file, as `0/2/`, so a group's hooks
// reach the statements whose group starts with its own.
/** @throws {CompileError | Error} */
export function ungroup(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  nodeTest = false,
): string[] {
  // Every statement is looked at before any moves, so a refusal leaves the file as it was.
  let grouped = false;
  for (const s of statements) {
    if (groupOf(s, nodeTest)) grouped = true;
    else if (testOf(s) === undefined) hookOf(s, nodeTest);
  }
  let groups: string[] = [];
  if (!grouped) {
    for (const _s of statements) groups.push("");
    return groups;
  }
  let pending: Stmt[] = [];
  while (statements.length > 0) pending.push(statements.pop()!);
  let n: Counted = { next: 0 };
  let rewrites = new Rewrites();
  while (pending.length > 0)
    placed(
      ids,
      rewrites,
      pending.pop()!,
      "",
      "",
      statements,
      groups,
      n,
      nodeTest,
    );
  rebuiltStmts(statements, rewrites);
  return groups;
}

type Counted = { next: usize };

/** @throws {Error} */
function placed(
  ids: Mut<Ids>,
  rewrites: Mut<Rewrites>,
  s: Stmt,
  prefix: string,
  group: string,
  out: Mut<Stmt[]>,
  groups: Mut<string[]>,
  n: Mut<Counted>,
  nodeTest: boolean,
): void {
  if (
    s.kind !== "expr" ||
    s.expr.kind !== "call" ||
    s.expr.callee.kind !== "ident" ||
    (s.expr.callee.name !== "describe" &&
      !(nodeTest && s.expr.callee.name === "suite"))
  ) {
    if (prefix !== "") named(rewrites, s, prefix);
    out.push(s);
    groups.push(group);
    return;
  }
  let call = s.expr;
  const body = call.args.pop();
  const name = call.args.pop();
  if (body === undefined || name === undefined || name.kind !== "string")
    throw new Error(
      "internal error: a group is no longer a call of 'describe'",
    );
  const inner = `${group}${n.next}/`;
  n.next++;
  if (body.kind === "arrow" || body.kind === "function") {
    let members = bodyStatements(ids, body);
    members.reverse();
    while (members.length > 0)
      placed(
        ids,
        rewrites,
        members.pop()!,
        `${prefix}${name.value} `,
        inner,
        out,
        groups,
        n,
        nodeTest,
      );
  }
}

// A test's statement inside groups given its name led by `prefix`, their names, as a replacement
// for the name's string.
function named(rewrites: Mut<Rewrites>, t: Ref<Stmt>, prefix: string): void {
  if (t.kind !== "expr" || t.expr.kind !== "call") return;
  // A parameterized test's name is a template, where a percent sign is written twice.
  const shown =
    t.expr.callee.kind === "call" ? prefix.replaceAll("%", "%%") : prefix;
  const first: Ref<Expr | undefined> = t.expr.args[0];
  if (first !== undefined && first.kind === "string")
    rewrites.replace(first, {
      id: first.id,
      kind: "string",
      value: `${shown}${first.value}`,
      start: first.start,
      end: first.end,
    });
}

// A `// fish-expect-error <code>` comment: the code it names, where it is, and the line after it,
// whose error it expects, as offsets into its file's text.
export type ExpectedError = Span & { code: string; line: Span };

const EXPECT_ERROR = /\/\/[ \t]*fish-expect-error\b([^\n]*)/g;

// The `// fish-expect-error` comments of a file's text, in order. One on the last line expects
// nothing, as no line follows it.
export function expectedErrorsIn(text: string): ExpectedError[] {
  let out: ExpectedError[] = [];
  const comments = lineCommentsIn(text);
  for (const m of text.matchAll(EXPECT_ERROR)) {
    const at = m.index! as i64;
    if (!comments.includes(at as usize)) continue;
    const lineEnd = text.indexOf("\n", at);
    // A comment ending the text has no line after it to expect an error on.
    if (lineEnd < 0 || (lineEnd as usize) + 1 >= text.length) continue;
    const nextEnd = text.indexOf("\n", lineEnd + 1);
    const end: usize = nextEnd < 0 ? text.length : (nextEnd as usize);
    const words = m[1]!.split(/[\s,]+/).filter((n) => n !== "");
    const code = words.length > 0 ? words[0]! : "";
    out.push({
      code,
      start: at as usize,
      end: (at as usize) + m[0]!.length,
      line: { start: (lineEnd as usize) + 1, end },
    });
  }
  return out;
}

// Where each `//` comment of `text` starts, passing over strings, templates and block comments,
// so a `// fish-expect-error` written inside a string expects nothing.
// ponytail: regex literals are read as code, so one holding a quote can hide a later comment.
function lineCommentsIn(text: string): usize[] {
  let out: usize[] = [];
  let resumes: usize[] = [];
  let depth: usize = 0;
  let inTemplate = false;
  let i: usize = 0;
  const n = text.length;
  while (i < n) {
    const c = text.charCodeAt(i);
    const next = i + 1 < n ? text.charCodeAt(i + 1) : 0;
    if (inTemplate) {
      if (c === 92) i += 2;
      else if (c === 96) {
        inTemplate = false;
        i++;
      } else if (c === 36 && next === 123) {
        resumes.push(depth);
        depth++;
        inTemplate = false;
        i += 2;
      } else i++;
    } else if (c === 47 && next === 47) {
      out.push(i);
      const end = text.indexOf("\n", i as i64);
      i = end < 0 ? n : (end as usize);
    } else if (c === 47 && next === 42) {
      const end = text.indexOf("*/", (i + 2) as i64);
      i = end < 0 ? n : (end as usize) + 2;
    } else if (c === 39 || c === 34) {
      i++;
      while (i < n && text.charCodeAt(i) !== c && text.charCodeAt(i) !== 10)
        i += text.charCodeAt(i) === 92 ? 2 : 1;
      i++;
    } else if (c === 96) {
      inTemplate = true;
      i++;
    } else if (c === 123) {
      depth++;
      i++;
    } else if (c === 125) {
      if (depth > 0) depth--;
      if (resumes.length > 0 && resumes[resumes.length - 1]! === depth) {
        resumes.pop();
        inTemplate = true;
      }
      i++;
    } else i++;
  }
  return out;
}

// `text` with the line after each of `expected` but the one at `kept` written as spaces, so the
// rest of the file builds without the errors they expect, its offsets unmoved.
export function withoutExpected(
  text: string,
  expected: Ref<ExpectedError[]>,
  kept: usize | undefined = undefined,
): string {
  let out = "";
  let from: usize = 0;
  for (let i: usize = 0; i < expected.length; i++) {
    const line: Ref<Span> = expected[i]!.line;
    if (i === kept || line.start < from) continue;
    out +=
      text.slice(from as i64, line.start as i64) +
      " ".repeat(line.end - line.start);
    from = line.end;
  }
  return out + text.slice(from as i64);
}

// The names of the tests the file at `path` declares, from its parse alone, so a run can build only
// the files it needs; undefined when it can't be read, doesn't parse or holds a malformed test,
// which its build reports.
export function testNamesIn(path: string): string[] | undefined {
  let ids: Ids = { last: 0 };
  let names: string[] = [];
  try {
    let statements = parse(readFileSync(path, "utf8"), ids);
    const nodeTest = hasNodeTest(statements);
    ungroup(ids, statements, nodeTest);
    for (const s of statements) {
      const found = testOf(s);
      if (found !== undefined) for (const name of found.names) names.push(name);
    }
  } catch (e) {
    return undefined;
  }
  return names;
}

// Whether the tests declared in `path` include dev-mode tests and/or `{ release: true }` tests,
// from its parse alone; undefined when it can't be read, doesn't parse or holds a malformed test.
export function testReleasesIn(
  path: string,
): { hasDev: boolean; hasRelease: boolean } | undefined {
  let ids: Ids = { last: 0 };
  let hasDev = false;
  let hasRelease = false;
  try {
    let statements = parse(readFileSync(path, "utf8"), ids);
    const nodeTest = hasNodeTest(statements);
    ungroup(ids, statements, nodeTest);
    for (const s of statements) {
      const found = testOf(s);
      if (found === undefined || found.mark === "skip" || found.mark === "todo")
        continue;
      if (found.release) hasRelease = true;
      else hasDev = true;
    }
  } catch (_e) {
    return undefined;
  }
  return { hasDev, hasRelease };
}

// Splits `tests` into dev-mode indices and release-mode indices with the distinct files that must
// be built in release mode. When `forcedRelease` is true, everything is already built in release
// mode so no secondary release build is needed.
export function partitionReleaseTests(
  tests: Ref<Test[]>,
  forcedRelease: boolean,
): { devTests: usize[]; releaseTests: usize[]; releaseFiles: string[] } {
  let devTests: usize[] = [];
  let releaseTests: usize[] = [];
  let releaseFiles: string[] = [];
  if (forcedRelease) {
    for (const t of tests) {
      if (t.mark !== undefined) continue;
      releaseTests.push(t.index);
    }
    return { devTests, releaseTests, releaseFiles };
  }
  let seen = new Set<string>();
  for (const t of tests) {
    if (t.mark !== undefined) continue;
    if (t.release === true) {
      releaseTests.push(t.index);
      if (!seen.has(t.module.path)) {
        seen.add(t.module.path);
        releaseFiles.push(t.module.path);
      }
    } else {
      devTests.push(t.index);
    }
  }
  return { devTests, releaseTests, releaseFiles };
}

// Secondary release harness binary and index map for `{ release: true }` tests during a dev run.
export type ReleaseRuns = { binary: string; indices: Map<usize, usize> };

// The names of the tests `src`, the file shown as `file`, declares, from its parse alone as
// `liftTests` names them, doc examples included with `docs`, so nothing is built to list them.
/** @throws {CompileError} */
export function testsListedIn(
  src: string,
  file: string,
  docs: boolean,
): string[] {
  let ids: Ids = { last: 0 };
  const parsed = parseWithComments(src, ids);
  let names: string[] = [];
  for (const s of parsed.program) {
    const found = testOf(s);
    if (found !== undefined) for (const name of found.names) names.push(name);
  }
  if (docs)
    for (const e of examplesIn(src, parsed.comments))
      names.push(`doc example at ${file}:${e.line}`);
  return names;
}

// The files `path` imports or re-exports from by a relative path, or through `aliases`, the
// `[paths]` of the package at `dir`, as real paths: none when it can't be read or doesn't parse, and
// none for an import that names no file.
export function importsIn(
  path: string,
  dir: string = "",
  aliases: PathAlias[] = [],
): string[] {
  let ids: Ids = { last: 0 };
  let statements: Stmt[];
  try {
    statements = parse(readFileSync(path, "utf8"), ids);
  } catch (_e) {
    return [];
  }
  let found: string[] = [];
  for (const s of statements) {
    const written = specifierOf(s);
    if (written === undefined) continue;
    let specifier: string | undefined = written;
    if (!/^\.\.?(\/|$)/.test(written))
      specifier = aliasedSpecifier(dir, aliases, path, written);
    if (specifier === undefined) continue;
    let looked: string[] = [];
    let file: string | undefined = undefined;
    try {
      file = realpathSync(
        resolveSpecifier(
          path,
          specifier!,
          { start: s.start, end: s.end },
          looked,
        ),
      );
    } catch (_e) {}
    if (file !== undefined) found.push(file);
  }
  return found;
}

// Each of `roots` with the files it depends on: itself and every file it imports, directly or
// through others, as real paths, `aliases` being the `[paths]` of the package at `dir`.
/** @throws {IoError} */
export function dependencies(
  roots: Ref<string[]>,
  dir: string = "",
  aliases: PathAlias[] = [],
): Map<string, Set<string>> {
  let imports = new Map<string, string[]>();
  let closures = new Map<string, Set<string>>();
  for (const root of roots) {
    let seen = new Set<string>();
    let pending = [realpathSync(root)];
    while (pending.length > 0) {
      const f = pending.pop()!;
      if (seen.has(f)) continue;
      seen.add(f);
      if (!imports.has(f)) imports.set(f, importsIn(f, dir, aliases.clone()));
      const next = imports.get(f)!;
      for (const g of next) if (!seen.has(g)) pending.push(g);
    }
    closures.set(root, seen);
  }
  return closures;
}

// Leaves every file's tests out, as a build does before checking.
/** @throws {CompileError} */
export function stripTests(loaded: Mut<Loaded>) {
  for (let at: usize = 0; at < loaded.modules.length; at++) {
    const m: Mut<Module> = loaded.modules[at]!;
    const nodeTest = hasNodeTest(m.statements);
    // Every statement is looked at before any moves, so a refusal leaves the file as it was.
    let tests: boolean[] = [];
    for (const s of m.statements)
      tests.push(
        groupOf(s, nodeTest) ||
          testOf(s) !== undefined ||
          hookOf(s, nodeTest) !== undefined,
      );
    if (!tests.includes(true)) continue;
    let kept: Stmt[] = [];
    m.statements.reverse();
    for (let i: usize = 0; m.statements.length > 0; i++) {
      const s = m.statements.pop()!;
      if (!tests[i]!) kept.push(s);
    }
    m.statements = kept;
    m.stripped = true;
  }
}

// The function a test is lifted into. Linking renames a qualified name only up to its first dot, so
// the symbol holds none.
function testSymbol(name: string): string {
  return `test ${JSON.stringify(name).replaceAll(".", "\\u002e")}`;
}

// Turns each test of the files at `paths`, in that order, into a function of its own file,
// `test "name"`, which no program can write. A test's function throws Error, so a body may throw,
// and is async when the body is. Names are unique across the files; a second use of one is refused.
// In a file with hooks, each test is lifted as `test "name" body` and `test "name"` runs it between
// the hooks, async when it or any hook is.
/** @throws {CompileError | Error} */
// With `docs`, each ```fsh example in a file's doc comments is a test too, run in that file.
export function liftTests(
  compilation: Mut<Compilation>,
  modules: Mut<Module[]>,
  paths: Ref<string[]>,
  docs = false,
): Test[] {
  let tests: Test[] = [];
  for (const path of paths) {
    const at = modules.findIndex((m) => m.path === path);
    if (at < 0) continue;
    const module: Mut<Module> = modules[at as usize]!;
    const nodeTest = hasNodeTest(module.statements);
    const groups = ungroup(compilation.ids, module.statements, nodeTest);
    // Each file's tests are named before any statement moves, so a refusal leaves the file as it was.
    // A statement that isn't a test has no symbols; a `test.each` has one per case.
    let symbols: string[][] = [];
    let properties: boolean[] = [];
    let eaches: boolean[] = [];
    let asyncs: boolean[] = [];
    let todos: boolean[] = [];
    // A statement's hook function, or "" when it isn't a hook.
    let hookSymbols: string[] = [];
    let hooks: Hook[] = [];
    // The group of each of the file's tests, in order.
    let testGroups: string[] = [];
    const first = tests.length;
    let g: usize = 0;
    for (const s of module.statements) {
      const group = groups[g]!;
      g++;
      const found = testOf(s);
      const hook = found === undefined ? hookOf(s, nodeTest) : undefined;
      let made: string[] = [];
      properties.push(found !== undefined && found.property);
      eaches.push(found !== undefined && found.each);
      asyncs.push(found !== undefined && found.async);
      todos.push(found !== undefined && found.mark === "todo");
      if (hook !== undefined) {
        const symbol = `hook ${hook.kind} ${hooks.length}`;
        compilation.names.madeUp.set(symbol, `the '${hook.kind}' hook`);
        hooks.push({ kind: hook.kind, symbol, async: hook.async, group });
        hookSymbols.push(symbol);
      } else hookSymbols.push("");
      if (found !== undefined) {
        for (const name of found.names) {
          const twin = tests.find((t) => t.name === name);
          if (twin !== undefined)
            throw catalogued(
              "E1106",
              "tests.sameName",
              [name, twin.module.file],
              found.start,
              found.end,
            );
          const line = lineAt(
            module.src,
            found.start >= module.base ? found.start - module.base : 0,
          );
          tests.push({
            name,
            module: { file: module.file, path: module.path },
            index: tests.length,
            line,
            async: found.async,
            timeout: found.timeout,
            leaks: found.leaks,
            release: found.release,
            mark: found.mark,
          });
          testGroups.push(group);
          const symbol = testSymbol(name);
          compilation.names.madeUp.set(symbol, `the test '${name}'`);
          compilation.names.madeUp.set(`${symbol} body`, `the test '${name}'`);
          made.push(symbol);
        }
      }
      symbols.push(made);
    }
    for (let k = first; k < tests.length; k++) {
      const tested = testGroups[k - first]!;
      for (const h of hooks)
        if (h.async && tested.startsWith(h.group)) tests[k]!.async = true;
    }
    // As Jest and Vitest focus, a file with a `test.only` runs only those; its other tests are skipped.
    let focused = false;
    for (let k = first; k < tests.length; k++)
      if (tests[k]!.mark === "only") focused = true;
    for (let k = first; k < tests.length; k++) {
      const mark = tests[k]!.mark;
      if (mark === "only") tests[k]!.mark = undefined;
      else if (focused && mark === undefined) tests[k]!.mark = "skip";
    }
    const aliases = aliasesOf(module.statements);
    let statements: Stmt[] = [];
    let i: usize = 0;
    while (module.statements.length > 0) {
      const s = module.statements.shift()!;
      const made: Ref<string[]> = symbols[i]!;
      const property = properties[i]!;
      const each = eaches[i]!;
      const hookSymbol = hookSymbols[i]!;
      const innerAsync = asyncs[i]!;
      const todo = todos[i]!;
      const group = groups[i]!;
      i++;
      const span: Span = { start: s.start, end: s.end };
      // The hooks of the test's own group and of each group around it.
      let scoped: Hook[] = [];
      for (const h of hooks)
        if (group.startsWith(h.group))
          scoped.push({
            kind: h.kind,
            symbol: h.symbol,
            async: h.async,
            group: h.group,
          });
      const inner: string[] =
        scoped.length === 0 ? made.clone() : made.map((m) => `${m} body`);
      if (hookSymbol !== "")
        statements.push(liftedTest(compilation.ids, hookSymbol, s));
      else if (made.length === 0) statements.push(s);
      else if (todo)
        statements.push(
          liftedBody(compilation.ids, inner[0]!, false, [], span),
        );
      else if (each) {
        let cases = liftedCases(compilation.ids, inner, s);
        while (cases.length > 0) statements.push(cases.shift()!);
      } else if (property) {
        const symbol = made[0]!;
        const at = tests.findIndex((t) => testSymbol(t.name) === symbol);
        let lifted = liftedProperty(compilation.ids, inner[0]!, s, {
          k: at as usize,
          n: 0,
          src: module.src,
          base: module.base,
          aliases: aliases.clone(),
          out: [],
          seen: new Set<string>(),
        });
        while (lifted.length > 0) statements.push(lifted.shift()!);
      } else statements.push(liftedTest(compilation.ids, inner[0]!, s));
      if (scoped.length > 0)
        for (let k: usize = 0; k < made.length; k++)
          statements.push(
            hookedTest(
              compilation.ids,
              made[k]!,
              inner[k]!,
              innerAsync,
              scoped,
              span,
            ),
          );
    }
    if (docs) {
      const comments = parseWithComments(module.src, compilation.ids).comments;
      for (const e of examplesIn(module.src, comments)) {
        const name = `doc example at ${module.file}:${e.line}`;
        tests.push({
          name,
          module: { file: module.file, path: module.path },
          index: tests.length,
          line: e.line,
          async: e.async,
          timeout: undefined,
          leaks: true,
          expect: e.expect.length > 0 ? e.expect.clone() : undefined,
        });
        const symbol = testSymbol(name);
        compilation.names.madeUp.set(symbol, `the ${name}`);
        const example = exampleStatement(compilation.ids, e, module.base);
        statements.push(liftedTest(compilation.ids, symbol, example));
      }
    }
    module.statements = statements;
  }
  return tests;
}

// The function `symbol` running the test lifted as `inner` between its hooks: each `beforeAll` then
// each `beforeEach`, then the test, then each `afterEach` and each `afterAll`. Before hooks run from
// the outermost group in, after hooks from the innermost out, each group's in declaration order.
// As jest-circus runs them, a before hook that throws skips the rest and the test, every
// after hook runs whatever threw before it, and the first error is thrown again. `await` can't sit
// in a `try` with a `finally`, so each step catches into `failed` instead.
/** @throws {CompileError | Error} */
function hookedTest(
  ids: Mut<Ids>,
  symbol: string,
  inner: string,
  innerAsync: boolean,
  hooks: Ref<Hook[]>,
  at: Ref<Span>,
): Func {
  const async = innerAsync || hooks.some((h) => h.async);
  let names = new Map<string, string>();
  names.set("__body", inner);
  const call = (name: string, awaited: boolean): string =>
    `${awaited ? "await " : ""}${name}();`;
  let before: string[] = [];
  let after: string[] = [];
  let deepest: usize = 0;
  for (const h of hooks)
    if (depthOf(h.group) > deepest) deepest = depthOf(h.group);
  for (const kind of HOOKS) {
    const outward = !kind.startsWith("before");
    for (let d: usize = 0; d <= deepest; d++) {
      const depth = outward ? deepest - d : d;
      for (let k: usize = 0; k < hooks.length; k++) {
        const h: Ref<Hook> = hooks[k]!;
        if (h.kind !== kind || depthOf(h.group) !== depth) continue;
        names.set(`__hook${k}`, h.symbol);
        const line = call(`__hook${k}`, h.async);
        if (!outward) before.push(`    ${line}\n`);
        else
          after.push(
            `  try {\n    ${line}\n  } catch (e) {\n    if (failed === undefined) failed = e;\n  }\n`,
          );
      }
    }
  }
  const text = `${async ? "async " : ""}function __test(): ${async ? "Promise<void>" : "void"} throws Error {
  let failed: Error | undefined = undefined;
  try {
${before.join("")}    ${call("__body", innerAsync)}
  } catch (e) {
    failed = e;
  }
${after.join("")}  if (failed !== undefined) throw failed!;
}
`;
  let parsed = parse(text, ids);
  renameIn(ids, parsed, (name) => names.get(name));
  const made = parsed.shift();
  if (made === undefined || made.kind !== "function")
    throw new Error(
      "internal error: a hooked test's function didn't parse as one",
    );
  return { ...respanFunc(made, at), name: symbol };
}

// How many groups a group, as `ungroup` gives it, sits in.
function depthOf(group: string): usize {
  return group.split("/").length - 1;
}

// A doc example's `test(...)` statement, its code at its offsets in the file at `base`.
/** @throws {CompileError} */
function exampleStatement(ids: Mut<Ids>, e: Ref<Example>, base: usize): Stmt {
  const made = exampleTest(e);
  const by = base - made.before;
  let parsed: Stmt[];
  try {
    parsed = parse(made.text, ids);
  } catch (err) {
    if (err instanceof CompileError) shiftError(err, by);
    throw err;
  }
  shiftSpansStmts(parsed, by);
  // The statement starts in the wrapper, whose offsets are the file loaded before this one's.
  const code = e.padded.slice(0, e.closer as i64).trimStart();
  let statement = parsed.shift()!;
  if (statement.kind === "expr")
    statement.start = base + e.closer - code.length;
  return statement;
}

// The function a test's statement becomes, `testOf` having found it to be one.
/** @throws {CompileError | Error} */
export function liftedTest(ids: Mut<Ids>, name: string, s: Stmt): Func {
  const at: Span = { start: s.start, end: s.end };
  let call = s;
  if (call.kind === "expr" && call.expr.kind === "call") {
    // The body is the second argument, with the options, when there are any, after it.
    if (call.expr.args.length === 3) call.expr.args.pop();
    const body = call.expr.args.pop();
    if (
      body !== undefined &&
      (body.kind === "arrow" || body.kind === "function")
    )
      return lifted(ids, name, body, at);
  }
  throw new Error("internal error: a test is no longer a call of 'test'");
}

/** @throws {CompileError | Error} */
function lifted(ids: Mut<Ids>, name: string, body: Body, at: Ref<Span>): Func {
  const async = body.async;
  const statements = bodyStatements(ids, body);
  return liftedBody(ids, name, async, statements, at);
}

/** @throws {CompileError | Error} */
function liftedBody(
  ids: Mut<Ids>,
  name: string,
  async: boolean,
  statements: Stmt[],
  at: Ref<Span>,
): Func {
  let parsed = parse(
    `${async ? "async " : ""}function f(): ${async ? "Promise<void>" : "void"} throws Error {}`,
    ids,
  );
  const made = parsed.shift();
  if (made === undefined || made.kind !== "function")
    throw new Error("internal error: a test's function didn't parse as one");
  const placed = respanFunc(made, at);
  return { ...placed, id: nextId(ids), name, body: statements };
}

// The functions a `test.each` statement becomes, `testOf` having found it to be one: one per case,
// named by `symbols` in order, each a fresh copy of the body, since node ids key the checker's
// tables, after a `const` binding each parameter to the case's value or its default.
/** @throws {CompileError | Error} */
function liftedCases(ids: Mut<Ids>, symbols: Ref<string[]>, s: Stmt): Func[] {
  const at: Span = { start: s.start, end: s.end };
  if (
    s.kind !== "expr" ||
    s.expr.kind !== "call" ||
    s.expr.callee.kind !== "call"
  )
    throw new Error(
      "internal error: a parameterized test is no longer a call of 'test.each'",
    );
  let call = s.expr;
  if (call.args.length === 3) call.args.pop();
  const body = call.args.pop();
  const table =
    call.callee.kind === "call" ? call.callee.args.pop() : undefined;
  if (
    body === undefined ||
    (body.kind !== "arrow" && body.kind !== "function") ||
    table === undefined ||
    table.kind !== "array"
  )
    throw new Error(
      "internal error: a parameterized test has no body or no cases",
    );
  let rows = table.elements;
  rows.reverse();
  let out: Func[] = [];
  let k: usize = 0;
  while (rows.length > 0) {
    const row = rows.pop()!;
    const fresh = renumberExpr(cloneExpr(body), () => nextId(ids));
    out.push(liftedCase(ids, symbols[k]!, fresh, row, at));
    k++;
  }
  return out;
}

/** @throws {CompileError | Error} */
function liftedCase(
  ids: Mut<Ids>,
  name: string,
  body: Expr,
  row: Expr,
  at: Ref<Span>,
): Func {
  if (body.kind !== "arrow" && body.kind !== "function")
    throw new Error("internal error: a parameterized test has no body");
  let values: Expr[] = [];
  if (row.kind === "array") {
    let elements = row.elements;
    elements.reverse();
    while (elements.length > 0) values.push(elements.pop()!);
  } else values.push(row);
  values.reverse();
  let statements: Stmt[] = [];
  for (const p of body.params) {
    let init: Expr | undefined = values.pop();
    if (init === undefined && p.default !== undefined)
      init = cloneExpr(p.default!);
    const type = p.type === undefined ? undefined : cloneTypeNode(p.type!);
    statements.push({
      id: nextId(ids),
      kind: "let",
      keyword: "const",
      declarations: [
        {
          id: nextId(ids),
          target: clonePattern(p.pattern),
          type,
          init,
          start: p.start,
          end: p.end,
        },
      ],
      start: p.start,
      end: p.end,
    });
  }
  const async = body.async;
  let own = bodyStatements(ids, body);
  while (own.length > 0) statements.push(own.shift()!);
  return liftedBody(ids, name, async, statements, at);
}

// A file's top-level type aliases without type parameters, which a property's parameter may name.
function aliasesOf(statements: Ref<Stmt[]>): Map<string, TypeNode> {
  let out = new Map<string, TypeNode>();
  for (const s of statements) {
    const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (d.kind === "typeAlias" && d.typeParams.length === 0)
      out.set(d.name, d.type.clone());
  }
  return out;
}

// A property's generators are functions of their own: `__propGen<k>_<n>` makes a value of a
// type and `__propShrink<k>_<n>` gives smaller values of it, nearest zero or empty first.
type Generating = {
  k: usize;
  n: usize;
  src: string;
  base: usize;
  aliases: Map<string, TypeNode>;
  out: string[];
  seen: Set<string>;
};

const INTEGERS = new Set<string>([
  "i8",
  "i16",
  "i32",
  "i64",
  "isize",
  "u8",
  "u16",
  "u32",
  "u64",
  "usize",
]);

// The generator and the shrinker for `t`, by their names.
/** @throws {CompileError} */
function generator(
  g: Mut<Generating>,
  t: Ref<TypeNode>,
  depth: usize,
): [string, string] {
  const name = `__propGen${g.k}_${g.n}`;
  const shrink = `__propShrink${g.k}_${g.n}`;
  g.n++;
  const written = g.src.slice(
    (t.start - g.base) as i64,
    (t.end - g.base) as i64,
  );
  const refused = (key: string, args: string[]) =>
    catalogued("E1106", `tests.${key}`, args, t.start, t.end);
  if (depth > 8) throw refused("propertyNested", []);
  let gen: string;
  let shr: string;
  // A number or a boolean is shrunk from a copy, anything else from a borrow.
  let copied = false;
  if (t.kind === "ref" && t.args.length === 0 && INTEGERS.has(t.name)) {
    copied = true;
    gen = `return __propInteger(r, size) as ${t.name};`;
    shr = `let out: ${t.name}[] = [];\n  for (const x of __propShrinkInteger(v as i64)) out.push(x as ${t.name});\n  return out;`;
  } else if (
    t.kind === "ref" &&
    t.args.length === 0 &&
    (t.name === "f64" || t.name === "f32")
  ) {
    copied = true;
    gen = `return __propFloat(r, size) as ${t.name};`;
    shr = `let out: ${t.name}[] = [];\n  for (const x of __propShrinkFloat(v as f64)) out.push(x as ${t.name});\n  return out;`;
  } else if (t.kind === "ref" && t.args.length === 0 && t.name === "boolean") {
    copied = true;
    gen = "return __propBoolean(r);";
    shr = "let out: boolean[] = [];\n  if (v) out.push(false);\n  return out;";
  } else if (t.kind === "ref" && t.args.length === 0 && t.name === "string") {
    gen = "return __propString(r, size);";
    shr = "return __propShrinkString(v);";
  } else if (
    t.kind === "array" ||
    (t.kind === "ref" && t.name === "Array" && t.args.length === 1)
  ) {
    const element: Ref<TypeNode> = t.kind === "array" ? t.element : t.args[0]!;
    const [eg, es] = generator(g, element, depth + 1);
    gen = `const n = __propLength(r, size);\n  let out: ${written} = [];\n  for (let i = 0; i < n; i++) out.push(${eg}(r, size));\n  return out;`;
    shr = `let out: (${written})[] = [];\n  const n = v.length as i64;\n  if (n > 0) out.push([]);\n  if (n > 1) {\n    out.push(v.slice(0, n / 2));\n    out.push(v.slice(n / 2));\n  }\n  for (let i: i64 = 0; i < n && i < 16; i++) {\n    let fewer = v.slice(0, i);\n    for (const x of v.slice(i + 1)) fewer.push(x.clone());\n    out.push(fewer);\n  }\n  for (let i: i64 = 0; i < n && i < 16; i++) {\n    const smaller = ${es}(v[i as usize]);\n    if (smaller.length > 0) {\n      let c = v.clone();\n      c[i as usize] = smaller[0].clone();\n      out.push(c);\n    }\n  }\n  return out;`;
  } else if (t.kind === "tuple") {
    let parts: string[] = [];
    let shrinks: string[] = [];
    let i: usize = 0;
    for (const e of t.elements) {
      if (e.optional || e.rest) throw refused("propertyTuple", []);
      const [eg, es] = generator(g, e.type, depth + 1);
      parts.push(`${eg}(r, size)`);
      shrinks.push(
        `  for (const x of ${es}(v[${i}])) {\n    let c = v.clone();\n    c[${i}] = x.clone();\n    out.push(c);\n  }`,
      );
      i++;
    }
    gen = `return [${parts.join(", ")}];`;
    shr = `let out: (${written})[] = [];\n${shrinks.join("\n")}\n  return out;`;
  } else if (t.kind === "object") {
    let parts: string[] = [];
    let shrinks: string[] = [];
    for (const m of t.members) {
      if (
        m.kind !== "property" ||
        m.type === undefined ||
        m.optional ||
        typeof m.name !== "string"
      )
        throw refused("propertyObject", []);
      const [eg, es] = generator(g, m.type!, depth + 1);
      parts.push(`${m.name}: ${eg}(r, size)`);
      shrinks.push(
        `  for (const x of ${es}(v.${m.name})) {\n    let c = v.clone();\n    c.${m.name} = x.clone();\n    out.push(c);\n  }`,
      );
    }
    gen = `return { ${parts.join(", ")} };`;
    shr = `let out: (${written})[] = [];\n${shrinks.join("\n")}\n  return out;`;
  } else if (
    t.kind === "literal" ||
    (t.kind === "ref" && t.args.length === 0 && t.name === "null")
  ) {
    gen = `return ${written};`;
    shr = `let out: (${written})[] = [];\n  return out;`;
  } else if (t.kind === "union") {
    let arms: string[] = [];
    let nullable = false;
    for (let i: usize = 0; i < t.types.length; i++) {
      const m: Ref<TypeNode> = t.types[i]!;
      if (m.kind === "ref" && m.name === "null") nullable = true;
      const [eg] = generator(g, m, depth + 1);
      arms.push(
        i + 1 === t.types.length
          ? `  return ${eg}(r, size);`
          : `  if (k === ${i}) return ${eg}(r, size);`,
      );
    }
    gen = `const k = __propPick(r, ${t.types.length});\n${arms.join("\n")}`;
    shr = nullable
      ? `let out: (${written})[] = [];\n  if (v !== null) out.push(null);\n  return out;`
      : `let out: (${written})[] = [];\n  return out;`;
  } else if (t.kind === "ref" && t.args.length === 0 && g.aliases.has(t.name)) {
    if (g.seen.has(t.name)) throw refused("propertyRecursive", [t.name]);
    g.seen.add(t.name);
    const aliased = g.aliases.get(t.name)!;
    const [eg, es] = generator(g, aliased, depth + 1);
    g.seen.delete(t.name);
    gen = `return ${eg}(r, size);`;
    shr = `return ${es}(v);`;
  } else throw refused("propertyType", [written]);
  g.out.push(
    `function ${name}(r: Mut<PropRandom>, size: i64): ${written} {\n  ${gen}\n}\n`,
  );
  g.out.push(
    `function ${shrink}(v: ${copied ? written : `Ref<${written}>`}): (${written})[] {\n  ${shr}\n}\n`,
  );
  return [name, shrink];
}

// How many inputs a property is run over before it passes.
const RUNS = 100;
// How many smaller failing inputs a failure is shrunk through, at most.
const SHRINKS = 1000;

// The functions a property's statement becomes: its generators, its body as a task of its own over
// its parameters, a check giving the failure a run ended in, and the test running it over inputs
// growing with each run, then shrinking the first failure and printing it with the seed.
/** @throws {CompileError | Error} */
function liftedProperty(
  ids: Mut<Ids>,
  name: string,
  s: Stmt,
  g: Generating,
): Func[] {
  const at: Span = { start: s.start, end: s.end };
  if (s.kind !== "expr" || s.expr.kind !== "call")
    throw new Error(
      "internal error: a property is no longer a call of 'property'",
    );
  let call = s.expr;
  if (call.args.length === 3) call.args.pop();
  const body = call.args.pop();
  let title = "";
  if (call.args.length > 0) {
    const head: Ref<Expr> = call.args[0]!;
    if (head.kind === "string") title = head.value;
  }
  if (body === undefined || (body.kind !== "arrow" && body.kind !== "function"))
    throw new Error("internal error: a property has no body");
  const params: Param[] = body.params.clone();
  let names: string[] = [];
  let types: string[] = [];
  let gens: string[] = [];
  let shrinks: string[] = [];
  for (const p of params) {
    names.push(p.pattern.kind === "ident" ? p.pattern.name : "");
    types.push(
      g.src.slice(
        (p.type!.start - g.base) as i64,
        (p.type!.end - g.base) as i64,
      ),
    );
    const [gen, shrink] = generator(g, p.type!, 0);
    gens.push(gen);
    shrinks.push(shrink);
  }
  const k = g.k;
  const typed = names.map((n, i) => `${n}: ${types[i as usize]!}`).join(", ");
  const argsOf = (prefix: string) =>
    names.map((_n, i) => `${prefix}${i}.clone()`).join(", ");
  let made: string[] = [...g.out];
  made.push(`async function __propTask${k}(): Promise<void> throws Error {}\n`);
  made.push(
    `async function __propCheck${k}(${typed}): Promise<string | null> {\n  try {\n    await spawn(__propTask${k}(${names.join(", ")})).join();\n    return null;\n  } catch (e) {\n    if (e instanceof TaskPanic) return e.message;\n    return e.message;\n  }\n}\n`,
  );
  let steps: string[] = [];
  for (let i: usize = 0; i < names.length; i++) {
    steps.push(
      `      if (!shrinking) {\n        const c${i} = ${shrinks[i]!}(b${i});\n        for (const x of c${i}) {\n          const again = await __propCheck${k}(${names.map((_n, j) => (j === (i as i64) ? "x.clone()" : `b${j}.clone()`)).join(", ")});\n          if (again !== null) {\n            b${i} = x.clone();\n            why = again!;\n            shrinks++;\n            shrinking = true;\n            break;\n          }\n        }\n      }`,
    );
  }
  const shown = names
    .map((n, i) => `    console.error(${JSON.stringify(`  ${n} =`)}, b${i});\n`)
    .join("");
  made.push(`async function __propRun${k}(): Promise<void> throws Error {
  const seed = __propSeed();
  let r = new PropRandom(seed);
  for (let run: i64 = 0; run < ${RUNS}; run++) {
${gens.map((gen, i) => `    const a${i} = ${gen}(r, run);\n`).join("")}    const failed = await __propCheck${k}(${argsOf("a")});
    if (failed === null) continue;
    let why = failed!;
${names.map((_n, i) => `    let b${i} = a${i};\n`).join("")}    let shrinks = 0;
    let shrinking = true;
    while (shrinking && shrinks < ${SHRINKS}) {
      shrinking = false;
${steps.join("\n")}
    }
    console.error("property " + ${JSON.stringify(JSON.stringify(title))} + " failed on run " + String(run + 1) + ", shrunk " + String(shrinks) + " times; 'fishc test --seed " + String(seed) + "' runs it again:");
${shown}    throw new Error(why);
  }
}
`);
  let own = bodyStatements(ids, body);
  let parsed = parse(made.join("\n"), ids);
  let out: Func[] = [];
  while (parsed.length > 0) {
    const f = parsed.shift()!;
    if (f.kind !== "function")
      throw new Error(
        "internal error: a property's function didn't parse as one",
      );
    let placed = respanFunc(f, at);
    if (placed.name === `__propTask${k}`) {
      // The task is the property's own body over its own parameters, as written.
      placed = { ...placed, params: [...params], body: own.splice(0) };
    }
    if (placed.name === `__propRun${k}`) placed = { ...placed, name };
    out.push(placed);
  }
  return out;
}

// The statements of a test's or a property's body.
function bodyStatements(ids: Mut<Ids>, body: Body): Stmt[] {
  if (body.kind === "function") return body.body;
  if (Array.isArray(body.body)) return body.body;
  const start = body.body.start;
  const end = body.body.end;
  return [{ id: nextId(ids), kind: "expr", expr: body.body, start, end }];
}

// The harness's text before its tests are known: an import of each of the package's files, so
// all of them are loaded, and what its `main` reads the arguments with and exits through. It is
// native Fish whatever the package's edition.
export function harnessImports(dir: string, files: string[]): string {
  return [
    "// @fish-edition native",
    ...files.map((f) => `import ${JSON.stringify(`./${relative(dir, f)}`)};`),
    'import { argv, exit } from "std:process";',
    "",
  ].join("\n");
}

// The harness's `main`. Given `--list`, it prints the test names, one per line, in order; given a
// test's index, it runs that test, which passes when the process exits with 0. A test's function
// is reached as `name-fsh<n>`, the name file n declares, which no program can write.
/** @throws {CompileError} */
export function harnessMain(
  ids: Mut<Ids>,
  tests: Ref<Test[]>,
  modules: Ref<Module[]>,
): Stmt[] {
  const functions = testFunctions(tests, modules);
  const call = (t: Ref<Test>) => `__test${t.index}`;
  const runs = tests.map(
    (t) =>
      `  if (which === "${t.index}") {\n    ${t.async ? "await " : ""}${call(t)}();\n    return;\n  }\n`,
  );
  const text = `async function main(): Promise<void> throws Error {
  const which = argv.length > 2 ? argv[2] : "";
  if (which === "--list") {
${tests.map((t) => `    console.log(${JSON.stringify(t.name)});\n`).join("")}    return;
  }
${runs.join("")}  console.error(\`no test numbered '\${which}'; run one by its index, or list them with --list\`);
  exit(2);
}
`;
  let made = parse(text, ids);
  let named = new Map<string, string>();
  for (const t of tests) named.set(call(t), functions[t.index]!);
  renameIn(ids, made, (name) => named.get(name));
  return made;
}

// The name each of `tests` is linked as, in their order: the name file n declares, as `name-fsh<n>`.
export function testFunctions(
  tests: Ref<Test[]>,
  modules: Ref<Module[]>,
): string[] {
  return tests.map(
    (t) =>
      `${testSymbol(t.name)}-fsh${modules.findIndex((m) => m.path === t.module.path)}`,
  );
}

// Gives the `main` of each file but the first, std's aside, a name no program can write, since
// the harness is the program's `main`; a test or function calling a file's `main` still reaches it.
export function hideMains(
  compilation: Mut<Compilation>,
  modules: Mut<Module[]>,
) {
  compilation.names.madeUp.set("file main", "'main'");
  for (let at: usize = 1; at < modules.length; at++) {
    const m: Mut<Module> = modules[at]!;
    if (m.path.startsWith("std:")) continue;
    renameIn(compilation.ids, m.statements, (name) =>
      name === "main" ? "file main" : undefined,
    );
  }
}

// How long a test may run when neither it nor the run names a limit, in milliseconds.
export const LIMIT: usize = 10_000;

// How a run goes: the limit for a test that names none, how many tests run at once, and whether
// deterministic simulation mode is enabled with its starting seed and seed count.
// `propSeed`, given with `--seed` and no `--sim`, is the seed every property draws its inputs from.
// `docs` runs the examples in doc comments as tests too. With `interpret`, tests are tried in the
// comptime interpreter before their native build, and with `checkUnsafe` too, their `unsafe` code
// run there with every raw pointer checked. With `showOutput`, a passing test's output is shown
// too, each test started natively says how long it ran, and the counts how long the run took. With
// `coverage`, each test's run leaves its counts beside the build, where `profilesOf` says, and the
// run reports them that way. `shard`, from `--shard <index>/<count>`, picks the slice of the test
// files the run builds. `repeat`, from `--repeat <n>`, runs each test that many times, a test
// failing in some runs and passing in others reported as flaky. `failed`, from `--failed`, runs only
// the tests that failed when they last ran, as the package's test cache keeps them. With
// `failOnSkip`, from `--fail-on-skip`, a test that skipped itself fails the run, so a CI job missing
// a tool its tests need can't pass. With `update`, from `--update`, each snapshot a test matches is
// stored as it received it rather than compared. With `bail`, from `--bail`, the run stops at the
// first test reported failing, ending those still running. `shuffle`, from `--shuffle`, is the seed
// the tests' order is drawn from. With `quiet` nothing is printed, as for a mutant's run. `target`,
// from `--target`, is what the tests are built for, and `image` the Docker image they run in when
// this machine can't run them itself. `reporter`, from `--reporter`, writes the run as one JUnit or
// JSON document on stdout in place of its lines and counts.
export type RunOptions = {
  timeout: usize;
  jobs: usize;
  sim: boolean;
  seed: u64;
  seeds: usize;
  noCache?: boolean;
  simCacheDir?: string;
  propSeed?: u64;
  docs: boolean;
  interpret: boolean;
  checkUnsafe: boolean;
  showOutput: boolean;
  coverage?: Reporter;
  coverageMin?: f64;
  coverageSince?: string;
  since?: string;
  sinceOmitted?: usize;
  repeat: usize;
  failed: boolean;
  failOnSkip: boolean;
  update: boolean;
  bail: boolean;
  shuffle?: u64;
  shard?: { index: usize; count: usize };
  target?: Target;
  image?: TestImage;
  quiet?: boolean;
  reporter?: ReportFormat;
  live?: boolean;
  linkUnits?: string;
};

// Where the tests of a coverage build at `binary` leave their counts, one file per process.
export const profilesOf = (binary: string): string =>
  join(dirname(binary), "profiles");

// Where each test of the build at `binary` finds its stored snapshots and leaves those it received,
// in a directory named by its index.
export const snapshotsOf = (binary: string): string =>
  join(dirname(binary), "snapshots");

// `skip` is why a test that called `skip` skipped itself; it counts as neither passed nor failed.
export type Outcome = {
  passed: boolean;
  output: string;
  skip?: string;
  budgets?: string[];
};

type RunCase = { testAt: usize; seed: u64 | undefined };

// Ends every test running now, along with anything it started: `running` holds the process
// groups of a run's tests while they run.
export function stopTests(running: Mut<Set<i32>>) {
  for (const group of [...running]) ended(running, group);
}

function ended(running: Mut<Set<i32>>, group: i32) {
  running.delete(group);
  try {
    process.kill(-(group as i64), "SIGKILL");
  } catch {
    // The group is already gone.
  }
}

// A test running now: its place in the run, its child and the child's process group, its output
// as it is read, its limit, when it started and when it runs past it, and whether it has.
type Running = {
  at: usize;
  child: ChildProcess;
  group: i32;
  output: Promise<[string, string]>;
  limit: usize;
  began: f64;
  deadline: f64;
  late: boolean;
};

// What a round of waiting saw first: the test at `at` exiting, or running past the limit.
type Event =
  { kind: "exit"; at: usize; code: i64 } | { kind: "timeout"; at: usize };

// Starts `test` in a process group of its own, noted in `running`, its output read as it runs.
/** @throws {IoError} */
function started(
  running: Mut<Set<i32>>,
  binary: string,
  test: Ref<Test>,
  cwd: string,
  at: usize,
  timeout: usize,
  seed: u64 | undefined,
  propSeed: u64 | undefined,
  counted: boolean,
  update: boolean,
  image: Ref<TestImage | undefined>,
  releaseRuns: Ref<ReleaseRuns | undefined>,
): Running {
  let env: { [name: string]: string } = {};
  // What the runner tells the test, which a container is given on its own.
  let own: { [name: string]: string } = {};
  // A run inside a test run doesn't update its snapshots unless told to itself.
  for (const [k, v] of Object.entries(process.env))
    if (k !== "FISH_SNAPSHOT_UPDATE") env[k] = v;
  own["FISH_SNAPSHOT_DIR"] = join(snapshotsOf(binary), String(test.index));
  if (update) own["FISH_SNAPSHOT_UPDATE"] = "1";
  // A failing test is reported by the runner, not by a crash report.
  own["FISH_CRASH_REPORTS"] = "0";
  if (seed !== undefined) own["FISH_SIM_SEED"] = String(seed!);
  if (propSeed !== undefined) own["FISH_PROP_SEED"] = String(propSeed!);
  // Clang's profile runtime writes the counts where this says, `%p` its process id.
  if (counted)
    own["LLVM_PROFILE_FILE"] = join(profilesOf(binary), "%p.profraw");
  // The runtime reports what the test left behind at its end, and takes this out of its own
  // environment so a program the test runs isn't checked as the test is.
  if (test.leaks) own["FISH_LEAK_CHECK"] = "1";
  // Report each `@budget` function's peak live bytes on stderr at test exit.
  own["FISH_BUDGET_REPORT"] = "1";
  for (const [k, v] of Object.entries(own)) env[k] = v;
  const limit = test.timeout ?? timeout;
  const releaseIndex =
    releaseRuns === undefined
      ? undefined
      : releaseRuns!.indices.get(test.index);
  const runBinary = releaseIndex === undefined ? binary : releaseRuns!.binary;
  const runIndex = releaseIndex === undefined ? test.index : releaseIndex!;
  const command =
    image === undefined
      ? [runBinary, String(runIndex)]
      : inContainer(image!, runBinary, cwd, own, limit, String(runIndex));
  const child = spawn(command[0]!, command.slice(1), {
    cwd,
    env,
    stdio: ["ignore", "pipe", "pipe"],
    detached: true,
  });
  const group = child.pid as i32;
  running.add(group);
  const output: Promise<[string, string]> = outputOf(
    new Response(child.stdout),
    new Response(child.stderr),
  );
  const began = performance.now();
  return {
    at,
    child,
    group,
    output,
    limit,
    began,
    deadline: began + (limit as f64),
    late: false,
  };
}

// `docker run` running the test `index` of `binary` in `image`, with the build's and the package's
// directories mounted at their own paths so every path the runner names reads the same inside.
// Killing the docker client leaves its container running, so the test is killed in the container
// too, a few seconds after the runner's own limit.
export function inContainer(
  image: Ref<TestImage>,
  binary: string,
  cwd: string,
  vars: Ref<{ [name: string]: string }>,
  limit: usize,
  index: string,
): string[] {
  let command = [
    "docker",
    "run",
    "--rm",
    "--platform",
    image.platform,
    "-v",
    `${dirname(binary)}:${dirname(binary)}`,
    "-v",
    `${cwd}:${cwd}`,
    "-w",
    cwd,
  ];
  if (image.user !== undefined) {
    command.push("--user");
    command.push(image.user!);
  }
  for (const [k, v] of Object.entries(vars)) {
    command.push("-e");
    command.push(`${k}=${v}`);
  }
  const seconds = (Math.ceil((limit as f64) / 1000) as i64) + 5;
  for (const a of [
    image.image,
    "timeout",
    "-s",
    "KILL",
    String(seconds),
    binary,
    index,
  ])
    command.push(a);
  return command;
}

async function outputOf(
  stdout: Response,
  stderr: Response,
): Promise<[string, string]> {
  const [out, err] = await Promise.all([stdout.text(), stderr.text()]);
  return [out, err];
}

// A doc example passes when it printed its expect lines, in order and no others.
function printed(out: string, expect: Ref<string[]>): Outcome {
  const got = out.endsWith("\n") ? out.slice(0, -1) : out;
  const want = expect.join("\n");
  if (got === want) return { passed: true, output: "" };
  return {
    passed: false,
    output: `--- expected\n${want}\n--- printed\n${got}\n`,
  };
}

// The first of the running tests to exit, or the one soonest past the limit to get there. Fish
// drops the waits that lose a race, and a child's exit can be waited for again, so each round
// waits afresh.
async function nextEvent(flight: Ref<Running[]>): Promise<Event> {
  let waits: Promise<Event>[] = [];
  let timed = false;
  let soonest: usize = 0;
  let due: f64 = 0;
  for (const r of flight) {
    waits.push(exitOf(r.child.exited, r.at));
    if (!r.late && (!timed || r.deadline < due)) {
      timed = true;
      soonest = r.at;
      due = r.deadline;
    }
  }
  if (timed)
    waits.push(
      pastLimit(
        Math.max(0, Math.ceil(due - performance.now())) as i64,
        soonest,
      ),
    );
  return await Promise.race(waits);
}

async function exitOf(exited: Promise<i64>, at: usize): Promise<Event> {
  const code = await exited;
  return { kind: "exit", at, code };
}

async function pastLimit(ms: i64, at: usize): Promise<Event> {
  await sleep(ms);
  return { kind: "timeout", at };
}

// A limit as the report shows it: whole seconds as `10s`, anything else in milliseconds.
function shownLimit(ms: usize): string {
  return ms % 1000 === 0 ? `${ms / 1000}s` : `${ms}ms`;
}

// The run's defaults: the standard limit, and a test per core.
export function runDefaults(): RunOptions {
  return {
    timeout: LIMIT,
    jobs: availableParallelism() as usize,
    sim: false,
    seed: 1 as u64,
    seeds: 1,
    noCache: false,
    docs: true,
    interpret: false,
    checkUnsafe: false,
    showOutput: false,
    repeat: 1,
    failed: false,
    failOnSkip: false,
    update: false,
    bail: false,
    live: false,
  };
}

// Puts `order` in the order `seed` draws with SplitMix64, as property tests draw, so a seed gives the
// same order on every machine: Fisher-Yates from the last place down.
export function shuffled(order: Mut<usize[]>, seed: u64) {
  let state = seed;
  for (let i = order.length; i > 1; i--) {
    state = state.wrappingAdd(0x9e3779b97f4a7c15);
    let z = state;
    z = (z ^ (z >> 30)).wrappingMul(0xbf58476d1ce4e5b9);
    z = (z ^ (z >> 27)).wrappingMul(0x94d049bb133111eb);
    z = z ^ (z >> 31);
    const j = (z % (i as u64)) as usize;
    const last = order[i - 1]!;
    order[i - 1] = order[j]!;
    order[j] = last;
  }
}

// The exit status of a test that called `skip(reason)`, as Automake's test drivers read it.
const SKIPPED: i64 = 77;

// A test that skipped itself: why, from the `skip: <why>` line `skip` printed last on stdout.
function skippedWith(stdout: string, text: string): Outcome {
  const lines = stdout.trimEnd().split("\n");
  let why = "";
  for (const line of lines) if (line.startsWith("skip: ")) why = line.slice(6);
  return { passed: true, output: text, skip: why };
}

// Separates `fish: budget ...` peak lines emitted under FISH_BUDGET_REPORT=1 from the rest of
// stderr so they are shown in the test summary without polluting failure or leak checks.
function splitBudgets(stderr: string): { stderr: string; budgets: string[] } {
  if (!stderr.includes("fish: budget ")) return { stderr, budgets: [] };
  let kept: string[] = [];
  let budgets: string[] = [];
  for (const line of stderr.split("\n")) {
    if (line.startsWith("fish: budget "))
      budgets.push(line.slice("fish: ".length as i64));
    else kept.push(line);
  }
  const joined = kept.join("\n");
  return { stderr: joined === "\n" ? "" : joined, budgets };
}

// Whether a test's stderr holds the runtime's report of what it left behind at its end: live
// allocations, tasks still running, or files still open.
function leftBehind(stderr: string): boolean {
  return stderr
    .split("\n")
    .some((l) => l.startsWith("fish: leaked ") || l.startsWith("fish: left "));
}

// A test that passed but left something behind fails, saying how to mark one that may.
function leaked(o: Outcome): Outcome {
  return {
    passed: false,
    output: `${o.output}this test left the above behind at its end; free it, or give the test '{ leaks: false }' when that is expected\n`,
  };
}

// A test fails when it exits with anything but 0 or runs past the limit.
function outcome(
  text: string,
  code: i64,
  late: boolean,
  signal: string | null,
  limit: usize,
): Outcome {
  const passed = code === 0 && !late;
  if (late)
    return { passed, output: `${text}timed out after ${shownLimit(limit)}\n` };
  if (passed || text !== "") return { passed, output: text };
  return {
    passed,
    output: signal !== null ? `killed by ${signal}\n` : `exited with ${code}\n`,
  };
}

// The command that reproduces a simulation failure for `name` under `seed`, using POSIX
// single-quote escaping so shell metacharacters in `name` cannot expand or execute.
export function simReproduceCommand(seed: u64, name: string): string {
  const quoted = `'${name.replaceAll("'", "'\\''")}'`;
  return `fishc test --sim --seed ${seed} ${quoted}`;
}

// Runs each of `tests` in the program `binary`, as many at once as `options.jobs`, starting them in
// `first`, every test's index in `tests` once, and reports them in their own order: `ok`, `FAIL` or
// `skip`, the file and the name, a failed test's output or a skipped test's reason, then the counts; with `options.repeat` above 1, one line per test after all its runs,
// `flaky` with how many failed when some did and some didn't, and noting
// each test's process group in `running` while it runs. A test past its own limit, or the run's, has
// its group killed; once a test exits, the rest of its group is killed, as a child it left behind
// would otherwise hold its output open, and the verdict is the test's own. A test `known` holds by
// its index already ran in the interpreter and isn't started, outside simulation; with
// `options.interpret` each line says which way its test ran. `times` gets how long each file's tests
// started natively ran together, by the file's path, and `failing` the index of each test that failed
// in any run. `savedSeeds` gives per-test simulation seeds to replay when not in `--sim` mode, and
// `failingSeeds` records the first failing simulation seed for each test that failed under a seed.
// With `options.shuffle` the tests run and are reported in the order its seed draws, the
// seed printed first so the order can be had again; with `options.bail` the run stops at the first
// failing or flaky test reported, counting the tests it never reported as not run.
// Gives the exit code, 1 when any failed, or with `options.failOnSkip` when any skipped.
export async function runTests(
  running: Mut<Set<i32>>,
  binary: string,
  tests: Ref<Test[]>,
  first: Ref<usize[]>,
  cwd: string,
  options: Ref<RunOptions>,
  known: Ref<Map<usize, Outcome>>,
  times: Mut<Map<string, f64>>,
  failing: Mut<Set<usize>>,
  savedSeeds: Ref<Map<usize, u64>>,
  failingSeeds: Mut<Map<usize, u64>>,
  releaseRuns?: ReleaseRuns,
): Promise<i64> {
  let unused: string[] = [];
  let stats = emptySimCacheStats();
  return await runTestsCore(
    running,
    binary,
    tests,
    first,
    cwd,
    options,
    known,
    times,
    failing,
    savedSeeds,
    failingSeeds,
    unused,
    false,
    releaseRuns,
    stats,
  );
}

// Like `runTests`, reporting simulation result cache hit/miss/write counts in `simStats`.
export async function runTestsWithStats(
  running: Mut<Set<i32>>,
  binary: string,
  tests: Ref<Test[]>,
  first: Ref<usize[]>,
  cwd: string,
  options: Ref<RunOptions>,
  known: Ref<Map<usize, Outcome>>,
  times: Mut<Map<string, f64>>,
  failing: Mut<Set<usize>>,
  savedSeeds: Ref<Map<usize, u64>>,
  failingSeeds: Mut<Map<usize, u64>>,
  simStats: Mut<SimCacheStats>,
  releaseRuns?: ReleaseRuns,
): Promise<i64> {
  let unused: string[] = [];
  return await runTestsCore(
    running,
    binary,
    tests,
    first,
    cwd,
    options,
    known,
    times,
    failing,
    savedSeeds,
    failingSeeds,
    unused,
    false,
    releaseRuns,
    simStats,
  );
}

// Like `runTests`, capturing any `--reporter` output into `captured` instead of writing stdout.
export async function runTestsCapturing(
  running: Mut<Set<i32>>,
  binary: string,
  tests: Ref<Test[]>,
  first: Ref<usize[]>,
  cwd: string,
  options: Ref<RunOptions>,
  known: Ref<Map<usize, Outcome>>,
  times: Mut<Map<string, f64>>,
  failing: Mut<Set<usize>>,
  savedSeeds: Ref<Map<usize, u64>>,
  failingSeeds: Mut<Map<usize, u64>>,
  captured: Mut<string[]>,
  releaseRuns?: ReleaseRuns,
): Promise<i64> {
  let stats = emptySimCacheStats();
  return await runTestsCore(
    running,
    binary,
    tests,
    first,
    cwd,
    options,
    known,
    times,
    failing,
    savedSeeds,
    failingSeeds,
    captured,
    true,
    releaseRuns,
    stats,
  );
}

// Single CLI test runner; failure enrichment and summary output run after test execution.
@allow("blocking")
async function runTestsCore(
  running: Mut<Set<i32>>,
  binary: string,
  tests: Ref<Test[]>,
  first: Ref<usize[]>,
  cwd: string,
  options: Ref<RunOptions>,
  known: Ref<Map<usize, Outcome>>,
  times: Mut<Map<string, f64>>,
  failing: Mut<Set<usize>>,
  savedSeeds: Ref<Map<usize, u64>>,
  failingSeeds: Mut<Map<usize, u64>>,
  captured: Mut<string[]>,
  capture: boolean,
  releaseRuns: Ref<ReleaseRuns | undefined>,
  simStats: Mut<SimCacheStats>,
): Promise<i64> {
  const begun = performance.now();
  let order: usize[] = [];
  for (let ti: usize = 0; ti < tests.length; ti++) order.push(ti);
  if (options.shuffle !== undefined) {
    shuffled(order, options.shuffle!);
    if (options.quiet !== true)
      console.log(`shuffled with seed ${options.shuffle!}`);
  }
  let cases: RunCase[] = [];
  if (options.sim) {
    for (const ti of order) {
      // A test that isn't run is reported once, not once per seed.
      if (tests[ti]!.mark !== undefined)
        cases.push({ testAt: ti, seed: undefined });
      else
        for (let k: usize = 0; k < options.seeds; k++)
          cases.push({ testAt: ti, seed: options.seed + (k as u64) });
    }
  } else {
    for (const ti of order) {
      const saved =
        tests[ti]!.mark !== undefined
          ? undefined
          : savedSeeds.get(tests[ti]!.index);
      for (
        let k: usize = 0;
        k < (tests[ti]!.mark !== undefined ? 1 : options.repeat);
        k++
      )
        cases.push({ testAt: ti, seed: saved });
    }
  }
  // A test's cases sit together in `cases`, from `caseAt` by its index, a marked test's one alone.
  let caseAt: usize[] = [];
  for (let ti: usize = 0; ti < tests.length; ti++) caseAt.push(0);
  for (let at = cases.length; at > 0; at--)
    caseAt[cases[at - 1]!.testAt] = at - 1;
  // Shuffled, tests start in the order drawn; otherwise in `first`, reported in their own order.
  const begin: usize[] =
    options.shuffle !== undefined ? [...order] : [...first];
  let starts: usize[] = [];
  for (const ti of begin)
    for (
      let at = caseAt[ti]!;
      at < cases.length && cases[at]!.testAt === ti;
      at++
    )
      starts.push(at);
  const width = Math.min(options.jobs as i64, cases.length as i64);
  let flight: Running[] = [];
  let done: (Outcome | undefined)[] = [];
  // How long each test started natively ran, in milliseconds.
  let took: (f64 | undefined)[] = [];
  const useSimCache =
    options.sim &&
    !isSimCacheDisabled(options.noCache === true) &&
    !options.update &&
    options.coverage === undefined &&
    options.repeat <= 1 &&
    options.image === undefined;
  const simCacheRoot = options.simCacheDir ?? "";
  const primaryBinHash = useSimCache ? (hashBinary(binary) ?? "") : "";
  const releaseBinHash =
    useSimCache && releaseRuns !== undefined
      ? (hashBinary(releaseRuns!.binary) ?? "")
      : "";
  let fileEligible = new Map<string, boolean>();
  let caseSimKey: string[] = [];
  let cachedHit: boolean[] = [];
  let simHits: i64 = 0;
  let simMisses: i64 = 0;
  let simWrites: i64 = 0;
  for (let at: usize = 0; at < cases.length; at++) {
    took.push(undefined);
    caseSimKey.push("");
    cachedHit.push(false);
    const test: Ref<Test> = tests[cases[at]!.testAt]!;
    const o = cases[at]!.seed === undefined ? known.get(test.index) : undefined;
    // A skipped or todo test is never started.
    if (test.mark !== undefined) {
      done.push({ passed: true, output: "" });
      continue;
    }
    if (o !== undefined) {
      done.push({ passed: o.passed, output: o.output });
      continue;
    }
    if (useSimCache && cases[at]!.seed !== undefined) {
      const modPath = test.module.path;
      let eligible = fileEligible.get(modPath);
      if (eligible === undefined) {
        eligible = isSimCacheEligibleFile(modPath);
        fileEligible.set(modPath.clone(), eligible!);
      }
      const releaseIndex =
        releaseRuns === undefined
          ? undefined
          : releaseRuns!.indices.get(test.index);
      const runBinHash =
        releaseIndex === undefined ? primaryBinHash : releaseBinHash;
      const runIndex = releaseIndex === undefined ? test.index : releaseIndex!;
      if (eligible! && runBinHash !== "") {
        const snapDir = join(snapshotsOf(binary), String(test.index));
        const keyInput: SimTestKeyInput = {
          binaryHash: runBinHash.clone(),
          testId: `${test.module.file}\0${test.name}\0${runIndex}`,
          simSeed: String(cases[at]!.seed!),
          propSeed:
            options.propSeed === undefined ? "" : String(options.propSeed!),
          leaks: test.leaks,
          allocs: false,
          budgetReport: true,
          args: [String(runIndex)],
          stdinHash: "",
          env: [],
          snapshotHash: hashSnapshotDir(snapDir),
          os: process.platform,
          arch: process.arch,
        };
        const key = simTestKey(keyInput);
        caseSimKey[at] = key.clone();
        const cached = readSimTestResult(key, simCacheRoot);
        if (cached !== undefined) {
          simHits++;
          cachedHit[at] = true;
          took[at] = 0;
          let hitOutcome: Outcome =
            test.expect !== undefined
              ? printed(cached!.stdout, test.expect!)
              : {
                  passed: true,
                  output: cached!.output,
                  skip: cached!.skip,
                };
          if (cached!.budgets !== undefined && cached!.budgets!.length > 0)
            hitOutcome.budgets = cached!.budgets;
          done.push(hitOutcome);
          continue;
        }
        simMisses++;
      }
    }
    done.push(undefined);
  }
  let next: usize = 0;
  let shown: usize = 0;
  let failed = 0;
  let skipped = 0;
  // Skips a test chose for itself, which `--fail-on-skip` counts, apart from those written in source.
  let ownSkips = 0;
  const reporting = options.reporter !== undefined;
  const color = !reporting && shouldColorOutput();
  let records: TestRecord[] = [];
  let todo = 0;
  let flaky = 0;
  let bailed = false;
  // With `--repeat`, a test's runs sit together in `cases` and are reported as one line, a marked
  // test's one case on a line of its own.
  const per: usize = options.sim ? 1 : options.repeat;
  while (true) {
    while (next < starts.length && (flight.length as i64) < width) {
      const at = starts[next]!;
      next++;
      const c: Ref<RunCase> = cases[at]!;
      if (done[at] !== undefined) continue;
      try {
        // Started before the push, so `flight` is lent to it only once nothing can throw.
        const r = started(
          running,
          binary,
          tests[c.testAt]!,
          cwd,
          at,
          options.timeout,
          c.seed,
          options.propSeed,
          options.coverage !== undefined,
          options.update,
          options.image,
          releaseRuns,
        );
        flight.push(r);
      } catch (e) {
        done[at] = {
          passed: false,
          output: `the test couldn't be run: ${e.message}\n`,
        };
      }
    }
    while (!bailed && shown < cases.length) {
      const marked: Ref<Test> = tests[cases[shown]!.testAt]!;
      if (marked.mark === undefined) break;
      if (marked.mark === "todo") todo++;
      else skipped++;
      const status: TestStatus = marked.mark === "todo" ? "todo" : "skipped";
      if (reporting)
        records.push({
          file: marked.module.file,
          name: marked.name,
          status,
          line: marked.line,
        });
      else
        process.stdout.write(
          `${marked.mark!} ${marked.module.file} > ${marked.name}\n`,
        );
      shown++;
    }
    while (!bailed && shown < cases.length && per > 1) {
      const test: Ref<Test> = tests[cases[shown]!.testAt]!;
      if (test.mark !== undefined) break;
      if (
        !done
          .slice(shown as i64, (shown + per) as i64)
          .every((d) => d !== undefined)
      )
        break;
      let fails: usize = 0;
      let first = "";
      let failSeed: u64 | undefined = undefined;
      for (let k = shown; k < shown + per; k++) {
        const o: Ref<Outcome> = done[k]!;
        if (o.passed) continue;
        if (fails === 0) {
          first = o.output;
          failSeed = cases[k]!.seed;
        }
        fails++;
      }
      if (fails > 0) {
        failing.add(test.index);
        if (failSeed !== undefined && !failingSeeds.has(test.index))
          failingSeeds.set(test.index, failSeed!);
      }
      const why = fails === 0 ? done[shown]!.skip : undefined;
      if (why !== undefined) {
        skipped++;
        ownSkips++;
      } else if (fails === per) failed++;
      else if (fails > 0) flaky++;
      const verdict =
        why !== undefined
          ? `skip`
          : fails === 0
            ? "ok"
            : fails === per
              ? "FAIL"
              : "flaky";
      const counted =
        why !== undefined
          ? why === ""
            ? ""
            : `: ${why}`
          : fails > 0 && fails < per
            ? `: failed ${fails} of ${per} runs`
            : ` (${per} runs)`;
      const enrichedFirst = fails > 0 ? enrichFailureOutput(first, cwd) : first;
      if (reporting) {
        let ms: f64 = 0;
        for (let k = shown; k < shown + per; k++) ms += took[k] ?? 0;
        const status: TestStatus =
          why !== undefined
            ? "skipped"
            : fails === 0
              ? "passed"
              : fails === per
                ? "failed"
                : "flaky";
        records.push({
          file: test.module.file,
          name: test.name,
          status,
          line: test.line,
          ms,
          output: fails > 0 ? enrichedFirst : undefined,
          reason:
            why ??
            (status === "flaky" ? `failed ${fails} of ${per} runs` : undefined),
        });
      } else if (options.quiet !== true) {
        const plainBody =
          enrichedFirst === "" || enrichedFirst.endsWith("\n")
            ? enrichedFirst
            : `${enrichedFirst}\n`;
        const body =
          fails > 0 ? colorizeFailureOutput(plainBody, color) : plainBody;
        const reproduce =
          fails > 0 && failSeed !== undefined
            ? `reproduce: ${simReproduceCommand(failSeed!, test.name)}\n`
            : "";
        process.stdout.write(
          `${verdict} ${test.module.file} > ${test.name}${counted}\n${body}${reproduce}`,
        );
      }
      shown += per;
      bailed = options.bail && fails > 0;
    }
    while (!bailed && shown < cases.length && per === 1) {
      const o: Ref<Outcome | undefined> = done[shown];
      if (o === undefined) break;
      const c: Ref<RunCase> = cases[shown]!;
      const test: Ref<Test> = tests[c.testAt]!;
      if (test.mark !== undefined) break;
      if (!o.passed) {
        failed++;
        failing.add(test.index);
        if (c.seed !== undefined && !failingSeeds.has(test.index))
          failingSeeds.set(test.index, c.seed!);
      }
      const why = o.skip;
      if (why !== undefined) {
        skipped++;
        ownSkips++;
      }
      const seedTag = c.seed !== undefined ? ` (seed ${c.seed!})` : "";
      const cachedTag = cachedHit[shown]! ? " (cached)" : "";
      const way = !options.interpret
        ? ""
        : c.seed === undefined && known.has(test.index)
          ? " (interpreted)"
          : " (native)";
      const verdict = why !== undefined ? "skip" : o.passed ? "ok" : "FAIL";
      const ms = took[shown];
      const timing =
        !options.showOutput || ms === undefined
          ? ""
          : ` (${Math.round(ms) as i64} ms)`;
      const enrichedOutput = !o.passed
        ? enrichFailureOutput(o.output, cwd)
        : o.output;
      const plainBody = !o.passed
        ? enrichedOutput === "" || enrichedOutput.endsWith("\n")
          ? enrichedOutput
          : `${enrichedOutput}\n`
        : !options.showOutput || o.output === ""
          ? ""
          : o.output.endsWith("\n")
            ? o.output
            : `${o.output}\n`;
      const body = !o.passed
        ? colorizeFailureOutput(plainBody, color)
        : plainBody;
      const reproduce =
        !o.passed && c.seed !== undefined
          ? `reproduce: ${simReproduceCommand(c.seed!, test.name)}\n`
          : "";
      const budgetLines =
        o.budgets !== undefined && o.budgets!.length > 0
          ? o.budgets!.map((b) => `  ${b}\n`).join("")
          : "";
      const output = `${budgetLines}${body}${reproduce}`;
      const status: TestStatus =
        why !== undefined ? "skipped" : o.passed ? "passed" : "failed";
      if (reporting)
        records.push({
          file: test.module.file,
          name: test.name,
          status,
          line: test.line,
          ms,
          seed: c.seed,
          output: o.passed ? undefined : enrichedOutput,
          reason: why,
        });
      else if (options.quiet !== true)
        process.stdout.write(
          `${verdict} ${test.module.file} > ${test.name}${seedTag}${cachedTag}${way}${timing}${why !== undefined && why !== "" ? `: ${why}` : ""}\n${output}`,
        );
      shown++;
      bailed = options.bail && !o.passed;
    }
    if (bailed) {
      for (const r of flight) ended(running, r.group);
      break;
    }
    if (shown === cases.length) break;
    // A marked test is next to report once the loops above stopped at it.
    if (tests[cases[shown]!.testAt]!.mark !== undefined) continue;
    const event = await nextEvent(flight);
    if (event.kind === "timeout") {
      for (let i: usize = 0; i < flight.length; i++) {
        if (flight[i]!.at !== event.at) continue;
        flight[i]!.late = true;
        ended(running, flight[i]!.group);
      }
      continue;
    }
    let still: Running[] = [];
    let exited: Running | undefined = undefined;
    while (flight.length > 0) {
      const r = flight.shift()!;
      if (r.at === event.at && exited === undefined) exited = r;
      else still.push(r);
    }
    flight = still;
    if (exited === undefined) continue;
    ended(running, exited.group);
    const spent = performance.now() - exited.began;
    took[event.at] = spent;
    const path = tests[cases[event.at]!.testAt]!.module.path;
    times.set(path, (times.get(path) ?? 0) + spent);
    const both = await exited.output;
    const signal = exited.child.signalCode;
    const ran: Ref<Test> = tests[cases[event.at]!.testAt]!;
    const split = splitBudgets(both[1]);
    let o =
      event.code === SKIPPED && !exited.late
        ? skippedWith(both[0], both[0] + split.stderr)
        : outcome(
            both[0] + split.stderr,
            event.code,
            exited.late,
            signal === null ? null : `${signal}`,
            exited.limit,
          );
    if (
      o.passed &&
      o.skip === undefined &&
      ran.leaks &&
      leftBehind(split.stderr)
    )
      o = leaked(o);
    let final =
      o.passed && o.skip === undefined && ran.expect !== undefined
        ? printed(both[0], ran.expect!)
        : o;
    if (split.budgets.length > 0) final.budgets = split.budgets;
    if (
      useSimCache &&
      caseSimKey[event.at]! !== "" &&
      final.passed &&
      final.skip === undefined
    ) {
      const snapDir = join(snapshotsOf(binary), String(ran.index));
      if (!hasPendingSnapshotWrites(snapDir)) {
        const entry: SimTestResult = {
          version: SIM_TEST_CACHE_VERSION,
          key: caseSimKey[event.at]!.clone(),
          passed: true,
          stdout: both[0],
          stderr: split.stderr,
          exitCode: event.code,
          output: final.output.clone(),
          budgets:
            final.budgets === undefined ? undefined : final.budgets!.clone(),
        };
        if (writeSimTestResult(entry, simCacheRoot)) simWrites++;
      }
    }
    done[event.at] = final;
  }
  simStats.hits += simHits;
  simStats.misses += simMisses;
  simStats.writes += simWrites;
  const total = options.showOutput
    ? ` in ${Math.round(performance.now() - begun) as i64} ms`
    : "";
  // A marked test has one case, any other `per`; those past `shown` were never reported.
  let marks: usize = 0;
  let marksShown: usize = 0;
  for (let i: usize = 0; i < cases.length; i++) {
    if (tests[cases[i]!.testAt]!.mark === undefined) continue;
    marks++;
    if (i < shown) marksShown++;
  }
  const reported = (shown - marksShown) / per + marksShown;
  const unrun = (cases.length - marks) / per + marks - reported;
  if (reporting) {
    const elapsed = performance.now() - begun;
    const report = testReport(options.reporter!, records, elapsed);
    if (capture) captured.push(report);
    else process.stdout.write(report);
    if (options.reporter === "github")
      writeGithubStepSummary(githubStepSummary(records, elapsed));
  } else if (options.quiet !== true) {
    const omitted = options.sinceOmitted ?? (0 as usize);
    const sinceNote =
      options.since !== undefined && omitted > 0
        ? `, ${omitted} skipped (unchanged since ${options.since!})`
        : "";
    const cachedSummary = simHits > 0 ? `, ${simHits} cached` : "";
    console.log(
      `${reported - failed - skipped - flaky - todo} passed, ${failed} failed${flaky > 0 ? `, ${flaky} flaky` : ""}${skipped > 0 ? `, ${skipped} skipped` : ""}${sinceNote}${todo > 0 ? `, ${todo} todo` : ""}${unrun > 0 ? `, ${unrun} not run` : ""}${cachedSummary}${total}`,
    );
  }
  return failed > 0 || flaky > 0 || (options.failOnSkip && ownSkips > 0)
    ? 1
    : 0;
}
