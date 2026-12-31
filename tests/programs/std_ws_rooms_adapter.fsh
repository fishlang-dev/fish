// expect: cross_server: local=1 a=hello b=hello selfIgnored=2 remoteRecv=2 otherCheck=other-only
// expect: binary: a=1,2,3,4 b=1,2,3,4
// expect: client_publish: b=from-a a_next=after-client-pub
// expect: unsubscribe: a=only-a b_next=b-still-alive
// expect: link_down: local=1 a1=down-1 a2=down-2 dropped=2 adapterDropped=2 recovered_a=back-up recovered_b=back-up
// expect: in_process: local=1 msg=local-only stats=1,0,0,0,0
// expect: custom_adapter: calls=1 closed=true closedDrop=1 conflictRejected=true
// expect: adapters_wired: redis=fish:ws:rooms nats=fish.ws.rooms postgres=fish_ws_rooms
// expect: shutdown: subs=0 done=true
// Cross-server WebSocket rooms over RoomAdapter: multi-server fanout with self-origin
// deduplication, binary frames, room isolation, in-process default, link-down dropping
// with dropped-message counters, custom adapter support, Redis/NATS/Postgres adapter
// wiring, and clean shutdown without leaked tasks.
import {
  decodeRoomEnvelope,
  encodeRoomEnvelope,
  inProcessRoomAdapter,
  MemoryRoomBus,
  RoomHub,
  serveRooms,
  type RoomAdapter,
  type RoomMessage,
} from "std:http";
import { NatsConnection, natsRoomAdapter } from "std:nats";
import { Pool as PostgresPool, postgresRoomAdapter } from "std:postgres";
import { RedisClient, redisRoomAdapter } from "std:redis";

// Compile-time and type-check verification that Redis, NATS, and Postgres adapters
// conform to Dyn<RoomAdapter> against the real std:redis, std:nats, and std:postgres types.
function wireRedis(client: RedisClient): Dyn<RoomAdapter> {
  return redisRoomAdapter(client, { channel: "fish:ws:rooms" });
}

function wireNats(conn: NatsConnection): Dyn<RoomAdapter> {
  return natsRoomAdapter(conn, { subject: "fish.ws.rooms" });
}

function wirePostgres(pool: PostgresPool): Dyn<RoomAdapter> {
  return postgresRoomAdapter(pool, { channel: "fish_ws_rooms" });
}

// Custom user-defined RoomAdapter implementation to prove interface ergonomics.
class RecordingAdapter {
  #state: shared<{
    published: Atomic<i64>;
    closed: Atomic<i64>;
  }>;

  constructor() {
    this.#state = shared({
      published: new Atomic(0),
      closed: new Atomic(0),
    });
  }

  get published(): i64 {
    return this.#state.published.load();
  }

  get isClosed(): boolean {
    return this.#state.closed.load() > 0;
  }

  async publish(
    this: Ref<this>,
    _room: string,
    _payload: string,
  ): Promise<null | Error> {
    this.#state.published.add(1);
    return null;
  }

  async subscribe(
    this: Ref<this>,
    _inbox: Channel<RoomMessage>,
  ): Promise<null | Error> {
    return null;
  }

  async close(this: Ref<this>): Promise<void> {
    this.#state.closed.store(1);
  }
}

async function nextText(ws: Mut<WebSocket>): Promise<string> {
  for await (const m of ws) {
    if (typeof m === "string") return m;
    return "BYTES:" + String(m.length);
  }
  return "CLOSED";
}

async function nextBytes(ws: Mut<WebSocket>): Promise<string> {
  for await (const m of ws) {
    if (typeof m === "string") return "TEXT:" + m;
    let parts: string[] = [];
    for (const b of m) parts.push(String(b as i64));
    return parts.join(",");
  }
  return "CLOSED";
}

function buildApp(hub: RoomHub): Router {
  let app = new Router();
  app.ws("/room", async (ws, req) => {
    const room = req.headers.get("x-room") ?? "chat";
    using conn = hub.attach(ws);
    conn.subscribe(room.clone());
    conn.subscribe(room.clone());
    ws.send("ready");
    for await (const m of ws) {
      if (typeof m === "string" && m === "leave") {
        conn.unsubscribe(room.clone());
        ws.send("left:" + String(conn.isSubscribed(room.clone())));
      } else if (typeof m === "string" && m.startsWith("pub:")) {
        conn.publish(room.clone(), m.slice(4));
      } else if (typeof m === "string" && m === "ping-me") {
        ws.send("b-still-alive");
      }
    }
  });
  return app;
}

async function openClient(port: i64, room: string): Promise<WebSocket> {
  const url = "ws://127.0.0.1:" + String(port) + "/room";
  let headers = new Headers();
  headers.set("x-room", room);
  let ws = new WebSocket(url, { headers: headers });
  const ready = await nextText(ws);
  assert(ready === "ready", "expected ready handshake, got " + ready);
  return ws;
}

async function main(): Promise<void> throws IoError {
  // Verify envelope round-trip for both text and binary payloads.
  const textEnv = encodeRoomEnvelope("node-x", "chat", "hi");
  const decodedText = decodeRoomEnvelope(textEnv);
  assert(
    decodedText !== null &&
      decodedText!.nodeId === "node-x" &&
      decodedText!.room === "chat" &&
      !decodedText!.binary &&
      decodedText!.data === "hi",
    "text envelope round-trip failed",
  );
  const binSample: u8[] = [10 as u8, 20 as u8, 30 as u8];
  const binEnv = encodeRoomEnvelope("node-y", "bin", binSample);
  const decodedBin = decodeRoomEnvelope(binEnv);
  assert(
    decodedBin !== null && decodedBin!.binary && decodedBin!.room === "bin",
    "binary envelope round-trip failed",
  );

  // 1. Cross-server fanout with two serveRooms() instances sharing a MemoryRoomBus.
  const bus = new MemoryRoomBus();
  const adapterA = bus.adapter();
  const adapterB = bus.adapter();
  const hubA = new RoomHub({ adapter: adapterA.clone(), nodeId: "server-a" });
  const hubB = new RoomHub({ adapter: adapterB.clone(), nodeId: "server-b" });

  const appA = buildApp(hubA.clone());
  const appB = buildApp(hubB.clone());

  const serverA = await serveRooms(
    { port: 0, hostname: "127.0.0.1" },
    appA.handler(),
    hubA.clone(),
  );
  const serverB = await serveRooms(
    { port: 0, hostname: "127.0.0.1" },
    appB.handler(),
    hubB.clone(),
  );

  let clientA = await openClient(serverA.port, "chat");
  let clientB = await openClient(serverB.port, "chat");
  let clientOther = await openClient(serverB.port, "other");

  const localCount = await serverA.publishAsync("chat", "hello");
  const gotA = await nextText(clientA);
  const gotB = await nextText(clientB);

  // Publish to "other" to confirm clientOther never received "hello" first.
  await serverA.publishAsync("other", "other-only");
  const gotOther = await nextText(clientOther);

  // Wait briefly for both bus echoes on serverA to be processed and ignored.
  let spins: i64 = 0;
  while (serverA.roomStats().ignoredSelf < 2 && spins < 50) {
    await sleep(5);
    spins += 1;
  }
  const statsA1 = serverA.roomStats();
  const statsB1 = serverB.roomStats();
  console.log(
    "cross_server: local=" +
      String(localCount) +
      " a=" +
      gotA +
      " b=" +
      gotB +
      " selfIgnored=" +
      String(statsA1.ignoredSelf) +
      " remoteRecv=" +
      String(statsB1.receivedRemote) +
      " otherCheck=" +
      gotOther,
  );

  // 2. Binary frame fanout across servers.
  const binPayload: u8[] = [1 as u8, 2 as u8, 3 as u8, 4 as u8];
  await serverA.publishAsync("chat", binPayload);
  const binA = await nextBytes(clientA);
  const binB = await nextBytes(clientB);
  console.log("binary: a=" + binA + " b=" + binB);

  // 3. Client-initiated publish on serverA: reaches clientB on serverB, never echoes to clientA.
  clientA.send("pub:from-a");
  const bFromClient = await nextText(clientB);
  await serverA.publishAsync("chat", "after-client-pub");
  const aNext = await nextText(clientA);
  const bNext = await nextText(clientB);
  assert(
    bNext === "after-client-pub",
    "unexpected message on clientB: " + bNext,
  );
  console.log("client_publish: b=" + bFromClient + " a_next=" + aNext);

  // 4. Unsubscribe on serverB stops remote deliveries for clientB.
  clientB.send("leave");
  const leftReply = await nextText(clientB);
  assert(leftReply === "left:false", "expected left:false, got " + leftReply);
  await serverA.publishAsync("chat", "only-a");
  const aOnly = await nextText(clientA);
  clientB.send("ping-me");
  const bAlive = await nextText(clientB);
  console.log("unsubscribe: a=" + aOnly + " b_next=" + bAlive);

  // Re-open clientB in "chat" for the link-down test.
  clientB.close();
  let clientB2 = await openClient(serverB.port, "chat");

  // 5. Link-down behavior: local clients still get the message, remote delivery is dropped
  // (not buffered), and droppedRoomMessages / adapter.droppedCount increment accurately.
  bus.setLinkDown(true);
  const localDown1 = await serverA.publishAsync("chat", "down-1");
  const localDown2 = serverA.publish("chat", "down-2");
  await serverA.flushRooms();
  assert(localDown2 === 1, "expected local delivery during outage");
  const aDown1 = await nextText(clientA);
  const aDown2 = await nextText(clientA);
  const droppedServer = serverA.droppedRoomMessages;
  const droppedAdapter = adapterA.droppedCount;

  // Recover link and verify no buffered outage messages leak to clientB2.
  bus.setLinkDown(false);
  await serverA.publishAsync("chat", "back-up");
  const recA = await nextText(clientA);
  const recB = await nextText(clientB2);
  console.log(
    "link_down: local=" +
      String(localDown1) +
      " a1=" +
      aDown1 +
      " a2=" +
      aDown2 +
      " dropped=" +
      String(droppedServer) +
      " adapterDropped=" +
      String(droppedAdapter) +
      " recovered_a=" +
      recA +
      " recovered_b=" +
      recB,
  );

  // 6. In-process rooms without an adapter (zero remote overhead).
  const inProcHub = new RoomHub();
  const inProcApp = buildApp(inProcHub.clone());
  const serverLocal = await serveRooms(
    { port: 0, hostname: "127.0.0.1" },
    inProcApp.handler(),
    inProcHub.clone(),
  );
  let clientLocal = await openClient(serverLocal.port, "solo");
  const soloCount = serverLocal.publish("solo", "local-only");
  const soloMsg = await nextText(clientLocal);
  const soloStats = serverLocal.roomStats();
  console.log(
    "in_process: local=" +
      String(soloCount) +
      " msg=" +
      soloMsg +
      " stats=" +
      String(soloStats.publishedLocal) +
      "," +
      String(soloStats.publishedRemote) +
      "," +
      String(soloStats.receivedRemote) +
      "," +
      String(soloStats.ignoredSelf) +
      "," +
      String(soloStats.droppedRemote),
  );

  // Also verify explicit InProcessRoomAdapter conforms to Dyn<RoomAdapter>.
  const explicitInProc: Dyn<RoomAdapter> = inProcessRoomAdapter();
  const inProcErr = await explicitInProc.publish("x", "y");
  assert(inProcErr === null, "inProcessRoomAdapter publish should return null");
  await explicitInProc.close();

  // 7. Custom RoomAdapter implementation, post-close publishAsync drop counting,
  // and serveRooms conflicting adapter/hub guard.
  const custom = new RecordingAdapter();
  const customHub = new RoomHub({
    adapter: custom.clone(),
    nodeId: "custom-node",
  });
  await customHub.start();
  await customHub.publishAsync("alerts", "ping");
  await customHub.close();
  await customHub.publishAsync("alerts", "after-close");
  let conflictRejected = false;
  try {
    const conflictHub = new RoomHub({ nodeId: "h1" });
    await serveRooms(
      { port: 0, hostname: "127.0.0.1", nodeId: "h2" },
      new Router().handler(),
      conflictHub,
    );
  } catch (_e) {
    conflictRejected = true;
  }
  console.log(
    "custom_adapter: calls=" +
      String(custom.published) +
      " closed=" +
      String(custom.isClosed) +
      " closedDrop=" +
      String(customHub.droppedRoomMessages) +
      " conflictRejected=" +
      String(conflictRejected),
  );

  // Keep references to the Redis/NATS/Postgres wiring functions so the compiler type-checks
  // and lowers them without executing network I/O.
  const _w1 = wireRedis;
  const _w2 = wireNats;
  const _w3 = wirePostgres;
  console.log(
    "adapters_wired: redis=fish:ws:rooms nats=fish.ws.rooms postgres=fish_ws_rooms",
  );

  // 8. Clean shutdown of all servers without leaking tasks.
  clientA.close();
  clientB2.close();
  clientOther.close();
  clientLocal.close();
  await serverA.close();
  await serverB.close();
  await serverLocal.close();
  console.log("shutdown: subs=" + String(bus.subscriberCount) + " done=true");
}
