// Shared module state rewriting in `fishc port`: top-level mutable `let` and `const`
// declarations rewritten to `Atomic<i64>`, `Atomic<boolean>`, or `Lock<T>`, with uses in
// functions, route handlers, and importing files rewritten through atomic/lock methods and
// lock-across-await sites marked for review.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { formatPort, skeleton, skeletonText } from "../../src/port.fsh";
import {
  LOCK_AWAIT_COMMENT,
  migrateProjectSharedState,
  migrateSharedState,
} from "../../src/port_state.fsh";
import { removed, scratch } from "./support.fsh";

function assertChecksClean(src: string, file: string): void {
  try {
    analyze(cachedSession(), src, file);
  } catch (e) {
    assert(
      false,
      `expected code to check cleanly, got error:\n${e.message}\n\nSource:\n${src}`,
    );
  }
}

test("top-level let counter = 0 rewrites to Atomic<i64> with load/store/add/sub", () => {
  const src = `let counter = 0;

export function inc(): i64 {
  counter++;
  return counter;
}

export function nextId(): i64 {
  return ++counter;
}

export function addMany(n: i64): void {
  counter += n;
  counter -= 1;
}

export function reset(): void {
  counter = 0;
}

export function snapshot(): { counter: i64 } {
  return { counter };
}
`;
  const res = migrateSharedState("counter.fsh", src);
  assert(
    res.text.includes("const counter = new Atomic<i64>(0);"),
    `expected Atomic<i64> decl:\n${res.text}`,
  );
  assert(res.text.includes("counter.add(1);"), res.text);
  assert(res.text.includes("return counter.load();"), res.text);
  assert(res.text.includes("return (counter.add(1) + 1);"), res.text);
  assert(res.text.includes("counter.add(n);"), res.text);
  assert(res.text.includes("counter.sub(1);"), res.text);
  assert(res.text.includes("counter.store(0);"), res.text);
  assert(res.text.includes("{ counter: counter.load() }"), res.text);
  assert(res.count >= 8, `expected rewrites, got ${res.count}`);

  const dir = scratch("port-state-counter-");
  try {
    const file = join(dir, "counter.fsh");
    writeFileSync(file, res.text);
    assertChecksClean(res.text, file);
  } catch (e) {
    assert(false, `counter test threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("top-level let ready = false rewrites to Atomic<boolean>", () => {
  const src = `let ready = false;

export function markReady(): void {
  ready = true;
}

export function toggleReady(): void {
  ready = !ready;
}

export function isReady(): boolean {
  return ready;
}
`;
  const res = migrateSharedState("ready.fsh", src);
  assert(
    res.text.includes("const ready = new Atomic<boolean>(false);"),
    `expected Atomic<boolean> decl:\n${res.text}`,
  );
  assert(res.text.includes("ready.store(true);"), res.text);
  assert(res.text.includes("ready.store(!ready.load());"), res.text);
  assert(res.text.includes("return ready.load();"), res.text);

  const dir = scratch("port-state-ready-");
  try {
    const file = join(dir, "ready.fsh");
    writeFileSync(file, res.text);
    assertChecksClean(res.text, file);
  } catch (e) {
    assert(false, `ready test threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("top-level const store = new TodoStore() and let items: string[] = [] rewrite to Lock", () => {
  const src = `class TodoStore {
  items: string[] = [];

  add(this: Mut<this>, title: string): void {
    this.items.push(title);
  }

  count(this: Ref<this>): usize {
    return this.items.length;
  }
}

const store = new TodoStore();
let items: string[] = [];

export function addTodo(title: string): usize {
  store.add(title);
  items.push(title);
  return store.count();
}

export function clearItems(): void {
  items = [];
}

export function itemCount(): usize {
  return items.length;
}
`;
  const res = migrateSharedState("store.fsh", src);
  assert(
    res.text.includes("const store = new Lock(new TodoStore());"),
    `expected Lock for store:\n${res.text}`,
  );
  assert(
    res.text.includes("const items = new Lock<string[]>([]);"),
    `expected Lock<string[]> for items:\n${res.text}`,
  );
  assert(res.text.includes("store.update((s) => s.add(title));"), res.text);
  assert(res.text.includes("items.update((s) => s.push(title));"), res.text);
  assert(res.text.includes("return store.update((s) => s.count());"), res.text);
  assert(res.text.includes("items.update((s) => { s = []; });"), res.text);
  assert(res.text.includes("return items.update((s) => s.length);"), res.text);

  const dir = scratch("port-state-lock-");
  try {
    const file = join(dir, "store.fsh");
    writeFileSync(file, res.text);
    assertChecksClean(res.text, file);
  } catch (e) {
    assert(false, `lock test threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("cross-file exported shared state rewrites both exporter and importer", () => {
  const dir = scratch("port-state-cross-");
  try {
    const storeTs = `export class TodoStore {
  items: string[] = [];

  add(this: Mut<this>, title: string): void {
    this.items.push(title);
  }

  count(this: Ref<this>): usize {
    return this.items.length;
  }
}

export const store = new TodoStore();
export let hits = 0;
export let maintenance = false;
`;
    const routesTs = `import { store as todoStore, hits, maintenance } from "./store.ts";

export function record(title: string): usize {
  hits++;
  if (maintenance) return 0;
  todoStore.add(title);
  return todoStore.count();
}

export function setMaintenance(on: boolean): void {
  maintenance = on;
}

export function totalHits(): i64 {
  return hits;
}
`;
    writeFileSync(join(dir, "store.ts"), storeTs);
    writeFileSync(join(dir, "routes.ts"), routesTs);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    for (const s of p.skeletons) {
      assert(
        s.unchecked === undefined && s.stubbed.length === 0,
        `${s.file}: ${report}`,
      );
    }

    const outStore = readFileSync(join(dir, "store.fsh"), "utf8");
    const outRoutes = readFileSync(join(dir, "routes.fsh"), "utf8");
    assert(
      outStore.includes("export const store = new Lock(new TodoStore());"),
      outStore,
    );
    assert(
      outStore.includes("export const hits = new Atomic<i64>(0);"),
      outStore,
    );
    assert(
      outStore.includes(
        "export const maintenance = new Atomic<boolean>(false);",
      ),
      outStore,
    );
    assert(outRoutes.includes("hits.add(1);"), outRoutes);
    assert(outRoutes.includes("if (maintenance.load())"), outRoutes);
    assert(
      outRoutes.includes("todoStore.update((s) => s.add(title));"),
      outRoutes,
    );
    assert(
      outRoutes.includes("return todoStore.update((s) => s.count());"),
      outRoutes,
    );
    assert(outRoutes.includes("maintenance.store(on);"), outRoutes);
    assert(outRoutes.includes("return hits.load();"), outRoutes);
  } catch (e) {
    assert(false, `cross-file test threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("await inside a locked operation is marked for review instead of generating broken code", () => {
  const src = `class AsyncStore {
  items: string[] = [];

  add(this: Mut<this>, title: string): void {
    this.items.push(title);
  }

  async save(this: Ref<this>): Promise<void> {
    return;
  }
}

const store = new AsyncStore();

async function fetchTitle(): Promise<string> {
  return "from-net";
}

export async function syncOne(): Promise<void> {
  store.add(await fetchTitle());
  await store.save();
}

export function addLocal(title: string): void {
  store.add(title);
}
`;
  const res = migrateSharedState("async_store.fsh", src);
  assert(
    res.text.includes("const store = new Lock(new AsyncStore());"),
    res.text,
  );
  assert(
    res.text.includes(LOCK_AWAIT_COMMENT),
    `expected lock-across-await review comment:\n${res.text}`,
  );
  assert(
    !res.text.includes("store.update((s) => s.add(await"),
    `must not put await inside sync lock callback:\n${res.text}`,
  );
  assert(
    !res.text.includes("store.update((s) => s.save())"),
    `must not wrap awaited async method inside sync lock callback:\n${res.text}`,
  );
  assert(
    res.text.includes("store.update((s) => s.add(title));"),
    `sync use should still be rewritten:\n${res.text}`,
  );
  assert(
    res.guided === 2,
    `expected 2 guided await markers, got ${res.guided}`,
  );
});

test("shadowed locals and immutable constants are left untouched", () => {
  const src = `const ALLOWED = new Set<string>(["a", "b"]);
let counter = 0;

export function check(name: string): boolean {
  return ALLOWED.has(name);
}

export function shadowed(counter: i64): i64 {
  return counter + 1;
}

export function realInc(): i64 {
  counter++;
  return counter;
}
`;
  const res = migrateSharedState("shadow.fsh", src);
  assert(
    res.text.includes(`const ALLOWED = new Set<string>(["a", "b"]);`),
    `immutable Set should not be wrapped in Lock:\n${res.text}`,
  );
  assert(res.text.includes("return ALLOWED.has(name);"), res.text);
  assert(
    res.text.includes("return counter + 1;"),
    `shadowed parameter must not be rewritten:\n${res.text}`,
  );
  assert(res.text.includes("counter.add(1);"), res.text);
});

test("route handlers using top-level shared state rewrite cleanly through skeletonText", () => {
  const src = `import { Hono } from "hono";

const app = new Hono();
let visits = 0;
const log: string[] = [];

app.get("/ping", (c) => {
  visits++;
  log.push("ping");
  return c.text("pong");
});
`;
  const dir = scratch("port-state-route-");
  try {
    const made = skeletonText("app.ts", src);
    assert(made.text.includes("const visits = new Atomic<i64>(0);"), made.text);
    assert(
      made.text.includes("const log = new Lock<string[]>([]);"),
      made.text,
    );
    assert(made.text.includes("visits.add(1);"), made.text);
    assert(made.text.includes(`log.update((s) => s.push("ping"));`), made.text);
    const file = join(dir, "app.fsh");
    writeFileSync(file, made.text);
    assertChecksClean(made.text, file);
  } catch (e) {
    assert(false, `route test threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("migrateProjectSharedState handles unmutated non-exported top-level let as const", () => {
  const out = migrateProjectSharedState([
    {
      path: "plain.fsh",
      text: `let greeting = "hi";
export function say(): string {
  return greeting;
}
`,
    },
  ]);
  assert(out.length === 1, "one file result");
  assert(out[0]!.text.includes(`const greeting = "hi";`), out[0]!.text);
  assert(!out[0]!.text.includes("new Lock"), out[0]!.text);
});

test("self-referencing Lock expressions avoid nested deadlock and hoist overlapping borrows", () => {
  const src = `let items: usize[] = [];
let tags: string[] = [];
const kv = new Map<string, string>();

export function appendLen(): void {
  items.push(items.length);
}

export function concatTag(): void {
  tags = tags.concat(["a"]);
}

export function copyKey(k: string, v: string): void {
  kv.set(kv.get(k) ?? k, v);
}
`;
  const res = migrateSharedState("self_lock.fsh", src);
  assert(
    res.text.includes(
      "items.update((s) => { const __a0 = s.length; s.push(__a0); });",
    ),
    `expected hoisted self-referencing push:\n${res.text}`,
  );
  assert(
    res.text.includes(
      `tags.update((s) => { const __a0 = s.concat(["a"]); s = __a0; });`,
    ),
    `expected non-nested self-referencing assignment:\n${res.text}`,
  );
  assert(
    res.text.includes(
      "kv.update((s) => { const __a0 = s.get(k) ?? k; s.set(__a0, v); });",
    ),
    `expected hoisted self-referencing Map.set:\n${res.text}`,
  );

  const dir = scratch("port-state-self-lock-");
  try {
    const file = join(dir, "self_lock.fsh");
    writeFileSync(file, res.text);
    assertChecksClean(res.text, file);
  } catch (e) {
    assert(false, `self-referencing Lock test threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("LOCK_AWAIT_COMMENT triggered inside rewriteSubExpr is preserved", () => {
  const src = `class CounterStore {
  n: i64 = 0;

  add(this: Mut<this>, x: i64): void {
    this.n += x;
  }

  async save(this: Ref<this>): Promise<i64> {
    return this.n;
  }
}

let counter = 0;
const store = new CounterStore();

export async function syncCounter(): Promise<void> {
  store.add(1);
  counter = await store.save();
}
`;
  const res = migrateSharedState("subexpr_await.fsh", src);
  assert(res.text.includes("const counter = new Atomic<i64>(0);"), res.text);
  assert(
    res.text.includes("const store = new Lock(new CounterStore());"),
    res.text,
  );
  assert(
    res.text.includes(
      `${LOCK_AWAIT_COMMENT}\n  counter.store(await store.save());`,
    ),
    `expected LOCK_AWAIT_COMMENT above counter.store(await store.save()):\n${res.text}`,
  );
  assert(res.guided === 1, `expected 1 guided marker, got ${res.guided}`);
});

test("cross-file barrel re-exports (named and wildcard) propagate shared state", () => {
  const out = migrateProjectSharedState([
    {
      path: "/proj/store.fsh",
      text: `export class TodoStore {
  items: string[] = [];
  add(this: Mut<this>, title: string): void {
    this.items.push(title);
  }
}
export const store = new TodoStore();
export let hits = 0;
`,
    },
    {
      path: "/proj/named_barrel.fsh",
      text: `export { store as appStore } from "./store.fsh";
export * from "./wild_barrel.fsh";
`,
    },
    {
      path: "/proj/wild_barrel.fsh",
      text: `export * from "./store.fsh";
export * from "./named_barrel.fsh";
`,
    },
    {
      path: "/proj/routes.fsh",
      text: `import { appStore, hits } from "./named_barrel.fsh";

export function handle(title: string): i64 {
  hits++;
  appStore.add(title);
  return hits;
}
`,
    },
  ]);
  assert(out.length === 4, "four file results");
  assert(
    out[0]!.text.includes("export const store = new Lock(new TodoStore());"),
    out[0]!.text,
  );
  assert(
    out[0]!.text.includes("export const hits = new Atomic<i64>(0);"),
    out[0]!.text,
  );
  assert(out[3]!.text.includes("hits.add(1);"), out[3]!.text);
  assert(
    out[3]!.text.includes("appStore.update((s) => s.add(title));"),
    out[3]!.text,
  );
  assert(out[3]!.text.includes("return hits.load();"), out[3]!.text);
});
