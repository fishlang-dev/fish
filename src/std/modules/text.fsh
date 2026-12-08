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
