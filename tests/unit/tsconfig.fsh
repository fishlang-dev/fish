// tsconfig.json as the migration lint reads it. Each test that writes files makes its own
// directory and removes it at its end.
import {
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import {
  aliasOf,
  findTsConfig,
  matchPath,
  plainJson,
  readTsConfig,
  tsOptions,
} from "../../src/tsconfig.fsh";
import { same } from "./support.fsh";

// A fresh directory holding `files`, by its real path.
function project(files: Ref<[string, string][]>): string {
  try {
    const top = realpathSync(mkdtempSync(join(tmpdir(), "fish-tsconfig-")));
    for (const [path, text] of files) {
      mkdirSync(dirname(join(top, path)), { recursive: true });
      writeFileSync(join(top, path), text);
    }
    return top;
  } catch (e) {
    assert(false, `can't write the project: ${e.message}`);
    return "";
  }
}

function done(top: string): void {
  try {
    rmSync(top, { recursive: true, force: true });
  } catch (_e) {}
}

test("comments and trailing commas are dropped, and strings kept whole", () => {
  same(
    plainJson('{\n  // a comment\n  "a": "x // y", /* b */ "b": [1, 2,],\n}\n'),
    '{\n  \n  "a": "x // y",  "b": [1, 2]\n}\n',
    "plain",
  );
  same(
    plainJson('{ "a": "q\\"/*", }'),
    '{ "a": "q\\"/*" }',
    "an escaped quote",
  );
});

function matched(patterns: string[], specifier: string): string {
  const m = matchPath(patterns, specifier);
  return m === undefined ? "none" : `${m.pattern} ${m.star}`;
}

test("a path pattern matches as TypeScript picks one: the same text, else the longest prefix", () => {
  const patterns = ["@/*", "@/lib/*", "exact", "*.css"];
  same(matched(patterns, "@/lib/db"), "@/lib/* db", "the longest prefix");
  same(matched(patterns, "@/x"), "@/* x", "the shorter");
  same(matched(patterns, "exact"), "exact ", "the same text");
  same(matched(["*"], "react"), "* react", "everything");
  same(matched(patterns, "react"), "none", "no pattern");
});

test("a config's options are merged over those it extends, paths kept relative to where they are written", () => {
  const top = project([
    [
      "base/tsconfig.base.json",
      '{ "compilerOptions": { "strict": true, "baseUrl": ".", "paths": { "@/*": ["src/*"] } } }',
    ],
    [
      "app/tsconfig.json",
      '{\n  // the app\n  "extends": "../base/tsconfig.base",\n  "compilerOptions": { "noUncheckedIndexedAccess": true, },\n}\n',
    ],
    [
      "app/src/main.ts",
      'import { db } from "@/db";\nimport { lib } from "@/lib";\nimport { gone } from "@/gone";\n',
    ],
    ["base/src/db.ts", "export const db = 1;\n"],
    ["base/src/lib/index.ts", "export const lib = 1;\n"],
  ]);
  try {
    same(
      findTsConfig(join(top, "app/src")) ?? "",
      join(top, "app/tsconfig.json"),
      "found",
    );
    const c = readTsConfig(join(top, "app/tsconfig.json"));
    assert(c.strict === true && c.noUncheckedIndexedAccess === true, "options");
    same(c.baseUrl ?? "", join(top, "base"), "baseUrl");
    same(
      aliasOf(c, join(top, "app/src/main.ts"), "@/db") ?? "none",
      "../../base/src/db",
      "through paths",
    );
    same(
      aliasOf(c, join(top, "app/src/main.ts"), "@/gone") ?? "none",
      "none",
      "a missing target",
    );
    same(
      aliasOf(c, join(top, "app/src/main.ts"), "./db") ?? "none",
      "none",
      "a relative import",
    );
    const ts = tsOptions(
      join(top, "app/src/main.ts"),
      'import { db } from "@/db";\nimport { lib } from "@/lib";\nimport { gone } from "@/gone";\n',
    )!;
    same(
      [...ts.aliases.entries()].map(([k, v]) => `${k} ${v}`).join("\n"),
      "@/db ../../base/src/db\n@/lib ../../base/src/lib",
      "the aliases",
    );
    assert(ts.indexed && !ts.implicitAny, "strict and indexed");
  } catch (e) {
    assert(false, `throws ${e.message}`);
  }
  done(top);
});

test("noImplicitAny decides on its own, and a config extending what isn't there is refused", () => {
  const top = project([
    [
      "tsconfig.json",
      '{ "compilerOptions": { "strict": true, "noImplicitAny": false } }',
    ],
    ["bad/tsconfig.json", '{ "extends": "./missing.json" }'],
    ["a.ts", ""],
    ["bad/b.ts", ""],
  ]);
  try {
    assert(tsOptions(join(top, "a.ts"), "")!.implicitAny, "noImplicitAny off");
  } catch (e) {
    assert(false, `throws ${e.message}`);
  }
  let refused = "";
  try {
    tsOptions(join(top, "bad/b.ts"), "");
  } catch (e) {
    refused = e.message;
  }
  assert(
    refused.includes("can't find './missing.json'"),
    `refused: ${refused}`,
  );
  done(top);
});
