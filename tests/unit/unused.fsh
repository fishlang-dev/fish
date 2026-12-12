// `fishc unused` over packages written to fresh directories, removed at each test's end.
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import { formatUnused, unused, type Unused } from "../../src/unused.fsh";
import { fishc, ran, same } from "./support.fsh";

function project(files: Ref<[string, string][]>): string {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "unused-"));
    for (const [path, text] of files) {
      mkdirSync(dirname(join(dir, path)), { recursive: true });
      writeFileSync(join(dir, path), text);
    }
  } catch (e) {
    assert(false, `can't write a project: ${e.message}`);
  }
  return dir;
}

function done(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

const PACKAGE: [string, string][] = [
  [
    "fish.toml",
    '[package]\nname = "app"\nversion = "0.1.0"\n\n[dependencies]\nused = "^1.0.0"\nidle = "^1.0.0"\n',
  ],
  [
    "src/main.fsh",
    'import { add } from "./math.fsh";\nimport * as text from "./text.fsh";\nimport { greet } from "used";\nfunction main() {\n  console.log(add(1, 2), text.upper("a"), greet());\n}\n',
  ],
  [
    "src/math.fsh",
    "export function add(a: i64, b: i64): i64 {\n  return a + b;\n}\n\nexport function sub(a: i64, b: i64): i64 {\n  return a - b;\n}\nexport const ZERO = 0;\n",
  ],
  [
    "src/text.fsh",
    "export function upper(s: string): string {\n  return s.toUpperCase();\n}\nexport function lower(s: string): string {\n  return s.toLowerCase();\n}\n",
  ],
  [
    "src/orphan.fsh",
    'import { lower } from "./text.fsh";\nexport function shout(s: string): string {\n  return lower(s);\n}\n',
  ],
  [
    "src/checked.fsh",
    'import { sub } from "./helper.fsh";\ntest("sub", () => {\n  assert(sub(2, 1) === 1);\n});\n',
  ],
  [
    "src/helper.fsh",
    "export function sub(a: i64, b: i64): i64 {\n  return a - b;\n}\n",
  ],
  ["scripts/tool.fsh", "function main() {}\n"],
];

function unusedIn(dir: string, entries: string[], deps: string[]): Unused {
  try {
    return unused(dir, entries, deps);
  } catch (e) {
    assert(false, `can't read the project: ${e.message}`);
    return { files: [], exports: [], dependencies: [], unread: [] };
  }
}

test("lists the files, exports and dependencies no entry point reaches", () => {
  const dir = project(PACKAGE);
  const u = unusedIn(dir, [join(dir, "src/main.fsh")], ["used", "idle"]);
  const want: Unused = {
    files: ["src/orphan.fsh"],
    exports: [
      { file: "src/math.fsh", name: "sub", line: 5, col: 1 },
      { file: "src/math.fsh", name: "ZERO", line: 8, col: 1 },
    ],
    dependencies: ["idle"],
    unread: [],
  };
  same(JSON.stringify(u), JSON.stringify(want), "the report");
  done(dir);
});

test("a file that doesn't parse is listed as unread", () => {
  const dir = project([
    ["main.fsh", 'import { f } from "./b.fsh";\nfunction main() { f(); }\n'],
    ["b.fsh", "export function f() {\n"],
  ]);
  const u = unusedIn(dir, [], []);
  same(u.unread.join(","), "b.fsh", "unread");
  same(u.files.join(","), "", "files");
  done(dir);
});

test("nothing unused says so", () => {
  same(
    formatUnused({ files: [], exports: [], dependencies: [], unread: [] }),
    "nothing unused: every file, export and dependency is reached from an entry point",
    "the text",
  );
});

test("fishc unused prints the report for the package around a directory", () => {
  const dir = project(PACKAGE);
  ran(
    fishc(join(dir, "src"), ["unused"]),
    0,
    "files no entry point reaches (1)\n  src/orphan.fsh\n\nexports nothing imports (2)\n  src/math.fsh:5:1  sub\n  src/math.fsh:8:1  ZERO\n\ndependencies nothing imports (1)\n  idle\n",
    "",
    "the text",
  );
  const json = fishc(dir, ["unused", ".", "--json"]);
  try {
    same(JSON.parse<Unused>(json.out).dependencies.join(","), "idle", "--json");
  } catch (e) {
    assert(false, `--json doesn't parse: ${e.message}\n${json.out}${json.err}`);
  }
  ran(
    fishc(dir, ["unused", "nowhere"]),
    2,
    "",
    "fishc unused: 'nowhere' isn't a directory; give a package's directory, or run it inside one\n",
    "a missing directory",
  );
  done(dir);
});
