// Doc comments: the last `/** ... */` comment before a declaration or member is kept on it as
// `doc`, its markers and leading `*`s taken off, which a macro reads from the tree it's given.
// case: doc_comment_on_function
// expect: Adds one to n.
// expect: @param n the number
// expect: 2
macro function described(input: AstStmt): Ast[] {
  let text = "none";
  if (input.kind === "function" && input.doc !== undefined) text = input.doc!;
  const lit: AstExpr = { kind: "string", value: text, start: 0, end: 0 };
  return [input, quote`function ${ident("docOf")}(): string { return ${lit}; }`];
}
/**
 * Adds one to n.
 * @param n the number
 */
@described function inc(n: i64): i64 { return n + 1; }
function main() {
  console.log(docOf());
  console.log(inc(1));
}
// case: doc_comment_nearest
// expect: second|none|none|none|kept
macro function described(input: AstStmt): Ast[] {
  let text = "none";
  if (input.kind === "function" && input.doc !== undefined) text = input.doc!;
  const lit: AstExpr = { kind: "string", value: text, start: 0, end: 0 };
  const name = input.kind === "function" ? `${input.name}Doc` : "other";
  return [input, quote`function ${ident(name)}(): string { return ${lit}; }`];
}
/** first */
/** second */
@described function a() {}
/* plain */
@described function b() {}
/**/
@described function c() {}
/** belongs to g */
function g() {}
@described function d() {}
/** kept */
// a line comment between
@described function e() {}
function main() {
  g();
  console.log(`${aDoc()}|${bDoc()}|${cDoc()}|${dDoc()}|${eDoc()}`);
}
// case: doc_comment_on_members
// expect: A point.|-|The x.|Moves it.
// expect: Colors.|Warm.|-
// expect: Named.|The name.|Greets.
// expect: An id.
macro function listed(input: AstStmt): Ast[] {
  let text = "";
  if (input.kind === "class") {
    text = input.doc ?? "-";
    for (const m of input.members) text += "|" + (m.doc ?? "-");
  } else if (input.kind === "enum") {
    text = input.doc ?? "-";
    for (const m of input.members) text += "|" + (m.doc ?? "-");
  } else if (input.kind === "interface") {
    text = input.doc ?? "-";
    for (const m of input.members) {
      if (m.kind === "property") text += "|" + (m.doc ?? "-");
      else if (m.kind === "method") text += "|" + (m.doc ?? "-");
    }
  } else if (input.kind === "typeAlias") text = input.doc ?? "-";
  const lit: AstExpr = { kind: "string", value: text, start: 0, end: 0 };
  const name = input.kind === "class" || input.kind === "enum" || input.kind === "interface" || input.kind === "typeAlias" ? `${input.name ?? ""}Docs` : "other";
  return [input, quote`function ${ident(name)}(): string { return ${lit}; }`];
}
/** A point. */
@listed class Point {
  y: i64 = 0;
  /** The x. */
  x: i64 = 0;
  /** Moves it. */
  move(): void {}
}
/** Colors. */
@listed enum Color {
  /** Warm. */
  Red,
  Blue,
}
/** Named. */
@listed interface Named {
  /** The name. */
  name: string;
  /** Greets. */
  greet(): string;
}
/** An id. */
@listed type Id = i64;
function main() {
  console.log(PointDocs());
  console.log(ColorDocs());
  console.log(NamedDocs());
  console.log(IdDocs());
}
