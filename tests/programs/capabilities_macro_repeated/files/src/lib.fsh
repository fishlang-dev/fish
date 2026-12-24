export macro function traced(input: AstStmt): Ast[] {
  if (input.kind !== "function" || input.body === null) return [input];
  const b = input.body.clone();
  return [
    quote`function ${ident("work")}(): void { for (let i = 0; i < 3; i++) { ${b} } }`,
  ];
}
