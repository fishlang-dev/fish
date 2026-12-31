import { explainRule, LINT_RULES, ruleList } from "../../src/lintrules.fsh";
import { migrationDiagnostics } from "../../src/lsp.fsh";
import {
  fix,
  migrations,
  unsuppressedHits,
  type Hit,
} from "../../src/migrate.fsh";
import type { Ids } from "../../src/nodes.fsh";
import { parseWithComments } from "../../src/parser.fsh";
import { RULES } from "../../src/rules.fsh";
import { same } from "./support.fsh";

function tsHits(src: string): Hit[] {
  try {
    let ids: Ids = { last: 0 };
    const parsed = parseWithComments(src, ids);
    return migrations(parsed, src, undefined, undefined, undefined, true).filter(
      (h) => h.rule === "N1",
    );
  } catch (e) {
    assert(false, `unexpected parse error: ${e.message}`);
    return [];
  }
}

function fshHits(src: string): Hit[] {
  try {
    let ids: Ids = { last: 0 };
    const parsed = parseWithComments(src, ids);
    return migrations(parsed, src).filter((h) => h.rule === "N1");
  } catch (e) {
    assert(false, `unexpected parse error: ${e.message}`);
    return [];
  }
}

test("N1 is registered in RULES, LINT_RULES, --list, and --explain", () => {
  assert(RULES.includes("N1"), "N1 is in RULES");
  assert(
    LINT_RULES.some((r) => r.id === "N1" && r.kind === "note"),
    "N1 is a note rule in LINT_RULES",
  );
  same(
    LINT_RULES.map((r) => r.id).join(" "),
    RULES.join(" "),
    "LINT_RULES and RULES match in order",
  );
  assert(
    ruleList().includes("N1   note   "),
    `ruleList() should list N1 as a note:\n${ruleList()}`,
  );
  const explanation = explainRule("N1");
  assert(explanation !== undefined, "explainRule('N1') is defined");
  assert(
    explanation!.includes("Rc") && explanation!.includes("Rc.ptrEq"),
    `explainRule('N1') should name Rc and Rc.ptrEq:\n${explanation!}`,
  );
});

test("N1 emits a note for === and !== on typed objects, arrays, instances, and literals in .ts files", () => {
  const src = `
class Node {
  v: number = 0;
  same(other: Node): boolean {
    return this === other;
  }
}
interface Point {
  x: number;
  y: number;
}
function comparePoints(a: Point, b: Point): boolean {
  return a === b || a !== b;
}
function compareArrays(xs: number[], ys: number[]): boolean {
  return xs === ys;
}
const obj1 = { a: 1 };
const obj2 = { a: 1 };
const eqObj = obj1 === obj2;
const arr1 = [1, 2];
const arr2 = [1, 2];
const neqArr = arr1 !== arr2;
const n1 = new Node();
const n2 = new Node();
const eqInst = n1 === n2;
const litObj = ({ a: 1 }) === ({ a: 1 });
const litArr = [1] !== [2];
const m1 = new Map<string, number>();
const m2 = new Map<string, number>();
const eqMap = m1 === m2;
`;
  const hits = tsHits(src);
  same(`${hits.length}`, "10", "expected 10 object-equality notes");
  for (const h of hits) {
    same(h.action, "note", "hit action is note");
    assert(h.edits === undefined, "note has no edits");
    const msg = h.message ?? "";
    assert(msg.includes("Rc"), `message should name Rc: ${msg}`);
    assert(msg.includes("Rc.ptrEq"), `message should name Rc.ptrEq: ${msg}`);
    assert(
      msg.includes("TypeScript") && msg.includes("Fish"),
      `message should contrast TypeScript and Fish: ${msg}`,
    );
  }
});

test("N1 handles nullable object unions, aliases, and object-returning calls", () => {
  const src = `
interface User { name: string; }
function makeUser(): User { return { name: "a" }; }
function sameUser(a: User | null, b: User | undefined): boolean {
  return a === b;
}
const first = { k: 1 };
const second = first;
const aliasEq = first === second;
const callEq = makeUser() === makeUser();
`;
  const hits = tsHits(src);
  same(`${hits.length}`, "3", "expected 3 notes");
});

test("fix leaves === and !== between objects untouched", () => {
  const src = `interface Point { x: number; }
function same(a: Point, b: Point): boolean {
  return a === b || a !== b;
}
`;
  try {
    const res = fix(src, undefined, ["N1"]);
    same(`${res.fixed}`, "0", "nothing fixed for N1");
    same(res.text, src, "source is unchanged");
  } catch (e) {
    assert(false, `unexpected fix error: ${e.message}`);
  }
});

test("N1 skips null, undefined, literals, typeof, primitives, enums, generics, and untyped names", () => {
  const src = `
enum Color { Red, Blue }
type UserId = string;
interface Box { v: number; }
function checks(
  a: Box | null | undefined,
  s1: string,
  s2: string,
  n1: number,
  n2: number,
  b1: boolean,
  b2: boolean,
  i1: i64,
  i2: i64,
  c1: Color,
  c2: Color,
  id1: UserId,
  id2: UserId,
  r1: Rc<Box>,
  r2: Rc<Box>,
  u1,
  u2,
) {
  const k1 = a === null;
  const k2 = a !== undefined;
  const k3 = null === a;
  const k4 = undefined !== a;
  const k5 = a === "foo";
  const k6 = n1 === 1;
  const k7 = b1 === true;
  const k8 = typeof a === "object";
  const k9 = typeof a !== "undefined";
  const k10 = s1 === s2;
  const k11 = n1 === n2;
  const k12 = b1 !== b2;
  const k13 = i1 === i2;
  const k14 = c1 === c2;
  const k15 = id1 === id2;
  const k16 = r1 === r2;
  const k17 = u1 === u2;
  const obj = { x: 1 };
  const k18 = obj === null;
  const k19 = obj !== undefined;
  const k20 = obj === "bar";
  const k21 = obj === /re/;
  const k22 = obj === \`tpl\`;
  return k1 && k2 && k3 && k4 && k5 && k6 && k7 && k8 && k9 && k10 && k11 && k12 && k13 && k14 && k15 && k16 && k17 && k18 && k19 && k20 && k21 && k22;
}
function genericEq<T>(x: T, y: T): boolean {
  return x === y;
}
function destructuredParams({ v }: Box, { v: w }: Box): boolean {
  return v === w;
}
const [da, db] = [1, 2];
const dArr = da === db;
const { dx, dy } = { dx: 1, dy: 2 };
const dObj = dx === dy;
`;
  const hits = tsHits(src);
  same(`${hits.length}`, "0", "expected 0 notes on skipped comparisons");
});

test("N1 does not fire on .fsh files", () => {
  const src = `
class Node { v: number = 0; }
const a = new Node();
const b = new Node();
const eq = a === b;
const xs = [1, 2];
const ys = [1, 2];
const neq = xs !== ys;
`;
  same(`${fshHits(src).length}`, "0", "no N1 hits on .fsh files");
  assert(tsHits(src).length === 2, "same source fires twice as .ts");
});

test("N1 can be suppressed with fish-ignore-next-line", () => {
  const src = `
interface Point { x: number; }
function same(a: Point, b: Point): boolean {
  // fish-ignore-next-line N1
  return a === b;
}
`;
  try {
    const remaining = unsuppressedHits(src, tsHits(src), ["N1"]);
    same(`${remaining.length}`, "0", "suppression silences N1 with no W0009");
  } catch (e) {
    assert(false, `unexpected unsuppressedHits error: ${e.message}`);
  }
});

test("LSP migrationDiagnostics reports N1 for .ts files", () => {
  const src = `
interface Point { x: number; }
function same(a: Point, b: Point): boolean {
  return a === b;
}
`;
  const diags = migrationDiagnostics("/tmp/example.ts", src).filter(
    (d) => d.code === "N1",
  );
  same(`${diags.length}`, "1", "LSP emits one N1 diagnostic");
  assert(
    diags[0]!.message.includes("Rc.ptrEq"),
    `LSP message should name Rc.ptrEq: ${diags[0]!.message}`,
  );
});
