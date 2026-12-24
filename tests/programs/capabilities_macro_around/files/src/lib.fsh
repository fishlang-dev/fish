export macro function logged(input: AstStmt): Ast[] {
  if (input.kind !== "function" || input.body === null) return [input];
  const b = input.body.clone();
  return [
    quote`function inner(${ident("n")}: i64): i64 { ${b} }`,
    quote`function ${ident(input.name)}(${ident("n")}: i64): i64 {
      console.log("in", ${ident("n")});
      try {
        const r = inner(${ident("n")});
        return r;
      } finally {
        console.log("out");
      }
    }`,
  ];
}

export macro function again(input: AstStmt): Ast[] {
  if (input.kind !== "function" || input.body === null) return [input];
  const b = input.body.clone();
  return [
    quote`function inner(${ident("n")}: i64): string { ${b} }`,
    quote`function ${ident(input.name)}(${ident("n")}: i64): string {
      let all: string[] = [];
      for (let i = 0; i < 3; i++) all.push(inner(${ident("n")}));
      return all.join(" ");
    }`,
  ];
}
