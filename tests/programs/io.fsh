// case: io_read_line
// expect: "ab"
// expect: "cde"
// expect: ""
// expect: "f"
// expect: end
// Lines cross chunk and buffer boundaries; "\r\n" and "\n" both end one, and the last needs none.
import { BufReader } from "std:io";
class Chunks {
  parts: string[];
  constructor(parts: string[]) {
    this.parts = parts;
  }
  async read(this: Mut<this>, max: i64): Promise<u8[] | IoError> {
    const p = this.parts.shift();
    if (p === null) return [];
    return new TextEncoder().encode(p);
  }
}
async function main(): Promise<void> throws IoError {
  let r = new BufReader(new Chunks(["ab\r\ncd", "e\n\nf"]), 4);
  while (true) {
    const line = await r.readLine();
    if (line === null) break;
    console.log(JSON.stringify(line));
  }
  console.log("end");
}
// case: io_read_until_exact
// expect: 1234 567
// expect: ERR_STREAM_PREMATURE_CLOSE the stream ended after 1 of 5 bytes
// expect: 0
// readUntil keeps the delimiter; readExact throws when the stream ends first, and the end reads empty.
import { BufReader } from "std:io";
class Chunks {
  parts: string[];
  constructor(parts: string[]) {
    this.parts = parts;
  }
  async read(this: Mut<this>, max: i64): Promise<u8[] | IoError> {
    const p = this.parts.shift();
    if (p === null) return [];
    return new TextEncoder().encode(p);
  }
}
async function main(): Promise<void> throws IoError {
  let r = new BufReader(new Chunks(["12345", "678"]), 3);
  const four = await r.readExact(4);
  const upTo7 = await r.readUntil(55);
  console.log(new TextDecoder().decode(four), new TextDecoder().decode(upTo7));
  try {
    await r.readExact(5);
  } catch (e) {
    console.log(e.code, e.message);
  }
  const rest = await r.readUntil(10);
  console.log(rest.length);
}
// case: io_reader_error
// expect: caught boom
// An error a Reader gives as a value is thrown by the BufReader.
import { BufReader } from "std:io";
class Broken {
  async read(max: i64): Promise<u8[] | IoError> {
    return new IoError("boom");
  }
}
async function main(): Promise<void> {
  let r = new BufReader(new Broken());
  try {
    await r.readLine();
  } catch (e) {
    console.log("caught", e.message);
  }
}
// case: io_buf_writer
// expect: 1
// expect: ["abcdefgh","0123456789","z"]
// Small writes gather into one; a write as large as the buffer goes straight through, and
// 'await using' flushes what is left.
import { BufWriter } from "std:io";
type Log = shared<{ writes: Lock<string[]> }>;
class Sink {
  log: Log;
  constructor(log: Log) {
    this.log = log;
  }
  async write(bytes: u8[]): Promise<IoError | null> {
    const s = new TextDecoder().decode(bytes);
    this.log.writes.update((w) => w.push(s));
    return null;
  }
}
async function main(): Promise<void> throws IoError {
  const log: Log = shared({ writes: new Lock<string[]>([]) });
  {
    await using w = new BufWriter(new Sink(log.clone()), 8);
    await w.write("abc");
    await w.write("def");
    await w.write("gh");
    await w.write("0123456789");
    await w.write("z");
    console.log(w.buffered);
  }
  console.log(JSON.stringify(log.writes.update((w) => w.slice(0))));
}
// case: io_file
// expect: ["one","two",null]
// A file written through a BufWriter and read back through a BufReader.
import { BufReader, BufWriter, FileIo } from "std:io";
import { open } from "std:fs/promises";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-io-"));
  const path = join(dir, "lines.txt");
  const out = await open(path, "w");
  let w = new BufWriter(new FileIo(out.clone()));
  await w.write("one\ntwo\n");
  await w.flush();
  await out.close();
  const back = await open(path);
  let r = new BufReader(new FileIo(back));
  let lines: (string | null)[] = [];
  for (let i = 0; i < 3; i++) {
    const line = await r.readLine();
    lines.push(line);
  }
  console.log(JSON.stringify(lines));
  rmSync(dir, { recursive: true });
}
// case: io_tcp
// expect: ["x","y",null]
// A socket read and written through TcpIo.
import { BufReader, BufWriter, TcpIo } from "std:io";
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const server = spawn(async () => {
    const c = await listener.accept();
    await using w = new BufWriter(new TcpIo(c));
    await w.write("x\ny\n");
  });
  const conn = await TcpStream.connect("127.0.0.1", port);
  let r = new BufReader(new TcpIo(conn));
  let lines: (string | null)[] = [];
  for (let i = 0; i < 3; i++) {
    const line = await r.readLine();
    lines.push(line);
  }
  console.log(JSON.stringify(lines));
  await server;
}
// case: io_web_streams
// expect: ["hello","world",null]
// expect: ["abcd","e"]
// A ReadableStream of byte chunks read by lines, and a WritableStream written through a buffer.
import { BufReader, BufWriter, StreamReader, StreamWriter } from "std:io";
async function* parts(): AsyncGenerator<u8[]> {
  yield new TextEncoder().encode("hello\nwor");
  yield new TextEncoder().encode("ld\n");
}
async function main(): Promise<void> throws IoError | TypeError {
  let r = new BufReader(new StreamReader(ReadableStream.from(parts())));
  let lines: (string | null)[] = [];
  for (let i = 0; i < 3; i++) {
    const line = await r.readLine();
    lines.push(line);
  }
  console.log(JSON.stringify(lines));
  const chunks = shared({ seen: new Lock<string[]>([]) });
  const seen = chunks.clone();
  const ws = new WritableStream<u8[]>({ write: (c: u8[]) => { seen.seen.update((s) => s.push(new TextDecoder().decode(c))); } });
  let w = new BufWriter(new StreamWriter(ws), 4);
  await w.write("ab");
  await w.write("cd");
  await w.write("e");
  await w.flush();
  console.log(JSON.stringify(chunks.seen.update((s) => s.slice(0))));
}

// case: buf_reader_dropped_while_waiting
// expect: timeout
// expect: [hello]
// expect: timeout
// expect: [world!]
// A line or an exact count dropped part way keeps what it had read for the next read.
import { BufReader } from "std:io";
class Slow {
  parts: string[] = ["he", "llo\n", "wor", "ld!"];
  waits: boolean = false;
  async read(this: Mut<this>, _max: i64): Promise<u8[] | IoError> {
    if (this.waits) await sleep(40);
    const part = this.parts.shift();
    this.waits = !this.waits;
    return new TextEncoder().encode(part ?? "");
  }
}

async function late(): Promise<string | null> {
  await sleep(5);
  return "timeout";
}

async function exact(
  r: Mut<BufReader<Slow>>,
): Promise<string | null> throws IoError {
  const bytes = await r.readExact(6);
  return new TextDecoder().decode(bytes);
}

async function main(): Promise<void> throws IoError {
  let r = new BufReader(new Slow());
  console.log(await Promise.race([r.readLine(), late()]));
  const line = await r.readLine();
  console.log(`[${line ?? "none"}]`);
  console.log(await Promise.race([exact(r), late()]));
  const word = await exact(r);
  console.log(`[${word ?? "none"}]`);
}
// case: io_buf_writer_cancelled
// expect: ab
// expect: stopped
// expect: an earlier write was cancelled part way, so how much of it was written isn't known
// expect: ECANCELED
// After a flush cancelled part way, a write fails rather than lose or repeat bytes.
import { BufWriter } from "std:io";
class Slow {
  async write(bytes: u8[]): Promise<IoError | null> {
    console.log(new TextDecoder().decode(bytes.slice(0, 2)));
    await sleep(200);
    console.log(new TextDecoder().decode(bytes.slice(2)));
    return null;
  }
}
async function flushed(w: Mut<BufWriter<Slow>>): Promise<string> throws IoError {
  await w.flush();
  return "flushed";
}
async function stop(): Promise<string> {
  await sleep(20);
  return "stopped";
}
async function main(): Promise<void> throws IoError {
  let w = new BufWriter(new Slow());
  await w.write("abcd");
  const first = await Promise.race([flushed(w), stop()]);
  console.log(first);
  try {
    await w.write("ef");
  } catch (e) {
    console.log(e.message);
  }
  try {
    await w.flush();
  } catch (e) {
    console.log(e.code);
  }
}
// case: io_file_read_that_lost_a_race
// expect: dropped
// expect: one
// expect: two
import { BufReader, FileIo } from "std:io";
import { open } from "std:fs/promises";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
async function next(
  r: Mut<BufReader<FileIo>>,
): Promise<string> throws IoError {
  const line = await r.readLine();
  return line ?? "end";
}
async function late(): Promise<string> {
  return "dropped";
}
async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-io-"));
  const path = join(dir, "lines.txt");
  writeFileSync(path, "one\ntwo\n");
  const file = await open(path);
  let r = new BufReader(new FileIo(file));
  const first = await Promise.race([next(r), late()]);
  console.log(first);
  await sleep(30);
  const a = await next(r);
  console.log(a);
  const b = await next(r);
  console.log(b);
  rmSync(dir, { recursive: true });
}
