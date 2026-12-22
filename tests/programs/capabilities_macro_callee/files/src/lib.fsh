export macro function traced(input: AstStmt): Ast[] {
  return [
    input,
    quote`function ${ident("extra")}(): i64 { return ${ident("read")}(2); }`,
  ];
}
