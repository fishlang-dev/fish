// Unit tests for Bun.Glob: pattern matching, async scan, sync scanSync, options, symlink
// cycle protection, broken symlinks, and fs capability registration.
import { mkdirSync, symlinkSync, writeFileSync } from "std:fs";
import { join, resolve } from "std:path";
import { Glob } from "../../src/std/modules/bun-glob.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { removed, same, scratch } from "./support.fsh";

async function run(body: () => Promise<void> throws IoError): Promise<void> {
  try {
    await body();
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  }
}

function runSync(body: () => void throws IoError): void {
  try {
    body();
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  }
}

function setupTree(dir: string): void throws IoError {
  mkdirSync(join(dir, "sub", "deep"), { recursive: true });
  mkdirSync(join(dir, ".hidden"), { recursive: true });
  writeFileSync(join(dir, "a.ts"), "export const a = 1;\n");
  writeFileSync(join(dir, "b.js"), "export const b = 2;\n");
  writeFileSync(join(dir, ".dot.ts"), "export const dot = 3;\n");
  writeFileSync(join(dir, "sub", "c.ts"), "export const c = 4;\n");
  writeFileSync(join(dir, "sub", "deep", "d.ts"), "export const d = 5;\n");
  writeFileSync(join(dir, ".hidden", "e.ts"), "export const e = 6;\n");
  symlinkSync(join(dir, "sub"), join(dir, "link-sub"));
  symlinkSync(join(dir, "a.ts"), join(dir, "link-a.ts"));
  symlinkSync(join(dir, "does-not-exist"), join(dir, "broken.ts"));
  symlinkSync(dir, join(dir, "sub", "loop"));
}

test("Glob.match handles wildcards, recursive globs, classes, braces, and non-matches", () => {
  const star = new Glob("*.ts");
  assert(star.match("foo.ts"), "* matches single-segment filename");
  assert(!star.match("a/foo.ts"), "* does not cross slash");
  assert(!star.match("foo.js"), "* rejects non-matching extension");
  assert(!star.match(""), "* rejects empty string for *.ts");
  assert(star.match(".hidden.ts"), "Glob.match matches dotfiles");

  const deep = new Glob("**/*.ts");
  assert(deep.match("foo.ts"), "** matches zero directories");
  assert(deep.match("a/foo.ts"), "** matches one directory");
  assert(deep.match("a/b/c/foo.ts"), "** matches nested directories");
  assert(deep.match(".hidden/foo.ts"), "** matches dot-prefixed directory");
  assert(!deep.match("a/b/foo.js"), "** rejects wrong extension");

  const q = new Glob("file?.ts");
  assert(q.match("file1.ts"), "? matches single char");
  assert(q.match("fileA.ts"), "? matches letter");
  assert(!q.match("file.ts"), "? requires one char");
  assert(!q.match("file12.ts"), "? does not match two chars");

  const cls = new Glob("item[abc].ts");
  assert(cls.match("itema.ts"), "[abc] matches a");
  assert(cls.match("itemb.ts"), "[abc] matches b");
  assert(cls.match("itemc.ts"), "[abc] matches c");
  assert(!cls.match("itemd.ts"), "[abc] rejects d");

  const neg = new Glob("item[!abc].ts");
  assert(neg.match("itemd.ts"), "[!abc] matches d");
  assert(!neg.match("itema.ts"), "[!abc] rejects a");

  const range = new Glob("v[0-9].txt");
  assert(range.match("v5.txt"), "[0-9] matches digit");
  assert(!range.match("vx.txt"), "[0-9] rejects letter");

  const braces = new Glob("src/**/*.{ts,tsx}");
  assert(braces.match("src/index.ts"), "{ts,tsx} matches ts");
  assert(braces.match("src/ui/Button.tsx"), "{ts,tsx} matches nested tsx");
  assert(!braces.match("src/ui/Button.js"), "{ts,tsx} rejects js");
  assert(!braces.match("lib/index.ts"), "prefix mismatch rejected");

  const nestedBraces = new Glob("{a,{b,c}}.txt");
  assert(nestedBraces.match("a.txt"), "nested braces match a");
  assert(nestedBraces.match("b.txt"), "nested braces match b");
  assert(nestedBraces.match("c.txt"), "nested braces match c");
  assert(!nestedBraces.match("d.txt"), "nested braces reject d");
});

test("Glob.scan and Glob.scanSync yield relative matches with cwd object or string", async () => {
  await run(async () => {
    const dir = scratch("fish-bun-glob-");
    setupTree(dir);

    const g = new Glob("**/*.ts");
    let asyncFound: string[] = [];
    for await (const f of g.scan({ cwd: dir })) {
      asyncFound.push(f);
    }
    asyncFound.sort();
    same(
      asyncFound.join(","),
      "a.ts,sub/c.ts,sub/deep/d.ts",
      "scan default skips dotfiles and symlinks",
    );

    let asyncStrFound: string[] = [];
    for await (const f of g.scan(dir)) {
      asyncStrFound.push(f);
    }
    asyncStrFound.sort();
    same(
      asyncStrFound.join(","),
      "a.ts,sub/c.ts,sub/deep/d.ts",
      "scan accepts string cwd shorthand",
    );

    let syncFound: string[] = [];
    for (const f of g.scanSync({ cwd: dir })) {
      syncFound.push(f);
    }
    syncFound.sort();
    same(
      syncFound.join(","),
      "a.ts,sub/c.ts,sub/deep/d.ts",
      "scanSync matches scan output",
    );

    let syncStrFound: string[] = [];
    for (const f of g.scanSync(dir)) {
      syncStrFound.push(f);
    }
    syncStrFound.sort();
    same(
      syncStrFound.join(","),
      "a.ts,sub/c.ts,sub/deep/d.ts",
      "scanSync accepts string cwd shorthand",
    );

    removed(dir);
  });
});

test("Glob.scan and Glob.scanSync respect dot, onlyFiles, and absolute options", async () => {
  await run(async () => {
    const dir = scratch("fish-bun-glob-opts-");
    setupTree(dir);

    // dot: true includes dotfiles and files inside dot-directories
    const g = new Glob("**/*.ts");
    let withDot: string[] = [];
    for await (const f of g.scan({ cwd: dir, dot: true })) {
      withDot.push(f);
    }
    withDot.sort();
    same(
      withDot.join(","),
      ".dot.ts,.hidden/e.ts,a.ts,sub/c.ts,sub/deep/d.ts",
      "dot: true includes dotfiles and dot-directories",
    );

    let syncWithDot: string[] = [];
    for (const f of g.scanSync({ cwd: dir, dot: true })) {
      syncWithDot.push(f);
    }
    syncWithDot.sort();
    same(
      syncWithDot.join(","),
      ".dot.ts,.hidden/e.ts,a.ts,sub/c.ts,sub/deep/d.ts",
      "scanSync dot: true matches async",
    );

    // Explicit dot in pattern matches even when dot: false
    const hiddenGlob = new Glob(".hidden/*.ts");
    let explicitDot: string[] = [];
    for await (const f of hiddenGlob.scan({ cwd: dir })) {
      explicitDot.push(f);
    }
    same(explicitDot.join(","), ".hidden/e.ts", "explicit dot pattern matches with dot: false");

    // onlyFiles: true vs onlyFiles: false
    const top = new Glob("*");
    let filesOnly: string[] = [];
    for await (const f of top.scan({ cwd: dir, onlyFiles: true })) {
      filesOnly.push(f);
    }
    filesOnly.sort();
    same(filesOnly.join(","), "a.ts,b.js", "onlyFiles: true skips directories and symlinks");

    let allEntries: string[] = [];
    for await (const f of top.scan({ cwd: dir, onlyFiles: false })) {
      allEntries.push(f);
    }
    allEntries.sort();
    same(
      allEntries.join(","),
      "a.ts,b.js,broken.ts,link-a.ts,link-sub,sub",
      "onlyFiles: false includes directories and symlinks",
    );

    // absolute: true
    const topTs = new Glob("*.ts");
    let absFound: string[] = [];
    for await (const f of topTs.scan({ cwd: dir, absolute: true })) {
      absFound.push(f);
    }
    same(
      absFound.join(","),
      resolve(dir, "a.ts"),
      "absolute: true resolves paths against cwd",
    );

    removed(dir);
  });
});

test("Glob.scan and Glob.scanSync follow symlinks safely and handle broken symlinks", async () => {
  await run(async () => {
    const dir = scratch("fish-bun-glob-sym-");
    setupTree(dir);

    // Add a mutual directory symlink cycle: dirA/toB -> dirB and dirB/toA -> dirA
    mkdirSync(join(dir, "dirA"), { recursive: true });
    mkdirSync(join(dir, "dirB"), { recursive: true });
    writeFileSync(join(dir, "dirA", "x.ts"), "");
    writeFileSync(join(dir, "dirB", "y.ts"), "");
    symlinkSync(join(dir, "dirB"), join(dir, "dirA", "toB"));
    symlinkSync(join(dir, "dirA"), join(dir, "dirB", "toA"));

    const g = new Glob("**/*.ts");
    let followed: string[] = [];
    for await (const f of g.scan({ cwd: dir, followSymlinks: true })) {
      followed.push(f);
    }
    assert(followed.includes("a.ts"), "includes regular file");
    assert(followed.includes("link-a.ts"), "includes symlinked file");
    assert(followed.includes("link-sub/c.ts"), "descends into symlinked directory");
    assert(followed.includes("link-sub/deep/d.ts"), "descends recursively through symlinked directory");
    assert(followed.includes("sub/c.ts"), "includes real directory files");
    assert(followed.includes("dirA/x.ts"), "includes dirA/x.ts");
    assert(followed.includes("dirB/y.ts"), "includes dirB/y.ts");
    assert(!followed.includes("broken.ts"), "skips broken symlink when throwErrorOnBrokenSymlink is false");

    let syncFollowed: string[] = [];
    for (const f of g.scanSync({ cwd: dir, followSymlinks: true })) {
      syncFollowed.push(f);
    }
    syncFollowed.sort();
    followed.sort();
    same(syncFollowed.join(","), followed.join(","), "scanSync followSymlinks matches async");

    // throwErrorOnBrokenSymlink: true throws IoError in async scan
    let asyncThrew = false;
    try {
      for await (const _f of g.scan({
        cwd: dir,
        followSymlinks: true,
        throwErrorOnBrokenSymlink: true,
      })) {
      }
    } catch (_e) {
      asyncThrew = true;
    }
    assert(asyncThrew, "scan throws IoError on broken symlink when throwErrorOnBrokenSymlink is true");

    // throwErrorOnBrokenSymlink: true throws IoError in sync scanSync
    let syncThrew = false;
    try {
      for (const _f of g.scanSync({
        cwd: dir,
        followSymlinks: true,
        throwErrorOnBrokenSymlink: true,
      })) {
      }
    } catch (_e) {
      syncThrew = true;
    }
    assert(syncThrew, "scanSync throws IoError on broken symlink when throwErrorOnBrokenSymlink is true");

    removed(dir);
  });
});

test("Glob is registered with fs capability in capabilities.fsh", () => {
  runSync(() => {
    const needs = moduleNeeds("Bun", "Glob");
    assert(needs !== undefined, "Bun.Glob is listed in capabilities");
    same(needs!.join(" "), "fs", "Bun.Glob requires fs capability");
  });
});
