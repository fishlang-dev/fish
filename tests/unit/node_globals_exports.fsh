// Node modules exporting Fish's globals: node:url (URL, URLSearchParams, URLPattern),
// node:util (TextEncoder, TextDecoder), node:perf_hooks (performance, Performance*),
// and node:zlib (top-level Z_* constants alongside constants.Z_*).
import { spawnSync } from "std:child_process";
import { mkdirSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { nodeCoverage } from "../../src/nodestd.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-node-globals-${name}-`);
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), file, out))
      warnings.push(formatError(w, file, src, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  if (warnings.length > 0) {
    removed(dir);
    same(warnings.join("\n"), "", `${name} build warnings`);
  }
  const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(ran.stdout);
  const stderr = text(ran.stderr);
  const code = ran.status ?? -1;
  removed(dir);
  assert(
    code === 0 && stderr === "",
    `${name} failed (exit ${code}):\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  return stdout;
}

test(
  "node:url exports URL, URLSearchParams and URLPattern via named and namespace imports",
  () => {
    const out = runProgram(
      "url",
      `import { URL, URLSearchParams, URLPattern } from "node:url";
import * as urlNs from "node:url";
import urlDef from "url";

function describeUrl(u: urlNs.URL, p: urlNs.URLSearchParams): string {
  return u.hostname + ":" + (p.get("k") ?? "");
}

function main(): void throws TypeError {
  const u1 = new URL("https://fish.dev/docs?k=named");
  const p1 = new URLSearchParams(u1.search);
  const pat1 = new URLPattern({ pathname: "/users/:id" });
  assert(u1.hostname === "fish.dev", "named URL");
  assert(p1.get("k") === "named", "named URLSearchParams");
  const m1 = pat1.exec("https://fish.dev/users/42");
  assert(m1 !== null && m1!.pathname.groups["id"] === "42", "named URLPattern");

  const u2: urlNs.URL = new urlNs.URL("https://example.org/items?k=ns");
  const p2: urlNs.URLSearchParams = new urlNs.URLSearchParams("k=ns&n=2");
  const pat2: urlNs.URLPattern = new urlNs.URLPattern({ pathname: "/items/:slug" });
  assert(describeUrl(u2, p2) === "example.org:ns", "namespace types and values");
  assert(urlNs.URL.canParse("https://example.org/ok"), "namespace static method");
  assert(pat2.test("https://example.org/items/book"), "namespace URLPattern");

  const u3 = new urlDef.URL("https://def.example/path");
  assert(u3.pathname === "/path", "default import URL");
  console.log("ok");
}
`,
    );
    same(out, "ok\n", "url stdout");
  },
  { timeout: 120_000 },
);

test(
  "node:util exports TextEncoder and TextDecoder via named and namespace imports",
  () => {
    const out = runProgram(
      "util",
      `import { TextEncoder, TextDecoder } from "node:util";
import * as utilNs from "node:util";

function roundTrip(enc: utilNs.TextEncoder, dec: utilNs.TextDecoder, s: string): string {
  return dec.decode(enc.encode(s));
}

function main(): void {
  const enc = new TextEncoder();
  const dec = new TextDecoder();
  const bytes = enc.encode("hello fish");
  assert(bytes.length === 10, "encoded length");
  assert(dec.decode(bytes) === "hello fish", "decoded text");

  const nsEnc: utilNs.TextEncoder = new utilNs.TextEncoder();
  const nsDec: utilNs.TextDecoder = new utilNs.TextDecoder();
  assert(roundTrip(nsEnc, nsDec, "café") === "café", "namespace utf-8 round-trip");

  const bad: u8[] = [0xff as u8, 0xfe as u8];
  let threwNamed = false;
  try {
    new TextDecoder("utf-8", { fatal: true }).decode(bad);
  } catch (_e) {
    threwNamed = true;
  }
  assert(threwNamed, "named fatal TextDecoder throws on invalid utf-8");

  let threwNs = false;
  try {
    new utilNs.TextDecoder("utf-8", { fatal: true }).decode(bad);
  } catch (_e) {
    threwNs = true;
  }
  assert(threwNs, "namespace fatal TextDecoder throws on invalid utf-8");
  console.log("ok");
}
`,
    );
    same(out, "ok\n", "util stdout");
  },
  { timeout: 120_000 },
);

test(
  "node:perf_hooks exports performance and Performance* via named and namespace imports",
  () => {
    const out = runProgram(
      "perf_hooks",
      `import {
  performance,
  PerformanceEntry,
  PerformanceObserver,
} from "node:perf_hooks";
import * as perfNs from "node:perf_hooks";

function main(): void {
  assert(performance.now() >= 0.0, "named performance.now");
  assert(perfNs.performance.now() >= 0.0, "namespace performance.now");

  const m1: PerformanceEntry = performance.mark("g-start", { startTime: 5.0 });
  const m2: perfNs.PerformanceEntry = perfNs.performance.mark("g-end", { startTime: 20.0 });
  assert(m1.name === "g-start" && m2.name === "g-end", "marks");
  const meas = performance.measure("g-span", "g-start", "g-end");
  assert(meas.duration === 15.0, "measure duration");

  const seen = shared({ items: new Lock<string[]>([]) });
  const seenRef = seen.clone();
  const obs = new PerformanceObserver(move (list, _o) => {
    seenRef.items.update((xs) => {
      for (const e of list.getEntries()) xs.push(e.name);
    });
  });
  obs.observe({ type: "mark", buffered: true });
  obs.disconnect();
  const names = seen.items.update((xs): string[] => xs.clone());
  assert(names.includes("g-start") && names.includes("g-end"), "named PerformanceObserver");

  const obsNs: perfNs.PerformanceObserver = new perfNs.PerformanceObserver((_list, _o) => {});
  obsNs.observe({ entryTypes: ["measure"] });
  obsNs.disconnect();

  performance.clearMarks();
  performance.clearMeasures();
  console.log("ok");
}
`,
    );
    same(out, "ok\n", "perf_hooks stdout");
  },
  { timeout: 120_000 },
);

test(
  "node:zlib exports all top-level Z_* constants alongside constants.Z_*",
  () => {
    const out = runProgram(
      "zlib",
      `import {
  Z_NO_FLUSH,
  Z_PARTIAL_FLUSH,
  Z_SYNC_FLUSH,
  Z_FULL_FLUSH,
  Z_FINISH,
  Z_BLOCK,
  Z_OK,
  Z_STREAM_END,
  Z_NEED_DICT,
  Z_ERRNO,
  Z_STREAM_ERROR,
  Z_DATA_ERROR,
  Z_MEM_ERROR,
  Z_BUF_ERROR,
  Z_VERSION_ERROR,
  Z_NO_COMPRESSION,
  Z_BEST_SPEED,
  Z_BEST_COMPRESSION,
  Z_DEFAULT_COMPRESSION,
  Z_FILTERED,
  Z_HUFFMAN_ONLY,
  Z_RLE,
  Z_FIXED,
  Z_DEFAULT_STRATEGY,
  Z_DEFAULT_WINDOWBITS,
  Z_MIN_WINDOWBITS,
  Z_MAX_WINDOWBITS,
  Z_MIN_CHUNK,
  Z_MAX_CHUNK,
  Z_DEFAULT_CHUNK,
  Z_MIN_MEMLEVEL,
  Z_MAX_MEMLEVEL,
  Z_DEFAULT_MEMLEVEL,
  Z_MIN_LEVEL,
  Z_MAX_LEVEL,
  Z_DEFAULT_LEVEL,
  constants,
  gzipSync,
  gunzipSync,
  type ZlibError,
} from "node:zlib";
import * as zlibNs from "node:zlib";

function main(): void throws ZlibError {
  assert(Z_NO_FLUSH === 0 && constants.Z_NO_FLUSH === 0 && zlibNs.Z_NO_FLUSH === 0, "Z_NO_FLUSH");
  assert(Z_PARTIAL_FLUSH === 1 && constants.Z_PARTIAL_FLUSH === 1, "Z_PARTIAL_FLUSH");
  assert(Z_SYNC_FLUSH === 2 && constants.Z_SYNC_FLUSH === 2, "Z_SYNC_FLUSH");
  assert(Z_FULL_FLUSH === 3 && constants.Z_FULL_FLUSH === 3, "Z_FULL_FLUSH");
  assert(Z_FINISH === 4 && constants.Z_FINISH === 4, "Z_FINISH");
  assert(Z_BLOCK === 5 && constants.Z_BLOCK === 5, "Z_BLOCK");

  assert(Z_OK === 0 && constants.Z_OK === 0, "Z_OK");
  assert(Z_STREAM_END === 1 && constants.Z_STREAM_END === 1, "Z_STREAM_END");
  assert(Z_NEED_DICT === 2 && constants.Z_NEED_DICT === 2, "Z_NEED_DICT");
  assert(Z_ERRNO === -1 && constants.Z_ERRNO === -1, "Z_ERRNO");
  assert(Z_STREAM_ERROR === -2 && constants.Z_STREAM_ERROR === -2, "Z_STREAM_ERROR");
  assert(Z_DATA_ERROR === -3 && constants.Z_DATA_ERROR === -3, "Z_DATA_ERROR");
  assert(Z_MEM_ERROR === -4 && constants.Z_MEM_ERROR === -4, "Z_MEM_ERROR");
  assert(Z_BUF_ERROR === -5 && constants.Z_BUF_ERROR === -5, "Z_BUF_ERROR");
  assert(Z_VERSION_ERROR === -6 && constants.Z_VERSION_ERROR === -6, "Z_VERSION_ERROR");

  assert(Z_NO_COMPRESSION === 0 && constants.Z_NO_COMPRESSION === 0, "Z_NO_COMPRESSION");
  assert(Z_BEST_SPEED === 1 && constants.Z_BEST_SPEED === 1, "Z_BEST_SPEED");
  assert(Z_BEST_COMPRESSION === 9 && constants.Z_BEST_COMPRESSION === 9 && zlibNs.Z_BEST_COMPRESSION === 9, "Z_BEST_COMPRESSION");
  assert(Z_DEFAULT_COMPRESSION === -1 && constants.Z_DEFAULT_COMPRESSION === -1, "Z_DEFAULT_COMPRESSION");

  assert(Z_FILTERED === 1 && constants.Z_FILTERED === 1, "Z_FILTERED");
  assert(Z_HUFFMAN_ONLY === 2 && constants.Z_HUFFMAN_ONLY === 2, "Z_HUFFMAN_ONLY");
  assert(Z_RLE === 3 && constants.Z_RLE === 3, "Z_RLE");
  assert(Z_FIXED === 4 && constants.Z_FIXED === 4, "Z_FIXED");
  assert(Z_DEFAULT_STRATEGY === 0 && constants.Z_DEFAULT_STRATEGY === 0, "Z_DEFAULT_STRATEGY");

  assert(Z_DEFAULT_WINDOWBITS === 15 && constants.Z_DEFAULT_WINDOWBITS === 15, "Z_DEFAULT_WINDOWBITS");
  assert(Z_MIN_WINDOWBITS === 8 && constants.Z_MIN_WINDOWBITS === 8, "Z_MIN_WINDOWBITS");
  assert(Z_MAX_WINDOWBITS === 15 && constants.Z_MAX_WINDOWBITS === 15, "Z_MAX_WINDOWBITS");
  assert(Z_MIN_CHUNK === 64 && constants.Z_MIN_CHUNK === 64, "Z_MIN_CHUNK");
  const inf = 1.0 / 0.0;
  assert(Z_MAX_CHUNK === inf && constants.Z_MAX_CHUNK === inf && zlibNs.Z_MAX_CHUNK === inf, "Z_MAX_CHUNK");
  assert(Z_DEFAULT_CHUNK === 16384 && constants.Z_DEFAULT_CHUNK === 16384, "Z_DEFAULT_CHUNK");
  assert(Z_MIN_MEMLEVEL === 1 && constants.Z_MIN_MEMLEVEL === 1, "Z_MIN_MEMLEVEL");
  assert(Z_MAX_MEMLEVEL === 9 && constants.Z_MAX_MEMLEVEL === 9, "Z_MAX_MEMLEVEL");
  assert(Z_DEFAULT_MEMLEVEL === 8 && constants.Z_DEFAULT_MEMLEVEL === 8, "Z_DEFAULT_MEMLEVEL");
  assert(Z_MIN_LEVEL === -1 && constants.Z_MIN_LEVEL === -1, "Z_MIN_LEVEL");
  assert(Z_MAX_LEVEL === 9 && constants.Z_MAX_LEVEL === 9, "Z_MAX_LEVEL");
  assert(Z_DEFAULT_LEVEL === -1 && constants.Z_DEFAULT_LEVEL === -1, "Z_DEFAULT_LEVEL");

  const payload = "repeat ".repeat(100);
  const gz = gzipSync(payload, {
    level: Z_BEST_COMPRESSION,
    windowBits: Z_DEFAULT_WINDOWBITS,
    memLevel: Z_DEFAULT_MEMLEVEL,
    strategy: Z_DEFAULT_STRATEGY,
  });
  const back = new TextDecoder().decode(gunzipSync(gz));
  assert(back === payload, "gzip round-trip with Z_* constants");
  console.log("ok");
}
`,
    );
    same(out, "ok\n", "zlib stdout");
  },
  { timeout: 120_000 },
);

test("survey --node-std recognizes globals exported from url, util, perf_hooks and zlib", () => {
  const dir = scratch("fish-nodestd-globals-");
  const files: [string, string][] = [
    ["node_modules/@types/node/package.json", `{"types":"index.d.ts"}`],
    ["node_modules/@types/node/index.d.ts", ""],
    [
      "node_modules/@types/node/url.d.ts",
      `declare module "node:url" {
  export class URL {}
  export class URLSearchParams {}
  export class URLPattern {}
}`,
    ],
    [
      "node_modules/@types/node/util.d.ts",
      `declare module "node:util" {
  export class TextEncoder {}
  export class TextDecoder {}
}`,
    ],
    [
      "node_modules/@types/node/perf_hooks.d.ts",
      `declare module "node:perf_hooks" {
  export const performance: unknown;
  export class Performance {}
  export class PerformanceEntry {}
  export class PerformanceObserver {}
}`,
    ],
    [
      "node_modules/@types/node/zlib.d.ts",
      `declare module "node:zlib" {
  export const Z_NO_FLUSH: number;
  export const Z_OK: number;
  export const Z_STREAM_END: number;
  export const Z_BEST_COMPRESSION: number;
  export const Z_DEFAULT_COMPRESSION: number;
  export const Z_DEFAULT_WINDOWBITS: number;
  export const Z_MAX_CHUNK: number;
  export const Z_DEFAULT_LEVEL: number;
}`,
    ],
  ];
  for (const [path, contents] of files) {
    try {
      mkdirSync(dirname(join(dir, path)), { recursive: true });
      writeFileSync(join(dir, path), contents);
    } catch (e) {
      removed(dir);
      assert(false, `can't write ${path}: ${e.message}`);
    }
  }
  const cov = nodeCoverage(dir, ["url", "util", "perf_hooks", "zlib"]);
  removed(dir);
  if (typeof cov === "string") {
    assert(false, cov);
    return;
  }
  same(`${cov.modules.length}`, "4", "four modules checked");
  for (const m of cov.modules) {
    assert(
      m.missing === 0 && m.differing === 0 && m.present > 0,
      `node:${m.module}: present=${m.present} differing=${m.differing} missing=${m.missing}`,
    );
  }
});
