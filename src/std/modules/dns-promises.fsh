import { randomBytes } from "std:crypto";
import { readFileSyncText } from "std:fs";
import { isIP } from "std:net";

declare function fsh_rt_dns_lookup(
  host: Ptr<u8>,
  family: i64,
  out: MutPtr<u8>,
  size: i64,
): i64;

// An address lookup gives, as Node's: its text and 4 or 6.
export type LookupAddress = { address: string; family: i64 };

// An MX record as Node's resolveMx gives it.
export type MxRecord = { exchange: string; priority: i64 };

// An SRV record as Node's resolveSrv gives it.
export type SrvRecord = {
  name: string;
  port: i64;
  priority: i64;
  weight: i64;
};

// Options for constructing a Resolver.
export type ResolverOptions = {
  timeout?: i64;
  tries?: i64;
};

// A decoded DNS question section entry.
export type DnsQuestion = {
  name: string;
  qtype: i64;
  qclass: i64;
};

// A decoded DNS resource record.
export type DnsRecord = {
  name: string;
  rtype: i64;
  rclass: i64;
  ttl: i64;
  rdata: u8[];
  address?: string;
  cname?: string;
  mx?: MxRecord;
  txt?: string[];
  srv?: SrvRecord;
};

// A decoded RFC 1035 DNS response packet.
export type DnsResponse = {
  id: i64;
  flags: i64;
  qr: boolean;
  opcode: i64;
  aa: boolean;
  tc: boolean;
  rd: boolean;
  ra: boolean;
  rcode: i64;
  questions: DnsQuestion[];
  answers: DnsRecord[];
  authorities: DnsRecord[];
  additionals: DnsRecord[];
};

const DNS_TYPE_A: i64 = 1;
const DNS_TYPE_CNAME: i64 = 5;
const DNS_TYPE_MX: i64 = 15;
const DNS_TYPE_TXT: i64 = 16;
const DNS_TYPE_AAAA: i64 = 28;
const DNS_TYPE_SRV: i64 = 33;
const DNS_CLASS_IN: i64 = 1;

const DEFAULT_TIMEOUT_MS: i64 = 5000;
const DEFAULT_TRIES: i64 = 4;
const MAX_COMPRESSION_JUMPS: i64 = 64;
const MAX_DNS_NAME_WIRE_LEN: i64 = 255;
const MAX_DNS_LABEL_LEN: i64 = 63;

type ServerAddr = {
  host: string;
  port: i64;
  family: i64;
};

function dnsError(code: string, syscall: string, message: string): IoError {
  let e = new IoError(message);
  e.code = code;
  e.syscall = syscall;
  return e;
}

// The host's addresses in the order the system resolver gives them, as Node's default
// order "verbatim"; an IP address is its own answer, whatever family asks for.
@blocking
function resolved(host: string, family: i64): LookupAddress[] throws IoError {
  if (family !== 0 && family !== 4 && family !== 6) {
    let e = new IoError(
      `The property 'options.family' must be one of: 0, 4, 6. Received ${family}`,
    );
    e.code = "ERR_INVALID_ARG_VALUE";
    throw e;
  }
  const literal = isIP(host);
  if (literal !== 0) return [{ address: host.clone(), family: literal }];
  let e = new IoError(`getaddrinfo ENOTFOUND ${host}`);
  e.code = "ENOTFOUND";
  e.syscall = "getaddrinfo";
  if (host.includes("\0")) throw e;
  let out: u8[] = new Array(4096).fill(0 as u8);
  const n = unsafe {
    fsh_rt_dns_lookup(cString(host), family, mutPtrOf(out[0]), 4096)
  };
  if (n === -2) {
    e.message = `getaddrinfo EAI_AGAIN ${host}`;
    e.code = "EAI_AGAIN";
  }
  if (n < 0) throw e;
  const text = unsafe { fromCString(ptrOf(out[0])) };
  return text
    .split("\n")
    .map((a) => ({ address: a, family: a.includes(":") ? 6 : 4 }));
}

// A call naming all: true, as lookup(host, { all: true }), is linked to lookupAll, which gives
// every address.
export async function lookup(
  host: string,
  options: { family?: i64; all?: boolean } = {},
): Promise<LookupAddress> throws IoError {
  const family = options.family ?? 0;
  let all = await spawnBlocking(() => resolved(host, family));
  return all.shift()!;
}

export async function lookupAll(
  host: string,
  options: { family?: i64; all?: boolean } = {},
): Promise<LookupAddress[]> throws IoError {
  const family = options.family ?? 0;
  return await spawnBlocking(() => resolved(host, family));
}

// Parse nameserver IP entries from /etc/resolv.conf text.
export function parseResolvConf(text: string): string[] {
  let servers: string[] = [];
  let seen = new Set<string>();
  const lines = text.split("\n");
  for (const rawLine of lines) {
    let line = rawLine;
    const hash = line.indexOf("#");
    if (hash >= 0) line = line.slice(0, hash);
    const semi = line.indexOf(";");
    if (semi >= 0) line = line.slice(0, semi);
    const trimmed = line.trim();
    if (trimmed.length === 0) continue;
    // Split on spaces or tabs.
    let parts: string[] = [];
    let start: i64 = -1;
    for (let i: i64 = 0; i < (trimmed.length as i64); i++) {
      const ch = trimmed.charCodeAt(i as usize);
      const ws = ch === 32 || ch === 9 || ch === 13;
      if (ws) {
        if (start >= 0) {
          parts.push(trimmed.slice(start, i));
          start = -1;
        }
      } else if (start < 0) {
        start = i;
      }
    }
    if (start >= 0) parts.push(trimmed.slice(start));
    if (parts.length < 2 || parts[0] !== "nameserver") continue;
    let addr = parts[1]!;
    // Strip IPv6 scope zone identifier (e.g. fe80::1%en0) if present.
    const pct = addr.indexOf("%");
    if (pct >= 0) addr = addr.slice(0, pct);
    if (isIP(addr) === 0) continue;
    if (!seen.has(addr)) {
      seen.add(addr);
      servers.push(addr);
    }
  }
  return servers;
}

function parseDecimalPort(text: string): i64 {
  if (text.length === 0 || text.length > 5) return -1;
  let value: i64 = 0;
  for (let i: i64 = 0; i < (text.length as i64); i++) {
    const ch = text.charCodeAt(i as usize);
    if (ch < 48 || ch > 57) return -1;
    value = value * 10 + ((ch as i64) - 48);
  }
  return value >= 1 && value <= 65535 ? value : -1;
}

function parseServerAddr(server: string): ServerAddr throws IoError {
  const trimmed = server.trim();
  if (trimmed.length === 0) {
    throw dnsError(
      "ERR_INVALID_IP_ADDRESS",
      "setServers",
      `Invalid DNS server address: '${server}'`,
    );
  }
  if (trimmed.startsWith("[")) {
    const close = trimmed.indexOf("]");
    if (close < 0) {
      throw dnsError(
        "ERR_INVALID_IP_ADDRESS",
        "setServers",
        `Invalid DNS server address: '${server}'`,
      );
    }
    const host = trimmed.slice(1, close);
    if (isIP(host) !== 6) {
      throw dnsError(
        "ERR_INVALID_IP_ADDRESS",
        "setServers",
        `Invalid IPv6 DNS server address: '${server}'`,
      );
    }
    const rest = trimmed.slice(close + 1);
    if (rest.length === 0) return { host, port: 53, family: 6 };
    if (!rest.startsWith(":")) {
      throw dnsError(
        "ERR_INVALID_IP_ADDRESS",
        "setServers",
        `Invalid DNS server address: '${server}'`,
      );
    }
    const port = parseDecimalPort(rest.slice(1));
    if (port < 0) {
      throw dnsError(
        "ERR_INVALID_IP_ADDRESS",
        "setServers",
        `Invalid DNS server port in '${server}'`,
      );
    }
    return { host, port, family: 6 };
  }

  // Plain IPv4 or IPv6 literal without port.
  const direct = isIP(trimmed);
  if (direct !== 0) return { host: trimmed, port: 53, family: direct };

  // IPv4 with :port (exactly one colon).
  const firstColon = trimmed.indexOf(":");
  const lastColon = trimmed.lastIndexOf(":");
  if (firstColon > 0 && firstColon === lastColon) {
    const host = trimmed.slice(0, firstColon);
    const port = parseDecimalPort(trimmed.slice(firstColon + 1));
    if (isIP(host) === 4 && port > 0) {
      return { host, port, family: 4 };
    }
  }

  throw dnsError(
    "ERR_INVALID_IP_ADDRESS",
    "setServers",
    `Invalid DNS server address: '${server}'`,
  );
}

@blocking
function readResolvConfSync(): string | null {
  try {
    return readFileSyncText("/etc/resolv.conf");
  } catch (_e) {
    return null;
  }
}

function loadDefaultServers(): string[] {
  const text = readResolvConfSync();
  if (text !== null) {
    const parsed = parseResolvConf(text);
    if (parsed.length > 0) return parsed;
  }
  return ["127.0.0.1"];
}

type DefaultServerState = {
  loaded: boolean;
  servers: string[];
};

const __dnsDefaultServers = new Lock<DefaultServerState>({
  loaded: false,
  servers: [],
});

export function getServers(): string[] {
  let out: string[] = [];
  __dnsDefaultServers.update((held) => {
    if (!held.loaded) {
      held.servers = loadDefaultServers();
      held.loaded = true;
    }
    out = held.servers.clone();
  });
  return out;
}

export function setServers(servers: string[]): void throws IoError {
  for (const s of servers) parseServerAddr(s);
  const copy = servers.clone();
  __dnsDefaultServers.update((held) => {
    held.servers = copy.clone();
    held.loaded = true;
  });
}

function readU16BE(buf: Ref<u8[]>, offset: usize): i64 {
  return ((buf[offset] as i64) << 8) | (buf[offset + 1] as i64);
}

function readU32BE(buf: Ref<u8[]>, offset: usize): i64 {
  return (
    ((buf[offset] as i64) << 24) |
    ((buf[offset + 1] as i64) << 16) |
    ((buf[offset + 2] as i64) << 8) |
    (buf[offset + 3] as i64)
  );
}

function pushU16BE(out: Mut<u8[]>, value: i64): void {
  out.push(((value >> 8) & 0xff) as u8);
  out.push((value & 0xff) as u8);
}

function normalizeHostname(hostname: string): string {
  if (hostname === ".") return "";
  if (hostname.endsWith(".")) {
    return hostname.slice(0, (hostname.length as i64) - 1);
  }
  return hostname.clone();
}

function encodeDnsName(hostname: string): u8[] throws IoError {
  if (hostname.includes("\0")) {
    throw dnsError("EBADNAME", "query", `Invalid DNS name: '${hostname}'`);
  }
  if (hostname.length === 0 || hostname === ".") {
    return [0 as u8];
  }
  const stripped = hostname.endsWith(".")
    ? hostname.slice(0, (hostname.length as i64) - 1)
    : hostname;
  const labels = stripped.split(".");
  let out: u8[] = [];
  const encoder = new TextEncoder();
  for (const label of labels) {
    if (label.length === 0) {
      throw dnsError("EBADNAME", "query", `Empty label in DNS name: '${hostname}'`);
    }
    const bytes = encoder.encode(label);
    if ((bytes.length as i64) > MAX_DNS_LABEL_LEN) {
      throw dnsError(
        "EBADNAME",
        "query",
        `DNS label exceeds 63 bytes in '${hostname}'`,
      );
    }
    out.push(bytes.length as u8);
    for (const b of bytes) out.push(b);
  }
  out.push(0 as u8);
  if ((out.length as i64) > MAX_DNS_NAME_WIRE_LEN) {
    throw dnsError(
      "EBADNAME",
      "query",
      `DNS name exceeds 255 bytes: '${hostname}'`,
    );
  }
  return out;
}

// Build an RFC 1035 standard recursive DNS query packet (RD=1, QDCOUNT=1, QCLASS=IN).
export function encodeDnsQuery(
  hostname: string,
  qtype: i64,
  id: i64,
): u8[] throws IoError {
  if (id < 0 || id > 65535) {
    throw dnsError("EBADQUERY", "query", `DNS query ID out of range: ${id}`);
  }
  if (qtype < 0 || qtype > 65535) {
    throw dnsError("EBADQUERY", "query", `DNS QTYPE out of range: ${qtype}`);
  }
  const qname = encodeDnsName(hostname);
  let out: u8[] = [];
  // 12-byte RFC 1035 header.
  pushU16BE(out, id);
  pushU16BE(out, 0x0100); // RD=1
  pushU16BE(out, 1); // QDCOUNT
  pushU16BE(out, 0); // ANCOUNT
  pushU16BE(out, 0); // NSCOUNT
  pushU16BE(out, 0); // ARCOUNT
  // Question section.
  for (const b of qname) out.push(b);
  pushU16BE(out, qtype);
  pushU16BE(out, DNS_CLASS_IN);
  return out;
}

function decodeDnsName(
  packet: Ref<u8[]>,
  start: usize,
): { name: string; nextOffset: usize } throws IoError {
  const len = packet.length;
  if (start >= len) {
    throw dnsError(
      "EBADRESP",
      "query",
      "DNS name offset is outside packet bounds",
    );
  }
  const decoder = new TextDecoder();
  let labels: string[] = [];
  let visited = new Set<usize>();
  let pos = start;
  let nextOffset = start;
  let jumped = false;
  let jumps: i64 = 0;
  let wireLen: i64 = 0;

  while (true) {
    if (pos >= len) {
      throw dnsError("EBADRESP", "query", "Truncated DNS name in packet");
    }
    const tag = packet[pos] as i64;
    if (tag === 0) {
      wireLen += 1;
      if (wireLen > MAX_DNS_NAME_WIRE_LEN) {
        throw dnsError(
          "EBADRESP",
          "query",
          "Decoded DNS name exceeds 255 bytes",
        );
      }
      if (!jumped) nextOffset = pos + 1;
      break;
    }
    const high = tag & 0xc0;
    if (high === 0xc0) {
      if (pos + 1 >= len) {
        throw dnsError(
          "EBADRESP",
          "query",
          "Truncated DNS compression pointer",
        );
      }
      const ptr = (((tag & 0x3f) << 8) | (packet[pos + 1] as i64)) as usize;
      if (ptr < 12 || ptr >= len) {
        throw dnsError(
          "EBADRESP",
          "query",
          "DNS compression pointer out of packet bounds",
        );
      }
      if (ptr === pos || visited.has(ptr) || jumps >= MAX_COMPRESSION_JUMPS) {
        throw dnsError(
          "EBADRESP",
          "query",
          "DNS compression pointer loop detected",
        );
      }
      visited.add(ptr);
      if (!jumped) {
        nextOffset = pos + 2;
        jumped = true;
      }
      pos = ptr;
      jumps += 1;
      continue;
    }
    if (high !== 0) {
      throw dnsError(
        "EBADRESP",
        "query",
        `Invalid DNS label header byte: ${tag}`,
      );
    }
    const labelLen = tag as usize;
    if (pos + 1 + labelLen > len) {
      throw dnsError("EBADRESP", "query", "Truncated DNS label in packet");
    }
    wireLen += 1 + tag;
    if (wireLen > MAX_DNS_NAME_WIRE_LEN) {
      throw dnsError(
        "EBADRESP",
        "query",
        "Decoded DNS name exceeds 255 bytes",
      );
    }
    let slice: u8[] = [];
    for (let i: usize = 0; i < labelLen; i++) {
      slice.push(packet[pos + 1 + i]!);
    }
    labels.push(decoder.decode(slice));
    pos += 1 + labelLen;
  }

  return { name: labels.join("."), nextOffset };
}

function formatIPv4(packet: Ref<u8[]>, offset: usize): string {
  return (
    String(packet[offset]! as i64) +
    "." +
    String(packet[offset + 1]! as i64) +
    "." +
    String(packet[offset + 2]! as i64) +
    "." +
    String(packet[offset + 3]! as i64)
  );
}

// RFC 5952 canonical IPv6 representation for a 16-byte AAAA RDATA slice.
function formatIPv6(packet: Ref<u8[]>, offset: usize): string {
  let groups: i64[] = [];
  for (let i: usize = 0; i < 8; i++) {
    groups.push(readU16BE(packet, offset + i * 2));
  }
  // Find longest run of two or more consecutive zero groups.
  let bestStart: i64 = -1;
  let bestLen: i64 = 1;
  let i: i64 = 0;
  while (i < 8) {
    if (groups[i as usize]! !== 0) {
      i += 1;
      continue;
    }
    let j = i;
    while (j < 8 && groups[j as usize]! === 0) j += 1;
    if (j - i > bestLen) {
      bestStart = i;
      bestLen = j - i;
    }
    i = j;
  }
  let out = "";
  i = 0;
  while (i < 8) {
    if (i === bestStart) {
      out += "::";
      i += bestLen;
      continue;
    }
    if (out.length > 0 && !out.endsWith(":")) out += ":";
    out += groups[i as usize]!.toString(16);
    i += 1;
  }
  return out;
}

function decodeResourceRecord(
  packet: Ref<u8[]>,
  start: usize,
): { record: DnsRecord; nextOffset: usize } throws IoError {
  const len = packet.length;
  const decodedName = decodeDnsName(packet, start);
  let pos = decodedName.nextOffset;
  if (pos + 10 > len) {
    throw dnsError("EBADRESP", "query", "Truncated DNS resource record header");
  }
  const rtype = readU16BE(packet, pos);
  const rclass = readU16BE(packet, pos + 2);
  const ttl = readU32BE(packet, pos + 4);
  const rdlength = readU16BE(packet, pos + 8) as usize;
  const rdataStart = pos + 10;
  const rdataEnd = rdataStart + rdlength;
  if (rdataEnd > len) {
    throw dnsError("EBADRESP", "query", "Truncated DNS resource record RDATA");
  }
  let rdata: u8[] = [];
  for (let i: usize = 0; i < rdlength; i++) {
    rdata.push(packet[rdataStart + i]!);
  }

  let record: DnsRecord = {
    name: decodedName.name,
    rtype,
    rclass,
    ttl,
    rdata,
  };

  if (rtype === DNS_TYPE_A) {
    if (rdlength !== 4) {
      throw dnsError(
        "EBADRESP",
        "query",
        `Invalid A record RDATA length: ${rdlength}`,
      );
    }
    record.address = formatIPv4(packet, rdataStart);
  } else if (rtype === DNS_TYPE_AAAA) {
    if (rdlength !== 16) {
      throw dnsError(
        "EBADRESP",
        "query",
        `Invalid AAAA record RDATA length: ${rdlength}`,
      );
    }
    record.address = formatIPv6(packet, rdataStart);
  } else if (rtype === DNS_TYPE_CNAME) {
    const target = decodeDnsName(packet, rdataStart);
    if (target.nextOffset !== rdataEnd) {
      throw dnsError(
        "EBADRESP",
        "query",
        "CNAME record RDATA length does not match encoded name",
      );
    }
    record.cname = target.name;
  } else if (rtype === DNS_TYPE_MX) {
    if (rdlength < 3) {
      throw dnsError("EBADRESP", "query", "Truncated MX record RDATA");
    }
    const priority = readU16BE(packet, rdataStart);
    const exchange = decodeDnsName(packet, rdataStart + 2);
    if (exchange.nextOffset !== rdataEnd) {
      throw dnsError(
        "EBADRESP",
        "query",
        "MX record RDATA length does not match encoded exchange",
      );
    }
    record.mx = { exchange: exchange.name, priority };
  } else if (rtype === DNS_TYPE_TXT) {
    const decoder = new TextDecoder();
    let chunks: string[] = [];
    let p = rdataStart;
    while (p < rdataEnd) {
      const slen = packet[p]! as usize;
      if (p + 1 + slen > rdataEnd) {
        throw dnsError(
          "EBADRESP",
          "query",
          "Truncated character-string in TXT record RDATA",
        );
      }
      let seg: u8[] = [];
      for (let i: usize = 0; i < slen; i++) seg.push(packet[p + 1 + i]!);
      chunks.push(decoder.decode(seg));
      p += 1 + slen;
    }
    record.txt = chunks;
  } else if (rtype === DNS_TYPE_SRV) {
    if (rdlength < 7) {
      throw dnsError("EBADRESP", "query", "Truncated SRV record RDATA");
    }
    const priority = readU16BE(packet, rdataStart);
    const weight = readU16BE(packet, rdataStart + 2);
    const port = readU16BE(packet, rdataStart + 4);
    const target = decodeDnsName(packet, rdataStart + 6);
    if (target.nextOffset !== rdataEnd) {
      throw dnsError(
        "EBADRESP",
        "query",
        "SRV record RDATA length does not match encoded target",
      );
    }
    record.srv = { name: target.name, port, priority, weight };
  }

  return { record, nextOffset: rdataEnd };
}

// Decode an RFC 1035 DNS wire response with strict bounds checking and compression loop detection.
export function decodeDnsResponse(packet: Ref<u8[]>): DnsResponse throws IoError {
  const len = packet.length;
  if (len < 12) {
    throw dnsError(
      "EBADRESP",
      "query",
      `DNS packet too short (${len} bytes, minimum 12)`,
    );
  }
  const id = readU16BE(packet, 0);
  const flags = readU16BE(packet, 2);
  const qdcount = readU16BE(packet, 4);
  const ancount = readU16BE(packet, 6);
  const nscount = readU16BE(packet, 8);
  const arcount = readU16BE(packet, 10);

  let pos: usize = 12;
  let questions: DnsQuestion[] = [];
  for (let i: i64 = 0; i < qdcount; i++) {
    const qname = decodeDnsName(packet, pos);
    pos = qname.nextOffset;
    if (pos + 4 > len) {
      throw dnsError("EBADRESP", "query", "Truncated DNS question section");
    }
    const qtype = readU16BE(packet, pos);
    const qclass = readU16BE(packet, pos + 2);
    pos += 4;
    questions.push({ name: qname.name, qtype, qclass });
  }

  let answers: DnsRecord[] = [];
  for (let i: i64 = 0; i < ancount; i++) {
    const rr = decodeResourceRecord(packet, pos);
    pos = rr.nextOffset;
    answers.push(rr.record);
  }

  let authorities: DnsRecord[] = [];
  for (let i: i64 = 0; i < nscount; i++) {
    const rr = decodeResourceRecord(packet, pos);
    pos = rr.nextOffset;
    authorities.push(rr.record);
  }

  let additionals: DnsRecord[] = [];
  for (let i: i64 = 0; i < arcount; i++) {
    const rr = decodeResourceRecord(packet, pos);
    pos = rr.nextOffset;
    additionals.push(rr.record);
  }

  return {
    id,
    flags,
    qr: (flags & 0x8000) !== 0,
    opcode: (flags >> 11) & 0x0f,
    aa: (flags & 0x0400) !== 0,
    tc: (flags & 0x0200) !== 0,
    rd: (flags & 0x0100) !== 0,
    ra: (flags & 0x0080) !== 0,
    rcode: flags & 0x000f,
    questions,
    answers,
    authorities,
    additionals,
  };
}

function responseMatchesQuery(
  resp: Ref<DnsResponse>,
  id: i64,
  hostname: string,
  qtype: i64,
): boolean {
  if (!resp.qr || resp.id !== id) return false;
  if (resp.questions.length !== 1) return false;
  const q: Ref<DnsQuestion> = resp.questions[0]!;
  if (q.qtype !== qtype || q.qclass !== DNS_CLASS_IN) return false;
  return (
    normalizeHostname(q.name).toLowerCase() ===
    normalizeHostname(hostname).toLowerCase()
  );
}

function querySyscall(qtype: i64): string {
  if (qtype === DNS_TYPE_A) return "queryA";
  if (qtype === DNS_TYPE_AAAA) return "queryAaaa";
  if (qtype === DNS_TYPE_MX) return "queryMx";
  if (qtype === DNS_TYPE_TXT) return "queryTxt";
  if (qtype === DNS_TYPE_SRV) return "querySrv";
  if (qtype === DNS_TYPE_CNAME) return "queryCname";
  return "query";
}

function rcodeError(rcode: i64, hostname: string, qtype: i64): IoError {
  const syscall = querySyscall(qtype);
  if (rcode === 1) return dnsError("EFORMERR", syscall, `${syscall} EFORMERR ${hostname}`);
  if (rcode === 2) return dnsError("ESERVFAIL", syscall, `${syscall} ESERVFAIL ${hostname}`);
  if (rcode === 3) return dnsError("ENOTFOUND", syscall, `${syscall} ENOTFOUND ${hostname}`);
  if (rcode === 4) return dnsError("ENOTIMP", syscall, `${syscall} ENOTIMP ${hostname}`);
  if (rcode === 5) return dnsError("EREFUSED", syscall, `${syscall} EREFUSED ${hostname}`);
  return dnsError("EBADRESP", syscall, `${syscall} EBADRESP ${hostname} (rcode ${rcode})`);
}

function randomQueryId(): i64 {
  const bytes = randomBytes(2);
  return ((bytes[0]! as i64) << 8) | (bytes[1]! as i64);
}

async function readExactTcp(
  conn: Ref<TcpStream>,
  count: usize,
  deadline: i64,
  syscall: string,
): Promise<u8[]> throws IoError {
  let out: u8[] = [];
  while (out.length < count) {
    const remaining = deadline - Date.now();
    if (remaining <= 0) {
      throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT`);
    }
    const want = (count - out.length) as i64;
    let chunk: u8[] = [];
    try {
      chunk = await conn.read(want, AbortSignal.timeout(remaining));
    } catch (e) {
      if (e instanceof AbortError) {
        throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT`);
      }
      throw e;
    }
    if (chunk.length === 0) {
      throw dnsError("EEOF", syscall, `${syscall} EEOF: unexpected TCP EOF`);
    }
    for (const b of chunk) out.push(b);
  }
  return out;
}

async function queryServerTcp(
  server: Ref<ServerAddr>,
  query: Ref<u8[]>,
  id: i64,
  hostname: string,
  qtype: i64,
  timeoutMs: i64,
): Promise<DnsResponse> throws IoError {
  const syscall = querySyscall(qtype);
  const deadline = Date.now() + timeoutMs;
  const connectWait = deadline - Date.now();
  if (connectWait <= 0) {
    throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
  }
  let conn: TcpStream;
  try {
    conn = await TcpStream.connect(
      server.host.clone(),
      server.port,
      AbortSignal.timeout(connectWait),
    );
  } catch (e) {
    if (e instanceof AbortError) {
      throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
    }
    throw e;
  }

  // RFC 1035 section 4.2.2: 2-byte big-endian length prefix before the DNS message.
  let framed: u8[] = [];
  pushU16BE(framed, query.length as i64);
  for (const b of query) framed.push(b);

  const writeWait = deadline - Date.now();
  if (writeWait <= 0) {
    throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
  }
  try {
    await conn.write(framed, AbortSignal.timeout(writeWait));
  } catch (e) {
    if (e instanceof AbortError) {
      throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
    }
    throw e;
  }

  const lenBytes = await readExactTcp(conn, 2, deadline, syscall);
  const msgLen = readU16BE(lenBytes, 0) as usize;
  if (msgLen < 12) {
    throw dnsError(
      "EBADRESP",
      syscall,
      `${syscall} EBADRESP ${hostname}: TCP response too short`,
    );
  }
  const msgBytes = await readExactTcp(conn, msgLen, deadline, syscall);
  const resp = decodeDnsResponse(msgBytes);
  if (!responseMatchesQuery(resp, id, hostname, qtype)) {
    throw dnsError(
      "EBADRESP",
      syscall,
      `${syscall} EBADRESP ${hostname}: response does not match query`,
    );
  }
  return resp;
}

async function queryServerUdpWithFallback(
  server: Ref<ServerAddr>,
  query: Ref<u8[]>,
  id: i64,
  hostname: string,
  qtype: i64,
  timeoutMs: i64,
): Promise<DnsResponse> throws IoError {
  const syscall = querySyscall(qtype);
  const bindHost = server.family === 6 ? "::" : "0.0.0.0";
  const deadline = Date.now() + timeoutMs;
  let needTcp = false;

  {
    const sock = await UdpSocket.bind(bindHost, 0);
    // Connecting the UDP socket lets the OS kernel enforce both source IP and source port.
    await sock.connect(server.host.clone(), server.port);

    const sendWait = deadline - Date.now();
    if (sendWait <= 0) {
      throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
    }
    try {
      await sock.send(query.clone(), AbortSignal.timeout(sendWait));
    } catch (e) {
      if (e instanceof AbortError) {
        throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
      }
      throw e;
    }

    // Loop on receive so stray/spoofed datagrams with mismatched ID/question are ignored.
    while (true) {
      const remaining = deadline - Date.now();
      if (remaining <= 0) {
        throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
      }
      let bytes: u8[];
      try {
        bytes = await sock.receive(AbortSignal.timeout(remaining));
      } catch (e) {
        if (e instanceof AbortError) {
          throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
        }
        throw e;
      }
      let resp: DnsResponse;
      try {
        resp = decodeDnsResponse(bytes);
      } catch (_e) {
        // Ignore malformed UDP datagrams until timeout.
        continue;
      }
      if (!responseMatchesQuery(resp, id, hostname, qtype)) continue;
      // RFC 1035: if TC (truncation) bit is set, close UDP socket and retry over TCP.
      if (resp.tc) {
        needTcp = true;
        break;
      }
      return resp;
    }
  }

  if (needTcp) {
    const tcpRemaining = deadline - Date.now();
    if (tcpRemaining <= 0) {
      throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
    }
    return await queryServerTcp(server, query, id, hostname, qtype, tcpRemaining);
  }
  throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
}

export class Resolver {
  #servers: string[];
  #timeout: i64;
  #tries: i64;

  constructor(options: ResolverOptions = {}) {
    const timeout = options.timeout ?? DEFAULT_TIMEOUT_MS;
    const tries = options.tries ?? DEFAULT_TRIES;
    this.#timeout = timeout > 0 ? timeout : DEFAULT_TIMEOUT_MS;
    this.#tries = tries > 0 ? tries : DEFAULT_TRIES;
    this.#servers = getServers();
  }

  getServers(): string[] {
    return this.#servers.clone();
  }

  setServers(this: Mut<this>, servers: string[]): void throws IoError {
    for (const s of servers) parseServerAddr(s);
    this.#servers = servers.clone();
  }

  async #query(hostname: string, qtype: i64): Promise<DnsResponse> throws IoError {
    const syscall = querySyscall(qtype);
    if (this.#servers.length === 0) {
      throw dnsError(
        "ECONNREFUSED",
        syscall,
        `${syscall} ECONNREFUSED ${hostname}: no DNS servers configured`,
      );
    }
    let parsedServers: ServerAddr[] = [];
    for (const s of this.#servers) parsedServers.push(parseServerAddr(s));

    let lastErr: IoError | null = null;
    for (let attempt: i64 = 0; attempt < this.#tries; attempt++) {
      for (const server of parsedServers) {
        const id = randomQueryId();
        const query = encodeDnsQuery(hostname, qtype, id);
        try {
          const resp = await queryServerUdpWithFallback(
            server,
            query,
            id,
            hostname,
            qtype,
            this.#timeout,
          );
          if (resp.rcode === 0) return resp;
          const err = rcodeError(resp.rcode, hostname, qtype);
          // Authoritative negative answers do not fail over to another server.
          if (resp.rcode === 3 || resp.rcode === 1 || resp.rcode === 4) {
            throw err;
          }
          // SERVFAIL (2), REFUSED (5), or other transient error: try next server.
          lastErr = err;
        } catch (e) {
          if (
            e.code === "ENOTFOUND" ||
            e.code === "EFORMERR" ||
            e.code === "ENOTIMP" ||
            e.code === "EBADNAME"
          ) {
            throw e;
          }
          lastErr = e;
        }
      }
    }
    if (lastErr !== null) throw lastErr;
    throw dnsError("ETIMEOUT", syscall, `${syscall} ETIMEOUT ${hostname}`);
  }

  async resolve4(hostname: string): Promise<string[]> throws IoError {
    const resp = await this.#query(hostname, DNS_TYPE_A);
    let out: string[] = [];
    for (const ans of resp.answers) {
      if (ans.rtype === DNS_TYPE_A && ans.address !== undefined) {
        out.push(ans.address!);
      }
    }
    if (out.length === 0) {
      throw dnsError("ENODATA", "queryA", `queryA ENODATA ${hostname}`);
    }
    return out;
  }

  async resolve6(hostname: string): Promise<string[]> throws IoError {
    const resp = await this.#query(hostname, DNS_TYPE_AAAA);
    let out: string[] = [];
    for (const ans of resp.answers) {
      if (ans.rtype === DNS_TYPE_AAAA && ans.address !== undefined) {
        out.push(ans.address!);
      }
    }
    if (out.length === 0) {
      throw dnsError("ENODATA", "queryAaaa", `queryAaaa ENODATA ${hostname}`);
    }
    return out;
  }

  async resolveMx(hostname: string): Promise<MxRecord[]> throws IoError {
    const resp = await this.#query(hostname, DNS_TYPE_MX);
    let out: MxRecord[] = [];
    for (const ans of resp.answers) {
      if (ans.rtype === DNS_TYPE_MX && ans.mx !== undefined) {
        out.push(ans.mx!.clone());
      }
    }
    if (out.length === 0) {
      throw dnsError("ENODATA", "queryMx", `queryMx ENODATA ${hostname}`);
    }
    return out;
  }

  async resolveTxt(hostname: string): Promise<string[][]> throws IoError {
    const resp = await this.#query(hostname, DNS_TYPE_TXT);
    let out: string[][] = [];
    for (const ans of resp.answers) {
      if (ans.rtype === DNS_TYPE_TXT && ans.txt !== undefined) {
        out.push(ans.txt!.clone());
      }
    }
    if (out.length === 0) {
      throw dnsError("ENODATA", "queryTxt", `queryTxt ENODATA ${hostname}`);
    }
    return out;
  }

  async resolveSrv(hostname: string): Promise<SrvRecord[]> throws IoError {
    const resp = await this.#query(hostname, DNS_TYPE_SRV);
    let out: SrvRecord[] = [];
    for (const ans of resp.answers) {
      if (ans.rtype === DNS_TYPE_SRV && ans.srv !== undefined) {
        out.push(ans.srv!.clone());
      }
    }
    if (out.length === 0) {
      throw dnsError("ENODATA", "querySrv", `querySrv ENODATA ${hostname}`);
    }
    return out;
  }

  async resolveCname(hostname: string): Promise<string[]> throws IoError {
    const resp = await this.#query(hostname, DNS_TYPE_CNAME);
    let out: string[] = [];
    for (const ans of resp.answers) {
      if (ans.rtype === DNS_TYPE_CNAME && ans.cname !== undefined) {
        out.push(ans.cname!);
      }
    }
    if (out.length === 0) {
      throw dnsError("ENODATA", "queryCname", `queryCname ENODATA ${hostname}`);
    }
    return out;
  }
}

export async function resolve4(hostname: string): Promise<string[]> throws IoError {
  const resolver = new Resolver();
  return await resolver.resolve4(hostname);
}

export async function resolve6(hostname: string): Promise<string[]> throws IoError {
  const resolver = new Resolver();
  return await resolver.resolve6(hostname);
}

export async function resolveMx(hostname: string): Promise<MxRecord[]> throws IoError {
  const resolver = new Resolver();
  return await resolver.resolveMx(hostname);
}

export async function resolveTxt(hostname: string): Promise<string[][]> throws IoError {
  const resolver = new Resolver();
  return await resolver.resolveTxt(hostname);
}

export async function resolveSrv(hostname: string): Promise<SrvRecord[]> throws IoError {
  const resolver = new Resolver();
  return await resolver.resolveSrv(hostname);
}

export async function resolveCname(hostname: string): Promise<string[]> throws IoError {
  const resolver = new Resolver();
  return await resolver.resolveCname(hostname);
}
