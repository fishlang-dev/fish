import { catalogued, type CompileError } from "./diag.fsh";
import {
  parseWithComments,
  type Expr,
  type Span,
  type Stmt,
} from "./parser.fsh";
import { RULES } from "./rules.fsh";

// Turning warnings and lints off where they would point: `// fish-ignore-next-line <name>...` for
// the line after the comment, and `@allow("<name>", ...)` for a whole declaration. A name is a
// warning's, as `LINTS` gives it, its code, or a `fishc lint` rule's id. A name that turns nothing
// off is reported, as ESLint's `--report-unused-disable-directives` does, so stale ones don't pile up.

// Every `fishc lint` rule's id, as `fishc lint --rule` takes it, from the table the survey shares.
// It is kept apart from the migration lint so the checker can tell a rule from a warning without
// reaching the lint.
export { RULES } from "./rules.fsh";

// Each warning's name, by its code.
export const LINTS = new Map<string, string>([
  ["unused", "W0001"],
  ["unreachable", "W0002"],
  ["blocking", "W0004"],
  ["rc-cycle", "W0005"],
  ["deprecated", "W0006"],
  ["unused-throws", "W0007"],
  ["must-use", "W0008"],
  ["shadow", "W0010"],
  ["rust-borrow", "W0011"],
  ["cancel-hazard", "W0012"],
  ["unused-import", "W0013"],
  ["prefer-const", "W0014"],
  ["dead-code", "W0015"],
  ["dead-store", "W0016"],
  ["regex-blowup", "W0017"],
  ["lost-copy", "W0018"],
  ["stale-copy", "W0022"],
  ["unstopped", "W0023"],
  ["js-export", "W0024"],
  ["deep-copy", "W0025"],
  ["external-date", "W0026"],
  ["int-division", "W0027"],
  ["sequential-promise", "W0028"],
]);

// The warnings only a js build gives, whose suppressions another build can't tell are stale.
export const JS_ONLY = new Set(["unstopped", "W0023", "js-export", "W0024"]);

// The warnings a program has to turn on, with `// fish-warn <name>...` for the rest of its file or
// `@warn("<name>", ...)` for a declaration, as `Suppression`s are written.
export const OPT_IN = new Set(["shadow", "W0010", "prefer-const", "W0014"]);

// A suppression: where it is written, the names it gives, and the source it covers.
export type Suppression = Span & { names: string[]; within: Span };

const COMMENT = /\/\/[ \t]*fish-ignore-next-line\b([^\n]*)/g;

// The `// fish-ignore-next-line` comments of a file's text, whose offsets start at `base`.
export function commentSuppressions(src: string, base: usize): Suppression[] {
  let out: Suppression[] = [];
  let comments: Set<usize> | undefined = undefined;
  for (const m of src.matchAll(COMMENT)) {
    const at = m.index! as i64;
    if (comments === undefined) comments = lineComments(src);
    if (!comments!.has(at as usize)) continue;
    const lineEnd = src.indexOf("\n", at);
    if (lineEnd < 0) continue;
    const nextEnd = src.indexOf("\n", lineEnd + 1);
    const end: usize = nextEnd < 0 ? src.length : (nextEnd as usize);
    out.push({
      names: namesIn(m[1]!),
      start: base + (at as usize),
      end: base + (at as usize) + m[0]!.length,
      within: { start: base + (lineEnd as usize) + 1, end: base + end },
    });
  }
  return out;
}

// Where each `//` comment of `src` starts, from its parse, so the same text inside a string or a
// template isn't taken for one. Only a file a scan found a match in is parsed again.
function lineComments(src: string): Set<usize> {
  let starts = new Set<usize>();
  try {
    const parsed = parseWithComments(src, { last: 0 });
    for (const c of parsed.comments) if (c.kind === "line") starts.add(c.start);
  } catch (e) {
    // A file that doesn't parse is reported by its check; every match is taken as written.
    for (let i = src.indexOf("//"); i >= 0; i = src.indexOf("//", i + 1))
      starts.add(i as usize);
  }
  return starts;
}

// The names a comment lists, split by spaces or commas.
export function namesIn(text: string): string[] {
  return text.split(/[\s,]+/).filter((n) => n !== "");
}

// Whether `name` turns off a warning or a lint hit `code` names: a warning by its name or code, a
// lint rule by its id.
function covers(name: string, code: string): boolean {
  return name === code || LINTS.get(name) === code;
}

// `found` without what a suppression turns off, then a W0009 warning for each name of a suppression
// that turned nothing off. `ours` says which names this pass decides on: a warning's in a build, a
// rule's in `fishc lint`; any other is the other pass's, or unknown to both.
export function suppressed<T extends Span>(
  found: T[],
  codeOf: (x: Ref<T>) => string,
  sups: Ref<Suppression[]>,
  ours: (name: string) => boolean,
): { kept: T[]; unused: CompileError[] } {
  let used = new Set<string>();
  let kept: T[] = [];
  let rest = found;
  rest.reverse();
  while (rest.length > 0) {
    const x = rest.pop()!;
    let off = false;
    for (const s of sups) {
      if (x.start < s.within.start || x.start >= s.within.end) continue;
      for (const n of s.names) {
        if (!covers(n, codeOf(x))) continue;
        off = true;
        used.add(`${s.start} ${n}`);
      }
    }
    if (!off) kept.push(x);
  }
  let unused: CompileError[] = [];
  for (const s of sups) {
    if (s.names.length === 0)
      unused.push(
        catalogued("W0009", "warnings.suppressesNothing", [], s.start, s.end),
      );
    for (const n of s.names) {
      if (!ours(n) || used.has(`${s.start} ${n}`)) continue;
      const known = isWarning(n) || RULES.includes(n);
      unused.push(
        known
          ? catalogued(
              "W0009",
              "warnings.suppressionUnused",
              [n],
              s.start,
              s.end,
            )
          : catalogued(
              "W0009",
              "warnings.suppressionUnknown",
              [n, [...LINTS.keys()].map((k) => `'${k}'`).join(", ")],
              s.start,
              s.end,
            ),
      );
    }
  }
  return { kept, unused };
}

// Whether a name is a warning's, by name or code.
export function isWarning(name: string): boolean {
  return LINTS.has(name) || [...LINTS.values()].includes(name);
}

// The `// fish-warn` comments of a file's text, each covering the rest of the file.
export function commentOptIns(src: string, base: usize): Suppression[] {
  let out: Suppression[] = [];
  let comments: Set<usize> | undefined = undefined;
  for (const m of src.matchAll(/\/\/[ \t]*fish-warn\b([^\n]*)/g)) {
    if (comments === undefined) comments = lineComments(src);
    if (!comments!.has(m.index! as usize)) continue;
    const at = base + (m.index! as usize);
    out.push({
      names: namesIn(m[1]!),
      start: at,
      end: at + m[0]!.length,
      within: { start: at, end: base + src.length },
    });
  }
  return out;
}

// Whether one of `regions` turns `code` on at `at`.
export function optedIn(
  regions: Ref<Suppression[]>,
  code: string,
  at: usize,
): boolean {
  return regions.some(
    (r) =>
      at >= r.within.start &&
      at < r.within.end &&
      r.names.some((n) => covers(n, code)),
  );
}

// The `@<mark>(...)` lists, `@allow` or `@warn`, on the top-level functions and classes of
// `program`, and on the classes' members, each covering its declaration. Compiling keeps them
// among a declaration's marks, linting among its decorators.
export function allowsOf(program: Ref<Stmt[]>, mark: string): Suppression[] {
  let out: Suppression[] = [];
  for (const s of program) {
    const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (d.kind === "function") {
      allowsIn(d.marks, d, mark, out);
      allowsIn(d.decorators, d, mark, out);
    } else if (d.kind === "class") {
      allowsIn(d.marks, d, mark, out);
      allowsIn(d.decorators, d, mark, out);
      for (const m of d.members) {
        const at = { start: m.start, end: m.end };
        allowsIn(m.marks, at, mark, out);
        allowsIn(m.decorators, at, mark, out);
      }
    }
  }
  return out;
}

function allowsIn(
  decorators: Ref<Expr[] | undefined>,
  within: Ref<Span>,
  mark: string,
  out: Mut<Suppression[]>,
): void {
  if (decorators === undefined) return;
  for (const d of decorators) {
    if (
      d.kind !== "call" ||
      d.callee.kind !== "ident" ||
      d.callee.name !== mark
    )
      continue;
    let names: string[] = [];
    for (const a of d.args) if (a.kind === "string") names.push(a.value);
    out.push({
      names,
      start: d.start,
      end: d.end,
      within: { start: within.start, end: within.end },
    });
  }
}
