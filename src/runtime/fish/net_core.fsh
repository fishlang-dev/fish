// Pure-Fish POSIX TCP/UDP socket runtime core.
//
// Comptime target branches handle macOS vs Linux `struct sockaddr_in` layout
// (macOS: sin_len: u8, sin_family: u8; Linux: sin_family: u16) and SOL_SOCKET /
// SO_REUSEADDR constants.
import { target } from "std:build";

declare function socket(domain: i32, sockType: i32, protocol: i32): i32;
declare function setsockopt(
  fd: i32,
  level: i32,
  optname: i32,
  optval: Ptr<u8>,
  optlen: u32,
): i32;
declare function bind(fd: i32, addr: Ptr<u8>, addrlen: u32): i32;
declare function listen(fd: i32, backlog: i32): i32;
declare function accept(fd: i32, addr: MutPtr<u8>, addrlen: MutPtr<u32>): i32;
declare function connect(fd: i32, addr: Ptr<u8>, addrlen: u32): i32;
declare function send(fd: i32, buf: Ptr<u8>, len: usize, flags: i32): isize;
declare function recv(fd: i32, buf: MutPtr<u8>, len: usize, flags: i32): isize;
declare function shutdown(fd: i32, how: i32): i32;
declare function getsockname(
  fd: i32,
  addr: MutPtr<u8>,
  addrlen: MutPtr<u32>,
): i32;
declare function close(fd: i32): i32;
declare function fcntl(fd: i32, cmd: i32, ...args: CVarArgs): i32;
declare function __error(): MutPtr<i32>;
declare function __errno_location(): MutPtr<i32>;

const POSIX_EINTR: i32 = 4;

function netLastErrno(): i32 {
  if (comptime target.os === "macos") {
    return unsafe { __error().read() };
  } else {
    return unsafe { __errno_location().read() };
  }
}

// ============================================================================
// POSIX Socket Constants
// ============================================================================

export const NET_AF_INET: i32 = 2;
export const NET_SOCK_STREAM: i32 = 1;
export const NET_SOCK_DGRAM: i32 = 2;

export const NET_SHUT_RD: i32 = 0;
export const NET_SHUT_WR: i32 = 1;
export const NET_SHUT_RDWR: i32 = 2;

export const SOCKADDR_IN_SIZE: usize = 16;

const F_GETFD: i32 = 1;
const F_SETFD: i32 = 2;
const FD_CLOEXEC: i32 = 1;

export function osSolSocket(): i32 {
  if (comptime target.os === "macos") {
    return 0xffff;
  } else {
    return 1;
  }
}

export function osSoReuseAddr(): i32 {
  if (comptime target.os === "macos") {
    return 0x0004;
  } else {
    return 2;
  }
}

export function osSoReusePort(): i32 {
  if (comptime target.os === "macos") {
    return 0x0200;
  } else {
    return 15;
  }
}

function setSocketCloexec(fd: i32): void {
  if (fd < 0) return;
  const flags = unsafe { fcntl(fd, F_GETFD) };
  if (flags >= 0) {
    unsafe { fcntl(fd, F_SETFD, flags | FD_CLOEXEC); }
  }
}

// ============================================================================
// sockaddr_in Packing & Unpacking (macOS vs Linux)
// ============================================================================

export type SockaddrInInfo = {
  family: u16;
  ip0: u8;
  ip1: u8;
  ip2: u8;
  ip3: u8;
  port: u16;
};

export function packSockaddrIn(
  buf: Mut<u8[]>,
  ip0: u8,
  ip1: u8,
  ip2: u8,
  ip3: u8,
  port: u16,
): void {
  for (let i: usize = 0; i < SOCKADDR_IN_SIZE; i += 1) {
    buf[i] = 0 as u8;
  }
  if (comptime target.os === "macos") {
    // macOS struct sockaddr_in: { u8 sin_len; u8 sin_family; u16 sin_port; u32 sin_addr; u8 sin_zero[8]; }
    buf[0] = SOCKADDR_IN_SIZE as u8;
    buf[1] = NET_AF_INET as u8;
  } else {
    // Linux struct sockaddr_in: { u16 sin_family; u16 sin_port; u32 sin_addr; u8 sin_zero[8]; }
    buf[0] = (NET_AF_INET & 0xff) as u8;
    buf[1] = ((NET_AF_INET >> 8) & 0xff) as u8;
  }
  // Network byte order (big-endian) port and IPv4 address.
  buf[2] = ((port >> 8) & 0xff) as u8;
  buf[3] = (port & 0xff) as u8;
  buf[4] = ip0;
  buf[5] = ip1;
  buf[6] = ip2;
  buf[7] = ip3;
}

export function unpackSockaddrIn(buf: Ref<u8[]>): SockaddrInInfo {
  let family: u16;
  if (comptime target.os === "macos") {
    family = buf[1]! as u16;
  } else {
    family = (buf[0]! as u16) | ((buf[1]! as u16) << 8);
  }
  const port = (((buf[2]! as u16) << 8) | (buf[3]! as u16)) as u16;
  return {
    family,
    ip0: buf[4]!,
    ip1: buf[5]!,
    ip2: buf[6]!,
    ip3: buf[7]!,
    port,
  };
}

export function parseIpv4(ip: string): u8[] | undefined {
  const parts = ip.split(".");
  if (parts.length !== 4) return undefined;
  let octets: u8[] = new Array<u8>(4).fill(0 as u8);
  for (let i: usize = 0; i < 4; i += 1) {
    const s = parts[i]!;
    if (s.length === 0 || s.length > 3) return undefined;
    let val: i32 = 0;
    for (let j: usize = 0; j < s.length; j += 1) {
      const ch = s.charCodeAt(j) as i32;
      if (ch < 48 || ch > 57) return undefined;
      val = val * 10 + (ch - 48);
    }
    if (val < 0 || val > 255) return undefined;
    octets[i] = val as u8;
  }
  return octets;
}

function packU32LE(v: i32): u8[] {
  let out: u8[] = new Array<u8>(4).fill(0 as u8);
  const u = v as u32;
  out[0] = (u & 0xff) as u8;
  out[1] = ((u >> 8) & 0xff) as u8;
  out[2] = ((u >> 16) & 0xff) as u8;
  out[3] = ((u >> 24) & 0xff) as u8;
  return out;
}

// ============================================================================
// High-Level Fish Socket Operations
// ============================================================================

export function netSocketTcp(): i32 {
  const fd = unsafe { socket(NET_AF_INET, NET_SOCK_STREAM, 0) };
  if (fd >= 0) setSocketCloexec(fd);
  return fd;
}

export function netSocketUdp(): i32 {
  const fd = unsafe { socket(NET_AF_INET, NET_SOCK_DGRAM, 0) };
  if (fd >= 0) setSocketCloexec(fd);
  return fd;
}

export function netSetReuseAddr(fd: i32, enable: boolean): boolean {
  if (fd < 0) return false;
  let val = packU32LE(enable ? 1 : 0);
  return (
    unsafe {
      setsockopt(fd, osSolSocket(), osSoReuseAddr(), ptrOf(val[0]), 4 as u32)
    } === 0
  );
}

export function netBindIpv4(fd: i32, ip: string, port: u16): boolean {
  if (fd < 0) return false;
  const octets = parseIpv4(ip);
  if (octets === undefined) return false;
  let addr: u8[] = new Array<u8>(SOCKADDR_IN_SIZE).fill(0 as u8);
  packSockaddrIn(addr, octets![0]!, octets![1]!, octets![2]!, octets![3]!, port);
  return unsafe { bind(fd, ptrOf(addr[0]), SOCKADDR_IN_SIZE as u32) } === 0;
}

export function netListen(fd: i32, backlog: i32 = 128): boolean {
  if (fd < 0) return false;
  const clamped = backlog > 0 ? backlog : 1;
  return unsafe { listen(fd, clamped) } === 0;
}

export function netLocalPort(fd: i32): i32 {
  if (fd < 0) return -1;
  let addr: u8[] = new Array<u8>(SOCKADDR_IN_SIZE).fill(0 as u8);
  let lenBuf: u32[] = [SOCKADDR_IN_SIZE as u32];
  const rc = unsafe {
    getsockname(fd, mutPtrOf(addr[0]), mutPtrOf(lenBuf[0]))
  };
  if (rc !== 0) return -1;
  const info = unpackSockaddrIn(addr);
  return info.port as i32;
}

export function netAccept(fd: i32): i32 {
  if (fd < 0) return -1;
  let addr: u8[] = new Array<u8>(SOCKADDR_IN_SIZE).fill(0 as u8);
  let lenBuf: u32[] = [SOCKADDR_IN_SIZE as u32];
  while (true) {
    lenBuf[0] = SOCKADDR_IN_SIZE as u32;
    const client = unsafe {
      accept(fd, mutPtrOf(addr[0]), mutPtrOf(lenBuf[0]))
    };
    if (client < 0 && netLastErrno() === POSIX_EINTR) continue;
    if (client >= 0) setSocketCloexec(client);
    return client;
  }
}

export function netConnectIpv4(fd: i32, ip: string, port: u16): boolean {
  if (fd < 0) return false;
  const octets = parseIpv4(ip);
  if (octets === undefined) return false;
  let addr: u8[] = new Array<u8>(SOCKADDR_IN_SIZE).fill(0 as u8);
  packSockaddrIn(addr, octets![0]!, octets![1]!, octets![2]!, octets![3]!, port);
  while (true) {
    const rc = unsafe { connect(fd, ptrOf(addr[0]), SOCKADDR_IN_SIZE as u32) };
    if (rc < 0 && netLastErrno() === POSIX_EINTR) continue;
    return rc === 0;
  }
}

export function netSend(fd: i32, data: Ref<u8[]>, offset: usize, len: usize): i64 {
  if (fd < 0) return -1;
  if (len === 0 || data.length === 0 || offset >= data.length) return 0;
  const avail = data.length - offset;
  const limit = len < avail ? len : avail;
  while (true) {
    const n = unsafe { send(fd, ptrOf(data[offset]), limit, 0) } as i64;
    if (n < 0 && netLastErrno() === POSIX_EINTR) continue;
    return n;
  }
}

export function netRecv(fd: i32, buf: Mut<u8[]>, maxLen: usize): i64 {
  if (fd < 0) return -1;
  if (maxLen === 0 || buf.length === 0) return 0;
  const limit = maxLen < buf.length ? maxLen : buf.length;
  while (true) {
    const n = unsafe { recv(fd, mutPtrOf(buf[0]), limit, 0) } as i64;
    if (n < 0 && netLastErrno() === POSIX_EINTR) continue;
    return n;
  }
}

export function netShutdown(fd: i32, how: i32): boolean {
  if (fd < 0) return false;
  if (how < NET_SHUT_RD || how > NET_SHUT_RDWR) return false;
  return unsafe { shutdown(fd, how) } === 0;
}

export function netClose(fd: i32): boolean {
  if (fd < 0) return false;
  return unsafe { close(fd) } === 0;
}

// ============================================================================
// Flat C-ABI Helpers (called by src/runtime/fish/net.fsh)
// ============================================================================

export function rtNetSocket(domain: i32, sockType: i32, protocol: i32): i32 {
  if (domain <= 0 || sockType <= 0 || protocol < 0) return -1;
  const fd = unsafe { socket(domain, sockType, protocol) };
  if (fd >= 0) setSocketCloexec(fd);
  return fd;
}

export function rtNetSetReuseAddr(fd: i32, enable: i32): i32 {
  return netSetReuseAddr(fd, enable !== 0) ? 0 : -1;
}

export function rtNetBindIpv4(fd: i32, ipU32Host: u32, port: u16): i32 {
  if (fd < 0) return -1;
  let addr: u8[] = new Array<u8>(SOCKADDR_IN_SIZE).fill(0 as u8);
  const ip0 = ((ipU32Host >> 24) & 0xff) as u8;
  const ip1 = ((ipU32Host >> 16) & 0xff) as u8;
  const ip2 = ((ipU32Host >> 8) & 0xff) as u8;
  const ip3 = (ipU32Host & 0xff) as u8;
  packSockaddrIn(addr, ip0, ip1, ip2, ip3, port);
  return unsafe { bind(fd, ptrOf(addr[0]), SOCKADDR_IN_SIZE as u32) };
}

export function rtNetListen(fd: i32, backlog: i32): i32 {
  if (fd < 0 || backlog <= 0) return -1;
  return unsafe { listen(fd, backlog) };
}

export function rtNetLocalPort(fd: i32): i32 {
  return netLocalPort(fd);
}

export function rtNetAccept(fd: i32): i32 {
  return netAccept(fd);
}

export function rtNetConnectIpv4(fd: i32, ipU32Host: u32, port: u16): i32 {
  if (fd < 0) return -1;
  let addr: u8[] = new Array<u8>(SOCKADDR_IN_SIZE).fill(0 as u8);
  const ip0 = ((ipU32Host >> 24) & 0xff) as u8;
  const ip1 = ((ipU32Host >> 16) & 0xff) as u8;
  const ip2 = ((ipU32Host >> 8) & 0xff) as u8;
  const ip3 = (ipU32Host & 0xff) as u8;
  packSockaddrIn(addr, ip0, ip1, ip2, ip3, port);
  while (true) {
    const rc = unsafe { connect(fd, ptrOf(addr[0]), SOCKADDR_IN_SIZE as u32) };
    if (rc < 0 && netLastErrno() === POSIX_EINTR) continue;
    return rc;
  }
}

export function rtNetSend(fd: i32, buf: Ptr<u8>, len: i64, flags: i32): i64 {
  if (fd < 0 || len < 0) return -1;
  if (len === 0) return 0;
  if (unsafe { buf.isNull() }) return -1;
  while (true) {
    const n = unsafe { send(fd, buf, len as usize, flags) } as i64;
    if (n < 0 && netLastErrno() === POSIX_EINTR) continue;
    return n;
  }
}

export function rtNetRecv(fd: i32, buf: MutPtr<u8>, len: i64, flags: i32): i64 {
  if (fd < 0 || len < 0) return -1;
  if (len === 0) return 0;
  if (unsafe { buf.isNull() }) return -1;
  while (true) {
    const n = unsafe { recv(fd, buf, len as usize, flags) } as i64;
    if (n < 0 && netLastErrno() === POSIX_EINTR) continue;
    return n;
  }
}

export function rtNetShutdown(fd: i32, how: i32): i32 {
  if (fd < 0 || how < NET_SHUT_RD || how > NET_SHUT_RDWR) return -1;
  return unsafe { shutdown(fd, how) };
}

export function rtNetClose(fd: i32): i32 {
  if (fd < 0) return -1;
  return unsafe { close(fd) };
}
