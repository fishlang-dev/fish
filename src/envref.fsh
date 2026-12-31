// Settings reference extracted from a program's loadEnv<T>() / liveEnv<T>() types and its direct
// or computed process.env / Bun.env reads, formatted as text, JSON or a .env.example file.
import { existsSync, readFileSync } from "std:fs";
import { basename, relative } from "std:path";
import { locate } from "./diag.fsh";
import { docText } from "./lexer.fsh";
import type { Loaded, Module } from "./modules.fsh";
import type {
  Expr,
  Stmt,
  TypeMember,
  TypeNode,
} from "./parser.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

export type EnvLocation = {
  file: string;
  line: usize;
  column: usize;
};

export type EnvVariable = {
  name: string;
  type: string;
  required: boolean;
  doc: string;
  defaultValue?: string;
  from: string;
  location: EnvLocation;
};

export type ProcessEnvRead = {
  name: string;
  locations: EnvLocation[];
};

export type UnseenEnvRead = {
  expression: string;
  location: EnvLocation;
};

export type EnvReport = {
  entry: string;
  variables: EnvVariable[];
  processEnv: ProcessEnvRead[];
  unseen: UnseenEnvRead[];
};

export type EnvFormat = "text" | "json" | "dotenv";

export type EnvCheckResult = {
  ok: boolean;
  missing: boolean;
  path: string;
  expected: string;
  actual: string;
};

// Resolves the output format from CLI flags and target path.
export function resolveEnvFormat(
  format: string | undefined,
  json: boolean,
  targetPath: string | undefined,
  check: boolean,
): { format?: EnvFormat; error?: string } {
  if (json && format !== undefined && format !== "json")
    return { error: `cannot combine --json with --format ${format!}` };
  if (json) return { format: "json" };
  if (format !== undefined) {
    const f = format!;
    if (f === "text") return { format: "text" };
    if (f === "json") return { format: "json" };
    if (f === "dotenv" || f === "env") return { format: "dotenv" };
    return {
      error: `--format takes text, json or dotenv, not '${f}'`,
    };
  }
  if (check) return { format: "dotenv" };
  if (targetPath !== undefined) {
    const name = basename(targetPath!);
    if (name.startsWith(".env") || name.endsWith(".env.example"))
      return { format: "dotenv" };
  }
  return { format: "text" };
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

function displayFile(m: Ref<Module>, cwd: string): string {
  if (/^(?:std|dts|pkg|rust|build|memory):/.test(m.path)) return m.file;
  const rel = relative(cwd, m.path);
  return rel !== "" ? rel : m.file;
}

function locationAt(m: Ref<Module>, offset: usize, cwd: string): EnvLocation {
  const local: usize = offset >= m.base ? offset - m.base : 0;
  const clamped: usize = local <= m.src.length ? local : m.src.length;
  const pos = locate(m.src, clamped);
  return {
    file: displayFile(m, cwd),
    line: pos.line,
    column: pos.col,
  };
}

// Collapses line breaks and surrounding whitespace into a single space for single-line output.
function singleLine(s: string): string {
  return s.replace(/\s*[\r\n]+\s*/g, " ").trim();
}

// Escapes CR/LF characters so a key or literal name can never break out of a single line.
function escapeLineBreaks(s: string): string {
  return s.replaceAll("\r", "\\r").replaceAll("\n", "\\n");
}

// Formats a default value safely for a single `.env.example` line.
function safeDotenvValue(s: string): string {
  if (s.includes("\r") || s.includes("\n")) return JSON.stringify(s);
  return s;
}

function sourceSlice(m: Ref<Module>, start: usize, end: usize): string {
  if (start < m.base || end < start) return "";
  const a: usize = start - m.base;
  const b: usize = end - m.base;
  if (a > m.src.length) return "";
  const clampedEnd: usize = b <= m.src.length ? b : m.src.length;
  return singleLine(m.src.slice(a as i64, clampedEnd as i64));
}

// Extracts the `/** ... */` doc comment immediately preceding `offset` in `m.src`.
function docBeforeInModule(m: Ref<Module>, offset: usize): string {
  if (offset < m.base) return "";
  const local: usize = offset - m.base;
  const clamped: usize = local <= m.src.length ? local : m.src.length;
  const before = m.src.slice(0, clamped as i64).trimEnd();
  if (!before.endsWith("*/")) return "";
  const open = before.lastIndexOf("/**");
  if (open < 0) return "";
  const raw = before.slice(open);
  if (raw === "/**/" || raw.indexOf("*/") !== (raw.length as i64) - 2)
    return "";
  return docText(raw);
}

// Splits out an optional `@default <value>` tag from a doc comment, returning the cleaned doc
// text and the default value if present.
function splitDocDefault(raw: string): {
  doc: string;
  defaultValue?: string;
} {
  if (raw === "") return { doc: "" };
  const match = /(?:^|\n)[ \t]*@default[ \t]+([^\n]+)/.exec(raw);
  if (match === null) {
    return {
      doc: raw
        .split("\n")
        .map((l) => l.trim())
        .filter((l) => l !== "")
        .join(" "),
    };
  }
  const defaultValue = match[1]!.trim();
  const stripped = raw
    .replace(/(?:^|\n)[ \t]*@default[ \t]+[^\n]+/, "")
    .split("\n")
    .map((l) => l.trim())
    .filter((l) => l !== "")
    .join(" ");
  return defaultValue !== ""
    ? { doc: stripped, defaultValue }
    : { doc: stripped };
}

// Matches `envKind` in `loadenv.fsh`: a field is optional when written with `?`, typed as
// `Option<T>`, or typed as a union containing `null` or `undefined`.
function isOptionalEnvType(t: Ref<TypeNode>, optional: boolean): boolean {
  if (optional) return true;
  if (t.kind === "union") {
    for (const m of t.types) {
      if (
        (m.kind === "ref" &&
          (m.name === "null" || m.name === "undefined") &&
          m.args.length === 0) ||
        (m.kind === "literal" && m.value.kind === "null")
      )
        return true;
    }
  }
  if (t.kind === "ref" && t.name === "Option" && t.args.length === 1)
    return true;
  return false;
}

// Renders a TypeNode in readable Fish syntax.
export function formatTypeNode(t: Ref<TypeNode>): string {
  switch (t.kind) {
    case "ref": {
      if (t.args.length === 0) return t.name;
      let args: string[] = [];
      for (const a of t.args) args.push(formatTypeNode(a));
      return `${t.name}<${args.join(", ")}>`;
    }
    case "literal": {
      const v: Ref<Expr> = t.value;
      if (v.kind === "string") return JSON.stringify(v.value);
      if (v.kind === "int") return String(v.value);
      if (v.kind === "float") return String(v.value);
      if (v.kind === "bool") return v.value ? "true" : "false";
      if (v.kind === "null") return "null";
      return "literal";
    }
    case "array": {
      const inner = formatTypeNode(t.element);
      return t.element.kind === "union" || t.element.kind === "intersection"
        ? `(${inner})[]`
        : `${inner}[]`;
    }
    case "tuple": {
      let parts: string[] = [];
      for (const el of t.elements) {
        const prefix = el.rest ? "..." : "";
        const label =
          el.name !== undefined
            ? `${el.name!}${el.optional ? "?" : ""}: `
            : "";
        parts.push(`${prefix}${label}${formatTypeNode(el.type)}`);
      }
      return `[${parts.join(", ")}]`;
    }
    case "union": {
      let parts: string[] = [];
      for (const m of t.types) parts.push(formatTypeNode(m));
      return parts.join(" | ");
    }
    case "intersection": {
      let parts: string[] = [];
      for (const m of t.types) parts.push(formatTypeNode(m));
      return parts.join(" & ");
    }
    case "object": {
      let fields: string[] = [];
      for (const m of t.members) {
        if (m.kind === "property" && typeof m.name === "string") {
          const ty = m.type !== undefined ? formatTypeNode(m.type!) : "unknown";
          fields.push(`${m.name}${m.optional ? "?" : ""}: ${ty}`);
        }
      }
      return fields.length === 0 ? "{}" : `{ ${fields.join("; ")} }`;
    }
    case "operator":
      return `${t.op} ${formatTypeNode(t.type)}`;
    default:
      return "unknown";
  }
}

type ResolvedField = {
  name: string;
  type: string;
  required: boolean;
  doc: string;
  defaultValue?: string;
  location: EnvLocation;
};

// Finds the index of `mod` in `modules` by path.
function moduleIndexOf(
  modules: Ref<Module[]>,
  path: string,
): usize | undefined {
  for (let i: usize = 0; i < modules.length; i++) {
    if (modules[i]!.path === path) return i;
  }
  return undefined;
}

// Extracts fields from a TypeMember array declared in `mod`.
function fieldsFromMembers(
  mod: Ref<Module>,
  members: Ref<TypeMember[]>,
  cwd: string,
  out: Mut<ResolvedField[]>,
): void {
  for (const member of members) {
    if (
      member.kind !== "property" ||
      typeof member.name !== "string" ||
      member.type === undefined
    )
      continue;
    const rawDoc =
      mod.src !== ""
        ? docBeforeInModule(mod, member.start)
        : (member.doc ?? "");
    const parsedDoc = splitDocDefault(rawDoc);
    const required = !isOptionalEnvType(member.type!, member.optional);
    let field: ResolvedField = {
      name: member.name,
      type: formatTypeNode(member.type!),
      required,
      doc: parsedDoc.doc,
      location: locationAt(mod, member.start, cwd),
    };
    if (parsedDoc.defaultValue !== undefined)
      field.defaultValue = parsedDoc.defaultValue!;
    out.push(field);
  }
}

// Resolves a named type (`type Name = ...` or `interface Name { ... }`) starting in `modules[modIdx]`,
// following local declarations, aliases, imports, namespace imports, and re-exports.
function resolveNamedTypeFields(
  modules: Ref<Module[]>,
  modIdx: usize,
  name: string,
  cwd: string,
  visited: Mut<Set<string>>,
  out: Mut<ResolvedField[]>,
): boolean {
  const key = `${modIdx}:${name}`;
  if (visited.has(key)) return false;
  visited.add(key);

  const mod: Ref<Module> = modules[modIdx]!;

  // Handle namespace-qualified type reference: `ns.TypeName`.
  const dot = name.indexOf(".");
  if (dot > 0) {
    const ns = name.slice(0, dot);
    const memberName = name.slice(dot + 1);
    for (const st of mod.statements) {
      if (st.kind === "import" && st.namespace === ns) {
        const target = mod.targets.get(st);
        if (target !== undefined) {
          const nextIdx = moduleIndexOf(modules, target!.path);
          if (nextIdx !== undefined)
            return resolveNamedTypeFields(
              modules,
              nextIdx!,
              memberName,
              cwd,
              visited,
              out,
            );
        }
      }
    }
    return false;
  }

  // 1. Local declarations (exported or not).
  for (const st of mod.statements) {
    const inner: Ref<Stmt> = st.kind === "export" ? st.body : st;
    if (inner.kind === "typeAlias" && inner.name === name) {
      return resolveTypeNodeFields(
        modules,
        modIdx,
        inner.type,
        cwd,
        visited,
        out,
      );
    }
    if (inner.kind === "interface" && inner.name === name) {
      for (const ext of inner.extends)
        resolveTypeNodeFields(modules, modIdx, ext, cwd, visited, out);
      fieldsFromMembers(mod, inner.members, cwd, out);
      return true;
    }
  }

  // 2. Named imports.
  for (const st of mod.statements) {
    if (st.kind === "import" && st.named !== undefined) {
      for (const spec of st.named!) {
        const local = spec.alias ?? spec.name;
        if (local === name) {
          const target = mod.targets.get(st);
          if (target !== undefined) {
            const nextIdx = moduleIndexOf(modules, target!.path);
            if (nextIdx !== undefined)
              return resolveNamedTypeFields(
                modules,
                nextIdx!,
                spec.name,
                cwd,
                visited,
                out,
              );
          }
        }
      }
    }
  }

  // 3. Re-exports (`export { Config } from "./other.fsh"` and `export * from "./other.fsh"`).
  for (const st of mod.statements) {
    if (st.kind === "exportNamed" && st.module !== undefined) {
      for (const spec of st.specifiers) {
        const exported = spec.alias ?? spec.name;
        if (exported === name) {
          const target = mod.targets.get(st);
          if (target !== undefined) {
            const nextIdx = moduleIndexOf(modules, target!.path);
            if (nextIdx !== undefined)
              return resolveNamedTypeFields(
                modules,
                nextIdx!,
                spec.name,
                cwd,
                visited,
                out,
              );
          }
        }
      }
    }
    if (st.kind === "exportAll" && st.alias === undefined) {
      const target = mod.targets.get(st);
      if (target !== undefined) {
        const nextIdx = moduleIndexOf(modules, target!.path);
        if (nextIdx !== undefined) {
          if (
            resolveNamedTypeFields(
              modules,
              nextIdx!,
              name,
              cwd,
              visited,
              out,
            )
          )
            return true;
        }
      }
    }
  }

  return false;
}

function resolveTypeNodeFields(
  modules: Ref<Module[]>,
  modIdx: usize,
  t: Ref<TypeNode>,
  cwd: string,
  visited: Mut<Set<string>>,
  out: Mut<ResolvedField[]>,
): boolean {
  if (t.kind === "object") {
    fieldsFromMembers(modules[modIdx]!, t.members, cwd, out);
    return true;
  }
  if (t.kind === "intersection") {
    let any = false;
    for (const part of t.types) {
      if (resolveTypeNodeFields(modules, modIdx, part, cwd, visited, out))
        any = true;
    }
    return any;
  }
  if (t.kind === "ref" && t.args.length === 0) {
    return resolveNamedTypeFields(modules, modIdx, t.name, cwd, visited, out);
  }
  return false;
}

// Returns the string value if `e` is a static string literal or an interpolation-free template.
function staticStringOf(e: Ref<Expr>): string | undefined {
  if (e.kind === "string") return e.value;
  if (e.kind === "template" && e.exprs.length === 0 && e.quasis.length === 1)
    return e.quasis[0]!;
  return undefined;
}

type ModuleEnvBindings = {
  // Local identifier -> "loadEnv" | "liveEnv"
  envFns: Map<string, string>;
  // Local namespace identifier importing "std:env"
  envNamespaces: Set<string>;
  // Local names referring to `process` or `Bun`
  processAliases: Set<string>;
  bunAliases: Set<string>;
  // Local names referring directly to `process.env` / `Bun.env`
  envObjAliases: Set<string>;
};

function bindingsForModule(mod: Ref<Module>): ModuleEnvBindings {
  let envFns = new Map<string, string>();
  let envNamespaces = new Set<string>();
  let processAliases = new Set<string>(["process"]);
  let bunAliases = new Set<string>(["Bun"]);
  let envObjAliases = new Set<string>();

  for (const st of mod.statements) {
    if (st.kind !== "import") continue;
    const target = mod.targets.get(st);
    const modPath = target !== undefined ? target!.path : st.module;

    if (modPath === "std:env") {
      if (st.namespace !== undefined) envNamespaces.add(st.namespace!);
      if (st.named !== undefined) {
        for (const spec of st.named!) {
          if (spec.name === "loadEnv" || spec.name === "liveEnv")
            envFns.set(spec.alias ?? spec.name, spec.name);
        }
      }
    } else if (
      modPath === "std:process" ||
      modPath === "node:process" ||
      modPath === "process"
    ) {
      if (st.default !== undefined) processAliases.add(st.default!);
      if (st.namespace !== undefined) processAliases.add(st.namespace!);
      if (st.named !== undefined) {
        for (const spec of st.named!) {
          if (spec.name === "env") envObjAliases.add(spec.alias ?? spec.name);
        }
      }
    } else if (modPath === "std:bun" || modPath === "bun") {
      if (st.default !== undefined) bunAliases.add(st.default!);
      if (st.namespace !== undefined) bunAliases.add(st.namespace!);
      if (st.named !== undefined) {
        for (const spec of st.named!) {
          if (spec.name === "env") envObjAliases.add(spec.alias ?? spec.name);
        }
      }
    }
  }

  return {
    envFns,
    envNamespaces,
    processAliases,
    bunAliases,
    envObjAliases,
  };
}

function isEnvObject(e: Ref<Expr>, b: Ref<ModuleEnvBindings>): boolean {
  if (e.kind === "ident" && b.envObjAliases.has(e.name)) return true;
  if (e.kind === "member" && e.name === "env") {
    const obj: Ref<Expr> = e.object;
    if (
      obj.kind === "ident" &&
      (b.processAliases.has(obj.name) || b.bunAliases.has(obj.name))
    )
      return true;
  }
  return false;
}

type Collector = {
  variables: EnvVariable[];
  variableIndex: Map<string, usize>;
  processEnv: ProcessEnvRead[];
  processEnvIndex: Map<string, usize>;
  unseen: UnseenEnvRead[];
  // Node IDs already handled as call callees or pure-write LHS targets.
  skipIds: Set<usize>;
};

function addVariable(col: Mut<Collector>, v: EnvVariable): void {
  const existing = col.variableIndex.get(v.name);
  if (existing !== undefined) {
    const idx = existing!;
    if (v.required) col.variables[idx]!.required = true;
    if (col.variables[idx]!.doc === "" && v.doc !== "")
      col.variables[idx]!.doc = v.doc;
    if (
      col.variables[idx]!.defaultValue === undefined &&
      v.defaultValue !== undefined
    )
      col.variables[idx]!.defaultValue = v.defaultValue!;
    return;
  }
  col.variableIndex.set(v.name, col.variables.length);
  col.variables.push(v);
}

function addProcessEnvRead(
  col: Mut<Collector>,
  name: string,
  loc: EnvLocation,
): void {
  const existing = col.processEnvIndex.get(name);
  if (existing !== undefined) {
    const idx = existing!;
    const dup = col.processEnv[idx]!.locations.some(
      (l) =>
        l.file === loc.file && l.line === loc.line && l.column === loc.column,
    );
    if (!dup) col.processEnv[idx]!.locations.push(loc);
    return;
  }
  col.processEnvIndex.set(name, col.processEnv.length);
  col.processEnv.push({ name, locations: [loc] });
}

function addUnseen(
  col: Mut<Collector>,
  expression: string,
  loc: EnvLocation,
): void {
  const dup = col.unseen.some(
    (u) =>
      u.location.file === loc.file &&
      u.location.line === loc.line &&
      u.location.column === loc.column,
  );
  if (!dup) col.unseen.push({ expression, location: loc });
}

function walkModuleNode(
  modules: Ref<Module[]>,
  modIdx: usize,
  bindings: Mut<ModuleEnvBindings>,
  cwd: string,
  node: AnyNode,
  col: Mut<Collector>,
): void {
  const mod: Ref<Module> = modules[modIdx]!;

  if (node.of === "declarator") {
    const d = node.node;
    if (d.init !== undefined && isEnvObject(d.init!, bindings)) {
      if (d.target.kind === "ident") {
        bindings.envObjAliases.add(d.target.name);
      } else if (d.target.kind === "object") {
        for (const prop of d.target.props) {
          if (typeof prop.key === "string") {
            addProcessEnvRead(
              col,
              prop.key,
              locationAt(mod, prop.start, cwd),
            );
          } else {
            const lit = staticStringOf(prop.key);
            if (lit !== undefined) {
              addProcessEnvRead(col, lit!, locationAt(mod, prop.start, cwd));
            } else {
              addUnseen(
                col,
                sourceSlice(mod, prop.start, prop.end),
                locationAt(mod, prop.start, cwd),
              );
            }
          }
        }
        if (d.target.rest !== undefined) {
          addUnseen(
            col,
            sourceSlice(mod, d.start, d.end),
            locationAt(mod, d.target.rest!.start, cwd),
          );
        }
      }
    }
  }

  if (node.of === "expr") {
    const e: Ref<Expr> = node.node;

    // Pure writes `process.env.FOO = ...` / `process.env[k] = ...` are not reads.
    if (e.kind === "assign" && e.op === "=") {
      const target: Ref<Expr> = e.target;
      if (
        (target.kind === "member" || target.kind === "index") &&
        isEnvObject(target.object, bindings)
      ) {
        col.skipIds.add(target.id);
      }
    }

    // `delete process.env.FOO` / `delete process.env[k]` is not a read.
    if (e.kind === "unary" && e.op === "delete") {
      const operand: Ref<Expr> = e.operand;
      if (
        (operand.kind === "member" || operand.kind === "index") &&
        isEnvObject(operand.object, bindings)
      ) {
        col.skipIds.add(operand.id);
      }
    }

    // Calls: `loadEnv<T>()`, `liveEnv<T>()`, and `process.env.get(...)`.
    if (e.kind === "call") {
      const callee: Ref<Expr> = e.callee;

      // Check `loadEnv<T>()` / `liveEnv<T>()`.
      let which = "";
      if (callee.kind === "ident") {
        const mapped = bindings.envFns.get(callee.name);
        if (mapped !== undefined) which = mapped!;
      } else if (
        callee.kind === "member" &&
        (callee.name === "loadEnv" || callee.name === "liveEnv")
      ) {
        const obj: Ref<Expr> = callee.object;
        if (obj.kind === "ident" && bindings.envNamespaces.has(obj.name))
          which = callee.name;
      }

      if (which !== "" && e.typeArgs.length === 1) {
        const typeArg: Ref<TypeNode> = e.typeArgs[0]!;
        const typeLabel =
          typeArg.kind === "ref" ? typeArg.name : formatTypeNode(typeArg);
        const from = `${which}<${typeLabel}>()`;
        let fields: ResolvedField[] = [];
        let visited = new Set<string>();
        resolveTypeNodeFields(modules, modIdx, typeArg, cwd, visited, fields);
        for (const f of fields) {
          let entry: EnvVariable = {
            name: f.name,
            type: f.type,
            required: f.required,
            doc: f.doc,
            from,
            location: f.location.clone(),
          };
          if (f.defaultValue !== undefined)
            entry.defaultValue = f.defaultValue!;
          addVariable(col, entry);
        }
      }

      // Check `process.env.get(arg)` / `Bun.env.get(arg)`.
      if (
        callee.kind === "member" &&
        callee.name === "get" &&
        isEnvObject(callee.object, bindings)
      ) {
        col.skipIds.add(callee.id);
        if (e.args.length >= 1) {
          const lit = staticStringOf(e.args[0]!);
          if (lit !== undefined) {
            addProcessEnvRead(col, lit!, locationAt(mod, e.start, cwd));
          } else {
            addUnseen(
              col,
              sourceSlice(mod, e.start, e.end),
              locationAt(mod, e.start, cwd),
            );
          }
        }
      }
    }

    // Static member read: `process.env.FOO` / `Bun.env.FOO`.
    if (
      e.kind === "member" &&
      !col.skipIds.has(e.id) &&
      isEnvObject(e.object, bindings)
    ) {
      addProcessEnvRead(col, e.name, locationAt(mod, e.start, cwd));
    }

    // Index read: `process.env["FOO"]` (static) vs `process.env[expr]` (unseen).
    if (
      e.kind === "index" &&
      !col.skipIds.has(e.id) &&
      isEnvObject(e.object, bindings)
    ) {
      const lit = staticStringOf(e.index);
      if (lit !== undefined) {
        addProcessEnvRead(col, lit!, locationAt(mod, e.start, cwd));
      } else {
        addUnseen(
          col,
          sourceSlice(mod, e.start, e.end),
          locationAt(mod, e.start, cwd),
        );
      }
    }
  }

  forEachChild(node, (child) => {
    walkModuleNode(modules, modIdx, bindings, cwd, child, col);
  });
}

// Extracts the settings reference from a loaded program (its entry file and local imports).
export function envReport(loaded: Ref<Loaded>, cwd: string): EnvReport {
  const entry =
    loaded.modules.length > 0 ? displayFile(loaded.modules[0]!, cwd) : "";
  const entryPkg =
    loaded.modules.length > 0 ? loaded.modules[0]!.pkg : undefined;

  let col: Collector = {
    variables: [],
    variableIndex: new Map<string, usize>(),
    processEnv: [],
    processEnvIndex: new Map<string, usize>(),
    unseen: [],
    skipIds: new Set<usize>(),
  };

  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const mod: Ref<Module> = loaded.modules[i]!;
    if (!isProgramModule(mod, entryPkg)) continue;
    let bindings = bindingsForModule(mod);
    for (const st of mod.statements) {
      walkModuleNode(
        loaded.modules,
        i,
        bindings,
        cwd,
        { of: "stmt", node: st },
        col,
      );
    }
  }

  return {
    entry,
    variables: col.variables,
    processEnv: col.processEnv,
    unseen: col.unseen,
  };
}

function formatLocation(loc: Ref<EnvLocation>): string {
  return `${loc.file}:${loc.line}:${loc.column}`;
}

// Formats an EnvReport as human-readable text.
export function formatEnvText(report: Ref<EnvReport>): string {
  if (
    report.variables.length === 0 &&
    report.processEnv.length === 0 &&
    report.unseen.length === 0
  ) {
    return `No environment variables found in ${report.entry}.\n`;
  }

  let sections: string[] = [];

  if (report.variables.length > 0) {
    let nameWidth: usize = 0;
    let typeWidth: usize = 0;
    let reqWidth: usize = 0;
    let names: string[] = [];
    let types: string[] = [];
    let reqLabels: string[] = [];
    let docs: string[] = [];
    for (const v of report.variables) {
      const name = escapeLineBreaks(v.name);
      const ty = singleLine(v.type);
      const doc = singleLine(v.doc);
      if (name.length > nameWidth) nameWidth = name.length;
      if (ty.length > typeWidth) typeWidth = ty.length;
      const req =
        v.defaultValue !== undefined
          ? `${v.required ? "required" : "optional"} (default: ${singleLine(v.defaultValue!)})`
          : v.required
            ? "required"
            : "optional";
      if (req.length > reqWidth) reqWidth = req.length;
      names.push(name);
      types.push(ty);
      reqLabels.push(req);
      docs.push(doc);
    }
    let lines: string[] = ["Environment variables (loadEnv):"];
    for (let i: usize = 0; i < report.variables.length; i++) {
      const req = reqLabels[i]!;
      const doc = docs[i]!;
      let line = `  ${names[i]!.padEnd(nameWidth)}  ${types[i]!.padEnd(typeWidth)}  ${doc !== "" ? req.padEnd(reqWidth) : req}`;
      if (doc !== "") line += `  ${doc}`;
      lines.push(line);
    }
    sections.push(lines.join("\n"));
  }

  if (report.processEnv.length > 0) {
    let nameWidth: usize = 0;
    let names: string[] = [];
    for (const p of report.processEnv) {
      const name = escapeLineBreaks(p.name);
      if (name.length > nameWidth) nameWidth = name.length;
      names.push(name);
    }
    let lines: string[] = ["Direct process.env reads:"];
    for (let i: usize = 0; i < report.processEnv.length; i++) {
      const p: Ref<ProcessEnvRead> = report.processEnv[i]!;
      const locs = p.locations.map((l) => formatLocation(l)).join(", ");
      lines.push(`  ${names[i]!.padEnd(nameWidth)}  ${locs}`);
    }
    sections.push(lines.join("\n"));
  }

  if (report.unseen.length > 0) {
    let exprWidth: usize = 0;
    let exprs: string[] = [];
    for (const u of report.unseen) {
      const expr = singleLine(u.expression);
      if (expr.length > exprWidth) exprWidth = expr.length;
      exprs.push(expr);
    }
    let lines: string[] = ["Unseen (computed process.env reads):"];
    for (let i: usize = 0; i < report.unseen.length; i++) {
      const u: Ref<UnseenEnvRead> = report.unseen[i]!;
      lines.push(
        `  ${exprs[i]!.padEnd(exprWidth)}  ${formatLocation(u.location)}`,
      );
    }
    sections.push(lines.join("\n"));
  }

  return `${sections.join("\n\n")}\n`;
}

// Formats an EnvReport as structured JSON.
export function formatEnvJson(report: Ref<EnvReport>): string {
  return `${JSON.stringify(report, null, 2)}\n`;
}

// Formats an EnvReport as a `.env.example` file.
export function formatEnvDotenv(report: Ref<EnvReport>): string {
  let lines: string[] = [
    `# Generated by fishc env from ${singleLine(report.entry)}`,
  ];

  if (report.variables.length > 0) {
    for (const v of report.variables) {
      lines.push("");
      const name = escapeLineBreaks(v.name);
      const ty = singleLine(v.type);
      const doc = singleLine(v.doc);
      const def =
        v.defaultValue !== undefined
          ? singleLine(v.defaultValue!)
          : undefined;
      const meta =
        def !== undefined
          ? `${ty}, ${v.required ? "required" : "optional"}, default: ${def!}`
          : `${ty}, ${v.required ? "required" : "optional"}`;
      if (doc !== "") {
        lines.push(`# ${doc} (${meta})`);
      } else {
        lines.push(`# (${meta})`);
      }
      if (v.defaultValue !== undefined) {
        lines.push(`${name}=${safeDotenvValue(v.defaultValue!)}`);
      } else if (v.required) {
        lines.push(`${name}=`);
      } else {
        lines.push(`# ${name}=`);
      }
    }
  }

  if (report.processEnv.length > 0) {
    lines.push("");
    lines.push("# Direct process.env reads");
    for (const p of report.processEnv) {
      const locs = p.locations.map((l) => singleLine(formatLocation(l))).join(", ");
      lines.push(`# ${locs}`);
      lines.push(`# ${escapeLineBreaks(p.name)}=`);
    }
  }

  if (report.unseen.length > 0) {
    lines.push("");
    lines.push("# Unseen (computed process.env reads)");
    for (const u of report.unseen) {
      lines.push(
        `# unseen: ${singleLine(u.expression)} (${singleLine(formatLocation(u.location))})`,
      );
    }
  }

  return `${lines.join("\n")}\n`;
}

// Formats an EnvReport in the requested format.
export function formatEnvReport(
  report: Ref<EnvReport>,
  format: EnvFormat,
): string {
  if (format === "json") return formatEnvJson(report);
  if (format === "dotenv") return formatEnvDotenv(report);
  return formatEnvText(report);
}

// Compares the generated output against an existing file on disk.
/** @throws {IoError} */
export function checkEnvFile(
  path: string,
  expected: string,
): EnvCheckResult {
  if (!existsSync(path)) {
    return {
      ok: false,
      missing: true,
      path,
      expected,
      actual: "",
    };
  }
  const actual = readFileSync(path, "utf8");
  return {
    ok: actual === expected,
    missing: false,
    path,
    expected,
    actual,
  };
}
