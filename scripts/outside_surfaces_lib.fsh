// Pure inventory, classification, ceiling-check, CLI-arg, and reporting helpers for
// auditing non-Fish outside surface files across the repository.
import { resolve } from "std:path";

export type SurfaceCategory =
  | "generated"
  | "bootstrap"
  | "host-adapter"
  | "reference"
  | "ignored"
  | "unexpected";

export type GeneratedRule = {
  path: string;
  generator: string;
};

export type HostAdapterRule = {
  path: string;
  maxLines: usize;
  note: string;
};

export type ReferenceRule = {
  path: string;
  note: string;
};

export type PathWithLines = {
  path: string;
  lines: usize;
};

export type SurfaceEntry = {
  path: string;
  category: SurfaceCategory;
  detail: string;
  lines: usize;
  maxLines: usize;
  ceilingExceeded: boolean;
};

export type AuditSummary = {
  entries: SurfaceEntry[];
  generatedCount: usize;
  bootstrapCount: usize;
  hostAdapterCount: usize;
  referenceCount: usize;
  unexpected: SurfaceEntry[];
  overCeiling: SurfaceEntry[];
};

export type OutsideSurfacesArgs = {
  checkGenerators: boolean;
  json: boolean;
  fishc: string;
};

export type GeneratorCheck = {
  name: string;
  script: string;
  args: string[];
  usesFishcFlag: boolean;
};

export type GeneratorCheckResult = {
  name: string;
  script: string;
  ok: boolean;
  detail: string;
};

const AUDITED_EXTENSIONS: string[] = [
  ".sh",
  ".rb",
  ".py",
  ".js",
  ".mjs",
  ".cjs",
  ".ts",
  ".tsx",
  ".jsx",
];

const IGNORED_PREFIXES: string[] = [
  "tests/",
  "vendor/",
  "benchmarks/",
  "docs/",
  "examples/",
];

const GENERATED_RULES: GeneratedRule[] = [
  { path: "Formula/fishc.rb", generator: "scripts/formula.fsh" },
  { path: "bun/dist/core.d.ts", generator: "scripts/surfaces.fsh" },
  { path: "bun/dist/core.js", generator: "scripts/surfaces.fsh" },
  {
    path: "editors/tree-sitter-fsh/grammar.js",
    generator: "scripts/grammargen.fsh",
  },
  {
    path: "editors/vscode/dist/debug.core.d.ts",
    generator: "scripts/surfaces.fsh",
  },
  {
    path: "editors/vscode/dist/debug.core.mjs",
    generator: "scripts/surfaces.fsh",
  },
  {
    path: "editors/vscode/dist/extension.core.d.ts",
    generator: "scripts/surfaces.fsh",
  },
  {
    path: "editors/vscode/dist/extension.core.mjs",
    generator: "scripts/surfaces.fsh",
  },
  {
    path: "playground/public/playground.core.d.ts",
    generator: "scripts/surfaces.fsh",
  },
  {
    path: "playground/public/playground.core.js",
    generator: "scripts/surfaces.fsh",
  },
  {
    path: "playground/public/worker.core.d.ts",
    generator: "scripts/surfaces.fsh",
  },
  {
    path: "playground/public/worker.core.js",
    generator: "scripts/surfaces.fsh",
  },
  { path: "setup-fish/dist/core.d.ts", generator: "scripts/actions.fsh" },
  { path: "setup-fish/dist/core.js", generator: "scripts/actions.fsh" },
  { path: "src/runtime/fish_lldb.py", generator: "scripts/lldbgen.fsh" },
  { path: "study/public/study.core.d.ts", generator: "scripts/surfaces.fsh" },
  { path: "study/public/study.core.js", generator: "scripts/surfaces.fsh" },
  { path: "survey-fish/dist/core.d.ts", generator: "scripts/actions.fsh" },
  { path: "survey-fish/dist/core.js", generator: "scripts/actions.fsh" },
];

const BOOTSTRAP_RULES: ReferenceRule[] = [
  { path: "install.sh", note: "installer before fishc exists" },
  {
    path: "scripts/bootstrap.sh",
    note: "stage 0 bootstrap before fishc exists",
  },
];

const HOST_ADAPTER_RULES: HostAdapterRule[] = [
  { path: "bun/index.ts", maxLines: 70, note: "Bun plugin loader bridge" },
  { path: "bun/preload.ts", maxLines: 20, note: "Bun preload entry" },
  {
    path: "editors/vscode/debug.js",
    maxLines: 150,
    note: "VS Code debug adapter host bridge",
  },
  {
    path: "editors/vscode/extension.js",
    maxLines: 230,
    note: "VS Code extension activation host bridge",
  },
  {
    path: "editors/vscode/tests.js",
    maxLines: 600,
    note: "VS Code Test Explorer host bridge",
  },
  {
    path: "playground/public/playground.js",
    maxLines: 130,
    note: "playground DOM host bridge",
  },
  {
    path: "playground/public/worker.js",
    maxLines: 50,
    note: "playground Web Worker host bridge",
  },
  {
    path: "setup-fish/dist/index.js",
    maxLines: 90,
    note: "setup-fish GitHub Action Node host bridge",
  },
  {
    path: "study/public/study.js",
    maxLines: 145,
    note: "study page DOM host bridge",
  },
  {
    path: "survey-fish/dist/index.js",
    maxLines: 85,
    note: "survey-fish GitHub Action Node host bridge",
  },
];

const REFERENCE_RULES: ReferenceRule[] = [
  {
    path: "editors/verify-queries.sh",
    note: "tree-sitter query verification wrapper",
  },
  {
    path: "editors/verify.py",
    note: "tree-sitter query and editor config verifier",
  },
  {
    path: "editors/vscode/test/tests.test.js",
    note: "VS Code Test Explorer Node test suite",
  },
  {
    path: "src/std/builtins.d.ts",
    note: "TypeScript declaration preamble for fishc dts",
  },
];

export function normalizeRepoPath(path: string): string {
  let normalized = path.replace(/\\/g, "/");
  while (normalized.startsWith("./")) {
    normalized = normalized.slice(2);
  }
  return normalized;
}

export function isAuditedExtension(path: string): boolean {
  const lowered = normalizeRepoPath(path).toLowerCase();
  for (let i: usize = 0; i < AUDITED_EXTENSIONS.length; i++) {
    if (lowered.endsWith(AUDITED_EXTENSIONS[i]!)) return true;
  }
  return false;
}

export function resolveFishcPath(fishc: string, cwd: string): string {
  if (fishc.includes("/") || fishc.includes("\\")) {
    return resolve(cwd, fishc);
  }
  return fishc;
}

export function splitNulPaths(raw: string): string[] {
  let out: string[] = [];
  for (const entry of raw.split("\0")) {
    if (entry !== "") out.push(entry);
  }
  return out;
}

export function isIgnoredPath(path: string): boolean {
  const normalized = normalizeRepoPath(path);
  for (let i: usize = 0; i < IGNORED_PREFIXES.length; i++) {
    if (normalized.startsWith(IGNORED_PREFIXES[i]!)) return true;
  }
  if (
    normalized.startsWith("src/runtime/") &&
    (normalized.endsWith(".c") ||
      normalized.endsWith(".cpp") ||
      normalized.endsWith(".h"))
  ) {
    return true;
  }
  return !isAuditedExtension(normalized);
}

export function classifyPath(path: string): SurfaceEntry {
  const normalized = normalizeRepoPath(path);
  if (isIgnoredPath(normalized)) {
    return {
      path: normalized,
      category: "ignored",
      detail: "",
      lines: 0,
      maxLines: 0,
      ceilingExceeded: false,
    };
  }
  for (const r of GENERATED_RULES) {
    if (r.path === normalized) {
      return {
        path: normalized,
        category: "generated",
        detail: r.generator,
        lines: 0,
        maxLines: 0,
        ceilingExceeded: false,
      };
    }
  }
  for (const r of BOOTSTRAP_RULES) {
    if (r.path === normalized) {
      return {
        path: normalized,
        category: "bootstrap",
        detail: r.note,
        lines: 0,
        maxLines: 0,
        ceilingExceeded: false,
      };
    }
  }
  for (const r of HOST_ADAPTER_RULES) {
    if (r.path === normalized) {
      return {
        path: normalized,
        category: "host-adapter",
        detail: r.note,
        lines: 0,
        maxLines: r.maxLines,
        ceilingExceeded: false,
      };
    }
  }
  for (const r of REFERENCE_RULES) {
    if (r.path === normalized) {
      return {
        path: normalized,
        category: "reference",
        detail: r.note,
        lines: 0,
        maxLines: 0,
        ceilingExceeded: false,
      };
    }
  }
  return {
    path: normalized,
    category: "unexpected",
    detail: "unclassified non-Fish surface file",
    lines: 0,
    maxLines: 0,
    ceilingExceeded: false,
  };
}

export function countFileLines(content: string): usize {
  if (content === "") return 0;
  let count: usize = 0;
  for (let i: usize = 0; i < content.length; i++) {
    if (content.charCodeAt(i) === 10) count += 1;
  }
  if (!content.endsWith("\n")) count += 1;
  return count;
}

export function evaluateEntry(path: string, lineCount: usize): SurfaceEntry {
  const base = classifyPath(path);
  const exceeded =
    base.category === "host-adapter" && lineCount > base.maxLines;
  return {
    path: base.path,
    category: base.category,
    detail: base.detail,
    lines: lineCount,
    maxLines: base.maxLines,
    ceilingExceeded: exceeded,
  };
}

export function auditFiles(items: Ref<PathWithLines[]>): AuditSummary {
  let entries: SurfaceEntry[] = [];
  let unexpected: SurfaceEntry[] = [];
  let overCeiling: SurfaceEntry[] = [];
  let generatedCount: usize = 0;
  let bootstrapCount: usize = 0;
  let hostAdapterCount: usize = 0;
  let referenceCount: usize = 0;

  for (let i: usize = 0; i < items.length; i++) {
    const item: Ref<PathWithLines> = items[i]!;
    const entry = evaluateEntry(item.path, item.lines);
    if (entry.category === "ignored") continue;
    entries.push({
      path: entry.path,
      category: entry.category,
      detail: entry.detail,
      lines: entry.lines,
      maxLines: entry.maxLines,
      ceilingExceeded: entry.ceilingExceeded,
    });
    if (entry.category === "generated") {
      generatedCount += 1;
    } else if (entry.category === "bootstrap") {
      bootstrapCount += 1;
    } else if (entry.category === "host-adapter") {
      hostAdapterCount += 1;
      if (entry.ceilingExceeded) {
        overCeiling.push({
          path: entry.path,
          category: entry.category,
          detail: entry.detail,
          lines: entry.lines,
          maxLines: entry.maxLines,
          ceilingExceeded: entry.ceilingExceeded,
        });
      }
    } else if (entry.category === "reference") {
      referenceCount += 1;
    } else if (entry.category === "unexpected") {
      unexpected.push({
        path: entry.path,
        category: entry.category,
        detail: entry.detail,
        lines: entry.lines,
        maxLines: entry.maxLines,
        ceilingExceeded: entry.ceilingExceeded,
      });
    }
  }

  return {
    entries,
    generatedCount,
    bootstrapCount,
    hostAdapterCount,
    referenceCount,
    unexpected,
    overCeiling,
  };
}

export function defaultGeneratorChecks(): GeneratorCheck[] {
  return [
    {
      name: "surfaces",
      script: "scripts/surfaces.fsh",
      args: ["--check"],
      usesFishcFlag: true,
    },
    {
      name: "actions",
      script: "scripts/actions.fsh",
      args: ["--check"],
      usesFishcFlag: true,
    },
    {
      name: "grammargen",
      script: "scripts/grammargen.fsh",
      args: ["--check"],
      usesFishcFlag: false,
    },
    {
      name: "lldbgen",
      script: "scripts/lldbgen.fsh",
      args: ["--check"],
      usesFishcFlag: false,
    },
    {
      name: "formula",
      script: "scripts/formula.fsh",
      args: ["--check"],
      usesFishcFlag: false,
    },
  ];
}

export function parseOutsideSurfacesArgs(
  args: Ref<string[]>,
  defaultFishc: string,
): OutsideSurfacesArgs throws Error {
  let checkGenerators = false;
  let json = false;
  let fishc = defaultFishc === "" ? "fishc" : defaultFishc;

  for (let i: usize = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === "--check-generators") {
      checkGenerators = true;
    } else if (arg === "--json") {
      json = true;
    } else if (arg === "--fishc") {
      if (i + 1 >= args.length) {
        throw new Error("missing value for --fishc");
      }
      i += 1;
      const val = args[i]!;
      if (val === "" || val.startsWith("--")) {
        throw new Error(`invalid value for --fishc: ${val}`);
      }
      fishc = val;
    } else {
      throw new Error(`unknown argument: ${arg}`);
    }
  }

  return { checkGenerators, json, fishc };
}

export function auditPassed(
  summary: Ref<AuditSummary>,
  genResults: Ref<GeneratorCheckResult[]>,
): boolean {
  if (summary.unexpected.length > 0) return false;
  if (summary.overCeiling.length > 0) return false;
  for (let i: usize = 0; i < genResults.length; i++) {
    if (!genResults[i]!.ok) return false;
  }
  return true;
}

export function formatTextReport(
  summary: Ref<AuditSummary>,
  genResults: Ref<GeneratorCheckResult[]>,
): string {
  let lines: string[] = [];
  lines.push(
    `outside-surfaces: ${summary.generatedCount} generated, ${summary.bootstrapCount} bootstrap, ${summary.hostAdapterCount} host-adapter, ${summary.referenceCount} reference, ${summary.unexpected.length} unexpected, ${summary.overCeiling.length} over-ceiling`,
  );

  for (let i: usize = 0; i < summary.unexpected.length; i++) {
    const u: Ref<SurfaceEntry> = summary.unexpected[i]!;
    lines.push(`FAIL unexpected: ${u.path} (${u.detail})`);
  }

  for (let i: usize = 0; i < summary.overCeiling.length; i++) {
    const o: Ref<SurfaceEntry> = summary.overCeiling[i]!;
    lines.push(
      `FAIL ceiling: ${o.path} has ${o.lines} lines (max ${o.maxLines})`,
    );
  }

  for (let i: usize = 0; i < genResults.length; i++) {
    const g: Ref<GeneratorCheckResult> = genResults[i]!;
    if (g.ok) {
      lines.push(`ok generator ${g.name} (${g.script})`);
    } else {
      lines.push(`FAIL generator ${g.name} (${g.script}): ${g.detail}`);
    }
  }

  if (auditPassed(summary, genResults)) {
    lines.push("OK outside surfaces verified");
  }
  return lines.join("\n");
}

function entryToJson(entry: Ref<SurfaceEntry>): string {
  return `{"path":${JSON.stringify(entry.path)},"category":${JSON.stringify(entry.category)},"detail":${JSON.stringify(entry.detail)},"lines":${entry.lines},"maxLines":${entry.maxLines},"ceilingExceeded":${entry.ceilingExceeded ? "true" : "false"}}`;
}

function generatorResultToJson(res: Ref<GeneratorCheckResult>): string {
  return `{"name":${JSON.stringify(res.name)},"script":${JSON.stringify(res.script)},"ok":${res.ok ? "true" : "false"},"detail":${JSON.stringify(res.detail)}}`;
}

export function formatJsonReport(
  summary: Ref<AuditSummary>,
  genResults: Ref<GeneratorCheckResult[]>,
): string {
  let entryJson: string[] = [];
  for (let i: usize = 0; i < summary.entries.length; i++) {
    entryJson.push(entryToJson(summary.entries[i]!));
  }
  let unexpectedJson: string[] = [];
  for (let i: usize = 0; i < summary.unexpected.length; i++) {
    unexpectedJson.push(JSON.stringify(summary.unexpected[i]!.path));
  }
  let overCeilingJson: string[] = [];
  for (let i: usize = 0; i < summary.overCeiling.length; i++) {
    overCeilingJson.push(entryToJson(summary.overCeiling[i]!));
  }
  let genJson: string[] = [];
  for (let i: usize = 0; i < genResults.length; i++) {
    genJson.push(generatorResultToJson(genResults[i]!));
  }
  const ok = auditPassed(summary, genResults) ? "true" : "false";
  return `{"ok":${ok},"counts":{"generated":${summary.generatedCount},"bootstrap":${summary.bootstrapCount},"hostAdapter":${summary.hostAdapterCount},"reference":${summary.referenceCount},"unexpected":${summary.unexpected.length},"overCeiling":${summary.overCeiling.length}},"unexpected":[${unexpectedJson.join(",")}],"overCeiling":[${overCeilingJson.join(",")}],"generators":[${genJson.join(",")}],"entries":[${entryJson.join(",")}]}`;
}
