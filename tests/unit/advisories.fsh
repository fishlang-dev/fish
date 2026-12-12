// Security advisories in a registry index: read in process from a directory laid out as an index,
// and `fishc audit` and `fishc build`'s warnings run as the native fishc against a local git index.
import { spawnSync } from "std:child_process";
import { createHash } from "std:crypto";
import { existsSync, mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import {
  auditReport,
  fromNpm,
  npmInstalled,
  type Audit,
} from "../../src/advisories.fsh";
import { advisoriesIn, affecting } from "../../src/registry_index.fsh";
import { fishcPath, read, removed, same, scratch, text } from "./support.fsh";

function put(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function putBytes(path: string, bytes: Ref<u8[]>): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, bytes.clone());
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function has(got: string, part: string, what: string): void {
  assert(
    got.includes(part),
    `${what}: expected it to contain\n${part}\n--- got\n${got}`,
  );
}

// The ids of the advisories on `name` in the index at `dir` affecting `version`, or why they were refused.
function hits(dir: string, name: string, version: string): string {
  try {
    return affecting(advisoriesIn(dir, name), version)
      .map((a) => a.id)
      .join(", ");
  } catch (e) {
    return `refused: ${e.message}`;
  }
}

test("an index's advisories are read by package and matched against a version", () => {
  const root = scratch("fish-advisories-");
  put(
    join(root, "advisories", "nu", "num"),
    [
      `{"id":"FISH-2026-0001","severity":"high","affected":"<1.5.0","title":"overflow in parse","url":"https://example.com/1"}`,
      "",
      `{"id":"FISH-2026-0002","severity":"low","affected":">=1.2.0 <1.6.1","title":"slow on long input"}`,
    ].join("\n") + "\n",
  );
  same(hits(root, "num", "1.0.0"), "FISH-2026-0001", "below both");
  same(hits(root, "num", "1.4.9"), "FISH-2026-0001, FISH-2026-0002", "in both");
  same(hits(root, "num", "1.6.1"), "", "fixed in both");
  same(hits(root, "other", "1.0.0"), "", "a package with no advisories");
  const malformed: [string, string][] = [
    [
      `{"id":"A","severity":"severe","affected":"*","title":"t"}`,
      "its severity isn't low, moderate, high, critical",
    ],
    [
      `{"id":"A","severity":"low","affected":"not a range","title":"t"}`,
      "its affected versions aren't a version range",
    ],
    [
      `{"id":"A","severity":"low","affected":"*","title":""}`,
      "its title isn't one line of text",
    ],
    [
      `{"id":"A","severity":"low","affected":"*","title":"t","url":"ftp://x"}`,
      "its url isn't an http or https address",
    ],
    [
      `{"id":"bad id","severity":"low","affected":"*","title":"t"}`,
      "its id isn't letters, digits and . _ : -",
    ],
    [
      `{"id":"A","severity":"low","affected":"*","title":"t"}\n{"id":"A","severity":"low","affected":"*","title":"t"}`,
      "A is listed twice",
    ],
    [`[1]`, "it isn't a JSON object"],
  ];
  for (const [lines, why] of malformed) {
    put(join(root, "advisories", "ba", "bad"), lines + "\n");
    has(
      hits(root, "bad", "1.0.0"),
      `refused: the registry's advisories for 'bad' are malformed at line`,
      why,
    );
    has(hits(root, "bad", "1.0.0"), why, why);
  }
  removed(root);
});

test("the audit report lists each affected package's advisories, then counts them", () => {
  const none: Audit = { packages: 0, affected: [] };
  same(
    auditReport(none, "fish.lock").join("\n"),
    "fish.lock holds no packages from the registry",
    "no registry packages",
  );
  const clean: Audit = { packages: 3, affected: [] };
  same(
    auditReport(clean, "fish.lock").join("\n"),
    "no advisories affect the 3 packages from the registry in fish.lock",
    "nothing affected",
  );
  const found: Audit = {
    packages: 2,
    affected: [
      {
        name: "num",
        version: "1.4.0",
        advisories: [
          {
            id: "FISH-1",
            severity: "high",
            affected: "<1.5.0",
            title: "overflow in parse",
            url: "https://example.com/1",
          },
          {
            id: "FISH-2",
            severity: "low",
            affected: "*",
            title: "slow",
            url: undefined,
          },
        ],
      },
    ],
  };
  same(
    auditReport(found, "fish.lock").join("\n"),
    [
      "num 1.4.0",
      "  FISH-1 (high): overflow in parse",
      "    affects <1.5.0",
      "    https://example.com/1",
      "  FISH-2 (low): slow",
      "    affects *",
      "2 advisories affect 1 of the 2 packages from the registry in fish.lock",
    ].join("\n"),
    "two advisories",
  );
});

function gitIn(cwd: string, args: string[]): void {
  spawnSync(
    "git",
    [
      "-c",
      "user.name=t",
      "-c",
      "user.email=t@t",
      "-c",
      "maintenance.auto=false",
      ...args,
    ],
    { cwd },
  );
}

function commit(at: string, what: string): void {
  if (!existsSync(join(at, ".git"))) gitIn(at, ["init", "-q"]);
  gitIn(at, ["add", "."]);
  gitIn(at, ["commit", "-q", "-m", what]);
}

// Publishes `name` at `version` into the git index `reg` under `root`, giving the index's URL.
function publish(
  root: string,
  reg: string,
  name: string,
  version: string,
  lib: string,
): string {
  const dir = join(root, "src-packages", name, version);
  put(
    join(dir, "fish.toml"),
    `[package]\nname = "${name}"\nversion = "${version}"\n`,
  );
  put(join(dir, "src", "lib.fsh"), lib);
  const bytes = spawnSync("env", [
    "COPYFILE_DISABLE=1",
    "tar",
    "-cz",
    "-C",
    dir,
    "fish.toml",
    "src",
  ]).stdout;
  const archives = join(root, "archives");
  putBytes(join(archives, name, `${version}.tar.gz`), bytes);
  const sha256 = createHash("sha256").update(bytes.clone()).digest("hex");
  const at = join(root, reg);
  const file = join(at, name.slice(0, 2), name);
  const before = existsSync(file) ? read(file) : "";
  put(
    file,
    `${before}{"name":"${name}","version":"${version}","dependencies":{},"sha256":"${sha256}","yanked":false}\n`,
  );
  put(
    join(at, "config.json"),
    `{"dl":${JSON.stringify(`file://${archives}/{name}/{version}.tar.gz`)}}`,
  );
  commit(at, `${name} ${version}`);
  return `file://${at}`;
}

type Got = { code: i64; out: string; err: string };

function fishc(dir: string, url: string, cache: string, args: string[]): Got {
  const r = spawnSync(
    "env",
    [`FISH_REGISTRY=${url}`, `FISH_CACHE_DIR=${cache}`, fishcPath(), ...args],
    { cwd: dir },
  );
  return { code: r.status ?? -1, out: text(r.stdout), err: text(r.stderr) };
}

test(
  "fishc audit checks fish.lock against the index's advisories, and fishc build warns about them",
  () => {
    const root = scratch("fish-advisories-");
    publish(
      root,
      "reg",
      "num",
      "1.0.0",
      `export function n(): i64 { return 1; }\n`,
    );
    const url = publish(
      root,
      "reg",
      "num",
      "1.4.0",
      `export function n(): i64 { return 14; }\n`,
    );
    const reg = join(root, "reg");
    put(
      join(reg, "advisories", "nu", "num"),
      `{"id":"FISH-2026-0001","severity":"high","affected":"<1.5.0","title":"overflow in parse","url":"https://example.com/1"}\n`,
    );
    commit(reg, "advisory");
    const cache = join(root, "cache");
    const dir = join(root, "app");
    put(
      join(dir, "fish.toml"),
      `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\nnum = { version = "^1.0.0" }\n`,
    );
    put(
      join(dir, "src", "main.fsh"),
      `import { n } from "num";\nfunction main() { console.log(n()); }\n`,
    );
    same(
      fishc(dir, url, cache, ["audit"]).err,
      "fishc audit: there is no fish.lock; build the package once to write it\n",
      "before the first build",
    );
    const build = fishc(dir, url, cache, ["build"]);
    same(`${build.code}`, "0", `the build: ${build.err}`);
    same(
      build.err,
      "warning: 'num' 1.4.0 from the registry is affected by FISH-2026-0001 (high): overflow in parse; run 'fishc audit' for more\n",
      "the build's warning",
    );
    const audit = fishc(dir, url, cache, ["audit"]);
    same(`${audit.code}`, "1", "an affected audit's exit code");
    same(
      audit.out,
      "num 1.4.0\n  FISH-2026-0001 (high): overflow in parse\n    affects <1.5.0\n    https://example.com/1\n1 advisory affects 1 of the 1 package from the registry in fish.lock\n",
      "the audit",
    );
    // A version the advisory doesn't affect clears both once the lock moves to it.
    publish(
      root,
      "reg",
      "num",
      "1.5.0",
      `export function n(): i64 { return 15; }\n`,
    );
    same(`${fishc(dir, url, cache, ["update"]).code}`, "0", "the update");
    const clean = fishc(dir, url, cache, ["audit"]);
    same(
      `${clean.code}: ${clean.out}`,
      "0: no advisories affect the 1 package from the registry in fish.lock\n",
      "the audit after the update",
    );
    same(
      fishc(dir, url, cache, ["build"]).err,
      "",
      "the build after the update",
    );
    // --offline reads the cached index alone.
    removed(reg);
    same(
      fishc(dir, url, cache, ["audit", "--offline"]).out,
      "no advisories affect the 1 package from the registry in fish.lock\n",
      "the offline audit",
    );
    same(
      fishc(dir, url, join(root, "cold"), ["audit", "--offline"]).err,
      `fishc audit: the registry '${url}' isn't in the cache, and --offline keeps fishc from reading it; audit once without --offline\n`,
      "an offline audit with nothing cached",
    );
    removed(root);
  },
  { timeout: 60_000 },
);

test("npm's advisories read as the registry's, the GHSA id from the link and info graded low", () => {
  const got = fromNpm([
    {
      id: 1106913.0,
      url: "https://github.com/advisories/GHSA-35jh-r3h4-6jhm",
      title: "Command Injection in lodash",
      severity: "high",
      vulnerable_versions: "<4.17.21",
    },
    {
      id: 7.0,
      title: "a note",
      severity: "info",
      vulnerable_versions: ">=1.0.0",
    },
  ]);
  same(
    got.map((a) => `${a.id} ${a.severity} ${a.affected} ${a.title}`).join("\n"),
    "GHSA-35jh-r3h4-6jhm high <4.17.21 Command Injection in lodash\nnpm-7 low >=1.0.0 a note",
    "the advisories",
  );
});

test("the packages node_modules holds are read nested, scoped and from pnpm's store, each once", () => {
  const root = scratch("fish-npm-installed-");
  put(
    join(root, "node_modules", "a", "package.json"),
    `{"name":"a","version":"1.0.0"}`,
  );
  put(
    join(root, "node_modules", "a", "node_modules", "b", "package.json"),
    `{"name":"b","version":"2.0.0"}`,
  );
  put(
    join(root, "node_modules", "@s", "c", "package.json"),
    `{"name":"@s/c","version":"3.0.0"}`,
  );
  put(
    join(
      root,
      "node_modules",
      ".pnpm",
      "d@4.0.0",
      "node_modules",
      "d",
      "package.json",
    ),
    `{"name":"d","version":"4.0.0"}`,
  );
  put(join(root, "node_modules", ".bin", "tool"), "");
  put(
    join(root, "node_modules", "copy", "node_modules", "b", "package.json"),
    `{"name":"b","version":"2.0.0"}`,
  );
  put(
    join(root, "node_modules", "copy", "package.json"),
    `{"name":"copy","version":"0.1.0"}`,
  );
  let got = "";
  try {
    got = npmInstalled(root)
      .map((p) => `${p.name}@${p.version}`)
      .join(",");
  } catch (e) {
    got = `refused: ${e.message}`;
  }
  same(
    got,
    "@s/c@3.0.0,a@1.0.0,b@2.0.0,copy@0.1.0,d@4.0.0",
    "the installed packages",
  );
  removed(root);
});

test("npm's audit report says npm where the registry's says the registry", () => {
  const audit: Audit = { packages: 0, affected: [] };
  same(
    auditReport(audit, "node_modules", "npm").join("\n"),
    "node_modules holds no packages from npm",
    "nothing installed",
  );
});
