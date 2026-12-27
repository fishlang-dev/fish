// Extract function: the statements a selection covers moved into a new top-level function and
// called in their place. Each parameter's mode comes from what the check knows of its variable in
// the selection, since trying modes against the checker can't choose them: a by-value parameter
// for a counter the selection increments checks, and the caller's counter never changes.
import type { Arenas, InstanceId, LocalId } from "./arenas.fsh";
import { CompileError, shown, written, type BorrowEvent } from "./diag.fsh";
import { type Kept } from "./incremental.fsh";
import { cachedSession } from "./mathlib.fsh";
import { walk } from "./nodes.fsh";
import { parse, type Expr, type Stmt } from "./parser.fsh";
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
