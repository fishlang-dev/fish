// case: jsx_element
// expect: <p class="note" id="n&lt;1&gt;" data-count="3" hidden>Hi Ann &amp; &lt;Bob&gt;, 3 of 2.5</p>
// expect: <p>plain</p>
// An element is an Html: text in braces is escaped, attributes are written out, a true one is its
// name alone, and a false or null one is left out.
function main() {
  const name = "Ann & <Bob>";
  const id = "n<1>";
  const count: i64 = 3;
  const off = false;
  const missing: string | null = null;
  const p = <p class="note" id={id} data-count={count} hidden={count > 2} disabled={off} title={missing}>Hi {name}, {count} of {2.5}</p>;
  console.log(p.toString());
  console.log(<p>{"plain"}</p>.toString());
}
// case: jsx_components
// expect: <div class="card"><h2>News</h2><p>one</p><p>two</p></div>
// expect: <div class="card"><h2>Empty</h2></div>
// expect: <footer>2026</footer>
// A name with a capital is a function called with its attributes as one object, its children as
// that object's children; one with neither is called with nothing.
type CardProps = { title: string; children?: Html };
function Card(props: CardProps): Html {
  return <div class="card"><h2>{props.title}</h2>{props.children}</div>;
}
function Footer(): Html {
  return <footer>{2026}</footer>;
}
function main() {
  const news = <Card title="News"><p>one</p><p>two</p></Card>;
  console.log(news.toString());
  console.log(<Card title={"Empty"} />.toString());
  console.log(<Footer />.toString());
}
// case: jsx_lists_and_fragments
// expect: <ul><li>a</li><li>b &amp; c</li></ul>
// expect: <b>x</b><i>y</i>
// expect: <p>some</p><p></p>
// An array of Html is each of them in turn, a fragment is its children, and null is nothing.
function main() {
  const items = ["a", "b & c"];
  const list = <ul>{items.map((item) => <li>{item}</li>)}</ul>;
  console.log(list.toString());
  const both = <><b>x</b><i>y</i></>;
  console.log(both.toString());
  const shown = items.length > 1;
  const maybe = <><p>{shown ? <>some</> : null}</p><p>{shown ? null : <>none</>}</p></>;
  console.log(maybe.toString());
}
// case: jsx_text
// expect: <p>one two <b>three</b> four</p>
// expect: <p> kept as written </p>
// expect: <p>&copy; 5 &lt; 6</p>
// Text over several lines is trimmed where it meets a line break and joined by a space; on one
// line it is kept as written, and an entity written out stays as it is.
function main() {
  const a = (
    <p>
      one
      two <b>three</b> four
    </p>
  );
  console.log(a.toString());
  console.log(<p> kept as written </p>.toString());
  console.log(<p>&copy; 5 &lt; 6</p>.toString());
}
// case: jsx_void_elements
// expect: <div><br><img src="a.png" alt="it&#39;s"><input disabled><span></span></div>
// An element with no content is written closed and has no closing tag in the markup.
function main() {
  const d = <div><br /><img src="a.png" alt="it's" /><input disabled /><span /></div>;
  console.log(d.toString());
}
// case: jsx_in_expressions
// expect: 3 <em>2</em> true
// expect: [<b>1</b>]
// An element stands wherever an expression does, and a comparison beside one is still one.
function wrap(h: Html): string {
  return `[${h.toString()}]`;
}
function main() {
  const n = 2;
  const less = 1 < n;
  console.log(n + 1, <em>{n}</em>.toString(), less);
  console.log(wrap(<b>{1}</b>));
}
// case: jsx_response
// expect: text/html; charset=utf-8
// expect: <h1>Hi</h1>
// Response.html sends a page's markup as HTML.
async function main() {
  const res = Response.html(<h1>Hi</h1>);
  console.log(res.headers.get("content-type"));
  const body = await res.text();
  console.log(body);
}
// case: jsx_closing_tag
// error: expected '</p>' to close '<p>', found '</div>'
function main() {
  const p = <p>text</div>;
}
// case: jsx_void_with_content
// error: '<br>' has no content, so it is written '<br />'
function main() {
  const p = <p>a<br>b</p>;
}
// case: jsx_spread_attributes
// expect: <button type="submit" class="primary" disabled id="b1">Go</button>
// expect: <button class="primary" type="button" id="b2">Go</button>
// A spread on an HTML element writes each field as an attribute. Of two attributes with one name
// the one written last wins, in the place the name was first written.
type ButtonAttrs = { class: string; disabled: boolean; type: string };
function main() {
  const attrs: ButtonAttrs = { class: "primary", disabled: true, type: "submit" };
  console.log(<button type="button" {...attrs} id="b1">Go</button>.toString());
  const id = "b2";
  console.log(<button {...attrs} type="button" disabled={false} id={id}>Go</button>.toString());
}
// case: jsx_spread_optional_and_instance
// expect: <a href="/home" tabindex="2">x</a>
// expect: <a href="/home" tabindex="2" title="Home &amp; away">x</a>
// expect: <div><img src="a.png" alt="it&#39;s"></div>
// An optional field left out writes nothing, and a class instance writes its public fields.
type LinkAttrs = { href: string; title?: string; tabindex: i64 };
class Picture {
  src: string;
  alt: string;
  private cached: boolean;
  constructor(src: string, alt: string) {
    this.src = src;
    this.alt = alt;
    this.cached = false;
  }
}
function main() {
  const plain: LinkAttrs = { href: "/home", tabindex: 2 };
  console.log(<a {...plain}>x</a>.toString());
  const titled: LinkAttrs = { href: "/home", title: "Home & away", tabindex: 2 };
  console.log(<a {...titled}>x</a>.toString());
  const picture = new Picture("a.png", "it's");
  console.log(<div><img {...picture} /></div>.toString());
}
// case: jsx_spread_unsupported_field
// error: the field 'onClick' of
// A field with no attribute form, such as a function, is an error naming it.
type Handlers = { id: string; onClick: () => void };
function main() {
  const attrs: Handlers = { id: "a", onClick: () => {} };
  const p = <p {...attrs}>text</p>;
}
// case: jsx_spread_not_a_place
// error: a spread on an HTML element reads a variable or a field; store this value in a 'const' first
type Attrs = { id: string };
function make(): Attrs {
  return { id: "a" };
}
function main() {
  const p = <p {...make()}>text</p>;
}
// case: jsx_boolean_child
// error: E0101
// A boolean has no markup: write the element it decides, or null.
function main() {
  const on = true;
  const p = <p>{on}</p>;
}
// case: jsx_component_result
// error: E0101
// A component gives an Html, so a function giving a string isn't one.
function Plain(): string {
  return "<b>raw</b>";
}
function main() {
  const p = <p><Plain /></p>;
}
// case: jsx_never_closed
// error: this element is never closed
function main() {
  const p = <p>text;
}
// case: jsx_more_forms
// expect: <p>a</p>
// expect: [<b>x</b>]
// expect: <span class="badge">new</span>
// A comment alone in braces holds nothing, an element stands inside a template, and a name
// holding a dot is a component too.
class Ui {
  static Badge(props: { text: string }): Html {
    return <span class="badge">{props.text}</span>;
  }
}
function main() {
  console.log(<p>{/* nothing */}a{}</p>.toString());
  const x = "x";
  console.log(`[${<b>{x}</b>.toString()}]`);
  console.log(<Ui.Badge text="new" />.toString());
}
// case: jsx_assertion_still_parses
// mode: parse
// `<T>x` is still TypeScript's assertion, whatever follows it.
const a = <T>x;
const b = <string>y + 1;
const c = <A<B>>z.w;
const d = <const>["a"];
function f() { return <T>x; }
// case: jsx_attribute_strings
// expect: <p title="say &quot;hi&quot;" alt="it&#39;s" data-a="a &amp; b" data-e="© &amp; &lt;x&gt; AB" data-b="C:\new\t" data-u="café ☕" data-n="" data-k="&amp;bogus; &amp;#x110000;" data-s="spaced">x</p>
// An attribute's string is read as JSX reads it: to the next same quote, a backslash kept as
// written and an entity decoded, then written double-quoted and escaped.
function main() {
  console.log(<p title='say "hi"' alt="it's" data-a="a & b" data-e="&copy; &amp; &lt;x&gt; &#65;&#x42;" data-b="C:\new\t" data-u="café ☕" data-n="" data-k="&bogus; &#x110000;" data-s = "spaced">x</p>.toString());
}
// case: jsx_attribute_strings_on_components
// expect: [say "hi" & it's] [C:\new] [©é😀 &bogus;] [] [café]
// expect: <i title="say &quot;hi&quot; &amp; it&#39;s">C:\new</i>
// A component's string prop is the attribute's text as JSX reads it.
type EchoProps = { a: string; b: string; c: string; d: string; e: string };
function Echo(props: EchoProps): Html {
  console.log(`[${props.a}] [${props.b}] [${props.c}] [${props.d}] [${props.e}]`);
  return <i title={props.a}>{props.b}</i>;
}
function main() {
  console.log(<Echo a='say "hi" &amp; it&#39;s' b="C:\new" c="&copy;&#233;&#x1F600; &bogus;" d="" e="café" />.toString());
}
// case: jsx_attribute_string_unterminated
// error: unterminated string literal
function main() {
  const p = <p title="abc>text</p>;
}
// case: jsx_attribute_after_comments
// expect: <p a="x" b="y" c="z" d="w">t</p>
// Comments may stand between an attribute's '=' and its value.
function main() {
  const w = "w";
  const p = <p a= /* block */ "x" b= // line
    "y" c=/* one */ /* two */'z' d= /* braces */ {w}>t</p>;
  console.log(p.toString());
}
// case: jsx_class_and_style
// expect: <div class="card active &lt;x&gt;" style="background-color:red;-ms-transform:none;--gap:4px;font-family:&quot;A&quot; &amp; B">x</div>
// expect: <p class="plain" style="color:blue">y</p>
// expect: <p>z</p>
// `class` takes an array of names, false and null left out, and `style` a record of
// declarations, camelCase names written as CSS names, both escaped; a string is taken as written.
function main() {
  const active = true;
  const hidden = false;
  const font = "\"A\" & B";
  const div = <div class={["card", active ? "active" : null, hidden ? "hidden" : false, "", "<x>"]} style={{ backgroundColor: "red", msTransform: "none", "--gap": "4px", color: "", fontFamily: font }}>x</div>;
  console.log(div.toString());
  const cls = "plain";
  const css = "color:blue";
  console.log(<p class={cls} style={css}>y</p>.toString());
  const none: (string | boolean | null)[] = [false, null];
  const empty: Record<string, string> = {};
  console.log(<p class={none} style={empty}>z</p>.toString());
}
// case: jsx_doctype
// expect: <!DOCTYPE html><html><body><h1>Hi</h1></body></html>
// Html.doctype puts the HTML doctype before a page's root element.
function main() {
  const page = Html.doctype(<html><body><h1>Hi</h1></body></html>);
  console.log(page.toString());
}
// case: jsx_html_helpers
// expect: <b>trusted</b>
// expect: a &lt; b &amp; &quot;c&quot;
// expect: <i>x</i><i>y</i>
// expect: <i>x</i> &amp; <i>y</i>
// expect: <i>x</i><br><i>y</i>
// expect: <p>1 &lt; 2</p>
// expect: []
// Html.raw takes markup as it is, Html.escape escapes text, and Html.join joins fragments without
// escaping them again, escaping only a string separator.
function main() {
  console.log(Html.raw("<b>trusted</b>").toString());
  console.log(Html.escape("a < b & \"c\"").toString());
  const parts = [<i>x</i>, <i>{"y"}</i>];
  console.log(Html.join(parts).toString());
  console.log(Html.join(parts, " & ").toString());
  console.log(Html.join(parts, Html.raw("<br>")).toString());
  const safe = Html.escape("1 < 2");
  console.log(<p>{safe}</p>.toString());
  const none: Html[] = [];
  console.log("[" + Html.join(none, ", ").toString() + "]");
}
// case: jsx_no_stylesheet
// expect: <p class="anything at all">x</p>
// expect: []
// With no stylesheet named under [jsx] in fish.toml, classes aren't checked and there is no sheet.
function main() {
  console.log(<p class="anything at all">x</p>.toString());
  console.log("[" + Html.stylesheet() + "]");
}
// case: jsx_dynamic_escaping_and_html
// expect: <p title="a&quot;b&#39;c">&lt;x&gt; &amp; &quot;y&quot; &#39;z&#39;</p>
// expect: <p><em>raw</em></p>
// Dynamic attributes escape double and single quotes, string-literal interpolations are escaped,
// and new Html(...) inserts trusted raw markup.
function main() {
  const attr = 'a"b\'c';
  console.log(<p title={attr}>{"<x> & \"y\" 'z'"}</p>.toString());
  const raw = new Html("<em>raw</em>");
  console.log(<p>{raw}</p>.toString());
}
// case: jsx_component_spread_and_shorthand
// expect: <div class="card on" data-extra="ok"><h2>News</h2><p>body</p></div>
// expect: <div class="card" data-extra=""><h2>Plain</h2></div>
// A component accepts spread props and shorthand boolean props (equivalent to prop={true}).
type CardProps = { title: string; active: boolean; extra?: string; children?: Html };
function Card(props: CardProps): Html {
  const cls = props.active ? "card on" : "card";
  return <div class={cls} data-extra={props.extra ?? ""}><h2>{props.title}</h2>{props.children}</div>;
}
function main() {
  const base = { title: "News", extra: "ok" };
  console.log(<Card {...base} active><p>body</p></Card>.toString());
  const plain = { title: "Plain", active: false };
  console.log(<Card {...plain} />.toString());
}
