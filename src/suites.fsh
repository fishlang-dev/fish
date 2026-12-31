import type { CompileError } from "./diag.fsh";
import type { Edit } from "./migrate.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import { parse, type Expr, type Stmt } from "./parser.fsh";
import { applied, lineEnd } from "./routes.fsh";

// `fishc port --tests`: a Jest, Vitest or bun:test file written as Fish tests. The runner's import
// goes, std:test's `expect` comes in, `.only`, `.concurrent`, `.skip`, `.todo`, `x`- and `f`-names,
// timeouts and the matchers std:test lacks are rewritten where a Fish form says the same, and
// statements inside a `describe` move out of it. What has no such form, mocks above all, is left as
// written under a `// port:` comment saying how Fish writes it, for the checker to refuse.

export const TEST_RUNNERS = ["vitest", "@jest/globals", "bun:test"];

// A file of a test suite, as Jest, Vitest and Bun find them.
export function isTestFile(path: string): boolean {
  return (
    /\.(test|spec)\.(ts|tsx|mts)$/.test(path) ||
    /(^|[\/\\])__tests__[\/\\]/.test(path)
  );
}

// `rewritten` counts the rewrites made, `guided` the `// port:` comments written.
export type Suite = { text: string; rewritten: usize; guided: usize };

// `mocks` are the names the runner's mocking goes by in the file; `expects` is whether it names
// `expect`; `fns` is whether `vi.fn` or `jest.fn` was rewritten to std:test's `fn`.
type Ctx = {
  src: string;
  edits: Edit[];
  rewritten: usize;
  guided: usize;
  mocks: string[];
  expects: boolean;
  fns: boolean;
  fnName: string;
};

// The receiver of a matcher: the span of `expect`'s argument, the modifiers between, and the span of
// `.resolves` when it is one.
type Chain = {
  start: usize;
  end: usize;
  mods: string[];
  resolvesStart: usize;
  resolvesEnd: usize;
};

const SUITE_CALLS = [
  "describe",
  "test",
  "it",
  "xdescribe",
  "fdescribe",
  "xit",
  "xtest",
  "fit",
  "beforeAll",
  "beforeEach",
  "afterEach",
  "afterAll",
];
const HOOKS = ["beforeAll", "beforeEach", "afterEach", "afterAll"];
const MATCHERS = [
  "toBe",
  "toEqual",
  "toStrictEqual",
  "toBeGreaterThan",
  "toBeGreaterThanOrEqual",
  "toBeLessThan",
  "toBeLessThanOrEqual",
  "toBeCloseTo",
  "toContain",
  "toHaveLength",
  "toMatch",
  "toBeNull",
  "toBeUndefined",
  "toBeDefined",
  "toThrow",
  "toMatchSnapshot",
  "toHaveBeenCalled",
  "toHaveBeenCalledTimes",
  "toHaveBeenCalledWith",
];
const MOCK_METHODS = [
  "mockClear",
  "mockReset",
  "mockReturnValue",
  "mockImplementation",
];
const SKIPPED = `skip("skipped in the suite this was ported from")`;

const FAKE =
  "a mock function: Fish has no run-time fakes, so write a closure that records its calls, as in `let calls: string[] = []; const f = (x: string) => { calls.push(x); return 1; };`, and pass it where the code under test takes the function";
const MODULE =
  "a module mock: Fish links imports while compiling, so a module can't be swapped at run time; have the code under test take the dependency as a parameter or an interface, and pass a fake from the test";
const RESULT =
  "a mock's result: return it from the closure written in place of the mock";
const CALLS =
  "a mock's calls: push each call's arguments onto an array in the closure written in place of the mock, then check it, as in `expect(calls).toEqual([\"a\"])`";
const TIMERS =
  "fake timers: run the suite with `fishc test --sim`, whose clock is virtual, and move it with std:sim's `advance(ms)`";
const RESET =
  "nothing to reset or restore: each Fish test runs in a process of its own, so nothing carries over between tests; this line can go";
const LIMIT =
  "a suite-wide timeout: give each test its limit in its options, as in `test(name, body, { timeout: 5000 })`";
const DONE =
  "Fish tests take no `done` callback: make the test async and await what would call `done`";
const EXPECT_STATICS =
  "Fish's expect has no asymmetric matchers or assertion counts: check the fields that matter with expect calls of their own";
const REJECTS =
  "expect(...).rejects: await the promise in a try/catch and check the error caught with expect";
const EACH_TABLE =
  "a test.each table written as a template: write its rows as an array, as in `test.each([[1, 2, 3]])(name, (a, b, sum) => ...)`";
const DESCRIBE_EACH =
  "describe.each: Fish's describe takes no table; write each test of the group as a test.each";
const HOISTED =
  "moved out of describe(), which in Fish holds only tests, hooks and groups; each test runs in a process of its own, so each starts from these afresh";

const UNMATCHED = new Map<string, string>([
  [
    "toHaveProperty",
    'toHaveProperty: a Fish value\'s fields are known while compiling, so read the field and check it, as in `expect(x.name).toBe("a")`',
  ],
  [
    "toMatchObject",
    "toMatchObject: check the fields that matter, each with `expect(x.field).toEqual(...)`",
  ],
  [
    "toContainEqual",
    "toContainEqual: check `expect(xs.some((x) => ...)).toBe(true)`, or toEqual on the element",
  ],
  [
    "toMatchInlineSnapshot",
    "inline snapshots: use toMatchSnapshot(), whose snapshot 'fishc test' keeps",
  ],
]);

// `written` as Fish tests, with what was rewritten and guided. Throws when it doesn't parse.
/** @throws {CompileError} */
export function portSuite(written: string): Suite {
  const lifted = hoisted(written);
  let ids: { last: usize } = { last: 0 };
  const program = parse(lifted.text, ids);
  let fnShadowed = false;
  for (const st of program) {
    if (st.kind !== "import" && declaresName({ of: "stmt", node: st }, "fn")) {
      fnShadowed = true;
      break;
    }
  }
  let c: Ctx = {
    src: lifted.text,
    edits: [],
    rewritten: lifted.count,
    guided: lifted.groups,
    mocks: ["jest", "vi"],
    expects: false,
    fns: false,
    fnName: fnShadowed ? "mockFn" : "fn",
  };
  for (const st of program) {
    if (st.kind !== "import" || !TEST_RUNNERS.includes(st.module)) continue;
    if (st.named !== undefined)
      for (const s of st.named!)
        if (
          s.name === "mock" ||
          s.name === "spyOn" ||
          s.name === "jest" ||
          s.name === "vi"
        )
          c.mocks.push(s.alias ?? s.name);
    c.edits.push({ start: st.start, end: lineEnd(c.src, st.end), text: "" });
    c.rewritten++;
  }
  for (const st of program)
    if (st.kind !== "import") visit(c, { of: "stmt", node: st }, st.start);
  if (c.expects || c.fns) {
    let names: string[] = [];
    if (c.expects) names.push("expect");
    if (c.fns) names.push(c.fnName === "fn" ? "fn" : `fn as ${c.fnName}`);
    c.edits.push({
      start: 0,
      end: 0,
      text: `import { ${names.join(", ")} } from "std:test";\n`,
    });
  }
  return {
    text: applied(c.src, 0, c.src.length, c.edits),
    rewritten: c.rewritten,
    guided: c.guided,
  };
}

// `src` with the statements its top-level groups hold that aren't tests, hooks or groups moved
// before the group, how many moved, and from how many groups.
/** @throws {CompileError} */
function hoisted(src: string): { text: string; count: usize; groups: usize } {
  let ids: { last: usize } = { last: 0 };
  const program = parse(src, ids);
  let edits: Edit[] = [];
  let count: usize = 0;
  let groups: usize = 0;
  for (const st of program) {
    if (!isGroup(st)) continue;
    let moved: string[] = [];
    strays(src, st, moved, edits);
    if (moved.length === 0) continue;
    count += moved.length;
    groups++;
    edits.push({
      start: st.start,
      end: st.start,
      text: `// port: ${HOISTED}\n${moved.map((m) => `${m}\n`).join("")}\n`,
    });
  }
  return { text: applied(src, 0, src.length, edits), count, groups };
}

function strays(
  src: string,
  group: Ref<Stmt>,
  moved: Mut<string[]>,
  edits: Mut<Edit[]>,
): void {
  if (group.kind !== "expr" || group.expr.kind !== "call") return;
  for (const a of group.expr.args) {
    if (a.kind === "arrow" && Array.isArray(a.body)) {
      for (const s of a.body) stray(src, s, moved, edits);
    } else if (a.kind === "function") {
      for (const s of a.body) stray(src, s, moved, edits);
    }
  }
}

function stray(
  src: string,
  s: Ref<Stmt>,
  moved: Mut<string[]>,
  edits: Mut<Edit[]>,
): void {
  if (isGroup(s)) strays(src, s, moved, edits);
  else if (!(
    s.kind === "expr" &&
    s.expr.kind === "call" &&
    SUITE_CALLS.includes(rootName(s.expr.callee))
  )) {
    // A declaration's span stops before its semicolon, which moves with it.
    const semicolon = /^\s*;/.exec(src.slice(s.end as i64));
    const end = s.end + (semicolon === null ? 0 : semicolon[0]!.length);
    moved.push(src.slice(s.start as i64, end as i64));
    const before = src.slice(
      src.lastIndexOf("\n", s.start as i64) + 1,
      s.start as i64,
    );
    edits.push({
      start: /^[ \t]*$/.test(before) ? s.start - before.length : s.start,
      end: lineEnd(src, end),
      text: "",
    });
  }
}

function isGroup(s: Ref<Stmt>): boolean {
  if (s.kind !== "expr" || s.expr.kind !== "call") return false;
  const root = rootName(s.expr.callee);
  return root === "describe" || root === "xdescribe" || root === "fdescribe";
}

// The name a callee chain starts from, as `test` in `test.each(cases)`.
function rootName(e: Ref<Expr>): string {
  if (e.kind === "ident") return e.name;
  if (e.kind === "member") return rootName(e.object);
  if (e.kind === "call") return rootName(e.callee);
  if (e.kind === "tagged") return rootName(e.tag);
  return "";
}

// `at` is the start of the innermost statement holding `n`, where a guide goes.
function visit(c: Mut<Ctx>, n: AnyNode, at: usize): void {
  let here = at;
  if (n.of === "stmt") here = n.node.start;
  else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "ident" && e.name === "expect") c.expects = true;
    else if (e.kind === "call") call(c, e, here);
    else if (e.kind === "member") member(c, e, here);
    else if (
      e.kind === "tagged" &&
      e.tag.kind === "member" &&
      e.tag.name === "each"
    )
      guide(c, here, EACH_TABLE);
    else if (e.kind === "unary" && e.op === "await") {
      // `await expect(p).resolves.toBe(x)` becomes `expect(await p).toBe(x)`, which awaits nothing.
      const operand: Ref<Expr> = e.operand;
      if (operand.kind === "call" && operand.callee.kind === "member") {
        let chain: Chain = {
          start: 0,
          end: 0,
          mods: [],
          resolvesStart: 0,
          resolvesEnd: 0,
        };
        if (
          chainOf(operand.callee.object, chain) &&
          chain.mods.includes("resolves")
        )
          replace(c, e.start, operand.start, "");
      }
    }
  }
  forEachChild(n, (k) => visit(c, k, here));
}

function call(c: Mut<Ctx>, e: Ref<Expr>, at: usize): void {
  if (e.kind !== "call") return;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind === "ident") {
    const name = callee.name;
    if (
      name === "xit" ||
      name === "xtest" ||
      name === "xdescribe" ||
      name === "fit" ||
      name === "fdescribe"
    ) {
      replace(
        c,
        callee.start,
        callee.end,
        name.slice(1) === "it" ? "it" : name.slice(1),
      );
      if (name.startsWith("x")) skipped(c, e);
    }
    if (
      name === "test" ||
      name === "it" ||
      name === "xit" ||
      name === "xtest" ||
      name === "fit"
    )
      testArgs(c, e, at);
    else if (HOOKS.includes(name)) hookArgs(c, e, at);
    else if (c.mocks.includes(name)) guide(c, at, FAKE);
    return;
  }
  if (callee.kind !== "member") return;
  const object: Ref<Expr> = callee.object;
  if (
    object.kind === "ident" &&
    (object.name === "test" ||
      object.name === "it" ||
      object.name === "describe")
  ) {
    const group = object.name === "describe";
    switch (callee.name) {
      case "only":
      case "concurrent":
        replace(c, object.end, callee.end, "");
        if (!group) testArgs(c, e, at);
        return;
      case "skip":
        replace(c, object.end, callee.end, "");
        skipped(c, e);
        if (!group) testArgs(c, e, at);
        return;
      case "todo":
        if (e.args.length === 1 && !group) {
          const name: Ref<Expr> = e.args[0]!;
          const named = textOf(c, name);
          replace(
            c,
            e.start,
            e.end,
            `test(${named}, () => skip("a todo in the suite this was ported from"))`,
          );
        }
        return;
      case "each":
        if (group) guide(c, at, DESCRIBE_EACH);
        return;
      default:
        guide(
          c,
          at,
          `${object.name}.${callee.name}: Fish's test runner has no such form; write it as a plain ${group ? "describe()" : "test()"}, calling skip(reason) in a test that shouldn't run`,
        );
        return;
    }
  }
  if (object.kind === "ident" && object.name === "expect") {
    guide(c, at, EXPECT_STATICS);
    return;
  }
  matcher(c, e, at);
}

// A test's timeout given as a number becomes its options, and Vitest's options before the body move
// after it.
function testArgs(c: Mut<Ctx>, e: Ref<Expr>, at: usize): void {
  if (e.kind !== "call") return;
  if (e.args.length === 3) {
    const second: Ref<Expr> = e.args[1]!;
    const third: Ref<Expr> = e.args[2]!;
    const options = textOf(c, second);
    const body = textOf(c, third);
    if (third.kind === "int")
      replace(c, third.start, third.end, `{ timeout: ${body} }`);
    else if (
      second.kind === "object" &&
      (third.kind === "arrow" || third.kind === "function")
    ) {
      replace(c, second.start, second.end, body);
      replace(c, third.start, third.end, options);
    }
  }
  for (const a of e.args)
    if ((a.kind === "arrow" || a.kind === "function") && a.params.length > 0)
      guide(c, at, DONE);
}

// A hook's timeout goes: Fish's hooks take none.
function hookArgs(c: Mut<Ctx>, e: Ref<Expr>, at: usize): void {
  if (e.kind !== "call") return;
  if (e.args.length === 2) {
    const first: Ref<Expr> = e.args[0]!;
    const second: Ref<Expr> = e.args[1]!;
    replace(c, first.end, second.end, "");
  }
  const body: Ref<Expr | undefined> = e.args[0];
  if (
    body !== undefined &&
    (body.kind === "arrow" || body.kind === "function") &&
    body.params.length > 0
  )
    guide(c, at, DONE);
}

// Each test a skipped test or group call holds made to skip itself first.
function skipped(c: Mut<Ctx>, e: Ref<Expr>): void {
  if (e.kind !== "call") return;
  if (rootName(e.callee).endsWith("describe")) {
    for (const a of e.args) skipAll(c, { of: "expr", node: a });
    return;
  }
  for (const a of e.args) skipBody(c, a);
}

function skipAll(c: Mut<Ctx>, n: AnyNode): void {
  if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "call") {
      const root = rootName(e.callee);
      if (root === "test" || root === "it")
        for (const a of e.args) skipBody(c, a);
    }
  }
  forEachChild(n, (k) => skipAll(c, k));
}

function skipBody(c: Mut<Ctx>, f: Ref<Expr>): void {
  if (f.kind === "arrow") {
    if (!Array.isArray(f.body)) {
      const body: Ref<Expr> = f.body;
      const was = textOf(c, body);
      replace(c, body.start, body.end, `{ ${SKIPPED}; ${was}; }`);
    } else if (f.body.length > 0) skipFirst(c, f.body[0]!.start);
    else replace(c, f.end - 1, f.end - 1, ` ${SKIPPED}; `);
  } else if (f.kind === "function") {
    if (f.body.length > 0) skipFirst(c, f.body[0]!.start);
    else replace(c, f.end - 1, f.end - 1, ` ${SKIPPED}; `);
  }
}

// A skip before the statement at `at`, the first of a body.
function skipFirst(c: Mut<Ctx>, at: usize): void {
  const indent = indentAt(c.src, at);
  replace(c, at, at, `${SKIPPED};\n${indent}`);
}

// The runner's mocking named, as `jest.fn` or `vi.useFakeTimers`, and a mock's own methods.
function member(c: Mut<Ctx>, e: Ref<Expr>, at: usize): void {
  if (e.kind !== "member") return;
  const object: Ref<Expr> = e.object;
  if (object.kind === "ident" && c.mocks.includes(object.name)) {
    if (e.name === "fn") {
      const name = c.fnName;
      replace(c, e.start, e.end, name);
      c.fns = true;
      return;
    }
    guide(c, at, mockGuide(object.name, e.name));
    return;
  }
  if (MOCK_METHODS.includes(e.name) || e.name === "mock") return;
  if (/^mock[A-Z]/.test(e.name)) guide(c, at, RESULT);
}

// Whether `n` declares a binding named `name`, so an imported `fn` can be aliased to avoid shadowing.
function declaresName(n: AnyNode, name: string): boolean {
  let found = false;
  if (n.of === "stmt") {
    const s: Ref<Stmt> = n.node;
    if (s.kind === "let") {
      for (const d of s.declarations)
        if (d.target.kind === "ident" && d.target.name === name) return true;
    } else if (s.kind === "function" && s.name === name) {
      return true;
    }
  } else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "arrow" || e.kind === "function") {
      for (const p of e.params)
        if (p.pattern.kind === "ident" && p.pattern.name === name) return true;
    }
  }
  forEachChild(n, (k) => {
    if (!found && declaresName(k, name)) found = true;
  });
  return found;
}

function mockGuide(object: string, name: string): string {
  if (name === "fn" || name === "spyOn" || name === "mocked") return FAKE;
  if (
    name === "mock" ||
    name === "doMock" ||
    name === "unmock" ||
    name === "module" ||
    name === "importActual" ||
    name === "requireActual" ||
    name === "importMock" ||
    name === "hoisted"
  )
    return MODULE;
  if (/Timers?|SystemTime|Ticks/.test(name)) return TIMERS;
  if (
    /^(clear|reset|restore)All|^resetModules$|^isolateModules|^unstubAll/.test(
      name,
    )
  )
    return RESET;
  if (name === "setTimeout" || name === "setConfig") return LIMIT;
  return `${object}.${name}: Fish has no run-time patching; have the code under test take what this changes as a parameter, and pass the test's own value`;
}

// A matcher std:test lacks, written as one it has where one says the same.
function matcher(c: Mut<Ctx>, e: Ref<Expr>, at: usize): void {
  if (e.kind !== "call") return;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind !== "member") return;
  let chain: Chain = {
    start: 0,
    end: 0,
    mods: [],
    resolvesStart: 0,
    resolvesEnd: 0,
  };
  if (!chainOf(callee.object, chain)) return;
  if (chain.mods.includes("rejects")) {
    guide(c, at, REJECTS);
    return;
  }
  if (chain.mods.includes("resolves")) {
    replace(c, chain.start, chain.start, "await ");
    replace(c, chain.resolvesStart, chain.resolvesEnd, "");
  }
  const name = callee.name;
  const named = callee.end - name.length;
  if (MATCHERS.includes(name)) return;
  const arg = c.src.slice(chain.start as i64, chain.end as i64);
  if (name === "toThrowError") replace(c, named, callee.end, "toThrow");
  else if (name === "toBeTruthy" && e.args.length === 0)
    replace(c, named, e.end, "toBe(true)");
  else if (name === "toBeFalsy" && e.args.length === 0)
    replace(c, named, e.end, "toBe(false)");
  else if (name === "toBeNaN" && e.args.length === 0) {
    replace(c, chain.start, chain.end, `Number.isNaN(${arg})`);
    replace(c, named, e.end, "toBe(true)");
  } else if (name === "toBeInstanceOf" && e.args.length === 1) {
    const type: Ref<Expr> = e.args[0]!;
    const typeName = textOf(c, type);
    replace(
      c,
      chain.start,
      chain.end,
      `${/^[\w$.]+$/.test(arg) ? arg : `(${arg})`} instanceof ${typeName}`,
    );
    replace(c, named, e.end, "toBe(true)");
  } else if (/Called|Returned|^toReturn/.test(name)) guide(c, at, CALLS);
  else
    guide(
      c,
      at,
      UNMATCHED.get(name) ??
        `expect(...).${name} has no Fish matcher: check it as a condition, as in \`expect(cond).toBe(true)\``,
    );
}

// Whether `e` is `expect(x)` with `not`, `resolves` or `rejects` after it, filling in `into`.
function chainOf(e: Ref<Expr>, into: Mut<Chain>): boolean {
  if (e.kind === "member") {
    if (e.name !== "not" && e.name !== "resolves" && e.name !== "rejects")
      return false;
    into.mods.push(e.name);
    if (e.name === "resolves") {
      const object: Ref<Expr> = e.object;
      into.resolvesStart = object.end;
      into.resolvesEnd = e.end;
    }
    return chainOf(e.object, into);
  }
  if (e.kind !== "call" || e.args.length !== 1) return false;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind !== "ident" || callee.name !== "expect") return false;
  const arg: Ref<Expr> = e.args[0]!;
  into.start = arg.start;
  into.end = arg.end;
  return true;
}

function textOf(c: Ref<Ctx>, e: Ref<Expr>): string {
  return c.src.slice(e.start as i64, e.end as i64);
}

function replace(c: Mut<Ctx>, start: usize, end: usize, text: string): void {
  c.edits.push({ start, end, text });
  c.rewritten++;
}

// The leading whitespace of the line holding `at`.
function indentAt(src: string, at: usize): string {
  const from = at === 0 ? 0 : src.lastIndexOf("\n", (at - 1) as i64) + 1;
  return /^[ \t]*/.exec(src.slice(from, at as i64))![0]!;
}

// A `// port:` comment before the statement starting at `at`, once per statement and note.
function guide(c: Mut<Ctx>, at: usize, note: string): void {
  const text = `// port: ${note}\n${indentAt(c.src, at)}`;
  if (c.edits.some((e) => e.start === at && e.end === at && e.text === text))
    return;
  c.edits.push({ start: at, end: at, text });
  c.guided++;
}
