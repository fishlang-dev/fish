// case: tcp_abort
// expect: accept: This operation was aborted
// expect: read: This operation was aborted
// expect: read later: This operation was aborted
// expect: wrote 3
// expect: io: can't connect: Connection refused
// Socket waits given an AbortSignal throw AbortError, or IoError for the system's reasons.
async function main(): Promise<void> throws IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  try {
    const conn = await listener.accept(AbortSignal.timeout(50));
    console.log("accepted");
  } catch (e) {
    if (e instanceof AbortError) console.log("accept:", e.message);
    else console.log("io:", e.message);
  }
  const port = listener.port;
  const c = await TcpStream.connect("127.0.0.1", port, AbortSignal.timeout(1000));
  const server = await listener.accept();
  const ctl = new AbortController();
  ctl.abort();
  try {
    const got = await c.read(10, ctl.signal);
  } catch (e) {
    if (e instanceof AbortError) console.log("read:", e.message);
    else console.log("io:", e.message);
  }
  try {
    const got = await c.read(10, AbortSignal.timeout(30));
  } catch (e) {
    if (e instanceof AbortError) console.log("read later:", e.message);
    else console.log("io:", e.message);
  }
  let bytes: u8[] = [1, 2, 3];
  await c.write(bytes, AbortSignal.timeout(1000));
  const got = await server.read(10);
  console.log("wrote", got.length);
  let free: i64 = 0;
  {
    const closed = await TcpListener.bind("127.0.0.1", 0);
    free = closed.port;
  }
  try {
    const refused = await TcpStream.connect("127.0.0.1", free, AbortSignal.timeout(1000));
  } catch (e) {
    if (e instanceof AbortError) console.log("aborted:", e.message);
    else console.log("io:", e.message);
  }
}
// case: tcp_ipv6
// expect: ::1 got hi
// expect: :: from IPv4 got hi
// expect: :: from IPv6 got hi
// IPv6 literals connect and listen, and "::" takes IPv4 clients too.
async function echo(host: string, to: string, what: string): Promise<void> throws IoError {
  const listener = await TcpListener.bind(host, 0);
  const c = await TcpStream.connect(to, listener.port);
  const server = await listener.accept();
  await c.write(new TextEncoder().encode("hi"));
  const got = await server.read(10);
  console.log(what, "got", new TextDecoder().decode(got));
}

async function main(): Promise<void> throws IoError {
  await echo("::1", "::1", "::1");
  await echo("::", "127.0.0.1", ":: from IPv4");
  await echo("::", "0:0:0:0:0:0:0:1", ":: from IPv6");
}
// case: tcp_lookup
// expect: got 2
// expect: ENOTFOUND getaddrinfo getaddrinfo ENOTFOUND no-such-host.invalid
// expect: lookup: This operation was aborted
// expect: over IPv6 got 2
// expect: refused: io can't connect: Connection refused
// Host names are looked up on the blocking pool, and an abort reaches a lookup still pending:
// the attempt's first poll waits on the pool, then the second future aborts it. localhost names
// ::1 and 127.0.0.1, so each listener is reached whichever comes first, and with neither
// listening the last address's refusal is the error.
async function attempt(what: string, host: string, port: i64, signal: AbortSignal): Promise<string> {
  try {
    const conn = await TcpStream.connect(host, port, signal);
    return what + ": connected";
  } catch (e) {
    if (e instanceof AbortError) return what + ": " + e.message;
    return what + ": io " + e.message;
  }
}

async function abortNow(ctl: AbortController): Promise<i64> {
  ctl.abort();
  return 0;
}

async function main(): Promise<void> throws IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const c = await TcpStream.connect("localhost", listener.port);
  const server = await listener.accept();
  await c.write(new TextEncoder().encode("hi"));
  const got = await server.read(10);
  console.log("got", got.length);
  try {
    const nowhere = await TcpStream.connect("no-such-host.invalid", 80);
  } catch (e) {
    if (e instanceof AbortError) console.log("aborted");
    else console.log(e.code, e.syscall, e.message);
  }
  const first = new AbortController();
  const [looked, a] = await Promise.all([attempt("lookup", "localhost", listener.port, first.signal.clone()), abortNow(first)]);
  console.log(looked);
  const six = await TcpListener.bind("::1", 0);
  const c6 = await TcpStream.connect("localhost", six.port);
  const server6 = await six.accept();
  await c6.write(new TextEncoder().encode("hi"));
  const got6 = await server6.read(10);
  console.log("over IPv6 got", got6.length);
  let free: i64 = 0;
  {
    const closed = await TcpListener.bind("::", 0);
    free = closed.port;
  }
  const refused = await attempt("refused", "localhost", free, new AbortController().signal);
  console.log(refused);
}
// case: tcp_lookup_many
// expect: 127.0.0.1 only failed 0
// expect: ::1 only failed 0
// Many connects to localhost at once against a server on one address: each whose first address
// is refused moves on to the next, however late the refusal lands.
async function one(port: i64): Promise<string> {
  try {
    const c = await TcpStream.connect("localhost", port);
    return "";
  } catch (e) {
    return e.code + " " + e.message;
  }
}

async function run(what: string, port: i64): Promise<void> {
  let tasks: Promise<string>[] = [];
  for (let i = 0; i < 100; i++) tasks.push(one(port));
  const all = await Promise.all(tasks);
  let bad: i64 = 0;
  for (const x of all) {
    if (x.length > 0) {
      bad++;
      if (bad < 3) console.log(what, x);
    }
  }
  console.log(what, "failed", bad);
}

async function main(): Promise<void> throws IoError {
  const four = await TcpListener.bind("127.0.0.1", 0);
  await run("127.0.0.1 only", four.port);
  const six = await TcpListener.bind("::1", 0);
  await run("::1 only", six.port);
}
// case: tcp_accept
// expect: accepted 50 50
// expect: refused true
async function serve(listener: TcpListener, n: i64): Promise<i64> throws IoError {
  let count = 0;
  for (let i = 0; i < n; i++) {
    const conn = await listener.accept();
    count++;
  }
  return count;
}

async function dial(port: i64): Promise<i64> {
  try {
    const conn = await TcpStream.connect("127.0.0.1", port);
    return 1;
  } catch (e) {
    return 0;
  }
}

async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const server = spawn(serve(listener, 50));
  let handles: JoinHandle<i64>[] = [];
  for (let i = 0; i < 50; i++) handles.push(spawn(dial(port)));
  let clients: i64 = 0;
  while (handles.length > 0) {
    const h = handles.pop()!;
    const one = await h;
    clients += one;
  }
  const accepted = await server;
  console.log("accepted", accepted, clients);
  // A port nothing listens on any more: bound, then closed as the block ends.
  let free: i64 = 0;
  {
    const closed = await TcpListener.bind("127.0.0.1", 0);
    free = closed.port;
  }
  try {
    const conn = await TcpStream.connect("127.0.0.1", free);
    console.log("refused", false);
  } catch (e) {
    console.log("refused", e.message.startsWith("can't connect"));
  }
}
// case: tcp_big_write
// expect: true
// A write larger than the socket holds waits for room, and all of it arrives.
async function sink(listener: TcpListener, size: i64): Promise<i64> throws IoError {
  const conn = await listener.accept();
  let total: i64 = 0;
  let sum: i64 = 0;
  while (total < size) {
    const got = await conn.read(100000);
    if (got.length === 0) return -1;
    for (const b of got) sum += b as i64;
    total += got.length as i64;
  }
  return sum;
}
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const size: i64 = 4000000;
  const h = spawn(sink(listener.clone(), size));
  const conn = await TcpStream.connect("127.0.0.1", listener.port);
  let bytes: u8[] = [];
  let want: i64 = 0;
  for (let i = 0; i < size; i++) { const v = (i % 251) as u8; bytes.push(v); want += i % 251; }
  await conn.write(bytes);
  const sum = await h;
  console.log(sum === want);
}
// case: tcp_broken_pipe
// expect: write failed true
// expect: still running
// Writing to a peer that has gone throws an IoError rather than ending the program.
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const conn = await TcpStream.connect("127.0.0.1", listener.port);
  {
    const server = await listener.accept();
  }
  await sleep(20);
  try {
    for (let i = 0; i < 100; i++) {
      let b: u8[] = [];
      for (let j = 0; j < 100000; j++) b.push(7);
      await conn.write(b);
    }
    console.log("wrote all");
  } catch (e) {
    console.log("write failed", e.message.startsWith("can't write"));
  }
  try {
    const got = await conn.read(10);
  } catch (e) {
  }
  console.log("still running");
}
// case: tcp_duplex
// expect: 4000000 true
// One task reads a socket while another writes it, through a clone of the stream.
async function echo(listener: TcpListener): Promise<void> throws IoError {
  const conn = await listener.accept();
  while (true) {
    const got = await conn.read(65536);
    if (got.length === 0) return;
    await conn.write(got);
  }
}
async function writer(conn: TcpStream, size: i64): Promise<void> throws IoError {
  let bytes: u8[] = [];
  for (let i = 0; i < size; i++) bytes.push((i % 251) as u8);
  await conn.write(bytes);
}
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const size: i64 = 4000000;
  const e = spawn(echo(listener.clone()));
  const conn = await TcpStream.connect("127.0.0.1", listener.port);
  const w = spawn(writer(conn.clone(), size));
  let total: i64 = 0;
  let ok = true;
  while (total < size) {
    const got = await conn.read(65536);
    if (got.length === 0) break;
    for (const b of got) { if ((b as i64) !== (total % 251)) ok = false; total++; }
  }
  await w;
  console.log(total, ok);
}
// case: tcp_echo
// expect: echoed 50
// expect: closed 0
// A server echoing each connection on its own task, and 50 clients at once.
async function echo(conn: TcpStream): Promise<void> {
  try {
    while (true) {
      const got = await conn.read(64);
      if (got.length === 0) return;
      await conn.write(got);
    }
  } catch (e) {
    console.log("echo failed:", e.message);
  }
}

async function serve(listener: TcpListener, n: i64): Promise<void> throws IoError {
  for (let i = 0; i < n; i++) {
    const conn = await listener.accept();
    spawn(echo(conn));
  }
}

async function client(port: i64, i: i64): Promise<i64> throws IoError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  const sent = `hello from client ${i}, ünïcødé 🐟`;
  const bytes = new TextEncoder().encode(sent);
  const size = bytes.length;
  await conn.write(bytes);
  // Small reads split characters across them, so the bytes are gathered before decoding.
  let all: u8[] = [];
  while (all.length < size) {
    const got = await conn.read(7);
    if (got.length === 0) return 0;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all) === sent ? 1 : 0;
}

async function check(port: i64, i: i64): Promise<i64> {
  try {
    const ok = await client(port, i);
    return ok;
  } catch (e) {
    console.log("client failed:", e.message);
    return 0;
  }
}

async function closing(listener: TcpListener): Promise<void> throws IoError {
  const conn = await listener.accept();
}

async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const server = spawn(serve(listener, 50));
  let handles: JoinHandle<i64>[] = [];
  for (let i = 0; i < 50; i++) handles.push(spawn(check(port, i)));
  let echoed: i64 = 0;
  while (handles.length > 0) {
    const h = handles.pop()!;
    const one = await h;
    echoed += one;
  }
  await server;
  console.log("echoed", echoed);
  // A server that accepts and at once drops the connection: the client reads the end.
  const other = await TcpListener.bind("127.0.0.1", 0);
  const otherPort = other.port;
  const done = spawn(closing(other));
  const conn = await TcpStream.connect("127.0.0.1", otherPort);
  await done;
  const end = await conn.read(16);
  console.log("closed", end.length);
}
// case: tcp_errors
// expect: 'nowhere' is not an IP address like 127.0.0.1 or ::1; host names aren't looked up
// expect: '[::1]' is not an IP address like 127.0.0.1 or ::1; host names aren't looked up
// expect: can't listen there: Address already in use
// expect: port 70000 is outside 0 to 65535
async function main(): Promise<void> throws IoError {
  try {
    const l = await TcpListener.bind("nowhere", 0);
    console.log("bound");
  } catch (e) {
    console.log(e.message);
  }
  try {
    const l = await TcpListener.bind("[::1]", 0);
    console.log("bound");
  } catch (e) {
    console.log(e.message);
  }
  const first = await TcpListener.bind("127.0.0.1", 0);
  try {
    const again = await TcpListener.bind("127.0.0.1", first.port);
    console.log("bound twice");
  } catch (e) {
    console.log(e.message);
  }
  try {
    const c = await TcpStream.connect("127.0.0.1", 70000);
  } catch (e) {
    console.log(e.message);
  }
}
// case: tcp_read_zero
// expect: 'read' needs room for at least 1 byte, not 0
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const conn = await TcpStream.connect("127.0.0.1", listener.port);
  try {
    const got = await conn.read(0);
  } catch (e) {
    console.log(e.message);
  }
}
// case: tcp_shared_listener
// expect: 20
// Two tasks accepting on one listener, cloned: each is woken in turn.
async function serve(listener: TcpListener, n: i64): Promise<i64> throws IoError {
  for (let i = 0; i < n; i++) {
    const conn = await listener.accept();
  }
  return n;
}
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const a = spawn(serve(listener.clone(), 10));
  const b = spawn(serve(listener, 10));
  for (let i = 0; i < 20; i++) {
    const c = await TcpStream.connect("127.0.0.1", port);
  }
  const x = await a;
  const y = await b;
  console.log(x + y);
}
// case: tcp_shutdown
// expect: main done
// Tasks still waiting on sockets when main ends are dropped with them, leaking nothing.
async function reader(listener: TcpListener): Promise<void> throws IoError {
  const conn = await listener.accept();
  const got = await conn.read(10);
  console.log("never", got.length);
}

async function acceptor(listener: TcpListener): Promise<void> throws IoError {
  const conn = await listener.accept();
  console.log("never");
}

async function hold(conn: TcpStream): Promise<void> {
  await sleep(100000);
}

async function main(): Promise<void> throws IoError {
  const first = await TcpListener.bind("127.0.0.1", 0);
  const port = first.port;
  const second = await TcpListener.bind("127.0.0.1", 0);
  spawn(reader(first));
  spawn(acceptor(second));
  const conn = await TcpStream.connect("127.0.0.1", port);
  spawn(hold(conn));
  await sleep(20);
  console.log("main done");
}
// case: tcp_sync_main
// error: 'TcpListener.bind' works only when 'main' is an async function, whose runtime waits on sockets
function main() {
  const l = TcpListener.bind("127.0.0.1", 0);
}
// case: tcp_write_string
// error: 'write' takes the bytes to send as a 'u8[]', like 'new TextEncoder().encode(text)', not '"hello"'
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const conn = await TcpStream.connect("127.0.0.1", listener.port);
  await conn.write("hello");
}
// case: tcp_error_fields
// expect: ECONNREFUSED connect null
async function main(): Promise<void> {
  try {
    const conn = await TcpStream.connect("127.0.0.1", 1);
  } catch (e) {
    console.log(e.code, e.syscall, e.path);
  }
}
// case: tcp_half_close
// expect: server got ping, then end 0
// expect: client got pong
// expect: write after shutdown: can't write: Broken pipe
// expect: client end 0
// shutdown() closes the write half: the server reads to the end of what was sent and still
// answers, the client reads it, and a write on the closed half fails. shutdown("both") then ends
// the client's reads.
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const c = await TcpStream.connect("127.0.0.1", listener.port);
  const server = await listener.accept();
  await c.write(new TextEncoder().encode("ping"));
  c.shutdown();
  const ping = await server.read(10);
  const end = await server.read(10);
  console.log("server got " + new TextDecoder().decode(ping) + ", then end", end.length);
  await server.write(new TextEncoder().encode("pong"));
  const pong = await c.read(10);
  console.log("client got", new TextDecoder().decode(pong));
  try {
    await c.write(new TextEncoder().encode("late"));
    console.log("wrote late");
  } catch (e) {
    console.log("write after shutdown:", e.message);
  }
  c.shutdown("both");
  const after = await c.read(10);
  console.log("client end", after.length);
}
// case: tcp_shutdown_read
// expect: read end 0
// expect: server got hello
// shutdown("read") ends the stream's own reads while its writes still go out.
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const c = await TcpStream.connect("127.0.0.1", listener.port);
  const server = await listener.accept();
  c.shutdown("read");
  const got = await c.read(10);
  console.log("read end", got.length);
  await c.write(new TextEncoder().encode("hello"));
  const hello = await server.read(10);
  console.log("server got", new TextDecoder().decode(hello));
}
// case: tcp_shutdown_unknown_half
// error: 'shutdown' closes "read", "write" or "both", not "out"
async function main(): Promise<void> throws IoError {
  const c = await TcpStream.connect("127.0.0.1", 1);
  c.shutdown("out");
}
// case: tcp_shutdown_unknown_half_at_run_time
// panic: a stream's 'shutdown' takes 'read', 'write' or 'both'
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const c = await TcpStream.connect("127.0.0.1", listener.port);
  const how = ["out"][0];
  c.shutdown(how);
}
// case: tcp_addresses
// expect: listener 127.0.0.1 true
// expect: client local 127.0.0.1, peer is the listener true
// expect: server peer is the client true local is the listener true
// expect: ipv6 ::1 true
// localAddr and peerAddr give a socket's own address and its peer's as { host, port }, IPv6 hosts
// unbracketed.
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const at = listener.localAddr();
  console.log("listener", at.host, at.port === listener.port);
  const c = await TcpStream.connect("127.0.0.1", listener.port);
  const server = await listener.accept();
  const mine = c.localAddr();
  const theirs = c.peerAddr();
  console.log("client local " + mine.host + ", peer is the listener", theirs.port === listener.port);
  const seen = server.peerAddr();
  const own = server.localAddr();
  console.log("server peer is the client", seen.port === mine.port && seen.host === mine.host, "local is the listener", own.port === listener.port);
  const six = await TcpListener.bind("::1", 0);
  const sixAt = six.localAddr();
  console.log("ipv6", sixAt.host, sixAt.port === six.port);
}
// case: tcp_listener_no_peer
// error: 'TcpListener' has no method 'peerAddr'
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const a = listener.peerAddr();
}
// case: tcp_options
// expect: options set
// expect: timed out ETIMEDOUT true
// expect: in time 1
// expect: io: a timeout is a number of milliseconds, or 0 for none EINVAL
async function late(c: TcpStream): Promise<void> throws IoError {
  await sleep(50);
  let bytes: u8[] = [7];
  await c.write(bytes);
}

async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const c = await TcpStream.connect("127.0.0.1", listener.port);
  const server = await listener.accept();
  c.setNoDelay();
  c.setNoDelay(false);
  c.setKeepAlive(true, 30000);
  c.setKeepAlive();
  c.setWriteTimeout(1000);
  console.log("options set");
  server.setReadTimeout(100);
  const began = Date.now();
  try {
    const got = await server.read(10);
    console.log("read", got.length);
  } catch (e) {
    console.log("timed out", e.code, Date.now() - began >= 90);
  }
  server.setReadTimeout(2000);
  const writer = spawn(late(c.clone()));
  const got = await server.read(10);
  console.log("in time", got.length);
  await writer;
  try {
    server.setWriteTimeout(-1);
  } catch (e) {
    console.log("io:", e.message, e.code);
  }
}
// case: tcp_option_argument
// error: 'setReadTimeout' takes the milliseconds a wait may take as an 'i64', or 0 for no limit, not 'boolean'
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const c = await TcpStream.connect("127.0.0.1", listener.port);
  c.setReadTimeout(true);
}
// case: tcp_cancelled_read
// expect: write raced 20000000
// expect: timed out: can't read: timed out 20000000
// expect: other read 3 raced
// expect: can't write: timed out, raced
// A read that loses a race leaves its task's other waits on the same socket as they were: a write
// waiting for room and its timeout, or another read. The peer does nothing until the race is lost.
const SIZE = 20000000;
// macOS says 'Operation timed out' where Linux says 'Connection timed out'.
function reason(message: string): string {
  return message.replace(/(Operation|Connection) timed out/, "timed out");
}
async function late(): Promise<string> {
  await sleep(20);
  return "raced";
}
async function read(conn: Ref<TcpStream>): Promise<string> throws IoError {
  const got = await conn.read(10);
  return `read ${got.length}`;
}
async function raced(
  conn: Ref<TcpStream>,
  lost: Channel<boolean>,
): Promise<string> throws IoError {
  const first = await Promise.race([read(conn), late()]);
  await lost.send(true);
  return first;
}
async function timed(
  conn: Ref<TcpStream>,
  lost: Channel<boolean>,
): Promise<string> {
  let said = "";
  try {
    said = await read(conn);
  } catch (e) {
    said = reason(e.message);
  }
  await lost.send(true);
  return said;
}
async function failing(conn: Ref<TcpStream>): Promise<string> {
  try {
    await conn.write(new Array<u8>(SIZE).fill(7));
    return "wrote";
  } catch (e) {
    return reason(e.message);
  }
}
async function drain(
  conn: TcpStream,
  lost: Channel<boolean>,
): Promise<i64> throws IoError {
  await lost.receive();
  let total: i64 = 0;
  while (total < SIZE) {
    const got = await conn.read(65536);
    if (got.length === 0) break;
    total += got.length as i64;
  }
  return total;
}
async function answer(
  conn: TcpStream,
  lost: Channel<boolean>,
): Promise<TcpStream> throws IoError {
  await lost.receive();
  await conn.write([1, 2, 3]);
  return conn;
}
async function main(): Promise<void> throws IoError {
  const lost = new Channel<boolean>(4);
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const a = await TcpStream.connect("127.0.0.1", listener.port);
  const drained = spawn(drain(await listener.accept(), lost.clone()));
  const [, first] = await Promise.all([
    a.write(new Array<u8>(SIZE).fill(7)),
    raced(a, lost.clone()),
  ]);
  console.log("write", first, await drained);

  const b = await TcpStream.connect("127.0.0.1", listener.port);
  b.setReadTimeout(20);
  const again = spawn(drain(await listener.accept(), lost.clone()));
  const [, second] = await Promise.all([
    b.write(new Array<u8>(SIZE).fill(7)),
    timed(b, lost.clone()),
  ]);
  console.log("timed out:", second, await again);

  const c = await TcpStream.connect("127.0.0.1", listener.port);
  const answered = spawn(answer(await listener.accept(), lost.clone()));
  const [other, third] = await Promise.all([read(c), raced(c, lost.clone())]);
  console.log("other", other, third);
  const kept = await answered;

  const d = await TcpStream.connect("127.0.0.1", listener.port);
  const idle = await listener.accept();
  d.setWriteTimeout(100);
  const [failed, fourth] = await Promise.all([
    failing(d),
    raced(d, lost.clone()),
  ]);
  console.log(`${failed}, ${fourth}`);
}
// case: tcp_cancelled_accept
// expect: accepted, raced
// Of two accepts one task waits on, the one that loses a race doesn't end the other's wait.
async function accept(
  listener: Ref<TcpListener>,
): Promise<string> throws IoError {
  const conn = await listener.accept();
  return "accepted";
}
async function late(): Promise<string> {
  await sleep(20);
  return "raced";
}
async function raced(
  listener: Ref<TcpListener>,
  lost: Channel<boolean>,
): Promise<string> throws IoError {
  const first = await Promise.race([accept(listener), late()]);
  await lost.send(true);
  return first;
}
async function dial(
  port: i64,
  lost: Channel<boolean>,
): Promise<TcpStream> throws IoError {
  await lost.receive();
  return await TcpStream.connect("127.0.0.1", port);
}
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const lost = new Channel<boolean>(1);
  const dialed = spawn(dial(listener.port, lost.clone()));
  const [one, two] = await Promise.all([
    accept(listener),
    raced(listener, lost.clone()),
  ]);
  const conn = await dialed;
  console.log(`${one}, ${two}`);
}
// case: tcp_cancelled_read_simulated
// env: FISH_SIM_SEED=1
// expect: read 3, raced
// The simulated network's waits are told apart no more than the system's, and are waited anew.
async function read(conn: Ref<TcpStream>): Promise<string> throws IoError {
  const got = await conn.read(10);
  return `read ${got.length}`;
}
async function late(): Promise<string> {
  await sleep(20);
  return "raced";
}
async function raced(conn: Ref<TcpStream>): Promise<string> throws IoError {
  return await Promise.race([read(conn), late()]);
}
async function answer(listener: TcpListener): Promise<void> throws IoError {
  const conn = await listener.accept();
  await sleep(100);
  await conn.write([1, 2, 3]);
}
async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const answered = spawn(answer(listener.clone()));
  const conn = await TcpStream.connect("127.0.0.1", listener.port);
  const [one, two] = await Promise.all([read(conn), raced(conn)]);
  await answered;
  console.log(`${one}, ${two}`);
}

// case: tcp_no_delay_from_the_start
// expect: connected and accepted: 2 at once, 1 held back
// expect: turned off on one: 1 at once, 2 held back
// expect: turned on again: 2 at once, 1 held back
// expect: a server and fetch: 4 at once, 2 held back
// Each connection sends small writes at once from the start, on both its ends, until told not to.
// Read back from the system, since what holding them back costs is only a delay. A listener holds
// its option too, and nothing sets it.
declare function getsockopt(
  fd: i32,
  level: i32,
  name: i32,
  value: MutPtr<i32>,
  size: MutPtr<u32>,
): i32;

// This process's TCP sockets by TCP_NODELAY, which is 1 of IPPROTO_TCP, 6, on macOS and Linux.
function counted(what: string): void {
  let on = 0;
  let off = 0;
  for (let fd: i32 = 3; fd < 256; fd++) {
    let value: i32 = 0;
    let size: u32 = 4;
    const got = unsafe {
      getsockopt(fd, 6, 1, mutPtrOf(value), mutPtrOf(size))
    };
    if (got !== 0) continue;
    if (value !== 0) on++;
    else off++;
  }
  console.log(`${what}: ${on} at once, ${off} held back`);
}

async function main(): Promise<void> throws IoError | AbortError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const a = await TcpStream.connect("127.0.0.1", listener.port);
  const b = await listener.accept();
  counted("connected and accepted");
  a.setNoDelay(false);
  counted("turned off on one");
  a.setNoDelay();
  counted("turned on again");

  const server = await serve(
    { port: 0, hostname: "127.0.0.1" },
    async (_req) => new Response("ok"),
  );
  const res = await fetch(`http://127.0.0.1:${server.port}/`);
  await res.text();
  counted("a server and fetch");
  await a.write([1]);
  await b.read(1);
}
