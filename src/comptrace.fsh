import { locate } from "./diag.fsh";
import { writtenAt, type SourceFile } from "./program.fsh";

// `fishc build --trace-comptime`: each call comptime code made and each macro expansion, with what
// it was given and gave, recorded in the order they started. Kept for the whole process rather than
// on a session, so the compilations macros run in record into the same trace.

// One call or expansion: `depth` counts the recorded entries it ran inside; `result` is empty
// until it ends, and `threw` marks one that ended by throwing or stopping.
export type TraceEntry = {
  kind: "call" | "macro";
  name: string;
  at: string;
  args: string[];
  result: string;
  threw: boolean;
  depth: usize;
};

type Trace = {
  on: boolean;
  filter: string;
  entries: TraceEntry[];
  open: usize[];
};

const TRACE = new Lock<Trace>({ on: false, filter: "", entries: [], open: [] });

// Longest a recorded argument or result is kept, as a quoted declaration can run to pages.
const WIDEST: usize = 200;

export function startTrace(filter: string): void {
  TRACE.update((t) => {
    t.on = true;
    t.filter = filter;
  });
}

export function traceOn(): boolean {
  return TRACE.update((t): boolean => t.on);
}

// Opens an entry, and gives its index, or -1 when the filter leaves it out: a name not the filter,
// outside every entry that was.
export function traceEnter(
  kind: "call" | "macro",
  names: string[],
  at: string,
  args: string[],
): i64 {
  let kept: string[] = [];
  for (const a of args) kept.push(cut(a));
  return TRACE.update((t): i64 => {
    if (t.filter !== "" && t.open.length === 0 && !names.includes(t.filter))
      return -1;
    const i = t.entries.length;
    t.entries.push({
      kind,
      name: names[0]!,
      at,
      args: [...kept],
      result: "",
      threw: false,
      depth: t.open.length,
    });
    t.open.push(i);
    return i as i64;
  });
}

// Closes entry `i` with its result, or as thrown when `result` is undefined.
export function traceExit(i: i64, result: string | undefined): void {
  if (i < 0) return;
  const shown = result === undefined ? "" : cut(result);
  TRACE.update((t) => {
    while (t.open.length > 0 && t.open[t.open.length - 1]! >= (i as usize))
      t.open.pop();
    t.entries[i as usize]!.result = shown;
    t.entries[i as usize]!.threw = result === undefined;
  });
}

// Replaces a closed entry's result, as a macro's is known only once its declarations are made.
export function traceResult(i: i64, result: string): void {
  if (i < 0) return;
  const shown = cut(result);
  TRACE.update((t) => {
    t.entries[i as usize]!.result = shown;
  });
}

// `file:line:col` of a program offset, among a compilation's files.
export function traceAt(files: Ref<SourceFile[]>, offset: usize): string {
  const place = writtenAt(files, offset);
  const f = files.findLast((f) => place >= f.base);
  if (f === undefined || place - f.base > f.src.length) return "";
  const at = locate(f.src, place - f.base);
  return `${f.file}:${at.line}:${at.col}`;
}

// The trace as an indented tree, a line per entry.
export function traceTree(): string {
  return TRACE.update((t): string => {
    let lines: string[] = [];
    for (const e of t.entries) {
      const what =
        e.kind === "macro"
          ? `${e.name} on ${e.args.join(", ")}`
          : `${e.name}(${e.args.join(", ")})`;
      const gave = e.threw ? "threw" : e.result;
      lines.push(
        `${"  ".repeat(e.depth)}${what} -> ${gave}${e.at === "" ? "" : `  (${e.at})`}`,
      );
    }
    return lines.length === 0
      ? "comptime trace: nothing ran\n"
      : `comptime trace:\n${lines.join("\n")}\n`;
  });
}

// The trace as JSON: an array of `{ kind, name, at, args, result, threw, calls }`, each holding
// what it ran.
export function traceJson(): string {
  return TRACE.update((t): string => {
    let pos = { i: 0 as usize };
    return nested(t.entries, 0, pos);
  });
}

function nested(
  entries: Ref<TraceEntry[]>,
  depth: usize,
  pos: Mut<{ i: usize }>,
): string {
  let parts: string[] = [];
  while (pos.i < entries.length && entries[pos.i]!.depth === depth) {
    const e: Ref<TraceEntry> = entries[pos.i]!;
    pos.i++;
    const args = e.args.map((a) => JSON.stringify(a)).join(",");
    const calls = nested(entries, depth + 1, pos);
    parts.push(
      `{"kind":${JSON.stringify(e.kind)},"name":${JSON.stringify(e.name)},"at":${JSON.stringify(e.at)},"args":[${args}],"result":${JSON.stringify(e.result)},"threw":${e.threw ? "true" : "false"},"calls":${calls}}`,
    );
  }
  return `[${parts.join(",")}]`;
}

function cut(text: string): string {
  return text.length > WIDEST ? `${text.slice(0, WIDEST as i64)}...` : text;
}
