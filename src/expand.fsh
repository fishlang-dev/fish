// `fishc expand`: a file's source as its macros, decorators and derives leave it, laid out by the
// formatter, as `cargo expand` shows Rust's.
import { restored } from "./placed.fsh";
import { sourced } from "./analysis.fsh";
import { stripBenches } from "./benches.fsh";
import { check } from "./check.fsh";
import {
  newCompilation,
  type Compilation,
  type Session,
} from "./compilation.fsh";
import { CompileError, copyNames } from "./diag.fsh";
import { stripFuzz } from "./fuzz.fsh";
import { lexer, type Token } from "./lexer.fsh";
import { expandMacros } from "./macros.fsh";
import { sqlSchemaOf, stylesheetOf } from "./manifest.fsh";
import { load } from "./modules.fsh";
import { nodeIdOf, respanExpr, Rewrites, walk } from "./nodes.fsh";
import { nextId } from "./ids.fsh";
import {
  parseExpression,
  type ClassMember,
  type Expr,
  type Stmt,
} from "./parser.fsh";
import { format, printOnce } from "./printer.fsh";
import {
  cloneClassMember,
  cloneExpr,
  cloneStmt,
  rebuiltStmts,
} from "./rebuild.fsh";
import { stripTests } from "./tests.fsh";
import { topologyFileOf } from "./topology.fsh";

// The entry file `file`, whose text is `src`, expanded as a build expands it before checking, its
// test, fuzz and bench blocks left out as a build leaves them. Comments aren't kept.
/** @throws {CompileError | Error | IoError} */
export function expandFile(
  session: Session,
  file: string,
  src: string,
): string {
  let compilation = newCompilation(session);
  compilation.sql = sqlSchemaOf(file);
  compilation.css = stylesheetOf(file);
  compilation.topology = topologyFileOf(file);
  let loaded = load(compilation, file, src);
  try {
    stripTests(loaded);
    stripFuzz(loaded);
    stripBenches(loaded);
    expandMacros(compilation, loaded, false, (round, macros) =>
      check(round, macros, false, true),
    );
  } catch (e) {
    if (e instanceof CompileError)
      throw sourced(e, copyNames(compilation.names), loaded.sources);
    throw e;
  }
  let at: usize = 0;
  for (let i: usize = 0; i < loaded.modules.length; i++)
    if (loaded.modules[i]!.base === 0) at = i;
  let taken = loaded.modules.splice(at as i64, 1);
  let entry = taken.shift()!;
  entry.statements = entry.statements.map((s) =>
    restored(cloneStmt(s), compilation.files),
  );
  const text = respanned(entry.statements, entry.src);
  marked(compilation, entry.statements);
  let printed = printOnce(entry.statements, text, [], compilation.ids);
  // A name a macro made carries its expansion's suffix, `name@m3`, which no program can write;
  // `name$m3` can be, and is unlikely to be written already.
  for (const n of compilation.names.local)
    if (n.includes("@m"))
      printed = printed.split(n).join(n.replace("@m", "$m"));
  try {
    return format(printed);
  } catch (e) {
    if (e instanceof CompileError)
      throw new Error(
        `internal error: the expanded source doesn't parse: ${e.message}`,
      );
    throw e;
  }
}

// The text to print `statements` against: `src`, then the text of each literal a macro made. Such
// a literal is spanned at its decorator, while the printer prints a literal as written, so each
// is given a span over its own text past the file's.
export function respanned(statements: Mut<Stmt[]>, src: string): string {
  let rewrites = new Rewrites();
  let extra = "";
  walk({ of: "stmts", node: statements }, (n) => {
    if (n.of !== "expr") return;
    const e = n.node;
    const text = literalText(e);
    if (
      text === undefined ||
      writtenAs(src.slice(e.start as i64, e.end as i64), e)
    )
      return;
    const start = (src.length + 1 + extra.length) as usize;
    extra += `${text}\n`;
    rewrites.replaceAt(
      nodeIdOf(n) as usize,
      respanExpr(cloneExpr(e), { start, end: start + (text.length as usize) }),
    );
  });
  rebuiltStmts(statements, rewrites);
  return `${src}\n${extra}`;
}

function literalText(e: Ref<Expr>): string | undefined {
  switch (e.kind) {
    case "string":
      return JSON.stringify(e.value);
    case "int":
      return `${e.value}`;
    case "float":
      return `${e.value}`;
    case "bigint":
      return `${e.value}n`;
  }
  return undefined;
}

// Whether `text` is literal `e` as written: one token of its kind, and for a string, its value.
function writtenAs(text: string, e: Ref<Expr>): boolean {
  let t: Token;
  try {
    t = lexer(text).next();
  } catch (_) {
    return false;
  }
  if (t.kind !== e.kind || t.start !== 0 || t.end !== text.length) return false;
  return e.kind !== "string" || t.text === e.value;
}

// A class's fields with the `json <attribute> <field> <argument>` marks among what it derives put
// back as the `@json` decorators they came from. The text is the compiler's own, so it parses.
function withJsonDecorators(
  compilation: Mut<Compilation>,
  members: Ref<ClassMember[]>,
  derives: Ref<string[]>,
): ClassMember[] {
  let computedMethods = new Set<string>();
  for (const mark of derives) {
    const parts = mark.split(" ");
    if (parts[0] === "json" && parts[1] === "computed" && parts.length >= 4)
      computedMethods.add(parts.slice(3).join(" "));
  }
  let out: ClassMember[] = [];
  for (const m of members) {
    if (
      m.kind === "method" &&
      typeof m.name === "string" &&
      computedMethods.has(m.name)
    )
      continue;
    if (m.kind !== "field") {
      out.push(cloneClassMember(m));
      continue;
    }
    let decorators: Expr[] = m.decorators.map((x) => cloneExpr(x));
    for (const mark of derives) {
      const parts = mark.split(" ");
      if (parts[0] !== "json" || parts[2] !== m.name) continue;
      const argument = parts.slice(3).join(" ");
      if (parts[1] === "computed") {
        const helper = members.find(
          (x) => x.kind === "method" && x.name === argument,
        );
        if (
          helper !== undefined &&
          helper.kind === "method" &&
          helper.body !== undefined &&
          helper.body.length === 1
        ) {
          const first: Ref<Stmt> = helper.body[0]!;
          if (first.kind === "return" && first.value !== undefined) {
            const callee: Expr = {
              id: nextId(compilation.ids),
              kind: "member",
              object: {
                id: nextId(compilation.ids),
                kind: "ident",
                name: "json",
                start: m.start,
                end: m.end,
              },
              name: "default",
              optional: false,
              start: m.start,
              end: m.end,
            };
            decorators.push({
              id: nextId(compilation.ids),
              kind: "call",
              callee,
              typeArgs: [],
              args: [cloneExpr(first.value!)],
              optional: false,
              start: m.start,
              end: m.end,
            });
          }
        }
        continue;
      }
      const text =
        parts[1] === "skip"
          ? "json.skip"
          : parts[1] === "rename"
            ? `json.rename(${JSON.stringify(argument)})`
            : `json.default(${argument})`;
      let made: Expr | undefined = undefined;
      try {
        made = parseExpression(text, compilation.ids);
      } catch (_) {}
      if (made !== undefined) decorators.push(made!);
    }
    out.push({ ...m, decorators });
  }
  return out;
}

// A derive the compiler implements itself has no source to show, so it stays as its decorator:
// `@derive(Json)` and `@derive(Copy)`, and `@c` for a C struct's layout. `Eq`, `Binary`, `MessagePack` and `Cbor` show as the members they add.
/** @throws {CompileError} */
function marked(compilation: Mut<Compilation>, statements: Mut<Stmt[]>) {
  let rewrites = new Rewrites();
  const json = parseExpression("derive(Json)", compilation.ids);
  const jsonStrict = parseExpression("json.strict", compilation.ids);
  const copies = parseExpression("derive(Copy)", compilation.ids);
  const c = parseExpression("c", compilation.ids);
  walk({ of: "stmts", node: statements }, (n) => {
    if (n.of !== "stmt") return;
    const d = n.node;
    if ((d.kind !== "class" && d.kind !== "enum") || d.derives === undefined)
      return;
    let marks: Expr[] = [];
    if (d.derives!.includes("Json")) marks.push(cloneExpr(json));
    if (d.derives!.includes("JsonStrict")) marks.push(cloneExpr(jsonStrict));
    if (d.derives!.includes("Copy")) marks.push(cloneExpr(copies));
    if (d.derives!.includes("C")) marks.push(cloneExpr(c));
    if (marks.length === 0) return;
    if (d.decorators !== undefined)
      for (const x of d.decorators!) marks.push(cloneExpr(x));
    let copy = cloneStmt(d);
    if (copy.kind === "class") {
      copy.decorators = marks;
      const members = withJsonDecorators(compilation, copy.members, d.derives!);
      copy.members = members;
    } else if (copy.kind === "enum") copy.decorators = marks;
    rewrites.replaceStmt(d, copy);
  });
  rebuiltStmts(statements, rewrites);
}
