// Capabilities a dependency states and the program grants it, through `fishc check` run as the
// native fishc on packages written to a scratch directory of the test's own.
import { spawnSync } from "std:child_process";
import { mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { fishcPath, removed, scratch, text } from "./support.fsh";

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
