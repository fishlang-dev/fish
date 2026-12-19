// Markup that is escaped already, which is what a JSX element gives. Made from a string it takes
// the text as markup and escapes nothing, so that is for markup a program trusts.
class Html {
  private text: string;
  constructor(text: string) {
    this.text = text;
  }
  toString(): string {
    return this.text;
  }
  // A whole page: its root element after the doctype that keeps a browser out of quirks mode.
  static doctype(root: Html): Html {
    return new Html("<!DOCTYPE html>" + root.toString());
  }
  // Markup the program trusts, taken as it is: the explicit way past escaping.
  static raw(trusted: string): Html {
    return new Html(trusted);
  }
  // Plain text as markup, escaped as a string in an element is.
  static escape(text: string): Html {
    return new Html(__htmlEscape(text));
  }
  // The stylesheet fish.toml names under [jsx], with only the rules the program's JSX classes
  // reach, made while compiling; nothing when it names none.
  static stylesheet(): string {
    return __htmlStylesheet();
  }
  // The fragments in order, none escaped again; a string separator is text, so it is escaped,
  // and an Html one is markup already.
  static join(parts: Ref<Html[]>, sep?: string | Html): Html {
    let between = "";
    if (sep !== null)
      between = typeof sep === "string" ? __htmlEscape(sep) : sep.toString();
    let texts: string[] = [];
    for (const h of parts) texts.push(h.toString());
    return new Html(texts.join(between));
  }
}
function __htmlEscape(s: string): string {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}
function __htmlOf(text: string): Html {
  return new Html(text);
}
function __htmlFrom(h: Ref<Html>): string {
  return h.toString();
}
// What an element's '{...}' holds, as markup: a string escaped, a number written out, an Html or
// each of an array of them as it is, and nothing for null.
function __htmlChild(
  x: Ref<
    | string
    | i8
    | i16
    | i32
    | i64
    | isize
    | u8
    | u16
    | u32
    | u64
    | usize
    | f32
    | f64
    | Html
    | Html[]
    | null
  >,
): string {
  if (x === null) return "";
  if (typeof x === "string") return __htmlEscape(x);
  if (typeof x === "number") return JSON.stringify(x);
  if (x instanceof Html) return x.toString();
  let parts: string[] = [];
  for (const h of x) parts.push(h.toString());
  return parts.join("");
}
// One attribute as it is written in a tag: its name alone for true, nothing for false and null,
// and otherwise its value escaped between double quotes.
function __htmlAttr(
  name: string,
  value: Ref<
    | string
    | i8
    | i16
    | i32
    | i64
    | isize
    | u8
    | u16
    | u32
    | u64
    | usize
    | f32
    | f64
    | boolean
    | null
  >,
): string {
  if (value === null || value === false) return "";
  if (value === true) return " " + name;
  return (
    " " +
    name +
    '="' +
    __htmlEscape(typeof value === "string" ? value : JSON.stringify(value)) +
    '"'
  );
}
// A class attribute: a string as it is, or an array's strings that aren't empty joined by spaces,
// its false and null left out, and nothing when that leaves no name.
function __htmlClass(
  value: Ref<string | (string | boolean | null)[] | null>,
): string {
  if (value === null) return "";
  if (typeof value === "string") return ' class="' + __htmlEscape(value) + '"';
  let names: string[] = [];
  for (const x of value) {
    if (typeof x === "string" && x.length > 0) names.push(x);
  }
  return names.length === 0
    ? ""
    : ' class="' + __htmlEscape(names.join(" ")) + '"';
}
// A style attribute: a string as it is, or a record's entries as CSS declarations, a camelCase
// name written as CSS writes it, as React writes them, and an empty value left out.
function __htmlStyle(
  value: Ref<string | Record<string, string> | null>,
): string {
  if (value === null) return "";
  if (typeof value === "string") return ' style="' + __htmlEscape(value) + '"';
  let parts: string[] = [];
  for (const [name, v] of Object.entries(value)) {
    if (v.length > 0) parts.push(__htmlCssName(name) + ":" + v);
  }
  return parts.length === 0
    ? ""
    : ' style="' + __htmlEscape(parts.join(";")) + '"';
}
// backgroundColor as background-color and msTransform as -ms-transform; a custom property's
// name, starting with '--', is kept as written.
function __htmlCssName(name: string): string {
  if (name.startsWith("--")) return name;
  let out = "";
  for (const ch of name)
    out = out + (ch >= "A" && ch <= "Z" ? "-" + ch.toLowerCase() : ch);
  return out.startsWith("ms-") ? "-" + out : out;
}
