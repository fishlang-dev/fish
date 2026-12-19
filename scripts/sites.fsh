// Reads the report a `--leaks` build's runtime prints at exit: what was still live, one row per
// allocation site, which the runtime sorts by count.

// One site's live blocks. `site` is "" where the runtime names only the function, and `name` is
// "<runtime>" for blocks made outside the program's own frames.
export type Row = { bytes: usize; count: usize; site: string; name: string };

// A report: what the process wrote to stderr before it, then its own totals and its rows.
export type Report = {
  before: string;
  count: usize;
  bytes: usize;
  rows: Row[];
};

function int(digits: string): usize {
  return Number(digits)! as usize;
}

// Where a row's blocks were made, from what follows its counts.
function placed(where: string, count: usize, bytes: usize): Row throws Error {
  if (where === "at <runtime>")
    return { bytes, count, site: "", name: "<runtime>" };
  if (where.startsWith("in "))
    return { bytes, count, site: "", name: where.slice(3) };
  const split = where.indexOf(" in ");
  if (!where.startsWith("at ") || split < 0)
    throw new Error(`can't read where a row's blocks were made: '${where}'`);
  return {
    bytes,
    count,
    site: where.slice(3, split),
    name: where.slice(split + 4),
  };
}

// The report in `text`, a process's whole stderr. An error when there is none or a row can't be
// read, since a row skipped would make every sum too small without saying so.
export function sites(text: string): Report throws Error {
  let before: string[] = [];
  let rows: Row[] = [];
  let count: usize = 0;
  let bytes: usize = 0;
  let found = false;
  for (const line of text.split("\n")) {
    if (!found) {
      const head = /^fish: leaked (\d+) allocations? \((\d+) bytes?\)$/.exec(
        line,
      );
      if (head === null) before.push(line);
      else {
        found = true;
        count = int(head[1]!);
        bytes = int(head[2]!);
      }
      continue;
    }
    if (line === "") continue;
    const row = /^  (\d+) allocations?, (\d+) bytes?, (.+)$/.exec(line);
    if (row === null) throw new Error(`can't read the report's row '${line}'`);
    rows.push(placed(row[3]!, int(row[1]!), int(row[2]!)));
  }
  if (!found)
    throw new Error(
      "no report of live allocations: a '--leaks' build prints one at exit",
    );
  return { before: before.join("\n"), count, bytes, rows };
}

// The rows summed per function, a function's sites as one.
export function byFunction(rows: Ref<Row[]>): Row[] {
  let at = new Map<string, usize>();
  let out: Row[] = [];
  for (let i: usize = 0; i < rows.length; i++) {
    const r: Ref<Row> = rows[i]!;
    const known = at.get(r.name);
    if (known === undefined) {
      at.set(r.name, out.length);
      out.push({ bytes: r.bytes, count: r.count, site: "", name: r.name });
    } else {
      out[known!]!.bytes += r.bytes;
      out[known!]!.count += r.count;
    }
  }
  return out;
}

// Largest first by bytes, then by count, then by where, so two runs of one program print alike.
export function largest(rows: Row[]): Row[] {
  let sorted = rows;
  sorted.sort((a, b) => {
    if (a.bytes !== b.bytes) return a.bytes > b.bytes ? -1 : 1;
    if (a.count !== b.count) return a.count > b.count ? -1 : 1;
    const x = `${a.name} ${a.site}`;
    const y = `${b.name} ${b.site}`;
    return x < y ? -1 : x > y ? 1 : 0;
  });
  return sorted;
}

// What the rows hold in all, which a whole report's rows must equal its own total.
export function total(rows: Ref<Row[]>): usize {
  let sum: usize = 0;
  for (let i: usize = 0; i < rows.length; i++) sum += rows[i]!.bytes;
  return sum;
}

// A report as `memsites --json` writes it: every row, by function and by site, largest first.
export type Snapshot = {
  stage: string;
  count: usize;
  bytes: usize;
  functions: Row[];
  sites: Row[];
};

// One function's or site's change between two snapshots, `bytes` and `count` being after minus before.
export type Change = {
  site: string;
  name: string;
  before: usize;
  after: usize;
  bytes: i64;
  count: i64;
};

export function snapshot(stage: string, report: Report): Snapshot {
  const functions = largest(byFunction(report.rows));
  return {
    stage,
    count: report.count,
    bytes: report.bytes,
    functions,
    sites: largest(report.rows),
  };
}

function rowsJson(rows: Ref<Row[]>): string {
  return rows.map((r) => `    ${JSON.stringify(r)}`).join(",\n");
}

// One row to a line, so two snapshots compare with a plain diff too.
export function snapshotJson(s: Ref<Snapshot>): string {
  return `{\n  "stage": ${JSON.stringify(s.stage)},\n  "count": ${s.count},\n  "bytes": ${s.bytes},\n  "functions": [\n${rowsJson(s.functions)}\n  ],\n  "sites": [\n${rowsJson(s.sites)}\n  ]\n}\n`;
}

// A snapshot read back, refused when either list doesn't add up to its total, as a cut or edited
// file would not.
export function readSnapshot(text: string): Snapshot throws Error {
  let parsed: Snapshot | undefined = undefined;
  try {
    parsed = JSON.parse<Snapshot>(text);
  } catch (e) {
    throw new Error(`it isn't a memsites snapshot: ${e.message}`);
  }
  const s = parsed!;
  if (total(s.functions) !== s.bytes || total(s.sites) !== s.bytes)
    throw new Error(`its rows don't add up to its total of ${s.bytes} bytes`);
  return s;
}

function key(r: Ref<Row>): string {
  return `${r.site} in ${r.name}`;
}

function size(n: i64): i64 {
  return n < 0 ? -n : n;
}

// What changed from `before` to `after`, a row in one only counting as 0 in the other, rows that
// didn't change left out, the largest change in bytes first, then in count, then by where.
export function changes(before: Ref<Row[]>, after: Ref<Row[]>): Change[] {
  let at = new Map<string, usize>();
  let out: Change[] = [];
  for (let i: usize = 0; i < before.length; i++) {
    const r: Ref<Row> = before[i]!;
    at.set(key(r), out.length);
    out.push({
      site: r.site,
      name: r.name,
      before: r.bytes,
      after: 0,
      bytes: -(r.bytes as i64),
      count: -(r.count as i64),
    });
  }
  for (let i: usize = 0; i < after.length; i++) {
    const r: Ref<Row> = after[i]!;
    const known = at.get(key(r));
    if (known === undefined)
      out.push({
        site: r.site,
        name: r.name,
        before: 0,
        after: r.bytes,
        bytes: r.bytes as i64,
        count: r.count as i64,
      });
    else {
      out[known!]!.after = r.bytes;
      out[known!]!.bytes += r.bytes as i64;
      out[known!]!.count += r.count as i64;
    }
  }
  let changed = out.filter((c) => c.bytes !== 0 || c.count !== 0);
  changed.sort((a, b) => {
    if (size(a.bytes) !== size(b.bytes))
      return size(a.bytes) > size(b.bytes) ? -1 : 1;
    if (size(a.count) !== size(b.count))
      return size(a.count) > size(b.count) ? -1 : 1;
    const x = `${a.name} ${a.site}`;
    const y = `${b.name} ${b.site}`;
    return x < y ? -1 : x > y ? 1 : 0;
  });
  return changed;
}

// What one place copied, as a `--copies` build counts it: `cloned` of its `bytes` into the blocks a
// clone makes, the rest structs stored; and the bytes allocated there still live, from the leak report.
export type Copied = {
  site: string;
  name: string;
  count: usize;
  bytes: usize;
  cloned: usize;
  live: usize;
};

const COPIED = /^fish: copied (\d+) times \((\d+) bytes\)$/;

// The copies in `text`, a `--copies` build's whole stderr, most bytes first, and that text without
// them, which is a `--leaks` build's.
export function copies(text: string): {
  before: string;
  bytes: usize;
  rows: Copied[];
} throws Error {
  const lines = text.split("\n");
  const at = lines.findIndex((l) => COPIED.test(l));
  if (at < 0)
    throw new Error(
      "no report of copies: a '--copies' build prints one at exit",
    );
  const before = lines.slice(0, at).join("\n");
  const bytes = int(COPIED.exec(lines[at as usize]!)![2]!);
  let live = new Map<string, usize>();
  const left = sites(before);
  for (const r of left.rows) live.set(`${r.name} ${r.site}`, r.bytes);
  let rows: Copied[] = [];
  for (const line of lines.slice(at + 1)) {
    if (line === "") continue;
    const row = /^  (\d+) copies, (\d+) bytes, (\d+) cloned, (.+)$/.exec(line);
    if (row === null) throw new Error(`can't read the report's row '${line}'`);
    const r = placed(row[4]!, int(row[1]!), int(row[2]!));
    rows.push({
      site: r.site,
      name: r.name,
      count: r.count,
      bytes: r.bytes,
      cloned: int(row[3]!),
      live: live.get(`${r.name} ${r.site}`) ?? 0,
    });
  }
  return { before, bytes, rows: mostCopied(rows) };
}

// The places summed per function, a function's as one, most bytes first.
export function copiedByFunction(rows: Ref<Copied[]>): Copied[] {
  let at = new Map<string, usize>();
  let out: Copied[] = [];
  for (const r of rows) {
    const known = at.get(r.name);
    if (known === undefined) {
      at.set(r.name, out.length);
      out.push({ ...r, site: "" });
      continue;
    }
    out[known!]!.count += r.count;
    out[known!]!.bytes += r.bytes;
    out[known!]!.cloned += r.cloned;
    out[known!]!.live += r.live;
  }
  return mostCopied(out);
}

function mostCopied(rows: Copied[]): Copied[] {
  let sorted = rows;
  sorted.sort((a, b) => {
    if (a.bytes !== b.bytes) return a.bytes > b.bytes ? -1 : 1;
    const x = `${a.name} ${a.site}`;
    const y = `${b.name} ${b.site}`;
    return x < y ? -1 : x > y ? 1 : 0;
  });
  return sorted;
}
