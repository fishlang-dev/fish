// Text utilities, imported as std:text: international domain names, slugs, HTML escaping, string
// distance, wrapping and case conversion.

// A domain as a URL's host holds it, each label outside ASCII as Punycode behind "xn--", or ""
// when it can't be a host, as node:url's domainToASCII gives it.
export function domainToASCII(domain: string): string {
  return __urlDomainAscii(domain);
}

// A domain with each "xn--" label decoded from Punycode, or "" when it can't be a host, as
// node:url's domainToUnicode gives it.
export function domainToUnicode(domain: string): string {
  return __urlDomainUnicode(domain);
}

// Letters NFKD leaves whole that a slug spells in ASCII, as npm's slugify and @sindresorhus/slugify
// write them.
const SLUG_LETTERS: Map<string, string> = new Map<string, string>([["ß", "ss"], ["æ", "ae"], ["Æ", "AE"], ["ø", "o"], ["Ø", "O"], ["œ", "oe"], ["Œ", "OE"], ["đ", "d"], ["Đ", "D"], ["ð", "d"], ["Ð", "D"], ["ł", "l"], ["Ł", "L"], ["þ", "th"], ["Þ", "TH"], ["ı", "i"]]);

// Text as a URL slug: diacritics stripped through NFKD, letters and digits of any script kept,
// every other run of characters one separator, none at either end, lowercased unless told not to.
export function slugify(text: string, options?: { separator?: string; lowercase?: boolean }): string {
  const separator = options?.separator ?? "-";
  let spelled = "";
  for (const c of text.normalize("NFKD").replace(/\p{M}+/gu, "")) spelled += SLUG_LETTERS.get(c) ?? c;
  let parts: string[] = [];
  for (const word of spelled.split(/[^\p{L}\p{N}]+/u)) if (word.length > 0) parts.push(word);
  const slug = parts.join(separator);
  return options?.lowercase === false ? slug : slug.toLowerCase();
}

// Text escaped for HTML, in elements and in attribute values quoted either way: & < > " and '
// as entities, as Bun.escapeHTML and npm's escape-html write them.
export function escapeHtml(text: string): string {
  const escaped = escapeMarkup(text);
  return escaped.includes("'") ? escaped.replaceAll("'", "&#39;") : escaped;
}

// HTML's character references read back as text: every named reference ending in ';' and every
// numeric one, as a browser reads them in text, which an unknown name leaves as written.
export function unescapeHtml(html: string): string {
  return decodeText(html);
}

function codePoints(s: string): i64[] {
  let out: i64[] = [];
  for (const c of s) out.push(c.codePointAt(0)! as i64);
  return out;
}

// The fewest single-character insertions, deletions and substitutions turning a into b, counted
// in code points.
export function levenshtein(a: string, b: string): i64 {
  const x = codePoints(a);
  const y = codePoints(b);
  let row: i64[] = [];
  for (let j: usize = 0; j <= y.length; j++) row.push(j as i64);
  for (let i: usize = 1; i <= x.length; i++) {
    let diagonal = row[0];
    row[0] = i as i64;
    for (let j: usize = 1; j <= y.length; j++) {
      const above = row[j];
      row[j] = Math.min(above + 1, row[j - 1] + 1, diagonal + (x[i - 1] === y[j - 1] ? 0 : 1));
      diagonal = above;
    }
  }
  return row[y.length];
}

// The Damerau-Levenshtein distance: Levenshtein's edits plus swapping two adjacent characters,
// with no limit on editing a substring more than once, in code points.
export function damerauLevenshtein(a: string, b: string): i64 {
  const x = codePoints(a);
  const y = codePoints(b);
  const n = x.length;
  const m = y.length;
  const far = (n + m) as i64;
  // d is (n + 2) by (m + 2), its first row and column the distance's upper bound.
  const width = m + 2;
  let d: i64[] = [];
  for (let k: usize = 0; k < (n + 2) * width; k++) d.push(0);
  d[0] = far;
  for (let i: usize = 0; i <= n; i++) {
    d[(i + 1) * width] = far;
    d[(i + 1) * width + 1] = i as i64;
  }
  for (let j: usize = 0; j <= m; j++) {
    d[j + 1] = far;
    d[width + j + 1] = j as i64;
  }
  // The last row each character was seen on in a.
  let seen = new Map<i64, usize>();
  for (let i: usize = 1; i <= n; i++) {
    let match: usize = 0;
    for (let j: usize = 1; j <= m; j++) {
      const k = seen.get(y[j - 1]) ?? 0;
      const l = match;
      let cost: i64 = 1;
      if (x[i - 1] === y[j - 1]) {
        cost = 0;
        match = j;
      }
      d[(i + 1) * width + j + 1] = Math.min(
        d[i * width + j] + cost,
        d[(i + 1) * width + j] + 1,
        d[i * width + j + 1] + 1,
        d[k * width + l] + ((i - k - 1) as i64) + 1 + ((j - l - 1) as i64),
      );
    }
    seen.set(x[i - 1], i);
  }
  return d[(n + 1) * width + m + 1];
}

// The candidate nearest the word by Levenshtein distance, the first of any tied, or null when
// there are none.
export function closest(word: string, candidates: Ref<string[]>): string | null {
  let best: string | null = null;
  let bestDistance: i64 = 0;
  for (const c of candidates) {
    const distance = levenshtein(word, c);
    if (best === null || distance < bestDistance) {
      best = c.clone();
      bestDistance = distance;
    }
  }
  return best;
}

// Text split into lines at "\r\n", "\n" or "\r", without the breaks; a break at the very end
// starts no further line, and empty text has none.
export function splitLines(text: string): string[] {
  if (text.length === 0) return [];
  let lines = text.split(/\r\n|\r|\n/);
  if (lines.length > 1 && lines[lines.length - 1].length === 0) lines.pop();
  return lines;
}

// The columns a code point takes in a terminal: 2 for East Asian wide and fullwidth characters
// and emoji, 0 for combining marks, joiners and variation selectors, 1 otherwise, as wcwidth and
// npm's string-width count them.
function columns(c: i64): i64 {
  if (c === 0x200B || c === 0x200C || c === 0x200D || c === 0x2060 || c === 0xFEFF || (c >= 0xFE00 && c <= 0xFE0F) || (c >= 0x0300 && c <= 0x036F) || (c >= 0x1AB0 && c <= 0x1AFF) || (c >= 0x1DC0 && c <= 0x1DFF) || (c >= 0x20D0 && c <= 0x20FF) || (c >= 0xFE20 && c <= 0xFE2F) || (c >= 0xE0100 && c <= 0xE01EF)) return 0;
  if ((c >= 0x1100 && c <= 0x115F) || (c >= 0x2E80 && c <= 0x303E) || (c >= 0x3041 && c <= 0x33FF) || (c >= 0x3400 && c <= 0x4DBF) || (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0xA000 && c <= 0xA4CF) || (c >= 0xAC00 && c <= 0xD7A3) || (c >= 0xF900 && c <= 0xFAFF) || (c >= 0xFE30 && c <= 0xFE4F) || (c >= 0xFF00 && c <= 0xFF60) || (c >= 0xFFE0 && c <= 0xFFE6) || (c >= 0x1F300 && c <= 0x1F64F) || (c >= 0x1F900 && c <= 0x1F9FF) || (c >= 0x1FA70 && c <= 0x1FAFF) || (c >= 0x20000 && c <= 0x3FFFD)) return 2;
  return 1;
}

// The columns text takes in a terminal, each character counted as `columns` counts it.
export function displayWidth(text: string): i64 {
  let width: i64 = 0;
  for (const c of text) width += columns(c.codePointAt(0)! as i64);
  return width;
}

// Text wrapped to lines of at most `width` columns, breaking at spaces and counting columns as
// displayWidth does. Line breaks already there are kept, and so is each line's leading
// indentation. A word wider than the width stands on a line of its own, or is cut at the width
// when `hard` is set.
export function wrap(text: string, width: i64, options?: { hard?: boolean }): string {
  const hard = options?.hard ?? false;
  let out: string[] = [];
  for (const line of splitLines(text)) {
    const trimmed = line.trimStart();
    const indent = line.slice(0, (line.length - trimmed.length) as i64);
    let current = indent.clone();
    let used = displayWidth(indent);
    let empty = true;
    for (const word of trimmed.split(" ")) {
      if (word.length === 0) continue;
      let rest = word.clone();
      let size = displayWidth(rest);
      if (!empty && used + 1 + size > width) {
        out.push(current);
        current = indent.clone();
        used = displayWidth(indent);
        empty = true;
      }
      while (hard && used + size > width && size > 0) {
        // Cut the word at the columns left, keeping at least one character on the line.
        let head = "";
        let headSize: i64 = 0;
        for (const c of rest) {
          const w = columns(c.codePointAt(0)! as i64);
          if (headSize > 0 && used + headSize + w > width) break;
          head += c;
          headSize += w;
        }
        out.push(current + head);
        rest = rest.slice(head.length as i64);
        size -= headSize;
        current = indent.clone();
        used = displayWidth(indent);
      }
      if (rest.length === 0) continue;
      current += empty ? rest : " " + rest;
      used += empty ? size : 1 + size;
      empty = false;
    }
    out.push(current);
  }
  return out.join("\n");
}

// Text with the indentation every non-blank line shares removed, as npm's dedent and ts-dedent
// remove it: a first line that is only a line break and a last line of only whitespace are
// dropped, and blank lines are left empty.
export function dedent(text: string): string {
  let lines = splitLines(text);
  if (lines.length > 1 && lines[0].trim().length === 0) lines.shift();
  if (lines.length > 1 && lines[lines.length - 1].trim().length === 0) lines.pop();
  let shared = -1;
  for (const line of lines) {
    if (line.trim().length === 0) continue;
    const indent = (line.length - line.trimStart().length) as i64;
    if (shared < 0 || indent < shared) shared = indent;
  }
  let out: string[] = [];
  for (const line of lines) out.push(line.trim().length === 0 ? "" : line.slice(shared < 0 ? 0 : shared));
  return out.join("\n");
}

// The words of an identifier or phrase, as change-case splits them: at every character that isn't
// a letter or digit, where a lowercase letter or digit meets an uppercase one, and before the last
// capital of a run followed by a lowercase letter, so "XMLHttpRequest" is XML, Http, Request.
// Letters outside ASCII count as letters; only ASCII punctuation and whitespace separate.
export function words(text: string): string[] {
  let out: string[] = [];
  let word = "";
  let chars: string[] = [];
  for (const c of text) chars.push(c);
  for (let i: usize = 0; i < chars.length; i++) {
    const c = chars[i];
    if (isSeparator(c)) {
      if (word.length > 0) out.push(word);
      word = "";
      continue;
    }
    if (word.length > 0 && isUpper(c)) {
      const before = chars[i - 1];
      const after = i + 1 < chars.length ? chars[i + 1] : "";
      if (!isUpper(before) || (after !== "" && isLower(after))) {
        out.push(word);
        word = "";
      }
    }
    word += c;
  }
  if (word.length > 0) out.push(word);
  return out;
}

function isSeparator(c: string): boolean {
  const code = c.charCodeAt(0) as i64;
  if (code >= 128) return c.trim().length === 0;
  return !((code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122));
}

function isUpper(c: string): boolean {
  return c !== c.toLowerCase();
}

function isLower(c: string): boolean {
  return c !== c.toUpperCase();
}

function capitalized(word: string): string {
  return word.slice(0, 1).toUpperCase() + word.slice(1).toLowerCase();
}

// "fooBarBaz": the first word lowercased, each later one capitalized.
export function toCamelCase(text: string): string {
  let out = "";
  for (const w of words(text)) out += out.length === 0 ? w.toLowerCase() : capitalized(w);
  return out;
}

// "FooBarBaz": every word capitalized.
export function toPascalCase(text: string): string {
  let out = "";
  for (const w of words(text)) out += capitalized(w);
  return out;
}

// The words joined by a separator, all lowercase or all uppercase. A loop rather than map, which
// comptime doesn't run.
function joined(text: string, separator: string, upper: boolean): string {
  let out = "";
  for (const w of words(text)) out += (out.length === 0 ? "" : separator) + (upper ? w.toUpperCase() : w.toLowerCase());
  return out;
}

// "foo_bar_baz".
export function toSnakeCase(text: string): string {
  return joined(text, "_", false);
}

// "foo-bar-baz".
export function toKebabCase(text: string): string {
  return joined(text, "-", false);
}

// "FOO_BAR_BAZ".
export function toConstantCase(text: string): string {
  return joined(text, "_", true);
}
