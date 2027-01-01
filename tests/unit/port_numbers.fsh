// Whole-number (`i64`) inference and propagation in `fishc port`: `number` annotations backed
// only by whole-number sources rewrite to `i64` within a file and across files, while float,
// division, and external/JSON values stay `number` and mixed slots are marked for review.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { formatPort, skeleton, skeletonText } from "../../src/port.fsh";
import {
  migrateProjectWholeNumbers,
  migrateWholeNumbers,
  MIXED_NUMBER_COMMENT,
} from "../../src/port_numbers.fsh";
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

test("Todo interface with id filled from an integer counter propagates i64 everywhere", () => {
  const src = `export type Todo = {
  id: number;
  title: string;
};

let counter = 1;

export function nextId(): number {
  const id = counter;
  counter++;
  return id;
}

export function create(title: string): Todo {
  return { id: nextId(), title };
}

export function get(items: Ref<Todo[]>, id: number): Todo | undefined {
  for (const t of items) {
    if (t.id === id) return t.clone();
  }
  return undefined;
}

export function collectIds(items: Ref<Todo[]>): number[] {
  let out: number[] = [];
  for (const t of items) out.push(t.id);
  return out;
}

export function firstId(items: Ref<Todo[]>): number | null {
  if (items.length === 0) return null;
  return items[0]!.id;
}
`;
  const made = skeletonText("todos.ts", src);
  assert(
    made.text.includes("id: i64;"),
    `expected Todo.id: i64:\n${made.text}`,
  );
  assert(
    made.text.includes("function nextId(): i64"),
    `expected nextId(): i64:\n${made.text}`,
  );
  assert(
    made.text.includes("id: i64): Todo | undefined"),
    `expected get(id: i64):\n${made.text}`,
  );
  assert(
    made.text.includes("collectIds(items: Ref<Todo[]>): i64[]"),
    `expected collectIds(): i64[]:\n${made.text}`,
  );
  assert(
    made.text.includes("let out: i64[] = [];"),
    `expected local out: i64[]:\n${made.text}`,
  );
  assert(
    made.text.includes("firstId(items: Ref<Todo[]>): i64 | null"),
    `expected firstId(): i64 | null:\n${made.text}`,
  );
  assert(
    !made.text.includes(MIXED_NUMBER_COMMENT),
    `unexpected mixed review comment:\n${made.text}`,
  );

  const dir = scratch("port-numbers-todo-");
  try {
    const file = join(dir, "todos.fsh");
    writeFileSync(file, made.text);
    assertChecksClean(made.text, file);
  } catch (e) {
    assert(false, `todo test threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("whole-number sources (.length, .size, parseInt, Math.floor, Date.now, Atomic<i64>) infer i64", () => {
  const src = `const seq = new Atomic<i64>(0);

export function metrics(
  xs: Ref<string[]>,
  m: Ref<Map<string, string>>,
  raw: string,
  val: f64,
): {
  len: number;
  sz: number;
  parsed: number;
  floored: number;
  now: number;
  atomicVal: number;
} {
  const len: number = xs.length;
  const sz: number = m.size;
  const parsed: number = parseInt(raw, 10);
  const floored: number = Math.floor(val);
  const now: number = Date.now();
  const atomicVal: number = seq.add(1);
  return { len, sz, parsed, floored, now, atomicVal };
}
`;
  const res = migrateWholeNumbers("metrics.fsh", src);
  assert(res.text.includes("len: i64;"), res.text);
  assert(res.text.includes("sz: i64;"), res.text);
  assert(res.text.includes("parsed: i64;"), res.text);
  assert(res.text.includes("floored: i64;"), res.text);
  assert(res.text.includes("now: i64;"), res.text);
  assert(res.text.includes("atomicVal: i64;"), res.text);
  assert(res.text.includes("const len: i64 = xs.length;"), res.text);
  assert(res.text.includes("const sz: i64 = m.size;"), res.text);
  assert(res.text.includes("const parsed: i64 = parseInt(raw, 10);"), res.text);
  assert(res.text.includes("const floored: i64 = Math.floor(val);"), res.text);
  assert(res.text.includes("const now: i64 = Date.now();"), res.text);
  assert(res.text.includes("const atomicVal: i64 = seq.add(1);"), res.text);
  assert(res.count === 12, `expected 12 rewrites, got ${res.count}`);
  assert(res.guided === 0, `expected 0 review comments, got ${res.guided}`);
});

test("cross-file propagation rewrites exported type Item and importer functions to i64", () => {
  const dir = scratch("port-numbers-cross-");
  try {
    const typesTs = `export type Item = {
  id: number;
  name: string;
};

export function itemId(item: Item): number {
  return item.id;
}
`;
    const serviceTs = `import { itemId, type Item } from "./types.ts";

let seq = 1;

export function makeItem(name: string): Item {
  const id = seq;
  seq++;
  return { id, name };
}

export function matchesId(item: Item, wanted: number): boolean {
  return itemId(item) === wanted;
}
`;
    writeFileSync(join(dir, "types.ts"), typesTs);
    writeFileSync(join(dir, "service.ts"), serviceTs);

    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    for (const s of p.skeletons) {
      assert(
        s.unchecked === undefined && s.stubbed.length === 0,
        `${s.file}: ${report}`,
      );
    }

    const outTypes = readFileSync(join(dir, "types.fsh"), "utf8");
    const outService = readFileSync(join(dir, "service.fsh"), "utf8");
    assert(outTypes.includes("id: i64;"), outTypes);
    assert(
      outTypes.includes("function itemId(") && outTypes.includes("): i64"),
      outTypes,
    );
    assert(
      outService.includes("wanted: i64): boolean"),
      `expected cross-file parameter to become i64:\n${outService}`,
    );
  } catch (e) {
    assert(false, `cross-file test threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("division and float literals stay number and mixed cases are marked for review", () => {
  const src = `export type Product = {
  price: number;
};

export function makeProduct(): Product {
  return { price: 9.99 };
}

export function average(total: number, count: number): number {
  return total / count;
}

export function mixedCounter(items: Ref<string[]>): number {
  let count: number = 0;
  for (const _x of items) {
    count++;
  }
  return 100 / count;
}

export function mixedFloat(flag: boolean): number {
  let v: number = 1;
  if (flag) {
    v = 1.5;
  }
  return v;
}
`;
  const res = migrateWholeNumbers("math.fsh", src);
  assert(res.text.includes("price: number;"), res.text);
  assert(
    res.text.includes("function average(total: number, count: number): number"),
    res.text,
  );
  assert(res.text.includes("let count: number = 0;"), res.text);
  assert(res.text.includes("let v: number = 1;"), res.text);
  assert(
    res.text.includes(MIXED_NUMBER_COMMENT),
    `expected mixed review comment:\n${res.text}`,
  );
  assert(res.count === 0, `expected 0 i64 rewrites, got ${res.count}`);
  assert(res.guided >= 2, `expected mixed review markers, got ${res.guided}`);
});

test("external and JSON boundary values stay number and mark mixed slots for review", () => {
  const src = `import { envConfig } from "external-config";

export type Payload = {
  amount: number;
  port: number;
};

export async function fromRequest(req: any): Promise<Payload> {
  const body = await req.json();
  return { amount: body.amount, port: envConfig.port };
}

export type Order = {
  id: number;
};

let seq = 1;

export function createOrder(): Order {
  const id = seq;
  seq++;
  return { id };
}

export function parseOrder(raw: string): Order {
  const data = JSON.parse(raw);
  return { id: data.id };
}
`;
  const res = migrateWholeNumbers("external.fsh", src);
  assert(res.text.includes("amount: number;"), res.text);
  assert(res.text.includes("port: number;"), res.text);
  assert(
    res.text.includes("id: number;"),
    `Order.id mixed with JSON.parse must stay number:\n${res.text}`,
  );
  assert(
    res.text.includes(MIXED_NUMBER_COMMENT),
    `expected mixed review comment on Order.id:\n${res.text}`,
  );
  assert(res.count === 0, `expected 0 i64 rewrites, got ${res.count}`);
  assert(
    res.guided >= 1,
    `expected at least 1 review comment, got ${res.guided}`,
  );
});

test("float builtins (parseFloat, Number, Math.random, Math.sqrt) stay number", () => {
  const src = `export function parsed(s: string): number {
  return parseFloat(s);
}

export function coerced(s: string): number {
  return Number(s);
}

export function jitter(x: number): number {
  return Math.sqrt(x) + Math.random();
}
`;
  const res = migrateProjectWholeNumbers([{ path: "floats.fsh", text: src }]);
  assert(res.length === 1, "one result");
  assert(res[0]!.count === 0, `expected 0 rewrites, got ${res[0]!.count}`);
  assert(res[0]!.guided === 0, `expected 0 guided, got ${res[0]!.guided}`);
  assert(
    res[0]!.text.includes("function parsed(s: string): number"),
    res[0]!.text,
  );
  assert(
    res[0]!.text.includes("function coerced(s: string): number"),
    res[0]!.text,
  );
  assert(
    res[0]!.text.includes("function jitter(x: number): number"),
    res[0]!.text,
  );
});
