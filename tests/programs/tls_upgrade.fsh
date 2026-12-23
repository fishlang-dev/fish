// Clients that greet a server in plain text and then start TLS, against fake servers using the
// test certificates in tests/fixtures/tls, and the order of MySQL's packets.
// case: mysql_bytes_before_tls
// expect: server: tls login
// expect: server: tls DELETE FROM items
// expect: honest: deleted
// expect: forged: IoError the MySQL server sent more than its greeting before the TLS handshake, which can't be trusted
// expect: part of a packet: IoError the MySQL server sent more than its greeting before the TLS handshake, which can't be trusted
// OK packets put after the greeting in plain text aren't taken as the server's answers over TLS.
import { readFileSync } from "node:fs";
import { Pool } from "std:mysql";

const DIR = "tests/fixtures/tls/";

function packet(seq: i64, payload: Ref<u8[]>): u8[] {
  let out: u8[] = [(payload.length & 255) as u8, (payload.length >> 8) as u8, 0, seq as u8];
  for (const b of payload) out.push(b);
  return out;
}

// A greeting offering TLS and mysql_native_password.
function greeting(): u8[] {
  let hello: u8[] = [10, 56, 0, 7, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0x0f, 0xaa, 45, 2, 0, 0x2f, 0, 21];
  for (let i = 0; i < 10; i++) hello.push(0);
  for (let i = 9; i < 21; i++) hello.push(i as u8);
  hello.push(0);
  return packet(0, hello);
}

async function pump(from: TcpStream, to: TcpStream): Promise<void> {
  try {
    while (true) {
      const got = await from.read(65536);
      if (got.length === 0) break;
      await to.write(got);
    }
  } catch (e) {}
  to.shutdown("both");
}

// The server's side over TLS: it takes any login and answers each command with OK.
async function secured(listener: TlsListener): Promise<void> {
  const ok: u8[] = [0, 0, 0, 2, 0, 0, 0];
  while (true) {
    try {
      const conn = await listener.accept();
      const login = await conn.read(65536);
      if (login.length === 0) continue;
      console.log("server: tls login");
      await conn.write(packet((login[3] as i64) + 1, ok));
      while (true) {
        const command = await conn.read(65536);
        if (command.length < 6) break;
        console.log("server: tls", new TextDecoder().decode(command.slice(5)));
        await conn.write(packet(1, ok));
      }
    } catch (e) {}
  }
}

// The plain-text side: the greeting with extra after it, then the bytes handed to the TLS side.
async function greeting_then_tls(listener: TcpListener, tlsPort: i64, extra: u8[]): Promise<void> {
  try {
    const conn = await listener.accept();
    let first = greeting();
    for (const b of extra) first.push(b);
    await conn.write(first);
    let request: i64 = 0;
    while (request < 36) {
      const got = await conn.read(36 - request);
      if (got.length === 0) return;
      request += got.length as i64;
    }
    const inner = await TcpStream.connect("127.0.0.1", tlsPort);
    spawn(pump(conn.clone(), inner.clone()));
    await pump(inner, conn);
  } catch (e) {}
}

async function attempt(what: string, tlsPort: i64, extra: u8[]): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(greeting_then_tls(listener, tlsPort, extra));
  try {
    const pool = await Pool.connect("mysql://shop:secret@127.0.0.1:" + String(port) + "?ssl-mode=VERIFY_IDENTITY&ssl-ca=" + DIR + "ca.pem");
    await pool.exec("DELETE FROM items");
    console.log(what + ": deleted");
  } catch (e) {
    console.log(what + ":", e instanceof IoError ? "IoError" : "other", e.message);
  }
}

async function main(): Promise<void> throws IoError | AbortError {
  const listener = await tls.listen("127.0.0.1", 0, { cert: readFileSync(DIR + "server.pem", "utf8"), key: readFileSync(DIR + "server-key.pem", "utf8") });
  const tlsPort = listener.port;
  spawn(secured(listener));
  await attempt("honest", tlsPort, []);
  const ok: u8[] = [0, 0, 0, 2, 0, 0, 0];
  let forged = packet(3, ok);
  for (const b of packet(1, ok)) forged.push(b);
  await attempt("forged", tlsPort, forged);
  await attempt("part of a packet", tlsPort, [7]);
}
// case: nats_bytes_before_tls
// env: SSL_CERT_FILE=tests/fixtures/tls/ca.pem
// expect: honest: real
// expect: forged: the NATS server at 127.0.0.1:PORT sent more than its INFO before the TLS handshake, which can't be trusted
// A message put after INFO in plain text isn't delivered as if it came over TLS.
import { readFileSync } from "node:fs";
import { connect } from "std:nats";

const DIR = "tests/fixtures/tls/";

async function pump(from: TcpStream, to: TcpStream): Promise<void> {
  try {
    while (true) {
      const got = await from.read(65536);
      if (got.length === 0) break;
      await to.write(got);
    }
  } catch (e) {}
  to.shutdown("both");
}

// The server's side over TLS: it answers each PING, and each SUB with one message.
async function secured(listener: TlsListener): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      let text = "";
      while (true) {
        const got = await conn.read(65536);
        if (got.length === 0) break;
        text += new TextDecoder().decode(got);
        let end = text.indexOf("\r\n");
        while (end >= 0) {
          const line = text.slice(0, end);
          text = text.slice(end + 2);
          if (line === "PING") await conn.write(new TextEncoder().encode("PONG\r\n"));
          if (line.startsWith("SUB ")) await conn.write(new TextEncoder().encode("MSG orders 1 4\r\nreal\r\n"));
          end = text.indexOf("\r\n");
        }
      }
    } catch (e) {}
  }
}

async function info_then_tls(listener: TcpListener, tlsPort: i64, extra: string): Promise<void> {
  try {
    const conn = await listener.accept();
    await conn.write(new TextEncoder().encode('INFO {"server_id":"fake","tls_required":true,"max_payload":1024}\r\n' + extra));
    const inner = await TcpStream.connect("127.0.0.1", tlsPort);
    spawn(pump(conn.clone(), inner.clone()));
    await pump(inner, conn);
  } catch (e) {}
}

async function attempt(what: string, tlsPort: i64, extra: string): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(info_then_tls(listener, tlsPort, extra));
  try {
    const nc = await connect({ servers: "tls://127.0.0.1:" + String(port) });
    const sub = await nc.subscribe("orders");
    for await (const m of sub.messages()) {
      console.log(what + ":", m.string());
      break;
    }
    await nc.close();
  } catch (e) {
    console.log(what + ":", e.message.replace(String(port), "PORT"));
  }
}

async function main(): Promise<void> throws IoError {
  const listener = await tls.listen("127.0.0.1", 0, { cert: readFileSync(DIR + "server.pem", "utf8"), key: readFileSync(DIR + "server-key.pem", "utf8") });
  const tlsPort = listener.port;
  spawn(secured(listener));
  await attempt("honest", tlsPort, "");
  await attempt("forged", tlsPort, "PONG\r\nMSG orders 1 6\r\nforged\r\n");
}
// case: mysql_packet_order
// expect: login 1
// expect: 600 packets: done
// expect: skipped: IoError the MySQL server sent a packet out of order
// expect: login 2
// expect: repeated: IoError the MySQL server sent a packet out of order
// expect: login 3
// expect: idle: MysqlError 4031 The client was disconnected by the server because of inactivity.
// expect: login 4
// expect: after: done
// A packet whose number isn't the next one ends the connection; the numbers wrap after 255. The
// ERR of a server ending an idle connection is numbered from 0, and is still told as it is, its
// connection not used again.
import { MysqlError, Pool } from "std:mysql";

function packet(seq: i64, payload: Ref<u8[]>): u8[] {
  let out: u8[] = [(payload.length & 255) as u8, (payload.length >> 8) as u8, 0, (seq & 255) as u8];
  for (const b of payload) out.push(b);
  return out;
}

function greeting(): u8[] {
  let hello: u8[] = [10, 56, 0, 7, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0x0f, 0xa2, 45, 2, 0, 0x2f, 0, 21];
  for (let i = 0; i < 10; i++) hello.push(0);
  for (let i = 9; i < 21; i++) hello.push(i as u8);
  hello.push(0);
  return packet(0, hello);
}

function add(out: Mut<u8[]>, more: Ref<u8[]>) {
  for (const b of more) out.push(b);
}

function answer(sql: string): u8[] {
  const ok: u8[] = [0, 0, 0, 2, 0, 0, 0];
  if (sql === "skipped") return packet(2, ok);
  if (sql === "idle") {
    let err: u8[] = [0xff, 0xbf, 0x0f, 35];
    add(err, new TextEncoder().encode("HY000The client was disconnected by the server because of inactivity."));
    return packet(0, err);
  }
  if (sql === "after") return packet(1, ok);
  // One column, its EOF, the rows, and their EOF; "repeated" numbers two rows alike.
  const count: u8[] = [1];
  const column: u8[] = [3, 100, 101, 102, 0, 0, 0, 1, 110, 0, 12, 45, 0, 4, 0, 0, 0, 253, 0, 0, 0, 0, 0];
  const eof: u8[] = [0xfe, 0, 0, 2, 0];
  const row: u8[] = [1, 120];
  let out = packet(1, count);
  add(out, packet(2, column));
  add(out, packet(3, eof));
  let seq = 4;
  const rows = sql === "repeated" ? 2 : 596;
  for (let i = 0; i < rows; i++) {
    add(out, packet(seq, row));
    if (sql !== "repeated") seq += 1;
  }
  add(out, packet(seq, eof));
  return out;
}

async function serving(listener: TcpListener): Promise<void> {
  const ok: u8[] = [0, 0, 0, 2, 0, 0, 0];
  let logins = 0;
  while (true) {
    try {
      const conn = await listener.accept();
      await conn.write(greeting());
      const login = await conn.read(65536);
      if (login.length === 0) continue;
      logins += 1;
      console.log("login", logins);
      await conn.write(packet(2, ok));
      while (true) {
        const command = await conn.read(65536);
        if (command.length < 6) break;
        const sql = new TextDecoder().decode(command.slice(5));
        await conn.write(answer(sql));
        if (sql === "idle") break;
      }
    } catch (e) {}
  }
}

async function attempt(pool: Ref<Pool>, sql: string): Promise<void> {
  try {
    await pool.exec(sql);
    console.log(sql + ": done");
  } catch (e) {
    if (e instanceof MysqlError) console.log(sql + ": MysqlError", e.errno, e.message);
    else console.log(sql + ": IoError", e.message);
  }
}

async function main(): Promise<void> throws IoError | AbortError | TypeError | MysqlError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  spawn(serving(listener));
  const pool = await Pool.connect("mysql://shop:secret@127.0.0.1:" + String(port));
  for (const sql of ["600 packets", "skipped", "repeated", "idle", "after"]) await attempt(pool, sql);
}
