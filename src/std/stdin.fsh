declare function fsh_rt_stdin_take(
  at: MutPtr<u8>,
  cap: i64,
  whole: i64,
  wait: i32,
): i64;
declare function fsh_rt_stdin_fill(reads: i64): void;
declare function fsh_rt_stdin_skip(n: i64, taken: i64): i64;
declare function fsh_rt_prompt_write(bytes: Ptr<u8>, length: i64): void;

// The next line's bytes with its newline, with mode 1 all that is left, and with mode 2 what has
// arrived, waiting for some when nothing has, which mode 3 leaves to be read again; null when
// nothing is left.
function __stdinTake(mode: i64): u8[] | null {
  let out: u8[] = new Array(256).fill(0 as u8);
  while (true) {
    const n = unsafe {
      fsh_rt_stdin_take(mutPtrOf(out[0]), out.length as i64, mode, 1)
    };
    if (n < 0) return null;
    if (n === (out.length as i64)) return out;
    if (n < (out.length as i64)) return out.slice(0, n);
    out = new Array(n).fill(0 as u8);
  }
}

// The read tasks wait for, which one task makes for them all, and the channel its end closes. It
// takes nothing from the buffer, so a reader dropped while it waits leaves both the read and what
// it brings to the others, and one paused there holds up none of them.
const __stdinWait = lazy(
  () =>
    new Lock<{ reading: boolean; arrived: Channel<boolean> }>({
      reading: false,
      arrived: new Channel<boolean>(1),
    }),
);

async function __stdinFill(reads: i64): Promise<void> {
  await spawnBlocking(() => {
    unsafe {
      fsh_rt_stdin_fill(reads);
    }
  });
  const next = new Channel<boolean>(1);
  const arrived = __stdinWait.update((w) => {
    const was = w.arrived.clone();
    w.arrived = next;
    w.reading = false;
    return was;
  });
  arrived.close();
}

// What __stdinTake gives, for a task: it waits without its thread, and one that stops waiting
// has taken nothing.
async function __stdinNext(mode: i64): Promise<u8[] | null> {
  let out: u8[] = new Array(256).fill(0 as u8);
  while (true) {
    const n = unsafe {
      fsh_rt_stdin_take(mutPtrOf(out[0]), out.length as i64, mode, 0)
    };
    if (n === -1) return null;
    if (n < 0) {
      const [start, arrived] = __stdinWait.update(
        (w): [boolean, Channel<boolean>] => {
          const first = !w.reading;
          w.reading = true;
          return [first, w.arrived.clone()];
        },
      );
      if (start) spawn(__stdinFill(-2 - n));
      await arrived.receive();
    } else if (n === (out.length as i64)) return out;
    else if (n < (out.length as i64)) return out.slice(0, n);
    else out = new Array(n).fill(0 as u8);
  }
}

// A browser's prompt: the message and a space on standard output, then the next line of
// standard input without its line ending, or null once input has ended. It waits on this thread,
// as Bun's does.
function prompt(message?: string): string | null {
  const shown = new TextEncoder().encode((message ?? "") + " ");
  unsafe {
    fsh_rt_prompt_write(ptrOf(shown[0]), shown.length as i64);
  }
  const line = __stdinTake(0);
  if (line === null) return null;
  let end = line.length;
  if (end > 0 && line[end - 1] === 10) end--;
  if (end > 0 && line[end - 1] === 13) end--;
  return new TextDecoder().decode(line.slice(0, end as i64));
}

// The next line of standard input without its line ending, or null once input has ended.
async function readLine(): Promise<string | null> {
  const line = await __stdinNext(0);
  if (line === null) return null;
  let end = line.length;
  if (end > 0 && line[end - 1] === 10) end--;
  if (end > 0 && line[end - 1] === 13) end--;
  return new TextDecoder().decode(line.slice(0, end as i64));
}
