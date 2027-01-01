import { gunzipSync } from "std:zlib";

// Production pprof CPU profiles to LLVM ASCII sample profiles for `fishc build --release --pgo-from`.
// Decodes raw or gzipped pprof protobuf profiles, rewrites defined Fish IR functions to dot-free
// canonical symbols (LLVM's `FunctionSamples::getCanonicalFnName` strips everything from the first
// `.` onward), and emits `func:total:head` + relative line offset sample records for clang's
// `-fprofile-sample-use`.

export type PprofSample = {
  functionName: string;
  file: string;
  line: i64;
  weight: i64;
};

export type DecodedPprof = {
  sampleType: string;
  samples: PprofSample[];
  totalWeight: i64;
};

export type ProfiledFunction = {
  rawSymbol: string;
  canonicalSymbol: string;
  fishName: string;
  file: string;
  startLine: i64;
};

export type SampleProfileResult = {
  profileText: string;
  matchedFunctions: usize;
  totalFunctions: usize;
  matchedSamples: i64;
  totalSamples: i64;
  unmatchedNames: string[];
};

export type RewrittenIr = {
  ir: string;
  functions: ProfiledFunction[];
  renames: Map<string, string>;
};

type Reader = { data: u8[]; at: usize };

function varint(r: Mut<Reader>): i64 throws Error {
  let v: i64 = 0;
  let shift: i64 = 0;
  while (true) {
    if (r.at >= r.data.length || shift > 63)
      throw new Error("the profile ends in the middle of a number");
    const b = r.data[r.at];
    r.at++;
    v = v | (((b & 0x7f) as i64) << shift);
    if ((b & 0x80) === 0) return v;
    shift += 7;
  }
}

type Field = { number: i64; value: i64; bytes: u8[] };

function fields(data: Ref<u8[]>): Field[] throws Error {
  let r: Reader = { data: data.clone(), at: 0 };
  let out: Field[] = [];
  while (r.at < r.data.length) {
    const key = varint(r);
    const wire = key & 7;
    const num = key >> 3;
    if (num <= 0) throw new Error("the profile contains an invalid protobuf tag");
    if (wire === 0) out.push({ number: num, value: varint(r), bytes: [] });
    else if (wire === 2) {
      const rawLen = varint(r);
      if (rawLen < 0)
        throw new Error("the profile contains a negative field length");
      const n = rawLen as usize;
      if (r.at + n > r.data.length)
        throw new Error("the profile ends in the middle of a field");
      out.push({
        number: num,
        value: 0,
        bytes: r.data.slice(r.at as i64, (r.at + n) as i64),
      });
      r.at += n;
    } else if (wire === 1) {
      if (r.at + 8 > r.data.length)
        throw new Error("the profile ends in the middle of a 64-bit field");
      r.at += 8;
    } else if (wire === 5) {
      if (r.at + 4 > r.data.length)
        throw new Error("the profile ends in the middle of a 32-bit field");
      r.at += 4;
    } else {
      throw new Error("the profile isn't pprof's protobuf");
    }
  }
  return out;
}

function numbers(f: Ref<Field>): i64[] throws Error {
  if (f.bytes.length === 0) return [f.value];
  let r: Reader = { data: f.bytes.clone(), at: 0 };
  let out: i64[] = [];
  while (r.at < r.data.length) out.push(varint(r));
  return out;
}

type PprofFn = {
  name: string;
  systemName: string;
  filename: string;
  startLine: i64;
};

type PprofLoc = {
  functionId: i64;
  line: i64;
};

// Decodes a raw or gzipped pprof protobuf profile into leaf-frame samples.
export function decodePprof(data: Ref<u8[]>): DecodedPprof throws Error {
  if (data.length === 0) throw new Error("the pprof profile is empty");
  let bytes: u8[] = data.clone();
  if (data.length >= 2 && data[0] === 0x1f && data[1] === 0x8b) {
    try {
      bytes = gunzipSync(data.clone());
    } catch (e) {
      throw new Error(
        `the profile is gzipped but doesn't unzip: ${(e as { message: string }).message}`,
      );
    }
  }
  if (bytes.length === 0) throw new Error("the pprof profile is empty");
  const top = fields(bytes);
  let strings: string[] = [];
  const text = new TextDecoder();
  for (const f of top) if (f.number === 6) strings.push(text.decode(f.bytes));
  const named = (i: i64): string =>
    i >= 0 && i < (strings.length as i64) ? strings[i as usize]! : "";

  let types: string[] = [];
  let functions = new Map<i64, PprofFn>();
  let locations = new Map<i64, PprofLoc>();

  for (const f of top) {
    if (f.number === 1) {
      for (const g of fields(f.bytes))
        if (g.number === 1) types.push(named(g.value));
    } else if (f.number === 5) {
      let id: i64 = 0;
      let name = "";
      let systemName = "";
      let filename = "";
      let startLine: i64 = 0;
      for (const g of fields(f.bytes)) {
        if (g.number === 1) id = g.value;
        else if (g.number === 2) name = named(g.value);
        else if (g.number === 3) systemName = named(g.value);
        else if (g.number === 4) filename = named(g.value);
        else if (g.number === 5) startLine = g.value;
      }
      functions.set(id, { name, systemName, filename, startLine });
    }
  }

  for (const f of top) {
    if (f.number !== 4) continue;
    let id: i64 = 0;
    let fnId: i64 = 0;
    let line: i64 = 0;
    let sawLine = false;
    for (const g of fields(f.bytes)) {
      if (g.number === 1) id = g.value;
      else if (g.number === 4 && !sawLine) {
        for (const h of fields(g.bytes)) {
          if (h.number === 1) fnId = h.value;
          else if (h.number === 2) line = h.value;
        }
        sawLine = true;
      }
    }
    locations.set(id, { functionId: fnId, line });
  }

  if (strings.length === 0 || types.length === 0)
    throw new Error(
      "the profile has no string table or sample types; is it a pprof profile?",
    );

  // Pick the primary CPU/sample count column: prefer samples, cpu, count, nanoseconds, else 0.
  let valIdx: i64 = types.indexOf("samples");
  if (valIdx < 0) valIdx = types.indexOf("cpu");
  if (valIdx < 0) valIdx = types.indexOf("count");
  if (valIdx < 0) valIdx = types.indexOf("nanoseconds");
  if (valIdx < 0) valIdx = 0;

  let samples: PprofSample[] = [];
  let totalWeight: i64 = 0;

  for (const f of top) {
    if (f.number !== 2) continue;
    let locs: i64[] = [];
    let values: i64[] = [];
    for (const g of fields(f.bytes)) {
      if (g.number === 1) for (const n of numbers(g)) locs.push(n);
      else if (g.number === 2) for (const n of numbers(g)) values.push(n);
    }
    if (locs.length === 0 || values.length <= (valIdx as usize)) continue;
    const weight = values[valIdx as usize]!;
    if (weight <= 0) continue;
    const loc = locations.get(locs[0]!);
    if (loc === undefined) continue;
    const fn = functions.get(loc.functionId);
    if (fn === undefined) continue;
    const functionName = fn.name !== "" ? fn.name : fn.systemName;
    if (functionName === "") continue;
    samples.push({
      functionName,
      file: fn.filename,
      line: loc.line > 0 ? loc.line : 0,
      weight,
    });
    totalWeight += weight;
  }

  return {
    sampleType: types[valIdx as usize]!,
    samples,
    totalWeight,
  };
}

// Attaches `"use-sample-profile"` right after a function's parameter list (and optional
// `unnamed_addr` / `local_unnamed_addr`), before `uwtable` / `personality` / `!dbg`, so LLVM's
// `SampleProfileLoader` applies `-fprofile-sample-use` records to this function.
export function withSampleProfileAttr(header: string): string {
  if (header.includes('"use-sample-profile"')) return header;
  const sig = header.indexOf('"(');
  const close = sig >= 0 ? header.indexOf(")", sig + 2) : header.indexOf(")");
  if (close < 0) return header;
  let at = close + 1;
  if (header.slice(at).startsWith(" unnamed_addr")) at += 13;
  else if (header.slice(at).startsWith(" local_unnamed_addr")) at += 19;
  return `${header.slice(0, at)} "use-sample-profile"${header.slice(at)}`;
}

// Sanitizes an IR symbol to identifier-safe characters so LLVM's `SampleProfileReaderText`
// (`ParseHead` splits on `:` and whitespace, and `getCanonicalFnName` strips from `.`) parses
// and matches it cleanly.
export function canonicalizeSymbol(raw: string): string {
  return raw.replace(/[^A-Za-z0-9_]/g, "_");
}

function isIdentChar(ch: i64): boolean {
  return (
    (ch >= 48 && ch <= 57) ||
    (ch >= 65 && ch <= 90) ||
    (ch >= 97 && ch <= 122) ||
    ch === 95
  );
}

// Collects existing `@fsh_...` and `@"fsh_..."` symbols in `ir` so canonicalized user functions
// never collide with runtime declarations or globals.
function seedExistingFshSymbols(ir: string, used: Mut<Set<string>>): void {
  let pos: i64 = ir.indexOf("@fsh_", 0);
  while (pos >= 0) {
    let end = pos + 5;
    while (end < (ir.length as i64) && isIdentChar(ir.charCodeAt(end as usize) as i64))
      end++;
    used.add(ir.slice(pos + 1, end));
    pos = ir.indexOf("@fsh_", end);
  }
  pos = ir.indexOf('@"fsh_', 0);
  while (pos >= 0) {
    const close = ir.indexOf('"', pos + 2);
    if (close < 0) break;
    used.add(ir.slice(pos + 2, close));
    pos = ir.indexOf('@"fsh_', close + 1);
  }
}

// Rewrites defined Fish functions that carry `!dbg` metadata from `@"fsh.<name>"` to dot-free
// canonical symbols `@"fsh_<sanitized>"` across the entire IR module so LLVM's
// `FunctionSamples::getCanonicalFnName` does not strip the symbol down to `"fsh"`.
export function rewriteIrForSamplePgo(ir: string): RewrittenIr {
  const lines = ir.split("\n");
  let diFiles = new Map<string, string>();
  let subprograms = new Map<string, { file: string; line: i64 }>();

  for (const line of lines) {
    if (!line.startsWith("!")) continue;
    const eq = line.indexOf(" = ");
    if (eq < 0) continue;
    const id = line.slice(0, eq);
    const rhs = line.slice(eq + 3);
    if (rhs.startsWith("!DIFile(")) {
      const m = /filename: "([^"]*)"/.exec(rhs);
      if (m !== null) diFiles.set(id, m[1]!);
    } else if (rhs.startsWith("distinct !DISubprogram(")) {
      const fm = /file: (!\d+)/.exec(rhs);
      const lm = /line: (\d+)/.exec(rhs);
      const fileRef = fm !== null ? fm[1]! : "";
      const lineNum = lm !== null ? (Number(lm[1]!)! as i64) : 0;
      subprograms.set(id, { file: fileRef, line: lineNum });
    }
  }

  let used = new Set<string>();
  seedExistingFshSymbols(ir, used);
  let renames = new Map<string, string>();
  let functions: ProfiledFunction[] = [];

  for (const line of lines) {
    if (!line.startsWith("define ")) continue;
    const start = line.indexOf('@"fsh.');
    if (start < 0) continue;
    const end = line.indexOf('"(', start + 2);
    if (end < 0) continue;
    const dbgMatch = / !dbg (!\d+) \{$/.exec(line);
    if (dbgMatch === null) continue;
    const sp = subprograms.get(dbgMatch[1]!);
    if (sp === undefined) continue;

    const rawSymbol = line.slice(start + 2, end);
    const fishName = rawSymbol.slice(4);
    const base = canonicalizeSymbol(rawSymbol);
    let canonical = base;
    let suffix: i64 = 1;
    while (used.has(canonical)) {
      canonical = `${base}_${suffix}`;
      suffix++;
    }
    used.add(canonical);

    renames.set(`@"${rawSymbol}"`, `@"${canonical}"`);
    const file = diFiles.get(sp.file) ?? "";
    functions.push({
      rawSymbol,
      canonicalSymbol: canonical,
      fishName,
      file,
      startLine: sp.line,
    });
  }

  if (renames.size === 0) return { ir, functions, renames };

  // Single linear pass replacing every exact `@"fsh.<name>"` symbol token in the IR.
  let out: string[] = [];
  let cursor: i64 = 0;
  let at = ir.indexOf('@"fsh.', cursor);
  while (at >= 0) {
    const close = ir.indexOf('"', at + 2);
    if (close < 0) break;
    const token = ir.slice(at, close + 1);
    const mapped = renames.get(token);
    if (mapped !== undefined) {
      out.push(ir.slice(cursor, at));
      out.push(mapped);
      cursor = close + 1;
    } else {
      out.push(ir.slice(cursor, close + 1));
      cursor = close + 1;
    }
    at = ir.indexOf('@"fsh.', cursor);
  }
  out.push(ir.slice(cursor));

  return { ir: out.join(""), functions, renames };
}

function normalizeName(name: string): string {
  let s = name;
  if (s.startsWith("_fsh.") || s.startsWith("_fsh_")) s = s.slice(1);
  if (s.startsWith("fsh.") || s.startsWith("fsh_")) s = s.slice(4);
  return s;
}

// Converts decoded pprof samples into LLVM ASCII sample profile text keyed by each matched
// function's dot-free canonical IR symbol, supporting both line-level and function-level samples.
export function buildSampleProfile(
  decoded: Ref<DecodedPprof>,
  functions: Ref<ProfiledFunction[]>,
): SampleProfileResult {
  let byCanonical = new Map<string, usize>();
  let byRaw = new Map<string, usize>();
  let byFish = new Map<string, usize>();
  let byBase = new Map<string, usize>();
  let ambiguousBase = new Set<string>();

  for (let i: usize = 0; i < functions.length; i++) {
    const fn: Ref<ProfiledFunction> = functions[i]!;
    byCanonical.set(fn.canonicalSymbol, i);
    byRaw.set(fn.rawSymbol, i);
    byFish.set(fn.fishName, i);
    const colon = fn.fishName.indexOf(":");
    if (colon > 0) {
      const base = fn.fishName.slice(0, colon);
      if (byBase.has(base)) ambiguousBase.add(base);
      else byBase.set(base, i);
    }
  }

  const resolveFn = (name: string): usize | undefined => {
    const c = byCanonical.get(name);
    if (c !== undefined) return c;
    const r = byRaw.get(name);
    if (r !== undefined) return r;
    const f = byFish.get(name);
    if (f !== undefined) return f;
    const norm = normalizeName(name);
    const nf = byFish.get(norm);
    if (nf !== undefined) return nf;
    const nc = byCanonical.get(canonicalizeSymbol(`fsh_${norm}`));
    if (nc !== undefined) return nc;
    if (!ambiguousBase.has(norm)) {
      const nb = byBase.get(norm);
      if (nb !== undefined) return nb;
    }
    return undefined;
  };

  let totals = new Map<string, i64>();
  let lineMaps = new Map<string, Map<i64, i64>>();
  let matchedSamples: i64 = 0;
  let unmatchedSet = new Set<string>();

  for (const s of decoded.samples) {
    const idx = resolveFn(s.functionName);
    if (idx === undefined) {
      unmatchedSet.add(s.functionName);
      continue;
    }
    const fn: Ref<ProfiledFunction> = functions[idx]!;
    matchedSamples += s.weight;
    const prevTotal = totals.get(fn.canonicalSymbol) ?? 0;
    totals.set(fn.canonicalSymbol, prevTotal + s.weight);

    // Line-level sample: relative offset from DISubprogram start line.
    // Function-level fallback (line === 0): attribute to offset 0 (function entry).
    const rel: i64 =
      s.line > 0 && fn.startLine > 0 && s.line >= fn.startLine
        ? s.line - fn.startLine
        : 0;
    const prev = lineMaps.get(fn.canonicalSymbol);
    let lines = prev !== undefined ? prev.clone() : new Map<i64, i64>();
    const prevLine = lines.get(rel) ?? 0;
    lines.set(rel, prevLine + s.weight);
    lineMaps.set(fn.canonicalSymbol, lines);
  }

  let matchedNames: string[] = [];
  for (const name of totals.keys()) matchedNames.push(name);
  matchedNames.sort();

  let profileLines: string[] = [];
  for (const name of matchedNames) {
    const total = totals.get(name) ?? 0;
    const lines = lineMaps.get(name);
    const head = lines !== undefined ? (lines.get(0) ?? total) : total;
    profileLines.push(`${name}:${total}:${head}`);
    if (lines !== undefined) {
      let offsets: i64[] = [];
      for (const off of lines.keys()) offsets.push(off);
      offsets.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
      for (const off of offsets)
        profileLines.push(` ${off}: ${lines.get(off) ?? 0}`);
    }
  }

  let unmatchedNames: string[] = [];
  for (const u of unmatchedSet) unmatchedNames.push(u);
  unmatchedNames.sort();

  return {
    profileText:
      profileLines.length > 0 ? `${profileLines.join("\n")}\n` : "",
    matchedFunctions: matchedNames.length,
    totalFunctions: functions.length,
    matchedSamples,
    totalSamples: decoded.totalWeight,
    unmatchedNames,
  };
}

// Formats a concise coverage summary or staleness warning for stderr.
export function formatSampleCoverage(
  res: Ref<SampleProfileResult>,
  pprofPath: string,
): string {
  if (res.totalSamples === 0)
    return `fishc build: warning: --pgo-from '${pprofPath}' has 0 samples; sample PGO skipped`;
  const pct = Math.round(
    ((res.matchedSamples as f64) * 100.0) / (res.totalSamples as f64),
  ) as i64;
  if (res.matchedSamples === 0)
    return `fishc build: warning: --pgo-from '${pprofPath}' matched 0/${res.totalSamples} samples (0%, ${res.unmatchedNames.length} unmatched functions); profile may be stale`;
  if (res.unmatchedNames.length > 0 || pct < 50)
    return `fishc build: warning: --pgo-from '${pprofPath}' matched ${res.matchedSamples}/${res.totalSamples} samples (${pct}%, ${res.matchedFunctions}/${res.totalFunctions} functions, ${res.unmatchedNames.length} unmatched)`;
  return `fishc build: --pgo-from '${pprofPath}' matched ${res.matchedSamples}/${res.totalSamples} samples (${pct}%, ${res.matchedFunctions}/${res.totalFunctions} functions)`;
}
