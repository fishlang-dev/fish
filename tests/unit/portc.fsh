// `fishc port --from-c`: a C file's functions read through clang as unsafe Fish keeping the C
// ABI, pointer suggestions from how each parameter is used, and the C file's own tests run against
// the C build and the port side by side.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { portCFile } from "../../src/portc.fsh";
import { fishc, removed, same, scratch } from "./support.fsh";

function put(path: string, text: string): void {
  try {
    writeFileSync(path, text);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

// No `char` here: whether it is signed, and so the Fish type of a C string, depends on the target.
const LIBRARY = `#include <stdint.h>
#include <stdlib.h>

struct counter { int64_t total; uint32_t hits; };

struct counter *counter_new(void) {
  struct counter *c = malloc(sizeof(struct counter));
  c->total = 0;
  c->hits = 0;
  return c;
}

void counter_add(struct counter *c, const int64_t *xs, size_t n) {
  for (size_t i = 0; i < n; i++) {
    c->total += xs[i];
    c->hits++;
  }
}

int first_positive(const int *a, int n) {
  int i = 0;
  while (i < n && a[i] <= 0) i++;
  return i == n ? -1 : a[i];
}

void counter_free(struct counter *c) { free(c); }

int shared = 0;
int bump(void) { return ++shared; }
`;

const WANT = `// Ported by 'fishc port --from-c' from lib.c: unsafe Fish keeping the C ABI.

declare function malloc(a0: u64): MutPtr<u8>;
declare function free(a0: MutPtr<u8>): void;

@c
class counter {}

export function counter_new(): MutPtr<counter> {
  unsafe {
    let c: MutPtr<counter> = (malloc(16) as MutPtr<counter>);
    (((c) as usize + 0) as MutPtr<i64>).write((0 as i64));
    (((c) as usize + 8) as MutPtr<u32>).write((0 as u32));
    return c;
  }
}

export function counter_add(c: MutPtr<counter>, xs: MutPtr<i64>, n: u64): void {
  unsafe {
    for (let i: u64 = (0 as u64); (i < n); i = i.wrappingAdd(1)) {
      (((c) as usize + 0) as MutPtr<i64>).write(((((c) as usize + 0) as MutPtr<i64>).read() + xs.offset(i as i64).read()));
      (((c) as usize + 8) as MutPtr<u32>).write((((c) as usize + 8) as MutPtr<u32>).read().wrappingAdd(1));
    }
  }
}

export function first_positive(a: MutPtr<i32>, n: i32): i32 {
  unsafe {
    let i: i32 = 0;
    while (((i < n) && (a.offset(i as i64).read() <= 0))) {
      i = (i + 1);
    }
    return ((i === n) ? -1 : a.offset(i as i64).read());
  }
}

export function counter_free(c: MutPtr<counter>): void {
  unsafe {
    free((c as MutPtr<u8>));
  }
}
`;

const NOTES = `skipped shared: C global variables aren't ported yet
skipped bump: it reads the global 'shared', which isn't ported yet
suggest counter_new(): returns an owned 'counter', since what it returns came from an allocator
suggest counter_add(c): 'Mut<counter>', since it reaches one value through it and writes through it
suggest counter_add(xs): 'Ref<i64[]>', since it indexes it and only reads through it
suggest first_positive(a): 'Ref<i32[]>', since it indexes it and only reads through it
suggest counter_free(c): an owned 'counter', since it frees it
`;

const STRINGS = `uint32_t mix(uint32_t h, const char *s) {
  while (*s) h = (h ^ (uint8_t)*s++) * 16777619u;
  return h;
}

`;

const TESTS = `#include <stdio.h>
#include <stdint.h>
#include <stddef.h>
struct counter { int64_t total; uint32_t hits; };
struct counter *counter_new(void); void counter_add(struct counter *c, const int64_t *xs, size_t n);
uint32_t mix(uint32_t h, const char *s); int first_positive(const int *a, int n); void counter_free(struct counter *c);
int main(void) {
  struct counter *c = counter_new();
  int64_t xs[4] = {5, -2, 40, 7};
  counter_add(c, xs, 4);
  counter_add(c, xs, 2);
  printf("%lld %u\\n", (long long)c->total, c->hits);
  counter_free(c);
  printf("%u %u\\n", mix(2166136261u, "fish"), mix(0, ""));
  int a[5] = {-1, 0, -3, 8, 9}, b[2] = {-1, -2};
  printf("%d %d\\n", first_positive(a, 5), first_positive(b, 2));
  return 0;
}
`;

test("a C file's functions become unsafe Fish, the rest listed, its pointers given suggestions", () => {
  const dir = scratch("fish-portc-");
  try {
    put(join(dir, "lib.c"), LIBRARY);
    const ran = fishc(dir, ["port", "--from-c", "lib.c"]);
    same(ran.out, WANT, "the port");
    same(ran.err, NOTES, "what was left out, and the suggestions");
  } finally {
    removed(dir);
  }
});

test("the C file's tests give the same output linked to the C build and to the port", () => {
  const dir = scratch("fish-portc-");
  try {
    put(join(dir, "lib.c"), LIBRARY + STRINGS);
    put(join(dir, "test.c"), TESTS);
    const ran = fishc(dir, [
      "port",
      "--from-c",
      "lib.c",
      "-o",
      "lib.fsh",
      "--compare",
      "test.c",
    ]);
    same(String(ran.code), "0", `the comparison's exit code, with ${ran.err}`);
    same(
      ran.out,
      "stdout: same\nstderr: same\nexit code: same (0)\nthe port matches the original\n",
      "the comparison",
    );
  } finally {
    removed(dir);
  }
});

test("a C file clang can't read is refused with clang's message", () => {
  let failed = false;
  try {
    portCFile("/nonexistent/lib.c", "clang", []);
  } catch (_e) {
    failed = true;
  }
  same(String(failed), "true", "the refusal");
});
