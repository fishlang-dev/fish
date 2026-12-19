// std:mmap: files mapped read-only, viewed in place through borrows of the map.
// case: mmap_bytes
// expect: 5 5 104 111
// expect: hello
// expect: 2
import { Mmap } from "std:mmap";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function last(bytes: Ref<u8[]>): u8 {
  return bytes[bytes.length - 1];
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-mmap-"));
  const path = join(dir, "a.txt");
  writeFileSync(path, "hello");
  {
    using map = Mmap.open(path);
    const bytes = map.bytes();
    console.log(map.length, bytes.length, bytes[0], last(bytes));
    console.log(new TextDecoder().decode(bytes));
    console.log(map.items().indexOf(108 as u8));
  }
  rmSync(dir, { recursive: true });
}
// case: mmap_records
// expect: 2 24
// expect: 1 2
// expect: 3 4
// expect: 9 8 7 6
import { Mmap } from "std:mmap";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

@c
class Rec {
  a: u32 = 0;
  b: u32 = 0;
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-mmap-"));
  const path = join(dir, "r.bin");
  const data: u8[] = [9, 8, 7, 6, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 4, 0, 0, 0, 255];
  writeFileSync(path, data);
  {
    using recs = Mmap.open<Rec>(path, 8);
    console.log(recs.items().length, recs.length - 1);
    for (const r of recs.items()) console.log(r.a, r.b);
    using head = Mmap.open<FixedArray<u8, 4>>(path);
    const first = head.items()[0];
    console.log(first[0], first[1], first[2], first[3]);
  }
  rmSync(dir, { recursive: true });
}
// case: mmap_empty
// expect: 0 0 0
import { Mmap } from "std:mmap";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-mmap-"));
  const path = join(dir, "empty");
  writeFileSync(path, "");
  {
    using map = Mmap.open<u32>(path);
    console.log(map.length, map.bytes().length, map.items().length);
  }
  rmSync(dir, { recursive: true });
}
// case: mmap_missing
// expect: ENOENT open
import { Mmap } from "std:mmap";

function main() {
  try {
    using map = Mmap.open("/nonexistent/fish-mmap");
    console.log(map.length);
  } catch (e) {
    console.log(e.code, e.syscall);
  }
}
// case: mmap_offset_unaligned
// panic: start offset of a mapped view should be a multiple of its element's size, 4
import { Mmap } from "std:mmap";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const path = join(mkdtempSync(join(tmpdir(), "fish-mmap-")), "u.bin");
  writeFileSync(path, "abcdefgh");
  using map = Mmap.open<u32>(path, 2);
  console.log(map.items().length);
}
// case: mmap_escapes_using
// error: 'keep' can only be pointed at a variable, or a field of one, declared in its own scope or an enclosing one
import { Mmap } from "std:mmap";

function main(): void throws IoError {
  let keep: Ref<u8[]> = [];
  {
    using map = Mmap.open("/etc/hosts");
    keep = map.bytes();
  }
  console.log(keep.length);
}
// case: mmap_returned
// error: this function returns a reference but borrows nothing it could point into
import { Mmap } from "std:mmap";

function contents(): Ref<u8[]> throws IoError {
  using map = Mmap.open("/etc/hosts");
  return map.bytes();
}

function main(): void throws IoError {
  console.log(contents().length);
}
// case: mmap_not_plain
// error: a memory-mapped view reads a file's bytes as its elements, so they must be plain data: a number, a '@c' struct or a fixed array of those, not 'string'
import { Mmap } from "std:mmap";

function main(): void throws IoError {
  using map = Mmap.open<string>("/etc/hosts");
  console.log(map.items().length);
}
// case: mmap_truncated
// expect: before 7
// panic: a mapped file was truncated while a view of it was still in use
import { Mmap } from "std:mmap";
import { closeSync, ftruncateSync, mkdtempSync, openSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  const path = join(mkdtempSync(join(tmpdir(), "fish-mmap-")), "t.bin");
  const data: u8[] = new Array(65536).fill(7 as u8);
  writeFileSync(path, data);
  using map = Mmap.open(path);
  const bytes = map.bytes();
  console.log("before", bytes[40000]);
  const other = openSync(path, "r+");
  ftruncateSync(other, 100);
  closeSync(other);
  console.log("after", bytes[60000]);
}
