import { relative, resolve } from "std:path";
import type { Checked } from "./check.fsh";
import { isItems, isRecord } from "./comptime.fsh";
import { CompileError } from "./diag.fsh";
import { membersOf } from "./navigate.fsh";
import { holdsPause } from "./nodes.fsh";
import { parse, type Stmt } from "./parser.fsh";
import type { Type, Typing } from "./typing.fsh";
import type { Value } from "./compilation.fsh";

// `fishc repl`: what a session keeps, how a line is sorted, the program a line is checked or run
// as, and how a value computed while compiling is printed. The loop that reads lines and runs
// them is the CLI's.

// What a session keeps: the declarations that stand at the top level; the `let` and `const` lines
// that run again, in order, inside `main` before each later line; whether one of those awaits;
// and the errors `main` has had to declare so far.
export type ReplState = {
  top: string[];
  bindings: string[];
  awaits: boolean;
  throws: string[];
};

// One statement of a line: a declaration, kept at the top level; a binding, kept and run again; an
// expression, whose value is printed; or any other statement, run once.
// `names`: what a binding binds when every declarator is a plain name, which is when a `const` may
// stand at the top level, or what a function with a body, class, type, interface or enum declares;
// a later line declaring them all again replaces it.
export type Entry = {
  kind: "declaration" | "binding" | "expression" | "statement";
  text: string;
  constant: boolean;
  awaits: boolean;
  names: string[];
};

// The name a line's expression is given as a top-level const, so the checker computes it, and as
// the binding whose type `.type` prints.
export const REPL_VALUE = "__replValue";

// The repl's own commands, as `.help` lists them.
export const COMMANDS: { usage: string; does: string }[] = [
  {
    usage: ".type <expr>",
    does: "print an expression's type without running it",
  },
  { usage: ".state", does: "print the kept declarations and bindings" },
  { usage: ".reset", does: "forget every kept declaration and binding" },
  {
    usage: ".load <file>",
    does: "answer a .fsh file's statements as if typed, leaving out its main",
  },
  {
    usage: ".save <file>",
    does: "write the session out as a runnable .fsh file",
  },
  { usage: ".help", does: "list these commands" },
  { usage: ".exit", does: "leave the repl" },
];

// A line naming one of the repl's own commands, split into the name and what follows it, or
// nothing when the line is Fish. A `.` before a digit starts a number, as in `.5 + 1`.
export function command(
  text: string,
): { name: string; argument: string } | undefined {
  const t = text.trim();
  if (!/^\.[A-Za-z]/.test(t)) return undefined;
  let end: i64 = 1;
  while (end < (t.length as i64) && /[A-Za-z]/.test(t.slice(end, end + 1)))
    end++;
  return { name: t.slice(1, end), argument: t.slice(end).trim() };
}

// Whether a loaded file's statement is its `main`, which the session's own `main` would clash with.
export function isMain(entry: Ref<Entry>): boolean {
  return (
    entry.kind === "declaration" &&
    /^(export\s+)?(async\s+)?function\s+main\s*[(<]/.test(entry.text)
  );
}

// Whether what was typed can be a whole line: no bracket, string, template or comment is left
// open. A regex holding a bracket or a quote can read as open, which an empty line ends.
export function complete(text: string): boolean {
  let open: string[] = [];
  const length = text.length as i64;
  let i: i64 = 0;
  while (i < length) {
    const c = text.slice(i, i + 1);
    const two = text.slice(i, i + 2);
    const top = open.length > 0 ? open[open.length - 1] : "";
    if (top === "'" || top === '"') {
      if (c === "\\") i++;
      else if (c === top || c === "\n") open.pop();
    } else if (top === "`") {
      if (c === "\\") i++;
      else if (c === "`") open.pop();
      else if (two === "${") {
        open.push("}");
        i++;
      }
    } else if (top === "*/") {
      if (two === "*/") {
        open.pop();
        i++;
      }
    } else if (two === "//") {
      while (i < length && text.slice(i, i + 1) !== "\n") i++;
    } else if (two === "/*") {
      open.push("*/");
      i++;
    } else if (c === "'" || c === '"' || c === "`") open.push(c);
    else if (c === "(") open.push(")");
    else if (c === "[") open.push("]");
    else if (c === "{") open.push("}");
    else if (c === top) open.pop();
    i++;
  }
  return open.length === 0;
}

const DECLARATIONS = [
  "function",
  "class",
  "typeAlias",
  "interface",
  "enum",
  "namespace",
  "declare",
  "import",
  "importEquals",
  "export",
  "exportDefault",
  "exportNamed",
  "exportAll",
  "exportAssign",
  "exportAsNamespace",
];

// Strips trailing whitespace and trailing line or block comments outside strings and templates.
function stripTrailingComments(text: string): string {
  let open: string[] = [];
  const length = text.length as i64;
  let i: i64 = 0;
  let lastCode: i64 = 0;
  while (i < length) {
    const c = text.slice(i, i + 1);
    const two = text.slice(i, i + 2);
    const top = open.length > 0 ? open[open.length - 1] : "";
    if (top === "'" || top === '"') {
      if (c === "\\") i++;
      else if (c === top || c === "\n") open.pop();
      lastCode = i + 1;
    } else if (top === "`") {
      if (c === "\\") i++;
      else if (c === "`") open.pop();
      else if (two === "${") {
        open.push("}");
        i++;
      }
      lastCode = i + 1;
    } else if (top === "*/") {
      if (two === "*/") {
        open.pop();
        i++;
      }
    } else if (two === "//") {
      while (i < length && text.slice(i, i + 1) !== "\n") i++;
    } else if (two === "/*") {
      open.push("*/");
      i++;
    } else if (c === "'" || c === '"' || c === "`") {
      open.push(c);
      lastCode = i + 1;
    } else if (c === "{" && open.length > 0) {
      open.push("}");
      lastCode = i + 1;
    } else if (c === "}" && top === "}") {
      open.pop();
      lastCode = i + 1;
    } else if (c !== " " && c !== "\t" && c !== "\r" && c !== "\n") {
      lastCode = i + 1;
    }
    i++;
  }
  return text.slice(0, lastCode);
}

// A line's statements, each as its own text.
/** @throws {CompileError} */
export function entries(text: string): Entry[] {
  let out: Entry[] = [];
  const list = parse(text, { last: 0 });
  for (let k: usize = 0; k < list.length; k++) {
    const s: Ref<Stmt> = list[k];
    // A statement's own span can leave out the brackets around it, so its text runs to the next;
    // strip trailing comments only from the tail past s.end so tokens inside the statement (such
    // as regex literals) are never truncated.
    const rawEnd =
      k + 1 < list.length ? (list[k + 1].start as i64) : (text.length as i64);
    const tail = stripTrailingComments(text.slice(s.end as i64, rawEnd));
    let piece = (text.slice(s.start as i64, s.end as i64) + tail).trim();
    while (piece.endsWith(";"))
      piece = piece.slice(0, (piece.length as i64) - 1).trim();
    const awaits = holdsPause({
      of: "stmts",
      node: parse(piece, { last: 0 }),
    });
    // The next kept line may begin with a bracket, so each ends in a `;` unless a block ends it.
    const ended = piece.endsWith("}") ? piece : piece + ";";
    if (DECLARATIONS.includes(s.kind))
      out.push({
        kind: "declaration",
        text: ended,
        constant: false,
        awaits,
        names: declaredName(s),
      });
    else if (
      s.kind === "let" &&
      (s.keyword === "let" || s.keyword === "const")
    ) {
      let names: string[] = [];
      for (const d of s.declarations)
        if (d.target.kind === "ident") names.push(d.target.name);
      const plain: string[] =
        names.length === s.declarations.length ? names : [];
      out.push({
        kind: "binding",
        text: ended,
        constant: s.keyword === "const",
        awaits,
        names: plain,
      });
    } else if (
      s.kind === "expr" &&
      s.expr.kind !== "assign" &&
      s.expr.kind !== "update" &&
      s.expr.kind !== "destructure"
    ) {
      out.push({
        kind: "expression",
        text: piece,
        constant: false,
        awaits,
        names: [],
      });
    } else
      out.push({
        kind: "statement",
        text: ended,
        constant: false,
        awaits,
        names: [],
      });
  }
  return out;
}

// The name a declaration gives, when a later one may replace it: an overload signature, which
// stands beside its implementation, gives none.
function declaredName(s: Ref<Stmt>): string[] {
  if (s.kind === "function") return s.body === undefined ? [] : [s.name];
  if (s.kind === "class") return s.name === undefined ? [] : [s.name!];
  if (s.kind === "typeAlias" || s.kind === "interface" || s.kind === "enum")
    return [s.name];
  if (s.kind === "export") return declaredName(s.body);
  if (s.kind === "let") {
    let names: string[] = [];
    for (const d of s.declarations)
      if (d.target.kind === "ident") names.push(d.target.name);
    return names.length === s.declarations.length ? names : [];
  }
  if (s.kind === "import") {
    let names: string[] = [];
    if (s.default !== undefined) names.push(s.default!);
    if (s.namespace !== undefined) names.push(s.namespace!);
    if (s.named !== undefined)
      for (const sp of s.named!) names.push(sp.alias ?? sp.name);
    return names;
  }
  if (s.kind === "importEquals") return [s.name];
  return [];
}

// Bucket for ordering top-level entries in a saved file:
// 0 = imports, 1 = types/interfaces/enums/classes, 2 = functions/other declarations, 3 = const/let.
function topBucket(text: string): i64 {
  try {
    const list = parse(text, { last: 0 });
    if (list.length === 0) return 2;
    const first: Ref<Stmt> = list[0]!;
    const s: Ref<Stmt> = first.kind === "export" ? first.body : first;
    if (s.kind === "import" || s.kind === "importEquals") return 0;
    if (
      s.kind === "typeAlias" ||
      s.kind === "interface" ||
      s.kind === "enum" ||
      s.kind === "class"
    )
      return 1;
    if (s.kind === "let") return 3;
    return 2;
  } catch (_e) {
    return 2;
  }
}

// `kept` with its top-level entries ordered for a standalone file: imports first, then types,
// interfaces, enums and classes, then functions and other declarations, then top-level bindings.
export function orderedState(kept: Ref<ReplState>): ReplState {
  let b0: string[] = [];
  let b1: string[] = [];
  let b2: string[] = [];
  let b3: string[] = [];
  for (const t of kept.top) {
    const bucket = topBucket(t);
    if (bucket === 0) b0.push(t);
    else if (bucket === 1) b1.push(t);
    else if (bucket === 3) b3.push(t);
    else b2.push(t);
  }
  let top: string[] = [];
  for (const t of b0) top.push(t);
  for (const t of b1) top.push(t);
  for (const t of b2) top.push(t);
  for (const t of b3) top.push(t);
  return {
    top,
    bindings: [...kept.bindings],
    awaits: kept.awaits,
    throws: [...kept.throws],
  };
}

// Applies a batch of top-level entries to `kept` without mutating it, replacing any existing
// entries whose declared names are all redeclared by the batch and deduplicating identical lines.
export function mergeTop(
  kept: Ref<ReplState>,
  loaded: Ref<Entry[]>,
): ReplState {
  let next: ReplState = {
    top: [...kept.top],
    bindings: [...kept.bindings],
    awaits: kept.awaits,
    throws: [...kept.throws],
  };
  for (const e of loaded) {
    if (e.names.length > 0) next = without(next, e.names);
    if (!next.top.includes(e.text)) next.top.push(e.text);
  }
  return orderedState(next);
}

// The session written out as a runnable `.fsh` file by `.save`, with top-level declarations
// ordered so imports come first, followed by type/class declarations, functions, constants, and
// `main` holding the kept bindings.
export function savedProgram(kept: Ref<ReplState>): string {
  return program(orderedState(kept), "", "", true, kept.awaits).source;
}

// Rewrites a relative `./` or `../` module specifier in a single import or re-export statement
// from `fromDir` so it resolves to the same target from `toDir`.
export function rewriteRelativeImport(
  text: string,
  fromDir: string,
  toDir: string,
): string {
  let spec: string | undefined = undefined;
  try {
    const list = parse(text, { last: 0 });
    if (list.length !== 1) return text;
    const s: Ref<Stmt> = list[0]!;
    if (s.kind === "import") spec = s.module;
    else if (s.kind === "exportNamed" && s.module !== undefined)
      spec = s.module!;
    else if (s.kind === "exportAll") spec = s.module;
    else if (s.kind === "importEquals" && s.require !== undefined)
      spec = s.require!;
  } catch (_e) {
    return text;
  }
  if (spec === undefined) return text;
  const raw = spec!;
  if (!raw.startsWith("./") && !raw.startsWith("../")) return text;
  const target = resolve(fromDir, raw);
  let rel = relative(toDir, target).replaceAll("\\", "/");
  if (!rel.startsWith("./") && !rel.startsWith("../")) rel = "./" + rel;
  const dq = JSON.stringify(raw);
  const sq = `'${raw}'`;
  const dqAt = text.lastIndexOf(dq);
  const sqAt = text.lastIndexOf(sq);
  if (dqAt >= sqAt && dqAt >= 0) {
    return (
      text.slice(0, dqAt) +
      JSON.stringify(rel) +
      text.slice(dqAt + (dq.length as i64))
    );
  }
  if (sqAt >= 0) {
    return (
      text.slice(0, sqAt) + `'${rel}'` + text.slice(sqAt + (sq.length as i64))
    );
  }
  return text;
}

// Extracts the entries `.load <file>` brings in: drops `main()` and rewrites relative `./` and
// `../` imports in declarations from `fromDir` to `toDir`.
/** @throws {CompileError} */
export function loadEntries(
  text: string,
  fromDir: string,
  toDir: string,
): Entry[] {
  let out: Entry[] = [];
  for (const e of entries(text)) {
    if (isMain(e)) continue;
    if (e.kind === "declaration") {
      out.push({
        kind: e.kind,
        text: rewriteRelativeImport(e.text, fromDir, toDir),
        constant: e.constant,
        awaits: e.awaits,
        names: [...e.names],
      });
    } else {
      out.push(e.clone());
    }
  }
  return out;
}

// Parses `.type <expr>`'s argument as a single expression, accepting a bare object literal such as
// `{ x: 1, y: 2 }` without requiring outer parentheses.
/** @throws {CompileError} */
export function typeExpression(argument: string): Entry | undefined {
  const trimmed = argument.trim();
  if (trimmed === "") return undefined;
  let firstErr: CompileError | undefined = undefined;
  try {
    const list = entries(trimmed);
    if (list.length === 1 && list[0]!.kind === "expression")
      return list[0]!.clone();
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    if (!trimmed.startsWith("{")) throw e;
    firstErr = e;
  }
  if (trimmed.startsWith("{")) {
    try {
      const wrapped = entries(`(${trimmed})`);
      if (wrapped.length === 1 && wrapped[0]!.kind === "expression")
        return wrapped[0]!.clone();
    } catch (_e) {
      if (firstErr !== undefined) throw firstErr;
    }
  }
  return undefined;
}

// `kept` without the lines a line declaring `names` replaces: each whose every name it declares
// again. The line is checked against this, so what it replaces stays when it fails.
export function without(kept: Ref<ReplState>, names: Ref<string[]>): ReplState {
  const stays = (text: string): boolean => {
    if (names.length === 0) return true;
    let declared: string[] = [];
    try {
      for (const e of entries(text)) for (const n of e.names) declared.push(n);
    } catch (_e) {}
    return declared.length === 0 || !declared.every((n) => names.includes(n));
  };
  return {
    top: kept.top.filter((t) => stays(t)),
    bindings: kept.bindings.filter((t) => stays(t)),
    awaits: kept.awaits,
    throws: [...kept.throws],
  };
}

// The program a line is checked or run as: the kept declarations and `above`, then a `main`
// running the kept bindings, when `bound`, and `body`. `at` is where the line's own text starts
// in it, `above` when there is one and `body` otherwise, for placing an error in the line.
export function program(
  kept: Ref<ReplState>,
  above: string,
  body: string,
  bound: boolean,
  awaits: boolean,
): { source: string; at: usize } {
  let source = "";
  for (const t of kept.top) source += t + "\n";
  let at = source.length as usize;
  if (above !== "") source += above + "\n";
  const async = awaits || (bound && kept.awaits);
  const throws =
    kept.throws.length === 0 ? "" : ` throws ${kept.throws.join(" | ")}`;
  source += async
    ? `async function main(): Promise<void>${throws} {\n`
    : `function main(): void${throws} {\n`;
  if (bound) for (const b of kept.bindings) source += b + "\n";
  if (above === "") at = source.length as usize;
  source += body + "\n}\n";
  return { source, at };
}

// The program `fishc run -e` builds from a snippet: as written when it declares its own `main`,
// otherwise its declarations at the top level and every other statement, in order, inside a `main`
// that is async when one of them awaits.
/** @throws {CompileError} */
export function evalProgram(code: string): string {
  const list = entries(code);
  if (list.some((e) => isMain(e))) return code;
  let top: string[] = [];
  let body: string[] = [];
  let awaits = false;
  for (const e of list) {
    if (e.kind === "declaration") top.push(e.text);
    else body.push(e.kind === "expression" ? e.text + ";" : e.text);
    if (e.awaits) awaits = true;
  }
  return program(
    { top, bindings: [], awaits: false, throws: [] },
    "",
    body.join("\n"),
    false,
    awaits,
  ).source;
}

// The errors a check asks `main` to declare, from its message, or none when it asks for nothing.
export function thrownBy(message: string): string[] {
  const head = "'main' must declare 'throws ";
  const end = message.indexOf("' after its return type");
  if (!message.startsWith(head) || end < 0) return [];
  return message.slice(head.length as i64, end).split(" | ");
}

// A string as it prints inside an array or an object, when quoting it needs no thought.
function quoted(s: string): string | undefined {
  for (const c of s)
    if (c < " " || c > "~" || c === "'" || c === "\\") return undefined;
  return `'${s}'`;
}

// A value computed while compiling as `console.log` prints it, or nothing when that isn't certain:
// the line is then built and run, which prints it as any program does. Numbers, booleans and
// strings are certain, and so are short arrays and plain objects of them on one line.
export function shown(
  typing: Ref<Typing>,
  v: Ref<Value>,
  t: Type,
  nested: boolean,
): string | undefined {
  const of: Type =
    typeof t !== "string" && typing.kindOf(t) === "literal"
      ? typeof v === "string"
        ? "string"
        : typeof v === "boolean"
          ? "boolean"
          : "i64"
      : t;
  if (typeof v === "string")
    return of !== "string" ? undefined : nested ? quoted(v) : v;
  if (typeof v === "boolean") return of === "boolean" ? String(v) : undefined;
  if (typeof v === "bigint")
    return of === "bigint"
      ? `${v}n`
      : typeof of === "string" && /^[iu](8|16|32|64|128|size)$/.test(of)
        ? `${v}`
        : undefined;
  if (typeof v === "number")
    return of !== "f64" && of !== "f32"
      ? undefined
      : v === 0.0 && 1.0 / v < 0.0
        ? "-0"
        : `${v}`;
  if (typeof of === "string") return undefined;
  const r = typing.rec(of);
  if (isItems(v) && r.kind === "array") {
    if (v.items.length > 6) return undefined;
    let parts: string[] = [];
    for (const item of v.items) {
      const part = shown(typing, item, r.element, true);
      if (part === undefined) return undefined;
      parts.push(part);
    }
    const line = parts.length === 0 ? "[]" : `[ ${parts.join(", ")} ]`;
    return line.length > 72 ? undefined : line;
  }
  if (isRecord(v) && r.kind === "object" && r.tuple !== true) {
    if (nested) return undefined;
    let parts: string[] = [];
    for (const f of r.fields) {
      const held = v.fields.get(f.name);
      if (
        held === undefined ||
        f.optional !== undefined ||
        !/^[A-Za-z_$][\w$]*$/.test(f.name)
      )
        return undefined;
      const part = shown(typing, held, f.type, true);
      if (part === undefined) return undefined;
      parts.push(`${f.name}: ${part}`);
    }
    const line = parts.length === 0 ? "{}" : `{ ${parts.join(", ")} }`;
    return line.length > 72 ? undefined : line;
  }
  return undefined;
}

// The statements that print the value bound to REPL_VALUE, of type `t`, in a richer form than
// `console.log`'s, for a notebook: `mark` and the form's name on a line, then an `Html`'s markup, an
// array of bytes in base64 for the kernel to show when it holds an image, or an array of objects or
// class instances as a table, its columns' names then a line per row, each a JSON array of the
// fields whose values print as text. Empty when the type has no richer form.
export function richCode(checked: Mut<Checked>, t: Type, mark: string): string {
  const head = (kind: string): string =>
    `console.log(${JSON.stringify(mark + kind)});\n`;
  if (typeof t === "string") return "";
  const kind = checked.tables.typing.kindOf(t);
  if (kind === "class") {
    const shown = checked.tables.typing.show(t);
    if (
      shown === "Html" &&
      membersOf(checked, t, 0).some(
        (m) => m.kind === "method" && m.name === "toString",
      )
    )
      return head("html") + `console.log(${REPL_VALUE}.toString());`;
    if (
      shown === "Chart" &&
      membersOf(checked, t, 0).some(
        (m) => m.kind === "method" && m.name === "toSvg",
      )
    )
      return head("svg") + `console.log(${REPL_VALUE}.toSvg());`;
    return "";
  }
  const r = checked.tables.typing.rec(t);
  if (r.kind !== "array") return "";
  const element: Type = r.element;
  if (element === "u8")
    return head("image") + `console.log(${REPL_VALUE}.toBase64());`;
  if (typeof element === "string") return "";
  const of = checked.tables.typing.rec(element);
  if (of.kind !== "class" && (of.kind !== "object" || of.tuple === true))
    return "";
  let columns: string[] = [];
  let cells: string[] = [];
  for (const m of membersOf(checked, element, 0)) {
    if (
      m.kind !== "field" ||
      m.type === undefined ||
      !/^[A-Za-z_$][\w$]*$/.test(m.name) ||
      !printable(checked.tables.typing, m.type!)
    )
      continue;
    columns.push(m.name);
    cells.push("`${__replRow." + m.name + "}`");
  }
  if (columns.length === 0) return "";
  return (
    head("table") +
    `console.log(${JSON.stringify(JSON.stringify(columns))});\nfor (const __replRow of ${REPL_VALUE}) console.log(JSON.stringify([${cells.join(", ")}]));`
  );
}

// Whether a template literal prints a value of type `t` as text: a number, string, boolean or
// bigint, or a literal of one.
function printable(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string")
    return t !== "void" && t !== "null" && t !== "never";
  return typing.kindOf(t) === "literal";
}
