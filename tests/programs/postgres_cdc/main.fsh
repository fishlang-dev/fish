// expect: startup replication=database
// expect: query DO $fish$
// expect: query CREATE_REPLICATION_SLOT app
// expect: query START_REPLICATION SLOT
// expect: tx 731 0/16B3748 2024-01-02T03:04:05.000Z 3
// expect: insert public.users 1 ann
// expect: update public.users 1 bea was ann
// expect: delete public.users 1
// expect: status 0/16B3748
// expect: status 0/16B3748
// expect: tx 732 0/16B3800 1
// expect: truncate public.users
// expect: status 0/16B3800
// expect: terminated
// expect: again: replication=database, DO $fish$, CREATE_REPLICATION_SLOT app, START_REPLICATION SLOT
// expect: TypeError: '16B3748' isn't an LSN, which reads like 0/16B3748
// expect: TypeError: a replication slot's name is 1 to 63 lowercase letters, digits and underscores, not 'App'
// expect: dropped: startup replication=database, query DROP_REPLICATION_SLOT app, terminated
// std:postgres's Replication against a fake walsender in fake.fsh: the publication and slot made
// on connect, a duplicate slot taken as the one to resume, pgoutput's inserts, updates, deletes and
// truncates read as typed rows per committed transaction, keepalives answered and acks sent as
// standby status updates.
import { PostgresError, Replication, RowError, type RowChange } from "std:postgres";
import { fakeWalsender } from "./fake.fsh";

type User = { id: i64; name: string | null };

function show(c: Ref<RowChange>): void throws RowError {
  const where = `${c.schema}.${c.table}`;
  if (c.kind === "truncate") {
    console.log(c.kind, where);
    return;
  }
  const u = c.row<User>();
  const old = c.old<User>();
  if (c.kind === "update" && old !== null) console.log(c.kind, where, u.id, u.name ?? "null", "was", old.name ?? "null");
  else if (c.kind === "delete") console.log(c.kind, where, u.id);
  else console.log(c.kind, where, u.id, u.name ?? "null");
}

async function drain(seen: Ref<Channel<string>>, n: i64): Promise<string[]> {
  let out: string[] = [];
  for (let i: i64 = 0; i < n; i++) {
    const line = await seen.receive();
    if (line !== null) out.push(line);
  }
  return out;
}

async function main(): Promise<void> throws IoError | AbortError | TypeError | PostgresError | RowError {
  const seen = new Channel<string>(32);
  const port = await fakeWalsender(seen.clone());
  const url = `postgres://fish@127.0.0.1:${port}/app`;
  let cdc = await Replication.connect(url, "app");
  const opened = await drain(seen, 4);
  for (const line of opened) console.log(line);
  const first = await cdc.next();
  console.log("tx", first.xid, first.lsn, first.committedAt.toISOString(), first.changes.length);
  for (const c of first.changes) show(c);
  await cdc.ack(first.lsn);
  const second = await cdc.next();
  const statuses = await drain(seen, 2);
  for (const line of statuses) console.log(line);
  console.log("tx", second.xid, second.lsn, second.changes.length);
  for (const c of second.changes) show(c);
  await cdc.ack(second.lsn);
  await cdc.close();
  const ended = await drain(seen, 2);
  for (const line of ended) console.log(line);

  let again = await Replication.connect(url, "app", { publication: "app", tables: ["public.users"] });
  const reopened = await drain(seen, 4);
  console.log("again:", reopened.map((l) => l.replace(/^(startup|query) /, "")).join(", "));
  try {
    await again.ack("16B3748");
  } catch (e) {
    console.log("TypeError:", e.message);
  }
  await again.close();
  await drain(seen, 1);
  try {
    await Replication.dropSlot(url, "App");
  } catch (e) {
    if (e instanceof TypeError) console.log("TypeError:", e.message);
  }
  await Replication.dropSlot(url, "app");
  const dropped = await drain(seen, 3);
  console.log("dropped:", dropped.join(", "));
}
