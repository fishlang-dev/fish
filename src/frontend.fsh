// `router.frontend(prefix, options?)` in a package whose fish.toml names `[frontend] entry`, lowered
// as a file loads: the entry bundled for the browser, with the other files of its directory,
// becomes a top-level constant served from memory as `router.static(..., { embed: true })` serves
// a directory. Every file read is added to those loading looked at, which key the build, so an
// edit to the frontend builds the binary again.
import { createHash } from "std:crypto";
import { readdirSync, readFileSync, statSync } from "std:fs";
import { dirname, join } from "std:path";
import { browserBundle } from "./bundle.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import { frontendOf } from "./manifest.fsh";
import { parse, type Expr, type Span, type Stmt } from "./parser.fsh";
import { nextId, respanStmt, Rewrites, walk, type Ids } from "./nodes.fsh";
import { cloneExpr, rebuiltStmts } from "./rebuild.fsh";

// What a binary may embed of its frontend, its files' sizes together.
const FRONTEND_LIMIT: usize = 16 * 1024 * 1024;

// Source a browser can't run as it is, so beside the entry it is never served raw.
const SOURCE = /\.(?:[mc]?[jt]s|[jt]sx)$/;

/** @throws {CompileError} */
export function lowerFrontend(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  path: string,
  looked: Mut<string[]>,
): void {
  let hits: Expr[] = [];
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of === "expr" && isFrontendCall(x.node)) hits.push(cloneExpr(x.node));
  });
  if (hits.length === 0) return;
  const named = frontendOf(path);
  if (named === undefined) return;
  const first: Span = { start: hits[0]!.start, end: hits[0]!.end };
  if (named!.text === undefined)
    throw catalogued(
      "E1123",
      "frontend.missing",
      [named!.written],
      first.start,
      first.end,
    );
  const name = "__fshFrontend";
  const made = served(named!.path, named!.written, first, looked);
  let rewrites = new Rewrites();
  for (const call of hits) {
    if (call.kind !== "call" || call.callee.kind !== "member") continue;
    const at: Span = { start: call.start, end: call.end };
    let args: Expr[] = [
      cloneExpr(call.args[0]!),
      { id: nextId(ids), kind: "ident", name, start: at.start, end: at.end },
    ];
    if (call.args.length > 1) args.push(cloneExpr(call.args[1]!));
    else if (made.index) args.push(spaOptions(ids, at));
    const callee: Expr = {
      id: nextId(ids),
      kind: "member",
      object: cloneExpr(call.callee.object),
      name: "__staticEmbedded",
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
  statements.push(
    respanStmt(
      parsedOne(
        `const ${name}: { path: string; tag: string; bytes: u8[] }[] = [${made.items}];`,
        ids,
      ),
      first,
    ),
  );
}

// A `.frontend(prefix)` or `.frontend(prefix, options)` call.
function isFrontendCall(e: Ref<Expr>): boolean {
  if (e.kind !== "call" || e.optional || e.args.length < 1 || e.args.length > 2)
    return false;
  const callee: Ref<Expr> = e.callee;
  return (
    callee.kind === "member" && !callee.optional && callee.name === "frontend"
  );
}

// A single-page app's options: a path no file answers is given index.html, for the app's routes.
function spaOptions(ids: Mut<Ids>, at: Ref<Span>): Expr {
  const value: Expr = {
    id: nextId(ids),
    kind: "string",
    value: "index.html",
    start: at.start,
    end: at.end,
  };
  return {
    id: nextId(ids),
    kind: "object",
    props: [
      {
        id: nextId(ids),
        kind: "property",
        key: "fallback",
        value,
        start: at.start,
        end: at.end,
      },
    ],
    start: at.start,
    end: at.end,
  };
}

/** @throws {CompileError} */
function parsedOne(text: string, ids: Mut<Ids>): Stmt {
  let parsed = parse(text, ids);
  return parsed.pop()!;
}

// The constant's elements: the bundle's modules, then every other file below the entry's
// directory but hidden ones, node_modules and source, each with a weak ETag of its contents.
/** @throws {CompileError} */
function served(
  entry: string,
  written: string,
  at: Ref<Span>,
  looked: Mut<string[]>,
): { items: string; index: boolean } {
  const bundled = browserBundle(entry, written, at.clone());
  for (const f of bundled.read) looked.push(f);
  let files: [string, u8[]][] = [];
  for (const [path, source] of bundled.files)
    files.push([path, new TextEncoder().encode(source)]);
  let pending: string[] = [""];
  const root = dirname(entry);
  while (pending.length > 0) {
    const dir = pending.shift()!;
    let names: string[] = [];
    try {
      names = readdirSync(join(root, dir));
    } catch (_e) {
      continue;
    }
    names.sort();
    for (const n of names) {
      const below = dir === "" ? n : `${dir}/${n}`;
      if (n.startsWith(".") || n === "node_modules") continue;
      const full = join(root, below);
      let directory = false;
      try {
        directory = statSync(full).isDirectory();
      } catch (_e) {
        continue;
      }
      if (directory) pending.push(below);
      else if (!SOURCE.test(n) && !files.some(([p, _b]) => p === below)) {
        looked.push(full);
        try {
          files.push([below, readFileSync(full)]);
        } catch (_e) {
          throw catalogued(
            "E1123",
            "reads.cantRead",
            [below],
            at.start,
            at.end,
          );
        }
      }
    }
  }
  const index = files.some(([p, _b]) => p === "index.html");
  let items: string[] = [];
  let total: usize = 0;
  while (files.length > 0) {
    const [path, bytes] = files.shift()!;
    total += bytes.length;
    if (total > FRONTEND_LIMIT)
      throw catalogued(
        "E1123",
        "frontend.tooLarge",
        [written, `${FRONTEND_LIMIT / (1024 * 1024)}`],
        at.start,
        at.end,
      );
    const encoded = bytes.toBase64();
    const tag = `W/"${createHash("sha256").update(bytes).digest("hex").slice(0, 16)}"`;
    items.push(
      `{ path: ${JSON.stringify(path)}, tag: ${JSON.stringify(tag)}, bytes: u8.fromBase64(${JSON.stringify(encoded)}) }`,
    );
  }
  return { items: items.join(", "), index };
}
