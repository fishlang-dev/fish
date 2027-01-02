// Flat C-ABI entry points for the pure-Fish POSIX process, startup argv, and
// child-spawning runtime unit, compiled as a standalone runtime object
// (`--lib --runtime-unit-obj --emit-obj`) when selected via
// `--runtime-unit process=fish`.
import {
  rtProcArg,
  rtProcArgc,
  rtProcChdir,
  rtProcGetcwd,
  rtProcGetenv,
  rtProcInitArgs,
  rtProcKill,
  rtProcPid,
  rtProcPpid,
  rtProcSetenv,
  rtProcSpawnRaw,
  rtProcUnsetenv,
  rtProcWaitpid,
} from "./process_core.fsh";

export function fsh_fish_proc_pid(): i32 {
  return rtProcPid();
}

export function fsh_fish_proc_ppid(): i32 {
  return rtProcPpid();
}

export function fsh_fish_proc_getenv(
  name: Ptr<u8>,
  outBuf: MutPtr<u8>,
  cap: i64,
): i64 {
  return rtProcGetenv(name, outBuf, cap);
}

export function fsh_fish_proc_setenv(
  name: Ptr<u8>,
  value: Ptr<u8>,
  overwrite: i32,
): i32 {
  return rtProcSetenv(name, value, overwrite);
}

export function fsh_fish_proc_unsetenv(name: Ptr<u8>): i32 {
  return rtProcUnsetenv(name);
}

export function fsh_fish_proc_getcwd(outBuf: MutPtr<u8>, cap: i64): i64 {
  return rtProcGetcwd(outBuf, cap);
}

export function fsh_fish_proc_chdir(path: Ptr<u8>): i32 {
  return rtProcChdir(path);
}

export function fsh_fish_proc_init_args(
  argc: i32,
  argv: Ptr<Ptr<u8>>,
): i32 {
  return rtProcInitArgs(argc, argv);
}

export function fsh_fish_proc_argc(): i64 {
  return rtProcArgc();
}

export function fsh_fish_proc_arg(
  index: i64,
  outBuf: MutPtr<u8>,
  cap: i64,
): i64 {
  return rtProcArg(index, outBuf, cap);
}

export function fsh_fish_proc_spawn_raw(
  execPath: Ptr<u8>,
  argv: Ptr<Ptr<u8>>,
  envp: Ptr<Ptr<u8>>,
  cwd: Ptr<u8>,
  stdinFd: i32,
  stdoutFd: i32,
  stderrFd: i32,
): i32 {
  return rtProcSpawnRaw(
    execPath,
    argv,
    envp,
    cwd,
    stdinFd,
    stdoutFd,
    stderrFd,
  );
}

export function fsh_fish_proc_waitpid(
  pid: i32,
  outExitCode: MutPtr<i32>,
  outSignal: MutPtr<i32>,
  options: i32,
): i32 {
  return rtProcWaitpid(pid, outExitCode, outSignal, options);
}

export function fsh_fish_proc_kill(pid: i32, sig: i32): i32 {
  return rtProcKill(pid, sig);
}
