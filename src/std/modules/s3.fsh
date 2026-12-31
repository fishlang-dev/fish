import { hash, hmac } from "crypto";
import { closeSync, fstatSync, openSync, readSync } from "std:fs";
import { BunFile } from "bun";

// Where a client finds its bucket and how it signs: any left out is read from S3_* and then AWS_*
// environment variables (S3_ENDPOINT, S3_REGION, S3_BUCKET, S3_ACCESS_KEY_ID,
// S3_SECRET_ACCESS_KEY, S3_SESSION_TOKEN). Objects are addressed as endpoint/bucket/key unless
// virtualHostedStyle asks for bucket.host/key.
export type S3Options = {
  endpoint?: string;
  region?: string;
  bucket?: string;
  accessKeyId?: string;
  secretAccessKey?: string;
  sessionToken?: string;
  virtualHostedStyle?: boolean;
};
export type S3Method = "GET" | "PUT" | "DELETE" | "HEAD";
// date is when the URL is signed, now when left out.
export type PresignOptions = {
  expiresIn?: i64;
  method?: S3Method;
  date?: Date;
};
export type WriteOptions = {
  type?: string;
  partSize?: i64;
  queueSize?: i64;
  concurrency?: i64;
  retries?: i64;
};
export type S3WriteData =
  | string
  | u8[]
  | Blob
  | File
  | BunFile
  | ReadableStream<u8[]>;
export type ListOptions = {
  prefix?: string;
  delimiter?: string;
  maxKeys?: i64;
  startAfter?: string;
  continuationToken?: string;
};
export type S3ListObject = {
  key: string;
  size: i64;
  lastModified: string;
  eTag: string;
};
export type S3ListResult = {
  contents: S3ListObject[];
  commonPrefixes: string[];
  isTruncated: boolean;
  keyCount: i64;
  nextContinuationToken: string | null;
};

// What S3 answered a request it refused with: its error code, as NoSuchKey or AccessDenied, and
// the HTTP status.
export class S3Error extends Error {
  code: string;
  status: i64;
  constructor(code: string, message: string, status: i64) {
    super(message);
    this.name = "S3Error";
    this.code = code;
    this.status = status;
  }
}

// One request's SigV4 inputs: every header is signed, and host as the URL gives it.
export type SignInput = {
  method: string;
  url: string;
  headers: Record<string, string>;
  payloadHash: string;
  accessKeyId: string;
  secretAccessKey: string;
  region: string;
  date: Date;
  service?: string;
};
export type Signed = {
  authorization: string;
  amzDate: string;
  signature: string;
};

type Config = {
  endpoint: string;
  region: string;
  bucket: string;
  accessKeyId: string;
  secretAccessKey: string;
  sessionToken: string;
  virtualHostedStyle: boolean;
};

const EMPTY_SHA256 =
  "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";

function setting(
  given: string | undefined,
  name: string,
  fallback: string,
): string {
  if (given !== undefined) return given;
  const own = process.env["S3_" + name];
  if (own !== undefined) return own;
  const aws = process.env["AWS_" + name];
  return aws !== undefined ? aws : fallback;
}

function configOf(o: Ref<S3Options>): Config {
  const region = setting(
    o.region,
    "REGION",
    process.env["AWS_DEFAULT_REGION"] ?? "us-east-1",
  );
  let endpoint = setting(
    o.endpoint,
    "ENDPOINT",
    "https://s3." + region + ".amazonaws.com",
  );
  while (endpoint.endsWith("/"))
    endpoint = endpoint.slice(0, (endpoint.length as i64) - 1);
  return {
    endpoint: endpoint,
    region: region,
    bucket: setting(o.bucket, "BUCKET", ""),
    accessKeyId: setting(o.accessKeyId, "ACCESS_KEY_ID", ""),
    secretAccessKey: setting(o.secretAccessKey, "SECRET_ACCESS_KEY", ""),
    sessionToken: setting(o.sessionToken, "SESSION_TOKEN", ""),
    virtualHostedStyle: o.virtualHostedStyle ?? false,
  };
}

const HEX = "0123456789abcdef";

function hex(bytes: Ref<u8[]>): string {
  let out = "";
  for (const b of bytes)
    out += HEX[(b >> 4) as usize]! + HEX[(b & 15) as usize]!;
  return out;
}

// RFC 3986 percent-encoding as SigV4 wants it: every byte but letters, digits and -._~, and '/'
// too unless it separates a path's segments.
export function uriEncode(text: string, keepSlash: boolean): string {
  let out = "";
  for (const b of new TextEncoder().encode(text)) {
    const kept =
      (b >= 65 && b <= 90) ||
      (b >= 97 && b <= 122) ||
      (b >= 48 && b <= 57) ||
      b === 45 ||
      b === 46 ||
      b === 95 ||
      b === 126 ||
      (keepSlash && b === 47);
    if (kept) out += String.fromCharCode(b as u16);
    else
      out +=
        "%" +
        HEX[(b >> 4) as usize]!.toUpperCase() +
        HEX[(b & 15) as usize]!.toUpperCase();
  }
  return out;
}

// "20130524T000000Z", the form SigV4 dates take.
function amzDateOf(date: Ref<Date>): string {
  const iso = date.toISOString();
  return (
    iso.slice(0, 4) +
    iso.slice(5, 7) +
    iso.slice(8, 13) +
    iso.slice(14, 16) +
    iso.slice(17, 19) +
    "Z"
  );
}

// A query string's pairs, already encoded as sent, sorted by name as a canonical request holds them.
function canonicalQuery(search: string): string {
  if (search.length === 0) return "";
  let pairs: [string, string][] = [];
  for (const part of search.split("&")) {
    if (part.length === 0) continue;
    const eq = part.indexOf("=");
    const name = eq < 0 ? part : part.slice(0, eq);
    const value = eq < 0 ? "" : part.slice(eq + 1);
    pairs.push([name, value]);
  }
  pairs.sort((a, b) =>
    a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0,
  );
  return pairs.map((p) => p[0] + "=" + p[1]).join("&");
}

function signingKey(
  secret: string,
  day: string,
  region: string,
  service: string,
): u8[] {
  const k1 = hmac("sha256", "AWS4" + secret, day);
  const k2 = hmac("sha256", k1, region);
  const k3 = hmac("sha256", k2, service);
  return hmac("sha256", k3, "aws4_request");
}

// The SigV4 signature of a request, its URL already encoded as sent.
function signature(
  input: Ref<SignInput>,
): [string, string, string] throws TypeError {
  const service = input.service ?? "s3";
  const url = new URL(input.url);
  const amzDate = amzDateOf(input.date);
  const day = amzDate.slice(0, 8);
  let all: [string, string][] = [["host", url.host]];
  for (const [n, v] of Object.entries(input.headers))
    all.push([n.toLowerCase(), v.trim()]);
  all.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  const signed = all.map((h) => h[0]).join(";");
  const canonical = [
    input.method,
    url.pathname,
    canonicalQuery(url.search.length > 0 ? url.search.slice(1) : ""),
    all.map((h) => h[0] + ":" + h[1] + "\n").join(""),
    signed,
    input.payloadHash,
  ].join("\n");
  const scope = day + "/" + input.region + "/" + service + "/aws4_request";
  const toSign =
    "AWS4-HMAC-SHA256\n" +
    amzDate +
    "\n" +
    scope +
    "\n" +
    hash("sha256", canonical, "hex");
  return [
    hex(
      hmac(
        "sha256",
        signingKey(input.secretAccessKey, day, input.region, service),
        toSign,
      ),
    ),
    signed,
    scope,
  ];
}

// Signs a request with SigV4 in an Authorization header, as every S3Client request is.
export function signRequest(input: SignInput): Signed throws TypeError {
  const amzDate = amzDateOf(input.date);
  const [sig, signed, scope] = signature(input);
  return {
    authorization:
      "AWS4-HMAC-SHA256 Credential=" +
      input.accessKeyId +
      "/" +
      scope +
      ", SignedHeaders=" +
      signed +
      ", Signature=" +
      sig,
    amzDate: amzDate,
    signature: sig,
  };
}

// A URL drops these path segments, taking the one before ".." with it.
function hasDotSegment(path: string): boolean {
  return path.split("/").some((s) => s === "." || s === "..");
}

// Where an object is, or its bucket when the key is null. Every request and presigned URL is made
// from this, so a key or bucket that would reach anything else is refused here.
function objectUrl(
  c: Ref<Config>,
  key: string | null,
): string throws TypeError {
  if (key !== null && key.length === 0)
    throw new TypeError(
      "an S3 key can't be empty: the request would act on the bucket itself",
    );
  if (key !== null && hasDotSegment(key))
    throw new TypeError(
      "an S3 key can't have a '.' or '..' path segment, which would reach another object: " +
        key,
    );
  const bucket = uriEncode(c.bucket, false);
  if (hasDotSegment(c.bucket) || (c.virtualHostedStyle && bucket !== c.bucket))
    throw new TypeError("not a valid S3 bucket name: " + c.bucket);
  let base = c.endpoint;
  let path = key !== null ? "/" + uriEncode(key, true) : "";
  if (c.virtualHostedStyle) {
    const host = c.endpoint.indexOf("://") + 3;
    base = c.endpoint.slice(0, host) + bucket + "." + c.endpoint.slice(host);
    if (key === null) path = "/";
  } else path = "/" + bucket + path;
  const url = base + path;
  // An endpoint with a query or fragment would take the path into it.
  if (!new URL(url).pathname.endsWith(path))
    throw new TypeError("not a valid S3 endpoint: " + c.endpoint);
  return url;
}

function presigned(
  c: Ref<Config>,
  key: string,
  options: Ref<PresignOptions>,
): string throws TypeError {
  if (c.bucket.length === 0)
    throw new TypeError(
      "S3Client needs a bucket: pass { bucket } or set S3_BUCKET",
    );
  const expires = options.expiresIn ?? 86400;
  if (expires < 1 || expires > 604800)
    throw new TypeError(
      "a presigned URL expires in 1 to 604800 seconds, not " + String(expires),
    );
  const date = options.date !== undefined ? options.date.clone() : new Date();
  const amzDate = amzDateOf(date);
  const scope = amzDate.slice(0, 8) + "/" + c.region + "/s3/aws4_request";
  let query =
    "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=" +
    uriEncode(c.accessKeyId + "/" + scope, false) +
    "&X-Amz-Date=" +
    amzDate +
    "&X-Amz-Expires=" +
    String(expires);
  if (c.sessionToken.length > 0)
    query += "&X-Amz-Security-Token=" + uriEncode(c.sessionToken, false);
  query += "&X-Amz-SignedHeaders=host";
  const url = objectUrl(c, key) + "?" + query;
  const input: SignInput = {
    method: options.method ?? "GET",
    url: url,
    headers: {},
    payloadHash: "UNSIGNED-PAYLOAD",
    accessKeyId: c.accessKeyId,
    secretAccessKey: c.secretAccessKey,
    region: c.region,
    date: date,
  };
  const [sig, _signed, _scope] = signature(input);
  return url + "&X-Amz-Signature=" + sig;
}

// The text between the first <tag> and its </tag> from at, entities decoded, and where it ends.
function tagged(xml: string, tag: string, at: i64): [string, i64] | null {
  const open = xml.indexOf("<" + tag + ">", at);
  if (open < 0) return null;
  const start = open + (tag.length as i64) + 2;
  const close = xml.indexOf("</" + tag + ">", start);
  if (close < 0) return null;
  const text = xml
    .slice(start, close)
    .replaceAll("&quot;", '"')
    .replaceAll("&apos;", "'")
    .replaceAll("&lt;", "<")
    .replaceAll("&gt;", ">")
    .replaceAll("&amp;", "&");
  return [text, close + (tag.length as i64) + 3];
}

function textOf(xml: string, tag: string): string {
  const found = tagged(xml, tag, 0);
  return found !== null ? found[0] : "";
}

function xmlEscape(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

async function send(
  c: Ref<Config>,
  method: S3Method | "POST",
  key: string | null,
  query: string,
  body: u8[],
  type: string,
): Promise<Response> throws S3Error | IoError | AbortError | TypeError {
  if (c.bucket.length === 0)
    throw new TypeError(
      "S3Client needs a bucket: pass { bucket } or set S3_BUCKET",
    );
  const url = objectUrl(c, key) + (query.length > 0 ? "?" + query : "");
  const payload =
    body.length > 0 ? hash("sha256", body.clone(), "hex") : EMPTY_SHA256;
  const date = new Date();
  let headers: Record<string, string> = {
    "x-amz-content-sha256": payload,
    "x-amz-date": amzDateOf(date),
  };
  if (c.sessionToken.length > 0)
    headers["x-amz-security-token"] = c.sessionToken;
  if (type.length > 0) headers["content-type"] = type;
  const signed = signRequest({
    method: method,
    url: url,
    headers: headers.clone(),
    payloadHash: payload,
    accessKeyId: c.accessKeyId,
    secretAccessKey: c.secretAccessKey,
    region: c.region,
    date: date,
  });
  let sent = new Headers();
  for (const [n, v] of Object.entries(headers)) sent.set(n, v);
  sent.set("authorization", signed.authorization);
  const res = await fetch(
    url,
    method === "PUT" || method === "POST"
      ? { method: method, headers: sent, body: body, redirect: "manual" }
      : { method: method, headers: sent, redirect: "manual" },
  );
  if (res.status >= 200 && res.status < 300) return res;
  const status = res.status;
  let xml = "";
  if (method !== "HEAD") xml = await res.text();
  const code = textOf(xml, "Code");
  const message = textOf(xml, "Message");
  throw new S3Error(
    code.length > 0
      ? code
      : status === 404
        ? "NoSuchKey"
        : "HTTP" + String(status),
    message.length > 0
      ? message
      : "S3 answered " +
          method +
          " " +
          (key ?? c.bucket) +
          " with status " +
          String(status),
    status,
  );
}

const DEFAULT_PART_SIZE: i64 = 5242880;
const MAX_PART_SIZE: i64 = 5368709120;
const MAX_PARTS: i64 = 10000;
const DEFAULT_CONCURRENCY: i64 = 4;
const MAX_CONCURRENCY: i64 = 64;
const DEFAULT_RETRIES: i64 = 3;
const RETRY_BASE_MS: i64 = 50;
const RETRY_MAX_MS: i64 = 2000;

type UploadFailure = S3Error | IoError | AbortError | TypeError;

type WriteConfig = {
  partSize: i64;
  concurrency: i64;
  retries: i64;
};

type PartTask = {
  partNumber: i64;
  body: u8[];
};

type CompletedPart = {
  partNumber: i64;
  eTag: string;
};

type MultipartState = {
  stopped: Atomic<boolean>;
  parts: Lock<CompletedPart[]>;
  error: Lock<UploadFailure[]>;
  totalBytes: Atomic<i64>;
};

function parseWriteConfig(options: Ref<WriteOptions>): WriteConfig throws TypeError {
  const partSize = options.partSize ?? DEFAULT_PART_SIZE;
  if (partSize < 1 || partSize > MAX_PART_SIZE)
    throw new TypeError(
      "S3 partSize must be between 1 and " +
        String(MAX_PART_SIZE) +
        " bytes, not " +
        String(partSize),
    );
  const concurrency =
    options.queueSize ?? options.concurrency ?? DEFAULT_CONCURRENCY;
  if (concurrency < 1 || concurrency > MAX_CONCURRENCY)
    throw new TypeError(
      "S3 multipart concurrency must be between 1 and " +
        String(MAX_CONCURRENCY) +
        ", not " +
        String(concurrency),
    );
  const retries = options.retries ?? DEFAULT_RETRIES;
  if (retries < 0)
    throw new TypeError(
      "S3 retries must be 0 or greater, not " + String(retries),
    );
  return {
    partSize: partSize,
    concurrency: concurrency,
    retries: retries,
  };
}

function isRetryableUploadError(err: Ref<UploadFailure>): boolean {
  if (err instanceof IoError) return true;
  if (err instanceof S3Error) {
    if (err.status >= 500 || err.status === 429 || err.status === 408)
      return true;
    return (
      err.code === "SlowDown" ||
      err.code === "RequestTimeout" ||
      err.code === "InternalError" ||
      err.code === "ServiceUnavailable"
    );
  }
  return false;
}

function retryDelayMs(attempt: i64): i64 {
  const shift = attempt < 10 ? attempt : 10;
  const delay = RETRY_BASE_MS << shift;
  return delay < RETRY_MAX_MS ? delay : RETRY_MAX_MS;
}

function recordFailure(
  state: Ref<shared<MultipartState>>,
  stop: Ref<Channel<boolean>>,
  err: UploadFailure,
): void {
  if (!state.stopped.exchange(true)) {
    state.error.update((es) => {
      es.push(err);
    });
    stop.close();
  }
}

async function sendPart(ch: Channel<PartTask>, task: PartTask): Promise<boolean> {
  await ch.send(task);
  return true;
}

async function waitStop(stop: Channel<boolean>): Promise<boolean> {
  await stop.receive();
  return false;
}

async function receivePart(ch: Channel<PartTask>): Promise<PartTask | null> {
  return await ch.receive();
}

async function waitStopNull(stop: Channel<boolean>): Promise<PartTask | null> {
  await stop.receive();
  return null;
}

async function enqueuePart(
  ch: Ref<Channel<PartTask>>,
  stop: Ref<Channel<boolean>>,
  task: PartTask,
): Promise<boolean> {
  if (stop.isClosed) return false;
  return await Promise.race([
    sendPart(ch.clone(), task),
    waitStop(stop.clone()),
  ]);
}

async function initiateMultipart(
  c: Ref<Config>,
  key: string,
  type: string,
): Promise<string> throws UploadFailure {
  const empty: u8[] = [];
  const res = await send(c, "POST", key, "uploads", empty, type);
  const xml = await res.text();
  const uploadId = textOf(xml, "UploadId");
  if (uploadId.length === 0)
    throw new S3Error(
      "MalformedXML",
      "S3 InitiateMultipartUpload response did not contain an UploadId",
      res.status,
    );
  return uploadId;
}

async function uploadPartWithRetry(
  c: Ref<Config>,
  key: string,
  uploadId: string,
  partNumber: i64,
  body: u8[],
  retries: i64,
  state: Ref<shared<MultipartState>>,
): Promise<string> throws UploadFailure {
  const query =
    "partNumber=" +
    String(partNumber) +
    "&uploadId=" +
    uriEncode(uploadId, false);
  let attempt: i64 = 0;
  for (;;) {
    try {
      const res = await send(c, "PUT", key, query, body.clone(), "");
      const etag = res.headers.get("etag") ?? "";
      if (etag.length === 0)
        throw new S3Error(
          "MissingETag",
          "S3 UploadPart " +
            String(partNumber) +
            " response did not include an ETag header",
          res.status,
        );
      return etag;
    } catch (e) {
      if (
        attempt >= retries ||
        state.stopped.load() ||
        !isRetryableUploadError(e)
      )
        throw e;
      await sleep(retryDelayMs(attempt));
      if (state.stopped.load()) throw e;
      attempt += 1;
    }
  }
}

async function completeMultipart(
  c: Ref<Config>,
  key: string,
  uploadId: string,
  parts: CompletedPart[],
): Promise<void> throws UploadFailure {
  let sorted = parts;
  sorted.sort((a, b) =>
    a.partNumber < b.partNumber ? -1 : a.partNumber > b.partNumber ? 1 : 0,
  );
  let xml = "<CompleteMultipartUpload>";
  for (const part of sorted) {
    xml +=
      "<Part><PartNumber>" +
      String(part.partNumber) +
      "</PartNumber><ETag>" +
      xmlEscape(part.eTag) +
      "</ETag></Part>";
  }
  xml += "</CompleteMultipartUpload>";
  const query = "uploadId=" + uriEncode(uploadId, false);
  const res = await send(
    c,
    "POST",
    key,
    query,
    new TextEncoder().encode(xml),
    "application/xml",
  );
  const reply = await res.text();
  const errCode = textOf(reply, "Code");
  if (
    errCode.length > 0 &&
    textOf(reply, "ETag").length === 0 &&
    textOf(reply, "Location").length === 0
  ) {
    const errMsg = textOf(reply, "Message");
    throw new S3Error(
      errCode,
      errMsg.length > 0 ? errMsg : "S3 CompleteMultipartUpload failed: " + errCode,
      res.status,
    );
  }
}

async function abortMultipart(
  c: Ref<Config>,
  key: string,
  uploadId: string,
): Promise<void> {
  try {
    const empty: u8[] = [];
    await send(
      c,
      "DELETE",
      key,
      "uploadId=" + uriEncode(uploadId, false),
      empty,
      "",
    );
  } catch (_e) {}
}

async function partWorker(
  c: Config,
  key: string,
  uploadId: string,
  retries: i64,
  ch: Channel<PartTask>,
  stop: Channel<boolean>,
  state: shared<MultipartState>,
): Promise<void> {
  for (;;) {
    if (state.stopped.load()) break;
    const task = await Promise.race([
      receivePart(ch.clone()),
      waitStopNull(stop.clone()),
    ]);
    if (task === null) break;
    if (state.stopped.load()) break;
    const partNumber = task.partNumber;
    try {
      const etag = await uploadPartWithRetry(
        c,
        key,
        uploadId,
        partNumber,
        task.body,
        retries,
        state,
      );
      state.parts.update((ps) => {
        ps.push({ partNumber: partNumber, eTag: etag });
      });
    } catch (e) {
      recordFailure(state, stop, e);
      break;
    }
  }
}

async function finishMultipart(
  c: Ref<Config>,
  key: string,
  uploadId: string,
  cfg: Ref<WriteConfig>,
  ch: Channel<PartTask>,
  stop: Channel<boolean>,
  state: shared<MultipartState>,
  producer: Promise<void>,
): Promise<i64> throws UploadFailure {
  let tasks: Promise<void>[] = [producer];
  for (let w: i64 = 0; w < cfg.concurrency; w++) {
    tasks.push(
      partWorker(
        c.clone(),
        key.clone(),
        uploadId.clone(),
        cfg.retries,
        ch.clone(),
        stop.clone(),
        state.clone(),
      ),
    );
  }
  await Promise.all(tasks);
  const failed = state.error.update((es) => es.pop());
  if (failed !== undefined && failed !== null) {
    await abortMultipart(c, key, uploadId);
    throw failed;
  }
  const completed = state.parts.update((ps): CompletedPart[] => {
    let out: CompletedPart[] = [];
    for (const p of ps) out.push(p.clone());
    return out;
  });
  try {
    await completeMultipart(c, key, uploadId, completed);
  } catch (e) {
    await abortMultipart(c, key, uploadId);
    throw e;
  }
  return state.totalBytes.load();
}

function newMultipartState(): shared<MultipartState> {
  return shared<MultipartState>({
    stopped: new Atomic<boolean>(false),
    parts: new Lock<CompletedPart[]>([]),
    error: new Lock<UploadFailure[]>([]),
    totalBytes: new Atomic<i64>(0),
  });
}

function checkPartLimit(size: i64, partSize: i64): void throws TypeError {
  const parts = (size + partSize - 1) / partSize;
  if (parts > MAX_PARTS)
    throw new TypeError(
      "S3 multipart upload exceeds the 10000 part limit; increase partSize",
    );
}

async function produceFromBytes(
  bytes: u8[],
  partSize: i64,
  ch: Channel<PartTask>,
  stop: Channel<boolean>,
  state: shared<MultipartState>,
): Promise<void> {
  try {
    const total = bytes.length as i64;
    let offset: i64 = 0;
    let partNumber: i64 = 1;
    while (offset < total && !state.stopped.load()) {
      const end = offset + partSize < total ? offset + partSize : total;
      const chunk = bytes.slice(offset, end);
      state.totalBytes.add(chunk.length as i64);
      const sent = await enqueuePart(ch, stop, {
        partNumber: partNumber,
        body: chunk,
      });
      if (!sent) break;
      offset = end;
      partNumber += 1;
    }
  } finally {
    ch.close();
  }
}

async function writeBytes(
  c: Ref<Config>,
  key: string,
  bytes: u8[],
  type: string,
  cfg: Ref<WriteConfig>,
): Promise<i64> throws UploadFailure {
  const total = bytes.length as i64;
  if (total <= cfg.partSize) {
    await send(c, "PUT", key, "", bytes, type);
    return total;
  }
  checkPartLimit(total, cfg.partSize);
  const uploadId = await initiateMultipart(c, key, type);
  const ch = new Channel<PartTask>(1);
  const stop = new Channel<boolean>(1);
  const state = newMultipartState();
  const producer = produceFromBytes(
    bytes,
    cfg.partSize,
    ch.clone(),
    stop.clone(),
    state.clone(),
  );
  return await finishMultipart(c, key, uploadId, cfg, ch, stop, state, producer);
}

async function produceFromBlob(
  blob: Blob,
  partSize: i64,
  ch: Channel<PartTask>,
  stop: Channel<boolean>,
  state: shared<MultipartState>,
): Promise<void> {
  try {
    const total = blob.size;
    let offset: i64 = 0;
    let partNumber: i64 = 1;
    while (offset < total && !state.stopped.load()) {
      const end = offset + partSize < total ? offset + partSize : total;
      const slice = blob.slice(offset, end);
      const chunk = await slice.bytes();
      state.totalBytes.add(chunk.length as i64);
      const sent = await enqueuePart(ch, stop, {
        partNumber: partNumber,
        body: chunk,
      });
      if (!sent) break;
      offset = end;
      partNumber += 1;
    }
  } finally {
    ch.close();
  }
}

async function writeBlob(
  c: Ref<Config>,
  key: string,
  blob: Blob,
  type: string,
  cfg: Ref<WriteConfig>,
): Promise<i64> throws UploadFailure {
  const total = blob.size;
  if (total <= cfg.partSize) {
    const body = await blob.bytes();
    const n = body.length as i64;
    await send(c, "PUT", key, "", body, type);
    return n;
  }
  checkPartLimit(total, cfg.partSize);
  const uploadId = await initiateMultipart(c, key, type);
  const ch = new Channel<PartTask>(1);
  const stop = new Channel<boolean>(1);
  const state = newMultipartState();
  const producer = produceFromBlob(
    blob,
    cfg.partSize,
    ch.clone(),
    stop.clone(),
    state.clone(),
  );
  return await finishMultipart(c, key, uploadId, cfg, ch, stop, state, producer);
}

function readChunk(fd: i64, maxBytes: i64): u8[] throws IoError {
  if (maxBytes <= 0) return [];
  let buf: u8[] = new Array(maxBytes as usize).fill(0 as u8);
  let filled: i64 = 0;
  while (filled < maxBytes) {
    const got = readSync(fd, buf, filled, maxBytes - filled, null);
    if (got <= 0) break;
    filled += got;
  }
  if (filled === 0) return [];
  if (filled < maxBytes) return buf.slice(0, filled);
  return buf;
}

async function closeFdQuietly(fd: i64): Promise<void> {
  try {
    await spawnBlocking(() => {
      closeSync(fd);
    });
  } catch (_c) {}
}

async function produceFromFd(
  fd: i64,
  partSize: i64,
  ch: Channel<PartTask>,
  stop: Channel<boolean>,
  state: shared<MultipartState>,
): Promise<void> {
  try {
    let partNumber: i64 = 1;
    while (!state.stopped.load()) {
      const chunk = await spawnBlocking(() => readChunk(fd, partSize));
      if (chunk.length === 0) break;
      if (partNumber > MAX_PARTS) {
        recordFailure(
          state,
          stop,
          new TypeError(
            "S3 multipart upload exceeds the 10000 part limit; increase partSize",
          ),
        );
        break;
      }
      state.totalBytes.add(chunk.length as i64);
      const sent = await enqueuePart(ch, stop, {
        partNumber: partNumber,
        body: chunk,
      });
      if (!sent) break;
      partNumber += 1;
    }
  } catch (e) {
    recordFailure(state, stop, e);
  }
  ch.close();
  await closeFdQuietly(fd);
}

async function writeFromFilePath(
  c: Ref<Config>,
  key: string,
  path: string,
  type: string,
  cfg: Ref<WriteConfig>,
): Promise<i64> throws UploadFailure {
  const pathCopy = path.clone();
  const fd = await spawnBlocking(() => openSync(pathCopy, "r"));
  let size: i64 = 0;
  try {
    size = await spawnBlocking(() => fstatSync(fd).size);
  } catch (e) {
    await closeFdQuietly(fd);
    throw e;
  }
  if (size <= cfg.partSize) {
    let body: u8[] = [];
    try {
      body = await spawnBlocking(() => readChunk(fd, size));
    } catch (e) {
      await closeFdQuietly(fd);
      throw e;
    }
    await closeFdQuietly(fd);
    const n = body.length as i64;
    await send(c, "PUT", key, "", body, type);
    return n;
  }
  try {
    checkPartLimit(size, cfg.partSize);
  } catch (e) {
    await closeFdQuietly(fd);
    throw e;
  }
  let uploadId = "";
  try {
    uploadId = await initiateMultipart(c, key, type);
  } catch (e) {
    await closeFdQuietly(fd);
    throw e;
  }
  const ch = new Channel<PartTask>(1);
  const stop = new Channel<boolean>(1);
  const state = newMultipartState();
  const producer = produceFromFd(
    fd,
    cfg.partSize,
    ch.clone(),
    stop.clone(),
    state.clone(),
  );
  return await finishMultipart(c, key, uploadId, cfg, ch, stop, state, producer);
}

function appendBytes(dst: Mut<u8[]>, src: Ref<u8[]>): void {
  for (const b of src) dst.push(b);
}

function streamErrorToFailure(e: Error | TypeError): UploadFailure {
  if (e instanceof TypeError) return e;
  return new IoError(e.message);
}

async function produceFromStream(
  reader: ReadableStreamDefaultReader<u8[]>,
  initialPending: u8[],
  partSize: i64,
  ch: Channel<PartTask>,
  stop: Channel<boolean>,
  state: shared<MultipartState>,
): Promise<void> {
  let pending = initialPending;
  let partNumber: i64 = 1;
  let r = reader;
  try {
    for (;;) {
      while ((pending.length as i64) >= partSize && !state.stopped.load()) {
        if (partNumber > MAX_PARTS) {
          recordFailure(
            state,
            stop,
            new TypeError(
              "S3 multipart upload exceeds the 10000 part limit; increase partSize",
            ),
          );
          break;
        }
        const chunk = pending.slice(0, partSize);
        pending = pending.slice(partSize);
        state.totalBytes.add(chunk.length as i64);
        const sent = await enqueuePart(ch, stop, {
          partNumber: partNumber,
          body: chunk,
        });
        if (!sent) break;
        partNumber += 1;
      }
      if (state.stopped.load()) break;
      const next = await r.read();
      if (next.done) break;
      if (next.value.length > 0) appendBytes(pending, next.value);
    }
    if (!state.stopped.load() && pending.length > 0) {
      if (partNumber > MAX_PARTS) {
        recordFailure(
          state,
          stop,
          new TypeError(
            "S3 multipart upload exceeds the 10000 part limit; increase partSize",
          ),
        );
      } else {
        state.totalBytes.add(pending.length as i64);
        await enqueuePart(ch, stop, {
          partNumber: partNumber,
          body: pending,
        });
      }
    }
  } catch (e) {
    recordFailure(state, stop, streamErrorToFailure(e));
  }
  if (state.stopped.load()) {
    try {
      await r.cancel("S3 multipart upload aborted");
    } catch (_c) {}
  }
  r.releaseLock();
  ch.close();
}

async function writeStream(
  c: Ref<Config>,
  key: string,
  stream: ReadableStream<u8[]>,
  type: string,
  cfg: Ref<WriteConfig>,
): Promise<i64> throws UploadFailure {
  let reader = stream.getReader();
  let pending: u8[] = [];
  let ended = false;
  try {
    while ((pending.length as i64) <= cfg.partSize) {
      const next = await reader.read();
      if (next.done) {
        ended = true;
        break;
      }
      if (next.value.length > 0) appendBytes(pending, next.value);
    }
  } catch (e) {
    try {
      await reader.cancel("S3 upload failed while reading stream");
    } catch (_c) {}
    reader.releaseLock();
    throw streamErrorToFailure(e);
  }
  if (ended) {
    reader.releaseLock();
    const n = pending.length as i64;
    await send(c, "PUT", key, "", pending, type);
    return n;
  }
  let uploadId = "";
  try {
    uploadId = await initiateMultipart(c, key, type);
  } catch (e) {
    try {
      await reader.cancel("S3 multipart initiation failed");
    } catch (_c) {}
    reader.releaseLock();
    throw e;
  }
  const ch = new Channel<PartTask>(1);
  const stop = new Channel<boolean>(1);
  const state = newMultipartState();
  const producer = produceFromStream(
    reader,
    pending,
    cfg.partSize,
    ch.clone(),
    stop.clone(),
    state.clone(),
  );
  return await finishMultipart(c, key, uploadId, cfg, ch, stop, state, producer);
}

async function writeData(
  c: Ref<Config>,
  key: string,
  data: S3WriteData,
  options: Ref<WriteOptions>,
): Promise<i64> throws UploadFailure {
  const cfg = parseWriteConfig(options);
  if (c.bucket.length === 0)
    throw new TypeError(
      "S3Client needs a bucket: pass { bucket } or set S3_BUCKET",
    );
  // Validate key, bucket, and endpoint before reading any file or stream.
  objectUrl(c, key);
  if (typeof data === "string") {
    return await writeBytes(
      c,
      key,
      new TextEncoder().encode(data),
      options.type ?? "",
      cfg,
    );
  }
  if (data instanceof Blob) {
    const type = options.type ?? data.type;
    return await writeBlob(c, key, data, type, cfg);
  }
  if (data instanceof File) {
    const type = options.type ?? data.type;
    const bytes = await data.bytes();
    return await writeBytes(c, key, bytes, type, cfg);
  }
  if (data instanceof BunFile) {
    const path = data.name;
    if (path !== null)
      return await writeFromFilePath(c, key, path, options.type ?? "", cfg);
    const bytes = await data.bytes();
    return await writeBytes(c, key, bytes, options.type ?? "", cfg);
  }
  if (data instanceof ReadableStream) {
    return await writeStream(c, key, data, options.type ?? "", cfg);
  }
  return await writeBytes(c, key, data, options.type ?? "", cfg);
}

// An object in a bucket, by its key; nothing is fetched until it is read.
export class S3File {
  config: Config;
  key: string;
  constructor(config: Config, key: string) {
    this.config = config;
    this.key = key;
  }
  async bytes(
    this: Ref<this>,
  ): Promise<u8[]> throws S3Error | IoError | AbortError | TypeError {
    const res = await send(this.config, "GET", this.key, "", [], "");
    return await res.bytes();
  }
  async text(
    this: Ref<this>,
  ): Promise<string> throws S3Error | IoError | AbortError | TypeError {
    const res = await send(this.config, "GET", this.key, "", [], "");
    return await res.text();
  }
  async exists(
    this: Ref<this>,
  ): Promise<boolean> throws S3Error | IoError | AbortError | TypeError {
    try {
      await send(this.config, "HEAD", this.key, "", [], "");
      return true;
    } catch (e) {
      if (e instanceof S3Error && e.status === 404) return false;
      throw e;
    }
  }
  async write(
    this: Ref<this>,
    data: S3WriteData,
    options: WriteOptions = {},
  ): Promise<i64> throws S3Error | IoError | AbortError | TypeError {
    return await writeData(this.config, this.key, data, options);
  }
  async writeFile(
    this: Ref<this>,
    path: string,
    options: WriteOptions = {},
  ): Promise<i64> throws S3Error | IoError | AbortError | TypeError {
    const cfg = parseWriteConfig(options);
    if (this.config.bucket.length === 0)
      throw new TypeError(
        "S3Client needs a bucket: pass { bucket } or set S3_BUCKET",
      );
    objectUrl(this.config, this.key);
    return await writeFromFilePath(
      this.config,
      this.key,
      path,
      options.type ?? "",
      cfg,
    );
  }
  async delete(
    this: Ref<this>,
  ): Promise<void> throws S3Error | IoError | AbortError | TypeError {
    await send(this.config, "DELETE", this.key, "", [], "");
  }
  presign(
    this: Ref<this>,
    options: PresignOptions = {},
  ): string throws TypeError {
    return presigned(this.config, this.key, options);
  }
}

// An S3-compatible bucket, as Bun's S3Client reaches one: AWS, R2, MinIO and others.
export class S3Client {
  config: Config;
  constructor(options: S3Options = {}) {
    this.config = configOf(options);
  }
  file(this: Ref<this>, key: string): S3File {
    return new S3File(this.config.clone(), key);
  }
  async write(
    this: Ref<this>,
    key: string,
    data: S3WriteData,
    options: WriteOptions = {},
  ): Promise<i64> throws S3Error | IoError | AbortError | TypeError {
    const f = this.file(key);
    return await f.write(data, options);
  }
  async writeFile(
    this: Ref<this>,
    key: string,
    path: string,
    options: WriteOptions = {},
  ): Promise<i64> throws S3Error | IoError | AbortError | TypeError {
    const f = this.file(key);
    return await f.writeFile(path, options);
  }
  async delete(
    this: Ref<this>,
    key: string,
  ): Promise<void> throws S3Error | IoError | AbortError | TypeError {
    await send(this.config, "DELETE", key, "", [], "");
  }
  async exists(
    this: Ref<this>,
    key: string,
  ): Promise<boolean> throws S3Error | IoError | AbortError | TypeError {
    const f = this.file(key);
    return await f.exists();
  }
  presign(
    this: Ref<this>,
    key: string,
    options: PresignOptions = {},
  ): string throws TypeError {
    return presigned(this.config, key, options);
  }
  // One page of the bucket's keys, in key order, as ListObjectsV2 gives them.
  async list(
    this: Ref<this>,
    options: ListOptions = {},
  ): Promise<S3ListResult> throws S3Error | IoError | AbortError | TypeError {
    let query = "list-type=2";
    if (options.continuationToken !== undefined)
      query +=
        "&continuation-token=" + uriEncode(options.continuationToken, false);
    if (options.delimiter !== undefined)
      query += "&delimiter=" + uriEncode(options.delimiter, false);
    if (options.maxKeys !== undefined)
      query += "&max-keys=" + String(options.maxKeys);
    if (options.prefix !== undefined)
      query += "&prefix=" + uriEncode(options.prefix, false);
    if (options.startAfter !== undefined)
      query += "&start-after=" + uriEncode(options.startAfter, false);
    const res = await send(this.config, "GET", null, query, [], "");
    const xml = await res.text();
    let contents: S3ListObject[] = [];
    let at: i64 = 0;
    for (;;) {
      const item = tagged(xml, "Contents", at);
      if (item === null) break;
      at = item[1];
      const size = Number.parseInt(textOf(item[0], "Size"));
      contents.push({
        key: textOf(item[0], "Key"),
        size: size ?? 0,
        lastModified: textOf(item[0], "LastModified"),
        eTag: textOf(item[0], "ETag"),
      });
    }
    let prefixes: string[] = [];
    at = 0;
    for (;;) {
      const item = tagged(xml, "CommonPrefixes", at);
      if (item === null) break;
      at = item[1];
      prefixes.push(textOf(item[0], "Prefix"));
    }
    const token = tagged(xml, "NextContinuationToken", 0);
    const count =
      Number.parseInt(textOf(xml, "KeyCount")) ?? (contents.length as i64);
    return {
      contents: contents,
      commonPrefixes: prefixes,
      isTruncated: textOf(xml, "IsTruncated") === "true",
      keyCount: count,
      nextContinuationToken: token !== null ? token[0] : null,
    };
  }
}
