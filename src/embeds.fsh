// `router.static(prefix, "dir", { embed: true })`, lowered as a file loads: the directory's files
// that fish.toml lists under `[comptime] reads` become a top-level constant std:comptime's
// readBytes fills while compiling, which the route serves from memory. Being listed is what keys
// a build by the files, so one added, changed or removed builds the binary again.
import { createHash } from "std:crypto";
import { readFileSync, statSync } from "std:fs";
import { relative, resolve, sep } from "std:path";
import { catalogued, CompileError } from "./diag.fsh";
import { readsOf } from "./manifest.fsh";
import { listedFiles } from "./reads.fsh";
import {
  parse,
  type Expr,
  type ObjectProp,
  type Span,
  type Stmt,
} from "./parser.fsh";
import { nextId, respanStmt, Rewrites, walk, type Ids } from "./nodes.fsh";
import { cloneExpr, rebuiltStmts } from "./rebuild.fsh";

// What a binary may embed of one directory, its files' sizes together.
const EMBED_LIMIT: usize = 4 * 1024 * 1024;

/** @throws {CompileError} */
export function lowerStaticEmbeds(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  path: string,
): void {
  let hits: Expr[] = [];
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of === "expr" && embedOption(x.node) !== undefined)
      hits.push(cloneExpr(x.node));
  });
  if (hits.length === 0) return;
  let rewrites = new Rewrites();
  let added: Stmt[] = [];
  for (const call of hits) {
    if (call.kind !== "call" || call.callee.kind !== "member") continue;
    const options: Ref<Expr> = call.args[2]!;
    if (options.kind !== "object") continue;
    const at: Span = { start: call.start, end: call.end };
    const flag = embedOption(call)!;
    if (flag.kind !== "bool")
      throw catalogued("E1112", "embeds.flag", [], flag.start, flag.end);
    const rest = options.props
      .filter((p) => !(p.kind === "property" && p.key === "embed"))
      .map((p) => cloneProp(p));
    let args: Expr[] = [cloneExpr(call.args[0]!)];
    let method = "static";
    if (flag.value) {
      const root: Ref<Expr> = call.args[1]!;
      const written =
        root.kind === "string"
          ? root.value
          : root.kind === "template" && root.exprs.length === 0
            ? root.quasis[0]!
            : undefined;
      if (written === undefined)
        throw catalogued("E1112", "embeds.literal", [], root.start, root.end);
      const name = `__fshEmbed${added.length}`;
      added.push(
        respanStmt(
          parsedOne(
            `const ${name}: { path: string; tag: string; bytes: u8[] }[] = [${embeddedFiles(path, written!, root)}];`,
            ids,
          ),
          at,
        ),
      );
      args.push(cloned(ids, name, at));
      method = "__staticEmbedded";
    } else args.push(cloneExpr(call.args[1]!));
    if (rest.length > 0)
      args.push({
        id: nextId(ids),
        kind: "object",
        props: rest,
        start: options.start,
        end: options.end,
      });
    const callee: Expr = {
      id: nextId(ids),
      kind: "member",
      object: cloneExpr(call.callee.object),
      name: method,
      optional: false,
      start: call.callee.start,
      end: call.callee.end,
    };
    rewrites.replaceAt(call.id, {
      id: nextId(ids),
      kind: "call",
      callee,
      typeArgs: [],
      args,
      optional: false,
      start: at.start,
      end: at.end,
    });
  }
  rebuiltStmts(statements, rewrites);
  if (added.length === 0) return;
  statements.unshift(
    respanStmt(
      parsedOne(
        `import { readBytes as __fshEmbedRead } from "std:comptime";`,
        ids,
      ),
      { start: hits[0]!.start, end: hits[0]!.end },
    ),
  );
  while (added.length > 0) statements.push(added.shift()!);
}

// The one statement `text` holds, parsed.
/** @throws {CompileError} */
function parsedOne(text: string, ids: Mut<Ids>): Stmt {
  let parsed = parse(text, ids);
  return parsed.pop()!;
}

// The `embed` option's value in a `.static(prefix, root, { ... })` call, written in place.
function embedOption(e: Ref<Expr>): Expr | undefined {
  if (e.kind !== "call" || e.optional || e.args.length !== 3) return undefined;
  const callee: Ref<Expr> = e.callee;
  const options: Ref<Expr> = e.args[2]!;
  if (
    callee.kind !== "member" ||
    callee.optional ||
    callee.name !== "static" ||
    options.kind !== "object"
  )
    return undefined;
  for (const p of options.props)
    if (p.kind === "property" && p.key === "embed") return cloneExpr(p.value);
  return undefined;
}

/** @throws {CompileError} */
function cloneProp(p: Ref<ObjectProp>): ObjectProp {
  if (p.kind === "property")
    return {
      id: p.id,
      kind: "property",
      key: typeof p.key === "string" ? p.key : cloneExpr(p.key),
      value: cloneExpr(p.value),
      start: p.start,
      end: p.end,
    };
  if (p.kind === "spread")
    return {
      id: p.id,
      kind: "spread",
      value: cloneExpr(p.value),
      start: p.start,
      end: p.end,
    };
  if (p.kind === "shorthand")
    return {
      id: p.id,
      kind: "shorthand",
      name: p.name,
      default: p.default === undefined ? undefined : cloneExpr(p.default!),
      start: p.start,
      end: p.end,
    };
  throw catalogued("E1112", "embeds.optionKind", [], p.start, p.end);
}

// The elements of the constant holding the files under `written`, relative to the directory
// holding fish.toml, that its reads list: each one's path below the directory, a weak ETag of
// its contents, and a readBytes of it.
/** @throws {CompileError} */
function embeddedFiles(path: string, written: string, at: Ref<Expr>): string {
  const reads = readsOf(path);
  if (reads === undefined)
    throw catalogued("E1112", "embeds.noReads", [written], at.start, at.end);
  if (written === "" || written.startsWith("/"))
    throw catalogued("E1112", "reads.notRelative", [written], at.start, at.end);
  const full = resolve(reads!.dir, written);
  const inside = relative(reads!.dir, full);
  if (inside.startsWith("..") || inside.startsWith(sep))
    throw catalogued("E1112", "reads.outside", [written], at.start, at.end);
  let directory = false;
  try {
    directory = statSync(full).isDirectory();
  } catch (_e) {
    directory = false;
  }
  if (!directory)
    throw catalogued(
      "E1112",
      "embeds.notDirectory",
      [written],
      at.start,
      at.end,
    );
  const dir = inside === "" ? "" : `${inside.split(sep).join("/")}/`;
  let items: string[] = [];
  let total: usize = 0;
  for (const file of listedFiles(reads!)) {
    const own = relative(reads!.dir, file).split(sep).join("/");
    if (!own.startsWith(dir)) continue;
    const below = own.slice(dir.length as i64);
    // A request never names a hidden file, so none is embedded.
    if (below.split("/").some((part) => part.startsWith("."))) continue;
    let bytes: u8[] = [];
    try {
      bytes = readFileSync(file);
    } catch (_e) {
      throw catalogued("E1112", "reads.cantRead", [own], at.start, at.end);
    }
    total += bytes.length;
    if (total > EMBED_LIMIT)
      throw catalogued(
        "E1112",
        "embeds.tooLarge",
        [written, `${EMBED_LIMIT / (1024 * 1024)}`],
        at.start,
        at.end,
      );
    const tag = `W/"${createHash("sha256").update(bytes).digest("hex").slice(0, 16)}"`;
    items.push(
      `{ path: ${JSON.stringify(below)}, tag: ${JSON.stringify(tag)}, bytes: __fshEmbedRead(${JSON.stringify(own)}) }`,
    );
  }
  if (items.length === 0)
    throw catalogued(
      "E1112",
      "embeds.noFiles",
      [dir === "" ? written : dir.slice(0, -1)],
      at.start,
      at.end,
    );
  return items.join(", ");
}

// `name.clone()`: a top-level const is only ever read, so the route is handed a copy of it.
export function cloned(ids: Mut<Ids>, name: string, at: Ref<Span>): Expr {
  const object: Expr = {
    id: nextId(ids),
    kind: "ident",
    name,
    start: at.start,
    end: at.end,
  };
  return {
    id: nextId(ids),
    kind: "call",
    callee: {
      id: nextId(ids),
      kind: "member",
      object,
      name: "clone",
      optional: false,
      start: at.start,
      end: at.end,
    },
    typeArgs: [],
    args: [],
    optional: false,
    start: at.start,
    end: at.end,
  };
}
