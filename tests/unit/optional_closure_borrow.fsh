// Borrowing a large table field through `Ref<T>` avoids deep-copying it in IR,
// while an unannotated binding triggers W0025.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { fishc, removed, scratch } from "./support.fsh";

function read(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    assert(false, `can't read ${path}: ${e.message}`);
    return "";
  }
}

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function functionBody(ir: string, needle: string): string {
  let capture = false;
  let body: string[] = [];
  for (const line of ir.split("\n")) {
    if (!capture && line.startsWith("define ") && line.includes(needle)) {
      capture = true;
      body.push(line);
      continue;
    }
    if (!capture) continue;
    body.push(line);
    if (line.startsWith("}")) return body.join("\n");
  }
  return "";
}

test("Ref<T> table binding borrows without cloning in IR and without W0025", () => {
  const dir = scratch("fish-opt-closure-borrow-");
  try {
    const file = join(dir, "borrowed.fsh");
    write(
      file,
      `class Table {
  entries: i64[];
  names: Map<string, i64>;
  constructor(entries: i64[]) {
    this.entries = entries;
    this.names = new Map();
  }
  count(this: Ref<this>): i64 {
    return this.entries.length as i64;
  }
}

type Tables = { table: Table };

interface Ctx {
  tables(this: Mut<this>): Mut<Tables>;
}

interface Host<C extends Ctx> {
  ctx: C;
}

class RealCtx implements Ctx {
  tb: Tables;
  constructor(tb: Tables) {
    this.tb = tb;
  }
  tables(this: Mut<this>): Mut<Tables> {
    return this.tb;
  }
}

class RealHost implements Host<RealCtx> {
  ctx: RealCtx;
  constructor(ctx: RealCtx) {
    this.ctx = ctx;
  }
}

function readTableBorrowed<C extends Ctx, H extends Host<C>>(
  host: Mut<H>,
  flag: boolean,
): i64 {
  const table: Ref<Table> = host.ctx.tables().table;
  const fn = flag ? (x: i64) => x + 1 : null;
  const base = table.count();
  return fn !== null ? fn(base) : base;
}

function main() {
  let h = new RealHost(new RealCtx({ table: new Table([1, 2, 3]) }));
  console.log(readTableBorrowed<RealCtx, RealHost>(h, true));
}
`,
    );
    const checked = fishc(dir, ["check", file]);
    assert(checked.code === 0, `check failed:\n${checked.err}`);
    assert(
      !checked.err.includes("W0025") && !checked.out.includes("W0025"),
      `unexpected W0025 on Ref<Table> binding:\n${checked.err}\n${checked.out}`,
    );

    const built = fishc(dir, ["build", file, "--emit-llvm"]);
    assert(built.code === 0, `build --emit-llvm failed:\n${built.err}`);
    const body = functionBody(built.out, "readTableBorrowed");
    assert(body.length > 0, "expected readTableBorrowed in emitted LLVM IR");
    assert(
      !body.includes("clone") && !body.includes("fish_array_clone"),
      `expected readTableBorrowed to borrow Table without cloning:\n${body}`,
    );
  } finally {
    removed(dir);
  }
});

test("unannotated table binding through Mut<Tables> warns with W0025", () => {
  const dir = scratch("fish-opt-closure-copy-");
  try {
    const file = join(dir, "copied.fsh");
    write(
      file,
      `class Table {
  entries: i64[];
  constructor(entries: i64[]) {
    this.entries = entries;
  }
  count(this: Ref<this>): i64 {
    return this.entries.length as i64;
  }
}

type Tables = { table: Table };

interface Ctx {
  tables(this: Mut<this>): Mut<Tables>;
}

interface Host<C extends Ctx> {
  ctx: C;
}

class RealCtx implements Ctx {
  tb: Tables;
  constructor(tb: Tables) {
    this.tb = tb;
  }
  tables(this: Mut<this>): Mut<Tables> {
    return this.tb;
  }
}

class RealHost implements Host<RealCtx> {
  ctx: RealCtx;
  constructor(ctx: RealCtx) {
    this.ctx = ctx;
  }
}

function readTableCopied<C extends Ctx, H extends Host<C>>(
  host: Mut<H>,
): i64 {
  const table = host.ctx.tables().table;
  return table.count();
}

function main() {
  let h = new RealHost(new RealCtx({ table: new Table([1, 2, 3]) }));
  console.log(readTableCopied<RealCtx, RealHost>(h));
}
`,
    );
    const checked = fishc(dir, ["check", file]);
    assert(checked.code === 0, `check failed:\n${checked.err}`);
    const combined = `${checked.out}\n${checked.err}`;
    assert(
      combined.includes("W0025") && combined.includes("deep-copies 'Table'"),
      `expected W0025 deep-copy warning for unannotated Table binding, got:\n${combined}`,
    );
  } finally {
    removed(dir);
  }
});

test("src/unions.fsh optionalClosure binds typing as Ref<Typing>", () => {
  const src = read("../../src/unions.fsh");
  const start = src.indexOf("function optionalClosure");
  assert(start >= 0, "optionalClosure not found in src/unions.fsh");
  const snippet = src.slice(start, start + 400);
  assert(
    snippet.includes("const typing: Ref<Typing> = host.ctx.tables().typing;"),
    `expected Ref<Typing> annotation in optionalClosure, got:\n${snippet}`,
  );
});
