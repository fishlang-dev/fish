// case: mqtt_malformed_packet
// expect: failed
// expect: ended
// A broker's packet the client panics over ends the connection for everyone waiting on it.
import { connectAsync, MqttError } from "std:mqtt";
async function broker(l: TcpListener): Promise<void> {
  try {
    const c = await l.accept();
    await c.read(1000);
    await c.write([0x20, 3, 0, 0, 0]);
    await c.read(1000);
    // A PUBLISH whose property length never ends.
    let b: u8[] = [0x30, 17, 0, 1, 97];
    for (let i = 0; i < 14; i++) b.push(255);
    await c.write(b);
    await sleep(50);
  } catch (e) {}
}
async function main(): Promise<void> throws MqttError | TypeError | IoError | AbortError {
  const l = await TcpListener.bind("127.0.0.1", 0);
  const port = l.port;
  spawn(broker(l));
  const c = await connectAsync("mqtt://127.0.0.1:" + String(port), { protocolVersion: 5 });
  try { await c.publishAsync("t", "x", { qos: 1 }); console.log("sent"); } catch (_e) { console.log("failed"); }
  for await (const m of c.messages()) console.log(m.topic);
  console.log("ended");
}

// case: nats_malformed_message
// expect: ended
// A server's message the client panics over ends the connection for everyone waiting on it.
import { connect, NatsError } from "std:nats";
async function server(l: TcpListener): Promise<void> {
  try {
    const c = await l.accept();
    await c.write(new TextEncoder().encode("INFO {\"max_payload\":1024}\r\n"));
    await c.read(1000);
    await sleep(20);
    await c.write(new TextEncoder().encode("PONG\r\n"));
    await sleep(50);
    await c.write(new TextEncoder().encode("MSG a 1 9223372036854775807\r\nabc"));
    await sleep(50);
  } catch (e) {}
}
async function main(): Promise<void> throws NatsError | TypeError | IoError | AbortError {
  const l = await TcpListener.bind("127.0.0.1", 0);
  const port = l.port;
  spawn(server(l));
  const c = await connect({ servers: "nats://127.0.0.1:" + String(port) });
  const sub = await c.subscribe("a");
  for await (const m of sub.messages()) console.log(m.subject);
  await c.closed();
  console.log("ended");
}
