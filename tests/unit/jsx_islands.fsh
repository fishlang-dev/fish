// Unit and end-to-end tests for `@client` interactive JSX islands (`fishc build --islands`):
// CLI flag registration, `@client` discovery, JSON-serializable props validation with E1127
// diagnostics, XSS-safe `<fish-island>` SSR marker and `<script>` escaping, server-side macro
// expansion, compiling `@client` Counter and TodoList islands via `src/jsgen.fsh`, and executing
// the emitted browser ESM hydration runtime in Node with a mock DOM.
import { spawnSync, which } from "std:child_process";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { commandNamed, flagsOf, usageOf } from "../../src/commands.fsh";
import { CompileError } from "../../src/diag.fsh";
import {
  discoverIslands,
  isSafeScriptUrl,
  islandScriptTag,
  islandsBundleOf,
  islandsHtmlShell,
  renderIslandMarker,
  safeIslandJson,
} from "../../src/islands.fsh";
import { buildIslands, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

const ISLANDS_APP = `export type TodoItem = {
  id: i64;
  title: string;
  done: boolean;
};

export type TodoListProps = {
  heading: string;
  items: TodoItem[];
};

@client
export function Counter(props: { initial: i64; label: string }): Html {
  const [count, setCount] = useState<i64>(props.initial);
  const ev = useIslandEvent();
  if (ev.action === "inc") {
    setCount(count + 1);
  } else if (ev.action === "dec") {
    setCount(count - 1);
  }
  return (
    <div data-key="counter-root" class="counter">
      <span data-key="label">{props.label}</span>
      <span data-key="value">{count}</span>
      <button data-key="dec" data-on-click="dec">-</button>
      <button data-key="inc" data-on-click="inc">+</button>
    </div>
  );
}

@client
export function TodoList(props: TodoListProps): Html {
  const [items, setItems] = useState<TodoItem[]>(props.items);
  const [filter, setFilter] = useState<string>("");
  const [nextId, setNextId] = useState<i64>(100);
  const ev = useIslandEvent();

  if (ev.action === "toggle") {
    let updated: TodoItem[] = [];
    for (const item of items) {
      if (\`\${item.id}\` === ev.id) {
        updated.push({ id: item.id, title: item.title, done: !item.done });
      } else {
        updated.push({ id: item.id, title: item.title, done: item.done });
      }
    }
    setItems(updated);
  } else if (ev.action === "filter") {
    setFilter(ev.value);
  } else if (ev.action === "add") {
    const title = ev.form["title"] ?? "";
    if (title !== "") {
      let updated: TodoItem[] = [];
      for (const item of items) {
        updated.push({ id: item.id, title: item.title, done: item.done });
      }
      updated.push({ id: nextId, title, done: false });
      setNextId(nextId + 1);
      setItems(updated);
    }
  }

  let remaining: i64 = 0;
  for (const item of items) {
    if (!item.done) remaining = remaining + 1;
  }
  const q = filter.toLowerCase();
  let rows: Html[] = [];
  for (const item of items) {
    if (q !== "" && !item.title.toLowerCase().includes(q)) continue;
    const key = \`todo-\${item.id}\`;
    const toggleAction = \`toggle:\${item.id}\`;
    const doneAttr = item.done ? "true" : "false";
    rows.push(
      <li data-key={key} data-done={doneAttr}>
        <button data-on-click={toggleAction}>{item.title}</button>
      </li>,
    );
  }
  const shown = rows.length;
  return (
    <section data-key="todo-root">
      <h2 data-key="heading">{props.heading}</h2>
      <p data-key="summary">{\`\${remaining} left (\${shown} shown)\`}</p>
      <input data-key="filter" name="filter" value={filter} data-on-input="filter" />
      <form data-key="add-form" data-on-submit="add">
        <input name="title" value="" />
        <button type="submit">Add</button>
      </form>
      <ul data-key="list">{rows}</ul>
    </section>
  );
}

export function Page(): Html {
  return (
    <html>
      <body>
        <Counter initial={10} label="Clicks" />
        <TodoList
          heading="Tasks"
          items={[{ id: 1, title: "Write islands", done: false }]}
        />
      </body>
    </html>
  );
}
`;

function expectE1127(src: string, label: string): string {
  try {
    const _found = discoverIslands(src);
    assert(false, `expected E1127 for ${label}`);
    return "";
  } catch (e) {
    if (e instanceof CompileError) {
      same(e.code, "E1127", `error code for ${label}`);
      return e.message;
    }
    assert(false, `expected CompileError for ${label}, got: ${e.message}`);
    return "";
  }
}

test("build command registers --islands flag and usage", () => {
  const buildCmd = commandNamed("build");
  assert(buildCmd !== undefined, "build command exists");
  assert(
    flagsOf("build").includes("--islands"),
    "--islands is registered in build flags",
  );
  assert(
    usageOf("build").includes(
      "fishc build --islands <file.fsh> [-o <dir>] [--release]",
    ),
    "build usage documents --islands",
  );
});

test("discoverIslands finds @client components and accepts JSON-serializable props", () => {
  const src = `
type Tag = "a" | "b";
interface CardData {
  id: i64;
  title: string;
  active: boolean;
  tags: Tag[];
  pair: [string, i64];
  meta: Record<string, string | null>;
}

@client
export function Card(props: CardData): Html {
  return <div>{props.title}</div>;
}

@client
export function Clock(): Html {
  return <span>now</span>;
}

export function Helper(): Html {
  return <p>server only</p>;
}
`;
  try {
    const found = discoverIslands(src);
    same(`${found.length}`, "2", "two @client islands discovered");
    same(found[0]!.name, "Card", "first island");
    assert(found[0]!.hasProps, "Card takes props");
    same(found[1]!.name, "Clock", "second island");
    assert(!found[1]!.hasProps, "Clock takes no props");
  } catch (e) {
    assert(false, `discoverIslands failed: ${e.message}`);
  }
});

test("discoverIslands rejects non-serializable props and invalid @client usages with E1127", () => {
  const fnMsg = expectE1127(
    `@client export function Bad(props: { onClick: () => void }): Html { return <div />; }`,
    "closure prop",
  );
  assert(
    fnMsg.includes("onClick") && fnMsg.includes("function"),
    `unexpected closure message: ${fnMsg}`,
  );

  const nestedFnMsg = expectE1127(
    `type Handlers = { submit: (x: string) => void };
     @client export function Bad(props: { h: Handlers }): Html { return <div />; }`,
    "nested closure in alias",
  );
  assert(
    nestedFnMsg.includes("h.submit"),
    `unexpected nested closure message: ${nestedFnMsg}`,
  );

  const sockMsg = expectE1127(
    `@client export function Bad(props: { conn: TcpStream }): Html { return <div />; }`,
    "TcpStream socket prop",
  );
  assert(
    sockMsg.includes("TcpStream"),
    `unexpected socket message: ${sockMsg}`,
  );

  const fileMsg = expectE1127(
    `@client export function Bad(props: { handle: FileHandle }): Html { return <div />; }`,
    "FileHandle prop",
  );
  assert(
    fileMsg.includes("FileHandle"),
    `unexpected file handle message: ${fileMsg}`,
  );

  const promiseMsg = expectE1127(
    `@client export function Bad(props: { pending: Promise<string> }): Html { return <div />; }`,
    "Promise prop",
  );
  assert(
    promiseMsg.includes("Promise"),
    `unexpected Promise message: ${promiseMsg}`,
  );

  const ifaceMethodMsg = expectE1127(
    `interface Service { run(): void; }
     @client export function Bad(props: Service): Html { return <div />; }`,
    "interface with method",
  );
  assert(
    ifaceMethodMsg.includes("Service"),
    `unexpected interface method message: ${ifaceMethodMsg}`,
  );

  const classMsg = expectE1127(
    `class Widget { x: i64 = 0; }
     @client export function Bad(props: { w: Widget }): Html { return <div />; }`,
    "class prop",
  );
  assert(
    classMsg.includes("class Widget"),
    `unexpected class message: ${classMsg}`,
  );

  const mutMsg = expectE1127(
    `@client export function Bad(props: Mut<{ n: i64 }>): Html { return <div />; }`,
    "Mut props",
  );
  assert(mutMsg.includes("Mut"), `unexpected Mut message: ${mutMsg}`);

  expectE1127(
    `@client export async function Bad(): Promise<Html> { return <div />; }`,
    "async component",
  );
  expectE1127(
    `@client export function Bad<T>(props: { v: T }): Html { return <div />; }`,
    "generic component",
  );
  expectE1127(
    `@client export function Bad(a: i64, b: i64): Html { return <div />; }`,
    "multiple params",
  );
  expectE1127(
    `@client export function Bad(...args: string[]): Html { return <div />; }`,
    "rest param",
  );
  expectE1127(
    `@client export function Bad(props): Html { return <div />; }`,
    "untyped props",
  );
  expectE1127(
    `@client("hydrate") export function Bad(): Html { return <div />; }`,
    "decorator args",
  );
});

test("SSR marker, script-safe JSON escaping, and script tag helpers prevent XSS injection", () => {
  const payload = JSON.stringify({
    title: '</script><img src=x onerror="alert(1)"> & <!-- comment -->',
    n: 42,
  });
  const safeJson = safeIslandJson(payload);
  assert(!safeJson.includes("<"), `safeIslandJson leaked <: ${safeJson}`);
  assert(!safeJson.includes(">"), `safeIslandJson leaked >: ${safeJson}`);
  assert(!safeJson.includes("&"), `safeIslandJson leaked &: ${safeJson}`);
  assert(
    !safeJson.toLowerCase().includes("</script"),
    `safeIslandJson leaked </script: ${safeJson}`,
  );

  const marker = renderIslandMarker("Counter", payload, "<span>42</span>");
  assert(
    marker.startsWith('<fish-island data-island="Counter" data-props="'),
    `unexpected marker prefix: ${marker}`,
  );
  assert(
    marker.endsWith('"><span>42</span></fish-island>'),
    `unexpected marker suffix: ${marker}`,
  );
  assert(
    !marker.toLowerCase().includes("</script"),
    `marker leaked </script: ${marker}`,
  );
  assert(
    !marker.includes("<img"),
    `marker leaked raw <img tag in data-props: ${marker}`,
  );

  let tag = "";
  let siteTag = "";
  try {
    tag = islandScriptTag('/assets/app.islands.js?v="1"&a=<x>');
    siteTag = islandScriptTag('/static/"islands".js');
  } catch (e) {
    assert(false, `valid islandScriptTag threw: ${e.message}`);
  }
  assert(
    tag.includes("&quot;1&quot;") && tag.includes("&lt;x&gt;"),
    `islandScriptTag did not escape attribute: ${tag}`,
  );
  assert(
    siteTag === '<script type="module" src="/static/&quot;islands&quot;.js"></script>',
    `islandScriptTag unexpected: ${siteTag}`,
  );

  for (const badUrl of [
    "javascript:alert(1)",
    "  java\tscript:alert(2)",
    "\x01JaVaScRiPt:alert(3)",
    "vbscript:msgbox(1)",
    "data:text/javascript,alert(1)",
    "   ",
  ]) {
    assert(!isSafeScriptUrl(badUrl), `expected unsafe URL: ${badUrl}`);
    let threw = false;
    try {
      const _x = islandScriptTag(badUrl);
    } catch (_e) {
      threw = true;
    }
    assert(threw, `expected islandScriptTag to reject: ${badUrl}`);
  }

  const shell = islandsHtmlShell('App <Title> & "Islands"', marker, "a</script>.js");
  assert(
    shell.includes("<title>App &lt;Title&gt; &amp; &quot;Islands&quot;</title>"),
    `shell title not escaped:\n${shell}`,
  );
  assert(
    shell.includes("\\u003c/script\\u003e.js"),
    `shell import path not escaped:\n${shell}`,
  );

  let noIslandCode = "";
  try {
    const _b = islandsBundleOf("export function Plain(): Html { return <div />; }\n", "./plain.fsh", "plain");
  } catch (e) {
    if (e instanceof CompileError) noIslandCode = e.code;
  }
  same(noIslandCode, "E1127", "islandsBundleOf refuses file with no @client islands");
});

test("server-side @client macro expansion typechecks valid islands and refuses non-serializable props", () => {
  const dir = scratch("fish-islands-check-");
  try {
    const validPath = join(dir, "valid.fsh");
    writeFileSync(
      validPath,
      ISLANDS_APP + "\nfunction main(): void { const _h = Page(); }\n",
    );
    const warnings = checkProgram(cachedSession(), validPath);
    same(`${warnings.length}`, "0", "valid @client file checks cleanly with no warnings");

    const invalidSrc = `@client export function Bad(props: { cb: () => void }): Html { return <div />; }\n`;
    const invalidPath = join(dir, "invalid.fsh");
    writeFileSync(invalidPath, invalidSrc);
    let errCode = "";
    try {
      const _bad = checkProgram(cachedSession(), invalidPath);
    } catch (e) {
      if (e instanceof CompileError) errCode = e.code;
    }
    same(errCode, "E1127", "invalid @client prop rejected during typechecking");

    const siteSrc = `import { buildSite, islandScriptTag, type Page } from "std:site";
function layout(page: Page): Html {
  return <html><body>{page.content}{islandScriptTag("/islands.js")}</body></html>;
}
function main(): void throws IoError {
  const _n = buildSite({ root: ".", out: "./dist", layout, islandsScript: "/islands.js" });
}
`;
    const sitePath = join(dir, "site_check.fsh");
    writeFileSync(sitePath, siteSrc);
    const siteWarnings = checkProgram(cachedSession(), sitePath);
    same(`${siteWarnings.length}`, "0", "std:site islandsScript and islandScriptTag typecheck cleanly");
  } catch (e) {
    assert(false, e.message);
  } finally {
    removed(dir);
  }
});

test(
  "buildIslands compiles @client Counter and TodoList via jsgen.fsh and hydrates end-to-end in Node",
  () => {
    if (which("node") === null) return;
    const dir = scratch("fish-islands-e2e-");
    try {
      const pagePath = join(dir, "page.fsh");
      writeFileSync(pagePath, ISLANDS_APP);
      const outDir = join(dir, "dist");

      const code = buildIslands(cachedSession(), pagePath, outDir, false);
      same(`${code}`, "0", "buildIslands exit code");
      assert(existsSync(join(outDir, "page.components.js")), "page.components.js exists");
      assert(existsSync(join(outDir, "page.islands.js")), "page.islands.js exists");
      assert(existsSync(join(outDir, "page.islands.d.ts")), "page.islands.d.ts exists");
      assert(existsSync(join(outDir, "index.html")), "index.html exists");

      const dts = readFileSync(join(outDir, "page.islands.d.ts"), "utf8");
      assert(dts.includes("Counter("), `missing Counter in .d.ts:\n${dts}`);
      assert(dts.includes("TodoList("), `missing TodoList in .d.ts:\n${dts}`);

      const harness = `
import assert from "node:assert/strict";
import path from "node:path";
import { pathToFileURL } from "node:url";

const outDir = process.argv[2];
const mod = await import(pathToFileURL(path.join(outDir, "page.islands.js")).href);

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
  createElement(tag) { return new MockElement(tag, this); }
  createTextNode(text) { return new MockText(text, this); }
}

const doc = new MockDocument();
const pageRoot = doc.createElement("main");

// Build SSR <fish-island> elements with pre-rendered SSR inner HTML and safe JSON props
// (including XSS payloads with </script> and <img onerror=...>).
function safeJson(obj) {
  return JSON.stringify(obj)
    .replaceAll("<", "\\u003c")
    .replaceAll(">", "\\u003e")
    .replaceAll("&", "\\u0026");
}

const counter1El = doc.createElement("fish-island");
counter1El.setAttribute("data-island", "Counter");
counter1El.setAttribute("data-props", safeJson({ initial: 10, label: 'Clicks </script><img onerror=alert(1)>' }));
mod.patchDom(
  counter1El,
  '<div data-key="counter-root" class="counter"><span data-key="label">Clicks &lt;/script&gt;&lt;img onerror=alert(1)&gt;</span><span data-key="value">10</span><button data-key="dec" data-on-click="dec">-</button><button data-key="inc" data-on-click="inc">+</button></div>',
  doc,
);
const ssrCounterRoot = counter1El.queryByKey("counter-root");

const counter2El = doc.createElement("fish-island");
counter2El.setAttribute("data-island", "Counter");
counter2El.setAttribute("data-props", safeJson({ initial: 100, label: "Second" }));

const todoEl = doc.createElement("fish-island");
todoEl.setAttribute("data-island", "TodoList");
todoEl.setAttribute(
  "data-props",
  safeJson({
    heading: "My <Tasks>",
    items: [
      { id: 1, title: 'Buy <script>alert("x")</script> & "milk"', done: false },
      { id: 2, title: "Write tests", done: false },
    ],
  }),
);

pageRoot.appendChild(counter1El);
pageRoot.appendChild(counter2El);
pageRoot.appendChild(todoEl);

// 1. Hydrate all islands on the page.
const mounted = mod.hydrateIslands(pageRoot, { document: doc });
assert.equal(mounted.length, 3, "all three islands hydrated");
assert.equal(counter1El.getAttribute("data-hydrated"), "true");
assert.equal(counter1El.queryByKey("counter-root"), ssrCounterRoot, "SSR DOM node preserved in place on hydration");
assert.equal(counter1El.queryByKey("label").textContent, "Clicks </script><img onerror=alert(1)>");
assert.equal(counter1El.queryByKey("value").textContent, "10");
assert.equal(counter2El.queryByKey("value").textContent, "100");
assert.equal(pageRoot.queryAllTags("script").length, 0, "zero script elements created");

// 2. Click events on Counter #1 and Counter #2 maintain completely independent state.
counter1El.queryByKey("inc").dispatchEvent({ type: "click" });
counter1El.queryByKey("inc").dispatchEvent({ type: "click" });
counter2El.queryByKey("dec").dispatchEvent({ type: "click" });
assert.equal(counter1El.queryByKey("value").textContent, "12");
assert.equal(counter2El.queryByKey("value").textContent, "99");
assert.equal(counter1El.queryByKey("counter-root"), ssrCounterRoot, "Counter root preserved across state updates");

// 3. TodoList SSR props transfer, click toggle, and keyed DOM identity preservation.
assert.equal(todoEl.queryByKey("heading").textContent, "My <Tasks>");
assert.equal(todoEl.queryByKey("summary").textContent, "2 left (2 shown)");
const todo1Before = todoEl.queryByKey("todo-1");
assert.equal(todo1Before.textContent, 'Buy <script>alert("x")</script> & "milk"');
assert.equal(todo1Before.getAttribute("data-done"), "false");

todo1Before.childNodes[0].dispatchEvent({ type: "click" });
assert.equal(todoEl.queryByKey("summary").textContent, "1 left (2 shown)");
const todo1After = todoEl.queryByKey("todo-1");
assert.equal(todo1After.getAttribute("data-done"), "true");
assert.equal(todo1After, todo1Before, "keyed <li> preserved in place across re-render");

// 4. Input event -> live filtering.
const filterInput = todoEl.queryByKey("filter");
filterInput.value = "Write";
filterInput.dispatchEvent({ type: "input" });
assert.equal(todoEl.queryByKey("summary").textContent, "1 left (1 shown)");
assert.equal(todoEl.queryByKey("todo-1"), null);
assert.notEqual(todoEl.queryByKey("todo-2"), null);

filterInput.value = "";
filterInput.dispatchEvent({ type: "input" });
assert.equal(todoEl.queryByKey("summary").textContent, "1 left (2 shown)");

// 5. Form submit event -> add new item with HTML-special chars and preventDefault.
const addForm = todoEl.queryByKey("add-form");
const titleInput = addForm.childNodes[0];
titleInput.value = "Ship <islands> & 'js'";
let prevented = false;
addForm.dispatchEvent({ type: "submit", preventDefault() { prevented = true; } });
assert.equal(prevented, true, "submit calls preventDefault");
assert.equal(todoEl.queryByKey("summary").textContent, "2 left (3 shown)");
const added = todoEl.queryByKey("todo-100");
assert.notEqual(added, null);
assert.equal(added.textContent, "Ship <islands> & 'js'");
assert.equal(pageRoot.queryAllTags("script").length, 0);

// 6. Sanitized patchDom strips dangerous tags, inline handlers, javascript: URLs, and decodes &#X...; entities.
const secBox = doc.createElement("div");
mod.patchDom(
  secBox,
  '<div data-key="sec"><img src="https://example.test/a.png" onerror="alert(1)" /><a href="javascript:alert(2)">bad</a><script>evil()</script><span>&#X3C;ok&#X3E;</span></div>',
  doc,
);
assert.equal(secBox.queryAllTags("script").length, 0);
assert.equal(secBox.queryAllTags("img")[0].getAttribute("onerror"), null);
assert.equal(secBox.queryAllTags("a")[0].getAttribute("href"), null);
assert.equal(secBox.queryAllTags("span")[0].textContent, "<ok>");

// 7. Prototype-chain island names ("toString", "__proto__") are refused by hydrateIsland.
for (const protoName of ["toString", "__proto__", "constructor"]) {
  const fakeEl = doc.createElement("fish-island");
  fakeEl.setAttribute("data-island", protoName);
  assert.throws(() => mod.hydrateIsland(fakeEl, { document: doc }), /unknown fish island/);
}

// 8. Unmount cleans up event listeners on Counter #1.
mounted[0].unmount();
counter1El.queryByKey("inc").dispatchEvent({ type: "click" });
assert.equal(counter1El.queryByKey("value").textContent, "12", "unmounted listener does not fire");

console.log("JSX_ISLANDS_E2E_OK");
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
        stdout.includes("JSX_ISLANDS_E2E_OK"),
        `expected JSX_ISLANDS_E2E_OK, got: ${stdout}`,
      );
    } catch (e) {
      assert(false, e.message);
    } finally {
      removed(dir);
    }
  },
  { timeout: 300_000 },
);
