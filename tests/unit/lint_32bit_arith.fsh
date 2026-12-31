// Tests for A15 (32-bit bitwise truncation and wrapping shifts) and std:math 32-bit helpers.
import { explainRule, LINT_RULES, ruleList } from "../../src/lintrules.fsh";
import {
  fix,
  migrations,
  unsuppressedHits,
  type Hit,
} from "../../src/migrate.fsh";
import type { Ids } from "../../src/nodes.fsh";
import { parseWithComments } from "../../src/parser.fsh";
import { RULES } from "../../src/rules.fsh";
import {
  add32,
  floatToInt32,
  floatToUint32,
  shl32,
  sub32,
  toInt32,
  toUint32,
} from "../../src/std/modules/math.fsh";
import { same } from "./support.fsh";

function a15Hits(src: string): Hit[] {
  try {
    let ids: Ids = { last: 0 };
    const parsed = parseWithComments(src, ids);
    return migrations(
      parsed,
      src,
      undefined,
      undefined,
      undefined,
      true,
    ).filter((h) => h.rule === "A15");
  } catch (e) {
    assert(false, `unexpected parse error: ${e.message}`);
    return [];
  }
}

function fixed(src: string): string {
  try {
    return fix(src, undefined, ["A15"]).text;
  } catch (e) {
    assert(false, `fix threw: ${e.message}`);
    return "";
  }
}

test("A15 is registered in RULES, LINT_RULES, --list, and --explain", () => {
  assert(RULES.includes("A15"), "A15 is in RULES");
  assert(
    LINT_RULES.some((r) => r.id === "A15" && r.kind === "auto"),
    "A15 is an auto rule in LINT_RULES",
  );
  same(
    LINT_RULES.map((r) => r.id).join(" "),
    RULES.join(" "),
    "LINT_RULES and RULES match in order",
  );
  assert(
    ruleList().includes("A15  auto   "),
    `ruleList() should list A15 as auto:\n${ruleList()}`,
  );
  const explanation = explainRule("A15");
  assert(explanation !== undefined, "explainRule('A15') is defined");
  assert(
    explanation!.includes("toInt32") &&
      explanation!.includes("toUint32") &&
      explanation!.includes("shl32"),
    `explainRule('A15') should mention toInt32, toUint32, and shl32:\n${explanation!}`,
  );
});

test("A15 flags | 0, 0 |, ~~, |= 0, >>> 0, >>>= 0, and wrapping << shifts", () => {
  const src = `
function hash(x: i64, y: i64, bit: i64): i64 {
  let a = x | 0;
  let b = 0 | y;
  let c = ~~x;
  let d = x >>> 0;
  a |= 0;
  d >>>= 0;
  let h = (a << 5) - a;
  let m = 1 << bit;
  let over = 1 << 31;
  h <<= 3;
  return h + m + over + b + c + d;
}
`;
  const hits = a15Hits(src);
  const autoHits = hits.filter((h) => h.action === "auto");
  const guidedHits = hits.filter((h) => h.action === "guided");
  same(`${autoHits.length}`, "6", "6 auto truncation hits");
  same(`${guidedHits.length}`, "4", "4 guided left-shift hits");
});

test("A15 leaves flag-joining a | b, single ~, non-zero >>>, and small constant bitmasks alone", () => {
  const src = `
const READ = 1 << 0;
const WRITE = 1 << 1;
const EXEC = 1 << 2;
const HIGH = 1 << 30;
const MASK = 0xff << 8;
const ALL = READ | WRITE | EXEC;
function check(flags: i64, x: i64): i64 {
  let f = flags | READ;
  f |= WRITE;
  const inv = ~READ;
  const shifted = x >>> 8;
  const combined = f | (inv & ALL);
  return combined + shifted + HIGH + MASK;
}
`;
  const hits = a15Hits(src);
  same(
    `${hits.length}`,
    "0",
    "no false positives on flags or small constant masks",
  );
});

test("A15 --fix rewrites x | 0, 0 | x, ~~x, x |= 0, x >>> 0, x >>>= 0 and inserts std:math import", () => {
  const src = `function f(x: i64, y: i64): i64 {
  let a = x | 0;
  let b = 0 | (x + y);
  let c = ~~(x - y);
  let d = ((x << 5) + x + y) | 0;
  a |= 0;
  let u = d >>> 0;
  u >>>= 0;
  const flags = x | y;
  return a + b + c + u + flags;
}
`;
  const out = fixed(src);
  const want = `import { toInt32, toUint32 } from "std:math";
function f(x: i64, y: i64): i64 {
  let a = toInt32(x);
  let b = toInt32(x + y);
  let c = toInt32(x - y);
  let d = toInt32((x << 5) + x + y);
  a = toInt32(a);
  let u = toUint32(d);
  u = toUint32(u);
  const flags = x | y;
  return a + b + c + u + flags;
}
`;
  same(out, want, "fixed output");
});

test("A15 --fix merges into an existing std:math import and preserves edition directives", () => {
  const src = `// @fish-edition ts-compat
import { gcd } from "std:math";
function f(a: i64, b: i64): i64 {
  return (gcd(a, b) | 0) + (a >>> 0);
}
`;
  const out = fixed(src);
  const want = `// @fish-edition ts-compat
import { gcd, toInt32, toUint32 } from "std:math";
function f(a: i64, b: i64): i64 {
  return (toInt32(gcd(a, b))) + (toUint32(a));
}
`;
  same(out, want, "merged std:math import");
});

test("A15 --fix does not merge into import type from std:math and handles ~(~x) and parenthesized zeros", () => {
  const typeOnly = `import type { FormatNumberOptions } from "std:math";
function f(x: i64, opts: FormatNumberOptions): i64 {
  const a = ~(~x);
  const b = x | (0);
  const c = (0) | (x + 1);
  const d = x >>> (0);
  let e = a;
  e |= (0);
  return e + b + c + d;
}
`;
  const out = fixed(typeOnly);
  const want = `import { toInt32, toUint32 } from "std:math";
import type { FormatNumberOptions } from "std:math";
function f(x: i64, opts: FormatNumberOptions): i64 {
  const a = toInt32(x);
  const b = toInt32(x);
  const c = toInt32(x + 1);
  const d = toUint32(x);
  let e = a;
  e = toInt32(e);
  return e + b + c + d;
}
`;
  same(out, want, "import type untouched and parenthesized forms balanced");
});

test("A15 respects local name collisions and fish-ignore-next-line suppression", () => {
  const collided = `function toInt32(n: i64): i64 { return n; }
function f(x: i64): i64 { return x | 0; }
`;
  const hits = a15Hits(collided);
  same(`${hits.length}`, "1", "still flags when toInt32 is locally defined");
  same(hits[0]!.action, "guided", "downgrades to guided on name collision");
  same(fixed(collided), collided, "does not auto-edit on name collision");

  const suppressedSrc = `function f(x: i64): i64 {
  // fish-ignore-next-line A15
  return x | 0;
}
`;
  try {
    const raw = a15Hits(suppressedSrc);
    const kept = unsuppressedHits(suppressedSrc, raw, ["A15"]);
    same(`${kept.length}`, "0", "fish-ignore-next-line A15 suppresses hit");
  } catch (e) {
    assert(false, `unsuppressedHits threw: ${e.message}`);
  }
});

test("std:math toInt32, toUint32, shl32, add32, sub32 match JS 32-bit semantics on edge cases", () => {
  const i64Min: i64 = -9223372036854775807 - 1;
  const i64Max: i64 = 9223372036854775807;

  same(`${toInt32(0)}`, "0", "toInt32(0)");
  same(`${toInt32(-1)}`, "-1", "toInt32(-1)");
  same(`${toInt32(2147483647)}`, "2147483647", "toInt32(i32 max)");
  same(`${toInt32(2147483648)}`, "-2147483648", "toInt32(2^31)");
  same(`${toInt32(4294967295)}`, "-1", "toInt32(2^32 - 1)");
  same(`${toInt32(4294967296)}`, "0", "toInt32(2^32)");
  same(`${toInt32(4294967297)}`, "1", "toInt32(2^32 + 1)");
  same(`${toInt32(-2147483648)}`, "-2147483648", "toInt32(i32 min)");
  same(`${toInt32(-2147483649)}`, "2147483647", "toInt32(i32 min - 1)");
  same(`${toInt32(-4294967296)}`, "0", "toInt32(-2^32)");
  same(`${toInt32(i64Max)}`, "-1", "toInt32(i64 max)");
  same(`${toInt32(i64Min)}`, "0", "toInt32(i64 min)");

  same(`${toUint32(0)}`, "0", "toUint32(0)");
  same(`${toUint32(-1)}`, "4294967295", "toUint32(-1)");
  same(`${toUint32(-2147483648)}`, "2147483648", "toUint32(-2^31)");
  same(`${toUint32(2147483647)}`, "2147483647", "toUint32(i32 max)");
  same(`${toUint32(2147483648)}`, "2147483648", "toUint32(2^31)");
  same(`${toUint32(4294967296)}`, "0", "toUint32(2^32)");
  same(`${toUint32(-4294967296)}`, "0", "toUint32(-2^32)");
  same(`${toUint32(i64Max)}`, "4294967295", "toUint32(i64 max)");
  same(`${toUint32(i64Min)}`, "0", "toUint32(i64 min)");

  same(`${shl32(1, 0)}`, "1", "shl32(1, 0)");
  same(`${shl32(1, 31)}`, "-2147483648", "shl32(1, 31)");
  same(`${shl32(1, 32)}`, "1", "shl32(1, 32)");
  same(`${shl32(1, -1)}`, "-2147483648", "shl32(1, -1)");
  same(`${shl32(0x7fffffff, 5)}`, "-32", "shl32(0x7fffffff, 5)");
  same(`${shl32(-1, 5)}`, "-32", "shl32(-1, 5)");
  same(`${shl32(i64Max, 1)}`, "-2", "shl32(i64 max, 1)");

  same(`${add32(2147483647, 1)}`, "-2147483648", "add32 wrap");
  same(`${sub32(-2147483648, 1)}`, "2147483647", "sub32 wrap");
});

test("std:math floatToInt32 and floatToUint32 match JS ToInt32 / ToUint32 on floats", () => {
  const inputs: f64[] = [
    Number.NaN,
    Number.POSITIVE_INFINITY,
    Number.NEGATIVE_INFINITY,
    -0.0,
    3.7,
    -3.7,
    2147483648.9,
    4294967297.5,
    -4294967296.0,
    1e20,
  ];
  same(
    inputs.map((x) => `${floatToInt32(x)}`).join(", "),
    "0, 0, 0, 0, 3, -3, -2147483648, 1, 0, 1661992960",
    "floatToInt32",
  );
  same(
    inputs.map((x) => `${floatToUint32(x)}`).join(", "),
    "0, 0, 0, 0, 3, 4294967293, 2147483648, 1, 0, 1661992960",
    "floatToUint32",
  );
});

test("DJB2, Java hashCode, and FNV-1a loops match JS without i64 overflow panic", () => {
  const djb2 = (s: string): [i64, i64] => {
    let h: i64 = 5381;
    for (let i: usize = 0; i < s.length; i++) {
      h = toInt32(shl32(h, 5) + h + (s.charCodeAt(i) as i64));
    }
    return [h, toUint32(h)];
  };
  const javaHash = (s: string): [i64, i64] => {
    let h: i64 = 0;
    for (let i: usize = 0; i < s.length; i++) {
      h = toInt32(shl32(h, 5) - h + (s.charCodeAt(i) as i64));
    }
    return [h, toUint32(h)];
  };
  const fnv1a = (s: string): [i64, i64] => {
    let h: i64 = 0x811c9dc5;
    for (let i: usize = 0; i < s.length; i++) {
      h ^= s.charCodeAt(i) as i64;
      h = Math.imul(h, 0x01000193);
    }
    return [h, toUint32(h)];
  };
  const longStr =
    "The quick brown fox jumps over the lazy dog 0123456789!@#$%^&*()";
  const [dh1, du1] = djb2("hello");
  same(`${dh1} ${du1}`, "261238937 261238937", "djb2 hello");
  const [dh2, du2] = djb2(longStr);
  same(`${dh2} ${du2}`, "-1331125385 2963841911", "djb2 long");
  const [jh1, ju1] = javaHash("hello");
  same(`${jh1} ${ju1}`, "99162322 99162322", "javaHash hello");
  const [jh2, ju2] = javaHash(longStr);
  same(`${jh2} ${ju2}`, "-392733072 3902234224", "javaHash long");
  const [fh1, fu1] = fnv1a("hello");
  same(`${fh1} ${fu1}`, "1335831723 1335831723", "fnv1a hello");
  const [fh2, fu2] = fnv1a(longStr);
  same(`${fh2} ${fu2}`, "411465165 411465165", "fnv1a long");
});
