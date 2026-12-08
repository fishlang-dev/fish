// expect: granted: sensors/+ 1
// expect: granted: forbidden/x 128
// expect: granted: alerts/# 1
// expect: sub: sensors/door open qos 1 retain true
// expect: sub: sensors/temp 21 qos 0 retain false
// expect: sub: alerts/fire/kitchen ! qos 1 retain false
// expect: sub: alerts/x after qos 1 retain false
// expect: ws: sensors/door open qos 0 retain true
// expect: sub: alerts/ws hi qos 1 retain false
// expect: refused v4: 5 the MQTT broker refused the connection: not authorized
// expect: refused v5: 135 the MQTT broker refused the connection: not authorized
// expect: wildcard: an MQTT topic to publish to is a non-empty name without + or #, not 'a/+'
// expect: qos: this client publishes and subscribes at QoS 0 or 1, not 2
// expect: url: an MQTT URL starts with mqtt://, mqtts://, ws:// or wss://, not http:
// expect: ended: the connection closed: closed
// std:mqtt against a small broker in fake.fsh, over TCP with MQTT 3.1.1 and 5 and over WebSockets
// through std's WebSocket server: QoS 0 and 1, retained messages, wildcard filters, a refused
// filter, unsubscribing, refused connections and closing.
import { connectAsync, MqttClient, MqttError } from "std:mqtt";
import { fakeMqtt, fakeMqttWs } from "./fake.fsh";

async function show(client: Ref<MqttClient>, who: string, count: i64): Promise<void> {
  let n = 0;
  for await (const m of client.messages()) {
    console.log(who + ":", m.topic, new TextDecoder().decode(m.payload), "qos", m.qos, "retain", m.retain);
    n += 1;
    if (n === count) break;
  }
}

async function refused(url: string, version: i64): Promise<void> throws TypeError | IoError | AbortError {
  try {
    await connectAsync(url, { username: "bad", password: "x", protocolVersion: version });
  } catch (e) {
    if (e instanceof MqttError) console.log("refused v" + String(version) + ":", e.code, e.message);
  }
}

async function main(): Promise<void> throws MqttError | TypeError | IoError | AbortError {
  const port = await fakeMqtt();
  const url = "mqtt://127.0.0.1:" + String(port);
  const pub = await connectAsync(url, { clientId: "pub" });
  await pub.publishAsync("sensors/door", "open", { qos: 1, retain: true });
  const sub = await connectAsync(url, { clientId: "sub", protocolVersion: 5 });
  const granted = await sub.subscribeAsync(["sensors/+", "forbidden/x", "alerts/#"], { qos: 1 });
  for (const g of granted) console.log("granted:", g.topic, g.qos);
  await pub.publishAsync("sensors/temp", "21");
  await pub.publishAsync("alerts/fire/kitchen", "!", { qos: 1 });
  await show(sub, "sub", 3);
  await sub.unsubscribeAsync("sensors/+");
  await pub.publishAsync("sensors/temp", "22");
  await pub.publishAsync("alerts/x", "after", { qos: 1 });
  await show(sub, "sub", 1);
  const wsPort = await fakeMqttWs(port);
  const viaWs = await connectAsync("ws://127.0.0.1:" + String(wsPort) + "/mqtt", { clientId: "ws", keepalive: 30 });
  await viaWs.subscribeAsync("sensors/door");
  await show(viaWs, "ws", 1);
  await viaWs.publishAsync("alerts/ws", new TextEncoder().encode("hi"), { qos: 1 });
  await show(sub, "sub", 1);
  await refused(url, 4);
  await refused(url, 5);
  try {
    await pub.publishAsync("a/+", "x");
  } catch (e) {
    console.log("wildcard:", e.message);
  }
  try {
    await pub.publishAsync("a", "x", { qos: 2 });
  } catch (e) {
    console.log("qos:", e.message);
  }
  try {
    await connectAsync("http://127.0.0.1:1");
  } catch (e) {
    console.log("url:", e.message);
  }
  await pub.endAsync();
  try {
    await pub.publishAsync("a", "x");
  } catch (e) {
    if (e instanceof MqttError) console.log("ended:", e.message);
  }
  await sub.endAsync();
  await viaWs.endAsync();
}
