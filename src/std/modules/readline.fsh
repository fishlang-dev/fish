import { keys, parseKeys, rawMode, type Key, type RawMode } from "std:cli";
import { type WriteStream } from "std:process";
import { lines } from "stdin";

export type { Key };

// A writable stream that cursor control writes ANSI escape sequences to, such as process.stdout
// or a mock stream in tests.
export interface Writable {
  write(chunk: string | u8[]): boolean;
}

// Listener invoked on each decoded keypress event: `str` is the character text for non-escape keys
// and undefined for escape and escape sequences; `key` carries the sequence, name and modifiers.
export type KeypressListener = (str: string | undefined, key: Key) => void;

// Callback passed into a DataListener so it can emit decoded `"keypress"` events onto the stream
// without creating a reference cycle back to the stream's own state.
export type KeypressEmit = (str: string | undefined, key: Key) => boolean;

// Listener invoked when raw string or byte chunks arrive on a keypress stream.
export type DataListener = (chunk: string | u8[], emit: KeypressEmit) => void;

// A readable stream that emitKeypressEvents can attach to: `onData` subscribes to incoming chunks,
// `emit` dispatches decoded `"keypress"` events, and `keypressEventsMark` atomically marks the
// stream so calling emitKeypressEvents twice on the same stream is idempotent.
export interface KeypressStream {
  onData(listener: DataListener): void;
  emit(event: string, str: string | undefined, key: Key): boolean;
  keypressEventsMark(): boolean;
}

// What createInterface takes, as Node's options are written: `input` is process.stdin, which is
// all an interface reads, and `output`, when given, is where a question is written. crlfDelay
// changes nothing, as every line already loses its "\r\n" or "\n".
export type ReadLineOptions<I> = {
  input: I;
  output?: WriteStream;
  crlfDelay?: f64;
};

class KeypressState {
  wired: Atomic<i64> = new Atomic(0);
  dataListeners: Lock<DataListener[]> = new Lock([]);
  keyListeners: Lock<KeypressListener[]> = new Lock([]);
}

// A synthetic or custom readable stream that emits `"keypress"` events when wired with
// emitKeypressEvents and fed string or byte chunks through push().
export class KeypressInput {
  #state: shared<KeypressState>;

  constructor() {
    this.#state = shared(new KeypressState());
  }

  clone(): KeypressInput {
    let copy = new KeypressInput();
    copy.#state = this.#state.clone();
    return copy;
  }

  on(event: string, listener: KeypressListener): void {
    if (event !== "keypress") return;
    this.#state.keyListeners.update((ls: Mut<KeypressListener[]>) => {
      ls.push(listener);
    });
  }

  onData(listener: DataListener): void {
    this.#state.dataListeners.update((ls: Mut<DataListener[]>) => {
      ls.push(listener);
    });
  }

  emit(event: string, str: string | undefined, key: Key): boolean {
    if (event !== "keypress") return false;
    let called = false;
    this.#state.keyListeners.update((ls: Mut<KeypressListener[]>) => {
      for (const fn of ls) {
        fn(str, key.clone());
        called = true;
      }
    });
    return called;
  }

  push(chunk: string | u8[]): void {
    this.#state.dataListeners.update((ls: Mut<DataListener[]>) => {
      for (const fn of ls) {
        const self = this.clone();
        fn(
          typeof chunk === "string" ? chunk : chunk.clone(),
          move (str: string | undefined, key: Key) =>
            self.emit("keypress", str, key),
        );
      }
    });
  }

  keypressEventsMark(): boolean {
    return this.#state.wired.exchange(1) === 0;
  }
}

class RawRestore {
  #raw: shared<RawMode[]>;
  constructor(raw: shared<RawMode[]>) {
    this.#raw = raw;
  }
  [Symbol.dispose](this: Mut<this>): void {
    this.#raw.update((rs: Mut<RawMode[]>) => {
      while (rs.length > 0) rs.pop();
    });
  }
}

class InterfaceState {
  closed: Atomic<i64> = new Atomic(0);
  wired: Atomic<i64> = new Atomic(0);
  dataListeners: Lock<DataListener[]> = new Lock([]);
  keyListeners: Lock<KeypressListener[]> = new Lock([]);
}

// Node's readline.Interface over standard input, with its lines read through readLine's buffer,
// so other readers of standard input can be mixed with it.
export class Interface {
  output: WriteStream | null;
  closed: Atomic<i64>;
  #state: shared<InterfaceState>;
  #raw: shared<RawMode[]>;

  constructor(output: WriteStream | null) {
    this.output = output;
    this.closed = new Atomic(0);
    this.#state = shared(new InterfaceState());
    this.#raw = shared<RawMode[]>([]);
  }

  clone(): Interface {
    let copy = new Interface(null);
    copy.#state = this.#state.clone();
    copy.#raw = this.#raw.clone();
    return copy;
  }

  // Writes the query to the output, reads the next line and calls back with it, waiting on this
  // thread as prompt() does, so the callback can close the interface it was asked through. Input
  // that has ended never calls back.
  question(query: string, callback: (answer: string) => void): void {
    assert(
      this.closed.load() === 0 && this.#state.closed.load() === 0,
      "this readline interface was closed, so it can't ask a question; ask before calling close()",
    );
    if (this.output !== null) this.output.write(query);
    const line = __stdinTake(0);
    if (line === null) return;
    let end = line.length;
    if (end > 0 && line[end - 1] === 10) end--;
    if (end > 0 && line[end - 1] === 13) end--;
    callback(new TextDecoder().decode(line.slice(0, end as i64)));
  }

  on(event: string, listener: KeypressListener): void {
    if (event !== "keypress") return;
    this.#state.keyListeners.update((ls: Mut<KeypressListener[]>) => {
      ls.push(listener);
    });
  }

  emit(event: string, str: string | undefined, key: Key): boolean {
    if (event !== "keypress") return false;
    let called = false;
    this.#state.keyListeners.update((ls: Mut<KeypressListener[]>) => {
      for (const fn of ls) {
        fn(str, key.clone());
        called = true;
      }
    });
    return called;
  }

  // Subscribes to chunks read for this interface and enters std:cli's rawMode() when standard
  // input is a terminal. Drive standard input key events with `await rl.readKeypresses()`.
  onData(listener: DataListener): void {
    this.#state.dataListeners.update((ls: Mut<DataListener[]>) => {
      ls.push(listener);
    });
    this.#enterRawMode();
  }

  #enterRawMode(): void {
    let active = false;
    this.#raw.update((rs: Mut<RawMode[]>) => {
      active = rs.length > 0;
    });
    if (active) return;
    try {
      const guard = rawMode();
      this.#raw.update((rs: Mut<RawMode[]>) => {
        rs.push(guard);
      });
    } catch (_e) {
      // Standard input is not a terminal; keys() still reads and parses piped bytes.
    }
  }

  // Reads standard input through std:cli's rawMode() (when stdin is a TTY) and keys(),
  // delivering each key through any registered data listeners (wired by emitKeypressEvents) until
  // standard input ends or close() is called, then restores the terminal even on error or cancel.
  async readKeypresses(): Promise<void> {
    this.#enterRawMode();
    using _restore = new RawRestore(this.#raw.clone());
    for await (const k of keys()) {
      if (this.#state.closed.load() !== 0) break;
      const seq = k.sequence;
      this.#state.dataListeners.update((ls: Mut<DataListener[]>) => {
        for (const fn of ls) {
          const self = this.clone();
          fn(
            seq,
            move (str: string | undefined, key: Key) =>
              self.emit("keypress", str, key),
          );
        }
      });
    }
  }

  keypressEventsMark(): boolean {
    return this.#state.wired.exchange(1) === 0;
  }

  close(): void {
    this.closed.store(1);
    this.#state.closed.store(1);
    this.#raw.update((rs: Mut<RawMode[]>) => {
      while (rs.length > 0) rs.pop();
    });
  }

  // What 'for await' over the interface reads: each line of standard input until it ends.
  __lines(): AsyncGenerator<string> {
    return lines();
  }
}

export function createInterface<I>(options: ReadLineOptions<I>): Interface {
  return new Interface(options.output ?? null);
}

// Converts an i64 or f64 coordinate or delta to a truncated finite i64, or null when non-finite.
function finiteInt(n: i64 | f64): i64 | null {
  const s = JSON.stringify(n);
  if (s === "null") return null;
  const f = parseFloat(s);
  if (f === null || !Number.isFinite(f)) return null;
  return Math.trunc(f) as i64;
}

// Clears the current line of `stream` in a direction relative to the cursor:
// negative clears to the left, positive to the right, and 0 clears the entire line.
export function clearLine<S extends Writable>(
  stream: Ref<S>,
  dir: i64 | f64,
  callback?: () => void,
): boolean {
  const d = finiteInt(dir) ?? 0;
  const seq = d < 0 ? "\x1b[1K" : d > 0 ? "\x1b[0K" : "\x1b[2K";
  const ok = stream.write(seq);
  if (callback !== undefined) callback();
  return ok;
}

// Clears `stream` from the current position of the cursor down.
export function clearScreenDown<S extends Writable>(
  stream: Ref<S>,
  callback?: () => void,
): boolean {
  const ok = stream.write("\x1b[0J");
  if (callback !== undefined) callback();
  return ok;
}

// Moves the cursor to the specified 0-based position in `stream`. When `y` is omitted or null,
// moves horizontally to column `x`; otherwise moves to row `y`, column `x`. Negative or
// non-finite coordinates clamp to 0. Also accepts (stream, x, callback).
export function cursorTo<S extends Writable>(
  stream: Ref<S>,
  x: i64 | f64,
  y?: i64 | f64 | null | (() => void),
  callback?: () => void,
): boolean {
  const xi = finiteInt(x);
  const col = xi === null || xi < 0 ? 0 : xi;
  if (typeof y === "function") {
    const ok = stream.write(`\x1b[${col + 1}G`);
    y();
    return ok;
  }
  let seq = "";
  if (y === undefined || y === null) {
    seq = `\x1b[${col + 1}G`;
  } else {
    const yi = finiteInt(y);
    const row = yi === null || yi < 0 ? 0 : yi;
    seq = `\x1b[${row + 1};${col + 1}H`;
  }
  const ok = stream.write(seq);
  if (callback !== undefined) callback();
  return ok;
}

// Moves the cursor relative to its current position in `stream`. Zero or non-finite deltas are
// skipped; when both are zero, nothing is written and the callback still runs.
export function moveCursor<S extends Writable>(
  stream: Ref<S>,
  dx: i64 | f64,
  dy: i64 | f64,
  callback?: () => void,
): boolean {
  const x = finiteInt(dx) ?? 0;
  const y = finiteInt(dy) ?? 0;
  let data = "";
  if (x < 0) data += `\x1b[${-x}D`;
  else if (x > 0) data += `\x1b[${x}C`;
  if (y < 0) data += `\x1b[${-y}A`;
  else if (y > 0) data += `\x1b[${y}B`;
  const ok = data === "" ? true : stream.write(data);
  if (callback !== undefined) callback();
  return ok;
}

const MAX_ESCAPE_LEN: i64 = 64;

// Splits off a trailing incomplete CSI (`\x1b[` + parameter bytes) or SS3 (`\x1bO`) sequence so
// escape sequences split across separate writes decode into one Key. A lone `\x1b` is emitted at
// once as escape, and an incomplete CSI sequence at or past MAX_ESCAPE_LEN is flushed rather than
// buffered unboundedly.
function splitIncompleteEscape(text: string): [string, string] {
  const n = text.length as i64;
  let i = n - 1;
  while (i >= 0) {
    const code = text.charCodeAt(i as usize);
    if (code >= 0x20 && code <= 0x3f) {
      i--;
      continue;
    }
    break;
  }
  if (i >= 1 && text.charAt(i) === "[" && text.charAt(i - 1) === "\x1b") {
    if (n - (i - 1) >= MAX_ESCAPE_LEN) return [text, ""];
    return [text.slice(0, i - 1), text.slice(i - 1)];
  }
  if (n >= 2 && text.charAt(n - 1) === "O" && text.charAt(n - 2) === "\x1b") {
    return [text.slice(0, n - 2), text.slice(n - 2)];
  }
  return [text, ""];
}

function keypressString(key: Ref<Key>): string | undefined {
  return key.sequence.startsWith("\x1b") ? undefined : key.sequence;
}

// Causes `stream` to begin emitting `"keypress"` events corresponding to its input, decoding
// incoming strings and UTF-8 bytes through std:cli's parseKeys (and using std:cli's rawMode and
// keys when attached to an Interface over stdin). Calling it more than once on the same stream
// does nothing.
export function emitKeypressEvents<S extends KeypressStream>(
  stream: Ref<S>,
  iface?: Interface,
): void {
  if (!stream.keypressEventsMark()) return;
  const forwarded = iface !== undefined ? iface : null;
  const pending = shared({ buf: new Lock<string[]>([""]) });
  const decoder = new TextDecoder();
  stream.onData(move (chunk: string | u8[], emit: KeypressEmit) => {
    const piece =
      typeof chunk === "string"
        ? chunk
        : decoder.decode(chunk, { stream: true });
    let ready = "";
    pending.buf.update((b: Mut<string[]>) => {
      const combined = b[0] + piece;
      const [done, rest] = splitIncompleteEscape(combined);
      ready = done;
      b[0] = rest;
    });
    if (ready === "") return;
    for (const k of parseKeys(ready)) {
      const str = keypressString(k);
      emit(str, k.clone());
      if (forwarded !== null) forwarded.emit("keypress", str, k.clone());
    }
  });
}
