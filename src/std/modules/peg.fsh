// std:peg: PEG grammars compiled while compiling into typed parsers. `@grammar(text)` on a class
// reads the grammar, gives each rule a type and a parsing function, and adds `static parse(text)`
// for the first rule.
//
// A text may nest up to 20,000 rules deep, or fewer where the rules are so large that the stack runs
// out sooner, and fails with a ParseError past that. A level of brackets opens a few rules. A list
// matched with `*` opens none for each element, where a rule that ends with itself opens one or two.

// A parse that failed: where, as an offset and a line and column counted from 1, and what the
// grammar would have taken there.
export class ParseError extends Error {
  offset: i64;
  line: i64;
  column: i64;
  expected: string[];
  constructor(
    message: string,
    offset: i64,
    line: i64,
    column: i64,
    expected: string[],
  ) {
    super(message);
    this.name = "ParseError";
    this.offset = offset;
    this.line = line;
    this.column = column;
    this.expected = expected;
  }
}

// How many rules may be open at once, so that a value parsed on a worker's stack can be dropped on
// the main thread's, an eighth the size. A grammar with large rules can run out of stack sooner,
// which `open` asks about too.
const PEG_MAX_DEPTH: i64 = 20000;

// A value taken out of a finished builder: `b.x!` copies all it holds, `pegTaken(b.x)!` moves it.
export function pegTaken<T>(v: T | null): T | null {
  return v;
}

// The text a generated parser reads, where it is, and the farthest place a match failed with
// what was expected there, which is what a failed parse reports.
export class PegInput {
  text: string;
  pos: i64 = 0;
  far: i64 = 0;
  expected: string[] = [];
  silent: i64 = 0;
  depth: i64 = 0;
  tooDeep: ParseError | null = null;

  constructor(text: string) {
    this.text = text;
  }

  // Opens a rule, or fails when too many are open. That ends the whole parse: with no text left,
  // whatever another alternative tries fails too.
  open(this: Mut<this>): boolean {
    if (this.depth < PEG_MAX_DEPTH && !__stackShort()) {
      this.depth++;
      return true;
    }
    if (this.tooDeep === null) {
      this.tooDeep = this.errorAt(
        this.pos,
        "the text nests too deep, with " +
          String(this.depth) +
          " rules open (for a list, use '*' instead of recursion)",
        [],
      );
      this.text = "";
    }
    return false;
  }

  expect(this: Mut<this>, what: string) {
    if (this.silent > 0 || this.pos < this.far) return;
    if (this.pos > this.far) {
      this.far = this.pos;
      this.expected = [];
    }
    for (const e of this.expected) if (e === what) return;
    this.expected.push(what);
  }

  lit(this: Mut<this>, s: string, shown: string): boolean {
    if (this.text.startsWith(s, this.pos)) {
      this.pos += s.length as i64;
      return true;
    }
    this.expect(shown);
    return false;
  }

  // A character in `ranges`, pairs of first and last code point, or not in them when negated.
  cls(
    this: Mut<this>,
    ranges: string,
    negated: boolean,
    shown: string,
  ): boolean {
    if (this.pos < (this.text.length as i64)) {
      const c = this.text.codePointAt(this.pos as usize) ?? 0;
      let inside = false;
      let i: i64 = 0;
      while (i + 1 < (ranges.length as i64)) {
        const lo = ranges.codePointAt(i as usize) ?? 0;
        const loWidth: i64 = lo > 0xffff ? 2 : 1;
        const hi = ranges.codePointAt((i + loWidth) as usize) ?? 0;
        const hiWidth: i64 = hi > 0xffff ? 2 : 1;
        if (c >= lo && c <= hi) inside = true;
        i += loWidth + hiWidth;
      }
      if (inside !== negated) {
        this.pos += c > 0xffff ? 2 : 1;
        return true;
      }
    }
    this.expect(shown);
    return false;
  }

  any(this: Mut<this>): boolean {
    if (this.pos < (this.text.length as i64)) {
      const c = this.text.codePointAt(this.pos as usize) ?? 0;
      this.pos += c > 0xffff ? 2 : 1;
      return true;
    }
    this.expect("any character");
    return false;
  }

  error(this: Ref<this>): ParseError {
    let listed = "";
    for (let i: usize = 0; i < this.expected.length; i++) {
      if (i > 0) listed += i + 1 === this.expected.length ? " or " : ", ";
      listed += this.expected[i];
    }
    const found =
      this.far < (this.text.length as i64)
        ? "'" + this.text.slice(this.far, this.far + 1) + "'"
        : "end of input";
    return this.errorAt(
      this.far,
      "expected " + listed + " but found " + found,
      this.expected.clone(),
    );
  }

  errorAt(
    this: Ref<this>,
    offset: i64,
    problem: string,
    expected: string[],
  ): ParseError {
    let line: i64 = 1;
    let column: i64 = 1;
    for (let i: i64 = 0; i < offset; i++) {
      if (this.text.charCodeAt(i as usize) === 10) {
        line++;
        column = 1;
      } else column++;
    }
    return new ParseError(
      problem + " at line " + String(line) + ", column " + String(column),
      offset,
      line,
      column,
      expected,
    );
  }
}

// One expression of a grammar. `kind` is lit, class, any, ref, seq, choice, star, plus, opt, and,
// not or text; `text` a literal's value or a class's ranges, `shown` how a failure names it.
type PegExpr = {
  kind: string;
  text: string;
  shown: string;
  negated: boolean;
  label: string;
  items: PegExpr[];
  at: i64;
};
type PegRule = { name: string; body: PegExpr };
// What a label holds: one rule's value, an optional one, a list of them, or matched text.
type PegField = { name: string; kind: string; rule: string };

function pegNode(kind: string, at: i64): PegExpr {
  return {
    kind: kind,
    text: "",
    shown: "",
    negated: false,
    label: "",
    items: [],
    at: at,
  };
}

class PegReader {
  src: string;
  pos: i64 = 0;
  constructor(src: string) {
    this.src = src;
  }

  fail(this: Ref<this>, message: string): boolean {
    let line: i64 = 1;
    for (let i: i64 = 0; i < this.pos; i++)
      if (this.src.charCodeAt(i as usize) === 10) line++;
    assert(false, "in the grammar at line " + String(line) + ": " + message);
    return false;
  }

  more(this: Ref<this>): boolean {
    return this.pos < (this.src.length as i64);
  }

  peek(this: Ref<this>): string {
    return this.src.slice(this.pos, this.pos + 1);
  }

  space(this: Mut<this>) {
    while (this.more()) {
      const c = this.peek();
      if (c === " " || c === "\t" || c === "\n" || c === "\r") this.pos++;
      else if (this.src.startsWith("//", this.pos)) {
        while (this.more() && this.peek() !== "\n") this.pos++;
      } else return;
    }
  }

  name(this: Mut<this>): string {
    const from = this.pos;
    while (this.more()) {
      const c = this.src.charCodeAt(this.pos as usize);
      const letter = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95;
      const digit = c >= 48 && c <= 57;
      if (letter || (digit && this.pos > from)) this.pos++;
      else break;
    }
    return this.src.slice(from, this.pos);
  }

  // Whether a name followed by `=` starts here: the next rule, which ends this one's sequence.
  ruleStart(this: Mut<this>): boolean {
    const at = this.pos;
    const n = this.name();
    this.space();
    const starts = n.length > 0 && this.peek() === "=";
    this.pos = at;
    return starts;
  }

  // One character of a literal or class, with its escapes.
  char(this: Mut<this>): string {
    const c = this.peek();
    this.pos++;
    if (c !== "\\") return c;
    const e = this.peek();
    this.pos++;
    if (e === "n") return "\n";
    if (e === "t") return "\t";
    if (e === "r") return "\r";
    if (e === "0") return "\0";
    if (e === "u") {
      const hex = this.src.slice(this.pos, this.pos + 4);
      this.pos += 4;
      return String.fromCharCode((parseInt(hex, 16) ?? 0) as u16);
    }
    return e;
  }

  grammar(this: Mut<this>): PegRule[] {
    let rules: PegRule[] = [];
    this.space();
    while (this.more()) {
      const name = this.name();
      if (name.length === 0) {
        this.fail("expected a rule's name, as in 'Sum = ...'");
        return rules;
      }
      this.space();
      if (this.peek() !== "=") {
        this.fail("expected '=' after the rule name '" + name + "'");
        return rules;
      }
      this.pos++;
      this.space();
      for (const r of rules)
        if (r.name === name)
          this.fail("the rule '" + name + "' is defined twice");
      rules.push({ name: name, body: this.choice(true) });
      this.space();
    }
    if (rules.length === 0) this.fail("a grammar needs at least one rule");
    return rules;
  }

  choice(this: Mut<this>, top: boolean): PegExpr {
    let alts: PegExpr[] = [this.sequence(top)];
    this.space();
    while (this.peek() === "/") {
      this.pos++;
      this.space();
      alts.push(this.sequence(top));
      this.space();
    }
    if (alts.length === 1 && !top) return alts[0].clone();
    let c = pegNode("choice", this.pos);
    c.items = alts;
    return c;
  }

  sequence(this: Mut<this>, top: boolean): PegExpr {
    let s = pegNode("seq", this.pos);
    while (true) {
      this.space();
      if (!this.more()) break;
      const c = this.peek();
      if (c === "/" || c === ")" || this.ruleStart()) break;
      s.items.push(this.labelled(top));
    }
    if (s.items.length === 0)
      this.fail('expected an expression; write "" to match nothing');
    if (s.items.length === 1 && !top) return s.items[0].clone();
    return s;
  }

  labelled(this: Mut<this>, top: boolean): PegExpr {
    const at = this.pos;
    const n = this.name();
    if (n.length > 0 && this.peek() === ":") {
      this.pos++;
      if (!top)
        this.fail(
          "the label '" +
            n +
            "' is inside parentheses; a label names a part of a rule's alternative at its top level",
        );
      if (n === "start" || n === "end")
        this.fail(
          "'" +
            n +
            "' can't be a label: every rule's value has its own '" +
            n +
            "' offset",
        );
      this.space();
      let e = this.prefixed();
      if (e.kind === "and" || e.kind === "not")
        this.fail(
          "the label '" + n + "' is on a predicate, which matches no text",
        );
      e.label = n;
      return e;
    }
    this.pos = at;
    return this.prefixed();
  }

  prefixed(this: Mut<this>): PegExpr {
    const c = this.peek();
    const kind =
      c === "&" ? "and" : c === "!" ? "not" : c === "$" ? "text" : "";
    if (kind === "") return this.suffixed();
    this.pos++;
    this.space();
    let e = pegNode(kind, this.pos);
    e.items.push(this.suffixed());
    return e;
  }

  suffixed(this: Mut<this>): PegExpr {
    const e = this.primary();
    const c = this.peek();
    const kind =
      c === "*" ? "star" : c === "+" ? "plus" : c === "?" ? "opt" : "";
    if (kind === "") return e;
    this.pos++;
    let s = pegNode(kind, e.at);
    s.items.push(e);
    return s;
  }

  primary(this: Mut<this>): PegExpr {
    const at = this.pos;
    const c = this.peek();
    if (c === "(") {
      this.pos++;
      this.space();
      const inner = this.choice(false);
      this.space();
      if (this.peek() !== ")") this.fail("expected ')'");
      this.pos++;
      return inner;
    }
    if (c === '"' || c === "'") {
      this.pos++;
      let text = "";
      while (this.more() && this.peek() !== c) text += this.char();
      if (!this.more()) {
        this.pos = at;
        this.fail("a literal isn't closed");
      }
      this.pos++;
      let e = pegNode("lit", at);
      e.text = text;
      e.shown = '"' + text + '"';
      return e;
    }
    if (c === "[") {
      this.pos++;
      let e = pegNode("class", at);
      if (this.peek() === "^") {
        e.negated = true;
        this.pos++;
      }
      while (this.more() && this.peek() !== "]") {
        const lo = this.char();
        let hi = lo;
        if (
          this.peek() === "-" &&
          this.src.slice(this.pos + 1, this.pos + 2) !== "]"
        ) {
          this.pos++;
          hi = this.char();
        }
        e.text += lo + hi;
      }
      if (!this.more()) {
        this.pos = at;
        this.fail("a character class isn't closed");
      }
      this.pos++;
      e.shown = this.src.slice(at, this.pos);
      return e;
    }
    if (c === ".") {
      this.pos++;
      return pegNode("any", at);
    }
    const n = this.name();
    if (n.length === 0) {
      this.fail("unexpected '" + c + "'");
      return pegNode("any", at);
    }
    let e = pegNode("ref", at);
    e.text = n;
    return e;
  }
}

function pegText(s: string): string {
  return s;
}

function pegFind(rules: Ref<PegRule[]>, name: string): boolean {
  for (const r of rules) if (r.name === name) return true;
  return false;
}

function pegHas(xs: Ref<string[]>, x: string): boolean {
  for (const y of xs) if (y === x) return true;
  return false;
}

function pegCheckRefs(rules: Ref<PegRule[]>, e: Ref<PegExpr>): void {
  if (e.kind === "ref")
    assert(
      pegFind(rules, e.text),
      "the grammar uses the rule '" + e.text + "', which it doesn't define",
    );
  for (const i of e.items) pegCheckRefs(rules, i);
}

// Whether e can match without consuming text, given which rules can.
function pegNullable(e: Ref<PegExpr>, nullable: Ref<string[]>): boolean {
  const k = e.kind;
  if (k === "lit") return e.text.length === 0;
  if (k === "class" || k === "any") return false;
  if (k === "ref") return pegHas(nullable, e.text);
  if (k === "star" || k === "opt" || k === "and" || k === "not") return true;
  if (k === "choice") {
    for (const i of e.items) if (pegNullable(i, nullable)) return true;
    return false;
  }
  if (k === "seq") {
    for (const i of e.items) if (!pegNullable(i, nullable)) return false;
    return true;
  }
  return pegNullable(e.items[0], nullable);
}

// The rules e may call before consuming any text.
function pegLeft(
  e: Ref<PegExpr>,
  nullable: Ref<string[]>,
  out: Mut<string[]>,
): void {
  const k = e.kind;
  if (k === "ref") {
    if (!pegHas(out, e.text)) out.push(e.text);
    return;
  }
  if (k === "seq") {
    for (const i of e.items) {
      pegLeft(i, nullable, out);
      if (!pegNullable(i, nullable)) return;
    }
    return;
  }
  for (const i of e.items) pegLeft(i, nullable, out);
}

function pegLeftRecursion(rules: Ref<PegRule[]>) {
  let nullable: string[] = [];
  let changed = true;
  while (changed) {
    changed = false;
    for (const r of rules) {
      if (!pegHas(nullable, r.name) && pegNullable(r.body, nullable)) {
        nullable.push(r.name);
        changed = true;
      }
    }
  }
  for (const r of rules) {
    // Every rule reachable from r without consuming text; reaching r again is left recursion.
    let reached: string[] = [];
    pegLeft(r.body, nullable, reached);
    let i: usize = 0;
    while (i < reached.length) {
      const name = pegText(reached[i]);
      assert(
        name !== r.name,
        "the rule '" +
          r.name +
          "' is left-recursive: it can reach itself without consuming text, which a PEG parser never finishes; write it with repetition, as 'Sum = Num (\"+\" Num)*'",
      );
      for (const s of rules)
        if (s.name === name) pegLeft(s.body, nullable, reached);
      i++;
    }
  }
}

// What a labelled part holds.
function pegFieldOf(e: Ref<PegExpr>): PegField {
  const k = e.kind;
  if (k === "ref")
    return { name: pegText(e.label), kind: "one", rule: pegText(e.text) };
  if ((k === "star" || k === "plus") && e.items[0].kind === "ref")
    return {
      name: pegText(e.label),
      kind: "list",
      rule: pegText(e.items[0].text),
    };
  if (k === "opt" && e.items[0].kind === "ref")
    return {
      name: pegText(e.label),
      kind: "opt",
      rule: pegText(e.items[0].text),
    };
  return { name: pegText(e.label), kind: "text", rule: "" };
}

// The alternatives of a rule, each a sequence.
function pegAlternatives(body: Ref<PegExpr>): PegExpr[] {
  if (body.kind === "choice") return body.items.clone();
  return [body.clone()];
}

function pegLabels(alt: Ref<PegExpr>): PegField[] {
  let out: PegField[] = [];
  const parts: PegExpr[] =
    alt.kind === "seq" ? alt.items.clone() : [alt.clone()];
  for (const p of parts) {
    if (p.label.length === 0) continue;
    for (const f of out)
      assert(
        f.name !== p.label,
        "the label '" + p.label + "' is used twice in one alternative",
      );
    out.push(pegFieldOf(p));
  }
  return out;
}

// A rule's fields across its alternatives: a part in every alternative is required, one in only
// some is null when another matched.
function pegFields(rule: Ref<PegRule>): PegField[] {
  const alts = pegAlternatives(rule.body);
  let fields: PegField[] = [];
  let counts: i64[] = [];
  for (const a of alts) {
    for (const f of pegLabels(a)) {
      let found = false;
      for (let i: usize = 0; i < fields.length; i++) {
        if (fields[i].name !== f.name) continue;
        found = true;
        counts[i] = counts[i] + 1;
        const same =
          fields[i].rule === f.rule &&
          (fields[i].kind === f.kind ||
            (fields[i].kind !== "list" &&
              f.kind !== "list" &&
              fields[i].kind !== "text" &&
              f.kind !== "text"));
        assert(
          same,
          "the label '" +
            f.name +
            "' in the rule '" +
            rule.name +
            "' holds different things in different alternatives",
        );
        if (f.kind === "opt") fields[i].kind = "opt";
      }
      if (!found) {
        fields.push(f.clone());
        counts.push(1);
      }
    }
  }
  for (let i: usize = 0; i < fields.length; i++) {
    if (counts[i] < (alts.length as i64) && fields[i].kind === "one")
      fields[i].kind = "opt";
    if (counts[i] < (alts.length as i64) && fields[i].kind === "text")
      fields[i].kind = "optText";
  }
  return fields;
}

function pegRef(name: string): AstType {
  return { kind: "ref", name: name, args: [], start: 0, end: 0 };
}

function pegOrNull(t: AstType): AstType {
  return { kind: "union", types: [t, pegRef("null")], start: 0, end: 0 };
}

// The type a field has in the rule's value, or while its parts are matched when `building`.
function pegFieldType(f: Ref<PegField>, building: boolean): AstType {
  if (f.kind === "list")
    return { kind: "array", element: pegRef(f.rule), start: 0, end: 0 };
  if (f.kind === "text")
    return building ? pegOrNull(pegRef("string")) : pegRef("string");
  if (f.kind === "optText") return pegOrNull(pegRef("string"));
  if (f.kind === "one")
    return building ? pegOrNull(pegRef(f.rule)) : pegRef(f.rule);
  return pegOrNull(pegRef(f.rule));
}

function pegObjectType(fields: Ref<PegField[]>, building: boolean): AstType {
  let members: AstTypeMember[] = [];
  for (const f of fields)
    members.push({
      kind: "property",
      name: pegText(f.name),
      optional: false,
      readonly: false,
      type: pegFieldType(f, building),
      start: 0,
      end: 0,
    });
  if (!building) {
    members.push({
      kind: "property",
      name: "start",
      optional: false,
      readonly: false,
      type: pegRef("i64"),
      start: 0,
      end: 0,
    });
    members.push({
      kind: "property",
      name: "end",
      optional: false,
      readonly: false,
      type: pegRef("i64"),
      start: 0,
      end: 0,
    });
  }
  return { kind: "object", members: members, start: 0, end: 0 };
}

function pegAlias(name: string, t: AstType): AstStmt {
  return {
    kind: "typeAlias",
    name: name,
    typeParams: [],
    type: t,
    start: 0,
    end: 0,
  };
}

function pegString(s: string): AstExpr {
  return { kind: "string", value: s, start: 0, end: 0 };
}

// Generated declarations, and the names they are made under.
class PegOut {
  prefix: string;
  made: Ast[] = [];
  count: i64 = 0;
  constructor(prefix: string) {
    this.prefix = prefix;
  }

  fresh(this: Mut<this>): string {
    this.count++;
    return this.prefix + "_" + String(this.count);
  }

  ruleFn(this: Ref<this>, name: string): AstExpr {
    return ident(this.prefix + "_" + name);
  }

  // A boolean expression matching e at p, leaving p where it was when it fails.
  match(this: Mut<this>, e: Ref<PegExpr>): AstExpr {
    const p = ident("p");
    const k = e.kind;
    if (k === "lit")
      return quote`${p}.lit(${pegString(pegText(e.text))}, ${pegString(pegText(e.shown))})`;
    if (k === "class")
      return quote`${p}.cls(${pegString(pegText(e.text))}, ${e.negated ? quote`true` : quote`false`}, ${pegString(pegText(e.shown))})`;
    if (k === "any") return quote`${p}.any()`;
    if (k === "ref")
      return quote`${this.ruleFn(pegText(e.text))}(${p}) !== null`;
    if (k === "text") return this.match(e.items[0]);
    if (k === "opt") return quote`(${this.match(e.items[0])} || true)`;
    if (k === "choice") {
      let out = this.match(e.items[0]);
      for (let i: usize = 1; i < e.items.length; i++)
        out = quote`(${out} || ${this.match(e.items[i])})`;
      return out;
    }
    const f = ident(this.fresh());
    if (k === "seq") {
      let chain = quote`true`;
      if (e.items.length > 0) chain = this.match(e.items[0]);
      for (let i: usize = 1; i < e.items.length; i++)
        chain = quote`${chain} && ${this.match(e.items[i])}`;
      this.made
        .push(quote`function ${f.clone()}(${p.clone()}: Mut<PegInput>): boolean {
        const s = ${p.clone()}.pos;
        if (${chain}) return true;
        ${p.clone()}.pos = s;
        return false;
      }`);
    } else if (k === "star" || k === "plus") {
      const inner = this.match(e.items[0]);
      const first =
        k === "plus" ? quote`${p.clone()}.pos !== ${ident("s")}` : quote`true`;
      this.made
        .push(quote`function ${f.clone()}(${p.clone()}: Mut<PegInput>): boolean {
        const ${ident("s")} = ${p.clone()}.pos;
        while (true) {
          const q = ${p.clone()}.pos;
          if (!(${inner}) || ${p.clone()}.pos === q) break;
        }
        return ${first};
      }`);
    } else {
      const inner = this.match(e.items[0]);
      const result = k === "and" ? ident("r") : quote`!${ident("r")}`;
      this.made
        .push(quote`function ${f.clone()}(${p.clone()}: Mut<PegInput>): boolean {
        const s = ${p.clone()}.pos;
        ${p.clone()}.silent++;
        const ${ident("r")} = ${inner};
        ${p.clone()}.silent--;
        ${p.clone()}.pos = s;
        return ${result};
      }`);
    }
    return quote`${f}(${p})`;
  }

  // A labelled part's match, which stores what it matched in the builder b.
  part(this: Mut<this>, e: Ref<PegExpr>, building: AstType): AstExpr {
    const p = ident("p");
    const b = ident("b");
    const field = pegFieldOf(e);
    const name = ident(pegText(field.name));
    const f = ident(this.fresh());
    if (field.kind === "one" || field.kind === "opt") {
      const rule = this.ruleFn(pegText(field.rule));
      if (e.kind === "ref") {
        this.made
          .push(quote`function ${f.clone()}(${p.clone()}: Mut<PegInput>, ${b.clone()}: Mut<${building}>): boolean {
          const v = ${rule}(${p.clone()});
          if (v === null) return false;
          ${b.clone()}.${name} = v;
          return true;
        }`);
      } else {
        this.made
          .push(quote`function ${f.clone()}(${p.clone()}: Mut<PegInput>, ${b.clone()}: Mut<${building}>): boolean {
          ${b.clone()}.${name} = ${rule}(${p.clone()});
          return true;
        }`);
      }
    } else if (field.kind === "list") {
      const rule = this.ruleFn(pegText(field.rule));
      const done =
        e.kind === "plus"
          ? quote`${b.clone()}.${name.clone()}.length > 0`
          : quote`true`;
      this.made
        .push(quote`function ${f.clone()}(${p.clone()}: Mut<PegInput>, ${b.clone()}: Mut<${building}>): boolean {
        while (true) {
          const q = ${p.clone()}.pos;
          const v = ${rule}(${p.clone()});
          if (v === null) break;
          ${b.clone()}.${name}.push(v);
          if (${p.clone()}.pos === q) break;
        }
        return ${done};
      }`);
    } else {
      const inner = this.match(e);
      this.made
        .push(quote`function ${f.clone()}(${p.clone()}: Mut<PegInput>, ${b.clone()}: Mut<${building}>): boolean {
        const q = ${p.clone()}.pos;
        if (!(${inner})) return false;
        ${b.clone()}.${name} = ${p.clone()}.text.slice(q, ${p.clone()}.pos);
        return true;
      }`);
    }
    return quote`${f}(${p}, ${b})`;
  }

  rule(this: Mut<this>, r: Ref<PegRule>) {
    const p = ident("p");
    const fields = pegFields(r);
    const type = pegRef(pegText(r.name));
    const fn = this.ruleFn(pegText(r.name));
    if (fields.length === 0) {
      this.made.push(pegAlias(pegText(r.name), pegRef("string")));
      const m = this.match(r.body);
      this.made
        .push(quote`function ${fn}(${p.clone()}: Mut<PegInput>): ${pegOrNull(type)} {
        if (!${p.clone()}.open()) return null;
        const s = ${p.clone()}.pos;
        const matched = ${m};
        ${p.clone()}.depth--;
        if (matched) return ${p.clone()}.text.slice(s, ${p.clone()}.pos);
        return null;
      }`);
      return;
    }
    this.made.push(pegAlias(pegText(r.name), pegObjectType(fields, false)));
    const building = pegObjectType(fields, true);
    const b = ident("b");
    // The builder's starting value, and the rule's value made from a finished one.
    let init: AstObjectProp[] = [];
    let finished: AstObjectProp[] = [];
    for (const f of fields) {
      const name = ident(pegText(f.name));
      init.push({
        kind: "property",
        key: pegText(f.name),
        value: f.kind === "list" ? quote`[]` : quote`null`,
        start: 0,
        end: 0,
      });
      const read =
        f.kind === "one" || f.kind === "text"
          ? quote`pegTaken(${b.clone()}.${name})!`
          : quote`${b.clone()}.${name}`;
      finished.push({
        kind: "property",
        key: pegText(f.name),
        value: read,
        start: 0,
        end: 0,
      });
    }
    finished.push({
      kind: "property",
      key: "start",
      value: ident("s"),
      start: 0,
      end: 0,
    });
    finished.push({
      kind: "property",
      key: "end",
      value: ident("e"),
      start: 0,
      end: 0,
    });
    const finish = ident(this.fresh());
    const finishedValue: AstExpr = {
      kind: "object",
      props: finished,
      start: 0,
      end: 0,
    };
    this.made
      .push(quote`function ${finish.clone()}(${b.clone()}: ${building.clone()}, ${ident("s")}: i64, ${ident("e")}: i64): ${type.clone()} {
      return ${finishedValue};
    }`);
    let choice: AstExpr = quote`null`;
    const alts = pegAlternatives(r.body);
    let i = alts.length;
    while (i > 0) {
      i--;
      const alt = alts[i].clone();
      const parts: PegExpr[] =
        alt.kind === "seq" ? alt.items.clone() : [alt.clone()];
      let chain = quote`true`;
      for (let j: usize = 0; j < parts.length; j++) {
        const m =
          parts[j].label.length > 0
            ? this.part(parts[j], building.clone())
            : this.match(parts[j]);
        chain = j === 0 ? m : quote`${chain} && ${m}`;
      }
      const altFn = ident(this.fresh());
      const initValue: AstExpr = {
        kind: "object",
        props: init.clone(),
        start: 0,
        end: 0,
      };
      this.made
        .push(quote`function ${altFn.clone()}(${p.clone()}: Mut<PegInput>): ${pegOrNull(type.clone())} {
        const s = ${p.clone()}.pos;
        let ${b.clone()}: ${building.clone()} = ${initValue};
        if (${chain}) return ${finish.clone()}(${b.clone()}, s, ${p.clone()}.pos);
        ${p.clone()}.pos = s;
        return null;
      }`);
      choice = quote`${altFn}(${p.clone()}) ?? ${choice}`;
    }
    this.made
      .push(quote`function ${fn}(${p.clone()}: Mut<PegInput>): ${pegOrNull(type)} {
      if (!${p.clone()}.open()) return null;
      const value = ${choice};
      ${p.clone()}.depth--;
      return value;
    }`);
  }
}

// @grammar(text) on a class: the grammar's rules become types, each a rule's value, and the class
// gets `static parse(text)`, which parses the whole text with the first rule or throws a
// ParseError. A rule with labelled parts (`name:Part`) gives an object of them plus its `start`
// and `end` offsets; a rule without gives the text it matched. On an exported class, the types
// are exported too.
export macro function grammar(input: AstStmt, text: string): Ast[] {
  let c = input;
  assert(
    c.kind === "class",
    "'@grammar' applies to a class, which gets the grammar's 'parse'",
  );
  if (c.kind !== "class") return [c];
  const className = c.name;
  assert(className !== null, "'@grammar' needs a named class");
  if (className === null) return [c];
  let reader = new PegReader(text);
  const rules = reader.grammar();
  for (const r of rules)
    assert(
      r.name !== className,
      "the rule '" +
        r.name +
        "' has the class's name; a rule's name is its type's",
    );
  for (const r of rules) pegCheckRefs(rules, r.body);
  pegLeftRecursion(rules);
  let out = new PegOut("__peg" + className);
  for (const r of rules) out.rule(r);
  const first = pegText(rules[0].name);
  const start = out.ruleFn(pegText(first));
  const parse = quote`class X {
    static parse(source: string): ${pegRef(first)} throws ParseError {
      let p = new PegInput(source);
      const r = ${start}(p);
      if (p.tooDeep !== null) throw p.tooDeep!;
      if (r !== null && p.pos === p.text.length as i64) return r;
      if (r !== null) p.expect("end of input");
      throw p.error();
    }
  }`;
  if (parse.kind === "class") c.members.push(parse.members[0].clone());
  let made: Ast[] = [c];
  for (const d of out.made) made.push(d.clone());
  return made;
}
