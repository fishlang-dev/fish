// `router.static(prefix, "dir", { embed: true })`, lowered as a file loads: the directory's files
// that fish.toml lists under `[comptime] reads` become a top-level constant std:comptime's
// readBytes fills while compiling, which the route serves from memory. Being listed is what keys
// a build by the files, so one added, changed or removed builds the binary again.
// With `{ embed: true, fingerprint: true }`, each file is also given a content-hashed name,
// references inside embedded CSS files are rewritten to those fingerprinted URLs before hashing
// the CSS, and `asset("/path")` calls across the program are resolved at compile time.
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
  type Param,
  type Pattern,
  type Span,
  type Stmt,
} from "./parser.fsh";
import { nextId, respanStmt, Rewrites, walk, type Ids } from "./nodes.fsh";
import { cloneExpr, rebuiltStmts } from "./rebuild.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

// What a binary may embed of one directory, its files' sizes together.
const EMBED_LIMIT: usize = 4 * 1024 * 1024;

// The fingerprinted asset URL map collected from `router.static(..., { embed: true, fingerprint: true })`
// calls across a program: `exact` maps full URL paths (e.g. "/assets/app.js" or "/app.js") to
// their fingerprinted URLs; `short` maps unprefixed paths (e.g. "/app.js") when unambiguous;
// `ambiguous` records unprefixed paths present in more than one mounted directory.
export type FingerprintedAssets = {
  exact: Map<string, string>;
  short: Map<string, string>;
  ambiguous: Set<string>;
};

export function newFingerprintedAssets(): FingerprintedAssets {
  return {
    exact: new Map<string, string>(),
    short: new Map<string, string>(),
    ambiguous: new Set<string>(),
  };
}

function registerAsset(
  assets: Mut<FingerprintedAssets>,
  fullUrl: string,
  shortUrl: string,
  fingerprintedUrl: string,
): void {
  assets.exact.set(fullUrl, fingerprintedUrl);
  if (shortUrl !== fullUrl) {
    if (assets.ambiguous.has(shortUrl)) return;
    const prev = assets.short.get(shortUrl);
    if (prev !== undefined && prev! !== fingerprintedUrl) {
      assets.short.delete(shortUrl);
      assets.ambiguous.add(shortUrl);
    } else {
      assets.short.set(shortUrl, fingerprintedUrl);
    }
  }
}

// Normalizes a route mount prefix so "/" becomes "" and "/assets/" becomes "/assets".
export function normalizeMountPrefix(prefix: string): string {
  let p = prefix.startsWith("/") ? prefix : "/" + prefix;
  while (p.length > 1 && p.endsWith("/")) p = p.slice(0, -1);
  return p === "/" ? "" : p;
}

// Inserts a content hash before the file's extension: "css/site.css" -> "css/site.<hash>.css",
// "LICENSE" -> "LICENSE.<hash>".
export function fingerprintedName(below: string, hash: string): string {
  const slash = below.lastIndexOf("/");
  const dirPart = slash >= 0 ? below.slice(0, slash + 1) : "";
  const base = slash >= 0 ? below.slice(slash + 1) : below;
  const dot = base.lastIndexOf(".");
  if (dot > 0)
    return `${dirPart}${base.slice(0, dot)}.${hash}${base.slice(dot)}`;
  return `${dirPart}${base}.${hash}`;
}

/** @throws {CompileError} */
export function lowerStaticEmbeds(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  path: string,
  looked: Mut<string[]>,
  assets: Mut<FingerprintedAssets>,
): void {
  let hits: Expr[] = [];
  walk({ of: "stmts", node: statements }, (x) => {
    if (
      x.of === "expr" &&
      (staticOption(x.node, "embed") !== undefined ||
        staticOption(x.node, "fingerprint") !== undefined)
    )
      hits.push(cloneExpr(x.node));
  });
  if (hits.length === 0) return;
  let rewrites = new Rewrites();
  let added: Stmt[] = [];
  let anyUsesRead = false;
  for (const call of hits) {
    if (call.kind !== "call" || call.callee.kind !== "member") continue;
    const options: Ref<Expr> = call.args[2]!;
    if (options.kind !== "object") continue;
    const at: Span = { start: call.start, end: call.end };
    const embedFlag = staticOption(call, "embed");
    const fpFlag = staticOption(call, "fingerprint");
    let doEmbed = false;
    if (embedFlag !== undefined) {
      const ef = embedFlag!;
      if (ef.kind !== "bool")
        throw catalogued("E1112", "embeds.flag", [], ef.start, ef.end);
      doEmbed = ef.value;
    }
    let doFingerprint = false;
    let fpStart = at.start;
    let fpEnd = at.end;
    if (fpFlag !== undefined) {
      const ff = fpFlag!;
      if (ff.kind !== "bool")
        throw catalogued(
          "E1112",
          "embeds.fingerprintFlag",
          [],
          ff.start,
          ff.end,
        );
      doFingerprint = ff.value;
      fpStart = ff.start;
      fpEnd = ff.end;
    }
    if (doFingerprint && !doEmbed)
      throw catalogued(
        "E1112",
        "embeds.fingerprintNeedsEmbed",
        [],
        fpStart,
        fpEnd,
      );
    const rest = options.props
      .filter(
        (p) =>
          !(
            p.kind === "property" &&
            (p.key === "embed" || p.key === "fingerprint")
          ),
      )
      .map((p) => cloneProp(p));
    let args: Expr[] = [cloneExpr(call.args[0]!)];
    let method = "static";
    if (doEmbed) {
      const root: Ref<Expr> = call.args[1]!;
      const written = literalString(root);
      if (written === undefined)
        throw catalogued("E1112", "embeds.literal", [], root.start, root.end);
      let basePrefix = "";
      if (doFingerprint) {
        const prefixExpr: Ref<Expr> = call.args[0]!;
        const prefixWritten = literalString(prefixExpr);
        if (prefixWritten === undefined)
          throw catalogued(
            "E1112",
            "embeds.prefixLiteral",
            [],
            prefixExpr.start,
            prefixExpr.end,
          );
        basePrefix = normalizeMountPrefix(prefixWritten!);
      }
      const name = `__fshEmbed${added.length}`;
      const built = embeddedFiles(
        path,
        written!,
        root,
        doFingerprint,
        basePrefix,
        looked,
        assets,
      );
      if (built.usesRead) anyUsesRead = true;
      added.push(
        respanStmt(
          parsedOne(
            `const ${name}: { path: string; tag: string; bytes: u8[]; hashed: string }[] = [${built.items}];`,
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
  if (anyUsesRead)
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

// Replaces unshadowed `asset("/path")` calls with the fingerprinted URL string resolved at
// compile time, refusing unknown or non-literal asset paths with a compile error.
/** @throws {CompileError} */
export function lowerAssetCalls(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  assets: Ref<FingerprintedAssets>,
): void {
  let hits: Expr[] = [];
  collectAssetCalls({ of: "stmts", node: statements }, false, hits);
  if (hits.length === 0) return;
  let rewrites = new Rewrites();
  for (const call of hits) {
    if (call.kind !== "call") continue;
    if (call.args.length !== 1)
      throw catalogued(
        "E1112",
        "embeds.assetLiteral",
        [],
        call.start,
        call.end,
      );
    const arg: Ref<Expr> = call.args[0]!;
    const written = literalString(arg);
    if (written === undefined)
      throw catalogued("E1112", "embeds.assetLiteral", [], arg.start, arg.end);
    const normalized = written!.startsWith("/") ? written! : "/" + written!;
    let resolved = assets.exact.get(normalized);
    if (resolved === undefined) {
      if (assets.ambiguous.has(normalized))
        throw catalogued(
          "E1112",
          "embeds.assetAmbiguous",
          [written!],
          arg.start,
          arg.end,
        );
      resolved = assets.short.get(normalized);
    }
    if (resolved === undefined) {
      if (assets.exact.size === 0)
        throw catalogued(
          "E1112",
          "embeds.assetNoMount",
          [written!],
          arg.start,
          arg.end,
        );
      throw catalogued(
        "E1112",
        "embeds.assetMissing",
        [written!],
        arg.start,
        arg.end,
      );
    }
    rewrites.replaceAt(call.id, {
      id: nextId(ids),
      kind: "string",
      value: resolved!,
      start: call.start,
      end: call.end,
    });
  }
  rebuiltStmts(statements, rewrites);
}

function isAssetCall(e: Ref<Expr>): boolean {
  if (e.kind !== "call" || e.optional) return false;
  const callee: Ref<Expr> = e.callee;
  return callee.kind === "ident" && callee.name === "asset";
}

function walkParams(
  params: Ref<Param[]>,
  shadowed: boolean,
  hits: Mut<Expr[]>,
): boolean {
  let next = shadowed;
  for (const p of params) {
    for (const dec of p.decorators)
      collectAssetCalls({ of: "expr", node: dec }, next, hits);
    if (p.default !== undefined)
      collectAssetCalls({ of: "expr", node: p.default! }, next, hits);
    if (patternBinds(p.pattern, "asset")) next = true;
  }
  return next;
}

function collectAssetCalls(
  n: AnyNode,
  shadowed: boolean,
  hits: Mut<Expr[]>,
): void {
  if (n.of === "stmts") {
    let blockShadowed = shadowed;
    for (const s of n.node) {
      if (stmtHoistedDeclares(s, "asset")) blockShadowed = true;
    }
    for (const s of n.node) {
      if (s.kind === "let") {
        for (const d of s.declarations) {
          if (d.init !== undefined)
            collectAssetCalls({ of: "expr", node: d.init! }, blockShadowed, hits);
          if (patternBinds(d.target, "asset")) blockShadowed = true;
        }
      } else if (s.kind === "export" && s.body.kind === "let") {
        for (const d of s.body.declarations) {
          if (d.init !== undefined)
            collectAssetCalls({ of: "expr", node: d.init! }, blockShadowed, hits);
          if (patternBinds(d.target, "asset")) blockShadowed = true;
        }
      } else {
        collectAssetCalls({ of: "stmt", node: s }, blockShadowed, hits);
      }
    }
    return;
  }
  if (n.of === "expr") {
    if (!shadowed && isAssetCall(n.node)) {
      hits.push(cloneExpr(n.node));
      return;
    }
    if (n.node.kind === "function") {
      let fnShadowed = shadowed || n.node.name === "asset";
      fnShadowed = walkParams(n.node.params, fnShadowed, hits);
      collectAssetCalls({ of: "stmts", node: n.node.body }, fnShadowed, hits);
      return;
    }
    if (n.node.kind === "arrow") {
      const fnShadowed = walkParams(n.node.params, shadowed, hits);
      if (Array.isArray(n.node.body))
        collectAssetCalls({ of: "stmts", node: n.node.body }, fnShadowed, hits);
      else
        collectAssetCalls({ of: "expr", node: n.node.body }, fnShadowed, hits);
      return;
    }
    if (n.node.kind === "class") {
      for (const dec of n.node.decorators)
        collectAssetCalls({ of: "expr", node: dec }, shadowed, hits);
      if (n.node.extends !== undefined)
        collectAssetCalls({ of: "expr", node: n.node.extends! }, shadowed, hits);
      if (n.node.marks !== undefined) {
        for (const mk of n.node.marks!)
          collectAssetCalls({ of: "expr", node: mk }, shadowed, hits);
      }
      const clsShadowed = shadowed || n.node.name === "asset";
      for (const m of n.node.members)
        collectAssetCalls({ of: "classMember", node: m }, clsShadowed, hits);
      return;
    }
    if (n.node.kind === "match") {
      collectAssetCalls({ of: "expr", node: n.node.subject }, shadowed, hits);
      for (const arm of n.node.arms) {
        const armShadowed = shadowed || patternBinds(arm.pattern, "asset");
        if (arm.guard !== undefined)
          collectAssetCalls({ of: "expr", node: arm.guard! }, armShadowed, hits);
        if (arm.body.kind === "block")
          collectAssetCalls({ of: "stmt", node: arm.body }, armShadowed, hits);
        else
          collectAssetCalls({ of: "expr", node: arm.body }, armShadowed, hits);
      }
      return;
    }
    forEachChild(n, (c) => collectAssetCalls(c, shadowed, hits));
    return;
  }
  if (n.of === "stmt") {
    if (n.node.kind === "function") {
      const fnShadowed = walkParams(n.node.params, shadowed, hits);
      if (n.node.body !== undefined)
        collectAssetCalls({ of: "stmts", node: n.node.body! }, fnShadowed, hits);
      return;
    }
    if (n.node.kind === "try") {
      collectAssetCalls({ of: "stmts", node: n.node.block }, shadowed, hits);
      if (n.node.handler !== undefined) {
        const catchShadowed =
          shadowed ||
          (n.node.param !== undefined && patternBinds(n.node.param!, "asset"));
        collectAssetCalls(
          { of: "stmts", node: n.node.handler! },
          catchShadowed,
          hits,
        );
      }
      if (n.node.finalizer !== undefined)
        collectAssetCalls(
          { of: "stmts", node: n.node.finalizer! },
          shadowed,
          hits,
        );
      return;
    }
    if (n.node.kind === "for") {
      let loopShadowed = shadowed;
      if (n.node.init !== undefined) {
        const init: Ref<Stmt> = n.node.init!;
        if (init.kind === "let") {
          for (const d of init.declarations) {
            if (d.init !== undefined)
              collectAssetCalls(
                { of: "expr", node: d.init! },
                loopShadowed,
                hits,
              );
            if (patternBinds(d.target, "asset")) loopShadowed = true;
          }
        } else {
          collectAssetCalls({ of: "stmt", node: init }, loopShadowed, hits);
        }
      }
      if (n.node.test !== undefined)
        collectAssetCalls({ of: "expr", node: n.node.test! }, loopShadowed, hits);
      if (n.node.update !== undefined)
        collectAssetCalls(
          { of: "expr", node: n.node.update! },
          loopShadowed,
          hits,
        );
      collectAssetCalls({ of: "stmts", node: n.node.body }, loopShadowed, hits);
      return;
    }
    if (n.node.kind === "forOf" || n.node.kind === "forIn") {
      collectAssetCalls({ of: "expr", node: n.node.right }, shadowed, hits);
      const loopShadowed =
        shadowed ||
        (n.node.left.kind === "let" && stmtDeclares(n.node.left, "asset"));
      collectAssetCalls({ of: "stmts", node: n.node.body }, loopShadowed, hits);
      return;
    }
    if (n.node.kind === "switch") {
      collectAssetCalls(
        { of: "expr", node: n.node.discriminant },
        shadowed,
        hits,
      );
      let swShadowed = shadowed;
      for (const c of n.node.cases) {
        for (const s of c.body) {
          if (stmtHoistedDeclares(s, "asset")) swShadowed = true;
        }
      }
      for (const c of n.node.cases) {
        if (c.test !== undefined)
          collectAssetCalls({ of: "expr", node: c.test! }, swShadowed, hits);
        for (const s of c.body) {
          if (s.kind === "let") {
            for (const d of s.declarations) {
              if (d.init !== undefined)
                collectAssetCalls(
                  { of: "expr", node: d.init! },
                  swShadowed,
                  hits,
                );
              if (patternBinds(d.target, "asset")) swShadowed = true;
            }
          } else {
            collectAssetCalls({ of: "stmt", node: s }, swShadowed, hits);
          }
        }
      }
      return;
    }
    forEachChild(n, (c) => collectAssetCalls(c, shadowed, hits));
    return;
  }
  if (n.of === "classMember") {
    if (
      n.node.kind === "method" ||
      n.node.kind === "get" ||
      n.node.kind === "set"
    ) {
      for (const dec of n.node.decorators)
        collectAssetCalls({ of: "expr", node: dec }, shadowed, hits);
      if (n.node.marks !== undefined) {
        for (const mk of n.node.marks!)
          collectAssetCalls({ of: "expr", node: mk }, shadowed, hits);
      }
      const memberName: Ref<string | Expr> = n.node.name;
      if (typeof memberName !== "string")
        collectAssetCalls({ of: "expr", node: memberName }, shadowed, hits);
      const mShadowed = walkParams(n.node.params, shadowed, hits);
      if (n.node.body !== undefined)
        collectAssetCalls({ of: "stmts", node: n.node.body! }, mShadowed, hits);
      return;
    }
    if (n.node.kind === "constructor") {
      for (const dec of n.node.decorators)
        collectAssetCalls({ of: "expr", node: dec }, shadowed, hits);
      if (n.node.marks !== undefined) {
        for (const mk of n.node.marks!)
          collectAssetCalls({ of: "expr", node: mk }, shadowed, hits);
      }
      const mShadowed = walkParams(n.node.params, shadowed, hits);
      if (n.node.body !== undefined)
        collectAssetCalls({ of: "stmts", node: n.node.body! }, mShadowed, hits);
      return;
    }
    forEachChild(n, (c) => collectAssetCalls(c, shadowed, hits));
    return;
  }
  if (n.of === "objectProp") {
    if (
      n.node.kind === "method" ||
      n.node.kind === "get" ||
      n.node.kind === "set"
    ) {
      const propKey: Ref<string | Expr> = n.node.key;
      if (typeof propKey !== "string")
        collectAssetCalls({ of: "expr", node: propKey }, shadowed, hits);
      const mShadowed = walkParams(n.node.params, shadowed, hits);
      collectAssetCalls({ of: "stmts", node: n.node.body }, mShadowed, hits);
      return;
    }
    forEachChild(n, (c) => collectAssetCalls(c, shadowed, hits));
    return;
  }
  forEachChild(n, (c) => collectAssetCalls(c, shadowed, hits));
}

function patternBinds(p: Ref<Pattern>, name: string): boolean {
  if (p.kind === "ident") return p.name === name;
  if (p.kind === "default" || p.kind === "typed")
    return patternBinds(p.target, name);
  if (p.kind === "at")
    return patternBinds(p.target, name) || patternBinds(p.pattern, name);
  if (p.kind === "array") {
    for (const el of p.elements)
      if (el !== undefined && patternBinds(el!, name)) return true;
    return p.rest !== undefined && patternBinds(p.rest!, name);
  }
  if (p.kind === "object") {
    for (const prop of p.props)
      if (patternBinds(prop.value, name)) return true;
    return p.rest !== undefined && patternBinds(p.rest!, name);
  }
  if (p.kind === "variant") {
    if (p.args !== undefined) {
      for (const a of p.args!) if (patternBinds(a, name)) return true;
    }
    return false;
  }
  if (p.kind === "or") {
    for (const sub of p.patterns) if (patternBinds(sub, name)) return true;
    return false;
  }
  if (p.kind === "template" || p.kind === "regex") {
    for (const h of p.holes) if (patternBinds(h, name)) return true;
    return false;
  }
  return false;
}

function stmtHoistedDeclares(s: Ref<Stmt>, name: string): boolean {
  if (s.kind === "export" || s.kind === "declare")
    return stmtHoistedDeclares(s.body, name);
  if (s.kind === "function") return s.name === name;
  if (s.kind === "class") return s.name === name;
  if (s.kind === "enum") return s.name === name;
  if (s.kind === "namespace") return s.name === name;
  if (s.kind === "import") {
    if (s.default === name || s.namespace === name) return true;
    if (s.named !== undefined) {
      for (const sp of s.named!)
        if ((sp.alias ?? sp.name) === name) return true;
    }
    return false;
  }
  return false;
}

function stmtDeclares(s: Ref<Stmt>, name: string): boolean {
  if (stmtHoistedDeclares(s, name)) return true;
  if (s.kind === "export" || s.kind === "declare")
    return stmtDeclares(s.body, name);
  if (s.kind === "let") {
    for (const d of s.declarations)
      if (patternBinds(d.target, name)) return true;
    return false;
  }
  return false;
}

function literalString(e: Ref<Expr>): string | undefined {
  if (e.kind === "string") return e.value;
  if (e.kind === "template" && e.exprs.length === 0) return e.quasis[0]!;
  return undefined;
}

// The one statement `text` holds, parsed.
/** @throws {CompileError} */
function parsedOne(text: string, ids: Mut<Ids>): Stmt {
  let parsed = parse(text, ids);
  return parsed.pop()!;
}

// A named option's value in a `.static(prefix, root, { ... })` call, written in place.
function staticOption(e: Ref<Expr>, key: string): Expr | undefined {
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
    if (p.kind === "property" && p.key === key) return cloneExpr(p.value);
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

type EmbeddedEntry = {
  below: string;
  own: string;
  bytes: u8[];
  isCss: boolean;
  hashed: string;
  tag: string;
};

// The elements of the constant holding the files under `written`, relative to the directory
// holding fish.toml, that its reads list: each one's path below the directory, a weak ETag of
// its contents, its bytes, and its fingerprinted path when `fingerprint` is true.
/** @throws {CompileError} */
function embeddedFiles(
  path: string,
  written: string,
  at: Ref<Expr>,
  fingerprint: boolean,
  basePrefix: string,
  looked: Mut<string[]>,
  assets: Mut<FingerprintedAssets>,
): { items: string; usesRead: boolean } {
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
  let entries: EmbeddedEntry[] = [];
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
    looked.push(file);
    total += bytes.length;
    if (total > EMBED_LIMIT)
      throw catalogued(
        "E1112",
        "embeds.tooLarge",
        [written, `${EMBED_LIMIT / (1024 * 1024)}`],
        at.start,
        at.end,
      );
    entries.push({
      below,
      own,
      bytes,
      isCss: below.toLowerCase().endsWith(".css"),
      hashed: "",
      tag: "",
    });
  }
  if (entries.length === 0)
    throw catalogued(
      "E1112",
      "embeds.noFiles",
      [dir === "" ? written : dir.slice(0, -1)],
      at.start,
      at.end,
    );

  if (!fingerprint) {
    let items: string[] = [];
    for (const entry of entries) {
      const tag = `W/"${createHash("sha256").update(entry.bytes.clone()).digest("hex").slice(0, 16)}"`;
      items.push(
        `{ path: ${JSON.stringify(entry.below)}, tag: ${JSON.stringify(tag)}, bytes: __fshEmbedRead(${JSON.stringify(entry.own)}), hashed: "" }`,
      );
    }
    return { items: items.join(", "), usesRead: true };
  }

  let byBelow = new Map<string, usize>();
  for (let i: usize = 0; i < entries.length; i++)
    byBelow.set(entries[i]!.below, i);

  // Hash non-CSS assets first so CSS url(...) rewriting can substitute their fingerprinted names.
  let hashedByBelow = new Map<string, string>();
  for (let i: usize = 0; i < entries.length; i++) {
    if (entries[i]!.isCss) continue;
    const digest = createHash("sha256")
      .update(entries[i]!.bytes.clone())
      .digest("hex");
    const hashed = fingerprintedName(entries[i]!.below, digest.slice(0, 8));
    entries[i]!.hashed = hashed;
    entries[i]!.tag = `W/"${digest.slice(0, 16)}"`;
    hashedByBelow.set(entries[i]!.below, hashed);
  }

  // Finalize CSS files in dependency order so a CSS file's hash reflects its rewritten URLs.
  let visiting = new Set<string>();
  let done = new Set<string>();
  let cssIndices: usize[] = [];
  for (let i: usize = 0; i < entries.length; i++)
    if (entries[i]!.isCss) cssIndices.push(i);
  for (const idx of cssIndices) {
    finalizeCssEntry(
      idx,
      entries,
      byBelow,
      hashedByBelow,
      visiting,
      done,
      basePrefix,
    );
  }

  let items: string[] = [];
  for (const entry of entries) {
    const plainUrl = `${basePrefix}/${entry.below}`;
    const shortUrl = `/${entry.below}`;
    const fingerprintedUrl = `${basePrefix}/${entry.hashed}`;
    registerAsset(assets, plainUrl, shortUrl, fingerprintedUrl);
    const encoded = entry.bytes.toBase64();
    items.push(
      `{ path: ${JSON.stringify(entry.below)}, tag: ${JSON.stringify(entry.tag)}, bytes: u8.fromBase64(${JSON.stringify(encoded)}), hashed: ${JSON.stringify(entry.hashed)} }`,
    );
  }
  return { items: items.join(", "), usesRead: false };
}

function finalizeCssEntry(
  idx: usize,
  entries: Mut<EmbeddedEntry[]>,
  byBelow: Ref<Map<string, usize>>,
  hashedByBelow: Mut<Map<string, string>>,
  visiting: Mut<Set<string>>,
  done: Mut<Set<string>>,
  basePrefix: string,
): void {
  const below = entries[idx]!.below;
  if (done.has(below)) return;
  visiting.add(below);
  const cssText = new TextDecoder().decode(entries[idx]!.bytes.clone());
  const refs = collectCssAssetRefs(cssText, below, basePrefix, byBelow);
  for (const depBelow of refs) {
    const depIdx = byBelow.get(depBelow);
    const recurse =
      depIdx !== undefined &&
      entries[depIdx!]!.isCss &&
      !done.has(depBelow) &&
      !visiting.has(depBelow);
    if (recurse)
      finalizeCssEntry(
        depIdx!,
        entries,
        byBelow,
        hashedByBelow,
        visiting,
        done,
        basePrefix,
      );
  }
  const rewrittenText = rewriteCssAssetUrls(
    cssText,
    below,
    basePrefix,
    hashedByBelow,
  );
  if (rewrittenText !== cssText) {
    entries[idx]!.bytes = new TextEncoder().encode(rewrittenText);
  }
  const digest = createHash("sha256")
    .update(entries[idx]!.bytes.clone())
    .digest("hex");
  const hashed = fingerprintedName(below, digest.slice(0, 8));
  entries[idx]!.hashed = hashed;
  entries[idx]!.tag = `W/"${digest.slice(0, 16)}"`;
  hashedByBelow.set(below, hashed);
  visiting.delete(below);
  done.add(below);
}

// Normalizes a POSIX-style relative path, resolving "." and "..". Returns undefined if the path
// escapes above the root directory.
function normalizePosix(path: string): string | undefined {
  let parts: string[] = [];
  for (const seg of path.split("/")) {
    if (seg === "" || seg === ".") continue;
    if (seg === "..") {
      if (parts.length === 0) return undefined;
      parts.pop();
    } else {
      parts.push(seg);
    }
  }
  return parts.join("/");
}

// Splits a CSS URL into its path portion and any trailing "?query" / "#hash" suffix.
function splitUrlSuffix(raw: string): { path: string; suffix: string } {
  const q = raw.indexOf("?");
  const h = raw.indexOf("#");
  let cut: i64 = -1;
  if (q >= 0 && h >= 0) cut = q < h ? q : h;
  else if (q >= 0) cut = q;
  else if (h >= 0) cut = h;
  if (cut < 0) return { path: raw, suffix: "" };
  return { path: raw.slice(0, cut), suffix: raw.slice(cut) };
}

function isExternalCssUrl(path: string): boolean {
  if (path === "" || path.startsWith("#") || path.startsWith("//")) return true;
  return /^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(path);
}

function resolveTargetBelow(
  cssBelow: string,
  pathPart: string,
  basePrefix: string,
  knownHas: (below: string) => boolean,
): string | undefined {
  if (isExternalCssUrl(pathPart)) return undefined;
  if (pathPart.startsWith("/")) {
    if (basePrefix !== "" && pathPart.startsWith(basePrefix + "/")) {
      const stripped = normalizePosix(
        pathPart.slice((basePrefix.length + 1) as i64),
      );
      if (stripped !== undefined && knownHas(stripped!)) return stripped!;
    }
    const fromRoot = normalizePosix(pathPart.slice(1));
    if (fromRoot !== undefined && knownHas(fromRoot!)) return fromRoot!;
    return undefined;
  }
  const slash = cssBelow.lastIndexOf("/");
  const cssDir = slash >= 0 ? cssBelow.slice(0, slash) : "";
  const combined = cssDir === "" ? pathPart : `${cssDir}/${pathPart}`;
  const resolved = normalizePosix(combined);
  if (resolved !== undefined && knownHas(resolved!)) return resolved!;
  return undefined;
}

function isIdentChar(ch: string): boolean {
  return /^[A-Za-z0-9_-]$/.test(ch);
}

function isSpace(ch: string): boolean {
  return ch === " " || ch === "\t" || ch === "\n" || ch === "\r" || ch === "\f";
}

// Finds the index just past the closing quote matching text[start], handling backslash escapes.
function cssQuoteEnd(text: string, start: i64): i64 {
  const q = text.charAt(start);
  let i = start + 1;
  const n = text.length as i64;
  while (i < n && text.charAt(i) !== q)
    i += text.charAt(i) === "\\" ? 2 : 1;
  return i < n ? i + 1 : n;
}

// Collects the `below` paths of all embedded assets referenced by `url(...)` or `@import "..."`
// in `cssText`.
function collectCssAssetRefs(
  cssText: string,
  cssBelow: string,
  basePrefix: string,
  byBelow: Ref<Map<string, usize>>,
): string[] {
  let out: string[] = [];
  rewriteOrCollectCss(cssText, (rawUrl) => {
    const split = splitUrlSuffix(rawUrl);
    const target = resolveTargetBelow(
      cssBelow,
      split.path,
      basePrefix,
      (b) => byBelow.has(b),
    );
    if (target !== undefined) out.push(target!);
    return undefined;
  });
  return out;
}

// Rewrites `url(...)` and `@import "..."` references in `cssText` that resolve to embedded
// fingerprinted assets in `hashedByBelow`, preserving comments, quotes, query strings, and
// external/data URLs.
export function rewriteCssAssetUrls(
  cssText: string,
  cssBelow: string,
  basePrefix: string,
  hashedByBelow: Ref<Map<string, string>>,
): string {
  return rewriteOrCollectCss(cssText, (rawUrl): string | undefined => {
    const split = splitUrlSuffix(rawUrl);
    const target = resolveTargetBelow(
      cssBelow,
      split.path,
      basePrefix,
      (b) => hashedByBelow.has(b),
    );
    if (target === undefined) return undefined;
    const hashed = hashedByBelow.get(target!);
    if (hashed === undefined) return undefined;
    return `${basePrefix}/${hashed!}${split.suffix}`;
  });
}

function rewriteOrCollectCss(
  cssText: string,
  replace: (rawUrl: string) => string | undefined,
): string {
  let out = "";
  let i: i64 = 0;
  const n = cssText.length as i64;
  while (i < n) {
    const ch = cssText.charAt(i);
    // Preserve comments verbatim.
    if (ch === "/" && i + 1 < n && cssText.charAt(i + 1) === "*") {
      const close = cssText.indexOf("*/", i + 2);
      const end = close < 0 ? n : (close as i64) + 2;
      out += cssText.slice(i, end);
      i = end;
      continue;
    }
    // Preserve standalone string literals verbatim (e.g. content: "url(foo.png)").
    if (ch === '"' || ch === "'") {
      const end = cssQuoteEnd(cssText, i);
      out += cssText.slice(i, end);
      i = end;
      continue;
    }
    // Match `@import "..."`, `@import '...'`, and minified `@import"..."` / `@import'...'`.
    if (
      ch === "@" &&
      i + 7 <= n &&
      cssText.slice(i, i + 7).toLowerCase() === "@import" &&
      (i + 7 === n ||
        isSpace(cssText.charAt(i + 7)) ||
        cssText.charAt(i + 7) === '"' ||
        cssText.charAt(i + 7) === "'")
    ) {
      let j = i + 7;
      while (j < n && isSpace(cssText.charAt(j))) j++;
      if (j < n && (cssText.charAt(j) === '"' || cssText.charAt(j) === "'")) {
        const q = cssText.charAt(j);
        const end = cssQuoteEnd(cssText, j);
        if (end > j + 1 && cssText.charAt(end - 1) === q) {
          const inner = cssText.slice(j + 1, end - 1);
          const next = replace(inner);
          out += cssText.slice(i, j);
          out += next !== undefined ? `${q}${next!}${q}` : cssText.slice(j, end);
          i = end;
          continue;
        }
      }
      out += cssText.slice(i, i + 7);
      i += 7;
      continue;
    }
    // Match `url(...)` (case-insensitive) at a non-identifier boundary.
    if (
      (ch === "u" || ch === "U") &&
      i + 4 <= n &&
      cssText.slice(i, i + 4).toLowerCase() === "url(" &&
      (i === 0 || !isIdentChar(cssText.charAt(i - 1)))
    ) {
      let j = i + 4;
      while (j < n && isSpace(cssText.charAt(j))) j++;
      if (j < n && (cssText.charAt(j) === '"' || cssText.charAt(j) === "'")) {
        const q = cssText.charAt(j);
        const qEnd = cssQuoteEnd(cssText, j);
        let k = qEnd;
        while (k < n && isSpace(cssText.charAt(k))) k++;
        if (
          qEnd > j + 1 &&
          cssText.charAt(qEnd - 1) === q &&
          k < n &&
          cssText.charAt(k) === ")"
        ) {
          const inner = cssText.slice(j + 1, qEnd - 1);
          const next = replace(inner);
          if (next !== undefined) {
            out += cssText.slice(i, j);
            out += `${q}${next!}${q}`;
            out += cssText.slice(qEnd, k + 1);
          } else {
            out += cssText.slice(i, k + 1);
          }
          i = k + 1;
          continue;
        }
      } else {
        let k = j;
        while (k < n && cssText.charAt(k) !== ")" && cssText.charAt(k) !== "\n")
          k += cssText.charAt(k) === "\\" ? 2 : 1;
        if (k < n && cssText.charAt(k) === ")") {
          const raw = cssText.slice(j, k).trim();
          const next = replace(raw);
          if (next !== undefined) {
            out += `${cssText.slice(i, i + 4)}${next!})`;
          } else {
            out += cssText.slice(i, k + 1);
          }
          i = k + 1;
          continue;
        }
      }
    }
    out += ch;
    i++;
  }
  return out;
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
