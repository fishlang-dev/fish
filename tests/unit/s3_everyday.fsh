// End-to-end tests for std:s3 everyday operations (copy, move, range reads,
// streaming downloads, batch delete, metadata/cache/disposition headers, stat),
// compiled via src/ and executed under FISH_LEAKS=1.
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
    dir = mkdtempSync(join(tmpdir(), "fish-s3-everyday-"));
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

type StoredObj = {
  body: u8[];
  etag: string;
  contentType: string;
  lastModified: string;
  cacheControl: string | null;
  contentDisposition: string | null;
  contentEncoding: string | null;
  metadata: Record<string, string>;
};

type UploadSession = {
  key: string;
  contentType: string;
  cacheControl: string | null;
  contentDisposition: string | null;
  contentEncoding: string | null;
  metadata: Record<string, string>;
  parts: Map<i64, u8[]>;
  etags: Map<i64, string>;
};

type MockState = {
  port: Atomic<i64>;
  nextId: Atomic<i64>;
  deleteCalls: Atomic<i64>;
  deleteBatchCalls: Atomic<i64>;
  copyCalls: Atomic<i64>;
  putCalls: Atomic<i64>;
  getCalls: Atomic<i64>;
  headCalls: Atomic<i64>;
  failCopy200: Atomic<boolean>;
  failCopy500: Atomic<boolean>;
  streamChunked: Atomic<boolean>;
  objects: Lock<Map<string, StoredObj>>;
  uploads: Lock<Map<string, UploadSession>>;
  lastCopySource: Lock<string[]>;
  lastRange: Lock<string[]>;
  deleteBatchSizes: Lock<i64[]>;
  deleteBatchMd5Ok: Lock<boolean[]>;
};

function makeState(): shared<MockState> {
  return shared<MockState>({
    port: new Atomic<i64>(0),
    nextId: new Atomic<i64>(0),
    deleteCalls: new Atomic<i64>(0),
    deleteBatchCalls: new Atomic<i64>(0),
    copyCalls: new Atomic<i64>(0),
    putCalls: new Atomic<i64>(0),
    getCalls: new Atomic<i64>(0),
    headCalls: new Atomic<i64>(0),
    failCopy200: new Atomic<boolean>(false),
    failCopy500: new Atomic<boolean>(false),
    streamChunked: new Atomic<boolean>(false),
    objects: new Lock<Map<string, StoredObj>>(new Map<string, StoredObj>()),
    uploads: new Lock<Map<string, UploadSession>>(new Map<string, UploadSession>()),
    lastCopySource: new Lock<string[]>([]),
    lastRange: new Lock<string[]>([]),
    deleteBatchSizes: new Lock<i64[]>([]),
    deleteBatchMd5Ok: new Lock<boolean[]>([]),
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

function xmlEscape(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

function percentDecoded(text: string): string {
  const bytes = new TextEncoder().encode(text);
  let out: u8[] = [];
  let i: usize = 0;
  while (i < bytes.length) {
    if (bytes[i] === 37 && i + 2 < bytes.length) {
      const hexStr = new TextDecoder().decode(bytes.slice((i + 1) as i64, (i + 3) as i64));
      out.push((Number.parseInt(hexStr, 16) ?? 0) as u8);
      i += 3;
    } else {
      out.push(bytes[i]!);
      i += 1;
    }
  }
  return new TextDecoder().decode(out);
}

function extractMeta(headers: Ref<Headers>): Record<string, string> {
  let meta: Record<string, string> = {};
  for (const [k, v] of headers.entries()) {
    if (k.startsWith("x-amz-meta-")) {
      meta[k.slice(11)] = v;
    }
  }
  return meta;
}

function parseDeleteKeys(xml: string): string[] {
  let out: string[] = [];
  let at: i64 = 0;
  for (;;) {
    const open = xml.indexOf("<Key>", at);
    if (open < 0) break;
    const close = xml.indexOf("</Key>", open + 5);
    if (close < 0) break;
    out.push(xmlDecode(xml.slice(open + 5, close)));
    at = close + 6;
  }
  return out;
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

// Reference MD5 in test server to verify Content-MD5 independently.
const TEST_MD5_S: i64[] = [
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
];
const TEST_MD5_K: i64[] = [
  0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee,
  0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
  0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
  0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
  0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
  0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
  0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
  0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
  0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
  0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
  0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05,
  0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
  0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039,
  0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
  0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
  0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391,
];

function computeMd5Base64(data: Ref<u8[]>): string {
  const origLen = data.length as i64;
  let buf: u8[] = [];
  for (const b of data) buf.push(b);
  buf.push(0x80 as u8);
  while ((buf.length as i64) % 64 !== 56) buf.push(0 as u8);
  const bitLen = origLen * 8;
  for (let i: i64 = 0; i < 8; i++) buf.push(((bitLen >> (i * 8)) & 0xff) as u8);
  let a0: i64 = 0x67452301;
  let b0: i64 = 0xefcdab89;
  let c0: i64 = 0x98badcfe;
  let d0: i64 = 0x10325476;
  let m: i64[] = new Array(16).fill(0);
  for (let off: i64 = 0; off < (buf.length as i64); off += 64) {
    for (let i: i64 = 0; i < 16; i++) {
      const idx = (off + i * 4) as usize;
      m[i as usize] =
        (buf[idx] as i64) |
        ((buf[idx + 1] as i64) << 8) |
        ((buf[idx + 2] as i64) << 16) |
        ((buf[idx + 3] as i64) << 24);
    }
    let a = a0;
    let b = b0;
    let c = c0;
    let d = d0;
    for (let i: i64 = 0; i < 64; i++) {
      let f: i64;
      let g: i64;
      if (i < 16) {
        f = ((b & c) | ((~b & 0xffffffff) & d)) & 0xffffffff;
        g = i;
      } else if (i < 32) {
        f = ((d & b) | ((~d & 0xffffffff) & c)) & 0xffffffff;
        g = (5 * i + 1) % 16;
      } else if (i < 48) {
        f = (b ^ c ^ d) & 0xffffffff;
        g = (3 * i + 5) % 16;
      } else {
        f = (c ^ (b | (~d & 0xffffffff))) & 0xffffffff;
        g = (7 * i) % 16;
      }
      const sum = (a + f + TEST_MD5_K[i as usize] + m[g as usize]) & 0xffffffff;
      const sh = TEST_MD5_S[i as usize];
      const rot = ((sum << sh) | (sum >> (32 - sh))) & 0xffffffff;
      const next = (b + rot) & 0xffffffff;
      a = d;
      d = c;
      c = b;
      b = next;
    }
    a0 = (a0 + a) & 0xffffffff;
    b0 = (b0 + b) & 0xffffffff;
    c0 = (c0 + c) & 0xffffffff;
    d0 = (d0 + d) & 0xffffffff;
  }
  let out: u8[] = [];
  for (const w of [a0, b0, c0, d0]) {
    out.push((w & 0xff) as u8);
    out.push(((w >> 8) & 0xff) as u8);
    out.push(((w >> 16) & 0xff) as u8);
    out.push(((w >> 24) & 0xff) as u8);
  }
  return out.toBase64();
}

function _makePatternBytes(len: i64): u8[] {
  let out: u8[] = [];
  out.reserve(len);
  for (let i: i64 = 0; i < len; i++) {
    out.push(((i * 37 + 11) & 255) as u8);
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

function chunkedBodyStream(data: u8[], chunkSize: i64): ReadableStream<u8[]> {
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

function buildMockHandler(state: shared<MockState>): (req: Request) => Promise<Response> {
  return async (req: Request): Promise<Response> => {
    let url: URL;
    try {
      url = new URL(req.url);
    } catch (_e) {
      return new Response("<Error><Code>InvalidURI</Code></Error>", { status: 400 });
    }
    const path = url.pathname;
    const secondSlash = path.indexOf("/", 1);
    const bucket = secondSlash >= 0 ? percentDecoded(path.slice(1, secondSlash)) : percentDecoded(path.slice(1));
    const hasKey = secondSlash >= 0 && (secondSlash + 1) < (path.length as i64);
    const key = hasKey ? percentDecoded(path.slice(secondSlash + 1)) : "";
    const storeKey = bucket + "/" + key;
    const q = url.searchParams.clone();

    // POST /<bucket>?delete -> Batch DeleteObjects
    if (req.method === "POST" && !hasKey && q.has("delete")) {
      state.deleteBatchCalls.add(1);
      const raw = await req.bytes();
      const gotMd5 = req.headers.get("content-md5") ?? "";
      const wantMd5 = computeMd5Base64(raw);
      const md5Ok = gotMd5.length > 0 && gotMd5 === wantMd5;
      state.deleteBatchMd5Ok.update((arr) => { arr.push(md5Ok); });
      if (!md5Ok) {
        return new Response(
          '<?xml version="1.0"?><Error><Code>InvalidDigest</Code><Message>Content-MD5 mismatch</Message></Error>',
          { status: 400 },
        );
      }
      const xml = new TextDecoder().decode(raw);
      const keys = parseDeleteKeys(xml);
      state.deleteBatchSizes.update((arr) => { arr.push(keys.length as i64); });
      let reply = '<?xml version="1.0" encoding="UTF-8"?><DeleteResult>';
      for (const k of keys) {
        if (k.startsWith("protected/")) {
          reply +=
            "<Error><Key>" +
            xmlEscape(k) +
            "</Key><Code>AccessDenied</Code><Message>Access Denied for " +
            xmlEscape(k) +
            "</Message></Error>";
        } else {
          state.objects.update((objs) => { objs.delete(bucket + "/" + k); });
          reply += "<Deleted><Key>" + xmlEscape(k) + "</Key></Deleted>";
        }
      }
      reply += "</DeleteResult>";
      return new Response(reply, {
        status: 200,
        headers: { "content-type": "application/xml" },
      });
    }

    // POST /<bucket>/<key>?uploads or ?uploadId=...
    if (req.method === "POST" && hasKey) {
      if (q.has("uploads")) {
        const id = "up-" + String(state.nextId.add(1) + 1);
        const meta = extractMeta(req.headers);
        state.uploads.update((u) => {
          u.set(id.clone(), {
            key: key.clone(),
            contentType: req.headers.get("content-type") ?? "application/octet-stream",
            cacheControl: req.headers.get("cache-control"),
            contentDisposition: req.headers.get("content-disposition"),
            contentEncoding: req.headers.get("content-encoding"),
            metadata: meta,
            parts: new Map<i64, u8[]>(),
            etags: new Map<i64, string>(),
          });
        });
        return new Response(
          '<?xml version="1.0"?><InitiateMultipartUploadResult><UploadId>' +
            id +
            "</UploadId></InitiateMultipartUploadResult>",
        );
      }
      const uploadId = q.get("uploadId") ?? "";
      if (uploadId.length > 0) {
        const xml = await req.text();
        const listed = parseCompleteParts(xml);
        let assembled: u8[] = [];
        let contentType = "application/octet-stream";
        let cacheControl: string | null = null;
        let contentDisposition: string | null = null;
        let contentEncoding: string | null = null;
        let metadata: Record<string, string> = {};
        let found = false;
        state.uploads.update((u) => {
          const sess = u.get(uploadId);
          if (sess === undefined) return;
          found = true;
          contentType = sess.contentType.clone();
          cacheControl = sess.cacheControl.clone();
          contentDisposition = sess.contentDisposition.clone();
          contentEncoding = sess.contentEncoding.clone();
          metadata = sess.metadata.clone();
          for (const p of listed) {
            const bytes = sess.parts.get(p.partNumber);
            if (bytes !== undefined) {
              for (const b of bytes) assembled.push(b);
            }
          }
          u.delete(uploadId);
        });
        if (!found) {
          return new Response("<Error><Code>NoSuchUpload</Code></Error>", { status: 404 });
        }
        const etag = '"mp-' + String(state.nextId.add(1) + 1) + '"';
        state.objects.update((objs) => {
          objs.set(storeKey, {
            body: assembled,
            etag: etag.clone(),
            contentType: contentType,
            lastModified: "Wed, 21 Oct 2015 07:28:00 GMT",
            cacheControl: cacheControl,
            contentDisposition: contentDisposition,
            contentEncoding: contentEncoding,
            metadata: metadata,
          });
        });
        return new Response(
          '<?xml version="1.0"?><CompleteMultipartUploadResult><ETag>' +
            xmlEscape(etag) +
            "</ETag></CompleteMultipartUploadResult>",
        );
      }
    }

    // PUT /<bucket>/<key> (CopyObject, UploadPart, or PutObject)
    if (req.method === "PUT" && hasKey) {
      const uploadId = q.get("uploadId") ?? "";
      const partStr = q.get("partNumber") ?? "";
      if (uploadId.length > 0) {
        const partNumber = Number.parseInt(partStr) ?? 0;
        const body = await req.bytes();
        const etag = '"part-' + String(partNumber) + '"';
        state.uploads.update((u) => {
          u.update(uploadId, (sess) => {
            sess.parts.set(partNumber, body.clone());
            sess.etags.set(partNumber, etag.clone());
          });
        });
        let h = new Headers();
        h.set("etag", etag);
        return new Response("", { status: 200, headers: h });
      }
      const copySource = req.headers.get("x-amz-copy-source");
      if (copySource !== null) {
        state.copyCalls.add(1);
        state.lastCopySource.update((arr) => { arr.push(copySource.clone()); });
        if (state.failCopy500.load()) {
          return new Response(
            '<?xml version="1.0"?><Error><Code>ServiceUnavailable</Code><Message>copy backend busy</Message></Error>',
            { status: 503 },
          );
        }
        if (state.failCopy200.load()) {
          return new Response(
            '<?xml version="1.0"?><Error><Code>InternalError</Code><Message>copy failed mid-stream</Message></Error>',
            { status: 200, headers: { "content-type": "application/xml" } },
          );
        }
        const stripped = copySource.startsWith("/") ? copySource.slice(1) : copySource;
        const slash = stripped.indexOf("/");
        const srcBucket = slash >= 0 ? percentDecoded(stripped.slice(0, slash)) : "";
        const srcKey = slash >= 0 ? percentDecoded(stripped.slice(slash + 1)) : "";
        const srcStoreKey = srcBucket + "/" + srcKey;
        const src = state.objects.update((objs): StoredObj | null => {
          const found = objs.get(srcStoreKey);
          return found !== undefined ? found.clone() : null;
        });
        if (src === null) {
          return new Response(
            '<?xml version="1.0"?><Error><Code>NoSuchKey</Code><Message>copy source missing: ' +
              xmlEscape(srcKey) +
              "</Message></Error>",
            { status: 404 },
          );
        }
        const directive = req.headers.get("x-amz-metadata-directive") ?? "COPY";
        const newEtag = '"copy-' + String(state.nextId.add(1) + 1) + '"';
        const lastMod = "Thu, 22 Oct 2015 08:00:00 GMT";
        let dstObj: StoredObj;
        if (directive === "REPLACE") {
          dstObj = {
            body: src.body,
            etag: newEtag.clone(),
            contentType: req.headers.get("content-type") ?? "application/octet-stream",
            lastModified: lastMod.clone(),
            cacheControl: req.headers.get("cache-control"),
            contentDisposition: req.headers.get("content-disposition"),
            contentEncoding: req.headers.get("content-encoding"),
            metadata: extractMeta(req.headers),
          };
        } else {
          dstObj = {
            body: src.body,
            etag: newEtag.clone(),
            contentType: src.contentType,
            lastModified: lastMod.clone(),
            cacheControl: src.cacheControl,
            contentDisposition: src.contentDisposition,
            contentEncoding: src.contentEncoding,
            metadata: src.metadata,
          };
        }
        state.objects.update((objs) => { objs.set(storeKey, dstObj); });
        return new Response(
          '<?xml version="1.0" encoding="UTF-8"?><CopyObjectResult><LastModified>' +
            lastMod +
            "</LastModified><ETag>" +
            xmlEscape(newEtag) +
            "</ETag></CopyObjectResult>",
          { status: 200, headers: { "content-type": "application/xml" } },
        );
      }
      state.putCalls.add(1);
      const body = await req.bytes();
      const etag = '"put-' + String(state.nextId.add(1) + 1) + '"';
      state.objects.update((objs) => {
        objs.set(storeKey, {
          body: body,
          etag: etag.clone(),
          contentType: req.headers.get("content-type") ?? "application/octet-stream",
          lastModified: "Wed, 21 Oct 2015 07:28:00 GMT",
          cacheControl: req.headers.get("cache-control"),
          contentDisposition: req.headers.get("content-disposition"),
          contentEncoding: req.headers.get("content-encoding"),
          metadata: extractMeta(req.headers),
        });
      });
      let h = new Headers();
      h.set("etag", etag);
      return new Response("", { status: 200, headers: h });
    }

    // HEAD /<bucket>/<key>
    if (req.method === "HEAD" && hasKey) {
      state.headCalls.add(1);
      const found = state.objects.update((objs): StoredObj | null => {
        const v = objs.get(storeKey);
        return v !== undefined ? v.clone() : null;
      });
      if (found === null) {
        return new Response(null, { status: 404 });
      }
      const obj = found!;
      let h = new Headers();
      h.set("content-length", String(obj.body.length));
      h.set("etag", obj.etag);
      h.set("content-type", obj.contentType);
      h.set("last-modified", obj.lastModified);
      if (obj.cacheControl !== null) h.set("cache-control", obj.cacheControl);
      if (obj.contentDisposition !== null)
        h.set("content-disposition", obj.contentDisposition);
      if (obj.contentEncoding !== null)
        h.set("content-encoding", obj.contentEncoding);
      for (const [mk, mv] of Object.entries(obj.metadata)) {
        h.set("x-amz-meta-" + mk, mv);
      }
      return new Response(obj.body, { status: 200, headers: h });
    }

    // GET /<bucket>/<key> (with optional Range header)
    if (req.method === "GET" && hasKey) {
      state.getCalls.add(1);
      const found = state.objects.update((objs): StoredObj | null => {
        const v = objs.get(storeKey);
        return v !== undefined ? v.clone() : null;
      });
      if (found === null) {
        return new Response(
          '<?xml version="1.0"?><Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message></Error>',
          { status: 404 },
        );
      }
      const obj = found!;
      const range = req.headers.get("range");
      let payload = obj.body;
      let status: i64 = 200;
      let h = new Headers();
      h.set("etag", obj.etag);
      h.set("content-type", obj.contentType);
      if (range !== null) {
        state.lastRange.update((arr) => { arr.push(range.clone()); });
        const spec = range.slice(6);
        const dash = spec.indexOf("-");
        const start = Number.parseInt(spec.slice(0, dash)) ?? 0;
        const endStr = spec.slice(dash + 1);
        const total = payload.length as i64;
        const end =
          endStr.length > 0
            ? (Number.parseInt(endStr) ?? (total - 1))
            : (total - 1);
        if (start >= total || end < start) {
          return new Response(
            '<?xml version="1.0"?><Error><Code>InvalidRange</Code><Message>The requested range is not satisfiable</Message></Error>',
            { status: 416 },
          );
        }
        const clamped = end >= total ? total - 1 : end;
        payload = payload.slice(start, clamped + 1);
        status = 206;
        h.set(
          "content-range",
          "bytes " + String(start) + "-" + String(clamped) + "/" + String(total),
        );
      }
      if (state.streamChunked.load()) {
        return new Response(chunkedBodyStream(payload, 97), {
          status: status,
          headers: h,
        });
      }
      return new Response(payload, { status: status, headers: h });
    }

    // DELETE /<bucket>/<key>
    if (req.method === "DELETE" && hasKey) {
      state.deleteCalls.add(1);
      state.objects.update((objs) => { objs.delete(storeKey); });
      return new Response(null, { status: 204 });
    }

    return new Response("<Error><Code>MethodNotAllowed</Code></Error>", { status: 405 });
  };
}
`;

test(
  "copy and move handle URL-encoded keys, metadata directives, HTTP-200 Error XML, and safe failure",
  () => {
    const out = runCompiled(
      "s3_copy_move",
      MOCK_S3_PRELUDE +
        `
async function main(): Promise<void> throws S3Error | IoError | AbortError | TypeError | Error {
  const state = makeState();
  const ctl = new AbortController();
  const seen = state.clone();
  const server = spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    signal: ctl.signal,
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
  }, buildMockHandler(state.clone())));
  while (state.port.load() === 0) await sleep(1);
  const s3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(state.port.load()),
    region: "us-east-1",
    bucket: "mybucket",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });

  // 1. Copy object with spaces, plus, and UTF-8 in key
  const srcKey = "docs/hello world+café.txt";
  await s3.write(srcKey, "copy me!", {
    type: "text/plain",
    cacheControl: "max-age=60",
    metadata: { author: "ada" },
  });
  const cp = await s3.copy(srcKey, "docs/copied.txt");
  assert(cp.etag.length > 0, "copy returned etag");
  assert(cp.lastModified.length > 0, "copy returned lastModified");
  const lastSrc = state.lastCopySource.update((a) => a.length > 0 ? a[a.length - 1] : "");
  assert(
    lastSrc === "/mybucket/docs/hello%20world%2Bcaf%C3%A9.txt",
    "expected URL-encoded x-amz-copy-source, got: " + lastSrc,
  );
  const fCopied = s3.file("docs/copied.txt");
  assert((await fCopied.text()) === "copy me!", "copied content mismatch");
  const stCopied = await fCopied.stat();
  assert(stCopied.cacheControl === "max-age=60", "copied cacheControl preserved");
  assert(stCopied.metadata["author"] === "ada", "copied metadata preserved");

  // 2. S3File.copyTo with REPLACE metadata and headers
  await fCopied.copyTo("docs/replaced.txt", {
    type: "application/json",
    cacheControl: "no-store",
    contentDisposition: 'attachment; filename="r.json"',
    metadata: { version: "2" },
  });
  const stRep = await s3.stat("docs/replaced.txt");
  assert(stRep.contentType === "application/json", "replaced content-type");
  assert(stRep.cacheControl === "no-store", "replaced cache-control");
  assert(stRep.contentDisposition === 'attachment; filename="r.json"', "replaced disposition");
  assert(stRep.metadata["version"] === "2", "replaced metadata");
  assert(stRep.metadata["author"] === undefined, "old metadata cleared on REPLACE");

  // 3. HTTP-200 <Error> XML on copy throws S3Error
  state.failCopy200.store(true);
  let err200Code = "";
  let err200Status: i64 = 0;
  try {
    await s3.copy(srcKey, "docs/fail200.txt");
  } catch (e) {
    if (e instanceof S3Error) {
      err200Code = e.code;
      err200Status = e.status;
    }
  }
  assert(err200Code === "InternalError", "expected InternalError on HTTP 200 Error XML, got: " + err200Code);
  assert(err200Status === 200, "expected status 200, got: " + String(err200Status));

  // 4. move does NOT delete source when copy fails (HTTP 200 Error XML)
  const delBefore = state.deleteCalls.load();
  let moveFailed = false;
  try {
    await s3.move(srcKey, "docs/never-arrived.txt");
  } catch (e) {
    if (e instanceof S3Error && e.code === "InternalError") moveFailed = true;
  }
  assert(moveFailed, "move should throw on HTTP 200 Error XML");
  assert(state.deleteCalls.load() === delBefore, "move must NOT delete source on HTTP 200 copy error");
  assert(await s3.exists(srcKey), "source must still exist after failed move");

  // 5. move does NOT delete source on HTTP 503 copy failure
  state.failCopy200.store(false);
  state.failCopy500.store(true);
  let move503 = false;
  try {
    const fSrc = s3.file(srcKey);
    await fSrc.moveTo("docs/never-503.txt");
  } catch (e) {
    if (e instanceof S3Error && e.status === 503) move503 = true;
  }
  assert(move503, "moveTo should throw S3Error 503");
  assert(state.deleteCalls.load() === delBefore, "moveTo must NOT delete source on 503");
  assert(await s3.exists(srcKey), "source must still exist after 503 move");

  // 6. move succeeds and deletes source only after copy succeeds
  state.failCopy500.store(false);
  await s3.move(srcKey, "docs/moved.txt");
  assert(!(await s3.exists(srcKey)), "source should be deleted after successful move");
  const fMoved = s3.file("docs/moved.txt");
  assert((await fMoved.text()) === "copy me!", "moved content mismatch");

  // 7. move with srcKey === dstKey is a safe no-op (never deletes object)
  const delBeforeSelf = state.deleteCalls.load();
  await s3.move("docs/moved.txt", "docs/moved.txt");
  assert(state.deleteCalls.load() === delBeforeSelf, "self-move must not delete");
  assert(await s3.exists("docs/moved.txt"), "self-move target still exists");

  // 8. Cross-bucket move deletes source from sourceBucket and leaves dest/srcKey untouched
  const otherS3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(state.port.load()),
    region: "us-east-1",
    bucket: "other",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });
  await otherS3.write("shared.txt", "from-other-bucket");
  await s3.write("shared.txt", "keep-in-dest-bucket");
  await s3.move("shared.txt", "arrived.txt", { sourceBucket: "other" });
  assert(!(await otherS3.exists("shared.txt")), "other/shared.txt should be deleted after cross-bucket move");
  assert(await s3.exists("shared.txt"), "mybucket/shared.txt must remain untouched");
  const fDestKeep = s3.file("shared.txt");
  assert((await fDestKeep.text()) === "keep-in-dest-bucket", "mybucket/shared.txt content intact");
  const fArrived = s3.file("arrived.txt");
  assert((await fArrived.text()) === "from-other-bucket", "mybucket/arrived.txt received other bucket bytes");

  ctl.abort();
  await server;
  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "s3_copy_move");
  },
  { timeout: 120_000 },
);

test(
  "readRange, S3File.slice, and stream() support Content-Length, chunked streaming, ranges, and cancel",
  () => {
    const out = runCompiled(
      "s3_range_stream",
      MOCK_S3_PRELUDE +
        `
async function collectStream(stream: ReadableStream<u8[]>): Promise<{ bytes: u8[]; chunks: i64 }> throws Error | TypeError {
  let reader = stream.getReader();
  let out: u8[] = [];
  let chunks: i64 = 0;
  for (;;) {
    const step = await reader.read();
    if (step.done) break;
    chunks += 1;
    for (const b of step.value) out.push(b);
  }
  reader.releaseLock();
  return { bytes: out, chunks: chunks };
}

async function main(): Promise<void> throws S3Error | IoError | AbortError | TypeError | Error {
  const state = makeState();
  const ctl = new AbortController();
  const seen = state.clone();
  const server = spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    signal: ctl.signal,
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
  }, buildMockHandler(state.clone())));
  while (state.port.load() === 0) await sleep(1);
  const s3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(state.port.load()),
    region: "us-east-1",
    bucket: "test",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });

  const alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";
  await s3.write("alpha.txt", alphabet);

  // 1. readRange closed and open-ended
  const r1 = await s3.readRange("alpha.txt", 0, 9);
  assert(new TextDecoder().decode(r1) === "0123456789", "readRange 0..9");
  const lastR1 = state.lastRange.update((a) => a.length > 0 ? a[a.length - 1] : "");
  assert(lastR1 === "bytes=0-9", "expected Range bytes=0-9, got: " + lastR1);

  const r2 = await s3.readRange("alpha.txt", 30);
  assert(new TextDecoder().decode(r2) === "UVWXYZ", "readRange 30..");
  const lastR2 = state.lastRange.update((a) => a.length > 0 ? a[a.length - 1] : "");
  assert(lastR2 === "bytes=30-", "expected Range bytes=30-, got: " + lastR2);

  // 2. S3File.slice(start, end).bytes() and .text()
  const fAlpha = s3.file("alpha.txt");
  const sl = fAlpha.slice(10, 15);
  const slBytes = await sl.bytes();
  assert(new TextDecoder().decode(slBytes) === "ABCDEF", "slice bytes");
  const slText = await sl.text();
  assert(slText === "ABCDEF", "slice text");

  // 3. Validation errors happen before any HTTP request
  const getsBefore = state.getCalls.load();
  let negStart = false;
  try {
    await s3.readRange("alpha.txt", -1, 5);
  } catch (e) {
    if (e instanceof TypeError) negStart = true;
  }
  assert(negStart, "negative start should throw TypeError");

  let endBeforeStart = false;
  try {
    fAlpha.slice(10, 5);
  } catch (e) {
    if (e instanceof TypeError) endBeforeStart = true;
  }
  assert(endBeforeStart, "end < start should throw TypeError");
  assert(state.getCalls.load() === getsBefore, "invalid ranges must not send HTTP requests");

  // 4. Streaming download with Content-Length (multiple chunks)
  const big = _makePatternBytes(1000);
  await s3.write("big.bin", big.clone());
  const clStream = await s3.stream("big.bin", { chunkSize: 128 });
  const gotCL = await collectStream(clStream);
  assert(_bytesEqual(gotCL.bytes, big), "Content-Length stream bytes mismatch");
  assert(gotCL.chunks >= 8, "expected at least 8 chunks, got " + String(gotCL.chunks));

  // 5. Streaming download with Transfer-Encoding: chunked
  state.streamChunked.store(true);
  const fBig = s3.file("big.bin");
  const chunkedStream = await fBig.stream({ chunkSize: 111 });
  const gotChunked = await collectStream(chunkedStream);
  assert(_bytesEqual(gotChunked.bytes, big), "chunked stream bytes mismatch");
  assert(gotChunked.chunks >= 9, "expected at least 9 chunks, got " + String(gotChunked.chunks));

  // 6. Streaming a slice range
  const fSlice = fBig.slice(100, 349);
  const sliceStream = await fSlice.stream({ chunkSize: 64 });
  const gotSliceStream = await collectStream(sliceStream);
  assert(_bytesEqual(gotSliceStream.bytes, big.slice(100, 350)), "slice stream bytes mismatch");
  assert(gotSliceStream.chunks >= 4, "expected at least 4 slice chunks");

  // 7. Early cancellation of a stream cleans up without leaking
  state.streamChunked.store(false);
  const toCancel = await fBig.stream({ chunkSize: 64 });
  let cancelReader = toCancel.getReader();
  const firstChunk = await cancelReader.read();
  assert(!firstChunk.done && firstChunk.value.length > 0, "first chunk before cancel");
  await cancelReader.cancel("done early");
  cancelReader.releaseLock();

  // 8. Missing key on stream() throws S3Error 404 cleanly
  let stream404 = false;
  try {
    await s3.stream("does-not-exist.bin");
  } catch (e) {
    if (e instanceof S3Error && e.status === 404 && e.code === "NoSuchKey") stream404 = true;
  }
  assert(stream404, "missing key stream should throw S3Error 404 NoSuchKey");

  ctl.abort();
  await server;
  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "s3_range_stream");
  },
  { timeout: 120_000 },
);

test(
  "deleteMany sends Content-MD5, chunks over 1000 keys, and reports both Deleted and Error entries",
  () => {
    const out = runCompiled(
      "s3_delete_many",
      MOCK_S3_PRELUDE +
        `
async function main(): Promise<void> throws S3Error | IoError | AbortError | TypeError | Error {
  const state = makeState();
  const ctl = new AbortController();
  const seen = state.clone();
  const server = spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    signal: ctl.signal,
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
  }, buildMockHandler(state.clone())));
  while (state.port.load() === 0) await sleep(1);
  const s3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(state.port.load()),
    region: "us-east-1",
    bucket: "test",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });

  // 1. Empty array makes 0 requests
  const emptyKeys: string[] = [];
  const emptyRes = await s3.deleteMany(emptyKeys);
  assert(emptyRes.deleted.length === 0 && emptyRes.errors.length === 0, "empty deleteMany");
  assert(state.deleteBatchCalls.load() === 0, "empty deleteMany should make 0 requests");

  // 2. Partial success with XML special characters and AccessDenied errors
  const specialKey = "dir/a&b<c>d\\"e'f.txt";
  await s3.write("ok1.txt", "1");
  await s3.write(specialKey, "2");
  await s3.write("protected/secret.txt", "3");
  const partialKeys: string[] = ["ok1.txt", specialKey, "protected/secret.txt"];
  const partial = await s3.deleteMany(partialKeys);
  assert(partial.deleted.length === 2, "expected 2 deleted, got " + String(partial.deleted.length));
  assert(partial.deleted[0] === "ok1.txt", "deleted[0]");
  assert(partial.deleted[1] === specialKey, "deleted[1] XML unescaped mismatch: " + partial.deleted[1]);
  assert(partial.errors.length === 1, "expected 1 error");
  assert(partial.errors[0].key === "protected/secret.txt", "error key");
  assert(partial.errors[0].code === "AccessDenied", "error code");
  assert(partial.errors[0].message.includes("protected/secret.txt"), "error message");
  assert(!(await s3.exists("ok1.txt")), "ok1 deleted");
  assert(!(await s3.exists(specialKey)), "specialKey deleted");
  assert(await s3.exists("protected/secret.txt"), "protected key still exists");

  // 3. Chunking > 1000 keys (1005 keys -> 2 batches: 1000 + 5)
  let many: string[] = [];
  for (let i: i64 = 0; i < 1005; i++) {
    many.push(i === 1002 ? "protected/item-" + String(i) : "bulk/item-" + String(i));
  }
  const bulkRes = await s3.deleteMany(many);
  assert(bulkRes.deleted.length === 1004, "expected 1004 deleted, got " + String(bulkRes.deleted.length));
  assert(bulkRes.errors.length === 1, "expected 1 error in bulk");
  assert(bulkRes.errors[0].key === "protected/item-1002", "bulk error key");

  const sizes = state.deleteBatchSizes.update((a) => a.clone());
  assert(sizes.length === 3, "expected 3 total delete batches, got " + String(sizes.length));
  assert(sizes[1] === 1000 && sizes[2] === 5, "expected batch sizes 1000 and 5");
  const md5Checks = state.deleteBatchMd5Ok.update((a) => a.clone());
  for (const ok of md5Checks) {
    assert(ok, "Content-MD5 must be valid on every deleteMany batch");
  }

  ctl.abort();
  await server;
  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "s3_delete_many");
  },
  { timeout: 120_000 },
);

test(
  "metadata, cacheControl, contentDisposition, contentEncoding work on single PUT, multipart, and stat",
  () => {
    const out = runCompiled(
      "s3_metadata_stat",
      MOCK_S3_PRELUDE +
        `
async function main(): Promise<void> throws S3Error | IoError | AbortError | TypeError | Error {
  const state = makeState();
  const ctl = new AbortController();
  const seen = state.clone();
  const server = spawn(serve({
    port: 0,
    hostname: "127.0.0.1",
    signal: ctl.signal,
    onListen: (info: ServeInfo) => { seen.port.store(info.port); },
  }, buildMockHandler(state.clone())));
  while (state.port.load() === 0) await sleep(1);
  const s3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(state.port.load()),
    region: "us-east-1",
    bucket: "test",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });

  // 1. Single PUT with full headers + metadata
  await s3.write("report.pdf", "pdf-bytes-here", {
    type: "application/pdf",
    cacheControl: "public, max-age=3600",
    contentDisposition: 'attachment; filename="q4-report.pdf"',
    contentEncoding: "gzip",
    metadata: {
      Author: "Grace Hopper",
      "trace-id": "abc-123",
    },
  });
  const st = await s3.stat("report.pdf");
  assert(st.size === 14, "stat size: " + String(st.size));
  assert(st.etag.length > 0, "stat etag");
  assert(st.contentType === "application/pdf", "stat contentType");
  assert(st.lastModified === "Wed, 21 Oct 2015 07:28:00 GMT", "stat lastModified");
  assert(st.cacheControl === "public, max-age=3600", "stat cacheControl");
  assert(st.contentDisposition === 'attachment; filename="q4-report.pdf"', "stat contentDisposition");
  assert(st.contentEncoding === "gzip", "stat contentEncoding");
  assert(st.metadata["author"] === "Grace Hopper", "stat metadata author");
  assert(st.metadata["trace-id"] === "abc-123", "stat metadata trace-id");

  // 2. Multipart upload preserves headers and metadata via POST ?uploads
  const mpBytes = _makePatternBytes(300);
  await s3.write("archive.bin", mpBytes, {
    partSize: 128,
    concurrency: 2,
    type: "application/octet-stream",
    cacheControl: "private, no-cache",
    contentDisposition: "inline",
    contentEncoding: "br",
    metadata: { origin: "multipart-test" },
  });
  const fMp = s3.file("archive.bin");
  const stMp = await fMp.stat();
  assert(stMp.size === 300, "multipart stat size");
  assert(stMp.contentType === "application/octet-stream", "multipart stat contentType");
  assert(stMp.cacheControl === "private, no-cache", "multipart stat cacheControl");
  assert(stMp.contentDisposition === "inline", "multipart stat contentDisposition");
  assert(stMp.contentEncoding === "br", "multipart stat contentEncoding");
  assert(stMp.metadata["origin"] === "multipart-test", "multipart stat metadata");

  // 3. stat on missing key throws S3Error 404
  let stat404 = false;
  try {
    await s3.stat("missing.txt");
  } catch (e) {
    if (e instanceof S3Error && e.status === 404) stat404 = true;
  }
  assert(stat404, "stat on missing key should throw S3Error 404");

  // 4. CRLF / control char injection and invalid metadata keys rejected before HTTP
  const putsBefore = state.putCalls.load();
  let badVal = false;
  try {
    await s3.write("bad.txt", "x", { metadata: { ok: "evil\\r\\nInjected: 1" } });
  } catch (e) {
    if (e instanceof TypeError) badVal = true;
  }
  assert(badVal, "CRLF in metadata value must throw TypeError");

  let badKey = false;
  try {
    await s3.write("bad.txt", "x", { metadata: { "bad key": "val" } });
  } catch (e) {
    if (e instanceof TypeError) badKey = true;
  }
  assert(badKey, "space in metadata key must throw TypeError");

  let badCache = false;
  try {
    await s3.write("bad.txt", "x", { cacheControl: "public\\nX-Bad: 1" });
  } catch (e) {
    if (e instanceof TypeError) badCache = true;
  }
  assert(badCache, "LF in cacheControl must throw TypeError");
  assert(state.putCalls.load() === putsBefore, "header validation errors must not send HTTP");

  ctl.abort();
  await server;
  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "s3_metadata_stat");
  },
  { timeout: 120_000 },
);

test(
  "stream() detects truncated Content-Length and chunked bodies, accepts chunked trailers, and rejects non-HTTP schemes",
  () => {
    const out = runCompiled(
      "s3_stream_framing",
      `
import { S3Client, S3Error } from "std:s3";

async function readAll(stream: ReadableStream<u8[]>): Promise<string> throws Error | TypeError {
  let reader = stream.getReader();
  let out: u8[] = [];
  for (;;) {
    const step = await reader.read();
    if (step.done) break;
    for (const b of step.value) out.push(b);
  }
  reader.releaseLock();
  return new TextDecoder().decode(out);
}

async function serveRawResponses(
  listener: TcpListener,
  responses: string[],
): Promise<void> {
  for (const raw of responses) {
    try {
      const conn = await listener.accept();
      // Read request headers before replying.
      let reqBuf: u8[] = [];
      for (;;) {
        const chunk = await conn.read(4096);
        if (chunk.length === 0) break;
        for (const b of chunk) reqBuf.push(b);
        const text = new TextDecoder().decode(reqBuf);
        if (text.includes("\\r\\n\\r\\n")) break;
      }
      await conn.write(new TextEncoder().encode(raw));
    } catch (_e) {}
  }
}

async function main(): Promise<void> throws S3Error | IoError | AbortError | TypeError | Error {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const responses: string[] = [
    "HTTP/1.1 200 OK\\r\\nContent-Length: 20\\r\\n\\r\\nhello",
    "HTTP/1.1 200 OK\\r\\nTransfer-Encoding: chunked\\r\\n\\r\\n5\\r\\nhello\\r\\n0\\r\\n",
    "HTTP/1.1 200 OK\\r\\nTransfer-Encoding: chunked\\r\\n\\r\\n5\\r\\nhello\\r\\n6\\r\\n world\\r\\n0\\r\\nX-Trailer: ok\\r\\nX-Count: 2\\r\\n\\r\\n",
  ];
  const srv = spawn(serveRawResponses(listener, responses));

  const s3 = new S3Client({
    endpoint: "http://127.0.0.1:" + String(port),
    region: "us-east-1",
    bucket: "test",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });

  // 1. Truncated Content-Length must fail instead of returning clean EOF
  let clFailed = false;
  try {
    const s1 = await s3.stream("trunc-cl.bin", { chunkSize: 16 });
    await readAll(s1);
  } catch (e) {
    if (e.message.includes("connection closed")) clFailed = true;
  }
  assert(clFailed, "truncated Content-Length stream must throw");

  // 2. Truncated chunked stream (missing terminating CRLF after 0\\r\\n) must fail
  let chunkedFailed = false;
  try {
    const s2 = await s3.stream("trunc-chunked.bin", { chunkSize: 16 });
    await readAll(s2);
  } catch (e) {
    if (e.message.includes("connection closed")) chunkedFailed = true;
  }
  assert(chunkedFailed, "truncated chunked stream must throw");

  // 3. Chunked stream with trailer headers succeeds cleanly
  const s3Stream = await s3.stream("with-trailers.bin", { chunkSize: 16 });
  const got = await readAll(s3Stream);
  assert(got === "hello world", "expected 'hello world' from chunked stream with trailers, got: " + got);

  // 4. Non-HTTP/HTTPS scheme is rejected with TypeError
  const ftpS3 = new S3Client({
    endpoint: "ftp://127.0.0.1:" + String(port),
    region: "us-east-1",
    bucket: "test",
    accessKeyId: "id",
    secretAccessKey: "secret",
  });
  let badScheme = false;
  try {
    await ftpS3.stream("any.bin");
  } catch (e) {
    if (e instanceof TypeError) badScheme = true;
  }
  assert(badScheme, "non-http/https scheme must throw TypeError");

  await srv;
  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "s3_stream_framing");
  },
  { timeout: 120_000 },
);

