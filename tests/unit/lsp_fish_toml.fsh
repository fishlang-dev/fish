import {
  CAPABILITIES,
  DIST_TARGETS,
  editionNamed,
  readManifest,
} from "../../src/manifest.fsh";
import {
  CAPABILITY_VALUES,
  DEPENDENCY_KEY_SPECS,
  DIST_TARGET_VALUES,
  EDITION_VALUES,
  LINT_LEVEL_VALUES,
  MANIFEST_SECTIONS,
  PROFILE_KEY_SPECS,
  PROFILE_OPT_VALUES,
  PROFILE_PANIC_VALUES,
  RUST_DEPENDENCY_KEY_SPECS,
  manifestKeyNames,
  manifestSectionIndex,
  manifestValueNames,
} from "../../src/manifest_schema.fsh";
import {
  manifestCompletions,
  manifestHover,
  type ManifestCompletionItem,
} from "../../src/lsp_manifest.fsh";
import { Server, type Params } from "../../src/lsp.fsh";
import { same } from "./support.fsh";

function labelsOf(items: Ref<ManifestCompletionItem[]>): string[] {
  let out: string[] = [];
  for (const item of items) out.push(item.label);
  return out;
}

function findItem(
  items: Ref<ManifestCompletionItem[]>,
  label: string,
): ManifestCompletionItem | undefined {
  for (const item of items) {
    if (item.label === label) return item.clone();
  }
  return undefined;
}

function sampleValueFor(section: string, key: string): string {
  if (section === "package") {
    if (key === "name") return '"demo"';
    if (key === "version") return '"0.1.0"';
    if (key === "entry") return '"src/main.fsh"';
    if (key === "lib") return '"src/lib.fsh"';
    if (key === "edition") return '"native"';
    if (key === "capabilities") return '["net"]';
    if (key === "include") return '["src/**"]';
    if (key === "exclude") return '["tmp/**"]';
    if (key === "unstable") return '["fast-io"]';
    if (key === "toolchain") return '"0.1.0"';
    if (key === "description") return '"A demo package"';
    if (key === "license") return '"MIT"';
    if (key === "repository") return '"https://github.com/example/demo"';
    if (key === "authors") return '["Ada <ada@example.com>"]';
    if (key === "links") return '["sqlite3"]';
  }
  if (section === "registry" && key === "url")
    return '"https://registry.example.com"';
  if (section === "comptime" && key === "reads") return '["assets/*.txt"]';
  if (section === "sql" && key === "schema") return '"schema.sql"';
  if (section === "fmt") {
    if (key === "exclude") return '["gen/**"]';
    if (key === "width") return "100";
    if (key === "sortImports") return "true";
  }
  if (section === "jsx" && key === "stylesheet") return '"styles.css"';
  if (section === "i18n" && key === "source") return '"locales/en.json"';
  if (section === "frontend" && key === "entry") return '"web/main.fsh"';
  if (section === "workspace" && key === "members") return '["packages/*"]';
  if (section === "profile.dev" || section === "profile.release") {
    if (key === "opt") return "2";
    if (key === "debug") return "true";
    if (key === "overflow-checks") return "true";
    if (key === "panic") return '"unwind"';
  }
  if (section === "dist" && key === "targets")
    return '["aarch64-apple-darwin"]';
  if (section === "licenses") {
    if (key === "allow") return '["MIT", "Apache-2.0"]';
    if (key === "allow-packages" || key === "allowPackages")
      return '["demo-dep"]';
  }
  if (section === "app") {
    if (key === "title") return '"Demo App"';
    if (key === "identifier" || key === "bundle-id")
      return '"com.example.demo"';
    if (key === "width") return "1024";
    if (key === "height") return "768";
    if (key === "resizable") return "true";
    if (key === "icon") return '"assets/icon.icns"';
  }
  return '""';
}

test("schema parity: every section and fixed key in MANIFEST_SECTIONS is accepted by readManifest", () => {
  let seenSections = new Set<string>();
  for (const sec of MANIFEST_SECTIONS) {
    assert(
      !seenSections.has(sec.name),
      `duplicate section '${sec.name}' in MANIFEST_SECTIONS`,
    );
    seenSections.add(sec.name);
    assert(sec.doc.trim() !== "", `section '${sec.name}' is missing docs`);
    if (sec.containerOnly === true) continue;

    // Build a valid manifest containing `[package]` plus this section and all its fixed keys.
    let pkgLines: string[] = [
      "[package]",
      'name = "demo"',
      'version = "0.1.0"',
    ];
    if (sec.name === "package") {
      for (const k of sec.keys) {
        assert(k.doc.trim() !== "", `key 'package.${k.name}' is missing docs`);
        if (k.name === "name" || k.name === "version") continue;
        pkgLines.push(`${k.name} = ${sampleValueFor("package", k.name)}`);
      }
      const src = pkgLines.join("\n") + "\n";
      try {
        const m = readManifest(src, "/tmp/demo");
        same(m.name, "demo", "package name");
      } catch (e) {
        assert(false, `readManifest rejected [package] schema keys: ${e.message}`);
      }
      continue;
    }

    let lines = pkgLines.clone();
    lines.push("");
    lines.push(`[${sec.name}]`);
    for (const k of sec.keys) {
      assert(
        k.doc.trim() !== "",
        `key '${sec.name}.${k.name}' is missing docs`,
      );
      if (sec.name === "licenses" && k.name === "allowPackages") continue;
      if (sec.name === "app" && k.name === "bundle-id") continue;
      lines.push(`${k.name} = ${sampleValueFor(sec.name, k.name)}`);
    }
    const src = lines.join("\n") + "\n";
    try {
      const _m = readManifest(src, "/tmp/demo");
    } catch (e) {
      assert(
        false,
        `readManifest rejected section [${sec.name}]: ${e.message}`,
      );
    }
    if (sec.name === "licenses") {
      let aliasLines = pkgLines.clone();
      aliasLines.push("");
      aliasLines.push("[licenses]");
      aliasLines.push('allow = ["MIT"]');
      aliasLines.push('allowPackages = ["demo-dep"]');
      try {
        const _m2 = readManifest(aliasLines.join("\n") + "\n", "/tmp/demo");
      } catch (e) {
        assert(
          false,
          `readManifest rejected [licenses] allowPackages alias: ${e.message}`,
        );
      }
    }
  }

  // Unknown section and unknown key are rejected by readManifest.
  let rejectedSection = false;
  try {
    const _m = readManifest(
      '[package]\nname = "demo"\nversion = "0.1.0"\n\n[not-a-section]\n',
      "/tmp/demo",
    );
  } catch (_e) {
    rejectedSection = true;
  }
  assert(rejectedSection, "readManifest should reject an unknown section");

  let rejectedKey = false;
  try {
    const _m = readManifest(
      '[package]\nname = "demo"\nversion = "0.1.0"\nnot-a-key = "x"\n',
      "/tmp/demo",
    );
  } catch (_e) {
    rejectedKey = true;
  }
  assert(rejectedKey, "readManifest should reject an unknown key in [package]");
});

test("schema parity: known enum values and dependency keys match manifest validation", () => {
  // Capabilities
  const capNames = manifestValueNames(CAPABILITY_VALUES);
  same(capNames.join(","), CAPABILITIES.join(","), "capabilities parity");

  // Dist targets
  const distNames = manifestValueNames(DIST_TARGET_VALUES);
  same(distNames.join(","), DIST_TARGETS.join(","), "dist targets parity");

  // Editions
  for (const ev of EDITION_VALUES) {
    assert(
      editionNamed(ev.value) !== undefined,
      `editionNamed rejected schema edition '${ev.value}'`,
    );
  }

  // Profile keys and values
  const optVals = manifestValueNames(PROFILE_OPT_VALUES);
  for (const opt of optVals) {
    const rendered = /^[0-9]$/.test(opt) ? opt : `"${opt}"`;
    const src = `[package]\nname = "demo"\nversion = "0.1.0"\n[profile.dev]\nopt = ${rendered}\n`;
    try {
      const m = readManifest(src, "/tmp/demo");
      same(m.devProfile?.opt ?? "", opt, `profile opt ${opt}`);
    } catch (e) {
      assert(false, `readManifest rejected profile opt '${opt}': ${e.message}`);
    }
  }
  for (const p of manifestValueNames(PROFILE_PANIC_VALUES)) {
    const src = `[package]\nname = "demo"\nversion = "0.1.0"\n[profile.release]\npanic = "${p}"\n`;
    try {
      const m = readManifest(src, "/tmp/demo");
      same(m.releaseProfile?.panic ?? "", p, `profile panic ${p}`);
    } catch (e) {
      assert(false, `readManifest rejected profile panic '${p}': ${e.message}`);
    }
  }
  same(
    manifestKeyNames(PROFILE_KEY_SPECS).join(","),
    "opt,debug,overflow-checks,panic",
    "profile keys",
  );

  // Lint levels
  for (const lvl of manifestValueNames(LINT_LEVEL_VALUES)) {
    const src = `[package]\nname = "demo"\nversion = "0.1.0"\n[lint]\nR1 = "${lvl}"\n`;
    try {
      const _m = readManifest(src, "/tmp/demo");
    } catch (e) {
      assert(false, `readManifest rejected lint level '${lvl}': ${e.message}`);
    }
  }

  // Dependency keys and rust-dependency keys
  const depSrc =
    '[package]\nname = "demo"\nversion = "0.1.0"\n[dependencies]\na = { version = "^1.0.0", capabilities = ["net"] }\nb = { path = "../b" }\nc = { git = "https://example.com/c.git", rev = "0123456" }\nd = { workspace = true }\n[rust-dependencies]\nserde = { version = "1", features = ["derive"], default-features = false, package = "serde" }\nlocal = { path = "../local" }\nrepo = { git = "https://example.com/r.git", rev = "abc" }\ntagged = { git = "https://example.com/r.git", tag = "v1" }\nbranched = { git = "https://example.com/r.git", branch = "main" }\n';
  try {
    const _m = readManifest(depSrc, "/tmp/demo");
  } catch (e) {
    assert(false, `readManifest rejected dependency schema keys: ${e.message}`);
  }
  assert(
    manifestSectionIndex("package") >= 0 &&
      manifestKeyNames(DEPENDENCY_KEY_SPECS).length === 6 &&
      manifestKeyNames(RUST_DEPENDENCY_KEY_SPECS).length === 9,
    "dependency key specs counts",
  );
});

test("completion: section headers offer all non-container sections with docs and filter by prefix", () => {
  const all = manifestCompletions("[", 0, 1);
  const labels = labelsOf(all);
  for (const want of [
    "package",
    "dependencies",
    "dev-dependencies",
    "rust-dependencies",
    "registry",
    "comptime",
    "sql",
    "fmt",
    "lint",
    "jsx",
    "i18n",
    "frontend",
    "paths",
    "workspace",
    "workspace.dependencies",
    "profile.dev",
    "profile.release",
    "dist",
    "scripts",
  ]) {
    assert(labels.includes(want), `missing section completion '${want}'`);
    const item = findItem(all, want);
    assert(
      item !== undefined && item!.documentation.value.trim() !== "",
      `section '${want}' completion missing documentation`,
    );
  }
  assert(!labels.includes(""), "empty top-level table should not be offered");
  assert(
    !labels.includes("profile"),
    "container-only [profile] should not be offered",
  );

  const filtered = manifestCompletions("[pro", 0, 4);
  same(
    labelsOf(filtered).join(","),
    "profile.dev,profile.release",
    "filtered [pro sections",
  );

  // Inside a comment offers nothing.
  same(
    `${manifestCompletions("# [pac", 0, 6).length}`,
    "0",
    "no completions inside comment",
  );
});

test("completion: section keys skip already-present keys and filter by prefix", () => {
  const src = '[package]\nname = "app"\nversion = "0.1.0"\n\n';
  const items = manifestCompletions(src, 3, 0);
  const labels = labelsOf(items);
  assert(!labels.includes("name"), "should skip existing 'name'");
  assert(!labels.includes("version"), "should skip existing 'version'");
  assert(labels.includes("edition"), "should offer 'edition'");
  assert(labels.includes("capabilities"), "should offer 'capabilities'");
  assert(labels.includes("license"), "should offer 'license'");

  const prefixed = manifestCompletions(
    '[package]\nname = "app"\ned\n',
    2,
    2,
  );
  same(labelsOf(prefixed).join(","), "edition", "prefix 'ed' matches edition");

  // [lint] offers lint rules and skips already configured ones.
  const lintItems = manifestCompletions('[lint]\nR1 = "off"\nR\n', 2, 1);
  const lintLabels = labelsOf(lintItems);
  assert(!lintLabels.includes("R1"), "should skip existing lint rule R1");
  assert(lintLabels.includes("R2"), "should offer lint rule R2");

  // [dependencies.util] offers dependency entry keys.
  const depSub = manifestCompletions(
    '[dependencies.util]\nversion = "^1.0.0"\n\n',
    2,
    0,
  );
  const depLabels = labelsOf(depSub);
  assert(!depLabels.includes("version"), "should skip existing 'version'");
  assert(depLabels.includes("capabilities"), "should offer 'capabilities'");
  assert(depLabels.includes("path"), "should offer 'path'");

  // Inline tables in [dependencies] and [rust-dependencies].
  const inlineDep = manifestCompletions(
    '[dependencies]\nutil = { version = "^1.0.0", ',
    1,
    29,
  );
  const inlineDepLabels = labelsOf(inlineDep);
  assert(
    !inlineDepLabels.includes("version") &&
      inlineDepLabels.includes("capabilities"),
    "inline dependency key completion",
  );
  const inlineRust = manifestCompletions(
    "[rust-dependencies]\nserde = { ",
    1,
    10,
  );
  assert(
    labelsOf(inlineRust).includes("default-features"),
    "inline rust-dependency key completion",
  );
});

test("completion: known values for edition, capabilities, booleans, profile, dist, and lint", () => {
  // Unquoted edition inserts quoted strings.
  const edUnquoted = manifestCompletions("[package]\nedition = ", 1, 10);
  same(
    labelsOf(edUnquoted).join(","),
    "native,rc,ts-compat",
    "edition values",
  );
  same(
    findItem(edUnquoted, "native")?.insertText ?? "",
    '"native"',
    "unquoted edition insertText is quoted",
  );

  // Quoted edition inserts unquoted value and filters by prefix.
  const edQuoted = manifestCompletions('[package]\nedition = "n', 1, 12);
  same(labelsOf(edQuoted).join(","), "native", "quoted edition prefix");
  same(
    findItem(edQuoted, "native")?.insertText ?? "",
    "native",
    "quoted edition insertText is unquoted",
  );

  // Capabilities array skips already-listed capabilities (single-line and multi-line).
  const caps = manifestCompletions(
    '[package]\ncapabilities = ["net", "',
    1,
    25,
  );
  same(
    labelsOf(caps).join(","),
    "fs,ffi,unsafe,spawn",
    "capabilities skips already present net",
  );

  const multiCaps = manifestCompletions(
    '[package]\ncapabilities = [\n  "net",\n  "f\n]',
    3,
    4,
  );
  same(
    labelsOf(multiCaps).join(","),
    "fs,ffi",
    "multi-line capabilities array prefix",
  );

  // Booleans insert bare true/false.
  const bools = manifestCompletions("[fmt]\nsortImports = ", 1, 14);
  same(labelsOf(bools).join(","), "true,false", "boolean values");
  same(
    findItem(bools, "true")?.insertText ?? "",
    "true",
    "boolean insertText is bare",
  );

  // Profile opt and panic.
  const opts = manifestCompletions("[profile.dev]\nopt = ", 1, 6);
  same(labelsOf(opts).join(","), "0,1,2,3,s,z", "profile opt values");
  same(findItem(opts, "2")?.insertText ?? "", "2", "opt 2 is bare");
  same(findItem(opts, "s")?.insertText ?? "", '"s"', "opt s is quoted");

  const panics = manifestCompletions('[profile.release]\npanic = "', 1, 9);
  same(labelsOf(panics).join(","), "unwind,abort", "profile panic values");

  // Dist targets.
  const targets = manifestCompletions('[dist]\ntargets = ["', 1, 12);
  same(
    labelsOf(targets).join(","),
    DIST_TARGETS.join(","),
    "dist targets completion",
  );

  // Lint levels.
  const lintVals = manifestCompletions('[lint]\nR1 = "', 1, 6);
  same(labelsOf(lintVals).join(","), "off,warn,error", "lint level values");

  // Inline table value completion.
  const inlineVal = manifestCompletions(
    '[dependencies]\nutil = { capabilities = ["',
    1,
    26,
  );
  same(
    labelsOf(inlineVal).join(","),
    "net,fs,ffi,unsafe,spawn",
    "inline dependency capabilities completion",
  );
});

test("hover: sections, keys, and known values return markdown docs; unknown/comments/whitespace return undefined", () => {
  const src = [
    "[package]",
    'name = "demo"',
    'edition = "native" # comment',
    'capabilities = ["net", "fs"]',
    "",
    "[profile.dev]",
    "opt = 2",
    "debug = true",
    'panic = "abort"',
    "",
    "[lint]",
    'R1 = "warn"',
    "",
    "[dependencies]",
    'util = { version = "^1.0.0", capabilities = ["spawn"] }',
    "",
    "[bogus]",
    'unknown = "x"',
  ].join("\n");

  // Section header hover
  const pkgHover = manifestHover(src, 0, 3);
  assert(
    pkgHover !== undefined &&
      pkgHover!.value.includes("[package]") &&
      pkgHover!.value.includes("Core metadata"),
    "hover on [package]",
  );
  const profHover = manifestHover(src, 5, 4);
  assert(
    profHover !== undefined && profHover!.value.includes("[profile.dev]"),
    "hover on [profile.dev]",
  );

  // Key hover
  const edKey = manifestHover(src, 2, 2);
  assert(
    edKey !== undefined &&
      edKey!.value.includes("`edition`") &&
      edKey!.value.includes('"native"'),
    "hover on edition key",
  );
  const lintKey = manifestHover(src, 11, 0);
  assert(
    lintKey !== undefined &&
      lintKey!.value.includes("`R1`") &&
      lintKey!.value.includes("eval"),
    "hover on lint rule R1",
  );
  const inlineKey = manifestHover(src, 14, 32);
  assert(
    inlineKey !== undefined && inlineKey!.value.includes("`capabilities`"),
    "hover on inline table key capabilities",
  );

  // Value hover
  const edVal = manifestHover(src, 2, 13);
  assert(
    edVal !== undefined &&
      edVal!.value.includes("native") &&
      edVal!.value.includes("ownership"),
    "hover on edition value native",
  );
  const capVal = manifestHover(src, 3, 18);
  assert(
    capVal !== undefined &&
      capVal!.value.includes("net") &&
      capVal!.value.includes("Network"),
    "hover on capability value net",
  );
  const optVal = manifestHover(src, 6, 6);
  assert(
    optVal !== undefined && optVal!.value.includes("Standard release"),
    "hover on opt value 2",
  );
  const debugVal = manifestHover(src, 7, 9);
  assert(
    debugVal !== undefined && debugVal!.value.includes("Enable"),
    "hover on boolean value true",
  );
  const panicVal = manifestHover(src, 8, 10);
  assert(
    panicVal !== undefined && panicVal!.value.includes("Abort"),
    "hover on panic value abort",
  );
  const lintVal = manifestHover(src, 11, 7);
  assert(
    lintVal !== undefined && lintVal!.value.includes("warnings"),
    "hover on lint level warn",
  );
  const inlineVal = manifestHover(src, 14, 48);
  assert(
    inlineVal !== undefined && inlineVal!.value.includes("Spawning"),
    "hover on inline capability value spawn",
  );

  // Comments, whitespace, unknown sections/keys return undefined.
  assert(
    manifestHover(src, 2, 22) === undefined,
    "hover inside comment should be undefined",
  );
  assert(
    manifestHover(src, 4, 0) === undefined,
    "hover on blank line should be undefined",
  );
  assert(
    manifestHover(src, 2, 8) === undefined,
    "hover on '=' should be undefined",
  );
  assert(
    manifestHover(src, 16, 2) === undefined,
    "hover on unknown section should be undefined",
  );
  assert(
    manifestHover(src, 17, 2) === undefined,
    "hover on unknown key should be undefined",
  );
});

test("LSP server dispatches textDocument/completion and textDocument/hover for fish.toml", () => {
  let server = new Server();
  const uri = "file:///tmp/demo/fish.toml";
  const text = '[package]\nname = "demo"\nedition = "native"\n\n[pro\n';
  server.documents.set(uri, text);

  // Hover on [package]
  const pHover: Params = {
    textDocument: { uri },
    position: { line: 0, character: 2 },
  };
  const hoverReply = server.request("textDocument/hover", pHover);
  assert("result" in hoverReply, "hover reply should succeed");
  if ("result" in hoverReply) {
    assert(
      hoverReply.result.includes('"kind":"markdown"') &&
        hoverReply.result.includes("[package]"),
      `unexpected hover JSON: ${hoverReply.result}`,
    );
  }

  // Hover on "native"
  const pVal: Params = {
    textDocument: { uri },
    position: { line: 2, character: 12 },
  };
  const valHover = server.request("textDocument/hover", pVal);
  if ("result" in valHover) {
    assert(
      valHover.result.includes("ownership"),
      `unexpected value hover JSON: ${valHover.result}`,
    );
  }

  // Hover on whitespace -> "null"
  const pBlank: Params = {
    textDocument: { uri },
    position: { line: 3, character: 0 },
  };
  const blankHover = server.request("textDocument/hover", pBlank);
  if ("result" in blankHover) {
    same(blankHover.result, "null", "hover on blank line returns null");
  }

  // Completion on [pro
  const pComp: Params = {
    textDocument: { uri },
    position: { line: 4, character: 4 },
  };
  const compReply = server.request("textDocument/completion", pComp);
  assert("result" in compReply, "completion reply should succeed");
  if ("result" in compReply) {
    assert(
      compReply.result.includes('"label":"profile.dev"') &&
        compReply.result.includes('"label":"profile.release"'),
      `unexpected completion JSON: ${compReply.result}`,
    );
  }

  // Formatting on fish.toml still returns "null"
  const pFmt: Params = {
    textDocument: { uri },
  };
  const fmtReply = server.request("textDocument/formatting", pFmt);
  if ("result" in fmtReply) {
    same(fmtReply.result, "null", "formatting fish.toml remains null");
  }
});
