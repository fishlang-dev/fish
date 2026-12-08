// `fishc lint`'s ownership rules over a native file: a clone nothing needs, a mutable borrow
// nothing changes through, and a loop over a clone of what it only reads. The move checker records
// where each may apply as it walks the file's bodies; a hit is kept only when the program still
// checks with its edit made.
import { resolve } from "node:path";
import { CompileError } from "./diag.fsh";
import { cachedSession } from "./mathlib.fsh";
import { Queries } from "./queries.fsh";
import type { CloneSite, OwnershipLint } from "./compilation.fsh";
import type { Edit, Hit } from "./migrate.fsh";

// The text a clone's edit removes, as the call is written.
const CLONE = /^\s*\??\.\s*clone\s*\(\s*\)$/;

// Every ownership rule's hit in the file at `path`, whose text is `src`, in `manifest`'s package
// when it has one: only `rules`' when given. Each carries the edit that fixes it, checked to leave
// a program that still checks. Throws the check's error when the file doesn't check as it is.
/** @throws {CompileError | Error | IoError} */
export function needless(path: string, manifest: string | undefined, src: string, rules: Ref<string[] | undefined>): Hit[] {
  const entry = resolve(path);
  let session = cachedSession();
  session.checkCache = false;
  session.ownership = { clones: new Map<usize, CloneSite>(), loops: new Map<usize, CloneSite>(), params: new Map<usize, usize>(), needed: new Set<usize>(), changed: new Set() };
  let looked: string[] = [];
  const kept = new Queries(entry, manifest, new Map<string, string>(), true).checked(session, looked, undefined);
  const lint: Ref<OwnershipLint | undefined> = kept.checked.tables.session.ownership;
  let found: Hit[] = [];
  if (lint === undefined) return found;
  const wanted = (rule: string): boolean => rules === undefined || rules.includes(rule);
  // Only this file's sites: the program's other files, and std, start past its text.
  for (const [start, site] of lint.clones) {
    if (lint.needed.has(start) || site.end > src.length || !CLONE.test(src.slice(site.cut as i64, site.end as i64)) || !wanted("O1")) continue;
    found.push({ rule: "O1", action: "auto", start, end: site.end, edits: [{ start: site.cut, end: site.end, text: "" }], message: `'${site.name}' isn't needed after this, or the copy is only read, so the clone is needless; use '${site.name}' itself, as 'fishc lint --fix' does` });
  }
  for (const [start, end] of lint.params) {
    if (lint.needed.has(start) || end > src.length || src.slice(start as i64, (start + 3) as i64) !== "Mut" || !wanted("O2")) continue;
    found.push({ rule: "O2", action: "auto", start, end, edits: [{ start, end: start + 3, text: "Ref" }], message: "nothing changes through this parameter, so it needn't be a mutable borrow; take it as a 'Ref', as 'fishc lint --fix' does" });
  }
  for (const [start, site] of lint.loops) {
    if (site.end > src.length || !CLONE.test(src.slice(site.cut as i64, site.end as i64)) || !wanted("O3")) continue;
    found.push({ rule: "O3", action: "auto", start, end: site.end, edits: [{ start: site.cut, end: site.end, text: "" }], message: `the loop only reads '${site.name}', so it needn't loop over a clone; loop over '${site.name}' itself, as 'fishc lint --fix' does` });
  }
  return confirmed(entry, manifest, src, found);
}

// `src` with every hit's edits made.
export function withEdits(src: string, hits: Ref<Hit[]>): string {
  let edits: Edit[] = [];
  for (const h of hits) if (h.edits !== undefined) for (const e of h.edits) edits.push({ start: e.start, end: e.end, text: e.text });
  edits.sort((a, b) => (a.start > b.start ? -1 : a.start < b.start ? 1 : 0));
  let text = src;
  for (const e of edits) text = text.slice(0, e.start as i64) + e.text + text.slice(e.end as i64);
  return text;
}

// The hits whose edits leave a program that checks: all of them when they do together, else each
// that does alone.
/** @throws {Error | IoError} */
function confirmed(entry: string, manifest: string | undefined, src: string, hits: Hit[]): Hit[] {
  if (hits.length === 0 || checks(entry, manifest, withEdits(src, hits))) return hits;
  // ponytail: one more check per hit once any fails; split the hits in halves if files with many
  // false candidates make this slow.
  let passing = new Set<usize>();
  for (let i: usize = 0; i < hits.length; i++) if (checks(entry, manifest, withEdits(src, hits.slice(i as i64, (i + 1) as i64)))) passing.add(i);
  return hits.filter((_h, i) => passing.has(i as usize));
}

// Whether the program at `entry` checks with `text` in place of that file's.
/** @throws {Error | IoError} */
function checks(entry: string, manifest: string | undefined, text: string): boolean {
  let open = new Map<string, string>();
  open.set(entry, text);
  let session = cachedSession();
  session.checkCache = false;
  let looked: string[] = [];
  try {
    new Queries(entry, manifest, open, true).checked(session, looked, undefined);
    return true;
  } catch (e) {
    if (e instanceof CompileError) return false;
    throw e;
  }
}
