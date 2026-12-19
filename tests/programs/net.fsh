// case: net_listen
// expect: listening true
// expect: hi
// expect: second refused 0
// expect: a closed 0
// expect: finished
// listen runs a handler per connection, closes connections past maxConnections at once, and once
// stopped closes those still open after the grace period and settles finished.
import { listen, ListenInfo } from "std:net";
async function echo(conn: TcpStream): Promise<void> throws IoError {
  while (true) {
    const got = await conn.read(1024);
    if (got.length === 0) return;
    await conn.write(got);
  }
}
async function main(): Promise<void> throws IoError {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  const server = await listen({ port: 0, hostname: "127.0.0.1", maxConnections: 1, gracePeriod: 100, onListen: (info: ListenInfo) => { seen.port.store(info.port); } }, async (conn: TcpStream) => {
    try {
      await echo(conn);
    } catch (e) {}
  });
  console.log("listening", found.port.load() === server.port);
  const a = await TcpStream.connect("127.0.0.1", server.port);
  await a.write(new TextEncoder().encode("hi"));
  const back = await a.read(10);
  console.log(new TextDecoder().decode(back));
  const b = await TcpStream.connect("127.0.0.1", server.port);
  const none = await b.read(10);
  console.log("second refused", none.length);
  server.stop();
  await server.finished;
  const after = await a.read(10);
  console.log("a closed", after.length);
  console.log("finished");
}
// case: net_listen_signal
// expect: served 2
// expect: stopped
// A server given a signal stops when it aborts, after the connections in flight finish.
import { listen } from "std:net";
async function main(): Promise<void> throws IoError {
  const stop = new AbortController();
  const count = shared({ n: new Atomic(0) });
  const seen = count.clone();
  const server = await listen({ port: 0, hostname: "127.0.0.1", signal: stop.signal }, async (conn: TcpStream) => {
    seen.n.add(1);
    try {
      await conn.write(new TextEncoder().encode("bye"));
    } catch (e) {}
    conn.shutdown("both");
  });
  for (let i = 0; i < 2; i++) {
    const c = await TcpStream.connect("127.0.0.1", server.port);
    const got = await c.read(10);
    if (got.length !== 3) console.log("short read", got.length);
  }
  console.log("served", count.n.load());
  stop.abort();
  await server.finished;
  console.log("stopped");
}
// case: net_listen_options
// expect: listen's maxConnections must be positive, and its idleTimeout and gracePeriod 0 or more
// Options out of range are refused before anything listens.
import { listen } from "std:net";
async function main(): Promise<void> {
  try {
    await listen({ port: 0, maxConnections: 0 }, async (conn: TcpStream) => {});
  } catch (e) {
    console.log(e.message);
  }
}
// case: net_ip_addresses
// expect: 127.0.0.1 -> 127.0.0.1 4 true false
// expect: 10.1.2.3 -> 10.1.2.3 4 false true
// expect: 192.168.0.1 -> 192.168.0.1 4 false true
// expect: 172.20.0.1 -> 172.20.0.1 4 false true
// expect: 8.8.8.8 -> 8.8.8.8 4 false false
// expect: ::1 -> ::1 6 true false
// expect: 2001:DB8:0:0:1:0:0:1 -> 2001:db8::1:0:0:1 6 false false
// expect: 2001:db8::0:1 -> 2001:db8::1 6 false false
// expect: ::ffff:1.2.3.4 -> ::ffff:1.2.3.4 6 false false
// expect: fe80::1 -> fe80::1 6 false false
// expect: :: -> :: 6 false false
// expect: '1.2.3' isn't an IP address
// expect: '01.2.3.4' isn't an IP address
// expect: '1::2::3' isn't an IP address
// expect: fd12::1 -> fd12::1 6 false true
// expect: 4 6 0 false true
// expect: [::1]:8080 8080 ::1
// expect: 1.2.3.4:80
// expect: '::1:80' isn't a socket address: '::1' isn't an IPv4 address; write an IPv6 one in brackets
// expect: 10.0.0.0/8 true false true
// expect: true false
// expect: '10.0.0.1/8' isn't a CIDR range: bits past its /8 are set
// expect: true [ 1, 2, 3, 4 ]
// IpAddr parses IPv4 and IPv6 as Node's isIP reads them and prints IPv6 as RFC 5952 writes it;
// SocketAddr takes IPv6 in brackets; CidrRange refuses host bits and matches IPv4-mapped addresses.
import { IpAddr, SocketAddr, CidrRange, isIP, isIPv4, isIPv6, AddrParseError } from "std:net";
function show(text: string) {
  try {
    const ip = IpAddr.parse(text);
    console.log(text, "->", ip.toString(), ip.version, ip.isLoopback(), ip.isPrivate());
  } catch (e) {
    console.log(e.message);
  }
}
function main(): void throws AddrParseError {
  for (const t of ["127.0.0.1", "10.1.2.3", "192.168.0.1", "172.20.0.1", "8.8.8.8", "::1", "2001:DB8:0:0:1:0:0:1", "2001:db8::0:1", "::ffff:1.2.3.4", "fe80::1", "::", "1.2.3", "01.2.3.4", "1::2::3", "fd12::1"]) show(t);
  console.log(isIP("1.2.3.4"), isIP("fe80::1%eth0"), isIP("x"), isIPv4("::1"), isIPv6("::1"));
  try {
    const s = SocketAddr.parse("[::1]:8080");
    console.log(s.toString(), s.port, s.ip.toString());
    console.log(SocketAddr.parse("1.2.3.4:80").toString());
    SocketAddr.parse("::1:80");
  } catch (e) {
    console.log(e.message);
  }
  try {
    const r = CidrRange.parse("10.0.0.0/8");
    console.log(r.toString(), r.contains(IpAddr.parse("10.9.9.9")), r.contains(IpAddr.parse("11.0.0.1")), r.contains(IpAddr.parse("::ffff:10.1.1.1")));
    const s = CidrRange.parse("2001:db8::/32");
    console.log(s.contains(IpAddr.parse("2001:db8:ffff::1")), s.contains(IpAddr.parse("2001:db9::1")));
    CidrRange.parse("10.0.0.1/8");
  } catch (e) {
    console.log(e.message);
  }
  console.log(IpAddr.parse("1.2.3.4").equals(IpAddr.parse("1.2.3.4")), IpAddr.parse("1.2.3.4").octets());
}
// case: net_node_isip
// expect: 4 6 0
// node:net gives Node's isIP, isIPv4 and isIPv6.
import { isIP } from "node:net";
function main() {
  console.log(isIP("192.0.2.1"), isIP("2001:db8::1"), isIP("192.0.2.256"));
}
