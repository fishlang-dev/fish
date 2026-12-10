// case: ffi_already_defined
declare function abs(n: i32): i32;

function abs(n: i32): i32 {
  return n;
}

function main() {}
// error: 'abs' is already defined
// case: ffi_c_string_block_owns
declare function strlen(s: Ptr<u8>): usize;

function main() {
  const n: i64 = 3;
  const p = match (n) {
    case 1 => cString("one"),
    case _ => cString("other" + n),
  };
  console.log(unsafe { strlen(p) });
  const m = ("x" + 12) |> cString(%) |> unsafe { strlen(%) };
  console.log(m);
  const q = n > 2 ? cString("yes!") : cString("no");
  console.log(unsafe { strlen(q) });
}
// expect: 6
// expect: 3
// expect: 4
// case: ffi_c_string_in_generator
declare function strlen(s: Ptr<u8>): usize;

function* lengths(words: string[]): Generator<usize> {
  yield unsafe { strlen(cString("abc")) };
  for (const w of words) {
    const n = unsafe { strlen(cString(w + "!")) };
    yield n;
    yield unsafe { strlen(cString(w)) } * 10;
  }
}

function main() {
  for (const n of lengths(["a", "bcd"])) console.log(n);
}
// expect: 3
// expect: 2
// expect: 10
// expect: 4
// expect: 30
// case: ffi_c_string_in_generator_kept
declare function strlen(s: Ptr<u8>): usize;

function* lengths(): Generator<usize> {
  const p = cString("abc");
  yield 1;
  yield unsafe { strlen(p) };
}

function main() {
  for (const n of lengths()) console.log(n);
}
// error: in an async function or a generator, 'cString' is given straight to a C function
// case: ffi_c_string_loop_exits
declare function strlen(s: Ptr<u8>): usize;

function fail(n: i64): void throws i64 {
  if (n > 0) throw n;
}

function ret(): i64 {
  let i = 0;
  do {
    if (i === 1) return i;
    i++;
  } while (unsafe { strlen(cString("w" + i)) } < 5);
  return -1;
}

function thr(): i64 throws i64 {
  let i = 0;
  do {
    fail(i);
    i++;
  } while (unsafe { strlen(cString("w" + i)) } < 5);
  return -1;
}

function upd(): i64 {
  for (let i = 0; i < 5; i = i + (unsafe { strlen(cString("u")) } as i64)) {
    if (i === 2) return i;
  }
  return -1;
}

function cond(): i64 {
  let i = 0;
  while (unsafe { strlen(cString("w" + i)) } < 5) {
    if (i === 3) return i;
    i++;
  }
  return -1;
}

function main() {
  console.log(ret(), upd(), cond());
  try {
    console.log(thr());
  } catch (e) {
    console.log("caught", e);
  }
}
// expect: 1 2 3
// expect: caught 1
// case: ffi_c_string_nul
declare function strlen(s: Ptr<u8>): usize;

function main() {
  console.log(unsafe { strlen(cString("fine")) });
  console.log(unsafe { strlen(cString("a\0bc")) });
}
// expect: 4
// panic: a string holding NUL can't cross to C
// case: ffi_c_strings
declare function strlen(s: Ptr<u8>): usize;
declare function getenv(name: Ptr<u8>): Ptr<u8>;
declare function strchr(s: Ptr<u8>, c: i32): Ptr<u8>;
declare function setenv(name: Ptr<u8>, value: Ptr<u8>, overwrite: i32): i32;

function length(s: string): usize {
  return unsafe { strlen(cString(s)) };
}

function main() {
  console.log(length("héllo"), length(""), length("a" + "b" + 3));
  const text = "find the comma, here";
  const rest = unsafe { fromCString(strchr(cString(text), 44)) };
  console.log(rest);
  unsafe {
    setenv(cString("FISH_FFI_TEST"), cString("from fish ✓"), 1);
  }
  const value = unsafe { getenv(cString("FISH_FFI_TEST")) };
  console.log(unsafe { fromCString(value) });
  const missing = unsafe { getenv(cString("FISH_FFI_NOT_SET")) };
  console.log(unsafe { missing.isNull() });
  let bad: u8[] = [104, 105, 255, 33, 226, 130, 0];
  console.log(unsafe { fromCString(ptrOf(bad[0])) });
  for (let i = 0; i < 3; i++) {
    const n = unsafe { strlen(cString("x" + i + "!")) };
    console.log(n);
  }
}
// expect: 6 0 3
// expect: , here
// expect: from fish ✓
// expect: true
// expect: hi�!�
// expect: 3
// expect: 3
// expect: 3
// case: ffi_call_c
declare function abs(n: i32): i32;
declare function llabs(n: i64): i64;
declare function sqrt(x: f64): f64;
declare function toupper(c: i32): i32;
declare function memset(at: MutPtr<u8>, value: i32, count: usize): MutPtr<u8>;
declare function adler32(start: u64, data: Ptr<u8>, length: u32): u64;
declare function exit(code: i32): void;
declare function isalpha(c: i32): i32;

function main() {
  const negative: i32 = -7;
  console.log(unsafe { abs(negative) }, unsafe { llabs(-9000000000) }, unsafe { sqrt(2.25) });
  const upper = unsafe { toupper(97) };
  console.log(upper, unsafe { isalpha(upper) } !== 0, unsafe { isalpha(49) } !== 0);
  let bytes: u8[] = [1, 2, 3, 4];
  unsafe {
    memset(mutPtrOf(bytes[1]), 9, 2);
  }
  console.log(bytes[0], bytes[1], bytes[2], bytes[3]);
  const text: u8[] = [87, 105, 107, 105, 112, 101, 100, 105, 97];
  console.log(unsafe { adler32(1, ptrOf(text[0]), 9) });
}
// link: z
// expect: 7 9000000000 1.5
// expect: 65 true false
// expect: 1 9 9 4
// expect: 300286872
// case: ffi_call_outside_unsafe
declare function abs(n: i32): i32;

function main() {
  console.log(abs(-1));
}
// error: calling the C function 'abs' can only happen inside 'unsafe { }': the compiler can't check what C code does
// case: ffi_from_c_string_outside
function main() {
  const p = cString("a");
  console.log(fromCString(p));
}
// error: 'fromCString' can only happen inside 'unsafe { }'
// case: ffi_generator
declare function* abs(n: i32): i32;

function main() {}
// error: a C function can't be a generator
// case: ffi_last_error
import { readFileSync } from "node:fs";

declare function access(path: Ptr<u8>, mode: i32): i32;

function main() {
  console.log(lastError().code);
  const failed = unsafe { access(cString("/no/such/fish/file"), 0) };
  console.log(failed);
  try {
    readFileSync("/", "utf8");
  } catch (e) {
    console.log(e.code);
  }
  const e = lastError();
  console.log(e.code, e.message);
}
// expect: E0
// expect: -1
// expect: EISDIR
// expect: ENOENT No such file or directory
// case: ffi_last_error_shadowed
function lastError(): string {
  return "mine";
}

function main() {
  console.log(lastError());
}
// expect: mine
// case: ffi_main
declare function main(): void;
// error: 'main' can't be a C function
// case: ffi_no_return_type
declare function rand();

function main() {}
// error: a C function needs its return type written, 'void' if it returns nothing
// case: ffi_object_result
type P = { x: i64 };
declare function make(): P;

function main() {}
// error: a C function can't return a '{ x: i64 }'; C gives numbers, booleans, raw pointers and '@c' structs
// case: ffi_rest_parameter
declare function printf(format: Ptr<u8>, ...rest: i64[]): i32;

function main() {}
// error: a C function's variadic arguments are written last, as '...args: CVarArgs'
// case: ffi_default_parameters
declare function ldexp(x: f64, exp: i32 = 1): f64;
declare function abs(n: i32 = -5): i32;
declare function strtol(s: Ptr<u8>, end: usize = 0, base: i32 = 10): i64;

function main() {
  console.log(unsafe { ldexp(3.0) }, unsafe { ldexp(3.0, 3) });
  console.log(unsafe { abs() }, unsafe { abs(-2) });
  console.log(unsafe { strtol(cString("42")) }, unsafe { strtol(cString("ff"), 0, 16) });
}
// expect: 6 24
// expect: 5 2
// expect: 42 255
// case: ffi_default_not_literal
const BASE: i32 = 10;
declare function strtol(s: Ptr<u8>, end: usize, base: i32 = BASE): i64;

function main() {}
// error: a C function's default is given in place of the argument at each call leaving it out, so it is a literal, as in '= 0'
// case: ffi_default_before_required
declare function ldexp(x: f64 = 1.0, exp: i32): f64;

function main() {}
// error: a parameter with a default has to come after the required ones
// case: ffi_default_wrong_type
declare function abs(n: i32 = true): i32;

function main() {
  console.log(unsafe { abs() });
}
// error: boolean
// case: ffi_default_variadic
declare function printf(format: Ptr<u8>, width: i32 = 0, ...args: CVarArgs): i32;

function main() {}
// error: a variadic C function's parameters can't have defaults
// case: ffi_optional_parameter
declare function abs(n?: i32): i32;

function main() {}
// error: a C function's parameter can't be optional, since C has no empty value to pass; give it a default, as in 'flags: i32 = 0'
// case: ffi_string_parameter
declare function puts(s: string): i32;

function main() {}
// error: a C function's parameter can't be a 'string'; C takes numbers, booleans, raw pointers like 'Ptr<u8>' and '@c' structs
// case: ffi_variadic
declare function snprintf(out: MutPtr<u8>, size: usize, format: Ptr<u8>, ...args: CVarArgs): i32;
declare function printf(format: Ptr<u8>, ...args: CVarArgs): i32;

function main() {
  let buf: u8[] = [];
  for (let i = 0; i < 64; i++) buf.push(0);
  const n: i32 = 42;
  const half: f32 = 0.5;
  const small: i8 = -5;
  unsafe {
    snprintf(mutPtrOf(buf[0]), 64, cString("%d %lld %.2f %.1f %d %d"), n, 9000000000, 2.25, half, small, true);
  }
  console.log(unsafe { fromCString(ptrOf(buf[0])) });
  unsafe {
    snprintf(mutPtrOf(buf[0]), 64, cString("%s|%c|%u"), cString("fish"), 65 as i32, 255 as u8);
  }
  console.log(unsafe { fromCString(ptrOf(buf[0])) });
  const written = unsafe { snprintf(mutPtrOf(buf[0]), 64, cString("none")) };
  console.log(written, unsafe { fromCString(ptrOf(buf[0])) });
  unsafe {
    printf(cString("%s %d\n"), cString("printf"), 7 as i32);
  }
  console.log("after");
}
// expect: 42 9000000000 2.25 0.5 -5 1
// expect: fish|A|255
// expect: 4 none
// expect: printf 7
// expect: after
// case: ffi_variadic_string_argument
declare function printf(format: Ptr<u8>, ...args: CVarArgs): i32;

function main() {
  unsafe {
    printf(cString("%s\n"), "fish");
  }
}
// error: a C function's variadic argument can't be a 'string'; C takes numbers, booleans and raw pointers like 'Ptr<u8>' there
// case: ffi_variadic_struct
@c
class Pair {
  a: i32 = 0;
  b: i32 = 0;
}

declare function show(p: Pair, ...args: CVarArgs): void;

function main() {}
// error: a variadic C function can't take or give a '@c' struct; pass a pointer to it
// case: ffi_variadic_too_few
declare function printf(format: Ptr<u8>, ...args: CVarArgs): i32;

function main() {
  unsafe {
    printf();
  }
}
// error: expected at least 1 argument, but got 0
// case: ffi_function_pointers
declare function qsort(base: MutPtr<i32>, count: usize, size: usize, compare: (a: Ptr<i32>, b: Ptr<i32>) => i32): void;

function ascending(a: Ptr<i32>, b: Ptr<i32>): i32 {
  return unsafe { a.read() - b.read() };
}

function descending(a: Ptr<i32>, b: Ptr<i32>): i32 {
  return unsafe { b.read() - a.read() };
}

function main() {
  let xs: i32[] = [5, -2, 9, 0, 3];
  unsafe {
    qsort(mutPtrOf(xs[0]), 5, sizeOf<i32>(), ascending);
  }
  console.log(xs[0], xs[1], xs[2], xs[3], xs[4]);
  unsafe {
    qsort(mutPtrOf(xs[0]), 5, sizeOf<i32>(), descending);
  }
  console.log(xs[0], xs[1], xs[2], xs[3], xs[4]);
}
// expect: -2 0 3 5 9
// expect: 9 5 3 0 -2
// case: ffi_function_pointer_arrow
declare function qsort(base: MutPtr<i32>, count: usize, size: usize, compare: (a: Ptr<i32>, b: Ptr<i32>) => i32): void;

function main() {
  let xs: i32[] = [2, 1];
  unsafe {
    qsort(mutPtrOf(xs[0]), 2, 4, (a: Ptr<i32>, b: Ptr<i32>): i32 => 0);
  }
}
// error: C takes a function pointer here, which is the name of a top-level function
// case: ffi_function_pointer_mismatch
declare function qsort(base: MutPtr<i32>, count: usize, size: usize, compare: (a: Ptr<i32>, b: Ptr<i32>) => i32): void;

function wider(a: Ptr<i64>, b: Ptr<i64>): i32 {
  return 0;
}

function main() {
  let xs: i32[] = [2, 1];
  unsafe {
    qsort(mutPtrOf(xs[0]), 2, 4, wider);
  }
}
// error: 'wider' doesn't match the C function pointer type
// case: ffi_function_pointer_type
declare function each(f: (s: string) => void): void;

function main() {}
// error: a C function pointer takes and gives numbers, booleans and raw pointers
// case: ffi_c_globals
declare let optind: i32;
declare const opterr: i32;

function main() {
  console.log(unsafe { optind }, unsafe { opterr });
  unsafe {
    optind = 5;
    optind += 2;
  }
  console.log(unsafe { optind });
}
// expect: 1 1
// expect: 7
// case: ffi_c_global_const_write
declare const opterr: i32;

function main() {
  unsafe {
    opterr = 0;
  }
}
// error: 'opterr' is a C global declared with 'declare const', which Fish only reads; declare it with 'declare let' to write it
// case: ffi_c_global_outside_unsafe
declare let optind: i32;

function main() {
  console.log(optind);
}
// error: reading the C global 'optind' can only happen inside 'unsafe { }'
// case: ffi_c_global_type
declare const optarg: string;

function main() {
  console.log(unsafe { optarg });
}
// error: the C global 'optarg' can't be a 'string'; a C global is a number, a boolean or a raw pointer
// case: ffi_arrays_from_pointers
declare function calloc(count: usize, size: usize): MutPtr<i32>;
declare function free(p: MutPtr<i32>): void;

function main() {
  const p = unsafe { calloc(4, 4) };
  unsafe {
    for (let i = 0; i < 4; i++) p.offset(i).write((i * 10) as i32);
  }
  const copied = unsafe { copyFrom(p, 4) };
  const view = unsafe { viewFrom(p, 3) };
  console.log(view.length, view[0], view[2]);
  unsafe {
    free(p);
  }
  console.log(copied.length, copied[1], copied[3]);
  const bytes = unsafe { copyFrom(cString("hey"), 3) };
  console.log(bytes[0], bytes[2]);
}
// expect: 3 0 20
// expect: 4 10 30
// expect: 104 121
// case: ffi_view_from_temporary
function main() {
  const view = unsafe { viewFrom(cString("abc"), 3) };
  console.log(view.length);
}
// error: 'viewFrom' borrows the variable holding its pointer
// case: ffi_copy_from_string_elements
function main() {
  const p = unsafe { nullPtr<string>() };
  const strings = unsafe { copyFrom(p, 0) };
  console.log(strings.length);
}
// error: 'copyFrom' reads elements as C lays them out
// case: ffi_copy_from_outside_unsafe
function main() {
  const p = cString("abc");
  console.log(copyFrom(p, 3).length);
}
// error: 'copyFrom' can only happen inside 'unsafe { }'
