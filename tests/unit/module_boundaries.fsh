// Declared module boundaries: manifest parsing/validation, import graph extraction, direct and
// transitive boundary checking, cycle termination, JSON/text reporting, and end-to-end enforcement.
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import {
  buildModuleGraph,
  checkBoundaries,
  checkModuleGraph,
  enforceBoundaries,
  formatBoundariesJson,
  formatBoundariesText,
  inspectBoundaries,
  type ModuleGraph,
} from "../../src/boundaries.fsh";
import { newCompilation, newSession, type Session } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { readManifest, type BoundariesConfig, type Manifest } from "../../src/manifest.fsh";
import { checkProgram } from "../../src/main.fsh";
import { load } from "../../src/modules.fsh";

function offlineSession(checkCache = true): Session {
  let s = newSession();
  s.locking = { locked: false, offline: true };
  s.checkCache = checkCache;
  return s;
}

function writeProject(dir: string, files: Ref<[string, string][]>): void {
  try {
    for (const [rel, text] of files) {
      const full = join(dir, rel);
      mkdirSync(dirname(full), { recursive: true });
      writeFileSync(full, text);
    }
  } catch (e) {
    assert(false, `writeProject failed: ${e.message}`);
  }
}

function makeTempDir(prefix: string): string {
  try {
    return realpathSync(mkdtempSync(join(tmpdir(), prefix)));
  } catch (e) {
    assert(false, `makeTempDir failed: ${e.message}`);
    return "";
  }
}

function removeTempDir(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function parseManifest(src: string): Manifest {
  try {
    return readManifest(src, "/p");
  } catch (e) {
    assert(false, `manifest was refused: ${formatError(e, "fish.toml", src)}`);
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

function refusedManifest(src: string): string {
  try {
    const _m = readManifest(src, "/p");
  } catch (e) {
    if (e instanceof CompileError) return `${e.code}: ${e.message}`;
    return `${(e as { message: string }).message}`;
  }
  return "ACCEPTED";
}

test("manifest parses inline [boundaries] with layers, allow, and deny", () => {
  const m = parseManifest(
    `[package]
name = "demo"
version = "0.1.0"

[boundaries]
layers = { ui = ["src/ui/**"], service = ["src/service/**"], core = ["src/core/**"] }
allow = { ui = ["service"], service = ["core"], core = [] }
deny = { core = ["ui"] }
`,
  );
  assert(m.boundaries !== undefined, "expected boundaries config");
  const layers = m.boundaries!.layers;
  assert(layers.length === 3, `expected 3 layers, got ${layers.length}`);
  assert(layers[0]!.name === "ui");
  assert(layers[0]!.files.join(",") === "src/ui/**");
  assert(layers[0]!.allow !== undefined && layers[0]!.allow!.join(",") === "service");
  assert(layers[1]!.name === "service");
  assert(layers[1]!.allow !== undefined && layers[1]!.allow!.join(",") === "core");
  assert(layers[2]!.name === "core");
  assert(layers[2]!.allow !== undefined && layers[2]!.allow!.length === 0);
  assert(layers[2]!.deny !== undefined && layers[2]!.deny!.join(",") === "ui");
});

test("manifest parses per-layer [boundaries.<layer>] sub-tables", () => {
  const m = parseManifest(
    `[package]
name = "demo"
version = "0.1.0"

[boundaries.ui]
files = ["src/ui/**"]
allow = ["core"]

[boundaries.core]
files = ["src/core/**"]
allow = []
`,
  );
  assert(m.boundaries !== undefined);
  assert(m.boundaries!.layers.length === 2);
  assert(m.boundaries!.layers[0]!.name === "ui");
  assert(m.boundaries!.layers[0]!.allow!.join(",") === "core");
  assert(m.boundaries!.layers[1]!.name === "core");
  assert(m.boundaries!.layers[1]!.allow!.length === 0);
});

test("manifest parses [boundaries.layers] and [boundaries.allow] sub-tables", () => {
  const m = parseManifest(
    `[package]
name = "demo"
version = "0.1.0"

[boundaries.layers]
app = ["src/app/**"]
lib = ["src/lib/**"]

[boundaries.allow]
app = ["lib"]
lib = []
`,
  );
  assert(m.boundaries !== undefined);
  assert(m.boundaries!.layers.length === 2);
  assert(m.boundaries!.layers[0]!.name === "app");
  assert(m.boundaries!.layers[0]!.allow!.join(",") === "lib");
  assert(m.boundaries!.layers[1]!.name === "lib");
  assert(m.boundaries!.layers[1]!.allow!.length === 0);
});

test("manifest strictly validates [boundaries] schema errors", () => {
  const base = `[package]\nname = "demo"\nversion = "0.1.0"\n\n`;

  const unknownTarget = refusedManifest(
    `${base}[boundaries.ui]\nfiles = ["src/ui/**"]\nallow = ["ghost"]\n`,
  );
  assert(
    unknownTarget.includes("E0905") && unknownTarget.includes("unknown boundary layer 'ghost'"),
    `unexpected: ${unknownTarget}`,
  );

  const unknownSource = refusedManifest(
    `${base}[boundaries]\nlayers = { ui = ["src/ui/**"] }\nallow = { missing = ["ui"] }\n`,
  );
  assert(
    unknownSource.includes("E0905") && unknownSource.includes("unknown boundary layer 'missing'"),
    `unexpected: ${unknownSource}`,
  );

  const unknownDeny = refusedManifest(
    `${base}[boundaries]\nlayers = { ui = ["src/ui/**"] }\ndeny = { ui = ["nope"] }\n`,
  );
  assert(
    unknownDeny.includes("E0905") && unknownDeny.includes("unknown boundary layer 'nope'"),
    `unexpected: ${unknownDeny}`,
  );

  const dupLayer = refusedManifest(
    `${base}[boundaries]\nlayers = { ui = ["src/ui/**"] }\n\n[boundaries.ui]\nfiles = ["src/ui/**"]\n`,
  );
  assert(
    dupLayer.includes("E0905") && dupLayer.includes("duplicate boundary layer 'ui'"),
    `unexpected: ${dupLayer}`,
  );

  const dupTarget = refusedManifest(
    `${base}[boundaries.ui]\nfiles = ["src/ui/**"]\nallow = ["core", "core"]\n\n[boundaries.core]\nfiles = ["src/core/**"]\n`,
  );
  assert(
    dupTarget.includes("E0905") && dupTarget.includes("duplicate layer 'core'"),
    `unexpected: ${dupTarget}`,
  );

  const bothAllowDeny = refusedManifest(
    `${base}[boundaries.ui]\nfiles = ["src/ui/**"]\nallow = ["core"]\ndeny = ["core"]\n\n[boundaries.core]\nfiles = ["src/core/**"]\n`,
  );
  assert(
    bothAllowDeny.includes("E0905") && bothAllowDeny.includes("both 'allow' and 'deny'"),
    `unexpected: ${bothAllowDeny}`,
  );

  const invalidFilesType = refusedManifest(
    `${base}[boundaries.ui]\nfiles = "src/ui/**"\n`,
  );
  assert(
    invalidFilesType.includes("E0905") && invalidFilesType.includes("one or more file globs"),
    `unexpected: ${invalidFilesType}`,
  );

  const invalidGlobOutside = refusedManifest(
    `${base}[boundaries.ui]\nfiles = ["../outside/**"]\n`,
  );
  assert(
    invalidGlobOutside.includes("E0905") && invalidGlobOutside.includes("inside the package"),
    `unexpected: ${invalidGlobOutside}`,
  );

  const missingFiles = refusedManifest(
    `${base}[boundaries.ui]\nallow = []\n`,
  );
  assert(
    missingFiles.includes("E0905") && missingFiles.includes("must specify 'files = [...]'"),
    `unexpected: ${missingFiles}`,
  );

  const unknownKey = refusedManifest(
    `${base}[boundaries.ui]\nfiles = ["src/ui/**"]\nextra = true\n`,
  );
  assert(
    unknownKey.includes("E0905") && unknownKey.includes("unknown key 'extra'"),
    `unexpected: ${unknownKey}`,
  );
});

test("checkModuleGraph handles cycles without infinite loops and reports shortest chains", () => {
  const config: BoundariesConfig = {
    layers: [
      { name: "a", files: ["src/a/**"], allow: ["b"] },
      { name: "b", files: ["src/b/**"], allow: ["a", "c"] },
      { name: "c", files: ["src/c/**"], allow: [] },
    ],
  };
  const graph: ModuleGraph = {
    packageDir: "/pkg",
    packageName: "cycle-demo",
    nodes: [
      {
        path: "src/a/one.fsh",
        absPath: "/pkg/src/a/one.fsh",
        layers: ["a"],
        imports: [
          { from: "src/a/one.fsh", to: "src/b/two.fsh", specifier: "../b/two.fsh", start: 0, end: 25 },
        ],
      },
      {
        path: "src/b/two.fsh",
        absPath: "/pkg/src/b/two.fsh",
        layers: ["b"],
        imports: [
          { from: "src/b/two.fsh", to: "src/a/one.fsh", specifier: "../a/one.fsh", start: 30, end: 55 },
          { from: "src/b/two.fsh", to: "src/c/three.fsh", specifier: "../c/three.fsh", start: 56, end: 85 },
        ],
      },
      {
        path: "src/c/three.fsh",
        absPath: "/pkg/src/c/three.fsh",
        layers: ["c"],
        imports: [
          { from: "src/c/three.fsh", to: "src/b/two.fsh", specifier: "../b/two.fsh", start: 90, end: 115 },
        ],
      },
    ],
    edges: [
      { from: "src/a/one.fsh", to: "src/b/two.fsh", specifier: "../b/two.fsh", start: 0, end: 25 },
      { from: "src/b/two.fsh", to: "src/a/one.fsh", specifier: "../a/one.fsh", start: 30, end: 55 },
      { from: "src/b/two.fsh", to: "src/c/three.fsh", specifier: "../c/three.fsh", start: 56, end: 85 },
      { from: "src/c/three.fsh", to: "src/b/two.fsh", specifier: "../b/two.fsh", start: 90, end: 115 },
    ],
  };

  const violations = checkModuleGraph(graph, config);
  // a -> b -> c violates a's allow = [b]
  // c -> b violates c's allow = []
  // c -> b -> a violates c's allow = []
  assert(violations.length === 3, `expected 3 violations, got ${violations.length}`);
  const aToC = violations.find((v) => v.sourceLayer === "a" && v.targetLayer === "c");
  assert(aToC !== undefined, "expected transitive violation from a to c");
  assert(
    aToC!.chain.join(" -> ") === "src/a/one.fsh -> src/b/two.fsh -> src/c/three.fsh",
    `unexpected chain: ${aToC!.chain.join(" -> ")}`,
  );
  const cToB = violations.find((v) => v.sourceLayer === "c" && v.targetLayer === "b");
  assert(cToB !== undefined, "expected direct violation from c to b");
  assert(
    cToB!.chain.join(" -> ") === "src/c/three.fsh -> src/b/two.fsh",
    `unexpected chain: ${cToB!.chain.join(" -> ")}`,
  );
  const cToA = violations.find((v) => v.sourceLayer === "c" && v.targetLayer === "a");
  assert(cToA !== undefined, "expected transitive violation from c to a");
  assert(
    cToA!.chain.join(" -> ") === "src/c/three.fsh -> src/b/two.fsh -> src/a/one.fsh",
    `unexpected chain: ${cToA!.chain.join(" -> ")}`,
  );
});

test("end-to-end allowed imports pass checkBoundaries and checkProgram", () => {
  const dir = makeTempDir("fish-bounds-ok-");
  try {
    writeProject(dir, [
      [
        "fish.toml",
        `[package]
name = "ok-app"
version = "0.1.0"

[boundaries]
layers = { ui = ["src/ui/**"], core = ["src/core/**"] }
allow = { ui = ["core"], core = [] }
`,
      ],
      [
        "src/core/math.fsh",
        `export function add(a: i64, b: i64): i64 { return a + b; }\n`,
      ],
      [
        "src/core/extra.fsh",
        `import { add } from "./math.fsh";\nexport function doubleAdd(x: i64): i64 { return add(x, x); }\n`,
      ],
      [
        "src/ui/view.fsh",
        `import { doubleAdd } from "../core/extra.fsh";\nexport function render(n: i64): i64 { return doubleAdd(n); }\n`,
      ],
      [
        "src/main.fsh",
        `import { render } from "./ui/view.fsh";\nfunction main() { console.log(render(21)); }\n`,
      ],
    ]);

    const entry = join(dir, "src/main.fsh");
    try {
      let compilation = newCompilation(offlineSession());
      const loaded = load(compilation, entry);
      const violations = checkBoundaries(loaded);
      assert(violations.length === 0, `expected 0 violations, got ${violations.length}`);

      const report = inspectBoundaries(loaded);
      assert(report.ok === true);
      assert(report.graphs.length === 1);
      const graph = buildModuleGraph(
        loaded,
        dir,
        "ok-app",
        loaded.fish![0]!.manifest.boundaries!,
      );
      assert(graph.nodes.length === 4, `expected 4 nodes, got ${graph.nodes.length}`);
      assert(graph.edges.length === 3, `expected 3 edges, got ${graph.edges.length}`);

      const textOut = formatBoundariesText(report).join("\n");
      assert(textOut.includes("boundaries: ok (0 violations)"), `unexpected text: ${textOut}`);
      const jsonOut = formatBoundariesJson(report);
      assert(jsonOut.includes(`"ok":true`), `unexpected json: ${jsonOut}`);

      // Full compiler checkProgram also passes cleanly.
      const warnings = checkProgram(offlineSession(false), entry);
      assert(warnings.length === 0, `expected 0 warnings, got ${warnings.length}`);
    } catch (e) {
      assert(false, `unexpected error: ${(e as { message: string }).message}`);
    }
  } finally {
    removeTempDir(dir);
  }
});

test("end-to-end direct boundary violation throws E0915 with chain and rule", () => {
  const dir = makeTempDir("fish-bounds-direct-");
  try {
    writeProject(dir, [
      [
        "fish.toml",
        `[package]
name = "direct-bad"
version = "0.1.0"

[boundaries.ui]
files = ["src/ui/**"]
allow = ["core"]

[boundaries.core]
files = ["src/core/**"]
allow = []
`,
      ],
      [
        "src/ui/button.fsh",
        `export const LABEL = "ok";\n`,
      ],
      [
        "src/core/engine.fsh",
        `import { LABEL } from "../ui/button.fsh";\nexport function label(): string { return LABEL; }\n`,
      ],
      [
        "src/main.fsh",
        `import { label } from "./core/engine.fsh";\nfunction main() { console.log(label()); }\n`,
      ],
    ]);

    const entry = join(dir, "src/main.fsh");
    try {
      let compilation = newCompilation(offlineSession());
      const loaded = load(compilation, entry);
      const violations = checkBoundaries(loaded);
      assert(violations.length === 1, `expected 1 violation, got ${violations.length}`);
      assert(violations[0]!.sourceLayer === "core");
      assert(violations[0]!.targetLayer === "ui");
      assert(violations[0]!.rule === "allow");
      assert(
        violations[0]!.chain.join(" -> ") === "src/core/engine.fsh -> src/ui/button.fsh",
        `unexpected chain: ${violations[0]!.chain.join(" -> ")}`,
      );

      let caughtCode = "";
      let caughtMsg = "";
      try {
        enforceBoundaries(loaded);
      } catch (e) {
        if (e instanceof CompileError) {
          caughtCode = e.code;
          caughtMsg = e.message;
        }
      }
      assert(caughtCode === "E0915", `expected E0915, got ${caughtCode}`);
      assert(
        caughtMsg.includes("src/core/engine.fsh -> src/ui/button.fsh"),
        `expected chain in message: ${caughtMsg}`,
      );
      assert(
        caughtMsg.includes("layer 'core' allows no other layers"),
        `expected rule in message: ${caughtMsg}`,
      );
    } catch (e) {
      assert(false, `unexpected load error: ${(e as { message: string }).message}`);
    }

    // checkProgram automatically enforces [boundaries] and refuses the build.
    let checkCode = "";
    let checkFormatted = "";
    try {
      checkProgram(offlineSession(false), entry);
    } catch (e) {
      if (e instanceof CompileError) {
        checkCode = e.code;
        checkFormatted = formatError(e, entry, "");
      }
    }
    assert(checkCode === "E0915", `checkProgram expected E0915, got ${checkCode}`);
    assert(
      checkFormatted.includes("src/core/engine.fsh -> src/ui/button.fsh"),
      `formatted error missing chain: ${checkFormatted}`,
    );
  } finally {
    removeTempDir(dir);
  }
});

test("end-to-end transitive multi-hop violation reports full a -> b -> c chain", () => {
  const dir = makeTempDir("fish-bounds-trans-");
  try {
    writeProject(dir, [
      [
        "fish.toml",
        `[package]
name = "trans-bad"
version = "0.1.0"

[boundaries]
layers = { ui = ["src/ui/**"], service = ["src/service/**"], db = ["src/db/**"] }
allow = { ui = ["service"], service = ["db"], db = [] }
`,
      ],
      [
        "src/db/store.fsh",
        `export function query(): i64 { return 42; }\n`,
      ],
      [
        "src/service/api.fsh",
        `import { query } from "../db/store.fsh";\nexport function fetchValue(): i64 { return query(); }\n`,
      ],
      [
        "src/ui/page.fsh",
        `import { fetchValue } from "../service/api.fsh";\nexport function show(): i64 { return fetchValue(); }\n`,
      ],
      [
        "src/main.fsh",
        `import { show } from "./ui/page.fsh";\nfunction main() { console.log(show()); }\n`,
      ],
    ]);

    const entry = join(dir, "src/main.fsh");
    try {
      let compilation = newCompilation(offlineSession());
      const loaded = load(compilation, entry);
      const violations = checkBoundaries(loaded);
      assert(violations.length === 1, `expected 1 violation, got ${violations.length}`);
      assert(violations[0]!.sourceLayer === "ui");
      assert(violations[0]!.targetLayer === "db");
      assert(
        violations[0]!.chain.join(" -> ") ===
          "src/ui/page.fsh -> src/service/api.fsh -> src/db/store.fsh",
        `unexpected chain: ${violations[0]!.chain.join(" -> ")}`,
      );
      assert(
        violations[0]!.message.includes("layer 'ui' only allows [service]"),
        `unexpected message: ${violations[0]!.message}`,
      );

      const report = inspectBoundaries(loaded);
      assert(report.ok === false);
      const jsonOut = formatBoundariesJson(report);
      assert(jsonOut.includes(`"ok":false`), `unexpected json: ${jsonOut}`);
      assert(jsonOut.includes(`"code":"E0915"`), `missing E0915 in json: ${jsonOut}`);
      assert(
        jsonOut.includes(`"src/ui/page.fsh","src/service/api.fsh","src/db/store.fsh"`),
        `missing chain in json: ${jsonOut}`,
      );
    } catch (e) {
      assert(false, `unexpected error: ${(e as { message: string }).message}`);
    }
  } finally {
    removeTempDir(dir);
  }
});

test("end-to-end deny rule catches transitive violation through unlayered helper", () => {
  const dir = makeTempDir("fish-bounds-deny-");
  try {
    writeProject(dir, [
      [
        "fish.toml",
        `[package]
name = "deny-bad"
version = "0.1.0"

[boundaries.web]
files = ["src/web/**"]
deny = ["secrets"]

[boundaries.secrets]
files = ["src/secrets/**"]
`,
      ],
      [
        "src/secrets/key.fsh",
        `export const TOKEN = "abc";\n`,
      ],
      [
        "src/shared/bridge.fsh",
        `import { TOKEN } from "../secrets/key.fsh";\nexport function getToken(): string { return TOKEN; }\n`,
      ],
      [
        "src/web/handler.fsh",
        `import { getToken } from "../shared/bridge.fsh";\nexport function handle(): string { return getToken(); }\n`,
      ],
      [
        "src/main.fsh",
        `import { handle } from "./web/handler.fsh";\nfunction main() { console.log(handle()); }\n`,
      ],
    ]);

    const entry = join(dir, "src/main.fsh");
    let caught: CompileError | undefined = undefined;
    try {
      checkProgram(offlineSession(false), entry);
    } catch (e) {
      if (e instanceof CompileError) caught = e;
    }
    assert(caught !== undefined, "expected E0915 from checkProgram");
    assert(caught!.code === "E0915", `expected E0915, got ${caught!.code}`);
    assert(
      caught!.message.includes("layer 'web' denies 'secrets'"),
      `unexpected message: ${caught!.message}`,
    );
    assert(
      caught!.message.includes(
        "src/web/handler.fsh -> src/shared/bridge.fsh -> src/secrets/key.fsh",
      ),
      `missing chain: ${caught!.message}`,
    );
  } finally {
    removeTempDir(dir);
  }
});
