// Unit tests for node:readline cursor control and emitKeypressEvents.
import {
  clearLine,
  clearScreenDown,
  createInterface,
  cursorTo,
  emitKeypressEvents,
  KeypressInput,
  moveCursor,
  type DataListener,
  type Key,
  type KeypressEmit,
  type KeypressListener,
} from "../../src/std/modules/readline.fsh";
import { same } from "./support.fsh";

class MockWriteState {
  chunks: Lock<string[]> = new Lock([]);
  ok: boolean;

  constructor(ok: boolean) {
    this.ok = ok;
  }
}

class MockWritable {
  #state: shared<MockWriteState>;

  constructor(ok: boolean = true) {
    this.#state = shared(new MockWriteState(ok));
  }

  write(chunk: string | u8[]): boolean {
    const text =
      typeof chunk === "string" ? chunk : new TextDecoder().decode(chunk);
    this.#state.chunks.update((cs: Mut<string[]>) => {
      cs.push(text);
    });
    return this.#state.ok;
  }

  joined(): string {
    let out = "";
    this.#state.chunks.update((cs: Mut<string[]>) => {
      out = cs.join("");
    });
    return out;
  }

  count(): usize {
    let n: usize = 0;
    this.#state.chunks.update((cs: Mut<string[]>) => {
      n = cs.length;
    });
    return n;
  }
}

test("clearLine writes the ANSI erase sequence for dir < 0, 0, > 0, calls callback, and returns write result", () => {
  const left = new MockWritable();
  const called = shared({ n: new Atomic(0) });
  const c1 = called.clone();
  assert(
    clearLine(left, -1, () => {
      c1.n.add(1);
    }),
    "clearLine(-1) returns true",
  );
  same(left.joined(), "\x1b[1K", "dir -1");
  same(`${called.n.load()}`, "1", "callback called once");

  const leftNeg = new MockWritable();
  assert(clearLine(leftNeg, -5), "clearLine(-5) returns true");
  same(leftNeg.joined(), "\x1b[1K", "dir -5");

  const whole = new MockWritable();
  assert(clearLine(whole, 0), "clearLine(0) returns true");
  same(whole.joined(), "\x1b[2K", "dir 0");

  const right = new MockWritable();
  assert(clearLine(right, 1), "clearLine(1) returns true");
  same(right.joined(), "\x1b[0K", "dir 1");

  const backpressure = new MockWritable(false);
  const bpCalled = shared({ n: new Atomic(0) });
  const c2 = bpCalled.clone();
  assert(
    !clearLine(backpressure, 1, () => {
      c2.n.add(1);
    }),
    "clearLine propagates false from stream.write",
  );
  same(backpressure.joined(), "\x1b[0K", "backpressure still wrote sequence");
  same(`${bpCalled.n.load()}`, "1", "backpressure callback still ran");
});

test("clearScreenDown writes CSI 0 J, invokes callback, and returns write result", () => {
  const out = new MockWritable();
  const called = shared({ n: new Atomic(0) });
  const c1 = called.clone();
  assert(
    clearScreenDown(out, () => {
      c1.n.add(1);
    }),
    "clearScreenDown returns true",
  );
  same(out.joined(), "\x1b[0J", "clearScreenDown escape");
  same(`${called.n.load()}`, "1", "callback ran");

  const bp = new MockWritable(false);
  assert(!clearScreenDown(bp), "clearScreenDown propagates false");
  same(bp.joined(), "\x1b[0J", "backpressure escape");
});

test("cursorTo writes column-only and row/column ANSI escapes, handles (stream, x, callback) and clamps negative/non-finite", () => {
  const colOnly = new MockWritable();
  assert(cursorTo(colOnly, 0), "cursorTo(0)");
  same(colOnly.joined(), "\x1b[1G", "col 0");

  const col5 = new MockWritable();
  const cbCount = shared({ n: new Atomic(0) });
  const c1 = cbCount.clone();
  assert(
    cursorTo(col5, 5, () => {
      c1.n.add(1);
    }),
    "cursorTo(5, cb)",
  );
  same(col5.joined(), "\x1b[6G", "col 5");
  same(`${cbCount.n.load()}`, "1", "callback as 3rd arg ran");

  const colNull = new MockWritable();
  const c2 = cbCount.clone();
  assert(
    cursorTo(colNull, 4, null, () => {
      c2.n.add(1);
    }),
    "cursorTo(4, null, cb)",
  );
  same(colNull.joined(), "\x1b[5G", "col 4 with null y");
  same(`${cbCount.n.load()}`, "2", "callback as 4th arg with null y ran");

  const xy = new MockWritable();
  const c3 = cbCount.clone();
  assert(
    cursorTo(xy, 5, 3, () => {
      c3.n.add(1);
    }),
    "cursorTo(5, 3, cb)",
  );
  same(xy.joined(), "\x1b[4;6H", "x=5, y=3");
  same(`${cbCount.n.load()}`, "3", "callback as 4th arg ran");

  const clamped = new MockWritable();
  cursorTo(clamped, -4);
  cursorTo(clamped, -2, -7);
  cursorTo(clamped, Number.NaN);
  cursorTo(clamped, Number.POSITIVE_INFINITY, Number.NEGATIVE_INFINITY);
  cursorTo(clamped, 3.9, 2.7);
  same(
    clamped.joined(),
    "\x1b[1G\x1b[1;1H\x1b[1G\x1b[1;1H\x1b[3;4H",
    "negative, non-finite, and fractional coordinates",
  );

  const bp = new MockWritable(false);
  assert(!cursorTo(bp, 1, 2), "cursorTo propagates false");
});

test("moveCursor writes directional ANSI escapes, skips zero and non-finite deltas, and invokes callback", () => {
  const right = new MockWritable();
  assert(moveCursor(right, 3, 0), "move right");
  same(right.joined(), "\x1b[3C", "dx=3, dy=0");

  const left = new MockWritable();
  assert(moveCursor(left, -4, 0), "move left");
  same(left.joined(), "\x1b[4D", "dx=-4, dy=0");

  const down = new MockWritable();
  assert(moveCursor(down, 0, 2), "move down");
  same(down.joined(), "\x1b[2B", "dx=0, dy=2");

  const up = new MockWritable();
  assert(moveCursor(up, 0, -5), "move up");
  same(up.joined(), "\x1b[5A", "dx=0, dy=-5");

  const diag = new MockWritable();
  const called = shared({ n: new Atomic(0) });
  const c1 = called.clone();
  assert(
    moveCursor(diag, 3, -2, () => {
      c1.n.add(1);
    }),
    "move diagonal",
  );
  same(diag.joined(), "\x1b[3C\x1b[2A", "dx=3, dy=-2");
  same(`${called.n.load()}`, "1", "callback ran");

  const diag2 = new MockWritable();
  assert(moveCursor(diag2, -1, 4), "move left+down");
  same(diag2.joined(), "\x1b[1D\x1b[4B", "dx=-1, dy=4");

  const zero = new MockWritable();
  const zeroCb = shared({ n: new Atomic(0) });
  const c2 = zeroCb.clone();
  assert(
    moveCursor(zero, 0, 0, () => {
      c2.n.add(1);
    }),
    "move(0, 0) returns true",
  );
  same(`${zero.count()}`, "0", "move(0, 0) writes nothing");
  same(`${zeroCb.n.load()}`, "1", "move(0, 0) still calls callback");

  const nonFinite = new MockWritable();
  assert(
    moveCursor(nonFinite, Number.NaN, Number.POSITIVE_INFINITY),
    "non-finite deltas",
  );
  same(`${nonFinite.count()}`, "0", "non-finite deltas write nothing");

  const bp = new MockWritable(false);
  assert(!moveCursor(bp, 1, 0), "moveCursor propagates false");
});

type RecordedKey = {
  str: string | undefined;
  key: Key;
};

function describeKey(r: Ref<RecordedKey>): string {
  const s = r.str === undefined ? "undefined" : JSON.stringify(r.str!);
  return `${s}|${r.key.name}|c=${r.key.ctrl}|m=${r.key.meta}|s=${r.key.shift}`;
}

test("emitKeypressEvents decodes printable, ctrl, meta, arrow, function keys, and UTF-8 bytes", () => {
  const input = new KeypressInput();
  const seen = shared({ list: new Lock<RecordedKey[]>([]) });
  const sink = seen.clone();
  input.on("keypress", move (str: string | undefined, key: Key) => {
    sink.list.update((items: Mut<RecordedKey[]>) => {
      items.push({ str, key });
    });
  });

  emitKeypressEvents(input);

  // Printable, uppercase, space, ctrl+c, return, enter, tab, backspace, escape, meta+x
  input.push("aZ \x03\r\n\t\x7f\x1b");
  input.push("\x1bx");
  // Arrow keys, ctrl+right, delete, pageup, f1, f5, shift+tab
  input.push("\x1b[A\x1b[B\x1b[C\x1b[D\x1b[1;5C\x1b[3~\x1b[5~\x1bOP\x1b[15~\x1b[Z");
  // UTF-8 bytes (emoji)
  input.push(new TextEncoder().encode("😀"));

  let got: string[] = [];
  seen.list.update((items: Mut<RecordedKey[]>) => {
    for (const r of items) got.push(describeKey(r));
  });

  const expected = [
    `"a"|a|c=false|m=false|s=false`,
    `"Z"|z|c=false|m=false|s=true`,
    `" "|space|c=false|m=false|s=false`,
    `"\\u0003"|c|c=true|m=false|s=false`,
    `"\\r"|return|c=false|m=false|s=false`,
    `"\\n"|enter|c=false|m=false|s=false`,
    `"\\t"|tab|c=false|m=false|s=false`,
    `"\x7f"|backspace|c=false|m=false|s=false`,
    `undefined|escape|c=false|m=false|s=false`,
    `undefined|x|c=false|m=true|s=false`,
    `undefined|up|c=false|m=false|s=false`,
    `undefined|down|c=false|m=false|s=false`,
    `undefined|right|c=false|m=false|s=false`,
    `undefined|left|c=false|m=false|s=false`,
    `undefined|right|c=true|m=false|s=false`,
    `undefined|delete|c=false|m=false|s=false`,
    `undefined|pageup|c=false|m=false|s=false`,
    `undefined|f1|c=false|m=false|s=false`,
    `undefined|f5|c=false|m=false|s=false`,
    `undefined|tab|c=false|m=false|s=true`,
    `"😀"|😀|c=false|m=false|s=false`,
  ];
  same(got.join("\n"), expected.join("\n"), "decoded keypress events");
});

test("emitKeypressEvents buffers incomplete CSI and SS3 escape sequences across chunks", () => {
  const input = new KeypressInput();
  const seen = shared({ names: new Lock<string[]>([]) });
  const sink = seen.clone();
  input.on("keypress", move (_str: string | undefined, key: Key) => {
    sink.names.update((ns: Mut<string[]>) => {
      ns.push(`${key.name}:${key.ctrl}`);
    });
  });

  emitKeypressEvents(input);
  input.push("\x1b[");
  input.push("A");
  input.push("\x1b[1;");
  input.push("5C");
  input.push("\x1bO");
  input.push("P");

  let got = "";
  seen.names.update((ns: Mut<string[]>) => {
    got = ns.join(",");
  });
  same(got, "up:false,right:true,f1:false", "split escape sequences");
});

test("emitKeypressEvents flushes overly long incomplete CSI sequences instead of buffering unboundedly", () => {
  const input = new KeypressInput();
  const seen = shared({ count: new Atomic(0), last: new Lock<string[]>([]) });
  const sink = seen.clone();
  input.on("keypress", move (_str: string | undefined, key: Key) => {
    sink.count.add(1);
    sink.last.update((ls: Mut<string[]>) => {
      ls.push(key.name);
    });
  });

  emitKeypressEvents(input);
  // 2 bytes ("\x1b[") + 62 parameter bytes = 64 bytes -> hits MAX_ESCAPE_LEN and flushes immediately.
  input.push("\x1b[" + "1".repeat(62));
  assert(
    seen.count.load() === 1,
    `expected oversized incomplete CSI to flush immediately, got count ${seen.count.load()}`,
  );
  // Subsequent normal keys still decode cleanly after the flush.
  input.push("a");
  let got = "";
  seen.last.update((ls: Mut<string[]>) => {
    got = ls.join(",");
  });
  same(got, "undefined,a", "flushed incomplete CSI followed by normal key");
});

test("emitKeypressEvents decodes multi-byte UTF-8 characters split across u8[] chunks", () => {
  const input = new KeypressInput();
  const seen = shared({ list: new Lock<RecordedKey[]>([]) });
  const sink = seen.clone();
  input.on("keypress", move (str: string | undefined, key: Key) => {
    sink.list.update((items: Mut<RecordedKey[]>) => {
      items.push({ str, key });
    });
  });

  emitKeypressEvents(input);
  const emoji = new TextEncoder().encode("😀");
  input.push(emoji.slice(0, 2));
  input.push(emoji.slice(2));
  const accented = new TextEncoder().encode("é");
  input.push(accented.slice(0, 1));
  input.push(accented.slice(1));

  let got: string[] = [];
  seen.list.update((items: Mut<RecordedKey[]>) => {
    for (const r of items) got.push(describeKey(r));
  });
  same(
    got.join("\n"),
    [
      `"😀"|😀|c=false|m=false|s=false`,
      `"é"|é|c=false|m=false|s=false`,
    ].join("\n"),
    "split multi-byte UTF-8 characters",
  );
});

test("emitKeypressEvents is idempotent when called twice on the same stream and forwards to iface", () => {
  const input = new KeypressInput();
  const rl = createInterface({ input: process.stdin });

  const streamKeys = shared({ list: new Lock<string[]>([]) });
  const ifaceKeys = shared({ list: new Lock<string[]>([]) });
  const sSink = streamKeys.clone();
  const iSink = ifaceKeys.clone();

  input.on("keypress", move (_str: string | undefined, key: Key) => {
    sSink.list.update((ns: Mut<string[]>) => {
      ns.push(key.name);
    });
  });
  rl.on("keypress", move (_str: string | undefined, key: Key) => {
    iSink.list.update((ns: Mut<string[]>) => {
      ns.push(key.name);
    });
  });

  emitKeypressEvents(input, rl.clone());
  emitKeypressEvents(input, rl.clone());

  input.push("hi");

  let sGot = "";
  let iGot = "";
  streamKeys.list.update((ns: Mut<string[]>) => {
    sGot = ns.join(",");
  });
  ifaceKeys.list.update((ns: Mut<string[]>) => {
    iGot = ns.join(",");
  });
  same(sGot, "h,i", "stream receives each keypress once");
  same(iGot, "h,i", "iface receives each forwarded keypress once");
  rl.close();
});

class CustomStreamState {
  wired: Atomic<i64> = new Atomic(0);
  data: Lock<DataListener[]> = new Lock([]);
  keys: Lock<KeypressListener[]> = new Lock([]);
}

class CustomStream {
  #state: shared<CustomStreamState>;
  constructor() {
    this.#state = shared(new CustomStreamState());
  }
  clone(): CustomStream {
    let c = new CustomStream();
    c.#state = this.#state.clone();
    return c;
  }
  onData(listener: DataListener): void {
    this.#state.data.update((ls: Mut<DataListener[]>) => {
      ls.push(listener);
    });
  }
  onKeypress(listener: KeypressListener): void {
    this.#state.keys.update((ls: Mut<KeypressListener[]>) => {
      ls.push(listener);
    });
  }
  emit(event: string, str: string | undefined, key: Key): boolean {
    if (event !== "keypress") return false;
    this.#state.keys.update((ls: Mut<KeypressListener[]>) => {
      for (const fn of ls) fn(str, key.clone());
    });
    return true;
  }
  keypressEventsMark(): boolean {
    return this.#state.wired.exchange(1) === 0;
  }
  feed(chunk: string): void {
    this.#state.data.update((ls: Mut<DataListener[]>) => {
      for (const fn of ls) {
        const self = this.clone();
        fn(
          chunk,
          move (str: string | undefined, key: Key) =>
            self.emit("keypress", str, key),
        );
      }
    });
  }
}

test("emitKeypressEvents works with any custom KeypressStream implementation", () => {
  const custom = new CustomStream();
  const seen = shared({ list: new Lock<string[]>([]) });
  const sink = seen.clone();
  custom.onKeypress(move (_str: string | undefined, key: Key) => {
    sink.list.update((ns: Mut<string[]>) => {
      ns.push(key.name);
    });
  });

  emitKeypressEvents(custom);
  emitKeypressEvents(custom);
  custom.feed("q\x1b[H");

  let got = "";
  seen.list.update((ns: Mut<string[]>) => {
    got = ns.join(",");
  });
  same(got, "q,home", "custom KeypressStream events");
});

// Compile-time check that process.stdout satisfies Writable for all four cursor functions.
function _checkProcessStdout(): void {
  clearLine(process.stdout, 0);
  clearScreenDown(process.stdout);
  cursorTo(process.stdout, 0);
  cursorTo(process.stdout, 0, 0);
  moveCursor(process.stdout, 1, -1);
}
