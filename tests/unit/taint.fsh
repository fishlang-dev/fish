// What the request data check takes for code: std's parameters named as SINK_PARAMS names them.
import { newCompilation } from "../../src/compilation.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse, type Param, type Stmt } from "../../src/parser.fsh";
import { STD_MODULES } from "../../src/std.fsh";
import { SINK_PARAMS } from "../../src/taint.fsh";
import { same } from "./support.fsh";

// The text a program gives the modules that run SQL or a program, that isn't run as code: bound,
// quoted, refused unless it is an identifier, or a program's own argument. A parameter missing here
// that does hold SQL or a shell's command is to be named as one, not added.
const PLAIN = new Map<string, string[]>([
  ["admin", ["name", "s", "tableName"]],
  ["child_process", ["args", "chunk", "command", "file", "signal"]],
  [
    "postgres",
    [
      "channel",
      "cron",
      "error",
      "lsn",
      "name",
      "payload",
      "queue",
      "repeatKey",
      "slot",
      "table",
      "url",
    ],
  ],
  ["mysql", ["cron", "error", "name", "payload", "queue", "repeatKey", "url"]],
  [
    "sqlite",
    [
      "cron",
      "error",
      "name",
      "path",
      "payload",
      "queue",
      "repeatKey",
      "rows",
      "source",
      "spec",
      "targetPath",
    ],
  ],
  ["migrations", ["dir"]],
  ["query", ["cursor"]],
  ["session", ["id", "name", "secret", "signed", "table", "value", "values"]],
  [
    "cli",
    [
      "choices",
      "home",
      "initial",
      "message",
      "name",
      "platform",
      "rows",
      "target",
      "text",
    ],
  ],
  ["services", ["image"]],
  [
    "embedded_store",
    [
      "code",
      "endKey",
      "indexName",
      "key",
      "message",
      "path",
      "prefix",
      "startKey",
      "tableName",
      "v",
      "value",
    ],
  ],
  ["sqlite_fish", ["alias", "colNames", "message", "name", "path", "v", "values"]],
  ["git", ["dir", "fromRef", "message", "path", "paths", "ref", "toRef"]],
  [
    "Bun",
    [
      "algorithm",
      "chunk",
      "cmd",
      "command",
      "data",
      "destination",
      "directory",
      "hash",
      "input",
      "name",
      "options",
      "password",
      "path",
      "signal",
      "variables",
    ],
  ],
]);

test("std's parameters holding SQL or a shell's command are named as such", () => {
  let found: string[] = [];
  for (const [module, src] of Object.entries(STD_MODULES)) {
    if (!/\bsql\b|\b(?:bunSpawn|processSpawn|spawnSync)\(/.test(src)) continue;
    const program = parsed(module, src);
    const aliased = aliases(program);
    const plain = PLAIN.get(module) ?? [];
    for (const s of program) {
      const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
      if (d.kind !== "function" && d.kind !== "class") continue;
      const name = d.name ?? "";
      if (s.kind !== "export" && !aliased.includes(name)) continue;
      if (name.startsWith("__")) continue;
      if (d.kind === "function")
        unlisted(src, module, name, d.params, plain, found);
      else
        for (const m of d.members)
          if (
            m.kind === "method" &&
            typeof m.name === "string" &&
            !m.name.startsWith("__") &&
            !m.modifiers.includes("private")
          )
            unlisted(src, module, `${name}.${m.name}`, m.params, plain, found);
    }
  }
  same(found.join("\n"), "", "parameters to name or list");
});

function parsed(module: string, src: string): Stmt[] {
  try {
    let compilation = newCompilation(cachedSession());
    return parse(src, compilation.ids);
  } catch (e) {
    assert(false, `${module}: ${e.message}`);
    return [];
  }
}

function aliases(program: Ref<Stmt[]>): string[] {
  let out: string[] = [];
  for (const s of program)
    if (s.kind === "exportNamed")
      for (const x of s.specifiers) out.push(x.name.clone());
  return out;
}

function unlisted(
  src: string,
  module: string,
  owner: string,
  params: Ref<Param[]>,
  plain: Ref<string[]>,
  found: Mut<string[]>,
): void {
  for (const p of params) {
    if (p.pattern.kind !== "ident" || p.type === undefined) continue;
    const name = p.pattern.name;
    const type = src.slice(p.type!.start as i64, p.type!.end as i64);
    if (!/\bstring\b/.test(type) || SINK_PARAMS.has(name)) continue;
    if (!plain.includes(name)) found.push(`${module}: ${owner}(${name})`);
  }
}
