// End-to-end tests for std:s3 multipart uploads, compiled via src/ and executed
// under FISH_LEAKS=1 so streaming, concurrency, retries, aborts, and memory
// safety are all verified.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-s3-multipart-"));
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
    assert(ran.status === 0, `${name} exit code: ${String(ran.status ?? -1)}`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

const MOCK_S3_PRELUDE = `
import { S3Client, S3Error } from "std:s3";

type UploadSession = {
  key: string;
  parts: Map<i64, u8[]>;
  etags: Map<i64, string>;
};

type MockState = {
  port: Atomic<i64>;
  nextId: Atomic<i64>;
  singlePuts: Atomic<i64>;
  initiates: Atomic<i64>;
  partPuts: Atomic<i64>;
  completes: Atomic<i64>;
  aborts: Atomic<i64>;
  inFlight: Atomic<i64>;
  maxInFlight: Atomic<i64>;
  partDelayMs: Atomic<i64>;
  failPartNumber: Atomic<i64>;
  failPartTimes: Atomic<i64>;
  objects: Lock<Map<string, u8[]>>;
  uploads: Lock<Map<string, UploadSession>>;
  partAttempts: Lock<Map<i64, i64>>;
  abortedIds: Lock<string[]>;
};

function makeState(): shared<MockState> {
  return shared<MockState>({
    port: new Atomic<i64>(0),
    nextId: new Atomic<i64>(0),
    singlePuts: new Atomic<i64>(0),
    initiates: new Atomic<i64>(0),
    partPuts: new Atomic<i64>(0),
    completes: new Atomic<i64>(0),
    aborts: new Atomic<i64>(0),
    inFlight: new Atomic<i64>(0),
    maxInFlight: new Atomic<i64>(0),
    partDelayMs: new Atomic<i64>(0),
    failPartNumber: new Atomic<i64>(0),
    failPartTimes: new Atomic<i64>(0),
    objects: new Lock<Map<string, u8[]>>(new Map<string, u8[]>()),
    uploads: new Lock<Map<string, UploadSession>>(new Map<string, UploadSession>()),
    partAttempts: new Lock<Map<i64, i64>>(new Map<i64, i64>()),
    abortedIds: new Lock<string[]>([]),
  });
}

function xmlDecode(text: string): string {
  return text
    .replaceAll("&quot;", '"')
    .replaceAll("&apos;", "'")
    .replaceAll("&lt;", "<")
    .replaceAll("&gt;", ">")
    .replaceAll("&amp;", "&");
}

function parseCompleteParts(xml: string): { partNumber: i64; eTag: string }[] {
  let out: { partNumber: i64; eTag: string }[] = [];
  let at: i64 = 0;
  for (;;) {
    const pOpen = xml.indexOf("<Part>", at);
    if (pOpen < 0) break;
    const pClose = xml.indexOf("</Part>", pOpen);
    if (pClose < 0) break;
    const block = xml.slice(pOpen + 6, pClose);
    const nOpen = block.indexOf("<PartNumber>");
    const nClose = block.indexOf("</PartNumber>");
    const eOpen = block.indexOf("<ETag>");
    const eClose = block.indexOf("</ETag>");
    const num = Number.parseInt(block.slice(nOpen + 12, nClose)) ?? 0;
    const etag = xmlDecode(block.slice(eOpen + 6, eClose));
    out.push({ partNumber: num, eTag: etag });
    at = pClose + 7;
  }
  return out;
}

function buildMockRouter(state: shared<MockState>): Router {
  let app = new Router();
  const stPost = state.clone();
  app.post("/:bucket/:key", async (req: Request) => {
    const url = new URL(req.url);
    const key = url.pathname.slice(url.pathname.indexOf("/", 1) + 1);
    const q = url.searchParams.clone();
    if (q.has("uploads")) {
      const id = "up-" + String(stPost.nextId.add(1) + 1);
      stPost.initiates.add(1);
      stPost.uploads.update((u) => {
        u.set(id.clone(), {
          key: key.clone(),
          parts: new Map<i64, u8[]>(),
          etags: new Map<i64, string>(),
        });
      });
      return new Response(
        '<?xml version="1.0"?><InitiateMultipartUploadResult><Bucket>test</Bucket><Key>' +
          key +
          "</Key><UploadId>" +
          id +
          "</UploadId></InitiateMultipartUploadResult>",
      );
    }
    const uploadId = q.get("uploadId") ?? "";
    if (uploadId.length > 0) {
      const xml = await req.text();
      const listed = parseCompleteParts(xml);
      let prev: i64 = 0;
      for (const p of listed) {
        if (p.partNumber <= prev) {
          return new Response(
            "<Error><Code>InvalidPartOrder</Code><Message>parts not sorted</Message></Error>",
            { status: 400 },
          );
        }
        prev = p.partNumber;
      }
      let assembled: u8[] = [];
      let bad = "";
      stPost.uploads.update((u) => {
        const sess = u.get(uploadId);
        if (sess === undefined) {
          bad = "NoSuchUpload";
          return;
        }
        for (const p of listed) {
          const expectedTag = sess.etags.get(p.partNumber);
          const bytes = sess.parts.get(p.partNumber);
          if (expectedTag === undefined || bytes === undefined || expectedTag !== p.eTag) {
            bad = "InvalidPart";
            return;
          }
          for (const b of bytes) assembled.push(b);
        }
        u.delete(uploadId);
      });
      if (bad.length > 0) {
        return new Response(
          "<Error><Code>" + bad + "</Code><Message>" + bad + "</Message></Error>",
          { status: 400 },
        );
      }
      stPost.completes.add(1);
      stPost.objects.update((objs) => {
        objs.set(key, assembled);
      });
      return new Response(
        '<?xml version="1.0"?><CompleteMultipartUploadResult><ETag>&quot;done&quot;</ETag></CompleteMultipartUploadResult>',
      );
    }
    return new Response("<Error><Code>InvalidRequest</Code></Error>", { status: 400 });
  });

  const stPut = state.clone();
  app.put("/:bucket/:key", async (req: Request) => {
    const url = new URL(req.url);
    const key = url.pathname.slice(url.pathname.indexOf("/", 1) + 1);
    const q = url.searchParams.clone();
    const uploadId = q.get("uploadId") ?? "";
    const partStr = q.get("partNumber") ?? "";
    const body = await req.bytes();
    if (uploadId.length === 0) {
      stPut.singlePuts.add(1);
      stPut.objects.update((objs) => {
        objs.set(key, body);
      });
      return new Response("");
    }
    const partNumber = Number.parseInt(partStr) ?? 0;
    const now = stPut.inFlight.add(1) + 1;
    let curMax = stPut.maxInFlight.load();
    while (now > curMax) {
      if (stPut.maxInFlight.compareExchange(curMax, now) === curMax) break;
      curMax = stPut.maxInFlight.load();
    }
    const delay = stPut.partDelayMs.load();
    if (delay > 0) await sleep(delay);
    stPut.inFlight.sub(1);
    stPut.partPuts.add(1);
    const attempt = stPut.partAttempts.update((m): i64 => {
      const n = (m.get(partNumber) ?? 0) + 1;
      m.set(partNumber, n);
      return n;
    });
    if (
      stPut.failPartNumber.load() === partNumber &&
      attempt <= stPut.failPartTimes.load()
    ) {
      return new Response(
        "<Error><Code>InternalError</Code><Message>injected part failure</Message></Error>",
        { status: 500 },
      );
    }
    const etag = '"etag-' + String(partNumber) + '&<>"';
    let ok = false;
    stPut.uploads.update((u) => {
      ok = u.update(uploadId, (sess) => {
        sess.parts.set(partNumber, body.clone());
        sess.etags.set(partNumber, etag.clone());
      });
    });
    if (!ok) {
      return new Response(
        "<Error><Code>NoSuchUpload</Code><Message>missing upload</Message></Error>",
        { status: 404 },
      );
    }
    let headers = new Headers();
    headers.set("etag", etag);
    return new Response("", { status: 200, headers: headers });
  });

  const stDel = state.clone();
  app.delete("/:bucket/:key", async (req: Request) => {
    const url = new URL(req.url);
    const q = url.searchParams.clone();
    const uploadId = q.get("uploadId") ?? "";
    if (uploadId.length > 0) {
      stDel.aborts.add(1);
      stDel.abortedIds.update((ids) => {
        ids.push(uploadId.clone());
      });
      stDel.uploads.update((u) => {
        u.delete(uploadId);
      });
      return new Response(null, { status: 204 });
    }
    return new Response(null, { status: 204 });
  });

  const stGet = state.clone();
  app.get("/:bucket/:key", async (req: Request) => {
    const url = new URL(req.url);
    const key = url.pathname.slice(url.pathname.indexOf("/", 1) + 1);
    const found = stGet.objects.update((objs): u8[] | null => {
      const v = objs.get(key);
      return v !== undefined ? v.clone() : null;
    });
    if (found === null) {
      return new Response("<Error><Code>NoSuchKey</Code></Error>", { status: 404 });
    }
    return new Response(found);
  });

  return app;
}

function makePatternBytes(len: i64): u8[] {
  let out: u8[] = [];
  out.reserve(len);
  for (let i: i64 = 0; i < len; i++) {
    out.push(((i * 31 + 17) & 255) as u8);
  }
  return out;
}

function _bytesEqual(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

function chunkedStream(data: u8[], chunkSize: i64): ReadableStream<u8[]> {
  const cursor = shared({ at: new Atomic<i64>(0) });
  const total = data.length as i64;
  return new ReadableStream<u8[]>({
    pull: (controller) => {
      const offset = cursor.at.load();
      if (offset >= total) {
        controller.close();
        return;
      }
      const end = offset + chunkSize < total ? offset + chunkSize : total;
      cursor.at.store(end);
      controller.enqueue(data.slice(offset, end));
    },
  });
}
`;

test(
  "small string, Uint8Array, and ReadableStream use a single PUT without multipart",
  () => {
    const out = runCompiled(
      "s3_small_single_put",
      MOCK_S3_PRELUDE +
        `
async function main(): Promise<void> throws S3Error | IoError | AbortError | TypeError {
  const state = makeState();
  const ctl = new AbortController();
  const seen = state.clone();
  const app = buildMockRouter(state.clone());
  const server = spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    signal: ctl.signal,
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
  }, app.handler()));
  while (state.port.load() === 0) await sleep(1);
  const s3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(state.port.load()),
    region: "us-east-1",
    bucket: "test",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });

  const n1 = await s3.write("small-str.txt", "hello world", { partSize: 64 });
  assert(n1 === 11, "string length");

  const smallBytes = makePatternBytes(64);
  const n2 = await s3.write("small-bytes.bin", smallBytes.clone(), { partSize: 64 });
  assert(n2 === 64, "exact partSize boundary length");

  const streamBytes = makePatternBytes(50);
  const fStream = s3.file("small-stream.bin");
  const n3 = await fStream.write(chunkedStream(streamBytes.clone(), 13), { partSize: 64 });
  assert(n3 === 50, "small stream length");

  const fEmpty = s3.file("empty-stream.bin");
  const n4 = await fEmpty.write(chunkedStream([], 16), { partSize: 64 });
  assert(n4 === 0, "empty stream length");

  assert(state.singlePuts.load() === 4, "expected 4 single PUTs, got " + String(state.singlePuts.load()));
  assert(state.initiates.load() === 0, "expected 0 multipart initiates");
  assert(state.completes.load() === 0, "expected 0 multipart completes");
  assert(state.aborts.load() === 0, "expected 0 multipart aborts");

  const fStr = s3.file("small-str.txt");
  const gotStr = await fStr.text();
  assert(gotStr === "hello world", "stored string mismatch");
  const fBytes = s3.file("small-bytes.bin");
  const gotBytes = await fBytes.bytes();
  assert(_bytesEqual(gotBytes, smallBytes), "stored bytes mismatch");
  const gotStream = await fStream.bytes();
  assert(_bytesEqual(gotStream, streamBytes), "stored stream mismatch");

  ctl.abort();
  await server;
  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "s3_small_single_put");
  },
  { timeout: 120_000 },
);

test(
  "large ReadableStream, File, Blob, and disk file upload concurrently via multipart with exact bytes",
  () => {
    const out = runCompiled(
      "s3_large_multipart",
      `
import { file } from "bun";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
` +
        MOCK_S3_PRELUDE +
        `
async function main(): Promise<void> throws S3Error | IoError | AbortError | TypeError {
  const state = makeState();
  state.partDelayMs.store(25);
  const ctl = new AbortController();
  const seen = state.clone();
  const app = buildMockRouter(state.clone());
  const server = spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    signal: ctl.signal,
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
  }, app.handler()));
  while (state.port.load() === 0) await sleep(1);
  const s3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(state.port.load()),
    region: "us-east-1",
    bucket: "test",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });

  // 1. Large ReadableStream with unaligned chunk sizes (7 parts: 6*128 + 37 = 805 bytes)
  const streamData = makePatternBytes(805);
  const fStream = s3.file("stream.bin");
  const writtenStream = await fStream.write(
    chunkedStream(streamData.clone(), 45),
    { partSize: 128, concurrency: 3 },
  );
  assert(writtenStream === 805, "stream written length");
  const maxConc = state.maxInFlight.load();
  assert(maxConc >= 2 && maxConc <= 3, "expected concurrency in 2..3, got " + String(maxConc));
  const gotStream = await fStream.bytes();
  assert(_bytesEqual(gotStream, streamData), "reassembled stream bytes mismatch");

  // 2. Large File (Web File API)
  state.partDelayMs.store(0);
  const fileData = makePatternBytes(550);
  const webFile = new File([fileData.clone()], "photo.bin", { type: "application/octet-stream" });
  const fWeb = s3.file("webfile.bin");
  const writtenFile = await fWeb.write(webFile, { partSize: 128, queueSize: 4 });
  assert(writtenFile === 550, "web File written length");
  const gotFile = await fWeb.bytes();
  assert(_bytesEqual(gotFile, fileData), "reassembled web File bytes mismatch");

  // 3. Large Blob
  const blobData = makePatternBytes(400);
  const blob = new Blob([blobData.clone()], { type: "application/octet-stream" });
  const fBlob = s3.file("blob.bin");
  const writtenBlob = await fBlob.write(blob, { partSize: 128, concurrency: 2 });
  assert(writtenBlob === 400, "Blob written length");
  const gotBlob = await fBlob.bytes();
  assert(_bytesEqual(gotBlob, blobData), "reassembled Blob bytes mismatch");

  // 4. Large on-disk file via BunFile and writeFile
  const dir = await spawnBlocking(() => mkdtempSync(join(tmpdir(), "fish-s3-disk-")));
  const rmDir = dir.clone();
  try {
    const diskPath = join(dir, "big.bin");
    const diskData = makePatternBytes(700);
    const diskCopy = diskData.clone();
    const diskPathWrite = diskPath.clone();
    await spawnBlocking(() => { writeFileSync(diskPathWrite, diskCopy); });
    const fBun = s3.file("bunfile.bin");
    const writtenBun = await fBun.write(file(diskPath), { partSize: 128, concurrency: 3 });
    assert(writtenBun === 700, "BunFile written length");
    const gotBun = await fBun.bytes();
    assert(_bytesEqual(gotBun, diskData), "reassembled BunFile bytes mismatch");

    const fPath = s3.file("pathfile.bin");
    const writtenPath = await fPath.writeFile(diskPath, { partSize: 128, concurrency: 2 });
    assert(writtenPath === 700, "writeFile written length");
    const gotPath = await fPath.bytes();
    assert(_bytesEqual(gotPath, diskData), "reassembled writeFile bytes mismatch");
  } catch (e) {
    await spawnBlocking(() => { rmSync(rmDir, { recursive: true, force: true }); });
    throw e;
  }
  await spawnBlocking(() => { rmSync(rmDir, { recursive: true, force: true }); });

  assert(state.singlePuts.load() === 0, "expected 0 single PUTs");
  assert(state.initiates.load() === 5, "expected 5 multipart initiates, got " + String(state.initiates.load()));
  assert(state.completes.load() === 5, "expected 5 multipart completes");
  assert(state.aborts.load() === 0, "expected 0 aborts");

  ctl.abort();
  await server;
  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "s3_large_multipart");
  },
  { timeout: 120_000 },
);

test(
  "transient 500 on part 2 retries only part 2 and succeeds without re-uploading other parts",
  () => {
    const out = runCompiled(
      "s3_retry_part",
      MOCK_S3_PRELUDE +
        `
async function main(): Promise<void> throws S3Error | IoError | AbortError | TypeError {
  const state = makeState();
  state.failPartNumber.store(2);
  state.failPartTimes.store(2);
  const ctl = new AbortController();
  const seen = state.clone();
  const app = buildMockRouter(state.clone());
  const server = spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    signal: ctl.signal,
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
  }, app.handler()));
  while (state.port.load() === 0) await sleep(1);
  const s3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(state.port.load()),
    region: "us-east-1",
    bucket: "test",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });

  // 3 parts: 128 + 128 + 64 = 320 bytes
  const data = makePatternBytes(320);
  const fRetry = s3.file("retry.bin");
  const n = await fRetry.write(chunkedStream(data.clone(), 50), {
    partSize: 128,
    concurrency: 3,
    retries: 3,
  });
  assert(n === 320, "written bytes");
  assert(state.initiates.load() === 1, "expected 1 initiate");
  assert(state.completes.load() === 1, "expected 1 complete");
  assert(state.aborts.load() === 0, "expected 0 aborts");

  const p1 = state.partAttempts.update((m) => m.get(1) ?? 0);
  const p2 = state.partAttempts.update((m) => m.get(2) ?? 0);
  const p3 = state.partAttempts.update((m) => m.get(3) ?? 0);
  assert(p1 === 1, "part 1 should be uploaded once, got " + String(p1));
  assert(p2 === 3, "part 2 should be attempted 3 times, got " + String(p2));
  assert(p3 === 1, "part 3 should be uploaded once, got " + String(p3));

  const got = await fRetry.bytes();
  assert(_bytesEqual(got, data), "reassembled bytes mismatch after retry");

  ctl.abort();
  await server;
  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "s3_retry_part");
  },
  { timeout: 120_000 },
);

test(
  "permanent part failure and mid-stream error abort multipart upload and throw",
  () => {
    const out = runCompiled(
      "s3_abort_on_failure",
      MOCK_S3_PRELUDE +
        `
async function main(): Promise<void> throws S3Error | IoError | AbortError | TypeError {
  const state = makeState();
  state.failPartNumber.store(2);
  state.failPartTimes.store(100);
  const ctl = new AbortController();
  const seen = state.clone();
  const app = buildMockRouter(state.clone());
  const server = spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    signal: ctl.signal,
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
  }, app.handler()));
  while (state.port.load() === 0) await sleep(1);
  const s3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(state.port.load()),
    region: "us-east-1",
    bucket: "test",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });

  // 1. Permanent 500 on part 2 with 10 parts so the producer is actively blocked
  // in enqueuePart when part 2 fails: must abort cleanly without panicking.
  state.partDelayMs.store(15);
  const data = makePatternBytes(1280);
  let threwStatus: i64 = 0;
  try {
    const fFail = s3.file("fail.bin");
    await fFail.write(chunkedStream(data.clone(), 60), {
      partSize: 128,
      concurrency: 2,
      retries: 0,
    });
  } catch (e) {
    if (e instanceof S3Error) threwStatus = e.status;
  }
  assert(threwStatus === 500, "expected S3Error 500, got " + String(threwStatus));
  assert(state.aborts.load() === 1, "expected 1 abort after permanent failure, got " + String(state.aborts.load()));
  assert(state.completes.load() === 0, "expected 0 completes");
  const activeAfterFail = state.uploads.update((u) => u.size as i64);
  assert(activeAfterFail === 0, "expected no orphan uploads left on server");

  // 2. Stream error mid-upload after multipart started -> aborts upload and throws
  state.partDelayMs.store(0);
  state.failPartNumber.store(0);
  state.failPartTimes.store(0);
  const pulls = shared({ n: new Atomic<i64>(0) });
  const broken = new ReadableStream<u8[]>({
    pull: (controller) => {
      const p = pulls.n.add(1) + 1;
      if (p === 1) {
        controller.enqueue(makePatternBytes(200));
        return;
      }
      controller.error(new Error("disk read exploded"));
    },
  });
  let streamErr = "";
  try {
    const fBroken = s3.file("broken-stream.bin");
    await fBroken.write(broken, { partSize: 128, concurrency: 2 });
  } catch (e) {
    streamErr = e.message;
  }
  assert(streamErr.includes("disk read exploded"), "expected stream error message, got: " + streamErr);
  assert(state.aborts.load() === 2, "expected 2 aborts total, got " + String(state.aborts.load()));
  const activeAfterStream = state.uploads.update((u) => u.size as i64);
  assert(activeAfterStream === 0, "expected no orphan uploads after stream error");

  // 3. Validation errors happen before any HTTP request
  const reqsBefore = state.initiates.load() + state.singlePuts.load();
  let badPartSize = false;
  try {
    const fBad = s3.file("bad.bin");
    await fBad.write("hi", { partSize: 0 });
  } catch (e) {
    if (e instanceof TypeError) badPartSize = true;
  }
  assert(badPartSize, "partSize 0 should throw TypeError");

  let tooManyParts = false;
  try {
    const fMany = s3.file("many.bin");
    await fMany.write(makePatternBytes(10001), { partSize: 1 });
  } catch (e) {
    if (e instanceof TypeError) tooManyParts = true;
  }
  assert(tooManyParts, "10001 parts should throw TypeError");

  let tooHighConcurrency = false;
  try {
    const fConc = s3.file("conc.bin");
    await fConc.write("hi", { concurrency: 65 });
  } catch (e) {
    if (e instanceof TypeError) tooHighConcurrency = true;
  }
  assert(tooHighConcurrency, "concurrency 65 should throw TypeError");

  let tooHighQueue = false;
  try {
    const fQueue = s3.file("queue.bin");
    await fQueue.write("hi", { queueSize: 100 });
  } catch (e) {
    if (e instanceof TypeError) tooHighQueue = true;
  }
  assert(tooHighQueue, "queueSize 100 should throw TypeError");

  const reqsAfter = state.initiates.load() + state.singlePuts.load();
  assert(reqsAfter === reqsBefore, "validation errors should not send HTTP requests");

  ctl.abort();
  await server;
  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "s3_abort_on_failure");
  },
  { timeout: 120_000 },
);
