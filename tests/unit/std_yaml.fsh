// End-to-end tests for std:yaml compiled via src/ and executed under FISH_LEAKS=1,
// plus direct tests of the shared src/yaml.fsh parser.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parseYaml, parseYamlAll } from "../../src/yaml.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-std-yaml-"));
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
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    const err = text(ran.stderr);
    same(err, "", `${name} stderr`);
    assert(ran.status === 0, `${name} exit code: ${ran.status ?? -1}`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

test("src/yaml.fsh anchors, aliases, merge keys, tags, multi-doc, and alias limit", () => {
  try {
    // Anchors and aliases
    const anchored = parseYaml(
      "base: &b\n  host: localhost\n  port: 5432\ncopy: *b\n",
    );
    same(
      JSON.stringify(anchored),
      '{"base":{"host":"localhost","port":5432},"copy":{"host":"localhost","port":5432}}',
      "block anchor and alias",
    );

    // Merge keys: single and sequence of mappings, explicit wins
    const merged = parseYaml(
      "a: &a\n  x: 1\n  y: 2\nb: &b\n  y: 20\n  z: 30\nc:\n  <<: [*a, *b]\n  z: 99\n",
    );
    same(
      JSON.stringify(merged),
      '{"a":{"x":1,"y":2},"b":{"y":20,"z":30},"c":{"x":1,"y":2,"z":99}}',
      "merge keys with precedence",
    );

    // Explicit key before merge key still wins
    const mergedBefore = parseYaml(
      "a: &a\n  x: 1\n  y: 2\nc:\n  x: 10\n  <<: *a\n",
    );
    same(
      JSON.stringify(mergedBefore),
      '{"a":{"x":1,"y":2},"c":{"x":10,"y":2}}',
      "explicit key before merge key",
    );

    // Standard tags
    const tagged = parseYaml(
      's: !!str 123\nb: !!bool true\ni: !!int "42"\nh: !!int 0x10\nf: !!float "2.5"\nn: !!null ~\narr: !!seq [1, 2]\nobj: !!map {k: v}\n',
    );
    same(
      JSON.stringify(tagged),
      '{"s":"123","b":true,"i":42,"h":16,"f":2.5,"n":null,"arr":[1,2],"obj":{"k":"v"}}',
      "standard YAML 1.2 tags",
    );

    // Standalone anchor line preserves already-quoted scalar types
    same(
      JSON.stringify(parseYaml('&x\n"true"\n')),
      '"true"',
      "standalone anchor keeps quoted boolean as string",
    );
    same(
      JSON.stringify(parseYaml('&x\n"123"\n')),
      '"123"',
      "standalone anchor keeps quoted number as string",
    );

    // Multi-document stream
    const docs = parseYamlAll("---\na: 1\n---\nb: 2\n...\n---\n- x\n- y\n");
    same(
      JSON.stringify(docs),
      '[{"a":1},{"b":2},["x","y"]]',
      "multi-document stream",
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }

  // Deeply nested standalone anchor lines hit the depth limit without crashing
  let depthErr = "";
  try {
    parseYaml("&a\n".repeat(200) + "1\n");
  } catch (e) {
    depthErr = e.message;
  }
  assert(
    depthErr.includes("nesting exceeded"),
    `expected depth limit error, got: ${depthErr}`,
  );

  // Unknown tag refused by name
  let tagErr = "";
  try {
    parseYaml("x: !env SECRET\n");
  } catch (e) {
    tagErr = e.message;
  }
  same(tagErr, "line 1: tag '!env' isn't supported", "unknown tag refused");

  // Billion laughs alias expansion limit
  let bombErr = "";
  try {
    parseYaml(
      [
        'a: &a ["x","x","x","x","x","x","x","x","x","x"]',
        "b: &b [*a,*a,*a,*a,*a,*a,*a,*a,*a,*a]",
        "c: &c [*b,*b,*b,*b,*b,*b,*b,*b,*b,*b]",
        "d: &d [*c,*c,*c,*c,*c,*c,*c,*c,*c,*c]",
        "e: &e [*d,*d,*d,*d,*d,*d,*d,*d,*d,*d]",
      ].join("\n"),
    );
  } catch (e) {
    bombErr = e.message;
  }
  assert(
    bombErr.includes("alias expansion exceeded the limit"),
    `expected alias limit error, got: ${bombErr}`,
  );
});

test(
  "std:yaml typed parse<T>, parseAll<T>, stringify, round-trip, anchors, tags, and errors under FISH_LEAKS=1",
  () => {
    const src = `
import {
  parse,
  parseAll,
  parseYaml,
  parseYamlAll,
  stringify,
  stringifyAll,
  YamlError,
} from "std:yaml";

type Server = {
  host: string;
  port: u16;
  tls: boolean;
  tags: string[];
};

type Config = {
  name: string;
  ratio: f64;
  note: string | null;
  server: Server;
  labels: Map<string, string>;
};

type Item = {
  id: i64;
  label: string;
};

function main(): void throws YamlError {
  // 1. Typed parse<T> with anchors, aliases, merge keys, and standard tags
  const raw = [
    "defaults: &defaults",
    "  host: 127.0.0.1",
    "  port: 8080",
    "  tls: true",
    "  tags: &default_tags [web, api]",
    "name: !!str 007",
    "ratio: !!float 1.5",
    "note: !!null ~",
    "server:",
    "  <<: *defaults",
    "  port: !!int 9090",
    "  tags: *default_tags",
    "labels:",
    '  env: "prod"',
    "  flag: !!str true",
  ].join("\\n");

  const cfg = parse<Config>(raw);
  assert(cfg.name === "007", "name");
  assert(cfg.ratio === 1.5, "ratio");
  assert(cfg.note === null, "note");
  assert(cfg.server.host === "127.0.0.1", "host");
  assert(cfg.server.port === 9090, "port");
  assert(cfg.server.tls === true, "tls");
  assert(cfg.server.tags.length === 2, "tags len");
  assert(cfg.server.tags[0]! === "web", "tag 0");
  assert(cfg.server.tags[1]! === "api", "tag 1");
  assert(cfg.labels.get("env") === "prod", "label env");
  assert(cfg.labels.get("flag") === "true", "label flag");

  // 2. Round-trip stringify -> parse<T>
  const yamlOut = stringify(cfg);
  const roundTripped = parse<Config>(yamlOut);
  assert(roundTripped.name === "007", "rt name");
  assert(roundTripped.ratio === 1.5, "rt ratio");
  assert(roundTripped.note === null, "rt note");
  assert(roundTripped.server.host === "127.0.0.1", "rt host");
  assert(roundTripped.server.port === 9090, "rt port");
  assert(roundTripped.server.tls === true, "rt tls");
  assert(roundTripped.server.tags[1]! === "api", "rt tag 1");
  assert(roundTripped.labels.get("flag") === "true", "rt label flag");

  // 3. Stringify matches eval --format yaml quoting rules
  const special: { on: string; ratio: i64; "a b": string[] } = {
    on: "yes",
    ratio: 2,
    "a b": [],
  };
  const specialYaml = stringify(special);
  assert(
    specialYaml === '"on": "yes"\\nratio: 2\\n"a b": []\\n',
    "special yaml: " + specialYaml,
  );

  // 4. Multi-document parseAll<T> and stringifyAll<T>
  const stream = "---\\nid: 1\\nlabel: first\\n---\\nid: 2\\nlabel: second\\n...\\n";
  const items = parseAll<Item>(stream);
  assert(items.length === 2, "docs len");
  assert(items[0]!.id === 1 && items[0]!.label === "first", "doc 0");
  assert(items[1]!.id === 2 && items[1]!.label === "second", "doc 1");

  const reencoded = stringifyAll(items);
  const reparsed = parseAll<Item>(reencoded);
  assert(reparsed.length === 2, "reparsed len");
  assert(reparsed[1]!.id === 2 && reparsed[1]!.label === "second", "reparsed 1");

  // 5. Anchors do not leak across documents
  let crossDocErr = "";
  try {
    parseYamlAll("a: &x 1\\n---\\nb: *x\\n");
  } catch (e) {
    crossDocErr = e.message;
  }
  assert(crossDocErr.includes("unknown alias '*x'"), "cross-doc alias: " + crossDocErr);

  // 6. Unknown tags refused by name
  let customTagErr = "";
  try {
    parse<Item>("id: !secret 1\\nlabel: ok\\n");
  } catch (e) {
    customTagErr = e.message;
  }
  assert(
    customTagErr === "line 1: tag '!secret' isn't supported",
    "custom tag: " + customTagErr,
  );

  // 7. Billion laughs protection throws YamlError
  let bombErr = "";
  try {
    parseYaml(
      [
        'a: &a ["lol","lol","lol","lol","lol","lol","lol","lol","lol","lol"]',
        "b: &b [*a,*a,*a,*a,*a,*a,*a,*a,*a,*a]",
        "c: &c [*b,*b,*b,*b,*b,*b,*b,*b,*b,*b]",
        "d: &d [*c,*c,*c,*c,*c,*c,*c,*c,*c,*c]",
        "e: &e [*d,*d,*d,*d,*d,*d,*d,*d,*d,*d]",
      ].join("\\n"),
    );
  } catch (e) {
    bombErr = e.message;
  }
  assert(
    bombErr.includes("alias expansion exceeded the limit"),
    "bomb err: " + bombErr,
  );

  // 8. Type mismatch throws YamlError
  let typeErr = "";
  try {
    parse<Item>("id: not-a-number\\nlabel: ok\\n");
  } catch (e) {
    typeErr = e.message;
  }
  assert(typeErr !== "", "type mismatch threw YamlError");

  console.log("OK");
}
`;
    const out = runCompiled("std_yaml_e2e", src);
    same(out.trim(), "OK", "std:yaml e2e output");
  },
  { timeout: 240_000 },
);
