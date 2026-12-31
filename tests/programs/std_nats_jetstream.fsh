// expect: stream: add=ORDERS info=ORDERS update=2,100 list=1
// expect: consumer: add=workers info=workers update=5 list=1
// expect: publish: seq=1 dup=true seq2=2 err=10071 seq3=3
// expect: fetch: count=2 m0=orders.new:order-1:ORDERS:workers:1:1:1:2 m1=orders.new:order-2:1:2:2:1
// expect: consume: count=2 items=orders.cancel:order-3:d1:s3,orders.new:order-2:d2:s2
// expect: empty: count=0
// expect: timeout: count=0 unsub=true leaked=0
// expect: acks: +WPI,+ACK,-NAK {"delay":25000000},+TERM poison,+ACK
// expect: cleanup: purged=true:3 del_consumer=true del_stream=true missing=10059
// expect: invalid: 6/6
// std:nats JetStream client and management API against an in-process mock NATS JetStream server:
// stream and consumer CRUD, deduplicated and guarded publishing, pull fetch and consume,
// JsMsg metadata parsing, ack/ackSync/nak(delayMs)/inProgress/term, and strict name validation.
import {
  connect,
  ConsumerConfig,
  ConsumerInfo,
  NatsError,
  StreamConfig,
  StreamInfo,
} from "std:nats";

type StoredMsg = {
  seq: i64;
  subject: string;
  data: u8[];
  headers: Record<string, string>;
  msgId: string;
};

type ConsumerState = {
  info: ConsumerInfo;
  nextStreamSeq: i64;
  nextConsumerSeq: i64;
  redeliver: i64[];
  deliverCounts: Record<string, i64>;
  terminated: i64[];
  acked: i64[];
};

type StreamRecord = {
  info: StreamInfo;
  messages: StoredMsg[];
  nextSeq: i64;
  consumers: ConsumerState[];
};

type Sub = {
  conn: TcpStream;
  owner: i64;
  subject: string;
  sid: string;
};

type MockState = {
  subs: Sub[];
  conns: i64;
  unsubs: i64;
  streams: StreamRecord[];
  acks: string[];
};

type MockServer = {
  state: Lock<MockState>;
};

type ConsumerCreateWire = {
  stream_name?: string;
  config?: ConsumerConfig;
  action?: string;
};

type PullReqWire = {
  batch?: i64;
  expires?: i64;
  no_wait?: boolean;
};

async function startMockJetStream(
  server: shared<MockServer>,
): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(acceptLoop(listener, server));
  return port;
}

async function acceptLoop(
  listener: TcpListener,
  server: shared<MockServer>,
): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(serveConn(conn, server.clone()));
    } catch (_e) {
      return;
    }
  }
}

async function readLine(
  conn: Ref<TcpStream>,
  buf: Mut<u8[]>,
): Promise<string | null> throws IoError | AbortError {
  while (true) {
    for (let i: usize = 0; i + 1 < buf.length; i++) {
      if (buf[i] === 13 && buf[i + 1] === 10) {
        const rest = buf.splice((i + 2) as i64);
        const text = new TextDecoder().decode(buf.slice(0, i as i64));
        buf.splice(0);
        for (const b of rest) buf.push(b);
        return text;
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buf.push(b);
  }
}

async function readExact(
  conn: Ref<TcpStream>,
  buf: Mut<u8[]>,
  n: i64,
): Promise<u8[]> throws IoError | AbortError {
  while ((buf.length as i64) < n + 2) {
    const got = await conn.read(65536);
    if (got.length === 0) return [];
    for (const b of got) buf.push(b);
  }
  const rest = buf.splice(n + 2);
  const out = buf.slice(0, n);
  buf.splice(0);
  for (const b of rest) buf.push(b);
  return out;
}

function subjectMatches(pattern: string, subject: string): boolean {
  const p = pattern.split(".");
  const s = subject.split(".");
  for (let i: usize = 0; i < p.length; i++) {
    if (p[i] === ">") return s.length > i;
    if (i >= s.length) return false;
    if (p[i] !== "*" && p[i] !== s[i]) return false;
  }
  return p.length === s.length;
}

function parseMockHeaders(block: Ref<u8[]>): Record<string, string> {
  let out: Record<string, string> = {};
  const lines = new TextDecoder().decode(block).split("\r\n");
  for (let i: usize = 1; i < lines.length; i++) {
    const l = lines[i];
    const colon = l.indexOf(":");
    if (colon > 0) out[l.slice(0, colon).trim()] = l.slice(colon + 1).trim();
  }
  return out;
}

type DeliveryFrame = {
  conn: TcpStream;
  bytes: u8[];
};

function makeMsgFrame(
  subject: string,
  sid: string,
  reply: string,
  payload: Ref<u8[]>,
): u8[] {
  const r = reply.length > 0 ? " " + reply : "";
  const head =
    "MSG " +
    subject +
    " " +
    sid +
    r +
    " " +
    String(payload.length as i64) +
    "\r\n";
  let out = new TextEncoder().encode(head);
  for (const b of payload) out.push(b);
  out.push(13);
  out.push(10);
  return out;
}

function makeStatusFrame(
  subject: string,
  sid: string,
  statusLine: string,
): u8[] {
  const header = "NATS/1.0 " + statusLine + "\r\n\r\n";
  const hbytes = new TextEncoder().encode(header);
  const head =
    "HMSG " +
    subject +
    " " +
    sid +
    " " +
    String(hbytes.length as i64) +
    " " +
    String(hbytes.length as i64) +
    "\r\n";
  let out = new TextEncoder().encode(head);
  for (const b of hbytes) out.push(b);
  out.push(13);
  out.push(10);
  return out;
}

function replyFrames(
  subs: Ref<Sub[]>,
  replySubject: string,
  json: string,
): DeliveryFrame[] {
  let out: DeliveryFrame[] = [];
  if (replySubject.length === 0) return out;
  const payload = new TextEncoder().encode(json);
  for (const s of subs) {
    if (subjectMatches(s.subject, replySubject)) {
      out.push({
        conn: s.conn.clone(),
        bytes: makeMsgFrame(replySubject, s.sid, "", payload),
      });
    }
  }
  return out;
}

function findStreamIdx(streams: Ref<StreamRecord[]>, name: string): i64 {
  for (let i: usize = 0; i < streams.length; i++) {
    if (streams[i].info.config.name === name) return i as i64;
  }
  return -1;
}

function findConsumerIdx(consumers: Ref<ConsumerState[]>, name: string): i64 {
  for (let i: usize = 0; i < consumers.length; i++) {
    if (consumers[i].info.name === name) return i as i64;
  }
  return -1;
}

function handlePublish(
  st: Mut<MockState>,
  subject: string,
  reply: string,
  headers: Ref<Record<string, string>>,
  data: Ref<u8[]>,
): DeliveryFrame[] {
  const text = new TextDecoder().decode(data);

  // Stream management API
  if (subject.startsWith("$JS.API.STREAM.CREATE.")) {
    const name = subject.slice(22);
    let cfg: StreamConfig = { name: name };
    try {
      cfg = JSON.parse<StreamConfig>(text);
    } catch (_e) {}
    const info: StreamInfo = {
      config: cfg,
      created: "2026-01-01T00:00:00Z",
      state: {
        messages: 0,
        bytes: 0,
        first_seq: 0,
        last_seq: 0,
        consumer_count: 0,
      },
    };
    const json = JSON.stringify(info);
    st.streams.push({ info: info, messages: [], nextSeq: 1, consumers: [] });
    return replyFrames(st.subs, reply, json);
  }

  if (subject.startsWith("$JS.API.STREAM.INFO.")) {
    const name = subject.slice(20);
    const idx = findStreamIdx(st.streams, name);
    if (idx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10059,"description":"stream not found"}}',
      );
    }
    return replyFrames(
      st.subs,
      reply,
      JSON.stringify(st.streams[idx as usize].info),
    );
  }

  if (subject.startsWith("$JS.API.STREAM.UPDATE.")) {
    const name = subject.slice(22);
    const idx = findStreamIdx(st.streams, name);
    if (idx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10059,"description":"stream not found"}}',
      );
    }
    try {
      const cfg = JSON.parse<StreamConfig>(text);
      st.streams[idx as usize].info.config = cfg;
    } catch (_e) {}
    return replyFrames(
      st.subs,
      reply,
      JSON.stringify(st.streams[idx as usize].info),
    );
  }

  if (subject.startsWith("$JS.API.STREAM.PURGE.")) {
    const name = subject.slice(21);
    const idx = findStreamIdx(st.streams, name);
    if (idx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10059,"description":"stream not found"}}',
      );
    }
    const purged = st.streams[idx as usize].messages.length as i64;
    st.streams[idx as usize].messages = [];
    st.streams[idx as usize].info.state.messages = 0;
    st.streams[idx as usize].info.state.bytes = 0;
    return replyFrames(
      st.subs,
      reply,
      '{"success":true,"purged":' + String(purged) + "}",
    );
  }

  if (subject.startsWith("$JS.API.STREAM.DELETE.")) {
    const name = subject.slice(22);
    const idx = findStreamIdx(st.streams, name);
    if (idx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10059,"description":"stream not found"}}',
      );
    }
    st.streams.splice(idx, 1);
    return replyFrames(st.subs, reply, '{"success":true}');
  }

  if (subject === "$JS.API.STREAM.LIST") {
    let items: StreamInfo[] = [];
    for (const sr of st.streams) items.push(sr.info.clone());
    const resp =
      '{"total":' +
      String(items.length as i64) +
      ',"offset":0,"limit":256,"streams":' +
      JSON.stringify(items) +
      "}";
    return replyFrames(st.subs, reply, resp);
  }

  // Consumer management API
  if (subject.startsWith("$JS.API.CONSUMER.CREATE.")) {
    const rest = subject.slice(24);
    const dot = rest.indexOf(".");
    const sname = dot < 0 ? rest : rest.slice(0, dot);
    const cname = dot < 0 ? "ephemeral" : rest.slice(dot + 1);
    const sidx = findStreamIdx(st.streams, sname);
    if (sidx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10059,"description":"stream not found"}}',
      );
    }
    let req: ConsumerCreateWire = {};
    try {
      req = JSON.parse<ConsumerCreateWire>(text);
    } catch (_e) {}
    const cfg: ConsumerConfig = req.config ?? { durable_name: cname.clone() };
    const cidx = findConsumerIdx(st.streams[sidx as usize].consumers, cname);
    if (cidx >= 0) {
      st.streams[sidx as usize].consumers[cidx as usize].info.config = cfg;
      return replyFrames(
        st.subs,
        reply,
        JSON.stringify(st.streams[sidx as usize].consumers[cidx as usize].info),
      );
    }
    const cinfo: ConsumerInfo = {
      stream_name: sname,
      name: cname,
      created: "2026-01-01T00:00:00Z",
      config: cfg,
    };
    const json = JSON.stringify(cinfo);
    st.streams[sidx as usize].consumers.push({
      info: cinfo,
      nextStreamSeq: 1,
      nextConsumerSeq: 1,
      redeliver: [],
      deliverCounts: {},
      terminated: [],
      acked: [],
    });
    st.streams[sidx as usize].info.state.consumer_count = st.streams[
      sidx as usize
    ].consumers.length as i64;
    return replyFrames(st.subs, reply, json);
  }

  if (subject.startsWith("$JS.API.CONSUMER.INFO.")) {
    const parts = subject.slice(22).split(".");
    if (parts.length !== 2) return [];
    const sidx = findStreamIdx(st.streams, parts[0]);
    if (sidx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10059,"description":"stream not found"}}',
      );
    }
    const cidx = findConsumerIdx(st.streams[sidx as usize].consumers, parts[1]);
    if (cidx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10014,"description":"consumer not found"}}',
      );
    }
    return replyFrames(
      st.subs,
      reply,
      JSON.stringify(st.streams[sidx as usize].consumers[cidx as usize].info),
    );
  }

  if (subject.startsWith("$JS.API.CONSUMER.DELETE.")) {
    const parts = subject.slice(24).split(".");
    if (parts.length !== 2) return [];
    const sidx = findStreamIdx(st.streams, parts[0]);
    if (sidx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10059,"description":"stream not found"}}',
      );
    }
    const cidx = findConsumerIdx(st.streams[sidx as usize].consumers, parts[1]);
    if (cidx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10014,"description":"consumer not found"}}',
      );
    }
    st.streams[sidx as usize].consumers.splice(cidx, 1);
    st.streams[sidx as usize].info.state.consumer_count = st.streams[
      sidx as usize
    ].consumers.length as i64;
    return replyFrames(st.subs, reply, '{"success":true}');
  }

  if (subject.startsWith("$JS.API.CONSUMER.LIST.")) {
    const sname = subject.slice(22);
    const sidx = findStreamIdx(st.streams, sname);
    if (sidx < 0) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":404,"err_code":10059,"description":"stream not found"}}',
      );
    }
    let items: ConsumerInfo[] = [];
    for (const c of st.streams[sidx as usize].consumers)
      items.push(c.info.clone());
    const resp =
      '{"total":' +
      String(items.length as i64) +
      ',"offset":0,"limit":256,"consumers":' +
      JSON.stringify(items) +
      "}";
    return replyFrames(st.subs, reply, resp);
  }

  // Pull consumer next batch
  if (subject.startsWith("$JS.API.CONSUMER.MSG.NEXT.")) {
    const parts = subject.slice(26).split(".");
    if (parts.length !== 2) return [];
    const sidx = findStreamIdx(st.streams, parts[0]);
    if (sidx < 0) return [];
    const cidx = findConsumerIdx(st.streams[sidx as usize].consumers, parts[1]);
    if (cidx < 0) return [];
    let req: PullReqWire = {};
    try {
      req = JSON.parse<PullReqWire>(text);
    } catch (_e) {}
    const batch = req.batch ?? 1;
    let frames: DeliveryFrame[] = [];
    let sent: i64 = 0;

    // Collect candidate stream sequences: new messages first, then redeliveries.
    while (sent < batch) {
      let chosenSeq: i64;
      const totalMsgs = st.streams[sidx as usize].messages.length as i64;
      if (
        st.streams[sidx as usize].consumers[cidx as usize].nextStreamSeq <=
        totalMsgs
      ) {
        chosenSeq =
          st.streams[sidx as usize].consumers[cidx as usize].nextStreamSeq;
        st.streams[sidx as usize].consumers[cidx as usize].nextStreamSeq += 1;
      } else if (
        st.streams[sidx as usize].consumers[cidx as usize].redeliver.length > 0
      ) {
        chosenSeq = st.streams[sidx as usize].consumers[
          cidx as usize
        ].redeliver.splice(0, 1)[0];
      } else {
        break;
      }
      // Find stored message by seq.
      let foundIdx: i64 = -1;
      for (
        let i: usize = 0;
        i < st.streams[sidx as usize].messages.length;
        i++
      ) {
        if (st.streams[sidx as usize].messages[i].seq === chosenSeq) {
          foundIdx = i as i64;
          break;
        }
      }
      if (foundIdx < 0) continue;
      const seqKey = String(chosenSeq);
      const prevCount =
        st.streams[sidx as usize].consumers[cidx as usize].deliverCounts[
          seqKey
        ] ?? 0;
      const delivered = prevCount + 1;
      st.streams[sidx as usize].consumers[cidx as usize].deliverCounts[seqKey] =
        delivered;
      const cseq =
        st.streams[sidx as usize].consumers[cidx as usize].nextConsumerSeq;
      st.streams[sidx as usize].consumers[cidx as usize].nextConsumerSeq += 1;
      const remainingNew =
        totalMsgs -
        st.streams[sidx as usize].consumers[cidx as usize].nextStreamSeq +
        1;
      const pending =
        (remainingNew > 0 ? remainingNew : 0) +
        (st.streams[sidx as usize].consumers[cidx as usize].redeliver
          .length as i64);
      const ackSubject =
        "$JS.ACK." +
        parts[0] +
        "." +
        parts[1] +
        "." +
        String(delivered) +
        "." +
        String(chosenSeq) +
        "." +
        String(cseq) +
        ".1700000000000000000." +
        String(pending);
      const msgSubj =
        st.streams[sidx as usize].messages[foundIdx as usize].subject.clone();
      const msgData =
        st.streams[sidx as usize].messages[foundIdx as usize].data.clone();
      for (const s of st.subs) {
        if (subjectMatches(s.subject, reply)) {
          frames.push({
            conn: s.conn.clone(),
            bytes: makeMsgFrame(msgSubj, s.sid, ackSubject, msgData),
          });
        }
      }
      sent += 1;
    }

    if (sent === 0 && req.no_wait === true) {
      for (const s of st.subs) {
        if (subjectMatches(s.subject, reply)) {
          frames.push({
            conn: s.conn.clone(),
            bytes: makeStatusFrame(reply, s.sid, "404 No Messages"),
          });
        }
      }
    }
    return frames;
  }

  // ACK handling ($JS.ACK.<stream>.<consumer>.<delivered>.<streamSeq>.<consumerSeq>.<ts>.<pending>)
  if (subject.startsWith("$JS.ACK.")) {
    const parts = subject.split(".");
    st.acks.push(text.clone());
    if (parts.length >= 9) {
      const sidx = findStreamIdx(st.streams, parts[2]);
      if (sidx >= 0) {
        const cidx = findConsumerIdx(
          st.streams[sidx as usize].consumers,
          parts[3],
        );
        const seq = parseInt(parts[5]) ?? 0;
        if (cidx >= 0 && seq > 0) {
          if (text.startsWith("-NAK")) {
            st.streams[sidx as usize].consumers[cidx as usize].redeliver.push(
              seq,
            );
          } else if (text.startsWith("+TERM")) {
            st.streams[sidx as usize].consumers[cidx as usize].terminated.push(
              seq,
            );
          } else if (text === "+ACK") {
            st.streams[sidx as usize].consumers[cidx as usize].acked.push(seq);
          }
        }
      }
    }
    if (reply.length > 0) {
      return replyFrames(st.subs, reply, "");
    }
    return [];
  }

  // Stream publish capture
  for (let i: usize = 0; i < st.streams.length; i++) {
    const subjects = st.streams[i].info.config.subjects.clone();
    if (subjects === undefined) continue;
    let matched = false;
    for (const pat of subjects) {
      if (subjectMatches(pat, subject)) {
        matched = true;
        break;
      }
    }
    if (!matched) continue;
    const sname = st.streams[i].info.config.name.clone();
    const expStream = headers["Nats-Expected-Stream"] ?? "";
    if (expStream.length > 0 && expStream !== sname) {
      return replyFrames(
        st.subs,
        reply,
        '{"error":{"code":400,"err_code":10060,"description":"expected stream does not match"}}',
      );
    }
    const expSeqStr = headers["Nats-Expected-Last-Sequence"] ?? "";
    if (expSeqStr.length > 0) {
      const expSeq = parseInt(expSeqStr) ?? -1;
      if (expSeq !== st.streams[i].info.state.last_seq) {
        return replyFrames(
          st.subs,
          reply,
          '{"error":{"code":400,"err_code":10071,"description":"wrong last sequence"}}',
        );
      }
    }
    const msgId = headers["Nats-Msg-Id"] ?? "";
    if (msgId.length > 0) {
      for (const existing of st.streams[i].messages) {
        if (existing.msgId === msgId) {
          return replyFrames(
            st.subs,
            reply,
            '{"stream":"' +
              sname +
              '","seq":' +
              String(existing.seq) +
              ',"duplicate":true}',
          );
        }
      }
    }
    const seq = st.streams[i].nextSeq;
    st.streams[i].nextSeq += 1;
    st.streams[i].messages.push({
      seq: seq,
      subject: subject,
      data: data.clone(),
      headers: headers.clone(),
      msgId: msgId,
    });
    st.streams[i].info.state.messages += 1;
    st.streams[i].info.state.bytes += data.length as i64;
    if (st.streams[i].info.state.first_seq === 0)
      st.streams[i].info.state.first_seq = seq;
    st.streams[i].info.state.last_seq = seq;
    return replyFrames(
      st.subs,
      reply,
      '{"stream":"' + sname + '","seq":' + String(seq) + "}",
    );
  }

  return [];
}

async function serveConn(
  conn: TcpStream,
  server: shared<MockServer>,
): Promise<void> {
  const owner = server.state.update((st) => {
    st.conns += 1;
    return st.conns;
  });
  let buf: u8[] = [];
  try {
    await conn.write(
      new TextEncoder().encode(
        'INFO {"server_id":"mock-js","version":"2.10.0","headers":true,"jetstream":true,"max_payload":1048576,"proto":1}\r\n',
      ),
    );
    while (true) {
      const l = await readLine(conn, buf);
      if (l === null) break;
      const parts = l.split(" ");
      const op = parts[0];
      if (op === "PING") {
        await conn.write(new TextEncoder().encode("PONG\r\n"));
      } else if (op === "SUB") {
        const sub: Sub = {
          conn: conn.clone(),
          owner: owner,
          subject: parts[1].clone(),
          sid: parts[parts.length - 1].clone(),
        };
        server.state.update((st) => st.subs.push(sub));
      } else if (op === "UNSUB") {
        const sid = parts[1].clone();
        server.state.update((st) => {
          st.unsubs += 1;
          let kept: Sub[] = [];
          while (st.subs.length > 0) {
            const x = st.subs.pop()!;
            if (x.owner !== owner || x.sid !== sid) kept.push(x);
          }
          while (kept.length > 0) st.subs.push(kept.pop()!);
        });
      } else if (op === "PUB" || op === "HPUB") {
        const headed = op === "HPUB";
        const total = parseInt(parts[parts.length - 1]) ?? 0;
        const headerSize = headed
          ? (parseInt(parts[parts.length - 2]) ?? 0)
          : 0;
        const reply =
          (parts.length as i64) === (headed ? 5 : 4) ? parts[2].clone() : "";
        const body = await readExact(conn, buf, total);
        const subject = parts[1].clone();
        const headers: Record<string, string> = headed
          ? parseMockHeaders(body.slice(0, headerSize))
          : {};
        const payload = body.slice(headerSize, total);
        const frames = server.state.update((st) =>
          handlePublish(st, subject, reply, headers, payload),
        );
        for (const f of frames) {
          await f.conn.write(f.bytes.clone());
        }
      }
    }
  } catch (_e) {}
  server.state.update((st) => {
    let kept: Sub[] = [];
    while (st.subs.length > 0) {
      const x = st.subs.pop()!;
      if (x.owner !== owner) kept.push(x);
    }
    while (kept.length > 0) st.subs.push(kept.pop()!);
  });
}

async function main(): Promise<void> throws
  NatsError | TypeError | IoError | AbortError {
  const mockServer = shared<MockServer>({
    state: new Lock<MockState>({
      subs: [],
      conns: 0,
      unsubs: 0,
      streams: [],
      acks: [],
    }),
  });
  const port = await startMockJetStream(mockServer.clone());
  const nc = await connect({
    servers: "nats://127.0.0.1:" + String(port),
    name: "js-test",
  });
  const jsm = nc.jetstreamManager();
  const js = nc.jetstream();

  // Stream management: add, info, update, list
  const addedStream = await jsm.streams.add({
    name: "ORDERS",
    subjects: ["orders.*"],
  });
  const streamInfo = await jsm.streams.info("ORDERS");
  const updatedStream = await jsm.streams.update("ORDERS", {
    name: "ORDERS",
    subjects: ["orders.*", "events.*"],
    max_msgs: 100,
  });
  const streamList = await jsm.streams.list();
  console.log(
    "stream:",
    "add=" + addedStream.config.name,
    "info=" + streamInfo.config.name,
    "update=" +
      String((updatedStream.config.subjects?.length ?? 0) as i64) +
      "," +
      String(updatedStream.config.max_msgs ?? 0),
    "list=" + String(streamList.length as i64),
  );

  // Consumer management: add, info, update, list
  const addedConsumer = await jsm.consumers.add("ORDERS", {
    durable_name: "workers",
    ack_policy: "explicit",
  });
  const consumerInfo = await jsm.consumers.info("ORDERS", "workers");
  const updatedConsumer = await jsm.consumers.update("ORDERS", "workers", {
    durable_name: "workers",
    ack_policy: "explicit",
    max_deliver: 5,
  });
  const consumerList = await jsm.consumers.list("ORDERS");
  console.log(
    "consumer:",
    "add=" + addedConsumer.name,
    "info=" + consumerInfo.name,
    "update=" + String(updatedConsumer.config.max_deliver ?? 0),
    "list=" + String(consumerList.length as i64),
  );

  // Publishing with PubAck, deduplication via Nats-Msg-Id, and expected sequence guard
  const ack1 = await js.publish("orders.new", "order-1", {
    msgId: "id-1",
    expectStream: "ORDERS",
  });
  const ackDup = await js.publish("orders.new", "order-1", {
    msgId: "id-1",
    expectStream: "ORDERS",
  });
  const ack2 = await js.publish("orders.new", "order-2", {
    msgId: "id-2",
    expectLastSequence: 1,
  });
  let seqErrCode = "none";
  try {
    await js.publish("orders.new", "bad-seq", { expectLastSequence: 99 });
  } catch (e) {
    if (e instanceof NatsError) seqErrCode = e.code;
  }
  const ack3 = await js.publish("orders.cancel", "order-3", { msgId: "id-3" });
  console.log(
    "publish:",
    "seq=" + String(ack1.seq),
    "dup=" + String(ackDup.duplicate === true),
    "seq2=" + String(ack2.seq),
    "err=" + seqErrCode,
    "seq3=" + String(ack3.seq),
  );

  // Pull fetch, JsMsg metadata, inProgress, ackSync, and nak(delayMs)
  const batch = await js.fetch("ORDERS", "workers", {
    maxMessages: 2,
    noWait: true,
  });
  console.log(
    "fetch:",
    "count=" + String(batch.length as i64),
    "m0=" +
      batch[0].subject +
      ":" +
      batch[0].string() +
      ":" +
      batch[0].info.stream +
      ":" +
      batch[0].info.consumer +
      ":" +
      String(batch[0].info.delivered) +
      ":" +
      String(batch[0].info.streamSeq) +
      ":" +
      String(batch[0].info.consumerSeq) +
      ":" +
      String(batch[0].info.pending),
    "m1=" +
      batch[1].subject +
      ":" +
      batch[1].string() +
      ":" +
      String(batch[1].info.delivered) +
      ":" +
      String(batch[1].info.streamSeq) +
      ":" +
      String(batch[1].info.consumerSeq) +
      ":" +
      String(batch[1].info.pending),
  );
  await batch[0].inProgress();
  await batch[0].ackSync();
  await batch[1].nak(25);
  await nc.flush();

  // Pull consume delivering remaining message and redelivered message, with term() and ack()
  let consumedItems: string[] = [];
  for await (const msg of js.consume("ORDERS", "workers", {
    maxMessages: 2,
    batch: 2,
    noWait: true,
  })) {
    consumedItems.push(
      msg.subject +
        ":" +
        msg.string() +
        ":d" +
        String(msg.info.delivered) +
        ":s" +
        String(msg.info.streamSeq),
    );
    if (msg.info.streamSeq === 3) {
      await msg.term("poison");
    } else {
      await msg.ack();
    }
  }
  await nc.flush();
  console.log(
    "consume:",
    "count=" + String(consumedItems.length as i64),
    "items=" + consumedItems.join(","),
  );

  // Empty fetch (404 No Messages)
  const empty = await js.fetch("ORDERS", "workers", {
    maxMessages: 5,
    noWait: true,
  });
  console.log("empty:", "count=" + String(empty.length as i64));

  // Timed-out fetch without server 404/408 must still send UNSUB to the server
  const unsubsBefore = mockServer.state.update((st) => st.unsubs);
  const timedOut = await js.fetch("ORDERS", "workers", {
    maxMessages: 1,
    expires: 50,
  });
  await sleep(20);
  await nc.flush();
  const unsubsAfter = mockServer.state.update((st) => st.unsubs);
  const jsSubsLeft = mockServer.state.update((st) => {
    let count: i64 = 0;
    for (const s of st.subs) {
      if (s.subject.includes(".JS.")) count += 1;
    }
    return count;
  });
  console.log(
    "timeout:",
    "count=" + String(timedOut.length as i64),
    "unsub=" + String(unsubsAfter > unsubsBefore),
    "leaked=" + String(jsSubsLeft),
  );

  const acks = mockServer.state.update((st) => st.acks.join(","));
  console.log("acks:", acks);

  // Purge stream, delete consumer, delete stream, verify 404
  const purgeRes = await jsm.streams.purge("ORDERS");
  const delCons = await jsm.consumers.delete("ORDERS", "workers");
  const delStream = await jsm.streams.delete("ORDERS");
  let missingCode = "none";
  try {
    await jsm.streams.info("ORDERS");
  } catch (e) {
    if (e instanceof NatsError) missingCode = e.code;
  }
  console.log(
    "cleanup:",
    "purged=" + String(purgeRes.success) + ":" + String(purgeRes.purged),
    "del_consumer=" + String(delCons),
    "del_stream=" + String(delStream),
    "missing=" + missingCode,
  );

  // Strict stream and consumer name validation
  const badNames: string[] = [
    "",
    "bad name",
    "bad.name",
    "bad*",
    "bad>",
    "bad\r\nPUB x 0\r\n",
  ];
  let rejected: i64 = 0;
  for (const bad of badNames) {
    try {
      await jsm.streams.info(bad.clone());
    } catch (e) {
      if (e instanceof NatsError && e.code === "BAD_SUBJECT") rejected += 1;
    }
  }
  // Also verify consumer name validation rejects injection
  let badConsRejected = false;
  try {
    await js.fetch("ORDERS", "bad.consumer", { maxMessages: 1, noWait: true });
  } catch (e) {
    if (e instanceof NatsError && e.code === "BAD_SUBJECT")
      badConsRejected = true;
  }
  if (!badConsRejected) rejected = -1;
  console.log(
    "invalid:",
    String(rejected) + "/" + String(badNames.length as i64),
  );

  await nc.close();
}
