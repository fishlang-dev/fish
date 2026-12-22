// expect: between messages: 9 timeouts
// expect: tx 731 0/100: insert 1 ann, update 1 bea, delete 1 bea, truncate
// expect: confirmed: 0/0 0/0
// expect: inside messages: only timeouts until the end
// expect: tx 732 0/200: insert 2 cy, delete 2 cy
// expect: tx 733 0/300: insert 3 di
// expect: confirmed while part read: 0/200 0/200
// expect: tx 734 0/400: 40000 inserts, in order
// expect: tx 735 0/500: 300000 truncates
// expect: confirmed: 0/500
// expect: the Postgres server sent a malformed message
// expect: the replication stream sent a message that couldn't be read; connect again to go on from the last acked position
// std:postgres's Replication.next dropped by a race with a timeout, wherever it has got to, against a
// fake walsender in fake.fsh: the next call goes on with the same transaction, none of its changes
// lost, and a position is only confirmed once it is acked.
import {
  PostgresError,
  Replication,
  RowError,
  type CommittedChanges,
} from "std:postgres";
import {
  begin,
  commit,
  cut,
  joined,
  keepalive,
  relation,
  row,
  truncate,
  walsender,
} from "./fake.fsh";

type User = { id: i64; name: string };

async function late(ms: i64): Promise<null> {
  await sleep(ms);
  return null;
}

function shown(tx: Ref<CommittedChanges>): string throws RowError {
  let parts: string[] = [];
  for (const c of tx.changes) {
    if (c.kind === "truncate") {
      parts.push("truncate");
      continue;
    }
    const u = c.row<User>();
    parts.push(`${c.kind} ${u.id} ${u.name}`);
  }
  return `tx ${tx.xid} ${tx.lsn}: ${parts.join(", ")}`;
}

// The next transaction, by calls each given `ms`.
async function patient(
  cdc: Mut<Replication>,
  ms: i64,
): Promise<CommittedChanges> throws PostgresError | IoError | AbortError {
  while (true) {
    const got = await Promise.race([cdc.next(), late(ms)]);
    if (got !== null) return got;
  }
}

async function main(): Promise<void> throws
  IoError | AbortError | TypeError | PostgresError | RowError {
  const sent = new Channel<u8[]>(64);
  const seen = new Channel<string>(64);
  const port = await walsender(sent.clone(), seen.clone());
  let cdc = await Replication.connect(
    `postgres://fish@127.0.0.1:${port}/app`,
    "app",
  );

  const steps = [
    begin(731),
    keepalive(),
    relation(),
    row("I", 1, "ann"),
    row("U", 1, "bea"),
    keepalive(),
    row("D", 1, "bea"),
    truncate(1),
  ];
  let timeouts = 0;
  if ((await Promise.race([cdc.next(), late(5)])) === null) timeouts++;
  for (const step of steps) {
    await sent.send(step.clone());
    if ((await Promise.race([cdc.next(), late(20)])) === null) timeouts++;
  }
  console.log(`between messages: ${timeouts} timeouts`);
  await sent.send(commit(0x100));
  const first = await cdc.next();
  console.log(shown(first));
  console.log(
    `confirmed: ${(await seen.receive()) ?? ""} ${(await seen.receive()) ?? ""}`,
  );

  const bytes = joined([
    begin(732),
    row("I", 2, "cy"),
    row("D", 2, "cy"),
    commit(0x200),
  ]);
  let early = false;
  const size = bytes.length as i64;
  for (let at: i64 = 0; at + 7 < size; at += 7) {
    await sent.send(bytes.slice(at, at + 7));
    if ((await Promise.race([cdc.next(), late(4)])) !== null) early = true;
  }
  console.log(
    `inside messages: ${early ? "a transaction early" : "only timeouts until the end"}`,
  );
  await sent.send(bytes.slice(size - ((size - 1) % 7) - 1, size));
  const second = await cdc.next();
  console.log(shown(second));

  await sent.send(joined([begin(733), row("I", 3, "di")]));
  await Promise.race([cdc.next(), late(20)]);
  await cdc.ack(second.lsn);
  await sent.send(keepalive());
  await Promise.race([cdc.next(), late(20)]);
  await sent.send(commit(0x300));
  const third = await cdc.next();
  console.log(shown(third));
  console.log(
    `confirmed while part read: ${(await seen.receive()) ?? ""} ${(await seen.receive()) ?? ""}`,
  );

  // Large enough that a call stops for other tasks, and is cancelled, with bytes already read.
  let rows: u8[][] = [begin(734)];
  for (let i: i64 = 0; i < 40000; i++)
    rows.push(row("I", i, "a name of some length"));
  rows.push(commit(0x400));
  await sent.send(joined(rows));
  const large = await patient(cdc, 1);
  let ordered = true;
  let id: i64 = 0;
  for (const c of large.changes) if (c.row<User>().id !== id++) ordered = false;
  console.log(
    `tx ${large.xid} ${large.lsn}: ${large.changes.length} inserts, ${ordered ? "in order" : "out of order"}`,
  );

  await sent.send(joined([begin(735), truncate(300000), commit(0x500)]));
  const wide = await patient(cdc, 1);
  console.log(`tx ${wide.xid} ${wide.lsn}: ${wide.changes.length} truncates`);
  await cdc.ack(wide.lsn);
  console.log(`confirmed: ${(await seen.receive()) ?? ""}`);

  // A message it can't read ends the stream, however often next is called after it.
  await sent.send(
    joined([begin(736), row("I", 1, "ann"), cut(), commit(0x600)]),
  );
  for (let i = 0; i < 2; i++) {
    try {
      console.log(shown(await cdc.next()));
    } catch (e) {
      console.log(e.message);
    }
  }
  await cdc.close();
}
