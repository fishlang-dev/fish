// `fishc port --skeleton` isolating a refused class field or method without removing the class,
// keeping imports and valid routes intact, and grouping follow-on errors under their root cause.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { formatPort, skeleton, type Skeleton } from "../../src/port.fsh";
import { fishc, removed, root, scratch } from "./support.fsh";

const SCHEMAS = `import { z } from "zod";

export const ItemSchema = z.object({
  id: z.string().min(1),
  title: z.string().min(1),
});

export type Item = {
  id: string;
  title: string;
};
`;

const STORE = `import type { Item } from "./schemas.ts";

export class ItemStore {
  items: Map<string, Item> = new Map();
  audit: MissingAuditSink = makeAuditSink();

  put(item: Item): void {
    this.items.set(item.id, item);
  }

  get(id: string): Item | undefined {
    return this.items.get(id);
  }

  count(): number {
    return this.items.size;
  }

  evalSummary(): string {
    return eval("'summary'");
  }

  flushAudit(): void {
    this.audit.flush();
  }
}
`;

const ROUTES = `import { Hono } from "hono";
import { ItemSchema } from "./schemas.ts";
import { ItemStore } from "./store.ts";

const store = new ItemStore();
const app = new Hono();

app.post("/items", async (c) => {
  const raw = await c.req.json();
  const parsed = ItemSchema.safeParse(raw);
  if (!parsed.success) return c.json({ error: "invalid" }, 400);
  store.put({ id: parsed.data.id, title: parsed.data.title });
  return c.json({ count: store.count() }, 201);
});

app.get("/items/:id", (c) => {
  const item = store.get(c.req.param("id"));
  if (item === undefined) return c.json({ error: "not found" }, 404);
  return c.json({ id: item.id, title: item.title });
});

app.get("/audit", (c) => {
  return c.json({ audit: store.audit });
});

export default app;
`;

function skeletonNamed(
  skeletons: Ref<Skeleton[]>,
  file: string,
): Ref<Skeleton> | undefined {
  for (const s of skeletons) if (s.file === file) return s;
  return undefined;
}

test(
  "refused class field and method stay isolated while store class, import, zod schemas, and valid routes survive",
  () => {
    const dir = scratch("port-class-isolation-");
    try {
      writeFileSync(join(dir, "schemas.ts"), SCHEMAS);
      writeFileSync(join(dir, "store.ts"), STORE);
      writeFileSync(join(dir, "routes.ts"), ROUTES);

      const p = skeleton(dir, undefined);
      const report = formatPort(p);
      assert(p.unparsed.length === 0 && p.skeletons.length === 3, report);
      for (const s of p.skeletons)
        assert(s.unchecked === undefined, `${s.file}: ${s.unchecked ?? ""}`);

      const storeText = readFileSync(join(dir, "store.fsh"), "utf8");
      assert(
        storeText.includes("export class ItemStore {"),
        `ItemStore class must not be commented out:\n${storeText}`,
      );
      assert(
        !storeText.includes("// export class ItemStore"),
        `ItemStore class must not be commented out:\n${storeText}`,
      );
      assert(
        storeText.includes("// TODO(port):") &&
          storeText.includes("// audit: MissingAuditSink = makeAuditSink();"),
        `refused field should be commented out with // TODO(port):\n${storeText}`,
      );
      assert(
        storeText.includes("items: Map<string, Item> = new Map();") &&
          storeText.includes("put(item: Item): void") &&
          storeText.includes("get(id: string): Item | undefined") &&
          storeText.includes("count(): number"),
        `valid class members must remain intact:\n${storeText}`,
      );
      assert(
        storeText.includes("evalSummary(): string") &&
          !storeText.includes("eval("),
        `refused method should keep signature and stub only its body:\n${storeText}`,
      );

      const routesText = readFileSync(join(dir, "routes.fsh"), "utf8");
      assert(
        routesText.includes(`import { ItemStore } from "./store.fsh";`) &&
          !routesText.includes(`// import { ItemStore }`),
        `ItemStore import must survive intact:\n${routesText}`,
      );
      assert(
        routesText.includes(`import { ItemSchema } from "./schemas.fsh";`),
        `zod schema import must survive intact:\n${routesText}`,
      );
      assert(
        routesText.includes("ItemSchema.safeParse(raw)") &&
          routesText.includes("store.count()") &&
          routesText.includes(`store.get(req.param("id"))`),
        `valid routes using ItemStore and zod must survive intact:\n${routesText}`,
      );

      const storeSk = skeletonNamed(p.skeletons, "store.ts");
      const routesSk = skeletonNamed(p.skeletons, "routes.ts");
      assert(storeSk !== undefined && routesSk !== undefined, report);

      const auditRoot = storeSk!.stubbed.find(
        (t) => t.name === "ItemStore.audit",
      );
      assert(
        auditRoot !== undefined &&
          auditRoot!.whole &&
          auditRoot!.cause === undefined,
        `expected ItemStore.audit as root commented-out field:\n${report}`,
      );

      const evalStub = storeSk!.stubbed.find(
        (t) => t.name === "ItemStore.evalSummary",
      );
      assert(
        evalStub !== undefined &&
          !evalStub!.whole &&
          evalStub!.cause === undefined,
        `expected ItemStore.evalSummary as root todo() method:\n${report}`,
      );

      const flushFollow = storeSk!.stubbed.find(
        (t) => t.name === "ItemStore.flushAudit",
      );
      assert(
        flushFollow !== undefined &&
          !flushFollow!.whole &&
          flushFollow!.cause !== undefined &&
          flushFollow!.cause!.name === "ItemStore.audit",
        `expected ItemStore.flushAudit to link to ItemStore.audit:\n${report}`,
      );

      const routeFollow = routesSk!.stubbed.find((t) =>
        t.name.includes("/audit"),
      );
      assert(
        routeFollow !== undefined &&
          !routeFollow!.whole &&
          routeFollow!.cause !== undefined &&
          routeFollow!.cause!.name === "ItemStore.audit",
        `expected /audit route stub to link to ItemStore.audit:\n${report}`,
      );

      // Report must nest follow-on errors beneath the root ItemStore.audit line.
      const auditIdx = report.indexOf("commented out ItemStore.audit:");
      const flushIdx = report.indexOf("  follows:");
      assert(
        auditIdx >= 0 &&
          flushIdx > auditIdx &&
          report.includes("  follows:") &&
          report.includes("ItemStore.flushAudit") &&
          report.includes("get /audit"),
        `expected follow-on errors nested under ItemStore.audit:\n${report}`,
      );

      const checked = fishc(root(), ["check", join(dir, "routes.fsh")]);
      assert(checked.code === 0, checked.err);
    } catch (e) {
      assert(false, `port threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

const BROKEN_BASE = `export class LegacyService extends MissingBase {
  ping(): string {
    return "pong";
  }
}
`;

const BROKEN_CALLER = `import { LegacyService } from "./legacy.ts";

export function callLegacy(): string {
  const svc = new LegacyService();
  return svc.ping();
}
`;

test(
  "class header refusal falls back to commenting out the class and nests cascading import and caller errors under it",
  () => {
    const dir = scratch("port-class-header-cascade-");
    try {
      writeFileSync(join(dir, "legacy.ts"), BROKEN_BASE);
      writeFileSync(join(dir, "caller.ts"), BROKEN_CALLER);

      const p = skeleton(dir, undefined);
      const report = formatPort(p);
      assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
      for (const s of p.skeletons)
        assert(s.unchecked === undefined, `${s.file}: ${s.unchecked ?? ""}`);

      const legacySk = skeletonNamed(p.skeletons, "legacy.ts");
      const callerSk = skeletonNamed(p.skeletons, "caller.ts");
      assert(legacySk !== undefined && callerSk !== undefined, report);

      assert(
        legacySk!.stubbed.length === 1 &&
          legacySk!.stubbed[0]!.whole &&
          legacySk!.stubbed[0]!.cause === undefined,
        `expected LegacyService class to be root commented-out statement:\n${report}`,
      );
      assert(
        callerSk!.stubbed.length >= 2,
        `expected import and caller to be stubbed:\n${report}`,
      );
      for (const st of callerSk!.stubbed) {
        assert(
          st.cause !== undefined &&
            st.cause!.file === legacySk!.to &&
            st.cause!.line === legacySk!.stubbed[0]!.line,
          `expected follow-on stub '${st.name}' to point to root LegacyService:\n${report}`,
        );
      }

      const rootIdx = report.indexOf(
        "commented out export class LegacyService",
      );
      const followsIdx = report.indexOf("  follows:");
      assert(
        rootIdx >= 0 && followsIdx > rootIdx,
        `expected cascading errors nested under LegacyService:\n${report}`,
      );
    } catch (e) {
      assert(false, `port threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

const ACCESSOR_CLASS = `export class Counter {
  value: number = 0;

  constructor(start: number) {
    this.value = start + eval("1");
  }

  get current(): number {
    return eval("0");
  }

  inc(): void {
    this.value = this.value + 1;
  }
}
`;

test("constructor and getter refusals stub only their bodies while keeping sibling members intact", () => {
  const dir = scratch("port-class-ctor-get-");
  try {
    writeFileSync(join(dir, "counter.ts"), ACCESSOR_CLASS);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(p.skeletons[0]!.unchecked === undefined, report);

    const out = readFileSync(join(dir, "counter.fsh"), "utf8");
    assert(
      out.includes("export class Counter {") &&
        out.includes("value: number = 0;") &&
        out.includes("inc(): void {\n    this.value = this.value + 1;\n  }"),
      `class and valid members must remain intact:\n${out}`,
    );
    assert(
      out.includes("constructor(start: number)") &&
        out.includes("get current(): number") &&
        !out.includes("eval("),
      `constructor and getter signatures must survive with todo() bodies:\n${out}`,
    );
  } catch (e) {
    assert(false, `port threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});
