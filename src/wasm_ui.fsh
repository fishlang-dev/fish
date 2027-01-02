// WebAssembly browser UI bundles (`fishc build --wasm-ui`): compiles a Fish JSX/UI component
// (a `@component.export` class implementing a Fish interface) into a WASI reactor `.wasm` module
// paired with a browser ES module DOM bridge, reactive mount/render/event-dispatch runtime,
// structural/keyed DOM patcher, XSS-safe text escaping, TypeScript declarations, and an HTML host.
import {
  componentMark,
  componentOf,
  witName,
  type Component,
} from "./component.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import type { Ids } from "./nodes.fsh";
import {
  parse,
  type Stmt,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";
import { WASI_CALLS } from "./wasi.fsh";

export type WasmUiParamKind =
  | "string"
  | "i32"
  | "i64"
  | "f32"
  | "f64"
  | "boolean";

export type WasmUiReturnKind =
  | "string"
  | "void"
  | "i32"
  | "i64"
  | "f32"
  | "f64"
  | "boolean";

export type WasmUiParam = {
  name: string;
  witName: string;
  fishType: string;
  tsType: string;
  kind: WasmUiParamKind;
};

export type WasmUiMethod = {
  name: string;
  witName: string;
  exportName: string;
  postExportName: string;
  params: WasmUiParam[];
  returnFishType: string;
  returnTsType: string;
  returnKind: WasmUiReturnKind;
  throwsString: boolean;
};

export type WasmUiTypeDecl = {
  name: string;
  tsDecl: string;
};

export type WasmUiBundle = {
  name: string;
  pkg: string;
  ifaceName: string;
  className: string;
  wasmFile: string;
  jsFile: string;
  dtsFile: string;
  htmlFile: string;
  component: Component;
  methods: WasmUiMethod[];
  types: WasmUiTypeDecl[];
  js: string;
  dts: string;
  html: string;
};

// Maps a Fish primitive or string type name to its canonical ABI kind and TypeScript type.
function paramKindOf(t: Ref<TypeNode>): {
  fish: string;
  ts: string;
  kind: WasmUiParamKind;
} {
  if (t.kind === "ref" && t.args.length === 0) {
    if (t.name === "string")
      return { fish: "string", ts: "string", kind: "string" };
    if (t.name === "boolean")
      return { fish: "boolean", ts: "boolean", kind: "boolean" };
    if (
      t.name === "i8" ||
      t.name === "i16" ||
      t.name === "i32" ||
      t.name === "u8" ||
      t.name === "u16" ||
      t.name === "u32"
    )
      return { fish: t.name, ts: "number", kind: "i32" };
    if (t.name === "i64" || t.name === "u64")
      return { fish: t.name, ts: "bigint | number", kind: "i64" };
    if (t.name === "f32") return { fish: "f32", ts: "number", kind: "f32" };
    if (t.name === "f64") return { fish: "f64", ts: "number", kind: "f64" };
  }
  return { fish: "string", ts: "string", kind: "string" };
}

function returnKindOf(t: Ref<TypeNode>): {
  fish: string;
  ts: string;
  kind: WasmUiReturnKind;
} {
  if (t.kind === "ref" && t.args.length === 0) {
    if (t.name === "void") return { fish: "void", ts: "void", kind: "void" };
    if (t.name === "string")
      return { fish: "string", ts: "string", kind: "string" };
    if (t.name === "boolean")
      return { fish: "boolean", ts: "boolean", kind: "boolean" };
    if (
      t.name === "i8" ||
      t.name === "i16" ||
      t.name === "i32" ||
      t.name === "u8" ||
      t.name === "u16" ||
      t.name === "u32"
    )
      return { fish: t.name, ts: "number", kind: "i32" };
    if (t.name === "i64" || t.name === "u64")
      return { fish: t.name, ts: "bigint", kind: "i64" };
    if (t.name === "f32") return { fish: "f32", ts: "number", kind: "f32" };
    if (t.name === "f64") return { fish: "f64", ts: "number", kind: "f64" };
  }
  return { fish: "string", ts: "string", kind: "string" };
}

// Formats a Fish TypeNode as a TypeScript type for `.d.ts` output.
function tsTypeOf(t: Ref<TypeNode>): string {
  if (t.kind === "ref") {
    if (t.args.length === 0) {
      if (
        t.name === "i8" ||
        t.name === "i16" ||
        t.name === "i32" ||
        t.name === "u8" ||
        t.name === "u16" ||
        t.name === "u32" ||
        t.name === "f32" ||
        t.name === "f64" ||
        t.name === "isize" ||
        t.name === "usize"
      )
        return "number";
      if (t.name === "i64" || t.name === "u64") return "number";
      if (t.name === "string" || t.name === "boolean" || t.name === "void")
        return t.name;
      if (t.name === "null" || t.name === "undefined") return t.name;
      return t.name;
    }
    if (t.name === "Array" && t.args.length === 1)
      return `(${tsTypeOf(t.args[0]!)})[]`;
    if (t.name === "Option" && t.args.length === 1)
      return `${tsTypeOf(t.args[0]!)} | null`;
    let args: string[] = [];
    for (const a of t.args) args.push(tsTypeOf(a));
    return `${t.name}<${args.join(", ")}>`;
  }
  if (t.kind === "array") return `(${tsTypeOf(t.element)})[]`;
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
      if (m.kind === "property" && typeof m.name === "string" && m.type !== undefined) {
        const opt = m.optional ? "?" : "";
        fields.push(`${m.name}${opt}: ${tsTypeOf(m.type!)}`);
      }
    }
    return `{ ${fields.join("; ")} }`;
  }
  return "unknown";
}

// Extracts top-level `type` and data `interface` declarations for shared `.d.ts` output.
function extractSharedTypes(
  program: Ref<Stmt[]>,
  skipIface: string,
): WasmUiTypeDecl[] {
  let out: WasmUiTypeDecl[] = [];
  for (const s of program) {
    const inner: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (inner.kind === "typeAlias" && inner.typeParams.length === 0) {
      out.push({
        name: inner.name,
        tsDecl: `export type ${inner.name} = ${tsTypeOf(inner.type)};`,
      });
    } else if (
      inner.kind === "interface" &&
      inner.name !== skipIface &&
      inner.typeParams.length === 0 &&
      inner.extends.length === 0
    ) {
      let allProps = true;
      let fields: string[] = [];
      for (const m of inner.members) {
        if (m.kind !== "property" || typeof m.name !== "string" || m.type === undefined) {
          allProps = false;
          break;
        }
        const opt = m.optional ? "?" : "";
        fields.push(`  ${m.name}${opt}: ${tsTypeOf(m.type!)};`);
      }
      if (allProps && fields.length > 0) {
        out.push({
          name: inner.name,
          tsDecl: `export interface ${inner.name} {\n${fields.join("\n")}\n}`,
        });
      }
    }
  }
  return out;
}

function findExportedUi(program: Ref<Stmt[]>): {
  className: string;
  ifaceName: string;
  ifaceMembers: TypeMember[];
} | undefined {
  let interfaces = new Map<string, TypeMember[]>();
  let className = "";
  let implName = "";
  for (const s of program) {
    const inner: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (inner.kind === "interface") {
      interfaces.set(inner.name, inner.members.map((m) => m.clone()));
    } else if (inner.kind === "class" && className === "" && inner.name !== null) {
      for (const d of inner.decorators) {
        if (componentMark(d) === "export" && inner.implements.length > 0) {
          const first: Ref<TypeNode> = inner.implements[0]!;
          if (first.kind === "ref") {
            className = inner.name!;
            implName = first.name;
          }
          break;
        }
      }
    }
  }
  if (className === "" || implName === "") return undefined;
  const members = interfaces.get(implName);
  if (members === undefined) return undefined;
  return {
    className,
    ifaceName: implName,
    ifaceMembers: members!.map((m) => m.clone()),
  };
}

// Builds the metadata JSON embedded in the JS bridge describing each exported component method.
function methodsMetadataJson(methods: Ref<WasmUiMethod[]>): string {
  let entries: string[] = [];
  for (const m of methods) {
    let params: string[] = [];
    for (const p of m.params) {
      params.push(
        `{"name":${JSON.stringify(p.name)},"kind":${JSON.stringify(p.kind)}}`,
      );
    }
    entries.push(
      `{"name":${JSON.stringify(m.name)},"witName":${JSON.stringify(m.witName)},"exportName":${JSON.stringify(m.exportName)},"postExportName":${JSON.stringify(m.postExportName)},"params":[${params.join(",")}],"returnKind":${JSON.stringify(m.returnKind)},"throwsString":${m.throwsString ? "true" : "false"}}`,
    );
  }
  return `[${entries.join(",")}]`;
}

// Builds the TypeScript declarations file for the compiled wasm UI bundle.
function dtsOf(
  ifaceName: string,
  methods: Ref<WasmUiMethod[]>,
  types: Ref<WasmUiTypeDecl[]>,
): string {
  let out: string[] = [
    "// Generated by `fishc build --wasm-ui`. Shared types and browser component API.",
    "",
  ];
  for (const t of types) {
    out.push(t.tsDecl);
    out.push("");
  }
  out.push(`export interface ${ifaceName}Api {`);
  for (const m of methods) {
    let params: string[] = [];
    for (const p of m.params) params.push(`${p.name}: ${p.tsType}`);
    out.push(`  ${m.name}(${params.join(", ")}): ${m.returnTsType};`);
  }
  out.push("}");
  out.push("");
  out.push("export interface RpcClient {");
  out.push("  call<TReq, TRes>(path: string, payload: TReq, init?: RequestInit): Promise<TRes>;");
  out.push("  get<TRes>(path: string, init?: RequestInit): Promise<TRes>;");
  out.push("}");
  out.push("");
  out.push("export interface MountOptions {");
  out.push("  module?: URL | Response | Promise<Response> | ArrayBuffer | Uint8Array | WebAssembly.Module;");
  out.push("  props?: unknown;");
  out.push("  env?: Record<string, string>;");
  out.push("  stdout?: (line: string) => void;");
  out.push("  stderr?: (line: string) => void;");
  out.push("  document?: Document;");
  out.push("  rpcBaseUrl?: string;");
  out.push("  onRender?: (html: string) => void;");
  out.push("  onError?: (error: Error) => void;");
  out.push("}");
  out.push("");
  out.push(`export interface MountedComponent {`);
  out.push(`  api: ${ifaceName}Api;`);
  out.push("  render(): string;");
  out.push("  setProps(props: unknown): string;");
  out.push("  dispatch(type: string, action: string, detail?: Record<string, unknown>): string;");
  out.push("  rpc: RpcClient;");
  out.push("  memory: WebAssembly.Memory;");
  out.push("  unmount(): void;");
  out.push("}");
  out.push("");
  out.push(`export function loadComponent(options?: MountOptions): Promise<{ api: ${ifaceName}Api; memory: WebAssembly.Memory; instance: WebAssembly.Instance }>;`);
  out.push("export function mount(container: Element, options?: MountOptions): Promise<MountedComponent>;");
  out.push("export function patchDom(container: Element, html: string, doc?: Document): void;");
  out.push("export function escapeHtml(text: string): string;");
  out.push("export function hydrateProps<T = unknown>(containerOrId?: Element | string | null, doc?: Document): T | undefined;");
  out.push("export function createRpcClient(baseUrl?: string, options?: { fetch?: typeof fetch; headers?: Record<string, string> }): RpcClient;");
  out.push("");
  return out.join("\n");
}

// Builds a minimal HTML host page that mounts the compiled Fish UI component.
export function htmlShellOf(title: string, jsFile: string): string {
  const safeTitle = title
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
  const safeImport = JSON.stringify(`./${jsFile}`).replaceAll("<", "\\u003c");
  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${safeTitle}</title>
</head>
<body>
  <div id="app"></div>
  <script type="module">
    import { mount } from ${safeImport};
    const root = document.getElementById("app");
    if (root) {
      await mount(root);
    }
  </script>
</body>
</html>
`;
}

// Generates the complete Fish UI WebAssembly bundle metadata, JS bridge, TypeScript declarations,
// HTML shell, and underlying component build inputs for `src`.
/** @throws {CompileError} */
export function wasmUiOf(
  src: string,
  specifier: string,
  pkg: string,
  name: string,
): WasmUiBundle {
  const component = componentOf(src, specifier, pkg, name);
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  const found = findExportedUi(program);
  if (found === undefined) {
    throw catalogued("E1104", "component.noExports", [], 0, 0);
  }
  const ui = found!;
  const pkgWit = witName(pkg) ?? pkg.toLowerCase();
  const ifaceWit = witName(ui.ifaceName) ?? ui.ifaceName.toLowerCase();

  let methods: WasmUiMethod[] = [];
  for (const m of ui.ifaceMembers) {
    if (m.kind !== "method" || typeof m.name !== "string" || m.returns === undefined)
      continue;
    const fnWit = witName(m.name) ?? m.name.toLowerCase();
    let params: WasmUiParam[] = [];
    for (const p of m.params) {
      if (p.pattern.kind !== "ident" || p.type === undefined) continue;
      const pk = paramKindOf(p.type!);
      params.push({
        name: p.pattern.name,
        witName: witName(p.pattern.name) ?? p.pattern.name.toLowerCase(),
        fishType: pk.fish,
        tsType: pk.ts,
        kind: pk.kind,
      });
    }
    const rk = returnKindOf(m.returns!);
    const throwsString = m.throws !== undefined;
    const exportName = `fish:${pkgWit}/${ifaceWit}#${fnWit}`;
    const needsPost = rk.kind === "string" || throwsString;
    const postExportName = needsPost ? `cabi_post_${exportName}` : "";
    methods.push({
      name: m.name,
      witName: fnWit,
      exportName,
      postExportName,
      params,
      returnFishType: rk.fish,
      returnTsType: rk.ts,
      returnKind: rk.kind,
      throwsString,
    });
  }

  const types = extractSharedTypes(program, ui.ifaceName);
  const wasmFile = `${name}.wasm`;
  const jsFile = `${name}.js`;
  const dtsFile = `${name}.d.ts`;
  const htmlFile = "index.html";

  const js = BRIDGE_TEMPLATE.replace("__FISH_WASM_FILE__", JSON.stringify(wasmFile))
    .replace("__WASI_CALLS__", JSON.stringify(WASI_CALLS))
    .replace("__FISH_METHODS__", methodsMetadataJson(methods));
  const dts = dtsOf(ui.ifaceName, methods, types);
  const html = htmlShellOf(ui.className, jsFile);

  return {
    name,
    pkg,
    ifaceName: ui.ifaceName,
    className: ui.className,
    wasmFile,
    jsFile,
    dtsFile,
    htmlFile,
    component,
    methods,
    types,
    js,
    dts,
    html,
  };
}

// Browser JS DOM bridge + reactive mount/render/event-dispatch runtime + WASI preview 1 & 2 shims
// + structural/keyed DOM patcher + shared props hydration & RPC client.
const BRIDGE_TEMPLATE = String.raw`// Generated by 'fishc build --wasm-ui'.
// Browser WebAssembly UI runtime, DOM patcher, event dispatcher, and typed RPC client.
const WASM_FILE = __FISH_WASM_FILE__;
const WASI_CALLS = __WASI_CALLS__;
const METHODS = __FISH_METHODS__;

const ESUCCESS = 0;
const EBADF = 8;
const EINVAL = 28;
const ENOSYS = 52;
const ESPIPE = 70;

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

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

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
  return text.replace(/&(#x[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|#39|apos);/g, (_m, ent) => {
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

// Parses HTML into a lightweight VNode list, sanitizing dangerous tags and attributes by default.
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
    // Opening tag: scan tag name and attributes carefully (respecting quoted values).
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

function lineBuffer(write) {
  const dec = new TextDecoder();
  let pending = "";
  return {
    push(bytes) {
      pending += dec.decode(bytes, { stream: true });
      let at;
      while ((at = pending.indexOf("\n")) >= 0) {
        write(pending.slice(0, at));
        pending = pending.slice(at + 1);
      }
    },
    flush() {
      pending += dec.decode();
      if (pending !== "") write(pending);
      pending = "";
    },
  };
}

function encodeCStringList(list) {
  return list.map((s) => {
    const bytes = textEncoder.encode(s);
    const out = new Uint8Array(bytes.length + 1);
    out.set(bytes);
    return out;
  });
}

function createWasiImports(options, getMemory) {
  const envEntries = encodeCStringList(
    Object.entries(options.env ?? {}).map(([k, v]) => k + "=" + v),
  );
  const argEntries = encodeCStringList([WASM_FILE]);
  const out = lineBuffer(options.stdout ?? ((line) => console.log(line)));
  const err = lineBuffer(options.stderr ?? ((line) => console.error(line)));
  const view = () => new DataView(getMemory().buffer);
  const bytes = () => new Uint8Array(getMemory().buffer);
  const now = (id) =>
    id === 0
      ? BigInt(Date.now()) * 1000000n
      : BigInt(Math.round((globalThis.performance?.now?.() ?? Date.now()) * 1e6));

  const table = (list) => ({
    sizes(countAt, sizeAt) {
      view().setUint32(countAt, list.length, true);
      view().setUint32(sizeAt, list.reduce((n, s) => n + s.length, 0), true);
      return ESUCCESS;
    },
    get(pointersAt, bufferAt) {
      for (const s of list) {
        view().setUint32(pointersAt, bufferAt, true);
        bytes().set(s, bufferAt);
        pointersAt += 4;
        bufferAt += s.length;
      }
      return ESUCCESS;
    },
  });

  const argv = table(argEntries);
  const environ = table(envEntries);
  const preview1Impl = {
    args_sizes_get: argv.sizes,
    args_get: argv.get,
    environ_sizes_get: environ.sizes,
    environ_get: environ.get,
    clock_res_get(_id, at) {
      view().setBigUint64(at, 1000n, true);
      return ESUCCESS;
    },
    clock_time_get(id, _precision, at) {
      if (id > 3) return EINVAL;
      view().setBigUint64(at, now(id), true);
      return ESUCCESS;
    },
    fd_fdstat_get(fd, at) {
      if (fd > 2) return EBADF;
      const v = view();
      v.setUint8(at, 2);
      v.setUint16(at + 2, 0, true);
      v.setBigUint64(at + 8, 0xffffffffn, true);
      v.setBigUint64(at + 16, 0n, true);
      return ESUCCESS;
    },
    fd_prestat_get: () => EBADF,
    fd_close: (fd) => (fd > 2 ? EBADF : ESUCCESS),
    fd_seek: (fd) => (fd > 2 ? EBADF : ESPIPE),
    fd_sync: (fd) => (fd > 2 ? EBADF : ESUCCESS),
    fd_write(fd, iovs, count, writtenAt) {
      if (fd !== 1 && fd !== 2) return EBADF;
      let written = 0;
      for (let i = 0; i < count; i++) {
        const base = view().getUint32(iovs + i * 8, true);
        const length = view().getUint32(iovs + i * 8 + 4, true);
        (fd === 1 ? out : err).push(bytes().slice(base, base + length));
        written += length;
      }
      view().setUint32(writtenAt, written, true);
      return ESUCCESS;
    },
    fd_read(_fd, _iovs, _count, readAt) {
      view().setUint32(readAt, 0, true);
      return ESUCCESS;
    },
    random_get(at, length) {
      for (let i = 0; i < length; i += 65536) {
        globalThis.crypto.getRandomValues(
          new Uint8Array(getMemory().buffer, at + i, Math.min(65536, length - i)),
        );
      }
      return ESUCCESS;
    },
    poll_oneoff(_subs, _events, _count, eventsAt) {
      view().setUint32(eventsAt, 0, true);
      return ESUCCESS;
    },
    proc_exit(code) {
      throw new Error("wasm component exited with code " + code);
    },
    sched_yield: () => ESUCCESS,
  };

  const preview1 = {};
  for (const name of WASI_CALLS) {
    preview1[name] = preview1Impl[name] ?? (() => ENOSYS);
  }

  // WASI preview 2 shims so unbundled wasm32-wasip2 core modules also run in the browser.
  const preview2Proxy = (ns) =>
    new Proxy(
      {},
      {
        get(_t, prop) {
          const fn = String(prop);
          if (ns.startsWith("wasi:clocks/monotonic-clock") && fn === "now") {
            return () => now(1);
          }
          if (ns.startsWith("wasi:clocks/wall-clock") && fn === "now") {
            return (retPtr) => {
              const ms = Date.now();
              const v = view();
              v.setBigUint64(retPtr, BigInt(Math.floor(ms / 1000)), true);
              v.setUint32(retPtr + 8, (ms % 1000) * 1000000, true);
            };
          }
          if (ns.startsWith("wasi:random/random") && fn === "get-random-u64") {
            return () => {
              const b = new BigUint64Array(1);
              globalThis.crypto.getRandomValues(b);
              return b[0];
            };
          }
          if (ns.startsWith("wasi:random/random") && fn === "get-random-bytes") {
            return (len, retPtr) => {
              const n = Number(len);
              const realloc = options._getRealloc?.();
              const ptr = realloc ? realloc(0, 0, 1, n) : 0;
              if (n > 0 && ptr !== 0) {
                for (let off = 0; off < n; off += 65536) {
                  globalThis.crypto.getRandomValues(
                    new Uint8Array(getMemory().buffer, ptr + off, Math.min(65536, n - off)),
                  );
                }
              }
              const v = view();
              v.setUint32(retPtr, ptr, true);
              v.setUint32(retPtr + 4, n, true);
            };
          }
          if (ns.startsWith("wasi:cli/environment") && fn === "get-environment") {
            return (retPtr) => {
              const v = view();
              v.setUint32(retPtr, 0, true);
              v.setUint32(retPtr + 4, 0, true);
            };
          }
          if (ns.startsWith("wasi:cli/environment") && fn === "get-arguments") {
            return (retPtr) => {
              const v = view();
              v.setUint32(retPtr, 0, true);
              v.setUint32(retPtr + 4, 0, true);
            };
          }
          if (ns.startsWith("wasi:cli/stdout") || ns.startsWith("wasi:cli/stderr")) {
            return () => (ns.includes("stderr") ? 2 : 1);
          }
          if (ns.startsWith("wasi:io/streams") && fn.includes("write")) {
            return (handle, ptr, len, retPtr) => {
              const slice = bytes().slice(ptr, ptr + len);
              (handle === 2 ? err : out).push(slice);
              if (retPtr !== undefined) {
                view().setUint8(retPtr, 0);
              }
            };
          }
          if (ns.startsWith("wasi:cli/exit") && fn === "exit") {
            return (status) => {
              throw new Error("wasm component exited with status " + status);
            };
          }
          return () => 0;
        },
      },
    );

  const importObject = new Proxy(
    { wasi_snapshot_preview1: preview1 },
    {
      get(target, prop) {
        if (prop in target) return target[prop];
        const key = String(prop);
        const mod = preview2Proxy(key);
        target[key] = mod;
        return mod;
      },
    },
  );
  return { importObject, flush: () => { out.flush(); err.flush(); } };
}

export async function loadComponent(options = {}) {
  let memory = null;
  let reallocFn = null;
  const { importObject, flush } = createWasiImports(
    { ...options, _getRealloc: () => reallocFn },
    () => memory,
  );
  const source = options.module ?? fetch(new URL(WASM_FILE, import.meta.url));
  let loaded;
  if (source instanceof WebAssembly.Module) {
    loaded = await WebAssembly.instantiate(source, importObject);
  } else if (source instanceof Promise || (typeof Response !== "undefined" && source instanceof Response)) {
    loaded = await WebAssembly.instantiateStreaming(source, importObject);
  } else if (source instanceof URL || typeof source === "string") {
    loaded = await WebAssembly.instantiateStreaming(fetch(source), importObject);
  } else {
    loaded = await WebAssembly.instantiate(source, importObject);
  }
  const instance = loaded instanceof WebAssembly.Instance ? loaded : loaded.instance;
  memory = instance.exports.memory;
  reallocFn = instance.exports.cabi_realloc;
  if (typeof instance.exports._initialize === "function") {
    instance.exports._initialize();
  }

  function allocString(str) {
    const encoded = textEncoder.encode(String(str));
    if (encoded.length === 0) return [0, 0];
    const ptr = reallocFn(0, 0, 1, encoded.length);
    if (ptr === 0) throw new Error("wasm component out of memory");
    new Uint8Array(memory.buffer, ptr, encoded.length).set(encoded);
    return [ptr, encoded.length];
  }

  function liftString(retPtr, postFn) {
    try {
      const v = new DataView(memory.buffer);
      const ptr = v.getUint32(retPtr, true);
      const len = v.getUint32(retPtr + 4, true);
      return textDecoder.decode(new Uint8Array(memory.buffer, ptr, len));
    } finally {
      if (typeof postFn === "function") postFn(retPtr);
    }
  }

  function liftResult(retPtr, returnKind, postFn) {
    try {
      const v = new DataView(memory.buffer);
      const tag = v.getUint8(retPtr);
      const payloadOff = (returnKind === "i64" || returnKind === "u64" || returnKind === "f64") ? 8 : 4;
      if (tag === 1) {
        const ptr = v.getUint32(retPtr + payloadOff, true);
        const len = v.getUint32(retPtr + payloadOff + 4, true);
        const msg = textDecoder.decode(new Uint8Array(memory.buffer, ptr, len));
        throw new Error(msg);
      }
      if (returnKind === "string") {
        const ptr = v.getUint32(retPtr + 4, true);
        const len = v.getUint32(retPtr + 8, true);
        return textDecoder.decode(new Uint8Array(memory.buffer, ptr, len));
      }
      if (returnKind === "void") return undefined;
      if (returnKind === "boolean") return v.getUint8(retPtr + 4) !== 0;
      if (returnKind === "i32") return v.getInt32(retPtr + 4, true);
      if (returnKind === "i64") return v.getBigInt64(retPtr + 8, true);
      if (returnKind === "f32") return v.getFloat32(retPtr + 4, true);
      if (returnKind === "f64") return v.getFloat64(retPtr + 8, true);
      return undefined;
    } finally {
      if (typeof postFn === "function") postFn(retPtr);
    }
  }

  const api = {};
  for (const m of METHODS) {
    const rawFn = instance.exports[m.exportName];
    const postFn = m.postExportName ? instance.exports[m.postExportName] : null;
    if (typeof rawFn !== "function") continue;
    api[m.name] = (...args) => {
      const lowered = [];
      for (let idx = 0; idx < m.params.length; idx++) {
        const p = m.params[idx];
        const val = args[idx];
        if (p.kind === "string") {
          const [ptr, len] = allocString(val ?? "");
          lowered.push(ptr, len);
        } else if (p.kind === "boolean") {
          lowered.push(val ? 1 : 0);
        } else if (p.kind === "i64") {
          lowered.push(typeof val === "bigint" ? val : BigInt(val ?? 0));
        } else {
          lowered.push(Number(val ?? 0));
        }
      }
      const res = rawFn(...lowered);
      flush();
      if (m.throwsString) {
        return liftResult(res, m.returnKind, postFn);
      }
      if (m.returnKind === "string") return liftString(res, postFn);
      if (m.returnKind === "boolean") return res !== 0;
      if (m.returnKind === "void") return undefined;
      return res;
    };
  }

  return { api, memory, instance };
}

export function hydrateProps(containerOrId, doc) {
  const targetDoc =
    doc ??
    (containerOrId && typeof containerOrId === "object" ? containerOrId.ownerDocument : null) ??
    globalThis.document;
  if (containerOrId && typeof containerOrId === "object" && typeof containerOrId.getAttribute === "function") {
    const raw = containerOrId.getAttribute("data-fish-props");
    if (raw) return JSON.parse(raw);
  }
  const id = typeof containerOrId === "string" ? containerOrId : "fish-props";
  if (targetDoc && typeof targetDoc.getElementById === "function") {
    const el = targetDoc.getElementById(id);
    if (el && el.textContent) return JSON.parse(el.textContent);
  }
  return undefined;
}

export function createRpcClient(baseUrl = "", options = {}) {
  const fetchImpl = options.fetch ?? globalThis.fetch;
  const baseHeaders = options.headers ?? {};
  async function request(method, path, payload, init = {}) {
    const url = baseUrl + path;
    const headers = {
      Accept: "application/json",
      ...baseHeaders,
      ...(init.headers ?? {}),
    };
    const reqInit = { ...init, method, headers };
    if (payload !== undefined) {
      headers["Content-Type"] = "application/json";
      reqInit.body = JSON.stringify(payload);
    }
    const resp = await fetchImpl(url, reqInit);
    const text = await resp.text();
    if (!resp.ok) {
      throw new Error("RPC " + method + " " + path + " failed (" + resp.status + "): " + text);
    }
    return text.length > 0 ? JSON.parse(text) : undefined;
  }
  return {
    call: (path, payload, init) => request("POST", path, payload, init),
    get: (path, init) => request("GET", path, undefined, init),
  };
}

function findActionTarget(target, container, attrName, fallbackAttr) {
  let cur = target;
  while (cur && cur !== container) {
    if (typeof cur.getAttribute === "function") {
      const val = cur.getAttribute(attrName) ?? (fallbackAttr ? cur.getAttribute(fallbackAttr) : null);
      if (val !== null && val !== "") {
        return { element: cur, spec: val };
      }
    }
    cur = cur.parentNode ?? null;
  }
  return null;
}

function parseActionSpec(spec) {
  const colon = spec.indexOf(":");
  if (colon === -1) return { action: spec, arg: "" };
  return { action: spec.slice(0, colon), arg: spec.slice(colon + 1) };
}

function collectFormValues(formEl) {
  const data = {};
  function walk(node) {
    if (!node || !node.childNodes) return;
    for (const child of node.childNodes) {
      if (child.nodeType === 1 && typeof child.getAttribute === "function") {
        const name = child.getAttribute("name");
        if (name) {
          const type = (child.getAttribute("type") ?? "").toLowerCase();
          data[name] = type === "checkbox" ? Boolean(child.checked) : String(child.value ?? child.getAttribute("value") ?? "");
        }
      }
      walk(child);
    }
  }
  walk(formEl);
  return data;
}

export async function mount(container, options = {}) {
  const { api, memory } = await loadComponent(options);
  const doc = options.document ?? container.ownerDocument ?? globalThis.document;
  const rpc = createRpcClient(options.rpcBaseUrl ?? "", {
    fetch: options.fetch,
    headers: options.headers,
  });

  function applyHtml(html) {
    if (typeof html !== "string") return "";
    patchDom(container, html, doc);
    if (typeof options.onRender === "function") options.onRender(html);
    return html;
  }

  function render() {
    if (typeof api.render === "function") {
      return applyHtml(api.render());
    }
    return "";
  }

  function setProps(props) {
    const json = typeof props === "string" ? props : JSON.stringify(props);
    if (typeof api.mount === "function") return applyHtml(api.mount(json));
    if (typeof api.load === "function") return applyHtml(api.load(json));
    return render();
  }

  function dispatch(type, action, detail = {}) {
    const arg = detail.id ?? detail.arg ?? "";
    const value = detail.value ?? "";
    const payload = detail.payload ?? "";
    let html;
    if (typeof api.dispatch === "function") {
      html = api.dispatch(
        JSON.stringify({
          type,
          action,
          id: String(arg),
          value: String(value),
          checked: Boolean(detail.checked),
          payload: String(payload),
          form: detail.form ?? {},
        }),
      );
    } else if (typeof api.onEvent === "function") {
      html = api.onEvent(
        JSON.stringify({
          type,
          action,
          id: String(arg),
          value: String(value),
          checked: Boolean(detail.checked),
          payload: String(payload),
          form: detail.form ?? {},
        }),
      );
    } else if (typeof api.handle === "function") {
      html = api.handle(action, String(payload || value || arg));
    } else if (Object.hasOwn(api, action) && typeof api[action] === "function") {
      const meta = METHODS.find((m) => m.name === action);
      const count = meta ? meta.params.length : 1;
      if (count === 0) html = api[action]();
      else if (count === 1) html = api[action](arg !== "" ? arg : value !== "" ? value : payload);
      else html = api[action](arg, value !== "" ? value : payload);
    } else if (type === "click" && typeof api.click === "function") {
      html = api.click(String(arg || action));
    } else if (type === "input" && typeof api.input === "function") {
      html = api.input(String(value));
    }
    return applyHtml(html);
  }

  const eventTypes = ["click", "input", "change", "submit", "keydown"];
  const listeners = new Map();
  for (const eventType of eventTypes) {
    const handler = (event) => {
      try {
        const attrName = "data-on-" + eventType;
        const fallback = eventType === "click" ? "data-action" : null;
        const found = findActionTarget(event.target, container, attrName, fallback);
        if (!found) return;
        if (eventType === "submit" && typeof event.preventDefault === "function") {
          event.preventDefault();
        }
        const { action, arg } = parseActionSpec(found.spec);
        const id = arg !== "" ? arg : (found.element.getAttribute("data-id") ?? "");
        const payload = found.element.getAttribute("data-payload") ?? "";
        const value =
          event.target && "value" in event.target
            ? event.target.value
            : (found.element.value ?? found.element.getAttribute("value") ?? "");
        const checked = Boolean(event.target && event.target.checked);
        const form = eventType === "submit" ? collectFormValues(found.element) : {};
        dispatch(eventType, action, { id, arg, value, checked, payload, form });
      } catch (e) {
        if (typeof options.onError === "function") options.onError(e);
        else throw e;
      }
    };
    listeners.set(eventType, handler);
    if (typeof container.addEventListener === "function") {
      container.addEventListener(eventType, handler);
    }
  }

  // Initial mount / hydration / render.
  const initialProps = options.props !== undefined ? options.props : hydrateProps(container, doc);
  if (initialProps !== undefined) {
    setProps(initialProps);
  } else if (typeof api.render === "function") {
    render();
  } else if (typeof api.mount === "function") {
    applyHtml(api.mount("{}"));
  } else if (typeof api.load === "function") {
    applyHtml(api.load("{}"));
  }

  return {
    api,
    render,
    setProps,
    dispatch,
    rpc,
    memory,
    unmount() {
      for (const [eventType, handler] of listeners.entries()) {
        if (typeof container.removeEventListener === "function") {
          container.removeEventListener(eventType, handler);
        }
      }
      listeners.clear();
    },
  };
}
`;
