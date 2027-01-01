// Extract function: the statements a selection covers moved into a new top-level function and
// called in their place. Each parameter's mode comes from what the check knows of its variable in
// the selection, since trying modes against the checker can't choose them: a by-value parameter
// for a counter the selection increments checks, and the caller's counter never changes.
import type { Arenas, InstanceId, LocalId } from "./arenas.fsh";
import { CompileError, shown, written, type BorrowEvent } from "./diag.fsh";
import { type Kept } from "./incremental.fsh";
import { cachedSession } from "./mathlib.fsh";
import { forEachChild, walk } from "./nodes.fsh";
import { parse, type Expr, type ObjectProp, type Stmt } from "./parser.fsh";
import { Queries } from "./queries.fsh";
import type { LiteralType, Type, Typing } from "./typing.fsh";

// The function or method a selection is in; `top` is where the top-level declaration holding it ends.
type Within = {
  start: usize;
  end: usize;
  async: boolean;
  generic: boolean;
  top: usize;
};
// The whole statements of one statement list a selection covers.
type Run = { start: usize; end: usize; within: Within };
type Span = { start: usize; end: usize };

// How a variable is handed to the extracted function: `Mut<T>`, owned `T`, `T` copied, `Ref<T>`,
// or as its own type when it already is a reference.
type Mode = "mut" | "owned" | "copy" | "ref" | "as";
type Input = { name: string; type: string; mode: Mode; first: usize };

// The edit: the statements from `start` to `end` replaced by `call`, and `added`, the new function,
// inserted at `at`, past them.
export type Extraction = {
  name: string;
  start: usize;
  end: usize;
  call: string;
  at: usize;
  added: string;
};

// What a selection's statements hold that decides whether and how they can be extracted.
type Scan = {
  closures: Span[];
  loops: Span[];
  breakables: Span[];
  caught: Span[];
  leaves: { start: usize; what: string; jump: boolean }[];
  awaits: usize[];
  writes: usize[];
  self: boolean;
};

const REFUSED_SELECTION =
  "select whole statements inside a function or method to extract them";

// The run of statements in `list` the selection `start` to `end` overlaps, or the run inside the
// one statement it lies within.
function runIn(
  list: Ref<Stmt[]>,
  start: usize,
  end: usize,
  within: Ref<Within | undefined>,
): Run | undefined {
  let first: i64 = -1;
  let last: i64 = -1;
  for (let i: usize = 0; i < list.length; i++) {
    if (list[i]!.end <= start || list[i]!.start >= end) continue;
    if (first < 0) first = i as i64;
    last = i as i64;
  }
  if (first < 0) return undefined;
  if (first === last) {
    const inner = runInStmt(list[first as usize]!, start, end, within);
    if (inner !== undefined) return inner;
  }
  if (within === undefined) return undefined;
  return {
    start: list[first as usize]!.start,
    end: list[last as usize]!.end,
    within: within!.clone(),
  };
}

// The run inside `list` when the selection lies within its statements.
function inside(
  list: Ref<Stmt[]>,
  start: usize,
  end: usize,
  within: Ref<Within | undefined>,
): Run | undefined {
  if (
    list.length === 0 ||
    start < list[0]!.start ||
    end > list[list.length - 1]!.end
  )
    return undefined;
  return runIn(list, start, end, within);
}

function topOf(within: Ref<Within | undefined>, end: usize): usize {
  return within === undefined ? end : within!.top;
}

function runInStmt(
  s: Ref<Stmt>,
  start: usize,
  end: usize,
  within: Ref<Within | undefined>,
): Run | undefined {
  if (s.kind === "export") return runInStmt(s.body, start, end, within);
  if (s.kind === "exportDefault")
    return s.declaration === undefined
      ? undefined
      : runInStmt(s.declaration!, start, end, within);
  if (s.kind === "function") {
    if (s.body === undefined) return undefined;
    const generic =
      s.typeParams.length > 0 || (within !== undefined && within!.generic);
    return inside(s.body!, start, end, {
      start: s.start,
      end: s.end,
      async: s.async,
      generic,
      top: topOf(within, s.end),
    });
  }
  if (s.kind === "class") {
    for (const m of s.members) {
      if (start < m.start || end > m.end) continue;
      const top = topOf(within, s.end);
      if (m.kind === "method" && m.body !== undefined) {
        const generic = s.typeParams.length > 0 || m.typeParams.length > 0;
        return inside(m.body!, start, end, {
          start: m.start,
          end: m.end,
          async: m.modifiers.includes("async"),
          generic,
          top,
        });
      }
      if (m.kind === "constructor" && m.body !== undefined)
        return inside(m.body!, start, end, {
          start: m.start,
          end: m.end,
          async: false,
          generic: s.typeParams.length > 0,
          top,
        });
      if ((m.kind === "get" || m.kind === "set") && m.body !== undefined)
        return inside(m.body!, start, end, {
          start: m.start,
          end: m.end,
          async: false,
          generic: s.typeParams.length > 0,
          top,
        });
      return undefined;
    }
    return undefined;
  }
  if (within === undefined) return undefined;
  if (s.kind === "block" || s.kind === "comptime" || s.kind === "unsafe")
    return inside(s.body, start, end, within);
  if (s.kind === "if")
    return (
      inside(s.then, start, end, within) ??
      (s.else === undefined ? undefined : inside(s.else!, start, end, within))
    );
  if (
    s.kind === "while" ||
    s.kind === "doWhile" ||
    s.kind === "for" ||
    s.kind === "forIn" ||
    s.kind === "forOf"
  )
    return inside(s.body, start, end, within);
  if (s.kind === "labeled") return runInStmt(s.body, start, end, within);
  if (s.kind === "try") {
    const found = inside(s.block, start, end, within);
    if (found !== undefined) return found;
    if (s.handler !== undefined) {
      const caught = inside(s.handler!, start, end, within);
      if (caught !== undefined) return caught;
    }
    return s.finalizer === undefined
      ? undefined
      : inside(s.finalizer!, start, end, within);
  }
  if (s.kind === "switch") {
    for (const c of s.cases) {
      const found = inside(c.body, start, end, within);
      if (found !== undefined) return found;
    }
  }
  return undefined;
}

// The selection with the whitespace at its ends left off.
function trimmed(text: string, start: usize, end: usize): Span {
  const picked = text.slice(start as i64, end as i64);
  const lead = picked.length - picked.trimStart().length;
  const trail = picked.length - picked.trimEnd().length;
  return lead + trail >= picked.length
    ? { start, end: start }
    : { start: start + lead, end: end - trail };
}

// The statements the selection covers in `text`, or why there are none.
function runOf(
  program: Ref<Stmt[]>,
  text: string,
  start: usize,
  end: usize,
): Run | string {
  let at = trimmed(text, start, end);
  // A statement's span ends before its `;`, so a selection through the `;` is the statement, and
  // the run takes the `;` along.
  if (
    at.end > at.start &&
    text.slice((at.end as i64) - 1, at.end as i64) === ";"
  )
    at.end -= 1;
  if (at.end <= at.start) return REFUSED_SELECTION;
  const found = runIn(program, at.start, at.end, undefined);
  if (found === undefined) return REFUSED_SELECTION;
  let run: Run = found!;
  if (text.slice(run.end as i64, (run.end as i64) + 1) === ";") run.end += 1;
  return run;
}

// Whether a selection covers statements a function could be extracted from, read from the parse
// alone, so an editor can offer the action without checking anything.
export function extractable(text: string, start: usize, end: usize): boolean {
  try {
    return (
      typeof runOf(parse(text, { last: 0 }), text, start, end) !== "string"
    );
  } catch (e) {
    return false;
  }
}

// The variable a place is rooted at, by its name's node id.
function rootOf(e: Ref<Expr>): usize | undefined {
  if (e.kind === "ident") return e.id;
  if (e.kind === "member" || e.kind === "index") return rootOf(e.object);
  if (e.kind === "nonNull") return rootOf(e.expr);
  return undefined;
}

// The name a place's text starts with, as `cart` in `cart.items[0]`.
function leadingName(text: string): string {
  let n: usize = 0;
  while (
    n < text.length &&
    /[A-Za-z0-9_$]/.test(text.slice(n as i64, (n + 1) as i64))
  )
    n++;
  return text.slice(0, n as i64);
}

function covers(spans: Ref<Span[]>, at: usize): boolean {
  return spans.some((s) => s.start <= at && at < s.end);
}

// What the statements from `run.start` to `run.end` hold.
function scanned(program: Ref<Stmt[]>, run: Ref<Run>): Scan {
  let scan: Scan = {
    closures: [],
    loops: [],
    breakables: [],
    caught: [],
    leaves: [],
    awaits: [],
    writes: [],
    self: false,
  };
  walk({ of: "stmts", node: program }, (n) => {
    if (n.of === "expr") {
      const e: Ref<Expr> = n.node;
      if (e.start < run.start || e.end > run.end) return;
      if (e.kind === "function" || e.kind === "arrow")
        scan.closures.push({ start: e.start, end: e.end });
      else if (e.kind === "this" || e.kind === "super") scan.self = true;
      else if (e.kind === "unary" && e.op === "await")
        scan.awaits.push(e.start);
      else if (e.kind === "yield")
        scan.leaves.push({ start: e.start, what: "'yield'", jump: false });
      else if (e.kind === "assign") {
        const root = rootOf(e.target);
        if (root !== undefined) scan.writes.push(root!);
      } else if (e.kind === "update") {
        const root = rootOf(e.operand);
        if (root !== undefined) scan.writes.push(root!);
      }
    } else if (n.of === "stmt") {
      const s: Ref<Stmt> = n.node;
      if (s.start < run.start || s.end > run.end) return;
      if (s.kind === "let" && s.keyword === "await using")
        scan.awaits.push(s.start);
      if (s.kind === "return")
        scan.leaves.push({ start: s.start, what: "'return'", jump: false });
      else if (s.kind === "break" || s.kind === "continue")
        scan.leaves.push({
          start: s.start,
          what: `'${s.kind}'`,
          jump: s.label === undefined,
        });
      else if (
        s.kind === "while" ||
        s.kind === "doWhile" ||
        s.kind === "for" ||
        s.kind === "forIn" ||
        s.kind === "forOf"
      ) {
        scan.loops.push({ start: s.start, end: s.end });
        scan.breakables.push({ start: s.start, end: s.end });
        if (s.kind === "forOf" && s.await) scan.awaits.push(s.start);
        if (s.kind === "forOf" && s.mutable === true) {
          const root = rootOf(s.right);
          if (root !== undefined) scan.writes.push(root!);
        }
      } else if (s.kind === "switch")
        scan.breakables.push({ start: s.start, end: s.end });
      else if (
        s.kind === "try" &&
        s.handler !== undefined &&
        s.block.length > 0
      )
        scan.caught.push({
          start: s.block[0]!.start,
          end: s.block[s.block.length - 1]!.end,
        });
    }
  });
  return scan;
}

// Why the scanned statements can't leave their place for a function of their own, if they can't.
function refusal(scan: Ref<Scan>, within: Ref<Within>): string | undefined {
  if (within.generic)
    return "extracting from a generic function or class isn't supported yet";
  if (scan.self)
    return "the selection uses 'this'; extracting from a method's own members isn't supported yet";
  for (const leave of scan.leaves) {
    if (covers(scan.closures, leave.start)) continue;
    // An unlabeled `break` or `continue` inside a loop the selection holds stays inside it.
    if (
      leave.jump &&
      covers(
        leave.what === "'continue'" ? scan.loops : scan.breakables,
        leave.start,
      )
    )
      continue;
    return `the selection leaves with ${leave.what}, which a call of the extracted function couldn't do`;
  }
  return undefined;
}

// A type as the program's names write it, a literal's widened to its base type so the parameter
// takes any value of the variable's kind.
function typeText(typing: Ref<Typing>, kept: Ref<Kept>, t: Type): string {
  if (typeof t !== "string" && typing.kindOf(t) === "literal") {
    const value = typing.rec(t as LiteralType).value;
    if (typing.rec(t as LiteralType).owner === undefined)
      return typeof value === "string"
        ? "string"
        : typeof value === "boolean"
          ? "boolean"
          : "i64";
  }
  return shown(
    written(typing.show(t), kept.checked.tables.names),
    kept.checked.tables.names,
  );
}

function copies(typing: Ref<Typing>, t: Type): boolean {
  return typeof t === "string" || typing.kindOf(t) === "literal";
}

// A clean check of `path` with `open` read before the disk; `logging` keeps the move checker's log.
/** @throws {CompileError | Error | IoError} */
export function checkedWith(
  path: string,
  open: Ref<Map<string, string>>,
  logging: boolean,
): Kept {
  let session = cachedSession();
  session.checkCache = false;
  if (logging) session.borrows = [];
  let looked: string[] = [];
  return new Queries(path, undefined, open.clone(), true).checked(
    session,
    looked,
    undefined,
  );
}

function firstError(e: Ref<CompileError>): CompileError {
  return e.errors.length > 0 ? e.errors[0]!.clone() : e.clone();
}

function paramText(p: Ref<Input>): string {
  if (p.mode === "mut") return `${p.name}: Mut<${p.type}>`;
  if (p.mode === "ref") return `${p.name}: Ref<${p.type}>`;
  return `${p.name}: ${p.type}`;
}

// The statements from `start` to `end`, indented as a function body is.
function body(text: string, start: usize, end: usize): string {
  const lineStart =
    start === 0
      ? 0
      : ((text.lastIndexOf("\n", (start as i64) - 1) + 1) as usize);
  const indent = text.slice(lineStart as i64, start as i64);
  const lead = indent.trim() === "" ? indent : "";
  const lines = text.slice(start as i64, end as i64).split("\n");
  let out: string[] = [];
  for (let i: usize = 0; i < lines.length; i++) {
    const line =
      i > 0 && lead.length > 0 && lines[i]!.startsWith(lead)
        ? lines[i]!.slice(lead.length as i64)
        : lines[i]!;
    out.push(line.trim() === "" ? "" : `  ${line}`);
  }
  return out.join("\n");
}

// The extraction of the statements the selection `start` to `end` covers in `text`, the file at
// `path`, with `open` holding unsaved files by path, or why it can't be made.
/** @throws {Error | IoError} */
export function extractFunction(
  path: string,
  text: string,
  open: Ref<Map<string, string>>,
  start: usize,
  end: usize,
): Extraction | string {
  let program: Stmt[] = [];
  try {
    program = parse(text, { last: 0 });
  } catch (e) {
    return "the file doesn't parse; fix its errors first";
  }
  const found = runOf(program, text, start, end);
  if (typeof found === "string") return found;
  const run: Run = found;
  const scan = scanned(program, run);
  const refused = refusal(scan, run.within);
  if (refused !== undefined) return refused!;

  let current = open.clone();
  current.set(path, text);
  let kept: Kept | undefined = undefined;
  try {
    kept = checkedWith(path, current, true);
  } catch (e) {
    if (e instanceof CompileError)
      return "the file has errors; fix them before extracting a function";
    throw e;
  }
  const checked: Ref<Kept> = kept!;
  const arenas: Ref<Arenas> = checked.checked.tables.arenas;
  const typing: Ref<Typing> = checked.checked.tables.typing;
  const fn = run.within;

  // Each variable the function's instances name: where it is declared, its first use in the
  // selection, whether it is used after it, and the variable each name node is.
  let declAt = new Map<LocalId, usize>();
  let firstUse = new Map<LocalId, usize>();
  let usedAfter = new Set<LocalId>();
  let byNode = new Map<usize, LocalId>();
  let throws: string[] = [];
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const instance = arenas.instanceOf(i as InstanceId);
    for (const [node, named] of instance.locals.entries()) {
      if (node.start < fn.start || node.end > fn.end) continue;
      // A closure's stand-in for a variable it captures is that variable.
      let local = named;
      const captured =
        instance.captures === undefined
          ? undefined
          : instance.captures!.get(named);
      if (captured !== undefined && captured! !== "this")
        local = captured! as LocalId;
      byNode.set(node.id, local);
      if (checked.checked.tables.declarations.has(node.id)) {
        declAt.set(local, node.start);
        continue;
      }
      if (node.start >= run.start && node.end <= run.end) {
        const was = firstUse.get(local);
        if (was === undefined || node.start < was!)
          firstUse.set(local, node.start);
      } else if (node.start >= run.end) usedAfter.add(local);
    }
    for (const [at, raised] of instance.raises.entries()) {
      if (
        at.start < run.start ||
        at.end > run.end ||
        covers(scan.caught, at.start) ||
        covers(scan.closures, at.start)
      )
        continue;
      const shownType = typeText(typing, checked, raised.from);
      if (!throws.includes(shownType)) throws.push(shownType);
    }
  }

  let changed = new Set<LocalId>();
  for (const id of scan.writes) {
    const local = byNode.get(id);
    if (local !== undefined) changed.add(local!);
  }
  // The names the selection moves out of, from the move checker's log.
  let moved = new Set<string>();
  const logged: Ref<BorrowEvent[] | undefined> =
    checked.checked.tables.session.borrows;
  if (logged !== undefined) {
    for (const b of logged) {
      if (b.kind === "move" && b.start >= run.start && b.end <= run.end)
        moved.add(leadingName(text.slice(b.start as i64, b.end as i64)));
    }
  }

  let inputs: Input[] = [];
  let outputs: string[] = [];
  let outputMutable = false;
  for (const [local, first] of firstUse) {
    const decl = declAt.get(local);
    if (decl === undefined || (decl! >= run.start && decl! < run.end)) continue;
    const l = arenas.localOf(local);
    const t = l.type;
    const type = typeText(typing, checked, t);
    let mode: Mode = "ref";
    if (typeof t !== "string" && typing.kindOf(t) === "ref") mode = "as";
    else if (changed.has(local)) mode = "mut";
    else if (moved.has(l.name)) mode = "owned";
    else if (copies(typing, t)) mode = "copy";
    inputs.push({ name: l.name, type, mode, first });
  }
  for (const [local, decl] of declAt) {
    if (decl < run.start || decl >= run.end || !usedAfter.has(local)) continue;
    const l = arenas.localOf(local);
    if (!outputs.includes(l.name)) outputs.push(l.name);
    outputMutable = l.mutable;
  }
  if (outputs.length > 1)
    return `the selection declares ${outputs.map((o) => `'${o}'`).join(" and ")}, used after it; extracting more than one value isn't supported yet`;
  let names = new Set<string>();
  for (const p of inputs) names.add(p.name);
  if (names.size < inputs.length)
    return "the selection uses two variables of the same name; rename one to extract it";
  inputs.sort((a, b) => (a.first < b.first ? -1 : a.first > b.first ? 1 : 0));

  let name = "extracted";
  for (let n: usize = 2; text.includes(name); n++) name = `extracted${n}`;
  const async = scan.awaits.some((at) => !covers(scan.closures, at));
  const output = outputs.length === 1 ? outputs[0]! : undefined;

  // The edit, checked; a `Ref` parameter the extracted function changes through becomes a `Mut`,
  // as the move checker's log calls a mutating method's receiver a shared loan.
  for (let round: usize = 0; round <= inputs.length; round++) {
    const head = `${async ? "async " : ""}function ${name}(${inputs.map((p) => paramText(p)).join(", ")})${throws.length > 0 ? ` throws ${throws.join(" | ")}` : ""} {`;
    const returned = output === undefined ? "" : `\n  return ${output!};`;
    const added = `\n\n${head}\n${body(text, run.start, run.end)}${returned}\n}`;
    const bound =
      output === undefined
        ? ""
        : `${outputMutable ? "let" : "const"} ${output!} = `;
    const call = `${bound}${async ? "await " : ""}${name}(${inputs.map((p) => p.name).join(", ")});`;
    const at = fn.top;
    const edited =
      text.slice(0, run.start as i64) +
      call +
      text.slice(run.end as i64, at as i64) +
      added +
      text.slice(at as i64);
    const addedAt = run.start + call.length + (at - run.end);
    let files = open.clone();
    files.set(path, edited);
    try {
      const _clean = checkedWith(path, files, false);
      return { name, start: run.start, end: run.end, call, at, added };
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      const first = firstError(e);
      const upgraded =
        first.code === "E0206" &&
        first.start >= addedAt &&
        first.end <= addedAt + added.length
          ? inputs.findIndex(
              (p) =>
                p.mode === "ref" &&
                p.name ===
                  leadingName(
                    edited.slice(first.start as i64, first.end as i64),
                  ),
            )
          : -1;
      if (upgraded < 0)
        return `the extracted function wouldn't check: ${shown(first.message, first.names)}`;
      inputs[upgraded as usize]!.mode = "mut";
    }
  }
  return "the extracted function wouldn't check";
}

// A single text replacement in a file, by byte offset.
export type TextEdit = {
  start: usize;
  end: usize;
  text: string;
};

// The edit pulling an expression into a `const` declaration before its enclosing statement.
export type VarExtraction = {
  name: string;
  insertAt: usize;
  declaration: string;
  start: usize;
  end: usize;
  replacement: string;
};

// The edits putting a `const` variable's initializer back at its uses and removing its declaration.
export type VarInline = {
  name: string;
  edits: TextEdit[];
};

const REFUSED_VAR_EXTRACT =
  "select an expression inside a statement block to extract it into a variable";
const REFUSED_VAR_INLINE =
  "select a const variable or a reference to one to inline it";

// Whether `text` between `after` and `before` contains an opening brace `{`, distinguishing a
// braced block from a braceless single-statement body like `if (c) return a + b;`.
function hasOpenBrace(text: string, after: usize, before: usize): boolean {
  if (after >= before) return false;
  return text.slice(after as i64, before as i64).includes("{");
}

// Leading whitespace on the line holding byte offset `at`.
function lineIndent(text: string, at: usize): string {
  const lineStart =
    at === 0 ? 0 : ((text.lastIndexOf("\n", (at as i64) - 1) + 1) as usize);
  const prefix = text.slice(lineStart as i64, at as i64);
  let n: usize = 0;
  while (
    n < prefix.length &&
    (prefix.slice(n as i64, (n + 1) as i64) === " " ||
      prefix.slice(n as i64, (n + 1) as i64) === "\t")
  )
    n++;
  return prefix.slice(0, n as i64);
}

// Whether an expression is an assignable/borrowable place rather than a fresh rvalue.
function isPlace(e: Ref<Expr>): boolean {
  if (e.kind === "ident" || e.kind === "this") return true;
  if (e.kind === "member" || e.kind === "index") return isPlace(e.object);
  if (e.kind === "nonNull") return isPlace(e.expr);
  return false;
}

// Whether an expression is syntactically pure (no calls, allocations, writes, throws, or pauses).
// When `callSites` is provided, property reads recorded as getter calls are also treated as impure.
function isPureExpr(e: Ref<Expr>, callSites: Ref<Set<string>>): boolean {
  if (
    e.kind === "call" ||
    e.kind === "new" ||
    e.kind === "tagged" ||
    e.kind === "assign" ||
    e.kind === "update" ||
    e.kind === "yield" ||
    e.kind === "throw" ||
    e.kind === "import" ||
    e.kind === "unsafe" ||
    e.kind === "pipe"
  )
    return false;
  if (e.kind === "unary" && (e.op === "await" || e.op === "delete"))
    return false;
  if (e.kind === "member" && callSites.has(`${e.start}:${e.end}`)) return false;
  // A closure or function literal doesn't run its body when created.
  if (e.kind === "arrow" || e.kind === "function" || e.kind === "class")
    return true;
  let pure = true;
  forEachChild({ of: "expr", node: e }, (child) => {
    if (!pure) return;
    if (child.of === "expr") {
      if (!isPureExpr(child.node, callSites)) pure = false;
    } else if (child.of === "objectProp") {
      const p: Ref<ObjectProp> = child.node;
      if (p.kind === "property") {
        if (typeof p.key !== "string" && !isPureExpr(p.key, callSites))
          pure = false;
        if (pure && !isPureExpr(p.value, callSites)) pure = false;
      } else if (p.kind === "spread") {
        if (!isPureExpr(p.value, callSites)) pure = false;
      } else if (p.kind === "shorthand" && p.default !== undefined) {
        if (!isPureExpr(p.default!, callSites)) pure = false;
      }
    } else if (child.of === "matchArm") {
      if (
        child.node.guard !== undefined &&
        !isPureExpr(child.node.guard!, callSites)
      )
        pure = false;
      if (child.node.body.kind === "block") pure = false;
      else if (pure && !isPureExpr(child.node.body, callSites)) pure = false;
    }
  });
  return pure;
}

// Whether an expression contains a pause or control-flow transfer (`await`, `yield`, `throw`)
// outside nested closures.
function hasControlTransfer(e: Ref<Expr>): boolean {
  if (
    e.kind === "yield" ||
    e.kind === "throw" ||
    (e.kind === "unary" && e.op === "await")
  )
    return true;
  if (e.kind === "arrow" || e.kind === "function") return false;
  let found = false;
  forEachChild({ of: "expr", node: e }, (child) => {
    if (!found && child.of === "expr" && hasControlTransfer(child.node))
      found = true;
  });
  return found;
}

// Whether an expression references `this` or `super` outside nested `function` declarations/exprs.
function usesThis(e: Ref<Expr>): boolean {
  if (e.kind === "this" || e.kind === "super") return true;
  if (e.kind === "function" || e.kind === "class") return false;
  let found = false;
  forEachChild({ of: "expr", node: e }, (child) => {
    if (!found && child.of === "expr" && usesThis(child.node)) found = true;
  });
  return found;
}

// What the AST search finds for a selected expression to extract: the statement to insert before,
// the expression's span, whether it is pure, and any reason it can't be hoisted there.
type ExprTarget = {
  stmtStart: usize;
  exprStart: usize;
  exprEnd: usize;
  exprText: string;
  place: boolean;
  pure: boolean;
  crossedBranch: boolean;
  hasControl: boolean;
};

// Strips one layer of balanced outer parentheses around `at` when the user selected `(a + b)`.
function unwrapParens(text: string, at: Span): Span {
  let s = at.start;
  let e = at.end;
  while (
    e > s + 1 &&
    text.slice(s as i64, (s + 1) as i64) === "(" &&
    text.slice((e as i64) - 1, e as i64) === ")"
  ) {
    let depth: i64 = 0;
    let balanced = true;
    for (let i: usize = s; i < e - 1; i++) {
      const ch = text.slice(i as i64, (i + 1) as i64);
      if (ch === "(") depth++;
      else if (ch === ")") {
        depth--;
        if (depth === 0) {
          balanced = false;
          break;
        }
      }
    }
    if (!balanced) break;
    const inner = trimmed(text, s + 1, e - 1);
    if (inner.end <= inner.start) break;
    s = inner.start;
    e = inner.end;
  }
  return { start: s, end: e };
}

// Whether an expression is part of an optional chain (`?.`), so subsequent indexing or call
// arguments are skipped when the receiver is nullish.
function hasOptionalChain(e: Ref<Expr>): boolean {
  if (e.kind === "member" || e.kind === "index")
    return e.optional || hasOptionalChain(e.object);
  if (e.kind === "call") return e.optional || hasOptionalChain(e.callee);
  if (e.kind === "nonNull") return hasOptionalChain(e.expr);
  return false;
}

function isMutableLocal(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  lid: LocalId,
): boolean {
  const l = arenas.localOf(lid);
  if (l.mutable) return true;
  if (typeof l.type !== "string") {
    const r = typing.recRef(l.type);
    if (r.kind === "ref" && r.mutable) return true;
  }
  return false;
}

function searchExprTarget(
  stmtStart: usize,
  sel: Ref<Span>,
  text: string,
  e: Ref<Expr>,
  crossedBranch: boolean,
  invalidReason: string | undefined,
): ExprTarget | string | undefined {
  if (sel.start < e.start || sel.end > e.end) return undefined;
  if (e.start === sel.start && e.end === sel.end) {
    if (invalidReason !== undefined) return invalidReason!;
    if (
      e.kind === "spread" ||
      e.kind === "super" ||
      e.kind === "privateName" ||
      e.kind === "topic" ||
      e.kind === "destructure"
    )
      return "that expression can't be extracted into a variable";
    return {
      stmtStart,
      exprStart: e.start,
      exprEnd: e.end,
      exprText: text.slice(e.start as i64, e.end as i64),
      place: isPlace(e),
      pure: isPureExpr(e, new Set<string>()),
      crossedBranch,
      hasControl: hasControlTransfer(e),
    };
  }

  // Do not hoist out of closures, function expressions, or class expressions.
  if (e.kind === "arrow") {
    if (!Array.isArray(e.body)) {
      if (sel.start >= e.body.start && sel.end <= e.body.end)
        return "can't extract a variable from an expression-bodied arrow function";
    }
    return undefined;
  }
  if (e.kind === "function" || e.kind === "class") return undefined;

  if (e.kind === "assign") {
    const t = searchExprTarget(
      stmtStart,
      sel,
      text,
      e.target,
      crossedBranch,
      "can't extract the left-hand side of an assignment",
    );
    if (t !== undefined) return t;
    const branch =
      crossedBranch || e.op === "&&=" || e.op === "||=" || e.op === "??=";
    return searchExprTarget(
      stmtStart,
      sel,
      text,
      e.value,
      branch,
      invalidReason,
    );
  }
  if (e.kind === "update")
    return searchExprTarget(
      stmtStart,
      sel,
      text,
      e.operand,
      crossedBranch,
      "can't extract the operand of an update expression",
    );
  if (e.kind === "binary") {
    const l = searchExprTarget(
      stmtStart,
      sel,
      text,
      e.left,
      crossedBranch,
      invalidReason,
    );
    if (l !== undefined) return l;
    const branch =
      crossedBranch || e.op === "&&" || e.op === "||" || e.op === "??";
    return searchExprTarget(
      stmtStart,
      sel,
      text,
      e.right,
      branch,
      invalidReason,
    );
  }
  if (e.kind === "conditional") {
    return (
      searchExprTarget(
        stmtStart,
        sel,
        text,
        e.cond,
        crossedBranch,
        invalidReason,
      ) ??
      searchExprTarget(stmtStart, sel, text, e.then, true, invalidReason) ??
      searchExprTarget(stmtStart, sel, text, e.else, true, invalidReason)
    );
  }
  if (e.kind === "match") {
    const subj = searchExprTarget(
      stmtStart,
      sel,
      text,
      e.subject,
      crossedBranch,
      invalidReason,
    );
    if (subj !== undefined) return subj;
    for (const arm of e.arms) {
      if (arm.guard !== undefined) {
        const g = searchExprTarget(
          stmtStart,
          sel,
          text,
          arm.guard!,
          true,
          invalidReason,
        );
        if (g !== undefined) return g;
      }
      if (arm.body.kind !== "block") {
        const b = searchExprTarget(
          stmtStart,
          sel,
          text,
          arm.body,
          true,
          invalidReason,
        );
        if (b !== undefined) return b;
      }
    }
    return undefined;
  }
  if (e.kind === "index") {
    const obj = searchExprTarget(
      stmtStart,
      sel,
      text,
      e.object,
      crossedBranch,
      invalidReason,
    );
    if (obj !== undefined) return obj;
    const branch = crossedBranch || e.optional || hasOptionalChain(e.object);
    return searchExprTarget(
      stmtStart,
      sel,
      text,
      e.index,
      branch,
      invalidReason,
    );
  }
  if (e.kind === "call") {
    if (e.callee.kind !== "super") {
      const callee = searchExprTarget(
        stmtStart,
        sel,
        text,
        e.callee,
        crossedBranch,
        invalidReason,
      );
      if (callee !== undefined) return callee;
    }
    const branch = crossedBranch || e.optional || hasOptionalChain(e.callee);
    for (const a of e.args) {
      const hit = searchExprTarget(
        stmtStart,
        sel,
        text,
        a,
        branch,
        invalidReason,
      );
      if (hit !== undefined) return hit;
    }
    return undefined;
  }
  let found: ExprTarget | string | undefined = undefined;
  forEachChild({ of: "expr", node: e }, (child) => {
    if (found !== undefined) return;
    if (child.of === "expr")
      found = searchExprTarget(
        stmtStart,
        sel,
        text,
        child.node,
        crossedBranch,
        invalidReason,
      );
    else if (child.of === "objectProp") {
      const p: Ref<ObjectProp> = child.node;
      if (p.kind === "property") {
        if (typeof p.key !== "string")
          found = searchExprTarget(
            stmtStart,
            sel,
            text,
            p.key,
            crossedBranch,
            invalidReason,
          );
        if (found === undefined)
          found = searchExprTarget(
            stmtStart,
            sel,
            text,
            p.value,
            crossedBranch,
            invalidReason,
          );
      } else if (p.kind === "spread")
        found = searchExprTarget(
          stmtStart,
          sel,
          text,
          p.value,
          crossedBranch,
          invalidReason,
        );
      else if (p.kind === "shorthand" && p.default !== undefined)
        found = searchExprTarget(
          stmtStart,
          sel,
          text,
          p.default!,
          crossedBranch,
          invalidReason,
        );
    }
  });
  return found;
}

// Locates the exact expression matching `sel` inside `stmt`, tracking whether hoisting to `stmt`
// would cross a short-circuit/branch boundary, a closure boundary, or an invalid position.
function findExprInStmt(
  stmt: Ref<Stmt>,
  sel: Ref<Span>,
  text: string,
): ExprTarget | string | undefined {
  // Only search the expression parts directly evaluated by `stmt` before its sub-statements.
  if (stmt.kind === "expr")
    return searchExprTarget(stmt.start, sel, text, stmt.expr, false, undefined);
  if (stmt.kind === "let") {
    for (const d of stmt.declarations) {
      if (d.init !== undefined) {
        const hit = searchExprTarget(
          stmt.start,
          sel,
          text,
          d.init!,
          false,
          undefined,
        );
        if (hit !== undefined) return hit;
      }
    }
    return undefined;
  }
  if (stmt.kind === "return")
    return stmt.value === undefined
      ? undefined
      : searchExprTarget(stmt.start, sel, text, stmt.value!, false, undefined);
  if (stmt.kind === "throw")
    return searchExprTarget(
      stmt.start,
      sel,
      text,
      stmt.value,
      false,
      undefined,
    );
  if (stmt.kind === "if")
    return searchExprTarget(stmt.start, sel, text, stmt.cond, false, undefined);
  if (stmt.kind === "switch")
    return searchExprTarget(
      stmt.start,
      sel,
      text,
      stmt.discriminant,
      false,
      undefined,
    );
  if (stmt.kind === "while" || stmt.kind === "doWhile") {
    if (sel.start >= stmt.cond.start && sel.end <= stmt.cond.end)
      return "can't extract a variable from a loop condition";
    return undefined;
  }
  if (stmt.kind === "for") {
    if (stmt.init !== undefined) {
      const init: Ref<Stmt> = stmt.init!;
      if (init.kind === "expr") {
        const hit = searchExprTarget(
          stmt.start,
          sel,
          text,
          init.expr,
          false,
          undefined,
        );
        if (hit !== undefined) return hit;
      } else if (init.kind === "let") {
        for (const d of init.declarations) {
          if (d.init !== undefined) {
            const hit = searchExprTarget(
              stmt.start,
              sel,
              text,
              d.init!,
              false,
              undefined,
            );
            if (hit !== undefined) return hit;
          }
        }
      }
    }
    if (
      stmt.test !== undefined &&
      sel.start >= stmt.test!.start &&
      sel.end <= stmt.test!.end
    )
      return "can't extract a variable from a loop condition";
    if (
      stmt.update !== undefined &&
      sel.start >= stmt.update!.start &&
      sel.end <= stmt.update!.end
    )
      return "can't extract a variable from a loop update expression";
    return undefined;
  }
  if (stmt.kind === "forIn" || stmt.kind === "forOf")
    return searchExprTarget(
      stmt.start,
      sel,
      text,
      stmt.right,
      false,
      undefined,
    );
  return undefined;
}

// Walks statement lists to find the innermost enclosing statement list and statement containing
// `sel`, preferring nested blocks (including arrow/function/method/match-arm blocks) over outer ones.
function findVarTargetInList(
  list: Ref<Stmt[]>,
  sel: Ref<Span>,
  text: string,
  inBlock: boolean,
): ExprTarget | string | undefined {
  for (const s of list) {
    if (sel.start < s.start || sel.end > s.end) continue;
    const deeper = findVarTargetInStmt(s, sel, text);
    if (deeper !== undefined) return deeper;
    if (inBlock) {
      const direct = findExprInStmt(s, sel, text);
      if (direct !== undefined) return direct;
    }
  }
  return undefined;
}

// Searches for nested statement lists inside expressions (arrow block bodies, function exprs,
// class exprs, match arm blocks, object methods).
function findVarTargetInExprBlocks(
  e: Ref<Expr>,
  sel: Ref<Span>,
  text: string,
): ExprTarget | string | undefined {
  if (sel.start < e.start || sel.end > e.end) return undefined;
  if (e.kind === "arrow" && Array.isArray(e.body)) {
    return findVarTargetInList(e.body, sel, text, true);
  }
  if (e.kind === "function") {
    return findVarTargetInList(e.body, sel, text, true);
  }
  if (e.kind === "class") {
    for (const m of e.members) {
      if (sel.start < m.start || sel.end > m.end) continue;
      if (
        (m.kind === "method" ||
          m.kind === "constructor" ||
          m.kind === "get" ||
          m.kind === "set") &&
        m.body !== undefined
      )
        return findVarTargetInList(m.body!, sel, text, true);
      if (m.kind === "staticBlock")
        return findVarTargetInList(m.body, sel, text, true);
    }
    return undefined;
  }
  if (e.kind === "match") {
    for (const arm of e.arms) {
      if (
        arm.body.kind === "block" &&
        sel.start >= arm.body.start &&
        sel.end <= arm.body.end
      ) {
        const hit = findVarTargetInList(arm.body.body, sel, text, true);
        if (hit !== undefined) return hit;
      }
    }
  }
  let found: ExprTarget | string | undefined = undefined;
  forEachChild({ of: "expr", node: e }, (child) => {
    if (found !== undefined) return;
    if (child.of === "expr") {
      found = findVarTargetInExprBlocks(child.node, sel, text);
    } else if (child.of === "objectProp") {
      const p: Ref<ObjectProp> = child.node;
      if (p.kind === "property") {
        found = findVarTargetInExprBlocks(p.value, sel, text);
      } else if (p.kind === "method" || p.kind === "get" || p.kind === "set") {
        if (sel.start >= p.start && sel.end <= p.end)
          found = findVarTargetInList(p.body, sel, text, true);
      } else if (p.kind === "spread") {
        found = findVarTargetInExprBlocks(p.value, sel, text);
      }
    } else if (child.of === "matchArm") {
      if (child.node.body.kind !== "block")
        found = findVarTargetInExprBlocks(child.node.body, sel, text);
    }
  });
  return found;
}

function findVarTargetInStmt(
  s: Ref<Stmt>,
  sel: Ref<Span>,
  text: string,
): ExprTarget | string | undefined {
  if (s.kind === "export") return findVarTargetInStmt(s.body, sel, text);
  if (s.kind === "exportDefault")
    return s.declaration === undefined
      ? undefined
      : findVarTargetInStmt(s.declaration!, sel, text);
  if (s.kind === "function") {
    if (s.body === undefined) return undefined;
    return findVarTargetInList(s.body!, sel, text, true);
  }
  if (s.kind === "class") {
    for (const m of s.members) {
      if (sel.start < m.start || sel.end > m.end) continue;
      if (
        (m.kind === "method" ||
          m.kind === "constructor" ||
          m.kind === "get" ||
          m.kind === "set") &&
        m.body !== undefined
      )
        return findVarTargetInList(m.body!, sel, text, true);
      if (m.kind === "staticBlock")
        return findVarTargetInList(m.body, sel, text, true);
    }
    return undefined;
  }
  if (s.kind === "block" || s.kind === "comptime" || s.kind === "unsafe")
    return findVarTargetInList(s.body, sel, text, true);
  if (s.kind === "if") {
    if (
      s.then.length > 0 &&
      sel.start >= s.then[0]!.start &&
      sel.end <= s.then[s.then.length - 1]!.end
    ) {
      const braced =
        s.then.length > 1 || hasOpenBrace(text, s.cond.end, s.then[0]!.start);
      return findVarTargetInList(s.then, sel, text, braced);
    }
    if (
      s.else !== undefined &&
      s.else!.length > 0 &&
      sel.start >= s.else![0]!.start &&
      sel.end <= s.else![s.else!.length - 1]!.end
    ) {
      const afterThen =
        s.then.length > 0 ? s.then[s.then.length - 1]!.end : s.cond.end;
      const braced =
        s.else!.length > 1 || hasOpenBrace(text, afterThen, s.else![0]!.start);
      return findVarTargetInList(s.else!, sel, text, braced);
    }
  }
  if (
    s.kind === "while" ||
    s.kind === "doWhile" ||
    s.kind === "for" ||
    s.kind === "forIn" ||
    s.kind === "forOf"
  ) {
    if (
      s.body.length > 0 &&
      sel.start >= s.body[0]!.start &&
      sel.end <= s.body[s.body.length - 1]!.end
    ) {
      const braced =
        s.body.length > 1 || hasOpenBrace(text, s.start, s.body[0]!.start);
      return findVarTargetInList(s.body, sel, text, braced);
    }
  }
  if (s.kind === "labeled") return findVarTargetInStmt(s.body, sel, text);
  if (s.kind === "try") {
    const inTry = findVarTargetInList(s.block, sel, text, true);
    if (inTry !== undefined) return inTry;
    if (s.handler !== undefined) {
      const inCatch = findVarTargetInList(s.handler!, sel, text, true);
      if (inCatch !== undefined) return inCatch;
    }
    if (s.finalizer !== undefined)
      return findVarTargetInList(s.finalizer!, sel, text, true);
  }
  if (s.kind === "switch") {
    for (const c of s.cases) {
      const inCase = findVarTargetInList(c.body, sel, text, true);
      if (inCase !== undefined) return inCase;
    }
  }
  // Check for blocks inside nested expressions (arrow/function/match-arm blocks).
  let nested: ExprTarget | string | undefined = undefined;
  forEachChild({ of: "stmt", node: s }, (child) => {
    if (nested !== undefined) return;
    if (child.of === "expr") {
      nested = findVarTargetInExprBlocks(child.node, sel, text);
    } else if (child.of === "declarator" && child.node.init !== undefined) {
      nested = findVarTargetInExprBlocks(child.node.init!, sel, text);
    }
  });
  return nested;
}

// Resolves a user selection to an extractable expression target, or a refusal string.
function resolveVarTarget(
  program: Ref<Stmt[]>,
  text: string,
  start: usize,
  end: usize,
): ExprTarget | string {
  const at = trimmed(text, start, end);
  if (at.end <= at.start) return REFUSED_VAR_EXTRACT;
  const unwrapped = unwrapParens(text, at);
  const found =
    findVarTargetInList(program, unwrapped, text, false) ??
    (unwrapped.start !== at.start || unwrapped.end !== at.end
      ? findVarTargetInList(program, at, text, false)
      : undefined);
  if (found === undefined) return REFUSED_VAR_EXTRACT;
  if (typeof found === "string") return found;
  if (found.crossedBranch && (!found.pure || found.hasControl))
    return "can't extract a side-effecting expression across a branch or short-circuit boundary";
  return found;
}

// Fast parse-only check: whether the selection covers an expression that could be extracted into
// a `const` variable.
export function extractableVar(
  text: string,
  start: usize,
  end: usize,
): boolean {
  try {
    const program = parse(text, { last: 0 });
    return typeof resolveVarTarget(program, text, start, end) !== "string";
  } catch (e) {
    return false;
  }
}

// Chooses a fresh non-colliding identifier name (`value`, `value2`, ...) not used in `text`.
function freshVarName(text: string): string {
  let name = "value";
  for (let n: usize = 2; hasWord(text, name); n++) name = `value${n}`;
  return name;
}

function hasWord(text: string, word: string): boolean {
  let pos: i64 = 0;
  while (pos >= 0) {
    const at = text.indexOf(word, pos);
    if (at < 0) return false;
    const beforeOk = at === 0 || !/[A-Za-z0-9_$]/.test(text.slice(at - 1, at));
    const after = at + (word.length as i64);
    const afterOk =
      after >= (text.length as i64) ||
      !/[A-Za-z0-9_$]/.test(text.slice(after, after + 1));
    if (beforeOk && afterOk) return true;
    pos = at + 1;
  }
  return false;
}

// Pulls the selected expression `start` to `end` into a fresh `const` binding before its enclosing
// statement, borrowing or moving as the surrounding code needs, and typechecks the edited file
// before returning the edit.
/** @throws {Error | IoError} */
export function extractVariable(
  path: string,
  text: string,
  open: Ref<Map<string, string>>,
  start: usize,
  end: usize,
): VarExtraction | string {
  let program: Stmt[] = [];
  try {
    program = parse(text, { last: 0 });
  } catch (e) {
    return "the file doesn't parse; fix its errors first";
  }
  const resolved = resolveVarTarget(program, text, start, end);
  if (typeof resolved === "string") return resolved;
  const target: ExprTarget = resolved;

  let current = open.clone();
  current.set(path, text);
  let kept: Kept | undefined = undefined;
  try {
    kept = checkedWith(path, current, true);
  } catch (e) {
    if (e instanceof CompileError)
      return "the file has errors; fix them before extracting a variable";
    throw e;
  }
  const checked: Ref<Kept> = kept!;
  const arenas: Ref<Arenas> = checked.checked.tables.arenas;
  const typing: Ref<Typing> = checked.checked.tables.typing;

  // Find the expression's type, whether it is consumed, and getter call sites.
  let exprType: Type | undefined = undefined;
  let consumed = false;
  let callSites = new Set<string>();
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const instance = arenas.instanceOf(i as InstanceId);
    for (const [site, t] of instance.types.entries()) {
      if (site.start === target.exprStart && site.end === target.exprEnd) {
        exprType = t;
        if (instance.consumes.has(site.id)) consumed = true;
      }
    }
    for (const [site, _fn] of instance.calls.entries()) {
      if (site.start <= text.length && site.end <= text.length)
        callSites.add(`${site.start}:${site.end}`);
    }
  }

  // Re-check branch crossing with getter calls included in purity.
  if (target.crossedBranch && callSites.size > 0) {
    for (const key of callSites) {
      const parts = key.split(":");
      const cs = parseInt(parts[0]!) ?? 0;
      const ce = parseInt(parts[1]!) ?? 0;
      if ((cs as usize) >= target.exprStart && (ce as usize) <= target.exprEnd)
        return "can't extract a side-effecting expression across a branch or short-circuit boundary";
    }
  }

  if (exprType !== undefined && (exprType === "void" || exprType === "never"))
    return "can't extract a void or never expression into a variable";

  // Check the borrow log for whether this exact expression is moved or mutably borrowed.
  let mutBorrowed = false;
  const logged: Ref<BorrowEvent[] | undefined> =
    checked.checked.tables.session.borrows;
  if (logged !== undefined) {
    for (const b of logged) {
      if (b.start === target.exprStart && b.end === target.exprEnd) {
        if (b.kind === "move") consumed = true;
        else if (b.kind === "lend" && b.text.includes("lent mutably"))
          mutBorrowed = true;
      }
    }
  }

  const name = freshVarName(text);
  const indent = lineIndent(text, target.stmtStart);

  // Build candidate type annotations in priority order: plain owned/copy, Ref<T>, or Mut<T>.
  let annotations: string[] = [];
  if (
    exprType === undefined ||
    copies(typing, exprType!) ||
    (typeof exprType! !== "string" && typing.kindOf(exprType!) === "ref") ||
    !target.place
  ) {
    annotations.push("");
  } else {
    const shownType = typeText(typing, checked, exprType!);
    if (consumed) {
      annotations.push("");
      annotations.push(`: Ref<${shownType}>`);
      annotations.push(`: Mut<${shownType}>`);
    } else if (mutBorrowed) {
      annotations.push(`: Mut<${shownType}>`);
      annotations.push(`: Ref<${shownType}>`);
      annotations.push("");
    } else {
      annotations.push(`: Ref<${shownType}>`);
      annotations.push(`: Mut<${shownType}>`);
      annotations.push("");
    }
  }

  let lastError = "the extracted variable wouldn't check";
  for (const ann of annotations) {
    const declaration = `const ${name}${ann} = ${target.exprText};\n${indent}`;
    const edited =
      text.slice(0, target.stmtStart as i64) +
      declaration +
      text.slice(target.stmtStart as i64, target.exprStart as i64) +
      name +
      text.slice(target.exprEnd as i64);
    let files = open.clone();
    files.set(path, edited);
    try {
      const _clean = checkedWith(path, files, false);
      return {
        name,
        insertAt: target.stmtStart,
        declaration,
        start: target.exprStart,
        end: target.exprEnd,
        replacement: name,
      };
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      const first = firstError(e);
      lastError = `the extracted variable wouldn't check: ${shown(first.message, first.names)}`;
    }
  }
  return lastError;
}

// --- Inline variable ---

type ConstDeclInfo = {
  stmtStart: usize;
  stmtEnd: usize;
  targetStart: usize;
  targetEnd: usize;
  name: string;
  initStart: usize;
  initEnd: usize;
  exported: boolean;
  declared: boolean;
  single: boolean;
  isConst: boolean;
  hasInit: boolean;
  inStatementList: boolean;
};

function recordLetDecl(
  out: Mut<ConstDeclInfo[]>,
  reexported: Ref<Set<string>>,
  s: Ref<Stmt>,
  exported: boolean,
  declared: boolean,
  inStatementList: boolean,
): void {
  if (s.kind !== "let") return;
  const single = s.declarations.length === 1;
  for (const d of s.declarations) {
    if (d.target.kind !== "ident") continue;
    out.push({
      stmtStart: s.start,
      stmtEnd: s.end,
      targetStart: d.target.start,
      targetEnd: d.target.end,
      name: d.target.name,
      initStart: d.init === undefined ? 0 : d.init!.start,
      initEnd: d.init === undefined ? 0 : d.init!.end,
      exported: exported || reexported.has(d.target.name),
      declared,
      single,
      isConst: s.keyword === "const",
      hasInit: d.init !== undefined,
      inStatementList,
    });
  }
}

function collectDeclsInExpr(
  out: Mut<ConstDeclInfo[]>,
  reexported: Ref<Set<string>>,
  e: Ref<Expr>,
): void {
  if (e.kind === "arrow" && Array.isArray(e.body)) {
    collectDeclsInList(out, reexported, e.body);
    return;
  }
  if (e.kind === "function") {
    collectDeclsInList(out, reexported, e.body);
    return;
  }
  if (e.kind === "class") {
    for (const m of e.members) {
      if (
        (m.kind === "method" ||
          m.kind === "constructor" ||
          m.kind === "get" ||
          m.kind === "set") &&
        m.body !== undefined
      )
        collectDeclsInList(out, reexported, m.body!);
      else if (m.kind === "staticBlock")
        collectDeclsInList(out, reexported, m.body);
    }
    return;
  }
  if (e.kind === "match") {
    collectDeclsInExpr(out, reexported, e.subject);
    for (const arm of e.arms) {
      if (arm.guard !== undefined)
        collectDeclsInExpr(out, reexported, arm.guard!);
      if (arm.body.kind === "block")
        collectDeclsInList(out, reexported, arm.body.body);
      else collectDeclsInExpr(out, reexported, arm.body);
    }
    return;
  }
  forEachChild({ of: "expr", node: e }, (child) => {
    if (child.of === "expr") collectDeclsInExpr(out, reexported, child.node);
    else if (child.of === "objectProp") {
      const p: Ref<ObjectProp> = child.node;
      if (p.kind === "property") collectDeclsInExpr(out, reexported, p.value);
      else if (p.kind === "method" || p.kind === "get" || p.kind === "set")
        collectDeclsInList(out, reexported, p.body);
      else if (p.kind === "spread")
        collectDeclsInExpr(out, reexported, p.value);
    }
  });
}

function collectDeclsInStmt(
  out: Mut<ConstDeclInfo[]>,
  reexported: Ref<Set<string>>,
  s: Ref<Stmt>,
  inList: boolean,
): void {
  if (s.kind === "let") {
    recordLetDecl(out, reexported, s, false, false, inList);
    for (const d of s.declarations)
      if (d.init !== undefined) collectDeclsInExpr(out, reexported, d.init!);
    return;
  }
  if (s.kind === "export") {
    if (s.body.kind === "let")
      recordLetDecl(out, reexported, s.body, true, false, inList);
    else collectDeclsInStmt(out, reexported, s.body, false);
    return;
  }
  if (s.kind === "declare") {
    if (s.body.kind === "let")
      recordLetDecl(out, reexported, s.body, false, true, inList);
    else collectDeclsInStmt(out, reexported, s.body, false);
    return;
  }
  if (s.kind === "exportDefault") {
    if (s.declaration !== undefined)
      collectDeclsInStmt(out, reexported, s.declaration!, false);
    if (s.value !== undefined) collectDeclsInExpr(out, reexported, s.value!);
    return;
  }
  if (s.kind === "function") {
    if (s.body !== undefined) collectDeclsInList(out, reexported, s.body!);
    return;
  }
  if (s.kind === "class") {
    for (const m of s.members) {
      if (
        (m.kind === "method" ||
          m.kind === "constructor" ||
          m.kind === "get" ||
          m.kind === "set") &&
        m.body !== undefined
      )
        collectDeclsInList(out, reexported, m.body!);
      else if (m.kind === "staticBlock")
        collectDeclsInList(out, reexported, m.body);
      else if (m.kind === "field" && m.init !== undefined)
        collectDeclsInExpr(out, reexported, m.init!);
    }
    return;
  }
  if (s.kind === "block" || s.kind === "comptime" || s.kind === "unsafe") {
    collectDeclsInList(out, reexported, s.body);
    return;
  }
  if (s.kind === "if") {
    collectDeclsInExpr(out, reexported, s.cond);
    collectDeclsInList(out, reexported, s.then);
    if (s.else !== undefined) collectDeclsInList(out, reexported, s.else!);
    return;
  }
  if (s.kind === "while" || s.kind === "doWhile") {
    collectDeclsInExpr(out, reexported, s.cond);
    collectDeclsInList(out, reexported, s.body);
    return;
  }
  if (s.kind === "for") {
    if (s.init !== undefined)
      collectDeclsInStmt(out, reexported, s.init!, false);
    if (s.test !== undefined) collectDeclsInExpr(out, reexported, s.test!);
    if (s.update !== undefined) collectDeclsInExpr(out, reexported, s.update!);
    collectDeclsInList(out, reexported, s.body);
    return;
  }
  if (s.kind === "forIn" || s.kind === "forOf") {
    if (s.left.kind === "let")
      recordLetDecl(out, reexported, s.left, false, false, false);
    collectDeclsInExpr(out, reexported, s.right);
    collectDeclsInList(out, reexported, s.body);
    return;
  }
  if (s.kind === "labeled") {
    collectDeclsInStmt(out, reexported, s.body, false);
    return;
  }
  if (s.kind === "try") {
    collectDeclsInList(out, reexported, s.block);
    if (s.handler !== undefined)
      collectDeclsInList(out, reexported, s.handler!);
    if (s.finalizer !== undefined)
      collectDeclsInList(out, reexported, s.finalizer!);
    return;
  }
  if (s.kind === "switch") {
    collectDeclsInExpr(out, reexported, s.discriminant);
    for (const c of s.cases) {
      if (c.test !== undefined) collectDeclsInExpr(out, reexported, c.test!);
      collectDeclsInList(out, reexported, c.body);
    }
    return;
  }
  forEachChild({ of: "stmt", node: s }, (child) => {
    if (child.of === "expr") collectDeclsInExpr(out, reexported, child.node);
  });
}

function collectDeclsInList(
  out: Mut<ConstDeclInfo[]>,
  reexported: Ref<Set<string>>,
  list: Ref<Stmt[]>,
): void {
  for (const s of list) collectDeclsInStmt(out, reexported, s, true);
}

// Collects every variable declaration statement in `program` along with whether it is exported,
// single-identifier `const`, initialized, and directly in a statement list.
function collectDecls(program: Ref<Stmt[]>): ConstDeclInfo[] {
  let out: ConstDeclInfo[] = [];
  let reexported = new Set<string>();
  for (const s of program) {
    if (s.kind === "exportNamed" && s.module === undefined) {
      for (const spec of s.specifiers) reexported.add(spec.name);
    }
  }
  collectDeclsInList(out, reexported, program);
  return out;
}

// Fast parse-only check: whether cursor/selection `[start, end]` is on a `const` declaration or
// an identifier/shorthand property that could refer to one.
export function inlineableVar(text: string, start: usize, end: usize): boolean {
  try {
    const program = parse(text, { last: 0 });
    const decls = collectDecls(program);
    let constNames = new Set<string>();
    for (const d of decls) {
      if (
        d.isConst &&
        d.hasInit &&
        d.single &&
        !d.exported &&
        !d.declared &&
        d.inStatementList
      ) {
        constNames.add(d.name);
        if (d.targetStart <= start && end <= d.targetEnd) return true;
        if (d.stmtStart <= start && end <= d.stmtEnd && start === end)
          return true;
      }
    }
    if (constNames.size === 0) return false;
    let hit = false;
    walk({ of: "stmts", node: program }, (n) => {
      if (hit) return;
      if (n.of === "expr" && n.node.kind === "ident") {
        if (
          constNames.has(n.node.name) &&
          n.node.start <= start &&
          end <= n.node.end
        )
          hit = true;
      } else if (n.of === "objectProp" && n.node.kind === "shorthand") {
        if (
          constNames.has(n.node.name) &&
          n.node.start <= start &&
          end <= n.node.end
        )
          hit = true;
      }
    });
    return hit;
  } catch (e) {
    return false;
  }
}

// Operator precedence for parenthesizing an inlined initializer cleanly.
function binaryPrec(op: string): i64 {
  if (op === "**") return 14;
  if (op === "*" || op === "/" || op === "%") return 13;
  if (op === "+" || op === "-") return 12;
  if (op === "<<" || op === ">>" || op === ">>>") return 11;
  if (
    op === "<" ||
    op === "<=" ||
    op === ">" ||
    op === ">=" ||
    op === "instanceof" ||
    op === "in"
  )
    return 10;
  if (op === "==" || op === "!=" || op === "===" || op === "!==") return 9;
  if (op === "&") return 8;
  if (op === "^") return 7;
  if (op === "|") return 6;
  if (op === "&&") return 5;
  if (op === "||" || op === "??") return 4;
  return 2;
}

function exprPrec(e: Ref<Expr>): i64 {
  if (
    e.kind === "ident" ||
    e.kind === "int" ||
    e.kind === "float" ||
    e.kind === "bigint" ||
    e.kind === "bool" ||
    e.kind === "string" ||
    e.kind === "null" ||
    e.kind === "this" ||
    e.kind === "super" ||
    e.kind === "regex" ||
    e.kind === "template" ||
    e.kind === "array" ||
    e.kind === "object" ||
    e.kind === "meta" ||
    e.kind === "topic" ||
    e.kind === "privateName"
  )
    return 18;
  if (
    e.kind === "member" ||
    e.kind === "index" ||
    e.kind === "call" ||
    e.kind === "tagged" ||
    e.kind === "nonNull" ||
    e.kind === "instantiation" ||
    e.kind === "new" ||
    e.kind === "import"
  )
    return 17;
  if (e.kind === "update") return 16;
  if (e.kind === "unary" || e.kind === "assertion") return 15;
  if (e.kind === "binary") return binaryPrec(e.op);
  if (
    e.kind === "as" ||
    e.kind === "satisfies" ||
    e.kind === "matches" ||
    e.kind === "matchesPattern"
  )
    return 10;
  if (e.kind === "pipe") return 3;
  if (e.kind === "sequence") return 1;
  return 2;
}

function isWrappedInParens(text: string): boolean {
  const s = text.trim();
  if (s.length < 2 || !s.startsWith("(") || !s.endsWith(")")) return false;
  let depth: i64 = 0;
  for (let i: usize = 0; i < s.length - 1; i++) {
    const ch = s.slice(i as i64, (i + 1) as i64);
    if (ch === "(") depth++;
    else if (ch === ")") {
      depth--;
      if (depth === 0) return false;
    }
  }
  return depth === 1;
}

// Finds the exact `Expr` node at `(start, end)` in `program`, if any.
function findExprAt(
  program: Ref<Stmt[]>,
  start: usize,
  end: usize,
): { prec: i64; kind: string; op: string } | undefined {
  let result: { prec: i64; kind: string; op: string } | undefined = undefined;
  walk({ of: "stmts", node: program }, (n) => {
    if (result !== undefined) return;
    if (n.of === "expr" && n.node.start === start && n.node.end === end) {
      const op =
        n.node.kind === "binary"
          ? n.node.op
          : n.node.kind === "unary"
            ? n.node.op
            : "";
      result = { prec: exprPrec(n.node), kind: n.node.kind, op };
    }
  });
  return result;
}

// Decides whether replacing a reference at `(useStart, useEnd)` with `initInfo` needs parentheses,
// and whether the use is a shorthand object property `{ x }`.
function useContext(
  program: Ref<Stmt[]>,
  useStart: usize,
  useEnd: usize,
  initInfo: Ref<{ prec: i64; kind: string; op: string }>,
): { shorthand: boolean; parens: boolean } {
  let shorthand = false;
  let parens = false;

  walk({ of: "stmts", node: program }, (n) => {
    if (n.of === "objectProp" && n.node.kind === "shorthand") {
      if (n.node.start === useStart && n.node.end === useEnd) {
        shorthand = true;
        if (initInfo.kind === "sequence") parens = true;
      }
      return;
    }
    if (n.of === "stmt") {
      const s: Ref<Stmt> = n.node;
      if (
        s.kind === "expr" &&
        s.expr.start === useStart &&
        s.expr.end === useEnd
      ) {
        if (
          initInfo.kind === "object" ||
          initInfo.kind === "function" ||
          initInfo.kind === "class"
        )
          parens = true;
      }
      return;
    }
    if (n.of !== "expr") return;
    const p: Ref<Expr> = n.node;
    if (p.start > useStart || p.end < useEnd) return;
    if (p.start === useStart && p.end === useEnd) return;

    if (p.kind === "member") {
      if (p.object.start === useStart && p.object.end === useEnd) {
        if (initInfo.prec < exprPrec(p) || initInfo.kind === "int")
          parens = true;
      }
    } else if (p.kind === "index") {
      if (p.object.start === useStart && p.object.end === useEnd) {
        if (initInfo.prec < exprPrec(p)) parens = true;
      }
    } else if (p.kind === "call" || p.kind === "new") {
      if (p.callee.start === useStart && p.callee.end === useEnd) {
        if (initInfo.prec < exprPrec(p)) parens = true;
      } else if (p.args !== undefined) {
        for (const a of p.args!) {
          if (
            a.start === useStart &&
            a.end === useEnd &&
            initInfo.kind === "sequence"
          )
            parens = true;
        }
      }
    } else if (p.kind === "tagged") {
      if (p.tag.start === useStart && p.tag.end === useEnd) {
        if (initInfo.prec < exprPrec(p)) parens = true;
      }
    } else if (p.kind === "nonNull") {
      if (p.expr.start === useStart && p.expr.end === useEnd) {
        if (initInfo.prec < exprPrec(p)) parens = true;
      }
    } else if (p.kind === "unary" || p.kind === "update") {
      if (p.operand.start === useStart && p.operand.end === useEnd) {
        if (initInfo.prec < exprPrec(p)) parens = true;
        if (
          p.kind === "unary" &&
          initInfo.kind === "unary" &&
          (p.op === "-" || p.op === "+") &&
          initInfo.op === p.op
        )
          parens = true;
      }
    } else if (p.kind === "binary") {
      const pPrec = binaryPrec(p.op);
      const isLeft = p.left.start === useStart && p.left.end === useEnd;
      const isRight = p.right.start === useStart && p.right.end === useEnd;
      if (isLeft || isRight) {
        if (initInfo.prec < pPrec) parens = true;
        else if (initInfo.prec === pPrec) {
          if (p.op === "**") {
            if (isLeft) parens = true;
          } else if (isRight) {
            if (
              p.op !== "*" &&
              p.op !== "+" &&
              p.op !== "&" &&
              p.op !== "|" &&
              p.op !== "^" &&
              p.op !== "&&" &&
              p.op !== "||"
            )
              parens = true;
            else if (initInfo.op !== p.op) parens = true;
          }
        }
        // `??` cannot mix unparenthesized with `&&` or `||`.
        if (
          (p.op === "??" && (initInfo.op === "&&" || initInfo.op === "||")) ||
          ((p.op === "&&" || p.op === "||") && initInfo.op === "??")
        )
          parens = true;
      }
    } else if (p.kind === "conditional") {
      if (p.cond.start === useStart && p.cond.end === useEnd) {
        if (initInfo.prec <= 2) parens = true;
      }
    } else if (
      p.kind === "as" ||
      p.kind === "satisfies" ||
      p.kind === "matches" ||
      p.kind === "matchesPattern"
    ) {
      if (p.expr.start === useStart && p.expr.end === useEnd) {
        if (initInfo.prec < exprPrec(p)) parens = true;
      }
    } else if (p.kind === "arrow" && !Array.isArray(p.body)) {
      if (p.body.start === useStart && p.body.end === useEnd) {
        if (initInfo.kind === "object" || initInfo.kind === "sequence")
          parens = true;
      }
    } else if (p.kind === "array") {
      for (const el of p.elements) {
        if (
          el !== undefined &&
          el!.start === useStart &&
          el!.end === useEnd &&
          initInfo.kind === "sequence"
        )
          parens = true;
      }
    }
  });

  return { shorthand, parens };
}

// The span to delete when removing a standalone `const` declaration statement, including its
// trailing `;` and whole line when alone on the line.
function removalSpan(text: string, stmtStart: usize, stmtEnd: usize): Span {
  let end = stmtEnd;
  if (end < text.length && text.slice(end as i64, (end as i64) + 1) === ";")
    end += 1;
  const lineStart =
    stmtStart === 0
      ? 0
      : ((text.lastIndexOf("\n", (stmtStart as i64) - 1) + 1) as usize);
  const before = text.slice(lineStart as i64, stmtStart as i64);
  let afterEnd = end;
  while (
    afterEnd < text.length &&
    (text.slice(afterEnd as i64, (afterEnd as i64) + 1) === " " ||
      text.slice(afterEnd as i64, (afterEnd as i64) + 1) === "\t")
  )
    afterEnd++;
  if (
    before.trim() === "" &&
    afterEnd < text.length &&
    text.slice(afterEnd as i64, (afterEnd as i64) + 1) === "\n"
  ) {
    return { start: lineStart, end: afterEnd + 1 };
  }
  if (before.trim() === "" && afterEnd === text.length && lineStart > 0) {
    return { start: lineStart - 1, end: afterEnd };
  }
  if (end < text.length && text.slice(end as i64, (end as i64) + 1) === " ")
    end += 1;
  return { start: stmtStart, end };
}

// Applies non-overlapping `edits` to `text` in reverse offset order.
export function applyTextEdits(text: string, edits: Ref<TextEdit[]>): string {
  let sorted: TextEdit[] = [];
  for (const e of edits) sorted.push(e.clone());
  sorted.sort((a, b) => (a.start > b.start ? -1 : a.start < b.start ? 1 : 0));
  let out = text;
  for (const e of sorted)
    out = out.slice(0, e.start as i64) + e.text + out.slice(e.end as i64);
  return out;
}

// Puts a `const` variable's initializer back at every use and removes the declaration, refusing
// when inlining would repeat a side effect, move a value twice, change evaluation order, or fail
// to typecheck.
/** @throws {Error | IoError} */
export function inlineVariable(
  path: string,
  text: string,
  open: Ref<Map<string, string>>,
  start: usize,
  end: usize,
): VarInline | string {
  let program: Stmt[] = [];
  try {
    program = parse(text, { last: 0 });
  } catch (e) {
    return "the file doesn't parse; fix its errors first";
  }

  let current = open.clone();
  current.set(path, text);
  let kept: Kept | undefined = undefined;
  try {
    kept = checkedWith(path, current, true);
  } catch (e) {
    if (e instanceof CompileError)
      return "the file has errors; fix them before inlining a variable";
    throw e;
  }
  const checked: Ref<Kept> = kept!;
  const arenas: Ref<Arenas> = checked.checked.tables.arenas;
  const typing: Ref<Typing> = checked.checked.tables.typing;
  const decls = collectDecls(program);

  // Build maps of all local occurrences, declaration sites, consumed sites, and call sites.
  let targetLocal: LocalId | undefined = undefined;
  let targetSpanSize: usize = 0xffffffff;
  let declSiteByLocal = new Map<LocalId, Span>();
  let allNodesByLocal = new Map<LocalId, Span[]>();
  let localBySpan = new Map<string, LocalId>();
  let consumedSpans = new Set<string>();
  let callSites = new Set<string>();

  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const instance = arenas.instanceOf(i as InstanceId);
    for (const [site, _fn] of instance.calls.entries()) {
      if (site.start <= text.length && site.end <= text.length)
        callSites.add(`${site.start}:${site.end}`);
    }
    for (const [site, _t] of instance.types.entries()) {
      if (
        site.start <= text.length &&
        site.end <= text.length &&
        instance.consumes.has(site.id)
      )
        consumedSpans.add(`${site.start}:${site.end}`);
    }
    for (const [node, named] of instance.locals.entries()) {
      if (node.start > text.length || node.end > text.length) continue;
      let local = named;
      const captured =
        instance.captures === undefined
          ? undefined
          : instance.captures!.get(named);
      if (captured !== undefined && captured! !== "this")
        local = captured! as LocalId;
      const key = `${node.start}:${node.end}`;
      localBySpan.set(key, local);
      if (instance.consumes.has(node.id)) consumedSpans.add(key);

      if (checked.checked.tables.declarations.has(node.id)) {
        declSiteByLocal.set(local, { start: node.start, end: node.end });
      }
      let list = allNodesByLocal.get(local);
      if (list === undefined) {
        let fresh: Span[] = [{ start: node.start, end: node.end }];
        allNodesByLocal.set(local, fresh);
      } else {
        if (!list!.some((s) => s.start === node.start && s.end === node.end))
          list!.push({ start: node.start, end: node.end });
      }

      if (node.start <= start && end <= node.end) {
        const size = node.end - node.start;
        if (size < targetSpanSize) {
          targetSpanSize = size;
          targetLocal = local;
        }
      }
    }
  }

  // If the cursor is anywhere on a `let`/`const` declaration statement, pick its declarator.
  if (targetLocal === undefined) {
    for (const d of decls) {
      if (d.stmtStart <= start && end <= d.stmtEnd) {
        const found = localBySpan.get(`${d.targetStart}:${d.targetEnd}`);
        if (found !== undefined) {
          targetLocal = found!;
          break;
        }
      }
    }
  }

  if (targetLocal === undefined) return REFUSED_VAR_INLINE;
  const localId: LocalId = targetLocal!;
  const localInfo = arenas.localOf(localId);
  const declSpan = declSiteByLocal.get(localId);
  if (declSpan === undefined) return REFUSED_VAR_INLINE;

  // Match the declaration site to its AST `ConstDeclInfo`.
  let decl: ConstDeclInfo | undefined = undefined;
  for (const d of decls) {
    if (d.targetStart === declSpan!.start && d.targetEnd === declSpan!.end) {
      decl = d.clone();
      break;
    }
  }
  if (decl === undefined) return REFUSED_VAR_INLINE;
  const info: ConstDeclInfo = decl!;

  if (info.exported) return "exported variables can't be inlined";
  if (info.declared) return "declared variables can't be inlined";
  if (!info.isConst || localInfo.mutable)
    return "only 'const' variables can be inlined";
  if (!info.single)
    return "only single-identifier 'const' declarations can be inlined";
  if (!info.hasInit) return "an uninitialized variable can't be inlined";
  if (!info.inStatementList)
    return "can't inline a variable declared outside a statement list";

  // Collect all uses (excluding the declaration itself).
  let uses: Span[] = [];
  const rawNodes = allNodesByLocal.get(localId);
  if (rawNodes !== undefined) {
    for (const s of rawNodes!) {
      if (s.start === info.targetStart && s.end === info.targetEnd) continue;
      uses.push(s.clone());
    }
  }
  uses.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  if (uses.length === 0) return "the variable has no uses to inline";

  // Find the initializer AST node and check purity.
  let initPure = true;
  let initControl = false;
  let initUsesThis = false;
  let initInfo: { prec: i64; kind: string; op: string } | undefined =
    findExprAt(program, info.initStart, info.initEnd);
  walk({ of: "stmts", node: program }, (n) => {
    if (
      n.of === "expr" &&
      n.node.start === info.initStart &&
      n.node.end === info.initEnd
    ) {
      initPure = isPureExpr(n.node, callSites);
      initControl = hasControlTransfer(n.node);
      initUsesThis = usesThis(n.node);
    }
  });
  if (initInfo === undefined) return REFUSED_VAR_INLINE;

  // Check if any use is a write target (shouldn't happen for const, defensive check).
  const logged: Ref<BorrowEvent[] | undefined> =
    checked.checked.tables.session.borrows;
  let moveSpans = new Set<string>();
  let mutSpans: Span[] = [];
  if (logged !== undefined) {
    for (const b of logged) {
      if (b.kind === "move") moveSpans.add(`${b.start}:${b.end}`);
      else if (b.kind === "lend" && b.text.includes("lent mutably"))
        mutSpans.push({ start: b.start, end: b.end });
    }
  }

  // 1. Repeating a side effect.
  if (uses.length > 1 && !initPure)
    return "inlining would repeat a side effect";

  // 2. Moving a non-Copy value more than once.
  let initMoves = false;
  for (const key of consumedSpans) {
    const parts = key.split(":");
    const cs = (parseInt(parts[0]!) ?? 0) as usize;
    const ce = (parseInt(parts[1]!) ?? 0) as usize;
    if (cs >= info.initStart && ce <= info.initEnd) initMoves = true;
  }
  for (const key of moveSpans) {
    const parts = key.split(":");
    const cs = (parseInt(parts[0]!) ?? 0) as usize;
    const ce = (parseInt(parts[1]!) ?? 0) as usize;
    if (cs >= info.initStart && ce <= info.initEnd) initMoves = true;
  }

  let useMoves: usize = 0;
  for (const u of uses) {
    const key = `${u.start}:${u.end}`;
    if (consumedSpans.has(key) || moveSpans.has(key)) useMoves++;
  }

  if (useMoves > 1) return "inlining would move a value more than once";
  if (uses.length > 1 && initMoves && initInfo!.kind !== "ident")
    return "inlining would move a value more than once";

  // Collect all locals read inside the initializer and their names.
  let initReadLocals = new Set<LocalId>();
  let initReadNames = new Set<string>();
  for (const [key, lid] of localBySpan.entries()) {
    const parts = key.split(":");
    const ls = (parseInt(parts[0]!) ?? 0) as usize;
    const le = (parseInt(parts[1]!) ?? 0) as usize;
    if (ls >= info.initStart && le <= info.initEnd) {
      initReadLocals.add(lid);
      initReadNames.add(arenas.localOf(lid).name);
    }
  }

  // Scan the AST for loops, closures, branches, writes, and side-effecting nodes after decl.
  let loops: Span[] = [];
  let closures: Span[] = [];
  let branches: Span[] = [];
  let writes: {
    start: usize;
    end: usize;
    local: LocalId | undefined;
    isThis: boolean;
  }[] = [];
  let sideEffects: Span[] = [];
  let laterDecls: { name: string; start: usize; end: usize }[] = [];

  for (const [lid, span] of declSiteByLocal.entries()) {
    if (lid !== localId && span.start >= info.stmtEnd) {
      laterDecls.push({
        name: arenas.localOf(lid).name,
        start: span.start,
        end: span.end,
      });
    }
  }

  walk({ of: "stmts", node: program }, (n) => {
    if (n.of === "stmt") {
      const s: Ref<Stmt> = n.node;
      if (s.end <= info.stmtEnd) return;
      if (
        s.kind === "while" ||
        s.kind === "doWhile" ||
        s.kind === "for" ||
        s.kind === "forIn" ||
        s.kind === "forOf"
      ) {
        if (s.start >= info.stmtEnd) loops.push({ start: s.start, end: s.end });
        if (s.kind === "forOf" && s.mutable === true) {
          const r = rootOf(s.right);
          if (r !== undefined) {
            const loc = localBySpan.get(`${s.right.start}:${s.right.end}`);
            writes.push({
              start: s.right.start,
              end: s.right.end,
              local: loc,
              isThis: usesThis(s.right),
            });
          }
        }
      } else if (s.kind === "function") {
        if (s.start >= info.stmtEnd)
          closures.push({ start: s.start, end: s.end });
      } else if (s.kind === "if" || s.kind === "switch" || s.kind === "try") {
        if (s.start >= info.stmtEnd)
          branches.push({ start: s.start, end: s.end });
      } else if (
        s.kind === "throw" ||
        s.kind === "return" ||
        s.kind === "break" ||
        s.kind === "continue"
      ) {
        if (s.start >= info.stmtEnd)
          sideEffects.push({ start: s.start, end: s.end });
      }
    } else if (n.of === "expr") {
      const e: Ref<Expr> = n.node;
      if (e.end <= info.stmtEnd) return;
      if (e.kind === "arrow" || e.kind === "function") {
        if (e.start >= info.stmtEnd)
          closures.push({ start: e.start, end: e.end });
        return;
      }
      if (e.kind === "conditional") {
        if (e.then.start >= info.stmtEnd)
          branches.push({ start: e.then.start, end: e.then.end });
        if (e.else.start >= info.stmtEnd)
          branches.push({ start: e.else.start, end: e.else.end });
      } else if (
        e.kind === "binary" &&
        (e.op === "&&" || e.op === "||" || e.op === "??")
      ) {
        if (e.right.start >= info.stmtEnd)
          branches.push({ start: e.right.start, end: e.right.end });
      } else if (e.kind === "match") {
        for (const arm of e.arms) {
          if (arm.start >= info.stmtEnd)
            branches.push({ start: arm.start, end: arm.end });
        }
      } else if (
        e.kind === "index" &&
        (e.optional || hasOptionalChain(e.object))
      ) {
        if (e.index.start >= info.stmtEnd)
          branches.push({ start: e.index.start, end: e.index.end });
      } else if (
        e.kind === "call" &&
        (e.optional || hasOptionalChain(e.callee))
      ) {
        for (const arg of e.args) {
          if (arg.start >= info.stmtEnd)
            branches.push({ start: arg.start, end: arg.end });
        }
      }

      if (e.kind === "assign") {
        if (
          (e.op === "&&=" || e.op === "||=" || e.op === "??=") &&
          e.value.start >= info.stmtEnd
        )
          branches.push({ start: e.value.start, end: e.value.end });
        if (e.start >= info.stmtEnd)
          sideEffects.push({ start: e.start, end: e.end });
        const rootSpan = rootSpanOf(e.target);
        const loc =
          rootSpan === undefined
            ? undefined
            : localBySpan.get(`${rootSpan!.start}:${rootSpan!.end}`);
        writes.push({
          start: e.start,
          end: e.end,
          local: loc,
          isThis: usesThis(e.target),
        });
      } else if (e.kind === "update") {
        if (e.start >= info.stmtEnd)
          sideEffects.push({ start: e.start, end: e.end });
        const rootSpan = rootSpanOf(e.operand);
        const loc =
          rootSpan === undefined
            ? undefined
            : localBySpan.get(`${rootSpan!.start}:${rootSpan!.end}`);
        writes.push({
          start: e.start,
          end: e.end,
          local: loc,
          isThis: usesThis(e.operand),
        });
      } else if (
        e.kind === "call" ||
        e.kind === "new" ||
        e.kind === "tagged" ||
        e.kind === "yield" ||
        e.kind === "throw" ||
        e.kind === "import" ||
        e.kind === "unsafe" ||
        (e.kind === "unary" && (e.op === "await" || e.op === "delete"))
      ) {
        if (e.start >= info.stmtEnd)
          sideEffects.push({ start: e.start, end: e.end });
        if (e.kind === "call") {
          // A method call on a mutable local or passing a mutable local to a call may mutate it.
          if (e.callee.kind === "member") {
            const rs = rootSpanOf(e.callee.object);
            const loc =
              rs === undefined
                ? undefined
                : localBySpan.get(`${rs!.start}:${rs!.end}`);
            if (loc !== undefined && isMutableLocal(arenas, typing, loc!)) {
              writes.push({
                start: e.start,
                end: e.end,
                local: loc,
                isThis: false,
              });
            }
            if (usesThis(e.callee.object)) {
              writes.push({
                start: e.start,
                end: e.end,
                local: undefined,
                isThis: true,
              });
            }
          }
          for (const arg of e.args) {
            const rs = rootSpanOf(arg);
            const loc =
              rs === undefined
                ? undefined
                : localBySpan.get(`${rs!.start}:${rs!.end}`);
            if (loc !== undefined && isMutableLocal(arenas, typing, loc!)) {
              writes.push({
                start: e.start,
                end: e.end,
                local: loc,
                isThis: false,
              });
            }
          }
        }
      } else if (
        e.kind === "member" &&
        callSites.has(`${e.start}:${e.end}`) &&
        e.start >= info.stmtEnd
      ) {
        sideEffects.push({ start: e.start, end: e.end });
      }
    }
  });

  // Also include mutable borrows from the borrow log as writes.
  for (const ms of mutSpans) {
    if (ms.start < info.stmtEnd) continue;
    const loc = localBySpan.get(`${ms.start}:${ms.end}`);
    if (loc !== undefined)
      writes.push({ start: ms.start, end: ms.end, local: loc, isThis: false });
  }

  // 3. Evaluation order checks for every use.
  for (const u of uses) {
    // (a) Inlining into a loop from outside.
    for (const lp of loops) {
      if (u.start >= lp.start && u.end <= lp.end) {
        if (!initPure)
          return "inlining into a loop would change evaluation order";
        if (initMoves && (initInfo!.kind !== "ident" || useMoves > 0))
          return "inlining into a loop would move a value more than once";
        for (const w of writes) {
          if (w.start >= lp.start && w.end <= lp.end) {
            if (
              (w.local !== undefined && initReadLocals.has(w.local!)) ||
              (w.isThis && initUsesThis)
            )
              return "inlining into a loop would change evaluation order";
          }
        }
      }
    }

    // (b) Inlining into a closure from outside.
    for (const cl of closures) {
      if (u.start >= cl.start && u.end <= cl.end) {
        if (!initPure || initControl || initUsesThis)
          return "inlining into a closure would change evaluation order";
        for (const r of initReadLocals) {
          if (isMutableLocal(arenas, typing, r))
            return "inlining into a closure would change evaluation order";
        }
      }
    }

    // (c) Inlining a side-effecting initializer into a conditional branch.
    if (!initPure) {
      for (const br of branches) {
        if (u.start >= br.start && u.end <= br.end)
          return "inlining into a branch would change evaluation order";
      }
    }

    // (d) Any variable read by `init` is modified between declaration and use.
    for (const w of writes) {
      if (w.start >= info.stmtEnd && w.end <= u.start) {
        if (
          (w.local !== undefined && initReadLocals.has(w.local!)) ||
          (w.isThis && initUsesThis)
        )
          return "inlining would change evaluation order because a variable it reads is modified";
      }
    }

    // (e) Non-pure initializer moved past an intervening side effect.
    if (!initPure) {
      for (const se of sideEffects) {
        if (se.start >= info.stmtEnd && se.end <= u.start)
          return "inlining would change evaluation order";
      }
    }

    // (f) Shadowing by a later declaration between `decl` and `use`.
    for (const ld of laterDecls) {
      if (
        ld.start >= info.stmtEnd &&
        ld.end <= u.start &&
        initReadNames.has(ld.name)
      )
        return "inlining would be shadowed by a later declaration";
    }
  }

  // 4. Construct edits: remove declaration + replace each use with (parenthesized) initializer.
  const initText = text.slice(info.initStart as i64, info.initEnd as i64);
  const alreadyWrapped = isWrappedInParens(initText);
  const del = removalSpan(text, info.stmtStart, info.stmtEnd);
  let edits: TextEdit[] = [{ start: del.start, end: del.end, text: "" }];

  for (const u of uses) {
    const ctx = useContext(program, u.start, u.end, initInfo!);
    const exprStr = ctx.parens && !alreadyWrapped ? `(${initText})` : initText;
    const replacement = ctx.shorthand ? `${info.name}: ${exprStr}` : exprStr;
    edits.push({ start: u.start, end: u.end, text: replacement });
  }

  // 5. Typecheck the edited source before offering.
  const edited = applyTextEdits(text, edits);
  let files = open.clone();
  files.set(path, edited);
  try {
    const _clean = checkedWith(path, files, false);
    return { name: info.name, edits };
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    const first = firstError(e);
    return `inlining wouldn't check: ${shown(first.message, first.names)}`;
  }
}

function rootSpanOf(e: Ref<Expr>): Span | undefined {
  if (e.kind === "ident") return { start: e.start, end: e.end };
  if (e.kind === "member" || e.kind === "index") return rootSpanOf(e.object);
  if (e.kind === "nonNull") return rootSpanOf(e.expr);
  return undefined;
}
