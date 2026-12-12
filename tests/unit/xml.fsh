// std:xml: text and attribute values the builder writes read back the same, whole and fed one
// character at a time.
import { spawnSync } from "std:child_process";
import { built, removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `import { XmlBuilder, XmlParser, parseXml, type XmlEvent } from "std:xml";
function values(events: Ref<XmlEvent[]>): string[] {
  let out: string[] = [];
  // A CDATA section holding "]]>" is written as two, so adjacent ones join.
  let inCdata = false;
  for (const e of events) {
    if (e.kind === "cdata" && inCdata) out[out.length - 1] = out[out.length - 1]! + e.text;
    else if (e.kind === "open" && e.name === "t") out.push(e.attribute("v") ?? "");
    else if (e.kind === "text" || e.kind === "cdata") out.push(e.text);
    inCdata = e.kind === "cdata";
  }
  return out;
}
function main() {
  const pieces = "PIECES".split("\\u0000");
  try {
    let b = new XmlBuilder();
    b.open("root");
    for (const p of pieces) {
      b.element("t", { v: p }, p);
      b.cdata(p);
    }
    b.close();
    const doc = b.build();
    const whole = values(parseXml(doc));
    let parser = new XmlParser();
    let fed: XmlEvent[] = [];
    for (let i: i64 = 0; i < (doc.length as i64); i++) for (const e of parser.feed(doc.charAt(i))) fed.push(e.clone());
    for (const e of parser.end()) fed.push(e.clone());
    console.log(JSON.stringify(whole));
    console.log(JSON.stringify(values(fed)));
  } catch (e) {
    console.log("error", e.message);
  }
}
`;

// Values holding every character XML treats specially, joined in pairs. CR is left out: XML reads
// a CR in text as LF, so it can't round trip as text.
function pieces(): string[] {
  const parts = [
    "",
    "a",
    "<",
    ">",
    "&",
    '"',
    "'",
    "]]>",
    "\n",
    "\t",
    " x ",
    "é😀",
    "&amp;",
  ];
  let out: string[] = [];
  for (const a of parts) for (const b of parts) out.push(a + b);
  return out;
}

test(
  "XmlBuilder's text, attributes and CDATA read back the same, whole and fed by character",
  () => {
    const dir = scratch("fish-xml-");
    const given = pieces();
    const out = built(
      dir,
      "main",
      PROGRAM.replace(
        "PIECES",
        JSON.stringify(given.join("\u0000")).slice(1, -1),
      ),
    );
    const run = spawnSync(out, []);
    same(text(run.stderr), "", "stderr");
    let want: string[] = [];
    for (const p of given) {
      want.push(p);
      if (p !== "") want.push(p);
      want.push(p);
    }
    const shown = JSON.stringify(want);
    same(text(run.stdout), shown + "\n" + shown + "\n", "stdout");
    removed(dir);
  },
  { timeout: 60_000 },
);
