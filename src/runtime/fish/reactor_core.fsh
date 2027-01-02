// Pure-Fish I/O reactor and signal runtime core over kqueue (macOS) and epoll (Linux).
//
// Platform branches are selected at comptime from `std:build` (`target.os` and `target.arch`).
// Signal delivery uses kernel-native event sources (`EVFILT_SIGNAL` with `SIG_IGN` on macOS,
// `signalfd` with `sigprocmask` on Linux) so zero async-signal-unsafe code or allocations ever
// execute in signal context, and previous signal dispositions are restored on unregister/close.
import { target } from "std:build";

// Minimal libc declarations for kqueue (macOS), epoll/eventfd/signalfd (Linux),
// non-blocking descriptors, and POSIX signal management.
declare function kqueue(): i32;
declare function kevent(
  kq: i32,
  changelist: Ptr<u8>,
  nchanges: i32,
  eventlist: MutPtr<u8>,
  nevents: i32,
  timeout: Ptr<u8>,
): i32;

declare function epoll_create1(flags: i32): i32;
declare function epoll_ctl(epfd: i32, op: i32, fd: i32, event: Ptr<u8>): i32;
declare function epoll_wait(
  epfd: i32,
  events: MutPtr<u8>,
  maxevents: i32,
  timeoutMs: i32,
): i32;
declare function eventfd(initval: u32, flags: i32): i32;
declare function signalfd(fd: i32, mask: Ptr<u8>, flags: i32): i32;
declare function sigprocmask(
  how: i32,
  set: Ptr<u8>,
  oldset: MutPtr<u8>,
): i32;

declare function close(fd: i32): i32;
declare function read(fd: i32, buf: MutPtr<u8>, count: i64): i64;
declare function write(fd: i32, data: Ptr<u8>, length: usize): isize;
declare function fcntl(fd: i32, cmd: i32, ...args: CVarArgs): i32;
declare function signal(sig: i32, handler: i64): i64;
declare function kill(pid: i32, sig: i32): i32;

// ============================================================================
// Public Constants and Event Types
// ============================================================================

// Interest flags passed to register() / modify().
export const INTEREST_READ: i32 = 1;
export const INTEREST_WRITE: i32 = 2;
export const INTEREST_ONESHOT: i32 = 4;

// Event flags returned in ReactorEvent.flags and C-ABI poll outputs.
export const EVENT_READABLE: i32 = 1;
export const EVENT_WRITABLE: i32 = 2;
export const EVENT_ERROR: i32 = 4;
export const EVENT_HUP: i32 = 8;
export const EVENT_TIMER: i32 = 16;
export const EVENT_WAKE: i32 = 32;
export const EVENT_SIGNAL: i32 = 64;

// Backend identifiers for flat C-ABI reporting.
export const BACKEND_UNSUPPORTED: i32 = 0;
export const BACKEND_KQUEUE: i32 = 1;
export const BACKEND_EPOLL: i32 = 2;

// Resource caps for C-ABI handle table, event batches, FDs, timers, and signals.
export const MAX_REACTORS: i64 = 1024;
export const MAX_EVENTS_CAP: i32 = 4096;
export const DEFAULT_EVENTS_CAP: i32 = 64;
export const MAX_FD: i32 = 1048576;
export const MAX_TIMERS: i64 = 65536;
export const MAX_SIGNALS: i32 = 64;

// Platform-specific POSIX signal numbers.
export const SIG_HUP: i32 = 1;
export const SIG_INT: i32 = 2;
export const SIG_KILL: i32 = 9;
export const SIG_TERM: i32 = 15;

export function sigUsr1(): i32 {
  if (comptime target.os === "macos") {
    return 30;
  } else if (comptime target.os === "linux") {
    return 10;
  } else {
    return 10;
  }
}

export function sigUsr2(): i32 {
  if (comptime target.os === "macos") {
    return 31;
  } else if (comptime target.os === "linux") {
    return 12;
  } else {
    return 12;
  }
}

export function sigChld(): i32 {
  if (comptime target.os === "macos") {
    return 20;
  } else if (comptime target.os === "linux") {
    return 17;
  } else {
    return 17;
  }
}

export function sigStop(): i32 {
  if (comptime target.os === "macos") {
    return 17;
  } else if (comptime target.os === "linux") {
    return 19;
  } else {
    return 19;
  }
}

export function reactorBackendName(): string {
  if (comptime target.os === "macos") {
    return "kqueue";
  } else if (comptime target.os === "linux") {
    return "epoll";
  } else {
    return "unsupported";
  }
}

export function reactorBackendId(): i32 {
  if (comptime target.os === "macos") {
    return BACKEND_KQUEUE;
  } else if (comptime target.os === "linux") {
    return BACKEND_EPOLL;
  } else {
    return BACKEND_UNSUPPORTED;
  }
}

export type ReactorEvent = {
  kind: "io" | "timer" | "wake" | "signal";
  fd: i32;
  token: i64;
  flags: i32;
  count: i64;
};

// ============================================================================
// OS ABI Constants (kqueue / epoll / fcntl / signals)
// ============================================================================

const F_GETFD: i32 = 1;
const F_SETFD: i32 = 2;
const FD_CLOEXEC: i32 = 1;
const F_GETFL: i32 = 3;
const F_SETFL: i32 = 4;

// macOS kqueue constants.
const KEVENT_SIZE: usize = 32;
const TIMESPEC_SIZE: usize = 16;
const EVFILT_READ: i16 = -1;
const EVFILT_WRITE: i16 = -2;
const EVFILT_SIGNAL: i16 = -6;
const EVFILT_USER: i16 = -10;
const EV_ADD: u16 = 0x0001;
const EV_DELETE: u16 = 0x0002;
const EV_ENABLE: u16 = 0x0004;
const EV_ONESHOT: u16 = 0x0010;
const EV_CLEAR: u16 = 0x0020;
const EV_ERROR: u16 = 0x4000;
const EV_EOF: u16 = 0x8000;
const NOTE_TRIGGER: u32 = 0x01000000;
const SIG_IGN_VAL: i64 = 1;
const SIG_ERR_VAL: i64 = -1;

// Linux epoll / eventfd / signalfd constants.
const EPOLL_CLOEXEC: i32 = 0x80000;
const EPOLL_CTL_ADD: i32 = 1;
const EPOLL_CTL_DEL: i32 = 2;
const EPOLL_CTL_MOD: i32 = 3;
const EPOLLIN: u32 = 0x00000001;
const EPOLLOUT: u32 = 0x00000004;
const EPOLLERR: u32 = 0x00000008;
const EPOLLHUP: u32 = 0x00000010;
const EPOLLONESHOT: u32 = 0x40000000;
const EFD_NONBLOCK: i32 = 0x800;
const EFD_CLOEXEC: i32 = 0x80000;
const SFD_NONBLOCK: i32 = 0x800;
const SFD_CLOEXEC: i32 = 0x80000;
const LINUX_SIG_BLOCK: i32 = 0;
const LINUX_SIG_UNBLOCK: i32 = 1;
const LINUX_SIGSET_SIZE: usize = 128;
const LINUX_SIGNALFD_SIGINFO_SIZE: usize = 128;

function epollEventSize(): usize {
  if (comptime target.arch === "x86_64") {
    return 12;
  } else {
    return 16;
  }
}

function epollEventDataOffset(): usize {
  if (comptime target.arch === "x86_64") {
    return 4;
  } else {
    return 8;
  }
}

function osNonblockFlag(): i32 {
  if (comptime target.os === "macos") {
    return 0x0004;
  } else {
    return 0x0800;
  }
}

// ============================================================================
// Little-Endian Struct Packing Helpers
// ============================================================================

function writeU16LE(buf: Mut<u8[]>, off: usize, v: u16): void {
  buf[off] = (v & 0xff) as u8;
  buf[off + 1] = ((v >> 8) & 0xff) as u8;
}

function writeI16LE(buf: Mut<u8[]>, off: usize, v: i16): void {
  writeU16LE(buf, off, v as u16);
}

function writeU32LE(buf: Mut<u8[]>, off: usize, v: u32): void {
  buf[off] = (v & 0xff) as u8;
  buf[off + 1] = ((v >> 8) & 0xff) as u8;
  buf[off + 2] = ((v >> 16) & 0xff) as u8;
  buf[off + 3] = ((v >> 24) & 0xff) as u8;
}

function writeU64LE(buf: Mut<u8[]>, off: usize, v: u64): void {
  buf[off] = (v & 0xff) as u8;
  buf[off + 1] = ((v >> 8) & 0xff) as u8;
  buf[off + 2] = ((v >> 16) & 0xff) as u8;
  buf[off + 3] = ((v >> 24) & 0xff) as u8;
  buf[off + 4] = ((v >> 32) & 0xff) as u8;
  buf[off + 5] = ((v >> 40) & 0xff) as u8;
  buf[off + 6] = ((v >> 48) & 0xff) as u8;
  buf[off + 7] = ((v >> 56) & 0xff) as u8;
}

function writeI64LE(buf: Mut<u8[]>, off: usize, v: i64): void {
  writeU64LE(buf, off, v as u64);
}

function readU16LE(buf: Ref<u8[]>, off: usize): u16 {
  const b0 = buf[off] as u16;
  const b1 = buf[off + 1] as u16;
  return b0 | (b1 << 8);
}

function readI16LE(buf: Ref<u8[]>, off: usize): i16 {
  return readU16LE(buf, off) as i16;
}

export function readU32LE(buf: Ref<u8[]>, off: usize): u32 {
  const b0 = buf[off] as u32;
  const b1 = buf[off + 1] as u32;
  const b2 = buf[off + 2] as u32;
  const b3 = buf[off + 3] as u32;
  return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

function readU64LE(buf: Ref<u8[]>, off: usize): u64 {
  const b0 = buf[off] as u64;
  const b1 = buf[off + 1] as u64;
  const b2 = buf[off + 2] as u64;
  const b3 = buf[off + 3] as u64;
  const b4 = buf[off + 4] as u64;
  const b5 = buf[off + 5] as u64;
  const b6 = buf[off + 6] as u64;
  const b7 = buf[off + 7] as u64;
  return (
    b0 |
    (b1 << 8) |
    (b2 << 16) |
    (b3 << 24) |
    (b4 << 32) |
    (b5 << 40) |
    (b6 << 48) |
    (b7 << 56)
  );
}

function readI64LE(buf: Ref<u8[]>, off: usize): i64 {
  return readU64LE(buf, off) as i64;
}

export function packKevent(
  buf: Mut<u8[]>,
  index: usize,
  ident: u64,
  filter: i16,
  flags: u16,
  fflags: u32,
  data: i64,
  udata: i64,
): void {
  const base = index * KEVENT_SIZE;
  writeU64LE(buf, base + 0, ident);
  writeI16LE(buf, base + 8, filter);
  writeU16LE(buf, base + 10, flags);
  writeU32LE(buf, base + 12, fflags);
  writeI64LE(buf, base + 16, data);
  writeI64LE(buf, base + 24, udata);
}

export function packTimespec(buf: Mut<u8[]>, timeoutMs: i64): void {
  const clamped = timeoutMs < 0 ? 0 : timeoutMs;
  const sec = clamped / 1000;
  const nsec = (clamped % 1000) * 1000000;
  writeI64LE(buf, 0, sec);
  writeI64LE(buf, 8, nsec);
}

export function packEpollEvent(
  buf: Mut<u8[]>,
  index: usize,
  events: u32,
  data: u64,
): void {
  const sz = epollEventSize();
  const base = index * sz;
  writeU32LE(buf, base, events);
  if (comptime target.arch !== "x86_64") {
    writeU32LE(buf, base + 4, 0 as u32);
  }
  writeU64LE(buf, base + epollEventDataOffset(), data);
}

export function setSigBit(mask: Mut<u8[]>, sig: i32): void {
  if (sig < 1 || sig > 64) return;
  const bit = (sig - 1) as usize;
  const byteIdx = bit / 8;
  const bitOff = bit % 8;
  mask[byteIdx] = ((mask[byteIdx] as u32) | ((1 as u32) << (bitOff as u32))) as u8;
}

// Sets FD_CLOEXEC on a descriptor; best-effort helper.
export function setCloexec(fd: i32): boolean {
  if (fd < 0) return false;
  const flags = unsafe { fcntl(fd, F_GETFD) };
  if (flags < 0) return false;
  return unsafe { fcntl(fd, F_SETFD, flags | FD_CLOEXEC) } >= 0;
}

// Sets O_NONBLOCK on a descriptor.
export function setNonblocking(fd: i32): boolean {
  if (fd < 0) return false;
  const flags = unsafe { fcntl(fd, F_GETFL) };
  if (flags < 0) return false;
  return unsafe { fcntl(fd, F_SETFL, flags | osNonblockFlag()) } >= 0;
}

// ============================================================================
// Reactor Internal State and Cross-Thread Waker
// ============================================================================

type FdRegistration = {
  fd: i32;
  interests: i32;
  token: i64;
};

type TimerEntry = {
  id: i64;
  deadlineMs: f64;
  intervalMs: i64;
  token: i64;
};

type SignalEntry = {
  sig: i32;
  prevHandler: i64;
  count: i64;
  sfd: i32;
};

type WakeFds = {
  pollerFd: i32;
  wakeFd: i32;
  closed: boolean;
  woken: boolean;
};

type WakeInner = {
  pollerFd: Atomic<i32>;
  wakeFd: Atomic<i32>;
  closed: Atomic<boolean>;
  woken: Atomic<boolean>;
  // Serializes non-blocking wake syscalls against close() so wake() can never
  // operate on a closed or OS-reused file descriptor.
  fdLock: Lock<WakeFds>;
};

type ReactorState = {
  registrations: Map<i32, FdRegistration>;
  timers: TimerEntry[];
  nextTimerId: i64;
  signals: Map<i32, SignalEntry>;
  signalFds: Map<i32, i32>;
  pendingEvents: ReactorEvent[];
  maxEvents: i32;
};

type ReactorInner = {
  wake: shared<WakeInner>;
  state: Lock<ReactorState>;
};

function triggerOsWake(wake: Ref<shared<WakeInner>>): boolean {
  if (wake.closed.load("acquire")) return false;
  return wake.fdLock.update((wf: Mut<WakeFds>): boolean => {
    if (wf.closed || wf.pollerFd < 0) return false;
    wf.woken = true;
    wake.woken.store(true, "release");
    if (comptime target.os === "macos") {
      let ch: u8[] = new Array<u8>(KEVENT_SIZE).fill(0 as u8);
      packKevent(ch, 0, 0 as u64, EVFILT_USER, 0 as u16, NOTE_TRIGGER, 0, 0);
      const r = unsafe {
        kevent(wf.pollerFd, ptrOf(ch[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>())
      };
      return r >= 0;
    } else if (comptime target.os === "linux") {
      if (wf.wakeFd < 0) return false;
      let one: u8[] = new Array<u8>(8).fill(0 as u8);
      writeU64LE(one, 0, 1 as u64);
      const r = unsafe { write(wf.wakeFd, ptrOf(one[0]), 8) };
      return r >= (0 as isize);
    } else {
      return false;
    }
  });
}

// Lightweight thread-safe waker handle that can be cloned and sent to background threads
// to interrupt a blocking FishReactor.poll().
export class ReactorWaker {
  #wake: shared<WakeInner>;

  constructor(wake: shared<WakeInner>) {
    this.#wake = wake;
  }

  clone(this: Ref<this>): ReactorWaker {
    return new ReactorWaker(this.#wake.clone());
  }

  wake(this: Ref<this>): boolean {
    return triggerOsWake(this.#wake);
  }

  isClosed(this: Ref<this>): boolean {
    return this.#wake.closed.load("acquire");
  }
}

function validInterests(interests: i32): boolean {
  const dir = interests & (INTEREST_READ | INTEREST_WRITE);
  return dir !== 0 && (interests & ~(INTEREST_READ | INTEREST_WRITE | INTEREST_ONESHOT)) === 0;
}

function isCatchableSignal(sig: i32): boolean {
  return (
    sig >= 1 &&
    sig <= MAX_SIGNALS &&
    sig !== SIG_KILL &&
    sig !== sigStop()
  );
}

// ============================================================================
// FishReactor: Platform-Branched Event Loop (kqueue / epoll)
// ============================================================================

export class FishReactor {
  #inner: shared<ReactorInner>;

  constructor(maxEvents: i32 = DEFAULT_EVENTS_CAP) {
    let clamped = maxEvents;
    if (clamped < 1) clamped = 1;
    if (clamped > MAX_EVENTS_CAP) clamped = MAX_EVENTS_CAP;

    let pfd: i32;
    let wfd: i32 = -1;
    let closed = true;

    if (comptime target.os === "macos") {
      pfd = unsafe { kqueue() };
      if (pfd >= 0) {
        setCloexec(pfd);
        let ch: u8[] = new Array<u8>(KEVENT_SIZE).fill(0 as u8);
        packKevent(
          ch,
          0,
          0 as u64,
          EVFILT_USER,
          (EV_ADD | EV_CLEAR) as u16,
          0 as u32,
          0,
          0,
        );
        const r = unsafe {
          kevent(pfd, ptrOf(ch[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>())
        };
        if (r >= 0) {
          closed = false;
        } else {
          unsafe { close(pfd); }
          pfd = -1;
        }
      }
    } else if (comptime target.os === "linux") {
      pfd = unsafe { epoll_create1(EPOLL_CLOEXEC) };
      if (pfd >= 0) {
        wfd = unsafe { eventfd(0 as u32, EFD_NONBLOCK | EFD_CLOEXEC) };
        if (wfd >= 0) {
          let ev: u8[] = new Array<u8>(epollEventSize()).fill(0 as u8);
          packEpollEvent(ev, 0, EPOLLIN, wfd as u64);
          const r = unsafe { epoll_ctl(pfd, EPOLL_CTL_ADD, wfd, ptrOf(ev[0])) };
          if (r === 0) {
            closed = false;
          } else {
            unsafe {
              close(wfd);
              close(pfd);
            }
            wfd = -1;
            pfd = -1;
          }
        } else {
          unsafe { close(pfd); }
          pfd = -1;
        }
      }
    } else {
      pfd = -1;
    }

    const wake = shared<WakeInner>({
      pollerFd: new Atomic<i32>(pfd),
      wakeFd: new Atomic<i32>(wfd),
      closed: new Atomic<boolean>(closed),
      woken: new Atomic<boolean>(false),
      fdLock: new Lock<WakeFds>({
        pollerFd: pfd,
        wakeFd: wfd,
        closed,
        woken: false,
      }),
    });

    this.#inner = shared<ReactorInner>({
      wake,
      state: new Lock<ReactorState>({
        registrations: new Map<i32, FdRegistration>(),
        timers: [],
        nextTimerId: 1,
        signals: new Map<i32, SignalEntry>(),
        signalFds: new Map<i32, i32>(),
        pendingEvents: [],
        maxEvents: clamped,
      }),
    });
  }

  backend(this: Ref<this>): string {
    return reactorBackendName();
  }

  // Internal helper for C-ABI handle table to operate outside the table lock.
  cloneInner(this: Ref<this>): shared<ReactorInner> {
    return this.#inner.clone();
  }

  isOpen(this: Ref<this>): boolean {
    return !this.#inner.wake.closed.load("acquire");
  }

  waker(this: Ref<this>): ReactorWaker {
    return new ReactorWaker(this.#inner.wake.clone());
  }

  wake(this: Ref<this>): boolean {
    return triggerOsWake(this.#inner.wake);
  }

  // Registers a file descriptor for read/write readiness notifications.
  register(this: Ref<this>, fd: i32, interests: i32, token: i64): boolean {
    if (!this.isOpen()) return false;
    if (fd < 0 || fd >= MAX_FD) return false;
    if (!validInterests(interests)) return false;

    const pfd = this.#inner.wake.pollerFd.load("acquire");
    if (pfd < 0) return false;

    const wantRead = (interests & INTEREST_READ) !== 0;
    const wantWrite = (interests & INTEREST_WRITE) !== 0;
    const oneshot = (interests & INTEREST_ONESHOT) !== 0;

    return this.#inner.state.update((st: Mut<ReactorState>) => {
      if (this.#inner.wake.closed.load("acquire")) return false;
      const existing = st.registrations.get(fd);
      const prevRead = existing !== undefined && (existing!.interests & INTEREST_READ) !== 0;
      const prevWrite = existing !== undefined && (existing!.interests & INTEREST_WRITE) !== 0;
      const prevOneshot = existing !== undefined && (existing!.interests & INTEREST_ONESHOT) !== 0;

      if (comptime target.os === "macos") {
        if (existing !== undefined && prevOneshot !== oneshot) {
          let delCh: u8[] = new Array<u8>(KEVENT_SIZE).fill(0 as u8);
          if (prevRead) {
            packKevent(delCh, 0, fd as u64, EVFILT_READ, EV_DELETE, 0 as u32, 0, 0);
            unsafe {
              kevent(pfd, ptrOf(delCh[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>());
            }
          }
          if (prevWrite) {
            packKevent(delCh, 0, fd as u64, EVFILT_WRITE, EV_DELETE, 0 as u32, 0, 0);
            unsafe {
              kevent(pfd, ptrOf(delCh[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>());
            }
          }
        }
        let ch: u8[] = new Array<u8>(KEVENT_SIZE * 2).fill(0 as u8);
        let nchanges: i32 = 0;
        const addFlags = (EV_ADD | EV_ENABLE | (oneshot ? EV_ONESHOT : (0 as u16))) as u16;
        if (wantRead) {
          packKevent(ch, nchanges as usize, fd as u64, EVFILT_READ, addFlags, 0 as u32, 0, token);
          nchanges += 1;
        } else if (prevRead && prevOneshot === oneshot) {
          packKevent(ch, nchanges as usize, fd as u64, EVFILT_READ, EV_DELETE, 0 as u32, 0, 0);
          nchanges += 1;
        }
        if (wantWrite) {
          packKevent(ch, nchanges as usize, fd as u64, EVFILT_WRITE, addFlags, 0 as u32, 0, token);
          nchanges += 1;
        } else if (prevWrite && prevOneshot === oneshot) {
          packKevent(ch, nchanges as usize, fd as u64, EVFILT_WRITE, EV_DELETE, 0 as u32, 0, 0);
          nchanges += 1;
        }
        const r = unsafe {
          kevent(pfd, ptrOf(ch[0]), nchanges, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>())
        };
        if (r < 0) {
          if (existing !== undefined && prevOneshot !== oneshot) {
            st.registrations.delete(fd);
          }
          return false;
        }
      } else if (comptime target.os === "linux") {
        let mask: u32 = 0 as u32;
        if (wantRead) mask = mask | EPOLLIN;
        if (wantWrite) mask = mask | EPOLLOUT;
        if (oneshot) mask = mask | EPOLLONESHOT;
        let ev: u8[] = new Array<u8>(epollEventSize()).fill(0 as u8);
        packEpollEvent(ev, 0, mask, fd as u64);
        const op = existing !== undefined ? EPOLL_CTL_MOD : EPOLL_CTL_ADD;
        const r = unsafe { epoll_ctl(pfd, op, fd, ptrOf(ev[0])) };
        if (r < 0) return false;
      } else {
        return false;
      }

      st.registrations.set(fd, { fd, interests, token });
      return true;
    });
  }

  // Modifies interests and/or token for an already-registered file descriptor.
  modify(this: Ref<this>, fd: i32, interests: i32, token: i64): boolean {
    if (!this.isOpen()) return false;
    if (fd < 0 || fd >= MAX_FD) return false;
    if (!validInterests(interests)) return false;

    const pfd = this.#inner.wake.pollerFd.load("acquire");
    if (pfd < 0) return false;

    const wantRead = (interests & INTEREST_READ) !== 0;
    const wantWrite = (interests & INTEREST_WRITE) !== 0;
    const oneshot = (interests & INTEREST_ONESHOT) !== 0;

    return this.#inner.state.update((st: Mut<ReactorState>) => {
      if (this.#inner.wake.closed.load("acquire")) return false;
      const existing = st.registrations.get(fd);
      if (existing === undefined) return false;
      const prevRead = (existing!.interests & INTEREST_READ) !== 0;
      const prevWrite = (existing!.interests & INTEREST_WRITE) !== 0;
      const prevOneshot = (existing!.interests & INTEREST_ONESHOT) !== 0;

      if (comptime target.os === "macos") {
        // On macOS kqueue, EV_ADD on an existing knote does not toggle EV_ONESHOT;
        // delete any previously armed filter first when the oneshot mode changes.
        if (prevOneshot !== oneshot) {
          let delCh: u8[] = new Array<u8>(KEVENT_SIZE).fill(0 as u8);
          if (prevRead) {
            packKevent(delCh, 0, fd as u64, EVFILT_READ, EV_DELETE, 0 as u32, 0, 0);
            unsafe {
              kevent(pfd, ptrOf(delCh[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>());
            }
          }
          if (prevWrite) {
            packKevent(delCh, 0, fd as u64, EVFILT_WRITE, EV_DELETE, 0 as u32, 0, 0);
            unsafe {
              kevent(pfd, ptrOf(delCh[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>());
            }
          }
        }
        let ch: u8[] = new Array<u8>(KEVENT_SIZE * 2).fill(0 as u8);
        let nchanges: i32 = 0;
        const addFlags = (EV_ADD | EV_ENABLE | (oneshot ? EV_ONESHOT : (0 as u16))) as u16;
        if (wantRead) {
          packKevent(ch, nchanges as usize, fd as u64, EVFILT_READ, addFlags, 0 as u32, 0, token);
          nchanges += 1;
        } else if (prevRead && prevOneshot === oneshot) {
          packKevent(ch, nchanges as usize, fd as u64, EVFILT_READ, EV_DELETE, 0 as u32, 0, 0);
          nchanges += 1;
        }
        if (wantWrite) {
          packKevent(ch, nchanges as usize, fd as u64, EVFILT_WRITE, addFlags, 0 as u32, 0, token);
          nchanges += 1;
        } else if (prevWrite && prevOneshot === oneshot) {
          packKevent(ch, nchanges as usize, fd as u64, EVFILT_WRITE, EV_DELETE, 0 as u32, 0, 0);
          nchanges += 1;
        }
        const r = unsafe {
          kevent(pfd, ptrOf(ch[0]), nchanges, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>())
        };
        if (r < 0) {
          if (prevOneshot !== oneshot) {
            st.registrations.delete(fd);
          }
          return false;
        }
      } else if (comptime target.os === "linux") {
        let mask: u32 = 0 as u32;
        if (wantRead) mask = mask | EPOLLIN;
        if (wantWrite) mask = mask | EPOLLOUT;
        if (oneshot) mask = mask | EPOLLONESHOT;
        let ev: u8[] = new Array<u8>(epollEventSize()).fill(0 as u8);
        packEpollEvent(ev, 0, mask, fd as u64);
        const r = unsafe { epoll_ctl(pfd, EPOLL_CTL_MOD, fd, ptrOf(ev[0])) };
        if (r < 0) return false;
      } else {
        return false;
      }

      st.registrations.set(fd, { fd, interests, token });
      return true;
    });
  }

  // Deregisters a file descriptor from the reactor.
  deregister(this: Ref<this>, fd: i32): boolean {
    if (!this.isOpen()) return false;
    if (fd < 0 || fd >= MAX_FD) return false;

    const pfd = this.#inner.wake.pollerFd.load("acquire");
    if (pfd < 0) return false;

    return this.#inner.state.update((st: Mut<ReactorState>) => {
      if (this.#inner.wake.closed.load("acquire")) return false;
      const existing = st.registrations.get(fd);
      if (existing === undefined) return false;
      const prevRead = (existing!.interests & INTEREST_READ) !== 0;
      const prevWrite = (existing!.interests & INTEREST_WRITE) !== 0;
      st.registrations.delete(fd);

      if (comptime target.os === "macos") {
        // Delete each armed filter individually so an already-fired oneshot filter
        // does not prevent deleting the other direction.
        let ch: u8[] = new Array<u8>(KEVENT_SIZE).fill(0 as u8);
        if (prevRead) {
          packKevent(ch, 0, fd as u64, EVFILT_READ, EV_DELETE, 0 as u32, 0, 0);
          unsafe {
            kevent(pfd, ptrOf(ch[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>());
          }
        }
        if (prevWrite) {
          packKevent(ch, 0, fd as u64, EVFILT_WRITE, EV_DELETE, 0 as u32, 0, 0);
          unsafe {
            kevent(pfd, ptrOf(ch[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>());
          }
        }
      } else if (comptime target.os === "linux") {
        unsafe {
          epoll_ctl(pfd, EPOLL_CTL_DEL, fd, nullPtr<u8>());
        }
      }
      return true;
    });
  }

  registeredCount(this: Ref<this>): i64 {
    return this.#inner.state.update((st: Mut<ReactorState>) => {
      return st.registrations.size as i64;
    });
  }

  // Schedules a one-shot timer firing after `delayMs` milliseconds.
  // Returns timerId > 0, or -1 if closed, invalid delay, or timer cap reached.
  addTimer(this: Ref<this>, delayMs: i64, token: i64): i64 {
    if (!this.isOpen()) return -1;
    if (delayMs < 0) return -1;
    const now = performance.now();
    return this.#inner.state.update((st: Mut<ReactorState>) => {
      if (this.#inner.wake.closed.load("acquire")) return -1;
      if ((st.timers.length as i64) >= MAX_TIMERS) return -1;
      const id = st.nextTimerId;
      st.nextTimerId += 1;
      st.timers.push({
        id,
        deadlineMs: now + (delayMs as f64),
        intervalMs: 0,
        token,
      });
      return id;
    });
  }

  // Schedules a repeating timer firing every `intervalMs` (>= 1) milliseconds.
  addRepeatingTimer(this: Ref<this>, intervalMs: i64, token: i64): i64 {
    if (!this.isOpen()) return -1;
    if (intervalMs < 1) return -1;
    const now = performance.now();
    return this.#inner.state.update((st: Mut<ReactorState>) => {
      if (this.#inner.wake.closed.load("acquire")) return -1;
      if ((st.timers.length as i64) >= MAX_TIMERS) return -1;
      const id = st.nextTimerId;
      st.nextTimerId += 1;
      st.timers.push({
        id,
        deadlineMs: now + (intervalMs as f64),
        intervalMs,
        token,
      });
      return id;
    });
  }

  // Cancels a pending one-shot or repeating timer by ID.
  cancelTimer(this: Ref<this>, timerId: i64): boolean {
    if (timerId <= 0) return false;
    return this.#inner.state.update((st: Mut<ReactorState>) => {
      for (let i: usize = 0; i < st.timers.length; i += 1) {
        if (st.timers[i]!.id === timerId) {
          const lastEntry = st.timers.pop()!;
          if (i < st.timers.length) {
            st.timers[i] = lastEntry;
          }
          return true;
        }
      }
      return false;
    });
  }

  timerCount(this: Ref<this>): i64 {
    return this.#inner.state.update((st: Mut<ReactorState>) => {
      return st.timers.length as i64;
    });
  }

  // Registers an OS signal on this reactor using kernel-native async-signal-safe delivery
  // (`EVFILT_SIGNAL` + `SIG_IGN` on macOS, `signalfd` + `sigprocmask` on Linux).
  registerSignal(this: Ref<this>, sig: i32): boolean {
    if (!this.isOpen()) return false;
    if (!isCatchableSignal(sig)) return false;
    const pfd = this.#inner.wake.pollerFd.load("acquire");
    if (pfd < 0) return false;

    return this.#inner.state.update((st: Mut<ReactorState>) => {
      if (this.#inner.wake.closed.load("acquire")) return false;
      if (st.signals.has(sig)) return true;

      if (comptime target.os === "macos") {
        const prev = unsafe { signal(sig, SIG_IGN_VAL) };
        if (prev === SIG_ERR_VAL) return false;
        let ch: u8[] = new Array<u8>(KEVENT_SIZE).fill(0 as u8);
        packKevent(
          ch,
          0,
          sig as u64,
          EVFILT_SIGNAL,
          (EV_ADD | EV_ENABLE | EV_CLEAR) as u16,
          0 as u32,
          0,
          sig as i64,
        );
        const r = unsafe {
          kevent(pfd, ptrOf(ch[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>())
        };
        if (r < 0) {
          unsafe { signal(sig, prev); }
          return false;
        }
        st.signals.set(sig, { sig, prevHandler: prev, count: 0, sfd: -1 });
        return true;
      } else if (comptime target.os === "linux") {
        let mask: u8[] = new Array<u8>(LINUX_SIGSET_SIZE).fill(0 as u8);
        setSigBit(mask, sig);
        const mr = unsafe {
          sigprocmask(LINUX_SIG_BLOCK, ptrOf(mask[0]), nullPtr<u8>() as MutPtr<u8>)
        };
        if (mr < 0) return false;
        const sfd = unsafe { signalfd(-1, ptrOf(mask[0]), SFD_NONBLOCK | SFD_CLOEXEC) };
        if (sfd < 0) {
          unsafe {
            sigprocmask(LINUX_SIG_UNBLOCK, ptrOf(mask[0]), nullPtr<u8>() as MutPtr<u8>);
          }
          return false;
        }
        let ev: u8[] = new Array<u8>(epollEventSize()).fill(0 as u8);
        packEpollEvent(ev, 0, EPOLLIN, sfd as u64);
        const er = unsafe { epoll_ctl(pfd, EPOLL_CTL_ADD, sfd, ptrOf(ev[0])) };
        if (er < 0) {
          unsafe {
            close(sfd);
            sigprocmask(LINUX_SIG_UNBLOCK, ptrOf(mask[0]), nullPtr<u8>() as MutPtr<u8>);
          }
          return false;
        }
        st.signals.set(sig, { sig, prevHandler: 0, count: 0, sfd });
        st.signalFds.set(sfd, sig);
        return true;
      } else {
        return false;
      }
    });
  }

  // Unregisters an OS signal and restores its previous disposition.
  unregisterSignal(this: Ref<this>, sig: i32): boolean {
    if (!isCatchableSignal(sig)) return false;
    const pfd = this.#inner.wake.pollerFd.load("acquire");

    return this.#inner.state.update((st: Mut<ReactorState>) => {
      const entry = st.signals.get(sig);
      if (entry === undefined) return false;
      const saved = entry!.clone();
      st.signals.delete(sig);

      if (comptime target.os === "macos") {
        if (pfd >= 0) {
          let ch: u8[] = new Array<u8>(KEVENT_SIZE).fill(0 as u8);
          packKevent(ch, 0, sig as u64, EVFILT_SIGNAL, EV_DELETE, 0 as u32, 0, 0);
          unsafe {
            kevent(pfd, ptrOf(ch[0]), 1, nullPtr<u8>() as MutPtr<u8>, 0, nullPtr<u8>());
          }
        }
        unsafe { signal(sig, saved.prevHandler); }
      } else if (comptime target.os === "linux") {
        if (saved.sfd >= 0) {
          st.signalFds.delete(saved.sfd);
          if (pfd >= 0) {
            unsafe { epoll_ctl(pfd, EPOLL_CTL_DEL, saved.sfd, nullPtr<u8>()); }
          }
          unsafe { close(saved.sfd); }
        }
        let mask: u8[] = new Array<u8>(LINUX_SIGSET_SIZE).fill(0 as u8);
        setSigBit(mask, sig);
        unsafe {
          sigprocmask(LINUX_SIG_UNBLOCK, ptrOf(mask[0]), nullPtr<u8>() as MutPtr<u8>);
        }
      }
      return true;
    });
  }

  signalCount(this: Ref<this>, sig: i32): i64 {
    return this.#inner.state.update((st: Mut<ReactorState>) => {
      const entry = st.signals.get(sig);
      return entry !== undefined ? entry!.count : 0;
    });
  }

  // Polls the OS event source and fires any due timers.
  // `timeoutMs < 0` waits indefinitely (until an event, wake, or timer deadline);
  // `timeoutMs === 0` polls without blocking; `timeoutMs > 0` waits up to `timeoutMs`.
  poll(this: Ref<this>, timeoutMs: i64): ReactorEvent[] {
    return pollReactorInner(this.#inner, timeoutMs, 0);
  }

  // Closes the reactor, restores all registered signal handlers, and closes OS descriptors.
  // Safe to call multiple times (idempotent).
  close(this: Ref<this>): void {
    closeReactorInner(this.#inner);
  }
}

function pollReactorInner(
  inner: Ref<shared<ReactorInner>>,
  timeoutMs: i64,
  maxOut: i32,
): ReactorEvent[] {
  let out: ReactorEvent[] = [];
  if (inner.wake.closed.load("acquire")) return out;

  // Drain buffered overflow events from a prior capped poll before touching the kernel.
  const drained = inner.state.update((st: Mut<ReactorState>): boolean => {
    if (st.pendingEvents.length === 0) return false;
    const take: usize =
      maxOut > 0 && (maxOut as usize) < st.pendingEvents.length
        ? (maxOut as usize)
        : st.pendingEvents.length;
    for (let i: usize = 0; i < take; i += 1) {
      out.push(st.pendingEvents[i]!.clone());
    }
    let rest: ReactorEvent[] = [];
    for (let i: usize = take; i < st.pendingEvents.length; i += 1) {
      rest.push(st.pendingEvents[i]!.clone());
    }
    st.pendingEvents = rest;
    return true;
  });
  if (drained) return out;

  const pfd = inner.wake.pollerFd.load("acquire");
  if (pfd < 0) return out;

  // Determine effective wait time considering the earliest pending timer.
  const nowBefore = performance.now();
  const waitInfo = inner.state.update((st: Mut<ReactorState>) => {
    let earliest: f64 = -1.0;
    for (let i: usize = 0; i < st.timers.length; i += 1) {
      const d = st.timers[i]!.deadlineMs;
      if (earliest < 0.0 || d < earliest) earliest = d;
    }
    return { earliest, maxEvents: st.maxEvents };
  });

  let effectiveTimeoutMs: i64 = timeoutMs;
  if (waitInfo.earliest >= 0.0) {
    const rem = waitInfo.earliest - nowBefore;
    const timerWait: i64 = rem <= 0.0 ? 0 : (Math.ceil(rem) as i64);
    if (effectiveTimeoutMs < 0 || timerWait < effectiveTimeoutMs) {
      effectiveTimeoutMs = timerWait;
    }
  }

  let cap = waitInfo.maxEvents;
  if (maxOut > 0 && maxOut < cap) {
    cap = maxOut;
  }

  if (comptime target.os === "macos") {
    let evBuf: u8[] = new Array<u8>((cap as usize) * KEVENT_SIZE).fill(0 as u8);
    let tsBuf: u8[] = new Array<u8>(TIMESPEC_SIZE).fill(0 as u8);
    let n: i32 = 0;
    if (effectiveTimeoutMs < 0) {
      n = unsafe {
        kevent(pfd, nullPtr<u8>(), 0, mutPtrOf(evBuf[0]), cap, nullPtr<u8>())
      };
    } else {
      packTimespec(tsBuf, effectiveTimeoutMs);
      n = unsafe {
        kevent(pfd, nullPtr<u8>(), 0, mutPtrOf(evBuf[0]), cap, ptrOf(tsBuf[0]))
      };
    }

    if (n > 0) {
      inner.state.update((st: Mut<ReactorState>) => {
        for (let i: i32 = 0; i < n; i += 1) {
          const base = (i as usize) * KEVENT_SIZE;
          const ident = readU64LE(evBuf, base + 0);
          const filter = readI16LE(evBuf, base + 8);
          const flags = readU16LE(evBuf, base + 10);
          const data = readI64LE(evBuf, base + 16);
          const udata = readI64LE(evBuf, base + 24);

          if (filter === EVFILT_USER) {
            inner.wake.woken.store(false, "release");
            out.push({
              kind: "wake",
              fd: -1,
              token: 0,
              flags: EVENT_WAKE,
              count: 1,
            });
            continue;
          }

          if (filter === EVFILT_SIGNAL) {
            const sig = ident as i32;
            const delivered = data > 0 ? data : 1;
            const entry = st.signals.get(sig);
            if (entry !== undefined) {
              st.signals.set(sig, {
                sig: entry!.sig,
                prevHandler: entry!.prevHandler,
                count: entry!.count + delivered,
                sfd: entry!.sfd,
              });
            }
            out.push({
              kind: "signal",
              fd: sig,
              token: sig as i64,
              flags: EVENT_SIGNAL,
              count: delivered,
            });
            continue;
          }

          const fd = ident as i32;
          let evFlags: i32 = 0;
          if (filter === EVFILT_READ) evFlags = evFlags | EVENT_READABLE;
          if (filter === EVFILT_WRITE) evFlags = evFlags | EVENT_WRITABLE;
          if ((flags & EV_EOF) !== (0 as u16)) evFlags = evFlags | EVENT_HUP;
          if ((flags & EV_ERROR) !== (0 as u16)) evFlags = evFlags | EVENT_ERROR;

          let token = udata;
          const reg = st.registrations.get(fd);
          if (reg !== undefined) {
            token = reg!.token;
            if ((reg!.interests & INTEREST_ONESHOT) !== 0) {
              let remaining = reg!.interests;
              if (filter === EVFILT_READ) remaining = remaining & ~INTEREST_READ;
              if (filter === EVFILT_WRITE) remaining = remaining & ~INTEREST_WRITE;
              if ((remaining & (INTEREST_READ | INTEREST_WRITE)) === 0) {
                st.registrations.delete(fd);
              } else {
                st.registrations.set(fd, {
                  fd,
                  interests: remaining,
                  token: reg!.token,
                });
              }
            }
          }

          out.push({
            kind: "io",
            fd,
            token,
            flags: evFlags,
            count: data > 0 ? data : 1,
          });
        }
      });
    }
  } else if (comptime target.os === "linux") {
    const evSize = epollEventSize();
    const dataOff = epollEventDataOffset();
    let evBuf: u8[] = new Array<u8>((cap as usize) * evSize).fill(0 as u8);
    const waitArg: i32 =
      effectiveTimeoutMs < 0
        ? -1
        : effectiveTimeoutMs > 2147483647
          ? 2147483647
          : (effectiveTimeoutMs as i32);
    const n = unsafe { epoll_wait(pfd, mutPtrOf(evBuf[0]), cap, waitArg) };
    const wfd = inner.wake.wakeFd.load("acquire");

    if (n > 0) {
      inner.state.update((st: Mut<ReactorState>) => {
        for (let i: i32 = 0; i < n; i += 1) {
          const base = (i as usize) * evSize;
          const events = readU32LE(evBuf, base);
          const fd = readU64LE(evBuf, base + dataOff) as i32;

          if (fd === wfd) {
            let drain: u8[] = new Array<u8>(8).fill(0 as u8);
            unsafe { read(wfd, mutPtrOf(drain[0]), 8); }
            inner.wake.woken.store(false, "release");
            out.push({
              kind: "wake",
              fd: -1,
              token: 0,
              flags: EVENT_WAKE,
              count: 1,
            });
            continue;
          }

          const sigForFd = st.signalFds.get(fd);
          if (sigForFd !== undefined) {
            const sig = sigForFd!;
            let siginfo: u8[] = new Array<u8>(LINUX_SIGNALFD_SIGINFO_SIZE).fill(0 as u8);
            let delivered: i64 = 0;
            while (true) {
              const got = unsafe {
                read(fd, mutPtrOf(siginfo[0]), LINUX_SIGNALFD_SIGINFO_SIZE as i64)
              };
              if (got !== (LINUX_SIGNALFD_SIGINFO_SIZE as i64)) break;
              delivered += 1;
            }
            if (delivered > 0) {
              const entry = st.signals.get(sig);
              if (entry !== undefined) {
                st.signals.set(sig, {
                  sig: entry!.sig,
                  prevHandler: entry!.prevHandler,
                  count: entry!.count + delivered,
                  sfd: entry!.sfd,
                });
              }
              out.push({
                kind: "signal",
                fd: sig,
                token: sig as i64,
                flags: EVENT_SIGNAL,
                count: delivered,
              });
            }
            continue;
          }

          let evFlags: i32 = 0;
          if ((events & EPOLLIN) !== (0 as u32)) evFlags = evFlags | EVENT_READABLE;
          if ((events & EPOLLOUT) !== (0 as u32)) evFlags = evFlags | EVENT_WRITABLE;
          if ((events & EPOLLERR) !== (0 as u32)) evFlags = evFlags | EVENT_ERROR;
          if ((events & EPOLLHUP) !== (0 as u32)) evFlags = evFlags | EVENT_HUP;

          let token: i64 = fd as i64;
          const reg = st.registrations.get(fd);
          if (reg !== undefined) {
            token = reg!.token;
            if ((reg!.interests & INTEREST_ONESHOT) !== 0) {
              // Remove disabled EPOLLONESHOT descriptor from epoll so a subsequent
              // register(fd, ...) succeeds cleanly (matching kqueue EV_ONESHOT semantics).
              unsafe { epoll_ctl(pfd, EPOLL_CTL_DEL, fd, nullPtr<u8>()); }
              st.registrations.delete(fd);
            }
          }

          out.push({
            kind: "io",
            fd,
            token,
            flags: evFlags,
            count: 1,
          });
        }
      });
    }
  }

  // Collect and fire all due timers in earliest-deadline order.
  const nowAfter = performance.now();
  inner.state.update((st: Mut<ReactorState>) => {
    if (st.timers.length === 0) return;
    let due: TimerEntry[] = [];
    let kept: TimerEntry[] = [];
    for (let i: usize = 0; i < st.timers.length; i += 1) {
      const t = st.timers[i]!.clone();
      if (t.deadlineMs <= nowAfter) {
        due.push(t.clone());
        if (t.intervalMs > 0) {
          kept.push({
            id: t.id,
            deadlineMs: nowAfter + (t.intervalMs as f64),
            intervalMs: t.intervalMs,
            token: t.token,
          });
        }
      } else {
        kept.push(t);
      }
    }
    st.timers = kept;
    if (due.length > 1) {
      due.sort((a: Ref<TimerEntry>, b: Ref<TimerEntry>) =>
        a.deadlineMs < b.deadlineMs
          ? -1
          : a.deadlineMs > b.deadlineMs
            ? 1
            : a.id < b.id
              ? -1
              : a.id > b.id
                ? 1
                : 0,
      );
    }
    for (let i: usize = 0; i < due.length; i += 1) {
      out.push({
        kind: "timer",
        fd: -1,
        token: due[i]!.token,
        flags: EVENT_TIMER,
        count: 1,
      });
    }
  });

  // If caller passed a cap smaller than collected events, buffer the overflow so no
  // fired timer, signal, wake, or oneshot I/O event is silently dropped.
  if (maxOut > 0 && (out.length as i32) > maxOut) {
    const limit = maxOut as usize;
    let head: ReactorEvent[] = [];
    for (let i: usize = 0; i < limit; i += 1) {
      head.push(out[i]!.clone());
    }
    inner.state.update((st: Mut<ReactorState>) => {
      for (let i: usize = limit; i < out.length; i += 1) {
        st.pendingEvents.push(out[i]!.clone());
      }
    });
    return head;
  }

  return out;
}

function closeReactorInner(inner: Ref<shared<ReactorInner>>): void {
  // Serialize closing OS descriptors against concurrent ReactorWaker.wake() calls so
  // wake() can never write to or trigger a closed or OS-reused file descriptor.
  const closedNow = inner.wake.fdLock.update((wf: Mut<WakeFds>): boolean => {
    if (wf.closed) return false;
    wf.closed = true;
    inner.wake.closed.store(true, "release");
    const pfd = wf.pollerFd;
    const wfd = wf.wakeFd;
    wf.pollerFd = -1;
    wf.wakeFd = -1;
    inner.wake.pollerFd.store(-1, "release");
    inner.wake.wakeFd.store(-1, "release");
    if (wfd >= 0) {
      unsafe { close(wfd); }
    }
    if (pfd >= 0) {
      unsafe { close(pfd); }
    }
    return true;
  });
  if (!closedNow) return;

  inner.state.update((st: Mut<ReactorState>) => {
    // Restore all registered OS signal handlers and close any Linux signalfds.
    let sigEntries: SignalEntry[] = [];
    for (const [_sig, entry] of st.signals) {
      sigEntries.push(entry.clone());
    }
    st.signals.clear();
    st.signalFds.clear();

    for (let i: usize = 0; i < sigEntries.length; i += 1) {
      const entry = sigEntries[i]!.clone();
      if (comptime target.os === "macos") {
        unsafe { signal(entry.sig, entry.prevHandler); }
      } else if (comptime target.os === "linux") {
        if (entry.sfd >= 0) {
          unsafe { close(entry.sfd); }
        }
        let mask: u8[] = new Array<u8>(LINUX_SIGSET_SIZE).fill(0 as u8);
        setSigBit(mask, entry.sig);
        unsafe {
          sigprocmask(LINUX_SIG_UNBLOCK, ptrOf(mask[0]), nullPtr<u8>() as MutPtr<u8>);
        }
      }
    }

    st.registrations.clear();
    st.timers = [];
    st.pendingEvents = [];
  });
}

// ============================================================================
// Process Kill Helper
// ============================================================================

export function rtKill(pid: i64, sig: i64): i64 {
  if (pid <= 0 || sig < 0 || sig > MAX_SIGNALS) return -1;
  return unsafe { kill(pid as i32, sig as i32) } as i64;
}

// ============================================================================
// Flat C-ABI Handle Table for Standalone Runtime Unit Compilation
// ============================================================================

type ReactorTable = {
  nextHandle: i64;
  reactors: Map<i64, FishReactor>;
};

const gReactorTable = lazy(
  () =>
    new Lock<ReactorTable>({
      nextHandle: 1,
      reactors: new Map<i64, FishReactor>(),
    }),
);

export function rtReactorBackend(): i32 {
  return reactorBackendId();
}

export function rtReactorNew(maxEvents: i32): i64 {
  if (maxEvents <= 0 || maxEvents > MAX_EVENTS_CAP) return 0;
  return gReactorTable.update((tbl: Mut<ReactorTable>) => {
    if ((tbl.reactors.size as i64) >= MAX_REACTORS) return 0;
    const r = new FishReactor(maxEvents);
    if (!r.isOpen()) return 0;
    const h = tbl.nextHandle;
    tbl.nextHandle += 1;
    tbl.reactors.set(h, r);
    return h;
  });
}

export function rtReactorClose(handle: i64): void {
  if (handle <= 0) return;
  const inner = gReactorTable.update((tbl: Mut<ReactorTable>) => {
    const r = tbl.reactors.get(handle);
    if (r === undefined) return undefined;
    const cloned = r!.cloneInner();
    tbl.reactors.delete(handle);
    return cloned;
  });
  if (inner !== undefined) {
    closeReactorInner(inner!);
  }
}

export function rtReactorRegister(
  handle: i64,
  fd: i32,
  interests: i32,
  token: i64,
): i32 {
  if (handle <= 0) return 0;
  return gReactorTable.update((tbl: Mut<ReactorTable>): i32 => {
    const r = tbl.reactors.get(handle);
    if (r === undefined) return 0;
    return r!.register(fd, interests, token) ? 1 : 0;
  });
}

export function rtReactorModify(
  handle: i64,
  fd: i32,
  interests: i32,
  token: i64,
): i32 {
  if (handle <= 0) return 0;
  return gReactorTable.update((tbl: Mut<ReactorTable>): i32 => {
    const r = tbl.reactors.get(handle);
    if (r === undefined) return 0;
    return r!.modify(fd, interests, token) ? 1 : 0;
  });
}

export function rtReactorDeregister(handle: i64, fd: i32): i32 {
  if (handle <= 0) return 0;
  return gReactorTable.update((tbl: Mut<ReactorTable>): i32 => {
    const r = tbl.reactors.get(handle);
    if (r === undefined) return 0;
    return r!.deregister(fd) ? 1 : 0;
  });
}

export function rtReactorWake(handle: i64): i32 {
  if (handle <= 0) return 0;
  const waker = gReactorTable.update((tbl: Mut<ReactorTable>) => {
    const r = tbl.reactors.get(handle);
    return r !== undefined ? r!.waker() : undefined;
  });
  if (waker === undefined) return 0;
  return waker!.wake() ? 1 : 0;
}

export function rtReactorTimerAdd(
  handle: i64,
  delayMs: i64,
  intervalMs: i64,
  token: i64,
): i64 {
  if (handle <= 0) return -1;
  return gReactorTable.update((tbl: Mut<ReactorTable>) => {
    const r = tbl.reactors.get(handle);
    if (r === undefined) return -1;
    if (intervalMs > 0) {
      return r!.addRepeatingTimer(intervalMs, token);
    }
    return r!.addTimer(delayMs, token);
  });
}

export function rtReactorTimerCancel(handle: i64, timerId: i64): i32 {
  if (handle <= 0) return 0;
  return gReactorTable.update((tbl: Mut<ReactorTable>): i32 => {
    const r = tbl.reactors.get(handle);
    if (r === undefined) return 0;
    return r!.cancelTimer(timerId) ? 1 : 0;
  });
}

export function rtReactorSignalRegister(handle: i64, sig: i32): i32 {
  if (handle <= 0) return 0;
  return gReactorTable.update((tbl: Mut<ReactorTable>): i32 => {
    const r = tbl.reactors.get(handle);
    if (r === undefined) return 0;
    return r!.registerSignal(sig) ? 1 : 0;
  });
}

export function rtReactorSignalUnregister(handle: i64, sig: i32): i32 {
  if (handle <= 0) return 0;
  return gReactorTable.update((tbl: Mut<ReactorTable>): i32 => {
    const r = tbl.reactors.get(handle);
    if (r === undefined) return 0;
    return r!.unregisterSignal(sig) ? 1 : 0;
  });
}

export function rtReactorSignalCount(handle: i64, sig: i32): i64 {
  if (handle <= 0) return -1;
  return gReactorTable.update((tbl: Mut<ReactorTable>) => {
    const r = tbl.reactors.get(handle);
    if (r === undefined) return -1;
    return r!.signalCount(sig);
  });
}

export function rtReactorPoll(
  handle: i64,
  timeoutMs: i64,
  outFds: MutPtr<i32>,
  outTokens: MutPtr<i64>,
  outFlags: MutPtr<i32>,
  cap: i32,
): i32 {
  if (handle <= 0 || cap <= 0 || cap > MAX_EVENTS_CAP) return -1;
  if (unsafe { outFds.isNull() || outTokens.isNull() || outFlags.isNull() }) {
    return -1;
  }
  const inner = gReactorTable.update((tbl: Mut<ReactorTable>) => {
    const found = tbl.reactors.get(handle);
    if (found === undefined) return undefined;
    return found!.cloneInner();
  });
  if (inner === undefined) return -1;
  const events = pollReactorInner(inner!, timeoutMs, cap);
  const count = (events.length as i32) < cap ? (events.length as i32) : cap;
  for (let i: i32 = 0; i < count; i += 1) {
    const idx = i as usize;
    unsafe {
      outFds.offset(i as i64).write(events[idx]!.fd);
      outTokens.offset(i as i64).write(events[idx]!.token);
      outFlags.offset(i as i64).write(events[idx]!.flags);
    }
  }
  return count;
}
