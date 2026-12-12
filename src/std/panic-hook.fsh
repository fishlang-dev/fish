declare function fsh_rt_panic_hook(
  run: (
    message: Ptr<u8>,
    file: Ptr<u8>,
    line: i64,
    column: i64,
    frames: Ptr<u8>,
  ) => void,
): void;

type PanicLocation = { file: string; line: i64; column: i64 };
// What setPanicHook's hook is given: the panic's reason, where it happened, null when the panic
// was raised with no place, and its frames innermost first, none in a build that keeps none.
type PanicInfo = {
  message: string;
  location: PanicLocation | null;
  backtrace: string[];
};

const __panicHooks = lazy(() => new Lock<((info: PanicInfo) => void)[]>([]));

// Rust's std::panic::set_hook: hook runs on every panic from now on, before the default output,
// in place of any hook set before. The hook is optional only so that an arrow written for it is
// stored, owning what it captures.
function setPanicHook(hook?: (info: PanicInfo) => void): void {
  if (hook === undefined) return;
  const kept: (info: PanicInfo) => void = hook;
  __panicHooks.update((hooks) => {
    hooks.pop();
    hooks.push(kept);
  });
  unsafe {
    fsh_rt_panic_hook(__panicHookRun);
  }
}

function __panicHookRun(
  message: Ptr<u8>,
  file: Ptr<u8>,
  line: i64,
  column: i64,
  frames: Ptr<u8>,
): void {
  const location: PanicLocation | null = unsafe { file.isNull() }
    ? null
    : { file: unsafe { fromCString(file) }, line, column };
  const text = unsafe { fromCString(frames) };
  const backtrace: string[] = text === "" ? [] : text.split("\n");
  const info: PanicInfo = {
    message: unsafe { fromCString(message) },
    location,
    backtrace,
  };
  __panicHooks.update((hooks) => {
    if (hooks.length > 0) hooks[0](info);
  });
}
