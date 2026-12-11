// Name completion's pure parts: the names in scope at a word, a file's exports, and the edit
// importing a name.
import { join } from "std:path";
import {
  exportsIn,
  importEdit,
  Importable,
  offered,
} from "../../src/completion.fsh";
import type { Ids } from "../../src/ids.fsh";
import { parse, type Stmt } from "../../src/parser.fsh";
import { removed, same, scratch, write } from "./support.fsh";

function parsed(src: string): Stmt[] {
  let ids: Ids = { last: 0 };
  try {
    return parse(src, ids);
  } catch (e) {
    assert(false, e.message);
    return [];
  }
}

test("a name is added to an import of the same module", () => {
  const src = 'import { a } from "./m.fsh";\nconst x = 1;\n';
  const edit = importEdit(parsed(src), src, "b", "./m.fsh");
  same(
    String(edit.at),
    String(src.indexOf("a }") + 1),
    "after the last name imported",
  );
  same(edit.text, ", b", "the name");
});

test("a name from another module is imported on a line after the last import", () => {
  const src = 'import { a } from "./n.fsh";\nconst x = 1;\n';
  const edit = importEdit(parsed(src), src, "b", "./m.fsh");
  same(String(edit.at), String(src.indexOf("\n")), "at the end of the import");
  same(edit.text, '\nimport { b } from "./m.fsh";', "a line of its own");
});

test("a file without imports takes the import above its first statement, below its header", () => {
  const src = "// header\nconst x = 1;\n";
  const edit = importEdit(parsed(src), src, "b", "std:fs");
  same(
    String(edit.at),
    String(src.indexOf("const")),
    "at the first statement's line",
  );
  same(edit.text, 'import { b } from "std:fs";\n', "the import line");
});

test("a file exports its exported declarations and the names it lists, renamed", () => {
  const names = exportsIn(
    parsed(
      "export function f() {}\nconst g = 1;\nexport { g as h };\nclass K {}\nexport class C {}\n",
    ),
  );
  same(
    names.map((n) => `${n.name}:${n.kind}`).join(","),
    "f:3,C:7,h:6",
    "the exports and their kinds",
  );
});

test("the names in scope at a word are the enclosing function's and the file's, not an inner block's", () => {
  const dir = scratch("fishc-completion-");
  const src =
    "function f(a: i64): i64 {\n  const b = 1;\n  {\n    const hidden = 2;\n  }\n  return qz;\n}\nconst top = 3;\n";
  const path = join(dir, "main.fsh");
  write(path, src);
  let cache = new Importable();
  const at = src.indexOf("qz;") as usize;
  const found = offered(
    path,
    src,
    at,
    at + 2,
    new Map<string, string>(),
    cache,
  );
  const local: string[] =
    found === undefined
      ? []
      : found!.filter((n) => n.from === undefined).map((n) => n.name);
  same(local.join(","), "f,top,a,b", "the names in scope");
  removed(dir);
});

test("another file's exports are offered with their import, and std's by their first letter", () => {
  const dir = scratch("fishc-completion-");
  write(
    join(dir, "lib.fsh"),
    "export function scale(x: i64): i64 {\n  return x * 2;\n}\n",
  );
  const src = "function main() {\n  print(sc);\n}\n";
  const path = join(dir, "main.fsh");
  write(path, src);
  let cache = new Importable();
  const at = src.indexOf("sc)") as usize;
  const found =
    offered(path, src, at, at + 2, new Map<string, string>(), cache) ?? [];
  const scale = found.filter((n) => n.name === "scale");
  same(String(scale.length), "1", "scale offered once");
  same(scale[0]!.from ?? "", "./lib.fsh", "from lib.fsh");
  same(
    scale[0]!.edit?.text ?? "",
    'import { scale } from "./lib.fsh";\n',
    "with its import",
  );
  same(
    String(
      found.every(
        (n) => n.from === undefined || n.name.toLowerCase().startsWith("s"),
      ),
    ),
    "true",
    "only names starting with the word's letter are imported",
  );
  same(
    String(
      found.some((n) => n.from !== undefined && n.from!.startsWith("std:")),
    ),
    "true",
    "std's modules offer names too",
  );
  removed(dir);
});
