// Generates src/std/modules/plurals.fsh: CLDR's cardinal and ordinal plural rules for every locale
// as Fish functions over a number's operands, which std:intl's pluralCategory and ordinalCategory
// run. Locales with the same rules share one function. CLDR's plurals.json and ordinals.json are
// downloaded with curl from the cldr-json release CLDR names below.
//   fishc run scripts/plurals.fsh
import { spawnSync } from "std:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";

const CLDR = "49.0.0";
const CATEGORIES = ["zero", "one", "two", "few", "many"];

type Rules = Map<string, Map<string, string>>;
type Supplemental = {
  "plurals-type-cardinal"?: Rules;
  "plurals-type-ordinal"?: Rules;
};
type File = { supplemental: Supplemental };

function fetched(
  dir: string,
  name: string,
): File throws Error | IoError | JsonError {
  const file = join(dir, name);
  const url = `https://raw.githubusercontent.com/unicode-org/cldr-json/${CLDR}/cldr-json/cldr-core/supplemental/${name}`;
  const got = spawnSync("curl", ["-fsSL", "-o", file, url]);
  if (got.status !== 0)
    throw new Error(`curl couldn't fetch ${name} for CLDR ${CLDR}`);
  return JSON.parse<File>(readFileSync(file, "utf8"));
}

// One relation, `i % 10 = 2..4,9` or `n != 1`, as a Fish condition over the operands `o`. `n` is
// an f64, so a range of it holds only whole numbers, as CLDR says; the rest are i64. `c` is `e`.
function relation(text: string): string throws Error {
  const m = /^([nivwftec])(?: % (\d+))? (=|!=) (\S+)$/.exec(text);
  if (m === null)
    throw new Error(`a plural relation this script doesn't read: ${text}`);
  const operand = m[1]! === "c" ? "e" : m[1]!;
  const value = m[2] !== undefined ? `o.${operand} % ${m[2]!}` : `o.${operand}`;
  const within = operand === "n" ? "wholeWithin" : "within";
  const items = m[4]!.split(",").map((item) => {
    const ends = item.split("..");
    return ends.length === 2
      ? `${within}(${value}, ${ends[0]!}, ${ends[1]!})`
      : `${value} === ${item}`;
  });
  if (m[3]! === "=")
    return items.length === 1 ? items[0]! : `(${items.join(" || ")})`;
  if (items.length === 1 && items[0]!.indexOf(" === ") > 0)
    return items[0]!.replace(" === ", " !== ");
  return `!(${items.join(" || ")})`;
}

// A rule's condition, the text before its samples, as one Fish condition.
function condition(rule: string): string throws Error {
  const text = rule.split("@")[0]!.trim();
  const ors = text.split(" or ");
  let alternatives: string[] = [];
  for (const all of ors) {
    let parts: string[] = [];
    for (const r of all.split(" and ")) parts.push(relation(r.trim()));
    alternatives.push(
      parts.length > 1 && ors.length > 1
        ? `(${parts.join(" && ")})`
        : parts.join(" && "),
    );
  }
  return alternatives.join(" || ");
}

// A locale's rules as the body of a function returning its category, most specific first.
function body(rules: Ref<Map<string, string>>): string throws Error {
  let lines: string[] = [];
  for (const category of CATEGORIES) {
    const rule = rules.get(`pluralRule-count-${category}`);
    if (rule !== undefined)
      lines.push(`  if (${condition(rule)}) return "${category}";`);
  }
  lines.push(`  return "other";`);
  return lines.join("\n");
}

// The categories a locale's rules can return, in CLDR order, ending with "other".
function categoriesOf(rules: Ref<Map<string, string>>): string {
  let cats: string[] = [];
  for (const category of CATEGORIES) {
    if (rules.has(`pluralRule-count-${category}`))
      cats.push(JSON.stringify(category));
  }
  cats.push(`"other"`);
  return `[${cats.join(", ")}]`;
}

// The rule functions for one kind, cardinal or ordinal, and the function naming each locale's.
function emit(kind: string, all: Ref<Rules>): string throws Error {
  let bodies: string[] = [];
  let locales: string[][] = [];
  let catLists: string[] = [];
  let catLocales: string[][] = [];
  let names: string[] = [];
  for (const name of all.keys()) names.push(name);
  names.sort();
  for (const name of names) {
    const b = body(all.get(name)!);
    let at = bodies.indexOf(b);
    if (at < 0) {
      at = bodies.length as i64;
      bodies.push(b);
      locales.push([]);
    }
    locales[at as usize]!.push(name.toLowerCase());
    const c = categoriesOf(all.get(name)!);
    if (c !== `["other"]`) {
      let catAt = catLists.indexOf(c);
      if (catAt < 0) {
        catAt = catLists.length as i64;
        catLists.push(c);
        catLocales.push([]);
      }
      catLocales[catAt as usize]!.push(name.toLowerCase());
    }
  }
  let out = `// The ${kind} category of a locale's rules, or undefined for a locale CLDR doesn't name.\nfunction ${kind}Rule(locale: string, o: Ref<PluralOperands>): PluralCategory | undefined {\n  switch (locale) {\n`;
  for (let k: usize = 0; k < bodies.length; k++) {
    for (const l of locales[k]!) out += `    case ${JSON.stringify(l)}:\n`;
    out +=
      bodies[k]! === `  return "other";`
        ? `      return "other";\n`
        : `      return ${kind}${k}(o);\n`;
  }
  out += "  }\n  return undefined;\n}\n";
  for (let k: usize = 0; k < bodies.length; k++) {
    if (bodies[k]! !== `  return "other";`)
      out += `\nfunction ${kind}${k}(o: Ref<PluralOperands>): PluralCategory {\n${bodies[k]!}\n}\n`;
  }
  out += `\n// The ${kind} categories a locale's rules can return, in CLDR order.\nfunction ${kind}Categories(locale: string): PluralCategory[] {\n  switch (locale) {\n`;
  for (let k: usize = 0; k < catLists.length; k++) {
    for (const l of catLocales[k]!) out += `    case ${JSON.stringify(l)}:\n`;
    out += `      return ${catLists[k]!};\n`;
  }
  out += `  }\n  return ["other"];\n}\n`;
  return out;
}

function main(): void throws Error | IoError | JsonError {
  const dir = mkdtempSync(join(tmpdir(), "fish-cldr-"));
  const cardinal = fetched(dir, "plurals.json").supplemental[
    "plurals-type-cardinal"
  ];
  const ordinal = fetched(dir, "ordinals.json").supplemental[
    "plurals-type-ordinal"
  ];
  rmSync(dir, { recursive: true, force: true });
  if (cardinal === undefined || ordinal === undefined)
    throw new Error(`CLDR ${CLDR}'s files hold no plural rules`);
  const text = [
    `// Generated by scripts/plurals.fsh from CLDR ${CLDR}'s plurals.json and ordinals.json; do not edit.`,
    "// Each locale's rules over a number's operands, as CLDR's plural rule syntax gives them.",
    "",
    emit("cardinal", cardinal),
    emit("ordinal", ordinal),
  ].join("\n");
  writeFileSync(
    join(import.meta.dir, "..", "src", "std", "modules", "plurals.fsh"),
    text,
  );
  console.log(
    `CLDR ${CLDR}: ${cardinal.size} cardinal and ${ordinal.size} ordinal locales`,
  );
}
