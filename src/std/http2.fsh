// HTTP/2, in the server and fetch alike: frames, HPACK and flow control, per RFC 9113 and 7541.
// A HPACK integer, or text, and the index just past it.
type __h2Int = { value: i64; next: usize };
type __h2Text = { value: string; size: i64; next: usize };
// What a connection's responders share with its reader: the peer's send windows by stream, the
// connection's under 0, the largest frame and the initial window the peer's settings give, and
// how many streams are being answered. opened is when the peer last widened a window, answered when
// the last answer ended, wait serve's writeTimeout, and ready how many answers have all their bytes at
// hand. unasked is how many body bytes went out since the last PING, asked how many PINGs did, and
// heard how many the client answered, which it does once it has read what came before them. ending
// is held by the stream whose last DATA frame is being sent. leaving is when the client said it is
// going, or 0, and writing when the write under way began, 0 between writes and -1 after the last.
type __h2Windows = {
  sizes: Map<i64, i64>;
  waiters: Map<i64, Channel<boolean>>;
};
type __h2State = {
  windows: Lock<__h2Windows>;
  frame: Atomic<i64>;
  initial: Atomic<i64>;
  active: Atomic<i64>;
  answered: Atomic<i64>;
  wait: i64;
  ready: Atomic<i64>;
  unasked: Atomic<i64>;
  ending: Semaphore;
  asked: Atomic<i64>;
  heard: Atomic<i64>;
  leaving: Atomic<i64>;
  writing: Atomic<i64>;
};
// Removes a stream's window waiter if the task stops waiting before a wake closes it.
class __h2Waiter {
  private state: shared<__h2State>;
  private id: i64;
  private ch: Channel<boolean>;
  constructor(state: shared<__h2State>, id: i64, ch: Channel<boolean>) {
    this.state = state;
    this.id = id;
    this.ch = ch;
  }
  [Symbol.dispose](): void {
    if (!this.ch.isClosed) {
      this.state.windows.update((w) => {
        const cur = w.waiters.get(this.id);
        if (cur !== null && !cur.isClosed) w.waiters.delete(this.id);
      });
    }
  }
}
// One event from an HTTP/2 client exchange: 1 = response headers, 2 = DATA chunk, 3 = trailers.
type __h2Event = {
  kind: i64;
  status: i64;
  headers: Headers;
  data: u8[];
};
// A response read from one stream: its status, headers, body and any trailers.
type __h2Reply = {
  status: i64;
  headers: Headers;
  body: u8[];
  trailers: Headers;
};

// How often a peer may send frames that ask for nothing, or whose work is thrown away: 100,000 in
// ten seconds, which no client keeping a connection alive or measuring it comes near.
class Http2Pace {
  since: i64 = nowMs();
  spent: i64 = 0;

  // Counts cost frames, and says whether that is too many.
  over(this: Mut<this>, cost: i64): boolean {
    if (cost === 0) return false;
    const now = nowMs();
    if (now - this.since > 10000) {
      this.since = now;
      this.spent = 0;
    }
    this.spent += cost;
    return this.spent > 100000;
  }
}

// One connection's HPACK decoder: the dynamic table, oldest first, and the Huffman code, keyed
// by its length times 2^32 plus its bits. most is the largest header list it gives, counting 32
// bytes a field beside its text as SETTINGS_MAX_HEADER_LIST_SIZE does, and over whether the last
// block went past it.
class Http2Hpack {
  names: string[] = [];
  nameSizes: i64[] = [];
  values: string[] = [];
  sizes: i64[] = [];
  size: i64 = 0;
  max: i64 = 4096;
  most: i64;
  listed: i64 = 0;
  over: boolean = false;
  statics: string[];
  codes: Map<i64, i64> = new Map();

  constructor(most?: i64) {
    this.most = most ?? 65536;
    this.statics = Http2.statics();
    const codes = Http2.huffmanCodes();
    const lengths = Http2.huffmanLengths();
    for (let i: usize = 0; i < 256; i++)
      this.codes.set((lengths[i] << 32) | codes[i], i as i64);
    this.codes.set((30 << 32) | 1073741823, 256);
  }

  // A header block's fields as name then value, or null when it isn't valid HPACK. A table size
  // update may not go past limit, the size this side's settings allow. Past most the fields are
  // left out but still read, since later blocks lean on what this one adds to the table.
  decode(this: Mut<this>, block: Ref<u8[]>, limit: i64): string[] | null {
    let out: string[] = [];
    let at: usize = 0;
    this.listed = 0;
    this.over = false;
    while (at < block.length) {
      const b = block[at] as i64;
      if ((b & 128) !== 0) {
        const n = Http2.integer(block, at, 7);
        if (n === null) return null;
        const f = this.field(n.value);
        if (f === null) return null;
        this.list(out, f[0], f[1]);
        at = n.next;
      } else if ((b & 224) === 32) {
        const n = Http2.integer(block, at, 5);
        if (n === null || n.value > limit) return null;
        this.max = n.value;
        this.evict();
        at = n.next;
      } else {
        const indexing = (b & 192) === 64;
        const n = Http2.integer(block, at, indexing ? 6 : 4);
        if (n === null) return null;
        let name = "";
        let size: i64 = 0;
        let next = n.next;
        if (n.value === 0) {
          const s = this.text(block, next);
          if (s === null) return null;
          name = s.value;
          size = s.size;
          next = s.next;
        } else {
          const f = this.field(n.value);
          if (f === null) return null;
          name = f[0];
          size =
            n.value <= 61
              ? (name.length as i64)
              : this.nameSizes[
                  this.names.length - 1 - ((n.value - 62) as usize)
                ];
        }
        const v = this.text(block, next);
        if (v === null) return null;
        this.list(out, name, v.value);
        if (indexing) this.add(name, size, v.value, v.size);
        at = v.next;
      }
    }
    return out;
  }

  list(this: Mut<this>, out: Mut<string[]>, name: string, value: string) {
    if (this.over) return;
    this.listed += ((name.length + value.length) as i64) + 32;
    this.over = this.listed > this.most;
    if (this.over) return;
    out.push(name);
    out.push(value);
  }

  // The name and value at a table index: the static table's 61, then the dynamic table newest first.
  field(this: Ref<this>, index: i64): string[] | null {
    if (index <= 0) return null;
    if (index <= 61)
      return [
        this.statics[((index - 1) * 2) as usize],
        this.statics[((index - 1) * 2 + 1) as usize],
      ];
    const back = index - 62;
    if (back >= (this.names.length as i64)) return null;
    const at = ((this.names.length as i64) - 1 - back) as usize;
    return [this.names[at], this.values[at]];
  }

  add(
    this: Mut<this>,
    name: string,
    nameSize: i64,
    value: string,
    valueSize: i64,
  ) {
    const size = nameSize + valueSize + 32;
    this.names.push(name);
    this.nameSizes.push(nameSize);
    this.values.push(value);
    this.sizes.push(size);
    this.size += size;
    this.evict();
  }

  // Drops the oldest entries until the table fits its size, which empties it for an entry larger
  // than the whole table.
  evict(this: Mut<this>) {
    while (this.size > this.max && this.sizes.length > 0) {
      const gone = this.sizes.shift();
      if (gone !== null) this.size -= gone;
      this.names.shift();
      this.nameSizes.shift();
      this.values.shift();
    }
  }

  // A string literal at an index: its length, then its bytes, Huffman-coded when the top bit is set.
  text(this: Ref<this>, block: Ref<u8[]>, at: usize): __h2Text | null {
    if (at >= block.length) return null;
    const huffman = ((block[at] as i64) & 128) !== 0;
    const n = Http2.integer(block, at, 7);
    if (n === null) return null;
    const end = n.next + (n.value as usize);
    if (end > block.length) return null;
    let raw: u8[] = [];
    for (let i = n.next; i < end; i++) raw.push(block[i]);
    if (!huffman) {
      const size = raw.length as i64;
      return { value: new TextDecoder().decode(raw), size: size, next: end };
    }
    const decoded = this.unhuffman(raw);
    if (decoded === null) return null;
    const size = decoded.length as i64;
    return { value: new TextDecoder().decode(decoded), size: size, next: end };
  }

  // Huffman-coded bytes decoded a bit at a time, or null when they hold the EOS code or end in
  // anything but at most seven bits of its leading ones.
  // ponytail: a map lookup per bit; a table walked a byte at a time would be faster for long values.
  unhuffman(this: Ref<this>, raw: Ref<u8[]>): u8[] | null {
    let out: u8[] = [];
    let code: i64 = 0;
    let length: i64 = 0;
    for (const byte of raw) {
      for (let bit: i64 = 7; bit >= 0; bit--) {
        code = (code << 1) | (((byte as i64) >> bit) & 1);
        length += 1;
        const symbol = this.codes.get((length << 32) | code);
        if (symbol !== null) {
          if (symbol === 256) return null;
          out.push(symbol as u8);
          code = 0;
          length = 0;
        } else if (length >= 30) return null;
      }
    }
    if (length > 7 || code !== (1 << length) - 1) return null;
    return out;
  }
}

// A stream a client opened on a connection the server reads: its header block until it ends,
// then its fields, its body so far, and the signal its request carries. room is what the window
// this side gave it still allows, and owed what its body has used and not been given back.
class Http2Stream {
  id: i64;
  block: u8[] = [];
  fields: string[] = [];
  body: u8[] = [];
  room: i64 = 65535;
  owed: i64 = 0;
  headed: boolean = false;
  ended: boolean = false;
  client: AbortController = new AbortController();

  constructor(id: i64) {
    this.id = id;
  }
}

class Http2 {
  // RFC 7541's static table, name then value.
  static statics(): string[] {
    return [
      ":authority",
      "",
      ":method",
      "GET",
      ":method",
      "POST",
      ":path",
      "/",
      ":path",
      "/index.html",
      ":scheme",
      "http",
      ":scheme",
      "https",
      ":status",
      "200",
      ":status",
      "204",
      ":status",
      "206",
      ":status",
      "304",
      ":status",
      "400",
      ":status",
      "404",
      ":status",
      "500",
      "accept-charset",
      "",
      "accept-encoding",
      "gzip, deflate",
      "accept-language",
      "",
      "accept-ranges",
      "",
      "accept",
      "",
      "access-control-allow-origin",
      "",
      "age",
      "",
      "allow",
      "",
      "authorization",
      "",
      "cache-control",
      "",
      "content-disposition",
      "",
      "content-encoding",
      "",
      "content-language",
      "",
      "content-length",
      "",
      "content-location",
      "",
      "content-range",
      "",
      "content-type",
      "",
      "cookie",
      "",
      "date",
      "",
      "etag",
      "",
      "expect",
      "",
      "expires",
      "",
      "from",
      "",
      "host",
      "",
      "if-match",
      "",
      "if-modified-since",
      "",
      "if-none-match",
      "",
      "if-range",
      "",
      "if-unmodified-since",
      "",
      "last-modified",
      "",
      "link",
      "",
      "location",
      "",
      "max-forwards",
      "",
      "proxy-authenticate",
      "",
      "proxy-authorization",
      "",
      "range",
      "",
      "referer",
      "",
      "refresh",
      "",
      "retry-after",
      "",
      "server",
      "",
      "set-cookie",
      "",
      "strict-transport-security",
      "",
      "transfer-encoding",
      "",
      "user-agent",
      "",
      "vary",
      "",
      "via",
      "",
      "www-authenticate",
      "",
    ];
  }

  // RFC 7541's Huffman code for each byte, and its length in bits.
  static huffmanCodes(): i64[] {
    return [
      8184, 8388568, 268435426, 268435427, 268435428, 268435429, 268435430,
      268435431, 268435432, 16777194, 1073741820, 268435433, 268435434,
      1073741821, 268435435, 268435436, 268435437, 268435438, 268435439,
      268435440, 268435441, 268435442, 1073741822, 268435443, 268435444,
      268435445, 268435446, 268435447, 268435448, 268435449, 268435450,
      268435451, 20, 1016, 1017, 4090, 8185, 21, 248, 2042, 1018, 1019, 249,
      2043, 250, 22, 23, 24, 0, 1, 2, 25, 26, 27, 28, 29, 30, 31, 92, 251,
      32764, 32, 4091, 1020, 8186, 33, 93, 94, 95, 96, 97, 98, 99, 100, 101,
      102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112, 113, 114, 252, 115,
      253, 8187, 524272, 8188, 16380, 34, 32765, 3, 35, 4, 36, 5, 37, 38, 39, 6,
      116, 117, 40, 41, 42, 7, 43, 118, 44, 8, 9, 45, 119, 120, 121, 122, 123,
      32766, 2044, 16381, 8189, 268435452, 1048550, 4194258, 1048551, 1048552,
      4194259, 4194260, 4194261, 8388569, 4194262, 8388570, 8388571, 8388572,
      8388573, 8388574, 16777195, 8388575, 16777196, 16777197, 4194263, 8388576,
      16777198, 8388577, 8388578, 8388579, 8388580, 2097116, 4194264, 8388581,
      4194265, 8388582, 8388583, 16777199, 4194266, 2097117, 1048553, 4194267,
      4194268, 8388584, 8388585, 2097118, 8388586, 4194269, 4194270, 16777200,
      2097119, 4194271, 8388587, 8388588, 2097120, 2097121, 4194272, 2097122,
      8388589, 4194273, 8388590, 8388591, 1048554, 4194274, 4194275, 4194276,
      8388592, 4194277, 4194278, 8388593, 67108832, 67108833, 1048555, 524273,
      4194279, 8388594, 4194280, 33554412, 67108834, 67108835, 67108836,
      134217694, 134217695, 67108837, 16777201, 33554413, 524274, 2097123,
      67108838, 134217696, 134217697, 67108839, 134217698, 16777202, 2097124,
      2097125, 67108840, 67108841, 268435453, 134217699, 134217700, 134217701,
      1048556, 16777203, 1048557, 2097126, 4194281, 2097127, 2097128, 8388595,
      4194282, 4194283, 33554414, 33554415, 16777204, 16777205, 67108842,
      8388596, 67108843, 134217702, 67108844, 67108845, 134217703, 134217704,
      134217705, 134217706, 134217707, 268435454, 134217708, 134217709,
      134217710, 134217711, 134217712, 67108846,
    ];
  }

  static huffmanLengths(): i64[] {
    return [
      13, 23, 28, 28, 28, 28, 28, 28, 28, 24, 30, 28, 28, 30, 28, 28, 28, 28,
      28, 28, 28, 28, 30, 28, 28, 28, 28, 28, 28, 28, 28, 28, 6, 10, 10, 12, 13,
      6, 8, 11, 10, 10, 8, 11, 8, 6, 6, 6, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 7, 8,
      15, 6, 12, 10, 13, 6, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
      7, 7, 7, 7, 7, 8, 7, 8, 13, 19, 13, 14, 6, 15, 5, 6, 5, 6, 5, 6, 6, 6, 5,
      7, 7, 6, 6, 6, 5, 6, 7, 6, 5, 5, 6, 7, 7, 7, 7, 7, 15, 11, 14, 13, 28, 20,
      22, 20, 20, 22, 22, 22, 23, 22, 23, 23, 23, 23, 23, 24, 23, 24, 24, 22,
      23, 24, 23, 23, 23, 23, 21, 22, 23, 22, 23, 23, 24, 22, 21, 20, 22, 22,
      23, 23, 21, 23, 22, 22, 24, 21, 22, 23, 23, 21, 21, 22, 21, 23, 22, 23,
      23, 20, 22, 22, 22, 23, 22, 22, 23, 26, 26, 20, 19, 22, 23, 22, 25, 26,
      26, 26, 27, 27, 26, 24, 25, 19, 21, 26, 27, 27, 26, 27, 24, 21, 21, 26,
      26, 28, 27, 27, 27, 20, 24, 20, 21, 22, 21, 21, 23, 22, 22, 25, 25, 24,
      24, 26, 23, 26, 27, 26, 26, 27, 27, 27, 27, 27, 28, 27, 27, 27, 27, 27,
      26,
    ];
  }

  // A HPACK integer whose first byte keeps prefix bits for it.
  static integer(block: Ref<u8[]>, at: usize, prefix: i64): __h2Int | null {
    if (at >= block.length) return null;
    const mask = (1 << prefix) - 1;
    let value = (block[at] as i64) & mask;
    let i = at + 1;
    if (value < mask) return { value: value, next: i };
    let shift: i64 = 0;
    while (true) {
      if (i >= block.length || shift > 28) return null;
      const c = block[i] as i64;
      value += (c & 127) << shift;
      shift += 7;
      i += 1;
      if ((c & 128) === 0) return { value: value, next: i };
    }
  }

  static putInteger(out: Mut<u8[]>, value: i64, prefix: i64, first: i64) {
    const max = (1 << prefix) - 1;
    if (value < max) {
      out.push((first | value) as u8);
      return;
    }
    out.push((first | max) as u8);
    let left = value - max;
    while (left >= 128) {
      out.push(((left & 127) | 128) as u8);
      left = left >> 7;
    }
    out.push(left as u8);
  }

  // A string literal as sent: never Huffman-coded, which costs a few bytes and no table.
  static putText(out: Mut<u8[]>, text: string) {
    const bytes = new TextEncoder().encode(text);
    Http2.putInteger(out, bytes.length as i64, 7, 0);
    for (const b of bytes) out.push(b);
  }

  // A field as a literal the peer doesn't add to its table, so this side keeps no encoder table.
  static putField(out: Mut<u8[]>, name: string, value: string) {
    out.push(0 as u8);
    Http2.putText(out, name);
    Http2.putText(out, value);
  }

  // :status, from the static table when it is there.
  static putStatus(out: Mut<u8[]>, status: i64) {
    const known = [200, 204, 206, 304, 400, 404, 500];
    for (let i: usize = 0; i < known.length; i++) {
      if (known[i] === status) {
        Http2.putInteger(out, 8 + (i as i64), 7, 128);
        return;
      }
    }
    Http2.putInteger(out, 8, 4, 0);
    Http2.putText(out, String(status));
  }

  // A frame: its 24-bit length, type, flags and stream, then the payload.
  static frame(kind: i64, flags: i64, id: i64, payload: Ref<u8[]>): u8[] {
    const n = payload.length as i64;
    let out: u8[] = [];
    out.reserve(n + 9);
    out.push(((n >> 16) & 255) as u8);
    out.push(((n >> 8) & 255) as u8);
    out.push((n & 255) as u8);
    out.push(kind as u8);
    out.push(flags as u8);
    Http2.putU32(out, id & 2147483647);
    for (const b of payload) out.push(b);
    return out;
  }

  static putU32(out: Mut<u8[]>, n: i64) {
    out.push(((n >> 24) & 255) as u8);
    out.push(((n >> 16) & 255) as u8);
    out.push(((n >> 8) & 255) as u8);
    out.push((n & 255) as u8);
  }

  static u32(b: Ref<u8[]>, at: usize): i64 {
    return (
      ((b[at] as i64) << 24) |
      ((b[at + 1] as i64) << 16) |
      ((b[at + 2] as i64) << 8) |
      (b[at + 3] as i64)
    );
  }

  // A SETTINGS frame of identifier, value pairs.
  static settings(pairs: Ref<i64[]>): u8[] {
    let payload: u8[] = [];
    for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
      payload.push(((pairs[i] >> 8) & 255) as u8);
      payload.push((pairs[i] & 255) as u8);
      Http2.putU32(payload, pairs[i + 1]);
    }
    return Http2.frame(4, 0, 0, payload);
  }

  static windowUpdate(id: i64, n: i64): u8[] {
    let payload: u8[] = [];
    Http2.putU32(payload, n);
    return Http2.frame(8, 0, id, payload);
  }

  static reset(id: i64, code: i64): u8[] {
    let payload: u8[] = [];
    Http2.putU32(payload, code);
    return Http2.frame(3, 0, id, payload);
  }

  static goaway(last: i64, code: i64): u8[] {
    let payload: u8[] = [];
    Http2.putU32(payload, last);
    Http2.putU32(payload, code);
    return Http2.frame(7, 0, 0, payload);
  }

  // A header block as a HEADERS frame and as many CONTINUATIONs as the peer's frame size needs.
  static headers(id: i64, block: Ref<u8[]>, end: boolean, max: i64): u8[] {
    let out: u8[] = [];
    const n = block.length as i64;
    let at: i64 = 0;
    let first = true;
    while (first || at < n) {
      const take = n - at < max ? n - at : max;
      let piece: u8[] = [];
      for (let i = at; i < at + take; i++) piece.push(block[i as usize]);
      at += take;
      const flags = (at >= n ? 4 : 0) | (first && end ? 1 : 0);
      for (const b of Http2.frame(first ? 1 : 9, flags, id, piece)) out.push(b);
      first = false;
    }
    return out;
  }

  static preface(): u8[] {
    return new TextEncoder().encode("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n");
  }

  // Whether what a connection has sent so far is the start of the preface, up to all of it.
  static prefaceSoFar(buffer: Ref<u8[]>): boolean {
    const want = Http2.preface();
    if (buffer.length === 0) return false;
    for (let i: usize = 0; i < buffer.length && i < want.length; i++)
      if (buffer[i] !== want[i]) return false;
    return true;
  }

  // A DATA or HEADERS payload without its padding, and a HEADERS one without its priority, or
  // null when the padding is longer than the frame.
  static unpadded(payload: u8[], flags: i64, priority: boolean): u8[] | null {
    let from: i64 = 0;
    let pad: i64 = 0;
    if ((flags & 8) !== 0) {
      if (payload.length === 0) return null;
      pad = payload[0] as i64;
      from = 1;
    }
    if (priority && (flags & 32) !== 0) from += 5;
    const end = (payload.length as i64) - pad;
    if (end < from) return null;
    if (from === 0 && pad === 0) return payload;
    return payload.slice(from, end);
  }

  // The frame at the front of a buffer holding it whole: its type, flags, stream and payload.
  static take(buffer: Mut<u8[]>): {
    kind: i64;
    flags: i64;
    id: i64;
    payload: u8[];
  } {
    const length = Http2.frameLength(buffer);
    const kind = buffer[3] as i64;
    const flags = buffer[4] as i64;
    const id = Http2.u32(buffer, 5) & 2147483647;
    buffer.splice(0, 9);
    const payload = buffer.splice(0, length);
    return { kind: kind, flags: flags, id: id, payload: payload };
  }

  static frameLength(buffer: Ref<u8[]>): i64 {
    return (
      ((buffer[0] as i64) << 16) |
      ((buffer[1] as i64) << 8) |
      (buffer[2] as i64)
    );
  }

  // The error code for a frame whose stream or length its type doesn't allow, or 0, so what reads
  // a payload after this finds the bytes it needs.
  static fault(kind: i64, flags: i64, id: i64, length: i64): i64 {
    const single = kind === 4 || kind === 6 || kind === 7;
    if (single ? id !== 0 : id === 0 && (kind <= 3 || kind === 9)) return 1;
    if (kind === 2) return length === 5 ? 0 : 6;
    if (kind === 3 || kind === 8) return length === 4 ? 0 : 6;
    if (kind === 4) {
      const right = (flags & 1) !== 0 ? length === 0 : length % 6 === 0;
      return right ? 0 : 6;
    }
    if (kind === 6) return length === 8 ? 0 : 6;
    if (kind === 7) return length >= 8 ? 0 : 6;
    return 0;
  }

  // What a frame counts for against Http2Pace: nothing when it carries or ends something, or
  // widens a window, 20 for a stream reset, whose request may have been started, and else 1.
  static cost(kind: i64, flags: i64, payload: Ref<u8[]>): i64 {
    if (kind === 1 || kind === 8) return 0;
    if (kind === 3) return 20;
    if (kind !== 0 && kind !== 9) return 1;
    if ((flags & (kind === 0 ? 1 : 4)) !== 0) return 0;
    let size = payload.length as i64;
    if (kind === 0 && (flags & 8) !== 0 && size > 0)
      size -= 1 + (payload[0] as i64);
    return size > 0 ? 0 : 1;
  }

  // Ends a stream here: it no longer counts as open, and nothing more is sent within its window.
  static forget(state: Ref<shared<__h2State>>, id: i64) {
    const woken = state.windows.update((w): Channel<boolean> | null => {
      w.sizes.delete(id);
      const ch = w.waiters.get(id);
      if (ch !== null) w.waiters.delete(id);
      return ch;
    });
    if (woken !== null) woken.close();
  }

  // Wakes every stream waiting on a shut flow-control window, outside the lock.
  static wakeAll(state: Ref<shared<__h2State>>) {
    const woken = state.windows.update((w): Channel<boolean>[] => {
      let all: Channel<boolean>[] = [];
      for (const ch of w.waiters.values()) all.push(ch.clone());
      w.waiters.clear();
      return all;
    });
    for (const ch of woken) ch.close();
  }

  // Wakes one stream waiting on its own shut window, outside the lock.
  static wakeOne(state: Ref<shared<__h2State>>, id: i64) {
    const woken = state.windows.update((w): Channel<boolean> | null => {
      const ch = w.waiters.get(id);
      if (ch !== null) w.waiters.delete(id);
      return ch;
    });
    if (woken !== null) woken.close();
  }

  // Writes what a connection's streams queue, in order, so frames never interleave. Small frames
  // queued by the time one is taken go out in the same write, since each write is a packet of its
  // own, though nothing waits for more to come. A write holds no more than one full frame, which is
  // what serve's writeTimeout gives the client time to read. One that fails, or takes longer, ends
  // the writing, though what is queued is still taken so no sender waits.
  static async writer(
    conn: TcpStream,
    out: Channel<u8[]>,
    state: shared<__h2State>,
    gone: AbortController,
  ): Promise<void> {
    let failed = false;
    // Taken from the queue with no room left for it in the last write.
    let next: u8[] = [];
    while (true) {
      let frames = next.splice(0);
      if (frames.length === 0) {
        const frame = await out.receive();
        if (frame === null) {
          state.writing.store(-1);
          return;
        }
        frames = frame;
      }
      if (failed) continue;
      while (frames.length < 16393) {
        const more = out.tryReceive();
        if (more === null) break;
        if (frames.length + more.length > 16393) {
          next = more;
          break;
        }
        Http1.append(frames, more);
      }
      state.writing.store(nowMs());
      try {
        await Http1.writeWithin(conn, frames, state.wait);
        state.writing.store(0);
      } catch (e) {
        state.writing.store(0);
        failed = true;
        gone.abort();
        conn.shutdown("both");
      }
    }
  }

  // Whether a frame was queued before the connection went.
  static async queue(
    out: Ref<Channel<u8[]>>,
    frame: u8[],
    gone: Ref<AbortSignal>,
  ): Promise<boolean> {
    try {
      await out.send(frame, gone.clone());
      return true;
    } catch (e) {
      return false;
    }
  }

  // Queues a PING, whose answer says the client has read everything queued before it.
  static async ask(
    out: Ref<Channel<u8[]>>,
    state: Ref<shared<__h2State>>,
    until: Ref<AbortSignal>,
  ): Promise<boolean> {
    const sent = await Http2.queue(
      out,
      Http2.frame(6, 0, 0, [0, 0, 0, 0, 0, 0, 0, 0]),
      until,
    );
    if (sent) state.asked.add(1);
    return sent;
  }

  // Sends bytes as DATA frames within the peer's windows for the connection and the stream,
  // waiting on a per-stream channel while either is shut. False once the stream was reset, the
  // connection went, or the client let serve's writeTimeout pass without this stream making
  // progress, which resets the stream.
  static async data(
    out: Ref<Channel<u8[]>>,
    state: Ref<shared<__h2State>>,
    id: i64,
    payload: Ref<u8[]>,
    end: boolean,
    gone: Ref<AbortSignal>,
  ): Promise<boolean> {
    const n = payload.length as i64;
    if (n === 0) {
      if (!end) return true;
      const sent = await Http2.queue(out, Http2.frame(0, 1, id, payload), gone);
      return sent;
    }
    let at: i64 = 0;
    let shut: i64 = 0;
    while (at < n) {
      if (gone.aborted) return false;
      const most = state.frame.load();
      const left = n - at;
      const want = left < most ? left : most;
      const step = state.windows.update(
        (w): { take: i64; wait: Channel<boolean> | null } => {
          const c = w.sizes.get(0);
          const s = w.sizes.get(id);
          if (c === null || s === null) return { take: -1, wait: null };
          let t = want;
          if (c < t) t = c;
          if (s < t) t = s;
          if (t > 0) {
            w.sizes.set(0, c - t);
            w.sizes.set(id, s - t);
            return { take: t, wait: null };
          }
          const ch = new Channel<boolean>(1);
          w.waiters.set(id, ch.clone());
          return { take: 0, wait: ch };
        },
      );
      const take = step.take;
      if (take < 0) return false;
      if (take === 0) {
        const wait = step.wait!;
        using _waiter = new __h2Waiter(state.clone(), id, wait.clone());
        const now = nowMs();
        if (shut === 0) shut = now;
        const leaving = state.leaving.load();
        const bound = state.wait > 0 || leaving > 0;
        if (bound) {
          const limit = Http1.stopWait(state.wait);
          const since = state.wait > 0 ? shut : Math.max(shut, leaving);
          const elapsed = now - since;
          if (elapsed >= limit) {
            Http2.forget(state, id);
            await Http2.queue(out, Http2.reset(id, 8), gone);
            return false;
          }
          const until = AbortSignal.any([
            gone.clone(),
            AbortSignal.timeout(limit - elapsed),
          ]);
          try {
            await wait.receive(until);
          } catch (_e) {}
        } else {
          try {
            await wait.receive(gone.clone());
          } catch (_e) {}
        }
        continue;
      }
      shut = 0;
      let chunk: u8[] = [];
      chunk.reserve(take);
      for (let i = at; i < at + take; i++) chunk.push(payload[i as usize]);
      at += take;
      if (end && at === n) {
        const _turn = await state.ending.acquire();
        if (state.unasked.load() + take < 65536) {
          // Closed first, as finish does, and not ended after a reset sent while this waited.
          if (state.windows.update((w) => w.sizes.delete(id))) {
            await Http2.queue(out, Http2.frame(0, 1, id, chunk), gone);
            state.unasked.add(take);
          }
          return false;
        }
      }
      const sent = await Http2.queue(out, Http2.frame(0, 0, id, chunk), gone);
      if (!sent) return false;
      state.unasked.add(take);
    }
    return true;
  }

  // Ends a stream's response: with its trailers as a last HEADERS when it has them, else an empty
  // DATA. The stream is closed here first, since a client may open another as soon as it has the end.
  // A PING goes before the end of a large body, for a stopping server to tell whether it was read:
  // after the end, a client that has all it asked for may read no further.
  static async finish(
    out: Ref<Channel<u8[]>>,
    state: Ref<shared<__h2State>>,
    id: i64,
    res: Ref<Response>,
    gone: Ref<AbortSignal>,
  ): Promise<void> {
    Http2.forget(state, id);
    if (state.unasked.load() >= 65536) {
      state.unasked.store(0);
      await Http2.ask(out, state, gone);
    }
    const trailers = res.__trailers();
    if (trailers === null) {
      const none: u8[] = [];
      await Http2.data(out, state, id, none, true, gone);
      return;
    }
    let block: u8[] = [];
    for (let i: usize = 0; i < trailers.names.length; i++)
      if (!Http2.connectionField(trailers.names[i]))
        Http2.putField(block, trailers.names[i], trailers.__values[i]);
    await Http2.queue(
      out,
      Http2.headers(id, block, true, state.frame.load()),
      gone,
    );
  }

  // Connection-specific headers forbidden on incoming HTTP/2 requests and trailers (RFC 9113 8.2.2).
  static forbiddenRequestField(name: string, value: string): boolean {
    return (
      name === "connection" ||
      name === "keep-alive" ||
      name === "proxy-connection" ||
      name === "transfer-encoding" ||
      name === "upgrade" ||
      (name === "te" && value !== "trailers")
    );
  }

  static hasEdgeSpace(value: string): boolean {
    return (
      value.length > 0 &&
      (value.startsWith(" ") ||
        value.startsWith("\t") ||
        value.endsWith(" ") ||
        value.endsWith("\t"))
    );
  }

  static validTrailers(fields: Ref<string[]>): boolean {
    for (let i: usize = 0; i + 1 < fields.length; i += 2) {
      const name = fields[i];
      const value = fields[i + 1];
      if (
        name.length === 0 ||
        name.startsWith(":") ||
        name !== name.toLowerCase() ||
        !Http1.isToken(name)
      )
        return false;
      if (Http1.hasBreak(value) || Http2.hasEdgeSpace(value)) return false;
      if (Http2.forbiddenRequestField(name, value)) return false;
    }
    return true;
  }

  // A request from a stream's fields, or null when its headers aren't a valid HTTP/2 request.
  static request(
    fields: Ref<string[]>,
    host: string,
    secure: boolean,
    signal: AbortSignal,
    bodyLength: i64,
  ): Request | null {
    let method = "";
    let path = "";
    let authority = "";
    let seenMethod = false;
    let seenPath = false;
    let seenScheme = false;
    let seenAuthority = false;
    let seenRegular = false;
    let expectedLength: i64 = -1;
    let headers = new Headers();
    for (let i: usize = 0; i + 1 < fields.length; i += 2) {
      const name = fields[i];
      const value = fields[i + 1];
      if (
        Http1.hasBreak(value) ||
        Http2.hasEdgeSpace(value) ||
        name.length === 0
      )
        return null;
      if (name.startsWith(":")) {
        if (seenRegular) return null;
        if (name === ":method") {
          if (seenMethod) return null;
          seenMethod = true;
          method = value;
        } else if (name === ":path") {
          if (seenPath) return null;
          seenPath = true;
          path = value;
        } else if (name === ":authority") {
          if (seenAuthority) return null;
          seenAuthority = true;
          authority = value;
        } else if (name === ":scheme") {
          if (seenScheme || value.length === 0 || !Http1.isToken(value))
            return null;
          seenScheme = true;
        } else return null;
      } else {
        seenRegular = true;
        if (
          name !== name.toLowerCase() ||
          !Http1.isToken(name) ||
          Http2.forbiddenRequestField(name, value)
        )
          return null;
        if (name === "content-length") {
          const parsed = Http1.digits(value);
          if (parsed < 0 || (expectedLength >= 0 && expectedLength !== parsed))
            return null;
          expectedLength = parsed;
        }
        headers.append(name, value);
      }
    }
    if (!seenMethod || !seenPath || !seenScheme) return null;
    if (!Http1.isToken(method) || !path.startsWith("/")) return null;
    if (expectedLength >= 0 && expectedLength !== bodyLength) return null;
    if (authority.length === 0) {
      const named = headers.get("host");
      authority = named !== null ? named : host;
    }
    if (!Http1.isHost(authority)) return null;
    return new Request((secure ? "https://" : "http://") + authority + path, {
      method: method,
      headers: headers,
      signal: signal,
    });
  }

  // A response's header block, framing a body of bytes with its length.
  static responseBlock(res: Ref<Response>, streamed: boolean): u8[] {
    let block: u8[] = [];
    Http2.putStatus(block, res.status);
    for (let i: usize = 0; i < res.headers.names.length; i++) {
      const name = res.headers.names[i];
      if (
        !Http2.connectionField(name) &&
        name !== "content-length" &&
        name !== "date"
      )
        Http2.putField(block, name, res.headers.__values[i]);
    }
    for (const line of res.cookies.toSetCookieHeaders())
      Http2.putField(block, "set-cookie", line);
    if (!streamed && res.status !== 204 && res.status !== 304)
      Http2.putField(block, "content-length", String(res.__length()));
    Http2.putField(block, "date", httpDate());
    return block;
  }

  // The fields HTTP/2 forbids, since they belong to one HTTP/1.1 connection.
  static connectionField(name: string): boolean {
    return (
      name === "connection" ||
      name === "keep-alive" ||
      name === "proxy-connection" ||
      name === "transfer-encoding" ||
      name === "upgrade" ||
      name === "host"
    );
  }

  // Serves one HTTP/2 connection whose client has sent the preface's first bytes: streams are
  // read here and each request answered by a task of its own, through one writer. With no stream
  // open the connection closes after idleTimeout; a header block must be whole within
  // headerTimeout, and while requests are still arriving, no gap between their frames may be longer
  // than idleTimeout, or each gets a 408. A client that says GOAWAY has the streams it opened
  // finished as ever, but opens no more, and the connection closes after them. When the server
  // stops it says GOAWAY, lets the streams being answered finish for a second, or for writeTimeout
  // while one has its bytes at hand, and resets the rest. Either way it closes once the client has
  // read what it was sent.
  static async serve(
    conn: TcpStream,
    start: u8[],
    handler: ServeHandler,
    host: string,
    stop: AbortSignal,
    limits: __serveLimits,
  ): Promise<void> throws IoError {
    let buffer = start;
    const by = Http1.after(limits.headerTimeout);
    const begun = await Http2.fill(conn, buffer, 24, stop, by);
    if (begun !== 1) return;
    if (!Http2.prefaceSoFar(buffer)) return;
    buffer = buffer.splice(24);
    const out = new Channel<u8[]>(64);
    let sizes = new Map<i64, i64>();
    sizes.set(0, 65535);
    const state = shared<__h2State>({
      windows: new Lock<__h2Windows>({
        sizes: sizes,
        waiters: new Map<i64, Channel<boolean>>(),
      }),
      frame: new Atomic(16384),
      initial: new Atomic(65535),
      active: new Atomic(0),
      answered: new Atomic(0),
      wait: limits.writeTimeout,
      ready: new Atomic(0),
      unasked: new Atomic(0),
      ending: new Semaphore(1),
      asked: new Atomic(0),
      heard: new Atomic(0),
      leaving: new Atomic(0),
      writing: new Atomic(0),
    });
    const gone = new AbortController();
    const going = gone.signal.clone();
    const writing = spawn(
      Http2.writer(conn.clone(), out.clone(), state.clone(), gone.clone()),
    );
    if (limits.writeTimeout === 0)
      spawn(Http2.unread(conn.clone(), stop.clone(), gone.clone()));
    // The most a setting's 32 bits hold.
    const most =
      limits.maxHeaderSize < 4294967295 ? limits.maxHeaderSize : 4294967295;
    const settings: i64[] = [3, 100, 6, most];
    await Http2.queue(out, Http2.settings(settings), going);
    // A client that resets the connection ends the read by throwing, and its streams still have to
    // be stopped.
    try {
      await Http2.read(
        conn,
        buffer,
        handler,
        host,
        stop.clone(),
        limits,
        out.clone(),
        state.clone(),
        gone.signal.clone(),
      );
    } catch (_e) {
      gone.abort();
    }
    const ended = nowMs();
    while (state.active.load() > 0) {
      if (stop.aborted || nowMs() - ended > 1000) {
        await Http2.cut(out, state);
        gone.abort();
      }
      await sleep(5);
    }
    gone.abort();
    out.close();
    await writing;
  }

  // Ends a connection still open once a stopping server's time to finish it is over: with no
  // writeTimeout, a write its client isn't reading holds the writer, and all that queue behind it.
  static async unread(
    conn: TcpStream,
    stop: AbortSignal,
    gone: AbortController,
  ): Promise<void> {
    const going = gone.signal.clone();
    const over = await Promise.race([
      Http1.graced(stop, Http1.stopWait(0) + 1000),
      Http2.went(going),
    ]);
    if (over) return;
    gone.abort();
    conn.shutdown("both");
  }

  // Ends the connection of a client that said it is going and then leaves a write unread for as long
  // as a stopping server would wait. Only with no writeTimeout, which ends it otherwise.
  static async left(conn: TcpStream, state: shared<__h2State>): Promise<void> {
    const from = nowMs();
    while (true) {
      const writing = state.writing.load();
      if (writing < 0) return;
      const since = writing > from ? writing : from;
      if (writing > 0 && nowMs() - since > Http1.stopWait(0)) {
        conn.shutdown("both");
        return;
      }
      await sleep(100);
    }
  }

  static async went(gone: Ref<AbortSignal>): Promise<boolean> {
    await Http1.abortOf(gone);
    return true;
  }

  // Resets every stream still open, so a client sees its body cut rather than only the connection
  // closing. A client that isn't reading is given a second to.
  static async cut(
    out: Ref<Channel<u8[]>>,
    state: Ref<shared<__h2State>>,
  ): Promise<void> {
    const taken = state.windows.update(
      (w): { ids: i64[]; waiters: Channel<boolean>[] } => {
        let ids: i64[] = [];
        for (const k of w.sizes.keys()) if (k !== 0) ids.push(k);
        for (const id of ids) w.sizes.delete(id);
        let waiters: Channel<boolean>[] = [];
        for (const ch of w.waiters.values()) waiters.push(ch.clone());
        w.waiters.clear();
        return { ids, waiters };
      },
    );
    for (const ch of taken.waiters) ch.close();
    const by = AbortSignal.timeout(1000);
    for (const id of taken.ids) await Http2.queue(out, Http2.reset(id, 8), by);
  }

  // The frames' loop, until the client goes, breaks the protocol, sits idle, or the server stops
  // and what it was answering is done or out of time. It reads on while the answers end, since the
  // client goes on widening their windows.
  static async read(
    conn: Ref<TcpStream>,
    start: u8[],
    handler: ServeHandler,
    host: string,
    stop: AbortSignal,
    limits: __serveLimits,
    out: Channel<u8[]>,
    state: shared<__h2State>,
    gone: AbortSignal,
  ): Promise<void> throws IoError {
    let buffer = start;
    let hpack = new Http2Hpack(limits.maxHeaderSize);
    let pace = new Http2Pace();
    let streams: Http2Stream[] = [];
    let last: i64 = 0;
    // The stream whose header block CONTINUATION frames go on, whether its HEADERS ended it, and
    // when the block must be whole.
    let continuing: i64 = 0;
    let continuingEnds = false;
    let headBy: i64 = 0;
    let code: i64 = 0;
    // What DATA frames have used of the connection's window since it was last given back.
    let owed: i64 = 0;
    // When reading went on after the last frame, and after the last that brought a request further.
    let heard: i64 = 0;
    let moved: i64 = 0;
    let taken = true;
    let brought = false;
    // When the server's stopping was seen, and what ends a read: that, then the connection going.
    let stopped: i64 = 0;
    let until = stop.clone();
    // When the streams a stopping server had no more time for were reset, and the PING asking
    // whether the client has read the last of what it was sent. pinged is when it last answered one.
    let cut: i64 = 0;
    let final: i64 = 0;
    let pinged: i64 = 0;
    // Whether the client shut its side of the connection while the server stops, still reading.
    let half = false;
    while (true) {
      if (stopped === 0 && stop.aborted) {
        stopped = nowMs();
        until = gone.clone();
        await Http2.queue(out, Http2.goaway(last, 0), gone);
        for (let i: usize = 0; i < streams.length; i++) {
          if (streams[i].ended || streams[i].id === continuing) continue;
          streams[i].ended = true;
          Http2.forget(state, streams[i].id);
          await Http2.queue(out, Http2.reset(streams[i].id, 7), gone);
        }
      }
      const leaving = state.leaving.load();
      let over = false;
      if (stopped > 0 || leaving > 0) {
        over =
          state.active.load() === 0 &&
          (stopped > 0 || !streams.some((s) => !s.ended));
        const spent =
          nowMs() -
          (stopped > 0 ? stopped : Math.max(leaving, state.answered.load()));
        const most = Math.max(Http1.stopWait(state.wait), 1000);
        const given = state.ready.load() === 0 ? 1000 : most;
        if (stopped > 0 && !over && cut === 0 && spent > given) {
          await Http2.cut(out, state);
          cut = nowMs();
        }
        if (over || cut > 0) {
          // Closing while the client still reads, and so still sends, resets the connection, which
          // throws away what it hasn't read. A large body has all of the limit to be read; the end
          // of one, or what is smaller, has a second, since a client that has all it asked for may
          // read no further.
          const since = Math.max(cut, state.answered.load(), pinged);
          const answers = state.heard.load();
          if (half || since === 0 || (final > 0 && answers >= final)) break;
          const behind = answers < (final > 0 ? final - 1 : state.asked.load());
          if (behind ? spent > most : nowMs() - since > 1000) break;
          // Answers to PINGs nobody sent can't put off that second for ever.
          if (spent > most + 1000) break;
          if (final === 0) {
            const soon = AbortSignal.timeout(20);
            if (await Http2.ask(out, state, soon)) final = state.asked.load();
          }
        }
      }
      if (half) {
        if (gone.aborted) break;
        await sleep(20);
        continue;
      }
      const arriving = await Http2.grant(streams, out, gone);
      const answering = state.active.load() > 0;
      const now = nowMs();
      if (taken) heard = now;
      if (brought) moved = now;
      taken = false;
      brought = false;
      let deadline: i64 = 0;
      if (continuing !== 0) deadline = headBy;
      else if (limits.idleTimeout > 0) {
        // An answer may end while this waits, so waiting beside one also stops to look again.
        const ended = state.answered.load();
        if (arriving) deadline = moved;
        else if (answering) deadline = now;
        else deadline = ended > heard ? ended : heard;
        deadline += limits.idleTimeout;
      }
      const by =
        stopped > 0 || leaving > 0
          ? Http1.sooner(deadline, now + 20)
          : deadline;
      const head = await Http2.fill(conn, buffer, 9, until, by);
      if (head !== 1 && stopped === 0 && stop.aborted) continue;
      if (head < 0 && (stopped > 0 || over || by !== deadline)) continue;
      if (head === 0 && stopped > 0 && !gone.aborted) {
        half = true;
        continue;
      }
      if (head < 0 && continuing === 0 && (arriving || answering)) {
        if (arriving)
          for (let i: usize = 0; i < streams.length; i++)
            if (!streams[i].ended)
              await Http2.refuse(streams, i as i64, out, state, gone, 408);
        continue;
      }
      if (head !== 1) break;
      const length = Http2.frameLength(buffer);
      if (length > 16384) {
        code = 6;
        break;
      }
      const whole = await Http2.fill(
        conn,
        buffer,
        9 + length,
        until,
        Http1.after(stopped > 0 ? 1000 : limits.idleTimeout),
      );
      if (whole !== 1 && stopped === 0 && stop.aborted) continue;
      if (whole !== 1) break;
      const f = Http2.take(buffer);
      taken = true;
      if (continuing !== 0 && (f.kind !== 9 || f.id !== continuing)) {
        code = 1;
        break;
      }
      code = Http2.fault(f.kind, f.flags, f.id, length);
      if (code !== 0) break;
      if (pace.over(Http2.cost(f.kind, f.flags, f.payload))) {
        code = 11;
        break;
      }
      if (f.kind === 0) {
        // DATA: counted against the windows whether or not its stream still wants it.
        owed += length;
        if (owed >= 32768) {
          await Http2.queue(out, Http2.windowUpdate(0, owed), gone);
          owed = 0;
        }
        const at = Http2.find(streams, f.id);
        const data = Http2.unpadded(f.payload, f.flags, false);
        if (data === null) {
          code = 1;
          break;
        }
        if (at < 0 || streams[at as usize].ended) {
          if (f.id > last) {
            code = 1;
            break;
          }
          continue;
        }
        streams[at as usize].room -= length;
        streams[at as usize].owed += length;
        if (streams[at as usize].room < 0) {
          code = 3;
          break;
        }
        if (
          ((streams[at as usize].body.length + data.length) as i64) >
          limits.maxBodySize
        ) {
          await Http2.refuse(streams, at, out, state, gone, 413);
          continue;
        }
        if (data.length > 0) brought = true;
        Http1.append(streams[at as usize].body, data);
        if ((f.flags & 1) !== 0)
          await Http2.dispatch(
            streams,
            at,
            handler.clone(),
            host,
            limits,
            out,
            state,
            gone,
          );
      } else if (f.kind === 1 || f.kind === 9) {
        const opening = f.kind === 1;
        if (f.id % 2 === 0 || (!opening && continuing === 0)) {
          code = 1;
          break;
        }
        const fragment = opening
          ? Http2.unpadded(f.payload, f.flags, true)
          : f.payload;
        if (fragment === null) {
          code = 1;
          break;
        }
        let at = Http2.find(streams, f.id);
        if (opening) {
          if (at < 0) {
            Http2.prune(streams, state);
            streams.push(new Http2Stream(f.id));
            at = (streams.length as i64) - 1;
            if (f.id > last) {
              last = f.id;
              const initial = state.initial.load();
              const id = f.id;
              state.windows.update((w) => {
                w.sizes.set(id, initial);
              });
            } else {
              // The trailers of a request refused before its client had sent them all. They are
              // read, as the header table needs, and answered with nothing.
              streams[at as usize].headed = true;
              streams[at as usize].ended = true;
            }
          }
          continuingEnds = (f.flags & 1) !== 0;
          headBy = Http1.after(limits.headerTimeout);
        }
        Http1.append(streams[at as usize].block, fragment);
        const size = streams[at as usize].block.length as i64;
        if (size > 65536 && size > limits.maxHeaderSize) {
          code = 11;
          break;
        }
        if ((f.flags & 4) === 0) {
          continuing = f.id;
          continue;
        }
        continuing = 0;
        const block = streams[at as usize].block.splice(0);
        const fields = hpack.decode(block, 4096);
        if (fields === null) {
          code = 9;
          break;
        }
        // A second header block is the request's trailers, which end it.
        if (!streams[at as usize].headed) {
          streams[at as usize].fields = fields;
          streams[at as usize].headed = true;
          // Handlers whose clients reset their streams still run, so they have a limit of their own.
          const open = state.windows.update((w) => w.sizes.size as i64) - 1;
          if (
            stop.aborted ||
            leaving > 0 ||
            open > 100 ||
            state.active.load() >= 200
          ) {
            streams[at as usize].ended = true;
            Http2.forget(state, f.id);
            await Http2.queue(out, Http2.reset(f.id, 7), gone);
            if (pace.over(20)) {
              code = 11;
              break;
            }
            continue;
          }
          brought = true;
        } else if (!continuingEnds) {
          code = 1;
          break;
        } else if (
          !streams[at as usize].ended &&
          !Http2.validTrailers(fields)
        ) {
          streams[at as usize].ended = true;
          Http2.forget(state, f.id);
          await Http2.queue(out, Http2.reset(f.id, 1), gone);
          continue;
        }
        if (streams[at as usize].ended) {
          if (pace.over(20)) {
            code = 11;
            break;
          }
        } else if (hpack.over)
          await Http2.refuse(streams, at, out, state, gone, 431);
        else if (continuingEnds)
          await Http2.dispatch(
            streams,
            at,
            handler.clone(),
            host,
            limits,
            out,
            state,
            gone,
          );
      } else if (f.kind === 3) {
        if (f.id > last) {
          code = 1;
          break;
        }
        Http2.prune(streams, state);
        const at = Http2.find(streams, f.id);
        if (at >= 0) {
          streams[at as usize].client.abort();
          streams.splice(at, 1);
        }
        Http2.forget(state, f.id);
      } else if (f.kind === 4) {
        if ((f.flags & 1) !== 0) continue;
        let initial: i64 = -1;
        for (let i: usize = 0; i + 5 < f.payload.length; i += 6) {
          const key = ((f.payload[i] as i64) << 8) | (f.payload[i + 1] as i64);
          const value = Http2.u32(f.payload, i + 2);
          if (key === 4) {
            if (value > 2147483647) {
              code = 3;
              break;
            }
            initial = value;
          } else if (key === 5) {
            if (value < 16384 || value > 16777215) {
              code = 1;
              break;
            }
            // Larger frames gain nothing, and 64 of them may be queued.
            state.frame.store(value < 65536 ? value : 65536);
          }
        }
        if (code !== 0) break;
        // Applied once a frame, since one may repeat the setting thousands of times.
        if (initial >= 0) {
          const delta = initial - state.initial.exchange(initial);
          state.windows.update((w) => {
            for (const k of w.sizes.keys())
              if (k !== 0) w.sizes.set(k, w.sizes.get(k)! + delta);
          });
          if (delta > 0) Http2.wakeAll(state);
        }
        await Http2.queue(out, Http2.frame(4, 1, 0, []), gone);
      } else if (f.kind === 6) {
        if ((f.flags & 1) !== 0) {
          state.heard.add(1);
          pinged = nowMs();
        } else await Http2.queue(out, Http2.frame(6, 1, 0, f.payload), gone);
      } else if (f.kind === 7) {
        // The client opens no more streams, but still reads the answers to those it has.
        if (leaving === 0) {
          state.leaving.store(nowMs());
          Http2.wakeAll(state);
          if (state.wait === 0) spawn(Http2.left(conn.clone(), state.clone()));
        }
      } else if (f.kind === 8) {
        const n = Http2.u32(f.payload, 0) & 2147483647;
        const id = f.id;
        const res = state.windows.update(
          (w): { now: i64; existed: boolean } => {
            const had = w.sizes.get(id);
            if (had === null) return { now: 0, existed: false };
            w.sizes.set(id, had + n);
            return { now: had + n, existed: true };
          },
        );
        if (res.now > 2147483647) {
          code = 3;
          break;
        }
        if (n > 0 && res.existed) {
          if (id === 0) Http2.wakeAll(state);
          else Http2.wakeOne(state, id);
        }
      } else if (f.kind === 5) {
        code = 1;
        break;
      }
    }
    // A client gone, or a protocol error, ends every stream's request; a server stopping lets
    // those being answered finish.
    Http2.prune(streams, state);
    if (code !== 0 || !stop.aborted) for (const s of streams) s.client.abort();
    if (code !== 0 || stopped === 0)
      await Http2.queue(out, Http2.goaway(last, code), gone);
  }

  // Drops the streams that are over: refused, or answered to the end.
  static prune(streams: Mut<Http2Stream[]>, state: Ref<shared<__h2State>>) {
    for (let i = (streams.length as i64) - 1; i >= 0; i--) {
      const id = streams[i as usize].id;
      if (
        streams[i as usize].ended &&
        !state.windows.update((w) => w.sizes.has(id))
      )
        streams.splice(i, 1);
    }
  }

  // Whether any request is still arriving, after giving those back the window their bodies have
  // used. While they hold over 128 MiB between them only the largest gets its back, so one
  // connection can't fill memory with bodies it never ends, and yet one can always end.
  static async grant(
    streams: Mut<Http2Stream[]>,
    out: Ref<Channel<u8[]>>,
    gone: Ref<AbortSignal>,
  ): Promise<boolean> {
    let held: i64 = 0;
    let largest: i64 = -1;
    for (let i: usize = 0; i < streams.length; i++) {
      if (streams[i].ended) continue;
      const size = streams[i].body.length;
      held += size as i64;
      if (largest < 0 || size > streams[largest as usize].body.length)
        largest = i as i64;
    }
    for (let i: usize = 0; i < streams.length; i++) {
      const n = streams[i].owed;
      // Given back by the half, not for each frame, which may bring a single byte.
      if (streams[i].ended || n < 32768) continue;
      if (held > 134217728 && (i as i64) !== largest) continue;
      streams[i].room += n;
      streams[i].owed = 0;
      await Http2.queue(out, Http2.windowUpdate(streams[i].id, n), gone);
    }
    return largest >= 0;
  }

  static find(streams: Ref<Http2Stream[]>, id: i64): i64 {
    for (let i: usize = 0; i < streams.length; i++)
      if (streams[i].id === id) return i as i64;
    return -1;
  }

  // 1 once the buffer holds need bytes, 0 when the connection ends or the server stops, and -1
  // once the deadline passes, where 0 is none.
  static async fill(
    conn: Ref<TcpStream>,
    buffer: Mut<u8[]>,
    need: i64,
    stop: Ref<AbortSignal>,
    deadline: i64,
  ): Promise<i64> throws IoError {
    while ((buffer.length as i64) < need) {
      const got = await Http1.readBy(conn, stop, deadline);
      if (got === null) return -1;
      if (got.length === 0) return 0;
      for (const b of got) buffer.push(b);
    }
    return 1;
  }

  // Answers a stream at once with a bare status and ends it, as for a body over the limit.
  static async refuse(
    streams: Mut<Http2Stream[]>,
    at: i64,
    out: Ref<Channel<u8[]>>,
    state: Ref<shared<__h2State>>,
    gone: Ref<AbortSignal>,
    status: i64,
  ): Promise<void> {
    streams[at as usize].ended = true;
    streams[at as usize].body = [];
    const id = streams[at as usize].id;
    Http2.forget(state, id);
    let block: u8[] = [];
    Http2.putStatus(block, status);
    await Http2.queue(
      out,
      Http2.headers(id, block, true, state.frame.load()),
      gone,
    );
    await Http2.queue(out, Http2.reset(id, 0), gone);
  }

  // Hands a stream whose request has ended to a task that answers it.
  static async dispatch(
    streams: Mut<Http2Stream[]>,
    at: i64,
    handler: ServeHandler,
    host: string,
    limits: Ref<__serveLimits>,
    out: Ref<Channel<u8[]>>,
    state: Ref<shared<__h2State>>,
    gone: Ref<AbortSignal>,
  ): Promise<void> {
    streams[at as usize].ended = true;
    const id = streams[at as usize].id;
    let req = Http2.request(
      streams[at as usize].fields,
      host,
      limits.secure,
      streams[at as usize].client.signal.clone(),
      streams[at as usize].body.length as i64,
    );
    streams[at as usize].fields = [];
    if (req === null) {
      Http2.forget(state, id);
      await Http2.queue(out, Http2.reset(id, 1), gone);
      return;
    }
    req.__setBody(streams[at as usize].body.splice(0));
    req.remoteAddr = __clientAddr(limits.peer, req.headers, limits.trustProxy);
    req.clientCertificate =
      limits.clientCert !== null ? limits.clientCert.clone() : null;
    state.active.add(1);
    spawn(
      Http2.respond(
        handler,
        req,
        id,
        out.clone(),
        state.clone(),
        gone.clone(),
        limits.trace,
        limits.server,
        limits.serverTiming,
        limits.error.clone(),
      ),
    );
  }

  // Runs a stream's handler on a task of its own, so a panic answers only its stream, with serve's
  // error response or a 500, then sends the response within the windows. A streamed body stops
  // when the client resets the stream or the connection goes, and one that panics resets the stream.
  static async respond(
    handler: ServeHandler,
    req: Request,
    id: i64,
    out: Channel<u8[]>,
    state: shared<__h2State>,
    gone: AbortSignal,
    trace: boolean,
    server: string,
    timing: boolean,
    error: __serveError,
  ): Promise<void> {
    const head = req.method === "HEAD";
    const range = req.method === "GET" ? req.headers.get("range") : null;
    const ifRange = req.headers.get("if-range");
    const client = req.signal.clone();
    let traced: __traceRecord[] = [];
    let outer: i64[] = [];
    if (trace && __traceOn()) {
      outer = __traceWords();
      traced.push(__traceRequest(req));
    }
    const method = req.method.clone();
    const path = req.path.clone();
    let errHeaders: Record<string, string> = {};
    if (__errorsWantsHeaders()) {
      for (const [k, v] of req.headers.entries()) {
        errHeaders[k] = v;
      }
    }
    const errScope = __errorsBeginRequest(
      req.method.clone(),
      req.url.clone(),
      req.remoteAddr.clone(),
      errHeaders,
    );
    let res: Response;
    // A budget with no limits, so std:log and std:metrics see what the stream's handler costs.
    const budget = unsafe { fsh_rt_budget_new(0, 0, 0) };
    try {
      unsafe {
        fsh_rt_budget_enter(budget);
      }
      const running = spawn(Http1.handle(handler, req));
      unsafe {
        fsh_rt_budget_enter(0);
      }
      __errorsDetachRequest(errScope);
      if (traced.length > 0) __traceEnter(outer);
      res = await running.join();
      __errorsEndRequest(errScope);
    } catch (e) {
      __errorsPanickedIn(
        errScope,
        e.message.clone(),
        method.clone(),
        path.clone(),
      );
      res = await Http1.panicked(error, e);
    }
    unsafe {
      fsh_rt_budget_release(budget);
    }
    if (res.__dropped()) {
      if (traced.length > 0) __traceServed(traced, 0);
      await Http2.queue(out, Http2.reset(id, 2), gone);
      Http2.answered(state, id);
      return;
    }
    // Nothing may follow a stream's reset, the client's or a stopping server's.
    if (!state.windows.update((w) => w.sizes.has(id))) {
      if (traced.length > 0) __traceServed(traced, res.status);
      Http2.answered(state, id);
      return;
    }
    Http1.identify(res, server, timing);
    Http1.ranged(res, range, ifRange);
    // A response HTTP/2 can't carry, a 101 among them, goes out as a 500.
    if (!Http1.sendable(res))
      res = new Response("Internal Server Error\n", { status: 500 });
    if (traced.length > 0) __traceServed(traced, res.status);
    const bodiless = head || res.status === 204 || res.status === 304;
    const byteStream = res.__byteStream();
    const stream = res.__stream();
    const streamed = byteStream !== null || stream !== null;
    const block = Http2.responseBlock(res, streamed);
    const empty = bodiless || (!streamed && res.__length() === 0);
    if (empty) Http2.forget(state, id);
    const ready = byteStream !== null ? res.__ready() : stream === null;
    if (ready) state.ready.add(1);
    const started = await Http2.queue(
      out,
      Http2.headers(id, block, empty, state.frame.load()),
      gone,
    );
    if (started && !empty && (streamed || res.__streamed())) {
      // On a task of its own, since the generator may panic, and the client waits for an end.
      const either = AbortSignal.any([client, gone.clone()]);
      try {
        await spawn(
          Http2.stream(
            out.clone(),
            state.clone(),
            id,
            res,
            byteStream,
            stream,
            either,
            gone.clone(),
          ),
        ).join();
      } catch (e) {
        __errorsPanicked(e.message.clone(), method, path);
        await Http2.queue(out, Http2.reset(id, 2), gone);
      }
    } else if (started && !empty) {
      const body = res.__bytes();
      const ends = res.__trailers() === null;
      const open = await Http2.data(out, state, id, body, ends, gone);
      if (open) await Http2.finish(out, state, id, res, gone);
    }
    if (ready) state.ready.sub(1);
    Http2.answered(state, id);
  }

  // Sends a streamed response's body as it comes, until either says the client reset the stream or
  // the connection went.
  static async stream(
    out: Channel<u8[]>,
    state: shared<__h2State>,
    id: i64,
    given: Response,
    byteStream: ReadableStream<u8[]> | null,
    stream: Dyn<AsyncGenerator<string>> | null,
    either: AbortSignal,
    gone: AbortSignal,
  ): Promise<void> {
    let res = given;
    let open = true;
    if (byteStream !== null) {
      let chunks = byteStream.__values();
      while (open && !either.aborted) {
        const chunk = await Promise.race([
          Http1.nextBytes(chunks),
          Http1.abortOfBytes(either),
        ]);
        if (chunk === null) {
          // Its source failed, so ending it cleanly would pass a part of it for the whole.
          if (res.__broken()) {
            Http2.forget(state, id);
            await Http2.queue(out, Http2.reset(id, 2), gone);
            return;
          }
          break;
        }
        open = await Http2.data(out, state, id, chunk, false, gone);
      }
    } else if (res.__stored() !== null) {
      open = await Http2.sendStored(out, state, id, res, either, gone);
    } else if (stream !== null) {
      let pieces = stream;
      while (open && !either.aborted) {
        const piece = await Promise.race([
          Http1.next(pieces),
          Http1.abortOfText(either),
        ]);
        if (piece === null) break;
        const bytes = new TextEncoder().encode(piece);
        open = await Http2.data(out, state, id, bytes, false, gone);
      }
    }
    if (open && !either.aborted) await Http2.finish(out, state, id, res, gone);
  }

  static answered(state: Ref<shared<__h2State>>, id: i64) {
    Http2.forget(state, id);
    state.answered.store(nowMs());
    state.active.sub(1);
  }

  // Sends a stored body within the windows, and says whether all of it went. A file that ends before
  // the length the headers gave resets the stream, so the client sees the body cut off. The file
  // closes once its last piece is read, since a client can keep many streams waiting on their
  // windows at the cost of one connection.
  static async sendStored(
    out: Ref<Channel<u8[]>>,
    state: Ref<shared<__h2State>>,
    id: i64,
    res: Mut<Response>,
    either: Ref<AbortSignal>,
    gone: Ref<AbortSignal>,
  ): Promise<boolean> {
    let left = res.__stored();
    res.__setBody([]);
    while (left !== null) {
      if (either.aborted) return false;
      const piece = await __storedPiece(left, 0, state.wait);
      const n = piece.length as i64;
      if (n === 0) {
        Http2.forget(state, id);
        await Http2.queue(out, Http2.reset(id, 2), gone);
        return false;
      }
      left.start += n;
      left.length -= n;
      if (left.length === 0) left = null;
      const sent = await Http2.data(out, state, id, piece, false, gone);
      if (!sent) return false;
    }
    return true;
  }

  // Sends one request as stream 1 of a connection whose peer chose HTTP/2 and reads the reply
  // whole, its trailers included. maxBytes bounds the response body when positive.
  static async exchange(
    conn: Ref<TcpStream>,
    scheme: string,
    method: string,
    authority: string,
    path: string,
    headers: Ref<Headers>,
    body: Ref<u8[]>,
    signal: AbortSignal,
    maxBytes?: i64,
  ): Promise<__h2Reply> throws IoError | AbortError {
    const limit = maxBytes ?? 0;
    let status: i64 = 0;
    let fields = new Headers();
    let trailers = new Headers();
    let data: u8[] = [];
    for await (const ev of __h2ExchangeStream(
      conn.clone(),
      scheme,
      method,
      authority,
      path,
      headers.clone(),
      body.clone(),
      signal,
    )) {
      if (ev.kind === 1) {
        status = ev.status;
        fields = ev.headers;
      } else if (ev.kind === 2) {
        if (limit > 0 && ((data.length + ev.data.length) as i64) > limit)
          throw new IoError(
            "the response's body is over " + String(limit) + " bytes",
          );
        Http1.append(data, ev.data);
      } else if (ev.kind === 3) {
        trailers = ev.headers;
      }
    }
    return { status: status, headers: fields, body: data, trailers: trailers };
  }

  // Reads until the buffer holds need bytes, which must come before the connection ends.
  static async more(
    conn: Ref<TcpStream>,
    buffer: Mut<u8[]>,
    need: i64,
    signal: Ref<AbortSignal>,
  ): Promise<void> throws IoError | AbortError {
    while ((buffer.length as i64) < need) {
      const got = await Http1.more(conn, signal, "the HTTP/2 response ended");
      for (const b of got) buffer.push(b);
    }
  }
}

// Sends one request as stream 1 of a connection whose peer chose HTTP/2 and yields response
// headers, each DATA chunk as it arrives, and any trailers incrementally.
async function* __h2ExchangeStream(
  conn: TcpStream,
  scheme: string,
  method: string,
  authority: string,
  path: string,
  headers: Headers,
  body: u8[],
  signal: AbortSignal,
): AsyncGenerator<__h2Event> throws IoError | AbortError {
  let block: u8[] = [];
  Http2.putField(block, ":method", method);
  Http2.putField(block, ":scheme", scheme);
  Http2.putField(block, ":authority", authority);
  Http2.putField(block, ":path", path);
  for (let i: usize = 0; i < headers.names.length; i++) {
    const name = headers.names[i];
    if (!Http1.isToken(name) || Http1.hasBreak(headers.__values[i]))
      throw new IoError(
        "can't send the request: header '" +
          name +
          "' holds a line break or isn't a header name",
      );
    const te = name === "te" && headers.__values[i] !== "trailers";
    if (!Http2.connectionField(name) && name !== "content-length" && !te)
      Http2.putField(block, name, headers.__values[i]);
  }
  if (!headers.has("accept")) Http2.putField(block, "accept", "*/*");
  if (!headers.has("user-agent")) Http2.putField(block, "user-agent", "fish");
  const size = body.length as i64;
  if (size > 0 || method === "POST" || method === "PUT" || method === "PATCH")
    Http2.putField(block, "content-length", String(size));
  let opening = Http2.preface();
  const settings: i64[] = [2, 0, 6, 65536];
  for (const b of Http2.settings(settings)) opening.push(b);
  for (const b of Http2.headers(1, block, size === 0, 16384)) opening.push(b);
  await conn.write(opening, signal.clone());
  let sendConnection: i64 = 65535;
  let sendStream: i64 = 65535;
  let frameMost: i64 = 16384;
  let initial: i64 = 65535;
  let sent: i64 = 0;
  let hpack = new Http2Hpack(65536);
  let pace = new Http2Pace();
  let buffer: u8[] = [];
  let fragments: u8[] = [];
  let continuing = false;
  let ends = false;
  let status: i64 = 0;
  while (true) {
    while (sent < size && sendConnection > 0 && sendStream > 0) {
      let take = size - sent;
      if (take > frameMost) take = frameMost;
      if (take > sendConnection) take = sendConnection;
      if (take > sendStream) take = sendStream;
      let chunk: u8[] = [];
      for (let i = sent; i < sent + take; i++) chunk.push(body[i as usize]);
      sent += take;
      sendConnection -= take;
      sendStream -= take;
      await conn.write(
        Http2.frame(0, sent === size ? 1 : 0, 1, chunk),
        signal.clone(),
      );
    }
    await Http2.more(conn, buffer, 9, signal);
    const length = Http2.frameLength(buffer);
    if (length > 16384)
      throw new IoError(
        "the server sent a frame over 16 KiB, which this side didn't allow",
      );
    await Http2.more(conn, buffer, 9 + length, signal);
    const f = Http2.take(buffer);
    const headed = f.kind === 1 || f.kind === 9;
    if (
      Http2.fault(f.kind, f.flags, f.id, length) !== 0 ||
      continuing !== (f.kind === 9) ||
      (headed && f.id !== 1) ||
      f.kind === 5
    )
      throw new IoError(
        "the server sent an HTTP/2 frame of type " +
          String(f.kind) +
          " and " +
          String(length) +
          " bytes on stream " +
          String(f.id) +
          ", which isn't allowed there",
      );
    if (pace.over(Http2.cost(f.kind, f.flags, f.payload)))
      throw new IoError(
        "the server sent over 100,000 HTTP/2 frames with nothing in them in ten seconds",
      );
    if (f.kind === 4) {
      if ((f.flags & 1) !== 0) continue;
      for (let i: usize = 0; i + 5 < f.payload.length; i += 6) {
        const key = ((f.payload[i] as i64) << 8) | (f.payload[i + 1] as i64);
        const value = Http2.u32(f.payload, i + 2);
        if (key === 4) {
          if (value > 2147483647)
            throw new IoError("the server's HTTP/2 window is over 2 GiB");
          sendStream += value - initial;
          initial = value;
        } else if (key === 5 && value >= 16384 && value <= 16777215)
          frameMost = value;
      }
      await conn.write(Http2.frame(4, 1, 0, []), signal.clone());
    } else if (f.kind === 6) {
      if ((f.flags & 1) === 0)
        await conn.write(Http2.frame(6, 1, 0, f.payload), signal.clone());
    } else if (f.kind === 8) {
      const n = Http2.u32(f.payload, 0) & 2147483647;
      if (f.id === 0) sendConnection += n;
      else if (f.id === 1) sendStream += n;
      if (sendConnection > 2147483647 || sendStream > 2147483647)
        throw new IoError("the server's HTTP/2 window is over 2 GiB");
    } else if (f.kind === 7) {
      if ((Http2.u32(f.payload, 0) & 2147483647) < 1)
        throw new IoError(
          "the server went away before answering, with HTTP/2 error " +
            String(Http2.u32(f.payload, 4)),
        );
    } else if (f.kind === 3 && f.id === 1) {
      throw new IoError(
        "the server reset the stream with HTTP/2 error " +
          String(Http2.u32(f.payload, 0)),
      );
    } else if (headed) {
      const fragment =
        f.kind === 1 ? Http2.unpadded(f.payload, f.flags, true) : f.payload;
      if (fragment === null)
        throw new IoError("the server's HEADERS frame is malformed");
      Http1.append(fragments, fragment);
      if (f.kind === 1) ends = (f.flags & 1) !== 0;
      continuing = (f.flags & 4) === 0;
      if (fragments.length > 65536)
        throw new IoError("the response's headers are over 64 KiB");
      if (continuing) continue;
      const decoded = hpack.decode(fragments.splice(0), 4096);
      if (decoded === null)
        throw new IoError("the server's header block isn't valid HPACK");
      if (hpack.over)
        throw new IoError("the response's headers are over 64 KiB");
      if (status >= 200) {
        if (!ends)
          throw new IoError(
            "the server sent headers after its response's that don't end it",
          );
        let trailers = new Headers();
        for (let i: usize = 0; i + 1 < decoded.length; i += 2)
          trailers.append(decoded[i], decoded[i + 1]);
        yield { kind: 3, status: 0, headers: trailers, data: [] };
      } else {
        let given = new Headers();
        let code: i64 = -1;
        for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
          if (decoded[i] === ":status") code = Http1.digits(decoded[i + 1]);
          else if (!decoded[i].startsWith(":"))
            given.append(decoded[i], decoded[i + 1]);
        }
        if (code < 100 || code > 999)
          throw new IoError("the server's response has no :status");
        if (code >= 200) {
          status = code;
          yield { kind: 1, status: code, headers: given, data: [] };
        } else if (pace.over(20))
          throw new IoError(
            "the server sent over 5,000 interim responses in ten seconds",
          );
      }
      if (ends) break;
    } else if (f.kind === 0 && f.id === 1) {
      const piece = Http2.unpadded(f.payload, f.flags, false);
      if (piece === null)
        throw new IoError("the server's DATA frame is malformed");
      if (piece.length > 0)
        yield { kind: 2, status: 0, headers: new Headers(), data: piece };
      if ((f.flags & 1) !== 0) break;
      if (length > 0) {
        let update = Http2.windowUpdate(0, length);
        for (const b of Http2.windowUpdate(1, length)) update.push(b);
        await conn.write(update, signal.clone());
      }
    }
  }
  if (status < 200)
    throw new IoError(
      "the server ended the stream before its response's headers",
    );
}
