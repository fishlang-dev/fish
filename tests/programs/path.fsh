// case: path_forms
// expect: a/c b.txt .txt / :
// expect: /x/y
import path from "node:path";
import { basename } from "path/posix";
import * as posix from "node:path/posix";
function main() {
  console.log(path.join("a", "b", "..", "c"), basename("/d/b.txt"), posix.extname("b.txt"), path.sep, posix.delimiter);
  console.log(path.resolve("/x", "y"));
}
// case: path_global
// expect: /a/b/
function main() {
  console.log(path.normalize("/a//b/"));
}
// case: path_unknown_member
// error: 'std:path' has no export named 'globSync'
import path from "node:path";
function main() {
  console.log(path.globSync("*"));
}
// case: path_parse
// expect: ||||||
// expect: |/|/||||
// expect: |||a||a|
// expect: |||.bashrc||.bashrc|
// expect: |||a||a|
// expect: |/|/|a||a|
// expect: |||a.b.c|.c|a.b|
// expect: |/|/a|b||b|
// expect: |/|/home/u|file.txt|.txt|file|
// expect: |/|/a|.b.|.|.b|
// expect: ||a/|b.c|.c|b|
// expect: ||a|..||..|
// expect: |/|/|.||.|
import { parse } from "node:path";
function main() {
  for (const p of ["", "/", "a", ".bashrc", "a/", "//a", "a.b.c", "/a/b/", "/home/u/file.txt", "/a/.b.", "a//b.c//", "a/..", "/."]) {
    const r = parse(p);
    console.log(`|${r.root}|${r.dir}|${r.base}|${r.ext}|${r.name}|`);
  }
}
// case: path_format
// expect: /home/f.txt /f.txt /x/f.t f.t d/f.e
// expect: [] //a / a/b n n. //
// expect: /home/u/file.txt a.b.c
import path from "node:path";
function main() {
  console.log(path.format({ root: "/", dir: "/home", base: "f.txt" }), path.format({ root: "/", base: "f.txt" }), path.format({ root: "/x/", name: "f", ext: ".t" }), path.format({ name: "f", ext: "t" }), path.format({ dir: "d", name: "f", ext: "e" }));
  console.log(`[${path.format({})}]`, path.format({ dir: "/", base: "a" }), path.format({ root: "/", dir: "/" }), path.format({ dir: "a", base: "b", name: "n", ext: ".e" }), path.format({ name: "n", ext: "" }), path.format({ name: "n", ext: "." }), path.format({ dir: "/", root: "/r" }));
  console.log(path.format(path.parse("/home/u/file.txt")), path.format(path.parse("a.b.c")));
}
// case: path_is_absolute
// expect: false true false true
import { isAbsolute } from "node:path";
function main() {
  console.log(isAbsolute(""), isAbsolute("/a"), isAbsolute("a/b"), isAbsolute("//"));
}
// case: path_matches_glob
// expect: true true false false true true false true false true false true true false true true true true true true true true true true true true true false false false true true false true false true false true true false true true true false true true true true true
// matchesGlob reads a glob as Node's does, with no filesystem: '*' and '?' within a name, '**'
// across names, classes and braces, and no wildcard matching a name that starts with a dot.
import { matchesGlob } from "node:path";
function main() {
  const cases: [string, string][] = [["a/b/c.js", "**/*.js"], ["c.js", "**/*.js"], ["a/.b/c.js", "**/*.js"], [".c.js", "*.js"], [".c.js", ".*.js"], ["a/b", "a/*"], ["a/b/c", "a/*"], ["a/b/c", "a/**"], ["a", "a/**"], ["abc", "a?c"], ["ac", "a?c"], ["a.js", "*.{js,ts}"], ["a.ts", "*.{js,ts}"], ["a.md", "*.{js,ts}"], ["src/x/y.ts", "src/**/*.{js,{ts,tsx}}"], ["b", "[abc]"], ["d", "[!abc]"], ["d", "[^abc]"], ["m", "[a-z]"], ["]", "[]]"], ["[", "["], ["a/b", "a\\b"], ["x.", "x.*"], ["a/b/c/d.txt", "a/**/d.txt"], ["a/d.txt", "a/**/d.txt"], ["", ""], ["a", "*"], [".", "*"], ["..", "*"], ["a/./b", "a/*/b"], ["abc", "*b*"], ["a{b", "a{b"], ["ab", "a{b}"], ["a.js", "{a,b}.js"], ["c.js", "{a,b}.js"], ["foo/bar", "foo/bar"], ["foo/bar", "foo/baz"], ["a/", "a/**"], ["a/b/", "a/**"], ["a/.x", "a/**"], ["a//b", "a/**/b"], ["x/y", "**"], ["", "**"], [".x", "**"], ["a/b/c", "**/c"], ["ab", "[a-]b"], ["-b", "[a-]b"], ["a.b", "a[.]b"], ["Ab", "[A-Z]b"]];
  let out: string[] = [];
  for (const [path, glob] of cases) out.push(String(matchesGlob(path, glob)));
  console.log(out.join(" "));
}
// case: path_posix_member
// expect: a/c b.txt / :
// expect: /x/y
import path from "node:path";
function main() {
  console.log(
    path.posix.join("a", "b", "..", "c"),
    path.posix.basename("/d/b.txt"),
    path.posix.sep,
    path.posix.delimiter,
  );
  console.log(path.posix.resolve("/x", "y"));
}
// case: path_posix_named
// expect: a/b .txt
import { posix } from "node:path";
import { posix as p } from "path";
function main() {
  console.log(posix.join("a", "b"), p.extname("c.txt"));
}
// case: path_posix_global
// expect: /a/b
function main() {
  console.log(path.posix.normalize("/a//b"));
}
// case: path_win32
// expect: C:\a\c\d.txt \ ;
// expect: \\server\share\y C:\a b
// expect: C:\b ..\..\impl\bbb
// expect: \\srv\share\ \\srv\share\dir f.tar.gz .gz f.tar C:\x\y
// expect: true false \\?\C:\x
// path.win32 reads Windows paths on any OS: either separator, drive letters and UNC roots.
import path from "node:path";
import { win32 } from "node:path";
function main() {
  console.log(win32.join("C:\\a", "b/../c", "d.txt"), path.win32.sep, path.win32.delimiter);
  console.log(path.win32.normalize("//server/share/x/../y"), win32.dirname("C:\\a\\b"), win32.basename("C:\\a\\b.txt", ".txt"));
  console.log(win32.resolve("C:\\a", "..\\b"), win32.relative("C:\\orandea\\test\\aaa", "C:\\orandea\\impl\\bbb"));
  const p = win32.parse("\\\\srv\\share\\dir\\f.tar.gz");
  console.log(p.root, p.dir, p.base, p.ext, p.name, win32.format({ dir: "C:\\x", base: "y" }));
  console.log(win32.isAbsolute("C:/x"), win32.isAbsolute("C:x"), win32.toNamespacedPath("C:\\x"));
}
