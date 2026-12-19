declare function fsh_rt_stdin_take(at: MutPtr<u8>, cap: i64, whole: i64): i64;
declare function fsh_rt_prompt_write(bytes: Ptr<u8>, length: i64): void;

// The next line's bytes with its newline, with mode 1 all that is left, and with mode 2 what has
// arrived, waiting for some when nothing has; null when nothing is left.
function __stdinTake(mode: i64): u8[] | null {
  let out: u8[] = new Array(256).fill(0 as u8);
  while (true) {
    const n = unsafe {
      fsh_rt_stdin_take(mutPtrOf(out[0]), out.length as i64, mode)
    };
    if (n < 0) return null;
    if (n <= (out.length as i64)) return out.slice(0, n);
    out = new Array(n).fill(0 as u8);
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
  const line = await spawnBlocking(() => __stdinTake(0));
  if (line === null) return null;
  let end = line.length;
  if (end > 0 && line[end - 1] === 10) end--;
  if (end > 0 && line[end - 1] === 13) end--;
  return new TextDecoder().decode(line.slice(0, end as i64));
}
