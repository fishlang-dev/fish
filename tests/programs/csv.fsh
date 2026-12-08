// case: csv_parse_typed
// Columns are matched by the header's names, in any order; extra columns are ignored, a missing
// optional column and an empty optional number read as null, an empty string cell as "", and
// blank lines are skipped.
// expect: Ann 30 1.5 true - "Oslo"
// expect: B, b 4 null false note "q" ""
import { parseCsv, CsvError } from "std:csv";
type Person = { name: string; age: u8; score: f64 | null; active: boolean; note?: string; city: string };
function main() {
  const text = "city,age,name,active,score,note\r\nOslo,30,Ann,true,1.5,\n\n,4,\"B, b\",no,,\"note \"\"q\"\"\"\n";
  try {
    for (const p of parseCsv<Person>(text)) console.log(p.name, p.age, p.score, p.active, p.note === "" ? "-" : p.note, JSON.stringify(p.city));
  } catch (e) {
    console.log("error", e.message);
  }
}

// case: csv_parse_interface
// expect: 2 7 -3
import { parseCsv } from "std:csv";
interface Point {
  x: i32;
  y: Option<i64>;
}
function main() {
  try {
    const points = parseCsv<Point>("x,y\n2,7\n-3,\n");
    console.log(points[0]!.x, points[0]!.y, points[1]!.x);
  } catch (e) {
    console.log("error", e.message);
  }
}

// case: csv_parse_errors
// expect: row 1: column 'age': expected an integer from 0 to 255, got "300"
// expect: the header has no column 'age'
// expect: row 2: 1 fields, where the header has 2
// expect: row 1: column 'age' is empty
// expect: line 2: a quoted field is never closed
// expect: the text has no header line naming its columns
import { parseCsv, CsvError } from "std:csv";
type Row = { name: string; age: u8 };
function report(text: string) {
  try {
    parseCsv<Row>(text);
    console.log("parsed");
  } catch (e) {
    console.log(e.message);
  }
}
function main() {
  report("name,age\nx,300\n");
  report("name\nx\n");
  report("name,age\nx,1\ny\n");
  report("name,age\nx,\n");
  report("name,age\n\"x,1\n");
  report("");
}

// case: csv_records
// expect: [["a","b","c"],["1","x, y","he said \"hi\""],["multi\nline","","z"]]
// expect: [["a","b"],[""],["c","d"]]
// expect: line 1: a quote inside an unquoted field; quote the whole field and double the quote
// expect: line 2: a quoted field is followed by "b" rather than a comma or a line break
import { parseRecords } from "std:csv";
function main() {
  try {
    console.log(JSON.stringify(parseRecords("a,b,c\r\n1,\"x, y\",\"he said \"\"hi\"\"\"\n\"multi\nline\",,z\n")));
    console.log(JSON.stringify(parseRecords("a,b\n\nc,d")));
  } catch (e) {
    console.log("error", e.message);
  }
  try { parseRecords("a,b\"c"); } catch (e) { console.log(e.message); }
  try { parseRecords("x\n\"a\"b,c"); } catch (e) { console.log(e.message); }
}

// case: csv_reader_lines
// A quoted field running over lines is one record, its line break kept; chunks may split anywhere.
// expect: null
// expect: ["a","b\nc\"d","e"]
// expect: ["f","g"]
// expect: 0 0 1 0
// expect: ["x","q\"z","w"] ["n"]
import { CsvReader } from "std:csv";
function main() {
  try {
    let lines = new CsvReader();
    for (const l of ["a,\"b", "c\"\"d\",e", "f,g"]) console.log(JSON.stringify(lines.line(l)));
    let chunks = new CsvReader();
    let got: string[][] = [];
    let counts: string[] = [];
    for (const c of ["x,\"q", "\"", "\"z\",w\r", "\nn"]) {
      const done = chunks.feed(c);
      counts.push(String(done.length));
      for (const r of done) got.push(r.clone());
    }
    console.log(counts.join(" "));
    console.log(JSON.stringify(got[0]!), JSON.stringify(chunks.end()));
  } catch (e) {
    console.log("error", e.message);
  }
}

// case: csv_reader_stdin
// stdin: "name,qty\n"
// stdin: "\"bolts, small\",40\n"
// stdin: "\"two\n"
// stdin: "lines\",2\n"
// expect: name|qty
// expect: bolts, small|40
// expect: two\nlines|2
import { CsvReader } from "std:csv";
import { lines } from "std:stdin";
async function main(): Promise<void> {
  let reader = new CsvReader();
  try {
    for await (const line of lines()) {
      const record = reader.line(line);
      if (record !== null) console.log(record!.join("|").replaceAll("\n", "\\n"));
    }
  } catch (e) {
    console.log("error", e.message);
  }
}

// case: csv_write_objects
// An object type's fields are written in sorted order, an empty value as an empty cell.
// expect: "age,name,score\r\n30,Ann,1.5\r\n4,\"B, b\",\r\n"
import { toCsv } from "std:csv";
type Row = { name: string; age: i64; score: f64 | null };
function main() {
  const rows: Row[] = [{ name: "Ann", age: 30, score: 1.5 }, { name: "B, b", age: 4, score: null }];
  console.log(JSON.stringify(toCsv(rows)));
}

// case: csv_write_class
// A class's public fields are written in declaration order, its bases' first.
// expect: "id,sku,qty,ok\r\n1,\"say \"\"hi\"\"\",3,true\r\n"
import { toCsv } from "std:csv";
class Item {
  id: i64;
  constructor(id: i64) {
    this.id = id;
  }
}
class Line extends Item {
  sku: string;
  qty: u32;
  ok: boolean;
  private secret: string = "x";
  constructor(id: i64, sku: string, qty: u32) {
    super(id);
    this.sku = sku;
    this.qty = qty;
    this.ok = true;
  }
}
function main() {
  const lines = [new Line(1, "say \"hi\"", 3)];
  console.log(JSON.stringify(toCsv(lines)));
}

// case: csv_write_records
// Records written and read back are the same.
// expect: "a,\"b,c\"\r\n\"\"\"q\"\"\",\"l\nm\"\r\n"
// expect: true
// expect: plain,
import { toCsv, parseRecords, formatRecord } from "std:csv";
function main() {
  const records = [["a", "b,c"], ["\"q\"", "l\nm"]];
  const text = toCsv(records);
  console.log(JSON.stringify(text));
  try {
    console.log(JSON.stringify(parseRecords(text)) === JSON.stringify(records));
  } catch (e) {
    console.log("error", e.message);
  }
  console.log(formatRecord(["plain", ""]));
}

// case: csv_parse_bad_field
// error: 'parseCsv<Row>(text)' reads fields that are strings, booleans or numbers, or their Options
import { parseCsv } from "std:csv";
function main() {
  try {
    parseCsv<{ tags: string[] }>("tags\n");
  } catch (e) {}
}

// case: csv_parse_no_type
// error: 'parseCsv' takes the row type as its type argument, as in parseCsv<Row>(text)
import { parseCsv } from "std:csv";
function main() {
  try {
    const rows: { a: string }[] = parseCsv("a\n");
  } catch (e) {}
}

// case: csv_write_bad_field
// error: 'toCsv' writes fields that are strings, booleans or numbers, or their Options; 'tags' is 'string[]'
import { toCsv } from "std:csv";
function main() {
  const rows = [{ name: "a", tags: ["x"] }];
  console.log(toCsv(rows));
}

// case: csv_write_not_rows
// error: 'toCsv' writes rows that are objects, class instances or string arrays, not 'i64'
import { toCsv } from "std:csv";
function main() {
  const rows: i64[] = [1, 2];
  console.log(toCsv(rows));
}
