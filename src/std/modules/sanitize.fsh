// HTML sanitized against an allowlist, imported as std:sanitize: sanitizeHtml keeps the tags and
// attributes allowed, as npm's sanitize-html does with its defaults. The input is read as HTML's
// tokenizer reads it and written back from what was read, every text and attribute value decoded
// and then escaped, so a browser reads exactly the strings that were checked. Whatever the
// allowlist says, `script` and `style` are dropped with their content and no `on*` event handler
// or `srcdoc` attribute is kept.

// `allow` maps each tag kept to the attributes it keeps; `"*"` lists attributes every kept tag
// keeps, and a name ending in `*`, as `data-*`, keeps every attribute it begins. URL attributes
// keep only relative URLs and those whose scheme `allowedSchemes` lists.
export type SanitizeOptions = { allow?: Record<string, string[]>; allowedSchemes?: string[] };

export function sanitizeHtml(html: string, options: SanitizeOptions = {}): string {
  let tags = new Map<string, string[]>();
  let everywhere: string[] = [];
  if (options.allow === undefined) {
    for (const tag of DEFAULT_TAGS.split(" ")) tags.set(tag, tag === "a" ? ["href", "name", "target"] : []);
  } else {
    for (const [tag, attrs] of Object.entries(options.allow)) {
      const names = attrs.map((a) => a.toLowerCase());
      if (tag === "*") everywhere = names;
      else tags.set(tag.toLowerCase(), names);
    }
  }
  let s = new Sanitizer(tags, everywhere, options.allowedSchemes ?? ["http", "https", "ftp", "mailto", "tel"]);
  s.run(html);
  return s.out;
}

// sanitize-html's default allowedTags; of its default allowedAttributes only `a`'s apply, as `img`
// is not a default tag.
const DEFAULT_TAGS = "address article aside footer header h1 h2 h3 h4 h5 h6 hgroup main nav section blockquote dd div dl dt figcaption figure hr li ol p pre ul a abbr b bdi bdo br cite code data dfn em i kbd mark q rb rp rt rtc ruby s samp small span strong sub sup time u var wbr caption col colgroup table tbody td tfoot th thead tr";

const VOID = new Set<string>(["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]);

// Elements whose content the tokenizer reads as text up to their end tag. Their text is decoded
// as textarea's and title's is, so sanitizing the output again changes nothing.
const RAW_TEXT = new Set<string>(["script", "style", "xmp", "iframe", "noembed", "noframes", "noscript", "plaintext", "textarea", "title"]);

// sanitize-html's nonTextTags: when the tag is not kept, neither is its text.
const NON_TEXT = new Set<string>(["script", "style", "textarea", "option"]);

const URL_ATTRIBUTES = new Set<string>(["href", "src", "cite", "action", "formaction", "poster", "background", "data", "xlink:href"]);

type Attribute = { name: string; value: string };

class Sanitizer {
  tags: Map<string, string[]>;
  everywhere: string[];
  schemes: string[];
  out: string = "";
  private open: string[] = [];
  private skipping: boolean = false;

  constructor(tags: Map<string, string[]>, everywhere: string[], schemes: string[]) {
    this.tags = tags;
    this.everywhere = everywhere;
    this.schemes = schemes.map((s) => s.toLowerCase());
  }

  run(this: Mut<this>, html: string): void {
    const n = len(html);
    let i: i64 = 0;
    while (i < n) {
      const lt = html.indexOf("<", i);
      if (lt < 0) {
        this.text(html.slice(i), true);
        break;
      }
      if (lt > i) this.text(html.slice(i, lt), true);
      const next = html.charAt(lt + 1);
      if (isAsciiLetter(next)) {
        i = this.startTag(html, lt);
      } else if (next === "/" && isAsciiLetter(html.charAt(lt + 2))) {
        i = this.endTag(html, lt);
      } else if (next === "/" && lt + 2 >= n) {
        this.text("</", false);
        i = n;
      } else if (next === "/" || next === "?" || next === "!") {
        i = skipMarkup(html, lt);
      } else {
        this.text("<", false);
        i = lt + 1;
      }
    }
    while (this.open.length > 0) this.out += `</${this.open.pop()!}>`;
  }

  private text(this: Mut<this>, s: string, decode: boolean): void {
    if (this.skipping) return;
    this.out += escapeHtml(decode ? decodeText(s) : s);
  }

  // Reads the start tag at `lt` and its raw text, if it has any, and gives where reading goes on.
  // A tag the input ends inside is dropped, as the tokenizer drops it.
  private startTag(this: Mut<this>, html: string, lt: i64): i64 {
    const n = len(html);
    let j = nameEnd(html, lt + 1);
    const name = html.slice(lt + 1, j).toLowerCase();
    let attrs: Attribute[] = [];
    j = readAttributes(html, j, attrs);
    if (j > n) return n;
    const kept = this.tags.has(name) && name !== "script" && name !== "style";
    if (kept) {
      this.out += `<${name}${this.attributes(name, attrs)}`;
      if (VOID.has(name)) {
        this.out += " />";
      } else {
        this.out += ">";
        this.open.push(name);
      }
    } else if (name === "option") {
      this.skipping = true;
    }
    if (!RAW_TEXT.has(name)) return j;
    const end = name === "plaintext" ? n : rawTextEnd(html, j, name);
    if (kept || !NON_TEXT.has(name)) this.text(html.slice(j, end), true);
    return end;
  }

  private endTag(this: Mut<this>, html: string, lt: i64): i64 {
    const n = len(html);
    let j = nameEnd(html, lt + 2);
    const name = html.slice(lt + 2, j).toLowerCase();
    let ignored: Attribute[] = [];
    j = readAttributes(html, j, ignored);
    if (j > n) return n;
    if (name === "option") this.skipping = false;
    if (this.open.includes(name)) {
      while (true) {
        const top = this.open.pop()!;
        this.out += `</${top}>`;
        if (top === name) break;
      }
    }
    return j;
  }

  private attributes(this: Ref<this>, tag: string, attrs: Ref<Attribute[]>): string {
    let out = "";
    const listed = this.tags.get(tag);
    for (const a of attrs) {
      if (!safeName(a.name) || a.name.startsWith("on") || a.name === "srcdoc") continue;
      if (!(listed !== null && allows(listed, a.name)) && !allows(this.everywhere, a.name)) continue;
      const value = decodeText(a.value);
      if (URL_ATTRIBUTES.has(a.name) && !this.urlAllowed(value)) continue;
      if (a.name === "srcset" && !this.srcsetAllowed(value)) continue;
      out += ` ${a.name}="${escapeHtml(value)}"`;
    }
    return out;
  }

  private urlAllowed(this: Ref<this>, url: string): boolean {
    const scheme = urlScheme(url);
    return scheme === "" || this.schemes.includes(scheme);
  }

  // Every candidate's URL must be allowed. A data: URL's comma splits it, which only refuses more.
  private srcsetAllowed(this: Ref<this>, srcset: string): boolean {
    for (const candidate of srcset.split(",")) {
      const url = candidate.trim().split(/\s+/)[0];
      if (!this.urlAllowed(url)) return false;
    }
    return true;
  }
}

function isSpace(c: string): boolean {
  return c === " " || c === "\t" || c === "\n" || c === "\r" || c === "\f";
}

function nameEnd(html: string, from: i64): i64 {
  const n = len(html);
  let j = from;
  while (j < n && !isSpace(html.charAt(j)) && html.charAt(j) !== "/" && html.charAt(j) !== ">") j += 1;
  return j;
}

// Reads a tag's attributes from `j` into `attrs`, the first of each name only, and gives the index
// after its `>`, or past the end when the input ends inside the tag.
function readAttributes(html: string, from: i64, attrs: Mut<Attribute[]>): i64 {
  const n = len(html);
  let j = from;
  while (true) {
    while (j < n && (isSpace(html.charAt(j)) || html.charAt(j) === "/")) j += 1;
    if (j >= n) return n + 1;
    if (html.charAt(j) === ">") return j + 1;
    const start = j;
    j += 1;
    while (j < n && !isSpace(html.charAt(j)) && html.charAt(j) !== "/" && html.charAt(j) !== ">" && html.charAt(j) !== "=") j += 1;
    const name = html.slice(start, j).toLowerCase();
    let k = j;
    while (k < n && isSpace(html.charAt(k))) k += 1;
    let value = "";
    if (html.charAt(k) === "=") {
      k += 1;
      while (k < n && isSpace(html.charAt(k))) k += 1;
      const q = html.charAt(k);
      if (q === "\"" || q === "'") {
        const close = html.indexOf(q, k + 1);
        if (close < 0) return n + 1;
        value = html.slice(k + 1, close);
        j = close + 1;
      } else {
        const begin = k;
        while (k < n && !isSpace(html.charAt(k)) && html.charAt(k) !== ">") k += 1;
        value = html.slice(begin, k);
        j = k;
      }
    }
    if (!attrs.some((a) => a.name === name)) attrs.push({ name, value });
  }
}

// Where the raw text from `from` ends: at `</name` followed by a space, `/` or `>`, any case.
function rawTextEnd(html: string, from: i64, name: string): i64 {
  const n = len(html);
  const width = len(name);
  let at = from;
  while (true) {
    const found = html.indexOf("</", at);
    if (found < 0) return n;
    const after = html.charAt(found + 2 + width);
    if (html.slice(found + 2, found + 2 + width).toLowerCase() === name && (after === "" || isSpace(after) || after === "/" || after === ">")) return found;
    at = found + 2;
  }
}

// A comment, doctype, processing instruction or bogus comment at `lt`, dropped: where it ends.
function skipMarkup(html: string, lt: i64): i64 {
  const n = len(html);
  if (html.startsWith("<!--", lt)) {
    if (html.startsWith("<!-->", lt)) return lt + 5;
    if (html.startsWith("<!--->", lt)) return lt + 6;
    const dash = html.indexOf("-->", lt + 4);
    const bang = html.indexOf("--!>", lt + 4);
    if (dash < 0 && bang < 0) return n;
    if (bang < 0 || (dash >= 0 && dash < bang)) return dash + 3;
    return bang + 4;
  }
  const close = html.indexOf(">", lt + 2);
  return close < 0 ? n : close + 1;
}

function decodeText(s: string): string {
  let out = "";
  let i: i64 = 0;
  while (true) {
    const amp = s.indexOf("&", i);
    if (amp < 0) return out + s.slice(i);
    out += s.slice(i, amp);
    const end = entityEnd(s, amp);
    const bare = end < 0 ? numericEnd(s, amp) : -1;
    if (end >= 0) {
      out += decodeEntity(s.slice(amp, end));
      i = end;
    } else if (bare >= 0) {
      out += decodeEntity(s.slice(amp, bare) + ";");
      i = bare;
    } else {
      out += "&";
      i = amp + 1;
    }
  }
}

// Where a numeric reference with no `;` ends, as `&#106` that browsers still decode, or -1.
function numericEnd(s: string, amp: i64): i64 {
  if (s.charAt(amp + 1) !== "#") return -1;
  const hex = s.charAt(amp + 2) === "x" || s.charAt(amp + 2) === "X";
  let j = amp + (hex ? 3 : 2);
  const start = j;
  while (j - start < 7 && (hex ? isHex(s.charAt(j)) : isDigit(s.charAt(j)))) j += 1;
  return j > start && j - start <= (hex ? 6 : 7) ? j : -1;
}

function allows(listed: Ref<string[]>, name: string): boolean {
  for (const l of listed) {
    if (l === name) return true;
    if (l.endsWith("*") && name.startsWith(l.slice(0, -1))) return true;
  }
  return false;
}

// Only names made of these are written, whatever a wildcard allows.
function safeName(name: string): boolean {
  if (name === "") return false;
  const n = len(name);
  for (let i: i64 = 0; i < n; i++) {
    const c = name.charAt(i);
    if (!isAsciiAlnum(c) && c !== "-" && c !== "_" && c !== ":" && c !== ".") return false;
  }
  return true;
}
