// `fishc env`: settings reference from `loadEnv<T>()` / `liveEnv<T>()` types and direct or
// computed `process.env` / `Bun.env` reads, as text, JSON or `.env.example`, with `--check`.
import { mkdirSync, writeFileSync } from "std:fs";
import { join, resolve } from "std:path";
import { commandNamed, flagsOf, helpOf } from "../../src/commands.fsh";
import { newCompilation, newSession } from "../../src/compilation.fsh";
import {
  checkEnvFile,
  envReport,
  formatEnvDotenv,
  formatEnvJson,
  formatEnvText,
  resolveEnvFormat,
  type EnvReport,
  type EnvVariable,
} from "../../src/envref.fsh";
import { load } from "../../src/modules.fsh";
import { removed, same, scratch, write } from "./support.fsh";

function analyzeProject(files: [string, string][], entryName: string = "main.fsh"): {
  dir: string;
  report: EnvReport;
} {
  const dir = scratch("fish-envref-");
  for (const [name, content] of files) {
    const full = join(dir, name);
    const slash = name.lastIndexOf("/");
    if (slash > 0) {
      try {
        mkdirSync(join(dir, name.slice(0, slash)), { recursive: true });
      } catch (e) {
        assert(false, `can't mkdir: ${e.message}`);
      }
    }
    write(full, content);
  }
  const entryPath = resolve(join(dir, entryName));
  let compilation = newCompilation(newSession());
  try {
    const loaded = load(compilation, entryPath);
    const report = envReport(loaded, dir);
    return { dir, report };
  } catch (e) {
    removed(dir);
    assert(false, `load failed: ${(e as { message: string }).message}`);
    return {
      dir,
      report: { entry: "", variables: [], processEnv: [], unseen: [] },
    };
  }
}

test("commands.fsh registers fishc env with format, json, out and check flags", () => {
  const cmd = commandNamed("env");
  assert(cmd !== undefined, "env command should be registered");
  const help = helpOf("env")!;
  assert(help.includes("fishc env"), `help should mention fishc env: ${help}`);
  const flags = flagsOf("env");
  assert(flags.includes("--format"), "flags include --format");
  assert(flags.includes("--json"), "flags include --json");
  assert(flags.includes("--out"), "flags include --out");
  assert(flags.includes("-o"), "flags include -o");
  assert(flags.includes("--check"), "flags include --check");
});

test("resolveEnvFormat picks the right format and rejects conflicts", () => {
  same(resolveEnvFormat(undefined, false, undefined, false).format ?? "", "text", "default text");
  same(resolveEnvFormat(undefined, true, undefined, false).format ?? "", "json", "--json");
  same(resolveEnvFormat("json", false, undefined, false).format ?? "", "json", "--format json");
  same(resolveEnvFormat("dotenv", false, undefined, false).format ?? "", "dotenv", "--format dotenv");
  same(resolveEnvFormat("env", false, undefined, false).format ?? "", "dotenv", "--format env");
  same(resolveEnvFormat(undefined, false, ".env.example", false).format ?? "", "dotenv", "--out .env.example");
  same(resolveEnvFormat(undefined, false, undefined, true).format ?? "", "dotenv", "--check default dotenv");
  same(resolveEnvFormat("json", false, ".env.example", true).format ?? "", "json", "explicit --format wins");
  assert(
    resolveEnvFormat("text", true, undefined, false).error !== undefined,
    "--json + --format text should error",
  );
  assert(
    resolveEnvFormat("yaml", false, undefined, false).error !== undefined,
    "unknown format should error",
  );
});

test("loadEnv extracts required, optional, defaults, doc comments and imported config types", () => {
  const { dir, report } = analyzeProject([
    [
      "config.fsh",
      `export type Config = {
  /** HTTP port to listen on. */
  PORT: u16;
  /** Database connection URL. */
  DATABASE_URL: string;
  /**
   * Log level override.
   * @default info
   */
  LOG_LEVEL?: string;
  /** Enable verbose tracing. */
  DEBUG: boolean | null;
  /** Worker pool size. */
  WORKERS: Option<u16>;
};
`,
    ],
    [
      "main.fsh",
      `import { loadEnv } from "std:env";
import type { Config } from "./config.fsh";

function main(): void {
  const cfg = loadEnv<Config>();
  console.log(String(cfg.PORT));
}
`,
    ],
  ]);

  same(report.entry, "main.fsh", "entry");
  assert(report.variables.length === 5, `expected 5 vars, got ${report.variables.length}`);

  const port: Ref<EnvVariable> = report.variables[0]!;
  same(port.name, "PORT", "PORT name");
  same(port.type, "u16", "PORT type");
  assert(port.required === true, "PORT required");
  same(port.doc, "HTTP port to listen on.", "PORT doc");
  same(port.location.file, "config.fsh", "PORT file");

  const db: Ref<EnvVariable> = report.variables[1]!;
  same(db.name, "DATABASE_URL", "DATABASE_URL name");
  same(db.type, "string", "DATABASE_URL type");
  assert(db.required === true, "DATABASE_URL required");
  same(db.doc, "Database connection URL.", "DATABASE_URL doc");

  const log: Ref<EnvVariable> = report.variables[2]!;
  same(log.name, "LOG_LEVEL", "LOG_LEVEL name");
  same(log.type, "string", "LOG_LEVEL type");
  assert(log.required === false, "LOG_LEVEL optional");
  same(log.doc, "Log level override.", "LOG_LEVEL doc");
  same(log.defaultValue ?? "", "info", "LOG_LEVEL default");

  const dbg: Ref<EnvVariable> = report.variables[3]!;
  same(dbg.name, "DEBUG", "DEBUG name");
  same(dbg.type, "boolean | null", "DEBUG type");
  assert(dbg.required === false, "DEBUG optional via | null");
  same(dbg.doc, "Enable verbose tracing.", "DEBUG doc");

  const workers: Ref<EnvVariable> = report.variables[4]!;
  same(workers.name, "WORKERS", "WORKERS name");
  same(workers.type, "Option<u16>", "WORKERS type");
  assert(workers.required === false, "WORKERS optional via Option<T>");
  same(workers.doc, "Worker pool size.", "WORKERS doc");

  assert(report.processEnv.length === 0, "no direct process.env reads");
  assert(report.unseen.length === 0, "no unseen reads");
  removed(dir);
});

test("direct process.env reads are listed apart and computed reads are listed as unseen", () => {
  const { dir, report } = analyzeProject([
    [
      "main.fsh",
      `import { loadEnv } from "std:env";

type Settings = {
  /** Primary database URL. */
  DATABASE_URL: string;
};

function readDynamic(key: string): string | undefined {
  return process.env[key];
}

function main(): void {
  const s = loadEnv<Settings>();
  const apiKey = process.env.API_KEY ?? "";
  const apiKeyAgain = process.env["API_KEY"] ?? "";
  const port = process.env["PORT"] ?? "3000";
  const bunFlag = Bun.env.BUN_FLAG ?? "";
  const dynamic = readDynamic("OTHER");
  // Writes and deletes should not appear as reads.
  process.env.WRITTEN_ONLY = "1";
  delete process.env.DELETED_ONLY;
  console.log(s.DATABASE_URL, apiKey, apiKeyAgain, port, bunFlag, dynamic ?? "");
}
`,
    ],
  ]);

  assert(report.variables.length === 1, "1 loadEnv variable");
  same(report.variables[0]!.name, "DATABASE_URL", "loadEnv var");

  assert(
    report.processEnv.length === 3,
    `expected 3 direct process.env vars, got ${report.processEnv.length}`,
  );
  same(report.processEnv[0]!.name, "API_KEY", "first direct read");
  assert(
    report.processEnv[0]!.locations.length === 2,
    "API_KEY deduplicated with 2 locations",
  );
  same(report.processEnv[1]!.name, "PORT", "second direct read");
  same(report.processEnv[2]!.name, "BUN_FLAG", "third direct read (Bun.env)");

  assert(
    report.unseen.length === 1,
    `expected 1 unseen read, got ${report.unseen.length}`,
  );
  same(report.unseen[0]!.expression, "process.env[key]", "unseen expr");
  same(report.unseen[0]!.location.file, "main.fsh", "unseen file");
  assert(report.unseen[0]!.location.line === 9, `unseen line: ${report.unseen[0]!.location.line}`);

  removed(dir);
});

test("text, json and dotenv formats and --check verification", () => {
  const { dir, report } = analyzeProject([
    [
      "main.fsh",
      `import { loadEnv } from "std:env";

type Config = {
  /** HTTP port. */
  PORT: u16;
  /**
   * Optional host.
   * @default 127.0.0.1
   */
  HOST?: string;
  /** Optional debug flag. */
  DEBUG?: boolean;
};

function main(): void {
  const c = loadEnv<Config>();
  const token = process.env.API_TOKEN ?? "";
  const k = "DYNAMIC";
  const v = process.env[k] ?? "";
  console.log(String(c.PORT), token, v);
}
`,
    ],
  ]);

  const text = formatEnvText(report);
  assert(text.includes("Environment variables (loadEnv):"), `text header: ${text}`);
  assert(text.includes("PORT") && text.includes("u16") && text.includes("required"), "text PORT");
  assert(text.includes("HOST") && text.includes("optional (default: 127.0.0.1)"), "text HOST default");
  assert(text.includes("Direct process.env reads:") && text.includes("API_TOKEN"), "text processEnv");
  assert(text.includes("Unseen (computed process.env reads):") && text.includes("process.env[k]"), "text unseen");

  const jsonText = formatEnvJson(report);
  try {
    const parsed = JSON.parse(jsonText);
    assert(parsed !== null && typeof parsed === "object", "valid JSON");
  } catch (e) {
    assert(false, `JSON.parse failed: ${e.message}`);
  }
  assert(jsonText.includes('"variables"'), "json has variables");
  assert(jsonText.includes('"processEnv"'), "json has processEnv");
  assert(jsonText.includes('"unseen"'), "json has unseen");

  const dotenv = formatEnvDotenv(report);
  assert(dotenv.includes("# HTTP port. (u16, required)\nPORT="), `dotenv PORT:\n${dotenv}`);
  assert(dotenv.includes("# Optional host. (string, optional, default: 127.0.0.1)\nHOST=127.0.0.1"), `dotenv HOST:\n${dotenv}`);
  assert(dotenv.includes("# Optional debug flag. (boolean, optional)\n# DEBUG="), `dotenv DEBUG:\n${dotenv}`);
  assert(dotenv.includes("# Direct process.env reads\n") && dotenv.includes("# API_TOKEN="), `dotenv processEnv:\n${dotenv}`);
  assert(dotenv.includes("# Unseen (computed process.env reads)\n# unseen: process.env[k]"), `dotenv unseen:\n${dotenv}`);

  // --check on missing file fails with missing=true
  const examplePath = join(dir, ".env.example");
  try {
    const missingRes = checkEnvFile(examplePath, dotenv);
    assert(!missingRes.ok && missingRes.missing, "missing .env.example fails check");

    // --check on up-to-date file passes
    writeFileSync(examplePath, dotenv);
    const okRes = checkEnvFile(examplePath, dotenv);
    assert(okRes.ok && !okRes.missing, "up-to-date .env.example passes check");

    // --check on stale file fails with missing=false
    writeFileSync(examplePath, "PORT=8080\n");
    const staleRes = checkEnvFile(examplePath, dotenv);
    assert(!staleRes.ok && !staleRes.missing, "stale .env.example fails check");
  } catch (e) {
    assert(false, `checkEnvFile/write failed: ${e.message}`);
  }

  removed(dir);
});

test("multi-line computed reads and embedded newlines cannot inject lines into .env.example", () => {
  const { dir, report } = analyzeProject([
    [
      "main.fsh",
      `import { loadEnv } from "std:env";

type Config = {
  /** Doc for first field. */
  /* Non-doc comment separating an earlier doc comment from SECOND. */
  SECOND: string;
};

function main(): void {
  const c = loadEnv<Config>();
  const prefix = "APP_";
  const suffix = "KEY";
  const dyn = process.env[
    prefix + suffix
  ] ?? "";
  const weird = process.env["A\\nINJECTED=1"] ?? "";
  console.log(c.SECOND, dyn, weird);
}
`,
    ],
  ]);

  // Earlier doc comment separated by a non-doc block comment must not attach to SECOND.
  assert(report.variables.length === 1, "1 loadEnv variable");
  same(report.variables[0]!.doc, "", "non-doc comment blocks earlier doc");

  // Multi-line computed expression is collapsed to a single line.
  assert(report.unseen.length === 1, "1 unseen read");
  assert(
    !report.unseen[0]!.expression.includes("\n"),
    `unseen expr must be single-line: ${report.unseen[0]!.expression}`,
  );

  // Dotenv output must never contain an uncommented injected line.
  const dotenv = formatEnvDotenv(report);
  for (const line of dotenv.split("\n")) {
    assert(
      line === "" || line.startsWith("#") || line === "SECOND=",
      `unexpected uncommented line in .env.example: ${JSON.stringify(line)}`,
    );
  }
  assert(
    dotenv.includes("# A\\nINJECTED=1="),
    `embedded newline in process.env key should be escaped:\n${dotenv}`,
  );
  assert(
    dotenv.includes("# unseen: process.env[ prefix + suffix ]") ||
      dotenv.includes("# unseen: process.env[prefix + suffix]"),
    `multi-line unseen expr should be single-line in dotenv:\n${dotenv}`,
  );

  // Text format keeps unseen line single-line as well.
  const text = formatEnvText(report);
  assert(
    !text.includes("INJECTED=1\n"),
    `text output must escape embedded newline:\n${text}`,
  );

  removed(dir);
});
