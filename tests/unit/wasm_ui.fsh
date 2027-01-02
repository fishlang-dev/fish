// End-to-end tests for `fishc build --wasm-ui`: CLI flag registration, bundle and TypeScript
// declaration generation, refusal diagnostics, compiling a multi-file Fish JSX component sharing
// types with server code into `.wasm` + JS DOM bridge, and executing it in Node with a minimal
// mock DOM to verify initial render, event handling, reactive state updates, in-place DOM
// patching, XSS-safe text escaping, RPC client, props hydration, and unmount cleanup.
import { spawnSync, which } from "std:child_process";
import { existsSync, readFileSync, statSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { commandNamed, flagsOf, usageOf } from "../../src/commands.fsh";
import { buildWasmUi } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { resolveTarget } from "../../src/target.fsh";
import { htmlShellOf, wasmUiOf, type WasmUiBundle } from "../../src/wasm_ui.fsh";
import { removed, same, scratch } from "./support.fsh";

const SHARED_TYPES = `export type Todo = {
  id: i64;
  title: string;
  done: boolean;
};

export type UiEvent = {
  type: string;
  action: string;
  id: string;
  value: string;
  checked: boolean;
  payload: string;
  form: Record<string, string>;
};
`;

const TODO_APP = `import { type Todo, type UiEvent } from "./shared.fsh";

export type AppProps = {
  heading: string;
  todos: Todo[];
};

type AppState = {
  heading: string;
  todos: Todo[];
  filter: string;
  nextId: i64;
};

interface TodoUi {
  mount(propsJson: string): string throws string;
  dispatch(eventJson: string): string throws string;
  render(): string;
  countOrFail(fail: boolean): i64 throws string;
}

const state = new Lock<AppState>({
  heading: "Tasks",
  todos: [],
  filter: "",
  nextId: 100,
});

function renderView(s: Ref<AppState>): string {
  let remaining: i64 = 0;
  for (const t of s.todos) {
    if (!t.done) remaining = remaining + 1;
  }
  const q = s.filter.toLowerCase();
  let items: Html[] = [];
  for (const t of s.todos) {
    if (q !== "" && !t.title.toLowerCase().includes(q)) continue;
    const key = \`todo-\${t.id}\`;
    const toggleAction = \`toggle:\${t.id}\`;
    const doneAttr = t.done ? "true" : "false";
    items.push(
      <li data-key={key} data-done={doneAttr}>
        <button data-on-click={toggleAction}>{t.title}</button>
      </li>,
    );
  }
  const shown = items.length;
  return (
    <section data-key="root">
      <h1 data-key="heading">{s.heading}</h1>
      <p data-key="summary">{\`\${remaining} left (\${shown} shown)\`}</p>
      <input data-key="filter" name="filter" value={s.filter} data-on-input="filter" />
      <form data-key="add-form" data-on-submit="add">
        <input name="title" value="" />
        <button type="submit">Add</button>
      </form>
      <ul data-key="list">{items}</ul>
    </section>
  ).toString();
}

@component.export class TodoApp implements TodoUi {
  mount(propsJson: string): string throws string {
    let parsed: AppProps = { heading: "", todos: [] };
    try {
      parsed = JSON.parse<AppProps>(propsJson);
    } catch (e) {
      throw \`bad props: \${e.message}\`;
    }
    return state.update((s) => {
      s.heading = parsed.heading;
      s.todos = parsed.todos;
      s.filter = "";
      return renderView(s);
    });
  }

  dispatch(eventJson: string): string throws string {
    let ev: UiEvent = {
      type: "",
      action: "",
      id: "",
      value: "",
      checked: false,
      payload: "",
      form: {},
    };
    try {
      ev = JSON.parse<UiEvent>(eventJson);
    } catch (e) {
      throw \`bad event: \${e.message}\`;
    }
    return state.update((s) => {
      if (ev.action === "toggle") {
        for (let i: usize = 0; i < s.todos.length; i++) {
          if (\`\${s.todos[i]!.id}\` === ev.id) {
            s.todos[i]!.done = !s.todos[i]!.done;
          }
        }
      } else if (ev.action === "filter") {
        s.filter = ev.value;
      } else if (ev.action === "add") {
        const title = ev.form["title"] ?? "";
        if (title !== "") {
          const id = s.nextId;
          s.nextId = s.nextId + 1;
          s.todos.push({ id, title, done: false });
        }
      }
      return renderView(s);
    });
  }

  render(): string {
    return state.update((s) => renderView(s));
  }

  countOrFail(fail: boolean): i64 throws string {
    if (fail) throw "count failed on i64 result";
    return state.update((s) => s.todos.length as i64);
  }
}
`;

function sampleBundle(): WasmUiBundle {
  try {
    return wasmUiOf(TODO_APP, "./todo_app.fsh", "todo-ui", "todo_app");
  } catch (e) {
    assert(false, `wasmUiOf failed: ${e.message}`);
    unreachable();
  }
}

function wasmReady(): boolean {
  if (which("node") === null) return false;
  try {
    const _t = resolveTarget("wasm32-wasip1", undefined);
    return true;
  } catch (_e) {
    return false;
  }
}

test("build command registers --wasm-ui flag and usage", () => {
  const buildCmd = commandNamed("build");
  assert(buildCmd !== undefined, "build command exists");
  assert(
    flagsOf("build").includes("--wasm-ui"),
    "--wasm-ui is registered in build flags",
  );
  assert(
    usageOf("build").includes(
      "fishc build --wasm-ui <file.fsh> [-o <dir>] [--release[=size]] [-g] [--sysroot <dir>]",
    ),
    "build usage documents --wasm-ui",
  );
});

test("wasmUiOf extracts component metadata, shared types, JS bridge, .d.ts, and HTML shell", () => {
  const made = sampleBundle();
  same(made.name, "todo_app", "bundle name");
  same(made.className, "TodoApp", "component class");
  same(made.ifaceName, "TodoUi", "component interface");
  same(made.wasmFile, "todo_app.wasm", "wasm filename");
  same(made.jsFile, "todo_app.js", "js filename");
  same(made.dtsFile, "todo_app.d.ts", "dts filename");
  same(made.htmlFile, "index.html", "html filename");
  same(`${made.methods.length}`, "4", "four exported methods");

  same(made.methods[0]!.name, "mount", "first method");
  same(
    made.methods[0]!.exportName,
    "fish:todo-ui/todo-ui#mount",
    "mount export name",
  );
  assert(made.methods[0]!.throwsString, "mount throws string");
  same(made.methods[1]!.name, "dispatch", "second method");
  assert(made.methods[1]!.throwsString, "dispatch throws string");
  same(made.methods[2]!.name, "render", "third method");
  assert(!made.methods[2]!.throwsString, "render does not throw");

  assert(
    made.dts.includes("export type AppProps = { heading: string; todos: (Todo)[] };"),
    `missing AppProps in .d.ts:\n${made.dts}`,
  );
  assert(
    made.dts.includes("export interface TodoUiApi {"),
    `missing TodoUiApi in .d.ts:\n${made.dts}`,
  );
  assert(
    made.dts.includes("export function mount("),
    `missing mount declaration in .d.ts:\n${made.dts}`,
  );
  assert(
    made.js.includes('export async function mount(container, options = {})'),
    "JS bridge exports mount",
  );
  assert(
    made.js.includes('export function patchDom(container, html, doc)'),
    "JS bridge exports patchDom",
  );
  assert(
    made.js.includes('export function escapeHtml(text)'),
    "JS bridge exports escapeHtml",
  );
  assert(
    made.js.includes('export function createRpcClient(baseUrl = "", options = {})'),
    "JS bridge exports createRpcClient",
  );

  const safeHtml = htmlShellOf('Fish <UI> & "App"', "a</script>.js");
  assert(
    safeHtml.includes("<title>Fish &lt;UI&gt; &amp; &quot;App&quot;</title>"),
    `title not escaped:\n${safeHtml}`,
  );
  assert(
    safeHtml.includes("\\u003c/script>.js"),
    `script import path not escaped:\n${safeHtml}`,
  );
});

test("wasmUiOf refuses a file with no @component.export class", () => {
  let msg = "";
  try {
    const _b = wasmUiOf("export function hi(): string { return 'hi'; }\n", "./hi.fsh", "hi", "hi");
  } catch (e) {
    msg = e.message;
  }
  assert(msg !== "", "expected refusal for file without @component.export");
});

test(
  "buildWasmUi compiles a Fish JSX component to .wasm + JS bridge and runs end-to-end in Node with a mock DOM",
  () => {
    if (!wasmReady()) return;
    const dir = scratch("fish-wasm-ui-");
    try {
      writeFileSync(
        join(dir, "fish.toml"),
        '[package]\nname = "todo-ui"\nversion = "0.1.0"\n',
      );
      writeFileSync(join(dir, "shared.fsh"), SHARED_TYPES);
      writeFileSync(join(dir, "todo_app.fsh"), TODO_APP);
      const outDir = join(dir, "dist");

      const code = buildWasmUi(
        cachedSession(),
        join(dir, "todo_app.fsh"),
        outDir,
        true,
        true,
        false,
        undefined,
      );
      same(`${code}`, "0", "buildWasmUi exit code");
      assert(existsSync(join(outDir, "todo_app.wasm")), "todo_app.wasm exists");
      assert(existsSync(join(outDir, "todo_app.js")), "todo_app.js exists");
      assert(existsSync(join(outDir, "todo_app.d.ts")), "todo_app.d.ts exists");
      assert(existsSync(join(outDir, "index.html")), "index.html exists");
      assert(
        statSync(join(outDir, "todo_app.wasm")).size > 1024,
        "todo_app.wasm is non-trivial",
      );

      const harness = `
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const outDir = process.argv[2];
const mod = await import(pathToFileURL(path.join(outDir, "todo_app.js")).href);
const wasmBytes = fs.readFileSync(path.join(outDir, "todo_app.wasm"));

// Minimal mock DOM implementing the standard DOM API used by patchDom and event delegation.
class MockText {
  constructor(text, ownerDocument) {
    this.nodeType = 3;
    this.nodeValue = String(text);
    this.parentNode = null;
    this.ownerDocument = ownerDocument;
  }
  get textContent() { return this.nodeValue; }
  set textContent(v) { this.nodeValue = String(v); }
}

class MockElement {
  constructor(tagName, ownerDocument) {
    this.nodeType = 1;
    this.tagName = tagName.toUpperCase();
    this.ownerDocument = ownerDocument;
    this.parentNode = null;
    this.childNodes = [];
    this._attrs = new Map();
    this._listeners = new Map();
    this.value = "";
    this.checked = false;
  }
  get attributes() {
    return Array.from(this._attrs.entries()).map(([name, value]) => ({ name, value }));
  }
  getAttribute(name) {
    return this._attrs.has(name) ? this._attrs.get(name) : null;
  }
  setAttribute(name, value) {
    this._attrs.set(name, String(value));
  }
  removeAttribute(name) {
    this._attrs.delete(name);
  }
  appendChild(child) {
    if (child.parentNode) child.parentNode.removeChild(child);
    child.parentNode = this;
    this.childNodes.push(child);
    return child;
  }
  insertBefore(child, refNode) {
    if (child.parentNode) child.parentNode.removeChild(child);
    child.parentNode = this;
    if (!refNode) {
      this.childNodes.push(child);
      return child;
    }
    const idx = this.childNodes.indexOf(refNode);
    if (idx === -1) this.childNodes.push(child);
    else this.childNodes.splice(idx, 0, child);
    return child;
  }
  removeChild(child) {
    const idx = this.childNodes.indexOf(child);
    if (idx !== -1) this.childNodes.splice(idx, 1);
    child.parentNode = null;
    return child;
  }
  addEventListener(type, fn) {
    if (!this._listeners.has(type)) this._listeners.set(type, new Set());
    this._listeners.get(type).add(fn);
  }
  removeEventListener(type, fn) {
    this._listeners.get(type)?.delete(fn);
  }
  dispatchEvent(event) {
    event.target = event.target ?? this;
    let cur = this;
    while (cur) {
      const fns = cur._listeners?.get(event.type);
      if (fns) {
        for (const fn of Array.from(fns)) fn(event);
      }
      cur = cur.parentNode;
    }
  }
  get textContent() {
    return this.childNodes.map((c) => c.textContent).join("");
  }
  queryByKey(key) {
    if (this.getAttribute("data-key") === key) return this;
    for (const c of this.childNodes) {
      if (c.nodeType === 1) {
        const hit = c.queryByKey(key);
        if (hit) return hit;
      }
    }
    return null;
  }
  queryAllTags(tag) {
    const out = [];
    if (this.tagName === tag.toUpperCase()) out.push(this);
    for (const c of this.childNodes) {
      if (c.nodeType === 1) out.push(...c.queryAllTags(tag));
    }
    return out;
  }
}

class MockDocument {
  constructor() {
    this._byId = new Map();
  }
  createElement(tag) { return new MockElement(tag, this); }
  createTextNode(text) { return new MockText(text, this); }
  getElementById(id) { return this._byId.get(id) ?? null; }
}

const doc = new MockDocument();
const container = doc.createElement("div");

const initialProps = {
  heading: "My <Board>",
  todos: [
    { id: 1, title: 'Buy <script>alert("x")</script> & "milk"', done: false },
    { id: 2, title: "Write tests", done: false },
  ],
};

// 1. Mount with shared server/client JSON props.
const app = await mod.mount(container, {
  module: wasmBytes,
  props: initialProps,
  document: doc,
});

// Verify initial render & XSS-safe escaping.
assert.equal(container.queryByKey("heading").textContent, "My <Board>");
assert.equal(container.queryByKey("summary").textContent, "2 left (2 shown)");
assert.equal(container.queryAllTags("script").length, 0, "no script elements created");
const todo1Before = container.queryByKey("todo-1");
const listBefore = container.queryByKey("list");
assert.equal(todo1Before.textContent, 'Buy <script>alert("x")</script> & "milk"');
assert.equal(todo1Before.getAttribute("data-done"), "false");

// 2. Click toggle button -> reactive state update + in-place DOM patching (same DOM node identity!).
const toggleBtn = todo1Before.childNodes[0];
toggleBtn.dispatchEvent({ type: "click" });
assert.equal(container.queryByKey("summary").textContent, "1 left (2 shown)");
const todo1After = container.queryByKey("todo-1");
assert.equal(todo1After.getAttribute("data-done"), "true");
assert.equal(todo1After, todo1Before, "keyed <li> preserved in place across re-render");
assert.equal(container.queryByKey("list"), listBefore, "keyed <ul> preserved in place");

// 3. Input event -> live filtering.
const filterInput = container.queryByKey("filter");
filterInput.value = "Write";
filterInput.dispatchEvent({ type: "input" });
assert.equal(container.queryByKey("summary").textContent, "1 left (1 shown)");
assert.equal(container.queryByKey("todo-1"), null);
assert.notEqual(container.queryByKey("todo-2"), null);

// Clear filter -> both todos visible again.
filterInput.value = "";
filterInput.dispatchEvent({ type: "input" });
assert.equal(container.queryByKey("summary").textContent, "1 left (2 shown)");

// 4. Form submit event -> add new todo with HTML-special chars.
const addForm = container.queryByKey("add-form");
const titleInput = addForm.childNodes[0];
titleInput.value = "Ship <wasm> & 'ui'";
let prevented = false;
addForm.dispatchEvent({ type: "submit", preventDefault() { prevented = true; } });
assert.equal(prevented, true, "submit calls preventDefault");
assert.equal(container.queryByKey("summary").textContent, "2 left (3 shown)");
const added = container.queryByKey("todo-100");
assert.notEqual(added, null);
assert.equal(added.textContent, "Ship <wasm> & 'ui'");
assert.equal(container.queryAllTags("script").length, 0);

// 5. Malformed props throws clean error without corrupting wasm state.
let badErr = "";
try {
  app.api.mount("{not valid json");
} catch (e) {
  badErr = e.message;
}
assert.ok(badErr.includes("bad props:"), "expected bad props error, got: " + badErr);
assert.ok(app.render().includes("2 left (3 shown)"), "component still healthy after error");

// 6. escapeHtml, hydrateProps, and createRpcClient helpers.
assert.equal(mod.escapeHtml('<a & "b">'), "&lt;a &amp; &quot;b&quot;&gt;");
const propsScript = doc.createElement("script");
propsScript.appendChild(doc.createTextNode(JSON.stringify({ heading: "SSR", todos: [] })));
doc._byId.set("fish-props", propsScript);
assert.deepEqual(mod.hydrateProps("fish-props", doc), { heading: "SSR", todos: [] });

let seenReq = null;
const rpc = mod.createRpcClient("https://api.example.test", {
  fetch: async (url, init) => {
    seenReq = { url, method: init.method, body: JSON.parse(init.body) };
    return { ok: true, status: 200, text: async () => JSON.stringify({ saved: true }) };
  },
});
const rpcRes = await rpc.call("/todos", { title: "Demo" });
assert.deepEqual(rpcRes, { saved: true });
assert.deepEqual(seenReq, {
  url: "https://api.example.test/todos",
  method: "POST",
  body: { title: "Demo" },
});

// 7. Regression: throwing from an i64-returning component method lifts the real error string.
assert.equal(app.api.countOrFail(false), 3n);
let i64Err = "";
try {
  app.api.countOrFail(true);
} catch (e) {
  i64Err = e.message;
}
assert.equal(i64Err, "count failed on i64 result");

// 8. Regression: patchDom strips dangerous tags/attrs, javascript: URLs, and survives out-of-range entities.
const secBox = doc.createElement("div");
mod.patchDom(
  secBox,
  '<div data-key="sec">' +
    '<img src="https://example.test/a.png" onerror="alert(1)" />' +
    '<a href="  java\tscript:alert(2)" data-ok="yes">bad link</a>' +
    '<a href="https://example.test">good link</a>' +
    '<iframe src="https://evil.test">nope</iframe>' +
    '<script>evil()</script   >' +
    '<span>bad entity: &#x99999999;</span>' +
  '</div>',
  doc,
);
const secRoot = secBox.queryByKey("sec");
assert.equal(secBox.queryAllTags("iframe").length, 0, "iframe stripped");
assert.equal(secBox.queryAllTags("script").length, 0, "script with trailing whitespace stripped");
const imgs = secBox.queryAllTags("img");
assert.equal(imgs.length, 1);
assert.equal(imgs[0].getAttribute("onerror"), null, "onerror stripped");
assert.equal(imgs[0].getAttribute("src"), "https://example.test/a.png");
const links = secBox.queryAllTags("a");
assert.equal(links.length, 2);
assert.equal(links[0].getAttribute("href"), null, "javascript: href stripped");
assert.equal(links[0].getAttribute("data-ok"), "yes");
assert.equal(links[1].getAttribute("href"), "https://example.test");
const spans = secBox.queryAllTags("span");
assert.equal(spans[0].textContent, "bad entity: &#x99999999;");

// 9. Regression: duplicate data-key siblings do not drop nodes across patches.
const dupBox = doc.createElement("div");
mod.patchDom(dupBox, '<li data-key="dup">first</li><li data-key="dup">second</li>', doc);
assert.equal(dupBox.childNodes.length, 2);
assert.equal(dupBox.childNodes[0].textContent, "first");
assert.equal(dupBox.childNodes[1].textContent, "second");
mod.patchDom(dupBox, '<li data-key="dup">first-2</li><li data-key="dup">second-2</li>', doc);
assert.equal(dupBox.childNodes.length, 2, "duplicate keyed siblings preserved");
assert.equal(dupBox.childNodes[0].textContent, "first-2");
assert.equal(dupBox.childNodes[1].textContent, "second-2");

// 10. unmount removes delegated event listeners.
app.unmount();
const btnAfter = container.queryByKey("todo-1").childNodes[0];
btnAfter.dispatchEvent({ type: "click" });
assert.equal(container.queryByKey("todo-1").getAttribute("data-done"), "true", "unmounted listener does not fire");

console.log("WASM_UI_E2E_OK");
`;
      const harnessPath = join(dir, "verify.mjs");
      writeFileSync(harnessPath, harness);
      const res = spawnSync("node", [harnessPath, outDir], { cwd: dir });
      const stdout = new TextDecoder().decode(res.stdout).trim();
      const stderr = new TextDecoder().decode(res.stderr).trim();
      same(
        `${res.status ?? -1} ${stderr}`,
        "0 ",
        `node harness failed (stdout: ${stdout})`,
      );
      assert(
        stdout.includes("WASM_UI_E2E_OK"),
        `expected WASM_UI_E2E_OK, got: ${stdout}`,
      );
    } catch (e) {
      assert(false, e.message);
    } finally {
      removed(dir);
    }
  },
  { timeout: 300_000 },
);
