// Tests for porting data-only interfaces as `type` aliases in `fishc port` and `fishc lint --fix`.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { newSession } from "../../src/compilation.fsh";
import { explainRule, LINT_RULES } from "../../src/lintrules.fsh";
import { fix, migrations } from "../../src/migrate.fsh";
import { parseWithComments } from "../../src/parser.fsh";
import { skeleton } from "../../src/port.fsh";
import { RULES } from "../../src/rules.fsh";
import { removed, same, scratch } from "./support.fsh";

function fixed(src: string): string {
  try {
    return fix(src).text;
  } catch (e) {
    assert(false, `fix threw: ${e.message}`);
    return "";
  }
}

function checkClean(path: string, src: string): void {
  try {
    analyze(newSession(), `${src}\nfunction main() {}\n`, path);
  } catch (e) {
    assert(false, `${path} failed to check: ${e.message}\n${src}`);
  }
}

test("A13 is registered in RULES and LINT_RULES with an explanation", () => {
  assert(RULES.includes("A13"), "A13 is in RULES");
  assert(
    LINT_RULES.some((r) => r.id === "A13"),
    "A13 is in LINT_RULES",
  );
  assert(explainRule("A13") !== undefined, "A13 has an explanation");
});

test("A13 rewrites plain, exported, generic, optional, readonly and documented data-only interfaces to type", () => {
  const src = `/** A task item. */
export interface Todo {
  readonly id: number;
  title: string;
  done?: boolean;
}

interface Box<T> {
  value: T;
}
`;
  const want = `/** A task item. */
export type Todo = {
  readonly id: number;
  title: string;
  done?: boolean;
};

type Box<T> = {
  value: T;
};
`;
  same(fixed(src), want, "plain, exported, generic, documented");
});

test("A13 rewrites extends between data-only interfaces as intersections, including multiple and empty bodies", () => {
  const src = `interface Base {
  id: number;
}

interface Meta {
  tag: string;
}

interface User extends Base {
  name: string;
}

interface TaggedUser extends Base, Meta {
  active: boolean;
}

interface Combined extends Base, Meta {}

interface Box<T> {
  value: T;
}

interface NamedBox<T> extends Box<T> {
  name: string;
}
`;
  const want = `type Base = {
  id: number;
};

type Meta = {
  tag: string;
};

type User = Base & {
  name: string;
};

type TaggedUser = Base & Meta & {
  active: boolean;
};

type Combined = Base & Meta;

type Box<T> = {
  value: T;
};

type NamedBox<T> = Box<T> & {
  name: string;
};
`;
  same(fixed(src), want, "extends intersections");
});

test("A13 leaves interfaces with methods, implemented by classes, merged, or extended by non-data interfaces", () => {
  const src = `interface Runner {
  id: number;
  run(): void;
}

interface Implemented {
  id: number;
}

class Impl implements Implemented {
  id: number = 1;
}

interface Merged {
  a: number;
}
interface Merged {
  b: string;
}

interface BaseForService {
  id: number;
}

interface Service extends BaseForService {
  start(): void;
}

interface SubOfRunner extends Runner {
  extra: string;
}

interface SubOfExternal extends Error {
  code: number;
}
`;
  try {
    const parsed = parseWithComments(src, { last: 0 });
    const a13 = migrations(parsed, src).filter((h) => h.rule === "A13");
    assert(a13.length === 0, `expected no A13 hits, got ${a13.length}`);
  } catch (e) {
    assert(false, `parseWithComments threw: ${e.message}`);
  }
  same(fixed(src), src, "unchanged");
});

test("fishc port --skeleton ports data-only interfaces as types so Map<number, Todo> and Todo[] check cleanly", () => {
  const dir = scratch("port-data-iface-");
  try {
    writeFileSync(
      join(dir, "store.ts"),
      `export interface Base {
  id: number;
}

export interface Todo extends Base {
  title: string;
  done?: boolean;
}

export class TodoStore {
  items: Map<number, Todo> = new Map();
  list: Todo[] = [];

  add(todo: Todo): void {
    this.items.set(todo.id, todo);
  }
}
`,
    );
    const p = skeleton(dir, undefined);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, "one file ported");
    assert(
      p.skeletons[0]!.unchecked === undefined,
      `unchecked: ${p.skeletons[0]!.unchecked ?? ""}`,
    );
    const out = readFileSync(join(dir, "store.fsh"), "utf8");
    assert(out.includes("export type Base = {"), out);
    assert(out.includes("export type Todo = Base & {"), out);
    assert(!out.includes("// todo:"), `class should not be commented out:\n${out}`);
    checkClean(join(dir, "store.fsh"), out);
  } catch (e) {
    assert(false, `port threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("fishc port --skeleton respects cross-file implements and cross-file data-only extends", () => {
  const dir = scratch("port-xfile-iface-");
  try {
    writeFileSync(
      join(dir, "models.ts"),
      `export interface Base {
  id: number;
}

export interface ServiceContract {
  id: number;
}

export interface BaseForMethod {
  id: number;
}
`,
    );
    writeFileSync(
      join(dir, "usage.ts"),
      `import { Base, ServiceContract, BaseForMethod } from "./models.ts";

export interface User extends Base {
  name: string;
}

export class MyService implements ServiceContract {
  id: number = 1;
}

export interface ExtendedService extends BaseForMethod {
  run(): void;
}
`,
    );
    const p = skeleton(dir, undefined);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, "two files ported");
    const models = readFileSync(join(dir, "models.fsh"), "utf8");
    const usage = readFileSync(join(dir, "usage.fsh"), "utf8");
    assert(models.includes("export type Base = {"), models);
    assert(models.includes("export interface ServiceContract {"), models);
    assert(models.includes("export interface BaseForMethod {"), models);
    assert(usage.includes("export type User = Base & {"), usage);
    assert(usage.includes("export interface ExtendedService extends BaseForMethod {"), usage);
    for (const sk of p.skeletons)
      assert(sk.unchecked === undefined, `${sk.file}: ${sk.unchecked ?? ""}`);
  } catch (e) {
    assert(false, `cross-file port threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});
