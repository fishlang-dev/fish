// Flat C-ABI entry points for the pure-Fish POSIX socket runtime unit,
// compiled as a standalone runtime object (`--lib --runtime-unit-obj --emit-obj`)
// when selected via `--runtime-unit net=fish`.
import {
  rtNetAccept,
  rtNetBindIpv4,
  rtNetClose,
  rtNetConnectIpv4,
  rtNetListen,
  rtNetLocalPort,
  rtNetRecv,
  rtNetSend,
  rtNetSetReuseAddr,
  rtNetShutdown,
  rtNetSocket,
} from "./net_core.fsh";

export function fsh_fish_net_socket(
  domain: i32,
  sockType: i32,
  protocol: i32,
): i32 {
  return rtNetSocket(domain, sockType, protocol);
}

export function fsh_fish_net_set_reuseaddr(fd: i32, enable: i32): i32 {
  return rtNetSetReuseAddr(fd, enable);
}

export function fsh_fish_net_bind_ipv4(
  fd: i32,
  ipU32Host: u32,
  port: u16,
): i32 {
  return rtNetBindIpv4(fd, ipU32Host, port);
}

export function fsh_fish_net_listen(fd: i32, backlog: i32): i32 {
  return rtNetListen(fd, backlog);
}

export function fsh_fish_net_local_port(fd: i32): i32 {
  return rtNetLocalPort(fd);
}

export function fsh_fish_net_accept(fd: i32): i32 {
  return rtNetAccept(fd);
}

export function fsh_fish_net_connect_ipv4(
  fd: i32,
  ipU32Host: u32,
  port: u16,
): i32 {
  return rtNetConnectIpv4(fd, ipU32Host, port);
}

export function fsh_fish_net_send(
  fd: i32,
  buf: Ptr<u8>,
  len: i64,
  flags: i32,
): i64 {
  return rtNetSend(fd, buf, len, flags);
}

export function fsh_fish_net_recv(
  fd: i32,
  buf: MutPtr<u8>,
  len: i64,
  flags: i32,
): i64 {
  return rtNetRecv(fd, buf, len, flags);
}

export function fsh_fish_net_shutdown(fd: i32, how: i32): i32 {
  return rtNetShutdown(fd, how);
}

export function fsh_fish_net_close(fd: i32): i32 {
  return rtNetClose(fd);
}
