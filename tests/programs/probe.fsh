// `@probe declare function`: USDT tracepoints a call fires, which do nothing while untraced.
// case: probe_calls
// expect: served /users 200
// expect: served /items/7 404
// expect: done 3
@probe declare function requestDone(path: string, status: i64, cached: boolean): void;
@probe declare function tick(): void;
@probe declare function sized(small: u8, signed: i32, wide: u64): void;

function serve(path: string, status: i64): void {
  requestDone(path, status, false);
  console.log("served", path, status);
}

function main() {
  serve("/users", 200);
  const id = 7;
  serve(`/items/${id}`, 404);
  let n = 0;
  for (let i = 0; i < 3; i++) {
    tick();
    sized(255, -1, 42);
    n++;
  }
  console.log("done", n);
}
// case: probe_ir_dtrace
// os: darwin
// mode: llvm
// ir: declare void @"__dtrace_probe$fish$requestDone$v1$63686172202a$6c6f6e67"(ptr, i64)
// ir: call i32 @"__dtrace_isenabled$fish$requestDone$v1"()
// ir: .reference ___dtrace_stability$$fish$$v1$$1_1_0_1_1_0_1_1_0_1_1_0_1_1_0
// ir: call ptr @fsh_rt_str_cstring
@probe declare function requestDone(path: string, status: i64): void;

function main() {
  requestDone("/users", 200);
}
// case: probe_ir_stapsdt
// os: linux
// mode: llvm
// ir: @fish_requestDone_semaphore = hidden global i16 0, section ".probes", align 2
// ir: .pushsection .note.stapsdt
// ir: load volatile i16, ptr @fish_requestDone_semaphore
// ir: call ptr @fsh_rt_str_cstring
@probe declare function requestDone(path: string, status: i64): void;

function main() {
  requestDone("/users", 200);
}
// case: probe_on_function
// error: '@probe' marks a 'declare function', the tracepoint its calls fire
@probe
function requestDone(path: string): void {}

function main() {
  requestDone("/");
}
// case: probe_float_argument
// error: a probe's argument is an integer of up to 64 bits, a boolean or a string, which tracers read, not a 'number'
@probe declare function took(ms: f64): void;

function main() {
  took(1.5);
}
// case: probe_returns
// error: a probe gives nothing back, so its return type is 'void'
@probe declare function count(): i64;

function main() {
  console.log(count());
}
// case: probe_throws
// error: a probe is a plain declaration: not generic, async, a generator or throwing
@probe declare function failed(): void throws Error;

function main() {
  failed();
}
