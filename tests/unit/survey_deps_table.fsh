// Keeps src/deps.fsh's npm package table in sync with std: every shipped entry must reference
// real std modules and exported symbols, and no planned entry may name something std exports.
import { join } from "std:path";
import {
  packageEquivalents,
  stdReplacement,
  waitOf,
  type Equivalent,
} from "../../src/deps.fsh";
import { bunOnly, STD_MODULES } from "../../src/std.fsh";
import { read, root } from "./support.fsh";

// Names exported by a std module's Fish source text.
function exportedNames(src: string): Set<string> {
  let out = new Set<string>();
  const declRe =
    /^\s*export\s+(?:async\s+)?(?:macro\s+)?(?:abstract\s+)?(?:declare\s+)?(?:function\*?|class|type|interface|enum|const|let)\s+([A-Za-z_][A-Za-z0-9_]*)/gm;
  for (const m of src.matchAll(declRe)) {
    const name = m[1];
    if (name !== "") out.add(name);
  }
  const listRe = /^\s*export\s*\{([^}]+)\}/gm;
  for (const m of src.matchAll(listRe)) {
    const body = m[1];
    if (body === "") continue;
    for (const raw of body.split(",")) {
      const part = raw.trim();
      if (part === "") continue;
      const asAt = part.indexOf(" as ");
      let picked = "";
      if (asAt >= 0) {
        picked = part.slice(asAt + 4).trim();
      } else {
        const parts = part.split(/\s+/);
        picked = parts.length > 0 ? parts[parts.length - 1]! : "";
      }
      if (picked !== "") out.add(picked);
    }
  }
  return out;
}

function buildModuleExports(): Map<string, Set<string>> {
  let map = new Map<string, Set<string>>();
  for (const [mod, src] of Object.entries(STD_MODULES)) {
    if (bunOnly(mod)) continue;
    map.set(mod, exportedNames(src));
  }
  return map;
}

type StdRef = { mod: string; symbols: string[] };

const PROSE_STOP =
  /,\s+(?:with|over|from|reading|compiling|forwarding|sending|torn|also|seeded|typed|fetch|committed|its|which|as|an|serving|listening|COPY|and\s+(?:std:|URL|listeners|their|req\.|res\.))/;

function cleanSymbol(raw: string): string {
  const trimmed = raw.trim();
  if (
    trimmed === "" ||
    trimmed.startsWith("/") ||
    trimmed.startsWith("req.") ||
    trimmed.startsWith("res.")
  )
    return "";
  const words = trimmed.split(/\s+/);
  let tok = words.length > 0 ? words[0]! : "";
  const lt = tok.indexOf("<");
  if (lt >= 0) tok = tok.slice(0, lt);
  const lp = tok.indexOf("(");
  if (lp >= 0) tok = tok.slice(0, lp);
  if (tok.startsWith("@")) tok = tok.slice(1);
  const dot = tok.indexOf(".");
  if (dot >= 0) tok = tok.slice(0, dot);
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(tok)) return "";
  return tok;
}

// Extracts every `std:<mod>` reference and any symbol list following `std:<mod>'s ` from a
// package replacement description.
function stdRefsIn(desc: string): StdRef[] {
  let refs: StdRef[] = [];
  const modRe = /std:([a-zA-Z0-9_/-]+)/g;
  for (const m of desc.matchAll(modRe)) {
    const mod = m[1];
    if (mod === "") continue;
    const afterAt = m.index + (m[0].length as i64);
    const tail = desc.slice(afterAt);
    let symbols: string[] = [];
    if (tail.startsWith("'s ")) {
      let rest = tail.slice(3);
      // Stop before the next `std:` mention or sentence punctuation that ends the symbol list.
      const nextStd = rest.indexOf("std:");
      if (nextStd >= 0) rest = rest.slice(0, nextStd);
      for (const sep of [":", ";", "("]) {
        const idx = rest.indexOf(sep);
        if (idx >= 0) rest = rest.slice(0, idx);
      }
      const stopMatch = PROSE_STOP.exec(rest);
      if (stopMatch !== null) rest = rest.slice(0, stopMatch.index);
      // Also strip trailing " and " left over when splitting before "and std:..."
      if (rest.endsWith(" and ")) rest = rest.slice(0, (rest.length as i64) - 5);
      for (const chunk of rest.split(/,\s*|\s+and\s+/)) {
        const sym = cleanSymbol(chunk);
        if (sym !== "") symbols.push(sym);
      }
    }
    refs.push({ mod, symbols });
  }
  return refs;
}

// Checks one entry against std's modules and exports, returning every problem found.
function auditEntry(
  pkg: string,
  eq: Ref<Equivalent>,
  modExports: Ref<Map<string, Set<string>>>,
): string[] {
  let errors: string[] = [];
  const refs = stdRefsIn(eq.name);
  if (!eq.planned) {
    for (const r of refs) {
      const exports = modExports.get(r.mod);
      if (exports === undefined) {
        errors.push(`${pkg}: shipped entry names unknown module std:${r.mod}`);
        continue;
      }
      // Loader-generated modules (build, i18n) have empty source in STD_MODULES.
      if (exports.size === 0) continue;
      for (const sym of r.symbols) {
        if (!exports.has(sym)) {
          errors.push(
            `${pkg}: shipped entry names std:${r.mod}'s ${sym}, which std:${r.mod} does not export`,
          );
        }
      }
    }
  } else {
    for (const r of refs) {
      const exports = modExports.get(r.mod);
      if (exports === undefined) continue;
      if (r.symbols.length === 0) {
        errors.push(
          `${pkg}: planned entry names std:${r.mod}, which std already exports`,
        );
      } else {
        for (const sym of r.symbols) {
          if (exports.size === 0 || exports.has(sym)) {
            errors.push(
              `${pkg}: planned entry names std:${r.mod}'s ${sym}, which std already exports`,
            );
          }
        }
      }
    }
  }
  return errors;
}

test("every entry in src/deps.fsh matches std's actual modules and exports", () => {
  const modExports = buildModuleExports();
  let errors: string[] = [];
  const entries = packageEquivalents();
  assert(entries.length > 0, "package table is empty");
  for (const [pkg, eq] of entries) {
    for (const err of auditEntry(pkg, eq, modExports)) errors.push(err);
  }
  assert(
    errors.length === 0,
    `package table out of sync with std:\n${errors.join("\n")}`,
  );
});

test("src/deps.fsh has no duplicate package entries", () => {
  const src = read(join(root(), "src", "deps.fsh"));
  const fnStart = src.indexOf("function equivalents():");
  const fnEnd = src.indexOf("\n  return m;\n}", fnStart);
  assert(fnStart >= 0 && fnEnd > fnStart, "equivalents() not found");
  const body = src.slice(fnStart, fnEnd);
  let seen = new Set<string>();
  let dups: string[] = [];
  for (const m of body.matchAll(/m\.set\(\s*"([^"]+)"/g)) {
    const pkg = m[1];
    if (pkg === "") continue;
    if (seen.has(pkg)) dups.push(pkg);
    seen.add(pkg);
  }
  for (const m of body.matchAll(/add\(\s*m\s*,\s*\[([^\]]+)\]/g)) {
    const list = m[1];
    if (list === "") continue;
    for (const p of list.matchAll(/"([^"]+)"/g)) {
      const pkg = p[1];
      if (pkg === "") continue;
      if (seen.has(pkg)) dups.push(pkg);
      seen.add(pkg);
    }
  }
  assert(dups.length === 0, `duplicate package entries: ${dups.join(", ")}`);
});

test("CLI arg parsers map to parseArgs<T> and color libraries map to styleText", () => {
  for (const pkg of ["commander", "yargs", "minimist", "mri", "meow", "cac"]) {
    const rep = stdReplacement(pkg);
    assert(
      rep !== undefined &&
        rep.includes("std:util") &&
        rep.includes("parseArgs<T>"),
      `${pkg} -> ${rep ?? "undefined"}`,
    );
    assert(waitOf(pkg) === undefined, `${pkg} should not wait`);
  }
  for (const pkg of [
    "chalk",
    "picocolors",
    "kleur",
    "colorette",
    "ansi-colors",
  ]) {
    const rep = stdReplacement(pkg);
    assert(
      rep !== undefined &&
        rep.includes("std:util") &&
        rep.includes("styleText"),
      `${pkg} -> ${rep ?? "undefined"}`,
    );
    assert(waitOf(pkg) === undefined, `${pkg} should not wait`);
  }
  for (const pkg of [
    "fs-extra",
    "chokidar",
    "tmp",
    "execa",
    "cross-spawn",
    "diff",
    "qrcode",
    "@openfeature/server-sdk",
    "ora",
    "cli-progress",
    "strip-ansi",
    "debug",
    "yjs",
    "write-file-atomic",
    "proper-lockfile",
  ]) {
    assert(
      stdReplacement(pkg) !== undefined,
      `${pkg} should have a shipped std replacement`,
    );
    assert(waitOf(pkg) === undefined, `${pkg} should not wait`);
  }
});

test("auditEntry rejects shipped entries with missing modules or exports and planned entries already in std", () => {
  const modExports = buildModuleExports();
  const missingMod = auditEntry(
    "fake-mod-pkg",
    { name: "std:does_not_exist's Widget", planned: false },
    modExports,
  );
  assert(
    missingMod.length === 1 && missingMod[0]!.includes("unknown module"),
    `expected unknown module error, got: ${missingMod.join("; ")}`,
  );
  const missingSym = auditEntry(
    "fake-sym-pkg",
    { name: "std:util's doesNotExist", planned: false },
    modExports,
  );
  assert(
    missingSym.length === 1 && missingSym[0]!.includes("does not export"),
    `expected missing export error, got: ${missingSym.join("; ")}`,
  );
  const stalePlannedSym = auditEntry(
    "stale-planned-sym",
    { name: "std:util's parseArgs<T>", planned: true },
    modExports,
  );
  assert(
    stalePlannedSym.length === 1 &&
      stalePlannedSym[0]!.includes("already exports"),
    `expected stale planned symbol error, got: ${stalePlannedSym.join("; ")}`,
  );
  const stalePlannedMod = auditEntry(
    "stale-planned-mod",
    { name: "std:diff", planned: true },
    modExports,
  );
  assert(
    stalePlannedMod.length === 1 &&
      stalePlannedMod[0]!.includes("already exports"),
    `expected stale planned module error, got: ${stalePlannedMod.join("; ")}`,
  );
});
