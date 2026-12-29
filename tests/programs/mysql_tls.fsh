// case: mysql_tls_refusals
// A MySQL server without the SSL capability is refused under ssl-mode=REQUIRED and
// ssl-mode=VERIFY_IDENTITY; without TLS, both mysql_clear_password and caching_sha2_password's
// full-auth clear password request are refused.
// expect: REQUIRED refused true
// expect: VERIFY_IDENTITY refused true
// expect: clear-plugin refused true
// expect: caching-sha2-clear refused true
import { Pool } from "std:mysql";

function le(n: i64, width: i64): u8[] {
  let out: u8[] = [];
  for (let i: i64 = 0; i < width; i++) out.push(((n >> (8 * i)) & 255) as u8);
  return out;
}

function add(out: Mut<u8[]>, more: Ref<u8[]>) {
  for (const b of more) out.push(b);
}

function packet(seq: i64, body: Ref<u8[]>): u8[] {
  let out = le(body.length as i64, 3);
  out.push(seq as u8);
  add(out, body);
  return out;
}

function greeting(plugin: string): u8[] {
  // Protocol 4.1 + SECURE_CONNECTION + PLUGIN_AUTH + PLUGIN_AUTH_LENENC, with NO SSL (0x0800).
  const caps: i64 = 0x00000200 | 0x00008000 | 0x00080000 | 0x00200000;
  let body: u8[] = [10 as u8];
  add(body, new TextEncoder().encode("8.0.0-fake"));
  body.push(0 as u8);
  add(body, le(1, 4));
  for (let i: i64 = 0; i < 8; i++) body.push((65 + i) as u8);
  body.push(0 as u8);
  add(body, le(caps & 0xffff, 2));
  body.push(45 as u8);
  add(body, le(2, 2));
  add(body, le((caps >> 16) & 0xffff, 2));
  body.push(21 as u8);
  for (let i: i64 = 0; i < 10; i++) body.push(0 as u8);
  for (let i: i64 = 0; i < 12; i++) body.push((73 + i) as u8);
  body.push(0 as u8);
  add(body, new TextEncoder().encode(plugin));
  body.push(0 as u8);
  return packet(0, body);
}

async function serveGreeting(listener: TcpListener, plugin: string, askFullAuth: boolean): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      const p = plugin.clone();
      spawn(async () => {
        try {
          await conn.write(greeting(p));
          if (askFullAuth) {
            const _resp = await conn.read(4096);
            await conn.write(packet(2, [0x01 as u8, 0x04 as u8]));
            const _next = await conn.read(4096, AbortSignal.timeout(500));
          }
          conn.shutdown("both");
        } catch (_e) {}
      });
    } catch (_e) {
      return;
    }
  }
}

async function main(): Promise<void> throws IoError {
  const noTls = await TcpListener.bind("127.0.0.1", 0);
  const noTlsPort = noTls.port;
  spawn(serveGreeting(noTls, "caching_sha2_password", false));

  for (const mode of ["REQUIRED", "VERIFY_IDENTITY"]) {
    let refused = false;
    try {
      const pool = await Pool.connect(`mysql://u:secret@127.0.0.1:${noTlsPort}/db?ssl-mode=${mode}`);
      await pool.close();
    } catch (e) {
      refused = e.message.includes("doesn't take TLS");
    }
    console.log(mode, "refused", refused);
  }

  const clearSrv = await TcpListener.bind("127.0.0.1", 0);
  const clearPort = clearSrv.port;
  spawn(serveGreeting(clearSrv, "mysql_clear_password", false));
  let clearRefused = false;
  try {
    const pool = await Pool.connect(`mysql://u:secret@127.0.0.1:${clearPort}/db?ssl-mode=DISABLED`);
    await pool.close();
  } catch (e) {
    clearRefused = e.message.includes("password in clear text");
  }
  console.log("clear-plugin", "refused", clearRefused);

  const fullSrv = await TcpListener.bind("127.0.0.1", 0);
  const fullPort = fullSrv.port;
  spawn(serveGreeting(fullSrv, "caching_sha2_password", true));
  let fullRefused = false;
  try {
    const pool = await Pool.connect(`mysql://u:secret@127.0.0.1:${fullPort}/db?ssl-mode=DISABLED`);
    await pool.close();
  } catch (e) {
    fullRefused = e.message.includes("wants the password itself");
  }
  console.log("caching-sha2-clear", "refused", fullRefused);
}
