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

// The names a file imports std:worker's spawnWorker under.
function spawners(statements: Ref<Stmt[]>): Set<string> {
  let names = new Set<string>();
  for (const s of statements) {
    if (
      s.kind !== "import" ||
      s.module !== "std:worker" ||
      s.named === undefined
    )
      continue;
    for (const sp of s.named!)
      if (sp.name === "spawnWorker" && !sp.typeOnly)
        names.add(sp.alias ?? sp.name);
  }
  return names;
}

// The paths a file's spawnWorker calls name, in the order lowerWorkerSpawns meets them; a call
// whose path isn't a string literal is refused.
/** @throws {CompileError} */
export function workerCalls(statements: Ref<Stmt[]>): WorkerCall[] {
  const names = spawners(statements);
  let calls: WorkerCall[] = [];
  if (names.size === 0) return calls;
  let refused: WorkerCall[] = [];
  walk({ of: "stmts", node: statements }, (x) => {
    if (x.of !== "expr" || x.node.kind !== "call") return;
    const callee: Ref<Expr> = x.node.callee;
    if (callee.kind !== "ident" || !names.has(callee.name)) return;
    if (x.node.args.length === 1) {
      const first: Ref<Expr> = x.node.args[0]!;
      if (first.kind === "string") {
        calls.push({ path: first.value, start: x.node.start, end: x.node.end });
        return;
      }
    }
    refused.push({ path: "", start: x.node.start, end: x.node.end });
  });
  if (refused.length > 0)
    throw catalogued(
      "E0801",
      "modules.workerPath",
      [],
      refused[0]!.start,
      refused[0]!.end,
    );
  return calls;
}

// Each call to `spawnWorker<Send, Receive>(path)` becomes `spawnWorker<Send, Receive>(n, w)`, `n`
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
    rewrites.replace(call, {
      id: nextId(ids),
      kind: "call",
      callee: cloneExpr(callee),
      typeArgs: call.typeArgs.map((t) => cloneTypeNode(t)),
      args: [number, entry],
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
