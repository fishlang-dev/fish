// Interactive JSX islands (`@client` components): discovers `@client`-decorated exported JSX
// component functions, validates that their props are JSON-serializable across the
// server-to-browser boundary, provides XSS-safe SSR `<fish-island>` marker and `<script>`
// escaping helpers, and emits a browser ESM hydration runtime paired with the Fish JS backend
// (`src/jsgen.fsh`).
import { catalogued, CompileError } from "./diag.fsh";
import type { Ids } from "./nodes.fsh";
import {
  parse,
  type Expr,
  type Func,
  type Interface,
  type Param,
  type Span,
  type Stmt,
  type TypeAlias,
  type TypeNode,
} from "./parser.fsh";

export type IslandInfo = {
  name: string;
  hasProps: boolean;
  propsTsType: string;
  start: usize;
  end: usize;
};

export type IslandsBundle = {
  name: string;
  islands: IslandInfo[];
  entryFish: string;
  componentsFile: string;
  jsFile: string;
  dtsFile: string;
  htmlFile: string;
  runtimeJs: string;
  dts: string;
  html: string;
};

const SERIALIZABLE_PRIMITIVES = new Set<string>([
  "string",
  "boolean",
  "number",
  "i8",
  "i16",
  "i32",
  "i64",
  "isize",
  "u8",
  "u16",
  "u32",
  "u64",
  "usize",
  "f32",
  "f64",
  "null",
  "undefined",
  "void",
  "never",
]);

const NON_SERIALIZABLE_TYPES = new Set<string>([
  "Function",
  "Socket",
  "TcpStream",
  "TcpListener",
  "UdpSocket",
  "File",
  "FileHandle",
  "Fd",
  "Lock",
  "Mutex",
  "RwLock",
  "Channel",
  "Sender",
  "Receiver",
  "Promise",
  "Map",
  "Set",
  "WeakMap",
  "WeakSet",
  "RegExp",
  "Error",
  "IoError",
  "JsonError",
  "Buffer",
  "Uint8Array",
  "Int8Array",
  "Uint16Array",
  "Int16Array",
  "Uint32Array",
  "Int32Array",
  "Float32Array",
  "Float64Array",
  "ArrayBuffer",
  "DataView",
  "JsValue",
  "Router",
  "Request",
  "Response",
  "Headers",
  "WebSocket",
  "ChildProcess",
  "Html",
  "Arena",
  "Broadcast",
  "BroadcastReceiver",
  "Notify",
  "WaitGroup",
  "Symbol",
  "Date",
]);

// Whether `d` is `@client` or `@client(...)`.
export function isClientDecorator(d: Ref<Expr>): boolean {
  const callee: Ref<Expr> = d.kind === "call" ? d.callee : d;
  return callee.kind === "ident" && callee.name === "client";
}

// Escapes JSON so it cannot break out of an HTML attribute or `<script>` block.
export function safeIslandJson(json: string): string {
  return json
    .replaceAll("<", "\\u003c")
    .replaceAll(">", "\\u003e")
    .replaceAll("&", "\\u0026")
    .replaceAll("\u2028", "\\u2028")
    .replaceAll("\u2029", "\\u2029");
}

// Escapes plain text for safe interpolation in HTML text or double-quoted attributes.
export function escapeHtmlAttr(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

// Emits a `<fish-island>` SSR wrapper with escaped island name and script/attribute-safe JSON props.
export function renderIslandMarker(
  name: string,
  propsJson: string,
  innerHtml: string,
): string {
  const safeName = escapeHtmlAttr(name);
  const safeProps = escapeHtmlAttr(safeIslandJson(propsJson));
  return `<fish-island data-island="${safeName}" data-props="${safeProps}">${innerHtml}</fish-island>`;
}

// Returns whether `url` has a safe scheme for `<script src="...">`, stripping ASCII
// control and whitespace characters (<= 0x20) before checking.
export function isSafeScriptUrl(url: string): boolean {
  let normalized = "";
  for (let i: usize = 0; i < url.length; i++) {
    const code = url.charCodeAt(i);
    if (code > 0x20) normalized = normalized + url.slice(i as i64, (i + 1) as i64);
  }
  const lower = normalized.toLowerCase();
  if (
    lower === "" ||
    lower.startsWith("javascript:") ||
    lower.startsWith("vbscript:") ||
    lower.startsWith("data:")
  ) {
    return false;
  }
  return true;
}

// Emits a `<script type="module" src="...">` tag to load and hydrate an islands bundle,
// rejecting `javascript:`, `vbscript:`, and `data:` URLs.
export function islandScriptTag(bundleUrl: string): string throws Error {
  if (!isSafeScriptUrl(bundleUrl)) {
    throw new Error(`unsafe island script URL: ${bundleUrl}`);
  }
  return `<script type="module" src="${escapeHtmlAttr(bundleUrl)}"></script>`;
}

// Builds a minimal HTML host page for an islands bundle.
export function islandsHtmlShell(
  title: string,
  bodyHtml: string,
  bundleFile: string,
): string {
  const safeTitle = escapeHtmlAttr(title);
  const safeImport = safeIslandJson(JSON.stringify(`./${bundleFile}`));
  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${safeTitle}</title>
</head>
<body>
  ${bodyHtml}
  <script type="module">
    import { hydrateIslands } from ${safeImport};
    hydrateIslands(document);
  </script>
</body>
</html>
`;
}

// Formats a Fish TypeNode concisely for diagnostics and TypeScript declarations.
function typeSummary(t: Ref<TypeNode>): string {
  if (t.kind === "ref") {
    if (t.args.length === 0) return t.name;
    let args: string[] = [];
    for (const a of t.args) args.push(typeSummary(a));
    return `${t.name}<${args.join(", ")}>`;
  }
  if (t.kind === "array") return `${typeSummary(t.element)}[]`;
  if (t.kind === "tuple") {
    let elems: string[] = [];
    for (const e of t.elements) elems.push(typeSummary(e.type));
    return `[${elems.join(", ")}]`;
  }
  if (t.kind === "union") {
    let parts: string[] = [];
    for (const u of t.types) parts.push(typeSummary(u));
    return parts.join(" | ");
  }
  if (t.kind === "function") return "function";
  if (t.kind === "object") return "object";
  if (t.kind === "literal") {
    if (t.value.kind === "string") return JSON.stringify(t.value.value);
    if (t.value.kind === "int") return `${t.value.value}`;
    if (t.value.kind === "float") return `${t.value.value}`;
    if (t.value.kind === "bool") return t.value.value ? "true" : "false";
    return "null";
  }
  return t.kind;
}

// Formats a Fish TypeNode as a TypeScript type for `.d.ts` output.
function tsTypeOf(t: Ref<TypeNode>): string {
  if (t.kind === "ref") {
    if (t.args.length === 0) {
      if (
        t.name === "i8" ||
        t.name === "i16" ||
        t.name === "i32" ||
        t.name === "i64" ||
        t.name === "isize" ||
        t.name === "u8" ||
        t.name === "u16" ||
        t.name === "u32" ||
        t.name === "u64" ||
        t.name === "usize" ||
        t.name === "f32" ||
        t.name === "f64"
      )
        return "number";
      if (
        t.name === "string" ||
        t.name === "boolean" ||
        t.name === "void" ||
        t.name === "null" ||
        t.name === "undefined"
      )
        return t.name;
      return t.name;
    }
    if (t.name === "Ref" && t.args.length === 1) return tsTypeOf(t.args[0]!);
    if ((t.name === "Array" || t.name === "ReadonlyArray") && t.args.length === 1)
      return `(${tsTypeOf(t.args[0]!)})[]`;
    if (t.name === "Option" && t.args.length === 1)
      return `${tsTypeOf(t.args[0]!)} | null`;
    let args: string[] = [];
    for (const a of t.args) args.push(tsTypeOf(a));
    return `${t.name}<${args.join(", ")}>`;
  }
  if (t.kind === "array") return `(${tsTypeOf(t.element)})[]`;
  if (t.kind === "tuple") {
    let elems: string[] = [];
    for (const e of t.elements) elems.push(tsTypeOf(e.type));
    return `[${elems.join(", ")}]`;
  }
  if (t.kind === "union") {
    let parts: string[] = [];
    for (const u of t.types) parts.push(tsTypeOf(u));
    return parts.join(" | ");
  }
  if (t.kind === "literal") {
    if (t.value.kind === "string") return JSON.stringify(t.value.value);
    if (t.value.kind === "int") return `${t.value.value}`;
    if (t.value.kind === "float") return `${t.value.value}`;
    if (t.value.kind === "bool") return t.value.value ? "true" : "false";
    return "null";
  }
  if (t.kind === "object") {
    let fields: string[] = [];
    for (const m of t.members) {
      if (
        m.kind === "property" &&
        typeof m.name === "string" &&
        m.type !== undefined
      ) {
        const opt = m.optional ? "?" : "";
        fields.push(`${m.name}${opt}: ${tsTypeOf(m.type!)}`);
      }
    }
    return `{ ${fields.join("; ")} }`;
  }
  return "unknown";
}

function isStringKeyType(t: Ref<TypeNode>): boolean {
  if (t.kind === "ref" && t.args.length === 0 && t.name === "string")
    return true;
  if (t.kind === "literal" && t.value.kind === "string") return true;
  if (t.kind === "union") {
    for (const u of t.types) {
      if (!isStringKeyType(u)) return false;
    }
    return t.types.length > 0;
  }
  return false;
}

// Local type table for checking whether named types referenced in `@client` props are
// JSON-serializable data types.
type LocalTypes = {
  aliases: Map<string, TypeAlias>;
  interfaces: Map<string, Interface>;
  classes: Set<string>;
};

function collectLocalTypes(file: Ref<Stmt[]>): LocalTypes {
  let aliases = new Map<string, TypeAlias>();
  let interfaces = new Map<string, Interface>();
  let classes = new Set<string>();
  for (const s of file) {
    const inner: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (inner.kind === "typeAlias") aliases.set(inner.name, inner.clone());
    else if (inner.kind === "interface")
      interfaces.set(inner.name, inner.clone());
    else if (inner.kind === "class" && inner.name !== null)
      classes.add(inner.name!);
  }
  return { aliases, interfaces, classes };
}

// Recursively verifies that `t` is JSON-serializable across the server-to-browser boundary.
/** @throws {CompileError} */
function checkSerializableType(
  fnName: string,
  propPath: string,
  t: Ref<TypeNode>,
  locals: Ref<LocalTypes>,
  visited: Mut<Set<string>>,
  at: Ref<Span>,
): void {
  if (t.kind === "literal") return;
  if (t.kind === "array") {
    checkSerializableType(fnName, `${propPath}[]`, t.element, locals, visited, {
      start: t.start,
      end: t.end,
    });
    return;
  }
  if (t.kind === "tuple") {
    for (let i: usize = 0; i < t.elements.length; i++) {
      const elem: Ref<TypeNode> = t.elements[i]!.type;
      checkSerializableType(
        fnName,
        `${propPath}[${i}]`,
        elem,
        locals,
        visited,
        { start: elem.start, end: elem.end },
      );
    }
    return;
  }
  if (t.kind === "union") {
    for (const u of t.types) {
      checkSerializableType(fnName, propPath, u, locals, visited, {
        start: u.start,
        end: u.end,
      });
    }
    return;
  }
  if (t.kind === "object") {
    for (const m of t.members) {
      if (m.kind !== "property" || typeof m.name !== "string" || m.type === undefined) {
        throw catalogued(
          "E1127",
          "islands.nonSerializable",
          [fnName, propPath, m.kind === "method" ? "method" : m.kind],
          m.start,
          m.end,
        );
      }
      const nextPath = propPath === "" ? m.name : `${propPath}.${m.name}`;
      checkSerializableType(fnName, nextPath, m.type!, locals, visited, {
        start: m.start,
        end: m.end,
      });
    }
    return;
  }
  if (t.kind === "function") {
    throw catalogued(
      "E1127",
      "islands.nonSerializable",
      [fnName, propPath, "function"],
      t.start,
      t.end,
    );
  }
  if (t.kind === "ref") {
    if (t.name === "Mut") {
      throw catalogued(
        "E1127",
        "islands.mutProps",
        [fnName],
        t.start,
        t.end,
      );
    }
    if (t.name === "Ref" && t.args.length === 1) {
      checkSerializableType(fnName, propPath, t.args[0]!, locals, visited, at);
      return;
    }
    if (SERIALIZABLE_PRIMITIVES.has(t.name) && t.args.length === 0) return;
    if (NON_SERIALIZABLE_TYPES.has(t.name)) {
      throw catalogued(
        "E1127",
        "islands.nonSerializable",
        [fnName, propPath, typeSummary(t)],
        t.start,
        t.end,
      );
    }
    if (
      (t.name === "Array" || t.name === "ReadonlyArray") &&
      t.args.length === 1
    ) {
      checkSerializableType(
        fnName,
        `${propPath}[]`,
        t.args[0]!,
        locals,
        visited,
        at,
      );
      return;
    }
    if (t.name === "Option" && t.args.length === 1) {
      checkSerializableType(fnName, propPath, t.args[0]!, locals, visited, at);
      return;
    }
    if (t.name === "Record" && t.args.length === 2) {
      if (!isStringKeyType(t.args[0]!)) {
        throw catalogued(
          "E1127",
          "islands.nonSerializable",
          [fnName, propPath, typeSummary(t)],
          t.start,
          t.end,
        );
      }
      checkSerializableType(
        fnName,
        `${propPath}[string]`,
        t.args[1]!,
        locals,
        visited,
        at,
      );
      return;
    }
    if (locals.classes.has(t.name)) {
      throw catalogued(
        "E1127",
        "islands.nonSerializable",
        [fnName, propPath, `class ${t.name}`],
        t.start,
        t.end,
      );
    }
    const alias = locals.aliases.get(t.name);
    if (alias !== undefined) {
      if (visited.has(t.name)) return;
      visited.add(t.name);
      checkSerializableType(fnName, propPath, alias!.type, locals, visited, at);
      visited.delete(t.name);
      return;
    }
    const iface = locals.interfaces.get(t.name);
    if (iface !== undefined) {
      if (visited.has(t.name)) return;
      visited.add(t.name);
      for (const m of iface!.members) {
        if (
          m.kind !== "property" ||
          typeof m.name !== "string" ||
          m.type === undefined
        ) {
          throw catalogued(
            "E1127",
            "islands.nonSerializable",
            [fnName, propPath, `${t.name} (${m.kind})`],
            m.start,
            m.end,
          );
        }
        const nextPath = propPath === "" ? m.name : `${propPath}.${m.name}`;
        checkSerializableType(fnName, nextPath, m.type!, locals, visited, {
          start: m.start,
          end: m.end,
        });
      }
      visited.delete(t.name);
      return;
    }
    // Imported or generic type references: validate any type arguments; unknown non-serializable
    // names listed in NON_SERIALIZABLE_TYPES were already refused above.
    for (const a of t.args) {
      checkSerializableType(fnName, propPath, a, locals, visited, at);
    }
    return;
  }
  throw catalogued(
    "E1127",
    "islands.nonSerializable",
    [fnName, propPath, typeSummary(t)],
    at.start,
    at.end,
  );
}

// Validates a `@client`-decorated function declaration and extracts its island metadata.
/** @throws {CompileError} */
export function validateClientFunction(
  fn: Ref<Func>,
  file: Ref<Stmt[]>,
  at: Ref<Expr>,
): IslandInfo {
  if (at.kind === "call") {
    throw catalogued("E1127", "islands.args", [], at.start, at.end);
  }
  if (fn.async || fn.generator) {
    throw catalogued("E1127", "islands.async", [fn.name], fn.start, fn.end);
  }
  if (fn.typeParams.length > 0) {
    throw catalogued("E1127", "islands.generic", [fn.name], fn.start, fn.end);
  }
  if (fn.body === undefined) {
    throw catalogued("E1127", "islands.target", [], at.start, at.end);
  }
  if (fn.params.length > 1) {
    throw catalogued("E1127", "islands.params", [fn.name], fn.start, fn.end);
  }

  let hasProps = false;
  let propsTsType = "Record<string, never>";
  if (fn.params.length === 1) {
    hasProps = true;
    const param: Ref<Param> = fn.params[0]!;
    if (param.rest) {
      throw catalogued("E1127", "islands.params", [fn.name], param.start, param.end);
    }
    if (param.type === undefined) {
      throw catalogued(
        "E1127",
        "islands.untypedProps",
        [fn.name],
        param.start,
        param.end,
      );
    }
    const locals = collectLocalTypes(file);
    let visited = new Set<string>();
    const rootName =
      param.pattern.kind === "ident" ? param.pattern.name : "props";
    checkSerializableType(
      fn.name,
      rootName,
      param.type!,
      locals,
      visited,
      { start: param.start, end: param.end },
    );
    propsTsType = tsTypeOf(param.type!);
  }

  return {
    name: fn.name,
    hasProps,
    propsTsType,
    start: fn.start,
    end: fn.end,
  };
}

// Discovers and validates all `@client`-decorated component functions in Fish source `src`.
/** @throws {CompileError} */
export function discoverIslands(src: string): IslandInfo[] {
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  let out: IslandInfo[] = [];
  for (const s of program) {
    const inner: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (inner.kind === "function" && inner.decorators !== undefined) {
      for (const d of inner.decorators!) {
        if (isClientDecorator(d)) {
          out.push(validateClientFunction(inner, program, d));
          break;
        }
      }
    }
  }
  return out;
}

// Generates the Fish client entry module compiled by `src/jsgen.fsh` for `--islands`:
// imports only the `@client` components so server-only code in `specifier` is tree-shaken out.
export function islandsClientEntry(
  specifier: string,
  islands: Ref<IslandInfo[]>,
): string {
  let names: string[] = [];
  for (const island of islands) names.push(island.name);
  let lines: string[] = [
    `export { ${names.join(", ")} } from ${JSON.stringify(specifier)};`,
    "",
    "export function __fish_island_begin(slotsJson: string, eventJson: string): void {",
    "  islandBeginPass(slotsJson, eventJson);",
    "}",
    "",
    "export function __fish_island_end(): string {",
    "  return islandEndPass();",
    "}",
    "",
  ];
  return lines.join("\n");
}

function islandsDtsOf(islands: Ref<IslandInfo[]>): string {
  let out: string[] = [
    "// Generated by `fishc build --islands`. Browser island hydration API.",
    "",
    "export interface IslandEvent {",
    "  type: string;",
    "  action: string;",
    "  id: string;",
    "  value: string;",
    "  checked: boolean;",
    "  payload: string;",
    "  form: Record<string, string>;",
    "}",
    "",
    "export interface HydrateOptions {",
    "  props?: unknown;",
    "  document?: Document;",
    "  onRender?: (html: string) => void;",
    "  onError?: (error: Error) => void;",
    "}",
    "",
    "export interface MountedIsland {",
    "  name: string;",
    "  element: Element;",
    "  props: unknown;",
    "  render(): string;",
    "  dispatch(event: Partial<IslandEvent>): string;",
    "  setProps(props: unknown): string;",
    "  unmount(): void;",
    "}",
    "",
    "export const ISLANDS: {",
  ];
  for (const island of islands) {
    if (island.hasProps) {
      out.push(`  ${island.name}(props: ${island.propsTsType}): { toString(): string };`);
    } else {
      out.push(`  ${island.name}(): { toString(): string };`);
    }
  }
  out.push("};");
  out.push("");
  out.push("export function escapeHtml(text: string): string;");
  out.push("export function deserializeProps<T = Record<string, unknown>>(el: Element): T;");
  out.push("export function patchDom(container: Element, html: string, doc?: Document): void;");
  out.push("export function hydrateIsland(el: Element, options?: HydrateOptions): MountedIsland;");
  out.push("export function hydrateIslands(root?: Document | Element, options?: HydrateOptions): MountedIsland[];");
  out.push("");
  return out.join("\n");
}

// Prepares all inputs and generated browser runtime artifacts for `fishc build --islands`.
/** @throws {CompileError} */
export function islandsBundleOf(
  src: string,
  specifier: string,
  name: string,
): IslandsBundle {
  const islands = discoverIslands(src);
  if (islands.length === 0) {
    throw catalogued("E1127", "islands.none", [specifier], 0, 0);
  }
  const componentsFile = `${name}.components.js`;
  const jsFile = `${name}.islands.js`;
  const dtsFile = `${name}.islands.d.ts`;
  const htmlFile = "index.html";
  const entryFish = islandsClientEntry(specifier, islands);

  let importNames: string[] = ["__fish_island_begin", "__fish_island_end"];
  let registryEntries: string[] = [];
  for (const island of islands) {
    importNames.push(island.name);
    registryEntries.push(
      `  ${JSON.stringify(island.name)}: { fn: ${island.name}, hasProps: ${island.hasProps ? "true" : "false"} },`,
    );
  }

  const runtimeJs = ISLANDS_RUNTIME_TEMPLATE
    .replace("__FISH_COMPONENTS_IMPORT__", `import { ${importNames.join(", ")} } from ${JSON.stringify(`./${componentsFile}`)};`)
    .replace("__FISH_ISLAND_REGISTRY__", registryEntries.join("\n"));

  const dts = islandsDtsOf(islands);
  let sampleIslands: string[] = [];
  for (const island of islands) {
    sampleIslands.push(renderIslandMarker(island.name, "{}", ""));
  }
  const html = islandsHtmlShell(name, sampleIslands.join("\n  "), jsFile);

  return {
    name,
    islands,
    entryFish,
    componentsFile,
    jsFile,
    dtsFile,
    htmlFile,
    runtimeJs,
    dts,
    html,
  };
}

// Browser ESM island hydration runtime: sanitized HTML parser, keyed/structural DOM patcher,
// `data-props` deserialization, `data-on-click` / `data-on-input` / `data-on-change` /
// `data-on-submit` event delegation, and reactive `useState` re-rendering.
const ISLANDS_RUNTIME_TEMPLATE = String.raw`// Generated by 'fishc build --islands'.
// Browser interactive JSX islands hydration runtime.
__FISH_COMPONENTS_IMPORT__

const REGISTRY = Object.assign(Object.create(null), {
__FISH_ISLAND_REGISTRY__
});

export const ISLANDS = Object.fromEntries(
  Object.entries(REGISTRY).map(([name, entry]) => [name, entry.fn]),
);

const VOID_TAGS = new Set([
  "area", "base", "br", "col", "embed", "hr", "img", "input",
  "link", "meta", "param", "source", "track", "wbr",
]);

const DANGEROUS_TAGS = new Set([
  "script", "iframe", "object", "embed", "base", "meta", "style",
]);

const URL_ATTRS = new Set([
  "href", "src", "action", "formaction", "xlink:href", "poster",
]);

const VALID_ATTR_NAME = /^[a-zA-Z_:][a-zA-Z0-9_.:-]*$/;

const EMPTY_EVENT = {
  type: "",
  action: "",
  id: "",
  value: "",
  checked: false,
  payload: "",
  form: {},
};

export function escapeHtml(text) {
  return String(text)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function decodeEntities(text) {
  if (!text.includes("&")) return text;
  return text.replace(/&(#[xX][0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|#39|apos);/g, (_m, ent) => {
    if (ent === "amp") return "&";
    if (ent === "lt") return "<";
    if (ent === "gt") return ">";
    if (ent === "quot") return '"';
    if (ent === "#39" || ent === "apos") return "'";
    if (ent.startsWith("#x") || ent.startsWith("#X")) {
      const cp = parseInt(ent.slice(2), 16);
      return Number.isFinite(cp) && cp >= 0 && cp <= 0x10FFFF ? String.fromCodePoint(cp) : _m;
    }
    if (ent.startsWith("#")) {
      const cp = parseInt(ent.slice(1), 10);
      return Number.isFinite(cp) && cp >= 0 && cp <= 0x10FFFF ? String.fromCodePoint(cp) : _m;
    }
    return _m;
  });
}

function isSafeAttribute(attrName, attrVal) {
  if (!VALID_ATTR_NAME.test(attrName)) return false;
  const lower = attrName.toLowerCase();
  if (lower.startsWith("on") || lower === "srcdoc") return false;
  if (URL_ATTRS.has(lower)) {
    const normalized = attrVal.replace(/[\u0000-\u0020]+/g, "").toLowerCase();
    if (
      normalized.startsWith("javascript:") ||
      normalized.startsWith("vbscript:") ||
      normalized.startsWith("data:")
    ) {
      return false;
    }
  }
  return true;
}

export function parseHtml(html, options = {}) {
  const allowScripts = options.allowScripts === true;
  const src = String(html);
  const root = { type: "root", children: [] };
  const stack = [root];
  let i = 0;
  const len = src.length;

  function pushText(raw) {
    if (raw.length === 0) return;
    const text = decodeEntities(raw);
    const parent = stack[stack.length - 1];
    const prev = parent.children[parent.children.length - 1];
    if (prev && prev.type === "text") {
      prev.text += text;
    } else {
      parent.children.push({ type: "text", text });
    }
  }

  while (i < len) {
    const lt = src.indexOf("<", i);
    if (lt === -1) {
      pushText(src.slice(i));
      break;
    }
    if (lt > i) {
      pushText(src.slice(i, lt));
    }
    if (src.startsWith("<!--", lt)) {
      const end = src.indexOf("-->", lt + 4);
      i = end === -1 ? len : end + 3;
      continue;
    }
    if (src.startsWith("<!", lt)) {
      const end = src.indexOf(">", lt + 2);
      i = end === -1 ? len : end + 1;
      continue;
    }
    if (src[lt + 1] === "/") {
      const end = src.indexOf(">", lt + 2);
      if (end === -1) break;
      const closeTag = src.slice(lt + 2, end).trim().toLowerCase();
      for (let s = stack.length - 1; s >= 1; s--) {
        if (stack[s].tag === closeTag) {
          stack.length = s;
          break;
        }
      }
      i = end + 1;
      continue;
    }
    let p = lt + 1;
    while (p < len && /[a-zA-Z0-9:-]/.test(src[p])) p++;
    if (p === lt + 1) {
      pushText("<");
      i = lt + 1;
      continue;
    }
    const tag = src.slice(lt + 1, p).toLowerCase();
    const attrs = Object.create(null);
    let selfClosing = false;
    while (p < len) {
      while (p < len && /\s/.test(src[p])) p++;
      if (p >= len) break;
      if (src[p] === ">") {
        p++;
        break;
      }
      if (src[p] === "/" && src[p + 1] === ">") {
        selfClosing = true;
        p += 2;
        break;
      }
      const nameStart = p;
      while (p < len && !/[\s=/>]/.test(src[p])) p++;
      const attrName = src.slice(nameStart, p);
      while (p < len && /\s/.test(src[p])) p++;
      let attrVal = "";
      if (src[p] === "=") {
        p++;
        while (p < len && /\s/.test(src[p])) p++;
        if (src[p] === '"' || src[p] === "'") {
          const quote = src[p++];
          const valStart = p;
          while (p < len && src[p] !== quote) p++;
          attrVal = decodeEntities(src.slice(valStart, p));
          if (p < len && src[p] === quote) p++;
        } else {
          const valStart = p;
          while (p < len && !/[\s>]/.test(src[p]) && !(src[p] === "/" && src[p + 1] === ">")) p++;
          attrVal = decodeEntities(src.slice(valStart, p));
        }
      }
      if (attrName.length > 0 && (allowScripts || isSafeAttribute(attrName, attrVal))) {
        attrs[attrName] = attrVal;
      }
    }
    i = p;
    if (DANGEROUS_TAGS.has(tag) && !allowScripts) {
      if (!selfClosing && !VOID_TAGS.has(tag)) {
        const closeRe = new RegExp("</" + tag + "\\s*>", "i");
        const m = closeRe.exec(src.slice(i));
        i = m === null ? len : i + m.index + m[0].length;
      }
      continue;
    }
    const key = attrs["data-key"] ?? attrs["key"] ?? attrs["id"] ?? null;
    const node = { type: "element", tag, attrs, key, children: [] };
    stack[stack.length - 1].children.push(node);
    if (!selfClosing && !VOID_TAGS.has(tag)) {
      stack.push(node);
    }
  }
  return root.children;
}

function getDomKey(el) {
  if (!el || el.nodeType !== 1 || typeof el.getAttribute !== "function") return null;
  return el.getAttribute("data-key") ?? el.getAttribute("key") ?? el.getAttribute("id") ?? null;
}

function createDomNode(vnode, doc) {
  if (vnode.type === "text") {
    return doc.createTextNode(vnode.text);
  }
  const el = doc.createElement(vnode.tag);
  let pendingValue;
  for (const [k, v] of Object.entries(vnode.attrs)) {
    el.setAttribute(k, v);
    if (k === "value") pendingValue = v;
    if (k === "checked" && "checked" in el) el.checked = v !== "false";
  }
  for (const child of vnode.children) {
    el.appendChild(createDomNode(child, doc));
  }
  if (pendingValue !== undefined && "value" in el) {
    el.value = pendingValue;
  }
  return el;
}

function patchAttributes(el, nextAttrs) {
  const existing = el.attributes ? Array.from(el.attributes) : [];
  for (const attr of existing) {
    if (!(attr.name in nextAttrs)) {
      el.removeAttribute(attr.name);
      if (attr.name === "value" && "value" in el) el.value = "";
      if (attr.name === "checked" && "checked" in el) el.checked = false;
    }
  }
  for (const [k, v] of Object.entries(nextAttrs)) {
    if (el.getAttribute(k) !== v) {
      el.setAttribute(k, v);
    }
    if (k === "value" && "value" in el && el.value !== v) {
      el.value = v;
    }
    if (k === "checked" && "checked" in el) {
      el.checked = v !== "false";
    }
  }
}

function patchChildren(parent, nextChildren, doc) {
  const existing = Array.from(parent.childNodes);
  const keyed = new Map();
  for (const node of existing) {
    const k = getDomKey(node);
    if (k !== null) {
      if (!keyed.has(k)) keyed.set(k, []);
      keyed.get(k).push(node);
    }
  }
  const used = new Set();

  for (let idx = 0; idx < nextChildren.length; idx++) {
    const vnode = nextChildren[idx];
    let match = null;
    if (vnode.type === "element" && vnode.key !== null && keyed.has(vnode.key)) {
      const queue = keyed.get(vnode.key);
      for (let q = 0; q < queue.length; q++) {
        const candidate = queue[q];
        if (!used.has(candidate) && candidate.tagName && candidate.tagName.toLowerCase() === vnode.tag) {
          match = candidate;
          queue.splice(q, 1);
          break;
        }
      }
    }
    if (match === null) {
      const current = parent.childNodes[idx] ?? null;
      if (current && !used.has(current)) {
        if (vnode.type === "text" && current.nodeType === 3) {
          match = current;
        } else if (
          vnode.type === "element" &&
          current.nodeType === 1 &&
          current.tagName.toLowerCase() === vnode.tag &&
          getDomKey(current) === vnode.key
        ) {
          match = current;
        }
      }
    }

    if (match !== null) {
      used.add(match);
      if (vnode.type === "text") {
        if (match.nodeValue !== vnode.text) match.nodeValue = vnode.text;
      } else {
        patchAttributes(match, vnode.attrs);
        patchChildren(match, vnode.children, doc);
      }
      const refNode = parent.childNodes[idx] ?? null;
      if (match !== refNode) {
        parent.insertBefore(match, refNode);
      }
    } else {
      const created = createDomNode(vnode, doc);
      used.add(created);
      const refNode = parent.childNodes[idx] ?? null;
      parent.insertBefore(created, refNode);
    }
  }

  while (parent.childNodes.length > nextChildren.length) {
    const last = parent.childNodes[parent.childNodes.length - 1];
    parent.removeChild(last);
  }
}

export function patchDom(container, html, doc) {
  const targetDoc = doc ?? container.ownerDocument ?? globalThis.document;
  const vnodes = parseHtml(html);
  patchChildren(container, vnodes, targetDoc);
}

export function deserializeProps(el) {
  const raw = el && typeof el.getAttribute === "function" ? el.getAttribute("data-props") : null;
  if (!raw || raw.trim() === "") return {};
  return JSON.parse(raw);
}

function collectFormValues(formEl) {
  const out = Object.create(null);
  function walk(node) {
    if (!node || node.nodeType !== 1) return;
    const tag = node.tagName ? node.tagName.toLowerCase() : "";
    if (tag === "input" || tag === "textarea" || tag === "select") {
      const name = typeof node.getAttribute === "function" ? node.getAttribute("name") : null;
      if (name) {
        const inputType = (node.getAttribute("type") || "").toLowerCase();
        if (inputType === "checkbox" || inputType === "radio") {
          if (node.checked) out[name] = String(node.value ?? "on");
        } else {
          out[name] = String(node.value ?? "");
        }
      }
    }
    if (node.childNodes) {
      for (const child of node.childNodes) walk(child);
    }
  }
  walk(formEl);
  return out;
}

function findActionTarget(start, root, attrName) {
  let cur = start;
  while (cur && cur !== root.parentNode) {
    if (cur.nodeType === 1 && typeof cur.getAttribute === "function") {
      const spec = cur.getAttribute(attrName);
      if (spec !== null && spec !== "") {
        return { el: cur, spec };
      }
    }
    if (cur === root) break;
    cur = cur.parentNode;
  }
  return null;
}

function parseActionSpec(spec) {
  const colon = spec.indexOf(":");
  if (colon < 0) return { action: spec, id: "" };
  return { action: spec.slice(0, colon), id: spec.slice(colon + 1) };
}

function toHtmlString(result) {
  if (result === null || result === undefined) return "";
  if (typeof result === "string") return result;
  if (typeof result.toString === "function") return String(result.toString());
  return String(result);
}

export function hydrateIsland(el, options = {}) {
  const name = el && typeof el.getAttribute === "function" ? el.getAttribute("data-island") : null;
  if (!name || !Object.hasOwn(REGISTRY, name)) {
    throw new Error("unknown fish island: " + String(name));
  }
  const entry = REGISTRY[name];
  const targetDoc = options.document ?? el.ownerDocument ?? globalThis.document;
  let currentProps = options.props !== undefined ? options.props : deserializeProps(el);
  let slotsJson = "[]";

  function runPass(eventObj) {
    __fish_island_begin(slotsJson, JSON.stringify(eventObj));
    let html = "";
    try {
      const rendered = entry.hasProps ? entry.fn(currentProps) : entry.fn();
      html = toHtmlString(rendered);
    } finally {
      const done = JSON.parse(__fish_island_end());
      slotsJson = JSON.stringify(done.slots ?? []);
      var dirty = done.dirty === true;
    }
    return { html, dirty };
  }

  function renderWithEvent(eventObj) {
    let pass = runPass(eventObj);
    let guard = 0;
    while (pass.dirty && guard < 16) {
      pass = runPass(EMPTY_EVENT);
      guard++;
    }
    patchDom(el, pass.html, targetDoc);
    if (typeof options.onRender === "function") options.onRender(pass.html);
    return pass.html;
  }

  renderWithEvent(EMPTY_EVENT);
  if (typeof el.setAttribute === "function") {
    el.setAttribute("data-hydrated", "true");
  }

  const eventTypes = [
    ["click", "data-on-click"],
    ["input", "data-on-input"],
    ["change", "data-on-change"],
    ["submit", "data-on-submit"],
  ];

  const listeners = [];
  for (const [domType, attrName] of eventTypes) {
    const handler = (ev) => {
      const hit = findActionTarget(ev.target ?? el, el, attrName);
      if (!hit) return;
      if (domType === "submit" && typeof ev.preventDefault === "function") {
        ev.preventDefault();
      }
      const parsed = parseActionSpec(hit.spec);
      const payload = {
        type: domType,
        action: parsed.action,
        id: parsed.id,
        value: hit.el && "value" in hit.el ? String(hit.el.value ?? "") : "",
        checked: hit.el && "checked" in hit.el ? Boolean(hit.el.checked) : false,
        payload:
          typeof hit.el.getAttribute === "function"
            ? String(hit.el.getAttribute("data-payload") ?? "")
            : "",
        form: domType === "submit" ? collectFormValues(hit.el) : {},
      };
      try {
        renderWithEvent(payload);
      } catch (err) {
        if (typeof options.onError === "function") options.onError(err);
        else throw err;
      }
    };
    if (typeof el.addEventListener === "function") {
      el.addEventListener(domType, handler);
      listeners.push([domType, handler]);
    }
  }

  return {
    name,
    element: el,
    get props() {
      return currentProps;
    },
    render() {
      return renderWithEvent(EMPTY_EVENT);
    },
    dispatch(partialEvent) {
      const ev = {
        ...EMPTY_EVENT,
        ...(partialEvent ?? {}),
        form: (partialEvent && partialEvent.form) ? partialEvent.form : {},
      };
      return renderWithEvent(ev);
    },
    setProps(nextProps) {
      currentProps = nextProps;
      return renderWithEvent(EMPTY_EVENT);
    },
    unmount() {
      for (const [domType, handler] of listeners) {
        if (typeof el.removeEventListener === "function") {
          el.removeEventListener(domType, handler);
        }
      }
      listeners.length = 0;
    },
  };
}

function collectIslandElements(root) {
  if (root && typeof root.querySelectorAll === "function") {
    return Array.from(root.querySelectorAll("fish-island[data-island]"));
  }
  const found = [];
  function walk(node) {
    if (!node) return;
    if (
      node.nodeType === 1 &&
      node.tagName &&
      node.tagName.toLowerCase() === "fish-island" &&
      typeof node.getAttribute === "function" &&
      node.getAttribute("data-island")
    ) {
      found.push(node);
    }
    if (node.childNodes) {
      for (const child of node.childNodes) walk(child);
    }
  }
  walk(root);
  return found;
}

export function hydrateIslands(root, options = {}) {
  const targetRoot = root ?? globalThis.document;
  if (!targetRoot) return [];
  const elements = collectIslandElements(targetRoot);
  const mounted = [];
  for (const el of elements) {
    if (
      typeof el.getAttribute === "function" &&
      el.getAttribute("data-hydrated") === "true"
    ) {
      continue;
    }
    mounted.push(hydrateIsland(el, options));
  }
  return mounted;
}

if (typeof globalThis.document !== "undefined" && typeof globalThis.document.addEventListener === "function") {
  if (globalThis.document.readyState === "loading") {
    globalThis.document.addEventListener("DOMContentLoaded", () => hydrateIslands(globalThis.document));
  } else {
    hydrateIslands(globalThis.document);
  }
}
`;
