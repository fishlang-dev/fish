// std:postgres's Replication against a throwaway Postgres with wal_level = logical, when one is
// installed: a slot made, two committed transactions read as typed rows and acked, a truncate read
// after a reconnect with the acked ones not resent, and the slot dropped. tests/programs/postgres_cdc
// covers the protocol against a fake walsender.
import { spawnSync } from "std:child_process";
import { existsSync } from "std:fs";
import { built, freePort, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { PostgresError, Replication, RowError } from "std:postgres";

type Item = { id: i64; name: string | null; price: f64 | null };

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError {
  const url = process.argv[2]!;
  const mode = process.argv[3]!;
  if (mode === "drop") {
    await Replication.dropSlot(url, "fish_cdc");
    console.log("dropped");
    return;
  }
  let cdc = await Replication.connect(url, "fish_cdc", { tables: ["items"] });
  if (mode === "setup") {
    await cdc.close();
    console.log("slot ready");
    return;
  }
  const n = mode === "two" ? 2 : 1;
  for (let i = 0; i < n; i++) {
    const tx = await cdc.next();
    let parts: string[] = [];
    for (const c of tx.changes) {
      if (c.kind === "truncate") parts.push(\`truncate \${c.table}\`);
      else {
        const r = c.row<Item>();
        const o = c.old<Item>();
        parts.push(\`\${c.kind} \${c.table} \${r.id} \${r.name ?? "null"} \${r.price === null ? "null" : String(r.price)}\${o !== null ? " was " + (o.name ?? "null") : ""}\`);
      }
    }
    console.log(\`tx \${parts.join("; ")}\`);
    await cdc.ack(tx.lsn);
  }
  await cdc.close();
}
`;

// Where Postgres's binaries are: Homebrew's postgresql@17, else the directory of initdb on PATH.
function pgBin(): string {
  if (existsSync("/opt/homebrew/opt/postgresql@17/bin/initdb"))
    return "/opt/homebrew/opt/postgresql@17/bin";
  const found = text(
    spawnSync("sh", ["-c", "command -v initdb"]).stdout,
  ).trim();
  return found === "" ? "" : found.slice(0, found.lastIndexOf("/") as i64);
}

test(
  "a real Postgres: committed changes as typed rows, acked ones not resent, the slot dropped",
  () => {
    const bin = pgBin();
    if (bin === "")
      skip(
        "no initdb found, in /opt/homebrew/opt/postgresql@17/bin or on PATH",
      );
    const tmp = scratch("fish-cdc-");
    const binary = built(tmp, "cdc", PROGRAM);
    const port = freePort();
    const script = `tmp=$1 bin=$2 port=$3 app=$4
dir="$tmp/cluster"
"$bin/initdb" -D "$dir" -U fish --auth=trust -E UTF8 --no-locale > "$tmp/initdb.log" 2>&1 || { echo "initdb failed: $(cat "$tmp/initdb.log")"; exit 1; }
LC_ALL=\${LC_ALL:-C} "$bin/pg_ctl" -D "$dir" -o "-p $port -k $tmp -c listen_addresses=127.0.0.1 -c wal_level=logical" -l "$tmp/postgres.log" -w start > /dev/null 2>&1 || { echo "pg_ctl start failed: $(cat "$tmp/postgres.log")"; exit 1; }
trap '"$bin/pg_ctl" -D "$dir" -m immediate stop > /dev/null 2>&1' EXIT
url="postgres://fish@127.0.0.1:$port/postgres"
sql() { "$bin/psql" -h 127.0.0.1 -p "$port" -U fish -d postgres -qAt -c "$1"; }
sql "CREATE TABLE items (id bigint PRIMARY KEY, name text, price float8)"
sql "ALTER TABLE items REPLICA IDENTITY FULL"
"$app" "$url" setup 2>&1
sql "INSERT INTO items VALUES (1, 'pen', 1.5), (2, 'cup', null)"
sql "BEGIN; UPDATE items SET name = 'mug' WHERE id = 2; DELETE FROM items WHERE id = 1; COMMIT"
"$app" "$url" two 2>&1
sql "TRUNCATE items"
"$app" "$url" one 2>&1
"$app" "$url" drop 2>&1
sql "SELECT count(*) FROM pg_replication_slots"`;
    const run = spawnSync("sh", [
      "-c",
      script,
      "sh",
      tmp,
      bin,
      `${port}`,
      binary,
    ]);
    removed(tmp);
    same(
      text(run.stdout),
      [
        "slot ready",
        "tx insert items 1 pen 1.5; insert items 2 cup null",
        "tx update items 2 mug null was cup; delete items 1 pen 1.5",
        "tx truncate items",
        "dropped",
        "0",
        "",
      ].join("\n"),
      "the program's output",
    );
  },
  { timeout: 120_000 },
);
