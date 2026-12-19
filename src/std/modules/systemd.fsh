// systemd's service protocol, imported as std:systemd: sd_notify's messages and the watchdog.
// Socket activation needs nothing from here: TcpListener.bind, UnixListener.bind and serve take
// the listener systemd passed through LISTEN_FDS for the address they ask for.
import { env, pid } from "std:process";

declare function fsh_rt_sd_notify(state: Ptr<u8>): i64;
declare function fsh_rt_errno_words(
  number: i64,
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): void;

// Sends state, newline-separated assignments such as "READY=1\nSTATUS=serving", to the service
// manager; false when the process wasn't started with a NOTIFY_SOCKET to send to.
export function notify(state: string): boolean throws IoError {
  const failed = unsafe { fsh_rt_sd_notify(cString(state)) };
  if (failed === -1) return false;
  if (failed === 0) return true;
  let code: u8[] = new Array(32).fill(0 as u8);
  let text: u8[] = new Array(200).fill(0 as u8);
  unsafe {
    fsh_rt_errno_words(failed, mutPtrOf(code[0]), 32, mutPtrOf(text[0]), 200);
  }
  const name = unsafe { fromCString(ptrOf(code[0])) };
  let e = new IoError(
    name +
      ": " +
      unsafe { fromCString(ptrOf(text[0])) } +
      ", sendto '" +
      (env("NOTIFY_SOCKET") ?? "") +
      "'",
  );
  e.code = name;
  e.syscall = "sendto";
  throw e;
}

// Tells the service manager start-up is finished, as a Type=notify service must.
export function ready(): boolean throws IoError {
  return notify("READY=1");
}

// Tells the service manager the service is reloading its configuration; ready() says it is done.
export function reloading(): boolean throws IoError {
  return notify("RELOADING=1");
}

// Tells the service manager the service is shutting down.
export function stopping(): boolean throws IoError {
  return notify("STOPPING=1");
}

// A line of free text systemctl status shows for the service.
export function status(text: string): boolean throws IoError {
  return notify("STATUS=" + text);
}

// The watchdog's keep-alive ping, due within each watchdogInterval().
export function watchdog(): boolean throws IoError {
  return notify("WATCHDOG=1");
}

// How often the service manager expects watchdog(), in milliseconds: WATCHDOG_USEC when it is
// meant for this process, or 0 when the watchdog is off. Pinging at half of it is customary.
export function watchdogInterval(): i64 {
  const owner = env("WATCHDOG_PID");
  if (owner !== null && owner !== String(pid())) return 0;
  const usec = env("WATCHDOG_USEC") ?? "";
  if (!/^[0-9]{1,18}$/.test(usec)) return 0;
  const n = parseInt(usec) ?? 0;
  return n === 0 ? 0 : Math.max(1, n / 1000);
}
