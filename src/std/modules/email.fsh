// std:email: JSX components for email, as react-email shapes them, rendered to the table layouts
// and inline styles mail clients keep, and to plain text.
//
//   const mail = renderEmail(<Email><Body><Container><Text>Hi {name}</Text>
//     <Button href={url}>Confirm</Button></Container></Body></Email>);
//   await transport.sendMail({ to, subject, html: mail.html, text: mail.text });
//
// Each component takes `style`, a record of CSS properties in camelCase or as CSS writes them,
// laid over its own defaults and written inline.

// An email as sent: its HTML, and the plain text alternative made from it.
export type RenderedEmail = { html: string; text: string };

export type EmailProps = { lang?: string; dir?: string; children?: Html };
export type HeadProps = { title?: string; children?: Html };
export type PreviewProps = { children?: Html };
export type BoxProps = { style?: Record<string, string>; children?: Html };
export type HeadingProps = {
  as?: string;
  style?: Record<string, string>;
  children?: Html;
};
export type LinkProps = {
  href: string;
  style?: Record<string, string>;
  children?: Html;
};
export type ImgProps = {
  src?: string;
  cid?: string;
  alt?: string;
  width?: i64;
  height?: i64;
  style?: Record<string, string>;
};
export type HrProps = { style?: Record<string, string> };

const EMAIL_DOCTYPE =
  '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">';
// What every layout table carries, so clients that ignore CSS still lay it out.
const EMAIL_TABLE =
  ' align="center" width="100%" border="0" cellpadding="0" cellspacing="0" role="presentation"';

function emailEscape(s: string): string {
  return Html.escape(s).toString();
}

// backgroundColor as background-color; a name already in CSS's form is kept.
function emailCssName(name: string): string {
  let out = "";
  for (const ch of name)
    out = out + (ch >= "A" && ch <= "Z" ? "-" + ch.toLowerCase() : ch);
  return out;
}

// A style attribute: the defaults, each replaced by the given property of the same name, then the
// given properties the defaults don't have.
function emailStyle(
  defaults: Ref<[string, string][]>,
  given: Ref<Record<string, string> | null>,
): string {
  let written: [string, string][] = [];
  if (given !== null)
    for (const [k, v] of Object.entries(given))
      written.push([emailCssName(k), v.clone()]);
  let parts: string[] = [];
  for (const [k, v] of defaults) {
    let value = v.clone();
    for (const [gk, gv] of written) if (gk === k) value = gv.clone();
    if (value.length > 0) parts.push(k + ":" + value);
  }
  for (const [gk, gv] of written) {
    let known = false;
    for (const [k, _] of defaults) if (k === gk) known = true;
    if (!known && gv.length > 0) parts.push(gk + ":" + gv);
  }
  return parts.length === 0
    ? ""
    : ' style="' + emailEscape(parts.join(";")) + '"';
}

function emailChildren(children: Ref<Html | null>): string {
  return children === null ? "" : children.toString();
}

// The root element; renderEmail puts the doctype mail clients expect before it.
export function Email(props: EmailProps = {}): Html {
  const lang = props.lang ?? "en";
  const dir = props.dir ?? "ltr";
  return Html.raw(
    '<html lang="' +
      emailEscape(lang) +
      '" dir="' +
      emailEscape(dir) +
      '">' +
      emailChildren(props.children) +
      "</html>",
  );
}

export function Head(props: HeadProps = {}): Html {
  const title =
    props.title !== null
      ? "<title>" + emailEscape(props.title) + "</title>"
      : "";
  return Html.raw(
    '<head><meta content="text/html; charset=UTF-8" http-equiv="Content-Type"/><meta name="x-apple-disable-message-reformatting"/>' +
      title +
      emailChildren(props.children) +
      "</head>",
  );
}

// The line an inbox shows after the subject; hidden in the message itself and left out of its
// plain text.
export function Preview(props: PreviewProps = {}): Html {
  return Html.raw(
    '<div style="display:none;overflow:hidden;line-height:1px;opacity:0;max-height:0;max-width:0" data-skip-in-text="true">' +
      emailChildren(props.children) +
      "</div>",
  );
}

export function Body(props: BoxProps = {}): Html {
  return Html.raw(
    "<body" +
      emailStyle([], props.style) +
      ">" +
      emailChildren(props.children) +
      "</body>",
  );
}

// The centered column most emails hold their content in, 600 pixels wide at most.
export function Container(props: BoxProps = {}): Html {
  return Html.raw(
    "<table" +
      EMAIL_TABLE +
      emailStyle([["max-width", "37.5em"]], props.style) +
      '><tbody><tr style="width:100%"><td>' +
      emailChildren(props.children) +
      "</td></tr></tbody></table>",
  );
}

export function Section(props: BoxProps = {}): Html {
  return Html.raw(
    "<table" +
      EMAIL_TABLE +
      emailStyle([], props.style) +
      "><tbody><tr><td>" +
      emailChildren(props.children) +
      "</td></tr></tbody></table>",
  );
}

// A row of Columns side by side.
export function Row(props: BoxProps = {}): Html {
  return Html.raw(
    "<table" +
      EMAIL_TABLE +
      emailStyle([], props.style) +
      '><tbody style="width:100%"><tr style="width:100%">' +
      emailChildren(props.children) +
      "</tr></tbody></table>",
  );
}

export function Column(props: BoxProps = {}): Html {
  return Html.raw(
    "<td" +
      emailStyle([], props.style) +
      ">" +
      emailChildren(props.children) +
      "</td>",
  );
}

// A heading, h1 unless `as` names h2 to h6.
export function Heading(props: HeadingProps = {}): Html {
  const tag = props.as ?? "h1";
  assert(
    tag === "h1" ||
      tag === "h2" ||
      tag === "h3" ||
      tag === "h4" ||
      tag === "h5" ||
      tag === "h6",
    "a Heading is h1 to h6, not '" + tag + "'",
  );
  return Html.raw(
    "<" +
      tag +
      emailStyle([], props.style) +
      ">" +
      emailChildren(props.children) +
      "</" +
      tag +
      ">",
  );
}

export function Text(props: BoxProps = {}): Html {
  return Html.raw(
    "<p" +
      emailStyle(
        [
          ["font-size", "14px"],
          ["line-height", "24px"],
          ["margin", "16px 0"],
        ],
        props.style,
      ) +
      ">" +
      emailChildren(props.children) +
      "</p>",
  );
}

export function Link(props: LinkProps): Html {
  return Html.raw(
    '<a href="' +
      emailEscape(props.href) +
      '" target="_blank"' +
      emailStyle(
        [
          ["color", "#067df7"],
          ["text-decoration-line", "none"],
        ],
        props.style,
      ) +
      ">" +
      emailChildren(props.children) +
      "</a>",
  );
}

// A link drawn as a button, which clients that drop CSS padding still show as a link.
export function Button(props: LinkProps): Html {
  return Html.raw(
    '<a href="' +
      emailEscape(props.href) +
      '" target="_blank"' +
      emailStyle(
        [
          ["line-height", "100%"],
          ["text-decoration", "none"],
          ["display", "inline-block"],
          ["max-width", "100%"],
          ["mso-padding-alt", "0px"],
        ],
        props.style,
      ) +
      '><span style="max-width:100%;display:inline-block;line-height:120%">' +
      emailChildren(props.children) +
      "</span></a>",
  );
}

export function Img(props: ImgProps): Html {
  const src =
    props.src ??
    (props.cid !== null
      ? props.cid.startsWith("cid:")
        ? props.cid
        : "cid:" + props.cid
      : "");
  const alt = props.alt ?? "";
  const width =
    props.width !== null ? ' width="' + String(props.width) + '"' : "";
  const height =
    props.height !== null ? ' height="' + String(props.height) + '"' : "";
  return Html.raw(
    '<img alt="' +
      emailEscape(alt) +
      '" src="' +
      emailEscape(src) +
      '"' +
      width +
      height +
      emailStyle(
        [
          ["display", "block"],
          ["outline", "none"],
          ["border", "none"],
          ["text-decoration", "none"],
        ],
        props.style,
      ) +
      "/>",
  );
}

export function Hr(props: HrProps = {}): Html {
  return Html.raw(
    "<hr" +
      emailStyle(
        [
          ["width", "100%"],
          ["border", "none"],
          ["border-top", "1px solid #eaeaea"],
        ],
        props.style,
      ) +
      "/>",
  );
}

// The HTML of an email, after the XHTML doctype mail clients expect, and its plain text.
export function renderEmail(root: Html): RenderedEmail {
  const html = EMAIL_DOCTYPE + root.toString();
  return { html, text: plainText(html) };
}

function emailEntity(name: string): string {
  if (name === "amp") return "&";
  if (name === "lt") return "<";
  if (name === "gt") return ">";
  if (name === "quot") return '"';
  if (name === "#39" || name === "apos") return "'";
  if (name === "nbsp") return " ";
  if (name.startsWith("#x"))
    return String.fromCodePoint((parseInt(name.slice(2), 16) ?? 63) as u32);
  if (name.startsWith("#"))
    return String.fromCodePoint((parseInt(name.slice(1), 10) ?? 63) as u32);
  return "&" + name + ";";
}

// An attribute's value in a tag's text, or "" when it has none.
function emailAttr(tag: string, name: string): string {
  const at = tag.indexOf(" " + name + '="');
  if (at < 0) return "";
  const from = at + (name.length as i64) + 3;
  const to = tag.indexOf('"', from);
  return to < 0 ? "" : tag.slice(from, to);
}

// A tag's name, lowercased, without the slash of a closing tag.
function emailTagName(tag: string): string {
  let name = "";
  for (const ch of tag) {
    if (ch === "/" && name.length === 0) continue;
    if (ch === " " || ch === "/" || ch === "\t" || ch === "\n") break;
    name += ch;
  }
  return name.toLowerCase();
}

const EMAIL_BLOCKS = [
  "p",
  "div",
  "h1",
  "h2",
  "h3",
  "h4",
  "h5",
  "h6",
  "table",
  "tr",
  "ul",
  "ol",
  "li",
  "blockquote",
  "body",
];
const EMAIL_SKIPPED = ["head", "style", "script", "title"];

// The plain text of an email's HTML, as html-to-text gives it with react-email's options:
// paragraphs and headings apart, headings in capitals, a link's address after its text, images
// and the preview line left out.
export function plainText(html: string): string {
  let out = "";
  // Each open link: its address and where its text starts in out.
  let links: [string, i64][] = [];
  // The name of the element whose content is skipped, and how deep in it the scan is.
  let skipping = "";
  let depth = 0;
  let heading = 0;
  let i: i64 = 0;
  const n = html.length as i64;
  while (i < n) {
    const ch = html.slice(i, i + 1);
    if (ch === "<") {
      const close = html.indexOf(">", i);
      if (close < 0) break;
      const tag = html.slice(i + 1, close);
      i = close + 1;
      if (tag.startsWith("!")) continue;
      const name = emailTagName(tag);
      const closing = tag.startsWith("/");
      const selfClosing =
        tag.endsWith("/") ||
        name === "img" ||
        name === "br" ||
        name === "hr" ||
        name === "meta";
      if (skipping.length > 0) {
        if (name === skipping && !selfClosing) depth += closing ? -1 : 1;
        if (depth === 0) skipping = "";
        continue;
      }
      if (
        !closing &&
        !selfClosing &&
        (EMAIL_SKIPPED.includes(name) ||
          emailAttr(tag, "data-skip-in-text") === "true")
      ) {
        skipping = name;
        depth = 1;
        continue;
      }
      if (name === "br") out += "\n";
      else if (name === "hr") out += "\n\n---\n\n";
      else if (name === "a" && !closing)
        links.push([emailEntities(emailAttr(tag, "href")), out.length as i64]);
      else if (name === "a" && closing) {
        const link = links.pop();
        if (link !== undefined) {
          const [href, from] = link;
          const text = out.slice(from).trim();
          if (href.length > 0 && href !== text && !href.startsWith("#"))
            out += text.length > 0 ? " [" + href + "]" : href;
        }
      } else if (name === "td" && closing) out += " ";
      else if (
        name.length === 2 &&
        name.startsWith("h") &&
        name !== "hr" &&
        name !== "tr"
      ) {
        heading += closing ? -1 : 1;
        out += "\n\n";
      } else if (name === "p") out += "\n\n";
      else if (EMAIL_BLOCKS.includes(name)) out += "\n";
      continue;
    }
    if (skipping.length > 0) {
      i++;
      continue;
    }
    let end = html.indexOf("<", i);
    if (end < 0) end = n;
    let text = emailEntities(html.slice(i, end))
      .replaceAll("\n", " ")
      .replaceAll("\t", " ")
      .replaceAll("\r", " ");
    while (text.includes("  ")) text = text.replaceAll("  ", " ");
    if (heading > 0) text = text.toUpperCase();
    if (
      text.startsWith(" ") &&
      (out.length === 0 || out.endsWith(" ") || out.endsWith("\n"))
    )
      text = text.slice(1);
    out += text;
    i = end;
  }
  let lines: string[] = [];
  let blank = 0;
  for (const line of out.split("\n")) {
    const kept = line.trim();
    if (kept.length === 0) {
      blank++;
      continue;
    }
    if (lines.length > 0) lines.push(blank > 0 ? "\n" + kept : kept);
    else lines.push(kept);
    blank = 0;
  }
  return lines.join("\n");
}

function emailEntities(s: string): string {
  if (!s.includes("&")) return s;
  let out = "";
  let i: i64 = 0;
  const n = s.length as i64;
  while (i < n) {
    const ch = s.slice(i, i + 1);
    if (ch === "&") {
      const semi = s.indexOf(";", i);
      if (semi > i && semi - i <= 10) {
        out += emailEntity(s.slice(i + 1, semi));
        i = semi + 1;
        continue;
      }
    }
    out += ch;
    i++;
  }
  return out;
}
