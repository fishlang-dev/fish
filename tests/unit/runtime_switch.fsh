// Lightweight unit tests for per-unit runtime switching (flag parsing, validation,
// cache key stability, and unit backend resolution). Imports only src/runtime_units.fsh.
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  fishRuntimeUnits,
  hasFishRuntimePort,
  isKnownRuntimeUnit,
  parseRuntimeUnitFlags,
  resolveAllRuntimeUnits,
  resolveRuntimeUnitBackend,
  RUNTIME_UNITS,
  runtimeUnitCacheKey,
  runtimeUnitSpec,
} from "../../src/runtime_units.fsh";

test("registry contains expected core and optional runtime units defaulting to c", () => {
  const expected = [
    "prelude",
    "strings",
    "values",
    "casing",
    "collections",
    "numbers",
    "json",
    "format",
    "regex",
    "zones",
    "unicode",
    "timeline",
    "profile",
    "reactor",
    "fs",
    "net",
    "process",
    "child",
    "start",
  ];
  for (const name of expected) {
    assert(isKnownRuntimeUnit(name), `expected unit '${name}' in registry`);
    const spec = runtimeUnitSpec(name);
    assert(spec !== undefined, `spec missing for '${name}'`);
    assert(spec!.cSource === `src/runtime/${name}.c`, `cSource for '${name}'`);
    assert(
      spec!.fishSource === `src/runtime/fish/${name}.fsh`,
      `fishSource for '${name}'`,
    );
    assert(spec!.defaultBackend === "c", `default backend for '${name}'`);
  }
  assert(!isKnownRuntimeUnit("nonexistent"), "unknown unit should not match");
});

test("parses repeatable and comma-separated --runtime-unit flags", () => {
  const available = new Set<string>(["strings", "json", "numbers"]);
  const parsed = parseRuntimeUnitFlags(
    ["strings=fish,json=c", "numbers=fish"],
    { availableFishPorts: available },
  );
  assert(parsed.ok, `expected ok, got error`);
  if (!parsed.ok) return;
  assert(
    resolveRuntimeUnitBackend("strings", parsed.overrides) === "fish",
    "strings should resolve to fish",
  );
  assert(
    resolveRuntimeUnitBackend("numbers", parsed.overrides) === "fish",
    "numbers should resolve to fish",
  );
  assert(
    resolveRuntimeUnitBackend("json", parsed.overrides) === "c",
    "json should resolve to c",
  );
  assert(
    resolveRuntimeUnitBackend("regex", parsed.overrides) === "c",
    "unspecified unit should resolve to default c",
  );
  const fishUnits = fishRuntimeUnits(parsed.overrides);
  assert(
    fishUnits.length === 2,
    `expected 2 fish units, got ${fishUnits.length}`,
  );
  assert(fishUnits[0]!.name === "strings", "first fish unit in registry order");
  assert(
    fishUnits[1]!.name === "numbers",
    "second fish unit in registry order",
  );
});

test("later entries override earlier entries and all=c resets to defaults", () => {
  const available = new Set<string>(["strings", "json"]);
  const overridden = parseRuntimeUnitFlags(
    ["strings=fish,json=fish", "strings=c"],
    { availableFishPorts: available.clone() },
  );
  assert(overridden.ok, "expected ok");
  if (!overridden.ok) return;
  assert(
    resolveRuntimeUnitBackend("strings", overridden.overrides) === "c",
    "strings overridden back to c",
  );
  assert(
    resolveRuntimeUnitBackend("json", overridden.overrides) === "fish",
    "json remains fish",
  );
  assert(
    runtimeUnitCacheKey(overridden.overrides) === "json=fish",
    "only non-default override remains in cache key",
  );

  const reset = parseRuntimeUnitFlags(["strings=fish,json=fish", "all=c"], {
    availableFishPorts: available,
  });
  assert(reset.ok, "all=c should succeed");
  if (!reset.ok) return;
  assert(
    reset.overrides.length === 0,
    "all=c should leave zero non-default overrides",
  );
  assert(
    runtimeUnitCacheKey(reset.overrides) === "",
    "all=c cache key should be empty",
  );
});

test("all=fish succeeds when explicitly allowed or when all ports exist", () => {
  const allowed = parseRuntimeUnitFlags(["all=fish"], { allowUnported: true });
  assert(allowed.ok, "all=fish with allowUnported should succeed");
  if (!allowed.ok) return;
  assert(
    allowed.overrides.length === RUNTIME_UNITS.length,
    "all registered units should be switched to fish",
  );
  const resolved = resolveAllRuntimeUnits(allowed.overrides);
  for (const spec of RUNTIME_UNITS) {
    assert(
      resolved.get(spec.name) === "fish",
      `expected ${spec.name} to resolve to fish`,
    );
  }
});

test("refuses fish when no Fish port exists yet unless allowUnported is set", () => {
  const missing = parseRuntimeUnitFlags(["strings=fish"]);
  assert(!missing.ok, "strings=fish without port should fail");
  if (!missing.ok) {
    assert(
      missing.error.includes("has no Fish port yet") &&
        missing.error.includes("src/runtime/fish/strings.fsh"),
      `unexpected error: ${missing.error}`,
    );
  }

  const allMissing = parseRuntimeUnitFlags(["all=fish"]);
  assert(!allMissing.ok, "all=fish without ports should fail");
  if (!allMissing.ok) {
    assert(
      allMissing.error.includes("all=fish"),
      `unexpected error: ${allMissing.error}`,
    );
  }
});

test("detects Fish port on disk under sourceRoot", () => {
  try {
    const root = mkdtempSync(join(tmpdir(), "fish-rt-units-"));
    try {
      const dir = join(root, "src", "runtime", "fish");
      mkdirSync(dir, { recursive: true });
      writeFileSync(join(dir, "strings.fsh"), "// placeholder port\n");

      const stringsSpec = runtimeUnitSpec("strings")!;
      const jsonSpec = runtimeUnitSpec("json")!;
      assert(
        hasFishRuntimePort(stringsSpec, { sourceRoot: root }),
        "strings port on disk should be detected",
      );
      assert(
        !hasFishRuntimePort(jsonSpec, { sourceRoot: root }),
        "missing json port on disk should not be detected",
      );

      const okRes = parseRuntimeUnitFlags(["strings=fish"], {
        sourceRoot: root,
      });
      assert(okRes.ok, "strings=fish should succeed when file exists");

      const errRes = parseRuntimeUnitFlags(["json=fish"], { sourceRoot: root });
      assert(!errRes.ok, "json=fish should fail when file is missing");
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `unexpected io error: ${e.message}`);
  }
});

test("rejects malformed entries, unknown units, and unknown backends", () => {
  const badSyntax = parseRuntimeUnitFlags(["strings"]);
  assert(!badSyntax.ok, "missing '=' should fail");

  const emptyEntry = parseRuntimeUnitFlags(["strings=c,"]);
  assert(!emptyEntry.ok, "trailing comma empty entry should fail");

  const unknownUnit = parseRuntimeUnitFlags(["bogus=c"]);
  assert(!unknownUnit.ok, "unknown unit should fail");
  if (!unknownUnit.ok) {
    assert(
      unknownUnit.error.includes("unknown runtime unit 'bogus'"),
      `unexpected error: ${unknownUnit.error}`,
    );
  }

  const unknownBackend = parseRuntimeUnitFlags(["strings=rust"]);
  assert(!unknownBackend.ok, "unknown backend should fail");
  if (!unknownBackend.ok) {
    assert(
      unknownBackend.error.includes("unknown backend 'rust'"),
      `unexpected error: ${unknownBackend.error}`,
    );
  }
});

test("cache key is deterministic and order-independent", () => {
  const available = new Set<string>(["strings", "json", "numbers"]);
  const a = parseRuntimeUnitFlags(["strings=fish,json=fish,numbers=c"], {
    availableFishPorts: available.clone(),
  });
  const b = parseRuntimeUnitFlags(["numbers=c", "json=fish", "strings=fish"], {
    availableFishPorts: available.clone(),
  });
  const c = parseRuntimeUnitFlags(["strings=c,json=c"], {
    availableFishPorts: available,
  });
  assert(a.ok && b.ok && c.ok, "all parses should succeed");
  if (!a.ok || !b.ok || !c.ok) return;
  const keyA = runtimeUnitCacheKey(a.overrides);
  const keyB = runtimeUnitCacheKey(b.overrides);
  const keyC = runtimeUnitCacheKey(c.overrides);
  assert(keyA === "json=fish,strings=fish", `unexpected keyA: ${keyA}`);
  assert(
    keyA === keyB,
    `expected identical cache keys: '${keyA}' vs '${keyB}'`,
  );
  assert(keyC === "", `expected empty default key, got '${keyC}'`);
  assert(keyA !== keyC, "fish and c cache keys must never collide");
});
