// case: serve_listen
// expect: 2 addresses
// expect: HTTP/1.1 200 OK|hi
// expect: HTTP/1.1 200 OK|hi
// expect: serve takes 'listen' in place of 'port', 'hostname', 'unix' and 'listener', not beside them
// expect: serve's 'listen' lists no addresses; give at least one
// listen serves one handler on each address it lists, onListen running for each.
async function ask(port: i64): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  const text = new TextDecoder().decode(all);
  return text.split("\r\n")[0] + "|" + text.split("\r\n\r\n")[1];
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
  const found = shared({ ports: new Lock<i64[]>([]) });
  const seen = found.clone();
  const server = await serve({ listen: [{ hostname: "127.0.0.1", port: 0 }, { hostname: "127.0.0.1", port: 0 }], onListen: (info: ServeInfo) => { seen.ports.update((p) => { p.push(info.port); }); } }, async (req: Request) => new Response("hi"));
  const ports = found.ports.update((p) => p.clone());
  console.log(ports.length, "addresses");
  for (const port of ports) {
    const said = await ask(port);
    console.log(said);
  }
  server.stop();
  await server.finished;
  await attempt({ listen: [{ port: 0 }], port: 0 });
  await attempt({ listen: [] });
}
// case: serve_https_redirect
// expect: 308 https://example.com/a/b?c=1
// expect: 308 https://example.com:8443/
// expect: 308 https://[::1]/x
// expect: 400
// httpsRedirect answers with a 308 to the same path and query over HTTPS, the port left off for
// 443, and a 400 when the Host can't be used.
async function show(handler: ServeHandler, host: string, path: string): Promise<void> {
  let req = new Request("http://" + host + path);
  req.headers.set("host", host);
  const res = await handler(req);
  const status = res.status;
  const location = res.headers.get("location");
  if (location === null) console.log(status);
  else console.log(status, location);
}

async function main(): Promise<void> {
  const redirect = httpsRedirect();
  await show(redirect.clone(), "Example.com:80", "/a/b?c=1");
  const other = httpsRedirect(8443);
  await show(other.clone(), "example.com", "");
  await show(redirect.clone(), "[::1]:8080", "/x");
  let bad = new Request("http://localhost/");
  bad.headers.set("host", "a\"b");
  const res = await redirect(bad);
  console.log(res.status);
}
// case: serve_reuse_port
// expect: HTTP/1.1 200 OK|one
// expect: HTTP/1.1 200 OK|two
// expect: refused
// expect: serve's reusePort shares a TCP port; it can't go beside 'unix' or 'listener'
// reusePort lets a second server listen on a port the first holds, while one not asking for it
// is still refused. The second server stops first, so the last request reaches the first.
async function ask(port: i64): Promise<string> throws IoError | AbortError {
  const conn = await TcpStream.connect("127.0.0.1", port);
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"));
  let all: u8[] = [];
  while (true) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) break;
    for (const b of got) all.push(b);
  }
  const text = new TextDecoder().decode(all);
  return text.split("\r\n")[0] + "|" + text.split("\r\n\r\n")[1];
}

async function main(): Promise<void> throws IoError | AbortError {
  const first = await serve({ hostname: "127.0.0.1", port: 0, reusePort: true }, async (req: Request) => new Response("one"));
  const port = first.port;
  const second = await serve({ hostname: "127.0.0.1", port: port, reusePort: true }, async (req: Request) => new Response("two"));
  second.stop();
  await second.finished;
  console.log(await ask(port));
  const third = await serve({ hostname: "127.0.0.1", port: port, reusePort: true }, async (req: Request) => new Response("two"));
  first.stop();
  await first.finished;
  console.log(await ask(port));
  try {
    await serve({ hostname: "127.0.0.1", port: port }, async (req: Request) => new Response("three"));
    console.log("served");
  } catch (e) {
    console.log("refused");
  }
  third.stop();
  await third.finished;
  try {
    await serve({ unix: "/tmp/fish-reuse-port.sock", reusePort: true }, async (req: Request) => new Response("four"));
    console.log("served");
  } catch (e) {
    console.log(e.message);
  }
}
