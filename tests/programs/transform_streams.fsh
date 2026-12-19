// case: transform_streams_compression_round_trip
// expect: gzip 31 hello, world hello world hello world
// expect: deflate 120 hello, world hello world hello world
// expect: deflate-raw hello, world hello world hello world
// Each format's compressed bytes, read through a DecompressionStream, give back what went in.
async function* parts(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("hello, ");
  yield new TextEncoder().encode("world hello world hello world");
}

async function* one(bytes: u8[]): AsyncGenerator<u8[]> {
  yield bytes;
}

async function all(stream: ReadableStream<u8[]>): Promise<u8[]> throws Error | TypeError {
  let reader = stream.getReader();
  let out: u8[] = [];
  while (true) {
    const r = await reader.read();
    if (r.done === true) break;
    for (const b of r.value) out.push(b);
  }
  return out;
}

async function main(): Promise<void> throws Error | TypeError {
  for (const format of ["gzip", "deflate", "deflate-raw"] as const) {
    const packed = await all(ReadableStream.from(parts()).pipeThrough(new CompressionStream(format)));
    const back = await all(ReadableStream.from(one(packed.clone())).pipeThrough(new DecompressionStream(format)));
    const text = new TextDecoder().decode(back);
    if (format === "deflate-raw") console.log(format, text);
    else console.log(format, packed[0], text);
  }
}
// case: transform_streams_decompression_error
// expect: caught incorrect header check
// Bytes that aren't gzip error the readable side, and a reader's read throws zlib's message.
async function* junk(): AsyncGenerator<u8[]> {
  yield [1, 2, 3, 4];
}

async function main(): Promise<void> throws TypeError {
  let reader = ReadableStream.from(junk()).pipeThrough(new DecompressionStream("gzip")).getReader();
  try {
    while (true) {
      const r = await reader.read();
      if (r.done === true) break;
    }
  } catch (e) {
    console.log("caught", e.message);
  }
}
// case: transform_streams_text_encoder
// expect: utf-8
// expect: 99 97 102
// expect: 195 169 33
// Each string is a chunk of its UTF-8 bytes; an empty one gives none.
async function* words(): AsyncGenerator<string> {
  yield "caf";
  yield "";
  yield "é!";
}

async function main() {
  const encoder = new TextEncoderStream();
  console.log(encoder.encoding);
  for await (const chunk of ReadableStream.from(words()).pipeThrough(encoder)) console.log(chunk.join(" "));
}
// case: transform_streams_text_decoder
// expect: utf-8 false false
// expect: caf|é!
// A character split across two chunks comes out whole with the second.
async function* split(): AsyncGenerator<u8[]> {
  yield [99, 97, 102, 0xC3];
  yield [0xA9, 33];
}

async function main() {
  const decoder = new TextDecoderStream();
  console.log(decoder.encoding, decoder.fatal, decoder.ignoreBOM);
  let pieces: string[] = [];
  for await (const text of ReadableStream.from(split()).pipeThrough(decoder)) pieces.push(text);
  console.log(pieces.join("|"));
}
// case: transform_streams_text_decoder_fatal
// expect: true
// expect: caught The encoded data was not valid for encoding utf-8
// A fatal decoder errors the stream on bytes that aren't UTF-8.
async function* bad(): AsyncGenerator<u8[]> {
  yield [0xFF, 0x41];
}

async function main(): Promise<void> throws TypeError {
  const decoder = new TextDecoderStream("utf-8", { fatal: true });
  console.log(decoder.fatal);
  let reader = ReadableStream.from(bad()).pipeThrough(decoder).getReader();
  try {
    while (true) {
      const r = await reader.read();
      if (r.done === true) break;
    }
  } catch (e) {
    console.log("caught", e.message);
  }
}
