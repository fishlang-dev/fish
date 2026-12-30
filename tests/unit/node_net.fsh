// Unit tests for node:net's BlockList, Socket, Server, createServer, connect, and createConnection.
import {
  AddrParseError,
  BlockList,
  connect,
  createConnection,
  createServer,
  Server,
  Socket,
} from "../../src/std/modules/net.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { same } from "./support.fsh";

test("node:net is registered in std and capabilities distinguish pure vs net exports", () => {
  assert(STD_MODULES["net"] !== undefined, "STD_MODULES entry");
  same(stdModule("node:net") ?? "", "net", "node: name");
  same(stdModule("std:net") ?? "", "net", "std: name");
  same(stdModule("net") ?? "", "net", "bare name");

  for (const pure of [
    "BlockList",
    "CidrRange",
    "IpAddr",
    "SocketAddr",
    "AddrParseError",
    "isIP",
    "isIPv4",
    "isIPv6",
  ]) {
    const needs = moduleNeeds("net", pure);
    assert(needs !== undefined, `net.${pure} has capabilities entry`);
    same(needs!.join(" "), "", `net.${pure} is pure`);
  }

  for (const networked of [
    "createServer",
    "Server",
    "connect",
    "createConnection",
    "Socket",
    "listen",
    "TcpServer",
  ]) {
    const needs = moduleNeeds("net", networked);
    assert(needs !== undefined, `net.${networked} has capabilities entry`);
    same(needs!.join(" "), "net", `net.${networked} requires net`);
  }
});

test("BlockList IPv4 and IPv6 addresses, ranges, subnets, cross-family mapping, and rules", () => {
  try {
    const bl = new BlockList();
    same(`${bl.rules.length}`, "0", "starts empty");

    bl.addAddress("123.123.123.123");
    bl.addRange("10.0.0.1", "10.0.0.10");
    bl.addSubnet("192.168.0.5", 24);
    bl.addAddress("2001:db8::1", "ipv6");
    bl.addRange("2001:db8:1::1", "2001:db8:1::ff", "ipv6");
    bl.addSubnet("fd00:1234::99", 32, "ipv6");
    bl.addSubnet("::ffff:172.16.0.0", 112, "ipv6");

    // IPv4 checks
    assert(bl.check("123.123.123.123"), "exact ipv4 address");
    assert(!bl.check("123.123.123.124"), "non-matching ipv4 address");
    assert(bl.check("10.0.0.1"), "ipv4 range start");
    assert(bl.check("10.0.0.5"), "ipv4 range middle");
    assert(bl.check("10.0.0.10"), "ipv4 range end");
    assert(!bl.check("10.0.0.0"), "before ipv4 range");
    assert(!bl.check("10.0.0.11"), "after ipv4 range");
    assert(bl.check("192.168.0.0"), "ipv4 subnet network");
    assert(bl.check("192.168.0.255"), "ipv4 subnet broadcast");
    assert(!bl.check("192.168.1.1"), "outside ipv4 subnet");

    // IPv6 checks
    assert(bl.check("2001:db8::1", "ipv6"), "exact ipv6 address");
    assert(!bl.check("2001:db8::2", "ipv6"), "non-matching ipv6 address");
    assert(bl.check("2001:db8:1::1", "ipv6"), "ipv6 range start");
    assert(bl.check("2001:db8:1::7f", "ipv6"), "ipv6 range middle");
    assert(bl.check("2001:db8:1::ff", "ipv6"), "ipv6 range end");
    assert(!bl.check("2001:db8:1::100", "ipv6"), "after ipv6 range");
    assert(bl.check("fd00:1234:abcd::1", "ipv6"), "inside ipv6 subnet");
    assert(!bl.check("fd00:1235::1", "ipv6"), "outside ipv6 subnet");

    // IPv4-mapped IPv6 matches IPv4 rules and IPv4 matches IPv4-mapped IPv6 rules
    assert(bl.check("::ffff:123.123.123.123", "ipv6"), "mapped ipv6 matches ipv4 address");
    assert(bl.check("::ffff:10.0.0.3", "ipv6"), "mapped ipv6 matches ipv4 range");
    assert(bl.check("::ffff:192.168.0.42", "ipv6"), "mapped ipv6 matches ipv4 subnet");
    assert(bl.check("172.16.0.99", "ipv4"), "ipv4 matches mapped ipv6 subnet");
    assert(bl.check("172.16.1.1", "ipv4"), "ipv4 inside /112 (/16) mapped ipv6 subnet");
    assert(!bl.check("172.17.0.1", "ipv4"), "ipv4 outside mapped ipv6 subnet");

    // Rules list formatting and order
    same(
      bl.rules.join("\n"),
      [
        "Address: IPv4 123.123.123.123",
        "Range: IPv4 10.0.0.1-10.0.0.10",
        "Subnet: IPv4 192.168.0.0/24",
        "Address: IPv6 2001:db8::1",
        "Range: IPv6 2001:db8:1::1-2001:db8:1::ff",
        "Subnet: IPv6 fd00:1234::/32",
        "Subnet: IPv6 ::ffff:172.16.0.0/112",
      ].join("\n"),
      "formatted rules",
    );
  } catch (e) {
    panic(`unexpected BlockList error: ${e.message}`);
  }
});

test("BlockList rejects invalid addresses, types, prefixes, and inverted ranges", () => {
  const bl = new BlockList();
  let failures: i64 = 0;

  try {
    bl.addAddress("not-an-ip");
  } catch (e) {
    if (e instanceof AddrParseError) failures++;
  }
  try {
    bl.addAddress("::1", "ipv4");
  } catch (e) {
    if (e instanceof AddrParseError) failures++;
  }
  try {
    bl.addAddress("127.0.0.1", "ipv6");
  } catch (e) {
    if (e instanceof AddrParseError) failures++;
  }
  try {
    bl.addAddress("127.0.0.1", "ipv5");
  } catch (e) {
    if (e instanceof AddrParseError) failures++;
  }
  try {
    bl.addRange("10.0.0.10", "10.0.0.1");
  } catch (e) {
    if (e instanceof AddrParseError) failures++;
  }
  try {
    bl.addSubnet("10.0.0.0", 33);
  } catch (e) {
    if (e instanceof AddrParseError) failures++;
  }
  try {
    bl.addSubnet("2001:db8::", 129, "ipv6");
  } catch (e) {
    if (e instanceof AddrParseError) failures++;
  }
  try {
    bl.check("::1", "ipv4");
  } catch (e) {
    if (e instanceof AddrParseError) failures++;
  }

  same(`${failures}`, "8", "all 8 invalid calls threw AddrParseError");
  same(`${bl.rules.length}`, "0", "failed calls add no rules");
});

test("createServer, connect, createConnection, and Socket echo over loopback", async () => {
  try {
    const server: Server = createServer(async (socket: Socket) => {
      for await (const chunk of socket) {
        try {
          await socket.write(chunk);
        } catch (_e) {
          return;
        }
      }
      try {
        await socket.end();
      } catch (_e) {}
    });

    assert(!server.listening, "not listening before listen()");
    assert(server.address() === null, "address() is null before listen()");

    const listenFired = shared({ n: new Atomic(0) });
    const lf = listenFired.clone();
    await server.listen(0, "127.0.0.1", () => {
      lf.n.add(1);
    });
    assert(server.listening, "listening after listen()");
    same(`${listenFired.n.load()}`, "1", "listen callback invoked");

    const addr = server.address();
    assert(addr !== null, "address() non-null while listening");
    same(addr!.address, "127.0.0.1", "bound address");
    same(addr!.family, "IPv4", "bound family");
    assert(addr!.port > 0, "ephemeral port assigned");

    // 1. connect(port, host, cb) + write + end + for await echo
    const connectFired = shared({ n: new Atomic(0) });
    const cf = connectFired.clone();
    const client = await connect(addr!.port, "127.0.0.1", () => {
      cf.n.add(1);
    });
    same(`${connectFired.n.load()}`, "1", "connect callback invoked");
    same(client.remoteAddress, "127.0.0.1", "remoteAddress");
    same(`${client.remotePort}`, `${addr!.port}`, "remotePort");
    same(client.localAddress, "127.0.0.1", "localAddress");
    assert(client.localPort > 0, "localPort assigned");
    same(client.address().family, "IPv4", "socket address family");
    client.setNoDelay(true);
    client.setKeepAlive(true, 1000);
    client.setTimeout(5000);

    assert(await client.write("hello "), "write string");
    assert(await client.write(new TextEncoder().encode("world")), "write bytes");
    await client.end();

    let echoed: u8[] = [];
    for await (const chunk of client) {
      for (const b of chunk) echoed.push(b);
    }
    same(new TextDecoder().decode(echoed), "hello world", "echoed via for await");

    // 2. createConnection(options, cb) + end(data) + read()
    const conn2Fired = shared({ n: new Atomic(0) });
    const c2f = conn2Fired.clone();
    const client2 = await createConnection(
      { port: addr!.port, host: "127.0.0.1", noDelay: true, timeout: 5000 },
      () => {
        c2f.n.add(1);
      },
    );
    same(`${conn2Fired.n.load()}`, "1", "createConnection callback invoked");
    await client2.end("ping");
    let got2: u8[] = [];
    while (true) {
      const part = await client2.read(16);
      if (part.length === 0) break;
      for (const b of part) got2.push(b);
    }
    same(new TextDecoder().decode(got2), "ping", "echoed via createConnection + read()");

    // 3. destroy() semantics
    client2.destroy();
    assert(client2.destroyed, "destroyed is true after destroy()");
    assert(!(await client2.write("nope")), "write after destroy returns false");
    same(`${(await client2.read(16)).length}`, "0", "read after destroy returns empty");

    const closeFired = shared({ n: new Atomic(0) });
    const clf = closeFired.clone();
    await server.close(() => {
      clf.n.add(1);
    });
    same(`${closeFired.n.load()}`, "1", "close callback invoked");
    assert(!server.listening, "not listening after close()");
    assert(server.address() === null, "address() is null after close()");
  } catch (e) {
    panic(`unexpected loopback server error: ${e.message}`);
  }
});

test("Server without listener supports async iteration with for await", async () => {
  try {
    const server = createServer();
    await server.listen({ port: 0, host: "127.0.0.1" });
    const addr = server.address();
    assert(addr !== null, "server bound");

    const handled = shared({ n: new Atomic(0) });
    const h = handled.clone();
    const incoming = server[Symbol.asyncIterator]();
    const loop = spawn(async () => {
      for await (const sock of incoming) {
        h.n.add(1);
        try {
          const req = await sock.read(64);
          await sock.end("ack:" + new TextDecoder().decode(req));
        } catch (_e) {}
      }
    });

    const client = await connect(addr!.port, "127.0.0.1");
    await client.end("hi");
    let reply: u8[] = [];
    for await (const chunk of client) {
      for (const b of chunk) reply.push(b);
    }
    same(new TextDecoder().decode(reply), "ack:hi", "async-iterated server replied");

    await server.close();
    await loop.join();
    same(`${handled.n.load()}`, "1", "handled one connection");
  } catch (e) {
    panic(`unexpected async-iterator server error: ${e.message}`);
  }
});

test("BlockList IPv6 wide subnets and mixed ranges match IPv4 and IPv4-mapped IPv6", () => {
  try {
    const wideSubnet = new BlockList();
    wideSubnet.addSubnet("::", 0, "ipv6");
    assert(wideSubnet.check("::1", "ipv6"), "::/0 matches native ipv6");
    assert(wideSubnet.check("::ffff:127.0.0.1", "ipv6"), "::/0 matches mapped ipv6");
    assert(wideSubnet.check("127.0.0.1", "ipv4"), "::/0 matches ipv4");

    const halfSubnet = new BlockList();
    halfSubnet.addSubnet("::", 64, "ipv6");
    assert(halfSubnet.check("::ffff:127.0.0.1", "ipv6"), "::/64 matches mapped ipv6");
    assert(halfSubnet.check("127.0.0.1", "ipv4"), "::/64 matches ipv4");
    assert(!halfSubnet.check("2001:db8::1", "ipv6"), "::/64 excludes 2001:db8::1");

    const fullRange = new BlockList();
    fullRange.addRange("::", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", "ipv6");
    assert(fullRange.check("::ffff:127.0.0.1", "ipv6"), "full ipv6 range matches mapped ipv6");
    assert(fullRange.check("127.0.0.1", "ipv4"), "full ipv6 range matches ipv4");

    const mixedRange = new BlockList();
    mixedRange.addRange("::1", "::ffff:10.0.0.10", "ipv6");
    assert(mixedRange.check("::1", "ipv6"), "mixed range start");
    assert(mixedRange.check("::ffff:10.0.0.10", "ipv6"), "mixed range end");
    assert(mixedRange.check("10.0.0.5", "ipv4"), "mixed range matches ipv4 inside");
    assert(!mixedRange.check("10.0.0.11", "ipv4"), "mixed range excludes ipv4 past end");
    assert(!mixedRange.check("::", "ipv6"), "mixed range excludes :: before start");

    const v4All = new BlockList();
    v4All.addSubnet("0.0.0.0", 0, "ipv4");
    assert(v4All.check("127.0.0.1", "ipv4"), "0.0.0.0/0 matches ipv4");
    assert(v4All.check("::ffff:127.0.0.1", "ipv6"), "0.0.0.0/0 matches mapped ipv6");
    assert(!v4All.check("2001:db8::1", "ipv6"), "0.0.0.0/0 excludes native ipv6");
  } catch (e) {
    panic(`unexpected BlockList regression error: ${e.message}`);
  }
});

test("Server.close drains unconsumed buffered connections and rejects double listen", async () => {
  try {
    const server = createServer();
    await server.listen(0, "127.0.0.1");
    const addr = server.address();
    assert(addr !== null, "server bound");

    // Second listen while already listening throws IoError
    let doubleThrew = false;
    try {
      await server.listen(0, "127.0.0.1");
    } catch (e) {
      if (e instanceof IoError) doubleThrew = true;
    }
    assert(doubleThrew, "double listen throws IoError");

    // Open 66 unconsumed connections (filling the 64-slot incoming channel and blocking the
    // accept loop in incoming.send), then close() must unblock cleanly without panicking and
    // close every buffered socket so clients observe EOF.
    let clients: Socket[] = [];
    for (let i: i64 = 0; i < 66; i++) {
      clients.push(await connect(addr!.port, "127.0.0.1"));
    }
    await sleep(50);
    await server.close();
    assert(!server.listening, "not listening after close");

    for (const c of clients) {
      let closed = false;
      try {
        const got = await c.read(16);
        closed = got.length === 0;
      } catch (e) {
        if (e instanceof IoError) closed = true;
      }
      assert(closed, "buffered connection closed on server.close()");
    }

    // External AbortSignal clears listening state when triggered
    const ac = new AbortController();
    const s2 = createServer();
    await s2.listen({ port: 0, host: "127.0.0.1", signal: ac.signal });
    assert(s2.listening, "s2 listening");
    ac.abort();
    await sleep(30);
    assert(!s2.listening, "s2 not listening after signal abort");
    assert(s2.address() === null, "s2 address null after signal abort");
    await s2.close();
  } catch (e) {
    panic(`unexpected Server.close regression error: ${e.message}`);
  }
});
