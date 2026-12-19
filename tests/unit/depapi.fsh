// `fishc survey --deps`: a project's dependencies read from a made-up `node_modules`, each export
// usable from Fish or refused with why.
import { mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import {
  dependencyApis,
  formatDependencyApis,
  type DependencyApi,
} from "../../src/depapi.fsh";
import { fishc, removed, same, scratch } from "./support.fsh";

function project(files: Ref<[string, string][]>): string {
  const dir = scratch("fish-depapi-");
  for (const [path, contents] of files) {
    try {
      mkdirSync(dirname(join(dir, path)), { recursive: true });
      writeFileSync(join(dir, path), contents);
    } catch (e) {
      assert(false, `can't write ${path}: ${e.message}`);
    }
  }
  return dir;
}

const FILES: [string, string][] = [
  [
    "package.json",
    `{"dependencies":{"case":"1.0.0","gone":"2.0.0"},"devDependencies":{"tool":"0.1.0"}}`,
  ],
  ["node_modules/case/package.json", `{"name":"case","types":"index.d.ts"}`],
  [
    "node_modules/case/index.d.ts",
    `export declare function camelCase(s: string, keep?: boolean): string;
export declare function counts(m: Map<string, number>): void;
export declare const VERSION: string;
export interface Options { deep: boolean }
export * as inner from "./inner";
`,
  ],
  ["node_modules/case/inner.d.ts", "export declare function deep(): void;\n"],
  ["node_modules/tool/package.json", `{"name":"tool","types":"index.d.ts"}`],
  [
    "node_modules/tool/index.d.ts",
    "export declare function run(args: string[]): number;\n",
  ],
];

function listed(a: Ref<DependencyApi>): string {
  return a.exports
    .map(
      (x) =>
        `${x.name} ${x.kind} ${x.refused !== undefined ? "refused" : "usable"}`,
    )
    .join("\n");
}

test("each dependency's exports are usable or refused with why", () => {
  const dir = project(FILES);
  const apis = dependencyApis(dir);
  if (typeof apis === "string") {
    removed(dir);
    assert(false, apis);
    return;
  }
  same(apis.map((a) => a.name).join(" "), "case gone tool", "dependencies");
  const c: Ref<DependencyApi> = apis[0]!;
  same(
    listed(c),
    [
      "Options type usable",
      "VERSION value usable",
      "camelCase function usable",
      "counts function refused",
      "inner namespace refused",
    ].join("\n"),
    "case",
  );
  same(`${c.usable} ${c.refused}`, "3 2", "case's counts");
  const counts = c.exports.find((x) => x.name === "counts")!.refused ?? "";
  assert(counts.includes("can't cross between Fish and JS"), counts);
  const inner = c.exports.find((x) => x.name === "inner")!.refused ?? "";
  assert(inner.includes("a namespace"), inner);
  const gone: Ref<DependencyApi> = apis[1]!;
  assert(
    gone.typings === undefined &&
      (gone.problem ?? "").includes("can't find the package 'gone'"),
    gone.problem ?? "no problem",
  );
  const tool: Ref<DependencyApi> = apis[2]!;
  assert(tool.dev && tool.usable === 1 && tool.refused === 0, listed(tool));
  const text = formatDependencyApis(apis, false);
  assert(
    text.includes("case: 3 of 5 usable") &&
      text.includes("refused  counts (function)") &&
      !text.includes("usable   camelCase"),
    text,
  );
  assert(
    text.includes("tool (dev): 1 of 1 usable") &&
      text.includes("gone: no declarations") &&
      text.endsWith("4 of 6 usable"),
    text,
  );
  assert(
    formatDependencyApis(apis, true).includes("usable   camelCase (function)"),
    "--all lists the usable",
  );
  const json = fishc(dir, ["survey", "--deps", "--json"]);
  removed(dir);
  assert(
    json.code === 0 &&
      json.out.includes("counts") &&
      json.out.includes("camelCase"),
    json.err,
  );
});

test("a directory with no package.json is refused", () => {
  const dir = project([["a.ts", ""]]);
  const apis = dependencyApis(dir);
  removed(dir);
  assert(
    typeof apis === "string" && apis.includes("there is no package.json"),
    "no package.json",
  );
});
