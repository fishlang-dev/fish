import {
  catalogued,
  CompileError,
  withFixes,
  type Fix,
  type TextEdit,
} from "./diag.fsh";
import type { AssignOp, BinaryOp, Expr, Span } from "./parser.fsh";
import {
  integerInfo,
  isFloat,
  isInteger,
  isNumeric,
  type Numeric,
  type Type,
  type Typing,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";

// Which operators have a meaning so far, and the types they take and give.

// The binary operators that have a meaning so far.
export const SUPPORTED_OPERATORS = new Set<BinaryOp>([
  "||",
  "&&",
  "===",
  "!==",
  "<",
  "<=",
  ">",
  ">=",
  "+",
  "-",
  "*",
  "/",
  "%",
  "&",
  "|",
  "^",
  "<<",
  ">>",
  ">>>",
]);

// TypeScript rejects these on booleans, suggesting the logical operator meant instead.
const BITWISE_ON_BOOLEANS = new Map<BinaryOp, string>([
  ["&", "&&"],
  ["|", "||"],
  ["^", "!=="],
]);

// The assignment operators that have a meaning so far, and the operator each applies.
export const ASSIGNMENTS: Partial<Record<AssignOp, BinaryOp | "=">> = {
  "=": "=",
  "+=": "+",
  "-=": "-",
  "*=": "*",
  "/=": "/",
  "%=": "%",
  "&=": "&",
  "|=": "|",
  "^=": "^",
  "<<=": "<<",
  ">>=": ">>",
  ">>>=": ">>>",
  "&&=": "&&",
  "||=": "||",
  "??=": "??",
  "**=": "**",
};

// Whether converting `from` to `to` widens without losing values or precision.
// Integers up to 64 bits widen to `f64`, `f32` widens to `f64`, and integers up to 16 bits
// widen to `f32`. Between integers, widening requires strictly more bits and never drops negatives.
export function widensLosslessly(from: Numeric, to: Numeric): boolean {
  if (from === to) return false;
  if (to === "f64") {
    if (from === "f32") return true;
    return isInteger(from) && from !== "i128" && from !== "u128";
  }
  if (to === "f32") {
    return isInteger(from) && integerInfo(from).bits <= 16;
  }
  if (!isInteger(from)) return false;
  const fi = integerInfo(from);
  const ti = integerInfo(to);
  if (fi.signed === ti.signed) return fi.bits < ti.bits;
  return !fi.signed && ti.signed && fi.bits < ti.bits;
}

function needsParensBeforeAs(e: Ref<Expr>): boolean {
  return (
    e.kind === "binary" ||
    e.kind === "conditional" ||
    e.kind === "assign" ||
    e.kind === "sequence" ||
    e.kind === "arrow" ||
    e.kind === "function" ||
    e.kind === "yield" ||
    e.kind === "pipe"
  );
}

// Operators whose precedence is >= `<` (where `as` binds), so an `as` inside an operand must be
// parenthesized to stay bound to that operand rather than the enclosing expression.
function bindsTighterOrEqualAs(op: BinaryOp): boolean {
  return (
    op === "<" ||
    op === "<=" ||
    op === ">" ||
    op === ">=" ||
    op === "<<" ||
    op === ">>" ||
    op === ">>>" ||
    op === "+" ||
    op === "-" ||
    op === "*" ||
    op === "/" ||
    op === "%" ||
    op === "**"
  );
}

export type OperandSpan = { start: usize; end: usize; parens: boolean };

export function operandSpan(e: Ref<Expr>): OperandSpan {
  return { start: e.start, end: e.end, parens: needsParensBeforeAs(e) };
}

function asEdits(
  start: usize,
  end: usize,
  inner: boolean,
  toName: string,
  wrapResult: boolean,
): TextEdit[] {
  if (wrapResult && inner) {
    return [
      { start, end: start, text: "((" },
      { start: end, end, text: `) as ${toName})` },
    ];
  }
  if (wrapResult) {
    return [
      { start, end: start, text: "(" },
      { start: end, end, text: ` as ${toName})` },
    ];
  }
  if (inner) {
    return [
      { start, end: start, text: "(" },
      { start: end, end, text: `) as ${toName}` },
    ];
  }
  return [{ start: end, end, text: ` as ${toName}` }];
}

// Conversion fix for an E0101 mismatch between numeric types. Auto-applicable only when widening.
export function numericConversionFix(
  e: Ref<Expr>,
  from: Numeric,
  to: Numeric,
): Fix[] {
  if (e.end <= e.start) return [];
  const edits = asEdits(e.start, e.end, needsParensBeforeAs(e), to, false);
  const message = `Convert to '${to}' with 'as ${to}'`;
  return widensLosslessly(from, to)
    ? [{ message, edits, kind: "convert" }]
    : [{ message, edits, kind: "convert", manual: true }];
}

// Conversion fixes for an E0111 binary op between two different numeric types.
// Picks the single lossless direction when one exists; offers both as manual editor quick fixes
// when either direction could lose digits or sign.
function binaryConversionFixes(
  op: BinaryOp,
  left: Numeric,
  right: Numeric,
  leftSpan: OperandSpan | undefined,
  rightSpan: OperandSpan | undefined,
  canConvertLeft: boolean,
): Fix[] {
  const wrap = canConvertLeft && bindsTighterOrEqualAs(op);
  const bitwise = BITWISE.has(op);
  const canLeftToRight =
    canConvertLeft &&
    leftSpan !== undefined &&
    leftSpan!.end > leftSpan!.start &&
    (!bitwise || isInteger(right));
  const canRightToLeft =
    rightSpan !== undefined &&
    rightSpan!.end > rightSpan!.start &&
    (!bitwise || isInteger(left));
  const leftWidens = canLeftToRight && widensLosslessly(left, right);
  const rightWidens = canRightToLeft && widensLosslessly(right, left);

  let out: Fix[] = [];
  if (leftWidens && !rightWidens) {
    out.push({
      message: `Convert left operand to '${right}' with 'as ${right}'`,
      edits: asEdits(
        leftSpan!.start,
        leftSpan!.end,
        leftSpan!.parens,
        right,
        wrap,
      ),
      kind: "convert",
    });
    return out;
  }
  if (rightWidens && !leftWidens) {
    out.push({
      message: `Convert right operand to '${left}' with 'as ${left}'`,
      edits: asEdits(
        rightSpan!.start,
        rightSpan!.end,
        rightSpan!.parens,
        left,
        wrap,
      ),
      kind: "convert",
    });
    return out;
  }
  if (canLeftToRight) {
    out.push({
      message: `Convert left operand to '${right}' with 'as ${right}'`,
      edits: asEdits(
        leftSpan!.start,
        leftSpan!.end,
        leftSpan!.parens,
        right,
        wrap,
      ),
      kind: "convert",
      manual: true,
    });
  }
  if (canRightToLeft) {
    out.push({
      message: `Convert right operand to '${left}' with 'as ${left}'`,
      edits: asEdits(
        rightSpan!.start,
        rightSpan!.end,
        rightSpan!.parens,
        left,
        wrap,
      ),
      kind: "convert",
      manual: true,
    });
  }
  return out;
}

// The result of a binary operator, or an error when its operands don't suit it.
/** @throws {CompileError} */
export function binaryType(
  typing: Mut<Typing>,
  op: BinaryOp,
  left: Type,
  right: Type,
  at: Span,
  leftSpan?: OperandSpan,
  rightSpan?: OperandSpan,
  canConvertLeft = true,
): Type {
  // A value of no type is in code an instance never reaches, where anything goes.
  if (typing.isPoison(left) || typing.isPoison(right))
    return ["===", "!==", "<", "<=", ">", ">=", "&&", "||"].includes(op)
      ? "boolean"
      : typing.poisonType();
  if (left === "never" || right === "never")
    return ["===", "!==", "<", "<=", ">", ">=", "&&", "||"].includes(op)
      ? "boolean"
      : "never";
  const vector =
    typing.simd(left) !== undefined || typing.simd(right) !== undefined
      ? simdType(typing, op, left, right, { start: at.start, end: at.end })
      : undefined;
  if (vector !== undefined) return vector;
  const branded = brandedType(typing, op, left, right, {
    start: at.start,
    end: at.end,
  });
  if (branded !== undefined) return branded;
  // Value equality comes through Eq, which objects don't have yet. A literal's value is known.
  const comparable = (t: Type) =>
    typeof t === "string" ||
    ["literal", "pattern", "pointer"].includes(typing.kindOf(t));
  // Nothing is equal to null but what may hold it, which a type parameter may.
  const never = (t: Type, other: Type) =>
    t === "null" &&
    typeof other !== "string" &&
    !["param", "interface"].includes(typing.kindOf(other));
  if (
    (op === "===" || op === "!==") &&
    (!comparable(left) || !comparable(right)) &&
    !never(left, right) &&
    !never(right, left)
  ) {
    throw unsupported("unsupported.comparisonsObjects", at);
  }
  if (op === "===" || op === "!==") {
    if (left === right) return "boolean";
    // Any two integer types compare by mathematical value; two different literals still have no overlap.
    if (
      !(
        typing.kindOf(left) === "literal" && typing.kindOf(right) === "literal"
      ) &&
      isInteger(typing.plainOf(left)) &&
      isInteger(typing.plainOf(right))
    )
      return "boolean";
    // Two pointers to one type compare by address, whichever may write through it.
    if (typeof left !== "string" && typeof right !== "string") {
      const l = typing.rec(left),
        r = typing.rec(right);
      if (l.kind === "pointer" && r.kind === "pointer" && l.to === r.to)
        return "boolean";
    }
    throw catalogued(
      "E0112",
      "expr.noOverlap",
      [typing.show(left), typing.show(right)],
      at.start,
      at.end,
    );
  }
  const logical = BITWISE_ON_BOOLEANS.get(op);
  if (logical !== undefined && left === "boolean" && right === "boolean") {
    throw catalogued(
      "E0103",
      "operators.booleans",
      [op, logical],
      at.start,
      at.end,
    );
  }
  // Only booleans, so `&&` and `||` always produce a boolean rather than one of their operands.
  if (op === "&&" || op === "||") {
    if (left !== "boolean" || right !== "boolean")
      throw catalogued(
        "E0103",
        "operators.operands",
        [op, typing.show(left), typing.show(right)],
        at.start,
        at.end,
      );
    return "boolean";
  }
  // An Option has to be checked before its value is used.
  const option = [left, right].find((t) => typing.isOption(t));
  if (option !== undefined)
    throw catalogued(
      "E0108",
      "operators.option",
      [op, typing.show(option)],
      at.start,
      at.end,
    );
  // A bigint mixes with no number, as TypeScript refuses; it has no unsigned shift.
  if (left === "bigint" || right === "bigint") {
    const other = left === "bigint" ? right : left;
    if (isNumeric(other))
      throw catalogued(
        "E0111",
        "operators.bigintMix",
        [op, typing.show(other)],
        at.start,
        at.end,
      );
    if (left === right && op === ">>>")
      throw catalogued(
        "E0103",
        "operators.bigintUnsignedShift",
        [],
        at.start,
        at.end,
      );
    if (left === right)
      return op === "<" || op === "<=" || op === ">" || op === ">="
        ? "boolean"
        : left;
  }
  // Ordering compares any two integer types by mathematical value, whatever their signs and widths.
  if (
    (op === "<" || op === "<=" || op === ">" || op === ">=") &&
    isInteger(typing.plainOf(left)) &&
    isInteger(typing.plainOf(right))
  )
    return "boolean";
  // Numbers of different types never mix, as in Rust: one side is converted with `as`.
  if (isNumeric(left) && isNumeric(right) && left !== right) {
    const fixes = binaryConversionFixes(
      op,
      left,
      right,
      leftSpan,
      rightSpan,
      canConvertLeft,
    );
    const err = catalogued(
      "E0111",
      "operators.numberMix",
      [op, typing.show(left), typing.show(right)],
      at.start,
      at.end,
    );
    throw fixes.length > 0 ? withFixes(err, fixes) : err;
  }
  // Strings compare by their UTF-8 bytes, which is code point order.
  if (
    left === "string" &&
    right === "string" &&
    (op === "<" || op === "<=" || op === ">" || op === ">=")
  )
    return "boolean";
  const integers = BITWISE.has(op);
  if (integers && left === right && isFloat(left)) {
    throw catalogued(
      "E0103",
      "operators.integersOnly",
      [op, typing.show(left)],
      at.start,
      at.end,
    );
  }
  if (left !== right || !(integers ? isInteger(left) : isNumeric(left))) {
    throw catalogued(
      "E0103",
      "operators.operands",
      [op, typing.show(left), typing.show(right)],
      at.start,
      at.end,
    );
  }
  return op === "<" || op === "<=" || op === ">" || op === ">="
    ? "boolean"
    : left;
}

// A SIMD vector's operators work lane by lane on two of one type, giving that type, as Rust's
// std::simd does: integer lanes wrap. `===` compares whole vectors.
/** @throws {CompileError} */
function simdType(
  typing: Mut<Typing>,
  op: BinaryOp,
  left: Type,
  right: Type,
  at: Span,
): Type {
  if (left !== right)
    throw catalogued(
      "E0111",
      "operators.vectorMix",
      [op, typing.show(left), typing.show(right)],
      at.start,
      at.end,
    );
  const lane = typing.simd(left)!.element;
  if (op === "===" || op === "!==") return "boolean";
  if (op === "<" || op === "<=" || op === ">" || op === ">=")
    throw catalogued(
      "E0103",
      "operators.vectorCompare",
      [op],
      at.start,
      at.end,
    );
  if (lane === "boolean") {
    if (op === "&" || op === "|" || op === "^") return left;
    throw catalogued(
      "E0103",
      "operators.mask",
      [op, typing.show(left)],
      at.start,
      at.end,
    );
  }
  if (op === "+" || op === "-" || op === "*") return left;
  if ((op === "/" || op === "%") && isFloat(lane)) return left;
  if (op === "/" || op === "%")
    throw unsupported("unsupported.laneWiseIntegerDivision", at);
  if ((op === "&" || op === "|" || op === "^") && isInteger(lane)) return left;
  throw catalogued(
    "E0103",
    "operators.vector",
    [op, typing.show(left)],
    at.start,
    at.end,
  );
}

// The operators only integers have.
const BITWISE = new Set<BinaryOp>(["&", "|", "^", "<<", ">>", ">>>"]);

// A brand compares with itself and with its base, and arithmetic on it gives its base, as
// TypeScript's does; two different brands don't mix.
/** @throws {CompileError} */
function brandedType(
  typing: Mut<Typing>,
  op: BinaryOp,
  left: Type,
  right: Type,
  at: Span,
): Type | undefined {
  const l = typing.recOf(left);
  const r = typing.recOf(right);
  // A union of brands of one base works as that base with a plain number.
  const lb = l?.kind === "union" ? typing.unbranded(left) : left;
  const rb = r?.kind === "union" ? typing.unbranded(right) : right;
  // So do two values of one such union, as two of one type parameter's are.
  if (
    (lb !== left && r?.kind !== "brand" && rb === right) ||
    (rb !== right && l?.kind !== "brand" && lb === left) ||
    (lb !== left && left === right)
  )
    return binaryType(typing, op, lb, rb, at);
  if (l?.kind !== "brand" && r?.kind !== "brand") return undefined;
  if (
    (l?.kind === "brand" && l.unit !== undefined) ||
    (r?.kind === "brand" && r.unit !== undefined)
  )
    return unitResult(typing, op, left, right, at);
  if (l?.kind === "brand" && r?.kind === "brand" && left !== right) {
    throw catalogued(
      "E0111",
      "operators.brandMix",
      [op, typing.show(left), typing.show(right)],
      at.start,
      at.end,
    );
  }
  const ul = typing.unbranded(left);
  const ur = typing.unbranded(right);
  return binaryType(typing, op, ul, ur, at);
}

// Units add, subtract and compare only with the same unit; multiplying and dividing combine
// them, a plain number scaling one.
/** @throws {CompileError} */
function unitResult(
  typing: Mut<Typing>,
  op: BinaryOp,
  left: Type,
  right: Type,
  at: Span,
): Type {
  const l = typing.recOf(left);
  const r = typing.recOf(right);
  const emptyLeft: Record<string, i64> = {};
  const emptyRight: Record<string, i64> = {};
  const lu =
    l?.kind === "brand" ? l.unit : isNumeric(left) ? emptyLeft : undefined;
  const ru =
    r?.kind === "brand" ? r.unit : isNumeric(right) ? emptyRight : undefined;
  if (lu === undefined || ru === undefined)
    throw catalogued(
      "E0111",
      "operators.unitMix",
      [op, typing.show(left), typing.show(right)],
      at.start,
      at.end,
    );
  const ul = typing.unbranded(left);
  const ur = typing.unbranded(right);
  const base = binaryType(typing, op, ul, ur, { start: at.start, end: at.end });
  if (op === "*" || op === "/") {
    let powers: Record<string, i64> = {};
    for (const [n, p] of Object.entries(lu)) powers[n] = p;
    for (const [n, p] of Object.entries(ru))
      powers[n] = (powers[n] ?? 0) + (op === "*" ? p : -p);
    return typing.unitType(base, powers);
  }
  if (BITWISE.has(op))
    throw catalogued(
      "E0103",
      "operators.unitBitwise",
      [op, typing.show(l?.kind === "brand" ? left : right)],
      at.start,
      at.end,
    );
  if (left !== right)
    throw catalogued(
      "E0111",
      "operators.unitMix",
      [op, typing.show(left), typing.show(right)],
      at.start,
      at.end,
    );
  return base === "boolean" ? base : left;
}
