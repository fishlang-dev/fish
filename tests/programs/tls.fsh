// TLS: serve terminating it, with fetch and tls.connect as clients, using the test-only
// certificates in tests/fixtures/tls, a test CA and a certificate it signed for localhost and
// 127.0.0.1.
// case: tls_https
// expect: 200 GET https://localhost:PORT/hi 0
// expect: by address: 200 GET https://127.0.0.1:PORT/hi 0
// expect: post: 201 POST https://localhost:PORT/up 100000
// fetch of https: URLs, the server's requests seeing https: URLs, and a body over many records.
import { readFileSync } from "node:fs";

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  spawn(serve({ port: 0, hostname: "127.0.0.1", tls: keys, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    const body = await req.text();
    return new Response(req.method + " " + req.url + " " + String(body.length), { status: req.method === "POST" ? 201 : 200 });
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = String(found.port.load());
  const res = await fetch("https://localhost:" + port + "/hi", { tls: { ca: ca } });
  const text = await res.text();
  console.log(res.status, text.replace(port, "PORT"));
  const direct = await fetch("https://127.0.0.1:" + port + "/hi", { tls: { ca: ca } });
  const said = await direct.text();
  console.log("by address:", direct.status, said.replace(port, "PORT"));
  const post = await fetch("https://localhost:" + port + "/up", { method: "POST", body: "x".repeat(100000), tls: { ca: ca } });
  const posted = await post.text();
  console.log("post:", post.status, posted.replace(port, "PORT"));
}
// case: tls_connect
// expect: first: HTTP/1.1 200 OK
// expect: body: GET https://localhost/a
// expect: clone: HTTP/1.1 200 OK
// expect: end: 0
// tls.connect gives a TcpStream: reads, writes and a clone's writes go over one TLS stream, and
// the stream ends when the server closes it.
import { readFileSync } from "node:fs";

async function readUntil(conn: Ref<TcpStream>, end: string): Promise<string> throws IoError | AbortError {
  let got: u8[] = [];
  while (!new TextDecoder().decode(got).endsWith(end)) {
    const more = await conn.read(4096);
    if (more.length === 0) break;
    for (const b of more) got.push(b);
  }
  return new TextDecoder().decode(got);
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  spawn(serve({ port: 0, hostname: "127.0.0.1", tls: keys, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    return new Response(req.method + " " + req.url);
  }));
  while (found.port.load() === 0) await sleep(1);
  const conn = await tls.connect("127.0.0.1", found.port.load(), { ca: ca, serverName: "localhost" });
  await conn.write(new TextEncoder().encode("GET /a HTTP/1.1\r\nhost: localhost\r\n\r\n"));
  const first = await readUntil(conn, "/a");
  console.log("first:", first.split("\r\n")[0]);
  console.log("body:", first.split("\r\n\r\n")[1]);
  const other = conn.clone();
  await other.write(new TextEncoder().encode("GET /b HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n\r\n"));
  const second = await readUntil(conn, "/b");
  console.log("clone:", second.split("\r\n")[0]);
  const end = await conn.read(16);
  console.log("end:", end.length);
}
// case: tls_rejects
// expect: untrusted: UNABLE_TO_GET_ISSUER_CERT_LOCALLY certificate verify failed: unable to get local issuer certificate
// expect: wrong name: ERR_TLS_CERT_ALTNAME_INVALID certificate verify failed: hostname mismatch
// expect: bad ca: the 'ca' option holds no PEM certificate
// expect: plain: the server closed the connection
// expect: still serving: 200
// expect: bad key: serve can't use its tls option: the TLS 'key' holds no PEM private key
// A certificate the system doesn't trust and one for another name are refused with Node's
// codes; a plain HTTP request to the TLS port ends that connection, not the server; a key that
// isn't PEM stops serve before it listens.
import { readFileSync } from "node:fs";

async function refused(what: string, host: string, port: i64, ca: string, name: string): Promise<void> {
  try {
    const _conn = await tls.connect(host, port, { ca: ca, serverName: name });
    console.log(what + ": connected");
  } catch (e) {
    if (e instanceof IoError) console.log(what + ": " + (e.code.length > 0 ? e.code + " " : "") + e.message);
    else console.log(what + ": aborted");
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const cert = readFileSync(dir + "server.pem", "utf8");
  spawn(serve({ port: 0, hostname: "127.0.0.1", tls: { cert: cert.clone(), key: readFileSync(dir + "server-key.pem", "utf8") }, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (_req: Request) => {
    return new Response("ok");
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  try {
    const res = await fetch("https://localhost:" + String(port) + "/");
    console.log("untrusted: got", res.status);
  } catch (e) {
    if (e instanceof IoError) console.log("untrusted: " + e.code, e.message);
  }
  await refused("wrong name", "127.0.0.1", port, ca, "wrong.example");
  await refused("bad ca", "127.0.0.1", port, "not a certificate", "localhost");
  const plain = await TcpStream.connect("127.0.0.1", port);
  await plain.write(new TextEncoder().encode("GET / HTTP/1.1\r\nhost: localhost\r\n\r\n"));
  let closed = false;
  try {
    while (!closed) {
      const got = await plain.read(4096, AbortSignal.timeout(5000));
      closed = got.length === 0;
    }
  } catch (e) {
    closed = e instanceof IoError;
  }
  console.log("plain:", closed ? "the server closed the connection" : "still open");
  const res = await fetch("https://localhost:" + String(port) + "/", { tls: { ca: ca } });
  console.log("still serving:", res.status);
  try {
    await serve({ port: 0, hostname: "127.0.0.1", tls: { cert: cert, key: "not a key" } }, async (_req: Request) => new Response("no"));
  } catch (e) {
    console.log("bad key: " + e.message);
  }
}
// case: tls_timeout
// expect: silent client closed: true
// expect: after: 200
// A client that connects but never starts the handshake is closed after idleTimeout, as one
// that never sends a request is, and the server goes on serving.
import { readFileSync } from "node:fs";

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  spawn(serve({ port: 0, hostname: "127.0.0.1", tls: keys, idleTimeout: 200, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (_req: Request) => {
    return new Response("ok");
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  const silent = await TcpStream.connect("127.0.0.1", port);
  const started = performance.now();
  const got = await silent.read(16, AbortSignal.timeout(5000));
  console.log("silent client closed:", got.length === 0 && performance.now() - started < 4000);
  const res = await fetch("https://127.0.0.1:" + String(port) + "/", { tls: { ca: ca } });
  console.log("after:", res.status);
}
// case: tls_names
// expect: localhost.: HTTP/1.1 200 OK
// expect: evil.example.: ERR_TLS_CERT_ALTNAME_INVALID certificate verify failed: hostname mismatch
// expect: localhost:443: 'localhost:443' isn't a host name or IP address a certificate can be checked against
// expect: *: '*' isn't a host name or IP address a certificate can be checked against
// expect: a..b: 'a..b' isn't a host name or IP address a certificate can be checked against
// expect: [::1]: '[::1]' isn't a host name or IP address a certificate can be checked against
// expect: 127.0.0.2: ERR_TLS_CERT_ALTNAME_INVALID certificate verify failed: IP address mismatch
// expect: fetch [::1]: 200 https://[::1]:PORT/v6
// A trailing dot names the same host; a name that matches nothing in the certificate, an address
// it doesn't list, and text that isn't a host name at all are refused, never connected unchecked.
// An IPv6 URL's host is checked as an address.
import { readFileSync } from "node:fs";

async function named(ca: string, port: i64, name: string): Promise<void> {
  try {
    const conn = await tls.connect("127.0.0.1", port, { ca: ca, serverName: name });
    await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nhost: localhost\r\nconnection: close\r\n\r\n"));
    const got = await conn.read(4096);
    console.log(name + ": " + new TextDecoder().decode(got).split("\r\n")[0]);
  } catch (e) {
    if (e instanceof IoError) console.log(name + ": " + (e.code.length > 0 ? e.code + " " : "") + e.message);
    else console.log(name + ": aborted");
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const keys = { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") };
  spawn(serve({ port: 0, hostname: "::", tls: keys, onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => {
    return new Response(req.url);
  }));
  while (found.port.load() === 0) await sleep(1);
  const port = found.port.load();
  for (const name of ["localhost.", "evil.example.", "localhost:443", "*", "a..b", "[::1]", "127.0.0.2"]) await named(ca, port, name);
  const res = await fetch("https://[::1]:" + String(port) + "/v6", { tls: { ca: ca } });
  const text = await res.text();
  console.log("fetch [::1]:", res.status, text.replace(String(port), "PORT"));
}
// case: tls_listen_reload
// expect: echo: hello
// expect: bad reload: can't reload the TLS certificate: the TLS 'key' holds no PEM private key
// expect: reloaded
// expect: open connection: again
// expect: new connection: fresh
// expect: serve: 200 GET https://localhost:PORT/x
// expect: serve reloaded: 200
// tls.listen's listener accepts TLS connections; reload checks the new certificate and key
// before taking them, keeps the connections already open, and serve takes such a listener, whose
// clone reloads it while it serves.
import { readFileSync } from "node:fs";

async function echo(conn: TcpStream): Promise<void> {
  try {
    while (true) {
      const got = await conn.read(4096);
      if (got.length === 0) return;
      await conn.write(got);
    }
  } catch (_e) {
    return;
  }
}

async function accepting(listener: TlsListener): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(echo(conn));
    } catch (_e) {
      return;
    }
  }
}

async function said(conn: Ref<TcpStream>, text: string): Promise<string> throws IoError | AbortError {
  await conn.write(new TextEncoder().encode(text));
  let got: u8[] = [];
  while (got.length < text.length) {
    const more = await conn.read(4096);
    if (more.length === 0) break;
    for (const b of more) got.push(b);
  }
  return new TextDecoder().decode(got);
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const cert = readFileSync(dir + "server.pem", "utf8");
  const key = readFileSync(dir + "server-key.pem", "utf8");
  const listener = await tls.listen("127.0.0.1", 0, { cert: cert.clone(), key: key.clone() });
  const port = listener.port;
  spawn(accepting(listener.clone()));
  const open = await tls.connect("127.0.0.1", port, { ca: ca.clone(), serverName: "localhost" });
  const hello = await said(open, "hello");
  console.log("echo:", hello);
  try {
    listener.reload(cert.clone(), "not a key");
    console.log("bad reload: taken");
  } catch (e) {
    console.log("bad reload: " + e.message);
  }
  listener.reload(cert.clone(), key.clone());
  console.log("reloaded");
  const again = await said(open, "again");
  console.log("open connection:", again);
  const fresh = await tls.connect("127.0.0.1", port, { ca: ca.clone(), serverName: "localhost" });
  const echoed = await said(fresh, "fresh");
  console.log("new connection:", echoed);
  const served = await tls.listen("127.0.0.1", 0, { cert: cert.clone(), key: key.clone() });
  const servedPort = String(served.port);
  const reloader = served.clone();
  spawn(serve({ listener: served }, async (req: Request) => new Response(req.method + " " + req.url)));
  const res = await fetch("https://localhost:" + servedPort + "/x", { tls: { ca: ca.clone() } });
  const text = await res.text();
  console.log("serve:", res.status, text.replace(servedPort, "PORT"));
  reloader.reload(cert, key);
  const later = await fetch("https://localhost:" + servedPort + "/y", { tls: { ca: ca } });
  console.log("serve reloaded:", later.status);
}
// case: tls_session_info
// expect: plain: tls.sessionInfo can't read the session: the stream doesn't speak TLS
// expect: before handshake: tls.sessionInfo can't read the session: the TLS handshake hasn't finished; it runs in the stream's first read or write
// expect: server: TLSv1.3 no peer certificate
// expect: client: TLSv1.3 TLS_AES_256_GCM_SHA384 none
// expect: subject: CN=localhost
// expect: issuer: CN=Fish test CA (test fixture only)
// expect: valid: Nov  1 22:21:09 2026 GMT to Oct  8 22:21:09 2126 GMT
// expect: fingerprint: D0:12:1C:D5:54:34:25:85:ED:91:41:B0:7B:1E:13:02:33:87:6B:4E:50:15:6E:E2:32:A1:5D:A0:E4:64:9A:91
// The client sees the server's certificate; the server, which asks for none, sees no peer
// certificate; a stream that isn't TLS, and one whose handshake hasn't run, are refused.
import { readFileSync } from "node:fs";

function shown(conn: Ref<TcpStream>, what: string): void {
  try {
    const info = tls.sessionInfo(conn);
    console.log(what + ":", info.version, info.peerCertificate === null ? "no peer certificate" : "a peer certificate");
  } catch (e) {
    console.log(what + ": " + e.message);
  }
}

async function serving(listener: TlsListener): Promise<void> throws IoError | AbortError {
  const conn = await listener.accept();
  const got = await conn.read(2);
  shown(conn, "server");
  await conn.write(got);
}

async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const ca = readFileSync(dir + "ca.pem", "utf8");
  const listener = await tls.listen("127.0.0.1", 0, { cert: readFileSync(dir + "server.pem", "utf8"), key: readFileSync(dir + "server-key.pem", "utf8") });
  const plain = await TcpStream.connect("127.0.0.1", listener.port);
  shown(plain, "plain");
  const unstarted = await listener.accept();
  shown(unstarted, "before handshake");
  spawn(serving(listener.clone()));
  const client = await tls.connect("127.0.0.1", listener.port, { ca: ca, serverName: "localhost" });
  await client.write(new TextEncoder().encode("hi"));
  const _echoed = await client.read(2);
  const info = tls.sessionInfo(client);
  console.log("client:", info.version, info.cipher, info.alpnProtocol ?? "none");
  const peer = info.peerCertificate;
  if (peer !== null) {
    console.log("subject:", peer.subject);
    console.log("issuer:", peer.issuer);
    console.log("valid:", peer.validFrom, "to", peer.validTo);
    console.log("fingerprint:", peer.fingerprint256);
  }
}
// case: tls_cancelled_read
// expect: raced 8000000
// A TLS read that loses a race leaves its task's write on the same stream waiting for room.
import { readFileSync } from "node:fs";

const SIZE = 8000000;
async function drain(
  listener: TlsListener,
  lost: Channel<boolean>,
): Promise<i64> throws IoError | AbortError {
  const conn = await listener.accept();
  let total: i64 = (await conn.read(1)).length as i64;
  await lost.receive();
  while (total < SIZE) {
    const got = await conn.read(65536);
    if (got.length === 0) break;
    total += got.length as i64;
  }
  return total;
}
async function read(conn: Ref<TcpStream>): Promise<string> throws IoError {
  const got = await conn.read(10);
  return `read ${got.length}`;
}
async function late(): Promise<string> {
  await sleep(20);
  return "raced";
}
async function raced(
  conn: Ref<TcpStream>,
  lost: Channel<boolean>,
): Promise<string> throws IoError {
  const first = await Promise.race([read(conn), late()]);
  await lost.send(true);
  return first;
}
async function main(): Promise<void> throws IoError | AbortError {
  const dir = "tests/fixtures/tls/";
  const listener = await tls.listen("127.0.0.1", 0, {
    cert: readFileSync(dir + "server.pem", "utf8"),
    key: readFileSync(dir + "server-key.pem", "utf8"),
  });
  const lost = new Channel<boolean>(1);
  const drained = spawn(drain(listener.clone(), lost.clone()));
  const conn = await tls.connect("127.0.0.1", listener.port, {
    ca: readFileSync(dir + "ca.pem", "utf8"),
    serverName: "localhost",
  });
  await conn.write([7]);
  const [, first] = await Promise.all([
    conn.write(new Array<u8>(SIZE - 1).fill(7)),
    raced(conn, lost.clone()),
  ]);
  console.log(first, await drained);
}
