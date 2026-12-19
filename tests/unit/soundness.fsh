// The soundness gate's reading of a run: which stderr lines report a fault, and which programs'
// reports may be their own.
import { holdsUnsafe, reportsOf } from "../../scripts/soundreports.fsh";

function same(got: string, want: string): void {
  assert(got === want, `got ${got}, want ${want}`);
}

test("ownership checks, sanitizers and leaks are reports; a panic's message is not", () => {
  const stderr = [
    "panicked at main.fsh:3:5:",
    "attempt to divide by zero",
    "fish: ownership: a value was dropped twice; safe Fish can't do this, so it is a bug in fishc, not in the program",
    "==4242==ERROR: AddressSanitizer: heap-use-after-free on address 0x602000000010",
    "==17==WARNING: MemorySanitizer: use-of-uninitialized-value",
    "WARNING: ThreadSanitizer: data race (pid=9)",
    "prelude.c:12:3: runtime error: signed integer overflow",
    "fish: leaked 2 allocations",
    "",
  ].join("\n");
  same(
    reportsOf(stderr, false).join("|"),
    "fish: ownership: a value was dropped twice; safe Fish can't do this, so it is a bug in fishc, not in the program|==4242==ERROR: AddressSanitizer: heap-use-after-free on address 0x602000000010|==17==WARNING: MemorySanitizer: use-of-uninitialized-value|WARNING: ThreadSanitizer: data race (pid=9)|prelude.c:12:3: runtime error: signed integer overflow|fish: leaked 2 allocations",
  );
  same(reportsOf("fish: leaked 2 allocations\n", true).join("|"), "");
  same(
    reportsOf("panicked at main.fsh:1:1:\nexplicit panic\n", false).join("|"),
    "",
  );
});

test("a program holds unsafe only by the word itself", () => {
  assert(
    holdsUnsafe("function main() {\n  unsafe { p.write(1); }\n}\n"),
    "an unsafe block",
  );
  assert(
    !holdsUnsafe("function main() {\n  const unsafely = 1;\n}\n"),
    "a name containing the word",
  );
});
