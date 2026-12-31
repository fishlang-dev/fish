// `spawnWorker("./job.fsh")` from std:worker, its path a literal resolved while compiling, as a
// dynamic import's is. A file's calls import each module's `worker` function under a name no program
// can write, and pass it with the module's number in the program, so its type is checked against
// the call's. The entry's `main` then starts by running the worker a spawned process was started
// for: the child is this program's own binary, and runs that worker and nothing else.
import { catalogued, CompileError } from "./diag.fsh";
import { parse, type Expr, type Specifier, type Stmt } from "./parser.fsh";
import { nextId, Rewrites, walk, type Ids } from "./nodes.fsh";
import {
  cloneExpr,
  cloneStmt,
  cloneTypeNode,
  rebuiltStmts,
} from "./rebuild.fsh";
import { renameIn } from "./scoping.fsh";

// A `spawnWorker` call's path and where the call is.
export type WorkerCall = { path: string; start: usize; end: usize };

// The names a file imports std:worker's spawnWorker or workerPool under.
function spawners(statements: Ref<Stmt[]>): Map<string, string> {
  let names = new Map<string, string>();
  for (const s of statements) {
    if (
      s.kind !== "import" ||
      s.module !== "std:worker" ||
      s.named === undefined
    )
      continue;
    for (const sp of s.named!)
      if (
        (sp.name === "spawnWorker" || sp.name === "workerPool") &&
        !sp.typeOnly
      )
        names.set(sp.alias ?? sp.name, sp.name);
  }
  return names;
}

// The paths a file's spawnWorker and workerPool calls name, in the order lowerWorkerSpawns meets
// them; a call whose path isn't a string literal is refused.
/** @throws {CompileError} */
export function workerCalls(statements: Ref<Stmt[]>): WorkerCall[] {
  const names = spawners(statements);
  let calls: WorkerCall[] = [];
  if (names.size === 0) return calls;
  let refused: { key: string; start: usize; end: usize }[] = [];
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of !== "expr" || x.node.kind !== "call") return;
    const callee: Ref<Expr> = x.node.callee;
    if (callee.kind !== "ident") return;
    const kind = names.get(callee.name);
    if (kind === undefined) return;
    const okArity =
      kind === "workerPool"
        ? x.node.args.length === 1 || x.node.args.length === 2
        : x.node.args.length === 1;
    if (okArity) {
      const first: Ref<Expr> = x.node.args[0]!;
      if (first.kind === "string") {
        calls.push({ path: first.value, start: x.node.start, end: x.node.end });
        return;
      }
    }
    refused.push({
      key: kind === "workerPool" ? "modules.workerPoolPath" : "modules.workerPath",
      start: x.node.start,
      end: x.node.end,
    });
  });
  if (refused.length > 0)
    throw catalogued(
      "E0801",
      refused[0]!.key,
      [],
      refused[0]!.start,
      refused[0]!.end,
    );
  return calls;
}

// Each call to `spawnWorker<Send, Receive>(path)` becomes `spawnWorker<Send, Receive>(n, w)`, and
// `workerPool<Send, Receive>(path, opts?)` becomes `workerPool<Send, Receive>(n, w, opts?)`, `n`
// the number `numbers` gives the call, in workerCalls' order, and `w` the module's `worker`.
export function lowerWorkerSpawns(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  calls: Ref<WorkerCall[]>,
  numbers: Ref<usize[]>,
): void {
  const names = spawners(statements);
  let imports: Stmt[] = [];
  let imported = new Set<usize>();
  let rewrites = new Rewrites();
  let byStart = new Map<usize, usize>();
  for (let i: usize = 0; i < calls.length; i++) byStart.set(calls[i]!.start, i);
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of !== "expr" || x.node.kind !== "call") return;
    const call = x.node;
    const callee: Ref<Expr> = call.callee;
    if (callee.kind !== "ident" || !names.has(callee.name)) return;
    const at = byStart.get(call.start);
    if (at === undefined) return;
    const n = numbers[at!]!;
    const c: Ref<WorkerCall> = calls[at!]!;
    const alias = `worker:${n}`;
    if (!imported.has(n)) {
      imported.add(n);
      const named: Specifier[] = [
        {
          id: nextId(ids),
          name: "worker",
          alias,
          typeOnly: false,
          start: c.start,
          end: c.end,
        },
      ];
      const made: Stmt = {
        id: nextId(ids),
        kind: "import",
        typeOnly: false,
        defer: false,
        default: undefined,
        namespace: undefined,
        named,
        module: c.path,
        attributes: undefined,
        start: c.start,
        end: c.end,
      };
      imports.push(made);
    }
    const number: Expr = {
      id: nextId(ids),
      kind: "int",
      value: BigInt(n),
      start: c.start,
      end: c.end,
    };
    const entry: Expr = {
      id: nextId(ids),
      kind: "ident",
      name: alias,
      start: c.start,
      end: c.end,
    };
    let args: Expr[] = [number, entry];
    if (call.args.length === 2) args.push(cloneExpr(call.args[1]!));
    rewrites.replace(call, {
      id: nextId(ids),
      kind: "call",
      callee: cloneExpr(callee),
      typeArgs: call.typeArgs.map((t) => cloneTypeNode(t)),
      args,
      optional: false,
      start: call.start,
      end: call.end,
    });
  });
  if (imports.length === 0) return;
  rebuiltStmts(statements, rewrites);
  while (imports.length > 0) statements.unshift(imports.pop()!);
}

// Starts the entry's `main` by running the worker a spawned process was started for, the module at
// `workers[n]` holding worker n's function and `std` being std:worker's place among the files, and
// by ending a process started for a worker this build has none of. `main` must be async, as a
// worker is; an entry with no `main` is only being checked and starts nothing.
/** @throws {CompileError} */
export function startWorkers(
  ids: Mut<Ids>,
  entry: Mut<Stmt[]>,
  workers: Ref<usize[]>,
  std: usize,
): void {
  let to = new Map<string, string>([
    ["__workerNumber", `__workerNumber-fsh${std}`],
    ["__runWorker", `__runWorker-fsh${std}`],
    ["__noWorker", `__noWorker-fsh${std}`],
  ]);
  let lines: string[] = [];
  for (let n: usize = 0; n < workers.length; n++) {
    lines.push(
      `  if (__workerNumber() === ${n}) await __runWorker(__worker${n});\n`,
    );
    to.set(`__worker${n}`, `worker-fsh${workers[n]!}`);
  }
  let made = parse(
    `async function main() {\n${lines.join("")}  __noWorker();\n}\n`,
    ids,
  );
  renameIn(ids, made, (name) => to.get(name));
  let rewrites = new Rewrites();
  for (const s of entry) {
    const f: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (f.kind !== "function" || f.name !== "main" || f.body === undefined)
      continue;
    if (!f.async)
      throw catalogued("E0801", "modules.workerMain", [], f.start, f.end);
    let started = cloneStmt(f);
    const head: Ref<Stmt> = made[0]!;
    if (started.kind === "function" && head.kind === "function") {
      let body: Stmt[] = [];
      for (const d of head.body!) body.push(cloneStmt(d));
      for (const d of f.body!) body.push(cloneStmt(d));
      started.body = body;
    }
    rewrites.replaceStmt(f, started);
  }
  rebuiltStmts(entry, rewrites);
}

// A node:worker_threads worker module's entry function, found in its statements.
export type NodeWorkerEntry = {
  num: usize;
  mod: usize;
  name: string;
  async: boolean;
  params: usize;
};

// The names a file imports node:worker_threads' Worker under, directly or via namespace.
function nodeWorkerConstructors(statements: Ref<Stmt[]>): {
  direct: Set<string>;
  namespaces: Set<string>;
} {
  let direct = new Set<string>();
  let namespaces = new Set<string>();
  for (const s of statements) {
    if (s.kind !== "import" || s.typeOnly) continue;
    if (
      s.module !== "node:worker_threads" &&
      s.module !== "worker_threads" &&
      s.module !== "std:worker_threads"
    )
      continue;
    if (s.namespace !== undefined) namespaces.add(s.namespace!);
    if (s.named !== undefined) {
      for (const sp of s.named!)
        if (sp.name === "Worker" && !sp.typeOnly)
          direct.add(sp.alias ?? sp.name);
    }
  }
  return { direct, namespaces };
}

function isEvalOption(arg: Ref<Expr>): boolean {
  if (arg.kind !== "object") return false;
  for (const p of arg.props) {
    if (
      p.kind === "property" &&
      typeof p.key === "string" &&
      p.key === "eval" &&
      p.value.kind === "bool" &&
      p.value.value === true
    )
      return true;
  }
  return false;
}

function isNodeWorkerCallee(
  callee: Ref<Expr>,
  direct: Ref<Set<string>>,
  namespaces: Ref<Set<string>>,
): boolean {
  if (callee.kind === "ident") return direct.has(callee.name);
  if (
    callee.kind === "member" &&
    callee.object.kind === "ident" &&
    callee.name === "Worker"
  )
    return namespaces.has(callee.object.name);
  return false;
}

// The literal module paths a file's `new Worker("./file.fsh", ...)` calls name, skipping
// `{ eval: true }` calls (which the runtime constructor refuses with a TypeError).
export function nodeWorkerCalls(statements: Ref<Stmt[]>): WorkerCall[] {
  const { direct, namespaces } = nodeWorkerConstructors(statements);
  let calls: WorkerCall[] = [];
  if (direct.size === 0 && namespaces.size === 0) return calls;
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of !== "expr" || x.node.kind !== "new") return;
    if (!isNodeWorkerCallee(x.node.callee, direct, namespaces)) return;
    if (x.node.args === null || x.node.args!.length === 0) return;
    const first: Ref<Expr> = x.node.args![0]!;
    if (first.kind !== "string") return;
    if (first.value.startsWith("__fish_worker:")) return;
    if (x.node.args!.length >= 2 && isEvalOption(x.node.args![1]!)) return;
    calls.push({ path: first.value, start: x.node.start, end: x.node.end });
  });
  return calls;
}

// Rewrites each `new Worker("./file.fsh", ...)` into `new Worker("__fish_worker:<n>", ...)` and
// adds a side-effect import of `"./file.fsh"` so the loader compiles the worker module into the
// binary.
export function lowerNodeWorkers(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  calls: Ref<WorkerCall[]>,
  numbers: Ref<usize[]>,
): void {
  const { direct, namespaces } = nodeWorkerConstructors(statements);
  let imports: Stmt[] = [];
  let imported = new Set<usize>();
  let rewrites = new Rewrites();
  let byStart = new Map<usize, usize>();
  for (let i: usize = 0; i < calls.length; i++) byStart.set(calls[i]!.start, i);
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of !== "expr" || x.node.kind !== "new") return;
    const expr = x.node;
    if (!isNodeWorkerCallee(expr.callee, direct, namespaces)) return;
    const at = byStart.get(expr.start);
    if (at === undefined) return;
    const n = numbers[at!]!;
    const c: Ref<WorkerCall> = calls[at!]!;
    if (!imported.has(n)) {
      imported.add(n);
      const made: Stmt = {
        id: nextId(ids),
        kind: "import",
        typeOnly: false,
        defer: false,
        default: undefined,
        namespace: undefined,
        named: [],
        module: c.path,
        attributes: undefined,
        start: c.start,
        end: c.end,
      };
      imports.push(made);
    }
    let args: Expr[] = [
      {
        id: nextId(ids),
        kind: "string",
        value: `__fish_worker:${n}`,
        start: c.start,
        end: c.end,
      },
    ];
    if (expr.args !== null) {
      for (let i: usize = 1; i < expr.args!.length; i++)
        args.push(cloneExpr(expr.args![i]!));
    }
    rewrites.replace(expr, {
      id: nextId(ids),
      kind: "new",
      callee: cloneExpr(expr.callee),
      typeArgs: expr.typeArgs.map((t) => cloneTypeNode(t)),
      args,
      start: expr.start,
      end: expr.end,
    });
  });
  if (imports.length === 0) return;
  rebuiltStmts(statements, rewrites);
  while (imports.length > 0) statements.unshift(imports.pop()!);
}

// Finds the entry function of a node:worker_threads worker module (`worker` first, else `main`).
export function findNodeWorkerEntry(
  statements: Ref<Stmt[]>,
  mod: usize,
  num: usize,
): NodeWorkerEntry | undefined {
  let mainEntry: NodeWorkerEntry | undefined = undefined;
  for (const s of statements) {
    const f: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (f.kind !== "function" || f.body === undefined) continue;
    if (f.name === "worker")
      return {
        num,
        mod,
        name: f.name,
        async: f.async,
        params: f.params.length,
      };
    if (f.name === "main" && mainEntry === undefined)
      mainEntry = {
        num,
        mod,
        name: f.name,
        async: f.async,
        params: f.params.length,
      };
  }
  return mainEntry;
}

// Prepends node:worker_threads child dispatch to the entry's `main`.
/** @throws {CompileError} */
export function startNodeWorkers(
  ids: Mut<Ids>,
  entry: Mut<Stmt[]>,
  workers: Ref<NodeWorkerEntry[]>,
  std: usize,
): void {
  let to = new Map<string, string>([
    ["__nodeWorkerNumber", `__nodeWorkerNumber-fsh${std}`],
    ["__runNodeWorker", `__runNodeWorker-fsh${std}`],
    ["__runNodeWorkerSync", `__runNodeWorkerSync-fsh${std}`],
    ["__runNodeWorkerPort", `__runNodeWorkerPort-fsh${std}`],
    ["__runNodeWorkerPortSync", `__runNodeWorkerPortSync-fsh${std}`],
    ["__noNodeWorker", `__noNodeWorker-fsh${std}`],
  ]);
  let lines: string[] = [];
  for (let n: usize = 0; n < workers.length; n++) {
    const w: Ref<NodeWorkerEntry> = workers[n]!;
    const runner =
      w.params === 0
        ? w.async
          ? "__runNodeWorker"
          : "__runNodeWorkerSync"
        : w.async
          ? "__runNodeWorkerPort"
          : "__runNodeWorkerPortSync";
    lines.push(
      `  if (__nodeWorkerNumber() === ${w.num}) await ${runner}(__nworker${n});\n`,
    );
    to.set(`__nworker${n}`, `${w.name}-fsh${w.mod}`);
  }
  let made = parse(
    `async function main() {\n${lines.join("")}  __noNodeWorker();\n}\n`,
    ids,
  );
  renameIn(ids, made, (name) => to.get(name));
  let rewrites = new Rewrites();
  for (const s of entry) {
    const f: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (f.kind !== "function" || f.name !== "main" || f.body === undefined)
      continue;
    if (!f.async)
      throw catalogued("E0801", "modules.workerMain", [], f.start, f.end);
    let started = cloneStmt(f);
    const head: Ref<Stmt> = made[0]!;
    if (started.kind === "function" && head.kind === "function") {
      let body: Stmt[] = [];
      for (const d of head.body!) body.push(cloneStmt(d));
      for (const d of f.body!) body.push(cloneStmt(d));
      started.body = body;
    }
    rewrites.replaceStmt(f, started);
  }
  rebuiltStmts(entry, rewrites);
}
