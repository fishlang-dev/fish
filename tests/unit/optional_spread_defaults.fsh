// Optional fields spread over defaults and Partial<T> patches.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { jsModule } from "../../src/jsgen.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-opt-spread-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, [], { env: { FISH_LEAKS: "1" } });
    const err = decode(ran.stderr);
    const stdout = decode(ran.stdout);
    assert(
      ran.status === 0,
      `${name} exited with ${ran.status ?? -1} (signal: ${ran.signal ?? "none"}):\nstdout:\n${stdout}\nstderr:\n${err}`,
    );
    same(err, "", `${name} stderr`);
    return stdout;
  } finally {
    removed(dir);
  }
}

test("defaults with optional spread keep plain field types and preserve defaults when absent or undefined", () => {
  const out = runProgram(
    "defaults-options",
    `
type Options = {
  port?: i64;
  host?: string;
  tls?: boolean;
};

function resolve(options: Options): { port: i64; host: string; tls: boolean } {
  const cfg = { port: 80, host: "localhost", tls: false, ...options };
  // Plain non-optional types: arithmetic and string methods work without unwrapping.
  const nextPort: i64 = cfg.port + 1;
  const hostLen: usize = cfg.host.length;
  console.log(\`\${cfg.port},\${nextPort},\${cfg.host},\${hostLen},\${cfg.tls}\`);
  return cfg;
}

function main() {
  resolve({});
  resolve({ port: 443, tls: true });
  resolve({ port: 0, host: "" });
  resolve({ port: undefined, host: "example.com" });
  const maybePort: i64 | undefined = undefined;
  const maybeHost: string | undefined = "api." + "local";
  resolve({ port: maybePort, host: maybeHost });
}
`,
  );
  same(
    out,
    [
      "80,81,localhost,9,false",
      "443,444,localhost,9,true",
      "0,1,,0,false",
      "80,81,example.com,11,false",
      "80,81,api.local,9,false",
      "",
    ].join("\n"),
    "defaults + optional spread",
  );
});

test("Partial<User> spread over User preserves plain types and handles droppable fields with zero leaks", () => {
  const out = runProgram(
    "partial-user",
    `
type User = {
  id: i64;
  name: string;
  tags: string[];
  note: string | undefined;
};

function applyPatch(user: Ref<User>, patch: Partial<User>): User {
  return { ...user, ...patch };
}

function makePatch(
  counter: Mut<{ calls: i64 }>,
  name?: string,
  tags?: string[],
): Partial<User> {
  counter.calls++;
  return { name, tags };
}

function main() {
  let counter = { calls: 0 };
  const u: User = {
    id: 7,
    name: "alice" + "-1",
    tags: ["admin", "ops"],
    note: "initial",
  };

  const u1: User = applyPatch(u, {});
  const u2: User = applyPatch(u, { name: "bob" + "-2" });
  const u3: User = applyPatch(u, { tags: ["guest"], note: "updated" });
  const u4: User = applyPatch(u, { name: undefined, tags: undefined });

  // Fresh temporary spread must evaluate once and drop overridden defaults without leaks.
  const u5: User = { ...u, ...makePatch(counter, "carol" + "-3", ["dev"]) };
  const u6: User = { ...u, ...makePatch(counter, undefined, undefined) };
  // Later required property after optional temporary spread still drops unused temporary fields.
  const u7: User = {
    ...u,
    ...makePatch(counter, "ignored", ["x"]),
    name: "forced",
  };

  console.log(\`\${u1.id}:\${u1.name}:\${u1.tags.join(",")}\`);
  console.log(\`\${u2.id}:\${u2.name}:\${u2.tags.join(",")}\`);
  console.log(\`\${u3.id}:\${u3.name}:\${u3.tags.join(",")}:\${u3.note ?? "none"}\`);
  console.log(\`\${u4.id}:\${u4.name}:\${u4.tags.join(",")}\`);
  console.log(\`\${u5.id}:\${u5.name}:\${u5.tags.join(",")}\`);
  console.log(\`\${u6.id}:\${u6.name}:\${u6.tags.join(",")}\`);
  console.log(\`\${u7.id}:\${u7.name}:\${u7.tags.join(",")}\`);
  console.log(\`calls=\${counter.calls}\`);
}
`,
  );
  same(
    out,
    [
      "7:alice-1:admin,ops",
      "7:bob-2:admin,ops",
      "7:alice-1:guest:updated",
      "7:alice-1:admin,ops",
      "7:carol-3:dev",
      "7:alice-1:admin,ops",
      "7:forced:x",
      "calls=3",
      "",
    ].join("\n"),
    "Partial<User> patch spread",
  );
});

test("chained optional spreads, shorthand defaults, and numeric literal adaptation", () => {
  const out = runProgram(
    "chained-and-adapted",
    `
type Config = {
  port: u16;
  host: string;
};

type Layer = {
  port?: i64;
  host?: string;
};

function main() {
  const l1: Layer = { port: 8080, host: "l1." + "local" };
  const l2: Layer = { port: undefined, host: "l2." + "local" };
  const l3: Layer = { port: 9090 };
  const port: i64 = 80;

  const r1 = { port, host: "base", ...l1, ...l2 };
  const r2 = { port, host: "base", ...l1, ...l3 };
  const r3 = { ...l1, ...l2 };

  // Integer literal default adapts to u16 even when followed by Partial<Config>.
  const patch: Partial<Config> = {};
  const c1: Config = { port: 80, host: "a", ...patch };
  const patch2: Partial<Config> = { port: 443 };
  const c2: Config = { port: 80, host: "a", ...patch2 };

  // A required nullable field (no ?) unconditionally replaces the default.
  const req: { port: i64 | undefined } = { port: undefined };
  const r4 = { port: 80, ...req };

  console.log(\`\${r1.port}:\${r1.host}\`);
  console.log(\`\${r2.port}:\${r2.host}\`);
  console.log(\`\${r3.port ?? -1}:\${r3.host ?? "none"}\`);
  console.log(\`\${c1.port}:\${c1.host}\`);
  console.log(\`\${c2.port}:\${c2.host}\`);
  console.log(\`\${r4.port === undefined}\`);
}
`,
  );
  same(
    out,
    [
      "8080:l2.local",
      "9090:l1.local",
      "8080:l2.local",
      "80:a",
      "443:a",
      "true",
      "",
    ].join("\n"),
    "chained optional spreads and adaptation",
  );
});

test("jsgen filters undefined and null optional fields when spreading over defaults", () => {
  const src = [
    "type Options = { port?: i64; host?: string };",
    "function resolve(options: Options) {",
    '  return { port: 80, host: "a", ...options };',
    "}",
    "function main() {",
    "  console.log(resolve({}).port);",
    "}",
  ].join("\n");
  let js = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    js = jsModule(checked, {
      src,
      file: "optional_spread_defaults_js.fsh",
      sources: [],
      release: false,
      library: false,
    }).js;
  } catch (e) {
    assert(false, `jsModule failed: ${e.message}`);
  }
  assert(
    js.includes('delete $fshR["port"]') && js.includes('delete $fshR["host"]'),
    `expected emitted JS to omit undefined/null optional spread fields:\n${js}`,
  );
});
