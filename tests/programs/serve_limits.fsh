// case: serve_limits_bad
// expect: serve's limits.maxRequestBytes is 0, but it must be positive; give it in bytes
// expect: serve's limits.maxRequestTasks is -1, but it must be positive; give it in tasks
// expect: serve's limits.maxRequestCpuMs is -5, but it must be positive; give it in milliseconds
// A limit that isn't positive is refused when serve is called, before it listens.
async function attempt(options: ServeOptions): Promise<void> {
  try {
    await serve(options, async (req: Request) => new Response("hi"));
    console.log("served");
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> {
  await attempt({ limits: { maxRequestBytes: 0 } });
  await attempt({ limits: { maxRequestTasks: -1 } });
  await attempt({ limits: { maxRequestCpuMs: -5 } });
}
// case: serve_limits_bytes
// expect: small|HTTP/1.1 200 OK|kept 10
// expect: aborted true
// expect: large|HTTP/1.1 503 Service Unavailable|request budget exceeded: maxRequestBytes
// expect: closed true
// A request allocating past maxRequestBytes has its signal aborted and gets a 503 in place of what
// its handler answers, on a connection that then closes.
async function ask(port: i64, raw: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", limits: { maxRequestBytes: 65536 }, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const n: i64 = req.headers.get("x-big") === "yes" ? 100000 : 10;
    let kept: i64[] = [];
    for (let i: i64 = 0; i < n; i++) kept.push(i);
    await sleep(1);
    if (n > 10) console.log("aborted " + String(req.signal.aborted));
    return new Response("kept " + String(kept.length));
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const small = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log("small|" + small.split("\r\n")[0] + "|" + small.split("\r\n\r\n")[1]);
  const large = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nX-Big: yes\r\n\r\n");
  console.log("large|" + large.split("\r\n")[0] + "|" + large.split("\r\n\r\n")[1].trim());
  console.log("closed " + String(large.includes("connection: close")));
}
// case: serve_limits_tasks
// expect: two|HTTP/1.1 200 OK|ran 2
// expect: three|HTTP/1.1 429 Too Many Requests|request budget exceeded: maxRequestTasks
// maxRequestTasks counts the tasks a handler spawns, and the tasks those spawn, besides its own.
async function ask(port: i64, raw: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function leaf(): Promise<i64> {
  return 1;
}

async function work(more: boolean): Promise<i64> {
  if (more) await spawn(leaf());
  return 1;
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", limits: { maxRequestTasks: 2 }, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const nested = req.headers.get("x-nested") === "yes";
    const a = await spawn(work(nested));
    const b = await spawn(work(false));
    return new Response("ran " + String(a + b));
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const two = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log("two|" + two.split("\r\n")[0] + "|" + two.split("\r\n\r\n")[1]);
  const three = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nX-Nested: yes\r\nConnection: close\r\n\r\n");
  console.log("three|" + three.split("\r\n")[0] + "|" + three.split("\r\n\r\n")[1].trim());
}
// case: serve_limits_cpu
// expect: HTTP/1.1 503 Service Unavailable|request budget exceeded: maxRequestCpuMs
// A handler computing past maxRequestCpuMs between awaits is answered 503 once it yields.
async function ask(port: i64, raw: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", limits: { maxRequestCpuMs: 20 }, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const began = Date.now();
    while (Date.now() - began < 100) {}
    await sleep(1);
    return new Response("done");
  }));
  while (found.port.load() === 0) await sleep(1);
  const got = await ask(found.port.load(), "GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
  console.log(got.split("\r\n")[0] + "|" + got.split("\r\n\r\n")[1].trim());
}
// case: serve_limits_connections
// expect: first|HTTP/1.1 200 OK
// expect: second|HTTP/1.1 503 Service Unavailable|true|Service Unavailable
// expect: third|HTTP/1.1 200 OK
// expect: serve's maxConnections is 0, but it must be positive; give it in connections
// Past maxConnections a new connection is answered 503 with Retry-After and closed; once a held
// connection ends, new ones are served again.
async function ask(port: i64, raw: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", maxConnections: 1, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => new Response("hi")));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  {
    const held = await TcpStream.connect("127.0.0.1", port);
    await held.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\n\r\n"));
    const got = await held.read(4096, AbortSignal.timeout(5000));
    const first = new TextDecoder().decode(got);
    console.log("first|" + first.split("\r\n")[0]);
    const second = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
    console.log("second|" + second.split("\r\n")[0] + "|" + String(second.includes("retry-after: 1")) + "|" + second.split("\r\n\r\n")[1].trim());
  }
  let third = "";
  for (let i = 0; i < 200; i++) {
    third = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n");
    if (third.startsWith("HTTP/1.1 200")) break;
    await sleep(10);
  }
  console.log("third|" + third.split("\r\n")[0]);
  try {
    await serve({ maxConnections: 0 }, async (req: Request) => new Response("hi"));
  } catch (e) {
    console.log(e.message);
  }
}
// case: serve_limits_header_size
// expect: small|HTTP/1.1 200 OK|hi
// expect: large|HTTP/1.1 431 Request Header Fields Too Large
// expect: serve's maxHeaderSize is 0, but it must be positive; give it in bytes
// expect: serve's writeTimeout is -1, but it can't be negative; give it in milliseconds, or 0 for no timeout
// A request head past maxHeaderSize is answered 431 and the connection closed.
async function ask(port: i64, raw: string): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode(raw));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  return new TextDecoder().decode(all);
}

async function attempt(options: ServeOptions): Promise<void> {
  try {
    await serve(options, async (req: Request) => new Response("hi"));
    console.log("served");
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", maxHeaderSize: 1024, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => new Response("hi")));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const small = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nX-Pad: " + "a".repeat(500) + "\r\nConnection: close\r\n\r\n");
  console.log("small|" + small.split("\r\n")[0] + "|" + small.split("\r\n\r\n")[1]);
  const large = await ask(port, "GET / HTTP/1.1\r\nHost: h\r\nX-Pad: " + "a".repeat(2000) + "\r\nConnection: close\r\n\r\n");
  console.log("large|" + large.split("\r\n")[0]);
  await attempt({ maxHeaderSize: 0 });
  await attempt({ writeTimeout: -1 });
}
// case: serve_limits_write_timeout
// expect: cut short true
// A client that stops reading a large response has its connection closed after writeTimeout, with
// what the socket buffers held all it gets.
async function main(): Promise<void> throws IoError | AbortError {
  const size: i64 = 67108864;
  const found = shared({ port: new Atomic(0), built: new Atomic(0) });
  const seen = found.clone();
  const handler = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", writeTimeout: 200, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    let body: u8[] = [];
    for (let i: i64 = 0; i < size; i++) body.push(120);
    handler.built.store(1);
    return new Response(body);
  }));
  while (found.port.load() === 0) await sleep(1);
  const conn = await TcpStream.connect("127.0.0.1", found.port.load());
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"));
  // Building the body takes seconds on a slow machine; the timeout runs only once it is written.
  while (found.built.load() === 0) await sleep(10);
  await sleep(1500);
  let total: i64 = 0;
  try {
    while (true) {
      const got = await conn.read(65536, AbortSignal.timeout(5000));
      if (got.length === 0) break;
      total += got.length as i64;
    }
  } catch (e) {}
  console.log("cut short " + String(total < size));
}
