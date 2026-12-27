export interface Opens {
  static open(path: string, options?: {
    create?: boolean;
    checkpointPages?: i64;
    readOnly?: boolean;
    wait?: boolean;
  }): this throws IoError;
}

// `other`'s file is the program's third.
macro function away(input: AstStmt): Ast[] {
  let c = quote`T.open("missing/theirs.kv", {})`;
  if (c.kind !== "call") return [input];
  c.start = 2 ** 25 + 5;
  c.end = 2 ** 25 + 9;
  return [
    quote`function ${ident("run")}<${ident("T")} extends Opens>(): void { try { const x = ${c}; } catch { } }`,
  ];
}

@away
function run<T extends Opens>(): void {}

export function go<T extends Opens>(_like: Ref<T>): void {
  run<T>();
}
