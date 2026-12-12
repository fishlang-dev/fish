import { readFileSync } from "std:fs";
import { waitOf } from "./deps.fsh";
import { roleOf, roles, targeted } from "./roles.fsh";
import {
  featureOf,
  featuresOf,
  scanFiles,
  type FileScan,
  type RuleFeature,
} from "./survey.fsh";
import { trial, type Tried } from "./trial.fsh";

// `fishc survey --rank`: which Fish features to build first. A file is portable once every
// feature it waits on exists, the features replacing the npm packages it imports included; the curve picks, one at a time, the feature that makes the most
// lines portable, so its order is the order to build in and its shares say how fast that goes.

export type Share = { files: usize; lines: usize; share: f64 };
export type Step = {
  feature: string;
  rules: string[];
  plan?: { item: string; done: boolean } | null;
  // Plan items the feature's item needs that are neither done nor ranked before it: only set when
  // every feature left waited on something, so one had to go first anyway.
  waits?: string[];
  files: usize;
  lines: usize;
  gained: { files: usize; lines: usize };
  portable: Share;
};
// A file that can't be read stays out of the steps, since what else it waits on is unknown, but
// its lines stay in every share, and `unread` lists them by what they are known to wait on.
export type Curve = {
  start: Share;
  steps: Step[];
  unread: { feature: string; files: usize; lines: usize }[];
};
// `apart` counts the files a port doesn't target, which no step covers.
export type Repo = {
  dir: string;
  files: usize;
  lines: usize;
  unread: { files: usize; lines: usize };
  apart: { files: usize; lines: usize };
};
export type Ranking = {
  repos: Repo[];
  curve: Curve;
  self?: { dir: string; curve: Curve };
};

export type Unit = {
  lines: usize;
  waits: Set<string>;
  rules: [string, string][];
};
// `needs` holds the item numbers a plan line names after "needs", ranges spelled out.
export type PlanItem = { item: string; done: boolean; needs: string[] };
export type Plan = Map<string, PlanItem>;

// With `tried`, each function and class Fish's checker was tried on is a unit waiting on the
// refusal that stopped it, and an untried one is left out.
/** @throws {Error | IoError} */
export function rank(
  dirs: Ref<string[]>,
  self?: string,
  plan?: Plan,
  exclude: string[] = [],
  tried: boolean = false,
): Ranking {
  let repos: Repo[] = [];
  let all: FileScan[] = [];
  if (tried) {
    let units: Unit[] = [];
    let total: usize = 0;
    for (const dir of dirs) {
      const t = trial(dir);
      let placing = roles(dir);
      let lines: usize = 0;
      let apart = new Set<string>();
      let apartLines: usize = 0;
      for (const f of t.tried) {
        if (!targeted(roleOf(placing, f.file).role)) {
          apart.add(f.file);
          apartLines += f.lines;
          continue;
        }
        if (f.result === "untried") continue;
        lines += f.lines;
        units.push(triedUnit(f));
      }
      total += lines;
      repos.push({
        dir,
        files: t.files - t.unparsed - apart.size,
        lines,
        unread: { files: t.unparsed, lines: 0 },
        apart: { files: apart.size, lines: apartLines },
      });
    }
    const { start, steps } = stepsOf(units, total, plan);
    let ranking: Ranking = { repos, curve: { start, steps, unread: [] } };
    if (self !== undefined)
      ranking.self = { dir: self, curve: curveOf(scanFiles(self, true), plan) };
    return ranking;
  }
  for (const dir of dirs) {
    let scans = scanFiles(dir, false, exclude.clone());
    let read: { files: usize; lines: usize } = { files: 0, lines: 0 };
    let unread: { files: usize; lines: usize } = { files: 0, lines: 0 };
    let apart: { files: usize; lines: usize } = { files: 0, lines: 0 };
    for (const f of scans) {
      if (!targeted(f.role)) {
        apart.files++;
        apart.lines += f.lines;
      } else if (f.read) {
        read.files++;
        read.lines += f.lines;
      } else {
        unread.files++;
        unread.lines += f.lines;
      }
    }
    repos.push({ dir, files: read.files, lines: read.lines, unread, apart });
    while (scans.length > 0) {
      const f = scans.shift()!;
      if (targeted(f.role)) all.push(f);
    }
  }
  let ranking: Ranking = { repos, curve: curveOf(all, plan) };
  if (self !== undefined)
    ranking.self = { dir: self, curve: curveOf(scanFiles(self, true), plan) };
  return ranking;
}

function triedUnit(f: Ref<Tried>): Unit {
  let waits = new Set<string>();
  let rules: [string, string][] = [];
  const refusal = f.refusal;
  if (refusal !== undefined) {
    waits.add(refusal);
    rules.push([refusal.split(" ")[0]!, refusal]);
  }
  return { lines: f.lines, waits, rules };
}

function unit(f: Ref<FileScan>): Unit {
  let rules: [string, string][] = [];
  for (const [id, example] of f.findings) {
    const feature = featureOf(id, example.module, example.member);
    rules.push([id, feature !== undefined ? feature : ""]);
  }
  let waits = new Set(featuresOf(f));
  for (const name of f.packages) {
    const wait = waitOf(name);
    if (wait === undefined) continue;
    waits.add(wait);
    rules.push(["packages", wait]);
  }
  return { lines: f.lines, waits, rules };
}

function curveOf(scans: Ref<FileScan[]>, plan: Ref<Plan | undefined>): Curve {
  let units: Unit[] = [];
  let total: usize = 0;
  for (const f of scans) {
    total += f.lines;
    if (f.read) units.push(unit(f));
  }
  const { start, steps } = stepsOf(units, total, plan);
  let unread = new Map<string, { files: usize; lines: usize }>();
  for (const f of scans) {
    if (f.read) continue;
    const waits = featuresOf(f);
    const feature =
      waits.length > 0 ? waits[0]! : "files that couldn't be opened";
    const had = unread.get(feature);
    unread.set(
      feature,
      had !== undefined
        ? { files: had.files + 1, lines: had.lines + f.lines }
        : { files: 1, lines: f.lines },
    );
  }
  let listed: { feature: string; files: usize; lines: usize }[] = [];
  for (const [feature, n] of unread)
    listed.push({ feature, files: n.files, lines: n.lines });
  listed.sort((a, b) => (b.lines as i64) - (a.lines as i64));
  return { start, steps, unread: listed };
}

function sum(units: Ref<Unit[]>, at: Ref<usize[]>): usize {
  let n: usize = 0;
  for (const i of at) n += units[i]!.lines;
  return n;
}

// A unit's features not picked yet.
function needs(u: Ref<Unit>, picked: Ref<Set<string>>): string[] {
  let out: string[] = [];
  for (const w of u.waits) if (!picked.has(w)) out.push(w);
  return out;
}

// The open units that `w` is all that is left for.
function freed(
  units: Ref<Unit[]>,
  open: Ref<usize[]>,
  picked: Ref<Set<string>>,
  w: string,
): usize[] {
  let out: usize[] = [];
  for (const i of open)
    if (needs(units[i]!, picked).every((x) => x === w)) out.push(i);
  return out;
}

// How much of what still waits `w` carries, each file's lines shared among the features it still
// needs; rounded so float noise can't beat the name.
function carried(
  units: Ref<Unit[]>,
  open: Ref<usize[]>,
  picked: Ref<Set<string>>,
  w: string,
): f64 {
  let n: f64 = 0;
  for (const i of open) {
    const u: Ref<Unit> = units[i]!;
    if (u.waits.has(w))
      n += (u.lines as f64) / (needs(u, picked).length as f64);
  }
  return Math.round(n * 1e6);
}

// The share of every line surveyed that `lines` is, rounded down, so 100% means every line,
// unread ones included.
function share(files: usize, lines: usize, total: usize): Share {
  return {
    files,
    lines,
    share:
      total === 0
        ? 0
        : Math.floor(((lines * 1000) as f64) / (total as f64)) / 10,
  };
}

// Each item number in the plan, ticked or not.
function doneByItem(plan: Ref<Plan>): Map<string, boolean> {
  let out = new Map<string, boolean>();
  for (const [, p] of plan) out.set(p.item, p.done);
  return out;
}

// The items `w`'s plan item needs that are still open: known to the plan, not done, not ranked yet.
function unmet(
  w: string,
  plan: Ref<Plan | undefined>,
  open: Ref<Map<string, boolean>>,
): string[] {
  if (plan === undefined) return [];
  const p = plan.get(w.toLowerCase());
  if (p === undefined) return [];
  return p.needs.filter((n) => n !== p.item && open.get(n) === false);
}

// The steps over files already read, each a unit of lines waiting on features; `total` counts
// every line surveyed, unread ones too.
export function stepsOf(
  units: Ref<Unit[]>,
  total: usize,
  plan: Ref<Plan | undefined>,
): { start: Share; steps: Step[] } {
  let picked = new Set<string>();
  let open: usize[] = [];
  for (let i: usize = 0; i < units.length; i++)
    if (units[i]!.waits.size > 0) open.push(i);
  let every: usize[] = [];
  for (let i: usize = 0; i < units.length; i++) every.push(i);
  let portable = {
    files: units.length - open.length,
    lines: sum(units, every) - sum(units, open),
  };
  const start = share(portable.files, portable.lines, total);
  let steps: Step[] = [];
  // Item numbers to whether they are done; a ranked feature's item counts as done from then on.
  let items =
    plan !== undefined ? doneByItem(plan) : new Map<string, boolean>();
  while (open.length > 0) {
    let remaining = new Set<string>();
    for (const i of open)
      for (const w of needs(units[i]!, picked)) remaining.add(w);
    // A feature whose plan item needs an open one waits behind every feature that doesn't. Ties,
    // and steps that free nothing yet, go to the feature carrying most of what still waits.
    let scored: { w: string; waits: boolean; gain: usize; weight: f64 }[] = [];
    for (const w of remaining)
      scored.push({
        w,
        waits: unmet(w, plan, items).length > 0,
        gain: sum(units, freed(units, open, picked, w)),
        weight: carried(units, open, picked, w),
      });
    scored.sort((a, b) =>
      a.waits !== b.waits
        ? a.waits
          ? 1
          : -1
        : a.gain !== b.gain
          ? (b.gain as i64) - (a.gain as i64)
          : a.weight !== b.weight
            ? b.weight > a.weight
              ? 1
              : -1
            : a.w < b.w
              ? -1
              : 1,
    );
    const best = scored[0]!.w;
    const waits = unmet(best, plan, items);
    let users: usize[] = [];
    for (const i of open) if (units[i]!.waits.has(best)) users.push(i);
    const gained = freed(units, open, picked, best);
    picked.add(best);
    open = open.filter((i) => !gained.includes(i));
    portable = {
      files: portable.files + gained.length,
      lines: portable.lines + sum(units, gained),
    };
    let rules = new Set<string>();
    for (const u of units)
      for (const [id, f] of u.rules) if (f === best) rules.add(id);
    let sorted = [...rules];
    sorted.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    const gainedShare = { files: gained.length, lines: sum(units, gained) };
    const after = share(portable.files, portable.lines, total);
    let step: Step = {
      feature: best,
      rules: sorted,
      files: users.length,
      lines: sum(units, users),
      gained: gainedShare,
      portable: after,
    };
    if (plan !== undefined) {
      const p = plan.get(best.toLowerCase());
      if (p !== undefined) {
        step.plan = { item: p.item, done: p.done };
        items.set(p.item, true);
      } else step.plan = null;
    }
    if (waits.length > 0) step.waits = waits;
    steps.push(step);
  }
  return { start, steps };
}

const PLAN_ITEM = /^\s*- \[([ xX])\]\s+(\w+)\.\s+\*\*(.+?)\*\*/;
const NEEDS =
  /\bneeds (\d+[a-z]?\d*(?:(?:, and |, | and | to )\d+[a-z]?\d*)*)/g;

// `a to b` as every item between: numbers, or one number's lettered sub-items. Anything else is
// just its two ends.
function between(a: string, b: string): string[] {
  const x = /^(\d+)([a-z]?)$/.exec(a);
  const y = /^(\d+)([a-z]?)$/.exec(b);
  let out: string[] = [];
  if (x !== null && y !== null && x[2] === "" && y[2] === "") {
    const from = parseInt(x[1]!) ?? 0;
    const to = parseInt(y[1]!) ?? 0;
    if (from <= to && to - from <= 1000) {
      for (let n = from; n <= to; n++) out.push(`${n}`);
      return out;
    }
  }
  if (
    x !== null &&
    y !== null &&
    x[2] !== "" &&
    y[2] !== "" &&
    x[1] === y[1] &&
    x[2]! <= y[2]!
  ) {
    for (let c = x[2]!.charCodeAt(0); c <= y[2]!.charCodeAt(0); c++)
      out.push(`${x[1]!}${String.fromCharCode(c)}`);
    return out;
  }
  return [a, b];
}

// The item numbers a plan line says it needs: `needs 24, 29 and 44`, `needs 12c to 12e`.
export function needsOf(line: string): string[] {
  let out: string[] = [];
  for (const m of line.matchAll(NEEDS)) {
    const parts = m[1]!.split(/, and |, | and /);
    for (const part of parts) {
      const ends = part.split(" to ");
      const named = ends.length === 2 ? between(ends[0]!, ends[1]!) : ends;
      for (const n of named) if (!out.includes(n)) out.push(n);
    }
  }
  return out;
}

// The plan's items by title, ignoring case and backticks: each `- [ ] N. **Title**` line, ticked
// or not, the first of any titles written twice, with the items its line needs.
/** @throws {Error | IoError} */
export function readPlan(path: string): Plan {
  let plan: Plan = new Map<string, PlanItem>();
  const lines = readFileSync(path, "utf8").split(/\r?\n/);
  for (const line of lines) {
    const m = PLAN_ITEM.exec(line);
    if (m === null) continue;
    const title = m[3]!.replaceAll("`", "").toLowerCase();
    if (!plan.has(title))
      plan.set(title, {
        item: m[2]!,
        done: m[1] !== " ",
        needs: needsOf(line),
      });
  }
  if (plan.size === 0) throw new Error("it has no '- [ ] N. **Title**' items");
  return plan;
}

// `fishc survey --check-rules`: each rule naming a feature, against a plan. A rule whose feature the
// plan lacks names nothing to build, and one whose item is done counts a form that should port by
// now; either way it inflates every score until it is changed or removed. A done rule that says
// why it stays is listed apart.
export type CheckedRule = {
  rule: string;
  feature: string;
  item?: string;
  stays?: string;
};
export type RuleCheck = {
  rules: usize;
  missing: CheckedRule[];
  done: CheckedRule[];
  kept: CheckedRule[];
};

export function checkRules(
  rules: Ref<RuleFeature[]>,
  plan: Ref<Plan>,
): RuleCheck {
  let out: RuleCheck = { rules: rules.length, missing: [], done: [], kept: [] };
  for (const r of rules) {
    const p = plan.get(r.feature.replaceAll("`", "").toLowerCase());
    if (p === undefined) {
      out.missing.push({ rule: r.rule, feature: r.feature });
      continue;
    }
    if (!p.done) continue;
    const stays = r.stays;
    if (stays !== undefined)
      out.kept.push({ rule: r.rule, feature: r.feature, item: p.item, stays });
    else out.done.push({ rule: r.rule, feature: r.feature, item: p.item });
  }
  return out;
}

export function formatRuleCheck(c: Ref<RuleCheck>): string {
  let out = [
    `fishc survey --check-rules: ${plural(c.rules, "rule")} naming a feature; ${c.missing.length} not in the plan, ${c.done.length} done`,
  ];
  if (c.missing.length > 0) {
    out.push("");
    out.push(
      "naming a feature the plan doesn't have; name a plan item's title, or plan the feature:",
    );
    for (const r of c.missing) out.push(`  ${r.rule}: ${r.feature}`);
  }
  if (c.done.length > 0) {
    out.push("");
    out.push(
      "whose item is done; remove the rule, narrow it to what still waits, or say why it stays:",
    );
    for (const r of c.done)
      out.push(`  ${r.rule}: ${r.feature} (plan item ${r.item ?? ""})`);
  }
  if (c.kept.length > 0) {
    out.push("");
    out.push("whose item is done, kept on purpose:");
    for (const r of c.kept)
      out.push(
        `  ${r.rule}: ${r.feature} (plan item ${r.item ?? ""}): ${r.stays ?? ""}`,
      );
  }
  return out.join("\n");
}

function plural(n: usize, what: string): string {
  return `${n} ${what}${n === 1 ? "" : "s"}`;
}

function sized(files: usize, lines: usize): string {
  return `${plural(files, "file")} (${plural(lines, "line")})`;
}

// `planned` says the ranking was made with a plan, so a step it doesn't name is said to be missing.
export function formatRanking(
  r: Ref<Ranking>,
  planned: boolean = false,
): string {
  let files: usize = 0;
  let lines: usize = 0;
  for (const x of r.repos) {
    files += x.files;
    lines += x.lines;
  }
  let out = [
    `fishc survey --rank: ${plural(r.repos.length, "repo")}, ${sized(files, lines)} read`,
  ];
  for (const x of r.repos)
    out.push(
      `  ${x.dir}: ${sized(x.files, x.lines)}${x.unread.files > 0 ? `; ${sized(x.unread.files, x.unread.lines)} unread` : ""}${x.apart.files > 0 ? `; ${sized(x.apart.files, x.apart.lines)} a port doesn't target` : ""}`,
    );
  out.push("");
  for (const l of formatCurve(r.curve, planned)) out.push(l);
  const self: Ref<{ dir: string; curve: Curve } | undefined> = r.self;
  if (self !== undefined) {
    out.push("");
    out.push(`self-hosting (${self.dir})`);
    for (const l of formatCurve(self.curve, planned)) out.push(l);
  }
  return out.join("\n");
}

// A step the plan lacks holds null, which Fish reads as an absent plan, so whether there was a
// plan at all is given apart.
function planText(s: Ref<Step>, planned: boolean): string {
  if (!planned) return "";
  const plan: Ref<{ item: string; done: boolean } | null | undefined> = s.plan;
  if (plan === null) return "  (not in the plan)";
  const waits: Ref<string[] | undefined> = s.waits;
  const first = waits !== undefined ? `, needs ${waits.join(", ")} first` : "";
  return `  (plan item ${plan!.item}${plan!.done ? ", done" : ""}${first})`;
}

function formatCurve(c: Ref<Curve>, planned: boolean): string[] {
  let out = [
    `portable now: ${c.start.share}% of lines (${plural(c.start.files, "file")})`,
  ];
  for (let i: usize = 0; i < c.steps.length; i++) {
    const s: Ref<Step> = c.steps[i]!;
    out.push(
      `${`${i + 1}`.padStart(3)}. ${s.feature}${planText(s, planned)}\n       used by ${sized(s.files, s.lines)}; frees ${sized(s.gained.files, s.gained.lines)}; then ${s.portable.share}% portable`,
    );
  }
  if (c.unread.length > 0) {
    out.push(
      "also waiting, in files Fish couldn't read (what else they need is unknown):",
    );
    for (const u of c.unread)
      out.push(`       ${u.feature}: ${sized(u.files, u.lines)}`);
  }
  return out;
}
