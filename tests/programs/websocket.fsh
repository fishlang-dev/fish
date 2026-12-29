// case: websocket_handshake
// expect: 101 websocket s3pPLMBiTxaQ9kYGzzhZRbK+xOo=
// expect: 426 websocket
// expect: 426 13
// expect: 400
// expect: 405
// A WebSocket route answers the upgrade with RFC 6455's accept key, and refuses a request that
// isn't one. It is a GET route, so another method gets the router's 405.
function upgrade(version: string, key: string): Headers {
  let h = new Headers();
  h.set("upgrade", "websocket");
  h.set("connection", "keep-alive, Upgrade");
  h.set("sec-websocket-version", version);
  h.set("sec-websocket-key", key);
  return h;
}
async function main(): Promise<void> {
  let app = new Router();
  app.ws("/chat", async (ws, _req) => {
    for await (const m of ws) ws.send(m);
  });
  const ok = await app.handle(new Request("http://h/chat", { headers: upgrade("13", "dGhlIHNhbXBsZSBub25jZQ==") }));
  console.log(ok.status, ok.headers.get("upgrade"), ok.headers.get("sec-websocket-accept"));
  const plain = await app.handle(new Request("http://h/chat"));
  console.log(plain.status, plain.headers.get("upgrade"));
  const old = await app.handle(new Request("http://h/chat", { headers: upgrade("8", "dGhlIHNhbXBsZSBub25jZQ==") }));
  console.log(old.status, old.headers.get("sec-websocket-version"));
  const bad = await app.handle(new Request("http://h/chat", { headers: upgrade("13", "not-a-key") }));
  console.log(bad.status);
  const post = await app.handle(new Request("http://h/chat", { method: "POST", headers: upgrade("13", "dGhlIHNhbXBsZSBub25jZQ==") }));
  console.log(post.status);
}
// case: websocket_subprotocol
// expect: 101 chat.v2
// expect: 101 null
// expect: 101 null
// A route listing subprotocols answers with the first a client offers that it lists, and with none
// when the client offers none of them.
function offering(protocols: string): Headers {
  let h = new Headers();
  h.set("upgrade", "websocket");
  h.set("connection", "Upgrade");
  h.set("sec-websocket-version", "13");
  h.set("sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ==");
  if (protocols.length > 0) h.set("sec-websocket-protocol", protocols);
  return h;
}
async function main(): Promise<void> {
  let app = new Router();
  app.ws("/chat", async (ws, _req) => {
    for await (const m of ws) ws.send(m);
  }, { protocols: ["chat.v1", "chat.v2"] });
  for (const offered of ["other, chat.v2, chat.v1", "Chat.v1", ""]) {
    const res = await app.handle(new Request("http://h/chat", { headers: offering(offered) }));
    console.log(res.status, res.headers.get("sec-websocket-protocol"));
  }
}
// case: websocket_protocol_chosen
// expect: client [chat.v2]
// expect: server [chat.v2]
// expect: client []
// expect: server []
// Options written before the handler list the route's subprotocols; the handler reads the one
// agreed as ws.protocol, "" when none was.
async function first(url: string, protocols: string[]): Promise<void> throws IoError {
  let ws = new WebSocket(url, { protocols: protocols });
  await ws.opened();
  console.log("client [" + ws.protocol + "]");
  for await (const m of ws) {
    if (typeof m === "string") console.log("server", m);
    ws.close();
  }
}
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let app = new Router();
  app.ws("/chat", { protocols: ["chat.v1", "chat.v2"] }, async (ws, _req) => {
    ws.send("[" + ws.protocol + "]");
    for await (const _m of ws) {}
  });
  app.ws("/plain", async (ws, _req) => {
    ws.send("[" + ws.protocol + "]");
    for await (const _m of ws) {}
  });
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const base = "ws://127.0.0.1:" + String(found.port.load());
  await first(base + "/chat", ["other", "chat.v2", "chat.v1"]);
  await first(base + "/plain", ["chat.v1"]);
}
// case: websocket_messages_typed
// expect: ok
// A message is text or bytes, told apart with typeof.
async function main(): Promise<void> {
  let app = new Router();
  app.ws("/", async (ws: ServerWebSocket, _req: Request) => {
    for await (const m of ws) {
      if (typeof m === "string") ws.send(m.toUpperCase());
      else ws.send(String(m.length) + " bytes");
    }
  });
  console.log("ok");
}
// case: websocket_backpressure
// expect: ok
// A handler and a sender read how much is queued and whether the connection is closed, and ping
// with nothing, text or bytes.
async function watch(sender: WebSocketSender): Promise<void> {
  while (!sender.closed) {
    if (sender.bufferedAmount < 1024) sender.ping();
    await sleep(1000);
  }
}
async function main(): Promise<void> {
  let app = new Router();
  app.ws("/", async (ws, _req) => {
    spawn(watch(ws.sender()));
    for await (const m of ws) {
      const queued: i64 = ws.bufferedAmount;
      if (queued > 65536) await ws.flush();
      ws.ping("beat");
      const bytes: u8[] = [1, 2];
      ws.ping(bytes);
      if (!ws.closed) ws.send(m);
    }
  });
  console.log("ok");
}
// case: websocket_ping_number
// error: argument of type 'i64' is not assignable
async function main(): Promise<void> {
  let app = new Router();
  app.ws("/", async (ws, _req) => {
    const n: i64 = 3;
    ws.ping(n);
  });
}
// case: websocket_send_number
// error: argument of type 'usize' is not assignable to parameter of type 'string | u8[]'
async function main(): Promise<void> {
  let app = new Router();
  app.ws("/", async (ws, _req) => {
    for await (const m of ws) {
      if (typeof m !== "string") ws.send(m.length);
    }
  });
}
// case: websocket_client_echo
// expect: state 0
// expect: opened 1 true
// expect: text hello
// expect: bytes 3
// expect: hi there
// expect: closed 3 1000
// A client opens a WebSocket to a local server, sends text and bytes, reads them back with
// 'for await', and closes; the loop ends once the server answers the close.
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  let app = new Router();
  app.ws("/echo", async (ws, req) => {
    ws.send("hi " + (req.headers.get("x-name") ?? "nobody"));
    for await (const m of ws) ws.send(m);
  });
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  let headers = new Headers();
  headers.set("x-name", "there");
  let ws = new WebSocket("ws://127.0.0.1:" + String(found.port.load()) + "/echo", { headers: headers, protocols: ["chat"] });
  console.log("state", ws.readyState);
  ws.send("hello");
  const bytes: u8[] = [1, 2, 3];
  ws.send(bytes);
  await ws.opened();
  console.log("opened", ws.readyState, ws.protocol === "");
  let greeting = "";
  for await (const m of ws) {
    if (typeof m === "string" && m.startsWith("hi ")) {
      greeting = m;
      continue;
    }
    if (typeof m === "string") console.log("text", m);
    else {
      console.log("bytes", m.length);
      ws.close();
    }
  }
  console.log(greeting);
  console.log("closed", ws.readyState, ws.closeCode);
}
// case: websocket_client_reconnect
// expect: server 1 first
// expect: closed by server 4000 bye
// expect: server 2 second
// expect: done 3 1000
// With reconnect, a connection the server closes is opened again, its messages arriving on the
// same loop, until close().
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0), opens: new Atomic(0) });
  const seen = found.clone();
  const counted = found.clone();
  let app = new Router();
  app.ws("/", async (ws, _req) => {
    const n = counted.opens.add(1) + 1;
    for await (const m of ws) {
      console.log("server", n, m);
      if (n === 1) ws.close(4000, "bye");
      else ws.send("again");
    }
  });
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  let ws = new WebSocket("ws://127.0.0.1:" + String(found.port.load()) + "/", { reconnect: { delay: 10, maxDelay: 50 } });
  ws.send("first");
  while (ws.closeCode === 0) await sleep(5);
  console.log("closed by server", ws.closeCode, ws.closeReason);
  ws.send("second");
  for await (const m of ws) {
    if (m === "again") ws.close();
  }
  console.log("done", ws.readyState, ws.closeCode);
}
// case: websocket_client_reconnect_limit
// expect: gave up after 3 true
// expect: a lasting one starts the count over 4
// A connection the server closes soon after it opens is a try that failed: the delay grows after
// each and attempts limits them. One that lasted 5 seconds starts both over.
async function opens(init: WebSocketReconnect, lasting: i64): Promise<i64> throws IoError {
  const found = shared({ port: new Atomic(0), opens: new Atomic(0) });
  const seen = found.clone();
  const counted = found.clone();
  let app = new Router();
  app.ws("/", async (ws, _req) => {
    const n = counted.opens.add(1) + 1;
    if (n === lasting) await sleep(5100);
    ws.close(1000);
  });
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  let ws = new WebSocket("ws://127.0.0.1:" + String(found.port.load()) + "/", { reconnect: init });
  for await (const m of ws) console.log(m);
  assert(ws.readyState === 3, "the socket is closed");
  return found.opens.load();
}
async function main(): Promise<void> throws IoError {
  const start = performance.now();
  const n = await opens({ attempts: 3, delay: 100 }, 0);
  console.log("gave up after", n, performance.now() - start >= 299.0);
  console.log("a lasting one starts the count over", await opens({ attempts: 2, delay: 1 }, 2));
}
// case: websocket_client_reconnect_messages
// expect: message 1
// expect: message 2
// expect: message 3
// expect: message 4
// expect: the wait still grew true
// A short connection that gave a message isn't a failed try, so attempts doesn't end the socket,
// but the wait before the next goes on doubling.
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0), opens: new Atomic(0) });
  const seen = found.clone();
  const counted = found.clone();
  let app = new Router();
  app.ws("/", async (ws, _req) => {
    ws.send("message " + String(counted.opens.add(1) + 1));
    ws.close(1000);
  });
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const start = performance.now();
  let ws = new WebSocket("ws://127.0.0.1:" + String(found.port.load()) + "/", { reconnect: { attempts: 2, delay: 40 } });
  for await (const m of ws) {
    console.log(m);
    if (m === "message 4") ws.close();
  }
  console.log("the wait still grew", performance.now() - start >= 279.0);
}
// case: websocket_client_refused
// expect: can't open
// expect: loop ended 3 1006
// expect: can't open a WebSocket to 'ftp://127.0.0.1/': its scheme must be ws: or wss:
// A socket that never opens says why from opened(), and its loop ends at once; one with reconnect
// gives up after its attempts.
async function why(ws: Ref<WebSocket>): Promise<string> {
  try {
    await ws.opened();
    return "opened";
  } catch (e) {
    return e.message;
  }
}
async function main(): Promise<void> throws IoError {
  let port: i64 = 0;
  {
    const closed = await TcpListener.bind("127.0.0.1", 0);
    port = closed.port;
  }
  let ws = new WebSocket("ws://127.0.0.1:" + String(port) + "/", { reconnect: { attempts: 2, delay: 1 } });
  const said = await why(ws);
  console.log(said.startsWith("can't open") || said.includes("refused") ? "can't open" : said);
  for await (const m of ws) console.log(m);
  console.log("loop ended", ws.readyState, ws.closeCode);
  let bad = new WebSocket("ftp://127.0.0.1/");
  console.log(await why(bad));
}
// case: websocket_client_send_number
// error: argument of type 'i64' is not assignable to parameter of type 'string | u8[]'
async function main(): Promise<void> {
  let ws = new WebSocket("ws://127.0.0.1:1/");
  const n: i64 = 3;
  ws.send(n);
}
// case: websocket_rooms
// expect: a joined
// expect: b joined
// expect: b got a: hi
// expect: server sent to 2
// expect: a got news
// expect: b got news
// expect: b got left false
// expect: server sent to 1
// expect: a got only a
// A connection subscribed to a room gets what is published to it: by another connection, which
// doesn't get its own message back, or by the server; one that unsubscribes stops getting them.
async function main(): Promise<void> throws IoError {
  let app = new Router();
  app.ws("/room", async (ws, req) => {
    const name = req.headers.get("x-name") ?? "?";
    ws.subscribe("lobby");
    ws.subscribe("lobby");
    ws.send(name + " joined");
    for await (const m of ws) {
      if (m === "leave") {
        ws.unsubscribe("lobby");
        ws.send("left " + String(ws.isSubscribed("lobby")));
      } else if (typeof m === "string") ws.publish("lobby", name + ": " + m);
    }
  });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const url = "ws://127.0.0.1:" + String(server.port) + "/room";
  let ha = new Headers();
  ha.set("x-name", "a");
  let a = new WebSocket(url.clone(), { headers: ha });
  for await (const m of a) {
    console.log(m);
    break;
  }
  let hb = new Headers();
  hb.set("x-name", "b");
  let b = new WebSocket(url.clone(), { headers: hb });
  for await (const m of b) {
    console.log(m);
    break;
  }
  a.send("hi");
  for await (const m of b) {
    console.log("b got", m);
    break;
  }
  console.log("server sent to", server.publish("lobby", "news"));
  for await (const m of a) {
    console.log("a got", m);
    break;
  }
  for await (const m of b) {
    console.log("b got", m);
    break;
  }
  b.send("leave");
  for await (const m of b) {
    console.log("b got", m);
    break;
  }
  console.log("server sent to", server.publish("lobby", "only a"));
  for await (const m of a) {
    console.log("a got", m);
    break;
  }
  a.close();
  b.close();
  server.stop();
}
// case: websocket_channel_version
// expect: 101 fish.v2 s3pPLMBiTxaQ9kYGzzhZRbK+xOo=
// expect: 101 fish.v2
// expect: 400 true
// expect: 400 true
// A typed channel speaks the subprotocol of its version: a client offering it is upgraded with it
// named, one offering another version or none is refused before the upgrade.
type ClientMessage = { kind: "join"; room: string } | { kind: "say"; text: string };
type ServerMessage = { kind: "joined"; room: string; members: i64 } | { kind: "said"; from: string; text: string };
function upgrade(protocols: string | null): Headers {
  let h = new Headers();
  h.set("upgrade", "websocket");
  h.set("connection", "Upgrade");
  h.set("sec-websocket-version", "13");
  h.set("sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ==");
  if (protocols !== null) h.set("sec-websocket-protocol", protocols);
  return h;
}
async function main(): Promise<void> {
  let app = new Router();
  app.channel<ClientMessage, ServerMessage>("/rooms/:id", 2, async (socket, req) => {
    let room = req.param("id");
    while (true) {
      try {
        const m = await socket.receive();
        if (m === null) break;
        if (m.kind === "join") {
          room = m.room;
          socket.send({ kind: "joined", room: room.clone(), members: 1 });
        } else socket.send({ kind: "said", from: room.clone(), text: m.text });
      } catch (e) {
        socket.close(4000, "not a message of this channel");
        break;
      }
    }
  });
  const ok = await app.handle(new Request("http://h/rooms/a", { headers: upgrade("fish.v2") }));
  console.log(ok.status, ok.headers.get("sec-websocket-protocol"), ok.headers.get("sec-websocket-accept"));
  const among = await app.handle(new Request("http://h/rooms/a", { headers: upgrade("chat, fish.v2") }));
  console.log(among.status, among.headers.get("sec-websocket-protocol"));
  const old = await app.handle(new Request("http://h/rooms/a", { headers: upgrade("fish.v1") }));
  console.log(old.status, (await old.text()).includes("fish.v2"));
  const none = await app.handle(new Request("http://h/rooms/a", { headers: upgrade(null) }));
  console.log(none.status, none.headers.get("upgrade") === null);
}
// case: websocket_channel_send_wrong_type
// error: is not assignable
type In = { kind: "ping" };
type Out = { kind: "pong"; at: i64 };
async function main(): Promise<void> {
  let app = new Router();
  app.channel<In, Out>("/", 1, async (socket, _req) => {
    socket.send({ kind: "pang", at: 1 });
  });
}
// case: websocket_deflate_offer
// expect: 101 permessage-deflate; server_no_context_takeover; client_no_context_takeover
// expect: 101 permessage-deflate; server_no_context_takeover; client_no_context_takeover; server_max_window_bits=10
// expect: 101 permessage-deflate; server_no_context_takeover; client_no_context_takeover
// expect: 101 null
// expect: 101 null
// expect: 101 null
// expect: 101 null
// A client offering permessage-deflate is answered with no context takeover either way, and the
// first offer whose parameters RFC 7692 allows wins. An offer naming an unknown parameter, one
// named twice, a bad window, or a server window of 8 bits zlib can't make, is declined.
function offering(extensions: string): Headers {
  let h = new Headers();
  h.set("upgrade", "websocket");
  h.set("connection", "Upgrade");
  h.set("sec-websocket-version", "13");
  h.set("sec-websocket-key", "dGhlIHNhbXBsZSBub25jZQ==");
  if (extensions.length > 0) h.set("sec-websocket-extensions", extensions);
  return h;
}
async function main(): Promise<void> {
  let app = new Router();
  app.ws("/chat", async (ws, _req) => {
    for await (const m of ws) ws.send(m);
  });
  for (const offered of ["permessage-deflate; client_max_window_bits", "x-webkit-deflate-frame, permessage-deflate; server_max_window_bits=10", "permessage-deflate; server_max_window_bits=8, permessage-deflate; client_max_window_bits=\"12\"", "permessage-deflate; server_no_context_takeover; server_no_context_takeover", "permessage-deflate; mystery", "permessage-deflate; client_max_window_bits=16", ""]) {
    const res = await app.handle(new Request("http://h/chat", { headers: offering(offered) }));
    console.log(res.status, res.headers.get("sec-websocket-extensions"));
  }
}
// case: websocket_deflate_messages
// expect: permessage-deflate; server_no_context_takeover; client_no_context_takeover
// expect: deflated true deflated and flushed, flushed and deflated
// expect: deflated true finished in one final block, finished in one final block
// expect: deflated false hi
// expect: close 1000
// A client that agreed to permessage-deflate sends a message flushed as RFC 7692 has it, one ended
// with a final block, and one left uncompressed; the server inflates each, and deflates its echo
// when that makes it smaller, setting RSV1 to say so.
import { deflateRawSync, inflateRawSync, ZlibError } from "std:zlib";

// A masked client frame, final, with RSV1 set when deflated.
function frame(opcode: i64, deflated: boolean, payload: Ref<u8[]>): u8[] {
  const mask: u8[] = [1, 2, 3, 4];
  let out: u8[] = [(128 | (deflated ? 64 : 0) | opcode) as u8, (128 | (payload.length as i64)) as u8];
  for (const b of mask) out.push(b);
  for (let i: usize = 0; i < payload.length; i++) out.push(payload[i] ^ mask[i % 4]);
  return out;
}

// Reads one server frame, of under 126 bytes: whether RSV1 was set, and its payload, inflated
// when it was.
async function next(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<{ deflated: boolean; payload: u8[] }> throws IoError | AbortError | ZlibError {
  while (buffer.length < 2 || (buffer.length as i64) < 2 + ((buffer[1] as i64) & 127)) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) throw new IoError("the server closed early");
    for (const b of got) buffer.push(b);
  }
  const deflated = ((buffer[0] as i64) & 64) !== 0;
  const end = 2 + ((buffer[1] as i64) & 127);
  let payload = buffer.slice(2, end);
  buffer.splice(0, end);
  if (deflated) payload = inflated(payload);
  return { deflated, payload };
}

// A message's payload as RFC 7692 has a receiver read it: the flush's 4 bytes put back, inflated.
function inflated(payload: u8[]): u8[] throws ZlibError {
  let whole = payload;
  for (const b of [0, 0, 255, 255]) whole.push(b as u8);
  return inflateRawSync(whole);
}

async function main(): Promise<void> throws IoError | AbortError | ZlibError {
  let app = new Router();
  app.ws("/echo", async (ws, _req) => {
    for await (const m of ws) ws.send(m);
  });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const conn = await TcpStream.connect("127.0.0.1", server.port);
  await conn.write(new TextEncoder().encode("GET /echo HTTP/1.1\r\nHost: h\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Extensions: permessage-deflate; client_max_window_bits\r\n\r\n"));
  let buffer: u8[] = [];
  let head = "";
  while (!head.includes("\r\n\r\n")) {
    const got = await conn.read(4096, AbortSignal.timeout(5000));
    if (got.length === 0) throw new IoError("the server closed early");
    for (const b of got) buffer.push(b);
    head = new TextDecoder().decode(buffer);
  }
  const ends = head.indexOf("\r\n\r\n") + 4;
  buffer.splice(0, ends);
  for (const line of head.slice(0, ends).split("\r\n")) if (line.toLowerCase().startsWith("sec-websocket-extensions:")) console.log(line.slice(line.indexOf(":") + 1).trim());
  const flushed: u8[] = [74, 73, 77, 203, 73, 44, 73, 77, 81, 72, 204, 75, 81, 72, 203, 41, 45, 206, 72, 77, 209, 129, 49, 192, 130, 41, 80, 21, 0, 0];
  await conn.write(frame(1, true, flushed));
  const one = await next(conn, buffer);
  console.log("deflated", one.deflated, new TextDecoder().decode(one.payload));
  await conn.write(frame(1, true, deflateRawSync("finished in one final block, finished in one final block")));
  const two = await next(conn, buffer);
  console.log("deflated", two.deflated, new TextDecoder().decode(two.payload));
  await conn.write(frame(1, false, new TextEncoder().encode("hi")));
  const three = await next(conn, buffer);
  console.log("deflated", three.deflated, new TextDecoder().decode(three.payload));
  const bye: u8[] = [3, 232];
  await conn.write(frame(8, false, bye));
  const closing = await next(conn, buffer);
  console.log("close", ((closing.payload[0] as i64) << 8) | (closing.payload[1] as i64));
  server.stop();
}
// case: websocket_flush_cancelled
// expect: flush: gave up
// expect: first whole: true, then bbbbbbbbbb
// A handler that stops waiting for a flush part way, as one losing a race with a timeout does, leaves
// the message it was writing to be finished before the next.
async function flushed(ws: Ref<ServerWebSocket>): Promise<string> {
  await ws.flush();
  return "flushed";
}
async function late(ms: i64): Promise<string> {
  await sleep(ms);
  return "gave up";
}
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0), read: new Atomic(false) });
  const seen = found.clone();
  let app = new Router();
  app.ws("/", { maxBuffered: 40000000 }, async (ws, _req) => {
    ws.send("a".repeat(20000000));
    console.log("flush:", await Promise.race([flushed(ws), late(100)]));
    ws.send("b".repeat(10));
    seen.read.store(true);
    await ws.flush();
  });
  const opened = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { opened.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const conn = await TcpStream.connect("127.0.0.1", found.port.load());
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: a\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"));
  while (!found.read.load()) await sleep(1);
  // After the handshake's answer: 10 bytes of head and the first message, then 2 and the second.
  let got: u8[] = [];
  let head: i64 = -1;
  while (head < 0 || (got.length as i64) < head + 20000022) {
    const more = await conn.read(65536);
    if (more.length === 0) break;
    for (const b of more) got.push(b);
    if (head < 0) head = new TextDecoder().decode(got.slice(0, 1000)).indexOf("\r\n\r\n") + 4;
  }
  const first = got.slice(head + 10, head + 20000010).every((b) => b === 97);
  const second = got.slice(head + 20000012, head + 20000022);
  console.log("first whole: " + String(first) + ", then", new TextDecoder().decode(second));
}

// case: ws_stop_unread
// expect: it stopped within 10 seconds
// A server stopping doesn't wait for a WebSocket client that no longer reads what it is sent.
async function main(): Promise<void> throws IoError | AbortError {
  let app = new Router();
  app.ws("/", async (ws, _req) => {
    for (let i = 0; i < 100; i++) ws.send("x".repeat(500000));
    for await (const _m of ws) {}
  }, { maxBuffered: 100000000 });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const conn = await TcpStream.connect("127.0.0.1", server.port);
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"));
  const first = await conn.read(100);
  assert(first.length > 0, "no answer");
  await sleep(100);
  const start = performance.now();
  server.stop();
  await server.finished;
  const took = performance.now() - start;
  console.log(took < 10000 ? "it stopped within 10 seconds" : "it took " + String(took));
  conn.shutdown("both");
}

// case: ws_stop_slow_reader
// expect: every message came, then 1001
// A server stopping sends a WebSocket client that goes on reading, however slowly, all it queued for
// it and the close frame.
async function main(): Promise<void> throws IoError | AbortError {
  const queued = shared({ n: new Atomic(0) });
  const seen = queued.clone();
  let app = new Router();
  app.ws("/", async (ws, _req) => {
    for (let i = 0; i < 40; i++) ws.send("x".repeat(500000));
    seen.n.store(1);
    for await (const _m of ws) {}
  }, { maxBuffered: 100000000 });
  const server = await serve({ port: 0, hostname: "127.0.0.1" }, app.handler());
  const conn = await TcpStream.connect("127.0.0.1", server.port);
  await conn.write(new TextEncoder().encode("GET / HTTP/1.1\r\nHost: h\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"));
  while (queued.n.load() === 0) await sleep(5);
  server.stop();
  let read: i64 = 0;
  let last: u8[] = [];
  while (true) {
    const piece = await conn.read(65536);
    if (piece.length === 0) break;
    read += piece.length as i64;
    if (piece.length >= 4) last = piece.slice(-4);
    await sleep(8);
  }
  conn.shutdown("both");
  await server.finished;
  const closed = last.length === 4 && last[0] === 136 && last[1] === 2 && last[2] === 3 && last[3] === 233;
  if (read > 20000000 && closed) console.log("every message came, then 1001");
  else console.log("cut after", read, last);
}
// case: websocket_client_rejects_bad_server_frames
// A WebSocket client rejects bad frames from a server with the RFC 6455 close code for each:
// masked frame, reserved bit, unknown opcode, fragmented control, oversized control, message over
// 16 MiB, invalid UTF-8 text, invalid UTF-8 close reason, 1-byte close, disallowed close code,
// and stray continuation frame.
// expect: masked 1002
// expect: rsv 1002
// expect: opcode 1002
// expect: frag-ctrl 1002
// expect: big-ctrl 1002
// expect: over-16m 1009
// expect: bad-utf8 1007
// expect: bad-close-utf8 1007
// expect: short-close 1002
// expect: bad-close-code 1002
// expect: stray-cont 1002
import { sha1 } from "node:crypto";

async function readClientCloseCode(conn: Ref<TcpStream>): Promise<i64> {
  let buf: u8[] = [];
  try {
    while (buf.length < 8) {
      const more = await conn.read(64, AbortSignal.timeout(2000));
      if (more.length === 0) break;
      for (const b of more) buf.push(b);
    }
  } catch (_e) {}
  if (buf.length < 8) return 0;
  // Client close frame is masked: [0x88, 0x80|len, m0, m1, m2, m3, c0^m0, c1^m1, ...]
  const c0 = (buf[6] ^ buf[2]) as i64;
  const c1 = (buf[7] ^ buf[3]) as i64;
  return (c0 << 8) | c1;
}

async function runCase(name: string, badFrame: u8[]): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const got = shared({ code: new Atomic(0) });
  const seen = got.clone();
  spawn(async () => {
    try {
      const conn = await listener.accept();
      let head = "";
      while (!head.includes("\r\n\r\n")) {
        const more = await conn.read(4096);
        if (more.length === 0) return;
        head = head + new TextDecoder().decode(more);
      }
      let key = "";
      for (const line of head.split("\r\n")) {
        if (line.toLowerCase().startsWith("sec-websocket-key:")) key = line.slice(18).trim();
      }
      const accept = sha1(key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").toBase64();
      const resp = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n";
      await conn.write(new TextEncoder().encode(resp));
      await conn.write(badFrame);
      const code = await readClientCloseCode(conn);
      seen.code.store(code);
      conn.shutdown("both");
    } catch (_e) {}
  });
  let ws = new WebSocket(`ws://127.0.0.1:${port}/`);
  for await (const _m of ws) {}
  for (let i = 0; i < 100 && got.code.load() === 0; i++) await sleep(5);
  console.log(name, got.code.load());
}

async function main(): Promise<void> throws IoError {
  let bigCtrl: u8[] = [0x89 as u8, 126 as u8, 0 as u8, 126 as u8];
  for (let i = 0; i < 126; i++) bigCtrl.push(0 as u8);
  await runCase("masked", [0x81 as u8, 0x82 as u8, 1 as u8, 2 as u8, 3 as u8, 4 as u8, 0 as u8, 0 as u8]);
  await runCase("rsv", [0xc1 as u8, 0x00 as u8]);
  await runCase("opcode", [0x83 as u8, 0x00 as u8]);
  await runCase("frag-ctrl", [0x09 as u8, 0x00 as u8]);
  await runCase("big-ctrl", bigCtrl);
  await runCase("over-16m", [0x82 as u8, 127 as u8, 0 as u8, 0 as u8, 0 as u8, 0 as u8, 1 as u8, 0 as u8, 0 as u8, 1 as u8]);
  await runCase("bad-utf8", [0x81 as u8, 0x02 as u8, 0xff as u8, 0xfe as u8]);
  await runCase("bad-close-utf8", [0x88 as u8, 0x03 as u8, 0x03 as u8, 0xe8 as u8, 0xff as u8]);
  await runCase("short-close", [0x88 as u8, 0x01 as u8, 0x00 as u8]);
  await runCase("bad-close-code", [0x88 as u8, 0x02 as u8, 0x03 as u8, 0xee as u8]);
  await runCase("stray-cont", [0x80 as u8, 0x00 as u8]);
}
