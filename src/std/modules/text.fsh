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
