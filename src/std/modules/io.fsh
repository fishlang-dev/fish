import { type FileHandle } from "std:fs/promises";

// A source of bytes: up to max of them, an empty array at the end of the stream. The error is a
// value, since an interface's async method can't declare what it throws.
export interface Reader {
  read(max: i64): Promise<u8[] | IoError>;
}

// A sink of bytes: all of them written, or the error that stopped it.
export interface Writer {
  write(bytes: u8[]): Promise<IoError | null>;
}

const IO_CAPACITY = 8192;

// Reads a Reader through a buffer, as Rust's BufReader does, so lines and delimited chunks cost
// one read of the source per buffer rather than one per byte. Itself a Reader, buffered bytes first.
export class BufReader<R extends Reader> {
  private inner: R;
  private buf: u8[] = [];
  private pos: i64 = 0;
  readonly capacity: i64;

  constructor(inner: R, capacity: i64 = IO_CAPACITY) {
    this.inner = inner;
    this.capacity = capacity < 1 ? 1 : capacity;
  }

  // Refills an empty buffer from the source; false at the end of the stream.
  private async fill(this: Mut<this>): Promise<boolean> throws IoError {
    if (this.pos < (this.buf.length as i64)) return true;
    const more = await this.more();
    return more;
  }

  // One more read of the source onto the end of the buffer; false at the end of the stream. What
  // a longer read has so far stays buffered, so one dropped while it waits has lost nothing.
  private async more(this: Mut<this>): Promise<boolean> throws IoError {
    const got = await this.inner.read(this.capacity);
    if (got instanceof IoError) throw got;
    if (got.length === 0) return false;
    this.buf.splice(0, this.pos);
    this.pos = 0;
    for (const b of got) this.buf.push(b);
    return true;
  }

  // Takes up to n buffered bytes.
  private take(this: Mut<this>, n: i64): u8[] {
    const end = Math.min(this.pos + n, this.buf.length as i64);
    const out = this.buf.slice(this.pos, end);
    this.pos = end;
    return out;
  }

  // The bytes up to and including the next `byte`, or to the end of the stream when there is
  // none; empty only at the end.
  async readUntil(this: Mut<this>, byte: u8): Promise<u8[]> throws IoError {
    let seen: i64 = 0;
    while (true) {
      const at = this.buf.indexOf(byte, this.pos + seen);
      if (at >= 0) return this.take(at - this.pos + 1);
      seen = (this.buf.length as i64) - this.pos;
      const more = await this.more();
      if (!more) return this.take(seen);
    }
  }

  // The next line as UTF-8 without its "\n" or "\r\n", or null at the end of the stream.
  async readLine(this: Mut<this>): Promise<string | null> throws IoError {
    let line = await this.readUntil(10);
    if (line.length === 0) return null;
    if (line[line.length - 1] === 10) {
      line.pop();
      if (line.length > 0 && line[line.length - 1] === 13) line.pop();
    }
    return new TextDecoder().decode(line);
  }

  // Exactly n bytes. A stream ending first throws ERR_STREAM_PREMATURE_CLOSE, the bytes read
  // before it consumed.
  async readExact(this: Mut<this>, n: i64): Promise<u8[]> throws IoError {
    while ((this.buf.length as i64) - this.pos < n) {
      const more = await this.more();
      if (!more) {
        const short = this.take(n);
        let e = new IoError(
          `the stream ended after ${short.length} of ${n} bytes`,
        );
        e.code = "ERR_STREAM_PREMATURE_CLOSE";
        throw e;
      }
    }
    return this.take(Math.max(n, 0));
  }

  // Up to max bytes: what is buffered, or one read of the source when nothing is.
  async read(this: Mut<this>, max: i64): Promise<u8[] | IoError> {
    try {
      const more = await this.fill();
      if (!more) return [];
      return this.take(max);
    } catch (e) {
      return e;
    }
  }
}

// Gathers small writes into one write of the Writer per buffer, as Rust's BufWriter does. A write
// at least as large as the buffer goes straight through. A write or flush cancelled part way leaves
// no telling how much the Writer took, so those after it fail rather than lose or repeat bytes. `await using` flushes at the end of its
// scope; a plain drop can't wait for a write, so call flush() before one.
export class BufWriter<W extends Writer> {
  private inner: W;
  private buf: u8[] = [];
  // Whether a write to the Writer is under way, which stays so when its caller stops waiting.
  private sending: boolean = false;
  readonly capacity: i64;

  constructor(inner: W, capacity: i64 = IO_CAPACITY) {
    this.inner = inner;
    this.capacity = capacity < 1 ? 1 : capacity;
  }

  // Buffers the bytes, or a string's UTF-8, writing the buffer out first when they don't fit.
  async write(
    this: Mut<this>,
    data: u8[] | string,
  ): Promise<void> throws IoError {
    const bytes =
      typeof data === "string" ? new TextEncoder().encode(data) : data;
    this.whole();
    if ((this.buf.length as i64) + (bytes.length as i64) > this.capacity)
      await this.flush();
    if ((bytes.length as i64) >= this.capacity) {
      await this.send(bytes);
      return;
    }
    for (const b of bytes) this.buf.push(b);
  }

  // Writes out what is buffered.
  async flush(this: Mut<this>): Promise<void> throws IoError {
    this.whole();
    if (this.buf.length === 0) return;
    const out = this.buf.splice(0, this.buf.length as i64);
    await this.send(out);
  }

  private whole(): void throws IoError {
    if (!this.sending) return;
    let e = new IoError(
      "an earlier write was cancelled part way, so how much of it was written isn't known",
    );
    e.code = "ECANCELED";
    throw e;
  }

  private async send(this: Mut<this>, out: u8[]): Promise<void> throws IoError {
    this.sending = true;
    const failed = await this.inner.write(out);
    this.sending = false;
    if (failed !== null) throw failed;
  }

  // Bytes buffered and not yet written.
  get buffered(): usize {
    return this.buf.length;
  }

  // Flushes, dropping an error as Rust's BufWriter does on drop; flush() first to see it.
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    try {
      await this.flush();
    } catch (_e) {
      return;
    }
  }
}

// A TcpStream as a Reader and a Writer. Clone the stream for a second one, to read and write
// through separate buffers.
export class TcpIo {
  private conn: TcpStream;

  constructor(conn: TcpStream) {
    this.conn = conn;
  }

  async read(max: i64): Promise<u8[] | IoError> {
    try {
      return await this.conn.read(max);
    } catch (e) {
      return e;
    }
  }

  async write(bytes: u8[]): Promise<IoError | null> {
    try {
      await this.conn.write(bytes);
      return null;
    } catch (e) {
      return e;
    }
  }
}

// A UnixStream as a Reader and a Writer, as TcpIo is for TCP.
export class UnixIo {
  private conn: UnixStream;

  constructor(conn: UnixStream) {
    this.conn = conn;
  }

  async read(max: i64): Promise<u8[] | IoError> {
    try {
      return await this.conn.read(max);
    } catch (e) {
      return e;
    }
  }

  async write(bytes: u8[]): Promise<IoError | null> {
    try {
      await this.conn.write(bytes);
      return null;
    } catch (e) {
      return e;
    }
  }
}

// An open FileHandle as a Reader and a Writer, at the file's own position.
export class FileIo {
  private file: FileHandle;

  constructor(file: FileHandle) {
    this.file = file;
  }

  async read(max: i64): Promise<u8[] | IoError> {
    try {
      let buf: u8[] = new Array(max < 0 ? 0 : max).fill(0 as u8);
      const r = await this.file.read(buf, 0, max, null);
      return buf.slice(0, r.bytesRead);
    } catch (e) {
      return e;
    }
  }

  // A file write may take fewer bytes than given, so it repeats until all are written.
  async write(bytes: u8[]): Promise<IoError | null> {
    try {
      let from = 0;
      while (from < (bytes.length as i64)) {
        const rest = bytes.slice(from);
        const n = rest.length as i64;
        const r = await this.file.write(rest, 0, n, null);
        from += r.bytesWritten;
      }
      return null;
    } catch (e) {
      return e;
    }
  }
}

// A ReadableStream of byte chunks as a Reader, holding its reader's lock. A chunk larger than
// max is handed out over several reads.
export class StreamReader {
  private reader: ReadableStreamDefaultReader<u8[]>;
  private rest: u8[];

  constructor(stream: ReadableStream<u8[]>) throws TypeError {
    const reader = stream.getReader();
    this.reader = reader;
    this.rest = [];
  }

  async read(this: Mut<this>, max: i64): Promise<u8[] | IoError> {
    try {
      while (this.rest.length === 0) {
        const r = await this.reader.read();
        if (r.done === true) return [];
        this.rest = r.value;
      }
      return this.rest.splice(0, max);
    } catch (e) {
      return new IoError(e.message);
    }
  }
}

// A WritableStream of byte chunks as a Writer, holding its writer's lock; each write is one chunk.
export class StreamWriter {
  private writer: WritableStreamDefaultWriter<u8[]>;

  constructor(stream: WritableStream<u8[]>) throws TypeError {
    const writer = stream.getWriter();
    this.writer = writer;
  }

  async write(bytes: u8[]): Promise<IoError | null> {
    try {
      await this.writer.write(bytes);
      return null;
    } catch (e) {
      return new IoError(e.message);
    }
  }

  // Ends the stream, running its sink's close.
  async close(): Promise<void> throws TypeError {
    await this.writer.close();
  }
}
