// Node's tty module, imported as node:tty, std:tty or tty: terminal detection, WriteStream
// (shared with process.stdout and process.stderr) and ReadStream with RAII raw mode.

import { WriteStream } from "std:process";

declare function fsh_rt_isatty(fd: i64): i64;
declare function fsh_rt_tty_set(mode: i64): i64;
declare function fsh_rt_tty_restore(): void;

export { WriteStream };

// Returns true if `fd` is associated with a terminal, false otherwise or when `fd` is out of
// signed 32-bit range.
export function isatty(fd: i64): boolean {
  if (fd < 0 || fd > 2147483647) return false;
  return unsafe { fsh_rt_isatty(fd) } === 1;
}

// RAII guard restoring terminal attributes on drop (matching std:cli's RawMode).
class RawGuard {
  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_tty_restore();
    }
  }
}

// Node's tty.ReadStream: wraps a terminal file descriptor and toggles raw mode on standard input
// through an RAII guard over the runtime's tty hooks so the terminal is always restored on drop
// or exit.
export class ReadStream {
  #fd: i32;
  #isRaw: boolean = false;
  #raw: RawGuard[] = [];

  constructor(fd: i64) {
    this.#fd = fd < 0 || fd > 2147483647 ? (-1 as i32) : (fd as i32);
  }

  get fd(): i32 {
    return this.#fd;
  }

  get isTTY(): boolean {
    if (this.#fd < 0) return false;
    return unsafe { fsh_rt_isatty(this.#fd as i64) } === 1;
  }

  get isRaw(): boolean {
    return this.#isRaw;
  }

  setRawMode(this: Mut<this>, flag: boolean): void {
    if (flag) {
      if (this.#isRaw) return;
      if (this.#fd !== 0 || !this.isTTY) return;
      const rc = unsafe { fsh_rt_tty_set(0) };
      if (rc === 0) {
        this.#raw.push(new RawGuard());
        this.#isRaw = true;
      }
    } else {
      while (this.#raw.length > 0) this.#raw.pop();
      this.#isRaw = false;
    }
  }

  [Symbol.dispose](this: Mut<this>): void {
    while (this.#raw.length > 0) this.#raw.pop();
    this.#isRaw = false;
  }
}
