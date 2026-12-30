// Unit tests for node:zlib streaming transforms, zstd compression/decompression,
// libzstd discovery, C runtime, and Content-Encoding: zstd wiring.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { findZstd, HOST_TARGET, type Target } from "../../src/target.fsh";
import {
  fishcPath,
  read,
  removed,
  root,
  same,
  scratch,
  text,
  write,
} from "./support.fsh";

// Builds src/runtime/zstd.c into libfshzstd.a in `dir` and returns LIBRARY_PATH directories
// so stage0 fishc can link programs importing ../../src/std/modules/zlib.fsh against libzstd.
function buildZstdHelper(dir: string): string {
  const found = findZstd(HOST_TARGET);
  if (!("compile" in found)) {
    assert(false, `libzstd not found on host: ${found.missing}`);
    return "";
  }
  write(join(dir, "zstd.c"), read(join(root(), "src/runtime/zstd.c")));
  const cc = spawnSync(
    "clang",
    ["-c", "-Wall", "-Wextra", ...found.compile, "zstd.c", "-o", "zstd.o"],
    { cwd: dir },
  );
  same(text(cc.stderr), "", "clang -c zstd.c warnings/errors");
  assert((cc.status ?? -1) === 0, "clang -c zstd.c exit 0");

  const ar = spawnSync("ar", ["rcs", "libfshzstd.a", "zstd.o"], { cwd: dir });
  same(text(ar.stderr), "", "ar libfshzstd.a stderr");
  assert((ar.status ?? -1) === 0, "ar libfshzstd.a exit 0");

  let libDirs: string[] = [dir];
  for (let i: usize = 0; i < found.link.length; i++) {
    const flag = found.link[i];
    if (flag === "-L" && i + 1 < found.link.length) {
      libDirs.push(found.link[i + 1]);
    } else if (flag.startsWith("-L")) {
      libDirs.push(flag.slice(2));
    } else if (flag.endsWith("/libzstd.a")) {
      libDirs.push(
        flag.slice(0, (flag.length as i64) - ("/libzstd.a".length as i64)),
      );
    }
  }
  return libDirs.join(":");
}

function buildAndRunWithZstd(
  dir: string,
  libPath: string,
  name: string,
  source: string,
): string {
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  write(file, source);
  const compiled = spawnSync(
    "env",
    [
      `LIBRARY_PATH=${libPath}`,
      fishcPath(),
      "build",
      file,
      "-o",
      out,
      "--link",
      "fshzstd",
      "--link",
      "zstd",
    ],
    { cwd: dir },
  );
  const errText = text(compiled.stderr);
  assert(
    (compiled.status ?? -1) === 0,
    `building ${name} failed (${compiled.status ?? -1}): ${errText}`,
  );
  const ran = spawnSync("env", ["FISH_LEAKS=1", out], { cwd: dir });
  same(text(ran.stderr), "", `${name} stderr`);
  assert(
    (ran.status ?? -1) === 0,
    `${name} exited with ${ran.status ?? -1}: ${text(ran.stdout)}`,
  );
  return text(ran.stdout);
}

test(
  "node:zlib streaming transforms (pipe, for await, multi-chunk, empty, errors, maxOutputLength) and zstd API",
  () => {
    const dir = scratch("fish-zlib-streams-");
    const libPath = buildZstdHelper(dir);
    write(join(dir, "zlib.fsh"), read(join(root(), "src/std/modules/zlib.fsh")));
    const out = buildAndRunWithZstd(
      dir,
      libPath,
      "streams",
      `
import {
  constants,
  createBrotliCompress,
  createBrotliDecompress,
  createDeflate,
  createDeflateRaw,
  createGunzip,
  createGzip,
  createInflate,
  createInflateRaw,
  createUnzip,
  createZstdCompress,
  createZstdDecompress,
  zstdCompress,
  zstdCompressSync,
  zstdDecompress,
  zstdDecompressSync,
  ZlibError,
} from "./zlib.fsh";

function decode(b: Ref<u8[]>): string {
  return new TextDecoder().decode(b);
}

async function main(): Promise<void> throws ZlibError {
  // 1. for await round-trips with multi-chunk input
  {
    const gz = createGzip();
    gz.write("hello ");
    gz.write("streaming ");
    gz.end("gzip!");
    let compressed: u8[] = [];
    for await (const chunk of gz) {
      for (const b of chunk) compressed.push(b);
    }
    assert(compressed.length > 0, "gzip produced bytes");

    const gunz = createGunzip();
    gunz.write(compressed.slice(0, 10));
    gunz.end(compressed.slice(10));
    let plain: u8[] = [];
    for await (const chunk of gunz) {
      for (const b of chunk) plain.push(b);
    }
    assert(decode(plain) === "hello streaming gzip!", "gzip for-await");
  }

  // 2. .pipe() chaining: gzip -> gunzip -> deflate -> inflate -> deflateRaw -> inflateRaw
  {
    const src = createGzip();
    const chained = src
      .pipe(createGunzip())
      .pipe(createDeflate())
      .pipe(createInflate())
      .pipe(createDeflateRaw())
      .pipe(createInflateRaw());
    src.write("alpha ");
    src.write("beta ");
    src.end("gamma");
    let got: u8[] = [];
    for await (const chunk of chained) {
      for (const b of chunk) got.push(b);
    }
    assert(decode(got) === "alpha beta gamma", "6-stage pipe chain");
  }

  // 3. createUnzip accepts both gzip and deflate
  {
    const gz = createGzip();
    const u1 = gz.pipe(createUnzip());
    gz.end("unzip-gzip");
    assert(decode(await u1.bytes()) === "unzip-gzip", "unzip gzip");

    const df = createDeflate();
    const u2 = df.pipe(createUnzip());
    df.end("unzip-deflate");
    assert(decode(await u2.bytes()) === "unzip-deflate", "unzip deflate");
  }

  // 4. Brotli stream pipe and for-await round-trip
  {
    const br = createBrotliCompress({
      params: { [constants.BROTLI_PARAM_QUALITY]: 4 },
    });
    const unbr = br.pipe(createBrotliDecompress());
    br.write("brotli stream ".repeat(50));
    br.end("tail");
    let got: u8[] = [];
    for await (const chunk of unbr) {
      for (const b of chunk) got.push(b);
    }
    assert(
      decode(got) === "brotli stream ".repeat(50) + "tail",
      "brotli pipe round-trip",
    );
  }

  // 5. Empty input round-trips across gzip, deflate, deflateRaw, brotli, zstd
  {
    const g = createGzip();
    const ug = g.pipe(createGunzip());
    g.end();
    assert((await ug.bytes()).length === 0, "empty gzip");

    const d = createDeflate();
    const ud = d.pipe(createInflate());
    d.end();
    assert((await ud.bytes()).length === 0, "empty deflate");

    const r = createDeflateRaw();
    const ur = r.pipe(createInflateRaw());
    r.end();
    assert((await ur.bytes()).length === 0, "empty deflateRaw");

    const b = createBrotliCompress();
    const ub = b.pipe(createBrotliDecompress());
    b.end();
    assert((await ub.bytes()).length === 0, "empty brotli");

    const z = createZstdCompress();
    const uz = z.pipe(createZstdDecompress());
    z.end();
    assert((await uz.bytes()).length === 0, "empty zstd");
  }

  // 6. Piping after src.end() still delivers output
  {
    const src = createGzip();
    src.end("already ended");
    const dst = src.pipe(createGunzip());
    assert(decode(await dst.bytes()) === "already ended", "pipe after end");
  }

  // 7. Concurrent writer + for-await reader
  {
    const src = createGzip();
    const dst = src.pipe(createGunzip());
    spawn(async () => {
      await sleep(5);
      src.write("async-1 ");
      await sleep(5);
      src.end("async-2");
    });
    let got: u8[] = [];
    for await (const chunk of dst) {
      for (const b of chunk) got.push(b);
    }
    assert(decode(got) === "async-1 async-2", "concurrent write + for await");
  }

  // 8. Zstd sync, async, and streaming APIs
  {
    const payload = "zstd test payload ".repeat(200);
    const z1 = zstdCompressSync(payload);
    assert(z1.length > 0 && z1.length < payload.length, "zstd compresses");
    assert(decode(zstdDecompressSync(z1.clone())) === payload, "zstd sync");

    const z2 = await zstdCompress(payload, {
      params: { [constants.ZSTD_c_compressionLevel]: 5 },
    });
    const back2 = await zstdDecompress(z2);
    assert(decode(back2) === payload, "zstd async");

    const zs = createZstdCompress({ level: 3 });
    const zd = zs.pipe(createZstdDecompress());
    zs.write("part-one ");
    zs.end("part-two");
    let got: u8[] = [];
    for await (const chunk of zd) {
      for (const b of chunk) got.push(b);
    }
    assert(decode(got) === "part-one part-two", "zstd stream pipe");
  }

  // 9. Corrupt input rejection + pipe error propagation
  {
    let caught = "";
    try {
      zstdDecompressSync("not zstd");
    } catch (e) {
      caught = e.code;
    }
    assert(caught === "ERR_ZSTD_ERROR", "zstd corrupt code: " + caught);

    let truncCode = "";
    try {
      const valid = zstdCompressSync("hello world");
      zstdDecompressSync(valid.slice(0, 5));
    } catch (e) {
      truncCode = e.code;
    }
    assert(
      truncCode === "Z_BUF_ERROR" || truncCode === "ERR_ZSTD_ERROR",
      "zstd truncated code: " + truncCode,
    );

    let pipedErr = "";
    try {
      const bad = createGunzip();
      const after = bad.pipe(createGzip());
      bad.end("not gzip");
      await after.bytes();
    } catch (e) {
      pipedErr = e.code;
    }
    assert(pipedErr === "Z_DATA_ERROR", "pipe error propagation: " + pipedErr);
  }

  // 10. Decompression bomb / maxOutputLength safety
  {
    const bomb = "A".repeat(20000);
    const gzBomb = createGzip();
    gzBomb.end(bomb);
    const gzCapped = gzBomb.pipe(createGunzip({ maxOutputLength: 100 }));
    let gzCode = "";
    try {
      await gzCapped.bytes();
    } catch (e) {
      gzCode = e.code;
    }
    assert(gzCode === "ERR_BUFFER_TOO_LARGE", "gzip bomb cap: " + gzCode);

    const brBomb = createBrotliCompress();
    brBomb.end(bomb);
    const brCapped = brBomb.pipe(createBrotliDecompress({ maxOutputLength: 100 }));
    let brCode = "";
    try {
      for await (const _chunk of brCapped) {}
    } catch (e) {
      brCode = e.code;
    }
    assert(brCode === "ERR_BUFFER_TOO_LARGE", "brotli bomb cap: " + brCode);

    const zBomb = zstdCompressSync(bomb);
    let zSyncCode = "";
    try {
      zstdDecompressSync(zBomb.clone(), { maxOutputLength: 100 });
    } catch (e) {
      zSyncCode = e.code;
    }
    assert(zSyncCode === "ERR_BUFFER_TOO_LARGE", "zstd sync bomb cap: " + zSyncCode);

    const zs = createZstdDecompress({ maxOutputLength: 100 });
    zs.end(zBomb);
    let zStreamCode = "";
    try {
      for await (const _chunk of zs) {}
    } catch (e) {
      zStreamCode = e.code;
    }
    assert(zStreamCode === "ERR_BUFFER_TOO_LARGE", "zstd stream bomb cap: " + zStreamCode);
  }

  // 11. close() ends stream cleanly and propagates through pipe without deadlock
  {
    const s = createGzip();
    s.write("ignored");
    s.close();
    assert(!s.write("after close"), "write after close returns false");
    assert((await s.bytes()).length === 0, "closed stream yields empty");

    // Closing upstream wakes and terminates downstream pipe
    const up = createGzip();
    const down = up.pipe(createGunzip());
    spawn(async () => {
      await sleep(5);
      up.close();
    });
    assert((await down.bytes()).length === 0, "pipe close terminates downstream");

    // Piping from an already-closed stream closes destination cleanly
    const closedSrc = createGzip();
    closedSrc.close();
    const lateDst = closedSrc.pipe(createGunzip());
    assert((await lateDst.bytes()).length === 0, "pipe from closed source terminates");
  }

  // 12. Concurrent reader awaiting bytes() while end() runs on large input
  {
    const big = "concurrent-zlib-payload-".repeat(2000);
    const src = createGzip();
    const dst = src.pipe(createGunzip());
    src.write(big);
    spawn(async () => {
      await sleep(2);
      src.end();
    });
    const got = await dst.bytes();
    assert(decode(got) === big, "concurrent bytes() while end() runs");
  }

  // 13. Out-of-range zstd parameter rejected cleanly
  {
    let paramCode = "";
    try {
      zstdCompressSync("hello", {
        params: { [constants.ZSTD_c_compressionLevel]: 5000000000 },
      });
    } catch (e) {
      paramCode = e.code;
    }
    assert(
      paramCode === "ERR_ZLIB_INITIALIZATION_FAILED",
      "zstd out-of-range param code: " + paramCode,
    );
  }

  console.log("all-streams-ok");
}
`,
    );
    same(out, "all-streams-ok\n", "streams program output");
    removed(dir);
  },
  { timeout: 60_000 },
);

test("findZstd locates host libzstd and reports missing for bare cross targets", () => {
  const host = findZstd(HOST_TARGET);
  assert("compile" in host, "host libzstd should be found");
  const cross: Target = {
    triple: "x86_64-unknown-linux-musl",
    compile: ["-target", "x86_64-unknown-linux-musl"],
    link: [],
    ar: "llvm-ar",
  };
  const missing = findZstd(cross);
  assert("missing" in missing, "cross target without sysroot reports missing");
  if ("missing" in missing) {
    assert(
      missing.missing.includes("libzstd"),
      `missing message names libzstd: ${missing.missing}`,
    );
  }
});

test(
  "serve and fetch round-trip Content-Encoding: zstd with bounded decompression",
  () => {
    const dir = scratch("fish-zlib-http-");
    const libPath = buildZstdHelper(dir);
    write(join(dir, "zlib.fsh"), read(join(root(), "src/std/modules/zlib.fsh")));
    const out = buildAndRunWithZstd(
      dir,
      libPath,
      "http_zstd",
      `
import {
  zstdCompressSync,
  zstdDecompressSync,
  ZlibError,
} from "./zlib.fsh";

async function main(): Promise<void> throws IoError | AbortError | ZlibError {
  const payload = "hello zstd over http ".repeat(120);
  const port = shared({ value: new Atomic(0) });
  const seen = port.clone();
  const ctl = new AbortController();
  const server = spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        signal: ctl.signal.clone(),
        onListen: (info: ServeInfo) => {
          seen.value.store(info.port);
        },
      },
      async (req: Request) => {
        const ae = req.headers.get("accept-encoding") ?? "";
        if (ae.includes("zstd")) {
          let h = new Headers();
          h.set("content-encoding", "zstd");
          h.set("vary", "Accept-Encoding");
          try {
            return new Response(zstdCompressSync(payload), { headers: h });
          } catch (e) {
            return new Response(e.message, { status: 500 });
          }
        }
        return new Response(payload);
      },
    ),
  );
  while (port.value.load() === 0) await sleep(1);
  const url = "http://127.0.0.1:" + String(port.value.load()) + "/";

  let headers = new Headers();
  headers.set("accept-encoding", "zstd");
  const res = await fetch(url, { headers });
  const ce = res.headers.get("content-encoding");
  const body = await res.bytes();
  // Stage0 fetch leaves Content-Encoding: zstd untouched; stage1 fetch decodes it transparently.
  const decoded =
    ce === "zstd"
      ? new TextDecoder().decode(zstdDecompressSync(body, { maxOutputLength: 65536 }))
      : new TextDecoder().decode(body);
  assert(decoded === payload, "zstd HTTP round-trip payload mismatch");

  ctl.abort();
  const running = await server;
  await running.finished;
  console.log("http-zstd-ok");
}
`,
    );
    same(out, "http-zstd-ok\n", "http zstd program output");
    removed(dir);
  },
  { timeout: 60_000 },
);

test("compress and fetch wire Content-Encoding: zstd cleanly", () => {
  const compressSrc = read(join(root(), "src/std/modules/compress.fsh"));
  assert(
    compressSrc.includes('"br", "gzip", "deflate", "zstd"'),
    "compress negotiate includes zstd",
  );
  assert(
    compressSrc.includes("fsh_rt_zstd_ready"),
    "compress checks zstd runtime availability before negotiating zstd",
  );
  assert(
    compressSrc.includes("fsh_rt_zstd_open"),
    "compress Coder opens zstd encoder",
  );
  assert(
    compressSrc.includes("fsh_rt_zstd_push"),
    "compress Coder pushes zstd chunks",
  );
  const fetchSrc = read(join(root(), "src/std/fetch.fsh"));
  assert(
    fetchSrc.includes("fsh_rt_zstd_ready"),
    "fetch checks zstd runtime availability",
  );
  assert(
    fetchSrc.includes('"gzip, deflate, br, zstd"'),
    "fetch advertises zstd in Accept-Encoding",
  );
  assert(
    fetchSrc.includes('coding === "zstd"'),
    "fetch decodes Content-Encoding: zstd",
  );
});

test(
  "zstd C runtime compiles cleanly with -Wall -Wextra and passes round-trip, streaming and bomb tests",
  () => {
    const found = findZstd(HOST_TARGET);
    if (!("compile" in found)) {
      assert(false, `libzstd not found on host: ${found.missing}`);
      return;
    }
    const dir = scratch("fish-zstd-c-");
    write(join(dir, "zstd.c"), read(join(root(), "src/runtime/zstd.c")));
    write(
      join(dir, "harness.c"),
      `
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef struct { uint8_t *data; int64_t length; } fsh_zstd_run;
int64_t fsh_rt_zstd_ready(void);
int64_t fsh_rt_zstd_open(int64_t level);
fsh_zstd_run *fsh_rt_zstd_push(int64_t stream, const uint8_t *data, int64_t length, int64_t finish, int64_t *result);
void fsh_rt_zstd_take(fsh_zstd_run *r, uint8_t *out);
void fsh_rt_zstd_close(int64_t stream);
fsh_zstd_run *fsh_rt_zstd_run(int64_t decoding, const int64_t *params, int64_t count, const uint8_t *data, int64_t length, int64_t limit, int64_t *result);

static uint8_t big[40000], comp[60000], back[40000], streamed[60000];

int main(void) {
  if (fsh_rt_zstd_ready() != 1) return 1;
  for (int i = 0; i < 40000; i++) big[i] = (uint8_t)('a' + (i % 13));

  int64_t r[3];
  int64_t params[2] = { 100, 3 };
  fsh_zstd_run *c = fsh_rt_zstd_run(0, params, 1, big, sizeof big, -1, r);
  if (r[0] != 0 || r[2] <= 0 || r[2] >= (int64_t)sizeof big) return 2;
  int64_t clen = r[2];
  fsh_rt_zstd_take(c, comp);

  fsh_zstd_run *d = fsh_rt_zstd_run(1, params, 0, comp, clen, -1, r);
  if (r[0] != 0 || r[2] != (int64_t)sizeof big) return 3;
  fsh_rt_zstd_take(d, back);
  if (memcmp(big, back, sizeof big) != 0) return 4;

  // Empty compress + decompress round-trip
  fsh_zstd_run *ce = fsh_rt_zstd_run(0, params, 0, big, 0, -1, r);
  if (r[0] != 0 || r[2] <= 0) return 13;
  int64_t celen = r[2];
  fsh_rt_zstd_take(ce, comp);
  fsh_zstd_run *de = fsh_rt_zstd_run(1, params, 0, comp, celen, -1, r);
  if (r[0] != 0 || r[2] != 0) return 14;
  fsh_rt_zstd_take(de, back);

  // Re-compress big for bomb/truncation checks
  c = fsh_rt_zstd_run(0, params, 1, big, sizeof big, -1, r);
  clen = r[2];
  fsh_rt_zstd_take(c, comp);

  // Bomb limit enforcement
  fsh_zstd_run *lim = fsh_rt_zstd_run(1, params, 0, comp, clen, 100, r);
  fsh_rt_zstd_take(lim, back);
  if (r[0] != 2) return 5;

  // Empty input rejected when decoding
  fsh_zstd_run *emp = fsh_rt_zstd_run(1, params, 0, comp, 0, -1, r);
  fsh_rt_zstd_take(emp, back);
  if (r[0] != 3) return 6;

  // Truncated frame rejected
  fsh_zstd_run *trunc = fsh_rt_zstd_run(1, params, 0, comp, 5, -1, r);
  fsh_rt_zstd_take(trunc, back);
  if (r[0] != 3 && r[0] != 1) return 7;

  // Corrupt input rejected
  const uint8_t bad[8] = { 1, 2, 3, 4, 5, 6, 7, 8 };
  fsh_zstd_run *cor = fsh_rt_zstd_run(1, params, 0, bad, 8, -1, r);
  fsh_rt_zstd_take(cor, back);
  if (r[0] != 1) return 8;

  // Streaming encoder multi-chunk push + decompress verification
  int64_t st = fsh_rt_zstd_open(3);
  int64_t slen = 0;
  fsh_zstd_run *p1 = fsh_rt_zstd_push(st, big, 15000, 0, r);
  if (r[0] != 0) return 9;
  fsh_rt_zstd_take(p1, streamed + slen);
  slen += r[2];
  fsh_zstd_run *p2 = fsh_rt_zstd_push(st, big + 15000, 25000, 1, r);
  if (r[0] != 0) return 10;
  fsh_rt_zstd_take(p2, streamed + slen);
  slen += r[2];
  fsh_rt_zstd_close(st);

  fsh_zstd_run *sd = fsh_rt_zstd_run(1, params, 0, streamed, slen, -1, r);
  if (r[0] != 0 || r[2] != (int64_t)sizeof big) return 11;
  fsh_rt_zstd_take(sd, back);
  if (memcmp(big, back, sizeof big) != 0) return 12;

  puts("ok");
  return 0;
}
`,
    );
    const cc = spawnSync(
      "clang",
      [
        "-Wall",
        "-Wextra",
        ...found.compile,
        "zstd.c",
        "harness.c",
        ...found.link,
        "-o",
        "harness",
      ],
      { cwd: dir },
    );
    same(text(cc.stderr), "", "clang zstd harness warnings/errors");
    assert((cc.status ?? -1) === 0, "clang zstd harness exit 0");
    const ran = spawnSync(join(dir, "harness"), [], { cwd: dir });
    same(text(ran.stdout), "ok\n", "zstd C harness output");
    removed(dir);
  },
  { timeout: 30_000 },
);
