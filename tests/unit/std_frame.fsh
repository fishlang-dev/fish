// End-to-end tests for std:frame compiled via src/ and executed under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-std-frame-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    let session = cachedSession();
    session.moveWorkers = 1;
    try {
      for (const w of build(session, program, out))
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
  } finally {
    try {
      if (dir !== "") rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
  return stdout;
}

test(
  "std:frame columnar storage, SIMD aggregations, relational ops, CSV/JSONL/Parquet, and formatting",
  () => {
    const src = `
import { mkdtempSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  Column,
  DataFrame,
  FrameError,
  type Columns,
  type ParquetCodec,
} from "std:frame";

type Sale = {
  id: i64;
  amount: f64;
  region: string;
  active: boolean;
};

function approx(a: f64, b: f64, eps: f64 = 1e-9): boolean {
  const d = a - b;
  return (d < 0.0 ? -d : d) <= eps;
}

function testConstructionAndValidation(): void throws FrameError {
  // Verify Columns<Row> mapped type works alongside DataFrame
  const cols: Columns<Sale> = {
    id: [1, 2, 3],
    amount: [10.5, 20.0, 30.5],
    region: ["north", "south", "north"],
    active: [true, false, true],
  };
  const df = new DataFrame([
    Column.i64("id", cols.id),
    Column.f64("amount", cols.amount),
    Column.string("region", cols.region),
    Column.boolean("active", cols.active),
  ]);
  assert(df.rowCount() === 3, "rowCount");
  assert(df.colCount() === 4, "colCount");
  assert(df.hasColumn("amount"), "hasColumn");
  assert(!df.hasColumn("missing"), "missing column");
  assert(df.column("id").getI64(2) === 3, "getI64");
  assert(approx(df.column("amount").getF64(0) ?? 0.0, 10.5), "getF64");
  assert(df.column("region").getString(1) === "south", "getString");
  assert(df.column("active").getBoolean(1) === false, "getBoolean");

  // Nullable columns
  const nf = new DataFrame([
    Column.i64Nullable("a", [1, null, 3]),
    Column.f64Nullable("b", [null, 2.5, 4.5]),
    Column.stringNullable("c", ["x", "y", null]),
    Column.booleanNullable("d", [true, null, false]),
  ]);
  assert(nf.column("a").hasNulls(), "a has nulls");
  assert(nf.column("a").isNull(1), "a[1] is null");
  assert(nf.column("a").getI64(1) === null, "getI64 null");
  assert(nf.column("a").count() === 2, "a count non-null");
  assert(nf.column("a").sumI64() === 4, "a sum skips null");
  assert(approx(nf.column("b").mean() ?? 0.0, 3.5), "b mean skips null");
  assert(nf.column("c").getString(2) === null, "c[2] null");
  assert(nf.column("d").getBoolean(1) === null, "d[1] null");

  // Duplicate column name error
  let dupErr = false;
  try {
    new DataFrame([Column.i64("x", [1]), Column.i64("x", [2])]);
  } catch (e) {
    if (e instanceof FrameError) dupErr = true;
  }
  assert(dupErr, "duplicate column throws FrameError");

  // Mismatched row count error
  let lenErr = false;
  try {
    new DataFrame([Column.i64("x", [1, 2]), Column.i64("y", [1])]);
  } catch (e) {
    if (e instanceof FrameError) lenErr = true;
  }
  assert(lenErr, "mismatched row count throws FrameError");

  // Short validity bitmap error
  let shortValErr = false;
  try {
    Column.i64("bad", [1, 2, 3], []);
  } catch (e) {
    if (e instanceof FrameError) shortValErr = true;
  }
  assert(shortValErr, "short validity bitmap throws FrameError");

  // mean() on empty non-numeric column throws FrameError
  let meanStrErr = false;
  try {
    Column.string("empty_s", []).mean();
  } catch (e) {
    if (e instanceof FrameError) meanStrErr = true;
  }
  assert(meanStrErr, "mean() on empty string column throws FrameError");

  // i64 comparison against 2^63 (9223372036854775808.0) must not saturate to i64::MAX
  const maxI64Col = Column.i64("big", [9223372036854775807, 0, -9223372036854775807]);
  const ltPow63 = maxI64Col.cmpMaskNum("lt", 9223372036854775808.0);
  assert(ltPow63[0] === (1 as u8) && ltPow63[1] === (1 as u8) && ltPow63[2] === (1 as u8), "all i64 < 2^63");
  const eqPow63 = maxI64Col.cmpMaskNum("eq", 9223372036854775808.0);
  assert(eqPow63[0] === (0 as u8) && eqPow63[1] === (0 as u8) && eqPow63[2] === (0 as u8), "no i64 == 2^63");
  const gePow63 = maxI64Col.cmpMaskNum("ge", 9223372036854775808.0);
  assert(gePow63[0] === (0 as u8) && gePow63[1] === (0 as u8) && gePow63[2] === (0 as u8), "no i64 >= 2^63");
}

function testSimdFilterSelectSortAndAgg(): void throws FrameError {
  // 25 rows (> 4 and not a multiple of 4) to exercise SIMD lanes and scalar tail
  let ids: i64[] = [];
  let vals: f64[] = [];
  let groups: string[] = [];
  let flags: boolean[] = [];
  let expectedSum: f64 = 0.0;
  for (let i: i64 = 1; i <= 25; i++) {
    ids.push(i);
    const v = (i as f64) * 1.5;
    vals.push(v);
    expectedSum += v;
    groups.push(i % 2 === 0 ? "even" : "odd");
    flags.push(i % 3 === 0);
  }
  const df = new DataFrame([
    Column.i64("id", ids),
    Column.f64("val", vals),
    Column.string("grp", groups),
    Column.boolean("flag", flags),
  ]);

  // Whole-frame SIMD aggregations
  const summary = df.agg([
    { column: "val", op: "sum", as: "val_sum" },
    { column: "val", op: "mean", as: "val_mean" },
    { column: "val", op: "min", as: "val_min" },
    { column: "val", op: "max", as: "val_max" },
    { column: "val", op: "count", as: "val_cnt" },
    { column: "id", op: "sum", as: "id_sum" },
    { column: "id", op: "min", as: "id_min" },
    { column: "id", op: "max", as: "id_max" },
  ]);
  assert(summary.rowCount() === 1, "summary 1 row");
  assert(approx(summary.column("val_sum").getF64(0) ?? 0.0, expectedSum), "SIMD f64 sum");
  assert(approx(summary.column("val_mean").getF64(0) ?? 0.0, expectedSum / 25.0), "SIMD f64 mean");
  assert(approx(summary.column("val_min").getF64(0) ?? 0.0, 1.5), "SIMD f64 min");
  assert(approx(summary.column("val_max").getF64(0) ?? 0.0, 37.5), "SIMD f64 max");
  assert(summary.column("val_cnt").getI64(0) === 25, "count");
  assert(summary.column("id_sum").getI64(0) === 325, "SIMD i64 sum");
  assert(approx(summary.column("id_min").getF64(0) ?? 0.0, 1.0), "SIMD i64 min");
  assert(approx(summary.column("id_max").getF64(0) ?? 0.0, 25.0), "SIMD i64 max");

  // SIMD filterNum + select + head/tail + sortBy
  const high = df.filterNum("val", "ge", 30.0);
  // val >= 30.0 => i >= 20 => rows 20..25 (6 rows)
  assert(high.rowCount() === 6, "filterNum f64 >= 30");
  assert(high.column("id").getI64(0) === 20, "first filtered id");
  assert(high.column("id").getI64(5) === 25, "last filtered id");

  const lowIds = df.filterNum("id", "le", 5.0);
  assert(lowIds.rowCount() === 5, "filterNum i64 <= 5");

  const onlyEven = df.filterStr("grp", "eq", "even");
  assert(onlyEven.rowCount() === 12, "filterStr eq even");

  const onlyFlag = df.filterBool("flag", "eq", true);
  assert(onlyFlag.rowCount() === 8, "filterBool eq true");

  const predFiltered = df.filter((r, frame) => {
    try {
      const id = frame.column("id").getI64(r) ?? 0;
      return id === 1 || id === 25;
    } catch (_e) {
      return false;
    }
  });
  assert(predFiltered.rowCount() === 2, "predicate filter");

  const projected = high.select(["id", "val"]).rename("val", "amount");
  assert(projected.colCount() === 2, "select colCount");
  assert(projected.hasColumn("amount"), "renamed column");

  const dropped = projected.drop(["id"]);
  assert(dropped.colCount() === 1 && dropped.hasColumn("amount"), "drop");

  const desc = high.sortBy("id", false);
  assert(desc.column("id").getI64(0) === 25, "sortBy desc first");
  assert(desc.column("id").getI64(5) === 20, "sortBy desc last");

  const h2 = desc.head(2);
  assert(h2.rowCount() === 2 && h2.column("id").getI64(1) === 24, "head");
  const t2 = desc.tail(2);
  assert(t2.rowCount() === 2 && t2.column("id").getI64(0) === 21, "tail");

  // groupBy string (dictionary-encoded path) + SIMD agg (>= 8 rows per group)
  const grouped = df
    .groupBy("grp")
    .agg([
      { column: "val", op: "sum", as: "total" },
      { column: "val", op: "mean", as: "avg" },
      { column: "val", op: "min", as: "lo" },
      { column: "val", op: "max", as: "hi" },
      { column: "id", op: "count", as: "n" },
    ])
    .sortBy("grp", true);
  assert(grouped.rowCount() === 2, "2 groups");
  assert(grouped.column("grp").getString(0) === "even", "group 0 even");
  assert(grouped.column("n").getI64(0) === 12, "even count 12");
  // Sum of even 2..24 = 156; * 1.5 = 234.0
  assert(approx(grouped.column("total").getF64(0) ?? 0.0, 234.0), "even sum");
  assert(approx(grouped.column("lo").getF64(0) ?? 0.0, 3.0), "even min");
  assert(approx(grouped.column("hi").getF64(0) ?? 0.0, 36.0), "even max");
  assert(grouped.column("grp").getString(1) === "odd", "group 1 odd");
  assert(grouped.column("n").getI64(1) === 13, "odd count 13");
  // Sum of odd 1..25 = 169; * 1.5 = 253.5
  assert(approx(grouped.column("total").getF64(1) ?? 0.0, 253.5), "odd sum");

  // Multi-column groupBy
  const multi = df.groupBy(["grp", "flag"]).agg([{ column: "id", op: "count", as: "cnt" }]);
  assert(multi.rowCount() === 4, "4 composite groups");
}

function testJoins(): void throws FrameError {
  const orders = new DataFrame([
    Column.i64("order_id", [101, 102, 103, 104]),
    Column.i64("cust_id", [1, 2, 1, 99]),
    Column.f64("total", [50.0, 75.0, 25.0, 10.0]),
  ]);
  const customers = new DataFrame([
    Column.i64("cust_id", [1, 2, 3]),
    Column.string("name", ["Alice", "Bob", "Carol"]),
    Column.f64("total", [1000.0, 2000.0, 3000.0]),
  ]);

  const inner = orders.join(customers, { on: "cust_id", how: "inner" });
  assert(inner.rowCount() === 3, "inner join rows");
  assert(inner.hasColumn("total_right"), "collision suffixed");
  assert(inner.column("name").getString(0) === "Alice", "inner[0] Alice");
  assert(inner.column("name").getString(1) === "Bob", "inner[1] Bob");
  assert(inner.column("name").getString(2) === "Alice", "inner[2] Alice");

  const left = orders.join(customers, { on: "cust_id", how: "left" });
  assert(left.rowCount() === 4, "left join rows");
  assert(left.column("name").isNull(3), "unmatched left join row is null");
  assert(left.column("total_right").isNull(3), "unmatched numeric right col is null");
  assert(left.column("order_id").getI64(3) === 104, "left key preserved");

  // Type mismatch error
  let mismatch = false;
  try {
    orders.join(customers, { leftOn: "order_id", rightOn: "name" });
  } catch (e) {
    if (e instanceof FrameError) mismatch = true;
  }
  assert(mismatch, "join key type mismatch throws");
}

function testCsvJsonlParquetAndDisplay(): void throws FrameError | IoError {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-frame-io-"));

    // CSV roundtrip (in-memory & file)
    const csvText =
      "id,name,score,passed\\n" +
      "1,Alice,95.5,true\\n" +
      "2,Bob,,false\\n" +
      '3,"Carol, Jr.",88.25,true\\n';
    const fromCsv = DataFrame.fromCsv(csvText);
    assert(fromCsv.rowCount() === 3, "csv rows");
    assert(fromCsv.column("id").kind === "i64", "csv inferred i64");
    assert(fromCsv.column("score").kind === "f64", "csv inferred f64");
    assert(fromCsv.column("passed").kind === "boolean", "csv inferred bool");
    assert(fromCsv.column("score").isNull(1), "csv empty cell -> null");
    assert(fromCsv.column("name").getString(2) === "Carol, Jr.", "csv quoted comma");

    const csvPath = join(dir, "data.csv");
    fromCsv.writeCsv(csvPath);
    const reCsv = DataFrame.readCsv(csvPath);
    assert(reCsv.rowCount() === 3, "csv file roundtrip rows");
    assert(reCsv.column("score").isNull(1), "csv file roundtrip null");
    assert(approx(reCsv.column("score").getF64(2) ?? 0.0, 88.25), "csv file roundtrip f64");

    // CSV error handling
    let csvBad = false;
    try {
      DataFrame.fromCsv("a,b\\n1,2,3\\n");
    } catch (e) {
      if (e instanceof FrameError) csvBad = true;
    }
    assert(csvBad, "csv mismatched columns throws");

    // JSONL roundtrip (in-memory & file)
    const jsonlPath = join(dir, "data.jsonl");
    fromCsv.writeJsonl(jsonlPath);
    const reJsonl = DataFrame.readJsonl(jsonlPath);
    assert(reJsonl.rowCount() === 3, "jsonl rows");
    assert(reJsonl.column("id").getI64(0) === 1, "jsonl i64");
    assert(reJsonl.column("score").isNull(1), "jsonl null");
    assert(reJsonl.column("name").getString(2) === "Carol, Jr.", "jsonl string");
    assert(reJsonl.column("passed").getBoolean(1) === false, "jsonl bool");

    // JSONL error handling
    let jsonlBad = false;
    try {
      DataFrame.fromJsonl('{"a": 1}\\n[1, 2, 3]\\n');
    } catch (e) {
      if (e instanceof FrameError) jsonlBad = true;
    }
    assert(jsonlBad, "jsonl non-object line throws");

    // Parquet roundtrip across all codecs (including nullable columns and all 4 types)
    const codecs: ParquetCodec[] = [
      "uncompressed",
      "snappy",
      "gzip",
      "zstd",
      "brotli",
      "lz4_raw",
    ];
    // Build a slightly larger frame so Snappy/LZ4 exercise back-references too
    let pIds: (i64 | null)[] = [];
    let pVals: (f64 | null)[] = [];
    let pStrs: (string | null)[] = [];
    let pBools: (boolean | null)[] = [];
    for (let i: i64 = 0; i < 32; i++) {
      pIds.push(i % 7 === 0 ? null : i * 10);
      pVals.push(i % 5 === 0 ? null : (i as f64) * 0.25);
      pStrs.push(i % 6 === 0 ? null : i % 2 === 0 ? "alpha_repeated_value" : "beta_repeated_value");
      pBools.push(i % 9 === 0 ? null : i % 2 === 0);
    }
    const pqFrame = new DataFrame([
      Column.i64Nullable("id", pIds),
      Column.f64Nullable("val", pVals),
      Column.stringNullable("tag", pStrs),
      Column.booleanNullable("ok", pBools),
    ]);

    for (let ci: usize = 0; ci < codecs.length; ci++) {
      const codec = codecs[ci];
      const pqPath = join(dir, \`frame_\${codec}.parquet\`);
      pqFrame.writeParquet(pqPath, { codec });
      const loaded = DataFrame.readParquet(pqPath);
      assert(loaded.rowCount() === 32, \`parquet \${codec} rowCount\`);
      assert(loaded.colCount() === 4, \`parquet \${codec} colCount\`);
      for (let r: i64 = 0; r < 32; r++) {
        assert(
          loaded.column("id").isNull(r) === pqFrame.column("id").isNull(r),
          \`parquet \${codec} id null \${r}\`,
        );
        if (!pqFrame.column("id").isNull(r)) {
          assert(
            loaded.column("id").getI64(r) === pqFrame.column("id").getI64(r),
            \`parquet \${codec} id val \${r}\`,
          );
        }
        assert(
          loaded.column("val").isNull(r) === pqFrame.column("val").isNull(r),
          \`parquet \${codec} val null \${r}\`,
        );
        if (!pqFrame.column("val").isNull(r)) {
          assert(
            approx(
              loaded.column("val").getF64(r) ?? 0.0,
              pqFrame.column("val").getF64(r) ?? 0.0,
            ),
            \`parquet \${codec} f64 val \${r}\`,
          );
        }
        assert(
          loaded.column("tag").isNull(r) === pqFrame.column("tag").isNull(r),
          \`parquet \${codec} tag null \${r}\`,
        );
        if (!pqFrame.column("tag").isNull(r)) {
          assert(
            loaded.column("tag").getString(r) === pqFrame.column("tag").getString(r),
            \`parquet \${codec} tag val \${r}\`,
          );
        }
        assert(
          loaded.column("ok").isNull(r) === pqFrame.column("ok").isNull(r),
          \`parquet \${codec} ok null \${r}\`,
        );
        if (!pqFrame.column("ok").isNull(r)) {
          assert(
            loaded.column("ok").getBoolean(r) === pqFrame.column("ok").getBoolean(r),
            \`parquet \${codec} ok val \${r}\`,
          );
        }
      }
    }

    // Parquet bounds and format validation errors
    let shortErr = false;
    try {
      DataFrame.fromParquet([80 as u8, 65 as u8, 82 as u8, 49 as u8]);
    } catch (e) {
      if (e instanceof FrameError) shortErr = true;
    }
    assert(shortErr, "parquet short buffer rejected");

    let badMagic = false;
    try {
      DataFrame.fromParquet([
        0 as u8, 0 as u8, 0 as u8, 0 as u8,
        0 as u8, 0 as u8, 0 as u8, 0 as u8,
        80 as u8, 65 as u8, 82 as u8, 49 as u8,
      ]);
    } catch (e) {
      if (e instanceof FrameError) badMagic = true;
    }
    assert(badMagic, "parquet bad header magic rejected");

    let badFooter = false;
    try {
      DataFrame.fromParquet([
        80 as u8, 65 as u8, 82 as u8, 49 as u8,
        0xff as u8, 0xff as u8, 0x00 as u8, 0x00 as u8,
        80 as u8, 65 as u8, 82 as u8, 49 as u8,
      ]);
    } catch (e) {
      if (e instanceof FrameError) badFooter = true;
    }
    assert(badFooter, "parquet oversized footer length rejected");

    // Table and HTML formatting
    const asciiTable = fromCsv.toTable({ style: "ascii", showTypes: true });
    assert(asciiTable.includes("Alice"), "ascii table contains Alice");
    assert(asciiTable.includes("i64"), "ascii table shows types");
    assert(asciiTable.includes("(3 rows x 4 cols)"), "ascii table shape");

    const mdTable = fromCsv.toTable({ style: "markdown" });
    assert(mdTable.includes("| id"), "markdown header");

    const truncTable = pqFrame.toTable({ maxRows: 4, maxColWidth: 12 });
    assert(truncTable.includes("..."), "truncated table has ellipsis");
    assert(truncTable.includes("(32 rows x 4 cols, showing 4)"), "truncated shape");

    const html = fromCsv.toHtml({ maxRows: 2 });
    assert(html.includes('<table class="fish-dataframe">'), "html table tag");
    assert(html.includes("Alice"), "html content");
    assert(html.includes("(3 rows x 4 cols)"), "html truncation footer");
  } finally {
    try {
      if (dir !== "") rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
}

function wrapParquet(pages: Ref<u8[]>, footer: Ref<u8[]>): u8[] {
  let out: u8[] = [80 as u8, 65 as u8, 82 as u8, 49 as u8];
  for (let i: usize = 0; i < pages.length; i++) out.push(pages[i]);
  for (let i: usize = 0; i < footer.length; i++) out.push(footer[i]);
  const fl = footer.length as i64;
  out.push((fl & 0xff) as u8);
  out.push(((fl >> 8) & 0xff) as u8);
  out.push(((fl >> 16) & 0xff) as u8);
  out.push(((fl >> 24) & 0xff) as u8);
  out.push(80 as u8);
  out.push(65 as u8);
  out.push(82 as u8);
  out.push(49 as u8);
  return out;
}

function assertParquetThrows(buf: Ref<u8[]>, label: string): void {
  let threw = false;
  try {
    DataFrame.fromParquet(buf);
  } catch (e) {
    if (e instanceof FrameError) threw = true;
  }
  assert(threw, label);
}

function testParquetMalformedInputs(): void throws FrameError {
  // 1. Huge varint binary length in Thrift footer (i64 addition wraparound check)
  // Field 6 (created_by, binary = type 8): delta=6 -> 0x68, varint length = 0x7fffffffffffffff
  const wrapFooter: u8[] = [
    0x68 as u8,
    0xff as u8, 0xff as u8, 0xff as u8, 0xff as u8,
    0xff as u8, 0xff as u8, 0xff as u8, 0xff as u8,
    0x7f as u8,
    0x00 as u8,
  ];
  assertParquetThrows(wrapParquet([], wrapFooter), "parquet huge varint binary length rejected");

  // 2. Inflated FileMetaData.num_rows with 0 row groups (OOM bomb)
  // field 1 (version=1): 0x15, 0x02; field 2 (schema list of 2 structs): 0x19, 0x2c,
  //   root { field 4 name="s" (0x48,0x01,0x73), field 5 num_children=1 (0x15,0x02), stop },
  //   leaf { field 1 type=2 INT64 (0x15,0x04), field 4 name="a" (0x38,0x01,0x61), stop }
  // field 3 (num_rows = 50000000 -> zigzag 100000000): 0x16, 0x80, 0x84, 0xaf, 0x2f
  // field 4 (row_groups = empty list): 0x19, 0x0c, stop
  const oomFooter: u8[] = [
    0x15 as u8, 0x02 as u8,
    0x19 as u8, 0x2c as u8,
    0x48 as u8, 0x01 as u8, 0x73 as u8, 0x15 as u8, 0x02 as u8, 0x00 as u8,
    0x15 as u8, 0x04 as u8, 0x38 as u8, 0x01 as u8, 0x61 as u8, 0x00 as u8,
    0x16 as u8, 0x80 as u8, 0x84 as u8, 0xaf as u8, 0x2f as u8,
    0x19 as u8, 0x0c as u8,
    0x00 as u8,
  ];
  assertParquetThrows(wrapParquet([], oomFooter), "parquet inflated num_rows with 0 row groups rejected");

  // 3. Negative numValues in DataPageHeader (mutate a valid 1-row Parquet buffer)
  // Build a valid 1-row i64 Parquet file, then patch DataPageHeader.num_values (zigzag 1 -> 0x02)
  // to zigzag(-1) = 0x01, and also test oversized ph.numValues = 10000000.
  const oneRow = new DataFrame([Column.i64("x", [42])]);
  const validPq = oneRow.toParquet({ codec: "uncompressed" });
  // PageHeader starts at byte 4:
  //   0x15 0x00 (type=0 DATA), 0x15 0x10 (uncomp=8), 0x15 0x10 (comp=8),
  //   0x2c (field 5 DataPageHeader struct), 0x15 0x02 (num_values=1), ...
  assert(validPq[4] === (0x15 as u8) && validPq[10] === (0x2c as u8) && validPq[12] === (0x02 as u8), "expected DataPageHeader layout");
  let negPage: u8[] = [];
  for (let i: usize = 0; i < validPq.length; i++) negPage.push(validPq[i]);
  negPage[12] = 0x01 as u8; // zigzag(-1) = 1
  assertParquetThrows(negPage, "parquet negative DataPageHeader.num_values rejected");

  // 4. Oversized DataPageHeader.num_values (RLE bomb: 64 values in a 1-row column)
  let bombPage: u8[] = [];
  for (let i: usize = 0; i < validPq.length; i++) bombPage.push(validPq[i]);
  bombPage[12] = 0x7e as u8; // zigzag(63) = 126 > targetValues(1)
  assertParquetThrows(bombPage, "parquet oversized DataPageHeader.num_values rejected");

  // 5. Dictionary page on a BOOLEAN column rejected
  const boolOne = new DataFrame([Column.boolean("b", [true])]);
  const validBoolPq = boolOne.toParquet({ codec: "uncompressed" });
  // Byte 5 is PageHeader.type (zigzag 0 -> 0x00). Patch to zigzag(2) = 0x04 (DICTIONARY_PAGE).
  assert(validBoolPq[4] === (0x15 as u8) && validBoolPq[5] === (0x00 as u8), "expected boolean PageHeader layout");
  let boolDictPq: u8[] = [];
  for (let i: usize = 0; i < validBoolPq.length; i++) boolDictPq.push(validBoolPq[i]);
  boolDictPq[5] = 0x04 as u8;
  assertParquetThrows(boolDictPq, "parquet dictionary page on BOOLEAN column rejected");
}

function main(): void throws FrameError | IoError {
  testConstructionAndValidation();
  testSimdFilterSelectSortAndAgg();
  testJoins();
  testCsvJsonlParquetAndDisplay();
  testParquetMalformedInputs();
  console.log("ok");
}
`;
    const out = runCompiled("std_frame_e2e", src);
    same(out.trim(), "ok", "std_frame e2e output");
  },
);
