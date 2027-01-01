// Standalone unit tests for the Fish Unicode normalization and UAX #29 grapheme cluster
// runtime unit (src/runtime/fish/unicode_core.fsh and src/runtime/fish/unicode.fsh).
import {
  fsh_uni_graphemes,
  fsh_uni_normalize,
} from "../../src/runtime/fish/unicode.fsh";
import {
  codePointsToString,
  combiningClassFish,
  decodeUtf8Points,
  encodeUtf8Points,
  graphemeBoundariesFish,
  graphemeBoundariesPointsFish,
  graphemeBreakPropsFish,
  graphemeCountFish,
  graphemesFish,
  graphemesUtf8Fish,
  normalizeCodePointsFish,
  normalizeFish,
  normalizeUtf8Fish,
  stringToCodePoints,
  UNICODE_FORM_NFC,
  UNICODE_FORM_NFD,
  UNICODE_FORM_NFKC,
  UNICODE_FORM_NFKD,
  UNICODE_VERSION,
} from "../../src/runtime/fish/unicode_core.fsh";

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_str_points(s: MutPtr<u8>, n: MutPtr<i64>): MutPtr<u32>;
declare function fsh_rt_str_from_points(
  points: Ptr<u32>,
  n: i64,
  where: Ptr<u8>,
): MutPtr<u8>;
declare function fsh_rt_str_release(s: MutPtr<u8>): void;

function makeRuntimeStr(points: Ref<u32[]>): MutPtr<u8> {
  const n = points.length as i64;
  let nul: u8 = 0;
  if (n === 0) {
    return unsafe {
      fsh_rt_str_from_points(nullPtr<u32>() as Ptr<u32>, 0, ptrOf(nul))
    };
  }
  const buf = unsafe { fsh_rt_alloc(n * 4) as MutPtr<u32> };
  for (let i: i64 = 0; i < n; i++) {
    unsafe {
      buf.offset(i).write(points[i as usize]!);
    }
  }
  const made = unsafe {
    fsh_rt_str_from_points(buf as Ptr<u32>, n, ptrOf(nul))
  };
  unsafe {
    fsh_rt_free(buf as MutPtr<u8>);
  }
  return made;
}

function readRuntimeStrPoints(s: MutPtr<u8>): u32[] {
  let n: i64 = 0;
  const raw = unsafe { fsh_rt_str_points(s, mutPtrOf(n)) };
  let out: u32[] = [];
  for (let i: i64 = 0; i < n; i++) {
    out.push(unsafe { raw.offset(i).read() });
  }
  unsafe {
    fsh_rt_free(raw as MutPtr<u8>);
  }
  return out;
}

function arraysEqualU32(a: Ref<u32[]>, b: Ref<u32[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

function arraysEqualU8(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

function arraysEqualUsize(a: Ref<usize[]>, b: Ref<usize[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

function arraysEqualStr(a: Ref<string[]>, b: Ref<string[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

test("tables load with valid version and basic property lookups", () => {
  assert(UNICODE_VERSION.length > 0, "UNICODE_VERSION should be non-empty");
  assert(combiningClassFish(0x0041) === 0, "ASCII 'A' has CCC 0");
  assert(
    combiningClassFish(0x0301) === 230,
    "COMBINING ACUTE ACCENT has CCC 230",
  );
  assert(combiningClassFish(0x0323) === 220, "COMBINING DOT BELOW has CCC 220");
  assert(combiningClassFish(0x031b) === 216, "COMBINING HORN has CCC 216");
  assert(graphemeBreakPropsFish(0x0041) === 0, "ASCII 'A' has break prop 0");
  assert((graphemeBreakPropsFish(0x000d) & 15) === 1, "CR has GCB CR");
  assert((graphemeBreakPropsFish(0x000a) & 15) === 2, "LF has GCB LF");
  assert((graphemeBreakPropsFish(0x200d) & 15) === 5, "ZWJ has GCB ZWJ");
  assert((graphemeBreakPropsFish(0x1f1fa) & 15) === 6, "RI U has GCB RI");
  assert(
    (graphemeBreakPropsFish(0x1f468) & 16) !== 0,
    "MAN emoji is Extended_Pictographic",
  );
});

test("empty string and ASCII fast paths for normalization and graphemes", () => {
  assert(normalizeFish("", "NFC") === "", "empty NFC");
  assert(normalizeFish("", "NFD") === "", "empty NFD");
  assert(normalizeFish("", "NFKC") === "", "empty NFKC");
  assert(normalizeFish("", "NFKD") === "", "empty NFKD");

  const ascii = "Hello, Fish Lang 123! \t\n";
  assert(normalizeFish(ascii, "NFC") === ascii, "ASCII NFC identity");
  assert(normalizeFish(ascii, "NFD") === ascii, "ASCII NFD identity");
  assert(normalizeFish(ascii, "NFKC") === ascii, "ASCII NFKC identity");
  assert(normalizeFish(ascii, "NFKD") === ascii, "ASCII NFKD identity");

  assert(graphemeCountFish("") === 0, "empty grapheme count");
  assert(graphemesFish("").length === 0, "empty graphemes");
  assert(graphemeBoundariesFish("").length === 0, "empty boundaries");
  assert(graphemeCountFish("abc") === 3, "ASCII grapheme count");
  assert(
    arraysEqualStr(graphemesFish("abc"), ["a", "b", "c"]),
    "ASCII graphemes",
  );
  assert(
    arraysEqualUsize(graphemeBoundariesFish("abc"), [0, 1, 2]),
    "ASCII boundaries",
  );
});

test("NFC and NFD canonical decomposition, reordering, and composition", () => {
  // Precomposed vs decomposed Latin accented character.
  const composed = "\u{00e9}"; // e-acute
  const decomposed = "e\u{0301}";
  assert(normalizeFish(decomposed, "NFC") === composed, "e + acute -> NFC");
  assert(normalizeFish(composed, "NFD") === decomposed, "e-acute -> NFD");
  assert(normalizeFish(composed, "NFC") === composed, "NFC idempotent");
  assert(normalizeFish(decomposed, "NFD") === decomposed, "NFD idempotent");

  // Multi-mark reordering by canonical combining class:
  // U+0302 (circumflex, CCC 230) and U+0323 (dot below, CCC 220).
  const ab = "e\u{0302}\u{0323}";
  const ba = "e\u{0323}\u{0302}";
  const expectedNfd = "e\u{0323}\u{0302}";
  const expectedNfc = "\u{1ec7}"; // LATIN SMALL LETTER E WITH CIRCUMFLEX AND DOT BELOW
  assert(
    normalizeFish(ab, "NFD") === expectedNfd,
    "CCC reorders 230 before 220",
  );
  assert(normalizeFish(ba, "NFD") === expectedNfd, "already-ordered NFD stays");
  assert(
    normalizeFish(ab, "NFC") === expectedNfc,
    "reordered marks compose to NFC",
  );
  assert(
    normalizeFish(ba, "NFC") === expectedNfc,
    "ordered marks compose to NFC",
  );

  // Same-CCC marks preserve relative order (stable sort) and block composition of later same-CCC mark.
  // U+0300 (grave, 230) followed by U+0301 (acute, 230) on 'a': composes with grave, acute stays.
  const blocked = normalizeFish("a\u{0300}\u{0301}", "NFC");
  assert(
    blocked === "\u{00e0}\u{0301}",
    "first same-CCC mark composes, second stays",
  );

  // Non-starter run longer than 16 exercises the 256-bucket counting sort path.
  let longMarks: u32[] = [0x0061]; // 'a'
  for (let i: usize = 0; i < 10; i++) longMarks.push(0x0301); // CCC 230
  for (let i: usize = 0; i < 10; i++) longMarks.push(0x0323); // CCC 220
  for (let i: usize = 0; i < 5; i++) longMarks.push(0x031b); // CCC 216
  const ordered = normalizeCodePointsFish(longMarks, UNICODE_FORM_NFD);
  assert(ordered.length === 26, "long mark run length preserved");
  assert(ordered[0]! === 0x0061, "starter stays first");
  for (let i: usize = 1; i <= 5; i++)
    assert(ordered[i]! === 0x031b, "CCC 216 marks sorted first");
  for (let i: usize = 6; i <= 15; i++)
    assert(ordered[i]! === 0x0323, "CCC 220 marks sorted second");
  for (let i: usize = 16; i <= 25; i++)
    assert(ordered[i]! === 0x0301, "CCC 230 marks sorted third");
});

test("Hangul syllables algorithmic decomposition and composition", () => {
  // U+AC00 (GA) = L 0x1100 + V 0x1161 (LV syllable, no T).
  assert(
    arraysEqualU32(
      normalizeCodePointsFish([0xac00], UNICODE_FORM_NFD),
      [0x1100, 0x1161],
    ),
    "U+AC00 NFD",
  );
  assert(
    arraysEqualU32(
      normalizeCodePointsFish([0x1100, 0x1161], UNICODE_FORM_NFC),
      [0xac00],
    ),
    "L+V -> U+AC00 NFC",
  );

  // U+AC01 (GAG) = L 0x1100 + V 0x1161 + T 0x11A8 (LVT syllable).
  assert(
    arraysEqualU32(
      normalizeCodePointsFish([0xac01], UNICODE_FORM_NFD),
      [0x1100, 0x1161, 0x11a8],
    ),
    "U+AC01 NFD",
  );
  assert(
    arraysEqualU32(
      normalizeCodePointsFish([0x1100, 0x1161, 0x11a8], UNICODE_FORM_NFC),
      [0xac01],
    ),
    "L+V+T -> U+AC01 NFC",
  );
  assert(
    arraysEqualU32(
      normalizeCodePointsFish([0xac00, 0x11a8], UNICODE_FORM_NFC),
      [0xac01],
    ),
    "LV+T -> LVT NFC",
  );

  // Last Hangul syllable U+D7A3 (HIH) = L 0x1112 + V 0x1175 + T 0x11C2.
  assert(
    arraysEqualU32(
      normalizeCodePointsFish([0xd7a3], UNICODE_FORM_NFD),
      [0x1112, 0x1175, 0x11c2],
    ),
    "U+D7A3 NFD",
  );
  assert(
    arraysEqualU32(
      normalizeCodePointsFish([0x1112, 0x1175, 0x11c2], UNICODE_FORM_NFC),
      [0xd7a3],
    ),
    "U+D7A3 NFC",
  );

  // Combining mark between LV and T blocks composition.
  assert(
    arraysEqualU32(
      normalizeCodePointsFish([0xac00, 0x0301, 0x11a8], UNICODE_FORM_NFC),
      [0xac00, 0x0301, 0x11a8],
    ),
    "non-starter blocks Hangul LV+T composition",
  );
});

test("NFKC and NFKD compatibility decompositions and composition exclusions", () => {
  // Ligatures, superscripts, circled digits, fullwidth letters.
  assert(
    normalizeFish("\u{fb01}", "NFC") === "\u{fb01}",
    "fi ligature unchanged in NFC",
  );
  assert(
    normalizeFish("\u{fb01}", "NFD") === "\u{fb01}",
    "fi ligature unchanged in NFD",
  );
  assert(
    normalizeFish("\u{fb01}", "NFKC") === "fi",
    "fi ligature -> fi in NFKC",
  );
  assert(
    normalizeFish("\u{fb01}", "NFKD") === "fi",
    "fi ligature -> fi in NFKD",
  );

  assert(
    normalizeFish("\u{00b2}", "NFKC") === "2",
    "superscript 2 -> 2 in NFKC",
  );
  assert(normalizeFish("\u{2460}", "NFKC") === "1", "circled 1 -> 1 in NFKC");
  assert(
    normalizeFish("\u{ff21}\u{ff11}", "NFKC") === "A1",
    "fullwidth A1 -> A1",
  );

  // Halfwidth Katakana + voiced mark: NFKD decomposes, NFKC composes to fullwidth voiced Katakana.
  assert(
    normalizeFish("\u{ff76}\u{ff9e}", "NFKD") === "\u{30ab}\u{3099}",
    "halfwidth ga -> NFKD",
  );
  assert(
    normalizeFish("\u{ff76}\u{ff9e}", "NFKC") === "\u{30ac}",
    "halfwidth ga -> NFKC",
  );

  // Singleton exclusions: Ohm, Kelvin, Angstrom.
  assert(
    normalizeFish("\u{2126}", "NFC") === "\u{03a9}",
    "Ohm -> Greek Omega in NFC",
  );
  assert(normalizeFish("\u{212a}", "NFC") === "K", "Kelvin -> K in NFC");
  assert(
    normalizeFish("\u{212b}", "NFC") === "\u{00c5}",
    "Angstrom -> A-ring in NFC",
  );
  assert(
    normalizeFish("\u{212b}", "NFD") === "A\u{030a}",
    "Angstrom -> A + ring in NFD",
  );

  // Full composition exclusions: Devanagari QA (U+0958) and Hebrew Yod with Hiriq (U+FB1D)
  // decompose in NFD and must NOT recompose in NFC.
  assert(
    normalizeFish("\u{0958}", "NFC") === "\u{0915}\u{093c}",
    "U+0958 excluded from NFC composition",
  );
  assert(
    normalizeFish("\u{fb1d}", "NFC") === "\u{05d9}\u{05b4}",
    "U+FB1D excluded from NFC composition",
  );
});

test("UAX #29 grapheme cluster segmentation across core rules", () => {
  // CR+LF and Control boundaries.
  assert(arraysEqualStr(graphemesFish("\r\n"), ["\r\n"]), "CRLF is 1 cluster");
  assert(
    arraysEqualStr(graphemesFish("\n\r"), ["\n", "\r"]),
    "LFCR is 2 clusters",
  );
  assert(
    arraysEqualStr(graphemesFish("a\r\nb\nc"), ["a", "\r\n", "b", "\n", "c"]),
    "mixed CRLF and LF",
  );

  // Combining marks.
  assert(
    arraysEqualStr(graphemesFish("e\u{0301}x"), ["e\u{0301}", "x"]),
    "base + combining acute",
  );
  assert(
    arraysEqualStr(graphemesFish("a\u{0300}\u{0323}\u{0301}b"), [
      "a\u{0300}\u{0323}\u{0301}",
      "b",
    ]),
    "multiple combining marks stay in one cluster",
  );

  // Hangul Jamo sequences.
  assert(
    graphemeCountFish("\u{1100}\u{1161}\u{11a8}") === 1,
    "Hangul L+V+T is 1 cluster",
  );
  assert(
    graphemeCountFish("\u{1100}\u{1100}\u{1161}\u{1161}\u{11a8}\u{11a8}") === 1,
    "Hangul L+L+V+V+T+T is 1 cluster",
  );
  assert(
    graphemeCountFish("\u{ac00}\u{11a8}") === 1,
    "Hangul LV+T is 1 cluster",
  );
  assert(
    graphemeCountFish("\u{1161}\u{1100}") === 2,
    "Hangul V+L breaks into 2 clusters",
  );

  // Regional Indicator pairs (flags).
  const us = "\u{1f1fa}\u{1f1f8}";
  const fr = "\u{1f1eb}\u{1f1f7}";
  assert(arraysEqualStr(graphemesFish(us), [us]), "single flag is 1 cluster");
  assert(
    arraysEqualStr(graphemesFish(us + fr), [us, fr]),
    "two adjacent flags split into 2 clusters",
  );
  assert(
    arraysEqualStr(graphemesFish(us + "\u{1f1fa}"), [us, "\u{1f1fa}"]),
    "three RIs split as 2 + 1",
  );
  assert(
    arraysEqualStr(graphemesFish("\u{1f1fa}a\u{1f1f8}"), [
      "\u{1f1fa}",
      "a",
      "\u{1f1f8}",
    ]),
    "ASCII between RIs resets RI count",
  );

  // ZWJ emoji sequences and skin-tone modifiers.
  const thumb = "\u{1f44d}\u{1f3fd}";
  const family = "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}\u{200d}\u{1f466}";
  const technologist = "\u{1f469}\u{200d}\u{1f4bb}";
  const heartOnFire = "\u{2764}\u{fe0f}\u{200d}\u{1f525}";
  assert(graphemeCountFish(thumb) === 1, "emoji + skin tone is 1 cluster");
  assert(graphemeCountFish(family) === 1, "ZWJ family emoji is 1 cluster");
  assert(graphemeCountFish(technologist) === 1, "ZWJ profession is 1 cluster");
  assert(graphemeCountFish(heartOnFire) === 1, "VS16 + ZWJ emoji is 1 cluster");
  assert(
    arraysEqualStr(graphemesFish(thumb + family + "!" + technologist), [
      thumb,
      family,
      "!",
      technologist,
    ]),
    "mixed emoji and ASCII clusters",
  );

  // Indic Conjunct Break (Devanagari consonant + virama + consonant).
  const kssa = "\u{0915}\u{094d}\u{0937}";
  assert(
    graphemeCountFish(kssa) === 1,
    "Devanagari InCB conjunct is 1 cluster",
  );

  // Prepend and SpacingMark.
  assert(graphemeCountFish("\u{0600}a") === 1, "Prepend + ASCII is 1 cluster");
  assert(
    graphemeCountFish("\u{0915}\u{093e}") === 1,
    "Devanagari base + SpacingMark is 1 cluster",
  );
});

test("invalid UTF-8 replacement handling in UTF-8 normalization and graphemes", () => {
  // Valid UTF-8 round-trip.
  const validBytes = encodeUtf8Points([0x0041, 0x00e9, 0xac00, 0x1f600]);
  assert(
    arraysEqualU32(
      decodeUtf8Points(validBytes),
      [0x0041, 0x00e9, 0xac00, 0x1f600],
    ),
    "valid UTF-8 round-trip",
  );

  // Lone continuation, overlong 2-byte, UTF-16 surrogate (U+D800), out-of-range (> U+10FFFF).
  assert(
    arraysEqualU32(decodeUtf8Points([0x80, 0xbf]), [0xfffd, 0xfffd]),
    "lone continuation bytes -> U+FFFD",
  );
  assert(
    arraysEqualU32(decodeUtf8Points([0xc0, 0xaf]), [0xfffd, 0xfffd]),
    "overlong 2-byte -> U+FFFD per byte",
  );
  assert(
    arraysEqualU32(
      decodeUtf8Points([0xed, 0xa0, 0x80]),
      [0xfffd, 0xfffd, 0xfffd],
    ),
    "encoded surrogate U+D800 -> U+FFFD per byte",
  );
  assert(
    arraysEqualU32(
      decodeUtf8Points([0xf4, 0x90, 0x80, 0x80]),
      [0xfffd, 0xfffd, 0xfffd, 0xfffd],
    ),
    "out-of-range > U+10FFFF -> U+FFFD",
  );

  // Truncated 3-byte sequence followed by ASCII 'A'.
  assert(
    arraysEqualU32(decodeUtf8Points([0xe2, 0x82, 0x41]), [0xfffd, 0x0041]),
    "truncated 3-byte maximal subpart -> single U+FFFD then A",
  );

  // Invalid byte followed by combining acute accent (0xCC 0x81 = U+0301):
  // replacement char acts as base, combining mark attaches into 1 grapheme cluster.
  const clusters = graphemesUtf8Fish([0xff, 0xcc, 0x81, 0x61]);
  assert(
    arraysEqualStr(clusters, ["\u{fffd}\u{0301}", "a"]),
    "invalid UTF-8 replacement + combining mark forms 1 cluster",
  );

  // normalizeUtf8Fish normalizes valid parts and replaces invalid bytes with U+FFFD.
  const normBytes = normalizeUtf8Fish([0xff, 0x65, 0xcc, 0x81], "NFC");
  assert(
    arraysEqualU8(normBytes, [0xef, 0xbf, 0xbd, 0xc3, 0xa9]),
    "normalizeUtf8Fish replaces invalid byte and composes e+acute",
  );
});

test("exact parity with built-in string.normalize() and string.graphemes()", () => {
  const samples: string[] = [
    "",
    "hello world",
    "caf\u{00e9}",
    "cafe\u{0301}",
    "e\u{0302}\u{0323}",
    "e\u{0323}\u{0302}",
    "\u{1ec7}",
    "a\u{0300}\u{0301}",
    "\u{ac00}\u{ac01}\u{d7a3}",
    "\u{1100}\u{1161}\u{1100}\u{1161}\u{11a8}\u{1112}\u{1175}\u{11c2}",
    "\u{fb01}\u{fb03}\u{00b2}\u{2460}\u{ff21}\u{ff11}\u{00bd}",
    "\u{ff76}\u{ff9e}",
    "\u{2126}\u{212a}\u{212b}\u{0958}\u{fb1d}",
    "a\r\nb\n\rc",
    "\u{1f1fa}\u{1f1f8}\u{1f1eb}\u{1f1f7}\u{1f1fa}",
    "\u{1f44d}\u{1f3fd}\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}\u{200d}\u{1f466}",
    "\u{1f469}\u{200d}\u{1f4bb}\u{2764}\u{fe0f}\u{200d}\u{1f525}",
    "\u{0915}\u{094d}\u{0937}\u{0600}a\u{0915}\u{093e}",
    "\u{1e09}\u{1f82}\u{0390}\u{03b0}",
  ];

  for (const s of samples) {
    assert(
      normalizeFish(s, "NFC") === s.normalize("NFC"),
      `NFC parity failed for ${JSON.stringify(s)}`,
    );
    assert(
      normalizeFish(s, "NFD") === s.normalize("NFD"),
      `NFD parity failed for ${JSON.stringify(s)}`,
    );
    assert(
      normalizeFish(s, "NFKC") === s.normalize("NFKC"),
      `NFKC parity failed for ${JSON.stringify(s)}`,
    );
    assert(
      normalizeFish(s, "NFKD") === s.normalize("NFKD"),
      `NFKD parity failed for ${JSON.stringify(s)}`,
    );
    assert(
      arraysEqualStr(graphemesFish(s), s.graphemes()),
      `graphemes parity failed for ${JSON.stringify(s)}`,
    );
    assert(
      graphemeCountFish(s) === s.graphemes().length,
      `graphemeCount parity failed for ${JSON.stringify(s)}`,
    );
  }

  // Round-trip helper sanity.
  const round = "e\u{0301}\u{1f600}\u{ac00}";
  assert(
    codePointsToString(stringToCodePoints(round)) === round,
    "stringToCodePoints/codePointsToString round-trip",
  );
  assert(
    graphemeBoundariesPointsFish(stringToCodePoints(round)).length === 3,
    "graphemeBoundariesPointsFish count",
  );
});

test("C ABI fsh_uni_normalize matches expected normalization forms", () => {
  const cases: [string, i32, string][] = [
    ["", UNICODE_FORM_NFC, ""],
    ["plain ASCII 123", UNICODE_FORM_NFC, "plain ASCII 123"],
    ["e\u{0301}", UNICODE_FORM_NFC, "\u{00e9}"],
    ["\u{00e9}", UNICODE_FORM_NFD, "e\u{0301}"],
    ["e\u{0302}\u{0323}", UNICODE_FORM_NFC, "\u{1ec7}"],
    ["\u{ac01}", UNICODE_FORM_NFD, "\u{1100}\u{1161}\u{11a8}"],
    ["\u{1100}\u{1161}\u{11a8}", UNICODE_FORM_NFC, "\u{ac01}"],
    ["\u{fb01}\u{00b2}\u{2460}", UNICODE_FORM_NFKC, "fi21"],
    ["\u{ff76}\u{ff9e}", UNICODE_FORM_NFKD, "\u{30ab}\u{3099}"],
    ["\u{ff76}\u{ff9e}", UNICODE_FORM_NFKC, "\u{30ac}"],
  ];

  for (const [input, form, expected] of cases) {
    const inStr = makeRuntimeStr(stringToCodePoints(input));
    const outStr = fsh_uni_normalize(inStr, form);
    const got = codePointsToString(readRuntimeStrPoints(outStr));
    unsafe {
      fsh_rt_str_release(outStr);
      fsh_rt_str_release(inStr);
    }
    assert(
      got === expected,
      `fsh_uni_normalize(${JSON.stringify(input)}, ${form}) = ${JSON.stringify(got)}, expected ${JSON.stringify(expected)}`,
    );
  }
});

test("C ABI fsh_uni_graphemes segments runtime strings into fsh_array", () => {
  const cases: [string, string[]][] = [
    ["", []],
    ["abc", ["a", "b", "c"]],
    ["a\r\nb", ["a", "\r\n", "b"]],
    ["e\u{0301}x", ["e\u{0301}", "x"]],
    [
      "\u{1f1fa}\u{1f1f8}\u{1f1eb}\u{1f1f7}",
      ["\u{1f1fa}\u{1f1f8}", "\u{1f1eb}\u{1f1f7}"],
    ],
    [
      "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}\u{200d}\u{1f466}!",
      ["\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}\u{200d}\u{1f466}", "!"],
    ],
    ["\u{0915}\u{094d}\u{0937}x", ["\u{0915}\u{094d}\u{0937}", "x"]],
  ];

  const arrBuf = unsafe { fsh_rt_alloc(24) };
  const fields = unsafe { arrBuf as MutPtr<i64> };

  for (const [input, expected] of cases) {
    const inStr = makeRuntimeStr(stringToCodePoints(input));
    fsh_uni_graphemes(arrBuf, inStr);
    const dataPtr = unsafe {
      (arrBuf as MutPtr<MutPtr<u8>>).offset(0).read() as MutPtr<MutPtr<u8>>
    };
    const len = unsafe { fields.offset(1).read() };
    let got: string[] = [];
    for (let i: i64 = 0; i < len; i++) {
      const elem = unsafe { dataPtr.offset(i).read() };
      got.push(codePointsToString(readRuntimeStrPoints(elem)));
      unsafe {
        fsh_rt_str_release(elem);
      }
    }
    unsafe {
      if (!dataPtr.isNull()) fsh_rt_free(dataPtr as MutPtr<u8>);
      fsh_rt_str_release(inStr);
    }
    assert(
      arraysEqualStr(got, expected),
      `fsh_uni_graphemes(${JSON.stringify(input)}) length ${got.length}, expected ${expected.length}`,
    );
  }

  unsafe {
    fsh_rt_free(arrBuf);
  }
});
