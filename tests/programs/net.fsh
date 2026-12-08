// case: net_listen
// expect: listening true
// expect: hi
// expect: second refused 0
// expect: a closed 0
// expect: finished
// listen runs a handler per connection, closes connections past maxConnections at once, and once
// stopped closes those still open after the grace period and settles finished.
import { listen, ListenInfo } from "std:net";
async function echo(conn: TcpStream): Promise<void> throws IoError {
  while (true) {
    const got = await conn.read(1024);
    if (got.length === 0) return;
    await conn.write(got);
  }
}
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const server = await listen({ port: 0, hostname: "127.0.0.1", maxConnections: 1, gracePeriod: 100, onListen: (info: ListenInfo) => { seen.port.store(info.port); } }, async (conn: TcpStream) => {
    try {
      await echo(conn);
    } catch (e) {}
  });
  console.log("listening", found.port.load() === server.port);
  const a = await TcpStream.connect("127.0.0.1", server.port);
  await a.write(new TextEncoder().encode("hi"));
  const back = await a.read(10);
  console.log(new TextDecoder().decode(back));
  const b = await TcpStream.connect("127.0.0.1", server.port);
  const none = await b.read(10);
  console.log("second refused", none.length);
  server.stop();
  await server.finished;
  const after = await a.read(10);
  console.log("a closed", after.length);
  console.log("finished");
}
// case: net_listen_signal
// expect: served 2
// expect: stopped
// A server given a signal stops when it aborts, after the connections in flight finish.
import { listen } from "std:net";
async function main(): Promise<void> throws IoError {
  const stop = new AbortController();
  const count = shared({ n: new Atomic(0) });
  const seen = count.clone();
  const server = await listen({ port: 0, hostname: "127.0.0.1", signal: stop.signal }, async (conn: TcpStream) => {
    seen.n.add(1);
    try {
      await conn.write(new TextEncoder().encode("bye"));
    } catch (e) {}
    conn.shutdown("both");
  });
  for (let i = 0; i < 2; i++) {
    const c = await TcpStream.connect("127.0.0.1", server.port);
    const got = await c.read(10);
    if (got.length !== 3) console.log("short read", got.length);
  }
  console.log("served", count.n.load());
  stop.abort();
  await server.finished;
  console.log("stopped");
}
// case: net_listen_options
// expect: listen's maxConnections must be positive, and its idleTimeout and gracePeriod 0 or more
// Options out of range are refused before anything listens.
import { listen } from "std:net";
async function main(): Promise<void> {
  try {
    await listen({ port: 0, maxConnections: 0 }, async (conn: TcpStream) => {});
  } catch (e) {
    console.log(e.message);
  }
}
