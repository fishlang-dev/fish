// A small NATS server for the test: subjects with * and > wildcards, queue groups taking turns,
// UNSUB with a count, headers, no-responder replies for requests, PING and PONG, and a refusal
// for the user "bad". Its payload limit is 1024 bytes.
type Sub = { conn: TcpStream; owner: i64; subject: string; queue: string; sid: string; left: i64 };
type Server = { subs: Lock<Sub[]>; turns: Lock<i64>; conns: Lock<i64> };

export async function fakeNats(): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const subs: Sub[] = [];
  spawn(accepting(listener, shared<Server>({ subs: new Lock(subs), turns: new Lock<i64>(0), conns: new Lock<i64>(0) })));
  return port;
}

async function accepting(listener: TcpListener, server: shared<Server>): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      spawn(serving(conn, server.clone()));
    } catch (e) {
      return;
    }
  }
}

async function line(conn: Ref<TcpStream>, buffer: Mut<u8[]>): Promise<string | null> throws IoError | AbortError {
  while (true) {
    for (let i: usize = 0; i + 1 < buffer.length; i++) {
      if (buffer[i] === 13 && buffer[i + 1] === 10) {
        const rest = buffer.splice((i + 2) as i64);
        const text = new TextDecoder().decode(buffer.slice(0, i as i64));
        buffer.splice(0);
        for (const b of rest) buffer.push(b);
        return text;
      }
    }
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.push(b);
  }
}

async function exactly(conn: Ref<TcpStream>, buffer: Mut<u8[]>, n: i64): Promise<u8[]> throws IoError | AbortError {
  while ((buffer.length as i64) < n + 2) {
    const got = await conn.read(65536);
    if (got.length === 0) return [];
    for (const b of got) buffer.push(b);
  }
  const rest = buffer.splice(n + 2);
  const out = buffer.slice(0, n);
  buffer.splice(0);
  for (const b of rest) buffer.push(b);
  return out;
}

function matches(pattern: string, subject: string): boolean {
  const p = pattern.split(".");
  const s = subject.split(".");
  for (let i: usize = 0; i < p.length; i++) {
    if (p[i] === ">") return s.length > i;
    if (i >= s.length) return false;
    if (p[i] !== "*" && p[i] !== s[i]) return false;
  }
  return p.length === s.length;
}

function remove(s: Mut<Sub[]>, owner: i64, sid: string) {
  let kept: Sub[] = [];
  while (s.length > 0) {
    const x = s.pop()!;
    if (x.owner !== owner || x.sid !== sid) kept.push(x);
  }
  while (kept.length > 0) s.push(kept.pop()!);
}

// The subscriptions a message goes to: every plain match, and one member of each queue group in turn.
function targets(server: Ref<shared<Server>>, subject: string): Sub[] {
  const turn = server.turns.update((t) => {
    t += 1;
    return t + 0;
  });
  return server.subs.update((s) => {
    let out: Sub[] = [];
    let groups: string[] = [];
    for (const x of s) {
      if (!matches(x.subject, subject)) continue;
      if (x.queue.length === 0) out.push(x.clone());
      else if (!groups.includes(x.queue)) groups.push(x.queue.clone());
    }
    for (const g of groups) {
      let members: Sub[] = [];
      for (const x of s) if (x.queue === g && matches(x.subject, subject)) members.push(x.clone());
      out.push(members[(turn % (members.length as i64)) as usize].clone());
    }
    for (const t of out) {
      for (let i: usize = 0; i < s.length; i++) if (s[i].owner === t.owner && s[i].sid === t.sid && s[i].left > 0) s[i].left -= 1;
    }
    let kept: Sub[] = [];
    while (s.length > 0) {
      const x = s.pop()!;
      if (x.left !== 0) kept.push(x);
    }
    while (kept.length > 0) s.push(kept.pop()!);
    return out;
  });
}

async function serving(conn: TcpStream, server: shared<Server>): Promise<void> {
  const owner = server.conns.update((n) => {
    n += 1;
    return n + 0;
  });
  let buffer: u8[] = [];
  try {
    await conn.write(new TextEncoder().encode('INFO {"server_id":"fake","version":"2.10.0","headers":true,"max_payload":1024,"proto":1}\r\n'));
    while (true) {
      const l = await line(conn, buffer);
      if (l === null) break;
      const parts = l.split(" ");
      const op = parts[0];
      if (op === "CONNECT") {
        if (l.includes('"user":"bad"')) {
          await conn.write(new TextEncoder().encode("-ERR 'Authorization Violation'\r\n"));
          break;
        }
      } else if (op === "PING") {
        await conn.write(new TextEncoder().encode("PONG\r\n"));
      } else if (op === "SUB") {
        const sub: Sub = { conn: conn.clone(), owner: owner, subject: parts[1].clone(), queue: parts.length === 4 ? parts[2].clone() : "", sid: parts[parts.length - 1].clone(), left: -1 };
        server.subs.update((s) => s.push(sub));
      } else if (op === "UNSUB") {
        const sid = parts[1].clone();
        const max = parts.length > 2 ? parseInt(parts[2]) ?? 0 : 0;
        server.subs.update((s) => {
          if (max <= 0) remove(s, owner, sid);
          else for (let i: usize = 0; i < s.length; i++) if (s[i].owner === owner && s[i].sid === sid) s[i].left = max;
        });
      } else if (op === "PUB" || op === "HPUB") {
        const headed = op === "HPUB";
        const total = parseInt(parts[parts.length - 1]) ?? 0;
        const headerSize = headed ? parseInt(parts[parts.length - 2]) ?? 0 : 0;
        const reply = (parts.length as i64) === (headed ? 5 : 4) ? parts[2].clone() : "";
        const body = await exactly(conn, buffer, total);
        const subject = parts[1].clone();
        const to = targets(server, subject);
        if (to.length === 0 && reply.length > 0) {
          const status = "NATS/1.0 503\r\n\r\n";
          for (const t of targets(server, reply)) {
            await t.conn.write(new TextEncoder().encode("HMSG " + reply + " " + t.sid + " " + String(status.length as i64) + " " + String(status.length as i64) + "\r\n" + status + "\r\n"));
          }
        }
        for (const t of to) {
          const r = reply.length > 0 ? " " + reply : "";
          const head = headed ? "HMSG " + subject + " " + t.sid + r + " " + String(headerSize) + " " + String(total) + "\r\n" : "MSG " + subject + " " + t.sid + r + " " + String(total) + "\r\n";
          let out = new TextEncoder().encode(head);
          for (const b of body) out.push(b);
          out.push(13);
          out.push(10);
          await t.conn.write(out);
        }
      }
    }
  } catch (e) {}
  server.subs.update((s) => {
    let kept: Sub[] = [];
    while (s.length > 0) {
      const x = s.pop()!;
      if (x.owner !== owner) kept.push(x);
    }
    while (kept.length > 0) s.push(kept.pop()!);
  });
}
