// Unit tests for node:string_decoder's StringDecoder.
import { Buffer } from "std:buffer";
import { StringDecoder } from "../../src/std/modules/string_decoder.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { same } from "./support.fsh";

function makeDecoder(encoding?: string): StringDecoder {
  try {
    return encoding === undefined
      ? new StringDecoder()
      : new StringDecoder(encoding);
  } catch (e) {
    panic(`unexpected error creating StringDecoder: ${e.message}`);
  }
}

test("node:string_decoder is registered in std under node:, std:, and bare names", () => {
  assert(STD_MODULES["string_decoder"] !== undefined, "STD_MODULES entry");
  same(stdModule("node:string_decoder") ?? "", "string_decoder", "node: name");
  same(stdModule("std:string_decoder") ?? "", "string_decoder", "std: name");
  same(stdModule("string_decoder") ?? "", "string_decoder", "bare name");
});

test("encoding normalization and invalid encoding rejection", () => {
  same(makeDecoder().encoding, "utf8", "default encoding");
  same(makeDecoder("utf8").encoding, "utf8", "utf8");
  same(makeDecoder("utf-8").encoding, "utf8", "utf-8");
  same(makeDecoder("UTF-8").encoding, "utf8", "UTF-8");
  same(makeDecoder("UTF8").encoding, "utf8", "UTF8");
  same(makeDecoder("utf16le").encoding, "utf16le", "utf16le");
  same(makeDecoder("utf-16le").encoding, "utf16le", "utf-16le");
  same(makeDecoder("UTF-16LE").encoding, "utf16le", "UTF-16LE");
  same(makeDecoder("ucs2").encoding, "utf16le", "ucs2");
  same(makeDecoder("ucs-2").encoding, "utf16le", "ucs-2");
  same(makeDecoder("latin1").encoding, "latin1", "latin1");
  same(makeDecoder("binary").encoding, "latin1", "binary");
  same(makeDecoder("LATIN1").encoding, "latin1", "LATIN1");
  same(makeDecoder("ascii").encoding, "ascii", "ascii");
  same(makeDecoder("ASCII").encoding, "ascii", "ASCII");
  same(makeDecoder("base64").encoding, "base64", "base64");
  same(makeDecoder("base64url").encoding, "base64url", "base64url");
  same(makeDecoder("hex").encoding, "hex", "hex");

  for (const bad of ["bogus", "utf-32", "utf16be", ""]) {
    let threw = false;
    let msg = "";
    try {
      const _d = new StringDecoder(bad);
    } catch (e) {
      threw = true;
      msg = e.message;
    }
    assert(threw, `expected error for invalid encoding '${bad}'`);
    assert(
      msg.includes("Unknown encoding"),
      `expected clear error for '${bad}', got: ${msg}`,
    );
  }
});

test("UTF-8 multi-byte characters split byte-by-byte (2, 3, and 4 bytes)", () => {
  const decoder = makeDecoder("utf8");

  // 2-byte cent sign: U+00A2 = [0xC2, 0xA2]
  same(decoder.write(new Uint8Array([0xc2])), "", "cent byte 1");
  same(decoder.write(new Uint8Array([0xa2])), "¢", "cent byte 2");

  // 3-byte euro sign: U+20AC = [0xE2, 0x82, 0xAC]
  same(decoder.write(new Uint8Array([0xe2])), "", "euro byte 1");
  same(decoder.write(new Uint8Array([0x82])), "", "euro byte 2");
  same(decoder.write(new Uint8Array([0xac])), "€", "euro byte 3");

  // 4-byte rocket emoji: U+1F680 = [0xF0, 0x9F, 0x9A, 0x80]
  same(decoder.write(new Uint8Array([0xf0])), "", "rocket byte 1");
  same(decoder.write(new Uint8Array([0x9f])), "", "rocket byte 2");
  same(decoder.write(new Uint8Array([0x9a])), "", "rocket byte 3");
  same(decoder.write(new Uint8Array([0x80])), "🚀", "rocket byte 4");

  same(decoder.end(), "", "clean end after complete chars");
});

test("UTF-8 mixed ASCII and multi-byte across Buffer chunks and BOM preservation", () => {
  const decoder = makeDecoder("utf-8");
  const full = Buffer.from("a¢b€c🚀d");
  let out = "";
  for (let i: i64 = 0; i < (full.length as i64); i++) {
    out += decoder.write(full.slice(i, i + 1));
  }
  out += decoder.end();
  same(out, "a¢b€c🚀d", "byte-by-byte mixed string");

  // BOM split across chunks is preserved (unlike default TextDecoder)
  const bomDecoder = makeDecoder("utf8");
  same(bomDecoder.write(new Uint8Array([0xef, 0xbb])), "", "bom part 1");
  same(bomDecoder.write(new Uint8Array([0xbf, 0x61])), "\uFEFFa", "bom part 2");
  same(bomDecoder.end(), "", "bom end");
});

test("UTF-8 invalid sequences and truncated trailing bytes on end()", () => {
  const decoder = makeDecoder("utf8");

  // Lone continuation byte and invalid lead byte emit replacement char immediately
  same(decoder.write(new Uint8Array([0x80])), "\uFFFD", "lone continuation");
  same(decoder.write(new Uint8Array([0xc0, 0xaf])), "\uFFFD\uFFFD", "overlong");
  same(
    decoder.write(new Uint8Array([0xed, 0xa0, 0x80])),
    "\uFFFD\uFFFD\uFFFD",
    "utf-8 surrogate",
  );
  same(
    decoder.write(new Uint8Array([0xf4, 0x90, 0x80, 0x80])),
    "\uFFFD\uFFFD\uFFFD\uFFFD",
    "out of range code point",
  );

  // Truncated 3-byte sequence flushed on end()
  same(decoder.write(new Uint8Array([0xe2, 0x82])), "", "held truncated euro");
  same(decoder.end(), "\uFFFD", "flushed truncated euro");

  // Truncated 4-byte sequence flushed via end(chunk)
  same(decoder.write(new Uint8Array([0xf0, 0x9f])), "", "held rocket prefix");
  same(decoder.end(new Uint8Array([0x9a])), "\uFFFD", "end with 3 of 4 bytes");
});

test("UTF-16LE odd-byte split, surrogate pair split, BOM, and truncation", () => {
  const decoder = makeDecoder("utf16le");

  // "A" = 0x0041 -> LE [0x41, 0x00]
  same(decoder.write(new Uint8Array([0x41])), "", "odd byte 1");
  same(decoder.write(new Uint8Array([0x00])), "A", "odd byte 2");

  // Rocket U+1F680 = surrogate pair 0xD83D 0xDE80 -> LE [0x3D, 0xD8, 0x80, 0xDE]
  same(decoder.write(new Uint8Array([0x3d, 0xd8])), "", "high surrogate held");
  same(decoder.write(new Uint8Array([0x80])), "", "low surrogate byte 1 held");
  same(decoder.write(new Uint8Array([0xde])), "🚀", "surrogate pair completed");
  same(decoder.end(), "", "clean utf16le end");

  // Byte-by-byte UTF-16LE surrogate pair via ucs-2 alias
  const ucs2 = makeDecoder("ucs-2");
  let acc = "";
  const ucs2Bytes = new Uint8Array([0x3d, 0xd8, 0x80, 0xde, 0x21, 0x00]);
  for (const b of ucs2Bytes) {
    acc += ucs2.write(new Uint8Array([b]));
  }
  acc += ucs2.end();
  same(acc, "🚀!", "ucs-2 byte-by-byte");

  // High surrogate followed by non-surrogate
  const badPair = makeDecoder("utf-16le");
  same(badPair.write(new Uint8Array([0x3d, 0xd8])), "", "held high surrogate");
  same(
    badPair.write(new Uint8Array([0x41, 0x00])),
    "\uFFFDA",
    "unpaired high surrogate then A",
  );
  same(badPair.end(), "", "end after unpaired");

  // Truncated odd byte on end()
  const oddEnd = makeDecoder("utf16le");
  same(oddEnd.write(new Uint8Array([0x41])), "", "held odd byte");
  same(oddEnd.end(), "\uFFFD", "flushed odd byte");

  // Dangling high surrogate on end()
  const surrEnd = makeDecoder("utf16le");
  same(surrEnd.write(new Uint8Array([0x3d, 0xd8])), "", "held dangling high");
  same(surrEnd.end(), "\uFFFD", "flushed dangling high");

  // UTF-16LE BOM preserved
  const bom = makeDecoder("utf16le");
  same(
    bom.write(new Uint8Array([0xff, 0xfe, 0x61, 0x00])),
    "\uFEFFa",
    "utf16le bom preserved",
  );
});

test("base64 and base64url split across non-multiple-of-3 boundaries", () => {
  const b64 = makeDecoder("base64");
  // "Man" = [0x4d, 0x61, 0x6e] -> "TWFu"
  same(b64.write(new Uint8Array([0x4d])), "", "b64 byte 1 held");
  same(b64.write(new Uint8Array([0x61])), "", "b64 byte 2 held");
  same(b64.write(new Uint8Array([0x6e])), "TWFu", "b64 quantum emitted");
  // "Ma" -> held, padded on end()
  same(b64.write(new Uint8Array([0x4d, 0x61])), "", "b64 2 bytes held");
  same(b64.end(), "TWE=", "b64 end padding 1=");

  // 2 + 2 bytes: first 3 emitted, 1 left -> padded with == on end()
  const b64b = makeDecoder("base64");
  same(b64b.write(new Uint8Array([0x61, 0x62])), "", "2 bytes held");
  same(b64b.write(new Uint8Array([0x63, 0x64])), "YWJj", "3 emitted, 1 held");
  same(b64b.end(), "ZA==", "1 remaining padded with ==");

  // base64url: uses - and _ and omits padding
  const b64u = makeDecoder("base64url");
  same(b64u.write(new Uint8Array([0xfb])), "", "b64url byte 1 held");
  same(b64u.end(new Uint8Array([0xff])), "-_8", "b64url unpadded end");
});

test("ascii, latin1/binary, and hex encodings", () => {
  const ascii = makeDecoder("ascii");
  same(
    ascii.write(new Uint8Array([0xc1, 0x41, 0xe2])),
    "AAb",
    "ascii masks high bit",
  );
  same(ascii.end(), "", "ascii end");

  const latin1 = makeDecoder("latin1");
  const l = latin1.write(new Uint8Array([0x80, 0x9f, 0xff]));
  same(`${l.charCodeAt(0)}`, "128", "latin1 0x80 is U+0080");
  same(`${l.charCodeAt(1)}`, "159", "latin1 0x9F is U+009F");
  same(`${l.charCodeAt(2)}`, "255", "latin1 0xFF is U+00FF");
  same(latin1.end(), "", "latin1 end");

  const binary = makeDecoder("binary");
  same(binary.write(new Uint8Array([0x48, 0x69, 0xff])), "Hiÿ", "binary");

  const hex = makeDecoder("hex");
  same(hex.write(new Uint8Array([0xde, 0xad])), "dead", "hex chunk 1");
  same(hex.end(new Uint8Array([0xbe, 0xef])), "beef", "hex end chunk");
});

test("string input, empty chunks, and decoder reuse after end()", () => {
  const utf8 = makeDecoder("utf8");
  same(utf8.write("hello"), "hello", "string write passthrough");
  same(utf8.write(new Uint8Array([0xe2, 0x82])), "", "hold incomplete euro");
  same(utf8.write(new Uint8Array(0)), "", "empty chunk keeps held bytes");
  same(utf8.write(Buffer.alloc(0)), "", "empty Buffer keeps held bytes");
  same(utf8.write("mid"), "mid", "string write leaves held bytes intact");
  same(utf8.end("tail"), "tail\uFFFD", "end(string) flushes held bytes");

  // Reuse after end() starts clean
  same(utf8.end(), "", "second end is empty");
  same(utf8.write(new Uint8Array([0xe2, 0x82])), "", "reuse hold euro");
  same(utf8.write(new Uint8Array([0xac])), "€", "reuse complete euro");
  same(utf8.end(), "", "reuse clean end");

  // Reuse base64 decoder after end()
  const b64 = makeDecoder("base64");
  same(b64.write(new Uint8Array([0x61])), "", "b64 first hold");
  same(b64.end(), "YQ==", "b64 first end");
  same(b64.end(), "", "b64 second end empty");
  same(b64.write(new Uint8Array([0x62, 0x63, 0x64])), "YmNk", "b64 reused");
  same(b64.end(), "", "b64 reused end");

  // Reuse utf16le decoder after end()
  const u16 = makeDecoder("utf16le");
  same(u16.write(new Uint8Array([0x41])), "", "u16 first hold");
  same(u16.end(), "\uFFFD", "u16 first flush");
  same(u16.write(new Uint8Array([0x42, 0x00])), "B", "u16 reused");
  same(u16.end(), "", "u16 reused end");
});
