// Where users get stuck: what the language server records about errors outliving edits, and the
// note it adds to the costliest.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  costliest,
  costsJson,
  noteFor,
  readCosts,
  Stuck,
  type Cost,
} from "../../src/stuck.fsh";
import { removed, same, scratch } from "./support.fsh";

function costOf(s: Ref<Stuck>, code: string): string {
  for (const c of s.costs)
    if (c.code === code) return `${c.hits} hits, ${c.edits} edits`;
  return "none";
}

function writeText(path: string, text: string) {
  try {
    writeFileSync(path, text);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

test("an error counts a hit when it appears and an edit each time it outlives one", () => {
  let s = new Stuck("");
  s.seen("file:///a.fsh", "v1", ["E0201", "E0201", "E0101"]);
  same(costOf(s, "E0201"), "1 hits, 0 edits", "E0201");
  s.seen("file:///a.fsh", "v2", ["E0201"]);
  s.seen("file:///a.fsh", "v2", ["E0201"]);
  s.seen("file:///a.fsh", "v3", ["E0201", "E0101"]);
  same(costOf(s, "E0201"), "1 hits, 2 edits", "E0201");
  same(costOf(s, "E0101"), "2 hits, 0 edits", "E0101");
  s.seen("file:///b.fsh", "v1", ["E0201"]);
  same(costOf(s, "E0201"), "2 hits, 2 edits", "E0201");
  s.closed("file:///a.fsh");
  s.seen("file:///a.fsh", "v3", ["E0201"]);
  same(costOf(s, "E0201"), "3 hits, 2 edits", "E0201");
});

test("only the costliest codes, each outliving several edits, get a note", () => {
  let s = new Stuck("");
  for (const text of ["1", "2", "3", "4"])
    s.seen("file:///a.fsh", text, ["E0201", "E0101"]);
  s.seen("file:///a.fsh", "5", ["E0101"]);
  assert(s.note("E0201") !== undefined, "E0201 outlived 3 edits");
  assert(s.note("E0101") !== undefined, "E0101 outlived 4 edits");
  assert(s.note("E0102") === undefined, "E0102 was never seen");
  let few = new Stuck("");
  few.seen("file:///a.fsh", "1", ["E0201"]);
  few.seen("file:///a.fsh", "2", ["E0201"]);
  assert(few.note("E0201") === undefined, "one edit is not costly");
  let many: Cost[] = [];
  for (let i: i64 = 1; i <= 7; i++)
    many.push({ code: `E010${i}`, hits: 1, edits: i + 2 });
  same(
    costliest(many)
      .map((c) => c.code)
      .join(" "),
    "E0107 E0106 E0105 E0104 E0103",
    "the five costliest",
  );
});

test("a note says where the error is explained, and that fishc fix can fix an ownership error", () => {
  same(
    noteFor("E0201", 4) ?? "",
    "this error has held up 4 edits on this machine; 'fishc explain E0201' explains it, and 'fishc fix' can apply a fix",
    "an ownership error's note",
  );
  same(
    noteFor("E0101", 3) ?? "",
    "this error has held up 3 edits on this machine; 'fishc explain E0101' explains it",
    "another error's note",
  );
  assert(
    noteFor("X9999", 3) === undefined,
    "an unknown code has nothing to point at",
  );
});

test("the record is kept in its file between sessions, and a missing or broken one starts afresh", () => {
  const dir = scratch("fish-stuck-");
  const path = join(dir, "stuck.json");
  assert(readCosts(path).length === 0, "no record yet");
  let s = new Stuck(path);
  s.seen("file:///a.fsh", "1", ["E0201"]);
  s.seen("file:///a.fsh", "2", ["E0201"]);
  const again = new Stuck(path);
  same(costOf(again, "E0201"), "1 hits, 1 edits", "E0201");
  same(
    costsJson(again.costs),
    `{\n  "codes": [\n    { "code": "E0201", "hits": 1, "edits": 1 }\n  ]\n}\n`,
    "the record's file",
  );
  writeText(path, "{ not json");
  assert(readCosts(path).length === 0, "a broken record starts afresh");
  removed(dir);
});
