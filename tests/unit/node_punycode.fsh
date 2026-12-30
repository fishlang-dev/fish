// Unit tests for node:punycode.
import { domainToASCII } from "std:url";
import {
  decode,
  encode,
  toASCII,
  toUnicode,
  ucs2,
} from "../../src/std/modules/punycode.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { same } from "./support.fsh";

function decodeOk(input: string): string {
  try {
    return decode(input);
  } catch (e) {
    panic(`unexpected error decoding '${input}': ${e.message}`);
  }
}

function toUnicodeOk(input: string): string {
  try {
    return toUnicode(input);
  } catch (e) {
    panic(`unexpected error in toUnicode('${input}'): ${e.message}`);
  }
}

function ucs2EncodeOk(points: Ref<i64[]>): string {
  try {
    return ucs2.encode(points);
  } catch (e) {
    panic(`unexpected error in ucs2.encode: ${e.message}`);
  }
}

test("node:punycode is registered in std and capabilities under node:, std:, and bare names", () => {
  assert(STD_MODULES["punycode"] !== undefined, "STD_MODULES entry");
  same(stdModule("node:punycode") ?? "", "punycode", "node: name");
  same(stdModule("std:punycode") ?? "", "punycode", "std: name");
  same(stdModule("punycode") ?? "", "punycode", "bare name");
  const needs = moduleNeeds("punycode", "*");
  assert(needs !== undefined && needs.length === 0, "no capabilities required");
  same(domainToASCII("bücher.example"), "xn--bcher-kva.example", "std:url parity");
});

test("RFC 3492 encode and decode test vectors", () => {
  const vectors: [string, string][] = [
    // Arabic (Egyptian)
    [
      "\u0644\u064A\u0647\u0645\u0627\u0628\u062A\u0643\u0644\u0645\u0648\u0634\u0639\u0631\u0628\u064A\u061F",
      "egbpdaj6bu4bxfgehfvwxn",
    ],
    // Chinese (simplified)
    [
      "\u4ED6\u4EEC\u4E3A\u4EC0\u4E48\u4E0D\u8BF4\u4E2D\u6587",
      "ihqwcrb4cv8a8dqg056pqjye",
    ],
    // Chinese (traditional)
    [
      "\u4ED6\u5011\u7232\u4EC0\u9EBD\u4E0D\u8AAA\u4E2D\u6587",
      "ihqwctvzc91f659drss3x8bo0yb",
    ],
    // Czech
    ["Pro\u010Dprost\u011Bnemluv\u00ED\u010Desky", "Proprostnemluvesky-uyb24dma41a"],
    // Hebrew
    [
      "\u05DC\u05DE\u05D4\u05D4\u05DD\u05E4\u05E9\u05D5\u05D8\u05DC\u05D0\u05DE\u05D3\u05D1\u05E8\u05D9\u05DD\u05E2\u05D1\u05E8\u05D9\u05EA",
      "4dbcagdahymbxekheh6e0a7fei0b",
    ],
    // Hindi
    [
      "\u092F\u0939\u0932\u094B\u0917\u0939\u093F\u0928\u094D\u0926\u0940\u0915\u094D\u092F\u094B\u0902\u0928\u0939\u0940\u0902\u092C\u094B\u0932\u0938\u0915\u0924\u0947\u0939\u0948\u0902",
      "i1baa7eci9glrd9b2ae1bj0hfcgg6iyaf8o0a1dig0cd",
    ],
    // Japanese
    [
      "\u306A\u305C\u307F\u3093\u306A\u65E5\u672C\u8A9E\u3092\u8A71\u3057\u3066\u304F\u308C\u306A\u3044\u306E\u304B",
      "n8jok5ay5dzabd5bym9f0cm5685rrjetr6pdxa",
    ],
    // Japanese + ASCII
    ["3\u5E74B\u7D44\u91D1\u516B\u5148\u751F", "3B-ww4c5e180e575a65lsy2b"],
    // Korean
    [
      "\uC138\uACC4\uC758\uBAA8\uB4E0\uC0AC\uB78C\uB4E4\uC774\uD55C\uAD6D\uC5B4\uB97C\uC774\uD574\uD55C\uB2E4\uBA74\uC5BC\uB9C8\uB098\uC88B\uC744\uAE4C",
      "989aomsvi5e83db1d2a355cv1e0vak1dwrv93d5xbh15a0dt30a5jpsd879ccm6fea98c",
    ],
    // Russian
    [
      "\u043F\u043E\u0447\u0435\u043C\u0443\u0436\u0435\u043E\u043D\u0438\u043D\u0435\u0433\u043E\u0432\u043E\u0440\u044F\u0442\u043F\u043E\u0440\u0443\u0441\u0441\u043A\u0438",
      "b1abfaaepdrnnbgefbadotcwatmq2g4l",
    ],
    // Spanish
    [
      "Porqu\u00E9nopuedensimplementehablarenEspa\u00F1ol",
      "PorqunopuedensimplementehablarenEspaol-fmd56a",
    ],
    // Vietnamese
    [
      "T\u1EA1isaoh\u1ECDkh\u00F4ngth\u1EC3ch\u1EC9n\u00F3iti\u1EBFngVi\u1EC7t",
      "TisaohkhngthchnitingVit-kjcr8268qyxafd2f1b9g",
    ],
    // German and Spanish common words
    ["bücher", "bcher-kva"],
    ["münchen", "mnchen-3ya"],
    ["mañana", "maana-pta"],
    // Symbols and astral code points
    ["☃-⌘", "--dqo34k"],
    ["\u{1F600}", "e28h"],
    ["\u{1D306}", "kr1h"],
    // Empty and pure ASCII
    ["", ""],
    ["abc", "abc-"],
    ["-> $1.00 <-", "-> $1.00 <--"],
  ];

  for (const [unicode, ascii] of vectors) {
    same(encode(unicode), ascii, `encode(${unicode})`);
    same(decodeOk(ascii), unicode, `decode(${ascii})`);
  }

  // Astral + ASCII mixed round-trip
  const mixed = "fish-\u{1F41F}-lang-\u{1F680}";
  const enc = encode(mixed);
  same(decodeOk(enc), mixed, "astral mixed round-trip");
});

test("toASCII and toUnicode handle domains, separators, emails, and case", () => {
  // Multi-label domains
  same(toASCII("mañana.com"), "xn--maana-pta.com", "toASCII mañana.com");
  same(toASCII("☃-⌘.com"), "xn----dqo34k.com", "toASCII ☃-⌘.com");
  same(toASCII("bücher.example"), "xn--bcher-kva.example", "toASCII bücher");
  same(
    toASCII("sub.bücher.münchen.example"),
    "sub.xn--bcher-kva.xn--mnchen-3ya.example",
    "toASCII multi-label",
  );
  // Lowercases non-ASCII labels, leaves ASCII labels unchanged
  same(
    toASCII("Bücher.Example"),
    "xn--bcher-kva.Example",
    "toASCII mixed case",
  );
  same(toASCII("example.com"), "example.com", "toASCII pure ASCII");
  same(toASCII("Example.COM"), "Example.COM", "toASCII preserves ASCII case");
  same(toASCII(""), "", "toASCII empty");

  // IDNA label separators: U+3002, U+FF0E, U+FF61
  same(
    toASCII("bücher\u3002example"),
    "xn--bcher-kva.example",
    "toASCII U+3002 separator",
  );
  same(
    toASCII("bücher\uFF0Emünchen\uFF61org"),
    "xn--bcher-kva.xn--mnchen-3ya.org",
    "toASCII U+FF0E and U+FF61 separators",
  );

  // Email addresses preserve local-part before '@'
  same(
    toASCII("user@bücher.example"),
    "user@xn--bcher-kva.example",
    "toASCII email ASCII local-part",
  );
  same(
    toASCII("bücher@bücher.example"),
    "bücher@xn--bcher-kva.example",
    "toASCII email non-ASCII local-part preserved",
  );
  same(
    toASCII("user@example.com"),
    "user@example.com",
    "toASCII ASCII email",
  );

  // toUnicode
  same(toUnicodeOk("xn--maana-pta.com"), "mañana.com", "toUnicode mañana");
  same(toUnicodeOk("xn----dqo34k.com"), "☃-⌘.com", "toUnicode ☃-⌘");
  same(
    toUnicodeOk("XN--BCHER-KVA.example"),
    "bücher.example",
    "toUnicode uppercase XN--",
  );
  same(
    toUnicodeOk("Xn--Mnchen-3ya.Example"),
    "münchen.Example",
    "toUnicode mixed-case Xn-- preserves ASCII label",
  );
  same(
    toUnicodeOk("xn--bcher-kva\u3002example"),
    "bücher.example",
    "toUnicode U+3002 separator",
  );
  same(
    toUnicodeOk("example.com"),
    "example.com",
    "toUnicode plain ASCII",
  );
  same(
    toUnicodeOk("user@xn--bcher-kva.example"),
    "user@bücher.example",
    "toUnicode email",
  );
  same(
    toUnicodeOk("xn--bcher-kva@xn--bcher-kva.example"),
    "xn--bcher-kva@bücher.example",
    "toUnicode email preserves local-part",
  );
});

test("ucs2.decode and ucs2.encode handle BMP, astral code points, and invalid values", () => {
  const empty = ucs2.decode("");
  same(`${empty.length}`, "0", "ucs2.decode empty");
  same(ucs2EncodeOk(empty), "", "ucs2.encode empty");

  const pts = ucs2.decode("a\u00FC\u{1D306}\u{1F600}z");
  same(
    pts.map((c) => `${c}`).join(","),
    `97,252,${0x1d306},${0x1f600},122`,
    "ucs2.decode astral code points",
  );
  same(
    ucs2EncodeOk(pts),
    "a\u00FC\u{1D306}\u{1F600}z",
    "ucs2.encode astral round-trip",
  );

  for (const bad of [-1, 0xd800, 0xdfff, 0x110000, 0x200000]) {
    let threw = false;
    try {
      const _s = ucs2.encode([bad]);
    } catch (e) {
      threw = e instanceof RangeError;
    }
    assert(threw, `expected RangeError for ucs2.encode([${bad}])`);
  }
});

test("decode and toUnicode reject invalid, non-basic, truncated, and overflowing Punycode with RangeError", () => {
  const invalid = [
    // Overflowing delta (digits '0'-'9' have value 26-35 >= tmax 26)
    "9999999999999",
    "0000000000000",
    // Out-of-range code point (> 0x10FFFF)
    "99999a",
    // Invalid digit characters
    "bcher-!!!",
    "a-ü",
    "bücher",
    // Non-basic char before delimiter
    "ü-a",
    // Leading lone hyphen
    "-",
    "-a",
    // Truncated variable-length integer
    "bcher-kv",
  ];

  for (const bad of invalid) {
    let threw = false;
    try {
      const _out = decode(bad);
    } catch (e) {
      threw = e instanceof RangeError;
    }
    assert(threw, `expected RangeError for decode('${bad}')`);
  }

  let threwDomain = false;
  try {
    const _d = toUnicode("xn--9999999999999.example");
  } catch (e) {
    threwDomain = e instanceof RangeError;
  }
  assert(threwDomain, "expected RangeError for invalid xn-- label in toUnicode");
});
