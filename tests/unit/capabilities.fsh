// Capabilities a dependency states and the program grants it, through `fishc check` run as the
// native fishc on packages written to a scratch directory of the test's own.
import { spawnSync } from "std:child_process";
import { mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import {
  fishcPath,
  read,
  removed,
  root,
  same,
  scratch,
  text,
} from "./support.fsh";
import {
  moduleNeeds,
  preludeNames,
  preludeNeeds,
} from "../../src/capabilities.fsh";
import { STD_MODULES, STD_VALUES } from "../../src/std.fsh";

// A check's exit code and the first line of its stderr.
type Got = { code: i64; err: string };

function check(dir: string): Got {
  const run = spawnSync(fishcPath(), ["check"], { cwd: dir });
  return { code: run.status ?? -1, err: text(run.stderr).split("\n")[0] };
}

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

// A package named `name` under `root`, stating `capabilities`, with `deps` and its source.
function pkg(
  root: string,
  name: string,
  capabilities: string,
  deps: string,
  file: string,
  src: string,
): string {
  const dir = join(root, name);
  write(
    join(dir, "fish.toml"),
    `[package]\nname = "${name}"\nversion = "0.1.0"\n${capabilities}\n[dependencies]\n${deps}`,
  );
  write(join(dir, "src", file), src);
  return dir;
}

const READS = `import { readFileSync } from "node:fs";\nexport function load(p: string): string throws IoError { return readFileSync(p, "utf8"); }\n`;
const MAIN = `import { load } from "files";\nfunction main(): void throws IoError { console.log(load("x")); }\n`;

function passes(got: Ref<Got>, what: string): void {
  assert(
    got.code === 0 && got.err === "",
    `${what}: exited with ${got.code}: ${got.err}`,
  );
}

function refuses(got: Ref<Got>, part: string, what: string): void {
  assert(
    got.code !== 0 && got.err.includes(part),
    `${what}: expected an error containing\n${part}\n--- got (exit ${got.code})\n${got.err}`,
  );
}

test(
  "a dependency stating and granted what it uses is checked, and the program itself may use anything",
  () => {
    const root = scratch("fish-caps-");
    pkg(root, "files", `capabilities = ["fs"]`, "", "lib.fsh", READS);
    const app = pkg(
      root,
      "app",
      "",
      `files = { path = "../files", capabilities = ["fs"] }\n`,
      "main.fsh",
      `import { spawnSync } from "node:child_process";\nimport { load } from "files";\nfunction main(): void throws IoError {\n  const _r = spawnSync("true", []);\n  console.log(load("x"));\n}\n`,
    );
    passes(check(app), "granted inline");
    write(
      join(app, "fish.toml"),
      `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies.files]\npath = "../files"\ncapabilities = ["fs", "net"]\n`,
    );
    passes(
      check(app),
      "granted under [dependencies.files], with more than it uses",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a dependency is refused for using what its list leaves out, or anything when it states no list, at the use, naming the package",
  () => {
    const root = scratch("fish-caps-");
    pkg(root, "files", `capabilities = []`, "", "lib.fsh", READS);
    const app = pkg(
      root,
      "app",
      "",
      `files = { path = "../files", capabilities = ["fs"] }\n`,
      "main.fsh",
      MAIN,
    );
    refuses(
      check(app),
      `files/src/lib.fsh:2:65: error[E0910]: the package 'files' uses fs here, by 'readFileSync', which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = ["fs"]`,
      "an unstated fs",
    );
    pkg(root, "files", "", "", "lib.fsh", READS);
    refuses(
      check(app),
      `files/src/lib.fsh:2:65: error[E0910]: the package 'files' uses fs here, by 'readFileSync', and its fish.toml states no capabilities list; add one under [package] naming what it uses, as in capabilities = ["fs"]`,
      "no list stated",
    );
    pkg(
      root,
      "files",
      "",
      "",
      "lib.fsh",
      `export function load(p: string): string { return p; }\n`,
    );
    // With nothing left to throw, main declaring IoError would be warned about.
    pkg(
      root,
      "app",
      "",
      `files = { path = "../files", capabilities = ["fs"] }\n`,
      "main.fsh",
      `import { load } from "files";\nfunction main(): void { console.log(load("x")); }\n`,
    );
    passes(check(app), "no list stated, and nothing used");
    pkg(
      root,
      "files",
      `capabilities = ["fs"]`,
      "",
      "lib.fsh",
      `${READS}export function raw(): i64 { return unsafe { 1 }; }\n`,
    );
    pkg(
      root,
      "app",
      "",
      `files = { path = "../files", capabilities = ["fs"] }\n`,
      "main.fsh",
      MAIN,
    );
    passes(check(app), "an unsafe function the program never reaches");
    const calls = `import { load, raw } from "files";\nfunction main(): void throws IoError { console.log(load("x")); console.log(raw()); }\n`;
    pkg(
      root,
      "app",
      "",
      `files = { path = "../files", capabilities = ["fs"] }\n`,
      "main.fsh",
      calls,
    );
    refuses(
      check(app),
      "error[E0910]: the package 'files' uses unsafe here, by an unsafe expression",
      "an unstated unsafe, reached",
    );
    pkg(
      root,
      "app",
      "",
      `files = { path = "../files", capabilities = ["fs"] }\n`,
      "main.fsh",
      MAIN,
    );
    pkg(
      root,
      "files",
      `capabilities = ["ffi"]`,
      "",
      "lib.fsh",
      `declare function abs(n: i32): i32;\nexport function load(p: string): string { return \`\${abs(1)}\${p}\`; }\n`,
    );
    refuses(
      check(app),
      "error[E0910]: this program doesn't grant the dependency 'files' ffi, which it uses here, by a C function's declaration",
      "a C function reached through a call",
    );
    pkg(
      root,
      "files",
      `capabilities = ["fs"]`,
      "",
      "lib.fsh",
      `${READS}export async function get(): Promise<string> throws AbortError | IoError { const r = await fetch("http://x"); return await r.text(); }\n`,
    );
    passes(check(app), "a fetch in a function nothing calls");
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a dependency the program doesn't grant what it reaches is refused, and a use through its own dependency counts",
  () => {
    const root = scratch("fish-caps-");
    pkg(root, "files", `capabilities = ["fs"]`, "", "lib.fsh", READS);
    const app = pkg(
      root,
      "app",
      "",
      `files = { path = "../files" }\n`,
      "main.fsh",
      MAIN,
    );
    refuses(
      check(app),
      `files/src/lib.fsh:2:65: error[E0910]: this program doesn't grant the dependency 'files' fs, which it uses here, by 'readFileSync'; grant it in fish.toml with capabilities = ["fs"] under [dependencies.files]`,
      "no grant",
    );
    const wrapped = `import { load } from "files";\nexport function wrapped(p: string): string throws IoError { return load(p); }\nexport function plain(): string { return "x"; }\n`;
    pkg(
      root,
      "wrap",
      "",
      `files = { path = "../files" }\n`,
      "lib.fsh",
      wrapped,
    );
    const outer = pkg(
      root,
      "outer",
      "",
      `wrap = { path = "../wrap" }\n`,
      "main.fsh",
      `import { wrapped } from "wrap";\nfunction main(): void throws IoError { console.log(wrapped("x")); }\n`,
    );
    refuses(
      check(outer),
      "error[E0910]: the package 'wrap' uses fs here, through its dependency 'files', by 'readFileSync', and its fish.toml states no capabilities list; add one under [package]",
      "an inherited use with no list",
    );
    pkg(
      root,
      "wrap",
      `capabilities = ["fs"]`,
      `files = { path = "../files" }\n`,
      "lib.fsh",
      wrapped,
    );
    refuses(
      check(outer),
      "error[E0910]: this program doesn't grant the dependency 'wrap' fs, which it uses here, through its dependency 'files', by 'readFileSync'",
      "an inherited use not granted",
    );
    write(
      join(outer, "fish.toml"),
      `[package]\nname = "outer"\nversion = "0.1.0"\n[dependencies]\nwrap = { path = "../wrap", capabilities = ["fs"] }\n`,
    );
    passes(check(outer), "an inherited use granted");
    write(
      join(outer, "src", "main.fsh"),
      `import { plain } from "wrap";\nfunction main(): void { console.log(plain()); }\n`,
    );
    write(
      join(outer, "fish.toml"),
      `[package]\nname = "outer"\nversion = "0.1.0"\n[dependencies]\nwrap = { path = "../wrap" }\n`,
    );
    passes(
      check(outer),
      "only the part of the dependency that reaches nothing",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "fishc capabilities lists what the program and each dependency reach, and what changed since a saved report",
  () => {
    const root = scratch("fish-caps-");
    pkg(root, "files", "", "", "lib.fsh", READS);
    const app = pkg(
      root,
      "app",
      "",
      `files = { path = "../files", capabilities = ["fs"] }\n`,
      "main.fsh",
      MAIN,
    );
    const listed = spawnSync(fishcPath(), ["capabilities"], { cwd: app });
    const lines = text(listed.stdout).trim().split("\n");
    assert(
      listed.status === 0,
      `exited with ${listed.status ?? -1}: ${text(listed.stderr)}`,
    );
    assert(
      lines.length === 2 &&
        lines[0].startsWith("app 0.1.0: fs (") &&
        lines[1].startsWith("files 0.1.0: fs (") &&
        lines[1].includes("by 'readFileSync'"),
      `got\n${lines.join("\n")}`,
    );
    const saved = spawnSync(fishcPath(), ["capabilities", "--json"], {
      cwd: app,
    });
    write(join(app, "caps.json"), text(saved.stdout));
    const same = spawnSync(
      fishcPath(),
      ["capabilities", "--since", "caps.json"],
      { cwd: app },
    );
    assert(
      text(same.stdout).trim() === "no capability changed since caps.json",
      `got ${text(same.stdout)}`,
    );
    pkg(
      root,
      "files",
      "",
      "",
      "lib.fsh",
      `${READS}export function raw(): i64 { return unsafe { 1 }; }\n`,
    );
    write(
      join(app, "src", "main.fsh"),
      `import { load, raw } from "files";\nfunction main(): void throws IoError { console.log(load("x")); console.log(raw()); }\n`,
    );
    const changed = spawnSync(
      fishcPath(),
      ["capabilities", "--since", "caps.json"],
      { cwd: app },
    );
    const diff = text(changed.stdout).trim().split("\n");
    assert(
      diff.length === 2 &&
        diff[0].startsWith("+ app: unsafe (") &&
        diff[1].startsWith("+ files: unsafe ("),
      `got\n${diff.join("\n")}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);

// The names a std module's source exports.
function namesIn(src: string): string[] {
  let names: string[] = [];
  for (const m of src.matchAll(
    /^export (?:abstract )?(?:async )?(?:function\*?|class|const|let) +([A-Za-z_$][\w$]*)/gm,
  ))
    names.push(m[1]);
  for (const m of src.matchAll(/^export \{([^}]*)\}/gm))
    for (const part of m[1].split(",")) {
      const words = part.trim().split(" ");
      if (words[0] !== "" && words[0] !== "type")
        names.push(words[words.length - 1]);
    }
  return names;
}

test("every std module, Bun member and prelude name says which capabilities it needs", () => {
  let missing: string[] = [];
  for (const module of Object.keys(STD_MODULES)) {
    if (moduleNeeds(module, "*") === undefined) missing.push(module);
    // A module listed whole answers for any name; one listed by member only for those it lists.
    let members = namesIn(STD_MODULES[module]!);
    const values = STD_VALUES[module];
    if (values !== undefined)
      for (const name of Object.keys(values!)) members.push(name);
    for (const name of members)
      if (moduleNeeds(module, name) === undefined)
        missing.push(`${module}.${name}`);
  }
  for (const name of preludeNames())
    if (!name.startsWith("__") && preludeNeeds(name) === undefined)
      missing.push(name);
  // The built-ins that are values, and the sockets, whose methods are the checker's.
  const builtins = read(join(root(), "src/std/builtins.d.ts"));
  for (const m of builtins.matchAll(
    /^declare (?:function|var|class) ([\w$]+)|^interface ([\w$]+) \{\}/gm,
  )) {
    const name = m[1] ?? m[2] ?? "";
    if (preludeNeeds(name) === undefined) missing.push(name);
  }
  same(missing.join(" "), "", "std's names no table in capabilities.fsh has");
  assert(
    preludeNames().size > 100 && preludeNames().has("fetch"),
    "std's prelude names were read",
  );
});

// A class with no private member can be made by an object literal wherever a type naming it is.
test("no type of std names a class that reaches outside and can be made by an object literal", () => {
  let made: string[] = [];
  const modules = Object.keys(STD_MODULES);
  for (const module of modules)
    for (const c of STD_MODULES[module]!.matchAll(
      /^export class (\w+)[^\n]*\{\n(.*?)^\}/gms,
    ))
      if (
        (moduleNeeds(module, c[1]) ?? []).length > 0 &&
        !/^  (?:readonly )?(?:private |#)/m.test(c[2])
      )
        made.push(c[1]);
  assert(made.includes("ShellPromise"), `classes were read: ${made.join(" ")}`);
  let named: string[] = [];
  for (const module of modules)
    for (const t of STD_MODULES[module]!.matchAll(
      /^export (?:type|interface) (\w+)[^;{]*(?:\{.*?^\}|;)/gms,
    ))
      for (const word of t[0].split(/\W+/))
        if (
          made.includes(word) &&
          (moduleNeeds(module, t[1]) ?? []).length === 0
        )
          named.push(`${module}.${t[1]} names ${word}`);
  same(named.join(", "), "", "std's types naming one");
});

test("a part of std is held to what it needs, however it is imported", () => {
  const needs = (module: string, name: string): string => {
    const found = moduleNeeds(module, name);
    return found === undefined ? "unknown" : found.join(" ");
  };
  same(needs("Bun", "$"), "spawn", "Bun's shell");
  same(needs("cli", "openExternal"), "spawn", "a browser opened");
  same(needs("cli", "table"), "unknown", "a member std doesn't have");
  same(needs("kv", "KvStore"), "fs", "the key-value store");
  same(needs("http", "createServer"), "net", "node:http's server");
  same(needs("math", "gcd"), "", "arithmetic");
  same(needs("process", "*"), "spawn fs net", "a module whole");
  same(needs("nothing", "x"), "unknown", "no such module");
});

// `src` as the dependency of a program calling its `one`, stating no capabilities.
function contained(src: string): Got {
  const dir = scratch("fish-caps-");
  pkg(dir, "dep", `capabilities = []`, "", "lib.fsh", src);
  const app = pkg(
    dir,
    "app",
    "",
    `dep = { path = "../dep" }\n`,
    "main.fsh",
    `import { one } from "dep";\nfunction main(): void { one(); }\n`,
  );
  const got = check(app);
  removed(dir);
  return got;
}

test(
  "a dependency is refused for each part of std that reaches outside, and not for the rest",
  () => {
    const cases: [string, string, string][] = [
      ["fs", "KvStore", `import { KvStore } from "std:kv";`],
      ["fs", "Mmap", `import { Mmap } from "std:mmap";`],
      ["net", "createServer", `import { createServer } from "node:http";`],
      ["net", "lookup", `import { lookup } from "node:dns/promises";`],
      ["spawn", "openExternal", `import { openExternal } from "std:cli";`],
      ["net", "WebSocket", ""],
      ["net", "UnixStream", ""],
      ["net", "EventSource", ""],
    ];
    for (const [need, name, from] of cases) {
      const used =
        name === "UnixStream"
          ? `async () => { try { const _s = await UnixStream.connect("/x"); } catch { } }`
          : name === "KvStore" || name === "Mmap"
            ? `() => { try { const _s = ${name}.open("/x"); } catch { } }`
            : name === "WebSocket" || name === "EventSource"
              ? `() => { const _s = new ${name}("ws://x"); }`
              : name;
      refuses(
        contained(
          `${from}\nexport function one(): void { const _f = ${used}; }\n`,
        ),
        `the package 'dep' uses ${need} here, by '${name}'`,
        name,
      );
    }
    refuses(
      contained(
        `import { $ } from "bun";\nexport function one(): void { const _r = $\`true\`; }\n`,
      ),
      "the package 'dep' uses spawn here, by importing 'bun'",
      "Bun's shell",
    );
    const from = `import { existsSync } from "node:fs";\nfunction look(): boolean { return existsSync("/"); }\n`;
    const one = `export function one(): void {}\n`;
    for (const made of [
      "const found = look();",
      "const found = [look()];",
      "namespace N { export const found = look(); }",
    ])
      refuses(
        contained(`${from}${made}\n${one}`),
        "the package 'dep' uses fs here, by 'existsSync'",
        made,
      );
    for (const made of [
      "const later = () => look();",
      "const later = lazy(() => look());",
      "namespace N { export function later(): boolean { return look(); } }",
    ])
      passes(contained(`${from}${made}\n${one}`), made);
    passes(
      contained(
        `import { gcd } from "std:math";\nimport * as cli from "std:cli";\nimport { parseDotenv } from "std:env";\nexport function one(): void { console.log(gcd(4, 6), cli.displayWidth("x"), parseDotenv("").size); }\n`,
      ),
      "pure parts of std, one of a module that also starts processes",
    );
  },
  { timeout: 120_000 },
);
