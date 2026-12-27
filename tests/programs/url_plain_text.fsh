// case: url_tls_option_that_turns_nothing_on
// expect: postgres ssl=true: 'ssl' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write sslmode=require, or take 'ssl' out
// expect: postgres SSLMODE=require: 'SSLMODE' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write sslmode=require, or take 'SSLMODE' out
// expect: postgres sslmode=disable&sslmode=require: 'sslmode' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write sslmode=require, or take 'sslmode' out
// expect: postgres sslrootcert=ca.pem: 'sslrootcert' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write sslmode=require, or take 'sslrootcert' out
// expect: postgres sslmode=disable&sslcert=a.pem: connects
// expect: postgres ssl=false: connects
// expect: mysql sslmode=REQUIRED: 'sslmode' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write ssl-mode=REQUIRED, or take 'sslmode' out
// expect: mysql ssl-ca=ca.pem: 'ssl-ca' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write ssl-mode=REQUIRED, or take 'ssl-ca' out
// expect: mysql ssl-mode=disabled: connects
// expect: redis tls=true: 'tls' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write rediss:// for redis://, or take 'tls' out
// expect: rediss ssl_cert_reqs=required: connects
// expect: amqp ssl_options=x: 'ssl_options' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write amqps:// for amqp://, or take 'ssl_options' out
// expect: amqp heartbeat=5: connects
// expect: mqtt ssl=1: 'ssl' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write mqtts:// for mqtt://, or take 'ssl' out
// expect: ws tls=1: 'tls' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write wss:// for ws://, or take 'tls' out
// expect: nats tls=true: 'tls' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write tls:// for nats://, or take 'tls' out
// expect: nats name=x: connects
// expect: mysql ssl-mode=DISABLED&sslmode=REQUIRED: 'sslmode' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write ssl-mode=REQUIRED, or take 'sslmode' out
// expect: postgres sslmode=disable&useSSL=true: 'useSSL' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write sslmode=require, or take 'useSSL' out
// expect: mysql ssl-mode=DISABLED&useSSL=false: connects
// expect: redis =x&ssl_cert_reqs=required: 'ssl_cert_reqs' in the URL doesn't turn TLS on, so the connection would be in plain text; for TLS write rediss:// for redis://, or take 'ssl_cert_reqs' out
// expect: redis ssl_cert_reqs=none&tls=f&ssl=n: connects
// expect: nats name=a@127.0.0.2: connects
// expect: natss : a NATS server's URL starts with nats:// or tls://, not natss://
// expect: postgres://ann:1?sslmode=secret: sslmode is 'disable', 'require' or 'verify-full', not a value with '@' in it, which isn't shown as it may be part of a password
// expect: mysql://ann:1?max=secret: max, the pool's size, is a whole number of at least 1, not a value with '@' in it, which isn't shown as it may be part of a password
// expect: redis://ann:1?tls-secret: an option in the URL has '@' in its name, so it may be the end of a password with a '?' in it, which is written %3F there
// expect: nats://ann:1?secret: a NATS server's URL has a '?' before its first '@'; write a '?' in a password as %3F, and an '@' in a query as %40
// expect: nats://ann:secret: a NATS server is 'host:port' or 'nats://host:port', not a value with '@' in it, which isn't shown as it may be part of a password
// A URL whose option about TLS a client doesn't read, or that leaves TLS off, is refused before
// anything is sent in plain text; one that says plain text, or names another option, isn't.
import { Pool as Postgres } from "std:postgres";
import { Pool as Mysql } from "std:mysql";
import { createClient } from "std:redis";
import { connect as amqp } from "std:amqp";
import { connectAsync as mqtt } from "std:mqtt";
import { connect as nats } from "std:nats";

// Nothing listens on port 1, so a URL that is taken fails to connect.
async function open(scheme: string, url: string): Promise<string> {
  try {
    if (scheme === "postgres") await Postgres.connect(url);
    else if (scheme === "mysql") await Mysql.connect(url);
    else if (scheme.startsWith("redis")) {
      const client = createClient({ url });
      await client.ping();
    } else if (scheme === "amqp") await amqp(url);
    else if (scheme === "mqtt" || scheme === "ws") await mqtt(url);
    else await nats({ servers: url });
  } catch (e) {
    if (e instanceof TypeError) return e.message;
  }
  return "connects";
}

async function main(): Promise<void> {
  const cases: [string, string][] = [
    ["postgres", "ssl=true"],
    ["postgres", "SSLMODE=require"],
    ["postgres", "sslmode=disable&sslmode=require"],
    ["postgres", "sslrootcert=ca.pem"],
    ["postgres", "sslmode=disable&sslcert=a.pem"],
    ["postgres", "ssl=false"],
    ["mysql", "sslmode=REQUIRED"],
    ["mysql", "ssl-ca=ca.pem"],
    ["mysql", "ssl-mode=disabled"],
    ["redis", "tls=true"],
    ["rediss", "ssl_cert_reqs=required"],
    ["amqp", "ssl_options=x"],
    ["amqp", "heartbeat=5"],
    ["mqtt", "ssl=1"],
    ["ws", "tls=1"],
    ["nats", "tls=true"],
    ["nats", "name=x"],
    ["mysql", "ssl-mode=DISABLED&sslmode=REQUIRED"],
    ["postgres", "sslmode=disable&useSSL=true"],
    ["mysql", "ssl-mode=DISABLED&useSSL=false"],
    ["redis", "=x&ssl_cert_reqs=required"],
    ["redis", "ssl_cert_reqs=none&tls=f&ssl=n"],
    ["nats", "name=a@127.0.0.2"],
    ["natss", ""],
  ];
  for (const [scheme, query] of cases) {
    const said = await open(scheme, scheme + "://ann:pw@127.0.0.1:1?" + query);
    console.log(scheme, query + ":", said);
  }
  // Part of a password an error could hold, read as the query or the port, isn't shown.
  for (const url of [
    "postgres://ann:1?sslmode=secret",
    "mysql://ann:1?max=secret",
    "redis://ann:1?tls-secret",
    "nats://ann:1?secret",
    "nats://ann:secret",
  ]) {
    const said = await open(url.slice(0, url.indexOf(":")), url + "@127.0.0.1:x");
    console.log(url + ":", said);
  }
}
// case: url_nats_scheme_in_any_case
// expect: 22
// A scheme is read in any case, so TLS:// begins TLS before the password is sent.
import { connect } from "std:nats";

async function first(listener: TcpListener, seen: Channel<u8>): Promise<void> {
  try {
    const conn = await listener.accept();
    await conn.write(new TextEncoder().encode("INFO {}\r\n"));
    const got = await conn.read(1);
    await seen.send(got[0]);
  } catch (e) {
    return;
  }
}

async function main(): Promise<void> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = String(listener.port);
  const seen = new Channel<u8>(1);
  spawn(first(listener, seen.clone()));
  try {
    await connect({ servers: "TLS://ann:pw@127.0.0.1:" + port });
  } catch (e) {
    const byte = await seen.receive();
    console.log(byte);
  }
}
