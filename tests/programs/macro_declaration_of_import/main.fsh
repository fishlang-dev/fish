// expect: class Circle, typeAlias Size 1 small
// declarationOf follows an import, under its alias, and a re-export to the file declaring the name.
import { declarationOf } from "std:comptime";
import { Circle as Round } from "./shapes.fsh";
import { Size } from "./again.fsh";
function described(name: string): string {
  const d = declarationOf(name);
  if (d === null) return "null";
  if (d.kind === "class") return "class " + (d.name === null ? "" : d.name);
  if (d.kind === "typeAlias") return "typeAlias " + d.name;
  return d.kind;
}
macro function report(input: AstStmt): Ast[] {
  const text: AstExpr = { kind: "string", value: described("Round") + ", " + described("Size"), start: 0, end: 0 };
  return [input, quote`function ${ident("names")}(): string { return ${text}; }`];
}
@report function base() {}
function main() {
  const s: Size = "small";
  console.log(names(), new Round().r, s);
}
