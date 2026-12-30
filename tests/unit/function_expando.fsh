// Expando properties assigned to top-level functions (`f.label = "x"` after `function f()`),
// both within a file and across module boundaries, compiled and run with FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

// Compiles a single-file program with the compiler in src/, runs it under FISH_LEAKS=1,
// and asserts zero warnings, zero stderr, exit status 0, and exact stdout.
function runs(name: string, src: string, expected: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-fn-expando-${name}-`));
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
    same(warnings.join("\n"), "", `${name} build warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr`);
    assert(
      ran.status === 0,
      `${name} exited with status ${ran.status ?? -1}`,
    );
    same(text(ran.stdout), expected, `${name} stdout`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

// Compiles a multi-file program (files[0] is the entry point), runs it under FISH_LEAKS=1,
// and asserts exact stdout.
function runsMulti(
  name: string,
  files: [string, string][],
  expected: string,
): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-fn-expando-${name}-`));
    for (const [rel, content] of files) writeFileSync(join(dir, rel), content);
    const entry = join(dir, files[0]![0]);
    const entrySrc = files[0]![1];
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), entry, out))
        warnings.push(formatError(w, entry, entrySrc, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, entry, entrySrc));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} build warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr`);
    assert(
      ran.status === 0,
      `${name} exited with status ${ran.status ?? -1}`,
    );
    same(text(ran.stdout), expected, `${name} stdout`);
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

// Asserts that compiling `src` fails with a CompileError whose message contains `fragment`.
function refuses(name: string, src: string, fragment: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-fn-expando-err-${name}-`));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let got = "";
    try {
      build(cachedSession(), program, out);
    } catch (e) {
      if (e instanceof CompileError) got = `${e.code}: ${e.message}`;
      else assert(false, `${name}: unexpected error: ${e.message}`);
    }
    assert(
      got !== "",
      `${name}: expected compile error containing '${fragment}', but it compiled`,
    );
    assert(
      got.includes(fragment),
      `${name}: expected error containing '${fragment}', got '${got}'`,
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

// Asserts that compiling a multi-file program fails with a CompileError containing `fragment`.
function refusesMulti(
  name: string,
  files: [string, string][],
  fragment: string,
): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-fn-expando-err-${name}-`));
    for (const [rel, content] of files) writeFileSync(join(dir, rel), content);
    const entry = join(dir, files[0]![0]);
    const out = join(dir, name);
    let got = "";
    try {
      build(cachedSession(), entry, out);
    } catch (e) {
      if (e instanceof CompileError) got = `${e.code}: ${e.message}`;
      else assert(false, `${name}: unexpected error: ${e.message}`);
    }
    assert(
      got !== "",
      `${name}: expected compile error containing '${fragment}', but it compiled`,
    );
    assert(
      got.includes(fragment),
      `${name}: expected error containing '${fragment}', got '${got}'`,
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
}

test("top-level expando properties on a function", () => {
  runs(
    "basic",
    `const label = "outer";

function greet(name: string): string {
  return \`\${greet.label}: \${name}\`;
}
greet.label = "hi";
greet.version = 2;
greet.fmt = (s: string): string => \`[\${greet.label} v\${greet.version}] \${s}\`;
greet.meta = { tag: "stable", active: true };

function outerRef(): string {
  return outerRef.label;
}
outerRef.label = label;

const TOP_SUMMARY = \`\${greet.label}-\${greet.version}\`;

function helper(who: string): string {
  return greet.fmt(who);
}

function shadowed(greet: { label: string }): string {
  return greet.label;
}

function main() {
  console.log(greet("world"));
  console.log(greet.label);
  console.log(greet.version);
  console.log(greet.fmt("fish"));
  console.log(greet.meta.tag);
  console.log(greet.meta.active);
  console.log(outerRef());
  console.log(TOP_SUMMARY);
  console.log(helper("nate"));
  console.log(shadowed({ label: "param" }));
}
`,
    "hi: world\nhi\n2\n[hi v2] fish\nstable\ntrue\nouter\nhi-2\n[hi v2] nate\nparam\n",
  );
});

test("expando property on a generic function", () => {
  runs(
    "generic",
    `function id<T>(x: T): T {
  return x;
}
id.tag = "identity";
id.arity = 1;

function main() {
  console.log(id(42));
  console.log(id("ok"));
  console.log(id.tag);
  console.log(id.arity);
}
`,
    "42\nok\nidentity\n1\n",
  );
});

test("exported function with expando properties imported across modules", () => {
  runsMulti(
    "cross_module",
    [
      [
        "main.fsh",
        `import { f, f as g } from "./mod.fsh";

function main() {
  console.log(f(5));
  console.log(f.label);
  console.log(f.version);
  console.log(f.fmt("ok"));
  console.log(g(10));
  console.log(g.label);
}
`,
      ],
      [
        "mod.fsh",
        `export function f(x: i64): i64 {
  return x * f.version;
}
f.label = "scaler";
f.version = 3;
f.fmt = (s: string): string => \`\${f.label}:\${s}\`;
`,
      ],
    ],
    "15\nscaler\n3\nscaler:ok\n30\nscaler\n",
  );
});

test("combining function, namespace, and expando properties", () => {
  runsMulti(
    "with_namespace",
    [
      [
        "main.fsh",
        `import { calc, mixed } from "./lib.fsh";

function local(x: i64): i64 {
  return x + local.a + local.b;
}
namespace local {
  export const a = 1;
}
local.b = 2;

function main() {
  console.log(local(10));
  console.log(local.a);
  console.log(local.b);
  console.log(calc(4));
  console.log(calc.a);
  console.log(calc.b);
  console.log(mixed());
  console.log(mixed.pub);
}
`,
      ],
      [
        "lib.fsh",
        `export function calc(x: i64): i64 {
  return x * calc.a + calc.b;
}
export namespace calc {
  export const a = 10;
}
calc.b = 5;

export function mixed(): i64 {
  return mixed.priv + mixed.pub;
}
namespace mixed {
  export const priv = 100;
}
mixed.pub = 7;
`,
      ],
    ],
    "13\n1\n2\n45\n10\n5\n107\n7\n",
  );
});

test("unexported function expando does not leak through export namespace", () => {
  runsMulti(
    "unexported_fn_export_ns",
    [
      [
        "main.fsh",
        `import { f } from "./lib.fsh";

function main() {
  console.log(f.a);
  console.log(f.run());
}
`,
      ],
      [
        "lib.fsh",
        `function f(): i64 {
  return f.a + f.b;
}
export namespace f {
  export const a = 1;
  export function run(): i64 {
    return f();
  }
}
f.b = 2;
`,
      ],
    ],
    "1\n3\n",
  );

  refusesMulti(
    "unexported_fn_export_ns_leak",
    [
      [
        "main.fsh",
        `import { f } from "./lib.fsh";

function main() {
  console.log(f.b);
}
`,
      ],
      [
        "lib.fsh",
        `function f(): i64 {
  return f.a + f.b;
}
export namespace f {
  export const a = 1;
}
f.b = 2;
`,
      ],
    ],
    "has no member 'b'",
  );
});

test("compile errors for invalid expando assignments", () => {
  refuses(
    "before_declaration",
    `f.label = "x";
function f() {}
function main() {}
`,
    "after its declaration",
  );

  refuses(
    "duplicate_top_level",
    `function f() {}
f.label = "a";
f.label = "b";
function main() {}
`,
    "already assigned to function 'f'",
  );

  refuses(
    "mutate_inside_function",
    `function f() {}
f.label = "a";
function main() {
  f.label = "b";
}
`,
    "const",
  );

  refuses(
    "assign_new_inside_function",
    `function f() {}
function main() {
  f.label = "x";
}
`,
    "can only assign to a variable or a field",
  );

  refuses(
    "assign_inside_top_if",
    `function f() {}
if (true) {
  f.label = "x";
}
function main() {}
`,
    "can only assign to a variable or a field",
  );

  refuses(
    "non_function_const_arrow",
    `const f = (x: i64): i64 => x + 1;
f.label = "x";
function main() {}
`,
    "can only assign to a variable or a field",
  );

  refuses(
    "non_function_enum",
    `enum E {
  A,
}
E.label = "x";
function main() {}
`,
    "an enum can't be used as a value",
  );

  refuses(
    "non_function_class",
    `class C {}
C.label = "x";
function main() {}
`,
    "can only assign to a variable or a field",
  );

  refuses(
    "duplicate_with_namespace_after",
    `function f() {}
namespace f {
  export const a = 1;
}
f.a = 2;
function main() {}
`,
    "conflicts with a member of namespace 'f'",
  );

  refuses(
    "duplicate_with_namespace_before",
    `function f() {}
f.a = 2;
namespace f {
  export const a = 1;
}
function main() {}
`,
    "conflicts with a member of namespace 'f'",
  );

  refuses(
    "duplicate_with_private_namespace_member",
    `function f() {}
namespace f {
  const a = 1;
}
f.a = 2;
function main() {}
`,
    "conflicts with a member of namespace 'f'",
  );

  refuses(
    "compound_assign_existing",
    `function f() {}
f.count = 0;
f.count += 1;
function main() {}
`,
    "const",
  );

  refuses(
    "compound_assign_missing",
    `function f() {}
f.count += 1;
function main() {}
`,
    "can only assign to a variable or a field",
  );

  refuses(
    "computed_key",
    `function f() {}
const k = "label";
f[k] = "x";
function main() {}
`,
    "E0",
  );
});
