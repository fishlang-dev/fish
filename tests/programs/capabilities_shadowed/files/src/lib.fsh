export function byParam(fetch: (url: string) => i64): i64 {
  return fetch("url");
}

export function byConst(text: string): i64 {
  const process = { kill: (of: string) => of.length as i64 };
  return process.kill(text);
}

export function byLoop(sizes: i64[]): i64 {
  let sum = 0;
  for (const http of sizes) sum += http;
  return sum;
}

class Pages {
  static(path: string): i64 {
    return path.length as i64;
  }
}

export function byMethod(path: string): i64 {
  return new Pages().static(path);
}

export macro function logged(input: AstStmt): Ast[] {
  return [
    input,
    quote`function ${ident("again")}(): void { ${ident("risky")}(); }`,
  ];
}
