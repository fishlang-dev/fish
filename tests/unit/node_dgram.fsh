// Unit tests for node:dgram's createSocket and Socket over UdpSocket.
import { Buffer } from "std:buffer";
import {
  createSocket,
  Socket,
  type AddressInfo,
  type Datagram,
  type RemoteInfo,
} from "../../src/std/modules/dgram.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { same } from "./support.fsh";

test("node:dgram is registered in std and requires the net capability", () => {
  assert(STD_MODULES["dgram"] !== undefined, "STD_MODULES entry");
  same(stdModule("node:dgram") ?? "", "dgram", "node: name");
  same(stdModule("std:dgram") ?? "", "dgram", "std: name");
  same(stdModule("dgram") ?? "", "dgram", "bare name");
  const needs = moduleNeeds("dgram", "*") ?? [];
  same(needs.join(","), "net", "dgram capability");
});

test("udp4 bind, address, send, and receive round-trip", async () => {
  try {
    const server = createSocket("udp4");
    const client = createSocket({ type: "udp4" });

    const listenCalled = shared({ n: new Atomic(0) });
    const lc = listenCalled.clone();
    await server.bind(0, "127.0.0.1", () => {
      lc.n.add(1);
    });
    await client.bind({ port: 0, address: "127.0.0.1" });

    same(`${listenCalled.n.load()}`, "1", "bind callback fired");

    const sAddr: AddressInfo = server.address();
    const cAddr: AddressInfo = client.address();
    same(sAddr.address, "127.0.0.1", "server address");
    same(sAddr.family, "IPv4", "server family");
    assert(sAddr.port > 0, "server bound ephemeral port");
    assert(cAddr.port > 0 && cAddr.port !== sAddr.port, "distinct client port");

    const cbInfo = shared({ bytes: new Atomic(-1), ok: new Atomic(0) });
    const cbRef = cbInfo.clone();
    const sent = await client.send(
      "hello udp",
      sAddr.port,
      "127.0.0.1",
      (err: Error | null, bytes: i64) => {
        if (err === null) cbRef.ok.store(1);
        cbRef.bytes.store(bytes);
      },
    );
    same(`${sent}`, "9", "send returns byte count");
    same(`${cbInfo.ok.load()}`, "1", "send callback error is null");
    same(`${cbInfo.bytes.load()}`, "9", "send callback bytes");

    const got: Datagram = await server.receive();
    same(new TextDecoder().decode(got.msg), "hello udp", "received text");
    same(got.rinfo.address, "127.0.0.1", "rinfo address");
    same(got.rinfo.family, "IPv4", "rinfo family");
    same(`${got.rinfo.port}`, `${cAddr.port}`, "rinfo port");
    same(`${got.rinfo.size}`, "9", "rinfo size");

    // Offset and length slice overload with Buffer payload
    const buf = Buffer.from("XXworldYY");
    const sliceSent = await server.send(
      buf,
      2,
      5,
      got.rinfo.port,
      got.rinfo.address,
    );
    same(`${sliceSent}`, "5", "sliced send byte count");
    const reply = await client.receive();
    same(new TextDecoder().decode(reply.msg), "world", "sliced payload");
    same(`${reply.rinfo.size}`, "5", "sliced rinfo size");
    same(`${reply.rinfo.port}`, `${sAddr.port}`, "reply from server port");

    server.close();
    client.close();
  } catch (e) {
    panic(`unexpected error: ${e.message}`);
  }
});

test("for await reads incoming datagrams until socket.close()", async () => {
  try {
    const server = createSocket("udp4");
    await server.bind(0, "127.0.0.1");
    const port = server.address().port;

    const client = createSocket("udp4");
    await client.bind(0, "127.0.0.1");

    const serverClose = server.clone();
    const clientSender = client.clone();
    const sender = spawn(async () => {
      try {
        await clientSender.send("one", port, "127.0.0.1");
        await clientSender.send("two", port, "127.0.0.1");
        await clientSender.send("three", port, "127.0.0.1");
      } catch (e) {
        panic(`sender failed: ${e.message}`);
      }
    });

    let received: string[] = [];
    for await (const { msg, rinfo } of server) {
      received.push(`${new TextDecoder().decode(msg)}:${rinfo.size}`);
      if (received.length === 3) serverClose.close();
    }
    await sender;

    same(received.join(","), "one:3,two:3,three:5", "for await datagrams");
    client.close();
  } catch (e) {
    panic(`unexpected error: ${e.message}`);
  }
});

test("createSocket callback and on/once('message') deliver datagrams", async () => {
  try {
    const seen = shared({ items: new Lock<string[]>([]) });
    const done = new Channel<boolean>(1);
    const s1 = seen.clone();
    const d1 = done.clone();

    const server = createSocket("udp4", move (msg: u8[], rinfo: RemoteInfo) => {
      const text = new TextDecoder().decode(msg);
      const count = s1.items.update((xs: Mut<string[]>): usize => {
        xs.push(`${text}@${rinfo.family}`);
        return xs.length;
      });
      if (count === 2) d1.close();
    });

    const onceCount = shared({ n: new Atomic(0) });
    const oc = onceCount.clone();
    server.once("message", move (_msg: u8[], _rinfo: RemoteInfo) => {
      oc.n.add(1);
    });

    await server.bind(0, "127.0.0.1");
    const port = server.address().port;

    const client = createSocket("udp4");
    await client.send("first", port, "127.0.0.1");
    await client.send("second", port, "127.0.0.1");
    await done.receive();

    let got = "";
    seen.items.update((xs: Mut<string[]>) => {
      got = xs.join(",");
    });
    same(got, "first@IPv4,second@IPv4", "message listener received both");
    same(`${onceCount.n.load()}`, "1", "once listener fired exactly once");

    server.close();
    client.close();
  } catch (e) {
    panic(`unexpected error: ${e.message}`);
  }
});

test("connect, remoteAddress, connected send, peer filtering, and disconnect", async () => {
  try {
    const a = createSocket("udp4");
    const b = createSocket("udp4");
    const stranger = createSocket("udp4");
    await a.bind(0, "127.0.0.1");
    await b.bind(0, "127.0.0.1");
    await stranger.bind(0, "127.0.0.1");

    const aPort = a.address().port;
    const bPort = b.address().port;

    const connectCb = shared({ n: new Atomic(0) });
    const cc = connectCb.clone();
    await a.connect(bPort, "127.0.0.1", () => {
      cc.n.add(1);
    });
    same(`${connectCb.n.load()}`, "1", "connect callback ran");

    const remote = a.remoteAddress();
    same(remote.address, "127.0.0.1", "remote address");
    same(remote.family, "IPv4", "remote family");
    same(`${remote.port}`, `${bPort}`, "remote port");

    // Connected send without port/address, and sliced connected send
    await a.send("ping");
    const d1 = await b.receive();
    same(new TextDecoder().decode(d1.msg), "ping", "connected send");

    await a.send("012345", 2, 3);
    const d2 = await b.receive();
    same(new TextDecoder().decode(d2.msg), "234", "connected sliced send");

    // Sending with explicit port while connected fails
    let explicitFailed = false;
    try {
      await a.send("bad", bPort, "127.0.0.1");
    } catch (_e) {
      explicitFailed = true;
    }
    assert(explicitFailed, "send with explicit port fails when connected");

    // Stranger datagram is filtered out while connected to b
    await stranger.send("intruder", aPort, "127.0.0.1");
    await b.send("from-b", aPort, "127.0.0.1");
    const onlyB = await a.receive();
    same(new TextDecoder().decode(onlyB.msg), "from-b", "filtered stranger");

    // Disconnect clears remoteAddress and restores unconnected send
    a.disconnect();
    let noRemote = false;
    try {
      const _r = a.remoteAddress();
    } catch (_e) {
      noRemote = true;
    }
    assert(noRemote, "remoteAddress fails after disconnect");

    await a.send("unconnected", stranger.address().port, "127.0.0.1");
    const sGot = await stranger.receive();
    same(
      new TextDecoder().decode(sGot.msg),
      "unconnected",
      "send after disconnect",
    );

    a.close();
    b.close();
    stranger.close();
  } catch (e) {
    panic(`unexpected error: ${e.message}`);
  }
});

test("setBroadcast, setTTL, and multicast options", async () => {
  try {
    const sock = createSocket("udp4");
    await sock.bind(0, "0.0.0.0");

    sock.setBroadcast(true);
    sock.setBroadcast(false);
    same(`${sock.setTTL(64)}`, "64", "setTTL valid");
    same(`${sock.setMulticastTTL(2)}`, "2", "setMulticastTTL valid");
    assert(sock.setMulticastLoopback(true), "setMulticastLoopback true");
    assert(!sock.setMulticastLoopback(false), "setMulticastLoopback false");

    for (const badTtl of [0, -1, 256]) {
      let threw = false;
      try {
        sock.setTTL(badTtl);
      } catch (_e) {
        threw = true;
      }
      assert(threw, `expected setTTL(${badTtl}) to throw`);
    }

    sock.close();
  } catch (e) {
    panic(`unexpected error: ${e.message}`);
  }
});

test("udp6 socket creation and IPv6 loopback exchange when available", async () => {
  try {
    const server = createSocket("udp6");
    const client = createSocket({ type: "udp6" });
    let bound = false;
    try {
      await server.bind(0, "::1");
      await client.bind(0, "::1");
      bound = true;
    } catch (_e) {
      // Host has no IPv6 loopback; socket creation and type check still succeeded.
    }

    if (bound) {
      const sAddr = server.address();
      same(sAddr.address, "::1", "udp6 address");
      same(sAddr.family, "IPv6", "udp6 family");
      assert(sAddr.port > 0, "udp6 ephemeral port");

      await client.send("hello v6", sAddr.port, "::1");
      const got = await server.receive();
      same(new TextDecoder().decode(got.msg), "hello v6", "udp6 message");
      same(got.rinfo.family, "IPv6", "udp6 rinfo family");
      same(got.rinfo.address, "::1", "udp6 rinfo address");
    }

    server.close();
    client.close();
  } catch (e) {
    panic(`unexpected error: ${e.message}`);
  }
});

test("close callback and error handling for closed sockets and invalid offset/length", async () => {
  try {
    const sock = createSocket("udp4");

    // address() before bind throws
    let addrBeforeBind = false;
    try {
      const _a = sock.address();
    } catch (_e) {
      addrBeforeBind = true;
    }
    assert(addrBeforeBind, "address() before bind throws");

    // unconnected send(msg) without port throws
    let unconnectedSend = false;
    try {
      await sock.send("nope");
    } catch (_e) {
      unconnectedSend = true;
    }
    assert(unconnectedSend, "unconnected send without port throws");

    // bind() twice throws (after auto-bind from previous send attempt)
    let doubleBind = false;
    try {
      await sock.bind(0, "127.0.0.1");
    } catch (_e) {
      doubleBind = true;
    }
    assert(doubleBind, "bind() after auto-bind throws");

    // Invalid offset and length throw RangeError (including values that would overflow offset + length)
    const targetPort = sock.address().port;
    const badRanges: [i64, i64][] = [
      [-1, 1],
      [6, 0],
      [0, -1],
      [2, 4],
      [5, 1],
      [1, 9223372036854775807],
      [5, 9223372036854775807],
      [9223372036854775807, 1],
    ];
    for (const pair of badRanges) {
      let threwRange = false;
      try {
        await sock.send("hello", pair[0], pair[1], targetPort, "127.0.0.1");
      } catch (e) {
        threwRange = e instanceof RangeError;
      }
      assert(
        threwRange,
        `expected RangeError for offset=${pair[0]}, length=${pair[1]}`,
      );
    }

    // close() invokes callback once and is idempotent
    const closedCount = shared({ n: new Atomic(0) });
    const cc1 = closedCount.clone();
    const cc2 = closedCount.clone();
    sock.close(() => {
      cc1.n.add(1);
    });
    sock.close(() => {
      cc2.n.add(1);
    });
    same(`${closedCount.n.load()}`, "1", "close callback called once");

    // send() after close throws IoError
    let sendAfterClose = false;
    try {
      await sock.send("after", targetPort, "127.0.0.1");
    } catch (e) {
      sendAfterClose = e instanceof IoError;
    }
    assert(sendAfterClose, "send after close throws IoError");

    // receive() after close throws IoError
    let recvAfterClose = false;
    try {
      const _r = await sock.receive();
    } catch (e) {
      recvAfterClose = e instanceof IoError;
    }
    assert(recvAfterClose, "receive after close throws IoError");

    // once("message") stops the pump after firing so subsequent datagrams go to receive()
    const onceSock = createSocket("udp4");
    const firstDone = new Channel<string>(1);
    const fd = firstDone.clone();
    onceSock.once("message", move (msg: u8[], _rinfo: RemoteInfo) => {
      const _ = fd.trySend(new TextDecoder().decode(msg));
    });
    await onceSock.bind(0, "127.0.0.1");
    const oncePort = onceSock.address().port;
    const peer = createSocket("udp4");
    await peer.send("first-once", oncePort, "127.0.0.1");
    const gotFirst = await firstDone.receive();
    same(gotFirst ?? "", "first-once", "once listener received first datagram");
    await peer.send("second-recv", oncePort, "127.0.0.1");
    const gotSecond = await onceSock.receive();
    same(
      new TextDecoder().decode(gotSecond.msg),
      "second-recv",
      "receive() works after once() pump exits",
    );
    onceSock.close();
    peer.close();

    // Aborting external signal closes socket and drops underlying UdpSocket
    const ac = new AbortController();
    const sigSock = createSocket({ type: "udp4", signal: ac.signal });
    await sigSock.bind(0, "127.0.0.1");
    ac.abort();
    let abortedSend = false;
    try {
      await sigSock.send("nope", oncePort, "127.0.0.1");
    } catch (e) {
      abortedSend = e instanceof IoError;
    }
    assert(abortedSend, "send fails after external signal abort");
  } catch (e) {
    panic(`unexpected error: ${e.message}`);
  }
});
