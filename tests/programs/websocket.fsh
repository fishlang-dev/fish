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
