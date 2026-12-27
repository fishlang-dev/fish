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

async function all(
  stream: ReadableStream<u8[]>,
): Promise<u8[]> throws Error | TypeError {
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
    const packed = await all(
      ReadableStream.from(parts()).pipeThrough(new CompressionStream(format)),
    );
    const back = await all(
      ReadableStream.from(one(packed.clone())).pipeThrough(
        new DecompressionStream(format),
      ),
    );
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
  let reader = ReadableStream.from(junk())
    .pipeThrough(new DecompressionStream("gzip"))
    .getReader();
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
  for await (const chunk of ReadableStream.from(words()).pipeThrough(encoder))
    console.log(chunk.join(" "));
}
// case: transform_streams_text_decoder
// expect: utf-8 false false
// expect: caf|é!
// A character split across two chunks comes out whole with the second.
async function* split(): AsyncGenerator<u8[]> {
  yield [99, 97, 102, 0xc3];
  yield [0xa9, 33];
}

async function main() {
  const decoder = new TextDecoderStream();
  console.log(decoder.encoding, decoder.fatal, decoder.ignoreBOM);
  let pieces: string[] = [];
  for await (const text of ReadableStream.from(split()).pipeThrough(decoder))
    pieces.push(text);
  console.log(pieces.join("|"));
}
// case: transform_streams_text_decoder_fatal
// expect: true
// expect: caught The encoded data was not valid for encoding utf-8
// A fatal decoder errors the stream on bytes that aren't UTF-8.
async function* bad(): AsyncGenerator<u8[]> {
  yield [0xff, 0x41];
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
// case: transform_streams_pipe_keeps_pace
// expect: one pipe 2 3
// expect: three pipes 4 5
// expect: cancelled 5 cleaned up true
// expect: read in part 2 cleaned up true
// expect: never read 0
// expect: whole 1000 1000
// A pipe reads its source one chunk ahead of what its reader has asked for, and stops for good, the
// source's own cleanup run, when the reader cancels or lets the stream go before its end.
type Seen = { made: Atomic<i64>; ended: Atomic<i64> };
function fresh(): shared<Seen> {
  return shared<Seen>({ made: new Atomic(0), ended: new Atomic(0) });
}
class Cleanup {
  private seen: shared<Seen>;
  constructor(seen: shared<Seen>) {
    this.seen = seen;
  }
  [Symbol.dispose]() {
    this.seen.ended.add(1);
  }
}
async function* values(seen: shared<Seen>): AsyncGenerator<string> {
  using _cleanup = new Cleanup(seen.clone());
  for (let i = 0; i < 1000; i++) {
    seen.made.add(1);
    yield `v${i}`;
  }
}
function encoded(seen: shared<Seen>): ReadableStream<u8[]> {
  return ReadableStream.from(values(seen)).pipeThrough(new TextEncoderStream());
}
// How many the source made once it has had time to make more.
async function made(seen: shared<Seen>): Promise<i64> {
  await sleep(20);
  return seen.made.load();
}
async function cleaned(seen: shared<Seen>): Promise<boolean> {
  for (let i = 0; i < 2000 && seen.ended.load() === 0; i++) await sleep(1);
  return seen.ended.load() === 1;
}
async function main(): Promise<void> throws Error | TypeError {
  {
    const seen = fresh();
    const reader = encoded(seen.clone()).getReader();
    await reader.read();
    const first = await made(seen.clone());
    await reader.read();
    console.log("one pipe", first, await made(seen.clone()));
  }
  {
    const seen = fresh();
    const text = encoded(seen.clone()).pipeThrough(new TextDecoderStream());
    const reader = text.pipeThrough(new TextEncoderStream()).getReader();
    await reader.read();
    const first = await made(seen.clone());
    await reader.read();
    console.log("three pipes", first, await made(seen.clone()));
    await reader.cancel("enough");
    const done = await cleaned(seen.clone());
    console.log("cancelled", seen.made.load(), "cleaned up", done);
  }
  {
    const seen = fresh();
    for await (const _chunk of encoded(seen.clone())) {
      await made(seen.clone());
      break;
    }
    const done = await cleaned(seen.clone());
    console.log("read in part", seen.made.load(), "cleaned up", done);
  }
  {
    const seen = fresh();
    {
      const _stream = encoded(seen.clone());
    }
    console.log("never read", await made(seen.clone()));
  }
  {
    const seen = fresh();
    let count = 0;
    for await (const _chunk of encoded(seen.clone())) count++;
    console.log("whole", count, seen.made.load());
  }
}
// case: transform_streams_pipe_ends_both_ways
// expect: pipeThrough cancelled: why
// expect: pipeTo cancelled: enough, thrown enough
// expect: not text: The encoded data was not valid for encoding utf-8, thrown The encoded data was not valid for encoding utf-8
// expect: aborted destination: gone, thrown gone
// expect: source error: 2 read, then broke
// expect: one branch: , 5 read
// expect: both branches: two
// Whichever end of a pipe gives up, the other hears why: a reader that cancels, a decoder that fails
// and an aborted destination cancel the source, and a source that errors errors the reader, after
// what it had been given. A tee's source is cancelled with its last branch.
type Told = { reasons: Lock<string[]> };
function told(): shared<Told> {
  return shared<Told>({ reasons: new Lock<string[]>([]) });
}
function heard(t: shared<Told>): string {
  return t.reasons.update((r) => r.join("+"));
}
function counted(n: i64, t: shared<Told>): ReadableStream<string> {
  const left = shared({ n: new Atomic(n) });
  return new ReadableStream<string>({
    pull: (c: ReadableStreamDefaultController<string>) => {
      if (left.n.sub(1) > 0) c.enqueue("v");
      else c.close();
    },
    cancel: (reason: string) => t.reasons.update((r) => r.push(reason)),
  });
}
async function piped<T>(
  from: ReadableStream<T>,
  to: WritableStream<T>,
): Promise<string> {
  try {
    await from.pipeTo(to);
    return "nothing";
  } catch (e) {
    return e.message;
  }
}
async function main(): Promise<void> throws Error | TypeError | TaskPanic {
  {
    const t = told();
    const reader = counted(1000, t.clone())
      .pipeThrough(new TextEncoderStream())
      .getReader();
    await reader.read();
    await reader.cancel("why");
    console.log("pipeThrough cancelled:", heard(t));
  }
  {
    const t = told();
    const encoder = new TextEncoderStream();
    const readable = encoder.readable;
    const pipe = spawn(piped(counted(1000, t.clone()), encoder.writable));
    const reader = readable.getReader();
    await reader.read();
    await reader.cancel("enough");
    const thrown = await pipe;
    console.log(`pipeTo cancelled: ${heard(t)}, thrown ${thrown}`);
  }
  {
    const t = told();
    const mine = t.clone();
    const bad = new ReadableStream<u8[]>({
      pull: (c: ReadableStreamDefaultController<u8[]>) => c.enqueue([0xff]),
      cancel: (reason: string) => mine.reasons.update((r) => r.push(reason)),
    });
    const decoder = new TextDecoderStream("utf-8", { fatal: true });
    const readable = decoder.readable;
    const pipe = spawn(piped(bad, decoder.writable));
    const reader = readable.getReader();
    try {
      await reader.read();
    } catch (_e) {}
    const thrown = await pipe;
    console.log(`not text: ${heard(t)}, thrown ${thrown}`);
  }
  {
    const t = told();
    const dest = new WritableStream<string>({
      write: (chunk: string) => console.log("wrote", chunk),
    });
    let writer = dest.getWriter();
    writer.abort("gone");
    writer.releaseLock();
    const thrown = await piped(counted(5, t.clone()), dest);
    console.log(`aborted destination: ${heard(t)}, thrown ${thrown}`);
  }
  {
    const left = shared({ n: new Atomic(2) });
    const breaks = new ReadableStream<string>({
      pull: (c: ReadableStreamDefaultController<string>) => {
        if (left.n.sub(1) > 0) c.enqueue("v");
        else c.error(new Error("broke"));
      },
    });
    const reader = breaks.pipeThrough(new TextEncoderStream()).getReader();
    let count = 0;
    try {
      while (true) {
        const r = await reader.read();
        if (r.done === true) break;
        count++;
      }
    } catch (e) {
      console.log(`source error: ${count} read, then ${e.message}`);
    }
  }
  {
    const t = told();
    const [a, b] = counted(5, t.clone())
      .pipeThrough(new TextEncoderStream())
      .tee();
    await a.cancel("one");
    const reason = heard(t.clone());
    let count = 0;
    for await (const _chunk of b) count++;
    console.log(`one branch: ${reason}, ${count} read`);
  }
  {
    const t = told();
    const [a, b] = counted(1000, t.clone())
      .pipeThrough(new TextEncoderStream())
      .tee();
    const reader = b.getReader();
    await reader.read();
    await a.cancel("one");
    await reader.cancel("two");
    console.log("both branches:", heard(t));
  }
}
// case: transform_streams_pipe_served_to_clients_who_leave
// expect: cleaned up 5
// expect: made since 0
// A client that leaves an endless body made with pipeThrough ends the pipe and its source.
type Made = { chunks: Atomic<i64>; ended: Atomic<i64> };
class Cleanup {
  private made: shared<Made>;
  constructor(made: shared<Made>) {
    this.made = made;
  }
  [Symbol.dispose]() {
    this.made.ended.add(1);
  }
}
async function* endless(made: shared<Made>): AsyncGenerator<string> {
  using _cleanup = new Cleanup(made.clone());
  while (true) {
    await sleep(1);
    made.chunks.add(1);
    yield "x".repeat(20000);
  }
}
async function main(): Promise<void> throws IoError {
  const made = shared<Made>({ chunks: new Atomic(0), ended: new Atomic(0) });
  const mine = made.clone();
  const server = await serve(
    { port: 0, hostname: "127.0.0.1" },
    async (_req) =>
      new Response(
        ReadableStream.from(endless(mine.clone())).pipeThrough(
          new TextEncoderStream(),
        ),
      ),
  );
  for (let i = 0; i < 5; i++) {
    const client = await TcpStream.connect("127.0.0.1", server.port);
    await client.write(
      new TextEncoder().encode("GET / HTTP/1.1\r\nhost: a\r\n\r\n"),
    );
    // The head may come by itself, before the source has begun.
    let got: usize = 0;
    while (got < 1000) {
      const part = await client.read(4096);
      if (part.length === 0) break;
      got += part.length;
    }
  }
  for (let i = 0; i < 5000 && made.ended.load() < 5; i++) await sleep(1);
  console.log("cleaned up", made.ended.load());
  const before = made.chunks.load();
  await sleep(50);
  console.log("made since", made.chunks.load() - before);
  server.stop();
  await server.finished;
}
// case: transform_streams_chain_dropped_in_step
// expect: 4000 pipes ended
// Dropping the end of a chain stops its pipes from the reader's task and from the pipes' own, so two
// may cancel the stream between them at the same moment. Whichever is first, the pipe that feeds it
// ends too.
async function* endless(): AsyncGenerator<string> {
  while (true) yield "abcd";
}
async function pumped(
  from: ReadableStream<string>,
  to: WritableStream<string>,
): Promise<boolean> {
  try {
    await from.pipeTo(to);
    return false;
  } catch (_e) {
    return true;
  }
}
async function readOne(
  readable: ReadableStream<u8[]>,
): Promise<void> throws Error | TypeError {
  const reader = readable.getReader();
  await reader.read();
}
async function stopped(count: i64): Promise<i64> {
  let ended: i64 = 0;
  for (let i = 0; i < count; i++) {
    const encoder = new TextEncoderStream();
    const pipe = spawn(
      pumped(ReadableStream.from(endless()), encoder.writable),
    );
    try {
      await readOne(
        encoder.readable
          .pipeThrough(new TextDecoderStream())
          .pipeThrough(new TextEncoderStream()),
      );
      if (await pipe) ended++;
    } catch (_e) {}
  }
  return ended;
}
async function late(): Promise<void> {
  await sleep(20000);
  console.log("a pipe never ended");
  process.exit(1);
}
async function main(): Promise<void> throws TaskPanic {
  spawn(late());
  let tasks: JoinHandle<i64>[] = [];
  for (let i = 0; i < 8; i++) tasks.push(spawn(stopped(500)));
  let ended: i64 = 0;
  while (tasks.length > 0) ended += await tasks.pop()!;
  console.log(ended, "pipes ended");
}
// case: transform_streams_hand_piped_and_dropped
// expect: loop left: ended true, pipe the loop over the stream ended before it did
// expect: reader dropped: ended true, pipe the stream was dropped before its end
// expect: never read: ended true, pipe the stream was dropped before its end
// expect: held in an object: ended true, pipe the stream was dropped before its end
// expect: held in a closure: ended true, pipe the stream was dropped before its end
// expect: held in a generator: ended true, pipe the loop over the stream ended before it did
// expect: a Response never sent: ended true, pipe the stream was dropped before its end
// expect: a Request never sent: ended true, pipe the stream was dropped before its end
// expect: both tee branches: ended true, pipe the stream was dropped before its end
// expect: compressed: ended true, pipe the stream was dropped before its end
// expect: middle of a chain: ended true, pipe the stream this one was piped through was dropped before its end
// expect: read whole: ended true, pipe done, 12 bytes
// A transform piped into by hand ends its pipe, with the reason, and its source, whose cleanup runs
// once, when whatever held the readable side lets it go without cancelling it.
type Seen = { ended: Atomic<i64> };
class Cleanup {
  private seen: shared<Seen>;
  constructor(seen: shared<Seen>) {
    this.seen = seen;
  }
  [Symbol.dispose]() {
    this.seen.ended.add(1);
  }
}
// Ends by itself when it was never told to, so a pipe that goes on fails the case.
async function* endless(seen: shared<Seen>): AsyncGenerator<string> {
  using _cleanup = new Cleanup(seen.clone());
  for (let i = 0; i < 3000; i++) {
    if (i > 2) await sleep(1);
    yield "abcd";
  }
}
async function* few(seen: shared<Seen>): AsyncGenerator<string> {
  using _cleanup = new Cleanup(seen.clone());
  for (let i = 0; i < 3; i++) yield "abcd";
}
// Takes the value, whose drop is this call's end.
function drop<T>(_value: T) {}
async function pumped<T>(
  from: ReadableStream<T>,
  to: WritableStream<T>,
): Promise<string> {
  try {
    await from.pipeTo(to);
    return "done";
  } catch (e) {
    return e.message;
  }
}
function fresh(): shared<Seen> {
  return shared<Seen>({ ended: new Atomic(0) });
}
type Piped = {
  readable: ReadableStream<u8[]>;
  pipe: JoinHandle<string>;
  seen: shared<Seen>;
};
async function piped(): Promise<Piped> {
  const seen = fresh();
  const encoder = new TextEncoderStream();
  const readable = encoder.readable;
  const pipe = spawn(
    pumped(ReadableStream.from(endless(seen.clone())), encoder.writable),
  );
  return { readable, pipe, seen };
}
async function said(
  what: string,
  pipe: JoinHandle<string>,
  seen: shared<Seen>,
): Promise<void> throws TaskPanic {
  const end = await pipe;
  console.log(`${what}: ended ${seen.ended.load() === 1}, pipe ${end}`);
}
async function readOne(
  readable: ReadableStream<u8[]>,
): Promise<void> throws Error | TypeError {
  const reader = readable.getReader();
  await reader.read();
}
async function* through(readable: ReadableStream<u8[]>): AsyncGenerator<u8[]> {
  for await (const chunk of readable) yield chunk;
}
async function main(): Promise<void> throws Error | TypeError | TaskPanic {
  {
    const { readable, pipe, seen } = await piped();
    for await (const _chunk of readable) break;
    await said("loop left", pipe, seen);
  }
  {
    const { readable, pipe, seen } = await piped();
    await readOne(readable);
    await said("reader dropped", pipe, seen);
  }
  {
    const { readable, pipe, seen } = await piped();
    await sleep(5);
    drop(readable);
    await said("never read", pipe, seen);
  }
  {
    const { readable, pipe, seen } = await piped();
    await sleep(5);
    drop({ name: "held", body: readable });
    await said("held in an object", pipe, seen);
  }
  {
    const { readable, pipe, seen } = await piped();
    await sleep(5);
    const locked = move () => readable.locked;
    drop(locked);
    await said("held in a closure", pipe, seen);
  }
  {
    const { readable, pipe, seen } = await piped();
    for await (const _chunk of through(readable)) break;
    await said("held in a generator", pipe, seen);
  }
  {
    const { readable, pipe, seen } = await piped();
    await sleep(5);
    drop(new Response(readable));
    await said("a Response never sent", pipe, seen);
  }
  {
    const { readable, pipe, seen } = await piped();
    await sleep(5);
    drop(new Request("http://localhost/", { method: "POST", body: readable }));
    await said("a Request never sent", pipe, seen);
  }
  {
    const { readable, pipe, seen } = await piped();
    {
      const [a, b] = readable.tee();
      await readOne(a);
      await readOne(b);
    }
    await said("both tee branches", pipe, seen);
  }
  {
    const { readable, pipe: first, seen } = await piped();
    const gzip = new CompressionStream("gzip");
    const zipped = gzip.readable;
    const pipe = spawn(pumped(readable, gzip.writable));
    await sleep(5);
    drop(zipped);
    await first;
    await said("compressed", pipe, seen);
  }
  {
    const { readable, pipe: first, seen } = await piped();
    const middle = new TextDecoderStream();
    const text = middle.readable;
    const pipe = spawn(pumped(readable, middle.writable));
    await readOne(text.pipeThrough(new TextEncoderStream()));
    await first;
    await said("middle of a chain", pipe, seen);
  }
  {
    const seen = fresh();
    const encoder = new TextEncoderStream();
    const readable = encoder.readable;
    const pipe = spawn(
      pumped(ReadableStream.from(few(seen.clone())), encoder.writable),
    );
    let size = 0;
    for await (const chunk of readable) size += chunk.length as i64;
    const end = await pipe;
    console.log(
      `read whole: ended ${seen.ended.load() === 1}, pipe ${end}, ${size} bytes`,
    );
  }
}
// case: transform_streams_writer_after_the_reader_left
// expect: written
// expect: dropped: the stream was dropped before its end
// expect: cancelled: enough
// expect: cancel called once: the stream was dropped before its end
// expect: locked true, then false
// A writer finds out from its next write that the readable side is gone, a source that queues its
// own values from its cancel, and a stream pipeThrough took is locked until the pipe is over.
// Takes the value, whose drop is this call's end.
function drop<T>(_value: T) {}
async function wrote(
  writer: Ref<WritableStreamDefaultWriter<string>>,
): Promise<string> {
  try {
    await writer.write("a");
    return "written";
  } catch (e) {
    return e.message;
  }
}
async function* one(): AsyncGenerator<string> {
  yield "a";
}
async function main(): Promise<void> throws Error | TypeError {
  {
    const encoder = new TextEncoderStream();
    const readable = encoder.readable;
    const writer = encoder.writable.getWriter();
    console.log(await wrote(writer));
    drop(readable);
    console.log("dropped:", await wrote(writer));
  }
  {
    const encoder = new TextEncoderStream();
    const readable = encoder.readable;
    const writer = encoder.writable.getWriter();
    await readable.cancel("enough");
    console.log("cancelled:", await wrote(writer));
  }
  {
    const source = new ReadableStream<string>({
      pull: (c: ReadableStreamDefaultController<string>) => c.enqueue("v"),
      cancel: (reason: string) => console.log("cancel called once:", reason),
    });
    const reader = source.getReader();
    await reader.read();
  }
  {
    const source = ReadableStream.from(one());
    const piped = source.pipeThrough(new TextEncoderStream());
    const before = source.locked;
    for await (const _chunk of piped) {
    }
    for (let i = 0; i < 2000 && source.locked; i++) await sleep(1);
    console.log(`locked ${before}, then ${source.locked}`);
  }
}
// case: transform_streams_hand_piped_and_served
// expect: GET left: 0 running
// expect: HEAD: 0 running
// expect: GET whole: 0 running
// A handler that pipes into a transform in a task of its own and answers with the readable side
// leaves nothing running, whether its client leaves, asks for the head or reads it whole.
type Runs = { started: Atomic<i64>; ended: Atomic<i64> };
class Run {
  private runs: shared<Runs>;
  constructor(runs: shared<Runs>) {
    runs.started.add(1);
    this.runs = runs;
  }
  [Symbol.dispose]() {
    this.runs.ended.add(1);
  }
}
async function* big(runs: shared<Runs>): AsyncGenerator<string> {
  using _run = new Run(runs.clone());
  for (let i = 0; i < 5; i++) yield "x".repeat(200000);
}
async function pump(
  from: ReadableStream<string>,
  to: WritableStream<string>,
): Promise<void> {
  try {
    await from.pipeTo(to);
  } catch (_e) {}
}
async function main(): Promise<void> throws IoError {
  const runs = shared<Runs>({ started: new Atomic(0), ended: new Atomic(0) });
  const mine = runs.clone();
  const server = await serve(
    { port: 0, hostname: "127.0.0.1" },
    async (_req) => {
      const encoder = new TextEncoderStream();
      const readable = encoder.readable;
      spawn(pump(ReadableStream.from(big(mine.clone())), encoder.writable));
      return new Response(readable);
    },
  );
  for (const how of ["GET left", "HEAD", "GET whole"]) {
    for (let i = 0; i < 20; i++) {
      const client = await TcpStream.connect("127.0.0.1", server.port);
      const method = how === "HEAD" ? "HEAD" : "GET";
      await client.write(
        new TextEncoder().encode(
          `${method} / HTTP/1.1\r\nhost: a\r\nconnection: close\r\n\r\n`,
        ),
      );
      let got = await client.read(4096);
      while (how === "GET whole" && got.length > 0)
        got = await client.read(65536);
    }
    for (let i = 0; i < 5000 && runs.started.load() > runs.ended.load(); i++)
      await sleep(1);
    console.log(`${how}: ${runs.started.load() - runs.ended.load()} running`);
  }
  server.stop();
  await server.finished;
}
