// `fishc ownership-diff`: what changed in a program's ownership between two revisions, read from
// each revision's check. Only three things are reported, so an ordinary edit says nothing: a
// parameter's or `this`'s borrow mode changed (written or inferred), `.clone()` calls added, and a
// place a function now moves where it only lent it before. Functions are matched by file and
// name, places by their text, never by offsets, so code that only moved around stays quiet.
import { bodyOf, statementsOf } from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import type { BorrowEvent } from "./diag.fsh";
import type { Kept } from "./incremental.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import type { Stmt } from "./parser.fsh";
import { textAt, writtenAt, type SourceFile } from "./program.fsh";

// One named function as a revision has it: each parameter's mode ("Ref", "Mut" or "owned") by
// name, `this` included, how many `.clone()` calls its body makes, and the places it moves and lends.
export type Owned = {
  file: string;
  name: string;
  start: usize;
  end: usize;
  modes: Map<string, string>;
  clones: usize;
  moved: Set<string>;
  lent: Set<string>;
};

export type ModeChange = { name: string; was: string; now: string };
export type Change = {
  file: string;
  name: string;
  modes: ModeChange[];
  clones?: { was: usize; now: usize };
  moved: string[];
};

function clonesIn(n: AnyNode): usize {
  let count: usize = 0;
  if (n.of === "expr") {
    const e = n.node;
    if (
      e.kind === "call" &&
      e.args.length === 0 &&
      e.callee.kind === "member" &&
      e.callee.name === "clone"
    )
      count++;
  }
  forEachChild(n, (c) => {
    count += clonesIn(c);
  });
  return count;
}

function clonesOf(body: Ref<Stmt[]>): usize {
  let count: usize = 0;
  for (const s of body) count += clonesIn({ of: "stmt", node: s });
  return count;
}

// The function of `found` an offset is in: the innermost, the one starting last around it.
function holding(found: Ref<Owned[]>, at: usize): usize | undefined {
  let best: usize | undefined = undefined;
  for (let i: usize = 0; i < found.length; i++) {
    const f: Ref<Owned> = found[i]!;
    if (
      at >= f.start &&
      at < f.end &&
      (best === undefined || f.start > found[best!]!.start)
    )
      best = i;
  }
  return best;
}

// Each named function of the program's own files a check compiled, keyed by file and name. A
// generic function's instances share their body's entry, and a closure's moves are its function's.
export function ownershipOf(kept: Ref<Kept>): Map<string, Owned> {
  const tables: Ref<Tables> = kept.checked.tables;
  const files: Ref<SourceFile[]> = tables.files;
  let found: Owned[] = [];
  let byKey = new Set<string>();
  for (const id of kept.checked.instances) {
    const instance = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, instance);
    if (body.closure !== undefined || body.foreign === true) continue;
    const start = writtenAt(files, body.start);
    const at = files.findLast((f) => start >= f.base);
    if (at === undefined || at.std) continue;
    const name = instance.symbol.replace(/#\d+$/, "");
    const key = `${at.file}:${name}`;
    if (byKey.has(key)) continue;
    let modes = new Map<string, string>();
    if (body.self !== undefined && !body.self!.constructor)
      modes.set(
        "this",
        body.self!.owned === true
          ? "owned"
          : body.self!.mutable
            ? "Mut"
            : "Ref",
      );
    for (const p of body.params) {
      if (p.pattern.kind !== "ident") continue;
      const local = instance.locals.get(p);
      if (local === undefined) continue;
      const r = tables.typing.recOf(tables.arenas.localOf(local!).type);
      if (r === undefined) continue;
      modes.set(
        p.pattern.name,
        r.kind === "ref" ? (r.mutable ? "Mut" : "Ref") : "owned",
      );
    }
    byKey.add(key);
    found.push({
      file: at.file,
      name,
      start: body.start,
      end: body.end,
      modes,
      clones: clonesOf(statementsOf(tables.arenas, instance)),
      moved: new Set<string>(),
      lent: new Set<string>(),
    });
  }
  const logged: Ref<BorrowEvent[] | undefined> = tables.session.borrows;
  if (logged !== undefined) {
    for (const e of logged) {
      const i = holding(found, e.start);
      const place = textAt(files, e);
      if (i === undefined || place === "") continue;
      if (e.kind === "move") found[i!]!.moved.add(place);
      else found[i!]!.lent.add(place);
    }
  }
  let out = new Map<string, Owned>();
  while (found.length > 0) {
    const f = found.pop()!;
    out.set(`${f.file}:${f.name}`, f);
  }
  return out;
}

// What changed from `base` to `head` in the functions both have, by file and then name.
export function ownershipChanges(
  base: Ref<Map<string, Owned>>,
  head: Ref<Map<string, Owned>>,
): Change[] {
  let out: Change[] = [];
  for (const [key, now] of head) {
    const was = base.get(key);
    if (was === undefined) continue;
    let change: Change = {
      file: now.file,
      name: now.name,
      modes: [],
      moved: [],
    };
    for (const [param, mode] of now.modes) {
      const before = was!.modes.get(param);
      if (before !== undefined && before !== mode)
        change.modes.push({ name: param, was: before!, now: mode });
    }
    if (now.clones > was!.clones)
      change.clones = { was: was!.clones, now: now.clones };
    for (const place of now.moved)
      if (!was!.moved.has(place) && was!.lent.has(place))
        change.moved.push(place);
    change.moved.sort();
    if (
      change.modes.length > 0 ||
      change.clones !== undefined ||
      change.moved.length > 0
    )
      out.push(change);
  }
  out.sort((a, b) =>
    a.file !== b.file
      ? a.file < b.file
        ? -1
        : 1
      : a.name < b.name
        ? -1
        : a.name > b.name
          ? 1
          : 0,
  );
  return out;
}

function shownMode(mode: string): string {
  return mode === "owned" ? "owned" : `a ${mode}`;
}

// The changes as lines: each function after its file and name, then what changed in it.
export function changesText(
  changes: Ref<Change[]>,
  base: string,
  head: string,
): string {
  if (changes.length === 0)
    return `no ownership changes from ${base} to ${head}`;
  let out = [`ownership changes from ${base} to ${head}:`];
  for (const c of changes) {
    out.push(`${c.file}: ${c.name}`);
    for (const m of c.modes)
      out.push(
        `  ${m.name === "this" ? "'this'" : `parameter '${m.name}'`} is now ${shownMode(m.now)}, was ${shownMode(m.was)}`,
      );
    if (c.clones !== undefined) {
      const added = c.clones!.now - c.clones!.was;
      out.push(
        `  ${added} clone${added === 1 ? "" : "s"} added, ${c.clones!.now} now`,
      );
    }
    for (const p of c.moved)
      out.push(`  '${p}' is now moved where it was lent`);
  }
  return out.join("\n");
}

// The changes as versioned JSON for tools.
export function changesJson(
  changes: Ref<Change[]>,
  base: string,
  head: string,
): string {
  const shown = changes.map((c) => {
    const modes = c.modes.map(
      (m) =>
        `{"name":${JSON.stringify(m.name)},"was":"${m.was}","now":"${m.now}"}`,
    );
    const clones =
      c.clones === undefined
        ? ""
        : `,"clones":{"was":${c.clones!.was},"now":${c.clones!.now}}`;
    return `{"file":${JSON.stringify(c.file)},"function":${JSON.stringify(c.name)},"modes":[${modes.join(",")}]${clones},"moved":[${c.moved.map((p) => JSON.stringify(p)).join(",")}]}`;
  });
  return `{"version":1,"base":${JSON.stringify(base)},"head":${JSON.stringify(head)},"changes":[${shown.join(",")}]}`;
}
