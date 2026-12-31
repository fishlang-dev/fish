import { packageNameOf, stdReplacement } from "./deps.fsh";
import { MARKER, type Edit } from "./migrate.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import type {
  ClassMember,
  Expr,
  Param,
  Pattern,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import { applied, lineEnd } from "./routes.fsh";

// Package-to-std codemods run during `fishc port`: imports and calls of npm packages that
// `src/deps.fsh` says Fish's std replaces are rewritten to their std or global equivalents by
// table-driven rules per package group. Calls with no clean mapping are left with a `// port:
// review:` comment. Packages `src/deps.fsh` maps to std without call-level rules yet have their
// import commented with the std replacement, rather than telling the user to install them with npm.

export type PackageMigration = {
  text: string;
  count: usize;
  guided: usize;
};

type GroupId =
  | "uuid"
  | "ulid"
  | "dotenv"
  | "jwt"
  | "bcrypt"
  | "argon2"
  | "node_fetch"
  | "axios"
  | "pg"
  | "sqlite"
  | "redis"
  | "marked"
  | "sanitize"
  | "toml"
  | "text"
  | "encoding"
  | "date_fns"
  | "async"
  | "middleware"
  | "cache"
  | "decimal"
  | "smtp"
  | "pino"
  | "abort";

type PackageSpec = {
  group: GroupId;
  // The primary std module this package maps to, or "" when it maps to Fish globals.
  stdMod: string;
};

type Binding = {
  importId: usize;
  pkg: string;
  group: GroupId;
  stdMod: string;
  // "default", "namespace", or the imported export name (e.g. "v4", "sign", "Pool").
  imported: string;
  local: string;
  typeOnly: boolean;
};

type CodemodImport = {
  id: usize;
  start: usize;
  end: usize;
  module: string;
  pkg: string;
  group: GroupId;
  stdMod: string;
  sideEffect: boolean;
  typeOnly: boolean;
};

// Simple one-to-one function/constructor call rename rule: maps a package export or member name to
// a std module and export name, with optional review marker.
type DirectRule = {
  stdMod: string;
  target: string;
  review: boolean;
};

type Scope = {
  shadowed: Set<string>;
  pgPools: Set<string>;
};

type Ctx = {
  src: string;
  edits: Edit[];
  bindings: Map<string, Binding>;
  needed: Map<string, Set<string>>;
  existingStd: Map<string, Set<string>>;
  guidedKeys: Set<string>;
  rewrittenImportIds: Set<usize>;
  unmappedImportIds: Set<usize>;
  count: usize;
  guided: usize;
};

// Packages Fish's compiler resolves directly as built-in std aliases without rewriting.
const NATIVE_STD_ALIASES = new Set<string>(["zod", "express"]);

const PACKAGE_GROUPS = packageGroups();
const TEXT_DEFAULT_RENAMES = textDefaultRenames();
const TEXT_NAMED_RENAMES = textNamedRenames();
const MIDDLEWARE_RULES = middlewareRules();

function packageGroups(): Map<string, PackageSpec> {
  let m = new Map<string, PackageSpec>();
  const put = (names: Ref<string[]>, group: GroupId, stdMod: string) => {
    for (const n of names) m.set(n, { group, stdMod });
  };
  put(["uuid"], "uuid", "");
  put(["ulid"], "ulid", "std:ulid");
  put(["dotenv"], "dotenv", "std:env");
  put(["jsonwebtoken"], "jwt", "std:auth");
  put(["bcryptjs", "bcrypt"], "bcrypt", "");
  put(["argon2"], "argon2", "std:auth");
  put(["node-fetch", "cross-fetch"], "node_fetch", "");
  put(["axios"], "axios", "");
  put(["pg"], "pg", "std:postgres");
  put(["better-sqlite3"], "sqlite", "std:sqlite");
  put(["redis", "ioredis"], "redis", "std:redis");
  put(["marked"], "marked", "std:markdown");
  put(["sanitize-html", "dompurify"], "sanitize", "std:sanitize");
  put(["toml", "smol-toml", "@iarna/toml"], "toml", "std:toml");
  put(
    [
      "slugify",
      "@sindresorhus/slugify",
      "escape-html",
      "he",
      "dedent",
      "ts-dedent",
      "leven",
      "fastest-levenshtein",
      "fast-levenshtein",
      "js-levenshtein",
      "change-case",
      "camelcase",
      "snake-case",
      "param-case",
      "pascal-case",
      "constant-case",
    ],
    "text",
    "std:text",
  );
  put(["bs58", "hi-base32"], "encoding", "std:encoding");
  put(["date-fns"], "date_fns", "std:date");
  put(
    ["p-timeout", "p-map", "debounce", "lodash.debounce", "dataloader"],
    "async",
    "std:async",
  );
  put(
    ["cors", "helmet", "compression", "morgan", "etag", "connect-timeout"],
    "middleware",
    "",
  );
  put(["lru-cache", "quick-lru"], "cache", "std:cache");
  put(["decimal.js", "big.js", "bignumber.js"], "decimal", "std:decimal");
  put(["nodemailer"], "smtp", "std:smtp");
  put(["pino"], "pino", "std:log");
  put(["abort-controller"], "abort", "");
  return m;
}

function textDefaultRenames(): Map<string, string> {
  let m = new Map<string, string>();
  m.set("slugify", "slugify");
  m.set("@sindresorhus/slugify", "slugify");
  m.set("escape-html", "escapeHtml");
  m.set("dedent", "dedent");
  m.set("ts-dedent", "dedent");
  m.set("leven", "levenshtein");
  m.set("fast-levenshtein", "levenshtein");
  m.set("js-levenshtein", "levenshtein");
  m.set("camelcase", "toCamelCase");
  m.set("snake-case", "toSnakeCase");
  m.set("param-case", "toKebabCase");
  m.set("pascal-case", "toPascalCase");
  m.set("constant-case", "toConstantCase");
  return m;
}

function textNamedRenames(): Map<string, string> {
  let m = new Map<string, string>();
  m.set("camelCase", "toCamelCase");
  m.set("snakeCase", "toSnakeCase");
  m.set("kebabCase", "toKebabCase");
  m.set("paramCase", "toKebabCase");
  m.set("pascalCase", "toPascalCase");
  m.set("constantCase", "toConstantCase");
  m.set("distance", "levenshtein");
  m.set("closest", "closest");
  m.set("slugify", "slugify");
  m.set("dedent", "dedent");
  m.set("encode", "escapeHtml");
  m.set("decode", "unescapeHtml");
  return m;
}

function middlewareRules(): Map<string, DirectRule> {
  let m = new Map<string, DirectRule>();
  m.set("cors", { stdMod: "std:cors", target: "cors", review: false });
  m.set("helmet", {
    stdMod: "std:security",
    target: "securityHeaders",
    review: false,
  });
  m.set("compression", {
    stdMod: "std:compress",
    target: "compress",
    review: false,
  });
  m.set("morgan", { stdMod: "std:logger", target: "logger", review: false });
  m.set("etag", { stdMod: "std:etag", target: "etagOf", review: false });
  m.set("connect-timeout", {
    stdMod: "std:timeout",
    target: "timeout",
    review: false,
  });
  return m;
}

// Rewrites std-replaced package imports and calls in `src`, leaving unmapped calls with review
// markers and uncodemodded std-replaced package imports commented with their std replacement.
export function migratePackages(
  src: string,
  program: Ref<Stmt[]>,
): PackageMigration {
  let ctx: Ctx = {
    src,
    edits: [],
    bindings: new Map<string, Binding>(),
    needed: new Map<string, Set<string>>(),
    existingStd: new Map<string, Set<string>>(),
    guidedKeys: new Set<string>(),
    rewrittenImportIds: new Set<usize>(),
    unmappedImportIds: new Set<usize>(),
    count: 0,
    guided: 0,
  };

  let codemodImports: CodemodImport[] = [];
  for (const st of program) {
    if (st.kind !== "import") continue;
    if (st.module.startsWith("std:")) {
      let names = ctx.existingStd.get(st.module) ?? new Set<string>();
      if (st.named !== undefined) {
        for (const spec of st.named!) names.add(spec.alias ?? spec.name);
      }
      ctx.existingStd.set(st.module, names);
      continue;
    }
    const pkg = packageNameOf(st.module);
    if (pkg === undefined || NATIVE_STD_ALIASES.has(pkg!)) continue;
    const spec = PACKAGE_GROUPS.get(pkg!);
    if (spec !== undefined) {
      const sideEffect =
        st.default === undefined &&
        st.namespace === undefined &&
        (st.named === undefined || st.named!.length === 0);
      const stdMod =
        spec!.group === "middleware"
          ? (MIDDLEWARE_RULES.get(pkg!)?.stdMod ?? "")
          : spec!.stdMod;
      const importId = codemodImports.length;
      codemodImports.push({
        id: importId,
        start: st.start,
        end: st.end,
        module: st.module,
        pkg: pkg!,
        group: spec!.group,
        stdMod,
        sideEffect,
        typeOnly: st.typeOnly,
      });
      if (sideEffect) {
        if (pkg! === "dotenv") {
          ctx.edits.push({
            start: st.start,
            end: st.end,
            text: `// port: ${st.module} removed; use loadEnv<T>() from "std:env" to read .env into a typed config`,
          });
          ctx.guided++;
          ctx.count++;
        } else {
          commentStdImport(ctx, st, pkg!);
        }
        continue;
      }
      if (st.default !== undefined) {
        ctx.bindings.set(st.default!, {
          importId,
          pkg: pkg!,
          group: spec!.group,
          stdMod,
          imported: "default",
          local: st.default!,
          typeOnly: st.typeOnly,
        });
      }
      if (st.namespace !== undefined) {
        ctx.bindings.set(st.namespace!, {
          importId,
          pkg: pkg!,
          group: spec!.group,
          stdMod,
          imported: "namespace",
          local: st.namespace!,
          typeOnly: st.typeOnly,
        });
      }
      if (st.named !== undefined) {
        for (const item of st.named!) {
          const local = item.alias ?? item.name;
          ctx.bindings.set(local, {
            importId,
            pkg: pkg!,
            group: spec!.group,
            stdMod,
            imported: item.name,
            local,
            typeOnly: st.typeOnly || item.typeOnly,
          });
        }
      }
      continue;
    }
    const replacement = stdReplacement(st.module);
    if (replacement !== undefined) {
      commentStdImport(ctx, st, pkg!);
    }
  }

  if (codemodImports.length === 0 && ctx.edits.length === 0) {
    return { text: src, count: 0, guided: 0 };
  }

  if (ctx.bindings.size > 0) {
    const emptyScope: Scope = {
      shadowed: new Set<string>(),
      pgPools: new Set<string>(),
    };
    walkBlock(ctx, program, emptyScope);
  }

  // Rewrite or remove codemodded import statements.
  let emittedMods = new Set<string>();
  for (const imp of codemodImports) {
    if (imp.sideEffect) continue;
    const mod = imp.stdMod;
    if (
      !imp.typeOnly &&
      mod !== "" &&
      !emittedMods.has(mod) &&
      ctx.rewrittenImportIds.has(imp.id)
    ) {
      const wanted = ctx.needed.get(mod);
      if (wanted !== undefined && wanted!.size > 0) {
        const existing = ctx.existingStd.get(mod);
        let list: string[] = [];
        for (const name of wanted!) {
          if (existing === undefined || !existing!.has(name)) list.push(name);
        }
        list.sort();
        emittedMods.add(mod);
        if (list.length > 0) {
          ctx.edits.push({
            start: imp.start,
            end: imp.end,
            text: `import { ${list.join(", ")} } from "${mod}";`,
          });
          ctx.count++;
        } else {
          ctx.edits.push({
            start: imp.start,
            end: lineEnd(src, imp.end),
            text: "",
          });
          ctx.count++;
        }
        continue;
      }
    }
    if (
      imp.typeOnly &&
      mod !== "" &&
      !emittedMods.has(mod) &&
      ctx.rewrittenImportIds.has(imp.id)
    ) {
      const wanted = ctx.needed.get(mod);
      if (wanted !== undefined && wanted!.size > 0) {
        const existing = ctx.existingStd.get(mod);
        let list: string[] = [];
        for (const name of wanted!) {
          if (existing === undefined || !existing!.has(name)) list.push(name);
        }
        list.sort();
        emittedMods.add(mod);
        if (list.length > 0) {
          ctx.edits.push({
            start: imp.start,
            end: imp.end,
            text: `import { ${list.join(", ")} } from "${mod}";`,
          });
          ctx.count++;
        } else {
          ctx.edits.push({
            start: imp.start,
            end: lineEnd(src, imp.end),
            text: "",
          });
          ctx.count++;
        }
        continue;
      }
    }
    // No std import emitted at this position: remove only if this specific import was rewritten
    // (either to globals or merged into an already-emitted std import). Unmapped or unused imports
    // (including unmapped `import type` statements) are commented with the std replacement.
    if (ctx.rewrittenImportIds.has(imp.id)) {
      ctx.edits.push({
        start: imp.start,
        end: lineEnd(src, imp.end),
        text: "",
      });
      ctx.count++;
    } else {
      const rep = stdReplacement(imp.module) ?? imp.stdMod;
      const raw = src.slice(imp.start as i64, imp.end as i64);
      const commented = raw
        .split("\n")
        .map((l) => `// ${l}`)
        .join("\n");
      ctx.edits.push({
        start: imp.start,
        end: imp.end,
        text: `// port: replaced by std: ${rep}\n${commented}`,
      });
      ctx.guided++;
    }
  }

  return {
    text: applied(src, 0, src.length, ctx.edits),
    count: ctx.count,
    guided: ctx.guided,
  };
}

function commentStdImport(ctx: Mut<Ctx>, st: Ref<Stmt>, pkg: string): void {
  const rep = stdReplacement(pkg) ?? pkg;
  const raw = ctx.src.slice(st.start as i64, st.end as i64);
  const commented = raw
    .split("\n")
    .map((l) => `// ${l}`)
    .join("\n");
  ctx.edits.push({
    start: st.start,
    end: st.end,
    text: `// port: replaced by std: ${rep}\n${commented}`,
  });
  ctx.guided++;
}

function lookupBinding(
  ctx: Ref<Ctx>,
  name: string,
  shadowed: Ref<Set<string>>,
): Binding | undefined {
  if (shadowed.has(name)) return undefined;
  return ctx.bindings.get(name);
}

function lookupValueBinding(
  ctx: Ref<Ctx>,
  name: string,
  shadowed: Ref<Set<string>>,
): Binding | undefined {
  const b = lookupBinding(ctx, name, shadowed);
  if (b === undefined || b!.typeOnly) return undefined;
  return b;
}

function mappedTypeTarget(
  b: Ref<Binding>,
): { stdMod: string; name: string } | undefined {
  if (b.group === "cache") return { stdMod: "std:cache", name: "Cache" };
  if (b.group === "pg" && b.imported === "Pool")
    return { stdMod: "std:postgres", name: "Pool" };
  if (b.group === "sqlite" && (b.imported === "default" || b.imported === "Database"))
    return { stdMod: "std:sqlite", name: "Database" };
  if (b.group === "decimal" && (b.imported === "default" || b.imported === "Decimal"))
    return { stdMod: "std:decimal", name: "Decimal" };
  if (
    b.group === "async" &&
    b.pkg === "dataloader" &&
    (b.imported === "default" || b.imported === "DataLoader")
  )
    return { stdMod: "std:async", name: "DataLoader" };
  return undefined;
}

function cloneScope(scope: Ref<Scope>): Scope {
  let shadowed = new Set<string>();
  for (const name of scope.shadowed) shadowed.add(name);
  let pgPools = new Set<string>();
  for (const name of scope.pgPools) pgPools.add(name);
  return { shadowed, pgPools };
}

function bindScopeName(scope: Mut<Scope>, name: string): void {
  scope.shadowed.add(name);
  scope.pgPools.delete(name);
}

function collectPatternNames(p: Ref<Pattern>, out: Mut<Scope>): void {
  switch (p.kind) {
    case "ident":
      bindScopeName(out, p.name);
      return;
    case "object":
      for (const prop of p.props) collectPatternNames(prop.value, out);
      if (p.rest !== undefined) collectPatternNames(p.rest!, out);
      return;
    case "array":
      for (const el of p.elements)
        if (el !== undefined) collectPatternNames(el!, out);
      if (p.rest !== undefined) collectPatternNames(p.rest!, out);
      return;
    case "default":
      collectPatternNames(p.target, out);
      return;
    case "typed":
      collectPatternNames(p.target, out);
      return;
    case "at":
      collectPatternNames(p.target, out);
      collectPatternNames(p.pattern, out);
      return;
    default:
      return;
  }
}

function collectParamNames(params: Ref<Param[]>, out: Mut<Scope>): void {
  for (const p of params) collectPatternNames(p.pattern, out);
}

function isPgPoolInit(
  ctx: Ref<Ctx>,
  init: Ref<Expr | undefined>,
  shadowed: Ref<Set<string>>,
): boolean {
  if (init === undefined) return false;
  const expr: Ref<Expr> = init!;
  if (expr.kind !== "new") return false;
  const callee: Ref<Expr> = expr.callee;
  if (callee.kind === "ident") {
    const b = lookupValueBinding(ctx, callee.name, shadowed);
    return b !== undefined && b!.group === "pg" && b!.imported === "Pool";
  }
  if (
    callee.kind === "member" &&
    callee.name === "Pool" &&
    callee.object.kind === "ident"
  ) {
    const b = lookupValueBinding(ctx, callee.object.name, shadowed);
    return b !== undefined && b!.group === "pg";
  }
  return false;
}

function walkBlock(
  ctx: Mut<Ctx>,
  stmts: Ref<Stmt[]>,
  outer: Ref<Scope>,
): void {
  let scope = cloneScope(outer);
  // Hoist block-level function and class names so mutually recursive or forward-referenced local
  // declarations shadow imported names throughout the block.
  for (const st of stmts) {
    const inner: Ref<Stmt> = st.kind === "export" ? st.body : st;
    if (inner.kind === "function" && inner.name !== "")
      bindScopeName(scope, inner.name);
    else if (inner.kind === "class" && inner.name !== undefined)
      bindScopeName(scope, inner.name!);
  }
  for (const st of stmts) {
    if (st.kind === "import") continue;
    walkNode(ctx, { of: "stmt", node: st }, st.start, scope);
    const inner: Ref<Stmt> = st.kind === "export" ? st.body : st;
    if (inner.kind === "let") {
      for (const d of inner.declarations) {
        const isPool =
          d.target.kind === "ident" &&
          isPgPoolInit(ctx, d.init, scope.shadowed);
        collectPatternNames(d.target, scope);
        if (isPool && d.target.kind === "ident")
          scope.pgPools.add(d.target.name);
      }
    }
  }
}

function walkNode(
  ctx: Mut<Ctx>,
  n: AnyNode,
  stmtStart: usize,
  scope: Ref<Scope>,
): void {
  let atStmt = stmtStart;
  if (n.of === "stmt") {
    const st: Ref<Stmt> = n.node;
    atStmt = st.start;
    // Statement-level `dotenv.config(...)` or `config(...)`: replace the whole statement with a
    // port comment so top-level or block calls don't leave a dangling expression or fail checking.
    if (st.kind === "expr" && isDotenvConfigCall(ctx, st.expr, scope.shadowed)) {
      const importId = dotenvConfigImportId(ctx, st.expr, scope.shadowed);
      ctx.edits.push({
        start: st.start,
        end: st.end,
        text: `// port: dotenv.config() removed; use loadEnv<T>() from "std:env" to read .env into a typed config`,
      });
      if (importId !== undefined) ctx.rewrittenImportIds.add(importId!);
      ctx.count++;
      ctx.guided++;
      return;
    }
    if (st.kind === "block") {
      walkBlock(ctx, st.body, scope);
      return;
    }
    if (st.kind === "function") {
      for (const tp of st.typeParams)
        walkNode(ctx, { of: "typeParam", node: tp }, atStmt, scope);
      for (const p of st.params)
        walkNode(ctx, { of: "param", node: p }, atStmt, scope);
      if (st.returnType !== undefined)
        walkNode(ctx, { of: "typeNode", node: st.returnType! }, atStmt, scope);
      if (st.body !== undefined) {
        let fnScope = cloneScope(scope);
        collectParamNames(st.params, fnScope);
        walkBlock(ctx, st.body!, fnScope);
      }
      return;
    }
    if (st.kind === "if") {
      walkNode(ctx, { of: "expr", node: st.cond }, atStmt, scope);
      walkBlock(ctx, st.then, scope);
      if (st.else !== undefined) walkBlock(ctx, st.else!, scope);
      return;
    }
    if (st.kind === "while" || st.kind === "doWhile") {
      walkNode(ctx, { of: "expr", node: st.cond }, atStmt, scope);
      walkBlock(ctx, st.body, scope);
      return;
    }
    if (st.kind === "for") {
      let loopScope = cloneScope(scope);
      if (st.init !== undefined) {
        const init: Ref<Stmt> = st.init!;
        walkNode(ctx, { of: "stmt", node: init }, atStmt, loopScope);
        if (init.kind === "let") {
          for (const d of init.declarations)
            collectPatternNames(d.target, loopScope);
        }
      }
      if (st.test !== undefined)
        walkNode(ctx, { of: "expr", node: st.test! }, atStmt, loopScope);
      if (st.update !== undefined)
        walkNode(ctx, { of: "expr", node: st.update! }, atStmt, loopScope);
      walkBlock(ctx, st.body, loopScope);
      return;
    }
    if (st.kind === "forIn" || st.kind === "forOf") {
      walkNode(ctx, { of: "expr", node: st.right }, atStmt, scope);
      let loopScope = cloneScope(scope);
      const left: Ref<Stmt | Pattern> = st.left;
      if (left.kind === "let") {
        for (const d of left.declarations)
          collectPatternNames(d.target, loopScope);
      }
      walkBlock(ctx, st.body, loopScope);
      return;
    }
    if (st.kind === "try") {
      walkBlock(ctx, st.block, scope);
      if (st.handler !== undefined) {
        let catchScope = cloneScope(scope);
        if (st.param !== undefined) collectPatternNames(st.param!, catchScope);
        walkBlock(ctx, st.handler!, catchScope);
      }
      if (st.finalizer !== undefined) walkBlock(ctx, st.finalizer!, scope);
      return;
    }
  } else if (n.of === "classMember") {
    const m: Ref<ClassMember> = n.node;
    if (
      (m.kind === "method" ||
        m.kind === "constructor" ||
        m.kind === "get" ||
        m.kind === "set") &&
      m.body !== undefined
    ) {
      for (const p of m.params)
        walkNode(ctx, { of: "param", node: p }, atStmt, scope);
      if (m.kind !== "constructor" && m.returnType !== undefined)
        walkNode(ctx, { of: "typeNode", node: m.returnType! }, atStmt, scope);
      let memberScope = cloneScope(scope);
      collectParamNames(m.params, memberScope);
      walkBlock(ctx, m.body!, memberScope);
      return;
    }
  } else if (n.of === "typeNode") {
    const t: Ref<TypeNode> = n.node;
    if (t.kind === "ref") {
      const b = lookupBinding(ctx, t.name, scope.shadowed);
      if (b !== undefined) {
        const mapped = mappedTypeTarget(b!);
        if (mapped !== undefined) {
          if (t.name !== mapped!.name) {
            ctx.edits.push({
              start: t.start,
              end: t.start + t.name.length,
              text: mapped!.name,
            });
            ctx.count++;
          }
          needImport(ctx, mapped!.stdMod, mapped!.name);
          ctx.rewrittenImportIds.add(b!.importId);
        }
      }
    }
  } else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "arrow") {
      for (const tp of e.typeParams)
        walkNode(ctx, { of: "typeParam", node: tp }, atStmt, scope);
      for (const p of e.params)
        walkNode(ctx, { of: "param", node: p }, atStmt, scope);
      if (e.returnType !== undefined)
        walkNode(ctx, { of: "typeNode", node: e.returnType! }, atStmt, scope);
      let fnScope = cloneScope(scope);
      collectParamNames(e.params, fnScope);
      if (Array.isArray(e.body)) {
        walkBlock(ctx, e.body, fnScope);
      } else {
        walkNode(ctx, { of: "expr", node: e.body }, atStmt, fnScope);
      }
      return;
    }
    if (e.kind === "function") {
      for (const tp of e.typeParams)
        walkNode(ctx, { of: "typeParam", node: tp }, atStmt, scope);
      for (const p of e.params)
        walkNode(ctx, { of: "param", node: p }, atStmt, scope);
      if (e.returnType !== undefined)
        walkNode(ctx, { of: "typeNode", node: e.returnType! }, atStmt, scope);
      let fnScope = cloneScope(scope);
      if (e.name !== undefined && e.name! !== "")
        bindScopeName(fnScope, e.name!);
      collectParamNames(e.params, fnScope);
      walkBlock(ctx, e.body, fnScope);
      return;
    }
    if (e.kind === "call") {
      if (tryRewriteCall(ctx, e, atStmt, scope)) return;
    } else if (e.kind === "new") {
      if (tryRewriteNew(ctx, e, atStmt, scope)) return;
    }
  }
  forEachChild(n, (c) => walkNode(ctx, c, atStmt, scope));
}

function isDotenvConfigCall(
  ctx: Ref<Ctx>,
  e: Ref<Expr>,
  shadowed: Ref<Set<string>>,
): boolean {
  return dotenvConfigImportId(ctx, e, shadowed) !== undefined;
}

function dotenvConfigImportId(
  ctx: Ref<Ctx>,
  e: Ref<Expr>,
  shadowed: Ref<Set<string>>,
): usize | undefined {
  if (e.kind !== "call") return undefined;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind === "ident") {
    const b = lookupValueBinding(ctx, callee.name, shadowed);
    return b !== undefined && b!.group === "dotenv" && b!.imported === "config"
      ? b!.importId
      : undefined;
  }
  if (
    callee.kind === "member" &&
    callee.name === "config" &&
    callee.object.kind === "ident"
  ) {
    const b = lookupValueBinding(ctx, callee.object.name, shadowed);
    return b !== undefined &&
      b!.group === "dotenv" &&
      (b!.imported === "default" || b!.imported === "namespace")
      ? b!.importId
      : undefined;
  }
  return undefined;
}

function tryRewriteCall(
  ctx: Mut<Ctx>,
  e: Ref<Expr>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (e.kind !== "call") return false;
  const callee: Ref<Expr> = e.callee;

  // `pool.end()` on a pg Pool -> `pool.close()`.
  if (
    callee.kind === "member" &&
    callee.name === "end" &&
    callee.object.kind === "ident" &&
    scope.pgPools.has(callee.object.name) &&
    e.args.length === 0
  ) {
    ctx.edits.push({
      start: e.start,
      end: e.end,
      text: `${callee.object.name}.close()`,
    });
    ctx.count++;
    return true;
  }

  let binding: Binding | undefined = undefined;
  let memberName: string | undefined = undefined;
  if (callee.kind === "ident") {
    binding = lookupValueBinding(ctx, callee.name, scope.shadowed);
  } else if (callee.kind === "member" && callee.object.kind === "ident") {
    binding = lookupValueBinding(ctx, callee.object.name, scope.shadowed);
    memberName = callee.name;
  }
  if (binding === undefined) return false;
  const b = binding!;

  // Determine the logical operation name: either the member name (for default/namespace calls)
  // or the imported name (for named imports / default call).
  const op =
    memberName !== undefined
      ? memberName!
      : b.imported === "default" || b.imported === "namespace"
        ? "default"
        : b.imported;

  switch (b.group) {
    case "uuid":
      return rewriteUuid(ctx, b, op, e, e.args, stmtStart, scope);
    case "ulid":
      return rewriteUlid(ctx, b, op, e, e.args, stmtStart, scope);
    case "dotenv":
      return rewriteDotenv(ctx, b, op, e, e.args, stmtStart, scope);
    case "jwt":
      return rewriteJwt(ctx, b, op, e, e.args, stmtStart, scope);
    case "bcrypt":
      return rewriteBcrypt(ctx, b, op, e, e.args, stmtStart, scope);
    case "argon2":
      return rewriteArgon2(ctx, b, op, e, e.args, stmtStart, scope);
    case "node_fetch":
      return rewriteNodeFetch(ctx, b, op, e, e.args, stmtStart, scope);
    case "axios":
      return rewriteAxios(ctx, b, op, e, e.args, stmtStart, scope);
    case "redis":
      return rewriteRedisCall(ctx, b, op, e, e.args, stmtStart, scope);
    case "marked":
      return rewriteMarked(ctx, b, op, e, e.args, stmtStart, scope);
    case "sanitize":
      return rewriteSanitize(ctx, b, op, e, e.args, stmtStart, scope);
    case "toml":
      return rewriteToml(ctx, b, op, e, e.args, stmtStart, scope);
    case "text":
      return rewriteText(ctx, b, op, e, e.args, stmtStart, scope);
    case "encoding":
      return rewriteEncoding(ctx, b, op, e, e.args, stmtStart, scope);
    case "date_fns":
      return rewriteDateFns(ctx, b, op, e, e.args, stmtStart, scope);
    case "async":
      return rewriteAsyncCall(ctx, b, op, e, e.args, stmtStart, scope);
    case "middleware":
      return rewriteMiddleware(ctx, b, op, e, e.args, stmtStart, scope);
    case "smtp":
      return rewriteSmtp(ctx, b, op, e, e.args, stmtStart, scope);
    case "pino":
      return rewritePino(ctx, b, op, e, e.args, stmtStart, scope);
    default:
      markUnmapped(
        ctx,
        b,
        op,
        stmtStart,
        `${b.pkg}.${op} has no direct std mapping; check ${stdReplacement(b.pkg) ?? b.stdMod}`,
      );
      return false;
  }
}

function tryRewriteNew(
  ctx: Mut<Ctx>,
  e: Ref<Expr>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (e.kind !== "new") return false;
  const callee: Ref<Expr> = e.callee;
  let binding: Binding | undefined = undefined;
  let memberName: string | undefined = undefined;
  if (callee.kind === "ident") {
    binding = lookupValueBinding(ctx, callee.name, scope.shadowed);
  } else if (callee.kind === "member" && callee.object.kind === "ident") {
    binding = lookupValueBinding(ctx, callee.object.name, scope.shadowed);
    memberName = callee.name;
  }
  if (binding === undefined) return false;
  const b = binding!;
  const op =
    memberName !== undefined
      ? memberName!
      : b.imported === "default" || b.imported === "namespace"
        ? "default"
        : b.imported;
  const empty: Expr[] = [];
  const rawArgs: Ref<Expr[]> = e.args === undefined ? empty : e.args!;

  switch (b.group) {
    case "pg": {
      if (op === "Pool") {
        needImport(ctx, "std:postgres", "Pool");
        const connProp =
          rawArgs.length === 1
            ? objectPropExpr(rawArgs[0]!, "connectionString")
            : undefined;
        if (connProp !== undefined) {
          const urlText = subExpr(ctx, connProp!, stmtStart, scope);
          replaceExpr(ctx, e, `await Pool.connect(${urlText})`, b.importId);
          return true;
        }
        if (rawArgs.length === 1 && rawArgs[0]!.kind !== "object") {
          const urlText = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
          replaceExpr(ctx, e, `await Pool.connect(${urlText})`, b.importId);
          return true;
        }
        markUnmapped(
          ctx,
          b,
          "Pool",
          stmtStart,
          `std:postgres Pool.connect(url) takes a connection URL string instead of a pg PoolConfig object`,
        );
        return false;
      }
      markUnmapped(
        ctx,
        b,
        op,
        stmtStart,
        `pg.${op} has no direct std:postgres equivalent; use Pool.connect(url) from "std:postgres"`,
      );
      return false;
    }
    case "sqlite": {
      if (op === "default" || op === "Database") {
        needImport(ctx, "std:sqlite", "Database");
        if (rawArgs.length === 1) {
          const pathText = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
          replaceExpr(ctx, e, `await Database.open(${pathText})`, b.importId);
          return true;
        }
        if (rawArgs.length >= 2) {
          const pathText = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
          replaceExpr(
            ctx,
            e,
            `await Database.open(${pathText}) ${MARKER}`,
            b.importId,
          );
          guideAt(
            ctx,
            stmtStart,
            `review: better-sqlite3 options differ from std:sqlite Database.open(path, { readonly?, wal?, busyTimeout? })`,
          );
          return true;
        }
      }
      markUnmapped(
        ctx,
        b,
        op,
        stmtStart,
        `better-sqlite3.${op} has no direct std:sqlite mapping`,
      );
      return false;
    }
    case "redis": {
      if (b.pkg === "ioredis" && (op === "default" || op === "Redis")) {
        needImport(ctx, "std:redis", "createClient");
        if (rawArgs.length === 0) {
          replaceExpr(ctx, e, "createClient()", b.importId);
          return true;
        }
        if (rawArgs.length === 1 && rawArgs[0]!.kind !== "object") {
          const urlText = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
          replaceExpr(ctx, e, `createClient({ url: ${urlText} })`, b.importId);
          return true;
        }
        markUnmapped(
          ctx,
          b,
          "Redis",
          stmtStart,
          `std:redis createClient({ url?, poolSize? }) takes a URL string rather than ioredis host/port options`,
        );
        return false;
      }
      return false;
    }
    case "cache": {
      needImport(ctx, "std:cache", "Cache");
      const ta = formatTypeArgs(ctx, e.typeArgs, stmtStart, scope);
      const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
      replaceExpr(ctx, e, `new Cache${ta}(${args.join(", ")})`, b.importId);
      return true;
    }
    case "decimal": {
      needImport(ctx, "std:decimal", "Decimal");
      const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
      replaceExpr(ctx, e, `new Decimal(${args.join(", ")})`, b.importId);
      return true;
    }
    case "async": {
      if (b.pkg === "dataloader" && (op === "default" || op === "DataLoader")) {
        needImport(ctx, "std:async", "DataLoader");
        const ta = formatTypeArgs(ctx, e.typeArgs, stmtStart, scope);
        const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
        replaceExpr(
          ctx,
          e,
          `new DataLoader${ta}(${args.join(", ")})`,
          b.importId,
        );
        return true;
      }
      return false;
    }
    case "abort": {
      replaceExpr(ctx, e, `new AbortController()`, b.importId);
      return true;
    }
    default:
      markUnmapped(
        ctx,
        b,
        op,
        stmtStart,
        `new ${b.pkg}.${op}() has no direct std mapping; check ${stdReplacement(b.pkg) ?? b.stdMod}`,
      );
      return false;
  }
}

function rewriteUuid(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  _scope: Ref<Scope>,
): boolean {
  if (op === "v4" && rawArgs.length === 0) {
    replaceExpr(ctx, e, "crypto.randomUUID()", b.importId);
    return true;
  }
  if (op === "v7" && rawArgs.length === 0) {
    replaceExpr(ctx, e, "crypto.randomUUIDv7()", b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `uuid.${op} has no direct std equivalent; Fish provides crypto.randomUUID() (v4) and crypto.randomUUIDv7() (v7)`,
  );
  return false;
}

function rewriteUlid(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "ulid" || op === "default") {
    needImport(ctx, "std:ulid", "ulid");
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `ulid(${args.join(", ")})`, b.importId);
    return true;
  }
  if (op === "decodeTime") {
    needImport(ctx, "std:ulid", "decodeTime");
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `decodeTime(${args.join(", ")})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `ulid.${op} has no direct std:ulid equivalent; std:ulid provides ulid() and decodeTime(id)`,
  );
  return false;
}

function rewriteDotenv(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "parse" && rawArgs.length === 1) {
    needImport(ctx, "std:env", "parseDotenv");
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `parseDotenv(${arg0})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `dotenv.${op} has no direct std:env equivalent; use loadEnv<T>() or parseDotenv(text) from "std:env"`,
  );
  return false;
}

function rewriteJwt(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "sign" && (rawArgs.length === 2 || rawArgs.length === 3)) {
    needImport(ctx, "std:auth", "signJwt");
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    if (args.length === 2) {
      replaceExpr(ctx, e, `signJwt(${args[0]!}, ${args[1]!})`, b.importId);
      return true;
    }
    replaceExpr(
      ctx,
      e,
      `signJwt(${args[0]!}, ${args[1]!}, ${args[2]!}) ${MARKER}`,
      b.importId,
    );
    guideAt(
      ctx,
      stmtStart,
      `review: std:auth signJwt options use alg and numeric expiresIn (seconds)`,
    );
    return true;
  }
  if (op === "verify" && (rawArgs.length === 2 || rawArgs.length === 3)) {
    needImport(ctx, "std:auth", "verifyJwt");
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    const opts = args.length === 3 ? args[2]! : `{ algorithms: ["HS256"] }`;
    replaceExpr(
      ctx,
      e,
      `verifyJwt(${args[0]!}, ${args[1]!}, ${opts}) ${MARKER}`,
      b.importId,
    );
    guideAt(
      ctx,
      stmtStart,
      `review: std:auth verifyJwt<T>(token, key, { algorithms }) requires a claims type parameter <T> and explicit algorithms`,
    );
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `jsonwebtoken.${op} has no direct std:auth equivalent; std:auth provides signJwt and verifyJwt`,
  );
  return false;
}

function rewriteBcrypt(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "hash" && (rawArgs.length === 1 || rawArgs.length === 2)) {
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    const opts =
      args.length === 2
        ? `{ algorithm: "bcrypt", cost: ${args[1]!} }`
        : `"bcrypt"`;
    replaceExpr(ctx, e, `Bun.password.hash(${args[0]!}, ${opts})`, b.importId);
    return true;
  }
  if (op === "hashSync" && (rawArgs.length === 1 || rawArgs.length === 2)) {
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    const opts =
      args.length === 2
        ? `{ algorithm: "bcrypt", cost: ${args[1]!} }`
        : `"bcrypt"`;
    replaceExpr(
      ctx,
      e,
      `Bun.password.hashSync(${args[0]!}, ${opts})`,
      b.importId,
    );
    return true;
  }
  if (op === "compare" && rawArgs.length === 2) {
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(
      ctx,
      e,
      `Bun.password.verify(${args[0]!}, ${args[1]!})`,
      b.importId,
    );
    return true;
  }
  if (op === "compareSync" && rawArgs.length === 2) {
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(
      ctx,
      e,
      `Bun.password.verifySync(${args[0]!}, ${args[1]!})`,
      b.importId,
    );
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `${b.pkg}.${op} has no direct Bun.password equivalent; Bun.password handles salts automatically in hash/verify`,
  );
  return false;
}

function rewriteArgon2(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "hash" && rawArgs.length === 1) {
    needImport(ctx, "std:auth", "hashPassword");
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `hashPassword(${arg0})`, b.importId);
    return true;
  }
  if (op === "verify" && rawArgs.length === 2) {
    // argon2.verify takes (hash, plain); std:auth's verifyPassword takes (password, hash).
    needImport(ctx, "std:auth", "verifyPassword");
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `verifyPassword(${args[1]!}, ${args[0]!})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `argon2.${op} has no direct std:auth equivalent; std:auth provides hashPassword(password) and verifyPassword(password, hash)`,
  );
  return false;
}

function rewriteNodeFetch(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "default" || op === "fetch") {
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `fetch(${args.join(", ")})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `${b.pkg}.${op} has no direct global fetch equivalent`,
  );
  return false;
}

function rewriteAxios(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "get" && rawArgs.length === 1) {
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `fetch(${arg0})`, b.importId);
    return true;
  }
  if (op === "delete" && rawArgs.length === 1) {
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `fetch(${arg0}, { method: "DELETE" })`, b.importId);
    return true;
  }
  if (op === "head" && rawArgs.length === 1) {
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `fetch(${arg0}, { method: "HEAD" })`, b.importId);
    return true;
  }
  if (
    (op === "post" || op === "put" || op === "patch") &&
    (rawArgs.length === 1 || rawArgs.length === 2)
  ) {
    const method = op.toUpperCase();
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    if (args.length === 1) {
      replaceExpr(
        ctx,
        e,
        `fetch(${args[0]!}, { method: "${method}" })`,
        b.importId,
      );
    } else {
      replaceExpr(
        ctx,
        e,
        `fetch(${args[0]!}, { method: "${method}", headers: { "content-type": "application/json" }, body: JSON.stringify(${args[1]!}) })`,
        b.importId,
      );
    }
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `axios.${op} has no direct fetch equivalent; build the Request/fetch options directly`,
  );
  return false;
}

function rewriteRedisCall(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "createClient") {
    needImport(ctx, "std:redis", "createClient");
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `createClient(${args.join(", ")})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `${b.pkg}.${op} has no direct std:redis mapping; use createClient from "std:redis"`,
  );
  return false;
}

function rewriteMarked(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (
    (op === "default" || op === "marked" || op === "parse") &&
    rawArgs.length === 1
  ) {
    needImport(ctx, "std:markdown", "markdownToHtml");
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `markdownToHtml(${arg0})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `marked.${op} has no direct std:markdown equivalent; std:markdown provides markdownToHtml(text, options?)`,
  );
  return false;
}

function rewriteSanitize(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (
    ((b.pkg === "sanitize-html" && op === "default") ||
      (b.pkg === "dompurify" && op === "sanitize")) &&
    rawArgs.length === 1
  ) {
    needImport(ctx, "std:sanitize", "sanitizeHtml");
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `sanitizeHtml(${arg0})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `${b.pkg}.${op} has no direct std:sanitize mapping; std:sanitize provides sanitizeHtml(html, options?)`,
  );
  return false;
}

function rewriteToml(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "parse" && rawArgs.length === 1) {
    needImport(ctx, "std:toml", "parseToml");
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `parseToml(${arg0}) ${MARKER}`, b.importId);
    guideAt(
      ctx,
      stmtStart,
      `review: std:toml parseToml<T>(text) requires a target type parameter <T>`,
    );
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `${b.pkg}.${op} has no direct std:toml equivalent; std:toml provides parseToml<T>(text)`,
  );
  return false;
}

function rewriteText(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  const target =
    op === "default"
      ? TEXT_DEFAULT_RENAMES.get(b.pkg)
      : TEXT_NAMED_RENAMES.get(op);
  if (target !== undefined) {
    needImport(ctx, "std:text", target!);
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `${target!}(${args.join(", ")})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `${b.pkg}.${op} has no direct std:text mapping`,
  );
  return false;
}

function rewriteEncoding(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (
    b.pkg === "bs58" &&
    (op === "encode" || op === "decode") &&
    rawArgs.length === 1
  ) {
    const fn = op === "encode" ? "toBase58" : "fromBase58";
    needImport(ctx, "std:encoding", fn);
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `${fn}(${arg0})`, b.importId);
    return true;
  }
  if (
    b.pkg === "hi-base32" &&
    (op === "encode" || op === "decode") &&
    rawArgs.length === 1
  ) {
    const fn = op === "encode" ? "toBase32" : "fromBase32";
    needImport(ctx, "std:encoding", fn);
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    replaceExpr(ctx, e, `${fn}(${arg0})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `${b.pkg}.${op} has no direct std:encoding equivalent`,
  );
  return false;
}

function rewriteDateFns(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "format" && rawArgs.length === 2) {
    needImport(ctx, "std:date", "format");
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `format(${args[0]!}, ${args[1]!})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `date-fns.${op} has no direct std:date equivalent; std:date provides format(date, pattern)`,
  );
  return false;
}

function rewriteAsyncCall(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (b.pkg === "p-timeout" && op === "default" && rawArgs.length === 2) {
    needImport(ctx, "std:async", "withTimeout");
    const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
    const msProp = objectPropExpr(rawArgs[1]!, "milliseconds");
    const ms =
      msProp !== undefined
        ? subExpr(ctx, msProp!, stmtStart, scope)
        : subExpr(ctx, rawArgs[1]!, stmtStart, scope);
    replaceExpr(ctx, e, `withTimeout(${arg0}, ${ms})`, b.importId);
    return true;
  }
  if (
    (b.pkg === "debounce" || b.pkg === "lodash.debounce") &&
    op === "default" &&
    rawArgs.length === 2
  ) {
    needImport(ctx, "std:async", "debounce");
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `debounce(${args[0]!}, ${args[1]!})`, b.importId);
    return true;
  }
  if (b.pkg === "p-map" && op === "default" && rawArgs.length === 3) {
    const concProp = objectPropExpr(rawArgs[2]!, "concurrency");
    if (concProp !== undefined) {
      needImport(ctx, "std:async", "mapConcurrent");
      const arg0 = subExpr(ctx, rawArgs[0]!, stmtStart, scope);
      const arg1 = subExpr(ctx, rawArgs[1]!, stmtStart, scope);
      const conc = subExpr(ctx, concProp!, stmtStart, scope);
      replaceExpr(
        ctx,
        e,
        `mapConcurrent(${arg0}, ${conc}, ${arg1})`,
        b.importId,
      );
      return true;
    }
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `${b.pkg}.${op} has no direct std:async mapping`,
  );
  return false;
}

function rewriteMiddleware(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  const rule = MIDDLEWARE_RULES.get(b.pkg);
  if (rule !== undefined && (op === "default" || op === b.pkg)) {
    needImport(ctx, rule!.stdMod, rule!.target);
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `${rule!.target}(${args.join(", ")})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `${b.pkg}.${op} has no direct std mapping`,
  );
  return false;
}

function rewriteSmtp(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "createTransport") {
    needImport(ctx, "std:smtp", "createTransport");
    const args = rewriteArgs(ctx, rawArgs, stmtStart, scope);
    replaceExpr(ctx, e, `createTransport(${args.join(", ")})`, b.importId);
    return true;
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `nodemailer.${op} has no direct std:smtp mapping; std:smtp provides createTransport and sendMail`,
  );
  return false;
}

function rewritePino(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  op: string,
  e: Ref<Expr>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): boolean {
  if (op === "default") {
    if (rawArgs.length === 0) {
      needImport(ctx, "std:log", "logger");
      replaceExpr(ctx, e, `logger("app")`, b.importId);
      return true;
    }
    if (rawArgs.length === 1) {
      const nameProp = objectPropExpr(rawArgs[0]!, "name");
      if (nameProp !== undefined) {
        needImport(ctx, "std:log", "logger");
        const nameText = subExpr(ctx, nameProp!, stmtStart, scope);
        replaceExpr(ctx, e, `logger(${nameText})`, b.importId);
        return true;
      }
    }
  }
  markUnmapped(
    ctx,
    b,
    op,
    stmtStart,
    `pino.${op} has no direct std:log mapping; std:log provides logger(module), debug, info, warn and error`,
  );
  return false;
}

function replaceExpr(
  ctx: Mut<Ctx>,
  e: Ref<Expr>,
  text: string,
  importId: usize,
): void {
  ctx.edits.push({ start: e.start, end: e.end, text });
  ctx.rewrittenImportIds.add(importId);
  ctx.count++;
}

function markUnmapped(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  _op: string,
  stmtStart: usize,
  note: string,
): void {
  ctx.unmappedImportIds.add(b.importId);
  guideAt(ctx, stmtStart, `review: ${note}`);
}

function needImport(ctx: Mut<Ctx>, mod: string, name: string): void {
  let names = ctx.needed.get(mod) ?? new Set<string>();
  names.add(name);
  ctx.needed.set(mod, names);
}

function guideAt(ctx: Mut<Ctx>, at: usize, note: string): void {
  const key = `${at}:${note}`;
  if (ctx.guidedKeys.has(key)) return;
  ctx.guidedKeys.add(key);
  ctx.edits.push({
    start: at,
    end: at,
    text: `// port: ${note}\n${indentAt(ctx.src, at)}`,
  });
  ctx.guided++;
}

function indentAt(src: string, at: usize): string {
  const nl = src.lastIndexOf("\n", at as i64);
  const line = src.slice(nl + 1, at as i64);
  let i: usize = 0;
  while (
    i < line.length &&
    (line.charAt(i as i64) === " " || line.charAt(i as i64) === "\t")
  )
    i++;
  return line.slice(0, i as i64);
}

function sliceExpr(src: string, e: Ref<Expr>): string {
  return src.slice(e.start as i64, e.end as i64);
}

function rewriteArgs(
  ctx: Mut<Ctx>,
  rawArgs: Ref<Expr[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): string[] {
  return rawArgs.map((a) => subExpr(ctx, a, stmtStart, scope));
}

// Rewrites any nested package calls inside `e` and returns the rewritten source text for `e`,
// keeping any statement-level `// port:` guide edits outside `e`'s span on `ctx.edits`.
function subExpr(
  ctx: Mut<Ctx>,
  e: Ref<Expr>,
  stmtStart: usize,
  scope: Ref<Scope>,
): string {
  const saved = ctx.edits.length;
  walkNode(ctx, { of: "expr", node: e }, stmtStart, scope);
  if (ctx.edits.length === saved) return sliceExpr(ctx.src, e);
  let inside: Edit[] = [];
  let outside: Edit[] = [];
  for (let i = saved; i < ctx.edits.length; i++) {
    const ed: Ref<Edit> = ctx.edits[i]!;
    if (ed.start >= e.start && ed.end <= e.end) {
      inside.push({ start: ed.start, end: ed.end, text: ed.text });
    } else {
      outside.push({ start: ed.start, end: ed.end, text: ed.text });
    }
  }
  while (ctx.edits.length > saved) ctx.edits.pop();
  for (const ed of outside)
    ctx.edits.push({ start: ed.start, end: ed.end, text: ed.text });
  return applied(ctx.src, e.start, e.end, inside);
}

function subType(
  ctx: Mut<Ctx>,
  t: Ref<TypeNode>,
  stmtStart: usize,
  scope: Ref<Scope>,
): string {
  const saved = ctx.edits.length;
  walkNode(ctx, { of: "typeNode", node: t }, stmtStart, scope);
  if (ctx.edits.length === saved)
    return ctx.src.slice(t.start as i64, t.end as i64);
  let inside: Edit[] = [];
  let outside: Edit[] = [];
  for (let i = saved; i < ctx.edits.length; i++) {
    const ed: Ref<Edit> = ctx.edits[i]!;
    if (ed.start >= t.start && ed.end <= t.end) {
      inside.push({ start: ed.start, end: ed.end, text: ed.text });
    } else {
      outside.push({ start: ed.start, end: ed.end, text: ed.text });
    }
  }
  while (ctx.edits.length > saved) ctx.edits.pop();
  for (const ed of outside)
    ctx.edits.push({ start: ed.start, end: ed.end, text: ed.text });
  return applied(ctx.src, t.start, t.end, inside);
}

function formatTypeArgs(
  ctx: Mut<Ctx>,
  typeArgs: Ref<TypeNode[]>,
  stmtStart: usize,
  scope: Ref<Scope>,
): string {
  if (typeArgs.length === 0) return "";
  let parts: string[] = [];
  for (const t of typeArgs) parts.push(subType(ctx, t, stmtStart, scope));
  return `<${parts.join(", ")}>`;
}

function objectPropExpr(e: Ref<Expr>, key: string): Expr | undefined {
  if (e.kind !== "object") return undefined;
  for (const p of e.props) {
    if (p.kind === "property" && typeof p.key === "string" && p.key === key) {
      return p.value.clone();
    }
  }
  return undefined;
}
