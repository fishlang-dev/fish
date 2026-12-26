// The formats CompressionStream and DecompressionStream take, as TypeScript's DOM library has them.
type CompressionFormat = "deflate" | "deflate-raw" | "gzip";

// A zlib run's window bits for a format: zlib's own header, gzip's, or none.
function __transformBits(format: CompressionFormat): i64 {
  return format === "gzip" ? 31 : format === "deflate" ? 15 : -15;
}

// The input deflated or inflated whole, as node:zlib's sync functions do it; a failure throws
// zlib's message.
function __transformZlib(
  inflating: boolean,
  bits: i64,
  input: Ref<u8[]>,
): u8[] throws Error {
  const none: u8[] = [0 as u8];
  let result: i64[] = [0, 0, 0];
  const done = unsafe {
    fsh_rt_zlib_run(
      inflating ? 1 : 0,
      bits,
      -1,
      8,
      0,
      ptrOf(none[0]),
      0,
      input.length === 0 ? ptrOf(none[0]) : ptrOf(input[0]),
      input.length as i64,
      9007199254740991,
      mutPtrOf(result[0]),
    )
  };
  let out: u8[] = new Array(result[2] === 0 ? 1 : result[2]).fill(0 as u8);
  unsafe {
    fsh_rt_zlib_take(done, mutPtrOf(out[0]));
  }
  if (result[2] === 0) out = [];
  if (result[0] !== 0) throw new Error(new TextDecoder().decode(out));
  return out;
}

// A writable side gathering its chunks and a readable side given them deflated or inflated once
// the writable side closes. A failure, or an abort of the writable side, errors the readable side.
// ponytail: the input is held until the end and coded in one run, so nothing is read before the
// writable side closes; code each chunk through a kept-open zlib stream if output is wanted as it goes.
function __transformCoded(
  inflating: boolean,
  bits: i64,
): { writable: WritableStream<u8[]>; readable: ReadableStream<u8[]> } {
  // Not paced: nothing is queued on the readable side until the input ends.
  const flow = new __StreamFlow(false);
  const left = flow.__copy();
  const broken = flow.__copy();
  let readable = new ReadableStream<u8[]>({
    cancel: (reason: string) => left.end(reason),
  });
  const fed = readable.__controller();
  const failed = fed.__copy();
  const held = shared({ input: new Lock<u8[]>([]) });
  const into = held.clone();
  let writable = new WritableStream<u8[]>({
    write: (chunk: u8[]) => {
      into.input.update((xs) => {
        for (const b of chunk) xs.push(b);
      });
    },
    close: () => {
      const input = held.input.update((xs) => xs.clone());
      try {
        const out = __transformZlib(inflating, bits, input);
        if (out.length > 0) fed.__offer(out);
        fed.close();
      } catch (e) {
        broken.end(e.message.clone());
        fed.error(new Error(e.message));
      }
    },
    abort: (reason: string) => failed.error(new Error(reason)),
  });
  writable.__pace(flow);
  return { writable, readable };
}

// Bytes written to its writable side are read compressed from its readable side, for pipeThrough.
class CompressionStream {
  readable: ReadableStream<u8[]>;
  writable: WritableStream<u8[]>;

  constructor(format: CompressionFormat) {
    const pair = __transformCoded(false, __transformBits(format));
    this.readable = pair.readable;
    this.writable = pair.writable;
  }
}

// Compressed bytes written to its writable side are read decompressed from its readable side; a
// read throws when they aren't in the format.
class DecompressionStream {
  readable: ReadableStream<u8[]>;
  writable: WritableStream<u8[]>;

  constructor(format: CompressionFormat) {
    const pair = __transformCoded(true, __transformBits(format));
    this.readable = pair.readable;
    this.writable = pair.writable;
  }
}

// Strings written to its writable side are read as UTF-8 bytes from its readable side, an empty
// string giving no chunk.
class TextEncoderStream {
  readable: ReadableStream<u8[]>;
  writable: WritableStream<string>;

  constructor() {
    const flow = new __StreamFlow(true);
    const asked = flow.__copy();
    const left = flow.__copy();
    const feeding = flow.__copy();
    let readable = new ReadableStream<u8[]>({
      pull: (_c: ReadableStreamDefaultController<u8[]>) => asked.want(),
      cancel: (reason: string) => left.end(reason),
    });
    const fed = readable.__controller();
    const ended = fed.__copy();
    const failed = fed.__copy();
    let writable = new WritableStream<string>({
      write: (chunk: string) => {
        const bytes = new TextEncoder().encode(chunk);
        if (bytes.length === 0) return;
        feeding.fed();
        fed.__offer(bytes);
      },
      close: () => ended.close(),
      abort: (reason: string) => failed.error(new Error(reason)),
    });
    writable.__pace(flow);
    this.writable = writable;
    this.readable = readable;
  }

  get encoding(): string {
    return "utf-8";
  }
}

// Bytes written to its writable side are read as text from its readable side, a character split
// across chunks held until its last byte comes, as TextDecoder's stream option does. A fatal
// decoder errors the readable side on bytes that aren't in the encoding.
class TextDecoderStream {
  readable: ReadableStream<string>;
  writable: WritableStream<u8[]>;
  #encoding: string;
  #fatal: boolean;
  #ignoreBOM: boolean;

  constructor(
    label?: __DecoderLabel,
    options?: { fatal?: boolean; ignoreBOM?: boolean },
  ) {
    const fatal = options === null ? false : (options.fatal ?? false);
    const ignoreBOM = options === null ? false : (options.ignoreBOM ?? false);
    const decoder = new TextDecoder(label ?? "utf-8", { ignoreBOM });
    this.#encoding = decoder.encoding;
    this.#fatal = fatal;
    this.#ignoreBOM = ignoreBOM;
    const message =
      "The encoded data was not valid for encoding " + decoder.encoding;
    const kept = shared({ decoder });
    const writing = kept.clone();
    const flow = new __StreamFlow(true);
    const asked = flow.__copy();
    const left = flow.__copy();
    const feeding = flow.__copy();
    const broken = flow.__copy();
    let readable = new ReadableStream<string>({
      pull: (_c: ReadableStreamDefaultController<string>) => asked.want(),
      cancel: (reason: string) => left.end(reason),
    });
    const fed = readable.__controller();
    const ended = fed.__copy();
    const failed = fed.__copy();
    const invalid = message.clone();
    let writable = new WritableStream<u8[]>({
      write: (chunk: u8[]) => {
        if (fed.__closed() !== 0) return;
        const text = writing.decoder.__decodeIn(chunk, true, fatal);
        if (text === null) {
          fed.error(new Error(invalid));
          feeding.end(invalid.clone());
        } else if (text.length > 0) {
          feeding.fed();
          fed.__offer(text);
        }
      },
      close: () => {
        if (ended.__closed() !== 0) return;
        const none: u8[] = [];
        const text = kept.decoder.__decodeIn(none, false, fatal);
        if (text === null) {
          ended.error(new Error(message));
          broken.end(message.clone());
          return;
        }
        if (text.length > 0) ended.__offer(text);
        ended.close();
      },
      abort: (reason: string) => failed.error(new Error(reason)),
    });
    writable.__pace(flow);
    this.writable = writable;
    this.readable = readable;
  }

  get encoding(): string {
    return this.#encoding;
  }

  get fatal(): boolean {
    return this.#fatal;
  }

  get ignoreBOM(): boolean {
    return this.#ignoreBOM;
  }
}
