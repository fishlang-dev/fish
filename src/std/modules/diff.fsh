// Line-based diffing, imported as std:diff: structured line edits, grouped hunks and unified
// diffs, bounded in time and memory on large inputs.

export type DiffKind = "equal" | "add" | "remove";

export type DiffLine = {
  kind: DiffKind;
  line: string;
  oldLine?: i64;
  newLine?: i64;
  noNewline?: boolean;
};

export type DiffOp = DiffLine;

export type DiffHunk = {
  oldStart: i64;
  oldCount: i64;
  newStart: i64;
  newCount: i64;
  lines: DiffLine[];
};

export type UnifiedDiffOptions = {
  fromLabel?: string;
  toLabel?: string;
  context?: i64;
};

type RawEdit = { kind: DiffKind; raw: string };

// Bounds for Myers' shortest-edit search. Past either limit, the trimmed differing middle falls
// back to a linear remove-then-add hunk so large inputs stay bounded in time and memory.
const MAX_D: i64 = 1000;
const MAX_STEPS: i64 = 2_000_000;

// Splits `text` into raw lines, keeping each trailing "\n" so a missing final newline differs
// from a present one.
function splitRawLines(text: string): string[] {
  let out: string[] = [];
  let at: usize = 0;
  while (at < text.length) {
    const end = text.indexOf("\n", at as i64);
    const next = end < 0 ? text.length : (end as usize) + 1;
    out.push(text.slice(at as i64, next as i64));
    at = next;
  }
  return out;
}

function linearEdits(
  a: Ref<string[]>,
  b: Ref<string[]>,
  head: usize,
  tail: usize,
): RawEdit[] {
  let out: RawEdit[] = [];
  for (let i: usize = 0; i < head; i++)
    out.push({ kind: "equal", raw: a[i]! });
  for (let i = head; i < a.length - tail; i++)
    out.push({ kind: "remove", raw: a[i]! });
  for (let i = head; i < b.length - tail; i++)
    out.push({ kind: "add", raw: b[i]! });
  for (let i = a.length - tail; i < a.length; i++)
    out.push({ kind: "equal", raw: a[i]! });
  return out;
}

// Shortest line-by-line edit script from `a` to `b` via Myers' O(ND) algorithm on the middle
// remaining after trimming common prefix and suffix lines.
function rawEdits(a: Ref<string[]>, b: Ref<string[]>): RawEdit[] {
  let head: usize = 0;
  while (head < a.length && head < b.length && a[head]! === b[head]!) head++;
  let tail: usize = 0;
  while (
    tail < a.length - head &&
    tail < b.length - head &&
    a[a.length - 1 - tail]! === b[b.length - 1 - tail]!
  )
    tail++;
  const n = (a.length - head - tail) as i64;
  const m = (b.length - head - tail) as i64;
  if (n === 0 || m === 0) return linearEdits(a, b, head, tail);

  const maxD = n + m < MAX_D ? n + m : MAX_D;
  const off = maxD + 1;
  let v: i64[] = [];
  for (let i: i64 = 0; i < 2 * off + 1; i++) v.push(0);
  let trace: i64[][] = [];
  let done = false;
  let steps: i64 = 0;

  for (let d: i64 = 0; d <= maxD && !done; d++) {
    trace.push(v.slice(off - d, off + d + 1));
    for (let k = -d; k <= d; k += 2) {
      steps++;
      const down =
        k === -d ||
        (k !== d && v[(off + k - 1) as usize]! < v[(off + k + 1) as usize]!);
      let x = down
        ? v[(off + k + 1) as usize]!
        : v[(off + k - 1) as usize]! + 1;
      let y = x - k;
      while (
        x < n &&
        y < m &&
        a[head + (x as usize)]! === b[head + (y as usize)]!
      ) {
        x++;
        y++;
        steps++;
      }
      v[(off + k) as usize] = x;
      if (x >= n && y >= m) {
        done = true;
        break;
      }
      if (steps > MAX_STEPS) break;
    }
    if (steps > MAX_STEPS) break;
  }

  if (!done) return linearEdits(a, b, head, tail);

  let mid: RawEdit[] = [];
  let x = n;
  let y = m;
  for (let d = (trace.length as i64) - 1; d > 0; d--) {
    const before = trace.pop()!;
    const k = x - y;
    const from =
      k === -d ||
      (k !== d && before[(k - 1 + d) as usize]! < before[(k + 1 + d) as usize]!)
        ? k + 1
        : k - 1;
    const fromX = before[(from + d) as usize]!;
    while (x > fromX && x - k > fromX - from) {
      x--;
      y--;
      mid.push({ kind: "equal", raw: a[head + (x as usize)]! });
    }
    if (x === fromX) {
      y--;
      mid.push({ kind: "add", raw: b[head + (y as usize)]! });
    } else {
      x--;
      mid.push({ kind: "remove", raw: a[head + (x as usize)]! });
    }
  }
  while (x > 0) {
    x--;
    mid.push({ kind: "equal", raw: a[head + (x as usize)]! });
  }
  mid.reverse();

  let out: RawEdit[] = [];
  for (let i: usize = 0; i < head; i++)
    out.push({ kind: "equal", raw: a[i]! });
  for (let i: usize = 0; i < mid.length; i++) out.push(mid[i]!.clone());
  for (let i = a.length - tail; i < a.length; i++)
    out.push({ kind: "equal", raw: a[i]! });
  return out;
}

function makeLine(
  kind: DiffKind,
  raw: string,
  oldLine: i64 | undefined,
  newLine: i64 | undefined,
): DiffLine {
  const hasNl = raw.endsWith("\n");
  const line = hasNl ? raw.slice(0, (raw.length as i64) - 1) : raw;
  let out: DiffLine = { kind, line };
  if (oldLine !== undefined) out.oldLine = oldLine;
  if (newLine !== undefined) out.newLine = newLine;
  if (!hasNl) out.noNewline = true;
  return out;
}

// Line-by-line diff from `before` to `after`, with 1-based line numbers in each side.
export function diffLines(before: string, after: string): DiffLine[] {
  const edits = rawEdits(splitRawLines(before), splitRawLines(after));
  let out: DiffLine[] = [];
  let oldLine: i64 = 1;
  let newLine: i64 = 1;
  for (const e of edits) {
    if (e.kind === "equal") {
      out.push(makeLine("equal", e.raw, oldLine, newLine));
      oldLine++;
      newLine++;
    } else if (e.kind === "remove") {
      out.push(makeLine("remove", e.raw, oldLine, undefined));
      oldLine++;
    } else {
      out.push(makeLine("add", e.raw, undefined, newLine));
      newLine++;
    }
  }
  return out;
}

// Changes from `before` to `after` grouped into hunks with `context` unchanged lines around each
// change (default 3); empty when the two texts are identical.
export function diffHunks(
  before: string,
  after: string,
  context: i64 = 3,
): DiffHunk[] {
  if (before === after) return [];
  const all = diffLines(before, after);
  let atA: i64[] = [];
  let atB: i64[] = [];
  let lineA: i64 = 1;
  let lineB: i64 = 1;
  for (const e of all) {
    atA.push(lineA);
    atB.push(lineB);
    if (e.kind !== "add") lineA++;
    if (e.kind !== "remove") lineB++;
  }
  const ctx: usize = context < 0 ? 0 : (context as usize);
  let hunks: DiffHunk[] = [];
  let i: usize = 0;
  while (i < all.length) {
    if (all[i]!.kind === "equal") {
      i++;
      continue;
    }
    const start = i > ctx ? i - ctx : 0;
    let last = i;
    let j = i;
    while (j < all.length && j - last <= 2 * ctx + 1) {
      if (all[j]!.kind !== "equal") last = j;
      j++;
    }
    const end = last + ctx + 1 < all.length ? last + ctx + 1 : all.length;
    let oldCount: i64 = 0;
    let newCount: i64 = 0;
    let lines: DiffLine[] = [];
    for (let h = start; h < end; h++) {
      const e = all[h]!.clone();
      if (e.kind !== "add") oldCount++;
      if (e.kind !== "remove") newCount++;
      lines.push(e);
    }
    const oldStart = oldCount === 0 ? atA[start]! - 1 : atA[start]!;
    const newStart = newCount === 0 ? atB[start]! - 1 : atB[start]!;
    hunks.push({ oldStart, oldCount, newStart, newCount, lines });
    i = end;
  }
  return hunks;
}

function formatRange(start: i64, count: i64): string {
  return count === 1 ? `${start}` : `${start},${count}`;
}

// Unified diff from `before` to `after` with git-compatible hunk headers and missing-newline
// markers; empty when the two texts are identical.
export function unifiedDiff(
  before: string,
  after: string,
  options?: UnifiedDiffOptions,
): string {
  const context = options?.context ?? 3;
  const hunks = diffHunks(before, after, context);
  if (hunks.length === 0) return "";
  const fromLabel = options?.fromLabel ?? "a";
  const toLabel = options?.toLabel ?? options?.fromLabel ?? "b";
  let parts: string[] = [`--- ${fromLabel}\n+++ ${toLabel}\n`];
  for (const h of hunks) {
    parts.push(
      `@@ -${formatRange(h.oldStart, h.oldCount)} +${formatRange(h.newStart, h.newCount)} @@\n`,
    );
    for (const l of h.lines) {
      const prefix = l.kind === "add" ? "+" : l.kind === "remove" ? "-" : " ";
      parts.push(`${prefix}${l.line}\n`);
      if (l.noNewline === true) parts.push("\\ No newline at end of file\n");
    }
  }
  return parts.join("");
}
