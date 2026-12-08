// case: systemd_activation_tcp
// A bind on the port of a listener systemd passed through LISTEN_FDS takes it in place of making a
// socket, which would find the port in use, and serves on it; the variables are unset once read.
// LISTEN_FDS counts past the descriptor the first listener got: only a listening socket on the
// asked port is taken.
// expect: adopted true true
// expect: got hi
async function main(): Promise<void> throws IoError {
  const first = await TcpListener.bind("127.0.0.1", 0);
  const port = first.port;
  process.env.LISTEN_PID = String(process.pid);
  process.env.LISTEN_FDS = "60";
  const activated = await TcpListener.bind("127.0.0.1", port);
  console.log("adopted", activated.port === port, process.env.LISTEN_FDS === undefined && process.env.LISTEN_PID === undefined);
  const client = await TcpStream.connect("127.0.0.1", port);
  const server = await activated.accept();
  await client.write(new TextEncoder().encode("hi"));
  const got = await server.read(10);
  console.log("got", new TextDecoder().decode(got));
}
// case: systemd_activation_other_pid
// LISTEN_FDS meant for another process is ignored, and unset all the same.
// expect: EADDRINUSE true
async function main(): Promise<void> throws IoError {
  const first = await TcpListener.bind("127.0.0.1", 0);
  process.env.LISTEN_PID = String(process.pid + 1);
  process.env.LISTEN_FDS = "60";
  try {
    await TcpListener.bind("127.0.0.1", first.port);
    console.log("bound");
  } catch (e) {
    console.log(e.code, process.env.LISTEN_FDS === undefined);
  }
}
// case: systemd_activation_unix
// A unix socket systemd passed is taken by a bind on its path, where a new socket would find the
// file already there.
// expect: adopted unix
import { mkdtempSync, rmSync } from "node:fs";

async function main(): Promise<void> throws IoError {
  const dir = mkdtempSync("/tmp/fish-sd-");
  const path = dir + "/s.sock";
  const _first = await UnixListener.bind(path);
  process.env.LISTEN_PID = String(process.pid);
  process.env.LISTEN_FDS = "60";
  try {
    const _activated = await UnixListener.bind(path);
    console.log("adopted unix");
  } catch (e) {
    console.log(e.message);
  }
  rmSync(dir, { recursive: true });
}
// case: systemd_notify_none
// With no NOTIFY_SOCKET, as when not run by systemd, notify sends nothing and says so.
// expect: false false 0
import { ready, watchdog, watchdogInterval } from "std:systemd";

function main(): void throws IoError {
  delete process.env.NOTIFY_SOCKET;
  delete process.env.WATCHDOG_USEC;
  console.log(ready(), watchdog(), watchdogInterval());
}
// case: systemd_notify
// Each message is one datagram on the socket NOTIFY_SOCKET names, here a fake service manager's
// bound through libc; a socket nobody listens on is an IoError.
// expect: true READY=1
// expect: true "STATUS=serving\nMAINPID=7"
// expect: true WATCHDOG=1
// expect: STOPPING=1
// expect: RELOADING=1
// expect: ENOENT sendto
import { notify, ready, reloading, status, stopping, watchdog } from "std:systemd";
import { mkdtempSync, rmSync } from "node:fs";

declare function socket(domain: i32, type: i32, protocol: i32): i32;
declare function bind(fd: i32, address: Ptr<u8>, size: u32): i32;
declare function recv(fd: i32, buffer: MutPtr<u8>, size: usize, flags: i32): isize;
declare function close(fd: i32): i32;

// A unix datagram socket bound at path: sockaddr_un is a length byte then a family byte on macOS,
// and a two-byte family on Linux.
function fakeManager(path: string): i32 {
  let address: u8[] = new Array(106).fill(0 as u8);
  if (process.platform === "darwin") {
    address[0] = 106;
    address[1] = 1;
  } else address[0] = 1;
  const bytes = new TextEncoder().encode(path);
  for (let i = 0; i < bytes.length; i++) address[2 + i] = bytes[i];
  const fd = unsafe { socket(1, 2, 0) };
  if (unsafe { bind(fd, ptrOf(address[0]), 106) } !== 0) console.log("can't bind the fake notify socket");
  return fd;
}

function received(fd: i32): string {
  let out: u8[] = new Array(256).fill(0 as u8);
  const n = unsafe { recv(fd, mutPtrOf(out[0]), 256, 0) };
  return new TextDecoder().decode(out.slice(0, n as i64));
}

function main(): void throws IoError {
  const dir = mkdtempSync("/tmp/fish-sd-");
  const path = dir + "/notify";
  const fd = fakeManager(path);
  process.env.NOTIFY_SOCKET = path;
  console.log(ready(), received(fd));
  console.log(status("serving\nMAINPID=7"), JSON.stringify(received(fd)));
  console.log(watchdog(), received(fd));
  stopping();
  console.log(received(fd));
  reloading();
  console.log(received(fd));
  process.env.NOTIFY_SOCKET = dir + "/gone";
  try {
    notify("READY=1");
  } catch (e) {
    console.log(e.code, e.syscall);
  }
  unsafe { close(fd) };
  rmSync(dir, { recursive: true });
}
// case: systemd_watchdog_interval
// WATCHDOG_USEC in milliseconds, unless WATCHDOG_PID names another process.
// expect: 30000 30000 0 0
import { watchdogInterval } from "std:systemd";

function main(): void {
  process.env.WATCHDOG_USEC = "30000000";
  const unset = watchdogInterval();
  process.env.WATCHDOG_PID = String(process.pid);
  const mine = watchdogInterval();
  process.env.WATCHDOG_PID = "1";
  const other = watchdogInterval();
  delete process.env.WATCHDOG_PID;
  process.env.WATCHDOG_USEC = "soon";
  console.log(unset, mine, other, watchdogInterval());
}
