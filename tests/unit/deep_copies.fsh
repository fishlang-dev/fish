// Hidden deep-copy warning (W0025), `fishc fix`, and LSP quick fixes.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { fixProgram } from "../../src/fix.fsh";
import { diagnose } from "../../src/lsp.fsh";
import { analyze } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, scratch } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function warningCodes(src: string): string[] {
  const dir = scratch("fish-deepcopy-");
  try {
    const file = join(dir, "app.fsh");
    write(file, src);
    const { checked } = analyze(cachedSession(), src, file);
    return checked.warnings.map((w) => w.code);
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
    return [];
  } finally {
    removed(dir);
  }
}

test(
  "W0025 warns on implicit deep copies read through a returned Ref",
  () => {
    const codes = warningCodes(`type Bag = { items: i64[] };
class View {
  arenas: i64[];
  constructor(arenas: i64[]) { this.arenas = arenas; }
}
class Holder {
  v: View;
  constructor(v: View) { this.v = v; }
  view(this: Ref<this>): Ref<View> { return this.v; }
  read(this: Ref<this>): i64 {
    const arenas = this.view().arenas;
    return arenas.length as i64;
  }
}
function bagView(r: Ref<Bag>): Ref<Bag> { return r; }
function fromRef(r: Ref<Bag>): i64 {
  const items = bagView(r).items;
  return items.length as i64;
}
function fromLet(r: Ref<Bag>): i64 {
  let copy = bagView(r).items;
  return copy.length as i64;
}
function main() {
  const h = new Holder(new View([1, 2]));
  const b: Bag = { items: [1, 2, 3] };
  console.log(h.read(), fromRef(b), fromLet(b));
}
`);
    const deep = codes.filter((c) => c === "W0025");
    assert(
      deep.length === 3,
      `expected 3 W0025 warnings, got ${deep.length}: ${codes.join(",")}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "W0025 is quiet on Copy types, small plain structs, Ref<T>, .clone(), and allow marks",
  () => {
    const codes = warningCodes(`type Small = { x: i64; y: i64 };
type Bag = { items: i64[]; count: i64; ok: boolean; small: Small };

function bagView(r: Ref<Bag>): Ref<Bag> { return r; }

function quiet(r: Ref<Bag>): i64 {
  const count = bagView(r).count;
  const ok = bagView(r).ok;
  const small = bagView(r).small;
  const borrowed: Ref<i64[]> = bagView(r).items;
  const cloned = bagView(r).items.clone();
  // fish-ignore-next-line deep-copy
  const ignored = bagView(r).items;
  return (borrowed.length as i64) + (cloned.length as i64) + (ignored.length as i64) + count + small.x + (ok ? 1 : 0);
}

@allow("deep-copy")
function allowed(r: Ref<Bag>): i64 {
  const items = bagView(r).items;
  return items.length as i64;
}

function main() {
  const b: Bag = { items: [1, 2], count: 3, ok: true, small: { x: 1, y: 2 } };
  console.log(quiet(b), allowed(b));
}
`);
    assert(
      !codes.includes("W0025"),
      `expected no W0025 warnings, got: ${codes.join(",")}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "W0025 warns on large plain-data struct over the byte threshold",
  () => {
    const codes = warningCodes(`type Big = {
  a: i64; b: i64; c: i64; d: i64; e: i64;
  f: i64; g: i64; h: i64; i: i64;
};
type Wrap = { big: Big };
function wrapView(w: Ref<Wrap>): Ref<Wrap> { return w; }
function readBig(w: Ref<Wrap>): i64 {
  const copy = wrapView(w).big;
  return copy.a + copy.i;
}
function main() {
  const w: Wrap = { big: { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9 } };
  console.log(readBig(w));
}
`);
    assert(
      codes.includes("W0025"),
      `expected W0025 for >64-byte struct copy, got: ${codes.join(",")}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "fixProgram rewrites implicit deep copy to Ref<T> and leaves mutated copy intact",
  () => {
    const dir = scratch("fish-deepcopy-fix-");
    try {
      const file = join(dir, "app.fsh");
      const src = `type Bag = { items: i64[] };

function bagView(r: Ref<Bag>): Ref<Bag> { return r; }

function readLen(r: Ref<Bag>): i64 {
  const items = bagView(r).items;
  return items.length as i64;
}

function mutateCopy(r: Ref<Bag>): i64 {
  let copy = bagView(r).items;
  copy.push(9);
  return copy.length as i64;
}

function main() {
  const b: Bag = { items: [1, 2] };
  console.log(readLen(b), mutateCopy(b));
}
`;
      write(file, src);
      const report = fixProgram(file, undefined, dir);
      assert(
        report.remaining.length === 0,
        `expected 0 remaining errors, got ${report.remaining.length}`,
      );
      assert(
        report.applied.length === 1,
        `expected 1 applied fix, got ${report.applied.length}`,
      );
      const edited = report.edited.get(file) ?? "";
      assert(
        edited.includes("const items: Ref<i64[]> = bagView(r).items;"),
        `expected Ref<i64[]> rewrite, got:\n${edited}`,
      );
      assert(
        edited.includes("let copy = bagView(r).items;"),
        `mutated copy should not be rewritten to Ref, got:\n${edited}`,
      );
    } catch (e) {
      assert(false, `fixProgram threw: ${(e as { message: string }).message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "LSP diagnose attaches Ref<T> quick fix for W0025",
  () => {
    const dir = scratch("fish-deepcopy-lsp-");
    try {
      const file = join(dir, "app.fsh");
      const src = `type Bag = { items: i64[] };

function bagView(r: Ref<Bag>): Ref<Bag> { return r; }

function readLen(r: Ref<Bag>): i64 {
  const items = bagView(r).items;
  return items.length as i64;
}

function main() {
  const b: Bag = { items: [1, 2] };
  console.log(readLen(b));
}
`;
      write(file, src);
      let open = new Map<string, string>();
      open.set(file, src);
      const res = diagnose(cachedSession(), file, src, open, undefined);
      const d = res.diagnostics.find((x) => x.code === "W0025");
      assert(d !== undefined, "expected W0025 diagnostic from LSP diagnose");
      assert(
        d!.data !== undefined &&
          d!.data!.length > 0 &&
          d!.data![0]!.edits.length > 0,
        "expected quick fix data attached to W0025 diagnostic",
      );
      assert(
        d!.data![0]!.edits[0]!.newText === ": Ref<i64[]>",
        `expected ': Ref<i64[]>' edit, got '${d!.data![0]!.edits[0]!.newText}'`,
      );
    } catch (e) {
      assert(false, `diagnose threw: ${(e as { message: string }).message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "W0025 warns on moved or closure-captured bindings without attaching a Ref<T> LSP quick fix",
  () => {
    const dir = scratch("fish-deepcopy-moved-");
    try {
      const file = join(dir, "app.fsh");
      const src = `type Bag = { items: i64[] };

function bagView(r: Ref<Bag>): Ref<Bag> { return r; }

function takeOwned(xs: i64[]): i64[] {
  return xs;
}

function movedBinding(r: Ref<Bag>): i64 {
  const items = bagView(r).items;
  return takeOwned(items).length as i64;
}

function capturedBinding(r: Ref<Bag>): () => i64 {
  const items = bagView(r).items;
  return () => items.length as i64;
}

function shorthandBinding(r: Ref<Bag>): Bag {
  const items = bagView(r).items;
  return { items };
}

function main() {
  const b: Bag = { items: [1, 2] };
  const f = capturedBinding(b);
  const s = shorthandBinding(b);
  console.log(movedBinding(b), f(), s.items.length);
}
`;
      write(file, src);
      let open = new Map<string, string>();
      open.set(file, src);
      const res = diagnose(cachedSession(), file, src, open, undefined);
      const ds = res.diagnostics.filter((x) => x.code === "W0025");
      assert(
        ds.length === 3,
        `expected 3 W0025 diagnostics, got ${ds.length}`,
      );
      for (const d of ds) {
        const title =
          d.data !== undefined && d.data!.length > 0 ? d.data![0]!.title : "";
        assert(
          d.data === undefined,
          `expected no Ref<T> quick fix for moved/captured binding at line ${d.range.start.line + 1}, got '${title}'`,
        );
      }
    } catch (e) {
      assert(false, `diagnose threw: ${(e as { message: string }).message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);
