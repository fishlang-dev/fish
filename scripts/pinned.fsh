// The pinned portability corpus in benchmarks/corpus.json: popular TypeScript repos, each at one
// commit, read and checked here, and the record of a release's ranking over them.

// `dir` is the part of the checkout that is surveyed, its source, so tests and docs don't count.
export type Pin = { name: string; url: string; commit: string; dir: string };
export type Corpus = { repos: Pin[] };

// A part of a path that stays inside the checkout: no `..`, nothing absolute, nothing empty.
function inside(dir: string): boolean {
  return (
    dir !== "" &&
    !dir.startsWith("/") &&
    dir.split("/").every((p) => p !== "" && p !== "." && p !== "..")
  );
}

// The corpus in `text`, refused whole when any repo's pin can't be used: a name that isn't one
// path part, a url that isn't https, a commit that isn't a full sha, or a name given twice.
export function readCorpus(text: string): Corpus throws Error {
  let parsed: Corpus | undefined = undefined;
  try {
    parsed = JSON.parse<Corpus>(text);
  } catch (e) {
    throw new Error(`it isn't a corpus list: ${e.message}`);
  }
  const c = parsed!;
  if (c.repos.length === 0) throw new Error("it lists no repos");
  let seen = new Set<string>();
  for (const p of c.repos) {
    if (!/^[a-z0-9][a-z0-9._-]*$/.test(p.name))
      throw new Error(
        `'${p.name}' isn't a repo name: lowercase letters, digits, '.', '_' and '-'`,
      );
    if (seen.has(p.name)) throw new Error(`'${p.name}' is listed twice`);
    seen.add(p.name);
    if (!p.url.startsWith("https://"))
      throw new Error(`${p.name}'s url '${p.url}' isn't https`);
    if (!/^[0-9a-f]{40}$/.test(p.commit))
      throw new Error(`${p.name}'s commit '${p.commit}' isn't a full sha`);
    if (!inside(p.dir))
      throw new Error(
        `${p.name}'s dir '${p.dir}' isn't a path inside the repo`,
      );
  }
  return c;
}

// The repos `names` picks, all of them when it is empty; an error names one that isn't listed.
export function picked(
  c: Ref<Corpus>,
  names: Ref<string[]>,
): Pin[] throws Error {
  if (names.length === 0) return c.repos.slice();
  let out: Pin[] = [];
  for (const n of names) {
    const p = c.repos.find((r) => r.name === n);
    if (p === undefined)
      throw new Error(
        `'${n}' isn't in the corpus; it lists ${c.repos.map((r) => r.name).join(", ")}`,
      );
    out.push(p);
  }
  return out;
}

// The directory a pin is checked out in, inside the cache: its name and commit, so a new pin is a
// new checkout.
export function checkoutOf(p: Ref<Pin>): string {
  return `${p.name}-${p.commit.slice(0, 12)}`;
}

// The release's version from what `fishc --version` printed, as in "fishc 0.1.4".
export function versionOf(printed: string): string throws Error {
  const m = /^fishc (\d+\.\d+\.\d+\S*)$/.exec(printed.trim());
  if (m === null)
    throw new Error(`can't read a version from '${printed.trim()}'`);
  return m[1]!;
}

// A repo's survey as a release recorded it; `grade` is null when too little could be read.
export type Graded = {
  name: string;
  grade: string | null;
  score: f64;
  files: usize;
  lines: usize;
};

// A release's record: its version, the pins ranked, each repo's survey grade, and `ranking`, what
// `fishc survey --rank --json` printed, kept as it was.
export function recordText(
  version: string,
  pins: Ref<Pin[]>,
  grades: Ref<Graded[]>,
  ranking: string,
): string {
  const repos = pins.map((p) => `    ${JSON.stringify(p)}`).join(",\n");
  const graded = grades.map((g) => `    ${JSON.stringify(g)}`).join(",\n");
  return `{\n  "version": ${JSON.stringify(version)},\n  "repos": [\n${repos}\n  ],\n  "grades": [\n${graded}\n  ],\n  "ranking": ${ranking.trim()}\n}\n`;
}
