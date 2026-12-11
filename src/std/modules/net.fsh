import { shutdown } from "std:process";

// A raw TCP server: listen accepts connections and runs the handler on each in a task of its own,
// tracked as serve tracks its connections. It stops at the first SIGINT or SIGTERM, or at its own
// signal or stop(): nothing new is accepted, connections still open get gracePeriod to finish, and
// then are shut down.

// port 0 picks a free one, which onListen and the server's port then give. maxConnections caps
// the connections open at once, past which a new one is closed at once, 1024 by default;
// idleTimeout fails a read that waits that long, in milliseconds, 0 for none, the default;
// gracePeriod is how long open connections get once the server stops, 10000 by default.
export type ListenOptions = {
  port?: i64;
  hostname?: string;
  signal?: AbortSignal;
  onListen?: (info: ListenInfo) => void;
  maxConnections?: i64;
  idleTimeout?: i64;
  gracePeriod?: i64;
};
export type ListenInfo = { hostname: string; port: i64 };

// A running TCP server, as listen gives it once it listens. Dropping it leaves it running.
export class TcpServer {
  readonly port: i64;
  #stopper: AbortController;
  #ended: Channel<boolean>;

  constructor(port: i64, stopper: AbortController, ended: Channel<boolean>) {
    this.port = port;
    this.#stopper = stopper;
    this.#ended = ended;
  }

  // Stops accepting, as a shutdown signal would; finished settles once the last connection ends.
  stop(): void {
    this.#stopper.abort();
  }

  // Settles once the server has stopped and its last connection has ended.
  get finished(): Promise<void> {
    return __netFinished(this.#ended.clone());
  }
}

async function __netFinished(ended: Channel<boolean>): Promise<void> {
  await ended.receive();
}

type __netLive = {
  count: Atomic<i64>;
  open: Lock<__netOpen[]>;
  ids: Atomic<i64>;
};
type __netOpen = { id: i64; conn: TcpStream };

export async function listen(
  options: ListenOptions,
  handler: (conn: TcpStream) => Promise<void>,
): Promise<TcpServer> throws IoError {
  const most = options.maxConnections ?? 1024;
  const idle = options.idleTimeout ?? 0;
  const grace = options.gracePeriod ?? 10000;
  if (most <= 0 || idle < 0 || grace < 0)
    throw new IoError(
      "listen's maxConnections must be positive, and its idleTimeout and gracePeriod 0 or more",
    );
  const hostname = options.hostname ?? "0.0.0.0";
  const made = await TcpListener.bind(hostname, options.port ?? 0);
  const bound = made.port;
  const told = options.onListen;
  if (told !== null) told({ hostname: hostname.clone(), port: bound });
  const stopper = new AbortController();
  const stop = AbortSignal.any([options.signal ?? shutdown(), stopper.signal]);
  const ended = new Channel<boolean>(1);
  const boxed: (conn: TcpStream) => Promise<void> = handler;
  spawn(__netAccept(made, boxed, stop, most, idle, grace, ended.clone()));
  return new TcpServer(bound, stopper, ended);
}

// The accept loop until the stop signal, then the drain: ended closes once every connection has.
async function __netAccept(
  listener: TcpListener,
  handler: (conn: TcpStream) => Promise<void>,
  stop: AbortSignal,
  most: i64,
  idle: i64,
  grace: i64,
  ended: Channel<boolean>,
): Promise<void> {
  const live = shared<__netLive>({
    count: new Atomic(0),
    open: new Lock<__netOpen[]>([]),
    ids: new Atomic(0),
  });
  {
    const open = listener;
    while (true) {
      try {
        const conn = await open.accept(stop.clone());
        if (live.count.load() >= most) {
          conn.shutdown("both");
          continue;
        }
        if (idle > 0) conn.setReadTimeout(idle);
        live.count.add(1);
        const id = live.ids.add(1);
        const kept = conn.clone();
        live.open.update((o) => {
          o.push({ id: id, conn: kept.clone() });
        });
        spawn(__netTracked(conn, handler.clone(), live.clone(), id));
      } catch (e) {
        if (e instanceof AbortError) break;
        await sleep(50);
      }
    }
  }
  const deadline = Date.now() + grace;
  while (live.count.load() > 0 && Date.now() < deadline) await sleep(10);
  live.open.update((o) => {
    for (const c of o) c.conn.shutdown("both");
  });
  while (live.count.load() > 0) await sleep(10);
  ended.close();
}

// One connection's handler, in a task of its own so a panic ends only it.
async function __netTracked(
  conn: TcpStream,
  handler: (conn: TcpStream) => Promise<void>,
  live: shared<__netLive>,
  id: i64,
): Promise<void> {
  try {
    await spawn(__netCall(handler, conn)).join();
  } catch (e) {}
  live.open.update((o) => {
    for (let i = (o.length as i64) - 1; i >= 0; i--)
      if (o[i as usize].id === id) o.splice(i, 1);
  });
  live.count.sub(1);
}

async function __netCall(
  handler: (conn: TcpStream) => Promise<void>,
  conn: TcpStream,
): Promise<void> {
  await handler(conn);
}

// IP addresses and socket addresses as Rust's std::net has them, Node's isIP, isIPv4 and isIPv6,
// and CIDR ranges.

// Text that isn't an address, a socket address or a CIDR range of the kind asked for.
export class AddrParseError {
  name: string = "AddrParseError";
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

// An IPv4 or IPv6 address, parsed from text the way Node's net.isIP reads it: IPv4 in four plain
// decimal parts, IPv6 with '::' and a trailing IPv4 part allowed. IPv4 and IPv6 addresses are
// never equal, an IPv4-mapped IPv6 one included; toIPv4Mapped and toCanonical cross over.
export class IpAddr {
  // 4 or 6.
  readonly version: i64;
  // The address's 16-bit pieces, two for IPv4 and eight for IPv6.
  #pieces: i64[];

  constructor(version: i64, pieces: i64[]) {
    this.version = version;
    this.#pieces = pieces;
  }

  static parse(text: string): IpAddr throws AddrParseError {
    const v4 = __netV4(text);
    if (v4 !== null) return new IpAddr(4, v4);
    const v6 = __netV6(text);
    if (v6 !== null) return new IpAddr(6, v6);
    throw new AddrParseError("'" + text + "' isn't an IP address");
  }

  // The address's bytes, 4 or 16 of them, most significant first.
  octets(): u8[] {
    let out: u8[] = [];
    for (const p of this.#pieces) {
      out.push((p >> 8) as u8);
      out.push((p & 255) as u8);
    }
    return out;
  }

  isIPv4(): boolean {
    return this.version === 4;
  }
  isIPv6(): boolean {
    return this.version === 6;
  }

  // 127.0.0.0/8 or ::1.
  isLoopback(): boolean {
    if (this.version === 4) return this.#pieces[0] >> 8 === 127;
    return __netZeros(this.#pieces, 0, 7) && this.#pieces[7] === 1;
  }

  // 0.0.0.0 or ::.
  isUnspecified(): boolean {
    return __netZeros(this.#pieces, 0, this.#pieces.length as i64);
  }

  // 10.0.0.0/8, 172.16.0.0/12 and 192.168.0.0/16, or IPv6's unique local fc00::/7.
  isPrivate(): boolean {
    const a = this.#pieces[0];
    if (this.version === 6) return (a & 65024) === 64512;
    const top = a >> 8;
    return top === 10 || (top === 172 && (a & 255 & 240) === 16) || a === 49320;
  }

  // An IPv4 address as ::ffff:a.b.c.d; an IPv6 one as it is.
  toIPv4Mapped(): IpAddr {
    if (this.version === 6) return new IpAddr(6, this.#pieces.clone());
    return new IpAddr(6, [
      0,
      0,
      0,
      0,
      0,
      65535,
      this.#pieces[0],
      this.#pieces[1],
    ]);
  }

  // An IPv4-mapped IPv6 address as the IPv4 one it maps; any other as it is, as Rust's
  // to_canonical gives it.
  toCanonical(): IpAddr {
    if (
      this.version === 6 &&
      __netZeros(this.#pieces, 0, 5) &&
      this.#pieces[5] === 65535
    )
      return new IpAddr(4, [this.#pieces[6], this.#pieces[7]]);
    return new IpAddr(this.version, this.#pieces.clone());
  }

  equals(other: Ref<IpAddr>): boolean {
    return (
      this.version === other.version && this.toString() === other.toString()
    );
  }

  // IPv4 in dotted decimal, IPv6 as RFC 5952 writes it: lowercase, no leading zeros, the longest
  // run of two or more zero pieces as '::', and an IPv4-mapped address's last 32 bits dotted.
  toString(): string {
    const p = this.#pieces.clone();
    if (this.version === 4)
      return (
        String(p[0] >> 8) +
        "." +
        String(p[0] & 255) +
        "." +
        String(p[1] >> 8) +
        "." +
        String(p[1] & 255)
      );
    if (__netZeros(p, 0, 5) && p[5] === 65535)
      return (
        "::ffff:" +
        String(p[6] >> 8) +
        "." +
        String(p[6] & 255) +
        "." +
        String(p[7] >> 8) +
        "." +
        String(p[7] & 255)
      );
    let best: i64 = -1;
    let bestLength: i64 = 1;
    let i: i64 = 0;
    while (i < 8) {
      if (p[i as usize] !== 0) {
        i++;
        continue;
      }
      let j = i;
      while (j < 8 && p[j as usize] === 0) j++;
      if (j - i > bestLength) {
        best = i;
        bestLength = j - i;
      }
      i = j;
    }
    let out = "";
    i = 0;
    while (i < 8) {
      if (i === best) {
        out = out + "::";
        i += bestLength;
        continue;
      }
      if (out.length > 0 && !out.endsWith(":")) out = out + ":";
      out = out + p[i as usize].toString(16);
      i++;
    }
    return out;
  }

  // The 16-bit pieces, as the address's IPv6 form has them, for CidrRange.
  __netPieces(): i64[] {
    return this.toIPv4Mapped().#pieces.clone();
  }
}

// An IP address and a port, written 'a.b.c.d:port' or '[v6]:port'.
export class SocketAddr {
  readonly ip: IpAddr;
  readonly port: i64;

  constructor(ip: IpAddr, port: i64) {
    assert(
      port >= 0 && port <= 65535,
      "a port is 0 to 65535, not " + String(port),
    );
    this.ip = ip;
    this.port = port;
  }

  static parse(text: string): SocketAddr throws AddrParseError {
    const colon = text.lastIndexOf(":");
    if (colon < 0)
      throw new AddrParseError(
        "'" + text + "' isn't a socket address: it has no port",
      );
    let host = text.slice(0, colon);
    const v6 = host.startsWith("[") && host.endsWith("]");
    if (v6) host = host.slice(1, (host.length as i64) - 1);
    const port = __netDecimal(text.slice(colon + 1), 5);
    if (port < 0 || port > 65535)
      throw new AddrParseError(
        "'" + text + "' isn't a socket address: its port isn't 0 to 65535",
      );
    const ip = v6 ? __netV6(host) : __netV4(host);
    if (ip === null)
      throw new AddrParseError(
        "'" +
          text +
          "' isn't a socket address: '" +
          host +
          "' isn't an " +
          (v6 ? "IPv6" : "IPv4") +
          " address" +
          (v6 ? "" : "; write an IPv6 one in brackets"),
      );
    return new SocketAddr(new IpAddr(v6 ? 6 : 4, ip), port);
  }

  toString(): string {
    const ip = this.ip.toString();
    return (
      (this.ip.version === 6 ? "[" + ip + "]" : ip) + ":" + String(this.port)
    );
  }
}

// A CIDR range, an address and how many of its leading bits an address must share to be in it,
// as '10.0.0.0/8' or 'fd00::/8'. The address's other bits must be zero, as Python's ip_network
// requires; a bare address is a range of one.
export class CidrRange {
  readonly network: IpAddr;
  readonly prefix: i64;

  constructor(network: IpAddr, prefix: i64) {
    this.network = network;
    this.prefix = prefix;
  }

  static parse(text: string): CidrRange throws AddrParseError {
    const slash = text.indexOf("/");
    const ip = IpAddr.parse(slash < 0 ? text.clone() : text.slice(0, slash));
    const most: i64 = ip.version === 4 ? 32 : 128;
    const prefix = slash < 0 ? most : __netDecimal(text.slice(slash + 1), 3);
    if (prefix < 0 || prefix > most)
      throw new AddrParseError(
        "'" +
          text +
          "' isn't a CIDR range: its prefix isn't 0 to " +
          String(most),
      );
    if (!__netMasked(ip.__netPieces(), ip.version === 4 ? prefix + 96 : prefix))
      throw new AddrParseError(
        "'" +
          text +
          "' isn't a CIDR range: bits past its /" +
          String(prefix) +
          " are set",
      );
    return new CidrRange(ip, prefix);
  }

  // Whether an address is in the range: of the same version, or IPv4-mapped IPv6 for an IPv4
  // range, with the same leading bits.
  contains(address: Ref<IpAddr>): boolean {
    const ip = address.toCanonical();
    if (ip.version !== this.network.version) return false;
    const a = ip.__netPieces();
    const b = this.network.__netPieces();
    let left = this.network.version === 4 ? this.prefix + 96 : this.prefix;
    for (let i: usize = 0; i < 8 && left > 0; i++) {
      const shift = left >= 16 ? 0 : 16 - left;
      if (a[i] >> shift !== b[i] >> shift) return false;
      left -= 16;
    }
    return true;
  }

  toString(): string {
    return this.network.toString() + "/" + String(this.prefix);
  }
}

// 4 for an IPv4 address, 6 for an IPv6 one, which may name a zone after '%', else 0, as Node's
// net.isIP.
export function isIP(text: string): i64 {
  if (isIPv4(text)) return 4;
  if (isIPv6(text)) return 6;
  return 0;
}

export function isIPv4(text: string): boolean {
  return __netV4(text) !== null;
}

export function isIPv6(text: string): boolean {
  const zone = text.indexOf("%");
  if (zone === 0 || zone === (text.length as i64) - 1) return false;
  return __netV6(zone < 0 ? text.clone() : text.slice(0, zone)) !== null;
}

// Whether every piece from start up to end is zero.
function __netZeros(p: Ref<i64[]>, start: i64, end: i64): boolean {
  for (let i = start; i < end; i++) if (p[i as usize] !== 0) return false;
  return true;
}

// Whether the bits past the first bits are all zero.
function __netMasked(p: Ref<i64[]>, bits: i64): boolean {
  let left = bits;
  for (let i: usize = 0; i < 8; i++) {
    const kept = left >= 16 ? 16 : left <= 0 ? 0 : left;
    if (kept < 16 && (p[i] & ((1 << (16 - kept)) - 1)) !== 0) return false;
    left -= 16;
  }
  return true;
}

// A decimal number of at most most digits, no sign and no leading zero, or -1.
function __netDecimal(text: string, most: i64): i64 {
  if (
    text.length === 0 ||
    (text.length as i64) > most ||
    (text.length > 1 && text.startsWith("0"))
  )
    return -1;
  let n: i64 = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i) as i64;
    if (c < 48 || c > 57) return -1;
    n = n * 10 + (c - 48);
  }
  return n;
}

// IPv4 text's two 16-bit pieces, or null.
function __netV4(text: string): i64[] | null {
  const parts = text.split(".");
  if (parts.length !== 4) return null;
  let n: i64 = 0;
  for (const part of parts) {
    const b = __netDecimal(part, 3);
    if (b < 0 || b > 255) return null;
    n = n * 256 + b;
  }
  return [n >> 16, n & 65535];
}

// IPv6 text's eight 16-bit pieces, or null.
function __netV6(text: string): i64[] | null {
  if (!text.includes(":")) return null;
  const halves = text.split("::");
  if (halves.length > 2) return null;
  const head = __netGroups(halves[0], halves.length === 1);
  if (head === null) return null;
  if (halves.length === 1) return head.length === 8 ? head : null;
  const tail = __netGroups(halves[1], true);
  if (tail === null || head.length + tail.length > 7) return null;
  let out = head;
  while (out.length + tail.length < 8) out.push(0);
  for (const p of tail) out.push(p);
  return out;
}

// The pieces of colon-separated hex groups, an IPv4 part allowed last when last is set, or null.
function __netGroups(text: string, last: boolean): i64[] | null {
  let out: i64[] = [];
  if (text.length === 0) return out;
  const groups = text.split(":");
  for (let i: usize = 0; i < groups.length; i++) {
    const g = groups[i];
    if (last && i === groups.length - 1 && g.includes(".")) {
      const v4 = __netV4(g);
      if (v4 === null) return null;
      for (const p of v4) out.push(p);
      continue;
    }
    if (g.length === 0 || g.length > 4) return null;
    let n: i64 = 0;
    for (let k = 0; k < g.length; k++) {
      const c = g.charCodeAt(k) as i64;
      const d =
        c >= 48 && c <= 57
          ? c - 48
          : c >= 97 && c <= 102
            ? c - 87
            : c >= 65 && c <= 70
              ? c - 55
              : -1;
      if (d < 0) return null;
      n = n * 16 + d;
    }
    out.push(n);
  }
  return out;
}
