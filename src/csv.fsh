import { respanExpr, type Ids } from "./nodes.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import { parseExpression, type Expr, type TypeMember } from "./parser.fsh";
import { cloneExpr, cloneTypeNode } from "./rebuild.fsh";
import { typedField } from "./loadenv.fsh";
import type { Field } from "./typing.fsh";

type Call = Extract<Expr, { kind: "call" }>;

// The call std's helper is made from, the stub's name in the program naming it too, with the
// call's own first argument put back in place of the `0` it was parsed with.
/** @throws {CompileError} */
export function helperCall(
  ids: Mut<Ids>,
  e: Ref<Call>,
  source: string,
  stub: string,
  helper: string,
  at: usize,
): Expr {
  let call: Expr = respanExpr(parseExpression(source, ids), e);
  if (call.kind === "call" && call.callee.kind === "ident") {
    call.callee.name = stub.replace(stub.replace(/-fsh\d+$/, ""), helper);
    call.args[at] = cloneExpr(e.args[0]!);
  }
  return call;
}

// `parseCsv<Row>(text, options?)`: a call of std's `__parseCsv` with a spec per field of Row, the
// column of the field's name, and a builder reading each cell as Row types it.
/** @throws {CompileError} */
export function parseCsvCall(
  ids: Mut<Ids>,
  e: Ref<Call>,
  members: Ref<TypeMember[]>,
  parseCsv: string,
): Expr {
  if (
    (e.args.length !== 1 && e.args.length !== 2) ||
    e.args.some((a) => a.kind === "spread")
  )
    throw catalogued("E0504", "csv.oneText", [], e.start, e.end);
  let specs: string[] = [];
  let reads: string[] = [];
  for (const m of members) {
    const f = typedField(m, "'parseCsv<Row>(text)'", String(specs.length));
    specs.push(f.spec);
    reads.push(`${f.key}: ${f.value}`);
  }
  let call = helperCall(
    ids,
    e,
    `__parseCsv(0, [${specs.join(", ")}], (v): Placeholder => ({ ${reads.join(", ")} }))`,
    parseCsv,
    "__parseCsv",
    0,
  );
  // The builder's type is Row as written, put in place of the placeholder once parsed.
  if (call.kind === "call") {
    let builder = call.args.pop()!;
    if (builder.kind === "arrow")
      builder.returnType = cloneTypeNode(e.typeArgs[0]!);
    call.args.push(builder);
    if (e.args.length === 2) call.args.push(cloneExpr(e.args[1]!));
  }
  return call;
}

// `toCsv(rows, options?)` of records, string arrays: std's `formatRecords`.
/** @throws {CompileError} */
export function recordsCall(ids: Mut<Ids>, e: Ref<Call>, toCsv: string): Expr {
  let call = helperCall(ids, e, "formatRecords(0)", toCsv, "formatRecords", 0);
  if (call.kind === "call" && e.args.length === 2)
    call.args.push(cloneExpr(e.args[1]!));
  return call;
}

// `toCsv(rows, options?)` of objects or instances: a call of std's `__toCsv` with the fields' names
// as the header and a builder giving each row's cells, an empty value as an empty cell.
/** @throws {CompileError} */
export function objectsCall(
  ids: Mut<Ids>,
  e: Ref<Call>,
  fields: Ref<Field[]>,
  optional: Ref<boolean[]>,
  toCsv: string,
): Expr {
  let names: string[] = [];
  let cells: string[] = [];
  for (let i: usize = 0; i < fields.length; i++) {
    const name = fields[i]!.name;
    names.push(JSON.stringify(name));
    const read = /^[A-Za-z_$][\w$]*$/.test(name)
      ? `r.${name}`
      : `r[${JSON.stringify(name)}]`;
    cells.push(
      optional[i]!
        ? `(${read} === null ? "" : String(${read}!))`
        : `String(${read})`,
    );
  }
  let call = helperCall(
    ids,
    e,
    `__toCsv([${names.join(", ")}], 0, (r) => [${cells.join(", ")}])`,
    toCsv,
    "__toCsv",
    1,
  );
  if (call.kind === "call" && e.args.length === 2)
    call.args.push(cloneExpr(e.args[1]!));
  return call;
}
