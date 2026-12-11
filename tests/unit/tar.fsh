// The compiler's tar module: archives it packs for `fishc publish` and unpacks for `fishc build`,
// read back by itself and by the system's tar, and the archives it refuses.
import { spawnSync } from "std:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { MAX_ENTRIES, tar, untar, type TarFile } from "../../src/tar.fsh";
import { removed, same, scratch, text } from "./support.fsh";

const encoder = new TextEncoder();

// Paths with accents, CJK and emoji, at and past the 100-byte name field.
const NAMES = [
  "plain.txt",
  "café/naïve.txt",
  "文件/数据.txt",
  "📦/🐟.txt",
  "é".repeat(50),
  "a" + "é".repeat(50),
  "数".repeat(40) + "/" + "据".repeat(40),
  "🐟".repeat(30),
];

function file(
  path: string,
  data: string,
): { path: string; data: Uint8Array; executable: boolean } {
  return { path, data: encoder.encode(data), executable: false };
}

function packed(paths: Ref<string[]>): Uint8Array {
  return tar(paths.map((p) => file(p, `data of ${p}`)));
}

// The message untar throws, or "" when it throws nothing.
function refusal(bytes: Uint8Array, limit: usize): string {
  try {
    const _files = untar(bytes, limit);
    return "";
  } catch (e) {
    return e.message;
  }
}

function refusedWith(bytes: Uint8Array, message: string, what: string): void {
  const got = refusal(bytes, 1 << 30);
  assert(
    got.includes(message),
    `${what}: expected a refusal containing ${message}, got: ${got === "" ? "none" : got}`,
  );
}

function unpacked(bytes: Uint8Array): TarFile[] {
  try {
    return untar(bytes, 1 << 30);
  } catch (e) {
    assert(false, `untar refused: ${e.message}`);
    return [];
  }
}

function listed(files: Ref<TarFile[]>): string {
  let parts = files.map((f) => `${f.path}=${text(f.data.slice())}`);
  parts.sort();
  return parts.join("|");
}

function expected(paths: Ref<string[]>): string {
  let parts = paths.map((p) => `${p}=data of ${p}`);
  parts.sort();
  return parts.join("|");
}

// `archive` with the type of the header at `at` changed; untar reads no checksum.
function retyped(
  archive: Ref<Uint8Array>,
  at: usize,
  type: string,
): Uint8Array {
  let out = archive.slice();
  out[at + 156] = type.charCodeAt(0) as u8;
  return out;
}

// The system's tar, in a UTF-8 locale so it reads and writes names as they are.
function systemTar(args: string[]): void {
  const r = spawnSync("env", [
    "LC_ALL=C.UTF-8",
    "COPYFILE_DISABLE=1",
    "tar",
    ...args,
  ]);
  assert(r.status === 0, `tar ${args.join(" ")} failed: ${text(r.stderr)}`);
}

// What `--format` calls GNU's form in the system's tar.
function gnuFormat(): string {
  return text(spawnSync("tar", ["--version"]).stdout).includes("bsdtar")
    ? "gnutar"
    : "gnu";
}

function written(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function readBack(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    assert(false, `can't read ${path}: ${e.message}`);
    return "";
  }
}

function archived(path: string): Uint8Array {
  try {
    return new Uint8Array(readFileSync(path));
  } catch (e) {
    assert(false, `can't read ${path}: ${e.message}`);
    return new Uint8Array(0);
  }
}

test("multibyte paths at and past the name field round-trip through tar and untar", () => {
  same(listed(unpacked(packed(NAMES))), expected(NAMES), "the unpacked files");
});

test("a path past 100 UTF-8 bytes leaves the header's other fields whole", () => {
  for (const path of [
    "数".repeat(40) + "/" + "据".repeat(40),
    "a" + "é".repeat(50),
    "🐟".repeat(30),
  ]) {
    // A PAX header and its one block of records, then the entry's own header.
    const h = packed([path]).subarray(1024, 1536);
    same(
      text(h.subarray(100, 108).slice()),
      "0000644\0",
      `the mode after ${path}`,
    );
    const name = text(h.subarray(0, 100).slice()).replace(/\0.*$/s, "");
    assert(
      !name.includes("�"),
      `the name field of ${path} holds half a character: ${name}`,
    );
    assert(
      path.startsWith(name),
      `the name field of ${path} is its start: ${name}`,
    );
  }
  const exact = packed(["é".repeat(50)]);
  same(
    text(exact.subarray(0, 100).slice()),
    "é".repeat(50),
    "a 100-byte name fills the field, with no PAX header",
  );
  same(text(exact.subarray(156, 157).slice()), "0", "the entry's type");
});

test("the system's tar unpacks what tar packs, multibyte paths included", () => {
  const dir = scratch("fish-tar-");
  try {
    writeFileSync(join(dir, "x.tar"), packed(NAMES));
  } catch (e) {
    assert(false, `can't write the archive: ${e.message}`);
  }
  written(join(dir, "out", ".keep"), "");
  systemTar(["-xf", join(dir, "x.tar"), "-C", join(dir, "out")]);
  for (const p of NAMES)
    same(
      readBack(join(dir, "out", p)),
      `data of ${p}`,
      `${p} as the system's tar unpacked it`,
    );
  removed(dir);
});

test("untar reads the system's ustar, PAX and GNU archives, prefixes and long names included", () => {
  const dir = scratch("fish-tar-");
  // A prefix of exactly 155 bytes and a name of exactly 100: the most ustar's fields hold.
  const boundary = "é".repeat(77) + "a/" + "ü".repeat(50);
  const past = "é".repeat(78) + "/" + "ü".repeat(51);
  // A prefix and a name that each fit, in CJK.
  const split = "数".repeat(30) + "/" + "据".repeat(33);
  const all = [...NAMES, boundary, past, split];
  for (const p of all) written(join(dir, "src", p), `data of ${p}`);
  const ustar = [
    "plain.txt",
    "café/naïve.txt",
    "文件/数据.txt",
    "📦/🐟.txt",
    "é".repeat(50),
    split,
    boundary,
  ];
  systemTar([
    "--format=ustar",
    "-cf",
    join(dir, "ustar.tar"),
    "-C",
    join(dir, "src"),
    ...ustar,
  ]);
  same(
    listed(unpacked(archived(join(dir, "ustar.tar")))),
    expected(ustar),
    "the ustar archive",
  );
  systemTar([
    "--format=pax",
    "-cf",
    join(dir, "pax.tar"),
    "-C",
    join(dir, "src"),
    ...all,
  ]);
  same(
    listed(unpacked(archived(join(dir, "pax.tar")))),
    expected(all),
    "the PAX archive",
  );
  systemTar([
    `--format=${gnuFormat()}`,
    "-cf",
    join(dir, "gnu.tar"),
    "-C",
    join(dir, "src"),
    ...all,
  ]);
  same(
    listed(unpacked(archived(join(dir, "gnu.tar")))),
    expected(all),
    "the GNU archive",
  );
  removed(dir);
});

test("links, devices and FIFOs are refused, so nothing is written through a symlink", () => {
  // Entries sorted: `link` first, then a file beneath it.
  const through = packed(["link", "link/passwd"]);
  refusedWith(
    retyped(through, 0, "2"),
    "'link', which isn't a plain file or directory",
    "a symlink",
  );
  for (const type of ["1", "3", "4", "6", "7"])
    refusedWith(
      retyped(packed(["a"]), 0, type),
      "'a', which isn't a plain file or directory",
      `type ${type}`,
    );
});

test("paths that lead outside the archive are refused, however they are written", () => {
  for (const path of [
    "../x",
    "/etc/passwd",
    "a/../../x",
    "./../x",
    "a//b",
    "a/./b",
    "../" + "a".repeat(120),
    "../" + "é".repeat(60),
  ])
    refusedWith(packed([path]), "a path that leads outside it", path);
  // A PAX record and a GNU long name, each naming the entry after it.
  const pax = tar([file("a", "13 path=../x\n"), file("b", "")]);
  refusedWith(
    retyped(pax, 0, "x"),
    "'../x', a path that leads outside it",
    "a PAX path",
  );
  const gnu = tar([file("a", "../evil\0"), file("b", "")]);
  refusedWith(
    retyped(gnu, 0, "L"),
    "'../evil', a path that leads outside it",
    "a GNU long name",
  );
  same(
    listed(unpacked(tar([file("./dir/f", "x")]))),
    "dir/f=x",
    "a leading ./ is dropped",
  );
});

test("truncated and malformed archives are refused", () => {
  const whole = tar([file("a", "x".repeat(600))]);
  refusedWith(
    whole.slice(0, 512 + 100),
    "ends partway through a file",
    "data cut short",
  );
  let size = whole.slice();
  size.set(encoder.encode("00000000009\0"), 124);
  refusedWith(size, "no readable size", "a size that isn't octal");
  const records = tar([file("a", "zz path=x\n"), file("b", "")]);
  refusedWith(
    retyped(records, 0, "x"),
    "pax header it can't read",
    "a PAX record with no length",
  );
  const overlong = tar([file("a", "99 path=x\n"), file("b", "")]);
  refusedWith(
    retyped(overlong, 0, "x"),
    "pax header it can't read",
    "a PAX record longer than its header",
  );
  same(listed(unpacked(tar([]))), "", "an empty archive");
});

// A pax header of one record, `text` with its two-digit length, before an entry named `b`.
function paxHeader(text: string): Uint8Array {
  return retyped(
    tar([file("a", `${text.length + 4} ${text}\n`), file("b", "")]),
    0,
    "x",
  );
}

test("pax sizes and lengths too large for the archive are refused, not wrapped", () => {
  refusedWith(
    paxHeader("size=9007199254740991"),
    "ends partway through a file",
    "a size of 2^53 - 1",
  );
  for (const big of [
    "9007199254740992",
    "9223372036854775807",
    "9223372036854775808",
    "18446744073709551616",
  ]) {
    refusedWith(
      paxHeader(`size=${big}`),
      "pax header it can't read",
      `a size of ${big}`,
    );
    refusedWith(
      retyped(tar([file("a", `${big} path=x\n`), file("b", "")]), 0, "x"),
      "pax header it can't read",
      `a length of ${big}`,
    );
  }
  refusedWith(
    retyped(tar([file("a", "7 path\n"), file("b", "")]), 0, "x"),
    "pax header it can't read",
    "a record with no '='",
  );
});

test("the size limit and the entry limit hold exactly at their bounds", () => {
  const five = tar([file("a", "12"), file("b", "345")]);
  same(refusal(five.slice(), 5), "", "files summing to the limit");
  const past = refusal(five, 4);
  assert(
    past.startsWith("its archive expands past"),
    `one byte past the limit: ${past === "" ? "no refusal" : past}`,
  );
  let names: string[] = [];
  for (let i = 0; i < MAX_ENTRIES; i++) names.push(`f${i}`);
  same(
    String(unpacked(tar(names.map((n) => file(n, "")))).length),
    String(MAX_ENTRIES),
    "as many entries as the limit",
  );
  names.push("past");
  refusedWith(
    tar(names.map((n) => file(n, ""))),
    `more than ${MAX_ENTRIES} entries`,
    "one entry past the limit",
  );
});
