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
