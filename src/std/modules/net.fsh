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
  const targetPort = options.port ?? 0;
  let made: TcpListener;
  try {
    made = await TcpListener.bind(hostname, targetPort);
  } catch (e) {
    throw __listenBindError(hostname, targetPort, e);
  }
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
export class AddrParseError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "AddrParseError";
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

// Node's node:net API over TcpListener, TcpStream, and CidrRange: BlockList, Socket, Server,
// createServer, connect, and createConnection.

export type AddressInfo = { address: string; family: string; port: i64 };

function __netFamily(host: Ref<string>): string {
  return host.includes(":") ? "IPv6" : "IPv4";
}

function __netVersion(type: string): i64 throws AddrParseError {
  const lower = type.toLowerCase();
  if (lower === "ipv4") return 4;
  if (lower === "ipv6") return 6;
  throw new AddrParseError("invalid IP address type '" + type + "'");
}

function __netParseTyped(address: string, version: i64): IpAddr throws AddrParseError {
  const ip = IpAddr.parse(address);
  if (ip.version !== version)
    throw new AddrParseError(
      "'" + address + "' isn't an IPv" + String(version) + " address",
    );
  return ip;
}

function __netComparePieces(a: Ref<i64[]>, b: Ref<i64[]>): i64 {
  for (let i: usize = 0; i < 8; i++) {
    if (a[i] < b[i]) return -1;
    if (a[i] > b[i]) return 1;
  }
  return 0;
}

function __netPrefixMatch(
  a: Ref<i64[]>,
  b: Ref<i64[]>,
  prefix: i64,
): boolean {
  let left = prefix;
  for (let i: usize = 0; i < 8 && left > 0; i++) {
    const shift = left >= 16 ? 0 : 16 - left;
    if (a[i] >> shift !== b[i] >> shift) return false;
    left -= 16;
  }
  return true;
}

function __netMaskIp(ip: Ref<IpAddr>, prefix: i64): IpAddr {
  const mapped = ip.__netPieces();
  let left = ip.version === 4 ? prefix + 96 : prefix;
  let masked: i64[] = [];
  for (let i: usize = 0; i < 8; i++) {
    const keep = left >= 16 ? 16 : left <= 0 ? 0 : left;
    const mask = keep === 16 ? 65535 : keep === 0 ? 0 : 65535 - ((1 << (16 - keep)) - 1);
    masked.push(mapped[i] & mask);
    left -= 16;
  }
  if (ip.version === 4) return new IpAddr(4, [masked[6], masked[7]]);
  return new IpAddr(6, masked);
}

type __netBlockRule = {
  label: string;
  version: i64;
  cidr: CidrRange | null;
  rangeStart: i64[];
  rangeEnd: i64[];
};

// A list of IP addresses, ranges, and CIDR subnets to match against, as Node's net.BlockList.
// IPv4 rules also match IPv4-mapped IPv6 addresses, and IPv6 rules match IPv4 addresses in their
// IPv4-mapped IPv6 form (::ffff:a.b.c.d).
export class BlockList {
  #rules: Lock<__netBlockRule[]>;

  constructor() {
    const empty: __netBlockRule[] = [];
    this.#rules = new Lock(empty);
  }

  addAddress(address: string, type: string = "ipv4"): void throws AddrParseError {
    const version = __netVersion(type);
    const ip = __netParseTyped(address, version);
    const bits: i64 = version === 4 ? 32 : 128;
    const cidrPieces =
      version === 4
        ? [ip.__netPieces()[6], ip.__netPieces()[7]]
        : ip.__netPieces();
    const label = "Address: IPv" + String(version) + " " + ip.toString();
    this.#rules.update((rules) => {
      rules.push({
        label: label.clone(),
        version: version,
        cidr: new CidrRange(new IpAddr(version, cidrPieces.clone()), bits),
        rangeStart: [],
        rangeEnd: [],
      });
    });
  }

  addRange(
    start: string,
    end: string,
    type: string = "ipv4",
  ): void throws AddrParseError {
    const version = __netVersion(type);
    const startIp = __netParseTyped(start, version);
    const endIp = __netParseTyped(end, version);
    const startPieces = startIp.__netPieces();
    const endPieces = endIp.__netPieces();
    if (__netComparePieces(startPieces, endPieces) > 0)
      throw new AddrParseError(
        "start address '" + start + "' must not be greater than end address '" + end + "'",
      );
    const label =
      "Range: IPv" +
      String(version) +
      " " +
      startIp.toString() +
      "-" +
      endIp.toString();
    this.#rules.update((rules) => {
      rules.push({
        label: label.clone(),
        version: version,
        cidr: null,
        rangeStart: startPieces.clone(),
        rangeEnd: endPieces.clone(),
      });
    });
  }

  addSubnet(
    net: string,
    prefix: i64,
    type: string = "ipv4",
  ): void throws AddrParseError {
    const version = __netVersion(type);
    const maxPrefix: i64 = version === 4 ? 32 : 128;
    if (prefix < 0 || prefix > maxPrefix)
      throw new AddrParseError(
        "subnet prefix " +
          String(prefix) +
          " must be between 0 and " +
          String(maxPrefix),
      );
    const ip = __netParseTyped(net, version);
    const network = __netMaskIp(ip, prefix);
    const cidrPieces =
      version === 4
        ? [network.__netPieces()[6], network.__netPieces()[7]]
        : network.__netPieces();
    const label =
      "Subnet: IPv" +
      String(version) +
      " " +
      network.toString() +
      "/" +
      String(prefix);
    this.#rules.update((rules) => {
      rules.push({
        label: label.clone(),
        version: version,
        cidr: new CidrRange(new IpAddr(version, cidrPieces.clone()), prefix),
        rangeStart: [],
        rangeEnd: [],
      });
    });
  }

  check(address: string, type: string = "ipv4"): boolean throws AddrParseError {
    const version = __netVersion(type);
    const ip = __netParseTyped(address, version);
    const canonical = ip.toCanonical();
    const pieces128 = ip.__netPieces();
    return this.#rules.update((rules): boolean => {
      for (const rule of rules) {
        if (rule.version === 4) {
          if (canonical.version !== 4) continue;
          if (rule.cidr !== null) {
            if (rule.cidr.contains(canonical)) return true;
          } else if (
            __netComparePieces(pieces128, rule.rangeStart) >= 0 &&
            __netComparePieces(pieces128, rule.rangeEnd) <= 0
          ) {
            return true;
          }
        } else {
          if (rule.cidr !== null) {
            if (
              __netPrefixMatch(
                pieces128,
                rule.cidr.network.__netPieces(),
                rule.cidr.prefix,
              )
            )
              return true;
          } else if (
            __netComparePieces(pieces128, rule.rangeStart) >= 0 &&
            __netComparePieces(pieces128, rule.rangeEnd) <= 0
          ) {
            return true;
          }
        }
      }
      return false;
    });
  }

  get rules(): string[] {
    return this.#rules.update((rules): string[] => {
      let out: string[] = [];
      for (const rule of rules) out.push(rule.label.clone());
      return out;
    });
  }
}

type __netSocketState = shared<{
  stream: TcpStream;
  destroyed: Atomic<i64>;
  ended: Atomic<i64>;
}>;

// A TCP socket wrapping TcpStream, read asynchronously with read() or `for await (const chunk of socket)`.
export class Socket {
  #state: __netSocketState;

  constructor(stream: TcpStream) {
    this.#state = shared({
      stream: stream,
      destroyed: new Atomic(0),
      ended: new Atomic(0),
    });
  }

  async read(size: i64 = 65536): Promise<u8[]> throws IoError {
    if (this.#state.destroyed.load() !== 0) return [];
    const n = size > 0 ? size : 65536;
    return await this.#state.stream.read(n);
  }

  [Symbol.asyncIterator](): AsyncGenerator<u8[]> {
    return __netSocketChunks(this.#state.clone());
  }

  async write(data: string | u8[]): Promise<boolean> throws IoError {
    if (this.#state.destroyed.load() !== 0 || this.#state.ended.load() !== 0)
      return false;
    const bytes =
      typeof data === "string" ? new TextEncoder().encode(data) : data;
    if (bytes.length > 0) await this.#state.stream.write(bytes);
    return true;
  }

  async end(data?: string | u8[]): Promise<void> throws IoError {
    if (data !== undefined) await this.write(data);
    if (
      this.#state.ended.exchange(1) === 0 &&
      this.#state.destroyed.load() === 0
    ) {
      this.#state.stream.shutdown("write");
    }
  }

  destroy(): void {
    if (this.#state.destroyed.exchange(1) === 0) {
      this.#state.ended.store(1);
      this.#state.stream.shutdown("both");
    }
  }

  get destroyed(): boolean {
    return this.#state.destroyed.load() !== 0;
  }

  address(): AddressInfo {
    try {
      const a = this.#state.stream.localAddr();
      return { address: a.host.clone(), family: __netFamily(a.host), port: a.port };
    } catch (_e) {
      return { address: "", family: "IPv4", port: 0 };
    }
  }

  get localAddress(): string {
    try {
      return this.#state.stream.localAddr().host;
    } catch (_e) {
      return "";
    }
  }

  get localPort(): i64 {
    try {
      return this.#state.stream.localAddr().port;
    } catch (_e) {
      return 0;
    }
  }

  get remoteAddress(): string {
    try {
      return this.#state.stream.peerAddr().host;
    } catch (_e) {
      return "";
    }
  }

  get remotePort(): i64 {
    try {
      return this.#state.stream.peerAddr().port;
    } catch (_e) {
      return 0;
    }
  }

  setTimeout(timeout: i64): void throws IoError {
    const ms = timeout < 0 ? 0 : timeout;
    this.#state.stream.setReadTimeout(ms);
    this.#state.stream.setWriteTimeout(ms);
  }

  setNoDelay(noDelay: boolean = true): void throws IoError {
    this.#state.stream.setNoDelay(noDelay);
  }

  setKeepAlive(enable: boolean = false, initialDelay: i64 = 0): void throws IoError {
    this.#state.stream.setKeepAlive(enable, initialDelay);
  }
}

export type NetConnectOptions = {
  port: i64;
  host?: string;
  noDelay?: boolean;
  keepAlive?: boolean;
  keepAliveInitialDelay?: i64;
  timeout?: i64;
};

export async function connect(
  portOrOptions: i64 | NetConnectOptions,
  hostOrListener?: string | (() => void),
  connectionListener?: () => void,
): Promise<Socket> throws IoError {
  let port: i64 = 0;
  let host = "127.0.0.1";
  let onConnect: (() => void) | undefined = undefined;
  let noDelay: boolean | undefined = undefined;
  let keepAlive: boolean | undefined = undefined;
  let keepAliveInitialDelay: i64 = 0;
  let timeout: i64 | undefined = undefined;
  if (typeof portOrOptions === "number") {
    port = portOrOptions;
    if (typeof hostOrListener === "string") {
      host = hostOrListener;
      onConnect = connectionListener;
    } else if (hostOrListener !== undefined) {
      onConnect = hostOrListener;
    }
  } else {
    port = portOrOptions.port;
    host = portOrOptions.host ?? "127.0.0.1";
    noDelay = portOrOptions.noDelay;
    keepAlive = portOrOptions.keepAlive;
    keepAliveInitialDelay = portOrOptions.keepAliveInitialDelay ?? 0;
    timeout = portOrOptions.timeout;
    if (hostOrListener !== undefined && typeof hostOrListener !== "string") {
      onConnect = hostOrListener;
    } else if (connectionListener !== undefined) {
      onConnect = connectionListener;
    }
  }
  const stream = await TcpStream.connect(host, port);
  const socket = new Socket(stream);
  if (noDelay !== undefined) socket.setNoDelay(noDelay);
  if (keepAlive !== undefined)
    socket.setKeepAlive(keepAlive, keepAliveInitialDelay);
  if (timeout !== undefined) socket.setTimeout(timeout);
  if (onConnect !== undefined) onConnect();
  return socket;
}

export async function createConnection(
  portOrOptions: i64 | NetConnectOptions,
  hostOrListener?: string | (() => void),
  connectionListener?: () => void,
): Promise<Socket> throws IoError {
  return await connect(portOrOptions, hostOrListener, connectionListener);
}

export type ServerOptions = {
  allowHalfOpen?: boolean;
  pauseOnConnect?: boolean;
  noDelay?: boolean;
  keepAlive?: boolean;
  keepAliveInitialDelay?: i64;
  maxConnections?: i64;
  gracePeriod?: i64;
};

export type ConnectionListener = (socket: Socket) => Promise<void>;

export type NetListenOptions = {
  port?: i64;
  host?: string;
  signal?: AbortSignal;
};

type __netServerRun = {
  stopper: AbortController;
  ended: Channel<boolean>;
  addr: AddressInfo;
};

type __netServerState = shared<{
  listening: Atomic<i64>;
  run: Lock<__netServerRun[]>;
  incoming: Channel<Socket>;
}>;

export class Server {
  #noDelay: boolean;
  #hasNoDelay: boolean;
  #keepAlive: boolean;
  #hasKeepAlive: boolean;
  #keepAliveInitialDelay: i64;
  #maxConnections: i64;
  #gracePeriod: i64;
  #hasListener: boolean;
  #listener: ConnectionListener;
  #state: __netServerState;

  constructor(options: ServerOptions = {}, listener?: ConnectionListener) {
    this.#hasNoDelay = options.noDelay !== undefined;
    this.#noDelay = options.noDelay ?? true;
    this.#hasKeepAlive = options.keepAlive !== undefined;
    this.#keepAlive = options.keepAlive ?? false;
    this.#keepAliveInitialDelay = options.keepAliveInitialDelay ?? 0;
    this.#maxConnections = options.maxConnections ?? 1024;
    this.#gracePeriod = options.gracePeriod ?? 10000;
    this.#hasListener = listener !== undefined;
    let fn: ConnectionListener = async (_s: Socket) => {};
    if (listener !== undefined) fn = listener;
    this.#listener = fn;
    this.#state = shared({
      listening: new Atomic(0),
      run: new Lock<__netServerRun[]>([]),
      incoming: new Channel<Socket>(64),
    });
  }

  async listen(
    portOrOptions?: i64 | NetListenOptions,
    hostOrCallback?: string | (() => void),
    callback?: () => void,
  ): Promise<void> throws IoError {
    let port: i64 = 0;
    let host = "0.0.0.0";
    let signal: AbortSignal | undefined = undefined;
    let onListen: (() => void) | undefined = undefined;
    if (typeof portOrOptions === "number") {
      port = portOrOptions;
      if (typeof hostOrCallback === "string") {
        host = hostOrCallback;
        onListen = callback;
      } else if (hostOrCallback !== undefined) {
        onListen = hostOrCallback;
      }
    } else if (portOrOptions !== undefined) {
      port = portOrOptions.port ?? 0;
      host = portOrOptions.host ?? "0.0.0.0";
      signal = portOrOptions.signal;
      if (hostOrCallback !== undefined && typeof hostOrCallback !== "string") {
        onListen = hostOrCallback;
      } else if (callback !== undefined) {
        onListen = callback;
      }
    } else if (hostOrCallback !== undefined && typeof hostOrCallback !== "string") {
      onListen = hostOrCallback;
    } else if (callback !== undefined) {
      onListen = callback;
    }

    if (this.#state.listening.exchange(1) !== 0)
      throw new IoError("server is already listening");

    let made: TcpListener;
    try {
      made = await TcpListener.bind(host, port);
    } catch (e) {
      this.#state.listening.store(0);
      throw __listenBindError(host, port, e);
    }
    const local = made.localAddr();
    const info: AddressInfo = {
      address: local.host.clone(),
      family: __netFamily(local.host),
      port: local.port,
    };
    const stopper = new AbortController();
    const stop =
      signal !== undefined
        ? AbortSignal.any([signal, stopper.signal])
        : stopper.signal;
    const ended = new Channel<boolean>(1);
    const runEnded = ended.clone();
    this.#state.run.update((r) => {
      r.length = 0;
      r.push({
        stopper: stopper,
        ended: runEnded.clone(),
        addr: {
          address: info.address.clone(),
          family: info.family.clone(),
          port: info.port,
        },
      });
    });
    const hasListener = this.#hasListener;
    const boxed: ConnectionListener = this.#listener.clone();
    spawn(
      __netServerAccept(
        made,
        hasListener,
        boxed,
        this.#state.clone(),
        stop,
        this.#maxConnections,
        this.#gracePeriod,
        this.#hasNoDelay,
        this.#noDelay,
        this.#hasKeepAlive,
        this.#keepAlive,
        this.#keepAliveInitialDelay,
        ended,
      ),
    );
    if (onListen !== undefined) onListen();
  }

  get listening(): boolean {
    return this.#state.listening.load() !== 0;
  }

  address(): AddressInfo | null {
    if (this.#state.listening.load() === 0) return null;
    return this.#state.run.update((r): AddressInfo | null => {
      if (r.length === 0) return null;
      return r[0].addr.clone();
    });
  }

  async close(callback?: () => void): Promise<void> {
    const ended = this.#state.run.update((r): Channel<boolean> | null => {
      if (r.length === 0) return null;
      r[0].stopper.abort();
      return r[0].ended.clone();
    });
    if (ended !== null) await ended.receive();
    this.#state.incoming.close();
    while (true) {
      const buffered = this.#state.incoming.tryReceive();
      if (buffered === null) break;
      buffered.destroy();
    }
    this.#state.listening.store(0);
    if (callback !== undefined) callback();
  }

  [Symbol.asyncIterator](): AsyncGenerator<Socket> {
    return __netServerIncoming(this.#state.incoming.clone());
  }
}

async function* __netSocketChunks(state: __netSocketState): AsyncGenerator<u8[]> {
  while (state.destroyed.load() === 0) {
    let chunk: u8[] = [];
    try {
      chunk = await state.stream.read(65536);
    } catch (_e) {
      return;
    }
    if (chunk.length === 0) return;
    yield chunk;
  }
}

async function* __netServerIncoming(
  ch: Channel<Socket>,
): AsyncGenerator<Socket> {
  while (true) {
    const next = await ch.receive();
    if (next === null) return;
    yield next;
  }
}

export function createServer(
  optionsOrListener?: ServerOptions | ConnectionListener,
  connectionListener?: ConnectionListener,
): Server {
  if (typeof optionsOrListener === "function") {
    return new Server({}, optionsOrListener);
  }
  return new Server(optionsOrListener ?? {}, connectionListener);
}

async function __netServerAccept(
  listener: TcpListener,
  hasListener: boolean,
  handler: ConnectionListener,
  state: __netServerState,
  stop: AbortSignal,
  most: i64,
  grace: i64,
  hasNoDelay: boolean,
  noDelay: boolean,
  hasKeepAlive: boolean,
  keepAlive: boolean,
  keepAliveInitialDelay: i64,
  ended: Channel<boolean>,
): Promise<void> {
  const incoming = state.incoming.clone();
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
        if (hasListener && live.count.load() >= most) {
          conn.shutdown("both");
          continue;
        }
        try {
          if (hasNoDelay) conn.setNoDelay(noDelay);
          if (hasKeepAlive) conn.setKeepAlive(keepAlive, keepAliveInitialDelay);
        } catch (_e) {}
        if (hasListener) {
          live.count.add(1);
          const id = live.ids.add(1);
          const kept = conn.clone();
          live.open.update((o) => {
            o.push({ id: id, conn: kept.clone() });
          });
          spawn(
            __netServerTracked(
              new Socket(conn),
              handler.clone(),
              live.clone(),
              id,
            ),
          );
        } else {
          const kept = conn.clone();
          try {
            await incoming.send(new Socket(conn), stop.clone());
          } catch (e) {
            kept.shutdown("both");
            if (e instanceof AbortError) break;
          }
        }
      } catch (e) {
        if (e instanceof AbortError) break;
        await sleep(50);
      }
    }
  }
  incoming.close();
  if (hasListener) {
    const deadline = Date.now() + grace;
    while (live.count.load() > 0 && Date.now() < deadline) await sleep(10);
    live.open.update((o) => {
      for (const c of o) c.conn.shutdown("both");
    });
    while (live.count.load() > 0) await sleep(10);
  }
  state.listening.store(0);
  ended.close();
}

async function __netServerTracked(
  socket: Socket,
  handler: ConnectionListener,
  live: shared<__netLive>,
  id: i64,
): Promise<void> {
  try {
    await spawn(__netServerCall(handler, socket)).join();
  } catch (_e) {}
  live.open.update((o) => {
    for (let i = (o.length as i64) - 1; i >= 0; i--)
      if (o[i as usize].id === id) o.splice(i, 1);
  });
  live.count.sub(1);
}

async function __netServerCall(
  handler: ConnectionListener,
  socket: Socket,
): Promise<void> {
  await handler(socket);
}
