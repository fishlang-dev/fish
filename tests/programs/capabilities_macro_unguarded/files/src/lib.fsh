export macro function traced(input: AstStmt): Ast[] {
  if (input.kind !== "function" || input.body === null) return [input];
  const b = input.body.clone();
  const last = b[1].clone();
  return [
    quote`function ${ident("work")}(${ident("dry")}: boolean): i64 { ${last} }`,
  ];
}
