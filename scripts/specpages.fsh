// The language specification under docs/spec/ and the golden programs that check it. A chapter's
// rules are its `### <id>` headings, an id being `<chapter>.<name>`; a program in tests/programs
// names the rules it checks with `// spec: <id> normative` or `// spec: <id> implementation`.
// scripts/speclinks.fsh writes each rule's programs under it, scripts/spec.fsh runs and scores
// them, and tests/unit/spec.fsh fails when the links are stale or a tag names no rule.
import { existsSync, readdirSync, readFileSync } from "std:fs";
import { join } from "std:path";

// A program's claim to check a rule: `normative` when every conforming compiler must give what the
// program states, `implementation` when it states what fishc chose where the spec leaves a choice.
export type Tag = { rule: string; kind: string; name: string; file: string };
export type Chapter = { slug: string; text: string };

export const KINDS = ["normative", "implementation"];
const OPEN =
  "<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->";
const CLOSE = "<!-- /programs -->";

// The tags of one entry of tests/programs, a file or a directory's main.fsh, named as the golden
// runner names its programs: the entry, or `<file> > <case>` for a case of a file.
export function tagsOf(entry: string, src: string): Tag[] {
  const file = entry.endsWith(".fsh") ? entry : `${entry}/main.fsh`;
  let tags: Tag[] = [];
  let name = entry;
  for (const line of src.split("\n")) {
    if (line.startsWith("// case: "))
      name = `${entry} > ${line.slice(9).trim()}`;
    const at = line.indexOf("// spec: ");
    if (at < 0) continue;
    const words = line
      .slice(at + 9)
      .trim()
      .split(" ")
      .filter((w) => w !== "");
    tags.push({
      rule: words.length > 0 ? words[0]! : "",
      kind: words.length > 1 ? words[1]! : "",
      name,
      file,
    });
  }
  return tags;
}

// Every tag in the programs under `dir`, in the runner's order.
export function allTags(dir: string): Tag[] throws IoError {
  let entries = readdirSync(dir).filter(
    (f) => f.endsWith(".fsh") || existsSync(join(dir, f, "main.fsh")),
  );
  entries.sort();
  let tags: Tag[] = [];
  for (const e of entries)
    for (const t of tagsOf(
      e,
      readFileSync(
        join(dir, e.endsWith(".fsh") ? e : join(e, "main.fsh")),
        "utf8",
      ),
    ))
      tags.push(t.clone());
  return tags;
}

// The chapters under `dir`, every markdown file but the contents page, by name.
export function chaptersIn(dir: string): Chapter[] throws IoError {
  let names = readdirSync(dir).filter(
    (f) => f.endsWith(".md") && f !== "README.md",
  );
  names.sort();
  let out: Chapter[] = [];
  for (const n of names)
    out.push({
      slug: n.slice(0, -3),
      text: readFileSync(join(dir, n), "utf8"),
    });
  return out;
}

function ruleOf(line: string): string {
  return line.startsWith("### ") ? line.slice(4).trim() : "";
}

// The ids of a chapter's rules, in order.
export function rulesOf(text: string): string[] {
  let out: string[] = [];
  for (const line of text.split("\n")) {
    const id = ruleOf(line);
    if (id !== "") out.push(id);
  }
  return out;
}

function link(t: Ref<Tag>): string {
  return `[${t.name}](../../tests/programs/${t.file})`;
}

// The block listing a rule's programs, normative first.
export function block(rule: string, tags: Ref<Tag[]>): string[] {
  let out = [OPEN];
  for (const kind of KINDS) {
    const mine = tags.filter((t) => t.rule === rule && t.kind === kind);
    if (mine.length === 0) continue;
    out.push(
      `${kind === "normative" ? "Normative" : "Implementation-specific"}: ${mine.map((t) => link(t)).join(", ")}.`,
    );
  }
  if (out.length === 1) out.push("No program checks this rule yet.");
  out.push(CLOSE);
  return out;
}

// Ends a rule's text with its block of programs; nothing outside a rule.
function closed(out: Mut<string[]>, rule: string, tags: Ref<Tag[]>): void {
  if (rule === "") return;
  while (out.length > 0 && out[out.length - 1]!.trim() === "") out.pop();
  out.push("");
  for (const l of block(rule, tags)) out.push(l);
  out.push("");
}

// A chapter with each rule's block of programs written afresh at the end of the rule's text.
export function linked(text: string, tags: Ref<Tag[]>): string {
  let lines: string[] = [];
  let inside = false;
  for (const line of text.split("\n")) {
    if (line === OPEN) inside = true;
    else if (line === CLOSE) inside = false;
    else if (!inside) lines.push(line);
  }
  let out: string[] = [];
  let rule = "";
  for (const line of lines) {
    if (line.startsWith("#")) {
      closed(out, rule, tags);
      rule = ruleOf(line);
    }
    out.push(line);
  }
  closed(out, rule, tags);
  while (out.length > 0 && out[out.length - 1]!.trim() === "") out.pop();
  return out.join("\n") + "\n";
}

// What is wrong between the chapters and the tags: a tag naming no rule or no kind, a rule named
// twice, and a rule no normative program checks.
export function problems(chapters: Ref<Chapter[]>, tags: Ref<Tag[]>): string[] {
  let rules: string[] = [];
  let out: string[] = [];
  for (const c of chapters) {
    for (const r of rulesOf(c.text)) {
      if (!r.startsWith(`${c.slug}.`))
        out.push(
          `docs/spec/${c.slug}.md: the rule '${r}' should start with '${c.slug}.'`,
        );
      if (rules.includes(r))
        out.push(`docs/spec/${c.slug}.md: the rule '${r}' is named twice`);
      rules.push(r);
    }
  }
  for (const t of tags) {
    if (!rules.includes(t.rule))
      out.push(`${t.name}: '// spec: ${t.rule}' names no rule in docs/spec`);
    if (!KINDS.includes(t.kind))
      out.push(
        `${t.name}: '// spec: ${t.rule}' should end with 'normative' or 'implementation', not '${t.kind}'`,
      );
  }
  for (const r of rules)
    if (!tags.some((t) => t.rule === r && t.kind === "normative"))
      out.push(`the rule '${r}' has no normative program`);
  return out;
}

// The chapter a rule belongs to: its id up to the first dot.
export function chapterOf(rule: string): string {
  const at = rule.indexOf(".");
  return at < 0 ? rule : rule.slice(0, at);
}

export type Count = { passed: i64; total: i64 };
export type Score = {
  chapter: string;
  normative: Count;
  implementation: Count;
};

// The programs a `--spec` run failed, from its `fail <name>` lines.
export function failedIn(output: string): string[] {
  let out: string[] = [];
  for (const line of output.split("\n"))
    if (line.startsWith("fail ")) out.push(line.slice(5).trim());
  return out;
}

// Each chapter's counts over the tags, a tag passing when its program didn't fail.
export function scores(tags: Ref<Tag[]>, failed: Ref<string[]>): Score[] {
  let out: Score[] = [];
  for (const t of tags) {
    const chapter = chapterOf(t.rule);
    let at = out.findIndex((s) => s.chapter === chapter);
    if (at < 0) {
      out.push({
        chapter,
        normative: { passed: 0, total: 0 },
        implementation: { passed: 0, total: 0 },
      });
      at = (out.length as i64) - 1;
    }
    const ok = failed.includes(t.name) ? 0 : 1;
    if (t.kind === "normative") {
      out[at as usize]!.normative.total += 1;
      out[at as usize]!.normative.passed += ok;
    } else {
      out[at as usize]!.implementation.total += 1;
      out[at as usize]!.implementation.passed += ok;
    }
  }
  return out;
}
