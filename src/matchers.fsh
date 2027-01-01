import { createHash } from "std:crypto";
import { catalogued, CompileError } from "./diag.fsh";
import { nextId, respanExpr, type Ids } from "./nodes.fsh";
import {
  parseExpression,
  type Expr,
  type Param,
  type TypeNode,
} from "./parser.fsh";
import { cloneExpr, cloneTypeNode } from "./rebuild.fsh";

type Call = Extract<Expr, { kind: "call" }>;

// One expected property in `toMatchObject(expected)`, recursively listing nested object fields.
export type MatchField = {
  name: string;
  nested: MatchField[];
};

// Source location and file content digest of a `toMatchInlineSnapshot(...)` call site.
export type InlineSite = {
  file: string;
  argsStart: usize;
  argsEnd: usize;
  hash: string;
};

// SHA-256 digest of a source file's UTF-8 text, used to detect edits made since a test run began.
export function inlineSourceHash(text: string): string {
  return createHash("sha256").update(text).digest("hex");
}

// std:test's matchers, each checked as a call of one of Expectation's `__` methods given functions
// written here and checked at the call, where the value's type is known: a generic class's methods
// are checked for each type it is given, and a function's value has no `===` or `>` to check them
// with. `SHOW` shows a value as inspect does; `SHOW_DIFF` formats it across lines for diffs.
const ORDERED = new Map<string, string>([
  ["toBe", "==="],
  ["toEqual", "==="],
  ["toStrictEqual", "==="],
  ["toBeGreaterThan", ">"],
  ["toBeGreaterThanOrEqual", ">="],
  ["toBeLessThan", "<"],
  ["toBeLessThanOrEqual", "<="],
]);
const MATCHERS = new Set<string>([
  "toBe",
  "toEqual",
  "toStrictEqual",
  "toMatchObject",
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
  "toMatchInlineSnapshot",
  "toHaveBeenCalled",
  "toHaveBeenCalledTimes",
  "toHaveBeenCalledWith",
]);
const SHOW = "(x, v) => x.__shown(v)";
const SHOW_DIFF = "(x, v) => x.__shownDiff(v)";

function isIdentifier(name: string): boolean {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(name);
}

function propAccess(base: string, key: string): string {
  return isIdentifier(key)
    ? `${base}.${key}`
    : `${base}[${JSON.stringify(key)}]`;
}

function matchPredicate(
  fields: Ref<MatchField[]>,
  aPath: string,
  bPath: string,
): string {
  let parts: string[] = [];
  for (const f of fields) {
    const aNext = propAccess(aPath, f.name);
    const bNext = propAccess(bPath, f.name);
    if (f.nested.length > 0) parts.push(matchPredicate(f.nested, aNext, bNext));
    else parts.push(`${aNext} === ${bNext}`);
  }
  return parts.length === 0 ? "true" : `(${parts.join(" && ")})`;
}

function matchShow(fields: Ref<MatchField[]>, vPath: string): string {
  let entries: string[] = [];
  for (const f of fields) {
    const vNext = propAccess(vPath, f.name);
    const val =
      f.nested.length > 0
        ? matchShow(f.nested, vNext)
        : `x.__shownDiff(${vNext})`;
    entries.push(`[${JSON.stringify(f.name)}, ${val}]`);
  }
  return `x.__formatSubset([${entries.join(", ")}])`;
}

// A call of a method of std:test's Expectation, `object.matcher(...)`, as it is checked: the
// matcher's helper called on the receiver, with any `.not` before the matcher as `__negated()`.
// Undefined for a call of anything but a matcher, which is checked as written.
/** @throws {CompileError} */
export function expectationCall(
  ids: Mut<Ids>,
  e: Ref<Call>,
  object: Ref<Expr>,
  matcher: string,
  isStringValue: boolean = false,
  matchFields: MatchField[] | undefined = undefined,
  inlineSite: InlineSite | undefined = undefined,
): Expr | undefined {
  if (!MATCHERS.has(matcher)) return undefined;
  let receiver = cloneExpr(object);
  let negated = false;
  if (object.kind === "member" && object.name === "not" && !object.optional) {
    negated = true;
    if (matcher === "toMatchSnapshot")
      throw catalogued(
        "E0504",
        "matchers.snapshotNot",
        [],
        object.start,
        object.end,
      );
    if (matcher === "toMatchInlineSnapshot")
      throw catalogued(
        "E0504",
        "matchers.inlineSnapshotNot",
        [],
        object.start,
        object.end,
      );
    const method: Expr = {
      id: nextId(ids),
      kind: "member",
      object: cloneExpr(object.object),
      name: "__negated",
      optional: false,
      start: object.start,
      end: object.end,
    };
    receiver = {
      id: nextId(ids),
      kind: "call",
      callee: method,
      typeArgs: [],
      args: [],
      optional: false,
      start: object.start,
      end: object.end,
    };
  }
  return helperCall(
    ids,
    e,
    matcher,
    receiver,
    negated,
    isStringValue,
    matchFields,
    inlineSite,
  );
}

// The helper's call for `matcher`, parsed with `R` for the receiver and, when the matcher's
// argument is passed on, `A` for it.
/** @throws {CompileError} */
function helperCall(
  ids: Mut<Ids>,
  e: Ref<Call>,
  matcher: string,
  receiver: Expr,
  negated: boolean,
  isStringValue: boolean,
  matchFields: MatchField[] | undefined,
  inlineSite: InlineSite | undefined,
): Expr {
  const args: Ref<Expr[]> = e.args;
  for (const a of args)
    if (a.kind === "spread")
      throw catalogued("E0504", "matchers.spread", [matcher], a.start, a.end);
  const given = args.length;
  let source: string;
  let passed = false;
  let calledWith = false;
  const op = ORDERED.get(matcher);
  if (op !== undefined) {
    takes(e, matcher, 1, 1, "matchers.takesValue");
    if (op === "===" && !negated) {
      if (isStringValue)
        source = `R.__comparedText(A, (a, b) => a === b, (v) => \`\${v}\`, "${matcher}(expected)")`;
      else
        source = `R.__comparedDiff(A, (a, b) => a === b, ${SHOW_DIFF}, "${matcher}(expected)")`;
    } else {
      const sign = op === "===" ? "" : `${op} `;
      source = `R.__compared(A, (a, b) => a ${op} b, ${SHOW}, "${matcher}(expected)", "${sign}")`;
    }
    passed = true;
  } else if (matcher === "toMatchObject") {
    takes(e, matcher, 1, 1, "matchers.takesValue");
    if (matchFields !== undefined) {
      if (matchFields!.length === 0) {
        source = `R.__matchObject(A, (_a, _b) => true, (_x, _v) => "{}", (_x, _v) => "{}")`;
      } else {
        const pred = matchPredicate(matchFields!, "a", "b");
        const showExp = matchShow(matchFields!, "v");
        const showRec = matchShow(matchFields!, "v");
        source = `R.__matchObject(A, (a, b) => ${pred}, (x, v) => ${showExp}, (x, v) => ${showRec})`;
      }
    } else {
      source = `R.__comparedDiff(A, (a, b) => a === b, ${SHOW_DIFF}, "toMatchObject(expected)")`;
    }
    passed = true;
  } else if (matcher === "toBeCloseTo") {
    takes(e, matcher, 1, 2, "matchers.takesCloseTo");
    let digits: f64 = 2;
    if (given === 2) {
      const d: Ref<Expr> = args[1]!;
      if (d.kind !== "int" || d.value > 15n)
        throw catalogued("E0504", "matchers.closeToDigits", [], d.start, d.end);
      digits = Number(String(d.value)) ?? 2;
    }
    // Jest's test: the difference is below half of ten to the minus digits.
    source = `R.__compared(A, (a, b) => Math.abs(b - a) < ${String(Math.pow(10, -digits) / 2)}, ${SHOW}, "toBeCloseTo(expected)", "")`;
    passed = true;
  } else if (matcher === "toContain") {
    takes(e, matcher, 1, 1, "matchers.takesElement");
    source = `R.__matched(A, (a, b) => a.includes(b), ${SHOW}, "toContain(expected)")`;
    passed = true;
  } else if (matcher === "toHaveLength") {
    takes(e, matcher, 1, 1, "matchers.takesLength");
    source = `R.__matched(A, (a, b) => (a.length as i64) === (b as i64), ${SHOW}, "toHaveLength(expected)")`;
    passed = true;
  } else if (matcher === "toMatch") {
    takes(e, matcher, 1, 1, "matchers.takesPattern");
    const pattern = regexText(args[0]!);
    if (pattern !== undefined)
      source = `R.__satisfied((a) => ${pattern}.test(a), ${SHOW}, "toMatch(expected)", ${JSON.stringify(pattern)})`;
    else {
      source = `R.__matched(A, (a, b) => a.includes(b), ${SHOW}, "toMatch(expected)")`;
      passed = true;
    }
  } else if (matcher === "toThrow") {
    takes(e, matcher, 0, 1, "matchers.takesThrow");
    let caught = "true";
    let shown = "";
    if (given === 1) {
      const m: Ref<Expr> = args[0]!;
      const pattern = regexText(m);
      if (pattern !== undefined) {
        caught = `${pattern}.test(e.message)`;
        shown = pattern;
      } else if (m.kind === "string") {
        caught = `e.message.includes(${JSON.stringify(m.value)})`;
        shown = JSON.stringify(m.value);
      } else
        throw catalogued("E0504", "matchers.throwArgument", [], m.start, m.end);
    }
    source = `R.__thrown((f) => { try { f(); return false; } catch (${given === 1 ? "e" : "_e"}) { return ${caught}; } }, ${JSON.stringify(shown)})`;
  } else if (matcher === "toMatchSnapshot") {
    takes(e, matcher, 0, 0, "matchers.takesNothing");
    source = isStringValue
      ? `R.__snapshot((x, v) => x.__shownString(v))`
      : `R.__snapshot(${SHOW})`;
  } else if (matcher === "toMatchInlineSnapshot") {
    takes(e, matcher, 0, 1, "matchers.takesInlineSnapshot");
    const show = isStringValue ? "(x, v) => x.__shownString(v)" : SHOW;
    const file = inlineSite !== undefined ? inlineSite!.file : "";
    const argsStart = inlineSite !== undefined ? inlineSite!.argsStart : 0;
    const argsEnd = inlineSite !== undefined ? inlineSite!.argsEnd : 0;
    const hash = inlineSite !== undefined ? inlineSite!.hash : "";
    if (given === 1) {
      source = `R.__inlineSnapshot(A, ${JSON.stringify(file)}, ${argsStart}, ${argsEnd}, ${JSON.stringify(hash)}, ${show})`;
      passed = true;
    } else {
      source = `R.__inlineSnapshot(undefined, ${JSON.stringify(file)}, ${argsStart}, ${argsEnd}, ${JSON.stringify(hash)}, ${show})`;
    }
  } else if (matcher === "toHaveBeenCalled") {
    takes(e, matcher, 0, 0, "matchers.takesNothing");
    source = `R.__called((m) => m.__callCount())`;
  } else if (matcher === "toHaveBeenCalledTimes") {
    takes(e, matcher, 1, 1, "matchers.takesCount");
    source = `R.__calledTimes(A, (m) => m.__callCount())`;
    passed = true;
  } else if (matcher === "toHaveBeenCalledWith") {
    source = `R.__calledWith((x, m) => m.__matchCall(m.__packArgs(), (a, b) => a === b, (v) => x.__shown(v), (v) => x.__shown(v)))`;
    calledWith = given > 0;
  } else {
    takes(e, matcher, 0, 0, "matchers.takesNothing");
    const test =
      matcher === "toBeNull"
        ? "a === null"
        : matcher === "toBeUndefined"
          ? "a === undefined"
          : "a !== undefined";
    const shown =
      matcher === "toBeNull"
        ? "null"
        : matcher === "toBeUndefined"
          ? "undefined"
          : "a defined value";
    source = `R.__satisfied((a) => ${test}, ${SHOW}, "${matcher}()", "${shown}")`;
  }
  let call: Expr = respanExpr(parseExpression(source, ids), e);
  if (
    matcher === "toHaveBeenCalled" ||
    matcher === "toHaveBeenCalledTimes" ||
    matcher === "toHaveBeenCalledWith"
  ) {
    receiver = cloneExpectArg(ids, receiver);
  }
  if (call.kind === "call" && call.callee.kind === "member") {
    call.callee.object = receiver;
    if (passed) call.args[0] = cloneExpr(args[0]!);
    if (calledWith) {
      const outer: Mut<Expr> = call.args[0]!;
      if (
        outer.kind === "arrow" &&
        !Array.isArray(outer.body) &&
        outer.body.kind === "call" &&
        outer.body.args.length > 0
      ) {
        const pack: Mut<Expr> = outer.body.args[0]!;
        if (pack.kind === "call") {
          for (const a of args) pack.args.push(cloneExpr(a));
        }
      }
    }
  }
  return call;
}

// Whether a `fake<T>(seed, overrides)` call's second argument has already been wrapped in the
// Partial<T> JSON-encoding arrow.
export function isFakeWrapped(e: Ref<Call>): boolean {
  if (e.args.length !== 2) return false;
  const second: Ref<Expr> = e.args[1]!;
  if (second.kind !== "call") return false;
  const sc: Ref<Expr> = second.callee;
  if (sc.kind !== "arrow" || sc.params.length !== 1) return false;
  const param: Ref<Param> = sc.params[0]!;
  return param.pattern.kind === "ident" && param.pattern.name === "__fake_ov";
}

// Wraps the `overrides` argument of `fake<T>(seed, overrides)` in an immediately-invoked arrow
// typed as `(__fake_ov?: Partial<T>): string => ...` so overrides get full contextual typing
// against `Partial<T>` and serialize only present fields to JSON.
/** @throws {CompileError} */
export function fakeOverridesExpr(
  ids: Mut<Ids>,
  written: Ref<TypeNode>,
  ov: Ref<Expr>,
): Expr {
  const at = { start: ov.start, end: ov.end };
  const partialType: TypeNode = {
    id: nextId(ids),
    kind: "ref",
    name: "Partial",
    args: [cloneTypeNode(written)],
    ...at,
  };
  const stringType: TypeNode = {
    id: nextId(ids),
    kind: "ref",
    name: "string",
    args: [],
    ...at,
  };
  const param: Param = {
    ...at,
    id: nextId(ids),
    pattern: {
      id: nextId(ids),
      kind: "ident",
      name: "__fake_ov",
      ...at,
    },
    type: partialType,
    optional: true,
    rest: false,
    default: undefined,
    modifiers: [],
    decorators: [],
    comptime: false,
  };
  const body = respanExpr(
    parseExpression(
      '__fake_ov === undefined ? "" : JSON.stringify(__fake_ov)',
      ids,
    ),
    at,
  );
  const encoder: Expr = {
    id: nextId(ids),
    kind: "arrow",
    move: false,
    async: false,
    typeParams: [],
    params: [param],
    returnType: stringType,
    throws: undefined,
    body,
    ...at,
  };
  return {
    id: nextId(ids),
    kind: "call",
    callee: encoder,
    typeArgs: [],
    args: [cloneExpr(ov)],
    optional: false,
    ...at,
  };
}

/** @throws {CompileError} */
function takes(
  e: Ref<Call>,
  matcher: string,
  least: usize,
  most: usize,
  key: string,
): void {
  if (e.args.length < least || e.args.length > most)
    throw catalogued("E0504", key, [matcher], e.start, e.end);
}

// A regex literal as written, to be parsed again in the helper's function.
function regexText(e: Ref<Expr>): string | undefined {
  return e.kind === "regex" ? `/${e.pattern}/${e.flags}` : undefined;
}

// Clones the argument inside `expect(m)` (including under `expect(m).__negated()`) so call
// matchers borrow a MockFn handle instead of moving the caller's variable.
function cloneExpectArg(ids: Mut<Ids>, given: Expr): Expr {
  let receiver = given;
  if (receiver.kind !== "call") return receiver;
  if (
    receiver.callee.kind === "member" &&
    receiver.callee.name === "__negated"
  ) {
    receiver.callee.object = cloneExpectArg(
      ids,
      cloneExpr(receiver.callee.object),
    );
    return receiver;
  }
  if (receiver.args.length === 1) {
    const arg: Ref<Expr> = receiver.args[0]!;
    const at = { start: arg.start, end: arg.end };
    receiver.args[0] = {
      id: nextId(ids),
      kind: "call",
      callee: {
        id: nextId(ids),
        kind: "member",
        object: cloneExpr(arg),
        name: "clone",
        optional: false,
        ...at,
      },
      typeArgs: [],
      args: [],
      optional: false,
      ...at,
    };
  }
  return receiver;
}
