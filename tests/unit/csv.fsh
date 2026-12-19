// std:csv: records written by toCsv read back the same, whole and line by line from stdin.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { CsvReader, parseRecords, toCsv } from "std:csv";
import { text } from "std:stdin";
async function main(): Promise<void> {
  const input = await text();
  try {
    const whole = parseRecords(input);
    let reader = new CsvReader();
    let lined: string[][] = [];
    for (const line of input.split("\\n")) {
      const record = reader.line(line.endsWith("\\r") ? line.slice(0, -1) : line);
      if (record !== null) lined.push(record!.clone());
    }
    console.log(JSON.stringify(whole));
    console.log(JSON.stringify(lined.slice(0, whole.length as i64)));
    console.log(toCsv(whole) === input);
  } catch (e) {
    console.log("error", e.message);
  }
}
`;

// Fields with every character CSV treats specially, at the start, middle and end. Lines fed one
// at a time join a quoted field's lines with LF, so no field holds a CR.
function records(): string[][] {
  const pieces = ["", "a", ",", '"', "\n", " x ", "é"];
  let out: string[][] = [];
  for (const a of pieces) {
    let row: string[] = [];
    for (const b of pieces) row.push(a + b + a);
    out.push(row);
  }
  return out;
}

function field(f: string): string {
  return /[",\r\n]/.test(f) ? '"' + f.replaceAll('"', '""') + '"' : f;
}

test(
  "toCsv's text reads back to the same records, whole and line by line",
  () => {
    const dir = scratch("fish-csv-");
    const out = built(dir, "main", PROGRAM);
    const want = records();
    const input = want
      .map((r) => r.map((f) => field(f)).join(",") + "\r\n")
      .join("");
    const run = spawnSync(out, [], { input });
    same(text(run.stderr), "", "stderr");
    const shown = JSON.stringify(want);
    same(text(run.stdout), shown + "\n" + shown + "\ntrue\n", "stdout");
    removed(dir);
  },
  { timeout: 60_000 },
);
