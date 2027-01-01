// Pure helpers for the user-program compile-speed benchmark suite:
// deterministic synthetic program generators, corpus discovery, `--timings` parsing,
// budget evaluation, and table / JSON formatting.
import { existsSync } from "std:fs";
import { join } from "std:path";

export type GeneratedFile = {
  path: string;
  content: string;
};

export type CaseBudget = {
  checkMs: f64;
  codegenMs: f64;
  buildMs: f64;
  peakMb: f64;
};

export type BenchmarkSpec = {
  name: string;
  kind: string;
  description: string;
  entry: string;
  corpusPath: string;
  budget: CaseBudget;
};

export type TimingsBreakdown = {
  parseMs: f64;
  checkMs: f64;
  movesMs: f64;
  codegenMs: f64;
  compileMs: f64;
  linkMs: f64;
  totalMs: f64;
};

export type CaseMeasurement = {
  name: string;
  kind: string;
  lines: i64;
  files: i64;
  checkWallMs: f64;
  checkStageMs: f64;
  checkPeakMb: f64;
  buildWallMs: f64;
  codegenStageMs: f64;
  compileStageMs: f64;
  linkStageMs: f64;
  buildPeakMb: f64;
  peakMb: f64;
};

export type BudgetViolation = {
  name: string;
  metric: string;
  actual: f64;
  budget: f64;
  unit: string;
};

export type CaseEvaluation = {
  passed: boolean;
  violations: BudgetViolation[];
};

export type CaseResult = {
  measurement: CaseMeasurement;
  budget: CaseBudget;
  evaluation: CaseEvaluation;
};

export type SuiteReport = {
  fishc: string;
  platform: string;
  release: boolean;
  passed: boolean;
  results: CaseResult[];
};

export type CompileBenchOptions = {
  fishc: string | undefined;
  only: string | undefined;
  check: boolean;
  json: boolean;
  release: boolean;
  noCorpus: boolean;
};

export function parseCompileBenchArgs(
  args: Ref<string[]>,
): CompileBenchOptions throws Error {
  let fishc: string | undefined = undefined;
  let only: string | undefined = undefined;
  let check = false;
  let json = false;
  let release = false;
  let noCorpus = false;

  for (let i: usize = 0; i < args.length; i++) {
    const arg = args[i]!;
    if (arg === "--fishc") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        throw new Error("--fishc requires a path argument");
      }
      fishc = args[i + 1]!.clone();
      i++;
    } else if (arg === "--only") {
      if (i + 1 >= args.length || args[i + 1]!.startsWith("--")) {
        throw new Error("--only requires a benchmark name");
      }
      only = args[i + 1]!.clone();
      i++;
    } else if (arg === "--check") {
      check = true;
    } else if (arg === "--json") {
      json = true;
    } else if (arg === "--release") {
      release = true;
    } else if (arg === "--no-corpus") {
      noCorpus = true;
    } else {
      throw new Error(`unknown argument '${arg}'`);
    }
  }

  return { fishc, only, check, json, release, noCorpus };
}

export function countLines(text: string): i64 {
  if (text.length === 0) return 0;
  let count: i64 = 1;
  for (let i: usize = 0; i < text.length; i++) {
    if (text.charCodeAt(i) === 10) count++;
  }
  if (text.endsWith("\n")) count--;
  return count;
}

// Generates a ~100-line single-file program with simple records, arrays, and functions.
export function generateSmallProgram(): GeneratedFile[] {
  let lines: string[] = [
    "// Synthetic small user program (~100 lines).",
    "type Item = {",
    "  id: i64;",
    "  label: string;",
    "  priceCents: i64;",
    "  quantity: i64;",
    "  taxable: boolean;",
    "};",
    "",
    "type Summary = {",
    "  count: i64;",
    "  subtotal: i64;",
    "  tax: i64;",
    "  total: i64;",
    "};",
    "",
    "function makeItem(id: i64, label: string, priceCents: i64, quantity: i64, taxable: boolean): Item {",
    "  return { id, label, priceCents, quantity, taxable };",
    "}",
    "",
    "function lineTotal(item: Ref<Item>): i64 {",
    "  return item.priceCents * item.quantity;",
    "}",
    "",
    "function lineTax(item: Ref<Item>, rateBps: i64): i64 {",
    "  if (!item.taxable) return 0;",
    "  return (lineTotal(item) * rateBps) / 10000;",
    "}",
    "",
    "function summarize(items: Ref<Item[]>, rateBps: i64): Summary {",
    "  let count: i64 = 0;",
    "  let subtotal: i64 = 0;",
    "  let tax: i64 = 0;",
    "  for (let i: usize = 0; i < items.length; i++) {",
    "    const item: Ref<Item> = items[i]!;",
    "    count += item.quantity;",
    "    subtotal += lineTotal(item);",
    "    tax += lineTax(item, rateBps);",
    "  }",
    "  return { count, subtotal, tax, total: subtotal + tax };",
    "}",
    "",
    "function maxLineTotal(items: Ref<Item[]>): i64 {",
    "  let best: i64 = 0;",
    "  for (let i: usize = 0; i < items.length; i++) {",
    "    const v = lineTotal(items[i]!);",
    "    if (v > best) best = v;",
    "  }",
    "  return best;",
    "}",
    "",
    "function countTaxable(items: Ref<Item[]>): i64 {",
    "  let n: i64 = 0;",
    "  for (let i: usize = 0; i < items.length; i++) {",
    "    if (items[i]!.taxable) n++;",
    "  }",
    "  return n;",
    "}",
    "",
    "function discountCents(summary: Ref<Summary>, threshold: i64): i64 {",
    "  if (summary.subtotal < threshold) return 0;",
    "  return summary.subtotal / 20;",
    "}",
    "",
    "function formatMoney(cents: i64): string {",
    "  const whole = cents / 100;",
    "  const rem = cents % 100;",
    '  const pad = rem < 10 ? "0" : "";',
    "  return `${whole}.${pad}${rem}`;",
    "}",
    "",
    "function buildCatalog(): Item[] {",
    "  let out: Item[] = [];",
    '  out.push(makeItem(1, "notebook", 450, 3, true));',
    '  out.push(makeItem(2, "pencil", 125, 10, true));',
    '  out.push(makeItem(3, "apple", 95, 6, false));',
    '  out.push(makeItem(4, "lamp", 3200, 1, true));',
    '  out.push(makeItem(5, "bread", 380, 2, false));',
    '  out.push(makeItem(6, "folder", 210, 4, true));',
    '  out.push(makeItem(7, "coffee", 1450, 2, false));',
    '  out.push(makeItem(8, "cable", 890, 3, true));',
    "  return out;",
    "}",
    "",
    "function main(): void {",
    "  const items = buildCatalog();",
    "  const summary = summarize(items, 825);",
    "  const discount = discountCents(summary, 5000);",
    "  const best = maxLineTotal(items);",
    "  const taxable = countTaxable(items);",
    "  const finalTotal = summary.total - discount;",
    "  console.log(",
    "    `count=${summary.count} taxable=${taxable} best=${formatMoney(best)} total=${formatMoney(finalTotal)}`,",
    "  );",
    "}",
    "",
  ];
  return [{ path: "main.fsh", content: lines.join("\n") }];
}

// Generates a ~1,000-line multi-file program with classes, tagged unions, and pattern matching.
export function generateMediumProgram(): GeneratedFile[] {
  let files: GeneratedFile[] = [];

  let typesLines: string[] = [
    "// Shared domain types and tagged unions for medium synthetic program.",
    "export type Event =",
    '  | { kind: "created"; id: i64; score: i64; tag: string }',
    '  | { kind: "updated"; id: i64; delta: i64; reason: string }',
    '  | { kind: "flagged"; id: i64; level: i64; note: string }',
    '  | { kind: "closed"; id: i64; code: i64 };',
    "",
    "export type Verdict =",
    '  | { kind: "accept"; weight: i64 }',
    '  | { kind: "review"; priority: i64; label: string }',
    '  | { kind: "reject"; code: i64 };',
    "",
    "export function acceptVerdict(weight: i64): Verdict {",
    '  return { kind: "accept", weight };',
    "}",
    "",
    "export function reviewVerdict(priority: i64, label: string): Verdict {",
    '  return { kind: "review", priority, label };',
    "}",
    "",
    "export function rejectVerdict(code: i64): Verdict {",
    '  return { kind: "reject", code };',
    "}",
    "",
    "export type MetricSnapshot = {",
    "  accepted: i64;",
    "  reviewed: i64;",
    "  rejected: i64;",
    "  totalWeight: i64;",
    "};",
    "",
  ];
  for (let i = 0; i < 12; i++) {
    typesLines.push(`export type RecordKind${i} = {`);
    typesLines.push(`  id: i64;`);
    typesLines.push(`  bucket: i64;`);
    typesLines.push(`  weight: i64;`);
    typesLines.push(`  label: string;`);
    typesLines.push(`};`);
    typesLines.push("");
    typesLines.push(
      `export function makeRecord${i}(id: i64, weight: i64): RecordKind${i} {`,
    );
    typesLines.push(
      `  return { id, bucket: (id + ${i}) % 7, weight: weight + ${i * 3}, label: "rec-${i}" };`,
    );
    typesLines.push(`}`);
    typesLines.push("");
  }
  files.push({ path: "types.fsh", content: typesLines.join("\n") });

  let modelsLines: string[] = [
    "// Class hierarchy and stateful aggregators.",
    'import { type MetricSnapshot, type Verdict } from "./types.fsh";',
    "",
  ];
  for (let c = 0; c < 10; c++) {
    modelsLines.push(`export class Ledger${c} {`);
    modelsLines.push(`  accepted: i64;`);
    modelsLines.push(`  reviewed: i64;`);
    modelsLines.push(`  rejected: i64;`);
    modelsLines.push(`  weight: i64;`);
    modelsLines.push("");
    modelsLines.push(`  constructor(seed: i64) {`);
    modelsLines.push(`    this.accepted = 0;`);
    modelsLines.push(`    this.reviewed = 0;`);
    modelsLines.push(`    this.rejected = 0;`);
    modelsLines.push(`    this.weight = seed + ${c};`);
    modelsLines.push(`  }`);
    modelsLines.push("");
    modelsLines.push(
      `  record(this: Mut<this>, verdict: Ref<Verdict>): void {`,
    );
    modelsLines.push(`    match (verdict) {`);
    modelsLines.push(`      case { kind: "accept", weight } => {`);
    modelsLines.push(`        this.accepted += 1;`);
    modelsLines.push(`        this.weight += weight + ${c};`);
    modelsLines.push(`      },`);
    modelsLines.push(`      case { kind: "review", priority } => {`);
    modelsLines.push(`        this.reviewed += 1;`);
    modelsLines.push(`        this.weight += priority * 2;`);
    modelsLines.push(`      },`);
    modelsLines.push(`      case { kind: "reject", code } => {`);
    modelsLines.push(`        this.rejected += 1;`);
    modelsLines.push(`        this.weight -= code;`);
    modelsLines.push(`      },`);
    modelsLines.push(`    }`);
    modelsLines.push(`  }`);
    modelsLines.push("");
    modelsLines.push(`  snapshot(this: Ref<this>): MetricSnapshot {`);
    modelsLines.push(`    return {`);
    modelsLines.push(`      accepted: this.accepted,`);
    modelsLines.push(`      reviewed: this.reviewed,`);
    modelsLines.push(`      rejected: this.rejected,`);
    modelsLines.push(`      totalWeight: this.weight,`);
    modelsLines.push(`    };`);
    modelsLines.push(`  }`);
    modelsLines.push(`}`);
    modelsLines.push("");
  }
  files.push({ path: "models.fsh", content: modelsLines.join("\n") });

  let matcherLines: string[] = [
    "// Pattern matching classifiers over Event unions.",
    'import { acceptVerdict, rejectVerdict, reviewVerdict, type Event, type Verdict } from "./types.fsh";',
    "",
  ];
  for (let m = 0; m < 14; m++) {
    matcherLines.push(
      `export function classifyEvent${m}(ev: Ref<Event>, bias: i64): Verdict {`,
    );
    matcherLines.push(`  return match (ev) {`);
    matcherLines.push(`    case { kind: "created", score } =>`);
    matcherLines.push(`      score + bias > ${20 + m * 2}`);
    matcherLines.push(`        ? acceptVerdict(score + ${m})`);
    matcherLines.push(`        : reviewVerdict(${m + 1}, "low-score"),`);
    matcherLines.push(`    case { kind: "updated", delta } =>`);
    matcherLines.push(`      delta >= 0`);
    matcherLines.push(`        ? acceptVerdict(delta + bias)`);
    matcherLines.push(`        : rejectVerdict(${m + 10}),`);
    matcherLines.push(`    case { kind: "flagged", level } =>`);
    matcherLines.push(`      level > 3`);
    matcherLines.push(`        ? rejectVerdict(level + ${m})`);
    matcherLines.push(`        : reviewVerdict(level + ${m}, "flagged"),`);
    matcherLines.push(`    case { kind: "closed", code } =>`);
    matcherLines.push(`      code === 0`);
    matcherLines.push(`        ? acceptVerdict(${m + 1})`);
    matcherLines.push(`        : rejectVerdict(code),`);
    matcherLines.push(`  };`);
    matcherLines.push(`}`);
    matcherLines.push("");
  }
  files.push({ path: "matcher.fsh", content: matcherLines.join("\n") });

  let serviceLines: string[] = [
    "// Service pipeline combining classes, unions, and matchers.",
    'import { type Event, type MetricSnapshot, makeRecord0, makeRecord1 } from "./types.fsh";',
    'import { Ledger0, Ledger1, Ledger2, Ledger3, Ledger4 } from "./models.fsh";',
    'import { classifyEvent0, classifyEvent1, classifyEvent2, classifyEvent3, classifyEvent4, classifyEvent5 } from "./matcher.fsh";',
    "",
    "export function buildEvents(n: i64): Event[] {",
    "  let out: Event[] = [];",
    "  for (let i: i64 = 0; i < n; i++) {",
    "    const rem = i % 4;",
    "    if (rem === 0) {",
    '      out.push({ kind: "created", id: i, score: (i * 7) % 50, tag: "init" });',
    "    } else if (rem === 1) {",
    '      out.push({ kind: "updated", id: i, delta: (i % 9) - 3, reason: "sync" });',
    "    } else if (rem === 2) {",
    '      out.push({ kind: "flagged", id: i, level: (i % 5) + 1, note: "audit" });',
    "    } else {",
    '      out.push({ kind: "closed", id: i, code: i % 3 });',
    "    }",
    "  }",
    "  return out;",
    "}",
    "",
    "export function mergeSnapshots(a: Ref<MetricSnapshot>, b: Ref<MetricSnapshot>): MetricSnapshot {",
    "  return {",
    "    accepted: a.accepted + b.accepted,",
    "    reviewed: a.reviewed + b.reviewed,",
    "    rejected: a.rejected + b.rejected,",
    "    totalWeight: a.totalWeight + b.totalWeight,",
    "  };",
    "}",
    "",
    "export function runPipeline(n: i64): MetricSnapshot {",
    "  const events = buildEvents(n);",
    "  let l0 = new Ledger0(1);",
    "  let l1 = new Ledger1(2);",
    "  let l2 = new Ledger2(3);",
    "  let l3 = new Ledger3(4);",
    "  let l4 = new Ledger4(5);",
    "  const r0 = makeRecord0(1, 10);",
    "  const r1 = makeRecord1(2, 20);",
    "  const bias = r0.weight + r1.weight;",
    "  for (let i: usize = 0; i < events.length; i++) {",
    "    const ev: Ref<Event> = events[i]!;",
    "    const v0 = classifyEvent0(ev, bias);",
    "    const v1 = classifyEvent1(ev, bias);",
    "    const v2 = classifyEvent2(ev, bias);",
    "    const v3 = classifyEvent3(ev, bias);",
    "    const v4 = classifyEvent4(ev, bias);",
    "    const v5 = classifyEvent5(ev, bias);",
    "    l0.record(v0);",
    "    l1.record(v1);",
    "    l2.record(v2);",
    "    l3.record(v3);",
    "    l4.record(v4);",
    "    l0.record(v5);",
    "  }",
    "  const s0 = l0.snapshot();",
    "  const s1 = l1.snapshot();",
    "  const s2 = l2.snapshot();",
    "  const s3 = l3.snapshot();",
    "  const s4 = l4.snapshot();",
    "  const m01 = mergeSnapshots(s0, s1);",
    "  const m23 = mergeSnapshots(s2, s3);",
    "  const m0123 = mergeSnapshots(m01, m23);",
    "  return mergeSnapshots(m0123, s4);",
    "}",
    "",
  ];
  files.push({ path: "service.fsh", content: serviceLines.join("\n") });

  let mainLines: string[] = [
    "// Entrypoint for medium synthetic program.",
    'import { runPipeline } from "./service.fsh";',
    "",
    "function main(): void {",
    "  const snap = runPipeline(64);",
    "  console.log(",
    "    `accepted=${snap.accepted} reviewed=${snap.reviewed} rejected=${snap.rejected} weight=${snap.totalWeight}`,",
    "  );",
    "}",
    "",
  ];
  files.push({ path: "main.fsh", content: mainLines.join("\n") });

  return files;
}

// Generates a ~5,000-line multi-module service with domain types, helpers, and routes.
export function generateLargeProgram(): GeneratedFile[] {
  let files: GeneratedFile[] = [];

  let typesLines: string[] = [
    "// Shared service types for large synthetic program.",
    "export type Request = {",
    "  id: i64;",
    "  path: string;",
    "  method: string;",
    "  tenant: i64;",
    "  payloadSize: i64;",
    "  priority: i64;",
    "};",
    "",
    "export type Response = {",
    "  status: i64;",
    "  bytes: i64;",
    "  checksum: i64;",
    "  tag: string;",
    "};",
    "",
    "export type RouteMetric = {",
    "  hits: i64;",
    "  errors: i64;",
    "  totalBytes: i64;",
    "};",
    "",
  ];
  for (let d = 0; d < 20; d++) {
    typesLines.push(`export type DomainEntity${d} = {`);
    typesLines.push(`  id: i64;`);
    typesLines.push(`  tenant: i64;`);
    typesLines.push(`  version: i64;`);
    typesLines.push(`  flags: i64;`);
    typesLines.push(`  name: string;`);
    typesLines.push(`};`);
    typesLines.push("");
  }
  files.push({ path: "types.fsh", content: typesLines.join("\n") });

  const moduleCount = 10;
  for (let m = 0; m < moduleCount; m++) {
    let helperLines: string[] = [
      `// Helper module ${m}.`,
      `import { type Request, type Response, type DomainEntity${m} } from "./types.fsh";`,
      "",
    ];
    for (let f = 0; f < 16; f++) {
      helperLines.push(
        `export function validateReq_${m}_${f}(req: Ref<Request>): boolean {`,
      );
      helperLines.push(`  if (req.id < 0) return false;`);
      helperLines.push(`  if (req.tenant < 0) return false;`);
      helperLines.push(`  const limit: i64 = ${1024 + m * 128 + f * 32};`);
      helperLines.push(`  if (req.payloadSize > limit) return false;`);
      helperLines.push(`  return req.priority >= ${f % 3};`);
      helperLines.push(`}`);
      helperLines.push("");
      helperLines.push(
        `export function computeScore_${m}_${f}(req: Ref<Request>, entity: Ref<DomainEntity${m}>): i64 {`,
      );
      helperLines.push(
        `  let acc: i64 = req.id * ${(f % 5) + 1} + entity.version * ${(m % 4) + 1};`,
      );
      helperLines.push(`  acc += req.payloadSize / 4 + entity.flags;`);
      helperLines.push(`  if (req.tenant === entity.tenant) acc += ${17 + f};`);
      helperLines.push(`  return acc;`);
      helperLines.push(`}`);
      helperLines.push("");
    }
    helperLines.push(
      `export function buildResponse_${m}(status: i64, bytes: i64, checksum: i64): Response {`,
    );
    helperLines.push(`  return { status, bytes, checksum, tag: "mod-${m}" };`);
    helperLines.push(`}`);
    helperLines.push("");
    files.push({
      path: `helpers_${m}.fsh`,
      content: helperLines.join("\n"),
    });

    let routeLines: string[] = [
      `// Route handlers module ${m}.`,
      `import { type Request, type Response, type DomainEntity${m} } from "./types.fsh";`,
      `import {`,
    ];
    for (let f = 0; f < 16; f++) {
      routeLines.push(`  validateReq_${m}_${f},`);
      routeLines.push(`  computeScore_${m}_${f},`);
    }
    routeLines.push(`  buildResponse_${m},`);
    routeLines.push(`} from "./helpers_${m}.fsh";`);
    routeLines.push("");
    for (let f = 0; f < 16; f++) {
      routeLines.push(
        `export function handleRoute_${m}_${f}(req: Ref<Request>): Response {`,
      );
      routeLines.push(`  const entity: DomainEntity${m} = {`);
      routeLines.push(`    id: req.id + ${f},`);
      routeLines.push(`    tenant: req.tenant,`);
      routeLines.push(`    version: ${m + f + 1},`);
      routeLines.push(`    flags: ${(m * 3 + f) % 16},`);
      routeLines.push(`    name: "entity-${m}-${f}",`);
      routeLines.push(`  };`);
      routeLines.push(`  if (!validateReq_${m}_${f}(req)) {`);
      routeLines.push(`    return buildResponse_${m}(400, 0, ${m * 100 + f});`);
      routeLines.push(`  }`);
      routeLines.push(`  const score = computeScore_${m}_${f}(req, entity);`);
      routeLines.push(`  const bytes = req.payloadSize + ${64 + f * 8};`);
      routeLines.push(`  return buildResponse_${m}(200, bytes, score);`);
      routeLines.push(`}`);
      routeLines.push("");
    }
    routeLines.push(
      `export function dispatchModule_${m}(req: Ref<Request>, slot: i64): Response {`,
    );
    routeLines.push(`  const idx = slot % 16;`);
    for (let f = 0; f < 15; f++) {
      const kw = f === 0 ? "if" : "} else if";
      routeLines.push(`  ${kw} (idx === ${f}) {`);
      routeLines.push(`    return handleRoute_${m}_${f}(req);`);
    }
    routeLines.push(`  } else {`);
    routeLines.push(`    return handleRoute_${m}_15(req);`);
    routeLines.push(`  }`);
    routeLines.push(`}`);
    routeLines.push("");
    files.push({
      path: `routes_${m}.fsh`,
      content: routeLines.join("\n"),
    });
  }

  let mainLines: string[] = [
    "// Entrypoint for large multi-module synthetic service.",
    'import { type Request, type Response, type RouteMetric } from "./types.fsh";',
  ];
  for (let m = 0; m < moduleCount; m++) {
    mainLines.push(`import { dispatchModule_${m} } from "./routes_${m}.fsh";`);
  }
  mainLines.push("");
  mainLines.push("function dispatchAll(req: Ref<Request>): Response {");
  mainLines.push(`  const mod = req.id % ${moduleCount};`);
  for (let m = 0; m < moduleCount - 1; m++) {
    const kw = m === 0 ? "if" : "} else if";
    mainLines.push(`  ${kw} (mod === ${m}) {`);
    mainLines.push(
      `    return dispatchModule_${m}(req, req.id / ${moduleCount});`,
    );
  }
  mainLines.push("  } else {");
  mainLines.push(
    `    return dispatchModule_${moduleCount - 1}(req, req.id / ${moduleCount});`,
  );
  mainLines.push("  }");
  mainLines.push("}");
  mainLines.push("");
  mainLines.push("function main(): void {");
  mainLines.push(
    "  let metric: RouteMetric = { hits: 0, errors: 0, totalBytes: 0 };",
  );
  mainLines.push("  let checksum: i64 = 0;");
  mainLines.push("  for (let i: i64 = 0; i < 160; i++) {");
  mainLines.push("    const req: Request = {");
  mainLines.push("      id: i,");
  mainLines.push('      path: "/api/v1/resource",');
  mainLines.push('      method: i % 2 === 0 ? "GET" : "POST",');
  mainLines.push("      tenant: i % 5,");
  mainLines.push("      payloadSize: (i * 37) % 1500,");
  mainLines.push("      priority: i % 4,");
  mainLines.push("    };");
  mainLines.push("    const res = dispatchAll(req);");
  mainLines.push("    metric.hits += 1;");
  mainLines.push("    if (res.status >= 400) metric.errors += 1;");
  mainLines.push("    metric.totalBytes += res.bytes;");
  mainLines.push("    checksum += res.checksum;");
  mainLines.push("  }");
  mainLines.push("  console.log(");
  mainLines.push(
    "    `hits=${metric.hits} errors=${metric.errors} bytes=${metric.totalBytes} checksum=${checksum}`,",
  );
  mainLines.push("  );");
  mainLines.push("}");
  mainLines.push("");
  files.push({ path: "main.fsh", content: mainLines.join("\n") });

  return files;
}

// Generates a generic-heavy program instantiating generic structs and functions across many types.
export function generateGenericHeavyProgram(): GeneratedFile[] {
  let lines: string[] = [
    "// Synthetic generic-heavy user program.",
    "type Box<T> = { value: T; tag: i64 };",
    "type Pair<A, B> = { first: A; second: B };",
    "type Triple<A, B, C> = { a: A; b: B; c: C };",
    "type Envelope<T, M> = { payload: Box<T>; meta: M; seq: i64 };",
    "type Outcome<T, E> = { ok: boolean; value: T; err: E };",
    "",
  ];
  for (let i = 0; i < 12; i++) {
    lines.push(`type Rec${i} = { k: i64; v: i64; name: string };`);
  }
  lines.push("");
  lines.push("function wrap<T>(value: T, tag: i64): Box<T> {");
  lines.push("  return { value, tag };");
  lines.push("}");
  lines.push("");
  lines.push("function makePair<A, B>(first: A, second: B): Pair<A, B> {");
  lines.push("  return { first, second };");
  lines.push("}");
  lines.push("");
  lines.push("function swapPair<A, B>(p: Pair<A, B>): Pair<B, A> {");
  lines.push("  return { first: p.second, second: p.first };");
  lines.push("}");
  lines.push("");
  lines.push(
    "function makeTriple<A, B, C>(a: A, b: B, c: C): Triple<A, B, C> {",
  );
  lines.push("  return { a, b, c };");
  lines.push("}");
  lines.push("");
  lines.push(
    "function packEnvelope<T, M>(value: T, meta: M, seq: i64): Envelope<T, M> {",
  );
  lines.push("  return { payload: wrap<T>(value, seq), meta, seq };");
  lines.push("}");
  lines.push("");
  lines.push(
    "function makeOutcome<T, E>(ok: boolean, value: T, err: E): Outcome<T, E> {",
  );
  lines.push("  return { ok, value, err };");
  lines.push("}");
  lines.push("");
  lines.push("function boxTag<T>(b: Ref<Box<T>>): i64 {");
  lines.push("  return b.tag;");
  lines.push("}");
  lines.push("");
  lines.push("function envSeq<T, M>(e: Ref<Envelope<T, M>>): i64 {");
  lines.push("  return e.seq + e.payload.tag;");
  lines.push("}");
  lines.push("");

  // Generate distinct instantiation functions combining primitives and records.
  const primTypes = ["i64", "f64", "boolean", "string"];
  const primVals = ["42", "3.5", "true", '"ok"'];
  let idx = 0;
  for (let i = 0; i < primTypes.length; i++) {
    for (let j = 0; j < primTypes.length; j++) {
      const ta = primTypes[i]!;
      const tb = primTypes[j]!;
      const va = primVals[i]!;
      const vb = primVals[j]!;
      lines.push(`function exercisePrim_${idx}(): i64 {`);
      lines.push(`  const p = makePair<${ta}, ${tb}>(${va}, ${vb});`);
      lines.push(`  const s = swapPair<${ta}, ${tb}>(p);`);
      lines.push(
        `  const e = packEnvelope<Pair<${tb}, ${ta}>, ${ta}>(s, ${va}, ${idx + 1});`,
      );
      lines.push(`  const o = makeOutcome<${ta}, ${tb}>(true, ${va}, ${vb});`);
      lines.push(
        `  return envSeq<Pair<${tb}, ${ta}>, ${ta}>(e) + (o.ok ? 1 : 0);`,
      );
      lines.push("}");
      lines.push("");
      idx++;
    }
  }

  for (let r = 0; r < 12; r++) {
    const nextR = (r + 1) % 12;
    lines.push(`function exerciseRec_${r}(): i64 {`);
    lines.push(
      `  const a: Rec${r} = { k: ${r}, v: ${r * 10}, name: "r${r}" };`,
    );
    lines.push(
      `  const b: Rec${nextR} = { k: ${nextR}, v: ${nextR * 10}, name: "r${nextR}" };`,
    );
    lines.push(`  const bx = wrap<Rec${r}>(a, ${r + 100});`);
    lines.push(`  const t = boxTag<Rec${r}>(bx);`);
    lines.push(`  const pr = makePair<Box<Rec${r}>, Rec${nextR}>(bx, b);`);
    lines.push(
      `  const tr = makeTriple<i64, Pair<Box<Rec${r}>, Rec${nextR}>, string>(t, pr, "tri-${r}");`,
    );
    lines.push(
      `  const env = packEnvelope<Triple<i64, Pair<Box<Rec${r}>, Rec${nextR}>, string>, i64>(tr, ${r}, ${r + 1});`,
    );
    lines.push(
      `  return envSeq<Triple<i64, Pair<Box<Rec${r}>, Rec${nextR}>, string>, i64>(env);`,
    );
    lines.push("}");
    lines.push("");
  }

  lines.push("function main(): void {");
  lines.push("  let total: i64 = 0;");
  for (let k = 0; k < idx; k++) {
    lines.push(`  total += exercisePrim_${k}();`);
  }
  for (let r = 0; r < 12; r++) {
    lines.push(`  total += exerciseRec_${r}();`);
  }
  lines.push("  console.log(`generic_total=${total}`);");
  lines.push("}");
  lines.push("");

  return [{ path: "main.fsh", content: lines.join("\n") }];
}

// Generates a closure-heavy program with nested closures, map/filter/reduce chains, and async lambdas.
export function generateClosureHeavyProgram(): GeneratedFile[] {
  let lines: string[] = [
    "// Synthetic closure-heavy user program.",
    "function makeSeed(n: i64): i64[] {",
    "  let out: i64[] = [];",
    "  for (let i: i64 = 1; i <= n; i++) out.push(i);",
    "  return out;",
    "}",
    "",
    "function applyTwice(x: i64, f: (v: i64) => i64): i64 {",
    "  return f(f(x));",
    "}",
    "",
    "function compose2(x: i64, f: (v: i64) => i64, g: (v: i64) => i64): i64 {",
    "  return g(f(x));",
    "}",
    "",
  ];

  for (let i = 0; i < 18; i++) {
    lines.push(`function chainStage_${i}(base: i64): i64 {`);
    lines.push(`  const offset: i64 = ${i + 3};`);
    lines.push(`  const scale: i64 = ${(i % 5) + 2};`);
    lines.push(`  const nums = makeSeed(24);`);
    lines.push(
      `  const mapped = nums.map((x: i64) => x * scale + offset + base);`,
    );
    lines.push(
      `  const filtered = mapped.filter((x: i64) => x % ${(i % 3) + 2} === 0);`,
    );
    lines.push(
      `  const reduced = filtered.reduce((acc: i64, x: i64) => acc + (x % 97), 0);`,
    );
    lines.push(
      `  const nested = applyTwice(reduced, (v: i64) => compose2(v, (a: i64) => a + offset, (b: i64) => b + scale));`,
    );
    lines.push(`  return nested;`);
    lines.push("}");
    lines.push("");
  }

  for (let a = 0; a < 10; a++) {
    lines.push(`async function asyncChain_${a}(seed: i64): Promise<i64> {`);
    lines.push(`  const factor: i64 = ${a + 2};`);
    lines.push(`  const step1 = async (x: i64): Promise<i64> => {`);
    lines.push(`    return x * factor + ${a + 1};`);
    lines.push(`  };`);
    lines.push(`  const step2 = async (x: i64): Promise<i64> => {`);
    lines.push(`    const inner = await step1(x);`);
    lines.push(`    return inner + ${a * 3};`);
    lines.push(`  };`);
    lines.push(`  const v1 = await step1(seed);`);
    lines.push(`  const v2 = await step2(v1);`);
    lines.push(`  return v2;`);
    lines.push("}");
    lines.push("");
  }

  lines.push("async function main(): Promise<void> {");
  lines.push("  let total: i64 = 0;");
  for (let i = 0; i < 18; i++) {
    lines.push(`  total += chainStage_${i}(${i});`);
  }
  for (let a = 0; a < 10; a++) {
    lines.push(`  total += await asyncChain_${a}(${a + 5});`);
  }
  lines.push("  console.log(`closure_total=${total}`);");
  lines.push("}");
  lines.push("");

  return [{ path: "main.fsh", content: lines.join("\n") }];
}

export function generateSynthetic(name: string): GeneratedFile[] {
  if (name === "small") return generateSmallProgram();
  if (name === "medium") return generateMediumProgram();
  if (name === "large") return generateLargeProgram();
  if (name === "generic-heavy") return generateGenericHeavyProgram();
  if (name === "closure-heavy") return generateClosureHeavyProgram();
  return [];
}

// Default benchmark suite specs with explicit check, codegen, build, and peak RSS budgets.
export function defaultBenchmarkSpecs(
  repoRoot: string,
  includeCorpus: boolean,
): BenchmarkSpec[] {
  let specs: BenchmarkSpec[] = [
    {
      name: "small",
      kind: "synthetic",
      description: "~100 lines, simple functions/records/arrays",
      entry: "main.fsh",
      corpusPath: "",
      budget: { checkMs: 1500, codegenMs: 500, buildMs: 4000, peakMb: 300 },
    },
    {
      name: "medium",
      kind: "synthetic",
      description: "~1,000 lines, multi-file modules, classes, unions, match",
      entry: "main.fsh",
      corpusPath: "",
      budget: { checkMs: 4000, codegenMs: 2000, buildMs: 10000, peakMb: 512 },
    },
    {
      name: "large",
      kind: "synthetic",
      description: "~5,000 lines, multi-module service with types and routes",
      entry: "main.fsh",
      corpusPath: "",
      budget: { checkMs: 12000, codegenMs: 8000, buildMs: 30000, peakMb: 1024 },
    },
    {
      name: "generic-heavy",
      kind: "synthetic",
      description:
        "generic structs/functions across distinct type combinations",
      entry: "main.fsh",
      corpusPath: "",
      budget: { checkMs: 4000, codegenMs: 2000, buildMs: 10000, peakMb: 512 },
    },
    {
      name: "closure-heavy",
      kind: "synthetic",
      description: "nested closures, map/filter/reduce chains, async lambdas",
      entry: "main.fsh",
      corpusPath: "",
      budget: { checkMs: 4000, codegenMs: 2000, buildMs: 10000, peakMb: 512 },
    },
  ];

  if (includeCorpus) {
    const candidates: [string, string, string][] = [
      ["corpus-nbody", "benchmarks/cpu/nbody/main.fsh", "n-body CPU benchmark"],
      [
        "corpus-http-server",
        "benchmarks/http/server.fsh",
        "HTTP server benchmark",
      ],
      [
        "corpus-search",
        "examples/search/src/main.fsh",
        "search example program",
      ],
    ];
    for (const [name, rel, desc] of candidates) {
      const full = join(repoRoot, rel);
      if (existsSync(full)) {
        specs.push({
          name,
          kind: "corpus",
          description: desc,
          entry: full,
          corpusPath: rel,
          budget: {
            checkMs: 2500,
            codegenMs: 1000,
            buildMs: 6000,
            peakMb: 400,
          },
        });
      }
    }
  }

  return specs;
}

// Parses `fishc --timings` stderr lines into per-stage milliseconds (-1 when absent).
export function parseTimingsOutput(err: string): TimingsBreakdown {
  let parseMs: f64 = -1;
  let checkMs: f64 = -1;
  let movesMs: f64 = -1;
  let codegenMs: f64 = -1;
  let compileMs: f64 = -1;
  let linkMs: f64 = -1;
  let totalMs: f64 = -1;

  for (const line of err.split("\n")) {
    const m = /^(\w+) +(\d+\.\d+) ms/.exec(line);
    if (m === null) continue;
    const stage = m![1]!;
    const ms = parseFloat(m![2]!) ?? -1;
    if (stage === "parse") parseMs = ms;
    else if (stage === "check") checkMs = ms;
    else if (stage === "moves") movesMs = ms;
    else if (stage === "codegen") codegenMs = ms;
    else if (stage === "compile") compileMs = ms;
    else if (stage === "link") linkMs = ms;
    else if (stage === "total") totalMs = ms;
  }

  return {
    parseMs,
    checkMs,
    movesMs,
    codegenMs,
    compileMs,
    linkMs,
    totalMs,
  };
}

// Evaluates a single benchmark measurement against its explicit budget.
export function evaluateCase(
  m: Ref<CaseMeasurement>,
  b: Ref<CaseBudget>,
): CaseEvaluation {
  let violations: BudgetViolation[] = [];
  if (m.checkWallMs > b.checkMs) {
    violations.push({
      name: m.name.clone(),
      metric: "check",
      actual: m.checkWallMs,
      budget: b.checkMs,
      unit: "ms",
    });
  }
  if (m.codegenStageMs >= 0 && m.codegenStageMs > b.codegenMs) {
    violations.push({
      name: m.name.clone(),
      metric: "codegen",
      actual: m.codegenStageMs,
      budget: b.codegenMs,
      unit: "ms",
    });
  }
  if (m.buildWallMs > b.buildMs) {
    violations.push({
      name: m.name.clone(),
      metric: "build",
      actual: m.buildWallMs,
      budget: b.buildMs,
      unit: "ms",
    });
  }
  if (m.peakMb >= 0 && m.peakMb > b.peakMb) {
    violations.push({
      name: m.name.clone(),
      metric: "peak",
      actual: m.peakMb,
      budget: b.peakMb,
      unit: "MB",
    });
  }
  return {
    passed: violations.length === 0,
    violations,
  };
}

function fmtMs(v: f64): string {
  return v < 0 ? "?" : `${v.toFixed(1)} ms`;
}

function fmtMb(v: f64): string {
  return v < 0 ? "?" : `${v.toFixed(1)} MB`;
}

function tableRow(cells: string[]): string {
  return cells
    .map((c, i) => (i === 0 ? c.padEnd(20) : c.padStart(12)))
    .join(" ");
}

export function formatTable(results: Ref<CaseResult[]>): string {
  let lines: string[] = [
    tableRow([
      "benchmark",
      "kind",
      "lines",
      "check",
      "codegen",
      "build",
      "peak RSS",
      "status",
    ]),
  ];
  for (let i: usize = 0; i < results.length; i++) {
    const r: Ref<CaseResult> = results[i]!;
    const m: Ref<CaseMeasurement> = r.measurement;
    const status = r.evaluation.passed ? "ok" : "OVER";
    lines.push(
      tableRow([
        m.name,
        m.kind,
        `${m.lines}`,
        fmtMs(m.checkWallMs),
        fmtMs(m.codegenStageMs),
        fmtMs(m.buildWallMs),
        fmtMb(m.peakMb),
        status,
      ]),
    );
  }
  return lines.join("\n");
}

export function formatJsonReport(report: Ref<SuiteReport>): string {
  return JSON.stringify(report);
}
