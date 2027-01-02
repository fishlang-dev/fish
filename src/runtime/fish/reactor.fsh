// Flat C-ABI entry points for the pure-Fish I/O reactor and signal runtime unit,
// compiled as a standalone runtime object (`--lib --runtime-unit-obj --emit-obj`) when
// selected via `--runtime-unit reactor=fish`.
import {
  rtKill,
  rtReactorBackend,
  rtReactorClose,
  rtReactorDeregister,
  rtReactorModify,
  rtReactorNew,
  rtReactorPoll,
  rtReactorRegister,
  rtReactorSignalCount,
  rtReactorSignalRegister,
  rtReactorSignalUnregister,
  rtReactorTimerAdd,
  rtReactorTimerCancel,
  rtReactorWake,
} from "./reactor_core.fsh";

export function fsh_fish_reactor_backend(): i32 {
  return rtReactorBackend();
}

export function fsh_fish_reactor_new(maxEvents: i32): i64 {
  return rtReactorNew(maxEvents);
}

export function fsh_fish_reactor_close(handle: i64): void {
  rtReactorClose(handle);
}

export function fsh_fish_reactor_register(
  handle: i64,
  fd: i32,
  interests: i32,
  token: i64,
): i32 {
  return rtReactorRegister(handle, fd, interests, token);
}

export function fsh_fish_reactor_modify(
  handle: i64,
  fd: i32,
  interests: i32,
  token: i64,
): i32 {
  return rtReactorModify(handle, fd, interests, token);
}

export function fsh_fish_reactor_deregister(handle: i64, fd: i32): i32 {
  return rtReactorDeregister(handle, fd);
}

export function fsh_fish_reactor_wake(handle: i64): i32 {
  return rtReactorWake(handle);
}

export function fsh_fish_reactor_timer_add(
  handle: i64,
  delayMs: i64,
  intervalMs: i64,
  token: i64,
): i64 {
  return rtReactorTimerAdd(handle, delayMs, intervalMs, token);
}

export function fsh_fish_reactor_timer_cancel(
  handle: i64,
  timerId: i64,
): i32 {
  return rtReactorTimerCancel(handle, timerId);
}

export function fsh_fish_reactor_signal_register(
  handle: i64,
  sig: i32,
): i32 {
  return rtReactorSignalRegister(handle, sig);
}

export function fsh_fish_reactor_signal_unregister(
  handle: i64,
  sig: i32,
): i32 {
  return rtReactorSignalUnregister(handle, sig);
}

export function fsh_fish_reactor_signal_count(handle: i64, sig: i32): i64 {
  return rtReactorSignalCount(handle, sig);
}

export function fsh_fish_reactor_poll(
  handle: i64,
  timeoutMs: i64,
  outFds: MutPtr<i32>,
  outTokens: MutPtr<i64>,
  outFlags: MutPtr<i32>,
  cap: i32,
): i32 {
  return rtReactorPoll(handle, timeoutMs, outFds, outTokens, outFlags, cap);
}

export function fsh_fish_kill(pid: i64, sig: i64): i64 {
  return rtKill(pid, sig);
}
