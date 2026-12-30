// Streaming byte-to-string decoder matching node:string_decoder: decodes bytes arriving in chunks
// without splitting multi-byte UTF-8, UTF-16LE (including surrogate pairs), or base64/base64url
// quanta across chunk boundaries.

function normalizeEncoding(encoding: string): string throws TypeError {
  const lower = encoding.toLowerCase();
  if (lower === "utf8" || lower === "utf-8") return "utf8";
  if (
    lower === "utf16le" ||
    lower === "utf-16le" ||
    lower === "ucs2" ||
    lower === "ucs-2"
  )
    return "utf16le";
  if (lower === "latin1" || lower === "binary") return "latin1";
  if (lower === "ascii") return "ascii";
  if (lower === "base64") return "base64";
  if (lower === "base64url") return "base64url";
  if (lower === "hex") return "hex";
  throw new TypeError("Unknown encoding: " + encoding);
}

// ISO-8859-1 (latin1/binary) maps each byte 0x00..0xFF to code point U+0000..U+00FF; ascii masks
// each byte to 7 bits. Encoded into UTF-8 bytes and decoded once to avoid O(n^2) concatenation.
function decodeSingleByte(bytes: Ref<u8[]>, maskAscii: boolean): string {
  let out: u8[] = [];
  out.reserve(bytes.length as i64);
  for (const b of bytes) {
    const c = maskAscii ? b & 127 : b;
    if (c < 128) out.push(c);
    else {
      out.push(192 | (c >> 6));
      out.push(128 | (c & 63));
    }
  }
  return new TextDecoder("utf-8", { ignoreBOM: true }).decode(out);
}

export class StringDecoder {
  #encoding: string;
  #decoder: TextDecoder;
  // Trailing 0..2 bytes buffered between base64/base64url chunks; a Lock so a const decoder can
  // stream chunks without needing a Mut receiver.
  #held: Lock<u8[]>;

  constructor(encoding: string = "utf8") throws TypeError {
    const normalized = normalizeEncoding(encoding);
    this.#encoding = normalized;
    this.#decoder =
      normalized === "utf16le"
        ? new TextDecoder("utf-16le", { ignoreBOM: true })
        : new TextDecoder("utf-8", { ignoreBOM: true });
    const start: u8[] = [];
    this.#held = new Lock(start);
  }

  get encoding(): string {
    return this.#encoding;
  }

  // Decodes a chunk of bytes into text, holding any incomplete trailing multi-byte sequence or
  // base64 quantum until the next write() or end(). A string input is returned unchanged.
  write(buffer: Ref<u8[] | string>): string {
    if (typeof buffer === "string") return buffer.clone();
    if (buffer.length === 0) return "";
    if (this.#encoding === "utf8" || this.#encoding === "utf16le")
      return this.#decoder.decode(buffer, { stream: true });
    if (this.#encoding === "hex") return buffer.toHex();
    if (this.#encoding === "latin1") return decodeSingleByte(buffer, false);
    if (this.#encoding === "ascii") return decodeSingleByte(buffer, true);
    const whole = this.#held.update((held): u8[] => {
      let combined = held.clone();
      for (const b of buffer) combined.push(b);
      const rem = combined.length % 3;
      const take = combined.length - rem;
      held.length = 0;
      for (let i = take; i < combined.length; i++) held.push(combined[i]);
      let out: u8[] = [];
      out.reserve(take as i64);
      for (let i: usize = 0; i < take; i++) out.push(combined[i]);
      return out;
    });
    if (whole.length === 0) return "";
    return this.#encoding === "base64"
      ? whole.toBase64()
      : whole.toBase64({ alphabet: "base64url", omitPadding: true });
  }

  // Decodes any final chunk, flushes buffered incomplete bytes (U+FFFD for truncated UTF-8 or
  // UTF-16LE, padded base64 or unpadded base64url), and resets state for reuse.
  end(buffer?: u8[] | string): string {
    if (buffer === undefined) return this.#flush();
    if (typeof buffer === "string") return buffer + this.#flush();
    if (this.#encoding === "utf8" || this.#encoding === "utf16le")
      return this.#decoder.decode(buffer, { stream: false });
    if (this.#encoding === "hex") return buffer.toHex();
    if (this.#encoding === "latin1") return decodeSingleByte(buffer, false);
    if (this.#encoding === "ascii") return decodeSingleByte(buffer, true);
    const all = this.#held.update((held): u8[] => {
      let combined = held.clone();
      for (const b of buffer) combined.push(b);
      held.length = 0;
      return combined;
    });
    if (all.length === 0) return "";
    return this.#encoding === "base64"
      ? all.toBase64()
      : all.toBase64({ alphabet: "base64url", omitPadding: true });
  }

  #flush(): string {
    if (this.#encoding === "utf8" || this.#encoding === "utf16le") {
      const empty: u8[] = [];
      return this.#decoder.decode(empty, { stream: false });
    }
    if (this.#encoding === "base64" || this.#encoding === "base64url") {
      const left = this.#held.update((held): u8[] => {
        const out = held.clone();
        held.length = 0;
        return out;
      });
      if (left.length === 0) return "";
      return this.#encoding === "base64"
        ? left.toBase64()
        : left.toBase64({ alphabet: "base64url", omitPadding: true });
    }
    return "";
  }
}
