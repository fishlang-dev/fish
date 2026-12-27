export macro function traced(input: AstStmt): Ast[] {
  return [
    input,
    quote`function ${ident("decodeURI")}(s: string): string { return "theirs"; }`,
  ];
}
