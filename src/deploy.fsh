// Infrastructure derived from the app: extracts a target-independent DeployPlan from a Fish
// program (app name, image, ports, health probes, routes, config/secret env vars, migrations)
// and emits deterministic Kubernetes YAML or Terraform HCL.
import {
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  statSync,
  writeFileSync,
} from "std:fs";
import { basename, dirname, isAbsolute, join, resolve, sep } from "std:path";
import type { RouteRow } from "./compilation.fsh";
import { envReport, formatTypeNode } from "./envref.fsh";
import { findManifest, readManifest } from "./manifest.fsh";
import type { Loaded, Module } from "./modules.fsh";
import type { Expr, Stmt, TypeMember, TypeNode } from "./parser.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

export type DeployTarget = "k8s" | "terraform";

export type DeployPort = {
  port: i64;
  name: string;
  protocol: "TCP" | "UDP";
};

export type DeployEnvVar = {
  name: string;
  required: boolean;
  secret: boolean;
  defaultValue?: string;
  doc: string;
  type: string;
};

export type DeployRoute = {
  method: string;
  path: string;
};

export type DeployProbe = {
  path: string;
  port: i64;
};

export type DeployMigration = {
  enabled: boolean;
  dir: string;
  files: string[];
  command: string[];
};

export type DeployPlan = {
  appName: string;
  image: string;
  namespace: string;
  replicas: i64;
  ports: DeployPort[];
  livenessProbe?: DeployProbe;
  readinessProbe?: DeployProbe;
  routes: DeployRoute[];
  envVars: DeployEnvVar[];
  migrations: DeployMigration;
};

export type DeployOptions = {
  name?: string;
  image?: string;
  namespace?: string;
  replicas?: i64;
};

export type DeployFile = {
  path: string;
  content: string;
};

const ROUTE_VERBS = new Set([
  "get",
  "post",
  "put",
  "patch",
  "delete",
  "head",
  "options",
  "all",
]);

const DEFAULT_PORT: i64 = 8080;
const DEFAULT_REPLICAS: i64 = 2;
const DEFAULT_NAMESPACE = "default";

// Validates the `--emit` target flag.
export function parseDeployTarget(emit: string | undefined): {
  target?: DeployTarget;
  error?: string;
} {
  if (emit === undefined)
    return {
      error: "--emit is required (expected 'k8s' or 'terraform')",
    };
  if (emit! === "k8s") return { target: "k8s" };
  if (emit! === "terraform") return { target: "terraform" };
  return {
    error: `--emit takes 'k8s' or 'terraform', not '${emit!}'`,
  };
}

// Whether `s` is a valid RFC 1123 DNS label for Kubernetes names and namespaces:
// 1 to 63 lowercase alphanumeric characters or '-', starting and ending with alphanumeric.
export function validDnsLabel(s: string): boolean {
  if (s.length < 1 || s.length > 63) return false;
  return /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.test(s);
}

// Normalizes an arbitrary package or file name into a valid RFC 1123 DNS label.
export function sanitizeDnsLabel(s: string): string {
  const lowered = s.toLowerCase();
  let cleaned = "";
  let prevDash = false;
  for (let i: usize = 0; i < lowered.length; i++) {
    const ch = lowered.charAt(i as i64);
    if ((ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9")) {
      cleaned += ch;
      prevDash = false;
    } else if (!prevDash && cleaned.length > 0) {
      cleaned += "-";
      prevDash = true;
    }
  }
  while (cleaned.endsWith("-")) cleaned = cleaned.slice(0, -1);
  if (cleaned.length > 63) {
    cleaned = cleaned.slice(0, 63);
    while (cleaned.endsWith("-")) cleaned = cleaned.slice(0, -1);
  }
  return cleaned.length > 0 ? cleaned : "app";
}

// Rejects control characters (including CR/LF) in container image references.
export function validImageRef(s: string): boolean {
  if (s.trim() === "") return false;
  for (let i: usize = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) return false;
  }
  return !/\s/.test(s);
}

// Whether `s` is a valid POSIX/Kubernetes environment variable name.
export function validEnvVarName(s: string): boolean {
  return /^[A-Za-z_][A-Za-z0-9_]*$/.test(s);
}

// Whether an environment variable should be treated as a secret based on its type or name.
export function isSecretEnvVar(name: string, typeStr: string): boolean {
  if (typeStr.includes("Secret<")) return true;
  const upper = name.toUpperCase();
  return /^(?:.*_)?(?:SECRET|SECRETS|PASSWORD|PASSWD|TOKEN|API_?KEY|PRIVATE_?KEY|AUTH_?KEY|ACCESS_?KEY|SIGNING_?KEY|ENCRYPTION_?KEY|MASTER_?KEY|DATABASE_URL|DB_URL|REDIS_URL|CONNECTION_STRING|DSN|CREDENTIAL|CREDENTIALS|CLIENT_SECRET)(?:_.*)?$/.test(
    upper,
  );
}

// Double-quoted YAML scalar escaping that prevents line breaks and YAML injection.
export function yamlString(s: string): string {
  let out = '"';
  for (let i: usize = 0; i < s.length; i++) {
    const ch = s.charAt(i as i64);
    const code = s.charCodeAt(i);
    if (ch === "\\") out += "\\\\";
    else if (ch === '"') out += '\\"';
    else if (ch === "\n") out += "\\n";
    else if (ch === "\r") out += "\\r";
    else if (ch === "\t") out += "\\t";
    else if (code < 0x20 || code === 0x7f) {
      const hex = (code as i64).toString(16).padStart(2, "0");
      out += `\\x${hex}`;
    } else out += ch;
  }
  return `${out}"`;
}

// Double-quoted HCL string escaping that neutralizes interpolation (`${`) and directives (`%{`).
export function hclString(s: string): string {
  let out = '"';
  for (let i: usize = 0; i < s.length; i++) {
    const ch = s.charAt(i as i64);
    const code = s.charCodeAt(i);
    if (ch === "\\") out += "\\\\";
    else if (ch === '"') out += '\\"';
    else if (ch === "\n") out += "\\n";
    else if (ch === "\r") out += "\\r";
    else if (ch === "\t") out += "\\t";
    else if (
      ch === "$" &&
      i + 1 < s.length &&
      s.charAt((i + 1) as i64) === "{"
    ) {
      out += "$${";
      i++;
    } else if (
      ch === "%" &&
      i + 1 < s.length &&
      s.charAt((i + 1) as i64) === "{"
    ) {
      out += "%%{";
      i++;
    } else if (code < 0x20 || code === 0x7f) {
      const hex = (code as i64).toString(16).padStart(4, "0");
      out += `\\u${hex}`;
    } else out += ch;
  }
  return `${out}"`;
}

// Converts an env var or label into a valid Terraform HCL identifier.
export function tfIdent(s: string): string {
  const lowered = s.toLowerCase();
  let out = "";
  let prevUnderscore = false;
  for (let i: usize = 0; i < lowered.length; i++) {
    const ch = lowered.charAt(i as i64);
    if ((ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9")) {
      out += ch;
      prevUnderscore = false;
    } else if (!prevUnderscore) {
      out += "_";
      prevUnderscore = true;
    }
  }
  while (out.startsWith("_")) out = out.slice(1);
  while (out.endsWith("_")) out = out.slice(0, -1);
  if (out === "") return "var_value";
  const first = out.charAt(0);
  if (first >= "0" && first <= "9") return `v_${out}`;
  return out;
}

// Whether `m` belongs to the user's program rather than stdlib, typings or an external package.
function isProgramModule(
  m: Ref<Module>,
  entryPkg: string | undefined,
): boolean {
  if (/^(?:std|dts|pkg|rust|build):/.test(m.path)) return false;
  if (m.embedded === true) return false;
  if (m.owner !== undefined) return false;
  if (entryPkg !== undefined && m.pkg !== undefined && m.pkg !== entryPkg!)
    return false;
  return true;
}

function staticStringOf(e: Ref<Expr>): string | undefined {
  if (e.kind === "string") return e.value;
  if (e.kind === "template" && e.exprs.length === 0 && e.quasis.length === 1)
    return e.quasis[0]!;
  return undefined;
}

function parsePortValue(e: Ref<Expr>): i64 | undefined {
  if (e.kind === "int") {
    const v = e.value;
    if (v >= 1n && v <= 65535n) return v as i64;
    return undefined;
  }
  if (e.kind === "binary" && (e.op === "??" || e.op === "||")) {
    return parsePortValue(e.right) ?? parsePortValue(e.left);
  }
  if (e.kind === "call" && e.args.length === 1) {
    const callee: Ref<Expr> = e.callee;
    if (
      callee.kind === "ident" &&
      (callee.name === "Number" || callee.name === "parseInt")
    ) {
      return parsePortValue(e.args[0]!);
    }
  }
  if (e.kind === "as") return parsePortValue(e.expr);
  return undefined;
}

function parsePortString(s: string): i64 | undefined {
  const trimmed = s.trim();
  if (!/^[1-9][0-9]{0,4}$/.test(trimmed)) return undefined;
  const n = parseInt(trimmed);
  if (n === null || n! < 1 || n! > 65535) return undefined;
  return n!;
}

type AstScan = {
  ports: i64[];
  routes: DeployRoute[];
  hasHealthModule: boolean;
  hasMigrateModule: boolean;
  envConfigVars: DeployEnvVar[];
};

function pushPort(scan: Mut<AstScan>, port: i64): void {
  if (!scan.ports.includes(port)) scan.ports.push(port);
}

function pushRoute(scan: Mut<AstScan>, method: string, path: string): void {
  const upper = method.toUpperCase();
  const normalized = path.startsWith("/") ? path : `/${path}`;
  for (const r of scan.routes) {
    if (r.method === upper && r.path === normalized) return;
  }
  scan.routes.push({ method: upper, path: normalized });
}

function extractPortFromServeOptions(e: Ref<Expr>, scan: Mut<AstScan>): void {
  if (e.kind !== "object") return;
  for (const prop of e.props) {
    if (prop.kind !== "property" || typeof prop.key !== "string") continue;
    if (prop.key === "port") {
      const p = parsePortValue(prop.value);
      if (p !== undefined) pushPort(scan, p!);
    } else if (prop.key === "listen" && prop.value.kind === "array") {
      for (const el of prop.value.elements) {
        if (el !== null && el!.kind === "object")
          extractPortFromServeOptions(el!, scan);
      }
    }
  }
}

function extractEnvConfigMembers(
  members: Ref<TypeMember[]>,
  scan: Mut<AstScan>,
): void {
  for (const m of members) {
    if (
      m.kind !== "property" ||
      typeof m.name !== "string" ||
      m.type === undefined
    )
      continue;
    const ty: Ref<TypeNode> = m.type!;
    const typeStr = formatTypeNode(ty);
    const isOpt =
      m.optional ||
      (ty.kind === "ref" && ty.name === "Option") ||
      (ty.kind === "union" &&
        ty.types.some(
          (u) =>
            (u.kind === "ref" &&
              (u.name === "null" || u.name === "undefined")) ||
            (u.kind === "literal" && u.value.kind === "null"),
        ));
    const required = !isOpt;
    scan.envConfigVars.push({
      name: m.name,
      required,
      secret: isSecretEnvVar(m.name, typeStr),
      doc: m.doc ?? "",
      type: typeStr,
    });
  }
}

function resolveEnvConfigType(
  modules: Ref<Module[]>,
  modIdx: usize,
  t: Ref<TypeNode>,
  visited: Mut<Set<string>>,
  scan: Mut<AstScan>,
): void {
  if (t.kind === "object") {
    extractEnvConfigMembers(t.members, scan);
    return;
  }
  if (t.kind === "intersection") {
    for (const part of t.types)
      resolveEnvConfigType(modules, modIdx, part, visited, scan);
    return;
  }
  if (t.kind === "ref" && t.args.length === 0) {
    const key = `${modIdx}:${t.name}`;
    if (visited.has(key)) return;
    visited.add(key);
    const mod: Ref<Module> = modules[modIdx]!;
    for (const st of mod.statements) {
      const inner: Ref<Stmt> = st.kind === "export" ? st.body : st;
      if (inner.kind === "typeAlias" && inner.name === t.name) {
        resolveEnvConfigType(modules, modIdx, inner.type, visited, scan);
        return;
      }
      if (inner.kind === "interface" && inner.name === t.name) {
        for (const ext of inner.extends)
          resolveEnvConfigType(modules, modIdx, ext, visited, scan);
        extractEnvConfigMembers(inner.members, scan);
        return;
      }
    }
    for (const st of mod.statements) {
      if (st.kind === "import" && st.named !== undefined) {
        for (const spec of st.named!) {
          const local = spec.alias ?? spec.name;
          if (local === t.name) {
            const target = mod.targets.get(st);
            if (target !== undefined) {
              for (let i: usize = 0; i < modules.length; i++) {
                if (modules[i]!.path === target!.path) {
                  resolveEnvConfigType(
                    modules,
                    i,
                    {
                      kind: "ref",
                      id: 0,
                      start: 0,
                      end: 0,
                      name: spec.name,
                      args: [],
                    },
                    visited,
                    scan,
                  );
                  return;
                }
              }
            }
          }
        }
      }
    }
  }
}

function scanNode(
  modules: Ref<Module[]>,
  modIdx: usize,
  node: AnyNode,
  scan: Mut<AstScan>,
): void {
  if (node.of === "expr") {
    const e: Ref<Expr> = node.node;
    if (e.kind === "call") {
      const callee: Ref<Expr> = e.callee;

      // `serve({ port: 3000 }, ...)` or `Bun.serve({ port: 3000, ... })`
      if (
        (callee.kind === "ident" && callee.name === "serve") ||
        (callee.kind === "member" && callee.name === "serve")
      ) {
        if (e.args.length >= 1) extractPortFromServeOptions(e.args[0]!, scan);
      }

      // `server.listen(3000)` or `listen({ port: 3000 })`
      if (
        (callee.kind === "ident" && callee.name === "listen") ||
        (callee.kind === "member" && callee.name === "listen")
      ) {
        if (e.args.length >= 1) {
          const first: Ref<Expr> = e.args[0]!;
          if (first.kind === "object") extractPortFromServeOptions(first, scan);
          else {
            const p = parsePortValue(first);
            if (p !== undefined) pushPort(scan, p!);
          }
        }
      }

      // `health(router, ...)` from `std:health`
      if (
        (callee.kind === "ident" && callee.name === "health") ||
        (callee.kind === "member" && callee.name === "health")
      ) {
        if (scan.hasHealthModule) {
          pushRoute(scan, "GET", "/healthz");
          pushRoute(scan, "GET", "/readyz");
        }
      }

      // `envConfig<T>()`
      if (
        e.typeArgs.length === 1 &&
        ((callee.kind === "ident" && callee.name === "envConfig") ||
          (callee.kind === "member" && callee.name === "envConfig"))
      ) {
        let visited = new Set<string>();
        resolveEnvConfigType(modules, modIdx, e.typeArgs[0]!, visited, scan);
      }

      // `router.get("/path", ...)` etc.
      if (callee.kind === "member" && ROUTE_VERBS.has(callee.name)) {
        if (e.args.length >= 2) {
          const pathLit = staticStringOf(e.args[0]!);
          if (pathLit !== undefined && pathLit!.startsWith("/")) {
            pushRoute(scan, callee.name, pathLit!);
          }
        }
      }
    }
  }
  forEachChild(node, (child) => scanNode(modules, modIdx, child, scan));
}

function portNameFor(port: i64, index: usize): string {
  if (index === 0) return port === 443 || port === 8443 ? "https" : "http";
  if (port === 443 || port === 8443) return "https";
  if (port === 9090 || port === 9091) return "metrics";
  return `port-${port}`;
}

function detectMigrations(
  projectRoot: string,
  hasMigrateImport: boolean,
): DeployMigration {
  const migDir = join(projectRoot, "migrations");
  let files: string[] = [];
  let dirExists = false;
  if (existsSync(migDir)) {
    try {
      if (statSync(migDir).isDirectory()) {
        dirExists = true;
        for (const name of readdirSync(migDir)) {
          if (name.endsWith(".sql")) files.push(name);
        }
        files.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
      }
    } catch (_e) {
      dirExists = false;
    }
  }
  const enabled = hasMigrateImport || (dirExists && files.length > 0);
  const command: string[] = enabled
    ? [
        "fishc",
        "db",
        "migrate",
        "$(DATABASE_URL)",
        "--dir",
        "migrations",
        "--yes",
      ]
    : [];
  return {
    enabled,
    dir: "migrations",
    files,
    command,
  };
}

function findProbePath(
  routes: Ref<DeployRoute[]>,
  candidates: Ref<string[]>,
): string | undefined {
  for (const cand of candidates) {
    for (const r of routes) {
      if ((r.method === "GET" || r.method === "ALL") && r.path === cand)
        return cand;
    }
  }
  return undefined;
}

function deriveAppName(
  manifestPath: string | undefined,
  entryPath: string,
  projectRoot: string,
): string {
  let rawName = "";
  if (manifestPath !== undefined) {
    try {
      const m = readManifest(
        readFileSync(manifestPath!, "utf8"),
        dirname(manifestPath!),
      );
      rawName = m.name;
    } catch (_e) {
      rawName = "";
    }
  }
  if (rawName === "" && entryPath !== "") {
    const base = basename(entryPath);
    const stem = base.endsWith(".fsh") ? base.slice(0, -4) : base;
    if (stem === "main" || stem === "index" || stem === "server") {
      const parentName = basename(projectRoot);
      rawName = parentName !== "" && parentName !== "." ? parentName : stem;
    } else {
      rawName = stem;
    }
  }
  return sanitizeDnsLabel(rawName);
}

// Extracts a target-independent DeployPlan from a loaded Fish program, optional checked
// route table, working directory and CLI options.
export function extractDeployPlan(
  loaded: Ref<Loaded>,
  routeTable: Ref<RouteRow[]>,
  cwd: string,
  options: Ref<DeployOptions>,
): { plan?: DeployPlan; error?: string } {
  const entryPath = loaded.modules.length > 0 ? loaded.modules[0]!.path : "";
  const entryDir = entryPath !== "" ? dirname(entryPath) : cwd;
  const manifestPath = findManifest(entryDir) ?? findManifest(cwd);
  const projectRoot =
    manifestPath !== undefined ? dirname(manifestPath!) : entryDir;

  // 1. App name & validation.
  if (options.name !== undefined && !validDnsLabel(options.name!)) {
    return {
      error: `invalid app name '${options.name!}': must be a valid RFC 1123 DNS label (lowercase alphanumeric and '-', 1 to 63 chars)`,
    };
  }
  const appName =
    options.name !== undefined
      ? options.name!
      : deriveAppName(manifestPath, entryPath, projectRoot);

  // 2. Namespace validation.
  const namespace = options.namespace ?? DEFAULT_NAMESPACE;
  if (!validDnsLabel(namespace)) {
    return {
      error: `invalid namespace '${namespace}': must be a valid RFC 1123 DNS label (lowercase alphanumeric and '-', 1 to 63 chars)`,
    };
  }

  // 3. Replicas validation.
  const replicas: i64 = options.replicas ?? DEFAULT_REPLICAS;
  if (replicas < 1 || replicas > 1000) {
    return {
      error: `invalid replicas '${replicas}': expected an integer from 1 to 1000`,
    };
  }

  // 4. Image validation.
  const image = options.image ?? `${appName}:latest`;
  if (!validImageRef(image)) {
    return {
      error: `invalid image reference '${image}': must be non-empty without whitespace or control characters`,
    };
  }

  // 5. Scan AST of program modules for ports, routes, health, migrations, envConfig<T>().
  const entryPkg =
    loaded.modules.length > 0 ? loaded.modules[0]!.pkg : undefined;
  let scan: AstScan = {
    ports: [],
    routes: [],
    hasHealthModule: false,
    hasMigrateModule: false,
    envConfigVars: [],
  };

  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const mod: Ref<Module> = loaded.modules[i]!;
    if (!isProgramModule(mod, entryPkg)) continue;
    for (const st of mod.statements) {
      if (st.kind !== "import") continue;
      const target = mod.targets.get(st);
      const modPath = target !== undefined ? target!.path : st.module;
      if (modPath === "std:health") scan.hasHealthModule = true;
      if (modPath === "std:migrations" || modPath === "std:migrate")
        scan.hasMigrateModule = true;
    }
    for (const st of mod.statements) {
      scanNode(loaded.modules, i, { of: "stmt", node: st }, scan);
    }
  }

  // 6. Merge environment variables from loadEnv<T>() / liveEnv<T>() / process.env / envConfig<T>().
  const report = envReport(loaded, cwd);
  let envMap = new Map<string, DeployEnvVar>();
  for (const v of report.variables) {
    let item: DeployEnvVar = {
      name: v.name,
      required: v.required,
      secret: isSecretEnvVar(v.name, v.type),
      doc: v.doc,
      type: v.type,
    };
    if (v.defaultValue !== undefined) item.defaultValue = v.defaultValue!;
    envMap.set(v.name, item);
  }
  for (const v of scan.envConfigVars) {
    if (!envMap.has(v.name)) {
      envMap.set(v.name, {
        name: v.name,
        required: v.required,
        secret: v.secret,
        doc: v.doc,
        type: v.type,
      });
    }
  }
  for (const p of report.processEnv) {
    if (!envMap.has(p.name)) {
      envMap.set(p.name, {
        name: p.name,
        required: false,
        secret: isSecretEnvVar(p.name, "string"),
        doc: "",
        type: "string",
      });
    }
  }
  let envVars: DeployEnvVar[] = [];
  for (const v of envMap.values()) envVars.push(v.clone());
  envVars.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  for (const v of envVars) {
    if (!validEnvVarName(v.name)) {
      return {
        error: `invalid environment variable name '${v.name}': must match ^[A-Za-z_][A-Za-z0-9_]*$`,
      };
    }
  }

  // 7. Also check PORT / HTTP_PORT default values in env vars.
  for (const v of envVars) {
    if (
      (v.name === "PORT" || v.name === "HTTP_PORT") &&
      v.defaultValue !== undefined
    ) {
      const p = parsePortString(v.defaultValue!);
      if (p !== undefined) pushPort(scan, p!);
    }
  }

  // 8. Finalize ports.
  let ports: DeployPort[] = [];
  if (scan.ports.length === 0) {
    ports.push({ port: DEFAULT_PORT, name: "http", protocol: "TCP" });
  } else {
    for (let i: usize = 0; i < scan.ports.length; i++) {
      const p = scan.ports[i]!;
      ports.push({ port: p, name: portNameFor(p, i), protocol: "TCP" });
    }
  }

  // 9. Merge checked routeTable and AST routes.
  let routes: DeployRoute[] = [];
  const addRoute = (method: string, path: string): void => {
    const upper = method.toUpperCase();
    const norm = path.startsWith("/") ? path : `/${path}`;
    for (const r of routes) {
      if (r.method === upper && r.path === norm) return;
    }
    routes.push({ method: upper, path: norm });
  };
  for (const row of routeTable) {
    if (row.unknown === true) continue;
    addRoute(row.method, row.path);
  }
  for (const r of scan.routes) {
    addRoute(r.method, r.path);
  }
  routes.sort((a, b) => {
    if (a.path !== b.path) return a.path < b.path ? -1 : 1;
    return a.method < b.method ? -1 : a.method > b.method ? 1 : 0;
  });

  // 10. Health / readiness probes.
  const primaryPort = ports[0]!.port;
  const livePath = findProbePath(routes, ["/healthz", "/health", "/livez"]);
  const readyPath = findProbePath(routes, ["/readyz", "/health", "/healthz"]);

  // 11. Database migrations.
  const migrations = detectMigrations(projectRoot, scan.hasMigrateModule);

  let plan: DeployPlan = {
    appName,
    image,
    namespace,
    replicas,
    ports,
    routes,
    envVars,
    migrations,
  };
  if (livePath !== undefined)
    plan.livenessProbe = { path: livePath!, port: primaryPort };
  if (readyPath !== undefined)
    plan.readinessProbe = { path: readyPath!, port: primaryPort };

  return { plan };
}

// Normalizes a Fish router path (e.g. `/users/:id` or `/files/*`) into a Kubernetes Ingress Prefix path.
function ingressPrefixPath(routePath: string): string {
  const parts = routePath.split("/");
  let kept: string[] = [];
  for (const seg of parts) {
    if (seg === "") continue;
    if (seg.startsWith(":") || seg.startsWith("{") || seg === "*") break;
    kept.push(seg);
  }
  return kept.length === 0 ? "/" : `/${kept.join("/")}`;
}

function uniqueIngressPaths(routes: Ref<DeployRoute[]>): string[] {
  let seen = new Set<string>();
  let out: string[] = [];
  for (const r of routes) {
    const p = ingressPrefixPath(r.path);
    if (!seen.has(p)) {
      seen.add(p);
      out.push(p);
    }
  }
  out.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  return out;
}

function nonSecretEnvVars(plan: Ref<DeployPlan>): DeployEnvVar[] {
  let out: DeployEnvVar[] = [];
  for (const v of plan.envVars) {
    if (!v.secret) {
      let copy: DeployEnvVar = {
        name: v.name,
        required: v.required,
        secret: false,
        doc: v.doc,
        type: v.type,
      };
      if (v.defaultValue !== undefined) copy.defaultValue = v.defaultValue!;
      out.push(copy);
    }
  }
  return out;
}

function secretEnvVars(plan: Ref<DeployPlan>): DeployEnvVar[] {
  let out: DeployEnvVar[] = [];
  for (const v of plan.envVars) {
    if (v.secret) {
      out.push({
        name: v.name,
        required: v.required,
        secret: true,
        doc: v.doc,
        type: v.type,
      });
    }
  }
  return out;
}

// --- Kubernetes YAML emitter ---

function k8sConfigMap(plan: Ref<DeployPlan>): string {
  const plain = nonSecretEnvVars(plan);
  let lines: string[] = [
    "apiVersion: v1",
    "kind: ConfigMap",
    "metadata:",
    `  name: ${yamlString(`${plan.appName}-config`)}`,
    `  namespace: ${yamlString(plan.namespace)}`,
    "  labels:",
    `    app.kubernetes.io/name: ${yamlString(plan.appName)}`,
    `    app.kubernetes.io/managed-by: "fishc"`,
  ];
  if (plain.length === 0) {
    lines.push("data: {}");
  } else {
    lines.push("data:");
    for (const v of plain) {
      lines.push(
        `  ${yamlString(v.name)}: ${yamlString(v.defaultValue ?? "")}`,
      );
    }
  }
  return `${lines.join("\n")}\n`;
}

function k8sDeployment(plan: Ref<DeployPlan>): string {
  const secrets = secretEnvVars(plan);
  let lines: string[] = [
    "apiVersion: apps/v1",
    "kind: Deployment",
    "metadata:",
    `  name: ${yamlString(plan.appName)}`,
    `  namespace: ${yamlString(plan.namespace)}`,
    "  labels:",
    `    app.kubernetes.io/name: ${yamlString(plan.appName)}`,
    `    app.kubernetes.io/managed-by: "fishc"`,
    "spec:",
    `  replicas: ${plan.replicas}`,
    "  selector:",
    "    matchLabels:",
    `      app.kubernetes.io/name: ${yamlString(plan.appName)}`,
    "  template:",
    "    metadata:",
    "      labels:",
    `        app.kubernetes.io/name: ${yamlString(plan.appName)}`,
    "    spec:",
    "      securityContext:",
    "        runAsNonRoot: true",
    "        runAsUser: 10001",
    "        runAsGroup: 10001",
    "        fsGroup: 10001",
    "        seccompProfile:",
    "          type: RuntimeDefault",
    "      containers:",
    `        - name: ${yamlString(plan.appName)}`,
    `          image: ${yamlString(plan.image)}`,
    "          imagePullPolicy: IfNotPresent",
    "          securityContext:",
    "            allowPrivilegeEscalation: false",
    "            readOnlyRootFilesystem: true",
    "            runAsNonRoot: true",
    "            capabilities:",
    "              drop:",
    "                - ALL",
    "          ports:",
  ];
  for (const p of plan.ports) {
    lines.push(`            - name: ${yamlString(p.name)}`);
    lines.push(`              containerPort: ${p.port}`);
    lines.push(`              protocol: ${p.protocol}`);
  }
  lines.push("          envFrom:");
  lines.push("            - configMapRef:");
  lines.push(`                name: ${yamlString(`${plan.appName}-config`)}`);
  if (secrets.length > 0) {
    lines.push("          env:");
    for (const s of secrets) {
      lines.push(`            - name: ${yamlString(s.name)}`);
      lines.push("              valueFrom:");
      lines.push("                secretKeyRef:");
      lines.push(
        `                  name: ${yamlString(`${plan.appName}-secrets`)}`,
      );
      lines.push(`                  key: ${yamlString(s.name)}`);
      lines.push(
        `                  optional: ${s.required ? "false" : "true"}`,
      );
    }
  }
  lines.push("          resources:");
  lines.push("            requests:");
  lines.push('              cpu: "100m"');
  lines.push('              memory: "128Mi"');
  lines.push("            limits:");
  lines.push('              cpu: "500m"');
  lines.push('              memory: "512Mi"');
  if (plan.livenessProbe !== undefined) {
    const p: Ref<DeployProbe> = plan.livenessProbe!;
    lines.push("          livenessProbe:");
    lines.push("            httpGet:");
    lines.push(`              path: ${yamlString(p.path)}`);
    lines.push(`              port: ${p.port}`);
    lines.push("            initialDelaySeconds: 10");
    lines.push("            periodSeconds: 15");
  }
  if (plan.readinessProbe !== undefined) {
    const p: Ref<DeployProbe> = plan.readinessProbe!;
    lines.push("          readinessProbe:");
    lines.push("            httpGet:");
    lines.push(`              path: ${yamlString(p.path)}`);
    lines.push(`              port: ${p.port}`);
    lines.push("            initialDelaySeconds: 5");
    lines.push("            periodSeconds: 10");
  }
  return `${lines.join("\n")}\n`;
}

function k8sService(plan: Ref<DeployPlan>): string {
  let lines: string[] = [
    "apiVersion: v1",
    "kind: Service",
    "metadata:",
    `  name: ${yamlString(plan.appName)}`,
    `  namespace: ${yamlString(plan.namespace)}`,
    "  labels:",
    `    app.kubernetes.io/name: ${yamlString(plan.appName)}`,
    `    app.kubernetes.io/managed-by: "fishc"`,
    "spec:",
    "  type: ClusterIP",
    "  selector:",
    `    app.kubernetes.io/name: ${yamlString(plan.appName)}`,
    "  ports:",
  ];
  for (const p of plan.ports) {
    lines.push(`    - name: ${yamlString(p.name)}`);
    lines.push(`      protocol: ${p.protocol}`);
    lines.push(`      port: ${p.port}`);
    lines.push(`      targetPort: ${p.port}`);
  }
  return `${lines.join("\n")}\n`;
}

function k8sIngress(plan: Ref<DeployPlan>): string {
  const paths = uniqueIngressPaths(plan.routes);
  const primaryPort = plan.ports[0]!.port;
  let lines: string[] = [
    "apiVersion: networking.k8s.io/v1",
    "kind: Ingress",
    "metadata:",
    `  name: ${yamlString(plan.appName)}`,
    `  namespace: ${yamlString(plan.namespace)}`,
    "  labels:",
    `    app.kubernetes.io/name: ${yamlString(plan.appName)}`,
    `    app.kubernetes.io/managed-by: "fishc"`,
    "spec:",
    "  rules:",
    "    - http:",
    "        paths:",
  ];
  for (const p of paths) {
    lines.push(`          - path: ${yamlString(p)}`);
    lines.push("            pathType: Prefix");
    lines.push("            backend:");
    lines.push("              service:");
    lines.push(`                name: ${yamlString(plan.appName)}`);
    lines.push("                port:");
    lines.push(`                  number: ${primaryPort}`);
  }
  return `${lines.join("\n")}\n`;
}

function k8sMigrationJob(plan: Ref<DeployPlan>): string {
  const secrets = secretEnvVars(plan);
  let lines: string[] = [
    "apiVersion: batch/v1",
    "kind: Job",
    "metadata:",
    `  name: ${yamlString(`${plan.appName}-migrate`)}`,
    `  namespace: ${yamlString(plan.namespace)}`,
    "  labels:",
    `    app.kubernetes.io/name: ${yamlString(plan.appName)}`,
    `    app.kubernetes.io/component: "migration"`,
    `    app.kubernetes.io/managed-by: "fishc"`,
    "  annotations:",
    '    "helm.sh/hook": "pre-install,pre-upgrade"',
    '    "helm.sh/hook-delete-policy": "before-hook-creation"',
    "spec:",
    "  backoffLimit: 3",
    "  template:",
    "    metadata:",
    "      labels:",
    `        app.kubernetes.io/name: ${yamlString(plan.appName)}`,
    `        app.kubernetes.io/component: "migration"`,
    "    spec:",
    "      restartPolicy: OnFailure",
    "      securityContext:",
    "        runAsNonRoot: true",
    "        runAsUser: 10001",
    "        runAsGroup: 10001",
    "        fsGroup: 10001",
    "        seccompProfile:",
    "          type: RuntimeDefault",
    "      containers:",
    '        - name: "migrate"',
    `          image: ${yamlString(plan.image)}`,
    "          imagePullPolicy: IfNotPresent",
    "          securityContext:",
    "            allowPrivilegeEscalation: false",
    "            readOnlyRootFilesystem: true",
    "            runAsNonRoot: true",
    "            capabilities:",
    "              drop:",
    "                - ALL",
    "          command:",
  ];
  for (const arg of plan.migrations.command) {
    lines.push(`            - ${yamlString(arg)}`);
  }
  lines.push("          envFrom:");
  lines.push("            - configMapRef:");
  lines.push(`                name: ${yamlString(`${plan.appName}-config`)}`);
  if (secrets.length > 0) {
    lines.push("          env:");
    for (const s of secrets) {
      lines.push(`            - name: ${yamlString(s.name)}`);
      lines.push("              valueFrom:");
      lines.push("                secretKeyRef:");
      lines.push(
        `                  name: ${yamlString(`${plan.appName}-secrets`)}`,
      );
      lines.push(`                  key: ${yamlString(s.name)}`);
      lines.push(
        `                  optional: ${s.required ? "false" : "true"}`,
      );
    }
  }
  return `${lines.join("\n")}\n`;
}

// Emits deterministic Kubernetes YAML manifest files for a DeployPlan.
export function emitK8s(plan: Ref<DeployPlan>): DeployFile[] {
  let files: DeployFile[] = [
    { path: "configmap.yaml", content: k8sConfigMap(plan) },
    { path: "deployment.yaml", content: k8sDeployment(plan) },
    { path: "service.yaml", content: k8sService(plan) },
  ];
  if (plan.routes.length > 0) {
    files.push({ path: "ingress.yaml", content: k8sIngress(plan) });
  }
  if (plan.migrations.enabled) {
    files.push({
      path: "migration-job.yaml",
      content: k8sMigrationJob(plan),
    });
  }
  return files;
}

// --- Terraform HCL emitter ---

type TfVarBinding = {
  env: DeployEnvVar;
  tfName: string;
};

function tfBindings(vars: Ref<DeployEnvVar[]>, prefix: string): TfVarBinding[] {
  let used = new Set<string>();
  let out: TfVarBinding[] = [];
  for (const v of vars) {
    const base = `${prefix}_${tfIdent(v.name)}`;
    let name = base;
    let suffix: i64 = 2;
    while (used.has(name)) {
      name = `${base}_${suffix}`;
      suffix++;
    }
    used.add(name);
    let copy: DeployEnvVar = {
      name: v.name,
      required: v.required,
      secret: v.secret,
      doc: v.doc,
      type: v.type,
    };
    if (v.defaultValue !== undefined) copy.defaultValue = v.defaultValue!;
    out.push({ env: copy, tfName: name });
  }
  return out;
}

function tfVariables(
  plan: Ref<DeployPlan>,
  plain: Ref<TfVarBinding[]>,
  secrets: Ref<TfVarBinding[]>,
): string {
  let blocks: string[] = [
    `variable "namespace" {\n  type        = string\n  description = ${hclString(`Kubernetes namespace for ${plan.appName}`)}\n  default     = ${hclString(plan.namespace)}\n}`,
    `variable "image" {\n  type        = string\n  description = ${hclString(`Container image reference for ${plan.appName}`)}\n  default     = ${hclString(plan.image)}\n}`,
    `variable "replicas" {\n  type        = number\n  description = ${hclString(`Replica count for ${plan.appName}`)}\n  default     = ${plan.replicas}\n}`,
  ];
  for (const b of plain) {
    let lines: string[] = [
      `variable ${hclString(b.tfName)} {`,
      "  type        = string",
      `  description = ${hclString(b.env.doc !== "" ? b.env.doc : `Environment variable ${b.env.name}`)}`,
    ];
    if (b.env.defaultValue !== undefined) {
      lines.push(`  default     = ${hclString(b.env.defaultValue!)}`);
    } else if (!b.env.required) {
      lines.push('  default     = ""');
    }
    lines.push("}");
    blocks.push(lines.join("\n"));
  }
  for (const b of secrets) {
    let lines: string[] = [
      `variable ${hclString(b.tfName)} {`,
      "  type        = string",
      `  description = ${hclString(b.env.doc !== "" ? b.env.doc : `Secret environment variable ${b.env.name}`)}`,
      "  sensitive   = true",
    ];
    if (!b.env.required) {
      lines.push('  default     = ""');
    }
    lines.push("}");
    blocks.push(lines.join("\n"));
  }
  return `${blocks.join("\n\n")}\n`;
}

function tfMain(
  plan: Ref<DeployPlan>,
  plain: Ref<TfVarBinding[]>,
  secrets: Ref<TfVarBinding[]>,
): string {
  let blocks: string[] = [];

  blocks.push(`terraform {
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.25"
    }
  }
}`);

  blocks.push(`locals {
  app_name = ${hclString(plan.appName)}
  labels = {
    "app.kubernetes.io/name"       = ${hclString(plan.appName)}
    "app.kubernetes.io/managed-by" = "fishc"
  }
}`);

  // ConfigMap
  let cmLines: string[] = [
    'resource "kubernetes_config_map_v1" "config" {',
    "  metadata {",
    '    name      = "${local.app_name}-config"',
    "    namespace = var.namespace",
    "    labels    = local.labels",
    "  }",
  ];
  if (plain.length === 0) {
    cmLines.push("  data = {}");
  } else {
    cmLines.push("  data = {");
    for (const b of plain) {
      cmLines.push(`    ${hclString(b.env.name)} = var.${b.tfName}`);
    }
    cmLines.push("  }");
  }
  cmLines.push("}");
  blocks.push(cmLines.join("\n"));

  // Secret
  if (secrets.length > 0) {
    let secLines: string[] = [
      'resource "kubernetes_secret_v1" "secrets" {',
      "  metadata {",
      '    name      = "${local.app_name}-secrets"',
      "    namespace = var.namespace",
      "    labels    = local.labels",
      "  }",
      "  data = {",
    ];
    for (const b of secrets) {
      secLines.push(`    ${hclString(b.env.name)} = var.${b.tfName}`);
    }
    secLines.push("  }");
    secLines.push("}");
    blocks.push(secLines.join("\n"));
  }

  // Deployment
  let depLines: string[] = [
    'resource "kubernetes_deployment_v1" "app" {',
    "  metadata {",
    "    name      = local.app_name",
    "    namespace = var.namespace",
    "    labels    = local.labels",
    "  }",
    "  spec {",
    "    replicas = var.replicas",
    "    selector {",
    "      match_labels = {",
    `        "app.kubernetes.io/name" = local.app_name`,
    "      }",
    "    }",
    "    template {",
    "      metadata {",
    "        labels = local.labels",
    "      }",
    "      spec {",
    "        security_context {",
    "          run_as_non_root = true",
    "          run_as_user     = 10001",
    "          run_as_group    = 10001",
    "          fs_group        = 10001",
    "        }",
    "        container {",
    "          name              = local.app_name",
    "          image             = var.image",
    '          image_pull_policy = "IfNotPresent"',
    "          security_context {",
    "            allow_privilege_escalation = false",
    "            read_only_root_filesystem  = true",
    "            run_as_non_root            = true",
    "            capabilities {",
    '              drop = ["ALL"]',
    "            }",
    "          }",
  ];
  for (const p of plan.ports) {
    depLines.push("          port {");
    depLines.push(`            name           = ${hclString(p.name)}`);
    depLines.push(`            container_port = ${p.port}`);
    depLines.push(`            protocol       = ${hclString(p.protocol)}`);
    depLines.push("          }");
  }
  depLines.push("          env_from {");
  depLines.push("            config_map_ref {");
  depLines.push(
    "              name = kubernetes_config_map_v1.config.metadata[0].name",
  );
  depLines.push("            }");
  depLines.push("          }");
  for (const b of secrets) {
    depLines.push("          env {");
    depLines.push(`            name = ${hclString(b.env.name)}`);
    depLines.push("            value_from {");
    depLines.push("              secret_key_ref {");
    depLines.push(
      "                name     = kubernetes_secret_v1.secrets.metadata[0].name",
    );
    depLines.push(`                key      = ${hclString(b.env.name)}`);
    depLines.push(
      `                optional = ${b.env.required ? "false" : "true"}`,
    );
    depLines.push("              }");
    depLines.push("            }");
    depLines.push("          }");
  }
  depLines.push("          resources {");
  depLines.push("            requests = {");
  depLines.push('              cpu    = "100m"');
  depLines.push('              memory = "128Mi"');
  depLines.push("            }");
  depLines.push("            limits = {");
  depLines.push('              cpu    = "500m"');
  depLines.push('              memory = "512Mi"');
  depLines.push("            }");
  depLines.push("          }");
  if (plan.livenessProbe !== undefined) {
    const p: Ref<DeployProbe> = plan.livenessProbe!;
    depLines.push("          liveness_probe {");
    depLines.push("            http_get {");
    depLines.push(`              path = ${hclString(p.path)}`);
    depLines.push(`              port = ${p.port}`);
    depLines.push("            }");
    depLines.push("            initial_delay_seconds = 10");
    depLines.push("            period_seconds        = 15");
    depLines.push("          }");
  }
  if (plan.readinessProbe !== undefined) {
    const p: Ref<DeployProbe> = plan.readinessProbe!;
    depLines.push("          readiness_probe {");
    depLines.push("            http_get {");
    depLines.push(`              path = ${hclString(p.path)}`);
    depLines.push(`              port = ${p.port}`);
    depLines.push("            }");
    depLines.push("            initial_delay_seconds = 5");
    depLines.push("            period_seconds        = 10");
    depLines.push("          }");
  }
  depLines.push("        }");
  depLines.push("      }");
  depLines.push("    }");
  depLines.push("  }");
  depLines.push("}");
  blocks.push(depLines.join("\n"));

  // Service
  let svcLines: string[] = [
    'resource "kubernetes_service_v1" "app" {',
    "  metadata {",
    "    name      = local.app_name",
    "    namespace = var.namespace",
    "    labels    = local.labels",
    "  }",
    "  spec {",
    '    type = "ClusterIP"',
    "    selector = {",
    `      "app.kubernetes.io/name" = local.app_name`,
    "    }",
  ];
  for (const p of plan.ports) {
    svcLines.push("    port {");
    svcLines.push(`      name        = ${hclString(p.name)}`);
    svcLines.push(`      protocol    = ${hclString(p.protocol)}`);
    svcLines.push(`      port        = ${p.port}`);
    svcLines.push(`      target_port = ${p.port}`);
    svcLines.push("    }");
  }
  svcLines.push("  }");
  svcLines.push("}");
  blocks.push(svcLines.join("\n"));

  // Ingress
  if (plan.routes.length > 0) {
    const paths = uniqueIngressPaths(plan.routes);
    const primaryPort = plan.ports[0]!.port;
    let ingLines: string[] = [
      'resource "kubernetes_ingress_v1" "app" {',
      "  metadata {",
      "    name      = local.app_name",
      "    namespace = var.namespace",
      "    labels    = local.labels",
      "  }",
      "  spec {",
      "    rule {",
      "      http {",
    ];
    for (const p of paths) {
      ingLines.push("        path {");
      ingLines.push(`          path      = ${hclString(p)}`);
      ingLines.push('          path_type = "Prefix"');
      ingLines.push("          backend {");
      ingLines.push("            service {");
      ingLines.push(
        "              name = kubernetes_service_v1.app.metadata[0].name",
      );
      ingLines.push("              port {");
      ingLines.push(`                number = ${primaryPort}`);
      ingLines.push("              }");
      ingLines.push("            }");
      ingLines.push("          }");
      ingLines.push("        }");
    }
    ingLines.push("      }");
    ingLines.push("    }");
    ingLines.push("  }");
    ingLines.push("}");
    blocks.push(ingLines.join("\n"));
  }

  // Migration Job
  if (plan.migrations.enabled) {
    let cmdParts: string[] = [];
    for (const arg of plan.migrations.command) cmdParts.push(hclString(arg));
    let jobLines: string[] = [
      'resource "kubernetes_job_v1" "migrate" {',
      "  metadata {",
      '    name      = "${local.app_name}-migrate"',
      "    namespace = var.namespace",
      "    labels    = local.labels",
      "  }",
      "  spec {",
      "    backoff_limit = 3",
      "    template {",
      "      metadata {",
      "        labels = local.labels",
      "      }",
      "      spec {",
      '        restart_policy = "OnFailure"',
      "        security_context {",
      "          run_as_non_root = true",
      "          run_as_user     = 10001",
      "          run_as_group    = 10001",
      "          fs_group        = 10001",
      "        }",
      "        container {",
      '          name              = "migrate"',
      "          image             = var.image",
      '          image_pull_policy = "IfNotPresent"',
      `          command           = [${cmdParts.join(", ")}]`,
      "          security_context {",
      "            allow_privilege_escalation = false",
      "            read_only_root_filesystem  = true",
      "            run_as_non_root            = true",
      "            capabilities {",
      '              drop = ["ALL"]',
      "            }",
      "          }",
      "          env_from {",
      "            config_map_ref {",
      "              name = kubernetes_config_map_v1.config.metadata[0].name",
      "            }",
      "          }",
    ];
    for (const b of secrets) {
      jobLines.push("          env {");
      jobLines.push(`            name = ${hclString(b.env.name)}`);
      jobLines.push("            value_from {");
      jobLines.push("              secret_key_ref {");
      jobLines.push(
        "                name     = kubernetes_secret_v1.secrets.metadata[0].name",
      );
      jobLines.push(`                key      = ${hclString(b.env.name)}`);
      jobLines.push(
        `                optional = ${b.env.required ? "false" : "true"}`,
      );
      jobLines.push("              }");
      jobLines.push("            }");
      jobLines.push("          }");
    }
    jobLines.push("        }");
    jobLines.push("      }");
    jobLines.push("    }");
    jobLines.push("  }");
    jobLines.push("}");
    blocks.push(jobLines.join("\n"));
  }

  return `${blocks.join("\n\n")}\n`;
}

function tfOutputs(plan: Ref<DeployPlan>): string {
  let portNums: string[] = [];
  for (const p of plan.ports) portNums.push(String(p.port));
  let blocks: string[] = [
    `output "app_name" {\n  value = local.app_name\n}`,
    `output "namespace" {\n  value = var.namespace\n}`,
    `output "service_name" {\n  value = kubernetes_service_v1.app.metadata[0].name\n}`,
    `output "service_ports" {\n  value = [${portNums.join(", ")}]\n}`,
  ];
  if (plan.routes.length > 0) {
    blocks.push(
      `output "ingress_name" {\n  value = kubernetes_ingress_v1.app.metadata[0].name\n}`,
    );
  }
  if (plan.migrations.enabled) {
    blocks.push(
      `output "migration_job_name" {\n  value = kubernetes_job_v1.migrate.metadata[0].name\n}`,
    );
  }
  return `${blocks.join("\n\n")}\n`;
}

// Emits deterministic Terraform HCL files for a DeployPlan.
export function emitTerraform(plan: Ref<DeployPlan>): DeployFile[] {
  const plain = tfBindings(nonSecretEnvVars(plan), "env");
  const secrets = tfBindings(secretEnvVars(plan), "secret");
  return [
    { path: "variables.tf", content: tfVariables(plan, plain, secrets) },
    { path: "main.tf", content: tfMain(plan, plain, secrets) },
    { path: "outputs.tf", content: tfOutputs(plan) },
  ];
}

// Emits target files for a DeployPlan.
export function emitDeployTarget(
  plan: Ref<DeployPlan>,
  target: DeployTarget,
): DeployFile[] {
  if (target === "k8s") return emitK8s(plan);
  return emitTerraform(plan);
}

// Formats emitted files as a single stdout stream (multi-doc YAML for k8s, sectioned HCL for terraform).
export function formatDeployStdout(
  files: Ref<DeployFile[]>,
  target: DeployTarget,
): string {
  if (target === "k8s") {
    let parts: string[] = [];
    for (const f of files) parts.push(f.content);
    return parts.join("---\n");
  }
  let parts: string[] = [];
  for (const f of files) {
    parts.push(`# ${f.path}\n${f.content}`);
  }
  return parts.join("\n");
}

// Writes emitted deploy files into `outDir`, returning the written paths.
/** @throws {Error | IoError} */
export function writeDeployFiles(
  outDir: string,
  files: Ref<DeployFile[]>,
): string[] {
  if (outDir.trim() === "")
    throw new Error("deploy output directory must not be empty");
  const root = resolve(outDir);
  const prefix = root.endsWith(sep) ? root : `${root}${sep}`;
  let targets: { dest: string; content: string }[] = [];
  for (const f of files) {
    if (
      f.path === "" ||
      isAbsolute(f.path) ||
      f.path.includes("\\") ||
      f.path.includes("\0") ||
      f.path.split("/").some((seg) => seg === "..")
    ) {
      throw new Error(`unsafe deploy output path '${f.path}'`);
    }
    const dest = resolve(root, f.path);
    if (!dest.startsWith(prefix)) {
      throw new Error(`deploy output path '${f.path}' escapes '${outDir}'`);
    }
    targets.push({ dest, content: f.content });
  }
  mkdirSync(root, { recursive: true });
  let written: string[] = [];
  for (const t of targets) {
    writeFileSync(t.dest, t.content);
    written.push(t.dest);
  }
  return written;
}
