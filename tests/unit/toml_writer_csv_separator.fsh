// End-to-end tests for std:toml's toToml writer (shared with `fishc eval --format toml`)
// and std:csv's custom separator and UTF-8 BOM support, compiled via src/ and executed
// under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { evaluate, written, type Data } from "../../src/eval.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import type { Span } from "../../src/parser.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-toml-csv-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    const err = text(ran.stderr);
    same(err, "", `${name} stderr`);
    assert(ran.status === 0, `${name} exit code: ${ran.status ?? -1}`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

test(
  "std:toml toToml round-trips tables, nested tables, arrays of tables, quoted keys, escapes, numbers, booleans, and Dates",
  () => {
    const out = runCompiled(
      "toml_roundtrip",
      `import { parseToml, toToml } from "std:toml";

type Port = { name: string; port: i64 };
type Server = {
  host: string;
  tls: boolean;
  ratio: f64;
  "a b": string;
  "dot.key": i64;
};
type Config = {
  title: string;
  count: i64;
  wholeFloat: f64;
  enabled: boolean;
  created: Date;
  note: string | null;
  tags: string[];
  server: Server;
  ports: Port[];
  labels: Map<string, string>;
};

function main() {
  try {
    let labels = new Map<string, string>();
    labels.set("env", "prod");
    labels.set("bad key", "line1\\nline2\\t\\"quoted\\"\\\\slash\\u0001\\u007f");
    const cfg: Config = {
      title: "hello \\"world\\"\\nback\\\\slash\\t\\b\\f\\r",
      count: 42,
      wholeFloat: 2.0,
      enabled: true,
      created: new Date("2025-06-15T12:34:56.789Z"),
      note: null,
      tags: ["alpha", "beta"],
      server: {
        host: "127.0.0.1",
        tls: false,
        ratio: 1.5,
        "a b": "spaced",
        "dot.key": 9,
      },
      ports: [
        { name: "http", port: 80 },
        { name: "https", port: 443 },
      ],
      labels,
    };
    const encoded = toToml(cfg);
    // Verify key TOML formatting details
    assert(encoded.includes("wholeFloat = 2.0\\n"), "whole float keeps .0");
    assert(encoded.includes("created = 2025-06-15T12:34:56.789Z\\n"), "Date writes unquoted RFC 3339");
    assert(!encoded.includes("note ="), "null field is omitted");
    assert(encoded.includes("[server]\\n"), "nested table header");
    assert(encoded.includes('"a b" = "spaced"'), "quoted key with space");
    assert(encoded.includes('"dot.key" = 9'), "quoted key with dot");
    assert(encoded.includes("[[ports]]\\n"), "array of tables header");
    assert(encoded.includes("\\\\u007f"), "DEL control char escaped");

    // Round-trip through parseToml<Config>
    const back = parseToml<Config>(encoded);
    assert(back.title === cfg.title, "title");
    assert(back.count === cfg.count, "count");
    assert(back.wholeFloat === cfg.wholeFloat, "wholeFloat");
    assert(back.enabled === cfg.enabled, "enabled");
    assert(back.created.getTime() === cfg.created.getTime(), "created Date");
    assert(back.note === null, "note null");
    assert(JSON.stringify(back.tags) === JSON.stringify(cfg.tags), "tags");
    assert(back.server.host === "127.0.0.1", "server.host");
    assert(back.server.tls === false, "server.tls");
    assert(back.server.ratio === 1.5, "server.ratio");
    assert(back.server["a b"] === "spaced", "server['a b']");
    assert(back.server["dot.key"] === 9, "server['dot.key']");
    assert(back.ports.length === 2, "ports length");
    assert(back.ports[0]!.name === "http" && back.ports[0]!.port === 80, "port 0");
    assert(back.ports[1]!.name === "https" && back.ports[1]!.port === 443, "port 1");
    assert(back.labels.get("env") === "prod", "labels env");
    assert(back.labels.get("bad key") === cfg.labels.get("bad key"), "labels bad key");

    // Special floats: inf, -inf, nan
    type Floats = { pos: f64; neg: f64; missing: f64 };
    const fl = toToml<Floats>({ pos: 1.0 / 0.0, neg: -1.0 / 0.0, missing: 0.0 / 0.0 });
    assert(fl.includes("pos = inf\\n"), "inf");
    assert(fl.includes("neg = -inf\\n"), "-inf");
    assert(fl.includes("missing = nan\\n"), "nan");
    const flBack = parseToml<Floats>(fl);
    assert(flBack.pos === 1.0 / 0.0, "inf back");
    assert(flBack.neg === -1.0 / 0.0, "-inf back");
    assert(Number.isNaN(flBack.missing), "nan back");

    // Non-table top-level values throw TomlError
    let rootErr = "";
    try {
      toToml([1, 2, 3]);
    } catch (e) {
      rootErr = e.message;
    }
    assert(rootErr === "a TOML document is a table", "array root rejected: " + rootErr);

    let nullRootErr = "";
    try {
      const n: i64 | null = null;
      toToml(n);
    } catch (e) {
      nullRootErr = e.message;
    }
    assert(nullRootErr === "a TOML document is a table", "null root rejected: " + nullRootErr);

    // Null inside array throws TomlError
    let nullElemErr = "";
    try {
      const items: (i64 | null)[] = [1, null, 3];
      toToml({ items });
    } catch (e) {
      nullElemErr = e.message;
    }
    assert(nullElemErr === "TOML has no null value", "null in array rejected: " + nullElemErr);

    console.log("ok");
  } catch (e) {
    console.log("error:", e.message);
  }
}
`,
    );
    same(out, "ok\n", "toml round-trip");
  },
  { timeout: 120_000 },
);

test(
  "std:toml toToml matches fishc eval --format toml output",
  () => {
    const evalSrc = `type Port = { name: string; port: i64 };
type Service = { debug: boolean; name: string; ports: Port[]; replicas: i64 };
function services(): Service[] {
  return [
    { debug: false, name: "api", ports: [{ name: "http", port: 8080 }], replicas: 3 },
    { debug: true, name: "worker", ports: [{ name: "metrics", port: 9090 }], replicas: 1 },
  ];
}
export default { services: services(), version: "1.0" };
`;
    let evalOut = "";
    try {
      const dir = mkdtempSync(join(tmpdir(), "fish-eval-toml-"));
      const file = join(dir, "config.fsh");
      writeFileSync(file, evalSrc);
      evalOut = evaluate(cachedSession(), file, evalSrc, "toml");
      rmSync(dir, { recursive: true, force: true });
    } catch (e) {
      assert(false, e.message);
    }

    const runtimeOut = runCompiled(
      "toml_eval_parity",
      `import { toToml } from "std:toml";
type Port = { name: string; port: i64 };
type Service = { name: string; replicas: i64; debug: boolean; ports: Port[] };
function main() {
  const services: Service[] = [
    { name: "api", replicas: 3, debug: false, ports: [{ name: "http", port: 8080 }] },
    { name: "worker", replicas: 1, debug: true, ports: [{ name: "metrics", port: 9090 }] },
  ];
  try {
    process.stdout.write(toToml({ version: "1.0", services }));
  } catch (e) {
    console.log("error:", e.message);
  }
}
`,
    );
    same(runtimeOut, evalOut, "toToml matches eval --format toml");

    // Also verify written() directly with eval Data
    const at: Span = { start: 0, end: 0 };
    const d: Data = {
      kind: "table",
      entries: [
        { key: "on", value: { kind: "string", value: "yes" } },
        { key: "ratio", value: { kind: "number", text: "2", float: true } },
        { key: "a b", value: { kind: "list", items: [] } },
      ],
    };
    try {
      same(
        written(d, "toml", at),
        `on = "yes"\nratio = 2.0\n"a b" = []\n`,
        "eval written toml",
      );
    } catch (e) {
      assert(false, e.message);
    }
  },
  { timeout: 120_000 },
);

test(
  "std:csv supports custom separators, quoting, invalid separator rejection, and UTF-8 BOM",
  () => {
    const out = runCompiled(
      "csv_sep_bom",
      `import {
  CsvReader,
  formatField,
  formatRecord,
  formatRecords,
  parseCsv,
  parseRecords,
  toCsv,
} from "std:csv";

type Item = { name: string; count: i64; note: string };

function main() {
  try {
    // 1. Semicolon, tab, and pipe separators on parseRecords / formatRecords / toCsv / parseCsv
    for (const sep of [";", "\\t", "|"]) {
      const records = [
        ["name", "count", "note"],
        ["a" + sep + "b", "10", "plain,with,commas"],
        ['say "hi"', "20", "multi\\nline"],
      ];
      const text = toCsv(records, { separator: sep });
      // Plain commas should NOT be quoted when separator is not comma
      assert(text.includes("plain,with,commas"), "commas unquoted for sep " + JSON.stringify(sep));
      // Field containing the custom separator MUST be quoted
      assert(text.includes('"a' + sep + 'b"'), "custom sep quoted for " + JSON.stringify(sep));
      const parsed = parseRecords(text, { separator: sep });
      assert(JSON.stringify(parsed) === JSON.stringify(records), "parseRecords roundtrip " + JSON.stringify(sep));

      // Streaming CsvReader with custom separator (line by line and chunks)
      let reader = new CsvReader({ separator: sep });
      let got = reader.feed(text.slice(0, 12));
      for (const r of reader.feed(text.slice(12))) got.push(r.clone());
      const last = reader.end();
      if (last !== null) got.push(last!.clone());
      assert(JSON.stringify(got) === JSON.stringify(records), "CsvReader roundtrip " + JSON.stringify(sep));

      // Typed parseCsv and toCsv on objects
      const items = parseCsv<Item>(text, { separator: sep });
      assert(items.length === 2, "items length");
      assert(items[0]!.name === "a" + sep + "b" && items[0]!.count === 10 && items[0]!.note === "plain,with,commas", "item 0");
      assert(items[1]!.name === 'say "hi"' && items[1]!.count === 20 && items[1]!.note === "multi\\nline", "item 1");
      const writtenItems = toCsv(items, { separator: sep });
      const itemsBack = parseCsv<Item>(writtenItems, { separator: sep });
      assert(JSON.stringify(itemsBack) === JSON.stringify(items), "typed roundtrip " + JSON.stringify(sep));

      // formatField / formatRecord with custom separator
      assert(formatField("x,y", { separator: sep }) === "x,y", "formatField comma unquoted");
      assert(formatField("x" + sep + "y", { separator: sep }) === '"x' + sep + 'y"', "formatField sep quoted");
      assert(formatRecord(["a", "b"], { separator: sep }) === "a" + sep + "b", "formatRecord sep");
    }

    // 2. UTF-8 BOM reading (default stripped) and writing ({ bom: true })
    const rows: Item[] = [
      { name: "alpha", count: 1, note: "ok" },
      { name: "beta;two", count: 2, note: "fine" },
    ];
    const withBom = toCsv(rows, { separator: ";", bom: true });
    assert(withBom.startsWith("\\uFEFF"), "toCsv writes leading UTF-8 BOM");
    const withoutBom = toCsv(rows, { separator: ";" });
    assert(!withoutBom.startsWith("\\uFEFF"), "toCsv omits BOM by default");
    assert(withBom === "\\uFEFF" + withoutBom, "BOM is exact prefix");

    // parseCsv reads past BOM cleanly so the first header column matches
    const parsedFromBom = parseCsv<Item>(withBom, { separator: ";" });
    assert(JSON.stringify(parsedFromBom) === JSON.stringify(rows), "parseCsv strips BOM");

    // parseRecords with quoted first field after BOM
    const quotedBom = '\\uFEFF"a;1";b\\r\\n1;2\\r\\n';
    assert(
      JSON.stringify(parseRecords(quotedBom, { separator: ";" })) === '[["a;1","b"],["1","2"]]',
      "parseRecords strips BOM before quoted field",
    );

    // BOM-only text yields no records
    assert(JSON.stringify(parseRecords("\\uFEFF")) === "[]", "BOM-only is empty");

    // formatRecords with bom: true
    const recBom = formatRecords([["h1", "h2"], ["v1", "v2"]], { separator: "|", bom: true });
    assert(recBom === "\\uFEFFh1|h2\\r\\nv1|v2\\r\\n", "formatRecords bom");
    assert(
      JSON.stringify(parseRecords(recBom, { separator: "|" })) === '[["h1","h2"],["v1","v2"]]',
      "formatRecords bom roundtrip",
    );

    // CsvReader strips BOM even after an empty initial chunk, and only once
    let bomReader = new CsvReader({ separator: ";" });
    assert(bomReader.feed("").length === 0, "empty chunk");
    const bomLines = bomReader.feed("\\uFEFFk;v\\n\\uFEFFx;y\\n");
    assert(bomLines.length === 2, "two lines");
    assert(bomLines[0]![0]! === "k", "first line BOM stripped");
    assert(bomLines[1]![0]! === "\\uFEFFx", "later line BOM preserved");

    // Explicit bom: false preserves leading BOM
    const kept = parseRecords("\\uFEFFa,b\\n", { bom: false });
    assert(kept[0]![0]! === "\\uFEFFa", "bom: false keeps BOM");

    // 3. Invalid separators rejected by readers with CsvError
    for (const bad of ["", "::", '"', "\\r", "\\n"]) {
      let msg = "";
      try {
        parseRecords("a,b", { separator: bad });
      } catch (e) {
        msg = e.message;
      }
      assert(msg.includes("separator"), "parseRecords rejected " + JSON.stringify(bad) + ": " + msg);

      let msg2 = "";
      try {
        parseCsv<{ a: string }>("a\\nx\\n", { separator: bad });
      } catch (e) {
        msg2 = e.message;
      }
      assert(msg2.includes("separator"), "parseCsv rejected " + JSON.stringify(bad) + ": " + msg2);

      let msg3 = "";
      try {
        let r = new CsvReader({ separator: bad });
        r.feed("a");
      } catch (e) {
        msg3 = e.message;
      }
      assert(msg3.includes("separator"), "CsvReader rejected " + JSON.stringify(bad) + ": " + msg3);
    }

    console.log("ok");
  } catch (e) {
    console.log("error:", e.message);
  }
}
`,
    );
    same(out, "ok\n", "csv separator and bom");
  },
  { timeout: 120_000 },
);
