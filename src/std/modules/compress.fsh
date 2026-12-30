declare function fsh_rt_zlib_open(bits: i64, level: i64): i64;
declare function fsh_rt_zlib_push(
  stream: i64,
  data: Ptr<u8>,
  length: i64,
  finish: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_zlib_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_zlib_close(stream: i64): void;
declare function fsh_rt_brotli_open(quality: i64): i64;
declare function fsh_rt_brotli_push(
  stream: i64,
  data: Ptr<u8>,
  length: i64,
  finish: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_brotli_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_brotli_close(stream: i64): void;
declare function fsh_rt_zstd_open(level: i64): i64;
declare function fsh_rt_zstd_push(
  stream: i64,
  data: Ptr<u8>,
  length: i64,
  finish: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_zstd_take(run: Ptr<u8>, out: MutPtr<u8>): void;
declare function fsh_rt_zstd_close(stream: i64): void;
declare function fsh_rt_zstd_ready(): i64;

// threshold is the fewest bytes a body that isn't streamed needs to be compressed; a streamed
// body's size isn't known, so it always is.
export type CompressOptions = { threshold?: i64 };

function negotiateOffered(accept: string, allowZstd: boolean): string {
  const offered = allowZstd
    ? ["br", "gzip", "deflate", "zstd"]
    : ["br", "gzip", "deflate"];
  let named: f64[] = allowZstd ? [-1.0, -1.0, -1.0, -1.0] : [-1.0, -1.0, -1.0];
  let any: f64 = -1.0;
  for (const part of accept.split(",")) {
    const fields = part.split(";");
    const name = fields[0].trim().toLowerCase();
    let q: f64 = 1.0;
    for (let i: usize = 1; i < fields.length; i++) {
      const field = fields[i].trim().toLowerCase();
      if (field.startsWith("q=")) q = parseFloat(field.slice(2)) ?? 0.0;
    }
    if (name === "*") any = q;
    for (let i: usize = 0; i < offered.length; i++)
      if (offered[i] === name) named[i] = q;
  }
  let best = "";
  let top: f64 = 0.0;
  for (let i: usize = 0; i < offered.length; i++) {
    const q = named[i] < 0.0 ? any : named[i];
    if (q > top) {
      top = q;
      best = offered[i];
    }
  }
  return best;
}

// The coding an Accept-Encoding value prefers of br, gzip, deflate and zstd, or "" for none of
// them: the highest q above 0, a tie going to the first of those, and * giving its q to any not
// named.
export function negotiate(accept: string): string {
  return negotiateOffered(accept, true);
}

// A type whose bodies come compressed already: images but SVG, audio, video, archives, web fonts
// and PDF.
function packedType(type: string): boolean {
  const t = type.split(";")[0].trim().toLowerCase();
  if (t.startsWith("image/")) return t !== "image/svg+xml";
  if (t.startsWith("audio/") || t.startsWith("video/")) return true;
  switch (t) {
    case "application/zip":
    case "application/gzip":
    case "application/x-gzip":
    case "application/x-bzip2":
    case "application/x-xz":
    case "application/x-7z-compressed":
    case "application/vnd.rar":
    case "application/zstd":
    case "application/pdf":
    case "font/woff":
    case "font/woff2":
      return true;
  }
  return false;
}

// Whether a response may be coded at all, whatever the request accepts.
function codable(res: Ref<Response>): boolean {
  if (res.status < 200 || res.status === 204 || res.status === 304)
    return false;
  if (res.headers.has("content-encoding")) return false;
  const cache = res.headers.get("cache-control");
  if (cache !== null && cache.toLowerCase().includes("no-transform"))
    return false;
  const type = res.headers.get("content-type");
  return type === null || !packedType(type);
}

// Whether a Vary value already names Accept-Encoding, or every header.
function varies(value: string): boolean {
  for (const name of value.split(",")) {
    const n = name.trim().toLowerCase();
    if (n === "accept-encoding" || n === "*") return true;
  }
  return false;
}

// An open deflate stream, brotli encoder or zstd encoder, freed when dropped, however its body
// ended.
class Coder {
  #kind: i64;
  #state: i64;

  // gzip and deflate as HTTP names them, deflate being zlib's format; zlib's default level,
  // brotli's quality 4, and zstd's default level 3, which compress fast for dynamic responses.
  constructor(coding: string) {
    this.#kind = coding === "br" ? 1 : coding === "zstd" ? 2 : 0;
    this.#state =
      coding === "br"
        ? unsafe { fsh_rt_brotli_open(4) }
        : coding === "zstd"
          ? unsafe { fsh_rt_zstd_open(3) }
          : unsafe { fsh_rt_zlib_open(coding === "gzip" ? 31 : 15, -1) };
  }

  // The coded bytes of the next chunk, flushed so they can be sent at once, or with finish of
  // the last, ending the stream.
  push(this: Ref<this>, data: Ref<u8[]>, finish: boolean): u8[] {
    if (data.length > 0) return this.feed(data, data.length as i64, finish);
    // A pointer is taken to an element, so no input is passed as one byte of length 0.
    const none: u8[] = [0 as u8];
    return this.feed(none, 0, finish);
  }

  feed(this: Ref<this>, input: Ref<u8[]>, length: i64, finish: boolean): u8[] {
    let result: i64[] = [0, 0, 0];
    const last = finish ? 1 : 0;
    const done =
      this.#kind === 1
        ? unsafe {
            fsh_rt_brotli_push(
              this.#state,
              ptrOf(input[0]),
              length,
              last,
              mutPtrOf(result[0]),
            )
          }
        : this.#kind === 2
          ? unsafe {
              fsh_rt_zstd_push(
                this.#state,
                ptrOf(input[0]),
                length,
                last,
                mutPtrOf(result[0]),
              )
            }
          : unsafe {
              fsh_rt_zlib_push(
                this.#state,
                ptrOf(input[0]),
                length,
                last,
                mutPtrOf(result[0]),
              )
            };
    let out: u8[] = new Array(result[2] === 0 ? 1 : result[2]).fill(0 as u8);
    if (this.#kind === 1) {
      unsafe {
        fsh_rt_brotli_take(done, mutPtrOf(out[0]));
      }
    } else if (this.#kind === 2) {
      unsafe {
        fsh_rt_zstd_take(done, mutPtrOf(out[0]));
      }
    } else {
      unsafe {
        fsh_rt_zlib_take(done, mutPtrOf(out[0]));
      }
    }
    if (result[2] === 0) out = [];
    assert(result[0] === 0, "compressing a response body failed");
    return out;
  }

  [Symbol.dispose](this: Mut<this>): void {
    if (this.#kind === 1) {
      unsafe {
        fsh_rt_brotli_close(this.#state);
      }
    } else if (this.#kind === 2) {
      unsafe {
        fsh_rt_zstd_close(this.#state);
      }
    } else {
      unsafe {
        fsh_rt_zlib_close(this.#state);
      }
    }
  }
}

type Coding = { coder: Coder };

// A chunk coded. The chunk is taken, so it isn't held while the client reads what it became.
function pushed(held: Ref<shared<Coding>>, chunk: u8[]): u8[] {
  return held.update((h) => h.coder.push(chunk, false));
}

// A streamed body's chunks coded as they come, each flushed so a stream of events still
// reaches the client an event at a time.
// The coder is shared because a body's generator is held in a Dyn, which can't hold a disposable
// itself.
async function* coded(
  coding: string,
  source: ReadableStream<u8[]>,
): AsyncGenerator<u8[]> {
  const held = shared<Coding>({ coder: new Coder(coding) });
  const origin = source.__origin();
  for await (const chunk of source.__values()) {
    const out = pushed(held, chunk);
    if (out.length > 0) yield out;
  }
  // The coding's own end would pass a body cut short for a whole one.
  if (__streamBroken(origin) !== null) return;
  const none: u8[] = [];
  yield held.update((h) => h.coder.push(none, true));
}

// A Router middleware compressing responses with the coding the request's Accept-Encoding
// prefers. A response already coded, marked no-transform, of a type that comes compressed, with
// no body, or with a whole body under the threshold is sent as it is. Every response it could
// code says Vary: Accept-Encoding, so a cache keeps each coding apart.
export function compress(
  options: CompressOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const threshold = options.threshold ?? 1024;
  return async (req, next) => {
    const coding =
      req.method === "HEAD"
        ? ""
        : negotiateOffered(
            req.headers.get("accept-encoding") ?? "",
            unsafe { fsh_rt_zstd_ready() } === 1,
          );
    let res = await next(req);
    if (!codable(res)) return res;
    const vary = res.headers.get("vary");
    if (vary === null) res.headers.set("vary", "Accept-Encoding");
    else if (!varies(vary)) res.headers.set("vary", vary + ", Accept-Encoding");
    if (coding === "") return res;
    if (res.__streamed()) {
      const source = res.body;
      if (source === null) return res;
      const origin = source.__origin();
      res.__setBody(ReadableStream.__made(coded(coding, source), origin));
      // A stream's ranges aren't served, as a file's are.
      res.headers.delete("accept-ranges");
    } else {
      if ((res.__bytes().length as i64) < threshold) return res;
      const coder = new Coder(coding);
      const packed = coder.push(res.__bytes(), true);
      res.__setBody(packed);
    }
    res.headers.set("content-encoding", coding);
    res.headers.delete("content-length");
    return res;
  };
}
