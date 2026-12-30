// `fishc bloat`: what a program's code is made of, function by function and per generic body.
// Read from the IR text codegen gives (bytes of text) or from a linked binary's symbols (bytes of
// machine code), never from the compiler's tables, so reporting can't change what a build emits.

// A function and its size, its IR text or its machine code.
export type Sized = { name: string; bytes: i64 };
// A generic body's instances, or a family of generated helpers such as drop glue, summed.
export type Group = { name: string; instances: i64; bytes: i64 };
export type Bloat = {
  unit: string;
  total: i64;
  functions: Sized[];
  groups: Group[];
};

// Each function an LLVM module defines, from its `define` line to its closing brace, the newline
// after each line counted. IR text is ASCII, so its length is its size in bytes.
export function irFunctions(ir: string): Sized[] {
  let found: Sized[] = [];
  let name = "";
  let bytes: i64 = 0;
  let inside = false;
  for (const line of ir.split("\n")) {
    if (!inside && line.startsWith("define ")) {
      inside = true;
      name = definedName(line);
      bytes = 0;
    }
    if (!inside) continue;
    bytes += (line.length as i64) + 1;
    if (line === "}") {
      found.push({ name, bytes });
      inside = false;
    }
  }
  return found;
}

// The name a `define` line gives, quotes kept. IR escapes a quote inside one as `\22`.
export function definedName(line: string): string {
  const at = line.indexOf("@");
  if (at < 0) return "";
  const m =
    line.charCodeAt((at + 1) as usize) === 34
      ? /^"[^"]*"/.exec(line.slice(at + 1))
      : /^[\w.$-]+/.exec(line.slice(at + 1));
  return m === null ? "" : m[0]!;
}

// Each code symbol `nm -n` lists, sized up to the next symbol's address. The last one has nothing
// after it to measure against and is left out.
export function binaryFunctions(nm: string): Sized[] {
  let found: Sized[] = [];
  let last: { name: string; at: i64; code: boolean } | undefined = undefined;
  for (const line of nm.split("\n")) {
    const m = /^([0-9a-fA-F]+) ([A-Za-z]) (.+)$/.exec(line);
    if (m === null) continue;
    const at = parseInt(m[1]!, 16)!;
    if (last !== undefined && last.code && at > last.at)
      found.push({ name: last.name, bytes: at - last.at });
    // Mach-O puts an underscore before every C-level name.
    const raw = m[3]!.startsWith("_") ? m[3]!.slice(1) : m[3]!;
    last = { name: spelled(raw), at, code: m[2]! === "T" || m[2]! === "t" };
  }
  return found;
}

// A binary's symbol spelled as the IR spells it, so both group alike: quoted, except a helper's,
// whose name is a lowercase hash of eight or more characters after its family, and C's.
const spelled = (raw: string): string =>
  !raw.startsWith("fsh.") || /^fsh\.[a-z]+\.[0-9a-z]{8,}$/.test(raw)
    ? raw
    : `"${raw}"`;

// The generic body or helper family a function belongs to, or the function itself. An instance's
// symbol carries its type arguments in `<...>` and a `#hash` for them; a private member's `#` follows
// a dot and is kept. Generated helpers (`@fsh.drop.<hash>`) are the only unquoted `fsh.` names.
export function groupOf(name: string): string {
  if (!name.startsWith('"')) {
    const family = /^(fsh\.[a-z]+)\./.exec(name);
    return family === null ? name : `${family[1]!}.*`;
  }
  return withoutArguments(name.slice(1, -1))
    .replace(/([^.])#[0-9a-z]+(\.[0-9]+)?/g, "$1")
    .replace(/~[0-9a-z]+(\.[0-9]+)?/g, "");
}

// A symbol with each top-level `<...>` taken out, a function type's `=>` not closing one.
function withoutArguments(name: string): string {
  let out = "";
  let depth = 0;
  for (let i = 0; i < name.length; i++) {
    const c = name.charCodeAt(i);
    if (c === 60) depth++;
    else if (
      c === 62 &&
      depth > 0 &&
      (i === 0 || name.charCodeAt(i - 1) !== 61)
    )
      depth--;
    else if (depth === 0) out += name[i]!;
  }
  return out;
}

// The report: every function largest first, and every group with more than one member or whose
// members' names differ from its own, largest first.
export function bloat(unit: string, sized: Ref<Sized[]>): Bloat {
  let functions: Sized[] = sized.map((s) => ({ name: s.name, bytes: s.bytes }));
  functions.sort((a, b) =>
    b.bytes !== a.bytes
      ? b.bytes - a.bytes
      : a.name < b.name
        ? -1
        : a.name > b.name
          ? 1
          : 0,
  );
  let total: i64 = 0;
  let byGroup = new Map<string, Group>();
  let renamed = new Set<string>();
  for (const f of functions) {
    total += f.bytes;
    const g = groupOf(f.name);
    if (g !== f.name && g !== f.name.slice(1, -1)) renamed.add(g);
    const had = byGroup.get(g);
    if (had === undefined)
      byGroup.set(g, { name: g, instances: 1, bytes: f.bytes });
    else
      byGroup.set(g, {
        name: g,
        instances: had.instances + 1,
        bytes: had.bytes + f.bytes,
      });
  }
  let groups: Group[] = [];
  for (const [g, v] of byGroup)
    if (v.instances > 1 || renamed.has(g))
      groups.push({ name: v.name, instances: v.instances, bytes: v.bytes });
  groups.sort((a, b) =>
    b.bytes !== a.bytes
      ? b.bytes - a.bytes
      : a.name < b.name
        ? -1
        : a.name > b.name
          ? 1
          : 0,
  );
  return { unit, total, functions, groups };
}

export const share = (bytes: i64, total: i64): string =>
  `${(total === 0 ? 0 : ((bytes as f64) * 100) / (total as f64)).toFixed(1)}%`.padStart(
    7,
  );

// The two tables, `top` rows each.
export function formatBloat(b: Ref<Bloat>, top: i64): string {
  let out = `${b.total} bytes of ${b.unit} in ${b.functions.length} functions, ${b.groups.length} generic bodies and helper families\n\nlargest functions:\n`;
  for (const f of b.functions.slice(0, top))
    out += `${`${f.bytes}`.padStart(12)}${share(f.bytes, b.total)}  ${f.name}\n`;
  out += "\nlargest generic bodies and helper families:\n";
  out += `${"bytes".padStart(12)}${"".padStart(7)}${"instances".padStart(11)}  name\n`;
  for (const g of b.groups.slice(0, top))
    out += `${`${g.bytes}`.padStart(12)}${share(g.bytes, b.total)}${`${g.instances}`.padStart(11)}  ${g.name}\n`;
  return out;
}

export function bloatJson(b: Ref<Bloat>): string {
  const fns = b.functions
    .map(
      (f) => `    { "name": ${JSON.stringify(f.name)}, "bytes": ${f.bytes} }`,
    )
    .join(",\n");
  const gs = b.groups
    .map(
      (g) =>
        `    { "name": ${JSON.stringify(g.name)}, "instances": ${g.instances}, "bytes": ${g.bytes} }`,
    )
    .join(",\n");
  return `{\n  "unit": ${JSON.stringify(b.unit)},\n  "total": ${b.total},\n  "functions": [\n${fns}\n  ],\n  "groups": [\n${gs}\n  ]\n}\n`;
}

// One row of a diff: its size, in bytes or sites, and its instances in each report.
export type Change = {
  name: string;
  before: i64;
  after: i64;
  was: i64;
  now: i64;
};

// A symbol with the numbering after an instance's type-argument hash taken out, as instances whose
// arguments are shown alike are numbered in the order they were made.
export const unnumbered = (name: string): string =>
  name.replace(/(#[0-9a-z]+)\.[0-9]+/g, "$1");

const size = (n: i64): i64 => (n < 0 ? -n : n);
const signed = (n: i64): string => (n > 0 ? `+${n}` : `${n}`);

// What changed from `before` to `after`, rows of one name summed and a row in one only counting as
// 0 in the other. Unchanged rows are left out; the largest change comes first, then by name.
export function changes(before: Ref<Group[]>, after: Ref<Group[]>): Change[] {
  let at = new Map<string, Change>();
  for (const g of before) {
    const had = at.get(g.name);
    if (had === undefined)
      at.set(g.name, {
        name: g.name,
        before: g.bytes,
        after: 0,
        was: g.instances,
        now: 0,
      });
    else
      at.set(g.name, {
        name: g.name,
        before: had.before + g.bytes,
        after: 0,
        was: had.was + g.instances,
        now: 0,
      });
  }
  for (const g of after) {
    const had = at.get(g.name);
    if (had === undefined)
      at.set(g.name, {
        name: g.name,
        before: 0,
        after: g.bytes,
        was: 0,
        now: g.instances,
      });
    else
      at.set(g.name, {
        name: g.name,
        before: had.before,
        after: had.after + g.bytes,
        was: had.was,
        now: had.now + g.instances,
      });
  }
  let out: Change[] = [];
  for (const [, c] of at)
    if (c.before !== c.after || c.was !== c.now)
      out.push({
        name: c.name,
        before: c.before,
        after: c.after,
        was: c.was,
        now: c.now,
      });
  out.sort((a, b) => {
    const x = size(a.after - a.before);
    const y = size(b.after - b.before);
    return x !== y ? y - x : a.name < b.name ? -1 : a.name > b.name ? 1 : 0;
  });
  return out;
}

// `top` rows of a diff under `title`, with instance counts where `counted`.
export function formatChanges(
  title: string,
  rows: Ref<Change[]>,
  top: i64,
  counted: boolean,
): string {
  let out = `\n${title}, largest change first:\n${"before".padStart(12)}${"after".padStart(12)}${"change".padStart(12)}${counted ? "instances".padStart(12) : ""}  name\n`;
  if (rows.length === 0) out += "  no change\n";
  for (const c of rows.slice(0, top))
    out += `${`${c.before}`.padStart(12)}${`${c.after}`.padStart(12)}${signed(c.after - c.before).padStart(12)}${counted ? `${c.was}->${c.now}`.padStart(12) : ""}  ${c.name}\n`;
  if ((rows.length as i64) > top)
    out += `${"".padStart(36)}  and ${(rows.length as i64) - top} more\n`;
  return out;
}

// A saved `fishc bloat --json` report, its functions checked against its total.
export function readBloat(text: string): Bloat throws Error {
  let parsed: Bloat | undefined = undefined;
  try {
    parsed = JSON.parse<Bloat>(text);
  } catch (e) {
    throw new Error(`isn't a 'fishc bloat --json' report: ${e.message}`);
  }
  const b = parsed!;
  let sum: i64 = 0;
  for (const f of b.functions) sum += f.bytes;
  if (sum !== b.total)
    throw new Error(
      `isn't a whole 'fishc bloat --json' report: its functions don't add up to its total of ${b.total} bytes`,
    );
  return b;
}

// `fishc bloat --diff`: two reports compared by function and by generic body.
export function bloatDiff(
  before: Ref<Bloat>,
  after: Ref<Bloat>,
  top: i64,
): string throws Error {
  if (before.unit !== after.unit)
    throw new Error(
      `the reports measure different things, ${before.unit} and ${after.unit}; compare two of the same kind`,
    );
  const fns = (b: Ref<Bloat>): Group[] =>
    b.functions.map((f) => ({
      name: unnumbered(f.name),
      instances: 1,
      bytes: f.bytes,
    }));
  let out = `before: ${before.total} bytes of ${before.unit} in ${before.functions.length} functions\nafter:  ${after.total} bytes of ${after.unit} in ${after.functions.length} functions\n`;
  out += `change: ${signed(after.total - before.total)} bytes, ${signed((after.functions.length as i64) - (before.functions.length as i64))} functions\n`;
  out += formatChanges(
    "functions",
    changes(fns(before), fns(after)),
    top,
    false,
  );
  out += formatChanges(
    "generic bodies and helper families",
    changes(before.groups, after.groups),
    top,
    true,
  );
  return out;
}

// One specialization of a generic or closure-taking function: its IR symbol, size, the type
// arguments or closures that set it apart, and the call sites (`file:line:col`) that asked for it.
export type WhyInstance = {
  symbol: string;
  bytes: i64;
  args: string[];
  sites: string[];
};

// One generic or closure-taking function, its total size across emitted instances, and each
// specialization largest first.
export type WhyGroup = {
  name: string;
  instances: i64;
  bytes: i64;
  specializations: WhyInstance[];
};

// `fishc bloat --why`: generic and closure-taking functions with what set each instance apart.
export type BloatWhy = {
  unit: string;
  total: i64;
  functions: i64;
  groups: WhyGroup[];
};

// Builds a sorted `BloatWhy` report from `sized` functions and pre-grouped specializations.
export function bloatWhy(
  unit: string,
  sized: Ref<Sized[]>,
  rawGroups: Ref<WhyGroup[]>,
): BloatWhy {
  let total: i64 = 0;
  for (const f of sized) total += f.bytes;
  let groups: WhyGroup[] = [];
  for (const g of rawGroups) {
    let specs: WhyInstance[] = [];
    let bytes: i64 = 0;
    for (const s of g.specializations) {
      let sites = [...s.sites];
      sites.sort();
      specs.push({
        symbol: s.symbol,
        bytes: s.bytes,
        args: [...s.args],
        sites,
      });
      bytes += s.bytes;
    }
    specs.sort((a, b) =>
      b.bytes !== a.bytes
        ? b.bytes - a.bytes
        : a.symbol < b.symbol
          ? -1
          : a.symbol > b.symbol
            ? 1
            : 0,
    );
    groups.push({
      name: g.name,
      instances: specs.length as i64,
      bytes,
      specializations: specs,
    });
  }
  groups.sort((a, b) =>
    b.bytes !== a.bytes
      ? b.bytes - a.bytes
      : a.name < b.name
        ? -1
        : a.name > b.name
          ? 1
          : 0,
  );
  return {
    unit,
    total,
    functions: sized.length as i64,
    groups,
  };
}

// `top` generic and closure-taking functions, each followed by its specializations and call sites.
export function formatBloatWhy(w: Ref<BloatWhy>, top: i64): string {
  let out = `${w.total} bytes of ${w.unit} in ${w.functions} functions, ${w.groups.length} generic and closure-taking functions\n`;
  if (w.groups.length === 0)
    return `${out}\nno generic or closure-taking functions\n`;
  out += `\ngeneric and closure-taking functions, largest first:\n`;
  out += `${"bytes".padStart(12)}${"".padStart(7)}${"instances".padStart(11)}  name\n`;
  for (const g of w.groups.slice(0, top)) {
    out += `${`${g.bytes}`.padStart(12)}${share(g.bytes, w.total)}${`${g.instances}`.padStart(11)}  ${g.name}\n`;
    for (const s of g.specializations) {
      out += `  ${`${s.bytes}`.padStart(10)}${share(s.bytes, w.total)}  ${s.args.join(", ")}  (${s.symbol})\n`;
      for (const site of s.sites) out += `                      at ${site}\n`;
    }
  }
  return out;
}

export function bloatWhyJson(w: Ref<BloatWhy>): string {
  const gs = w.groups
    .map((g) => {
      const specs = g.specializations
        .map((s) => {
          const args = s.args.map((a) => JSON.stringify(a)).join(", ");
          const sites = s.sites.map((p) => JSON.stringify(p)).join(", ");
          return `        { "symbol": ${JSON.stringify(s.symbol)}, "bytes": ${s.bytes}, "args": [${args}], "sites": [${sites}] }`;
        })
        .join(",\n");
      return `    {\n      "name": ${JSON.stringify(g.name)},\n      "instances": ${g.instances},\n      "bytes": ${g.bytes},\n      "specializations": [\n${specs}\n      ]\n    }`;
    })
    .join(",\n");
  return `{\n  "unit": ${JSON.stringify(w.unit)},\n  "total": ${w.total},\n  "functions": ${w.functions},\n  "groups": [\n${gs}\n  ]\n}\n`;
}
