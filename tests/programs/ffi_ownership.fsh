// case: ffi_owned_freed_on_drop
// expect: written before the drop: 0
// expect: after the drop: hello
// expect: closed by hand: 0 bye
// expect: true
import { readFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { frees, owns, borrows } from "std:ffi";

@frees(fclose) @c class FILE {}
@owns declare function fopen(path: Ptr<u8>, mode: Ptr<u8>): MutPtr<FILE>;
@borrows declare function fputs(s: Ptr<u8>, @borrows f: MutPtr<FILE>): i32;
@borrows declare function fclose(@owns f: MutPtr<FILE>): i32;

function write(path: string, text: string, close: boolean): void throws IoError {
  const f = safeFopen(cString(path), cString("w"));
  if (f === null) return;
  safeFputs(cString(text), f);
  if (close) console.log("closed by hand:", safeFclose(f), readFileSync(path, "utf8"));
  else console.log("written before the drop:", readFileSync(path, "utf8").length);
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-ffi-"));
  write(join(dir, "a.txt"), "hello", false);
  console.log("after the drop:", readFileSync(join(dir, "a.txt"), "utf8"));
  write(join(dir, "b.txt"), "bye", true);
  console.log(safeFopen(cString(join(dir, "missing", "c.txt")), cString("r")) === null);
}
// case: ffi_owned_from_const_pointer
// expect: true
import { frees, owns } from "std:ffi";

@frees(fclose) @c class FILE {}
@owns declare function fdopen(fd: i32, mode: Ptr<u8>): Ptr<FILE>;
declare function fclose(f: MutPtr<FILE>): i32;

function main() {
  console.log(safeFdopen(-1, cString("r")) === null);
}
// case: ffi_unmarked_pointer
// error: 'f' of 'fputs' is a pointer; mark it '@borrows' or '@owns' so the wrapper knows who frees it
import { frees, borrows } from "std:ffi";
@frees(fclose) @c class FILE {}
declare function fclose(f: MutPtr<FILE>): i32;
@borrows declare function fputs(s: Ptr<u8>, f: MutPtr<FILE>): i32;
function main() {}
// case: ffi_owns_without_pointer
// error: '@owns' on 'abs' says the pointer it returns is the caller's to free
import { owns } from "std:ffi";
@owns declare function abs(n: i32): i32;
function main() {}
// case: ffi_owns_parameter_not_pointer
// error: '@owns' marks a pointer to a C type, as 'MutPtr<FILE>', and 'n' isn't one
import { borrows, owns } from "std:ffi";
@borrows declare function abs(@owns n: i32): i32;
function main() {}
// case: ffi_frees_not_a_class
// error: '@frees' applies to the class of a C type
import { frees } from "std:ffi";
@frees(free) declare function free(p: MutPtr<u8>): void;
function main() {}
// case: ffi_varargs
// error: 'printf' takes C varargs, which a safe wrapper can't pass on
import { borrows } from "std:ffi";
@borrows declare function printf(format: Ptr<u8>, ...args: CVarArgs): i32;
function main() {}
// case: ffi_unknown_decorator_on_declare
// error: 'nope' isn't a macro
@nope declare function abs(n: i32): i32;
function main() {}
// case: ffi_raw_declaration_kept
// expect: 3 3
import { borrows } from "std:ffi";
@borrows declare function abs(n: i32): i32;
function main() {
  console.log(safeAbs(-3), unsafe { abs(-3) });
}
