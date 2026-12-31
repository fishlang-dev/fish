// Type annotations on catch parameters: `unknown` and `any` are accepted while keeping
// the thrown type Fish infers from the `try` block; all other annotations are refused.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { format } from "../../src/printer.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-catch-ann-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr`);
    assert(ran.status === 0, `${name} exit code`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

function checkFails(
  src: string,
  expectedCode: string,
  expectedText: string,
  what: string,
): void {
  let code = "";
  let msg = "";
  try {
    analyze(cachedSession(), src, "test.fsh");
  } catch (e) {
    if (e instanceof CompileError) {
      code = e.code;
      msg = e.message;
    } else assert(false, `${what}: unexpected error ${e.message}`);
  }
  same(code, expectedCode, `${what} code`);
  assert(
    msg.includes(expectedText),
    `${what}: expected message containing ${JSON.stringify(expectedText)}, got ${JSON.stringify(msg)}`,
  );
}

test("catch (e: unknown) keeps single thrown type and narrows unions with instanceof", () => {
  const src = `
class AuthError {
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

class NetError {
  code: i64;
  constructor(code: i64) {
    this.code = code;
  }
}

function failAuth(): void throws AuthError {
  throw new AuthError("denied");
}

function failEither(flag: boolean): void throws AuthError | NetError {
  if (flag) throw new AuthError("bad token");
  throw new NetError(503);
}

function main(): void {
  try {
    failAuth();
  } catch (e: unknown) {
    console.log("single:" + e.message);
  }

  try {
    failAuth();
  } catch ({ message }: unknown) {
    console.log("destructured:" + message);
  }

  for (const flag of [true, false]) {
    try {
      failEither(flag);
    } catch (e: unknown) {
      if (e instanceof AuthError) {
        console.log("auth:" + e.message);
      } else {
        console.log("net:" + String(e.code));
      }
    }
  }
}
`;
  same(
    runCompiled("catch_unknown", src),
    "single:denied\ndestructured:denied\nauth:bad token\nnet:503\n",
    "catch (e: unknown) runtime output",
  );
});

test("catch (e: any) keeps single thrown type and narrows unions with instanceof", () => {
  const src = `
class AuthError {
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

class NetError {
  code: i64;
  constructor(code: i64) {
    this.code = code;
  }
}

function failAuth(): void throws AuthError {
  throw new AuthError("denied");
}

function failEither(flag: boolean): void throws AuthError | NetError {
  if (flag) throw new AuthError("bad token");
  throw new NetError(504);
}

function main(): void {
  try {
    failAuth();
  } catch (e: any) {
    console.log("single:" + e.message);
  }

  for (const flag of [true, false]) {
    try {
      failEither(flag);
    } catch (e: any) {
      if (e instanceof AuthError) {
        console.log("auth:" + e.message);
      } else {
        console.log("net:" + String(e.code));
      }
    }
  }
}
`;
  same(
    runCompiled("catch_any", src),
    "single:denied\nauth:bad token\nnet:504\n",
    "catch (e: any) runtime output",
  );
});

test("non-throwing try with catch (e: unknown) or catch (e: any) reports E0603 not E0004", () => {
  checkFails(
    `function main(): void { try { const x: i64 = 1; if (x === 2) console.log("no"); } catch (e: unknown) { console.log(e); } }`,
    "E0603",
    "nothing in this 'try' can throw",
    "non-throwing try with unknown",
  );
  checkFails(
    `function main(): void { try { const x: i64 = 1; if (x === 2) console.log("no"); } catch (e: any) { console.log(e); } }`,
    "E0603",
    "nothing in this 'try' can throw",
    "non-throwing try with any",
  );
});

test("other catch parameter annotations are refused with E0004", () => {
  const header = `
class MyError {
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}
function boom(): void throws MyError {
  throw new MyError("boom");
}
`;
  checkFails(
    `${header}function main(): void { try { boom(); } catch (e: Error) { console.log(e.message); } }`,
    "E0004",
    "'unknown' or 'any'",
    "catch (e: Error)",
  );
  checkFails(
    `${header}function main(): void { try { boom(); } catch (e: string) { console.log(e); } }`,
    "E0004",
    "'unknown' or 'any'",
    "catch (e: string)",
  );
  checkFails(
    `${header}function main(): void { try { boom(); } catch (e: i64) { console.log(e); } }`,
    "E0004",
    "'unknown' or 'any'",
    "catch (e: i64)",
  );
  checkFails(
    `${header}function main(): void { try { boom(); } catch (e: unknown[]) { console.log(e); } }`,
    "E0004",
    "'unknown' or 'any'",
    "catch (e: unknown[])",
  );
  checkFails(
    `${header}function main(): void { try { boom(); } catch (e: unknown | string) { console.log(e); } }`,
    "E0004",
    "'unknown' or 'any'",
    "catch (e: unknown | string)",
  );
  checkFails(
    `${header}function main(): void { try { boom(); } catch (e: unknown<string>) { console.log(e); } }`,
    "E0004",
    "'unknown' or 'any'",
    "catch (e: unknown<string>)",
  );
  checkFails(
    `${header}function main(): void { try { boom(); } catch ({ message }: Error) { console.log(message); } }`,
    "E0004",
    "'unknown' or 'any'",
    "catch ({ message }: Error)",
  );
});

test("formatting round-trips catch (e: unknown) and catch (e: any)", () => {
  const cases: [string, string][] = [
    [
      "try { a(); } catch (e: unknown) { b(e); }",
      "try {\n  a();\n} catch (e: unknown) {\n  b(e);\n}\n",
    ],
    [
      "try { a(); } catch (e: any) { b(e); }",
      "try {\n  a();\n} catch (e: any) {\n  b(e);\n}\n",
    ],
  ];
  for (const [input, want] of cases) {
    try {
      const once = format(input);
      same(once, want, "format output");
      const twice = format(once);
      same(twice, once, "format idempotent");
    } catch (e) {
      assert(false, e.message);
    }
  }
});
