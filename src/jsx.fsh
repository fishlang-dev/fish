import { catalogued, type CompileError } from "./diag.fsh";
import { expression } from "./expressions.fsh";
import { nextId } from "./ids.fsh";
import { isToken } from "./lexer.fsh";
import {
  NEST_OTHER,
  type Cursor,
  type Expr,
  type ObjectProp,
} from "./parser.fsh";

// JSX for server-side HTML. An element is turned, as it is read, into the calls that build its
// markup, so nothing after the parser meets JSX:
//   <p class={c}>Hi {name}</p>   is   __htmlOf("<p" + __htmlAttr("class", c) + ">Hi " + __htmlChild(name) + "</p>")
//   <Card title={t}>kids</Card>  is   Card({ title: t, children: __htmlOf("kids") })
// Markup written out is joined into string literals here, so only what a program computes is
// built when it runs. Std's `Html` holds markup already escaped: `__htmlChild` escapes a string
// and passes an `Html` through, and `__htmlAttr` writes one attribute, or nothing for `false`
// and `null`; `__htmlClass` and `__htmlStyle` write `class` and `style`, which also take an array
// of names and a record of declarations. A name starting with a capital, or holding a dot, is a
// component: a function called with its attributes as one object, its children as that
// object's `children`.

// The elements that have no content and no closing tag.
const VOID = [
  "area",
  "base",
  "br",
  "col",
  "embed",
  "hr",
  "img",
  "input",
  "link",
  "meta",
  "source",
  "track",
  "wbr",
];

type Name = { text: string; start: usize; end: usize };

// What a form's content submits: the `name`s written on its fields, a hidden input's apart, and
// whether every field is in sight, which a component or a computed child may hide.
type Fields = { names: Expr[]; hidden: Expr[]; complete: boolean };

// The elements a form submits a value of by `name`.
const FIELDS = ["input", "select", "textarea", "button"];

function literal(
  c: Mut<Cursor>,
  value: string,
  start: usize,
  end: usize,
): Expr {
  return { id: nextId(c.ids), kind: "string", value, start, end };
}

function called(
  c: Mut<Cursor>,
  callee: Expr,
  args: Expr[],
  start: usize,
  end: usize,
): Expr {
  return {
    id: nextId(c.ids),
    kind: "call",
    callee,
    typeArgs: [],
    args,
    optional: false,
    start,
    end,
  };
}

function helper(
  c: Mut<Cursor>,
  name: string,
  args: Expr[],
  start: usize,
  end: usize,
): Expr {
  const callee: Expr = { id: nextId(c.ids), kind: "ident", name, start, end };
  return called(c, callee, args, start, end);
}

// Adds markup known now to an element's pieces, joined to the piece before it when that is too.
function fixed(
  c: Mut<Cursor>,
  parts: Mut<Expr[]>,
  text: string,
  start: usize,
  end: usize,
): void {
  if (text === "") return;
  const last: Expr | undefined = parts.length > 0 ? parts.pop() : undefined;
  if (last !== undefined && last.kind === "string") {
    parts.push(literal(c, last.value + text, last.start, end));
    return;
  }
  if (last !== undefined) parts.push(last);
  parts.push(literal(c, text, start, end));
}

// An element's pieces as one string, each joined to the rest with `+`, from the last back.
function joined(c: Mut<Cursor>, parts: Expr[], start: usize, end: usize): Expr {
  if (parts.length === 0) return literal(c, "", start, end);
  let rest = parts;
  let out: Expr = rest.pop()!;
  while (rest.length > 0) {
    const left: Expr = rest.pop()!;
    const right: Expr = out;
    const from: usize = left.start;
    const to: usize = right.end;
    out = {
      id: nextId(c.ids),
      kind: "binary",
      op: "+",
      left,
      right,
      start: from,
      end: to,
    };
  }
  return out;
}

// Text as it stands in markup: what `__htmlChild` does to a string, done while compiling.
function escaped(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

// TypeScript's named entities, HTML 4's and `apos`, each as `name:code point`.
const ENTITIES =
  " quot:34 amp:38 apos:39 lt:60 gt:62 nbsp:160 iexcl:161 cent:162 pound:163 curren:164 yen:165 brvbar:166 sect:167 uml:168 copy:169 ordf:170 laquo:171 not:172 shy:173 reg:174 macr:175 deg:176 plusmn:177 sup2:178 sup3:179 acute:180 micro:181 para:182 middot:183 cedil:184 sup1:185 ordm:186 raquo:187 frac14:188 frac12:189 frac34:190 iquest:191 Agrave:192 Aacute:193 Acirc:194 Atilde:195 Auml:196 Aring:197 AElig:198 Ccedil:199 Egrave:200 Eacute:201 Ecirc:202 Euml:203 Igrave:204 Iacute:205 Icirc:206 Iuml:207 ETH:208 Ntilde:209 Ograve:210 Oacute:211 Ocirc:212 Otilde:213 Ouml:214 times:215 Oslash:216 Ugrave:217 Uacute:218 Ucirc:219 Uuml:220 Yacute:221 THORN:222 szlig:223 agrave:224 aacute:225 acirc:226 atilde:227 auml:228 aring:229 aelig:230 ccedil:231 egrave:232 eacute:233 ecirc:234 euml:235 igrave:236 iacute:237 icirc:238 iuml:239 eth:240 ntilde:241 ograve:242 oacute:243 ocirc:244 otilde:245 ouml:246 divide:247 oslash:248 ugrave:249 uacute:250 ucirc:251 uuml:252 yacute:253 thorn:254 yuml:255 OElig:338 oelig:339 Scaron:352 scaron:353 Yuml:376 fnof:402 circ:710 tilde:732 Alpha:913 Beta:914 Gamma:915 Delta:916 Epsilon:917 Zeta:918 Eta:919 Theta:920 Iota:921 Kappa:922 Lambda:923 Mu:924 Nu:925 Xi:926 Omicron:927 Pi:928 Rho:929 Sigma:931 Tau:932 Upsilon:933 Phi:934 Chi:935 Psi:936 Omega:937 alpha:945 beta:946 gamma:947 delta:948 epsilon:949 zeta:950 eta:951 theta:952 iota:953 kappa:954 lambda:955 mu:956 nu:957 xi:958 omicron:959 pi:960 rho:961 sigmaf:962 sigma:963 tau:964 upsilon:965 phi:966 chi:967 psi:968 omega:969 thetasym:977 upsih:978 piv:982 ensp:8194 emsp:8195 thinsp:8201 zwnj:8204 zwj:8205 lrm:8206 rlm:8207 ndash:8211 mdash:8212 lsquo:8216 rsquo:8217 sbquo:8218 ldquo:8220 rdquo:8221 bdquo:8222 dagger:8224 Dagger:8225 bull:8226 hellip:8230 permil:8240 prime:8242 Prime:8243 lsaquo:8249 rsaquo:8250 oline:8254 frasl:8260 euro:8364 image:8465 weierp:8472 real:8476 trade:8482 alefsym:8501 larr:8592 uarr:8593 rarr:8594 darr:8595 harr:8596 crarr:8629 lArr:8656 uArr:8657 rArr:8658 dArr:8659 hArr:8660 forall:8704 part:8706 exist:8707 empty:8709 nabla:8711 isin:8712 notin:8713 ni:8715 prod:8719 sum:8721 minus:8722 lowast:8727 radic:8730 prop:8733 infin:8734 ang:8736 and:8743 or:8744 cap:8745 cup:8746 int:8747 there4:8756 sim:8764 cong:8773 asymp:8776 ne:8800 equiv:8801 le:8804 ge:8805 sub:8834 sup:8835 nsub:8836 sube:8838 supe:8839 oplus:8853 otimes:8855 perp:8869 sdot:8901 lceil:8968 rceil:8969 lfloor:8970 rfloor:8971 lang:9001 rang:9002 loz:9674 spades:9824 clubs:9827 hearts:9829 diams:9830 ";

function character(code: i64 | undefined, written: string): string {
  if (code === undefined || code! > 0x10ffff) return written;
  return String.fromCodePoint(code! as u32);
}

// A JSX attribute string's value: its entities decoded as TypeScript decodes them, and one it
// doesn't know left as written.
function decoded(text: string): string {
  if (!text.includes("&")) return text;
  return text.replace(
    /&(?:#(\d+)|#x([\da-fA-F]+)|(\w+));/g,
    (
      written: string,
      decimal: string | undefined,
      hex: string | undefined,
      word: string | undefined,
    ): string => {
      if (decimal !== undefined) return character(parseInt(decimal!), written);
      if (hex !== undefined) return character(parseInt(hex!, 16), written);
      const at = ENTITIES.indexOf(` ${word!}:`);
      if (at < 0) return written;
      const from = at + (word!.length as i64) + 2;
      return character(
        parseInt(ENTITIES.slice(from, ENTITIES.indexOf(" ", from))),
        written,
      );
    },
  );
}

// An element's text as JSX reads it: on one line it is kept as written; over several, each
// line is trimmed where it meets a line break, empty lines go, and the rest are joined by a space.
function collapsed(text: string): string {
  if (!text.includes("\n")) return text;
  const lines = text.split("\n");
  let kept: string[] = [];
  for (let i: usize = 0; i < lines.length; i++) {
    let line = lines[i].replaceAll("\t", " ").replaceAll("\r", "");
    if (i > 0) line = line.trimStart();
    if (i + 1 < lines.length) line = line.trimEnd();
    if (line !== "") kept.push(line);
  }
  return kept.join(" ");
}

// A tag's or an attribute's name: a name with any `-`, `:` or `.` parts written against it.
/** @throws {CompileError} */
function name(c: Mut<Cursor>): Name {
  // Any word, since `class` and `for` are attributes.
  const first = c.token();
  if (first.kind !== "ident") throw c.error("parser.jsxName", []);
  c.next();
  let text = first.text;
  let end: usize = first.end;
  for (;;) {
    // Nothing past a tag's `>` may be looked at as a token: it is text.
    const joiner = c.token();
    if (
      joiner.kind !== "punct" ||
      (joiner.text !== "-" && joiner.text !== ":" && joiner.text !== ".") ||
      joiner.start !== end
    )
      break;
    const part = c.token(1);
    if (
      (part.kind !== "ident" && part.kind !== "int") ||
      part.start !== joiner.end
    )
      break;
    c.next();
    c.next();
    text += joiner.text + part.text;
    end = part.end;
  }
  return { text, start: first.start, end };
}

function isComponent(tag: string): boolean {
  const first = tag.slice(0, 1);
  return tag.includes(".") || (first >= "A" && first <= "Z");
}

// What a component's name refers to: a name, or a member of one.
function reference(c: Mut<Cursor>, tag: Ref<Name>): Expr {
  const names = tag.text.split(".");
  let out: Expr = {
    id: nextId(c.ids),
    kind: "ident",
    name: names[0],
    start: tag.start,
    end: tag.end,
  };
  for (let i: usize = 1; i < names.length; i++)
    out = {
      id: nextId(c.ids),
      kind: "member",
      object: out,
      name: names[i],
      optional: false,
      start: tag.start,
      end: tag.end,
    };
  return out;
}

// The content of an element named `tag`, or of a fragment when `tag` is "", up to and with its
// closing tag, added to `parts`.
/** @throws {CompileError} */
function children(
  c: Mut<Cursor>,
  parts: Mut<Expr[]>,
  tag: string,
  fields: Mut<Fields>,
): void {
  for (;;) {
    const raw = c.jsxText();
    fixed(c, parts, collapsed(raw.text), raw.start, raw.end);
    if (c.at("{")) {
      const open = c.next();
      // `{}` and a comment alone hold nothing.
      if (c.eat("}")) continue;
      const value = expression(c);
      const close = c.expect("}");
      if (value.kind === "string")
        fixed(c, parts, escaped(value.value), open.start, close.end);
      else {
        fields.complete = false;
        parts.push(helper(c, "__htmlChild", [value], open.start, close.end));
      }
      continue;
    }
    if (!isToken(c.peek(1), "/")) {
      c.enter(NEST_OTHER);
      const made = element(c, parts, fields);
      c.depth -= NEST_OTHER;
      const at: usize = c.end();
      if (made !== undefined)
        parts.push(helper(c, "__htmlFrom", [made], at, at));
      continue;
    }
    c.next();
    c.next();
    if (tag !== "") {
      const closing = name(c);
      if (closing.text !== tag)
        throw catalogued(
          "E0001",
          "parser.jsxClose",
          [tag, closing.text],
          closing.start,
          closing.end,
        );
    }
    c.expect(">");
    return;
  }
}

// An HTML element's attributes, each a name then its value, added to `parts`: one known now
// written out, and any other written by `__htmlAttr` when the program runs.
function attributes(
  c: Mut<Cursor>,
  parts: Mut<Expr[]>,
  listed: Mut<Expr[]>,
  link: Link | undefined,
  fields: Ref<Fields>,
): void {
  listed.reverse();
  while (listed.length > 0) {
    const named = listed.pop()!;
    const written = listed.pop()!;
    const text = named.kind === "string" ? named.value : "";
    const value =
      link !== undefined && text === link.attribute
        ? marked(c, written, link, fields)
        : written;
    if (value.kind === "bool" && value.value)
      fixed(c, parts, ` ${text}`, named.start, value.end);
    else if (value.kind === "string")
      fixed(
        c,
        parts,
        ` ${text}="${escaped(value.value)}"`,
        named.start,
        value.end,
      );
    else {
      const from: usize = named.start;
      const to: usize = value.end;
      // `class` also takes an array of names and `style` a record of declarations.
      if (text === "class")
        parts.push(helper(c, "__htmlClass", [value], from, to));
      else if (text === "style")
        parts.push(helper(c, "__htmlStyle", [value], from, to));
      else parts.push(helper(c, "__htmlAttr", [named, value], from, to));
    }
  }
}

// The attribute `name` an element's attributes, names then values, give last: a string as written,
// and null standing for a value computed.
function valueOf(listed: Ref<Expr[]>, name: string): Expr | undefined {
  let found: Expr | undefined = undefined;
  for (let i: usize = 0; i + 1 < listed.length; i += 2) {
    const named: Ref<Expr> = listed[i]!;
    if (named.kind !== "string" || named.value !== name) continue;
    const value: Ref<Expr> = listed[i + 1]!;
    if (value.kind === "string")
      found = {
        id: value.id,
        kind: "string",
        value: value.value,
        start: value.start,
        end: value.end,
      };
    else
      found = {
        id: value.id,
        kind: "null",
        start: value.start,
        end: value.end,
      };
  }
  return found;
}

// A field's `name` kept for the form around it, a hidden input's apart; a name computed or spread
// leaves the form's fields out of sight.
function submitted(
  fields: Mut<Fields>,
  listed: Ref<Expr[]>,
  spreads: boolean,
  tag: string,
): void {
  if (spreads) {
    fields.complete = false;
    return;
  }
  const named = valueOf(listed, "name");
  if (named === undefined) return;
  if (named.kind !== "string") {
    fields.complete = false;
    return;
  }
  const kind = valueOf(listed, "type");
  if (
    tag === "input" &&
    kind !== undefined &&
    kind.kind === "string" &&
    kind.value.toLowerCase() === "hidden"
  )
    fields.hidden.push(named);
  else fields.names.push(named);
}

// A link the checker verifies against the program's routes: the attribute holding its path and the
// method it is followed with, "" when the program computes it.
type Link = { attribute: string; method: string };

// Whether a path is one of this site's, written from its root.
function rooted(value: Ref<Expr>): boolean {
  const text =
    value.kind === "string"
      ? value.value
      : value.kind === "template"
        ? value.quasis[0]!
        : "";
  return text.startsWith("/") && !text.startsWith("//");
}

// The link an `<a>` or a `<form>` follows, when its path is written out: an `<a>` is followed with
// GET, a form with its method, GET when it names none, and one with a `dialog` method not at all.
function linked(tag: string, listed: Ref<Expr[]>): Link | undefined {
  const attribute = tag === "a" ? "href" : tag === "form" ? "action" : "";
  if (attribute === "") return undefined;
  let found = false;
  for (let i: usize = 0; i + 1 < listed.length; i += 2) {
    const named: Ref<Expr> = listed[i]!;
    if (
      named.kind === "string" &&
      named.value === attribute &&
      rooted(listed[i + 1]!)
    )
      found = true;
  }
  if (!found) return undefined;
  if (tag === "a") return { attribute, method: "GET" };
  const method = valueOf(listed, "method");
  if (method === undefined) return { attribute, method: "GET" };
  if (method.kind !== "string") return { attribute, method: "" };
  const upper = method.value.toUpperCase();
  return upper === "GET" || upper === "POST"
    ? { attribute, method: upper }
    : undefined;
}

// A link's path handed to the checker with what it needs to verify it:
// `__htmlRoute(path, method, complete, ...names, null, ...hidden)`, which it replaces with the path.
function marked(
  c: Mut<Cursor>,
  value: Expr,
  link: Ref<Link>,
  fields: Ref<Fields>,
): Expr {
  if (!rooted(value)) return value;
  const start: usize = value.start;
  const end: usize = value.end;
  let args: Expr[] = [
    value,
    literal(c, link.method, start, end),
    { id: nextId(c.ids), kind: "bool", value: fields.complete, start, end },
  ];
  for (const n of fields.names)
    args.push(literal(c, n.kind === "string" ? n.value : "", n.start, n.end));
  args.push({ id: nextId(c.ids), kind: "null", start, end });
  for (const n of fields.hidden)
    args.push(literal(c, n.kind === "string" ? n.value : "", n.start, n.end));
  return helper(c, "__htmlRoute", args, start, end);
}

// One element or fragment at the cursor's `<`: an HTML element's markup added to `parts`, or a
// component's call, which gives an Html, handed back.
/** @throws {CompileError} */
function element(
  c: Mut<Cursor>,
  parts: Mut<Expr[]>,
  fields: Mut<Fields>,
): Expr | undefined {
  const open = c.expect("<");
  if (c.eat(">")) {
    children(c, parts, "", fields);
    return undefined;
  }
  const tag = name(c);
  const component = isComponent(tag.text);
  let props: ObjectProp[] = [];
  // An HTML element's attributes in order, each a name then its value, or a spread.
  let listed: Expr[] = [];
  let spreads = false;
  if (component) fields.complete = false;
  else fixed(c, parts, `<${tag.text}`, open.start, tag.end);
  while (!c.at(">") && !c.at("/")) {
    if (c.at("{")) {
      const brace = c.next();
      c.expect("...");
      const value = expression(c);
      const close = c.expect("}");
      if (component)
        props.push({
          id: nextId(c.ids),
          kind: "spread",
          value,
          start: brace.start,
          end: close.end,
        });
      else {
        listed.push({
          id: nextId(c.ids),
          kind: "spread",
          value,
          start: brace.start,
          end: close.end,
        });
        spreads = true;
      }
      continue;
    }
    const attribute = name(c);
    let value: Expr | undefined = undefined;
    if (!c.eat("="))
      value = {
        id: nextId(c.ids),
        kind: "bool",
        value: true,
        start: attribute.start,
        end: attribute.end,
      };
    else {
      const written = c.jsxAttribute();
      if (written !== undefined)
        value = literal(c, decoded(written.text), written.start, written.end);
      else {
        if (!c.at("{")) throw c.error("parser.jsxValue", []);
        c.next();
        value = expression(c);
        c.expect("}");
      }
    }
    const end: usize = c.end();
    if (component)
      props.push({
        id: nextId(c.ids),
        kind: "property",
        key: attribute.text,
        value: value!,
        start: attribute.start,
        end,
      });
    else {
      listed.push(literal(c, attribute.text, attribute.start, attribute.end));
      listed.push(value!);
    }
  }
  if (!component && FIELDS.includes(tag.text))
    submitted(fields, listed, spreads, tag.text);
  const closed = c.at("/");
  // A form's content is read before its attributes are written, so its link carries the fields.
  let content: Expr[] = [];
  let own: Fields = { names: [], hidden: [], complete: true };
  const link = component || spreads ? undefined : linked(tag.text, listed);
  const holds = tag.text === "form" && link !== undefined && !closed;
  if (holds) {
    c.next();
    children(c, content, tag.text, own);
  }
  // Which of two attributes of one name is written last is the checker's to settle once a spread
  // is among them, as only it knows a spread's fields.
  if (spreads) {
    const from: usize = listed[0]!.start;
    const to: usize = c.end();
    parts.push(helper(c, "__htmlAttrs", listed, from, to));
  } else attributes(c, parts, listed, link, own);
  if (holds) {
    const at: usize = c.end();
    fixed(c, parts, ">", at, at);
    content.reverse();
    while (content.length > 0) {
      const p = content.pop()!;
      if (p.kind === "string") fixed(c, parts, p.value, p.start, p.end);
      else parts.push(p);
    }
    fixed(c, parts, "</form>", at, at);
    return undefined;
  }
  c.eat("/");
  const end = c.expect(">");
  if (!component) {
    fixed(c, parts, ">", end.start, end.end);
    if (VOID.includes(tag.text)) {
      if (!closed)
        throw catalogued(
          "E0001",
          "parser.jsxEmpty",
          [tag.text],
          tag.start,
          tag.end,
        );
      return undefined;
    }
    if (!closed) children(c, parts, tag.text, fields);
    const at: usize = c.end();
    fixed(c, parts, `</${tag.text}>`, at, at);
    return undefined;
  }
  let inner: Expr[] = [];
  if (!closed) children(c, inner, tag.text, fields);
  const last: usize = c.end();
  if (inner.length > 0) {
    const text = joined(c, inner, open.start, last);
    const held = helper(c, "__htmlOf", [text], open.start, last);
    props.push({
      id: nextId(c.ids),
      kind: "property",
      key: "children",
      value: held,
      start: open.start,
      end: last,
    });
  }
  const args: Expr[] =
    props.length === 0
      ? []
      : [
          {
            id: nextId(c.ids),
            kind: "object",
            props,
            start: open.start,
            end: last,
          },
        ];
  const callee = reference(c, tag);
  return called(c, callee, args, open.start, last);
}

// The JSX element or fragment at the cursor, as the expression that builds its Html.
/** @throws {CompileError} */
export function jsx(c: Mut<Cursor>): Expr {
  const start: usize = c.peek().start;
  let parts: Expr[] = [];
  let fields: Fields = { names: [], hidden: [], complete: true };
  const made = element(c, parts, fields);
  // A comment inside an element is part of its text as written, which is how the formatter prints
  // it, so it isn't kept to be placed a second time. Nothing past the element is scanned yet.
  while (
    c.lex.comments.length > 0 &&
    c.lex.comments[c.lex.comments.length - 1].start >= start
  )
    c.lex.comments.pop();
  // A component alone is its own call, which gives an Html already.
  if (made !== undefined) return made;
  const end: usize = c.end();
  const text = joined(c, parts, start, end);
  return helper(c, "__htmlOf", [text], start, end);
}
