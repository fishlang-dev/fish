// Fish.toml and the TOML it is written in, in process through the compiler's manifest
// module, since the tests read what `parseToml` and `readManifest` give, which no command prints.
// A parsed value is compared through `shown`, which writes it out with its keys in order, and a
// dependency is compared without its span, its `start` and `end` stripped.
import { CompileError, formatError } from "../../src/diag.fsh";
import { TomlDatetime, TomlFloat } from "../../src/toml.fsh";
import {
  aliasTargets,
  parseToml,
  pinnedToolchain,
  readManifest,
  spdxExpression,
  type Dependency,
  type Manifest,
  type PathAlias,
  type RustDependency,
  type SpannedValue,
  type Table,
  type TomlValue,
} from "../../src/manifest.fsh";

// The first line of the error a manifest gives, as the CLI prints it.
function refused(src: string): string {
  try {
    const _m = readManifest(src, "/p");
  } catch (e) {
    return formatError(e, "fish.toml", src).split("\n")[0];
  }
  return "the manifest was accepted";
}

function is(got: string, want: string, what: string): void {
  assert(got === want, `${what}:\n--- expected\n${want}\n--- got\n${got}`);
}

function has(got: string, part: string, what: string): void {
  assert(
    got.includes(part),
    `${what}: expected it to contain\n${part}\n--- got\n${got}`,
  );
}

// The manifest `src` gives, failing the test when it is refused.
function manifest(src: string): Manifest {
  try {
    return readManifest(src, "/p");
  } catch (e) {
    assert(
      false,
      `the manifest was refused: ${formatError(e, "fish.toml", src)}`,
    );
    return {
      name: "",
      version: "",
      entry: "",
      lib: "",
      edition: "native",
      capabilities: [],
      dependencies: [],
      dir: "",
    };
  }
}

function toml(src: string): Map<string, Table | Table[]> {
  try {
    return parseToml(src);
  } catch (e) {
    assert(false, `the TOML was refused: ${formatError(e, "fish.toml", src)}`);
    return new Map();
  }
}

// The message parsing `src` throws, or "" when it is read.
function tomlError(src: string): string {
  try {
    const _t = parseToml(src);
    return "";
  } catch (e) {
    return e.message;
  }
}

function table(tables: Ref<Map<string, Table | Table[]>>, name: string): Table {
  const t = tables.get(name);
  if (t === undefined || Array.isArray(t)) {
    assert(false, `no table [${name}]`);
    return { start: 0, end: 0, keys: new Map() };
  }
  return t.clone();
}

// A TOML value written out: strings quoted as JSON, tables as { k = v, ... } in their order.
function shown(v: Ref<TomlValue>): string {
  if (typeof v === "string") return JSON.stringify(v);
  if (typeof v === "boolean") return `${v}`;
  if (v instanceof Map) {
    let parts: string[] = [];
    for (const [k, e] of v.entries())
      parts.push(`${k} = ${shown(e.value.value)}`);
    return `{${parts.join(", ")}}`;
  }
  if (Array.isArray(v)) {
    let parts: string[] = [];
    for (const e of v) parts.push(shown(e.value));
    return `[${parts.join(", ")}]`;
  }
  if (v instanceof TomlFloat) return `${v.value}`;
  if (v instanceof TomlDatetime) return v.text;
  return `${v}`;
}

function values(t: Ref<Table>): string {
  let parts: string[] = [];
  for (const e of t.keys.values()) parts.push(shown(e.value.value));
  return `[${parts.join(", ")}]`;
}

function key(t: Ref<Table>, name: string): string {
  const e = t.keys.get(name);
  if (e === undefined) return "missing";
  return shown(e.value.value);
}

// A dependency without its span.
function dep(d: Ref<Dependency>): string {
  if ("path" in d) return JSON.stringify({ name: d.name, path: d.path });
  if ("git" in d)
    return JSON.stringify({ name: d.name, git: d.git, rev: d.rev });
  if ("workspace" in d)
    return JSON.stringify({ name: d.name, workspace: true });
  return JSON.stringify({ name: d.name, version: d.version });
}

function deps(m: Ref<Manifest>): string {
  return `[${m.dependencies.map((d) => dep(d)).join(",")}]`;
}

// The manifest's Rust dependencies with their spans zeroed, or undefined when it has no table.
function crates(m: Ref<Manifest>): RustDependency[] | undefined {
  if (m.rustDependencies === undefined) return undefined;
  return m.rustDependencies.map((d): RustDependency => ({
    ...d,
    start: 0,
    end: 0,
  }));
}

test("a manifest gives the package's name, version and entry", () => {
  const src = `# a comment\n[package]\nname = "hello-world" # trailing\nversion = '1.2.3-beta.1'\n\n[dependencies]\n`;
  const want: Manifest = {
    name: "hello-world",
    version: "1.2.3-beta.1",
    entry: "src/main.fsh",
    lib: "src/lib.fsh",
    edition: "native",
    capabilities: [],
    dependencies: [],
    dir: "/p",
  };
  const got = manifest(src);
  assert(
    got === want,
    `the manifest: ${got.name} ${got.version} ${got.entry} ${got.lib} ${got.edition} ${deps(got)} ${got.dir} ${got.rustDependencies !== undefined} ${got.registry ?? "no registry"}`,
  );
  is(
    manifest(
      `[package]\nname = "a"\nversion = "0.1.0"\nedition = "ts-compat"\n`,
    ).edition,
    "ts-compat",
    "the ts-compat edition",
  );
  is(
    manifest(`[package]\nname = "a"\nversion = "0.1.0"\nedition = "native"\n`)
      .edition,
    "native",
    "the native edition",
  );
  is(
    manifest(
      `[package]\r\n"name" = "a"\r\nversion = "0.1.0"\r\nentry = "app/start.fsh"\r\n`,
    ).entry,
    "app/start.fsh",
    "the entry",
  );
});

test("the TOML subset reads strings with escapes, integers and booleans", () => {
  const tables = toml(
    `[t]\na = "x\\"\\u00e9\\n"\nb = 'c:\\raw'\nc = -12\nd = true\n`,
  );
  const t = table(tables, "t");
  is(
    values(t),
    `[${JSON.stringify('x"é\n')}, ${JSON.stringify("c:\\raw")}, -12, true]`,
    "the values",
  );
});

test("a manifest missing what it needs, or holding what it doesn't have, is refused where it is", () => {
  is(
    refused(""),
    "fish.toml:1:1: error[E0905]: fish.toml needs a [package] table with the package's name and version",
    "an empty manifest",
  );
  is(
    refused(`[package]\nversion = "1.0.0"\n`),
    "fish.toml:1:1: error[E0905]: [package] needs a 'name'",
    "no name",
  );
  is(
    refused(`[package]\nname = "a"\n`),
    "fish.toml:1:1: error[E0905]: [package] needs a 'version'",
    "no version",
  );
  is(
    refused(`[package]\nname = "Hello"\nversion = "1.0.0"\n`),
    "fish.toml:2:8: error[E0905]: a package name is lowercase letters, digits and '-', starting with a letter, at most 64 characters",
    "an upper-case name",
  );
  has(
    refused(`[package]\nname = "${"a".repeat(65)}"\nversion = "1.0.0"\n`),
    "at most 64 characters",
    "a long name",
  );
  is(
    refused(`[package]\nname = "a"\nversion = "1.0"\n`),
    `fish.toml:3:11: error[E0905]: a version is MAJOR.MINOR.PATCH, as in "0.1.0", with an optional pre-release such as "1.0.0-beta.1"`,
    "a short version",
  );
  has(
    refused(`[package]\nname = "a"\nversion = "01.0.0"\n`),
    "a version is MAJOR.MINOR.PATCH",
    "a leading zero",
  );
  is(
    refused(`[package]\nname = 1\nversion = "1.0.0"\n`),
    `fish.toml:2:8: error[E0905]: 'name' is a string, as in name = "..."`,
    "a number name",
  );
  is(
    refused(`[package]\nname = "a"\nversion = "1.0.0"\nentry = "main.ts"\n`),
    `fish.toml:4:9: error[E0905]: the entry is a .fsh file, as in entry = "src/main.fsh"`,
    "a .ts entry",
  );
  is(
    refused(`[package]\nnmae = "a"\n`),
    "fish.toml:2:1: error[E0905]: [package] has no key 'nmae'; it has name, version, entry, lib, edition, capabilities, include, exclude, unstable, toolchain, description, license, repository, authors, links",
    "a misspelled key",
  );
  is(
    refused(`[package]\nname = "a"\nversion = "1.0.0"\nedition = "ts"\n`),
    `fish.toml:4:11: error[E0905]: 'ts' isn't an edition; it is "native", the default, "rc" for reference-counted objects, or "ts-compat" for TypeScript not yet migrated`,
    "an unknown edition",
  );
  is(
    refused(`name = "a"\n`),
    "fish.toml:1:1: error[E0905]: 'name' belongs in a table, such as [package]",
    "a key outside a table",
  );
  is(
    refused(`[package]\nname = "a"\nversion = "1.0.0"\n[dev]\n`),
    "fish.toml:4:1: error[E0905]: a manifest has no table [dev]; it has [package], [dependencies], [dev-dependencies], [rust-dependencies], [registry], [comptime], [sql], [fmt], [lint], [jsx], [i18n], [frontend], [paths], [profile.dev], [profile.release], [workspace], [workspace.dependencies], [dist] and [scripts]",
    "an unknown table",
  );
  is(
    refused(`[package]\nname = "a"\nname = "b"\n`),
    "fish.toml:3:1: error[E0904]: 'name' is given twice",
    "a key twice",
  );
  is(
    refused(`[package]\nname = "a"\n[package]\n`),
    "fish.toml:3:1: error[E0904]: the table [package] is given twice",
    "a table twice",
  );
});

test("[lint] gives each rule it names a level, and refuses a key that isn't a rule or a level that isn't one", () => {
  const base = `[package]\nname = "a"\nversion = "1.0.0"\n`;
  const m = manifest(`${base}[lint]\nR3 = "off"\nA1 = "warn"\nO1 = "error"\n`);
  is(
    (m.lint ?? []).map((l) => `${l.rule}=${l.level}`).join(" "),
    "R3=off A1=warn O1=error",
    "the levels",
  );
  assert(
    manifest(base).lint === undefined,
    "a manifest without [lint] gives no levels",
  );
  has(
    refused(`${base}[lint]\nZ9 = "off"\n`),
    "fish.toml:5:1: error[E0905]: 'Z9' isn't a lint rule; [lint] gives levels to the rules A1, ",
    "an unknown rule",
  );
  is(
    refused(`${base}[lint]\nR3 = "deny"\n`),
    `fish.toml:5:6: error[E0905]: a lint rule's level is "off", "warn" or "error"; write it as in 'R3 = "warn"'`,
    "an unknown level",
  );
  has(
    refused(`${base}[lint]\nR3 = false\n`),
    `a lint rule's level is "off"`,
    "a boolean level",
  );
});

test("[profile.dev] and [profile.release] set a build's optimization level, debug info, overflow checks and panic strategy", () => {
  const base = `[package]\nname = "a"\nversion = "1.0.0"\n`;
  const m = manifest(
    `${base}[profile.dev]\nopt = 1\noverflow-checks = false\n[profile.release]\nopt = "z"\ndebug = true\noverflow-checks = true\npanic = "abort"\n`,
  );
  const dev = m.devProfile;
  const release = m.releaseProfile;
  assert(
    dev !== undefined &&
      dev.opt === "1" &&
      dev.overflowChecks === false &&
      dev.debug === undefined &&
      dev.panic === undefined,
    "the dev profile",
  );
  assert(
    release !== undefined &&
      release.opt === "z" &&
      release.debug === true &&
      release.overflowChecks === true &&
      release.panic === "abort",
    "the release profile",
  );
  const dotted = manifest(`profile.release.opt = 3\n${base}`).releaseProfile;
  assert(
    dotted !== undefined && dotted.opt === "3",
    "a profile by dotted keys",
  );
  assert(
    manifest(base).devProfile === undefined &&
      manifest(base).releaseProfile === undefined,
    "no profiles",
  );
  is(
    refused(`${base}[profile.release]\nopt = 4\n`),
    `fish.toml:5:7: error[E0905]: 'opt' is an optimization level: 0, 1, 2 or 3, or "s" or "z" for size, as in opt = 3`,
    "a level clang lacks",
  );
  has(
    refused(`${base}[profile.dev]\ndebug = "yes"\n`),
    "error[E0905]: 'debug' is true or false, as in debug = true",
    "a debug string",
  );
  has(
    refused(`${base}[profile.dev]\npanic = "exit"\n`),
    `error[E0905]: 'exit' isn't a panic strategy; 'panic' is "unwind" or "abort"`,
    "an unknown strategy",
  );
  has(
    refused(`${base}[profile.dev]\nopt-level = 3\n`),
    "error[E0905]: [profile.dev] has no key 'opt-level'; it has opt, debug, overflow-checks, panic",
    "Cargo's spelling",
  );
  has(
    refused(`${base}[profile.test]\n`),
    "error[E0905]: a manifest has no table [profile.test]",
    "a profile fishc lacks",
  );
  has(
    refused(`${base}[profile]\nrelease = { opt = 3 }\n`),
    "error[E0905]: 'release' belongs in a profile's own table, as in [profile.release] with opt = 3 under it",
    "a profile inline",
  );
});

test("[frontend] names the browser entry, in a directory of its own inside the package", () => {
  const base = `[package]\nname = "a"\nversion = "1.0.0"\n[frontend]\n`;
  is(
    manifest(`${base}entry = "web/main.ts"\n`).frontend ?? "none",
    "web/main.ts",
    "the entry",
  );
  is(
    manifest(`[package]\nname = "a"\nversion = "1.0.0"\n`).frontend ?? "none",
    "none",
    "no frontend",
  );
  has(
    refused(`${base}entry = "main.ts"\n`),
    "error[E0905]: the frontend entry 'main.ts' is in the package's own directory",
    "an entry at the root",
  );
  has(
    refused(`${base}entry = "../web/main.ts"\n`),
    "error[E0905]: '../web/main.ts' isn't a file inside the package",
    "an entry outside",
  );
  has(
    refused(`${base}main = "web/main.ts"\n`),
    "error[E0905]: [frontend] has no key 'main'; it has entry",
    "a misspelled key",
  );
});

test("an integer TOML can't hold in 64 bits is refused where it is", () => {
  const t = table(
    toml(
      `[t]\na = 9007199254740992\nb = 9223372036854775807\nc = -9223372036854775808\n`,
    ),
    "t",
  );
  is(
    values(t),
    "[9007199254740992, 9223372036854775807, -9223372036854775808]",
    "the values at the bounds",
  );
  is(
    refused(`[package]\nname = 9223372036854775808\n`),
    "fish.toml:2:8: error[E0904]: this integer doesn't fit in 64 bits, as TOML requires",
    "2^63",
  );
  has(
    tomlError(`a = 18446744073709551616\n`),
    "doesn't fit in 64 bits",
    "2^64",
  );
  has(
    tomlError(`a = -9223372036854775809\n`),
    "doesn't fit in 64 bits",
    "-2^63 - 1",
  );
});

test("a version npm can't read is refused where it is written, so it is never published", () => {
  is(
    manifest(`[package]\nname = "a"\nversion = "1.0.0-00a.01b"\n`).version,
    "1.0.0-00a.01b",
    "alphanumeric identifiers with leading zeros",
  );
  is(
    manifest(
      `[package]\nname = "a"\nversion = "9007199254740991.0.0-9007199254740992"\n`,
    ).version,
    "9007199254740991.0.0-9007199254740992",
    "parts at the bound and a pre-release past it",
  );
  for (const big of [
    "9007199254740992",
    "9223372036854775807",
    "9223372036854775808",
    "18446744073709551616",
  ]) {
    is(
      refused(`[package]\nname = "a"\nversion = "1.${big}.0"\n`),
      "fish.toml:3:11: error[E0905]: a version's major, minor and patch are each at most 9007199254740991, as npm reads them",
      `a minor of ${big}`,
    );
  }
});

test("TOML a manifest doesn't use is refused where it starts", () => {
  is(
    refused(`[package]\nname = ["a"]\n`),
    `fish.toml:2:8: error[E0905]: 'name' is a string, as in name = "..."`,
    "an array name",
  );
  is(
    refused(`[package]\nname = 1.5\n`),
    `fish.toml:2:8: error[E0905]: 'name' is a string, as in name = "..."`,
    "a float",
  );
  is(
    manifest(`[package]\nname = """a"""\nversion = '1.0.0'\n`).name,
    "a",
    "a multi-line string",
  );
  has(
    refused(`[package]\na.b = 1\n`),
    "fish.toml:2:1: error[E0905]: a manifest has no table [package.a]",
    "a dotted key making a table a manifest hasn't",
  );
  is(
    refused(`[package]\nname = { a.b = 1 }\n`),
    `fish.toml:2:8: error[E0905]: 'name' is a string, as in name = "..."`,
    "an inline table with a dotted key",
  );
  is(
    refused(`[package]\nname = 01\n`),
    "fish.toml:2:8: error[E0904]: '01' isn't a TOML value; a string goes in quotes",
    "a leading zero",
  );
  has(
    refused(`[package.x]\n`),
    "fish.toml:1:1: error[E0905]: a manifest has no table [package.x]",
    "a dotted table other than a dependency's",
  );
  is(
    refused(`[[package]]\n`),
    "fish.toml:1:1: error[E0905]: a manifest has no table [package]; it has [package], [dependencies], [dev-dependencies], [rust-dependencies], [registry], [comptime], [sql], [fmt], [lint], [jsx], [i18n], [frontend], [paths], [profile.dev], [profile.release], [workspace], [workspace.dependencies], [dist] and [scripts]",
    "an array of packages",
  );
  is(
    refused(`[package]\nname = "a\n`),
    "fish.toml:2:8: error[E0904]: this string isn't closed on its line",
    "an open string",
  );
  is(
    refused(`[package]\nname = "a" b\n`),
    "fish.toml:2:12: error[E0904]: expected the end of the line here",
    "trailing text",
  );
  is(
    refused(`[package]\nname "a"\n`),
    "fish.toml:2:6: error[E0904]: expected '=' after the key",
    "no '='",
  );
  is(
    refused(`[package]\nname = "\\q"\n`),
    "fish.toml:2:9: error[E0904]: this escape isn't one TOML has",
    "\\q",
  );
  is(
    refused(`[package]\nname = "\\U00110000"\n`),
    "fish.toml:2:9: error[E0904]: this escape isn't one TOML has",
    "\\U00110000",
  );
  is(
    refused(`[package]\nname = "\\uD800"\n`),
    "fish.toml:2:9: error[E0904]: this escape isn't one TOML has",
    "\\uD800",
  );
  is(
    refused(
      `[package]\nname = "a"\nversion = "1.0.0"\nentry = "/abs/main.fsh"\n`,
    ),
    `fish.toml:4:9: error[E0905]: the entry is a file inside the package, as in entry = "src/main.fsh"`,
    "an absolute entry",
  );
});

test("inline tables and arrays of tables are read", () => {
  const tables = toml(
    `a = { x = 1, y = { z = "q" } , e = {} }\n[[p]]\nn = 1\n[[p]]\nn = 2\n`,
  );
  is(
    key(table(tables, ""), "a"),
    `{x = 1, y = {z = "q"}, e = {}}`,
    "the inline table",
  );
  const p = tables.get("p");
  if (p === undefined || !Array.isArray(p))
    assert(false, "[[p]] isn't an array of tables");
  else
    is(
      `[${p.map((t) => key(t, "n")).join(", ")}]`,
      "[1, 2]",
      "the array of tables",
    );
  has(
    tomlError(`[p]\n[[p]]\n`),
    "the table [p] is given twice",
    "[p] then [[p]]",
  );
  has(
    tomlError(`a = { x = 1 y = 2 }\n`),
    "expected ',' or '}' in this inline table",
    "no comma",
  );
  has(tomlError(`a = { x = 1, x = 2 }\n`), "'x' is given twice", "a key twice");
});

test("dependencies come from a path or a git commit, and lib names what a package exports", () => {
  const m = manifest(
    `[package]\nname = "app"\nversion = "0.1.0"\nlib = "src/api.fsh"\n[dependencies]\nutil = { path = "../util" }\nhttp = { git = "https://example.com/http.git", rev = "3f2a9c1" }\n`,
  );
  is(m.lib, "src/api.fsh", "the lib");
  is(
    deps(m),
    `[{"name":"util","path":"../util"},{"name":"http","git":"https://example.com/http.git","rev":"3f2a9c1"}]`,
    "the dependencies",
  );
  const pkg = `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\n`;
  is(
    refused(pkg + `util = 1\n`),
    `fish.toml:5:8: error[E0905]: a dependency is a version range, as in "^1.2.0", or a table naming where it comes from, as in { path = "../util" } or { git = "https://...", rev = "<commit>" }`,
    "a number dependency",
  );
  has(
    refused(pkg + `Util = { path = "x" }\n`),
    "fish.toml:5:1: error[E0905]: 'Util' isn't a package name",
    "an upper-case dependency",
  );
  is(
    refused(pkg + `util = { pth = "x" }\n`),
    "fish.toml:5:10: error[E0905]: a dependency has no key 'pth'; it has version, path, or git and rev, workspace, and capabilities",
    "a misspelled key",
  );
  is(
    refused(pkg + `util = { path = "x", git = "y", rev = "abcdef1" }\n`),
    "fish.toml:5:8: error[E0905]: a dependency comes from one place: the registry by version, a path, or git",
    "two places",
  );
  is(
    refused(pkg + `util = { git = "https://x" }\n`),
    `fish.toml:5:8: error[E0905]: a git dependency is pinned to a commit, as in rev = "3f2a9c1"; branches and tags move`,
    "no rev",
  );
  is(
    refused(pkg + `util = { git = "https://x", rev = "main" }\n`),
    "fish.toml:5:35: error[E0905]: rev is a commit's hash, 7 to 40 lowercase hex digits; branches and tags move",
    "a branch rev",
  );
  is(
    refused(pkg + `util = { git = "--upload-pack=x", rev = "abcdef1" }\n`),
    "fish.toml:5:16: error[E0905]: a git URL can't start with '-'",
    "a flag URL",
  );
  is(
    refused(pkg + `util = { path = 1 }\n`),
    "fish.toml:5:17: error[E0905]: 'path' is a string",
    "a number path",
  );
  is(
    refused(`[package]\nname = "a"\nversion = "1.0.0"\nlib = "x.ts"\n`),
    `fish.toml:4:7: error[E0905]: the lib is a .fsh file, as in lib = "src/lib.fsh"`,
    "a .ts lib",
  );
});

test("a registry dependency names an npm-style version range", () => {
  const pkg = `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\n`;
  is(
    deps(
      manifest(
        pkg +
          `http = { version = "^1.2.0" }\nlog = { version = ">=1.0.0 <2.0.0 || 3.x" }\n`,
      ),
    ),
    `[{"name":"http","version":"^1.2.0"},{"name":"log","version":">=1.0.0 <2.0.0 || 3.x"}]`,
    "the dependencies",
  );
  is(
    deps(manifest(pkg + `http = "^1.2.0"\nlog = { version = "~2.0.0" }\n`)),
    `[{"name":"http","version":"^1.2.0"},{"name":"log","version":"~2.0.0"}]`,
    "the string shorthand",
  );
  is(
    refused(pkg + `http = "latest"\n`),
    `fish.toml:5:8: error[E0905]: 'latest' isn't a version range; write one as package.json does, as in "^1.2.0" or ">=1.0.0 <2.0.0"`,
    "a shorthand that isn't a range",
  );
  is(
    refused(pkg + `Http = "^1.0.0"\n`)
      .split(":")
      .slice(0, 4)
      .join(":"),
    "fish.toml:5:1: error[E0905]",
    "a shorthand's name is checked",
  );
  is(
    refused(pkg + `http = { version = "latest" }\n`),
    `fish.toml:5:20: error[E0905]: 'latest' isn't a version range; write one as package.json does, as in "^1.2.0" or ">=1.0.0 <2.0.0"`,
    "latest",
  );
  is(
    refused(pkg + `http = { version = "^1.0.0", path = "../http" }\n`),
    "fish.toml:5:8: error[E0905]: a dependency comes from one place: the registry by version, a path, or git",
    "a version and a path",
  );
  is(
    refused(pkg + `http = { version = "^1.0.0", rev = "abcdef1" }\n`),
    "fish.toml:5:36: error[E0905]: rev pins a git dependency; a registry one is chosen by its version range",
    "a version and a rev",
  );
});

test("dotted keys and [a.b] headers name tables as TOML has them, and a table given twice is refused", () => {
  const tables = toml(
    `site.name = "x"\n[a]\nb.c = 1\nb.d.e = "q"\nf = true\n[ a . g ]\nh = 2\n[a.b.z]\ny = 3\n`,
  );
  is(key(table(tables, "site"), "name"), `"x"`, "a dotted key at the top");
  is(values(table(tables, "a.b")), "[1]", "[a.b] made by b.c");
  is(key(table(tables, "a.b.d"), "e"), `"q"`, "[a.b.d] made by b.d.e");
  is(key(table(tables, "a"), "f"), "true", "a plain key beside them");
  is(key(table(tables, "a.g"), "h"), "2", "a header with space around its dot");
  is(key(table(tables, "a.b.z"), "y"), "3", "a header below a dotted table");
  has(
    tomlError(`[a]\nb.c = 1\n[a.b]\n`),
    "the table [a.b] is given by dotted keys already",
    "a header for a dotted table",
  );
  has(
    tomlError(`[a.b]\nc = 1\n[a]\nb.d = 2\n`),
    "[a.b] is a table of its own; give its keys under it",
    "dotted keys into a header's table",
  );
  has(
    tomlError(`[a.b.c]\n[a]\nb = 1\n`),
    "'b' is a table already, [a.b]; give it in one place",
    "a value where a table is",
  );
  has(
    tomlError(`[a]\nb = 1\n[a.b]\n`),
    "'b' is given under [a] already; give it in one place",
    "a header where a value is",
  );
  has(
    tomlError(`b = 1\n[b.c]\n`),
    "'b' is given at the top already; give it in one place",
    "a header below a top-level value",
  );
  has(
    tomlError(`a.b = 1\na.b.c = 2\n`),
    "'b' has a value already, so it can't hold keys",
    "a value then a table",
  );
  has(
    tomlError(`a.b = 1\na.b = 2\n`),
    "'b' is given twice",
    "a dotted key twice",
  );
  has(
    tomlError(`a = { x = 1 }\na.y = 2\n`),
    "'a' has a value already, so it can't hold keys",
    "an inline table extended",
  );
  is(
    key(table(toml(`[[p]]\nq.r = 1\n`), "p.q"), "r"),
    "1",
    "a dotted key in an array of tables",
  );
});

test("a dependency is given by dotted keys or a [dependencies.x] header, in one place", () => {
  const pkg = `[package]\nname = "app"\nversion = "0.1.0"\n`;
  is(
    deps(
      manifest(
        pkg +
          `[dependencies]\nutil.path = "../util"\nhttp.version = "^1.0.0"\nhttp.capabilities = ["net"]\n[dependencies.log]\nversion = "2.x"\n`,
      ),
    ),
    `[{"name":"util","path":"../util"},{"name":"http","version":"^1.0.0"},{"name":"log","version":"2.x"}]`,
    "dotted and header dependencies",
  );
  is(
    deps(manifest(`dependencies.util.path = "../util"\n` + pkg)),
    `[{"name":"util","path":"../util"}]`,
    "a dependency dotted from the top",
  );
  is(
    refused(
      pkg + `[dependencies]\nutil.path = "../u"\nutil = { path = "../u" }\n`,
    ),
    "fish.toml:6:1: error[E0904]: 'util' is a table already, [dependencies.util]; give it in one place",
    "dotted then inline",
  );
  is(
    refused(
      pkg +
        `[dependencies.util]\npath = "../u"\n[dependencies]\nutil.git = "x"\n`,
    ),
    "fish.toml:7:1: error[E0904]: [dependencies.util] is a table of its own; give its keys under it",
    "a header then dotted keys",
  );
  is(
    refused(pkg + `[dependencies]\nutil.pth = "../u"\n`),
    "fish.toml:5:6: error[E0905]: a dependency has no key 'pth'; it has version, path, or git and rev, workspace, and capabilities",
    "a misspelled dotted key",
  );
});

test("description, license, repository and authors describe the package, each checked where it is written", () => {
  const pkg = `[package]\nname = "a"\nversion = "1.0.0"\n`;
  const m = manifest(
    pkg +
      `description = "Parses things"\nlicense = "Apache-2.0 OR MIT"\nrepository = "https://github.com/o/a"\nauthors = ["Ada <ada@example.com>", "Grace"]\n`,
  );
  is(
    `${m.description ?? "-"}|${m.license ?? "-"}|${m.repository ?? "-"}|${m.authors !== undefined ? m.authors.join(",") : "-"}`,
    "Parses things|Apache-2.0 OR MIT|https://github.com/o/a|Ada <ada@example.com>,Grace",
    "the metadata",
  );
  const none = manifest(pkg);
  is(
    none.description === undefined &&
      none.license === undefined &&
      none.repository === undefined &&
      none.authors === undefined
      ? "none"
      : "some",
    "none",
    "no metadata",
  );
  is(
    refused(pkg + `description = " "\n`),
    "fish.toml:4:15: error[E0905]: the description is empty; say in a sentence what the package does",
    "an empty description",
  );
  is(
    refused(pkg + `license = "MIT AND"\n`),
    `fish.toml:4:11: error[E0905]: 'MIT AND' isn't an SPDX license expression, such as "MIT", "Apache-2.0 OR MIT" or "GPL-2.0-or-later WITH Classpath-exception-2.0"`,
    "a dangling operator",
  );
  is(
    refused(pkg + `repository = "github.com/o/a"\n`),
    `fish.toml:4:14: error[E0905]: 'github.com/o/a' isn't a URL; name the repository as in repository = "https://github.com/owner/name"`,
    "a URL with no scheme",
  );
  is(
    refused(pkg + `authors = "Ada"\n`),
    `fish.toml:4:11: error[E0905]: 'authors' is a list of names, each with an optional email, as in authors = ["Ada Lovelace <ada@example.com>"]`,
    "authors not a list",
  );
  has(
    refused(pkg + `authors = ["Ada", 1]\n`),
    "fish.toml:4:19: error[E0905]: 'authors' is a list of names",
    "an author not a string",
  );
  is(
    refused(pkg + `license = 1\n`),
    `fish.toml:4:11: error[E0905]: 'license' is a string, as in license = "..."`,
    "a number license",
  );
});

test("an SPDX license expression is read by its grammar", () => {
  for (const ok of [
    "MIT",
    "GPL-2.0+",
    "LicenseRef-Mine",
    "MIT OR Apache-2.0",
    "(MIT OR Apache-2.0) AND BSD-3-Clause",
    "GPL-2.0-or-later WITH Classpath-exception-2.0",
    "((MIT))",
    "Apache-2.0 AND (MIT WITH x OR ISC)",
  ])
    assert(spdxExpression(ok), `${ok} is read`);
  for (const bad of [
    "",
    "MIT AND",
    "OR MIT",
    "MIT MIT",
    "(MIT",
    "MIT)",
    "()",
    "MIT WITH",
    "(MIT) WITH x",
    "MIT WITH x WITH y",
    "MIT / Apache-2.0",
    "MIT,",
    "WITH",
  ])
    assert(!spdxExpression(bad), `${bad} is refused`);
});

test("[dev-dependencies] takes every form [dependencies] does, and a name in both is refused", () => {
  const pkg = `[package]\nname = "app"\nversion = "0.1.0"\n`;
  const m = manifest(
    pkg +
      `[dependencies]\nutil = { path = "../util" }\n[dev-dependencies]\nmock = { path = "../mock" }\nassert-more = "^1.0.0"\n[dev-dependencies.fake]\ngit = "https://example.com/fake.git"\nrev = "3f2a9c1"\n`,
  );
  is(deps(m), `[{"name":"util","path":"../util"}]`, "the dependencies");
  const dev: Ref<Dependency[] | undefined> = m.devDependencies;
  is(
    dev === undefined ? "none" : `[${dev.map((d) => dep(d)).join(",")}]`,
    `[{"name":"mock","path":"../mock"},{"name":"assert-more","version":"^1.0.0"},{"name":"fake","git":"https://example.com/fake.git","rev":"3f2a9c1"}]`,
    "the dev-dependencies",
  );
  is(
    manifest(pkg).devDependencies === undefined ? "none" : "some",
    "none",
    "no table, no dev-dependencies",
  );
  is(
    refused(
      pkg +
        `[dependencies]\nutil = { path = "../util" }\n[dev-dependencies]\nutil = { path = "../util" }\n`,
    ),
    "fish.toml:7:1: error[E0905]: 'util' is under [dependencies] already, which tests can import too; list it once",
    "a name in both tables",
  );
  is(
    refused(pkg + `[dev-dependencies]\nmock = { pth = "x" }\n`),
    "fish.toml:5:10: error[E0905]: a dependency has no key 'pth'; it has version, path, or git and rev, workspace, and capabilities",
    "a misspelled key",
  );
});

test("arrays are read over several lines, with comments and a trailing comma", () => {
  const t = table(
    toml(`[t]\na = ["x", 'y']\nb = [\n  1, # one\n  2,\n]\nc = []\n`),
    "t",
  );
  is(
    `${key(t, "a")} ${key(t, "b")} ${key(t, "c")}`,
    `["x", "y"] [1, 2] []`,
    "the arrays",
  );
  has(
    tomlError(`a = [1 2]\n`),
    "expected ',' or ']' in this array",
    "no comma",
  );
  has(tomlError(`a = [1,\n`), "this array isn't closed", "an open array");
});

test("[rust-dependencies] takes Cargo's forms", () => {
  const pkg = `[package]\nname = "app"\nversion = "0.1.0"\n[rust-dependencies]\n`;
  const read = (lines: string): RustDependency[] | undefined =>
    crates(manifest(pkg + lines));
  const one: RustDependency[] = [
    { name: "serde", version: "1.0", start: 0, end: 0 },
  ];
  assert(read(`serde = "1.0"\n`) === one, 'serde = "1.0"');
  const featured: RustDependency[] = [
    {
      name: "serde",
      version: "1",
      features: ["derive", "std"],
      defaultFeatures: false,
      start: 0,
      end: 0,
    },
  ];
  assert(
    read(
      `serde = { version = "1", features = ["derive", "std"], default-features = false }\n`,
    ) === featured,
    "serde with features",
  );
  const pathed: RustDependency[] = [
    { name: "my_crate", path: "rust/my_crate", start: 0, end: 0 },
  ];
  assert(
    read(`my_crate = { path = "rust/my_crate" }\n`) === pathed,
    "a path crate",
  );
  const gits: RustDependency[] = [
    {
      name: "a-b",
      git: "https://example.com/a.git",
      rev: "3f2a9c1",
      start: 0,
      end: 0,
    },
    { name: "c", git: "https://x", tag: "v1", start: 0, end: 0 },
    { name: "d", git: "https://x", branch: "main", start: 0, end: 0 },
    { name: "e", git: "https://x", start: 0, end: 0 },
  ];
  assert(
    read(
      `a-b = { git = "https://example.com/a.git", rev = "3f2a9c1" }\nc = { git = "https://x", tag = "v1" }\nd = { git = "https://x", branch = "main" }\ne = { git = "https://x" }\n`,
    ) === gits,
    "git crates",
  );
  const renamed: RustDependency[] = [
    { name: "json", package: "serde_json", version: "1", start: 0, end: 0 },
  ];
  assert(
    read(`json = { package = "serde_json", version = "1" }\n`) === renamed,
    "a renamed crate",
  );
  const none: RustDependency[] = [];
  assert(crates(manifest(pkg)) === none, "an empty [rust-dependencies]");
  assert(
    manifest(`[package]\nname = "app"\nversion = "0.1.0"\n`)
      .rustDependencies === undefined,
    "no [rust-dependencies]",
  );
});

test("a malformed Rust dependency is refused where it is", () => {
  const pkg = `[package]\nname = "app"\nversion = "0.1.0"\n[rust-dependencies]\n`;
  is(
    refused(pkg + `1x = "1"\n`),
    "fish.toml:5:1: error[E0905]: '1x' isn't a crate name; a crate's name is letters, digits, '_' and '-', starting with a letter or '_'",
    "a digit name",
  );
  has(
    refused(pkg + `a = 1\n`),
    "fish.toml:5:5: error[E0905]: a Rust dependency is a version",
    "a number",
  );
  has(
    refused(pkg + `a = { features = ["x"] }\n`),
    "fish.toml:5:5: error[E0905]: a Rust dependency is a version",
    "no source",
  );
  is(
    refused(pkg + `a = { verson = "1" }\n`),
    "fish.toml:5:7: error[E0905]: a Rust dependency has no key 'verson'; it has version, features, default-features, path, git, rev, tag, branch, package",
    "a misspelled key",
  );
  is(
    refused(pkg + `a = { package = "1x", version = "1" }\n`),
    "fish.toml:5:17: error[E0905]: '1x' isn't a crate name; a crate's name is letters, digits, '_' and '-', starting with a letter or '_'",
    "a renamed crate's bad name",
  );
  is(
    refused(pkg + `a = { version = 1 }\n`),
    "fish.toml:5:17: error[E0905]: 'version' is a string",
    "a number version",
  );
  is(
    refused(pkg + `a = { version = "1", features = "x" }\n`),
    `fish.toml:5:33: error[E0905]: 'features' is a list of strings, as in features = ["derive"]`,
    "a string features",
  );
  is(
    refused(pkg + `a = { version = "1", features = [1] }\n`),
    `fish.toml:5:33: error[E0905]: 'features' is a list of strings, as in features = ["derive"]`,
    "number features",
  );
  is(
    refused(pkg + `a = { version = "1", default-features = "no" }\n`),
    "fish.toml:5:41: error[E0905]: 'default-features' is true or false",
    "a string default-features",
  );
  is(
    refused(pkg + `a = { path = "x", git = "y" }\n`),
    "fish.toml:5:5: error[E0905]: a Rust dependency comes from a path or from git, not both",
    "a path and git",
  );
  is(
    refused(pkg + `a = { version = "1", rev = "abc" }\n`),
    "fish.toml:5:28: error[E0905]: rev, tag and branch choose a git dependency's commit; this one isn't from git",
    "a rev without git",
  );
  is(
    refused(pkg + `a = { git = "y", rev = "abc", tag = "v1" }\n`),
    "fish.toml:5:37: error[E0905]: a git dependency takes one of rev, tag and branch",
    "a rev and a tag",
  );
});

// A dependency's grant, or "none" when its entry doesn't give one.
function granted(d: Ref<Dependency>): string {
  const caps = d.capabilities.clone();
  return caps === null ? "none" : caps.join(",");
}

test("a package states its capabilities, and a dependency is granted them inline or under [dependencies.x]", () => {
  const m = manifest(
    `[package]\nname = "app"\nversion = "0.1.0"\ncapabilities = ["net", "fs"]\n[dependencies]\nutil = { path = "../util", capabilities = ["ffi"] }\nplain = { path = "../plain" }\n[dependencies.http]\npath = "../http"\ncapabilities = ["net", "unsafe", "spawn"]\n`,
  );
  is(m.capabilities.join(","), "net,fs", "the package's own");
  is(
    deps(m),
    `[{"name":"util","path":"../util"},{"name":"plain","path":"../plain"},{"name":"http","path":"../http"}]`,
    "the dependencies",
  );
  is(
    m.dependencies.map((d) => granted(d)).join(" "),
    "ffi none net,unsafe,spawn",
    "the grants",
  );
  is(
    `${manifest(`[package]\nname = "a"\nversion = "0.1.0"\n`).capabilities.length}`,
    "0",
    "none stated",
  );
  const pkg = `[package]\nname = "a"\nversion = "0.1.0"\n`;
  has(
    refused(pkg + `capabilities = ["network"]\n`),
    `fish.toml:4:17: error[E0905]: 'network' isn't a capability; 'capabilities' is a list of "net", "fs", "ffi", "unsafe", "spawn"`,
    "an unknown capability",
  );
  has(
    refused(pkg + `capabilities = "net"\n`),
    "fish.toml:4:16: error[E0905]: 'capabilities' is a list of",
    "a string",
  );
  is(
    refused(pkg + `capabilities = ["fs", "fs"]\n`),
    "fish.toml:4:23: error[E0905]: 'fs' is listed twice",
    "a capability twice",
  );
  has(
    refused(
      pkg + `[dependencies]\nu = { path = "../u", capabilities = ["disk"] }\n`,
    ),
    "fish.toml:5:38: error[E0905]: 'disk' isn't a capability",
    "an unknown grant",
  );
  is(
    refused(
      pkg +
        `[dependencies]\nu = { path = "../u" }\n[dependencies.u]\npath = "../u"\n`,
    ),
    "fish.toml:6:1: error[E0904]: 'u' is given under [dependencies] already; give it in one place",
    "a dependency twice",
  );
  is(
    refused(pkg + `[dependencies.u]\npth = "../u"\n`),
    "fish.toml:5:1: error[E0905]: a dependency has no key 'pth'; it has version, path, or git and rev, workspace, and capabilities",
    "a misspelled key in a dependency's table",
  );
});

test("a dependency can come from the workspace, alone or with capabilities, and a package may hold [workspace]", () => {
  const pkg = `[package]\nname = "a"\nversion = "1.0.0"\n`;
  const read = manifest(
    pkg +
      `[workspace]\nmembers = ["b"]\n[workspace.dependencies]\nu = { path = "u" }\n[dependencies]\nu = { workspace = true, capabilities = ["fs"] }\n`,
  );
  const d = read.dependencies[0]!.clone();
  assert(
    d.name === "u" &&
      "workspace" in d &&
      d.capabilities !== undefined &&
      d.capabilities!.join(",") === "fs",
    "the dependency from the workspace",
  );
  is(
    refused(pkg + `[dependencies]\nu = { workspace = false }\n`),
    "fish.toml:5:19: error[E0905]: 'workspace' is true, taking the dependency from the workspace's [workspace.dependencies]",
    "workspace = false",
  );
  is(
    refused(
      pkg + `[dependencies]\nu = { workspace = true, version = "^1.0.0" }\n`,
    ),
    "fish.toml:5:25: error[E0905]: a dependency from the workspace takes where it comes from there; 'version' doesn't go with workspace = true",
    "a version beside it",
  );
  is(
    refused(pkg + `[workspace]\nmember = ["b"]\n`),
    "fish.toml:5:1: error[E0905]: [workspace] has no key 'member'; it has members",
    "a misspelled [workspace] key",
  );
});

test("[fmt] width is a whole number of columns, at least 1", () => {
  const head = `[package]\nname = "a"\nversion = "1.0.0"\n[fmt]\n`;
  is(`${manifest(head + "width = 100\n").fmtWidth!}`, "100", "width = 100");
  is(
    manifest(head).fmtWidth === undefined ? "undefined" : "some",
    "undefined",
    "no width",
  );
  const form =
    "error[E0905]: [fmt] width is a whole number of columns, as in width = 100";
  is(refused(head + `width = "100"\n`), `fish.toml:5:9: ${form}`, "a string");
  is(refused(head + "width = 0\n"), `fish.toml:5:9: ${form}`, "zero");
  is(refused(head + "width = 80.5\n"), `fish.toml:5:9: ${form}`, "a float");
  is(
    refused(head + "wdth = 80\n"),
    "fish.toml:5:1: error[E0905]: [fmt] has no key 'wdth'; it has exclude, width, sortImports",
    "a misspelled key",
  );
});

// The paths an alias gives `specifier`, space-separated, or "" when none matches.
function targets(aliases: Ref<PathAlias[]>, specifier: string): string {
  const found = aliasTargets(aliases, specifier);
  return found === undefined ? "" : found.join(" ");
}

test("[paths] lists import aliases as tsconfig's paths, and a specifier takes the one matching it most closely", () => {
  const m = manifest(
    `[package]\nname = "a"\nversion = "1.0.0"\n[paths]\n"@/*" = "src/*"\n"@/lib/*" = ["gen/*", "src/lib/*"]\n"@/lib/db" = "src/db.fsh"\n"~/*.css" = "styles/*.css"\n`,
  );
  const noAliases: PathAlias[] = [];
  const aliases = m.paths ?? noAliases;
  is(`${aliases.length}`, "4", "every alias");
  is(targets(aliases, "@/util/x"), "src/util/x", "a star alias");
  is(
    targets(aliases, "@/lib/pg"),
    "gen/pg src/lib/pg",
    "the longest prefix, its paths in order",
  );
  is(
    targets(aliases, "@/lib/db"),
    "src/db.fsh",
    "an exact alias over a star one",
  );
  is(
    targets(aliases, "~/site.css"),
    "styles/site.css",
    "a star with text after it",
  );
  is(
    `${aliasTargets(aliases, "~/site.js") === undefined} ${aliasTargets(aliases, "lodash") === undefined}`,
    "true true",
    "no alias matches",
  );
  is(
    `${manifest(`[package]\nname = "a"\nversion = "1.0.0"\n`).paths === undefined}`,
    "true",
    "no [paths]",
  );
});

test("an alias that isn't a bare specifier with one '*', or a path that leaves the package, is refused where it is", () => {
  const head = `[package]\nname = "a"\nversion = "1.0.0"\n[paths]\n`;
  is(
    refused(`${head}"@/*/*" = "src/*"\n`),
    `fish.toml:5:1: error[E0905]: an alias has at most one '*', standing for the rest of the specifier, as in "@/*" = "src/*"`,
    "two stars",
  );
  is(
    refused(`${head}"./x" = "src/x"\n`),
    "fish.toml:5:1: error[E0905]: './x' can't be an alias: relative paths and 'node:', 'std:' and 'rust:' names always mean what they say",
    "a relative alias",
  );
  has(
    refused(`${head}"std:fs" = "src/fs"\n`),
    "can't be an alias",
    "a std alias",
  );
  is(
    refused(`${head}"@/*" = "../src/*"\n`),
    "fish.toml:5:9: error[E0905]: '../src/*' isn't inside the package; name an alias's path relative to the directory holding fish.toml, with no '..'",
    "a path out of the package",
  );
  has(
    refused(`${head}"@/*" = "/src/*"\n`),
    "isn't inside the package",
    "an absolute path",
  );
  is(
    refused(`${head}"@/*" = 1\n`),
    `fish.toml:5:9: error[E0905]: an alias names a path inside the package, or a list of them tried in order, as in "@/*" = "src/*"`,
    "a number",
  );
  has(refused(`${head}"@/*" = []\n`), "an alias names a path", "an empty list");
  is(
    refused(`${head}"db" = "src/*.fsh"\n`),
    "fish.toml:5:8: error[E0905]: 'db' has no '*', so its path has none either",
    "a star in an exact alias's path",
  );
  has(
    refused(`${head}"@/*" = "src/*/*"\n`),
    "a path has at most one '*'",
    "two stars in a path",
  );
});

test("a toolchain pins one exact fishc release", () => {
  const head = `[package]\nname = "a"\nversion = "1.0.0"\n`;
  is(
    manifest(`${head}toolchain = "0.1.5"\n`).toolchain ?? "none",
    "0.1.5",
    "a release",
  );
  is(
    manifest(`${head}toolchain = "0.2.0-rc.1"\n`).toolchain ?? "none",
    "0.2.0-rc.1",
    "a prerelease",
  );
  is(manifest(head).toolchain ?? "none", "none", "no pin");
  is(
    refused(`${head}toolchain = "^0.1"\n`),
    `fish.toml:4:13: error[E0905]: '^0.1' isn't a fishc version; pin one exact release, as in toolchain = "0.1.5"`,
    "a range",
  );
  has(
    refused(`${head}toolchain = "v0.1.5"\n`),
    "isn't a fishc version",
    "a tag",
  );
  has(
    refused(`${head}toolchain = "0.1.5+local"\n`),
    "isn't a fishc version",
    "build metadata",
  );
  has(refused(`${head}toolchain = 1\n`), "'toolchain' is a string", "a number");
  try {
    is(
      pinnedToolchain(`${head}toolchain = "0.1.5"\n`) ?? "none",
      "0.1.5",
      "read alone",
    );
    is(
      pinnedToolchain("[package\n") ?? "none",
      "none",
      "TOML the command reports",
    );
  } catch (e) {
    assert(false, `the pin was refused: ${e.message}`);
  }
});

test("[dist] targets lists the static targets fishc dist builds, and refuses others where they are", () => {
  const head = `[package]\nname = "a"\nversion = "1.0.0"\n[dist]\n`;
  is(
    manifest(
      `${head}targets = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl"]\n`,
    ).distTargets!.join(","),
    "aarch64-apple-darwin,x86_64-unknown-linux-musl",
    "two targets",
  );
  is(
    `${manifest(`[package]\nname = "a"\nversion = "1.0.0"\n`).distTargets === undefined}`,
    "true",
    "no [dist]",
  );
  is(
    refused(`${head}targets = ["x86_64-unknown-linux-gnu"]\n`),
    "fish.toml:5:12: error[E0905]: 'x86_64-unknown-linux-gnu' links glibc when it runs, and fishc dist builds static binaries; list 'x86_64-unknown-linux-musl' instead",
    "a glibc target",
  );
  is(
    refused(`${head}targets = ["wasm32-wasip1"]\n`),
    "fish.toml:5:12: error[E0905]: fishc dist doesn't build for 'wasm32-wasip1'; it builds for aarch64-apple-darwin, x86_64-apple-darwin, aarch64-unknown-linux-musl, x86_64-unknown-linux-musl",
    "an unsupported target",
  );
  is(
    refused(
      `${head}targets = ["x86_64-apple-darwin", "x86_64-apple-darwin"]\n`,
    ),
    "fish.toml:5:35: error[E0905]: 'x86_64-apple-darwin' is listed twice",
    "a target twice",
  );
  has(
    refused(`${head}targets = "x86_64-apple-darwin"\n`),
    "'targets' is a list of the targets fishc dist builds",
    "a string",
  );
  has(
    refused(`${head}target = []\n`),
    "[dist] has no key 'target'; it has targets",
    "a misspelled key",
  );
});

test("[scripts] maps names to shell commands, and refuses a script that isn't one where it is", () => {
  const head = `[package]\nname = "a"\nversion = "1.0.0"\n[scripts]\n`;
  const scripts = manifest(
    `${head}test = "fishc test"\n"db:reset" = 'sh scripts/reset.sh --yes'\n`,
  ).scripts!;
  is(
    scripts.map((s) => `${s.name}=${s.command}`).join("|"),
    "test=fishc test|db:reset=sh scripts/reset.sh --yes",
    "two scripts, in order",
  );
  is(
    `${manifest(`[package]\nname = "a"\nversion = "1.0.0"\n`).scripts === undefined}`,
    "true",
    "no [scripts]",
  );
  is(
    refused(`${head}test = 1\n`),
    "fish.toml:5:8: error[E0905]: a script is the shell command 'fishc run <name>' runs, as in test = \"fishc test\"",
    "a number",
  );
  has(
    refused(`${head}test = "  "\n`),
    "a script is the shell command",
    "a blank command",
  );
  has(
    refused(`${head}test = ["fishc", "test"]\n`),
    "a script is the shell command",
    "a list",
  );
});

test("[package] links lists C libraries by name, each once, and refuses a flag or a path where it is", () => {
  const head = `[package]\nname = "a"\nversion = "1.0.0"\n`;
  is(
    manifest(`${head}links = ["sqlite3", "z", "sqlite3"]\n`).links!.join(","),
    "sqlite3,z",
    "two libraries, the repeat dropped",
  );
  is(`${manifest(head).links === undefined}`, "true", "no links");
  is(
    refused(`${head}links = ["-Wl,-rpath,/tmp"]\n`),
    "fish.toml:4:10: error[E0905]: 'links' is a list of the C libraries the package links, each a name as '--link' takes it, as in links = [\"sqlite3\"]",
    "a flag",
  );
  has(
    refused(`${head}links = ["../lib/x"]\n`),
    "'links' is a list of the C libraries",
    "a path",
  );
  has(
    refused(`${head}links = "sqlite3"\n`),
    "'links' is a list of the C libraries",
    "a string",
  );
  has(
    refused(`${head}links = [3]\n`),
    "'links' is a list of the C libraries",
    "a number",
  );
});
