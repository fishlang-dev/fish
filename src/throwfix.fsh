// Quick fixes for a call whose error nothing handles: `throws E` added to the function the call is
// in, or the call's statement wrapped in try/catch. Each edit is tried against the checker: adding
// the clause can make the function's own callers fail, since their calls then raise the error
// unhandled, and the action's title says which.
import { CompileError, shown } from "./diag.fsh";
import { checkedWith } from "./extract.fsh";
import { walk, type AnyNode } from "./nodes.fsh";
import { parse, type Param, type Stmt, type TypeNode } from "./parser.fsh";

type Span = { start: usize; end: usize };
// `text` in place of the source from `start` to `end`.
export type Edit = { start: usize; end: usize; text: string };
// A quick fix: its title and edits, or why it can't be made.
export type ThrowFix = { title: string; edits: Edit[]; disabled?: string };

// The function a call is in: its span, where its parameters end, its return type's end, and whether
// a `throws` clause can be written on it.
type Holder = {
  start: usize;
  end: usize;
  after: usize;
  returns: usize | undefined;
  writable: boolean;
};
// The unhandled error: the type it throws and who must declare it, as the message names them.
type Unhandled = { type: string; who: string; at: Span };

const UNHANDLED = "check.mustDeclareThrows";

function lastEnd<T extends Span>(xs: Ref<T[]>, from: usize): usize {
  let end = from;
  for (const x of xs) if (x.end > end) end = x.end;
  return end;
}

function holder(
  start: usize,
  end: usize,
  after: usize,
  params: Ref<Param[]>,
  returns: Ref<TypeNode | undefined>,
  writable: boolean,
): Holder {
  return {
    start,
    end,
    after: lastEnd(params, after),
    returns: returns === undefined ? undefined : returns!.end,
    writable,
  };
}

// The character before `at`, past any whitespace.
function before(text: string, at: usize): string {
  let i = at;
  while (i > 0 && text.slice((i as i64) - 1, i as i64).trim() === "") i--;
  return i === 0 ? "" : text.slice((i as i64) - 1, i as i64);
}

// The function `n` is, if it has a body a call can be in.
function holding(text: string, n: AnyNode): Holder | undefined {
  if (n.of === "stmt") {
    const s: Ref<Stmt> = n.node;
    if (s.kind !== "function" || s.body === undefined) return undefined;
    return holder(
      s.start,
      s.end,
      lastEnd(s.typeParams, s.start),
      s.params,
      s.returnType,
      true,
    );
  }
  if (n.of === "classMember") {
    const m = n.node;
    const from = lastEnd(m.decorators, m.start);
    if (m.kind === "method" && m.body !== undefined)
      return holder(
        m.start,
        m.end,
        lastEnd(m.typeParams, from),
        m.params,
        m.returnType,
        true,
      );
    if ((m.kind === "get" || m.kind === "set") && m.body !== undefined)
      return holder(m.start, m.end, from, m.params, m.returnType, true);
    if (m.kind === "constructor" && m.body !== undefined)
      return holder(m.start, m.end, from, m.params, undefined, true);
    return undefined;
  }
  if (n.of === "objectProp") {
    const p = n.node;
    if (p.kind === "method" || p.kind === "get" || p.kind === "set")
      return holder(p.start, p.end, p.start, p.params, p.returnType, false);
    return undefined;
  }
  if (n.of !== "expr") return undefined;
  const e = n.node;
  if (e.kind === "function")
    return holder(
      e.start,
      e.end,
      lastEnd(e.typeParams, e.start),
      e.params,
      e.returnType,
      false,
    );
  if (e.kind !== "arrow") return undefined;
  // A lone parameter written without parentheses has no type, so only a closure given where a
  // function type is expected has one, and its error is reported as that type's.
  const bare =
    e.params.length === 1 && before(text, e.params[0]!.start) !== "(";
  return holder(
    e.start,
    e.end,
    lastEnd(e.typeParams, e.start),
    e.params,
    e.returnType,
    !bare,
  );
}

// The innermost function holding `at`.
function holderOf(
  text: string,
  program: Ref<Stmt[]>,
  at: Ref<Span>,
): Holder | undefined {
  let best: Holder | undefined = undefined;
  walk({ of: "stmts", node: program }, (n) => {
    const h = holding(text, n);
    if (h === undefined || h!.start > at.start || h!.end < at.end) return;
    if (best === undefined || h!.end - h!.start < best!.end - best!.start)
      best = h;
  });
  return best;
}

function unhandledAt(
  x: Ref<CompileError>,
  group: Ref<CompileError>,
  length: usize,
  start: usize,
  end: usize,
): Unhandled | undefined {
  // An error in another file lies past this one's text.
  if (
    x.key !== UNHANDLED ||
    x.args.length < 2 ||
    x.end > length ||
    x.start > end ||
    x.end < start
  )
    return undefined;
  return {
    type: shown(x.args[1]!, group.names),
    who: shown(x.args[0]!, group.names),
    at: { start: x.start, end: x.end },
  };
}

// The unhandled error from a call `start` to `end` overlaps in the entry file, of those `e` stands for.
function unhandledIn(
  e: Ref<CompileError>,
  length: usize,
  start: usize,
  end: usize,
): Unhandled | undefined {
  if (e.errors.length === 0) return unhandledAt(e, e, length, start, end);
  for (const x of e.errors) {
    const found = unhandledAt(x, e, length, start, end);
    if (found !== undefined) return found;
  }
  return undefined;
}

function applied(text: string, edits: Ref<Edit[]>): string {
  let out = text;
  for (let i = edits.length; i > 0; i--) {
    const d: Ref<Edit> = edits[i - 1]!;
    out = out.slice(0, d.start as i64) + d.text + out.slice(d.end as i64);
  }
  return out;
}

// What checking the program with `edits` made to `path` fails with, or undefined when it checks.
/** @throws {Error | IoError} */
function tried(
  path: string,
  text: string,
  open: Ref<Map<string, string>>,
  edits: Ref<Edit[]>,
): CompileError | undefined {
  let files = open.clone();
  files.set(path, applied(text, edits));
  try {
    const _clean = checkedWith(path, files, false);
    return undefined;
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    return e.clone();
  }
}

function noteCaller(
  x: Ref<CompileError>,
  group: Ref<CompileError>,
  callers: Mut<string[]>,
) {
  if (x.key !== UNHANDLED || x.args.length === 0) return;
  const who = shown(x.args[0]!, group.names);
  if (!callers.includes(who)) callers.push(who);
}

// What fails once the clause is added: the callers its error then reaches unhandled, or else the
// first error.
function consequence(e: Ref<CompileError>): string {
  let callers: string[] = [];
  if (e.errors.length === 0) noteCaller(e, e, callers);
  for (const x of e.errors) noteCaller(x, e, callers);
  if (callers.length === 0)
    return `, though the program then fails to check: ${shown(e.message, e.names)}`;
  if (callers.length === 1)
    return `, though ${callers[0]!} then fails to handle it`;
  return `, though ${callers[0]!} and ${callers.length - 1} more then fail to handle it`;
}

/** @throws {Error | IoError} */
function declaring(
  path: string,
  text: string,
  open: Ref<Map<string, string>>,
  h: Ref<Holder>,
  found: Ref<Unhandled>,
): ThrowFix {
  const clause = ` throws ${found.type}`;
  const title = `Add 'throws ${found.type}' to ${found.who}`;
  let edits: Edit[] = [];
  if (h.returns !== undefined)
    edits.push({ start: h.returns!, end: h.returns!, text: clause });
  else {
    const close = text.indexOf(")", h.after as i64);
    if (close < 0)
      return {
        title,
        edits,
        disabled: "the function's parameter list wasn't found",
      };
    edits.push({
      start: (close as usize) + 1,
      end: (close as usize) + 1,
      text: clause,
    });
  }
  const failed = tried(path, text, open, edits);
  return {
    title: failed === undefined ? title : title + consequence(failed!),
    edits,
  };
}

// The innermost statement holding `at` inside the function `h`.
function statementOf(
  program: Ref<Stmt[]>,
  h: Ref<Holder>,
  at: Ref<Span>,
): Span | undefined {
  let best: Span | undefined = undefined;
  walk({ of: "stmts", node: program }, (n) => {
    if (n.of !== "stmt") return;
    const s: Ref<Stmt> = n.node;
    if (
      s.start > at.start ||
      s.end < at.end ||
      s.start < h.start ||
      s.end > h.end ||
      (s.start === h.start && s.end === h.end)
    )
      return;
    if (best === undefined || s.end - s.start < best!.end - best!.start)
      best = { start: s.start, end: s.end };
  });
  return best;
}

/** @throws {Error | IoError} */
function wrapping(
  path: string,
  text: string,
  open: Ref<Map<string, string>>,
  program: Ref<Stmt[]>,
  h: Ref<Holder>,
  found: Ref<Unhandled>,
): ThrowFix | undefined {
  const s = statementOf(program, h, found.at);
  if (s === undefined) return undefined;
  const start = s!.start;
  // A statement's span ends before its `;`, which goes into the block with it.
  const end =
    text.slice(s!.end as i64, (s!.end as i64) + 1) === ";"
      ? s!.end + 1
      : s!.end;
  const lineStart =
    start === 0
      ? 0
      : ((text.lastIndexOf("\n", (start as i64) - 1) + 1) as usize);
  const lead = text.slice(lineStart as i64, start as i64);
  const indent = lead.trim() === "" ? lead : "";
  const lines = text.slice(start as i64, end as i64).split("\n");
  let body: string[] = [];
  for (let i: usize = 0; i < lines.length; i++)
    body.push(
      i === 0
        ? `${indent}  ${lines[i]!}`
        : lines[i]!.trim() === ""
          ? ""
          : `  ${lines[i]!}`,
    );
  const wrapped = `try {\n${body.join("\n")}\n${indent}} catch (e) {\n${indent}  // handle the '${found.type}' it throws\n${indent}}`;
  const edits = [{ start, end, text: wrapped }];
  const title = "Wrap the call in try/catch";
  const failed = tried(path, text, open, edits);
  if (failed === undefined) return { title, edits };
  return {
    title,
    edits: [],
    disabled: `wrapping it wouldn't check: ${shown(failed!.message, failed!.names)}`,
  };
}

// The quick fixes for the unhandled error from a call the selection `start` to `end` overlaps in
// `text`, the file at `path`, with `open` holding unsaved files by path; none when there is none.
/** @throws {Error | IoError} */
export function throwFixes(
  path: string,
  text: string,
  open: Ref<Map<string, string>>,
  start: usize,
  end: usize,
): ThrowFix[] {
  let fixes: ThrowFix[] = [];
  let program: Stmt[] = [];
  try {
    program = parse(text, { last: 0 });
  } catch (e) {
    return fixes;
  }
  const none: Edit[] = [];
  const failed = tried(path, text, open, none);
  if (failed === undefined) return fixes;
  const found = unhandledIn(failed!, text.length, start, end);
  if (found === undefined) return fixes;
  const h = holderOf(text, program, found!.at);
  if (h === undefined) return fixes;
  if (h!.writable) fixes.push(declaring(path, text, open, h!, found!));
  const wrapped = wrapping(path, text, open, program, h!, found!);
  if (wrapped !== undefined) fixes.push(wrapped!);
  return fixes;
}
