// `fishc eval`: a configuration file's default export computed while compiling and written as
// JSON, YAML or TOML, with imports, types and asserts as in any program.
import { join } from "std:path";
import { written, type Data } from "../../src/eval.fsh";
import type { Span } from "../../src/parser.fsh";
import { fishc, removed, same, scratch, write } from "./support.fsh";

const LIB = `import assert from "node:assert";

export type Port = { name: string; port: i64 };
export type Service = { name: string; replicas: i64; debug: boolean; ports: Port[]; labels: Map<string, string> };

export function port(name: string, p: i64): Port {
  assert(p >= 1 && p <= 65535, \`port \${name} out of range: \${p}\`);
  return { name, port: p };
}
`;

const CONFIG = `import { port, type Service } from "./lib.fsh";

function service(name: string, replicas: i64): Service {
  let labels = new Map<string, string>();
  labels.set("app", name);
  return { name, replicas, debug: replicas < 2, ports: [port("http", 8080)], labels };
}

function all(): Service[] {
  let out: Service[] = [];
  out.push(service("api", 3));
  out.push(service("worker", 1));
  return out;
}

export default { version: "1.0", services: all() };
`;

function project(config: string = CONFIG): string {
  const dir = scratch("fish-eval-");
  write(join(dir, "lib.fsh"), LIB);
  write(join(dir, "config.fsh"), config);
  return dir;
}

test("a config's default export prints as JSON, YAML and TOML", () => {
  const dir = project();
  const asJson = fishc(dir, ["eval", "config.fsh"]);
  same(
    asJson.out,
    `{
  "version": "1.0",
  "services": [
    {
      "name": "api",
      "replicas": 3,
      "debug": false,
      "ports": [
        {
          "name": "http",
          "port": 8080
        }
      ],
      "labels": {
        "app": "api"
      }
    },
    {
      "name": "worker",
      "replicas": 1,
      "debug": true,
      "ports": [
        {
          "name": "http",
          "port": 8080
        }
      ],
      "labels": {
        "app": "worker"
      }
    }
  ]
}
`,
    `json, stderr:\n${asJson.err}`,
  );
  const asYaml = fishc(dir, ["eval", "config.fsh", "--format", "yaml"]);
  same(
    asYaml.out,
    `version: "1.0"
services:
  - name: api
    replicas: 3
    debug: false
    ports:
      - name: http
        port: 8080
    labels:
      app: api
  - name: worker
    replicas: 1
    debug: true
    ports:
      - name: http
        port: 8080
    labels:
      app: worker
`,
    `yaml, stderr:\n${asYaml.err}`,
  );
  const asToml = fishc(dir, ["eval", "config.fsh", "--format", "toml"]);
  same(
    asToml.out,
    `version = "1.0"

[[services]]
name = "api"
replicas = 3
debug = false

[[services.ports]]
name = "http"
port = 8080

[services.labels]
app = "api"

[[services]]
name = "worker"
replicas = 1
debug = true

[[services.ports]]
name = "http"
port = 8080

[services.labels]
app = "worker"
`,
    `toml, stderr:\n${asToml.err}`,
  );
  removed(dir);
});

test("a failed assert in a config is a compile error at the assert", () => {
  const dir = project(CONFIG.replace("8080", "80800"));
  const run = fishc(dir, ["eval", "config.fsh"]);
  assert(
    run.code === 1 &&
      run.out === "" &&
      run.err.includes("lib.fsh:7:") &&
      run.err.includes("port http out of range: 80800"),
    `stderr:\n${run.err}`,
  );
  removed(dir);
});

test("a config without a default value, or a value TOML can't hold, is refused", () => {
  const cases: [string, string[], string][] = [
    ["export const x = 1;\n", [], "error[E1124]"],
    [
      "export default function f(): i64 {\n  return 1;\n}\n",
      [],
      "prints a value",
    ],
    [
      "export default [1, 2];\n",
      ["--format", "toml"],
      "a TOML document is a table",
    ],
  ];
  for (const [config, flags, said] of cases) {
    const dir = project(config);
    const run = fishc(dir, ["eval", "config.fsh", ...flags]);
    assert(
      run.code === 1 && run.err.includes(said),
      `${said}, stderr:\n${run.err}`,
    );
    removed(dir);
  }
});

test("strings YAML would read as something else are quoted, and TOML floats keep a point", () => {
  const at: Span = { start: 0, end: 0 };
  const d: Data = {
    kind: "table",
    entries: [
      { key: "on", value: { kind: "string", value: "yes" } },
      { key: "ratio", value: { kind: "number", text: "2", float: true } },
      { key: "a b", value: { kind: "list", items: [] } },
    ],
  };
  try {
    same(written(d, "yaml", at), `"on": "yes"\nratio: 2\n"a b": []\n`, "yaml");
    same(
      written(d, "toml", at),
      `on = "yes"\nratio = 2.0\n"a b" = []\n`,
      "toml",
    );
  } catch (e) {
    assert(false, e.message);
  }
});
