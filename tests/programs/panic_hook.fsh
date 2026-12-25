// case: panic_hook_first
function fail(n: i64): void {
  panic("boom " + n);
}

function main() {
  const tag = "hook";
  setPanicHook((info) => {
    console.error(`${tag}: ${info.message}`);
    const at = info.location;
    if (at !== null) console.error(`at ${at.file}:${at.line}:${at.column}`);
    console.error(`frames ${info.backtrace.length} ${info.backtrace[0]}`);
  });
  console.log("before");
  fail(3);
}
// expect: before
// stderr: hook: boom 3
// stderr: at panic_hook_first.fsh:2:3
// stderr: frames 2 fail at panic_hook_first.fsh:2:3
// stderr: panicked at panic_hook_first.fsh:2:3:
// stderr: boom 3
// panic: boom 3
// case: panic_hook_replaced
function main() {
  setPanicHook((info) => console.error(`first: ${info.message}`));
  setPanicHook((info) => console.error(`second: ${info.message}`));
  panic("stop");
}
// stderr: second: stop
// stderr: panicked at panic_hook_replaced.fsh:4:3:
// stderr: stop
// panic: stop
// case: panic_hook_bounds
function at(xs: i64[], i: usize): i64 {
  return xs[i];
}

function main() {
  setPanicHook((info) => console.error(`hook saw ${info.message}`));
  console.log(at([1, 2], 5));
}
// stderr: hook saw index out of bounds: the len is 2 but the index is 5
// stderr: panicked at panic_hook_bounds.fsh:2:10:
// stderr: index out of bounds: the len is 2 but the index is 5
// panic: index out of bounds: the len is 2 but the index is 5
// case: panic_hook_assert
function main() {
  setPanicHook((info) => console.error(`hook: ${info.message}`));
  const n = 2;
  assert(n > 3, "n is " + n);
}
// stderr: hook: n is 2
// stderr: panicked at panic_hook_assert.fsh:4:3:
// stderr: n is 2
// panic: n is 2
// case: panic_hook_release
// mode: release
function main() {
  setPanicHook((info) => console.error(`frames ${info.backtrace.length}`));
  panic("quiet");
}
// stderr: frames 0
// stderr: panicked at panic_hook_release.fsh:4:3:
// stderr: quiet
// panic: quiet
// case: panic_hook_panics
// mode: abort
function main() {
  setPanicHook((info) => panic(`again after ${info.message}`));
  panic("first");
}
// stderr: thread panicked while processing panic. aborting.
// panic: again after first
// case: panic_hook_async
// expect: hook lost kept
// expect: caught
// expect: later kept
async function main(): Promise<void> {
  const word = "kept".slice(0);
  setPanicHook(async (info) => {
    console.log("hook", info.message, word);
    await sleep(200);
    console.log("later", word);
  });
  const task = spawn(async () => {
    panic("lost");
  });
  try {
    await task.join();
  } catch (e) {
    console.log("caught");
  }
}
// case: panic_hook_async_long
// A panic that ends the program has its async hook run in full up to its first wait.
// expect: hook lost 30000000
async function main(): Promise<void> {
  setPanicHook(async (info) => {
    let sum = 0;
    while (sum < 30000000) {
      sum += 1;
    }
    console.log("hook", info.message, sum);
    await sleep(100000);
    console.log("never");
  });
  await sleep(1);
  panic("lost");
}
// panic: lost
