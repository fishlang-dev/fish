// The snapshot file's format: Jest's entries, escapes and line framing, read back as written.
import {
  parseSnapshots,
  printSnapshots,
  savedLine,
  snapshotPath,
} from "../../src/snapshots.fsh";
import { same } from "./support.fsh";

test("a snapshot file prints its entries sorted by test, then number, and reads back the same", () => {
  let entries = new Map<string, string>();
  entries.set("b 10", "'ten'");
  entries.set("b 2", "[ 1, 2 ]");
  entries.set("a 1", "{\n  a: 1\n}");
  entries.set("odd `name` \\ ${x} 1", "'`${y}` \\\\'");
  const text = printSnapshots(entries);
  same(
    text,
    "// Fish Snapshot v1\n\nexports[`a 1`] = `\n{\n  a: 1\n}\n`;\n\nexports[`b 2`] = `[ 1, 2 ]`;\n\nexports[`b 10`] = `'ten'`;\n\nexports[`odd \\`name\\` \\\\ \\${x} 1`] = `'\\`\\${y}\\` \\\\\\\\'`;\n",
    "printed",
  );
  const back = parseSnapshots(text);
  let got = [...back.keys()];
  got.sort();
  let want = [...entries.keys()];
  want.sort();
  same(got.join("|"), want.join("|"), "keys read back");
  for (const [k, v] of entries)
    same(back.get(k) ?? "<missing>", v, `value of ${k}`);
});

test("a snapshot file's entries are read past other text, a value of lines without its framing", () => {
  const back = parseSnapshots(
    '// Jest Snapshot v1, https://goo.gl/fbAQLP\n\nexports[`x 1`] = `\n"a"\n`;\n\n// note\nexports[`x 2`] = `\n\n`;\nexports[`cut',
  );
  same(String(back.size), "2", "entries");
  same(back.get("x 1") ?? "", '"a"', "framed value");
  same(back.get("x 2") ?? "", "\n\n", "short value kept");
});

test("a test file's snapshots live in __snapshots__ beside it", () => {
  same(
    snapshotPath("/pkg/src/main.fsh"),
    "/pkg/src/__snapshots__/main.fsh.snap",
    "path",
  );
});

test("the run's snapshot line names only what happened", () => {
  same(
    savedLine({ written: 2, updated: 0, removed: 1 }) ?? "<none>",
    "snapshots: 2 written, 1 removed",
    "some",
  );
  same(
    savedLine({ written: 0, updated: 0, removed: 0 }) ?? "<none>",
    "<none>",
    "none",
  );
});
