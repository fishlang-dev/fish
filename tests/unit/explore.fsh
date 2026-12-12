// `fishc explore`: the IR and assembly kept for a file and linked to its spans, the drops read off
// the IR, the page, and the command run as the native fishc.
import { join } from "node:path";
import {
  exploredAsm,
  exploredIr,
  explorePage,
  type AsmLine,
  type IrLine,
} from "../../src/explore.fsh";
import { fishc, ran, read, removed, same, scratch, write } from "./support.fsh";

const IR = `define internal void @"fsh.main"() uwtable {
entry:
  ;fsh.fn 0 60
  %a.0 = alloca ptr
  ;fsh.at 20 31
  %t0 = call ptr @fsh_rt_str_from_i64(i64 3)
  store ptr %t0, ptr %a.0
  ;fsh.at 40 41
  %t1 = load ptr, ptr %a.0
  call void @fsh_rt_str_release(ptr %t1)
  call void @fsh.drop.abc(ptr %t0)
  ret void
L1:
  %t2 = landingpad { ptr, i32 } cleanup
  call void @fsh_rt_str_release(ptr %a.0)
  resume { ptr, i32 } %t2
}

define internal void @"fsh.std thing"() {
entry:
  ;fsh.fn 5000 5010
  ret void
}

define void @fsh_rt_x() {
entry:
  ret void
}`;

function irShown(lines: Ref<IrLine[]>): string {
  return lines.map((l) => `${l.start} ${l.end} ${l.text}`).join("\n");
}

function asmShown(lines: Ref<AsmLine[]>): string {
  return lines.map((l) => `${l.at} ${l.text}`).join("\n");
}

test("explore keeps the file's own functions' IR with each instruction's span, and reads drops off it", () => {
  const made = exploredIr(IR, 60);
  same([...made.symbols].join(","), "fsh.main", "the symbols");
  same(
    irShown(made.lines),
    [
      `-1 -1 define internal void @"fsh.main"() uwtable {`,
      "-1 -1 entry:",
      "-1 -1   %a.0 = alloca ptr",
      "20 31   %t0 = call ptr @fsh_rt_str_from_i64(i64 3)",
      "20 31   store ptr %t0, ptr %a.0",
      "40 41   %t1 = load ptr, ptr %a.0",
      "40 41   call void @fsh_rt_str_release(ptr %t1)",
      "40 41   call void @fsh.drop.abc(ptr %t0)",
      "40 41   ret void",
      "-1 -1 L1:",
      "40 41   %t2 = landingpad { ptr, i32 } cleanup",
      "40 41   call void @fsh_rt_str_release(ptr %a.0)",
      "40 41   resume { ptr, i32 } %t2",
      "-1 -1 }",
    ].join("\n"),
    "the IR",
  );
  same(
    made.drops.map((d) => `${d.start}-${d.end} ${d.text}`).join("\n"),
    [
      "40-41 'a' is dropped here",
      "40-41 a temporary is dropped here",
      "40-41 'a' is dropped here while unwinding",
    ].join("\n"),
    "the drops",
  );
});

test("explore keeps the assembly of the named functions, each instruction placed by its .loc in the file", () => {
  const asm = [
    `\t.file\t1 "/x" "a.fsh"`,
    "_fsh.main:                              ; @fsh.main",
    "Lfunc_begin0:",
    "\t.loc\t1 2 0",
    "\t.cfi_startproc",
    "\tsub\tsp, sp, #16",
    "\t.loc\t1 2 3 prologue_end",
    "\tbl\t_fsh_rt_str_from_i64",
    "\t.loc\t2 9 1",
    "\tret",
    "\t.cfi_endproc",
    "_fsh_rt_x:",
    "\tret",
    `"_fsh.other:ptr":`,
    "\t.cfi_startproc",
    "\tnop",
    "\t.cfi_endproc",
  ].join("\n");
  const symbols = new Set<string>(["fsh.main", "fsh.other:ptr"]);
  same(
    asmShown(exploredAsm(asm, "/x/a.fsh", "line one\n  abc\n", symbols)),
    [
      "-1 _fsh.main:                              ; @fsh.main",
      "-1 Lfunc_begin0:",
      "9 \tsub\tsp, sp, #16",
      "11 \tbl\t_fsh_rt_str_from_i64",
      "-1 \tret",
      "-1 ",
      `-1 "_fsh.other:ptr":`,
      "-1 \tnop",
    ].join("\n"),
    "the assembly",
  );
});

test("explore's page holds the source, events and code as data a closing script tag can't end", () => {
  const page = explorePage(
    "// </script>\n",
    "a.fsh",
    `{"version":1,"file":"a.fsh","events":[]}`,
    {
      ir: [{ text: "ret void", start: 0, end: 2 }],
      asm: [{ text: "ret", at: 0 }],
      drops: [{ start: 0, end: 2, text: "'a' is dropped here" }],
    },
    "",
  );
  assert(
    page.startsWith("<!DOCTYPE html>") &&
      page.includes("<title>Explore a.fsh</title>"),
    "not a page",
  );
  assert(
    !page.includes("// </script>") && page.includes("\\u003c/script>"),
    "the source's closing tag isn't escaped",
  );
  assert(
    page.includes(
      `"drops":[[0,2,"'a' is dropped here"]],"ir":[["ret void",0,2]],"asm":[["ret",0]],"note":""`,
    ),
    "the code isn't in the data",
  );
});

test(
  "fishc explore --out writes the page with the file's IR, assembly, moves and drops",
  () => {
    const dir = scratch("fish-explore-");
    write(
      join(dir, "main.fsh"),
      `function main() {\n  const a = [1, 2];\n  const b = a;\n  console.log(b);\n}\n`,
    );
    ran(
      fishc(dir, ["explore", "main.fsh", "--out", "page.html"]),
      0,
      "",
      "",
      "--out",
    );
    const page = read(join(dir, "page.html"));
    assert(
      page.includes(`define internal void @\\"fsh.main\\"`) &&
        page.includes(`"asm":[[`) &&
        page.includes(`"kind":"move"`) &&
        page.includes("is dropped here"),
      `the page: ${page}`,
    );
    ran(
      fishc(dir, ["explore"]),
      2,
      "",
      "usage: fishc explore <file.fsh> [--port <n>] [--release] [--out <page.html>]\n",
      "no file",
    );
    ran(
      fishc(dir, ["explore", "main.fsh", "--port", "x"]),
      2,
      "",
      "fishc explore: '--port x' isn't a port; give one from 0 to 65535, 0 for any free one\n",
      "a bad port",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);
