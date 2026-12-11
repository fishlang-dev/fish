import { readFileSync } from "std:fs";
import { relative } from "std:path";
import { analyze } from "./analysis.fsh";
import { newSession } from "./compilation.fsh";
import { CompileError, locate } from "./diag.fsh";
import { MEMORY } from "./modules.fsh";
import { parse, type Declarator, type Stmt } from "./parser.fsh";
import { sources } from "./survey.fsh";

// `fishc survey --try`: each function and class of a TypeScript project put through Fish's own
// checker. A file is checked alone; its first error is pinned on the top-level statement holding
// it, which is blanked out and the file checked again, until it checks clean. A statement naming
// one dropped before waits on what that one waits on.

// `result` is "untried" for what needs another file of the project or a package, which a file
// checked alone can't reach. `through` names the dropped declaration a refusal came through.
export type Tried = {
  file: string;
  name: string;
  line: usize;
  lines: usize;
  result: string;
  refusal?: string;
  message?: string;
  through?: string;
};
export type Refusal = {
  refusal: string;
  functions: usize;
  lines: usize;
  example: { file: string; line: usize; message: string };
};
export type Trial = {
  files: usize;
  unparsed: usize;
  functions: usize;
  compiled: usize;
  refused: usize;
  untried: usize;
  refusals: Refusal[];
  untriedBy: Refusal[];
  tried: Tried[];
};

type Cause = {
  refusal: string;
  message: string;
  untried: boolean;
  through?: string;
};
// A top-level statement: the names it declares, the name it is counted under when it is a
// function or class, and the module it imports from.
type Part = {
  start: usize;
  end: usize;
  line: usize;
  lines: usize;
  names: string[];
  name: string | undefined;
  specifier: string | undefined;
  cause?: Cause;
};

const FILE = `${MEMORY}main.fsh`;
const MISSING =
  /^(?:cannot find (?:name|type|class)|unknown function) '([^']+)'/;

// ponytail: one whole check per refused statement, a fresh std each time; a session kept across
// checks if trials of large projects prove slow.
export function trial(dir: string): Trial {
  let paths = sources(dir);
  paths.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  let tried: Tried[] = [];
  let unparsed: usize = 0;
  for (const path of paths)
    if (!tryFile(path, relative(dir, path), tried)) unparsed++;
  let compiled: usize = 0;
  let refused: usize = 0;
  let untried: usize = 0;
  for (const t of tried) {
    if (t.result === "compiles") compiled++;
    else if (t.result === "refused") refused++;
    else untried++;
  }
  return {
    files: paths.length,
    unparsed,
    functions: tried.length,
    compiled,
    refused,
    untried,
    refusals: tally(tried, "refused"),
    untriedBy: tally(tried, "untried"),
    tried,
  };
}

// Adds what each function and class of one file gives; false when the file can't be read or parsed.
function tryFile(path: string, file: string, out: Mut<Tried[]>): boolean {
  let src = "";
  let parts: Part[] = [];
  try {
    src = readFileSync(path, "utf8").replace(/^\uFEFF/, "");
    let ids: { last: usize } = { last: 0 };
    const program = parse(src, ids);
    for (const st of program) parts.push(partOf(src, st));
  } catch (_e) {
    return false;
  }
  let causes = new Map<string, Cause>();
  for (let round: usize = 0; round <= parts.length; round++) {
    const failed = failure(blanked(src, parts), causes);
    if (failed === undefined) break;
    const at = failed.at;
    let hit: usize | undefined = undefined;
    if (at !== undefined)
      for (let i: usize = 0; i < parts.length; i++)
        if (
          parts[i]!.cause === undefined &&
          parts[i]!.start <= at &&
          at < parts[i]!.end
        )
          hit = i;
    if (hit === undefined) {
      // Nothing left to blame on one statement: every statement left shares the refusal.
      for (let i: usize = 0; i < parts.length; i++)
        if (parts[i]!.cause === undefined)
          parts[i]!.cause = { ...failed.cause };
      break;
    }
    let cause: Cause = { ...failed.cause };
    const specifier = parts[hit]!.specifier;
    if (failed.code === "E0901" && specifier !== undefined)
      cause = {
        refusal:
          specifier.startsWith(".") || specifier.startsWith("/")
            ? "imports another file of the project"
            : "imports a package",
        message: failed.cause.message,
        untried: true,
      };
    for (const name of parts[hit]!.names) causes.set(name, { ...cause });
    parts[hit]!.cause = cause;
  }
  for (const part of parts) {
    const name = part.name;
    if (name === undefined) continue;
    let t: Tried = {
      file,
      name,
      line: part.line,
      lines: part.lines,
      result: "compiles",
    };
    const cause: Ref<Cause | undefined> = part.cause;
    if (cause !== undefined) {
      t.result = cause.untried ? "untried" : "refused";
      t.refusal = cause.refusal;
      t.message = cause.message;
      const through = cause.through;
      if (through !== undefined) t.through = through;
    }
    out.push(t);
  }
  return true;
}

// The first error checking `text` alone gives, where it is, and the refusal it stands for.
function failure(
  text: string,
  causes: Ref<Map<string, Cause>>,
): { at: usize | undefined; code: string; cause: Cause } | undefined {
  try {
    analyze(newSession(), text, FILE);
    return undefined;
  } catch (e) {
    if (!(e instanceof CompileError))
      return {
        at: undefined,
        code: "",
        cause: {
          refusal: "fishc failed checking it",
          message: e instanceof Error ? e.message : "an internal error",
          untried: false,
        },
      };
    const missing = MISSING.exec(e.message);
    if (missing !== null) {
      const had = causes.get(missing[1]!);
      if (had !== undefined)
        return {
          at: e.start,
          code: e.code,
          cause: {
            refusal: had.refusal,
            message: had.message,
            untried: had.untried,
            through: missing[1]!,
          },
        };
    }
    return {
      at: e.start,
      code: e.code,
      cause: {
        refusal: refusalOf(e.code, e.message),
        message: e.message,
        untried: false,
      },
    };
  }
}

// An error as the refusal it counts under: its code and message, the names it quotes left out,
// but for a name Fish can't find, which says what is missing.
export function refusalOf(code: string, message: string): string {
  const missing = MISSING.exec(message);
  if (missing !== null) return `${code} cannot find '${missing[1]!}'`;
  return `${code} ${message.replace(/'[^']*'/g, "'_'").replace(/`[^`]*`/g, "`_`")}`;
}

// `src` with the statements already refused turned to spaces, its newlines and offsets kept.
function blanked(src: string, parts: Ref<Part[]>): string {
  let out = "";
  let from: usize = 0;
  for (const p of parts) {
    if (p.cause === undefined) continue;
    out +=
      src.slice(from as i64, p.start as i64) +
      src.slice(p.start as i64, p.end as i64).replace(/[^\n]/g, " ");
    from = p.end;
  }
  return out + src.slice(from as i64);
}

function partOf(src: string, st: Ref<Stmt>): Part {
  let lines: usize = 0;
  for (const l of src.slice(st.start as i64, st.end as i64).split("\n"))
    if (l.trim() !== "") lines++;
  return {
    start: st.start,
    end: st.end,
    line: locate(src, st.start).line,
    lines,
    names: declaredBy(st),
    name: countedAs(st),
    specifier: specifierOf(st),
  };
}

// The names a top-level statement declares.
function declaredBy(st: Ref<Stmt>): string[] {
  let out: string[] = [];
  switch (st.kind) {
    case "export":
      return declaredBy(st.body);
    case "declare":
      return declaredBy(st.body);
    case "exportDefault":
      return st.declaration !== undefined ? declaredBy(st.declaration!) : [];
    case "function":
    case "typeAlias":
    case "interface":
    case "enum":
    case "namespace":
      out.push(st.name);
      return out;
    case "class":
      if (st.name !== undefined) out.push(st.name!);
      return out;
    case "let":
      for (const d of st.declarations)
        if (d.target.kind === "ident") out.push(d.target.name);
      return out;
    case "import":
      if (st.default !== undefined) out.push(st.default!);
      if (st.namespace !== undefined) out.push(st.namespace!);
      if (st.named !== undefined)
        for (const sp of st.named!)
          out.push(sp.alias !== undefined ? sp.alias! : sp.name);
      return out;
    case "importEquals":
      out.push(st.name);
      return out;
    default:
      return out;
  }
}

// The name a function with a body, a class, or a const bound to a function is counted under.
function countedAs(st: Ref<Stmt>): string | undefined {
  switch (st.kind) {
    case "export":
      return countedAs(st.body);
    case "exportDefault":
      return st.declaration !== undefined
        ? countedAs(st.declaration!)
        : undefined;
    case "function":
      return st.body !== undefined
        ? st.name !== ""
          ? st.name
          : "default"
        : undefined;
    case "class":
      return `class ${st.name !== undefined ? st.name! : "default"}`;
    case "let": {
      if (st.declarations.length !== 1) return undefined;
      const d: Ref<Declarator> = st.declarations[0]!;
      if (d.target.kind !== "ident" || d.init === undefined) return undefined;
      const kind = d.init!.kind;
      return kind === "arrow" || kind === "function"
        ? d.target.name
        : undefined;
    }
    default:
      return undefined;
  }
}

function specifierOf(st: Ref<Stmt>): string | undefined {
  switch (st.kind) {
    case "import":
      return st.module;
    case "importEquals":
      return st.require;
    case "exportNamed":
      return st.module;
    case "exportAll":
      return st.module;
    default:
      return undefined;
  }
}

// The refusals behind `result`, most functions first.
function tally(tried: Ref<Tried[]>, result: string): Refusal[] {
  let out: Refusal[] = [];
  let at = new Map<string, usize>();
  for (const t of tried) {
    const key = t.refusal;
    if (t.result !== result || key === undefined) continue;
    const i = at.get(key);
    if (i !== undefined) {
      out[i]!.functions += 1;
      out[i]!.lines += t.lines;
    } else {
      at.set(key, out.length);
      out.push({
        refusal: key,
        functions: 1,
        lines: t.lines,
        example: {
          file: t.file,
          line: t.line,
          message: t.message !== undefined ? t.message! : "",
        },
      });
    }
  }
  out.sort((a, b) =>
    a.functions !== b.functions
      ? (b.functions as i64) - (a.functions as i64)
      : a.lines !== b.lines
        ? (b.lines as i64) - (a.lines as i64)
        : a.refusal < b.refusal
          ? -1
          : 1,
  );
  return out;
}

function plural(n: usize, what: string): string {
  return `${n} ${what}${n === 1 ? "" : "s"}`;
}

export function formatTrial(t: Ref<Trial>): string {
  const tried = t.compiled + t.refused;
  const share =
    tried === 0
      ? 0
      : Math.floor(((t.compiled * 1000) as f64) / (tried as f64)) / 10;
  let out = [
    `fishc survey --try: ${t.compiled} of ${tried} functions and classes tried compile (${share}%); ${t.refused} refused, ${t.untried} untried`,
  ];
  if (t.unparsed > 0)
    out.push(
      `${plural(t.unparsed, "file")} of ${t.files} didn't parse and weren't tried`,
    );
  if (t.refusals.length > 0) {
    out.push("");
    out.push("refusals blocking the most:");
    for (let i: usize = 0; i < t.refusals.length; i++) {
      const r: Ref<Refusal> = t.refusals[i]!;
      out.push(
        `${`${i + 1}`.padStart(3)}. ${r.refusal}\n       blocks ${plural(r.functions, "function")} (${plural(r.lines, "line")}); as in ${r.example.file}:${r.example.line}: ${r.example.message}`,
      );
    }
  }
  if (t.untriedBy.length > 0) {
    out.push("");
    out.push("untried, as each file is checked alone:");
    for (const r of t.untriedBy)
      out.push(
        `       ${r.refusal}: ${plural(r.functions, "function")} (${plural(r.lines, "line")})`,
      );
  }
  return out.join("\n");
}
