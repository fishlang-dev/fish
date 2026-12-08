import { shutdown } from "std:process";

// A raw TCP server: listen accepts connections and runs the handler on each in a task of its own,
// tracked as serve tracks its connections. It stops at the first SIGINT or SIGTERM, or at its own
// signal or stop(): nothing new is accepted, connections still open get gracePeriod to finish, and
// then are shut down.

// port 0 picks a free one, which onListen and the server's port then give. maxConnections caps
// the connections open at once, past which a new one is closed at once, 1024 by default;
// idleTimeout fails a read that waits that long, in milliseconds, 0 for none, the default;
// gracePeriod is how long open connections get once the server stops, 10000 by default.
export type ListenOptions = { port?: i64; hostname?: string; signal?: AbortSignal; onListen?: (info: ListenInfo) => void; maxConnections?: i64; idleTimeout?: i64; gracePeriod?: i64 };
export type ListenInfo = { hostname: string; port: i64 };

// A running TCP server, as listen gives it once it listens. Dropping it leaves it running.
export class TcpServer {
  readonly port: i64;
  #stopper: AbortController;
  #ended: Channel<boolean>;

  constructor(port: i64, stopper: AbortController, ended: Channel<boolean>) {
    this.port = port;
    this.#stopper = stopper;
    this.#ended = ended;
  }

  // Stops accepting, as a shutdown signal would; finished settles once the last connection ends.
  stop(): void {
    this.#stopper.abort();
  }

  // Settles once the server has stopped and its last connection has ended.
  get finished(): Promise<void> {
    return __netFinished(this.#ended.clone());
  }
}

async function __netFinished(ended: Channel<boolean>): Promise<void> {
  await ended.receive();
}

type __netLive = { count: Atomic<i64>; open: Lock<__netOpen[]>; ids: Atomic<i64> };
type __netOpen = { id: i64; conn: TcpStream };

export async function listen(options: ListenOptions, handler: (conn: TcpStream) => Promise<void>): Promise<TcpServer> throws IoError {
  const most = options.maxConnections ?? 1024;
  const idle = options.idleTimeout ?? 0;
  const grace = options.gracePeriod ?? 10000;
  if (most <= 0 || idle < 0 || grace < 0) throw new IoError("listen's maxConnections must be positive, and its idleTimeout and gracePeriod 0 or more");
  const hostname = options.hostname ?? "0.0.0.0";
  const made = await TcpListener.bind(hostname, options.port ?? 0);
  const bound = made.port;
  const told = options.onListen;
  if (told !== null) told({ hostname: hostname.clone(), port: bound });
  const stopper = new AbortController();
  const stop = AbortSignal.any([options.signal ?? shutdown(), stopper.signal]);
  const ended = new Channel<boolean>(1);
  const boxed: (conn: TcpStream) => Promise<void> = handler;
  spawn(__netAccept(made, boxed, stop, most, idle, grace, ended.clone()));
  return new TcpServer(bound, stopper, ended);
}

// The accept loop until the stop signal, then the drain: ended closes once every connection has.
async function __netAccept(listener: TcpListener, handler: (conn: TcpStream) => Promise<void>, stop: AbortSignal, most: i64, idle: i64, grace: i64, ended: Channel<boolean>): Promise<void> {
  const live = shared<__netLive>({ count: new Atomic(0), open: new Lock<__netOpen[]>([]), ids: new Atomic(0) });
  {
    const open = listener;
    while (true) {
      try {
        const conn = await open.accept(stop.clone());
        if (live.count.load() >= most) {
          conn.shutdown("both");
          continue;
        }
        if (idle > 0) conn.setReadTimeout(idle);
        live.count.add(1);
        const id = live.ids.add(1);
        const kept = conn.clone();
        live.open.update((o) => {
          o.push({ id: id, conn: kept.clone() });
        });
        spawn(__netTracked(conn, handler.clone(), live.clone(), id));
      } catch (e) {
        if (e instanceof AbortError) break;
        await sleep(50);
      }
    }
  }
  const deadline = Date.now() + grace;
  while (live.count.load() > 0 && Date.now() < deadline) await sleep(10);
  live.open.update((o) => {
    for (const c of o) c.conn.shutdown("both");
  });
  while (live.count.load() > 0) await sleep(10);
  ended.close();
}

// One connection's handler, in a task of its own so a panic ends only it.
async function __netTracked(conn: TcpStream, handler: (conn: TcpStream) => Promise<void>, live: shared<__netLive>, id: i64): Promise<void> {
  try {
    await spawn(__netCall(handler, conn)).join();
  } catch (e) {}
  live.open.update((o) => {
    for (let i = (o.length as i64) - 1; i >= 0; i--) if (o[i as usize].id === id) o.splice(i, 1);
  });
  live.count.sub(1);
}

async function __netCall(handler: (conn: TcpStream) => Promise<void>, conn: TcpStream): Promise<void> {
  await handler(conn);
}
