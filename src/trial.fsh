import { readFileSync } from "std:fs";
import { relative } from "std:path";
import { analyze } from "./analysis.fsh";
import { newSession } from "./compilation.fsh";
import { CompileError, locate } from "./diag.fsh";
import { MEMORY } from "./modules.fsh";
import { parse, type Declarator, type Expr, type Stmt } from "./parser.fsh";
import { ROUTE_METHODS } from "./routes.fsh";
import { sources } from "./sources.fsh";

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
// Summary of a trial run attached to `fishc survey`: how many functions, classes, route handlers
// and top-level statements compiled, whether files were sampled, and the top blocking refusals.
export type CompileShare = {
  files: usize;
  totalFiles: usize;
  sampled: boolean;
  unparsed: usize;
  units: usize;
  compiled: usize;
  refused: usize;
  untried: usize;
  share: f64;
  refusals: Refusal[];
};

// Above this many targeted files, `fishc survey` samples evenly across sorted paths so the
// compile share stays fast on large projects.
export const TRIAL_SAMPLE_LIMIT: usize = 10;
const COMPILE_REFUSAL_LIMIT: usize = 5;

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
  return trialPaths(dir, paths);
}

// Runs the trial on an explicit sorted list of absolute file paths under `dir`.
export function trialPaths(dir: string, paths: Ref<string[]>): Trial {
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

// Picks up to `limit` paths evenly across a sorted list so sampling is deterministic and covers
// the whole directory tree.
function samplePaths(paths: Ref<string[]>, limit: usize): string[] {
  if (limit === 0 || paths.length <= limit) return paths.clone();
  let picked: string[] = [];
  for (let i: usize = 0; i < limit; i++) {
    const idx = Math.floor(
      (((i * paths.length) as f64) / (limit as f64)),
    ) as usize;
    picked.push(paths[idx]!);
  }
  return picked;
}

// Computes the compile-share summary for `fishc survey` from `paths` (already sorted and targeted),
// deterministically sampling when `paths.length > maxFiles`.
export function compileShare(
  dir: string,
  paths: Ref<string[]>,
  maxFiles: usize = TRIAL_SAMPLE_LIMIT,
): CompileShare {
  const sampled = maxFiles > 0 && paths.length > maxFiles;
  const chosen = samplePaths(paths, maxFiles);
  const t = trialPaths(dir, chosen);
  const triedCount = t.compiled + t.refused;
  const share =
    triedCount === 0
      ? 0
      : Math.floor(((t.compiled * 1000) as f64) / (triedCount as f64)) / 10;
  let topRefusals: Refusal[] = [];
  const cap =
    t.refusals.length < COMPILE_REFUSAL_LIMIT
      ? t.refusals.length
      : COMPILE_REFUSAL_LIMIT;
  for (let i: usize = 0; i < cap; i++) topRefusals.push(t.refusals[i]!.clone());
  return {
    files: chosen.length,
    totalFiles: paths.length,
    sampled,
    unparsed: t.unparsed,
    units: t.functions,
    compiled: t.compiled,
    refused: t.refused,
    untried: t.untried,
    share,
    refusals: topRefusals,
  };
}

// Adds what each function and class of one file gives; false when the file can't be read or parsed.
function tryFile(path: string, file: string, out: Mut<Tried[]>): boolean {
  let src: string;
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
    if (
      (failed.code === "E0901" || failed.code === "E0902") &&
      specifier !== undefined
    )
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
    if (e.end > e.start && e.end <= text.length) {
      const span = text.slice(e.start as i64, e.end as i64);
      const had = causes.get(span);
      if (had !== undefined)
        return {
          at: e.start,
          code: e.code,
          cause: {
            refusal: had.refusal,
            message: had.message,
            untried: had.untried,
            through: span,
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

// The label for a top-level route registration call such as `app.get("/health", ...)` or
// `router.post("/items", handler)`, or undefined for other expressions.
function routeLabel(e: Ref<Expr>): string | undefined {
  if (e.kind !== "call" || e.callee.kind !== "member") return undefined;
  const method = e.callee.name;
  if (!ROUTE_METHODS.has(method) && method !== "del") return undefined;
  let pathLiteral: string | undefined = undefined;
  let hasPath = false;
  if (e.args.length > 0) {
    const first: Ref<Expr> = e.args[0]!;
    if (first.kind === "string") {
      pathLiteral = first.value;
      if (
        first.value.startsWith("/") ||
        first.value.startsWith("*") ||
        e.args.length >= 2
      )
        hasPath = true;
    } else if (
      first.kind === "template" &&
      first.exprs.length === 0 &&
      e.args.length >= 2
    ) {
      hasPath = true;
    }
  }
  const hasHandler = e.args.some(
    (a) => a.kind === "arrow" || a.kind === "function",
  );
  if (!hasPath && !hasHandler) return undefined;
  const verb = method === "del" ? "DELETE" : method.toUpperCase();
  if (pathLiteral !== undefined) return `${verb} ${pathLiteral!}`;
  return `${verb} route`;
}

// A concise label for a top-level expression statement.
function exprLabel(e: Ref<Expr>): string {
  const route = routeLabel(e);
  if (route !== undefined) return route;
  if (e.kind === "call") {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind === "ident") return callee.name;
    if (callee.kind === "member" && callee.object.kind === "ident")
      return `${callee.object.name}.${callee.name}`;
  }
  return "statement";
}

// The name a function with a body, a class, a const bound to a function, a route handler, or a
// top-level executable statement is counted under.
function countedAs(st: Ref<Stmt>): string | undefined {
  switch (st.kind) {
    case "export":
      return countedAs(st.body);
    case "exportDefault":
      if (st.declaration !== undefined) return countedAs(st.declaration!);
      return st.value !== undefined ? "default" : undefined;
    case "exportAssign":
      return "export =";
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
    case "expr":
      if (st.expr.kind === "string") return undefined;
      return exprLabel(st.expr);
    case "if":
    case "while":
    case "doWhile":
    case "switch":
    case "for":
    case "forIn":
    case "forOf":
    case "try":
    case "throw":
    case "block":
    case "labeled":
    case "comptime":
    case "unsafe":
      return st.kind;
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
