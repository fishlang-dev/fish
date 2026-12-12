// std:mysql against a real MySQL or MariaDB, when FISH_MYSQL_URL names one; skipped otherwise. The
// golden program tests/programs/mysql runs against a stand-in server every time.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

// A temporary table, so nothing outlives the connection; the pool is held to one connection, which
// a temporary table needs.
function program(): string {
  return `import { Pool, MysqlError, RowError } from "std:mysql";

type Row = { id: i64; name: string; note: string | null; ok: boolean; score: f64; raw: u8[]; price: string };

async function main(): Promise<void> throws IoError | AbortError | TypeError | MysqlError | RowError {
  const url = process.argv[2];
  const pool = await Pool.connect(url + (url.includes("?") ? "&" : "?") + "max=1");
  await pool.exec("CREATE TEMPORARY TABLE fish_items (id BIGINT AUTO_INCREMENT PRIMARY KEY, name VARCHAR(50) NOT NULL, note TEXT, ok BOOLEAN NOT NULL, score DOUBLE NOT NULL, raw VARBINARY(10) NOT NULL, price DECIMAL(10, 2) NOT NULL)");
  const bytes: u8[] = [1, 2];
  const first = await pool.run("INSERT INTO fish_items (name, note, ok, score, raw, price) VALUES (?, ?, ?, ?, ?, ?)", ["pen's", null, true, 1.25, bytes, "3.50"]);
  console.log("inserted", first.affectedRows, first.insertId);
  const rows = await pool.query<Row>("SELECT id, name, note, ok, score, raw, price FROM fish_items WHERE id >= ?", [1]);
  for (const r of rows) console.log(r.id, r.name, r.note, r.ok, r.score, r.raw, r.price);
  try {
    await pool.execute("INSERT INTO fish_items (id, name, ok, score, raw, price) VALUES (?, 'x', 0, 0, '', 0)", [1]);
  } catch (e) {
    if (e instanceof MysqlError) console.log("MysqlError", e.errno, e.sqlState);
  }
  await pool.close();
}
`;
}

test(
  "a real MySQL: typed rows, binary parameters, insert ids and errors",
  () => {
    const url = process.env.FISH_MYSQL_URL ?? "";
    if (url === "")
      skip("FISH_MYSQL_URL names no MySQL server to test against");
    const tmp = scratch("fish-mysql-");
    const binary = built(tmp, "real", program());
    const run = spawnSync(binary, [url]);
    removed(tmp);
    same(text(run.stderr), "", "the program's stderr");
    same(
      text(run.stdout),
      [
        "inserted 1 1",
        "1 pen's null true 1.25 [ 1, 2 ] 3.50",
        "MysqlError 1062 23000",
        "",
      ].join("\n"),
      "the program's output",
    );
  },
  { timeout: 60_000 },
);
