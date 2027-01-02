// Unit tests for the pure-Fish I/O reactor and signal runtime unit
// (src/runtime/fish/reactor_core.fsh & src/runtime/fish/reactor.fsh).
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, rmSync, statSync } from "std:fs";
import { tmpdir } from "std:os";
import { join, resolve } from "std:path";
import {
  fsh_fish_kill,
  fsh_fish_reactor_backend,
  fsh_fish_reactor_close,
  fsh_fish_reactor_deregister,
  fsh_fish_reactor_modify,
  fsh_fish_reactor_new,
  fsh_fish_reactor_poll,
  fsh_fish_reactor_register,
  fsh_fish_reactor_signal_count,
  fsh_fish_reactor_signal_register,
  fsh_fish_reactor_signal_unregister,
  fsh_fish_reactor_timer_add,
  fsh_fish_reactor_timer_cancel,
  fsh_fish_reactor_wake,
} from "../../src/runtime/fish/reactor.fsh";
import {
  BACKEND_EPOLL,
  BACKEND_KQUEUE,
  EVENT_READABLE,
  EVENT_SIGNAL,
  EVENT_TIMER,
  EVENT_WAKE,
  EVENT_WRITABLE,
  FishReactor,
  INTEREST_ONESHOT,
  INTEREST_READ,
  INTEREST_WRITE,
  MAX_EVENTS_CAP,
  MAX_FD,
  packEpollEvent,
  packKevent,
  packTimespec,
  reactorBackendId,
  reactorBackendName,
  readU32LE,
  rtKill,
  setNonblocking,
  setSigBit,
  SIG_KILL,
  sigStop,
  sigUsr1,
  sigUsr2,
} from "../../src/runtime/fish/reactor_core.fsh";
import {
  isKnownRuntimeUnit,
  parseRuntimeUnitFlags,
  resolveRuntimeUnitBackend,
} from "../../src/runtime_units.fsh";

declare function pipe(fds: MutPtr<i32>): i32;
declare function close(fd: i32): i32;
declare function read(fd: i32, buf: MutPtr<u8>, count: i64): i64;
declare function write(fd: i32, data: Ptr<u8>, length: usize): isize;

function makePipe(): { rfd: i32; wfd: i32 } {
  let fds: i32[] = [0, 0];
  const r = unsafe { pipe(mutPtrOf(fds[0])) };
  assert(r === 0, `pipe() failed with ${String(r)}`);
  assert(setNonblocking(fds[0]!), "setNonblocking(rfd) must succeed");
  assert(setNonblocking(fds[1]!), "setNonblocking(wfd) must succeed");
  return { rfd: fds[0]!, wfd: fds[1]! };
}

// ============================================================================
// 1. Live OS Pipe Read/Write Readiness, Modify, Oneshot, and Deregister
// ============================================================================

test("1a. Live OS pipe read/write readiness, modify, oneshot, and deregister", () => {
  const reactor = new FishReactor(64);
  assert(reactor.isOpen(), "reactor must open cleanly");
  const backend = reactor.backend();
  assert(
    backend === "kqueue" || backend === "epoll",
    `expected kqueue or epoll backend, got ${backend}`,
  );

  const { rfd, wfd } = makePipe();
  try {
    // Register read end; non-blocking poll before write must return 0 events.
    assert(
      reactor.register(rfd, INTEREST_READ, 1001),
      "register(rfd, READ) must succeed",
    );
    assert(reactor.registeredCount() === 1, "registeredCount must be 1");

    const before = reactor.poll(0);
    assert(
      before.length === 0,
      `expected 0 events before pipe write, got ${String(before.length)}`,
    );

    // Write 4 bytes to write end -> poll must report readable on rfd with token 1001.
    let payload: u8[] = [70 as u8, 73 as u8, 83 as u8, 72 as u8]; // "FISH"
    const written = unsafe { write(wfd, ptrOf(payload[0]), 4) } as i64;
    assert(written === 4, `expected write of 4 bytes, got ${String(written)}`);

    const ready = reactor.poll(500);
    assert(ready.length >= 1, "poll must return readable event after write");
    let sawRead = false;
    for (let i: usize = 0; i < ready.length; i += 1) {
      if (
        ready[i]!.kind === "io" &&
        ready[i]!.fd === rfd &&
        ready[i]!.token === 1001 &&
        (ready[i]!.flags & EVENT_READABLE) !== 0
      ) {
        sawRead = true;
      }
    }
    assert(sawRead, "expected EVENT_READABLE on rfd with token 1001");

    // Drain the pipe and verify payload bytes.
    let recv: u8[] = new Array<u8>(8).fill(0 as u8);
    const got = unsafe { read(rfd, mutPtrOf(recv[0]), 8) };
    assert(got === 4, `expected read of 4 bytes, got ${String(got)}`);
    assert(
      recv[0]! === (70 as u8) &&
        recv[1]! === (73 as u8) &&
        recv[2]! === (83 as u8) &&
        recv[3]! === (72 as u8),
      "pipe payload bytes must match",
    );

    // Register write end for WRITE readiness (with modify changing token).
    assert(
      reactor.register(wfd, INTEREST_WRITE, 2001),
      "register(wfd, WRITE) must succeed",
    );
    assert(
      reactor.modify(wfd, INTEREST_WRITE, 2002),
      "modify(wfd, WRITE, 2002) must succeed",
    );
    assert(reactor.registeredCount() === 2, "registeredCount must be 2");

    const wEvents = reactor.poll(500);
    let sawWrite = false;
    for (let i: usize = 0; i < wEvents.length; i += 1) {
      if (
        wEvents[i]!.kind === "io" &&
        wEvents[i]!.fd === wfd &&
        wEvents[i]!.token === 2002 &&
        (wEvents[i]!.flags & EVENT_WRITABLE) !== 0
      ) {
        sawWrite = true;
      }
    }
    assert(sawWrite, "expected EVENT_WRITABLE on wfd with updated token 2002");

    // Deregister write end and switch read end to ONESHOT.
    assert(reactor.deregister(wfd), "deregister(wfd) must succeed");
    assert(!reactor.deregister(wfd), "second deregister(wfd) must return false");
    assert(
      reactor.modify(rfd, INTEREST_READ | INTEREST_ONESHOT, 3003),
      "modify(rfd, READ|ONESHOT) must succeed",
    );
    assert(reactor.registeredCount() === 1, "registeredCount must be 1");

    // Write 1 byte: oneshot fires once and auto-removes rfd from registrations.
    const w2 = unsafe { write(wfd, ptrOf(payload[0]), 1) } as i64;
    assert(w2 === 1, "write 1 byte for oneshot");
    const osEvents = reactor.poll(500);
    let sawOneshot = false;
    for (let i: usize = 0; i < osEvents.length; i += 1) {
      if (
        osEvents[i]!.kind === "io" &&
        osEvents[i]!.fd === rfd &&
        osEvents[i]!.token === 3003
      ) {
        sawOneshot = true;
      }
    }
    assert(sawOneshot, "oneshot READ event must fire with token 3003");
    assert(
      reactor.registeredCount() === 0,
      "oneshot registration must be removed after firing",
    );
    unsafe { read(rfd, mutPtrOf(recv[0]), 8); }

    // Writing again after oneshot removal must produce no I/O events.
    unsafe { write(wfd, ptrOf(payload[0]), 1); }
    const afterDereg = reactor.poll(10);
    assert(
      afterDereg.length === 0,
      `expected 0 events after oneshot removal, got ${String(afterDereg.length)}`,
    );

    // Re-registering the same FD after oneshot fired must succeed and deliver readiness again.
    assert(
      reactor.register(rfd, INTEREST_READ | INTEREST_ONESHOT, 4004),
      "re-registering rfd after oneshot must succeed",
    );
    assert(reactor.registeredCount() === 1, "registeredCount must be 1 after re-register");
    const reEvents = reactor.poll(500);
    let sawReReg = false;
    for (let i: usize = 0; i < reEvents.length; i += 1) {
      if (
        reEvents[i]!.kind === "io" &&
        reEvents[i]!.fd === rfd &&
        reEvents[i]!.token === 4004 &&
        (reEvents[i]!.flags & EVENT_READABLE) !== 0
      ) {
        sawReReg = true;
      }
    }
    assert(sawReReg, "re-registered oneshot FD must fire with token 4004");
    assert(
      reactor.registeredCount() === 0,
      "re-registered oneshot FD must be removed after firing",
    );
    unsafe { read(rfd, mutPtrOf(recv[0]), 8); }
  } finally {
    reactor.close();
    reactor.close(); // Idempotent double-close.
    assert(!reactor.isOpen(), "reactor must report closed");
    unsafe {
      close(rfd);
      close(wfd);
    }
  }
});

// ============================================================================
// 2. Timers: Ordering, Cancellation, Repeating, and Timeout Expiry
// ============================================================================

test("2a. Timers fire in deadline order, honor cancellation, repeat, and respect timeout", () => {
  const reactor = new FishReactor(64);
  try {
    // Poll timeout expiry with no events.
    const t0 = performance.now();
    const empty = reactor.poll(20);
    const elapsed = performance.now() - t0;
    assert(empty.length === 0, "poll with no events must return empty");
    assert(elapsed >= 10.0, `expected poll(20) to wait >= 10ms, waited ${String(elapsed)}ms`);

    // Schedule 3 staggered one-shot timers + 1 cancelled timer.
    const idLate = reactor.addTimer(60, 30);
    const idMid = reactor.addTimer(35, 20);
    const idCancel = reactor.addTimer(15, 999);
    const idEarly = reactor.addTimer(10, 10);
    assert(idLate > 0 && idMid > 0 && idCancel > 0 && idEarly > 0, "timer IDs must be > 0");
    assert(reactor.timerCount() === 4, "timerCount must be 4");

    assert(reactor.cancelTimer(idCancel), "cancelTimer must return true");
    assert(!reactor.cancelTimer(idCancel), "second cancelTimer must return false");
    assert(reactor.timerCount() === 3, "timerCount must be 3 after cancel");

    let firedTokens: i64[] = [];
    const deadline = performance.now() + 500.0;
    while (firedTokens.length < 3 && performance.now() < deadline) {
      const evs = reactor.poll(100);
      for (let i: usize = 0; i < evs.length; i += 1) {
        if (evs[i]!.kind === "timer") {
          assert(
            (evs[i]!.flags & EVENT_TIMER) !== 0,
            "timer event must carry EVENT_TIMER",
          );
          firedTokens.push(evs[i]!.token);
        }
      }
    }

    assert(
      firedTokens.length === 3,
      `expected 3 timer firings, got ${String(firedTokens.length)}`,
    );
    assert(
      firedTokens[0]! === 10 && firedTokens[1]! === 20 && firedTokens[2]! === 30,
      `expected timer order [10, 20, 30], got [${String(firedTokens[0]!)}, ${String(firedTokens[1]!)}, ${String(firedTokens[2]!)}]`,
    );
    assert(reactor.timerCount() === 0, "all one-shot timers must be cleared");

    // Repeating timer: fires at least twice, then stops after cancel.
    const repId = reactor.addRepeatingTimer(15, 777);
    assert(repId > 0, "repeating timer ID must be > 0");
    let repHits: i64 = 0;
    const repDeadline = performance.now() + 400.0;
    while (repHits < 2 && performance.now() < repDeadline) {
      const evs = reactor.poll(50);
      for (let i: usize = 0; i < evs.length; i += 1) {
        if (evs[i]!.kind === "timer" && evs[i]!.token === 777) {
          repHits += 1;
        }
      }
    }
    assert(repHits >= 2, `expected repeating timer to fire >= 2 times, got ${String(repHits)}`);
    assert(reactor.cancelTimer(repId), "cancel repeating timer must succeed");
    assert(reactor.timerCount() === 0, "timerCount must be 0 after cancel");
  } finally {
    reactor.close();
  }
});

// ============================================================================
// 3. Cross-Thread Wakeup
// ============================================================================

test("3a. Background task wakes a blocking reactor.poll() via ReactorWaker", async () => {
  const reactor = new FishReactor(32);
  try {
    const waker = reactor.waker();
    assert(!waker.isClosed(), "waker must be open");

    const sleeper = spawn(async () => {
      await new Promise<void>((resolve) => {
        setTimeout(() => {
          resolve();
        }, 25);
      });
      const ok = waker.wake();
      assert(ok, "waker.wake() must succeed");
    });

    const t0 = performance.now();
    const events = reactor.poll(2000);
    const waited = performance.now() - t0;
    try {
      await sleeper.join();
    } catch (_e) {
      assert(false, "sleeper task panicked");
    }

    let sawWake = false;
    for (let i: usize = 0; i < events.length; i += 1) {
      if (events[i]!.kind === "wake" && (events[i]!.flags & EVENT_WAKE) !== 0) {
        sawWake = true;
      }
    }
    assert(sawWake, "blocking poll must return EVENT_WAKE");
    assert(
      waited < 1000.0,
      `expected wake to interrupt 2000ms poll early, waited ${String(waited)}ms`,
    );
  } finally {
    reactor.close();
  }
});

test("3b. Concurrent ReactorWaker.wake() vs FishReactor.close() never races on closed FD", async () => {
  for (let iter: i32 = 0; iter < 16; iter += 1) {
    const reactor = new FishReactor(16);
    const waker = reactor.waker();
    const taskWaker = waker.clone();
    const wakerTask = spawn(async () => {
      for (let i: i32 = 0; i < 32; i += 1) {
        taskWaker.wake();
      }
    });
    reactor.close();
    try {
      await wakerTask.join();
    } catch (_e) {
      assert(false, "concurrent waker task panicked");
    }
    assert(waker.isClosed(), "waker must report closed after reactor.close()");
    assert(!waker.wake(), "wake() after close() must return false");
  }
});

// ============================================================================
// 4. Signal Delivery, Dispatch, and Handler Restoration
// ============================================================================

test("4a. OS signal delivery (SIGUSR1/SIGUSR2) and handler restoration", () => {
  const reactor = new FishReactor(32);
  const u1 = sigUsr1();
  const u2 = sigUsr2();
  try {
    // Reject uncatchable or out-of-range signals.
    assert(!reactor.registerSignal(0), "sig 0 must be rejected");
    assert(!reactor.registerSignal(-1), "negative sig must be rejected");
    assert(!reactor.registerSignal(999), "sig 999 must be rejected");
    assert(!reactor.registerSignal(SIG_KILL), "SIGKILL must be rejected");
    assert(!reactor.registerSignal(sigStop()), "SIGSTOP must be rejected");

    assert(reactor.registerSignal(u1), "registerSignal(SIGUSR1) must succeed");
    assert(reactor.registerSignal(u1), "duplicate registerSignal(SIGUSR1) is idempotent");
    assert(reactor.registerSignal(u2), "registerSignal(SIGUSR2) must succeed");

    // Raise SIGUSR1 twice and SIGUSR2 once against our own PID.
    const pid = process.pid as i64;
    assert(rtKill(pid, u1 as i64) === 0, "kill(pid, SIGUSR1) #1 must succeed");
    assert(rtKill(pid, u1 as i64) === 0, "kill(pid, SIGUSR1) #2 must succeed");
    assert(rtKill(pid, u2 as i64) === 0, "kill(pid, SIGUSR2) must succeed");

    let sawU1: i64 = 0;
    let sawU2: i64 = 0;
    const deadline = performance.now() + 500.0;
    while ((sawU1 < 2 || sawU2 < 1) && performance.now() < deadline) {
      const evs = reactor.poll(100);
      for (let i: usize = 0; i < evs.length; i += 1) {
        if (evs[i]!.kind === "signal") {
          assert(
            (evs[i]!.flags & EVENT_SIGNAL) !== 0,
            "signal event must have EVENT_SIGNAL",
          );
          if (evs[i]!.fd === u1) sawU1 += evs[i]!.count;
          if (evs[i]!.fd === u2) sawU2 += evs[i]!.count;
        }
      }
    }

    assert(sawU1 >= 2, `expected >= 2 SIGUSR1 deliveries, got ${String(sawU1)}`);
    assert(sawU2 >= 1, `expected >= 1 SIGUSR2 deliveries, got ${String(sawU2)}`);
    assert(
      reactor.signalCount(u1) >= 2,
      `expected signalCount(SIGUSR1) >= 2, got ${String(reactor.signalCount(u1))}`,
    );
    assert(
      reactor.signalCount(u2) >= 1,
      `expected signalCount(SIGUSR2) >= 1, got ${String(reactor.signalCount(u2))}`,
    );

    assert(reactor.unregisterSignal(u1), "unregisterSignal(SIGUSR1) must succeed");
    assert(
      !reactor.unregisterSignal(u1),
      "second unregisterSignal(SIGUSR1) must return false",
    );
    // SIGUSR2 remains registered and will be restored automatically by reactor.close().
  } finally {
    reactor.close();
  }
});

// ============================================================================
// 5. Struct Packing Helpers & Comptime Backend Identity
// ============================================================================

test("5a. Binary struct packing (kevent, epoll_event, timespec, sigset) and backend ID", () => {
  const bid = reactorBackendId();
  assert(
    bid === BACKEND_KQUEUE || bid === BACKEND_EPOLL,
    `unexpected backend id ${String(bid)}`,
  );
  assert(
    (bid === BACKEND_KQUEUE && reactorBackendName() === "kqueue") ||
      (bid === BACKEND_EPOLL && reactorBackendName() === "epoll"),
    "backend id and name must match",
  );

  // kevent packing (32 bytes LE).
  let kbuf: u8[] = new Array<u8>(32).fill(0 as u8);
  packKevent(kbuf, 0, 42 as u64, -1 as i16, 0x0001 as u16, 0x01000000 as u32, 7, 99);
  assert(kbuf[0]! === (42 as u8), "kevent ident low byte");
  assert(kbuf[8]! === (0xff as u8) && kbuf[9]! === (0xff as u8), "kevent filter -1");
  assert(kbuf[10]! === (1 as u8) && kbuf[11]! === (0 as u8), "kevent flags 0x0001");
  assert(readU32LE(kbuf, 12) === (0x01000000 as u32), "kevent fflags");
  assert(kbuf[16]! === (7 as u8), "kevent data");
  assert(kbuf[24]! === (99 as u8), "kevent udata");

  // timespec packing (16 bytes LE): 1500ms -> 1s, 500_000_000ns.
  let tbuf: u8[] = new Array<u8>(16).fill(0 as u8);
  packTimespec(tbuf, 1500);
  assert(tbuf[0]! === (1 as u8), "timespec tv_sec == 1");
  assert(readU32LE(tbuf, 8) === (500000000 as u32), "timespec tv_nsec == 500000000");

  // epoll_event packing.
  let ebuf: u8[] = new Array<u8>(16).fill(0 as u8);
  packEpollEvent(ebuf, 0, 0x0005 as u32, 123 as u64);
  assert(readU32LE(ebuf, 0) === (0x0005 as u32), "epoll events mask");

  // sigset bit packing (signal 10 -> bit 9 -> byte 1, mask 0x02).
  let sbuf: u8[] = new Array<u8>(128).fill(0 as u8);
  setSigBit(sbuf, 10);
  assert(sbuf[1]! === (2 as u8), "sigset bit 9 in byte 1");
});

// ============================================================================
// 6. C-ABI Exports, Invalid Handles / Bounds, Runtime Switch, and --emit-obj
// ============================================================================

test("6a. Flat C-ABI exports and invalid handle / bounds rejection", () => {
  const backend = fsh_fish_reactor_backend();
  assert(
    backend === BACKEND_KQUEUE || backend === BACKEND_EPOLL,
    "fsh_fish_reactor_backend must report kqueue or epoll",
  );

  // Invalid maxEvents bounds.
  assert(fsh_fish_reactor_new(0) === 0, "maxEvents=0 must fail");
  assert(fsh_fish_reactor_new(-1) === 0, "maxEvents=-1 must fail");
  assert(
    fsh_fish_reactor_new(MAX_EVENTS_CAP + 1) === 0,
    "maxEvents > MAX_EVENTS_CAP must fail",
  );

  // Invalid handle operations.
  let outFds: i32[] = [0, 0, 0, 0];
  let outTokens: i64[] = [0, 0, 0, 0];
  let outFlags: i32[] = [0, 0, 0, 0];
  assert(fsh_fish_reactor_register(0, 1, INTEREST_READ, 1) === 0, "handle 0 register");
  assert(fsh_fish_reactor_modify(999999, 1, INTEREST_READ, 1) === 0, "unknown handle modify");
  assert(fsh_fish_reactor_deregister(-1, 1) === 0, "negative handle deregister");
  assert(fsh_fish_reactor_wake(0) === 0, "handle 0 wake");
  assert(fsh_fish_reactor_timer_add(0, 10, 0, 1) === -1, "handle 0 timer_add");
  assert(fsh_fish_reactor_timer_cancel(0, 1) === 0, "handle 0 timer_cancel");
  assert(fsh_fish_reactor_signal_register(0, sigUsr1()) === 0, "handle 0 signal_register");
  assert(fsh_fish_reactor_signal_unregister(0, sigUsr1()) === 0, "handle 0 signal_unregister");
  assert(fsh_fish_reactor_signal_count(0, sigUsr1()) === -1, "handle 0 signal_count");
  assert(
    fsh_fish_reactor_poll(
      0,
      0,
      mutPtrOf(outFds[0]),
      mutPtrOf(outTokens[0]),
      mutPtrOf(outFlags[0]),
      4,
    ) === -1,
    "handle 0 poll must return -1",
  );
  assert(fsh_fish_kill(0, sigUsr1() as i64) === -1, "fsh_fish_kill(0) must fail");

  // Full C-ABI round-trip with live pipe, timer, wake, and signal.
  const h = fsh_fish_reactor_new(16);
  assert(h > 0, "fsh_fish_reactor_new(16) must return valid handle");
  const { rfd, wfd } = makePipe();
  try {
    // Reject invalid FDs and invalid interest masks.
    assert(fsh_fish_reactor_register(h, -1, INTEREST_READ, 1) === 0, "fd -1 rejected");
    assert(fsh_fish_reactor_register(h, MAX_FD, INTEREST_READ, 1) === 0, "fd MAX_FD rejected");
    assert(fsh_fish_reactor_register(h, rfd, 0, 1) === 0, "empty interests rejected");
    assert(fsh_fish_reactor_register(h, rfd, 0x100, 1) === 0, "unknown interests rejected");
    assert(
      fsh_fish_reactor_poll(
        h,
        0,
        mutPtrOf(outFds[0]),
        mutPtrOf(outTokens[0]),
        mutPtrOf(outFlags[0]),
        0,
      ) === -1,
      "poll cap=0 must return -1",
    );

    // Null output pointer guards.
    assert(
      fsh_fish_reactor_poll(
        h,
        0,
        unsafe { nullPtr<i32>() as MutPtr<i32> },
        mutPtrOf(outTokens[0]),
        mutPtrOf(outFlags[0]),
        4,
      ) === -1,
      "null outFds must return -1",
    );
    assert(
      fsh_fish_reactor_poll(
        h,
        0,
        mutPtrOf(outFds[0]),
        unsafe { nullPtr<i64>() as MutPtr<i64> },
        mutPtrOf(outFlags[0]),
        4,
      ) === -1,
      "null outTokens must return -1",
    );
    assert(
      fsh_fish_reactor_poll(
        h,
        0,
        mutPtrOf(outFds[0]),
        mutPtrOf(outTokens[0]),
        unsafe { nullPtr<i32>() as MutPtr<i32> },
        4,
      ) === -1,
      "null outFlags must return -1",
    );

    assert(fsh_fish_reactor_register(h, rfd, INTEREST_READ, 4242) === 1, "C-ABI register");
    assert(fsh_fish_reactor_modify(h, rfd, INTEREST_READ, 4343) === 1, "C-ABI modify");

    let byte: u8[] = [65 as u8];
    assert((unsafe { write(wfd, ptrOf(byte[0]), 1) } as i64) === 1, "write pipe byte");
    assert(fsh_fish_reactor_wake(h) === 1, "C-ABI wake");

    const tid = fsh_fish_reactor_timer_add(h, 0, 0, 8888);
    assert(tid > 0, "C-ABI timer_add");
    const cancelTid = fsh_fish_reactor_timer_add(h, 5000, 0, 9999);
    assert(fsh_fish_reactor_timer_cancel(h, cancelTid) === 1, "C-ABI timer_cancel");

    const u2 = sigUsr2();
    assert(fsh_fish_reactor_signal_register(h, u2) === 1, "C-ABI signal_register");
    assert(fsh_fish_kill(process.pid as i64, u2 as i64) === 0, "C-ABI fsh_fish_kill");

    const n = fsh_fish_reactor_poll(
      h,
      200,
      mutPtrOf(outFds[0]),
      mutPtrOf(outTokens[0]),
      mutPtrOf(outFlags[0]),
      4,
    );
    assert(n >= 2, `expected >= 2 C-ABI poll events, got ${String(n)}`);
    assert(
      fsh_fish_reactor_signal_count(h, u2) >= 1,
      "C-ABI signal_count must reflect delivery",
    );
    assert(fsh_fish_reactor_signal_unregister(h, u2) === 1, "C-ABI signal_unregister");
    assert(fsh_fish_reactor_deregister(h, rfd) === 1, "C-ABI deregister");

    // Verify overflow buffering when cap=1 and multiple events fire together (zero dropped).
    assert(fsh_fish_reactor_timer_add(h, 0, 0, 7001) > 0, "timer 7001");
    assert(fsh_fish_reactor_timer_add(h, 0, 0, 7002) > 0, "timer 7002");
    assert(fsh_fish_reactor_wake(h) === 1, "wake before cap=1 polls");
    let got7001 = false;
    let got7002 = false;
    let gotWake = false;
    for (let step: i32 = 0; step < 5; step += 1) {
      const cnt = fsh_fish_reactor_poll(
        h,
        20,
        mutPtrOf(outFds[0]),
        mutPtrOf(outTokens[0]),
        mutPtrOf(outFlags[0]),
        1,
      );
      if (cnt <= 0) break;
      assert(cnt === 1, `cap=1 poll must return at most 1 event, got ${String(cnt)}`);
      if (outTokens[0]! === 7001 && (outFlags[0]! & EVENT_TIMER) !== 0) got7001 = true;
      if (outTokens[0]! === 7002 && (outFlags[0]! & EVENT_TIMER) !== 0) got7002 = true;
      if ((outFlags[0]! & EVENT_WAKE) !== 0) gotWake = true;
    }
    assert(got7001 && got7002 && gotWake, "cap=1 overflow buffering must deliver all events");
  } finally {
    fsh_fish_reactor_close(h);
    fsh_fish_reactor_close(h); // Idempotent close.
    unsafe {
      close(rfd);
      close(wfd);
    }
  }
});

test("6b. --runtime-unit reactor=fish parses cleanly while defaulting to c", () => {
  const repoRoot = resolve(import.meta.dir, "../..");
  assert(isKnownRuntimeUnit("reactor"), "reactor must be registered in RUNTIME_UNITS");
  const parsed = parseRuntimeUnitFlags(["reactor=fish"], { sourceRoot: repoRoot });
  assert(parsed.ok, "parseRuntimeUnitFlags(['reactor=fish']) must succeed");
  if (!parsed.ok) return;
  assert(
    resolveRuntimeUnitBackend("reactor", parsed.overrides) === "fish",
    "reactor must resolve to fish",
  );
  assert(
    resolveRuntimeUnitBackend("reactor", []) === "c",
    "reactor must default to c when no override is passed",
  );
});

test(
  "6c. src/runtime/fish/reactor.fsh compiles cleanly with --lib --runtime-unit-obj --emit-obj",
  () => {
    const repoRoot = resolve(import.meta.dir, "../..");
    const fishc = process.env.FISHC ?? join(repoRoot, "build/fishc");
    const srcPath = join(repoRoot, "src/runtime/fish/reactor.fsh");
    const tmpDir = join(tmpdir(), `fish-reactor-obj-${String(process.pid)}`);
    const objPath = join(tmpDir, "runtime-fish-reactor.o");
    try {
      mkdirSync(tmpDir, { recursive: true });
      const res = spawnSync(fishc, [
        "build",
        "--lib",
        "--runtime-unit-obj",
        "--emit-obj",
        srcPath,
        "-o",
        objPath,
      ]);
      assert(
        res.status === 0,
        `reactor.fsh --emit-obj failed (${String(res.status ?? -1)}):\n${new TextDecoder().decode(res.stderr)}`,
      );
      assert(existsSync(objPath), "emitted object file must exist");
      assert(statSync(objPath).size > 0, "emitted object file must be non-empty");
    } catch (e) {
      assert(false, `reactor.fsh --emit-obj threw: ${e.message}`);
    } finally {
      try {
        rmSync(tmpDir, { recursive: true, force: true });
      } catch (_e) {}
    }
  },
  { timeout: 120_000 },
);
