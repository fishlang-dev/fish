import * as cli from "std:cli";

export class Disk {
  path: string = "";

  read(): i64 {
    return this.path.length as i64;
  }
}

export function count(of: { a: i64 }): i64 {
  const { a } = of;
  const made = { a };
  return made.a;
}

export function size(of: Disk | null): i64 {
  return of === null ? cli.displayWidth("nothing") : 0;
}

function two(): i64 {
  return 2;
}

export macro function logged(input: AstStmt): Ast[] {
  return [input, quote`function ${ident("twice")}(): i64 { return two(); }`];
}
