// case: readable_stream_from_reader
// expect: false
// expect: true
// expect: 1
// expect: 2
// expect: done
async function* counted(): AsyncGenerator<i64> {
  yield 1;
  yield 2;
}

async function main(): Promise<void> throws Error | TypeError {
  const stream = ReadableStream.from(counted());
  console.log(stream.locked);
  let reader = stream.getReader();
  console.log(stream.locked);
  while (true) {
    const r = await reader.read();
    if (r.done === true) break;
    console.log(r.value);
  }
  console.log("done");
}
// case: readable_stream_for_await
// expect: a
// expect: b
async function* letters(): AsyncGenerator<string> {
  yield "a";
  yield "b";
}

async function main() {
  const stream = ReadableStream.from(letters());
  for await (const x of stream) console.log(x);
}
// case: readable_stream_locked_refuses_second_reader
// expect: this ReadableStream is locked to a reader; release it with 'reader.releaseLock()' first
// expect: 1
async function* one(): AsyncGenerator<i64> {
  yield 1;
}

async function main(): Promise<void> throws Error | TypeError {
  const stream = ReadableStream.from(one());
  let first = stream.getReader();
  try {
    const _second = stream.getReader();
  } catch (e) {
    console.log(e.message);
  }
  first.releaseLock();
  let again = stream.getReader();
  const r = await again.read();
  if (r.done === false) console.log(r.value);
}
// case: readable_stream_start_enqueues
// expect: 10
// expect: 20
// expect: closed
async function main() {
  const stream = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(10);
      c.enqueue(20);
      c.close();
    },
  });
  for await (const x of stream) console.log(x);
  console.log("closed");
}
// case: readable_stream_pull_on_demand
// expect: pull 0
// expect: 0
// expect: pull 1
// expect: 1
// expect: pull 2
async function main(): Promise<void> throws Error | TypeError {
  const made = new Atomic(0);
  const stream = new ReadableStream<i64>({
    pull: (c: ReadableStreamDefaultController<i64>) => {
      const n = made.add(1);
      console.log("pull", n);
      if (n < 2) c.enqueue(n);
      else c.close();
    },
  });
  for await (const x of stream) console.log(x);
}
// case: readable_stream_error_reaches_reader
// expect: caught source failed
// An error drops what was queued, as the web streams spec has it, so the 1 is never read.
async function main(): Promise<void> throws Error | TypeError {
  const stream = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(1);
      c.error(new Error("source failed"));
    },
  });
  let reader = stream.getReader();
  try {
    while (true) {
      const r = await reader.read();
      if (r.done === true) break;
      console.log(r.value);
    }
  } catch (e) {
    console.log("caught", e.message);
  }
}
// case: readable_stream_cancel_runs_source_cancel
// expect: 1
// expect: cancelled enough
async function main(): Promise<void> throws Error | TypeError {
  const stream = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(1);
      c.enqueue(2);
    },
    cancel: (reason: string) => console.log("cancelled", reason),
  });
  let reader = stream.getReader();
  const r = await reader.read();
  if (r.done === false) console.log(r.value);
  await reader.cancel("enough");
}
// case: readable_stream_pipe_to_writer
// expect: wrote 1
// expect: wrote 2
// expect: closed
async function* two(): AsyncGenerator<i64> {
  yield 1;
  yield 2;
}

async function main(): Promise<void> throws Error | TypeError {
  const dest = new WritableStream<i64>({
    write: (chunk: i64) => console.log("wrote", chunk),
    close: () => console.log("closed"),
  });
  const source = ReadableStream.from(two());
  await source.pipeTo(dest);
}
// case: readable_stream_pipe_aborts_on_error
// expect: wrote 1
// expect: aborted broken
// expect: caught broken
async function main(): Promise<void> {
  const source = new ReadableStream<i64>({
    pull: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(1);
      c.error(new Error("broken"));
    },
  });
  const dest = new WritableStream<i64>({
    write: (chunk: i64) => console.log("wrote", chunk),
    abort: (reason: string) => console.log("aborted", reason),
  });
  try {
    await source.pipeTo(dest);
  } catch (e) {
    console.log("caught", e.message);
  }
}
// case: readable_stream_writer_direct
// expect: got x
// expect: true
// expect: false
async function main(): Promise<void> throws Error | TypeError {
  const dest = new WritableStream<string>({ write: (chunk: string) => console.log("got", chunk) });
  let writer = dest.getWriter();
  await writer.write("x");
  console.log(dest.locked);
  writer.releaseLock();
  console.log(dest.locked);
}
// case: readable_stream_pipe_through_pair
// expect: 7
// expect: 8
// expect: piped 3
// pipeThrough pipes into the pair's writable side in the background and gives its readable
// side, which is read here; the writable side counts what reached it.
async function* two(): AsyncGenerator<i64> {
  yield 1;
  yield 2;
}

async function* out(): AsyncGenerator<i64> {
  yield 7;
  yield 8;
}

async function main() {
  const seen = shared({ total: new Atomic(0) });
  const counted = seen.clone();
  const writable = new WritableStream<i64>({ write: (chunk: i64) => { counted.total.add(chunk); } });
  const readable = ReadableStream.from(out());
  const through = ReadableStream.from(two()).pipeThrough({ writable, readable });
  for await (const x of through) console.log(x);
  while (seen.total.load() < 3) await sleep(1);
  console.log("piped", seen.total.load());
}
// case: readable_stream_response_body
// expect: true
// expect: 2 chunks, 5 bytes
// expect: {"n":4} 4
// A response's body as a stream: none for an empty one, the stream it was given, and a
// streamed body read whole by text() and json().
async function* chunks(): AsyncGenerator<u8[]> {
  yield [104, 101];
  yield [108, 108, 111];
}

async function* json(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("{\"n\":");
  yield new TextEncoder().encode("4}");
}

async function main(): Promise<void> throws Error | TypeError | JsonError {
  console.log(new Response(null).body === null);
  const res = new Response(ReadableStream.from(chunks()));
  const body = res.body!;
  let reader = body.getReader();
  let count = 0;
  let size = 0;
  while (true) {
    const r = await reader.read();
    if (r.done === true) break;
    count++;
    size += r.value.length as i64;
  }
  console.log(count, "chunks,", size, "bytes");
  const first = new Response(ReadableStream.from(json()));
  const text = await first.text();
  const second = new Response(ReadableStream.from(json()));
  const data = await second.json<{ n: i64 }>();
  console.log(text, data.n);
}
// case: readable_stream_served_and_fetched
// expect: 200 chunked hello world
// A handler's response made from a byte stream goes out chunk by chunk, and fetch reads it back.
async function* greeting(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("hello ");
  await sleep(5);
  yield new TextEncoder().encode("world");
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    return new Response(ReadableStream.from(greeting()));
  }));
  while (found.port.load() === 0) await sleep(1);
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/");
  const text = await res.text();
  console.log(res.status, res.headers.get("transfer-encoding"), text);
}
// case: readable_stream_request_body
// expect: handler stream: 9 bytes
// expect: POST chunked: streamed!
// A request body given as a stream is read whole and sent with a length, and a handler reads
// and echoes the request's body bytes through req.body.
async function* parts(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("stream");
  yield new TextEncoder().encode("ed!");
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = req.body;
    let received: u8[] = [];
    if (body !== null) {
      for await (const chunk of body) {
        for (const b of chunk) received.push(b);
      }
    }
    console.log("handler stream:", received.length, "bytes");
    const decoded = new TextDecoder().decode(received);
    return new Response(req.method + " " + (req.headers.get("transfer-encoding") ?? "") + ": " + decoded);
  }));
  while (found.port.load() === 0) await sleep(1);
  const res = await fetch("http://127.0.0.1:" + String(found.port.load()) + "/", { method: "POST", body: ReadableStream.from(parts()) });
  const text = await res.text();
  console.log(text);
}
// case: readable_stream_pipe_error_releases_locks
// expect: caught broken
// expect: false false
// A pipe that fails lets both streams go, so either can be read or written again.
async function main(): Promise<void> {
  const source = new ReadableStream<i64>({
    pull: (c: ReadableStreamDefaultController<i64>) => c.error(new Error("broken")),
  });
  const dest = new WritableStream<i64>({});
  try {
    await source.pipeTo(dest);
  } catch (e) {
    console.log("caught", e.message);
  }
  console.log(source.locked, dest.locked);
}
// case: readable_stream_pipe_to_locked_dest
// expect: this WritableStream is locked to a writer; release it with 'writer.releaseLock()' first
// expect: false true
// A pipe into a destination a writer holds fails before it starts, leaving the source unlocked.
async function* one(): AsyncGenerator<i64> {
  yield 1;
}

async function main(): Promise<void> throws Error | TypeError {
  const source = ReadableStream.from(one());
  const dest = new WritableStream<i64>({});
  const _writer = dest.getWriter();
  try {
    await source.pipeTo(dest);
  } catch (e) {
    console.log(e.message);
  }
  console.log(source.locked, dest.locked);
}
// case: readable_stream_released_reader_and_writer
// expect: this reader has released its lock, so it can't cancel the stream
// expect: 1
// expect: this writer has released its lock, so it can't close the stream
// expect: this writer has released its lock, so it can't abort the stream
// expect: got x
// A released reader or writer can't end the stream another one now holds.
async function* one(): AsyncGenerator<i64> {
  yield 1;
}

async function main(): Promise<void> throws Error | TypeError {
  const stream = ReadableStream.from(one());
  let first = stream.getReader();
  first.releaseLock();
  try {
    await first.cancel("late");
  } catch (e) {
    console.log(e.message);
  }
  let second = stream.getReader();
  const r = await second.read();
  if (r.done === false) console.log(r.value);
  const dest = new WritableStream<string>({ write: (chunk: string) => console.log("got", chunk), close: () => console.log("closed"), abort: (reason: string) => console.log("aborted", reason) });
  let writer = dest.getWriter();
  writer.releaseLock();
  try {
    await writer.close();
  } catch (e) {
    console.log(e.message);
  }
  try {
    writer.abort("late");
  } catch (e) {
    console.log(e.message);
  }
  let again = dest.getWriter();
  await again.write("x");
}
// case: readable_stream_fed_from_another_task
// expect: 0
// expect: 1
// expect: 2
// expect: done
// A source enqueuing from another task wakes the reader waiting on its empty queue, and its
// close ends the read.
async function main() {
  const box = shared({ c: new Lock<ReadableStreamDefaultController<i64>[]>([]) });
  const held = box.clone();
  const stream = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => { held.c.update((cs) => cs.push(c)); },
  });
  const feeder = box.clone();
  spawn((async () => {
    for (let i = 0; i < 3; i++) {
      while (feeder.c.update((cs) => cs.length === 0)) await sleep(1);
      await sleep(5);
      feeder.c.update((cs) => { cs[0]!.enqueue(i); });
    }
    feeder.c.update((cs) => { cs[0]!.close(); });
  })());
  for await (const x of stream) console.log(x);
  console.log("done");
}
// case: readable_stream_close_after_error
// expect: 1
// expect: caught boom
// expect: caught boom
// expect: caught boom
// A close after an error leaves the stream errored, so what was queued stays dropped and every
// read throws the error, as WHATWG has it.
async function main(): Promise<void> throws Error | TypeError {
  const box = shared({ c: new Lock<ReadableStreamDefaultController<i64>[]>([]) });
  const held = box.clone();
  const stream = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(1);
      c.enqueue(2);
      c.enqueue(3);
      held.c.update((cs) => cs.push(c));
    },
  });
  let reader = stream.getReader();
  try {
    const r = await reader.read();
    if (r.done === false) console.log(r.value);
  } catch (e) {
    console.log("caught", e.message);
  }
  box.c.update((cs) => {
    cs[0]!.error(new Error("boom"));
    cs[0]!.close();
  });
  for (let i = 0; i < 3; i++) {
    try {
      const r = await reader.read();
      if (r.done === false) console.log("got", r.value);
      else console.log("done");
    } catch (e) {
      console.log("caught", e.message);
    }
  }
}
// case: readable_stream_error_after_close_with_queue
// expect: 1
// expect: caught boom
// expect: caught boom
// expect: caught boom
// A close only asks the stream to close once its queue is read, so an error before then still
// errors it and drops what was queued, as WHATWG has it.
async function main(): Promise<void> throws Error | TypeError {
  const box = shared({ c: new Lock<ReadableStreamDefaultController<i64>[]>([]) });
  const held = box.clone();
  const stream = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(1);
      c.enqueue(2);
      c.enqueue(3);
      held.c.update((cs) => cs.push(c));
    },
  });
  let reader = stream.getReader();
  try {
    const r = await reader.read();
    if (r.done === false) console.log(r.value);
  } catch (e) {
    console.log("caught", e.message);
  }
  box.c.update((cs) => {
    cs[0]!.close();
    cs[0]!.error(new Error("boom"));
  });
  for (let i = 0; i < 3; i++) {
    try {
      const r = await reader.read();
      if (r.done === false) console.log("got", r.value);
      else console.log("done");
    } catch (e) {
      console.log("caught", e.message);
    }
  }
}
// case: readable_stream_error_after_close_empty
// expect: 1
// expect: done
// expect: done
// A close with nothing queued closes the stream at once, so a later error changes nothing.
async function main(): Promise<void> throws Error | TypeError {
  const box = shared({ c: new Lock<ReadableStreamDefaultController<i64>[]>([]) });
  const held = box.clone();
  const stream = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(1);
      held.c.update((cs) => cs.push(c));
    },
  });
  let reader = stream.getReader();
  try {
    const r = await reader.read();
    if (r.done === false) console.log(r.value);
  } catch (e) {
    console.log("caught", e.message);
  }
  box.c.update((cs) => {
    cs[0]!.close();
    cs[0]!.error(new Error("boom"));
  });
  for (let i = 0; i < 2; i++) {
    try {
      const r = await reader.read();
      if (r.done === false) console.log("got", r.value);
      else console.log("done");
    } catch (e) {
      console.log("caught", e.message);
    }
  }
}
// case: readable_stream_tee
// expect: true
// expect: a: w0,w1,w2,w3 b: w0,w1,w2,w3
// expect: c first w0
// expect: d: w0,w1,w2,w3
// expect: TypeError this ReadableStream is locked to a reader; release it with 'reader.releaseLock()' first
// tee() splits a stream into two branches that each give every value, read in two tasks at once or
// one after the other; cancelling one leaves the other whole, and the source is locked to them.
async function* words(): AsyncGenerator<string> {
  for (let i = 0; i < 4; i++) {
    await yieldNow();
    yield "w" + i;
  }
}

async function collect(s: ReadableStream<string>, name: string): Promise<string> {
  let out: string[] = [];
  for await (const w of s) out.push(w);
  return name + ": " + out.join(",");
}

async function main(): Promise<void> throws TypeError | Error {
  const s = ReadableStream.from(words());
  const [a, b] = s.tee();
  console.log(s.locked);
  const left = spawn(collect(a, "a"));
  const right = await collect(b, "b");
  const done = await left;
  console.log(done, right);
  const t = ReadableStream.from(words());
  const [c, d] = t.tee();
  let reader = c.getReader();
  const first = await reader.read();
  if (first.done === false) console.log("c first", first.value);
  await reader.cancel();
  const whole = await collect(d, "d");
  console.log(whole);
  try {
    const _again = s.tee();
  } catch (e) {
    console.log("TypeError", e.message);
  }
}
// case: readable_stream_tee_error
// expect: a w0
// expect: a caught source failed
// expect: b w0
// expect: b caught source failed
// An error the source fails with reaches both branches' readers, after what each had read.
async function drain(s: ReadableStream<string>, name: string): Promise<void> throws TypeError {
  let reader = s.getReader();
  try {
    while (true) {
      const r = await reader.read();
      if (r.done === true) break;
      console.log(name, r.value);
    }
  } catch (e) {
    console.log(name, "caught", e.message);
  }
}

async function main(): Promise<void> throws Error | TypeError {
  const sent = new Atomic(0);
  const stream = new ReadableStream<string>({
    pull: (c: ReadableStreamDefaultController<string>) => {
      if (sent.add(1) === 0) c.enqueue("w0");
      else c.error(new Error("source failed"));
    },
  });
  const [a, b] = stream.tee();
  await drain(a, "a");
  await drain(b, "b");
}

// case: readable_stream_read_that_lost_a_race
// A read dropped while it waits leaves its stream where it was.
// expect: 1
// expect: timeout
// expect: 2 3 END
type Reader = ReadableStreamDefaultReader<i64>;
async function* values(gate: Channel<boolean>): AsyncGenerator<i64> {
  yield 1;
  await gate.receive();
  yield 2;
  yield 3;
}

async function shown(r: Ref<Reader>): Promise<string> throws Error | TypeError {
  const x = await r.read();
  return x.done === true ? "END" : String(x.value);
}

async function late(): Promise<string> {
  await sleep(10);
  return "timeout";
}

async function main(): Promise<void> throws Error | TypeError {
  const gate = new Channel<boolean>(1);
  const r = ReadableStream.from(values(gate.clone())).getReader();
  console.log(await shown(r));
  console.log(await Promise.race([shown(r), late()]));
  gate.trySend(true);
  const a = await shown(r);
  const b = await shown(r);
  const c = await shown(r);
  console.log(a, b, c);
}

// case: readable_stream_overlapping_reads
// expect: 1 2 3 END
async function* values(): AsyncGenerator<i64> {
  for (let i: i64 = 1; i <= 3; i++) {
    await sleep(1);
    yield i;
  }
}

async function shown(
  r: Ref<ReadableStreamDefaultReader<i64>>,
): Promise<string> throws Error | TypeError {
  const x = await r.read();
  return x.done === true ? "END" : String(x.value);
}

async function main(): Promise<void> throws Error | TypeError {
  const r = ReadableStream.from(values()).getReader();
  const [a, b, c, d] = await Promise.all([shown(r), shown(r), shown(r), shown(r)]);
  console.log(a, b, c, d);
}

// case: readable_stream_tee_branch_that_lost_a_race
// A read of one branch dropped while it waits holds up neither branch.
// expect: timeout
// expect: right 1 2 END
// expect: left 1 2 END
type Reader = ReadableStreamDefaultReader<i64>;
async function* values(): AsyncGenerator<i64> {
  await sleep(40);
  yield 1;
  yield 2;
}

async function shown(r: Ref<Reader>): Promise<string> throws Error | TypeError {
  const x = await r.read();
  return x.done === true ? "END" : String(x.value);
}

async function late(): Promise<string> {
  await sleep(10);
  return "timeout";
}

async function rest(name: string, r: Ref<Reader>): Promise<void> throws Error | TypeError {
  const a = await shown(r);
  const b = await shown(r);
  const c = await shown(r);
  console.log(name, a, b, c);
}

async function main(): Promise<void> throws Error | TypeError {
  const [a, b] = ReadableStream.from(values()).tee();
  const left = a.getReader();
  const right = b.getReader();
  console.log(await Promise.race([shown(left), late()]));
  await rest("right", right);
  await rest("left", left);
}

// case: readable_stream_pipe_dropped_unlocks
// A pipe dropped while it waits lets both streams go, with nothing read lost.
// expect: wrote 1
// expect: timeout false false
// expect: 2
async function* values(gate: Channel<boolean>): AsyncGenerator<i64> {
  yield 1;
  await gate.receive();
  yield 2;
}

async function piped(
  from: Ref<ReadableStream<i64>>,
  to: Ref<WritableStream<i64>>,
): Promise<string> throws Error | TypeError {
  await from.pipeTo(to);
  return "piped";
}

async function late(): Promise<string> {
  await sleep(10);
  return "timeout";
}

async function main(): Promise<void> throws Error | TypeError {
  const gate = new Channel<boolean>(1);
  const from = ReadableStream.from(values(gate.clone()));
  const to = new WritableStream<i64>({
    write: (n: i64) => console.log("wrote", n),
  });
  const r = await Promise.race([piped(from, to), late()]);
  console.log(r, from.locked, to.locked);
  gate.trySend(true);
  const reader = from.getReader();
  const x = await reader.read();
  if (x.done === false) console.log(x.value);
}

// case: readable_stream_closed_as_the_queue_is_looked_at
// mode: release
// timeout: 60
// Another task enqueues and closes at every point of a read's look at the queue: no value is lost.
// expect: lost 0
type Controller = ReadableStreamDefaultController<i64>;
async function feed(
  held: shared<{ c: Lock<Controller[]> }>,
  spin: i64,
): Promise<void> {
  while (held.c.update((x) => x.length) === 0) {}
  const c = held.c.update((x) => x.pop())!;
  let n: i64 = 0;
  for (let i: i64 = 0; i < spin; i++) n = blackBox(n + 1);
  for (let i: i64 = 0; i < 9; i++) c.enqueue(i);
  c.close();
}

async function rounds(seed: i64): Promise<i64> throws Error | TypeError {
  let lost: i64 = 0;
  for (let i: i64 = 0; i < 50000; i++) {
    const held: shared<{ c: Lock<Controller[]> }> = shared({
      c: new Lock<Controller[]>([]),
    });
    const kept = held.clone();
    const s = new ReadableStream<i64>({
      start: (c: Controller) => {
        kept.c.update((x) => x.push(c));
      },
    });
    const r = s.getReader();
    const feeding = spawn(feed(held, (i * 7 + seed) % 400));
    await yieldNow();
    let got: i64 = 0;
    while (true) {
      const x = await r.read();
      if (x.done === true) break;
      got++;
    }
    await feeding;
    if (got !== 9) lost++;
  }
  return lost;
}

async function main(): Promise<void> throws Error | TypeError {
  const [a, b] = await Promise.all([spawn(rounds(0)), spawn(rounds(3))]);
  console.log("lost", a + b);
}

// case: readable_stream_from_a_generator_reading_another
// expect: 2 4 END
async function* doubled(s: ReadableStream<i64>): AsyncGenerator<i64> {
  try {
    const r = s.getReader();
    while (true) {
      const x = await r.read();
      if (x.done === true) return;
      yield x.value * 2;
    }
  } catch (_e) {}
}

async function* values(): AsyncGenerator<i64> {
  yield 1;
  yield 2;
}

async function shown(
  r: Ref<ReadableStreamDefaultReader<i64>>,
): Promise<string> throws Error | TypeError {
  const x = await r.read();
  return x.done === true ? "END" : String(x.value);
}

async function main(): Promise<void> throws Error | TypeError {
  const s = ReadableStream.from(doubled(ReadableStream.from(values())));
  const r = s.getReader();
  const a = await shown(r);
  const b = await shown(r);
  const c = await shown(r);
  console.log(a, b, c);
}
// case: readable_stream_loop_failed_later
// panic: the ReadableStream this 'for await' reads failed: broken; catch it with 'getReader().read()', which throws it
// expect: part 1
// expect: part 2
// A source written with a method runs, and a loop over it panics with the error it fails with.
async function main(): Promise<void> {
  const s = new ReadableStream<string>({
    start(c: ReadableStreamDefaultController<string>) {
      c.enqueue("part 1");
      c.enqueue("part 2");
      setTimeout(() => {
        c.error(new Error("broken"));
      }, 20);
    },
  });
  for await (const x of s) console.log(x);
  console.log("ended");
}
// case: readable_stream_loop_failed_at_once
// panic: the ReadableStream this 'for await' reads failed: broken
// An error drops what was queued, as the standard has it.
async function main(): Promise<void> {
  const s = new ReadableStream<string>({
    start(c: ReadableStreamDefaultController<string>) {
      c.enqueue("part 1");
      c.error(new Error("broken"));
    },
  });
  for await (const x of s) console.log(x);
  console.log("ended");
}
// case: readable_stream_loop_failed_kinds
// expect: source: one, failed
// expect: read before: failed
// expect: tee: one, failed
// expect: encoder: 3, failed
// expect: decoder: one, failed
// expect: gzip: failed
// expect: response body: 3, failed
// expect: cloned body: 3, failed
// expect: request body: 3, failed
// expect: text(): failed
// expect: bytes(): failed
// expect: request text(): failed
// expect: json(): the body's stream failed: broken
// expect: request json(): the body's stream failed: broken
// expect: reader: one, broken
// expect: left early: one
// Whatever a failing stream passed through, a loop over it or a read of it whole tells of the
// failure, and never ends as a whole one does.
function words(): ReadableStream<string> {
  return new ReadableStream<string>({
    start(c: ReadableStreamDefaultController<string>) {
      c.enqueue("one");
      setTimeout(() => {
        c.error(new Error("broken"));
      }, 20);
    },
  });
}

function bytes(): ReadableStream<u8[]> {
  return new ReadableStream<u8[]>({
    start(c: ReadableStreamDefaultController<u8[]>) {
      c.enqueue(new TextEncoder().encode("one"));
      setTimeout(() => {
        c.error(new Error("broken"));
      }, 20);
    },
  });
}

function request(): Request {
  return new Request("http://localhost/", { method: "POST", body: bytes() });
}

type Seen = shared<{ parts: Lock<string[]> }>;

async function looped(s: ReadableStream<string>, seen: Seen): Promise<void> {
  for await (const x of s) seen.parts.update((p) => p.push(x));
}

async function loopedBytes(s: ReadableStream<u8[]>, seen: Seen): Promise<void> {
  for await (const x of s) {
    const n = String(x.length);
    seen.parts.update((p) => p.push(n));
  }
}

async function text(r: Response): Promise<void> {
  const _t = await r.text();
}

async function whole(r: Response): Promise<void> {
  const _b = await r.bytes();
}

async function sent(r: Request): Promise<void> {
  const _t = await r.text();
}

async function told(
  name: string,
  run: JoinHandle<void>,
  seen: Seen,
): Promise<void> {
  try {
    await run.join();
    seen.parts.update((p) => p.push("ended"));
  } catch (_e) {
    seen.parts.update((p) => p.push("failed"));
  }
  console.log(name + ": " + seen.parts.update((p) => p.splice(0)).join(", "));
}

async function main(): Promise<void> throws Error | TypeError {
  const seen: Seen = shared({ parts: new Lock<string[]>([]) });
  await told("source", spawn(looped(words(), seen.clone())), seen.clone());

  const begun = words();
  {
    let first = begun.getReader();
    const _one = await first.read();
    first.releaseLock();
  }
  await told("read before", spawn(looped(begun, seen.clone())), seen.clone());

  const [left, _right] = words().tee();
  await told("tee", spawn(looped(left, seen.clone())), seen.clone());

  const encoded = words().pipeThrough(new TextEncoderStream());
  await told(
    "encoder",
    spawn(loopedBytes(encoded, seen.clone())),
    seen.clone(),
  );
  const decoded = bytes().pipeThrough(new TextDecoderStream());
  await told("decoder", spawn(looped(decoded, seen.clone())), seen.clone());
  const packed = bytes().pipeThrough(new CompressionStream("gzip"));
  await told("gzip", spawn(loopedBytes(packed, seen.clone())), seen.clone());

  await told(
    "response body",
    spawn(loopedBytes(new Response(bytes()).body!, seen.clone())),
    seen.clone(),
  );
  await told(
    "cloned body",
    spawn(loopedBytes(new Response(bytes()).clone().body!, seen.clone())),
    seen.clone(),
  );
  await told(
    "request body",
    spawn(loopedBytes(request().body!, seen.clone())),
    seen.clone(),
  );

  await told("text()", spawn(text(new Response(bytes()))), seen.clone());
  await told("bytes()", spawn(whole(new Response(bytes()))), seen.clone());
  await told("request text()", spawn(sent(request())), seen.clone());
  try {
    let res = new Response(bytes());
    const n = await res.json<i64>();
    console.log("json():", n);
  } catch (e) {
    console.log("json():", e.message);
  }
  try {
    let req = request();
    const n = await req.json<i64>();
    console.log("request json():", n);
  } catch (e) {
    console.log("request json():", e.message);
  }

  let got: string[] = [];
  const reader = words().getReader();
  try {
    while (true) {
      const r = await reader.read();
      if (r.done === true) break;
      got.push(r.value);
    }
  } catch (e) {
    got.push(e.message.clone());
  }
  console.log("reader: " + got.join(", "));

  for await (const x of words()) {
    console.log("left early: " + x);
    break;
  }
}
// case: readable_stream_source_panics
// A generator that panics fails the pipe, both branches of a tee and the response it feeds.
async function* breaks(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("a");
  await sleep(2);
  panic("the generator broke");
}
async function read(name: string, s: ReadableStream<u8[]>): Promise<void> {
  try {
    const reader = s.getReader();
    while (true) {
      const r = await reader.read();
      if (r.done === true) break;
    }
    console.log(name, "ended as whole");
  } catch (e) {
    console.log(name, e.message);
  }
}
async function main(): Promise<void> throws IoError | TypeError {
  await read("piped", ReadableStream.from(breaks()).pipeThrough(new CompressionStream("gzip")));
  const [a, b] = ReadableStream.from(breaks()).tee();
  await read("first", a);
  await read("second", b);
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, async (_r) =>
    new Response(ReadableStream.from(breaks()).pipeThrough(new CompressionStream("gzip"))));
  try {
    const res = await fetch("http://127.0.0.1:" + String(server.port) + "/");
    const got = await res.bytes();
    console.log("answered whole", got.length > 0);
  } catch (_e) {
    console.log("answered an error");
  }
  server.stop();
  await server.finished;
}
// expect: piped the generator broke
// expect: first the generator broke
// expect: second the generator broke
// expect: answered an error
// case: readable_stream_panic_reaches_every_reader
// A generator that panics fails each reader of its stream: both branches of a tee read at once, and
// what pipeTo writes into. Another future's panic beside a read leaves the stream as it was.
async function* breaks(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("abc");
  await sleep(2);
  panic("the generator broke");
}
async function* quick(n: i64): AsyncGenerator<u8[]> {
  for (let i = 0; i < n; i++) yield [1 as u8];
  panic("the generator broke");
}
async function ended(s: ReadableStream<u8[]>): Promise<string> {
  try {
    const reader = s.getReader();
    while (true) {
      const r = await reader.read();
      if (r.done === true) return "whole";
    }
  } catch (_e) {
    return "failed";
  }
}
async function pipe(s: ReadableStream<u8[]>, d: WritableStream<u8[]>): Promise<void> throws Error | TypeError {
  await s.pipeTo(d);
}
async function* slow(): AsyncGenerator<u8[]> {
  yield [1 as u8];
  await sleep(20);
  yield [2 as u8];
}
async function boom(): Promise<ReadableStreamReadResult<u8[]>> {
  await sleep(3);
  panic("another future broke");
}
async function beside(s: shared<{ s: ReadableStream<u8[]> }>): Promise<void> throws Error | TypeError {
  let reader = s.s.getReader();
  using _free = new Free(reader);
  await _free.reader.read();
  await Promise.race([_free.reader.read(), boom()]);
}
class Free {
  constructor(public reader: ReadableStreamDefaultReader<u8[]>) {}
  [Symbol.dispose](this: Mut<this>) {
    this.reader.releaseLock();
  }
}
async function main(): Promise<void> throws Error | TypeError {
  let seen = new Map<string, i64>();
  for (let i = 0; i < 200; i++) {
    const [a, b] = ReadableStream.from(quick(i % 3)).tee();
    const [x, y] = [spawn(ended(a)), spawn(ended(b))];
    const k = (await x) + " " + (await y);
    seen.set(k, (seen.get(k) ?? 0) + 1);
  }
  for (const [k, v] of seen) console.log("tee", k, v);
  const c = new TextDecoderStream();
  const out = c.readable;
  const piping = spawn(pipe(ReadableStream.from(breaks()), c.writable));
  try {
    const reader = out.getReader();
    while (true) {
      const r = await reader.read();
      if (r.done === true) break;
      console.log("read", r.value);
    }
    console.log("whole");
  } catch (e) {
    console.log("pipeTo", e.message);
  }
  try { await piping.join(); } catch (e) { console.log("task", e.message); }
  // One reader's panic beside a read isn't the stream's.
  const s = shared({ s: ReadableStream.from(slow()) });
  try { await spawn(beside(s.clone())).join(); } catch (e) { console.log("beside", e.message); }
  const again = s.s.getReader();
  const got = await again.read();
  console.log("still", got.done === false, (await again.read()).done);
}
// expect: tee failed failed 200
// expect: read abc
// expect: pipeTo the generator broke
// expect: task the generator broke
// expect: beside another future broke
// expect: still true true
// case: readable_stream_ends_after_a_raced_reader
// A read whose task another future's panic ended leaves the stream to the next reader, which finds
// the end where the source ended as it should.
async function* ends(): AsyncGenerator<u8[]> {
  yield [1 as u8];
  await sleep(20);
}
async function boom(): Promise<ReadableStreamReadResult<u8[]>> {
  await sleep(3);
  panic("another future broke");
}
class Free {
  constructor(public reader: ReadableStreamDefaultReader<u8[]>) {}
  [Symbol.dispose](this: Mut<this>) {
    this.reader.releaseLock();
  }
}
async function beside(s: shared<{ s: ReadableStream<u8[]> }>): Promise<void> throws Error | TypeError {
  using free = new Free(s.s.getReader());
  await free.reader.read();
  await Promise.race([free.reader.read(), boom()]);
}
async function main(): Promise<void> throws Error | TypeError {
  const s = shared({ s: ReadableStream.from(ends()) });
  try { await spawn(beside(s.clone())).join(); } catch (e) { console.log("beside", e.message); }
  const again = s.s.getReader();
  console.log("ended", (await again.read()).done);
}
// expect: beside another future broke
// expect: ended true
// case: readable_stream_fed_from_another_task_costs_the_same
// expect: lost 0
// expect: grew little true
// Built for debugging, a program checks the order its locks are taken in against every pair it took
// together before. Streams fed by one task and read by another leave no such pairs behind, so the
// last of many costs no more than the first.
type Controller = ReadableStreamDefaultController<i64>;
async function feed(held: shared<{ c: Lock<Controller[]> }>): Promise<void> {
  while (true) {
    const c = held.c.update((x) => x.pop());
    if (c !== null) {
      for (let i: i64 = 0; i < 9; i++) c.enqueue(i);
      c.close();
      return;
    }
    await yieldNow();
  }
}
async function rounds(): Promise<i64> throws Error | TypeError {
  let lost: i64 = 0;
  for (let i: i64 = 0; i < 8000; i++) {
    const held = shared({ c: new Lock<Controller[]>([]) });
    const kept = held.clone();
    const s = new ReadableStream<i64>({
      start: (c: Controller) => {
        kept.c.update((x) => x.push(c));
      },
    });
    const feeding = spawn(feed(held));
    const r = s.getReader();
    let got: i64 = 0;
    while (true) {
      const x = await r.read();
      if (x.done === true) break;
      got++;
    }
    await feeding;
    if (got !== 9) lost++;
  }
  return lost;
}
async function main(): Promise<void> throws Error | TypeError {
  const before = process.memoryUsage().rss as i64;
  const [a, b] = await Promise.all([spawn(rounds()), spawn(rounds())]);
  console.log("lost", a + b);
  console.log("grew little", (process.memoryUsage().rss as i64) - before < 60000000);
}
// case: readable_stream_null_chunks
// expect: [ null, 'a', null ]
// expect: null
// expect: a
// expect: null
// expect: [ null, 'a', null ]
// expect: [ null, 'a', null ]
// expect: [ null, 'a', null ]
// A null chunk is read, looped over, given to both branches of a tee, and piped.
function source(): ReadableStream<string | null> {
  return new ReadableStream<string | null>({
    start: (c: ReadableStreamDefaultController<string | null>) => {
      c.enqueue(null);
      c.enqueue("a");
      c.enqueue(null);
      c.close();
    },
  });
}
async function drain(s: ReadableStream<string | null>): Promise<(string | null)[]> throws Error | TypeError {
  const reader = s.getReader();
  let out: (string | null)[] = [];
  while (true) {
    const step = await reader.read();
    if (step.done === true) return out;
    out.push(step.value);
  }
}
async function main() {
  try {
    console.log(await drain(source()));
    for await (const x of source()) console.log(x);
    const [left, right] = source().tee();
    console.log(await drain(left));
    console.log(await drain(right));
    const got = shared({ chunks: new Lock<(string | null)[]>([]) });
    const into = got.clone();
    const sink = new WritableStream<string | null>({
      write: (chunk: string | null) => {
        into.chunks.update((all) => {
          all.push(chunk);
        });
      },
    });
    const from = source();
    await from.pipeTo(sink);
    console.log(got.chunks.update((all) => all.clone()));
  } catch (e) {
    console.log(e.message);
  }
}


// case: pull_enqueue_then_error_delivers_value_first
// expect: ok
async function main(): Promise<void> throws Error | TypeError {
  for (let i: i64 = 0; i < 200; i++) {
    const stream = new ReadableStream<i64>({
      pull: (controller: ReadableStreamDefaultController<i64>) => {
        controller.enqueue(42);
        controller.error(new Error("boom"));
      },
    });
    const reader = stream.getReader();
    const first = await reader.read();
    assert(first.done === false && first.value === 42, "first read must get enqueued value");
    let caught = false;
    try {
      await reader.read();
    } catch (_e) {
      caught = true;
    }
    assert(caught, "second read must see error");
  }
  console.log("ok");
}

// case: readable_stream_cancel
// expect: cancelled: stop
// expect: locked cancel: TypeError
async function main(): Promise<void> throws Error | TypeError {
  const cancelable = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(1);
    },
    cancel: (reason: string) => {
      console.log("cancelled:", reason);
    },
  });
  await cancelable.cancel("stop");

  const locked = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(1);
      c.close();
    },
  });
  const _reader = locked.getReader();
  try {
    await locked.cancel("blocked");
  } catch (e) {
    console.log("locked cancel:", e.name);
  }
}

// case: readable_stream_for_await_locked
// panic: this ReadableStream is locked to a reader, so 'for await' can't read it; release the reader's lock first
async function main(): Promise<void> throws Error | TypeError {
  const locked = new ReadableStream<i64>({
    start: (c: ReadableStreamDefaultController<i64>) => {
      c.enqueue(1);
      c.close();
    },
  });
  const _reader = locked.getReader();
  for await (const _x of locked) {
    console.log("unreachable");
  }
}

// case: readable_stream_enqueue_after_close
// panic: this ReadableStream is closed, so nothing more can be enqueued
async function main(): Promise<void> throws Error | TypeError {
  const closed = new ReadableStream<i64>({
    pull: (c: ReadableStreamDefaultController<i64>) => {
      c.close();
      c.enqueue(2);
    },
  });
  const r = closed.getReader();
  await r.read();
}

// case: readable_stream_concurrent_enqueue_close
// A value enqueued concurrently with close() is either read by the consumer or refused by enqueue,
// never silently dropped.
// expect: lost 0
async function main(): Promise<void> throws Error | TypeError {
  let lost = 0;
  for (let i = 0; i < 200; i++) {
    const box = shared({
      c: new Lock<ReadableStreamDefaultController<i64>[]>([]),
      accepted: new Atomic<i64>(0),
    });
    const held = box.clone();
    const stream = new ReadableStream<i64>({
      start: (c: ReadableStreamDefaultController<i64>) => {
        held.c.update((cs) => cs.push(c));
      },
    });
    const enqBox = box.clone();
    const clsBox = box.clone();
    const t1 = spawn(async () => {
      while (enqBox.c.update((cs) => cs.length === 0)) await sleep(0);
      const c = enqBox.c.update((cs) => cs[0]!.clone());
      c.enqueue(i);
      enqBox.accepted.store(1);
    });
    const t2 = spawn(async () => {
      while (clsBox.c.update((cs) => cs.length === 0)) await sleep(0);
      const c = clsBox.c.update((cs) => cs[0]!.clone());
      c.close();
    });
    let saw = false;
    for await (const x of stream) {
      if (x === i) saw = true;
    }
    try { await t1.join(); } catch (_e) {}
    await t2;
    if (box.accepted.load() === 1 && !saw) lost++;
  }
  console.log("lost", lost);
}
