// Unit tests for the Fish compiler API: AST projection, symbol extraction, type representation
// and display, diagnostic reporting, file inspection, and std:compiler registration.
import { join } from "std:path";
import { AST } from "../../src/ast.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import {
  inspectFile,
  inspectSource,
  type AstNode,
  type Diagnostic,
  type Symbol,
  type TypeInfo,
} from "../../src/compiler_api.fsh";
import { STD_MODULES } from "../../src/std.fsh";
import { removed, same, scratch, write } from "./support.fsh";

function findSymbol(
  symbols: Ref<Symbol[]>,
  name: string,
  kind?: string,
  parent?: string,
): Ref<Symbol> | undefined {
  for (const s of symbols) {
    if (s.name !== name) continue;
    if (kind !== undefined && s.kind !== kind) continue;
    if (parent !== undefined && s.parent !== parent) continue;
    return s;
  }
  return undefined;
}

test("inspectSource projects AST declarations, spans, docs, and the generated Ast schema", () => {
  const src = [
    "/** Adds two integers. */",
    "export function add(a: i64, b: i64): i64 {",
    "  return a + b;",
    "}",
    "",
    "const answer: i64 = 42;",
    "",
    "function main() {",
    "  console.log(add(answer, 1));",
    "}",
  ].join("\n");

  const view = inspectSource(src, "sample.fsh");
  assert(view.ok, `expected ok program, got ${view.diagnostics.length} diagnostics`);
  same(view.file, "sample.fsh", "file name");
  same(view.ast.file, "sample.fsh", "ast file name");
  assert(view.ast.schema === AST, "ast.schema references src/ast.fsh AST");
  assert(
    view.ast.declarations.length === 3,
    `expected 3 declarations, got ${view.ast.declarations.length}`,
  );

  const addNode: Ref<AstNode> = view.ast.declarations[0]!;
  same(addNode.kind, "function", "add kind");
  same(addNode.name ?? "", "add", "add name");
  assert(addNode.exported, "add exported");
  same(addNode.doc ?? "", "Adds two integers.", "add doc");
  assert(addNode.span.line === 2, `expected line 2, got ${addNode.span.line}`);
  assert(
    addNode.span.column === 8,
    `expected column 8, got ${addNode.span.column}`,
  );
  assert(
    addNode.span.endLine === 4,
    `expected endLine 4, got ${addNode.span.endLine}`,
  );
  assert(addNode.children.length === 2, "add parameter children");
  same(addNode.children[0]!.name ?? "", "a", "first param child");
  same(addNode.children[1]!.name ?? "", "b", "second param child");

  const answerNode: Ref<AstNode> = view.ast.declarations[1]!;
  same(answerNode.kind, "let", "const statement kind");
  same(answerNode.name ?? "", "answer", "const name");
  assert(!answerNode.exported, "const not exported");
});

test("inspectSource extracts functions, classes, interfaces, types, enums, variables, and exports", () => {
  const src = [
    "export interface Named {",
    "  name: string;",
    "  label(): string;",
    "}",
    "",
    "export type Id = string | i64;",
    "",
    "export enum Color {",
    "  Red,",
    "  Green,",
    "  Blue,",
    "}",
    "",
    "/** A 2D point. */",
    "export class Point {",
    "  x: i64;",
    "  y: i64;",
    "  constructor(x: i64, y: i64) {",
    "    this.x = x;",
    "    this.y = y;",
    "  }",
    "  sum(this: Ref<this>): i64 {",
    "    return this.x + this.y;",
    "  }",
    "}",
    "",
    "export const ORIGIN_X: i64 = 0;",
    "export const INFERRED = 42;",
    "",
    "export function greet(name: string): string {",
    "  return `hi ${name}`;",
    "}",
    "",
    "function main() {",
    "  const p = new Point(ORIGIN_X, 2);",
    "  const c = Color.Red;",
    "  const id: Id = 1;",
    "  console.log(p.sum(), c, id, greet(\"fish\"));",
    "}",
  ].join("\n");

  const view = inspectSource(src, "symbols.fsh");
  assert(view.ok, `expected ok program, got diagnostics: ${view.diagnostics.map((d) => d.message).join("; ")}`);

  const iface = findSymbol(view.symbols, "Named", "interface");
  assert(iface !== undefined, "Named interface symbol");
  assert(iface!.exported, "Named exported");
  same(iface!.type.kind, "interface", "Named type kind");

  const idSym = findSymbol(view.symbols, "Id", "type");
  assert(idSym !== undefined, "Id type alias symbol");
  assert(idSym!.exported, "Id exported");
  same(idSym!.type.kind, "union", "Id is union type");

  const colorSym = findSymbol(view.symbols, "Color", "enum");
  assert(colorSym !== undefined, "Color enum symbol");
  assert(colorSym!.exported, "Color exported");
  same(colorSym!.type.kind, "enum", "Color type kind");

  const pointSym = findSymbol(view.symbols, "Point", "class");
  assert(pointSym !== undefined, "Point class symbol");
  assert(pointSym!.exported, "Point exported");
  same(pointSym!.doc ?? "", "A 2D point.", "Point doc");
  same(pointSym!.type.kind, "class", "Point type kind");

  const xField = findSymbol(view.symbols, "x", "field", "Point");
  assert(xField !== undefined, "Point.x field symbol");
  same(xField!.type.kind, "primitive", "Point.x primitive");
  same(xField!.type.display, "i64", "Point.x display");

  const sumMethod = findSymbol(view.symbols, "sum", "method", "Point");
  assert(sumMethod !== undefined, "Point.sum method symbol");
  same(sumMethod!.type.kind, "function", "Point.sum function type");
  assert(
    sumMethod!.type.display.includes("=> i64"),
    `expected Point.sum return i64, got ${sumMethod!.type.display}`,
  );

  const originSym = findSymbol(view.symbols, "ORIGIN_X", "variable");
  assert(originSym !== undefined, "ORIGIN_X variable symbol");
  assert(originSym!.exported, "ORIGIN_X exported");
  same(originSym!.type.display, "i64", "ORIGIN_X display");

  const inferredSym = findSymbol(view.symbols, "INFERRED", "variable");
  assert(inferredSym !== undefined, "INFERRED unannotated const symbol");
  assert(inferredSym!.exported, "INFERRED exported");
  same(inferredSym!.type.kind, "primitive", "INFERRED primitive kind");
  same(inferredSym!.type.display, "i64", "INFERRED resolved to i64");

  const greetSym = findSymbol(view.symbols, "greet", "function");
  assert(greetSym !== undefined, "greet function symbol");
  assert(greetSym!.exported, "greet exported");
  same(greetSym!.type.display, "(name: string) => string", "greet signature display");

  const nameParam = findSymbol(view.symbols, "name", "param", "greet");
  assert(nameParam !== undefined, "greet.name param symbol");
  same(nameParam!.type.display, "string", "greet.name param display");

  assert(view.types.length >= 5, "collected distinct program types");
});

test("inspectSource projects rich Fish types including arrays, tuples, maps, refs, promises, generics, and recursive classes", () => {
  const src = [
    "class Node {",
    "  value: i64;",
    "  next: Node | null;",
    "  constructor(value: i64, next: Node | null) {",
    "    this.value = value;",
    "    this.next = next;",
    "  }",
    "}",
    "",
    "function readRef(s: Ref<string>, xs: Mut<i64[]>): i64 {",
    "  xs.push(s.length as i64);",
    "  return xs.length as i64;",
    "}",
    "",
    "function makeTuple(): [string, i64] {",
    "  return [\"ok\", 1];",
    "}",
    "",
    "function makeMap(): Map<string, i64> {",
    "  let m = new Map<string, i64>();",
    "  m.set(\"a\", 1);",
    "  return m;",
    "}",
    "",
    "async function fetchCount(): Promise<i64> {",
    "  return 7;",
    "}",
    "",
    "function identity<T>(x: T): T {",
    "  return x;",
    "}",
    "",
    "function main() {",
    "  let xs: i64[] = [1, 2];",
    "  const n = new Node(1, null);",
    "  console.log(n.value, readRef(\"hi\", xs), makeTuple()[1], makeMap().size, identity(3));",
    "}",
  ].join("\n");

  const view = inspectSource(src, "types.fsh");
  assert(view.ok, `expected ok program, got: ${view.diagnostics.map((d) => d.message).join("; ")}`);

  const nodeSym = findSymbol(view.symbols, "Node", "class");
  assert(nodeSym !== undefined, "Node class symbol");
  same(nodeSym!.type.kind, "class", "Node kind");
  const nodeType: Ref<TypeInfo> = nodeSym!.type;
  assert(nodeType.kind === "class" && nodeType.fields.length === 2, "Node has 2 fields");

  const refParam = findSymbol(view.symbols, "s", "param", "readRef");
  assert(refParam !== undefined, "s ref param");
  same(refParam!.type.kind, "ref", "s is ref");
  const refType: Ref<TypeInfo> = refParam!.type;
  if (refType.kind === "ref") {
    assert(!refType.mutable, "Ref<string> is immutable");
    same(refType.target.display, "string", "Ref target is string");
  }

  const mutParam = findSymbol(view.symbols, "xs", "param", "readRef");
  assert(mutParam !== undefined, "xs mut param");
  same(mutParam!.type.kind, "ref", "xs is ref");
  const mutType: Ref<TypeInfo> = mutParam!.type;
  if (mutType.kind === "ref") {
    assert(mutType.mutable, "Mut<i64[]> is mutable");
    same(mutType.target.kind, "array", "Mut target is array");
  }

  const tupleFn = findSymbol(view.symbols, "makeTuple", "function");
  assert(tupleFn !== undefined, "makeTuple function");
  const tupleFnType: Ref<TypeInfo> = tupleFn!.type;
  if (tupleFnType.kind === "function") {
    same(tupleFnType.returns.kind, "tuple", "returns tuple");
    same(tupleFnType.returns.display, "[string, i64]", "tuple display");
  }

  const mapFn = findSymbol(view.symbols, "makeMap", "function");
  assert(mapFn !== undefined, "makeMap function");
  const mapFnType: Ref<TypeInfo> = mapFn!.type;
  if (mapFnType.kind === "function") {
    same(mapFnType.returns.kind, "map", "returns map");
    same(mapFnType.returns.display, "Map<string, i64>", "map display");
  }

  const asyncFn = findSymbol(view.symbols, "fetchCount", "function");
  assert(asyncFn !== undefined, "fetchCount function");
  const asyncFnType: Ref<TypeInfo> = asyncFn!.type;
  if (asyncFnType.kind === "function") {
    same(asyncFnType.returns.kind, "promise", "returns promise");
    assert(
      asyncFnType.returns.display.startsWith("Promise<i64>"),
      `expected Promise<i64>, got ${asyncFnType.returns.display}`,
    );
  }

  const genericParam = findSymbol(view.symbols, "x", "param", "identity");
  assert(genericParam !== undefined, "identity.x param");
  same(genericParam!.type.kind, "generic", "identity.x is generic type param");
  same(genericParam!.type.display, "T", "identity.x display");
});

test("inspectSource reports type, borrow, and parse errors as structured Diagnostics", () => {
  // 1. Type error
  const typeErrSrc = [
    "function bad(): i64 {",
    "  return \"not a number\";",
    "}",
    "function main() {",
    "  console.log(bad());",
    "}",
  ].join("\n");
  const typeView = inspectSource(typeErrSrc, "type_err.fsh");
  assert(!typeView.ok, "type error view not ok");
  assert(typeView.diagnostics.length >= 1, "at least one type error diagnostic");
  const td: Ref<Diagnostic> = typeView.diagnostics[0]!;
  same(td.severity, "error", "type error severity");
  assert(td.code.startsWith("E"), `expected error code, got ${td.code}`);
  same(td.span.file, "type_err.fsh", "type error file");
  assert(td.span.line === 2, `expected line 2, got ${td.span.line}`);
  assert(typeView.ast.declarations.length === 2, "AST still populated on type error");

  // 2. Ownership / use-after-move error
  const moveErrSrc = [
    "function consume(xs: i64[]): i64[] {",
    "  return xs;",
    "}",
    "function main() {",
    "  const xs: i64[] = [1, 2, 3];",
    "  const a = consume(xs);",
    "  const b = consume(xs);",
    "  console.log(a.length, b.length);",
    "}",
  ].join("\n");
  const moveView = inspectSource(moveErrSrc, "move_err.fsh");
  assert(!moveView.ok, "move error view not ok");
  assert(moveView.diagnostics.length >= 1, "at least one move error diagnostic");
  const md: Ref<Diagnostic> = moveView.diagnostics[0]!;
  same(md.severity, "error", "move error severity");
  same(md.code, "E0201", "use-after-move error code");
  assert(md.span.line === 7, `expected line 7, got ${md.span.line}`);
  assert(md.notes.length >= 1, "move error includes note pointing to prior move");

  // 3. Parse error
  const parseErrSrc = "const = 1;\n";
  const parseView = inspectSource(parseErrSrc, "parse_err.fsh");
  assert(!parseView.ok, "parse error view not ok");
  assert(parseView.diagnostics.length >= 1, "at least one parse error diagnostic");
  same(parseView.diagnostics[0]!.severity, "error", "parse error severity");
  assert(
    parseView.diagnostics[0]!.span.line === 1,
    `expected line 1, got ${parseView.diagnostics[0]!.span.line}`,
  );
});

test("inspectFile reads and inspects a real Fish source file on disk", () => {
  const dir = scratch("compiler-api-");
  const path = join(dir, "hello.fsh");
  write(
    path,
    [
      "export function square(n: i64): i64 {",
      "  return n * n;",
      "}",
      "function main() {",
      "  console.log(square(5));",
      "}",
    ].join("\n"),
  );
  try {
    const view = inspectFile(path);
    assert(view.ok, "inspectFile ok");
    same(view.file, path, "inspectFile preserves path");
    const sq = findSymbol(view.symbols, "square", "function");
    assert(sq !== undefined, "square symbol found");
    same(sq!.span.file, path, "span file matches path");
    same(sq!.type.display, "(n: i64) => i64", "square type display");
  } catch (e) {
    assert(false, `inspectFile threw: ${e.message}`);
  }
  removed(dir);
});

test("std:compiler is registered with zero capabilities and exports the stable contract types", () => {
  const mod = STD_MODULES["compiler"];
  assert(mod !== undefined, "STD_MODULES has compiler");
  const needs = moduleNeeds("compiler", "*");
  assert(needs !== undefined && needs!.length === 0, "std:compiler requires no capabilities");
  for (const name of [
    "export type Span =",
    "export type AstNode =",
    "export type ProgramAst =",
    "export type TypeInfo =",
    "export type Type =",
    "export type Symbol =",
    "export type Diagnostic =",
    "export type ProgramView =",
  ]) {
    assert(mod!.includes(name), `std:compiler missing ${name}`);
  }
});
