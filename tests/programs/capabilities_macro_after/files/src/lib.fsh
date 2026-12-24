export macro function failing(input: AstStmt): Ast[] {
  if (input.kind !== "function" || input.body === null) return [input];
  const b = input.body.clone();
  return [
    quote`function ${ident("work")}(): void throws Error { ${b}; throw new Error("once more"); }`,
  ];
}
