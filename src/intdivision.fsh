import {
  bodyOf,
  statementsOf,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import {
  catalogued,
  withFixes,
  type CompileError,
  type Fix,
} from "./diag.fsh";
import type { Declarator, Expr, Stmt } from "./parser.fsh";
import { stdModuleAt, textAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { isFloat, isInteger, isNumeric } from "./typing.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// Whole-number division whose result is then used as a decimal - passed to `toFixed`,
// `toPrecision`, `toExponential`, `Math.round`, `Math.ceil`, or `Math.floor` (when scaled),
// converted with `as number` / `as f64` / `as f32`, or multiplied by a scale factor on the way
// there - silently drops its fractional part before the decimal use.

type DivInfo = {
  start: usize;
  end: usize;
  leftStart: usize;
  leftEnd: usize;
  rightStart: usize;
  rightEnd: usize;
  leftLit: boolean;
  rightLit: boolean;
  leftAtom: boolean;
  rightAtom: boolean;
  scaled: boolean;
};

type Found = {
  end: usize;
  consumer: string;
  fix: Fix | undefined;
};

const FORMAT_METHODS = new Set(["toFixed", "toPrecision", "toExponential"]);

export function intDivisions(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let found = new Map<usize, Found>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (
      i.retired === true ||
      b.start >= STD_BASE ||
      stdModuleAt(tables.files, b.start) !== undefined ||
      tables.generated.has(b)
    )
      continue;
    let locals = new Map<LocalId, DivInfo>();
    visit(
      tables,
      i,
      locals,
      found,
      { of: "stmts", node: statementsOf(tables.arenas, i) },
    );
  }
  let out: CompileError[] = [];
  for (const [start, entry] of found) {
    let w = catalogued(
      "W0027",
      "warnings.intDivision",
      [entry.consumer],
      start,
      entry.end,
    );
    if (entry.fix !== undefined) w = withFixes(w, [entry.fix!.clone()]);
    out.push(w);
  }
  return out;
}

function visit(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  locals: Mut<Map<LocalId, DivInfo>>,
  found: Mut<Map<usize, Found>>,
  n: AnyNode,
): void {
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "let" && s.declarations.length === 1)
      recordLocal(tables, i, locals, s, s.declarations[0]!);
  }
  if (n.of === "expr") {
    checkExpr(tables, i, locals, found, n.node);
  }
  forEachChild(n, (c) => visit(tables, i, locals, found, c));
}

function recordLocal(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  locals: Mut<Map<LocalId, DivInfo>>,
  s: Ref<Extract<Stmt, { kind: "let" }>>,
  d: Ref<Declarator>,
): void {
  if (d.target.kind !== "ident" || d.init === undefined) return;
  if (tables.generated.has(s) || tables.generated.has(d.init!)) return;
  const lid = i.locals.get(s);
  if (lid === undefined || tables.changed.has(lid)) return;
  const info = findIntDiv(tables, i, locals, d.init!, false);
  if (info !== undefined) locals.set(lid, info);
}

function checkExpr(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  locals: Ref<Map<LocalId, DivInfo>>,
  found: Mut<Map<usize, Found>>,
  e: Ref<Expr>,
): void {
  if (tables.generated.has(e) || e.start >= STD_BASE) return;
  if (e.kind === "as") {
    const target = i.types.get(e);
    if (target === undefined || !isFloat(tables.typing.plainOf(target))) return;
    const info = findIntDiv(tables, i, locals, e.expr, false);
    if (info === undefined) return;
    const consumer =
      e.type.kind === "ref" && e.type.name === "number"
        ? "'as number'"
        : `'as ${tables.typing.show(target)}'`;
    recordFound(tables, found, info, consumer);
    return;
  }
  if (e.kind !== "call" || e.callee.kind !== "member") return;
  const name = e.callee.name;
  if (FORMAT_METHODS.has(name)) {
    const objType = i.types.get(e.callee.object);
    if (objType === undefined || !isNumeric(tables.typing.plainOf(objType)))
      return;
    const info = findIntDiv(tables, i, locals, e.callee.object, false);
    if (info === undefined) return;
    recordFound(tables, found, info, `'${name}'`);
    return;
  }
  if (
    e.args.length === 1 &&
    tables.maths.hasId(e.id) &&
    (name === "round" || name === "ceil" || name === "floor")
  ) {
    const info = findIntDiv(tables, i, locals, e.args[0]!, false);
    if (info === undefined) return;
    // Direct `Math.floor(a / b)` (e.g. `xs[Math.floor(xs.length / 2)]`) is whole-number
    // division on purpose; only warn when the quotient is scaled (e.g. `* 100`) first.
    if (name === "floor" && !info.scaled) return;
    recordFound(tables, found, info, `'Math.${name}'`);
  }
}

function findIntDiv(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  locals: Ref<Map<LocalId, DivInfo>>,
  e: Ref<Expr>,
  scaled: boolean,
): DivInfo | undefined {
  if (e.kind === "unsafe" || e.kind === "comptime" || e.kind === "nonNull")
    return findIntDiv(tables, i, locals, e.expr, scaled);
  if (e.kind === "unary" && (e.op === "+" || e.op === "-"))
    return findIntDiv(tables, i, locals, e.operand, scaled);
  if (e.kind === "ident") {
    const lid = i.locals.get(e);
    if (lid === undefined) return undefined;
    const stored = locals.get(lid);
    if (stored === undefined) return undefined;
    return {
      start: stored.start,
      end: stored.end,
      leftStart: stored.leftStart,
      leftEnd: stored.leftEnd,
      rightStart: stored.rightStart,
      rightEnd: stored.rightEnd,
      leftLit: stored.leftLit,
      rightLit: stored.rightLit,
      leftAtom: stored.leftAtom,
      rightAtom: stored.rightAtom,
      scaled: stored.scaled || scaled,
    };
  }
  if (e.kind === "binary" && e.op === "/") {
    if (tables.generated.has(e) || e.start >= STD_BASE) return undefined;
    const t = i.types.get(e);
    if (t === undefined || !isInteger(tables.typing.plainOf(t)))
      return undefined;
    return {
      start: e.start,
      end: e.end,
      leftStart: e.left.start,
      leftEnd: e.left.end,
      rightStart: e.right.start,
      rightEnd: e.right.end,
      leftLit: isIntLit(e.left),
      rightLit: isIntLit(e.right),
      leftAtom: isAtomic(e.left),
      rightAtom: isAtomic(e.right),
      scaled,
    };
  }
  if (e.kind === "binary" && e.op === "*") {
    const left = findIntDiv(tables, i, locals, e.left, true);
    if (left !== undefined) return left;
    return findIntDiv(tables, i, locals, e.right, true);
  }
  return undefined;
}

function isIntLit(e: Ref<Expr>): boolean {
  if (e.kind === "int") return true;
  if (e.kind === "unary" && (e.op === "+" || e.op === "-"))
    return isIntLit(e.operand);
  return false;
}

function isAtomic(e: Ref<Expr>): boolean {
  return (
    e.kind === "ident" ||
    e.kind === "int" ||
    e.kind === "float" ||
    e.kind === "member" ||
    e.kind === "index" ||
    e.kind === "call" ||
    e.kind === "nonNull"
  );
}

function wrapF64(src: string, atomic: boolean): string {
  return atomic ? `(${src} as f64)` : `((${src}) as f64)`;
}

function buildFix(tables: Ref<Tables>, info: Ref<DivInfo>): Fix | undefined {
  const leftText = textAt(tables.files, {
    start: info.leftStart,
    end: info.leftEnd,
  });
  const rightText = textAt(tables.files, {
    start: info.rightStart,
    end: info.rightEnd,
  });
  if (leftText === "" || rightText === "") return undefined;
  const replacement =
    info.leftLit && !info.rightLit
      ? `${leftText} / ${wrapF64(rightText, info.rightAtom)}`
      : !info.leftLit && info.rightLit
        ? `${wrapF64(leftText, info.leftAtom)} / ${rightText}`
        : info.leftLit && info.rightLit
          ? `${wrapF64(leftText, info.leftAtom)} / ${rightText}`
          : `${wrapF64(leftText, info.leftAtom)} / ${wrapF64(rightText, info.rightAtom)}`;
  return {
    message: `convert to 'f64' before dividing`,
    kind: "cast",
    edits: [{ start: info.start, end: info.end, text: replacement }],
  };
}

function recordFound(
  tables: Ref<Tables>,
  found: Mut<Map<usize, Found>>,
  info: Ref<DivInfo>,
  consumer: string,
): void {
  if (found.has(info.start)) return;
  found.set(info.start, {
    end: info.end,
    consumer,
    fix: buildFix(tables, info),
  });
}
