// What 's matches T' and 'parsePattern<T>(s)' become calls of. Each alternative of T is its pieces in
// quasis and its holes in holes, ended by an empty one; a hole is string, number, or an integer
// type's least and greatest values.
function __patternMatches(
  s: string,
  quasis: string[],
  holes: string[],
): boolean {
  let q: usize = 0;
  let h: usize = 0;
  while (h < holes.length) {
    let kinds: string[] = [];
    while (holes[h] !== "") {
      kinds.push(holes[h]);
      h++;
    }
    h++;
    if (__patternFits(s, quasis, q, kinds)) return true;
    q += kinds.length + 1;
  }
  return false;
}

function __patternParse(
  s: string,
  quasis: string[],
  holes: string[],
): string | null {
  return __patternMatches(s, quasis, holes) ? s : null;
}

// Whether s is one alternative's string, its pieces from quasis[q], matched as TypeScript does:
// each hole but the last takes text up to the next piece's first occurrence (one character before
// another hole), the last what is left before the final piece.
function __patternFits(
  s: string,
  quasis: Ref<string[]>,
  q: usize,
  kinds: Ref<string[]>,
): boolean {
  const last = kinds.length;
  const head = quasis[q];
  if (last === 0) return s === head;
  const tail = quasis[q + last];
  if (
    !s.startsWith(head) ||
    !s.endsWith(tail) ||
    s.length < head.length + tail.length
  )
    return false;
  const end = (s.length - tail.length) as i64;
  let pos = head.length as i64;
  for (let i: usize = 0; i < last; i++) {
    let at = end;
    if (i + 1 < last) {
      const next = quasis[q + i + 1];
      at = next === "" ? (pos < end ? pos + 1 : -1) : s.indexOf(next, pos);
      if (at < 0 || at + (next.length as i64) > end) return false;
    }
    if (!__patternHole(s.slice(pos, at), kinds[i])) return false;
    if (i + 1 < last) pos = at + (quasis[q + i + 1].length as i64);
  }
  return true;
}

// Whether a hole takes text: any for a string, what JavaScript reads as a finite number for a
// float, and for an integer what one in its range prints as, so '-0' and '01' aren't integers.
function __patternHole(text: string, hole: string): boolean {
  if (hole === "string") return true;
  if (hole === "number") {
    if (text.trim() === "") return false;
    const num = Number(text);
    return num !== null && num - num === 0;
  }
  if (!/^-?(0|[1-9][0-9]*)$/.test(text) || text === "-0") return false;
  const space = hole.indexOf(" ");
  return (
    __patternAtMost(hole.slice(0, space), text) &&
    __patternAtMost(text, hole.slice(space + 1))
  );
}

// Whether the integer a is at most b, both written as an integer prints: with no leading zeros, a
// longer one is further from zero, and one as long compares as its text does.
function __patternAtMost(a: string, b: string): boolean {
  const an = a.startsWith("-");
  const bn = b.startsWith("-");
  if (an !== bn) return an;
  const x = an ? a.slice(1) : a;
  const y = bn ? b.slice(1) : b;
  if (x.length !== y.length)
    return an ? x.length > y.length : x.length < y.length;
  return an ? x >= y : x <= y;
}
