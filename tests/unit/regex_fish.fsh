// Unit tests for the Fish regex VM runtime unit
// (src/runtime/fish/regex_core.fsh and src/runtime/fish/regex.fsh).
import { compile, parsePattern, type RegexTables } from "../../src/regex.fsh";
import {
  fsh_rt_regex_capture,
  fsh_rt_regex_close,
  fsh_rt_regex_finish,
  fsh_rt_regex_iter,
  fsh_rt_regex_match,
  fsh_rt_regex_match_all,
  fsh_rt_regex_match_at,
  fsh_rt_regex_next,
  fsh_rt_regex_put,
  fsh_rt_regex_put_pattern,
  fsh_rt_regex_search,
  fsh_rt_regex_slots,
  fsh_rt_regex_split,
  fsh_rt_regex_test,
  fsh_rt_regex_test_at,
} from "../../src/runtime/fish/regex.fsh";
import {
  RX_FLAG_BACKTRACKS,
  RX_FLAG_GLOBAL,
  RX_FLAG_NAMED,
  RX_FLAG_STICKY,
  RX_FLAG_UNICODE,
} from "../../src/runtime/fish/regex_core.fsh";
import {
  strEmpty,
  strOf,
  strToBytes,
} from "../../src/runtime/fish/strings_core.fsh";

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_str_release(s: MutPtr<u8>): void;

function makeTables(): RegexTables {
  return { properties: new Map(), folds: new Map() };
}

function makeStr(text: string): MutPtr<u8> {
  const bytes = Buffer.from(text, "utf8");
  const len = bytes.length as i64;
  if (len === 0) return strEmpty();
  return strOf(unsafe { ptrOf(bytes[0]) }, len);
}

function readStr(s: MutPtr<u8>): string {
  const bytes = strToBytes(unsafe { s as Ptr<u8> });
  return new TextDecoder().decode(bytes);
}

function releaseStr(s: MutPtr<u8>): void {
  unsafe {
    fsh_rt_str_release(s);
  }
}

function compileCode(pattern: string, flags: string): i32[] {
  let tables = makeTables();
  let out: i32[] = [];
  try {
    const parsed = parsePattern(pattern, flags, tables);
    const raw = compile(parsed, tables);
    for (const w of raw) out.push(w as i32);
  } catch (e) {
    assert(false, `failed to compile /${pattern}/${flags}: ${e.message}`);
  }
  return out;
}

function runTest(pattern: string, flags: string, input: string): boolean {
  const code = compileCode(pattern, flags);
  const s = makeStr(input);
  const res = fsh_rt_regex_test(unsafe { ptrOf(code[0]) }, s);
  releaseStr(s);
  return res !== 0;
}

function runTestAt(
  pattern: string,
  flags: string,
  input: string,
  from: i64,
): boolean {
  const code = compileCode(pattern, flags);
  const s = makeStr(input);
  const res = fsh_rt_regex_test_at(unsafe { ptrOf(code[0]) }, s, from);
  releaseStr(s);
  return res !== 0;
}

function runSearch(pattern: string, flags: string, input: string): i64 {
  const code = compileCode(pattern, flags);
  const s = makeStr(input);
  const res = fsh_rt_regex_search(unsafe { ptrOf(code[0]) }, s);
  releaseStr(s);
  return res;
}

function runMatchSlots(
  pattern: string,
  flags: string,
  input: string,
  from: i64 = 0,
): i64[] | undefined {
  const code = compileCode(pattern, flags);
  const groups = code[0]! as usize;
  let out: i64[] = [];
  for (let i: usize = 0; i < groups * 2; i++) out.push(-1);
  const s = makeStr(input);
  const matched =
    from === 0
      ? fsh_rt_regex_match(
          unsafe { ptrOf(code[0]) },
          s,
          unsafe { mutPtrOf(out[0]) },
        )
      : fsh_rt_regex_match_at(
          unsafe { ptrOf(code[0]) },
          s,
          from,
          unsafe { mutPtrOf(out[0]) },
        );
  releaseStr(s);
  return matched !== 0 ? out : undefined;
}

function runExecStrings(
  pattern: string,
  flags: string,
  input: string,
): (string | undefined)[] | undefined {
  const code = compileCode(pattern, flags);
  const groups = code[0]! as i64;
  const s = makeStr(input);
  const it = fsh_rt_regex_iter(unsafe { ptrOf(code[0]) }, s, 0);
  const ok = fsh_rt_regex_next(it);
  if (ok === 0) {
    fsh_rt_regex_close(it);
    releaseStr(s);
    return undefined;
  }
  let res: (string | undefined)[] = [];
  for (let g: i64 = 0; g < groups; g++) {
    const cap = fsh_rt_regex_capture(it, g);
    if (unsafe { cap.isNull() }) {
      res.push(undefined);
    } else {
      res.push(readStr(cap));
      releaseStr(cap);
    }
  }
  fsh_rt_regex_close(it);
  releaseStr(s);
  return res;
}

function runMatchAll(
  pattern: string,
  flags: string,
  input: string,
): string[] | undefined {
  const code = compileCode(pattern, flags);
  const s = makeStr(input);
  let arrBuf: FixedArray<i64, 3> = [0, 0, 0];
  const arrPtr = unsafe { mutPtrOf(arrBuf[0]) as MutPtr<u8> };
  const found = fsh_rt_regex_match_all(arrPtr, unsafe { ptrOf(code[0]) }, s);
  const data = unsafe { (arrPtr as Ptr<MutPtr<u8>>).read() };
  const length = unsafe { (arrPtr.offset(8) as Ptr<i64>).read() };
  let res: string[] = [];
  for (let i: i64 = 0; i < length; i++) {
    const elem = unsafe { (data.offset(i * 8) as Ptr<MutPtr<u8>>).read() };
    res.push(readStr(elem));
    releaseStr(elem);
  }
  if (!unsafe { data.isNull() }) {
    unsafe {
      fsh_rt_free(data);
    }
  }
  releaseStr(s);
  return found !== 0 ? res : undefined;
}

function runReplacePattern(
  pattern: string,
  flags: string,
  input: string,
  replacement: string,
): string {
  const code = compileCode(pattern, flags);
  const s = makeStr(input);
  const repl = makeStr(replacement);
  const it = fsh_rt_regex_iter(unsafe { ptrOf(code[0]) }, s, -1);
  while (fsh_rt_regex_next(it) !== 0) {
    fsh_rt_regex_put_pattern(it, repl);
  }
  const out = fsh_rt_regex_finish(it);
  const result = readStr(out);
  releaseStr(out);
  releaseStr(repl);
  releaseStr(s);
  return result;
}

function runReplaceLiteral(
  pattern: string,
  flags: string,
  input: string,
  replacement: string,
): string {
  const code = compileCode(pattern, flags);
  const s = makeStr(input);
  const repl = makeStr(replacement);
  const it = fsh_rt_regex_iter(unsafe { ptrOf(code[0]) }, s, -1);
  while (fsh_rt_regex_next(it) !== 0) {
    fsh_rt_regex_put(it, repl);
  }
  const out = fsh_rt_regex_finish(it);
  const result = readStr(out);
  releaseStr(out);
  releaseStr(repl);
  releaseStr(s);
  return result;
}

function runSplitUntagged(
  pattern: string,
  flags: string,
  input: string,
  limit: i64 = 0xffffffff,
): string[] {
  const code = compileCode(pattern, flags);
  const s = makeStr(input);
  let arrBuf: FixedArray<i64, 3> = [0, 0, 0];
  const arrPtr = unsafe { mutPtrOf(arrBuf[0]) as MutPtr<u8> };
  fsh_rt_regex_split(arrPtr, unsafe { ptrOf(code[0]) }, s, limit, 0, 0, 0);
  const data = unsafe { (arrPtr as Ptr<MutPtr<u8>>).read() };
  const length = unsafe { (arrPtr.offset(8) as Ptr<i64>).read() };
  let res: string[] = [];
  for (let i: i64 = 0; i < length; i++) {
    const elem = unsafe { (data.offset(i * 8) as Ptr<MutPtr<u8>>).read() };
    res.push(readStr(elem));
    releaseStr(elem);
  }
  if (!unsafe { data.isNull() }) {
    unsafe {
      fsh_rt_free(data);
    }
  }
  releaseStr(s);
  return res;
}

function runSplitTagged(
  pattern: string,
  flags: string,
  input: string,
  limit: i64 = 0xffffffff,
): (string | undefined)[] {
  const code = compileCode(pattern, flags);
  const s = makeStr(input);
  let arrBuf: FixedArray<i64, 3> = [0, 0, 0];
  const arrPtr = unsafe { mutPtrOf(arrBuf[0]) as MutPtr<u8> };
  fsh_rt_regex_split(arrPtr, unsafe { ptrOf(code[0]) }, s, limit, 1, 7, 11);
  const data = unsafe { (arrPtr as Ptr<MutPtr<u8>>).read() };
  const length = unsafe { (arrPtr.offset(8) as Ptr<i64>).read() };
  let res: (string | undefined)[] = [];
  for (let i: i64 = 0; i < length; i++) {
    const slot = unsafe { data.offset(i * 16) };
    const tag = unsafe { (slot as Ptr<i32>).read() };
    const elem = unsafe { (slot.offset(8) as Ptr<MutPtr<u8>>).read() };
    if (tag === 7) {
      assert(unsafe { elem.isNull() }, "null tag must carry null pointer");
      res.push(undefined);
    } else {
      assert(tag === 11, `expected string tag 11, got ${tag}`);
      res.push(readStr(elem));
      releaseStr(elem);
    }
  }
  if (!unsafe { data.isNull() }) {
    unsafe {
      fsh_rt_free(data);
    }
  }
  releaseStr(s);
  return res;
}

function eqStrList(a: Ref<string[]>, b: Ref<string[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

function eqOptStrList(
  a: Ref<(string | undefined)[]>,
  b: Ref<(string | undefined)[]>,
): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i] !== b[i]) return false;
  }
  return true;
}

test("Pike VM opcodes: literals, dot, dotAll, char classes, alternation, quantifiers", () => {
  assert(runTest("hello", "", "say hello world"), "literal match");
  assert(!runTest("hello", "", "say hi world"), "literal miss");
  assert(runTest("hello", "i", "say HeLLo world"), "ignoreCase literal");

  // RX_ANY vs RX_ANY_ALL
  assert(!runTest("a.b", "", "a\nb"), "dot excludes newline");
  assert(!runTest("a.b", "", "a\rb"), "dot excludes CR");
  assert(!runTest("a.b", "", "a\u2028b"), "dot excludes U+2028");
  assert(!runTest("a.b", "", "a\u2029b"), "dot excludes U+2029");
  assert(runTest("a.b", "s", "a\nb"), "dotAll matches newline");
  assert(runTest("a.b", "s", "a\u2029b"), "dotAll matches U+2029");

  // RX_SET: ranges, negated, shorthands, Unicode properties
  assert(runTest("[a-f0-9]+", "", "deadbeef"), "hex class");
  assert(!runTest("^[a-f0-9]+$", "", "deadgeef"), "hex class miss");
  assert(runTest("[^0-9]+", "", "abc"), "negated class");
  assert(runTest("\\d+-\\w+", "", "42-foo_1"), "shorthand classes");
  assert(runTest("\\p{Lu}\\p{Ll}+", "u", "Café"), "Unicode property class");

  // Greedy vs lazy quantifiers and alternation priority
  const greedy = runExecStrings("a+", "", "aaaa");
  assert(greedy !== undefined && greedy![0] === "aaaa", "greedy a+");
  const lazy = runExecStrings("a+?", "", "aaaa");
  assert(lazy !== undefined && lazy![0] === "a", "lazy a+?");
  const bounded = runExecStrings("a{2,4}", "", "aaaaa");
  assert(bounded !== undefined && bounded![0] === "aaaa", "bounded greedy");
  const boundedLazy = runExecStrings("a{2,4}?", "", "aaaaa");
  assert(boundedLazy !== undefined && boundedLazy![0] === "aa", "bounded lazy");

  const alt = runExecStrings("foo|foobar", "", "foobar");
  assert(alt !== undefined && alt![0] === "foo", "leftmost branch priority");
});

test("Pike VM anchors, multiline, word boundaries, captures, reset, and empty-match guard", () => {
  // ^ and $ with and without m
  assert(!runTest("^bar", "", "foo\nbar"), "^ without m");
  assert(runTest("^bar", "m", "foo\nbar"), "^ with m");
  assert(!runTest("foo$", "", "foo\nbar"), "$ without m");
  assert(runTest("foo$", "m", "foo\nbar"), "$ with m");
  assert(
    runTest("^bar$", "m", "foo\u2028bar\u2029baz"),
    "m with U+2028/U+2029",
  );

  // \b and \B, including Unicode case-folding word chars U+017F and U+212A
  assert(runTest("\\bcat\\b", "", "the cat sat"), "\\b word boundary");
  assert(!runTest("\\bcat\\b", "", "scatter"), "\\b inside word");
  assert(runTest("\\Bcat\\B", "", "scatter"), "\\B inside word");
  assert(runTest("\\b\u017f", "iu", " \u017f"), "iu \\b treats long s as word");
  assert(
    runTest("\\b\u212a", "iu", " \u212a"),
    "iu \\b treats Kelvin sign as word",
  );

  // Captures and RX_RESET clearing inner captures across repeat iterations
  const resetCap = runExecStrings("(?:(a)|(b))+", "", "ab");
  assert(resetCap !== undefined, "repeat capture matched");
  assert(
    eqOptStrList(resetCap!, ["ab", undefined, "b"]),
    "RX_RESET clears group 1 on second iteration",
  );

  // RX_MARK / RX_CHECK empty-match guard in unbounded repeats
  const emptyGuard = runExecStrings("(a*)*b", "", "aaab");
  assert(
    emptyGuard !== undefined && emptyGuard![0] === "aaab",
    "empty guard (a*)*b",
  );
  const zeroEmpty = runExecStrings("(?:a*)*", "", "");
  assert(
    zeroEmpty !== undefined && zeroEmpty![0] === "",
    "empty guard on empty input",
  );
});

test("Pike VM linear-time guarantee on catastrophic backtracking patterns", () => {
  const cases: [string, string, string][] = [
    ["(a+)+b", "a".repeat(50) + "c", "a".repeat(200) + "c"],
    ["(a|aa)+b", "a".repeat(50) + "c", "a".repeat(200) + "c"],
    ["(a+)*b", "a".repeat(50) + "c", "a".repeat(200) + "c"],
    ["([a-z]+)+$", "a".repeat(50) + "!", "a".repeat(200) + "!"],
  ];

  for (const [pat, input50, input200] of cases) {
    const code = compileCode(pat, "");
    assert(
      (code[2]! & RX_FLAG_BACKTRACKS) === 0,
      `expected Pike VM for ${pat}, got backtracker`,
    );
    const t0 = performance.now();
    const s50 = makeStr(input50);
    const m50 = fsh_rt_regex_test(unsafe { ptrOf(code[0]) }, s50);
    releaseStr(s50);
    const s200 = makeStr(input200);
    const m200 = fsh_rt_regex_test(unsafe { ptrOf(code[0]) }, s200);
    releaseStr(s200);
    const elapsed = performance.now() - t0;

    assert(m50 === 0, `${pat} must not match input50`);
    assert(m200 === 0, `${pat} must not match input200`);
    assert(
      elapsed < 500,
      `${pat} took ${elapsed}ms; expected linear-time Pike VM (< 500ms)`,
    );
  }
});

test("Backtracker: numbered and named backreferences, case-folding, and Unicode", () => {
  const code = compileCode("(\\w+)\\s+\\1", "");
  assert((code[2]! & RX_FLAG_BACKTRACKS) !== 0, "backref selects backtracker");

  const dup = runExecStrings("(\\w+)\\s+\\1", "", "foo bar bar baz");
  assert(
    dup !== undefined && eqOptStrList(dup!, ["bar bar", "bar"]),
    "numbered backref",
  );
  assert(!runTest("(\\w+)\\s+\\1", "", "foo bar baz"), "numbered backref miss");

  // Case-insensitive backref
  assert(
    runTest("(\\w+)\\s+\\1", "i", "Hello hElLo"),
    "case-insensitive backref",
  );
  assert(
    runTest("(.)\\1", "iu", "k\u212a"),
    "iu backref folds k and Kelvin sign",
  );
  assert(runTest("(.)\\1", "iu", "s\u017f"), "iu backref folds s and long s");

  // Named backref and duplicate named capture groups
  const named = runExecStrings("(?<w>\\w+)-\\k<w>", "", "abc-abc");
  assert(
    named !== undefined && eqOptStrList(named!, ["abc-abc", "abc"]),
    "named backref",
  );
  const dupNamed = runExecStrings("(?:(?<x>a)|(?<x>b))\\k<x>", "", "bb");
  assert(
    dupNamed !== undefined && eqOptStrList(dupNamed!, ["bb", undefined, "b"]),
    "duplicate named group backref",
  );

  // Unmatched optional group backreference matches empty string
  const optRef = runExecStrings("(a)?\\1b", "", "b");
  assert(
    optRef !== undefined && eqOptStrList(optRef!, ["b", undefined]),
    "unmatched backref",
  );
});

test("Backtracker: positive and negative lookahead and lookbehind", () => {
  // Positive lookahead
  const la = runExecStrings("\\w+(?=\\s+world)", "", "hello world");
  assert(la !== undefined && la![0] === "hello", "positive lookahead");
  assert(
    !runTest("\\w+(?=\\s+world)", "", "hello mars"),
    "positive lookahead miss",
  );

  // Positive lookahead keeps captures inside it, drops internal choice points
  const laCap = runExecStrings("(?=(a+))a+b", "", "aaab");
  assert(
    laCap !== undefined && eqOptStrList(laCap!, ["aaab", "aaa"]),
    "positive lookahead capture",
  );

  // Negative lookahead undoes captures inside its body
  const nla = runExecStrings("(?!([a-z]+)!)\\w+", "", "foo bar");
  assert(
    nla !== undefined && eqOptStrList(nla!, ["foo", undefined]),
    "negative lookahead",
  );
  assert(!runTest("^foo(?!bar)", "", "foobar"), "negative lookahead rejects");

  // Positive lookbehind (fixed and variable length)
  const lb = runExecStrings("(?<=\\$)\\d+", "", "cost $42");
  assert(lb !== undefined && lb![0] === "42", "positive lookbehind");
  const varLb = runExecStrings("(?<=a+)b", "", "aaab");
  assert(
    varLb !== undefined && varLb![0] === "b",
    "variable-length lookbehind",
  );

  // Negative lookbehind
  assert(
    runTest("(?<!un)happy", "", "very happy"),
    "negative lookbehind matches",
  );
  assert(
    !runTest("(?<!un)happy", "", "unhappy"),
    "negative lookbehind rejects",
  );

  // Lookbehind with astral Unicode surrogate pairs under 'u'
  const astralLb = runExecStrings("(?<=😀)ok", "u", "😀ok");
  assert(astralLb !== undefined && astralLb![0] === "ok", "astral lookbehind");

  // Backward backreference inside lookbehind
  const backRefLb = runExecStrings("(?<=\\1(a))b", "", "aab");
  assert(
    backRefLb !== undefined && eqOptStrList(backRefLb!, ["b", "a"]),
    "backward backref in lookbehind",
  );
});

test("C-ABI entry points: match_at, test_at, sticky, iter, slots, put, put_pattern, split, match_all", () => {
  // Sticky ('y') and match_at / test_at
  const stickyCode = compileCode("foo", "y");
  assert((stickyCode[2]! & RX_FLAG_STICKY) !== 0, "sticky flag bit set");
  assert(
    runTestAt("foo", "y", "xxfooyy", 2),
    "sticky matches at exact offset 2",
  );
  assert(!runTestAt("foo", "y", "xxfooyy", 0), "sticky misses at offset 0");
  assert(!runTestAt("foo", "y", "xxfooyy", 99), "past end misses");
  assert(runTestAt("foo", "", "xxfooyy", -5), "negative from clamps to 0");

  const slots = runMatchSlots("(\\d+)-(\\d+)", "", "id: 12-345!", 3);
  assert(slots !== undefined, "match_at found");
  assert(
    slots![0] === 4 &&
      slots![1] === 10 &&
      slots![2] === 4 &&
      slots![3] === 6 &&
      slots![4] === 7 &&
      slots![5] === 10,
    "match_at capture offsets",
  );

  // fsh_rt_regex_search
  assert(runSearch("world", "", "hello world") === 6, "search found");
  assert(runSearch("mars", "", "hello world") === -1, "search miss");

  // fsh_rt_regex_iter + fsh_rt_regex_slots + fsh_rt_regex_put
  {
    const code = compileCode("\\d+", "g");
    assert((code[2]! & RX_FLAG_GLOBAL) !== 0, "global flag bit set");
    const s = makeStr("a1b22c333");
    const it = fsh_rt_regex_iter(unsafe { ptrOf(code[0]) }, s, -1);
    let starts: i64[] = [];
    while (fsh_rt_regex_next(it) !== 0) {
      const sl = fsh_rt_regex_slots(it);
      starts.push(unsafe { sl.offset(0).read() });
      const repl = makeStr("#");
      fsh_rt_regex_put(it, repl);
      releaseStr(repl);
    }
    const built = fsh_rt_regex_finish(it);
    assert(readStr(built) === "a#b#c#", "iter + put + finish");
    assert(
      starts.length === 3 &&
        starts[0] === 1 &&
        starts[1] === 3 &&
        starts[2] === 6,
      "iter slots offsets",
    );
    releaseStr(built);
    releaseStr(s);
  }

  // fsh_rt_regex_put_pattern: $$, $&, $`, $', $n, $nn, $<name>
  assert(
    runReplacePattern(
      "(\\w+)=(\\d+)",
      "g",
      "a=1 b=2",
      "[$&|$2:$1|$$|$`|$']",
    ) === "[a=1|1:a|$|| b=2] [b=2|2:b|$|a=1 |]",
    "put_pattern special tokens",
  );
  const namedCode = compileCode("(?<k>\\w+):(?<v>\\d+)", "g");
  assert((namedCode[2]! & RX_FLAG_NAMED) !== 0, "named flag bit set");
  assert(
    runReplacePattern(
      "(?<k>\\w+):(?<v>\\d+)",
      "g",
      "x:10 y:20",
      "$<v>=$<k>",
    ) === "10=x 20=y",
    "put_pattern $<name>",
  );
  assert(
    runReplacePattern("a", "g", "a", "$9$<unclosed$z$") === "$9$<unclosed$z$",
    "put_pattern literal fallback on invalid $",
  );
  assert(
    runReplaceLiteral("a", "g", "aba", "$&") === "$&b$&",
    "put literal does not expand $&",
  );

  // fsh_rt_regex_match_all
  const all = runMatchAll("\\d+", "g", "a1b22c333");
  assert(all !== undefined && eqStrList(all!, ["1", "22", "333"]), "match_all");
  assert(runMatchAll("\\d+", "g", "abc") === undefined, "match_all none");

  // fsh_rt_regex_split (untagged, tagged with optional captures, limits, empty input, astral)
  assert(
    eqStrList(runSplitUntagged(",\\s*", "", "a, b,  c"), ["a", "b", "c"]),
    "split untagged",
  );
  assert(
    eqStrList(runSplitUntagged(",", "", "a,b,c,d", 2), ["a", "b"]),
    "split with limit 2",
  );
  assert(
    eqStrList(runSplitUntagged(",", "", "a,b", 0), []),
    "split with limit 0",
  );
  assert(
    eqStrList(runSplitUntagged(",", "", ""), [""]),
    "split empty non-matching",
  );
  assert(eqStrList(runSplitUntagged("a*", "", ""), []), "split empty matching");
  assert(
    eqOptStrList(runSplitTagged("(,)|(;)", "", "a,b;c"), [
      "a",
      ",",
      undefined,
      "b",
      undefined,
      ";",
      "c",
    ]),
    "split tagged with null captures",
  );

  // Astral Unicode surrogate-pair empty-match advancement under 'u'
  const uCode = compileCode("", "gu");
  assert((uCode[2]! & RX_FLAG_UNICODE) !== 0, "unicode flag bit set");
  assert(
    runReplaceLiteral("", "gu", "a😀b", "|") === "|a|😀|b|",
    "empty match advances across surrogate pair under u",
  );
  assert(
    eqStrList(runSplitUntagged("", "u", "a😀b"), ["a", "😀", "b"]),
    "split empty under u preserves surrogate pair",
  );
});

test("Parity against built-in C regex runtime across comprehensive corpus", () => {
  // 1. Literal / class / quantifier / capture parity
  {
    const cRe = /([a-z]+)(\d+)?/g;
    const input = "foo12 bar baz9 qux";
    const cMatches = input.match(cRe);
    const fMatches = runMatchAll("([a-z]+)(\\d+)?", "g", input);
    assert(cMatches !== null && fMatches !== undefined, "corpus 1 matched");
    assert(eqStrList(fMatches!, cMatches!), "corpus 1 matchAll parity");
    assert(
      runReplacePattern("([a-z]+)(\\d+)?", "g", input, "<$1:$2>") ===
        input.replace(cRe, "<$1:$2>"),
      "corpus 1 replace parity",
    );
    assert(
      runSearch("([a-z]+)(\\d+)?", "", input) ===
        (input.search(/([a-z]+)(\d+)?/) as i64),
      "corpus 1 search parity",
    );
  }

  // 2. Multiline + case-insensitive + anchors
  {
    const input = "Alpha\nBETA\ngamma\nDelta";
    const cMatches = input.match(/^[a-z]+$/gim);
    const fMatches = runMatchAll("^[a-z]+$", "gim", input);
    assert(cMatches !== null && fMatches !== undefined, "corpus 2 matched");
    assert(
      eqStrList(fMatches!, cMatches!),
      "corpus 2 multiline matchAll parity",
    );
    assert(
      runReplacePattern("^[a-z]+$", "gim", input, "[$&]") ===
        input.replace(/^[a-z]+$/gim, "[$&]"),
      "corpus 2 multiline replace parity",
    );
  }

  // 3. Backreferences + lookahead + lookbehind
  {
    const input = "the the quick brown fox fox jumped";
    const cRe = /\b(\w+)\s+\1\b/gi;
    const cMatches = input.match(cRe);
    const fMatches = runMatchAll("\\b(\\w+)\\s+\\1\\b", "gi", input);
    assert(cMatches !== null && fMatches !== undefined, "corpus 3 matched");
    assert(eqStrList(fMatches!, cMatches!), "corpus 3 backref matchAll parity");
    assert(
      runReplacePattern("\\b(\\w+)\\s+\\1\\b", "gi", input, "$1") ===
        input.replace(cRe, "$1"),
      "corpus 3 backref replace parity",
    );
  }

  // 4. Lookbehind + lookahead replace and split
  {
    const input = "1000000";
    const cOut = input.replace(/(?<=\d)(?=(\d{3})+$)/g, ",");
    const fOut = runReplacePattern("(?<=\\d)(?=(\\d{3})+$)", "g", input, ",");
    assert(
      fOut === cOut && fOut === "1,000,000",
      `lookaround parity: ${fOut} vs ${cOut}`,
    );
  }

  // 5. Split with captures and empty matches
  {
    const input = "one-two--three";
    const cSplit = input.split(/-+/);
    const fSplit = runSplitUntagged("-+", "", input);
    assert(eqStrList(fSplit, cSplit), "corpus 5 split parity");

    const cCapSplit = "a1b2c".split(/(\d)/);
    const fCapSplit = runSplitTagged("(\\d)", "", "a1b2c");
    assert(
      fCapSplit.length === cCapSplit.length,
      "corpus 5 tagged split length",
    );
    for (let i: usize = 0; i < cCapSplit.length; i++) {
      assert(fCapSplit[i] === cCapSplit[i], `corpus 5 tagged split[${i}]`);
    }
  }

  // 6. Named captures + replacement
  {
    const input = "2026-04-15 and 2027-01-01";
    const cOut = input.replace(
      /(?<y>\d{4})-(?<m>\d{2})-(?<d>\d{2})/g,
      "$<d>/$<m>/$<y>",
    );
    const fOut = runReplacePattern(
      "(?<y>\\d{4})-(?<m>\\d{2})-(?<d>\\d{2})",
      "g",
      input,
      "$<d>/$<m>/$<y>",
    );
    assert(fOut === cOut, `named replace parity: ${fOut} vs ${cOut}`);
  }

  // 7. Negative lookbehind + unicode property + dotAll
  {
    const input = "a\nb!c\nd";
    const cOut = input.replace(/(?<!!)./gs, "*");
    const fOut = runReplacePattern("(?<!!).", "gs", input, "*");
    assert(
      fOut === cOut,
      `negative lookbehind dotAll parity: ${fOut} vs ${cOut}`,
    );
  }
});
