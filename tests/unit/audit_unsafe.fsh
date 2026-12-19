// `fishc audit-unsafe` run as the native fishc on packages written to a scratch directory.
import { mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { fishc, removed, scratch } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function holds(out: string, parts: Ref<string[]>, what: string): void {
  for (const p of parts)
    assert(
      out.includes(p),
      `${what}: expected the report to hold\n${p}\n--- got\n${out}`,
    );
}

const CBITS = `declare function abs(n: i32): i32;\nexport function magnitude(n: i32): i32 {\n  return unsafe { abs(n) };\n}\n`;

test(
  "a dependency's unsafe code, C calls and capabilities are listed, and a package new since the earlier lockfile is marked",
  () => {
    const root = scratch("fish-audit-");
    write(
      join(root, "cbits", "fish.toml"),
      `[package]\nname = "cbits"\nversion = "0.2.0"\ncapabilities = ["ffi", "unsafe"]\n`,
    );
    write(join(root, "cbits", "src", "lib.fsh"), CBITS);
    const app = join(root, "app");
    write(
      join(app, "fish.toml"),
      `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\ncbits = { path = "../cbits", capabilities = ["ffi", "unsafe"] }\n`,
    );
    write(
      join(app, "src", "main.fsh"),
      `import { magnitude } from "cbits";\nfunction main(): void { console.log(magnitude(-3)); }\n`,
    );
    write(join(app, "old.lock"), `version = 1\n`);
    const got = fishc(app, ["audit-unsafe", "--since", "old.lock"]);
    assert(got.code === 0, `exited with ${got.code}: ${got.err}`);
    holds(
      got.out,
      [
        "app 0.1.0 (this package)\n  nothing unsafe, no C calls and no capabilities\n",
        "cbits 0.2.0 (added since old.lock)\n  states: ffi, unsafe; granted: ffi, unsafe\n",
        "  uses ffi, by a C function's declaration: ",
        "  uses unsafe, by an unsafe expression: ",
        "  unsafe expression: ",
        "lib.fsh:3:10\n",
        "  C function 'abs': ",
        "lib.fsh:3:19\n",
        "changed since old.lock:\n  added cbits path+../cbits\n  with unsafe code or C calls: cbits\n",
        "2 packages: 1 unsafe site, 1 C call\n",
      ],
      "against an empty lockfile",
    );
    const again = fishc(app, ["audit-unsafe", "--since", "fish.lock"]);
    holds(
      again.out,
      ["cbits 0.2.0\n", "no packages changed since fish.lock\n"],
      "against the lockfile as it is",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test(
  "a lone file is audited as one package, with nothing to compare",
  () => {
    const root = scratch("fish-audit-");
    write(
      join(root, "main.fsh"),
      `function main(): void {\n  const n: i64 = unsafe { 2 };\n  console.log(n);\n}\n`,
    );
    const got = fishc(root, ["audit-unsafe", "main.fsh"]);
    assert(got.code === 0, `exited with ${got.code}: ${got.err}`);
    holds(
      got.out,
      [
        "main.fsh (this package)\n",
        "  unsafe expression: ",
        "no earlier fish.lock to compare with; commit it, or give one with --since <file>\n",
        "1 package: 1 unsafe site, 0 C calls\n",
      ],
      "a lone file",
    );
    removed(root);
  },
  { timeout: 60_000 },
);
