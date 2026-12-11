// What scripts/soundness.fsh reads from a run: the reports in its stderr that say safe Fish went
// wrong, and whether a program holds `unsafe`, which makes a report possibly the program's own.

// Each line of `stderr` that reports a fault: an ownership check's, a sanitizer's, or a block never
// dropped. A `--panic=abort` program ends without dropping what it holds, so its leaks aren't one.
export function reportsOf(stderr: string, abort: boolean): string[] {
  let out: string[] = [];
  for (const line of stderr.split("\n")) {
    const fault =
      line.startsWith("fish: ownership: ") ||
      /^==\d+==(ERROR|WARNING): \w+Sanitizer/.test(line) ||
      line.startsWith("WARNING: ThreadSanitizer") ||
      / runtime error: /.test(line);
    if (fault || (!abort && line.startsWith("fish: leaked ")))
      out.push(line.trim());
  }
  return out;
}

// Whether a program's source holds `unsafe`: a raw pointer, or a call into C, can break what the
// compiler guarantees, so a report from it is not taken as the compiler's.
export function holdsUnsafe(src: string): boolean {
  return /\bunsafe\b/.test(src);
}
