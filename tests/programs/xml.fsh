// case: xml_parse_events
// A document's events: the declaration, a BOM and whitespace outside the root give none, entities
// and character references are decoded, CRLF reads as LF, a self-closing tag opens and closes,
// and attribute values have their whitespace normalized.
// expect: comment:" head " <feed xmlns:a="urn:x" id="1 & 2"> text:"\n  " <a:title lang="en"> text:"Tom <&> \"Jerry\" é😀" </a:title> text:"\n  " <br/> </br> ?pi "data here" cdata:"<raw> & ]" <empty x="a b"> </empty> text:"\n" </feed>
// expect: 1 & 2 null
import { parseXml, type XmlEvent } from "std:xml";
function show(events: Ref<XmlEvent[]>): string {
  return events.map((e) => {
    if (e.kind === "open") return `<${e.name}${e.attributes.map((a) => ` ${a.name}=${JSON.stringify(a.value)}`).join("")}${e.selfClosing ? "/" : ""}>`;
    if (e.kind === "close") return `</${e.name}>`;
    if (e.kind === "pi") return `?${e.name} ${JSON.stringify(e.text)}`;
    return `${e.kind}:${JSON.stringify(e.text)}`;
  }).join(" ");
}
function main() {
  const doc = "﻿<?xml version=\"1.0\"?>\r\n<!-- head -->\n<feed xmlns:a=\"urn:x\" id='1 &amp; 2'>\r\n  <a:title lang=\"en\">Tom &lt;&amp;&gt; &quot;Jerry&quot; &#233;&#x1F600;</a:title>\n  <br/><?pi data here?><![CDATA[<raw> & ]]]><empty x = \"a\tb\" ></empty>\n</feed>\n";
  try {
    const events = parseXml(doc);
    console.log(show(events));
    console.log(events[1]!.attribute("id"), events[1]!.attribute("nope"));
  } catch (e) {
    console.log("error", e.message);
  }
}

// case: xml_streaming
// The same document fed one character at a time, and in uneven pieces, gives the same events.
// expect: 8 true true
import { XmlError, XmlParser, type XmlEvent } from "std:xml";
function kinds(events: Ref<XmlEvent[]>): string {
  return events.map((e) => `${e.kind}:${e.name}:${e.text}`).join("|");
}
function fed(doc: string, size: i64): string throws XmlError {
  let p = new XmlParser();
  let all: XmlEvent[] = [];
  for (let i: i64 = 0; i < (doc.length as i64); i += size) for (const e of p.feed(doc.slice(i, i + size))) all.push(e.clone());
  for (const e of p.end()) all.push(e.clone());
  return kinds(all);
}
function main() {
  const doc = "<r a=\"x>y\"><!-- c --><![CDATA[d]]><?p q?>t &amp; u<e/></r>";
  try {
    let p = new XmlParser();
    const whole = p.feed(doc).concat(p.end());
    console.log(whole.length, fed(doc, 1) === kinds(whole), fed(doc, 7) === kinds(whole));
  } catch (e) {
    console.log("error", e.message);
  }
}

// case: xml_dtd_refused
// A DTD is refused by default; allowed, it passes through as written and its entities stay unknown.
// expect: 1:1: document type declarations are refused; pass { allowDtd: true } to read past one
// expect: 1:34: unknown entity &a; only &lt; &gt; &amp; &quot; and &apos; are defined
// expect: doctype <!DOCTYPE x [<!ENTITY a "]>">]>
import { parseXml, type XmlOptions } from "std:xml";
function report(text: string, options: XmlOptions) {
  try {
    const events = parseXml(text, options);
    console.log(events[0]!.kind, events[0]!.text);
  } catch (e) {
    console.log(e.message);
  }
}
function main() {
  report("<!DOCTYPE x [<!ENTITY a \"b\">]><x>&a;</x>", {});
  report("<!DOCTYPE x [<!ENTITY a \"b\">]><x>&a;</x>", { allowDtd: true });
  report("<!DOCTYPE x [<!ENTITY a \"]>\">]><x/>", { allowDtd: true });
}

// case: xml_errors
// Each well-formedness error names where it was found.
// expect: 1:7: </a> closes <b>
// expect: 1:8: <b> after the root element; a document has one root
// expect: 1:1: </a> closes no element
// expect: 1:1: text "hi" outside the root element
// expect: 1:1: <a>: attribute 'x' is given twice
// expect: 1:1: <a>: attribute 'x''s value is not quoted
// expect: 1:1: <a>: attribute 'x''s value holds "<"; write "&lt;"
// expect: 1:4: unknown entity &nbsp; only &lt; &gt; &amp; &quot; and &apos; are defined
// expect: 1:4: &#0; is not a character XML allows
// expect: 1:4: an "&" that starts no reference; write "&amp;"
// expect: 2:6: <b> is never closed
// expect: 1:4: a comment holds "--"
// expect: 1:4: a comment is never closed
// expect: 1:1: <a>: attributes are separated by whitespace
// expect: 1:1: "1a" is not an element name
// expect: 1:1: the document has no root element
// expect: 1:5: the XML declaration must come first, written <?xml ...?>
// expect: 1:4: "]]>" in text; write "]]&gt;"
import { parseXml } from "std:xml";
function bad(text: string) {
  try {
    parseXml(text);
    console.log("parsed");
  } catch (e) {
    console.log(e.message);
  }
}
function main() {
  bad("<a><b></a>");
  bad("<a></a><b/>");
  bad("</a>");
  bad("hi<a/>");
  bad("<a x=\"1\" x=\"2\"/>");
  bad("<a x=1/>");
  bad("<a x=\"<\"/>");
  bad("<a>&nbsp;</a>");
  bad("<a>&#0;</a>");
  bad("<a>AT&T</a>");
  bad("<a>\n  <b>");
  bad("<a><!-- x -- y --></a>");
  bad("<a><!-- x");
  bad("<a x=\"1\"y=\"2\"/>");
  bad("<1a/>");
  bad("");
  bad("<a/><?xml version=\"1.0\"?>");
  bad("<a>]]></a>");
}

// case: xml_builder
// The builder escapes text and attribute values, splits a CDATA section around "]]>", and what it
// writes reads back to the same text.
// expect: <?xml version="1.0" encoding="UTF-8"?>
// expect: <doc title="a &quot;q&quot; &amp; &apos;b&apos;&#10;&lt;c&gt;"><item>1 &lt; 2 &amp;&amp; 3 &gt; 2</item><br/><![CDATA[x ]]]]><![CDATA[> y]]><!-- ok -->tail&amp;</doc>
// expect: "a \"q\" & 'b'\n<c>" 1 < 2 && 3 > 2 x ]]> y tail&
// expect: &lt;a href=&quot;x&quot;&gt;&apos;&amp;&apos;&lt;/a&gt;
import { XmlBuilder, escapeXml, parseXml } from "std:xml";
function main() {
  let b = new XmlBuilder();
  try {
    b.declaration();
    b.open("doc", { title: "a \"q\" & 'b'\n<c>" });
    b.element("item", {}, "1 < 2 && 3 > 2");
    b.empty("br");
    b.cdata("x ]]> y");
    b.comment(" ok ");
    b.text("tail&");
    b.close();
    const out = b.build();
    console.log(out);
    const events = parseXml(out);
    console.log(JSON.stringify(events[0]!.attribute("title")), events[2]!.text, events[6]!.text + events[7]!.text, events[9]!.text);
  } catch (e) {
    console.log("error", e.message);
  }
  console.log(escapeXml("<a href=\"x\">'&'</a>"));
}

// case: xml_builder_errors
// Names are checked, comments can't hold "--", and an unbalanced document is refused.
// expect: "a b" is not an element name
// expect: "x\"=y" is not an attribute name
// expect: a comment can't hold "--" or end in "-"
// expect: <a> is never closed
// expect: close() with no element open
import { XmlBuilder } from "std:xml";
function main() {
  let c = new XmlBuilder();
  try { c.open("a b"); } catch (e) { console.log(e.message); }
  try { c.empty("a", { "x\"=y": "1" }); } catch (e) { console.log(e.message); }
  try { c.comment("a--b"); } catch (e) { console.log(e.message); }
  try { c.open("a"); c.build(); } catch (e) { console.log(e.message); }
  try { c.close(); c.close(); } catch (e) { console.log(e.message); }
}
