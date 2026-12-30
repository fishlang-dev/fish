import { packageNameOf, stdReplacement } from "./deps.fsh";
import { MARKER, type Edit } from "./migrate.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import type { Expr, Stmt, TypeNode } from "./parser.fsh";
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
  pkg: string;
  group: GroupId;
  stdMod: string;
  // "default", "namespace", or the imported export name (e.g. "v4", "sign", "Pool").
  imported: string;
  local: string;
};

type CodemodImport = {
  start: usize;
  end: usize;
  module: string;
  pkg: string;
  group: GroupId;
  stdMod: string;
  sideEffect: boolean;
};

// Simple one-to-one function/constructor call rename rule: maps a package export or member name to
// a std module and export name, with optional review marker.
type DirectRule = {
  stdMod: string;
  target: string;
  review: boolean;
};

type Ctx = {
  src: string;
  edits: Edit[];
  bindings: Map<string, Binding>;
  pgPools: Set<string>;
  needed: Map<string, Set<string>>;
  existingStd: Map<string, Set<string>>;
  guidedKeys: Set<string>;
  rewrittenImports: Set<string>;
  unmappedImports: Set<string>;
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
    pgPools: new Set<string>(),
    needed: new Map<string, Set<string>>(),
    existingStd: new Map<string, Set<string>>(),
    guidedKeys: new Set<string>(),
    rewrittenImports: new Set<string>(),
    unmappedImports: new Set<string>(),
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
      codemodImports.push({
        start: st.start,
        end: st.end,
        module: st.module,
        pkg: pkg!,
        group: spec!.group,
        stdMod,
        sideEffect,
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
          pkg: pkg!,
          group: spec!.group,
          stdMod,
          imported: "default",
          local: st.default!,
        });
      }
      if (st.namespace !== undefined) {
        ctx.bindings.set(st.namespace!, {
          pkg: pkg!,
          group: spec!.group,
          stdMod,
          imported: "namespace",
          local: st.namespace!,
        });
      }
      if (st.named !== undefined) {
        for (const item of st.named!) {
          const local = item.alias ?? item.name;
          ctx.bindings.set(local, {
            pkg: pkg!,
            group: spec!.group,
            stdMod,
            imported: item.name,
            local,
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

  // First pass: find variables bound to `new Pool(...)` from `pg` so `pool.end()` -> `pool.close()`.
  if (ctx.bindings.size > 0) {
    for (const st of program) {
      if (st.kind !== "import") collectPgPools(ctx, { of: "stmt", node: st });
    }
    for (const st of program) {
      if (st.kind !== "import") walkNode(ctx, { of: "stmt", node: st }, st.start);
    }
  }

  // Rewrite or remove codemodded import statements.
  let emittedMods = new Set<string>();
  for (const imp of codemodImports) {
    if (imp.sideEffect) continue;
    const mod = imp.stdMod;
    if (mod !== "" && !emittedMods.has(mod)) {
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
    // No std import emitted at this position: either all calls became globals / were rewritten,
    // another import already emitted this std module, or the import had only unmapped usages.
    if (
      ctx.rewrittenImports.has(imp.pkg) ||
      (mod !== "" && emittedMods.has(mod))
    ) {
      ctx.edits.push({
        start: imp.start,
        end: lineEnd(src, imp.end),
        text: "",
      });
      ctx.count++;
    } else if (ctx.unmappedImports.has(imp.pkg)) {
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
    } else {
      // Unused import of a std-replaced package: comment it out naming the std replacement.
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

function collectPgPools(ctx: Mut<Ctx>, n: AnyNode): void {
  if (n.of === "declarator") {
    const d = n.node;
    const init: Ref<Expr | undefined> = d.init;
    if (d.target.kind === "ident" && init !== undefined) {
      const expr: Ref<Expr> = init!;
      if (expr.kind === "new") {
        const callee: Ref<Expr> = expr.callee;
        if (isPgPoolCallee(ctx, callee)) ctx.pgPools.add(d.target.name);
      }
    }
  }
  forEachChild(n, (c) => collectPgPools(ctx, c));
}

function isPgPoolCallee(ctx: Ref<Ctx>, callee: Ref<Expr>): boolean {
  if (callee.kind === "ident") {
    const b = ctx.bindings.get(callee.name);
    return b !== undefined && b!.group === "pg" && b!.imported === "Pool";
  }
  if (callee.kind === "member" && callee.name === "Pool" && callee.object.kind === "ident") {
    const b = ctx.bindings.get(callee.object.name);
    return b !== undefined && b!.group === "pg";
  }
  return false;
}

function walkNode(ctx: Mut<Ctx>, n: AnyNode, stmtStart: usize): void {
  let atStmt = stmtStart;
  if (n.of === "stmt") {
    const st: Ref<Stmt> = n.node;
    atStmt = st.start;
    // Statement-level `dotenv.config(...)` or `config(...)`: replace the whole statement with a
    // port comment so top-level or block calls don't leave a dangling expression or fail checking.
    if (st.kind === "expr" && isDotenvConfigCall(ctx, st.expr)) {
      ctx.edits.push({
        start: st.start,
        end: st.end,
        text: `// port: dotenv.config() removed; use loadEnv<T>() from "std:env" to read .env into a typed config`,
      });
      ctx.rewrittenImports.add("dotenv");
      ctx.count++;
      ctx.guided++;
      return;
    }
  } else if (n.of === "typeNode") {
    const t: Ref<TypeNode> = n.node;
    if (t.kind === "ref") {
      const b = ctx.bindings.get(t.name);
      if (b !== undefined) {
        if (b!.group === "cache") {
          ctx.edits.push({ start: t.start, end: t.end, text: "Cache" });
          needImport(ctx, "std:cache", "Cache");
          ctx.rewrittenImports.add(b!.pkg);
          ctx.count++;
          return;
        }
        if (b!.group === "pg" && b!.imported === "Pool") {
          needImport(ctx, "std:postgres", "Pool");
          ctx.rewrittenImports.add(b!.pkg);
          return;
        }
        if (b!.group === "sqlite") {
          needImport(ctx, "std:sqlite", "Database");
          ctx.rewrittenImports.add(b!.pkg);
          return;
        }
        if (b!.group === "decimal") {
          needImport(ctx, "std:decimal", "Decimal");
          ctx.rewrittenImports.add(b!.pkg);
          return;
        }
        if (b!.group === "async" && b!.pkg === "dataloader") {
          needImport(ctx, "std:async", "DataLoader");
          ctx.rewrittenImports.add(b!.pkg);
          return;
        }
      }
    }
  } else if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "call") {
      if (tryRewriteCall(ctx, e, atStmt)) return;
    } else if (e.kind === "new") {
      if (tryRewriteNew(ctx, e, atStmt)) return;
    }
  }
  forEachChild(n, (c) => walkNode(ctx, c, atStmt));
}

function isDotenvConfigCall(ctx: Ref<Ctx>, e: Ref<Expr>): boolean {
  if (e.kind !== "call") return false;
  const callee: Ref<Expr> = e.callee;
  if (callee.kind === "ident") {
    const b = ctx.bindings.get(callee.name);
    return b !== undefined && b!.group === "dotenv" && b!.imported === "config";
  }
  if (
    callee.kind === "member" &&
    callee.name === "config" &&
    callee.object.kind === "ident"
  ) {
    const b = ctx.bindings.get(callee.object.name);
    return (
      b !== undefined &&
      b!.group === "dotenv" &&
      (b!.imported === "default" || b!.imported === "namespace")
    );
  }
  return false;
}

function tryRewriteCall(
  ctx: Mut<Ctx>,
  e: Ref<Expr>,
  stmtStart: usize,
): boolean {
  if (e.kind !== "call") return false;
  const callee: Ref<Expr> = e.callee;

  // `pool.end()` on a pg Pool -> `pool.close()`.
  if (
    callee.kind === "member" &&
    callee.name === "end" &&
    callee.object.kind === "ident" &&
    ctx.pgPools.has(callee.object.name) &&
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
    binding = ctx.bindings.get(callee.name);
  } else if (callee.kind === "member" && callee.object.kind === "ident") {
    binding = ctx.bindings.get(callee.object.name);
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

  const args = e.args.map((a) => subExpr(ctx, a, stmtStart));

  switch (b.group) {
    case "uuid":
      return rewriteUuid(ctx, b, op, e, args, stmtStart);
    case "ulid":
      return rewriteUlid(ctx, b, op, e, args, stmtStart);
    case "dotenv":
      return rewriteDotenv(ctx, b, op, e, args, stmtStart);
    case "jwt":
      return rewriteJwt(ctx, b, op, e, args, stmtStart);
    case "bcrypt":
      return rewriteBcrypt(ctx, b, op, e, args, stmtStart);
    case "argon2":
      return rewriteArgon2(ctx, b, op, e, args, stmtStart);
    case "node_fetch":
      return rewriteNodeFetch(ctx, b, op, e, args, stmtStart);
    case "axios":
      return rewriteAxios(ctx, b, op, e, args, stmtStart);
    case "redis":
      return rewriteRedisCall(ctx, b, op, e, args, stmtStart);
    case "marked":
      return rewriteMarked(ctx, b, op, e, args, stmtStart);
    case "sanitize":
      return rewriteSanitize(ctx, b, op, e, args, stmtStart);
    case "toml":
      return rewriteToml(ctx, b, op, e, args, stmtStart);
    case "text":
      return rewriteText(ctx, b, op, e, args, stmtStart);
    case "encoding":
      return rewriteEncoding(ctx, b, op, e, args, stmtStart);
    case "date_fns":
      return rewriteDateFns(ctx, b, op, e, args, stmtStart);
    case "async":
      return rewriteAsyncCall(ctx, b, op, e, args, stmtStart);
    case "middleware":
      return rewriteMiddleware(ctx, b, op, e, args, stmtStart);
    case "smtp":
      return rewriteSmtp(ctx, b, op, e, args, stmtStart);
    case "pino":
      return rewritePino(ctx, b, op, e, args, stmtStart);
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
): boolean {
  if (e.kind !== "new") return false;
  const callee: Ref<Expr> = e.callee;
  let binding: Binding | undefined = undefined;
  let memberName: string | undefined = undefined;
  if (callee.kind === "ident") {
    binding = ctx.bindings.get(callee.name);
  } else if (callee.kind === "member" && callee.object.kind === "ident") {
    binding = ctx.bindings.get(callee.object.name);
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
  const args = rawArgs.map((a) => subExpr(ctx, a, stmtStart));

  switch (b.group) {
    case "pg": {
      if (op === "Pool") {
        needImport(ctx, "std:postgres", "Pool");
        const connUrl =
          rawArgs.length === 1 ? objectStringProp(ctx.src, rawArgs[0]!, "connectionString") : undefined;
        if (connUrl !== undefined) {
          replaceExpr(ctx, e, `await Pool.connect(${connUrl!})`, b.pkg);
          return true;
        }
        if (rawArgs.length === 1 && rawArgs[0]!.kind !== "object") {
          replaceExpr(ctx, e, `await Pool.connect(${args[0]!})`, b.pkg);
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
        if (args.length === 1) {
          replaceExpr(ctx, e, `await Database.open(${args[0]!})`, b.pkg);
          return true;
        }
        if (args.length >= 2) {
          replaceExpr(
            ctx,
            e,
            `await Database.open(${args[0]!}) ${MARKER}`,
            b.pkg,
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
          replaceExpr(ctx, e, "createClient()", b.pkg);
          return true;
        }
        if (rawArgs.length === 1 && rawArgs[0]!.kind !== "object") {
          replaceExpr(ctx, e, `createClient({ url: ${args[0]!} })`, b.pkg);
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
      replaceExpr(ctx, e, `new Cache(${args.join(", ")})`, b.pkg);
      return true;
    }
    case "decimal": {
      needImport(ctx, "std:decimal", "Decimal");
      replaceExpr(ctx, e, `new Decimal(${args.join(", ")})`, b.pkg);
      return true;
    }
    case "async": {
      if (b.pkg === "dataloader" && (op === "default" || op === "DataLoader")) {
        needImport(ctx, "std:async", "DataLoader");
        replaceExpr(ctx, e, `new DataLoader(${args.join(", ")})`, b.pkg);
        return true;
      }
      return false;
    }
    case "abort": {
      replaceExpr(ctx, e, `new AbortController()`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "v4" && args.length === 0) {
    replaceExpr(ctx, e, "crypto.randomUUID()", b.pkg);
    return true;
  }
  if (op === "v7" && args.length === 0) {
    replaceExpr(ctx, e, "crypto.randomUUIDv7()", b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "ulid" || op === "default") {
    needImport(ctx, "std:ulid", "ulid");
    replaceExpr(ctx, e, `ulid(${args.join(", ")})`, b.pkg);
    return true;
  }
  if (op === "decodeTime") {
    needImport(ctx, "std:ulid", "decodeTime");
    replaceExpr(ctx, e, `decodeTime(${args.join(", ")})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "parse" && args.length === 1) {
    needImport(ctx, "std:env", "parseDotenv");
    replaceExpr(ctx, e, `parseDotenv(${args[0]!})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "sign" && (args.length === 2 || args.length === 3)) {
    needImport(ctx, "std:auth", "signJwt");
    if (args.length === 2) {
      replaceExpr(ctx, e, `signJwt(${args[0]!}, ${args[1]!})`, b.pkg);
      return true;
    }
    replaceExpr(
      ctx,
      e,
      `signJwt(${args[0]!}, ${args[1]!}, ${args[2]!}) ${MARKER}`,
      b.pkg,
    );
    guideAt(
      ctx,
      stmtStart,
      `review: std:auth signJwt options use alg and numeric expiresIn (seconds)`,
    );
    return true;
  }
  if (op === "verify" && (args.length === 2 || args.length === 3)) {
    needImport(ctx, "std:auth", "verifyJwt");
    const opts = args.length === 3 ? args[2]! : `{ algorithms: ["HS256"] }`;
    replaceExpr(
      ctx,
      e,
      `verifyJwt(${args[0]!}, ${args[1]!}, ${opts}) ${MARKER}`,
      b.pkg,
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "hash" && (args.length === 1 || args.length === 2)) {
    const opts =
      args.length === 2
        ? `{ algorithm: "bcrypt", cost: ${args[1]!} }`
        : `"bcrypt"`;
    replaceExpr(ctx, e, `Bun.password.hash(${args[0]!}, ${opts})`, b.pkg);
    return true;
  }
  if (op === "hashSync" && (args.length === 1 || args.length === 2)) {
    const opts =
      args.length === 2
        ? `{ algorithm: "bcrypt", cost: ${args[1]!} }`
        : `"bcrypt"`;
    replaceExpr(ctx, e, `Bun.password.hashSync(${args[0]!}, ${opts})`, b.pkg);
    return true;
  }
  if (op === "compare" && args.length === 2) {
    replaceExpr(ctx, e, `Bun.password.verify(${args[0]!}, ${args[1]!})`, b.pkg);
    return true;
  }
  if (op === "compareSync" && args.length === 2) {
    replaceExpr(
      ctx,
      e,
      `Bun.password.verifySync(${args[0]!}, ${args[1]!})`,
      b.pkg,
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "hash" && args.length === 1) {
    needImport(ctx, "std:auth", "hashPassword");
    replaceExpr(ctx, e, `hashPassword(${args[0]!})`, b.pkg);
    return true;
  }
  if (op === "verify" && args.length === 2) {
    // argon2.verify takes (hash, plain); std:auth's verifyPassword takes (password, hash).
    needImport(ctx, "std:auth", "verifyPassword");
    replaceExpr(ctx, e, `verifyPassword(${args[1]!}, ${args[0]!})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "default" || op === "fetch") {
    replaceExpr(ctx, e, `fetch(${args.join(", ")})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "get" && args.length === 1) {
    replaceExpr(ctx, e, `fetch(${args[0]!})`, b.pkg);
    return true;
  }
  if (op === "delete" && args.length === 1) {
    replaceExpr(ctx, e, `fetch(${args[0]!}, { method: "DELETE" })`, b.pkg);
    return true;
  }
  if (op === "head" && args.length === 1) {
    replaceExpr(ctx, e, `fetch(${args[0]!}, { method: "HEAD" })`, b.pkg);
    return true;
  }
  if (
    (op === "post" || op === "put" || op === "patch") &&
    (args.length === 1 || args.length === 2)
  ) {
    const method = op.toUpperCase();
    if (args.length === 1) {
      replaceExpr(ctx, e, `fetch(${args[0]!}, { method: "${method}" })`, b.pkg);
    } else {
      replaceExpr(
        ctx,
        e,
        `fetch(${args[0]!}, { method: "${method}", headers: { "content-type": "application/json" }, body: JSON.stringify(${args[1]!}) })`,
        b.pkg,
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "createClient") {
    needImport(ctx, "std:redis", "createClient");
    replaceExpr(ctx, e, `createClient(${args.join(", ")})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if ((op === "default" || op === "marked" || op === "parse") && args.length === 1) {
    needImport(ctx, "std:markdown", "markdownToHtml");
    replaceExpr(ctx, e, `markdownToHtml(${args[0]!})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (
    ((b.pkg === "sanitize-html" && op === "default") ||
      (b.pkg === "dompurify" && op === "sanitize")) &&
    args.length === 1
  ) {
    needImport(ctx, "std:sanitize", "sanitizeHtml");
    replaceExpr(ctx, e, `sanitizeHtml(${args[0]!})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "parse" && args.length === 1) {
    needImport(ctx, "std:toml", "parseToml");
    replaceExpr(ctx, e, `parseToml(${args[0]!}) ${MARKER}`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  const target =
    op === "default"
      ? TEXT_DEFAULT_RENAMES.get(b.pkg)
      : TEXT_NAMED_RENAMES.get(op);
  if (target !== undefined) {
    needImport(ctx, "std:text", target!);
    replaceExpr(ctx, e, `${target!}(${args.join(", ")})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (b.pkg === "bs58" && (op === "encode" || op === "decode") && args.length === 1) {
    const fn = op === "encode" ? "toBase58" : "fromBase58";
    needImport(ctx, "std:encoding", fn);
    replaceExpr(ctx, e, `${fn}(${args[0]!})`, b.pkg);
    return true;
  }
  if (
    b.pkg === "hi-base32" &&
    (op === "encode" || op === "decode") &&
    args.length === 1
  ) {
    const fn = op === "encode" ? "toBase32" : "fromBase32";
    needImport(ctx, "std:encoding", fn);
    replaceExpr(ctx, e, `${fn}(${args[0]!})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "format" && args.length === 2) {
    needImport(ctx, "std:date", "format");
    replaceExpr(ctx, e, `format(${args[0]!}, ${args[1]!})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (b.pkg === "p-timeout" && op === "default" && e.kind === "call" && args.length === 2) {
    needImport(ctx, "std:async", "withTimeout");
    const ms =
      objectAnyProp(ctx.src, e.args[1]!, "milliseconds") ?? args[1]!;
    replaceExpr(ctx, e, `withTimeout(${args[0]!}, ${ms})`, b.pkg);
    return true;
  }
  if (
    (b.pkg === "debounce" || b.pkg === "lodash.debounce") &&
    op === "default" &&
    args.length === 2
  ) {
    needImport(ctx, "std:async", "debounce");
    replaceExpr(ctx, e, `debounce(${args[0]!}, ${args[1]!})`, b.pkg);
    return true;
  }
  if (b.pkg === "p-map" && op === "default" && e.kind === "call" && args.length === 3) {
    const conc = objectAnyProp(ctx.src, e.args[2]!, "concurrency");
    if (conc !== undefined) {
      needImport(ctx, "std:async", "mapConcurrent");
      replaceExpr(
        ctx,
        e,
        `mapConcurrent(${args[0]!}, ${conc!}, ${args[1]!})`,
        b.pkg,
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  const rule = MIDDLEWARE_RULES.get(b.pkg);
  if (rule !== undefined && (op === "default" || op === b.pkg)) {
    needImport(ctx, rule!.stdMod, rule!.target);
    replaceExpr(ctx, e, `${rule!.target}(${args.join(", ")})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "createTransport") {
    needImport(ctx, "std:smtp", "createTransport");
    replaceExpr(ctx, e, `createTransport(${args.join(", ")})`, b.pkg);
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
  args: Ref<string[]>,
  stmtStart: usize,
): boolean {
  if (op === "default" && e.kind === "call") {
    needImport(ctx, "std:log", "logger");
    if (args.length === 0) {
      replaceExpr(ctx, e, `logger("app")`, b.pkg);
      return true;
    }
    if (args.length === 1) {
      const name = objectStringProp(ctx.src, e.args[0]!, "name");
      if (name !== undefined) {
        replaceExpr(ctx, e, `logger(${name!})`, b.pkg);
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
  pkg: string,
): void {
  ctx.edits.push({ start: e.start, end: e.end, text });
  ctx.rewrittenImports.add(pkg);
  ctx.count++;
}

function markUnmapped(
  ctx: Mut<Ctx>,
  b: Ref<Binding>,
  _op: string,
  stmtStart: usize,
  note: string,
): void {
  ctx.unmappedImports.add(b.pkg);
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

// Rewrites any nested package calls inside `e` and returns the rewritten source text for `e`,
// keeping any statement-level `// port:` guide edits outside `e`'s span on `ctx.edits`.
function subExpr(ctx: Mut<Ctx>, e: Ref<Expr>, stmtStart: usize): string {
  const saved = ctx.edits.length;
  walkNode(ctx, { of: "expr", node: e }, stmtStart);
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

function objectStringProp(
  src: string,
  e: Ref<Expr>,
  key: string,
): string | undefined {
  if (e.kind !== "object") return undefined;
  for (const p of e.props) {
    if (p.kind === "property" && typeof p.key === "string" && p.key === key) {
      return sliceExpr(src, p.value);
    }
  }
  return undefined;
}

function objectAnyProp(
  src: string,
  e: Ref<Expr>,
  key: string,
): string | undefined {
  if (e.kind !== "object") return undefined;
  for (const p of e.props) {
    if (p.kind === "property" && typeof p.key === "string" && p.key === key) {
      return sliceExpr(src, p.value);
    }
  }
  return undefined;
}
