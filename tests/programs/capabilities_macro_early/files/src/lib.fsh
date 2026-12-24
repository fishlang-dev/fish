export macro function checked(input: AstStmt): Ast[] {
  if (input.kind !== "function" || input.body === null) return [input];
  const b = input.body.clone();
  return [
    quote`function ${ident(input.name)}(${ident("n")}: i64): i64 throws Error {
      if (${ident("n")} < 0) throw new Error("n is negative");
      ${b}
    }`,
  ];
}

export macro function skipped(input: AstStmt): Ast[] {
  if (input.kind !== "function" || input.body === null) return [input];
  const b = input.body.clone();
  return [
    quote`function ${ident(input.name)}(${ident("n")}: i64): i64 {
      if (${ident("n")} === 0) return 0;
      ${b}
    }`,
  ];
}

export macro function wrapped(input: AstStmt): Ast[] {
  if (input.kind !== "function" || input.body === null) return [input];
  const b = input.body.clone();
  return [
    quote`function ${ident(input.name)}(${ident("n")}: i64): i64 throws Error {
      try {
        ${b}
      } catch (e) {
        throw new Error("wrapped: " + e.message);
      }
    }`,
  ];
}
