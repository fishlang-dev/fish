// Comptime readBytes embedded in read-only data with no startup copy or heap allocation.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { built, fishc, removed, same, scratch, text } from "./support.fsh";

const MANIFEST = `[package]
name = "rodata-bytes"
version = "0.1.0"
entry = "main.fsh"

[comptime]
reads = ["data.bin"]
`;

function writeBytes(path: string, bytes: u8[]): void {
  try {
    writeFileSync(path, bytes);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function writeText(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

test("readBytes emits a read-only byte-string constant and avoids copying at runtime", () => {
  const dir = scratch("comptime-rodata-");
  writeText(join(dir, "fish.toml"), MANIFEST);
  writeBytes(
    join(dir, "data.bin"),
    [104, 101, 108, 108, 111, 0, 255, 119, 111, 114, 108, 100],
  );
  const src = `import { readBytes } from "std:comptime";

const TOP = readBytes("data.bin");

function first(bytes: Ref<u8[]>): u8 {
  return bytes[0];
}

function main() {
  const local = comptime readBytes("data.bin");
  console.log(TOP.length, first(TOP), first(local), local[6]);
}
`;
  writeText(join(dir, "main.fsh"), src);
  const ir = fishc(dir, ["build", "main.fsh", "--emit-llvm"]);
  assert(ir.code === 0, `emit-llvm failed:\n${ir.err}`);
  assert(
    ir.out.includes(
      'private unnamed_addr constant [12 x i8] c"hello\\00\\FFworld"',
    ),
    'expected compact c"..." rodata global for readBytes',
  );
  assert(
    ir.out.includes(", i64 12, i64 -1 }"),
    "expected static capacity sentinel -1 on embedded u8[]",
  );
  const mainStart = ir.out.indexOf('define internal void @"fsh.main"()');
  assert(mainStart >= 0, "expected fsh.main in emitted IR");
  const mainEnd = ir.out.indexOf("\n}\n", mainStart);
  const mainBody = ir.out.slice(mainStart, mainEnd);
  assert(
    !mainBody.includes("@fsh_rt_array_alloc"),
    `fsh.main should not heap-allocate comptime readBytes:\n${mainBody}`,
  );
  assert(
    !mainBody.includes("@llvm.memcpy"),
    `fsh.main should not memcpy comptime readBytes:\n${mainBody}`,
  );

  const binary = built(dir, "main", src, true);
  const run = spawnSync(binary, [], { env: { FISH_LEAKS: "1" } });
  same(text(run.stdout), "12 104 104 255\n", "program output");
  same(text(run.stderr), "", "no leaks under FISH_LEAKS=1");
  removed(dir);
});
