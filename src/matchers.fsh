import { CompileError } from "./diag.fsh";
import { nextId, respanExpr, type Ids } from "./nodes.fsh";
import { parseExpression, type Expr } from "./parser.fsh";
import { cloneExpr } from "./rebuild.fsh";

type Call = Extract<Expr, { kind: "call" }>;

// std:test's matchers, each checked as a call of one of Expectation's `__` methods given functions
// written here and checked at the call, where the value's type is known: a generic class's methods
// are checked for each type it is given, and a function's value has no `===` or `>` to check them
// with. `S` shows a value as inspect does.
const ORDERED = new Map<string, string>([["toBe", "==="], ["toEqual", "==="], ["toStrictEqual", "==="], ["toBeGreaterThan", ">"], ["toBeGreaterThanOrEqual", ">="], ["toBeLessThan", "<"], ["toBeLessThanOrEqual", "<="]]);
const MATCHERS = new Set<string>(["toBe", "toEqual", "toStrictEqual", "toBeGreaterThan", "toBeGreaterThanOrEqual", "toBeLessThan", "toBeLessThanOrEqual", "toBeCloseTo", "toContain", "toHaveLength", "toMatch", "toBeNull", "toBeUndefined", "toBeDefined", "toThrow", "toMatchSnapshot"]);
const SHOW = "(x, v) => x.__shown(v)";

// A call of a method of std:test's Expectation, `object.matcher(...)`, as it is checked: the
// matcher's helper called on the receiver, with any `.not` before the matcher as `__negated()`.
// Undefined for a call of anything but a matcher, which is checked as written.
/** @throws {CompileError} */
export function expectationCall(ids: Mut<Ids>, e: Ref<Call>, object: Ref<Expr>, matcher: string): Expr | undefined {
  if (!MATCHERS.has(matcher)) return undefined;
  let receiver = cloneExpr(object);
  if (object.kind === "member" && object.name === "not" && !object.optional) {
    if (matcher === "toMatchSnapshot") throw new CompileError("E0504", "'toMatchSnapshot' can't follow '.not': a snapshot is the value as it is", object.start, object.end);
    const method: Expr = { id: nextId(ids), kind: "member", object: cloneExpr(object.object), name: "__negated", optional: false, start: object.start, end: object.end };
    receiver = { id: nextId(ids), kind: "call", callee: method, typeArgs: [], args: [], optional: false, start: object.start, end: object.end };
  }
  return helperCall(ids, e, matcher, receiver);
}

// The helper's call for `matcher`, parsed with `R` for the receiver and, when the matcher's
// argument is passed on, `A` for it.
/** @throws {CompileError} */
function helperCall(ids: Mut<Ids>, e: Ref<Call>, matcher: string, receiver: Expr): Expr {
  const args: Ref<Expr[]> = e.args;
  for (const a of args) if (a.kind === "spread") throw new CompileError("E0504", `'${matcher}' takes its arguments written out, not spread`, a.start, a.end);
  const given = args.length;
  let source = "";
  let passed = false;
  const op = ORDERED.get(matcher);
  if (op !== undefined) {
    takes(e, matcher, 1, 1, "the value to compare with");
    const sign = op === "===" ? "" : `${op} `;
    source = `R.__compared(A, (a, b) => a ${op} b, ${SHOW}, "${matcher}(expected)", "${sign}")`;
    passed = true;
  } else if (matcher === "toBeCloseTo") {
    takes(e, matcher, 1, 2, "the number to be close to and, optionally, how many digits after the point must match");
    let digits: f64 = 2;
    if (given === 2) {
      const d: Ref<Expr> = args[1]!;
      if (d.kind !== "int" || d.value > 15n) throw new CompileError("E0504", "'toBeCloseTo' takes its digits as a whole number literal from 0 to 15", d.start, d.end);
      digits = Number(String(d.value)) ?? 2;
    }
    // Jest's test: the difference is below half of ten to the minus digits.
    source = `R.__compared(A, (a, b) => Math.abs(b - a) < ${String(Math.pow(10, -digits) / 2)}, ${SHOW}, "toBeCloseTo(expected)", "")`;
    passed = true;
  } else if (matcher === "toContain") {
    takes(e, matcher, 1, 1, "the element or the text to find");
    source = `R.__matched(A, (a, b) => a.includes(b), ${SHOW}, "toContain(expected)")`;
    passed = true;
  } else if (matcher === "toHaveLength") {
    takes(e, matcher, 1, 1, "the length to have");
    source = `R.__matched(A, (a, b) => (a.length as i64) === (b as i64), ${SHOW}, "toHaveLength(expected)")`;
    passed = true;
  } else if (matcher === "toMatch") {
    takes(e, matcher, 1, 1, "a regex literal or the text to find");
    const pattern = regexText(args[0]!);
    if (pattern !== undefined) source = `R.__satisfied((a) => ${pattern}.test(a), ${SHOW}, "toMatch(expected)", ${JSON.stringify(pattern)})`;
    else {
      source = `R.__matched(A, (a, b) => a.includes(b), ${SHOW}, "toMatch(expected)")`;
      passed = true;
    }
  } else if (matcher === "toThrow") {
    takes(e, matcher, 0, 1, "nothing, or a string or regex literal the error's message must match");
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
      } else throw new CompileError("E0504", "'toThrow' takes a string or regex literal the error's message must match", m.start, m.end);
    }
    source = `R.__thrown((f) => { try { f(); return false; } catch (${given === 1 ? "e" : "_e"}) { return ${caught}; } }, ${JSON.stringify(shown)})`;
  } else if (matcher === "toMatchSnapshot") {
    takes(e, matcher, 0, 0, "nothing");
    source = `R.__snapshot(${SHOW})`;
  } else {
    takes(e, matcher, 0, 0, "nothing");
    const test = matcher === "toBeNull" ? "a === null" : matcher === "toBeUndefined" ? "a === undefined" : "a !== undefined";
    const shown = matcher === "toBeNull" ? "null" : matcher === "toBeUndefined" ? "undefined" : "a defined value";
    source = `R.__satisfied((a) => ${test}, ${SHOW}, "${matcher}()", "${shown}")`;
  }
  let call: Expr = respanExpr(parseExpression(source, ids), e);
  if (call.kind === "call" && call.callee.kind === "member") {
    call.callee.object = receiver;
    if (passed) call.args[0] = cloneExpr(args[0]!);
  }
  return call;
}

/** @throws {CompileError} */
function takes(e: Ref<Call>, matcher: string, least: usize, most: usize, shape: string): void {
  if (e.args.length < least || e.args.length > most) throw new CompileError("E0504", `'${matcher}' takes ${shape}`, e.start, e.end);
}

// A regex literal as written, to be parsed again in the helper's function.
function regexText(e: Ref<Expr>): string | undefined {
  return e.kind === "regex" ? `/${e.pattern}/${e.flags}` : undefined;
}
