// CommonMark 0.31.2, imported as std:markdown: markdownToHtml renders a document to HTML as the
// reference implementation, commonmark.js, does. Unless `html` is set, raw HTML in the input is
// read as text, so it is written escaped, and links to javascript:, vbscript:, file: and non-image
// data: URLs lose their destination: untrusted Markdown gives inert HTML by default.

export type MarkdownOptions = { html?: boolean };

export function markdownToHtml(text: string, options: MarkdownOptions = {}): string {
  let md = new Markdown(options.html === true);
  md.parse(text);
  return md.render();
}

type LinkRef = { dest: string; title: string };

type ListMarker = { ordered: boolean; bullet: string; start: i64; delimiter: string; padding: i64; markerOffset: i64 };

// A block or inline node, linked to its neighbours by index into the arena; 0 is none.
class MdNode {
  kind: string;
  parent: usize = 0;
  first: usize = 0;
  last: usize = 0;
  prev: usize = 0;
  next: usize = 0;
  open: boolean = true;
  startLine: i64 = 0;
  endLine: i64 = 0;
  content: string = "";
  literal: string = "";
  dest: string = "";
  title: string = "";
  info: string = "";
  level: i64 = 0;
  fenced: boolean = false;
  fenceChar: string = "";
  fenceLength: i64 = 0;
  fenceOffset: i64 = 0;
  htmlType: i64 = 0;
  ordered: boolean = false;
  bullet: string = "";
  start: i64 = 0;
  delimiter: string = "";
  padding: i64 = 0;
  markerOffset: i64 = 0;
  tight: boolean = true;

  constructor(kind: string) {
    this.kind = kind;
  }
}

// A run of `*` or `_` that may open or close emphasis, on the delimiter stack.
class Delim {
  ch: string;
  count: i64;
  orig: i64;
  node: usize;
  prev: usize;
  next: usize = 0;
  canOpen: boolean;
  canClose: boolean;

  constructor(ch: string, count: i64, node: usize, prev: usize, canOpen: boolean, canClose: boolean) {
    this.ch = ch;
    this.count = count;
    this.orig = count;
    this.node = node;
    this.prev = prev;
    this.canOpen = canOpen;
    this.canClose = canClose;
  }
}

// A `[` or `![` that may start a link or image, on the bracket stack.
class Bracket {
  node: usize;
  prev: usize;
  prevDelim: usize;
  index: i64;
  image: boolean;
  active: boolean = true;
  bracketAfter: boolean = false;

  constructor(node: usize, prev: usize, prevDelim: usize, index: i64, image: boolean) {
    this.node = node;
    this.prev = prev;
    this.prevDelim = prevDelim;
    this.index = index;
    this.image = image;
  }
}

const DOC: usize = 1;

class Markdown {
  html: boolean;
  nodes: MdNode[] = [];
  refs: Map<string, LinkRef> = new Map<string, LinkRef>();
  tip: usize = 1;
  oldtip: usize = 1;
  lastMatched: usize = 1;
  allClosed: boolean = true;
  line: string = "";
  lineNumber: i64 = 0;
  offset: i64 = 0;
  column: i64 = 0;
  nextNonspace: i64 = 0;
  nextNonspaceColumn: i64 = 0;
  indent: i64 = 0;
  indented: boolean = false;
  blank: boolean = false;
  partialTab: boolean = false;
  subject: string = "";
  pos: i64 = 0;
  delims: Delim[] = [];
  delimTop: usize = 0;
  brackets: Bracket[] = [];
  bracketTop: usize = 0;
  out: string = "";
  lastOut: string = "\n";
  disableTags: i64 = 0;

  constructor(html: boolean) {
    this.html = html;
    this.nodes.push(new MdNode("none"));
    this.nodes.push(new MdNode("document"));
  }

  parse(this: Mut<this>, text: string): void {
    let src = text.includes("\r") ? text.replaceAll("\r\n", "\n").replaceAll("\r", "\n") : text;
    if (src.includes("\u0000")) src = src.replaceAll("\u0000", "�");
    const lines = src.split("\n");
    let count = lines.length as i64;
    if (src.endsWith("\n")) count -= 1;
    for (let i: i64 = 0; i < count; i++) this.incorporate(lines[i as usize]!);
    while (this.tip !== 0) this.finalize(this.tip, count);
    const total = this.nodes.length;
    for (let i: usize = 2; i < total; i++) {
      const kind = this.nodes[i]!.kind;
      if ((kind === "paragraph" || kind === "heading") && this.nodes[i]!.parent !== 0) this.inlines(i);
    }
  }

  private kindOf(i: usize): string {
    return this.nodes[i]!.kind;
  }

  private node(this: Mut<this>, kind: string): usize {
    this.nodes.push(new MdNode(kind));
    return this.nodes.length - 1;
  }

  private append(this: Mut<this>, parent: usize, child: usize): void {
    this.nodes[child]!.parent = parent;
    const last = this.nodes[parent]!.last;
    if (last !== 0) {
      this.nodes[last]!.next = child;
      this.nodes[child]!.prev = last;
    } else {
      this.nodes[parent]!.first = child;
    }
    this.nodes[parent]!.last = child;
  }

  private unlink(this: Mut<this>, n: usize): void {
    const parent = this.nodes[n]!.parent;
    const prev = this.nodes[n]!.prev;
    const next = this.nodes[n]!.next;
    if (prev !== 0) this.nodes[prev]!.next = next;
    else if (parent !== 0) this.nodes[parent]!.first = next;
    if (next !== 0) this.nodes[next]!.prev = prev;
    else if (parent !== 0) this.nodes[parent]!.last = prev;
    this.nodes[n]!.parent = 0;
    this.nodes[n]!.prev = 0;
    this.nodes[n]!.next = 0;
  }

  private insertAfter(this: Mut<this>, n: usize, sib: usize): void {
    this.unlink(sib);
    const next = this.nodes[n]!.next;
    const parent = this.nodes[n]!.parent;
    this.nodes[sib]!.next = next;
    if (next !== 0) this.nodes[next]!.prev = sib;
    else if (parent !== 0) this.nodes[parent]!.last = sib;
    this.nodes[sib]!.prev = n;
    this.nodes[n]!.next = sib;
    this.nodes[sib]!.parent = parent;
  }

  // A line continues the open blocks it can, then starts new ones.
  private incorporate(this: Mut<this>, ln: string): void {
    let container = DOC;
    this.oldtip = this.tip;
    this.offset = 0;
    this.column = 0;
    this.blank = false;
    this.partialTab = false;
    this.lineNumber += 1;
    this.line = ln;
    while (true) {
      const last = this.nodes[container]!.last;
      if (last === 0 || !this.nodes[last]!.open) break;
      container = last;
      this.findNextNonspace();
      const r = this.continues(container);
      if (r === 2) return;
      if (r === 1) {
        container = this.nodes[container]!.parent;
        break;
      }
    }
    this.allClosed = container === this.oldtip;
    this.lastMatched = container;
    let matchedLeaf = this.kindOf(container) !== "paragraph" && acceptsLines(this.kindOf(container));
    while (!matchedLeaf) {
      this.findNextNonspace();
      if (!this.indented && !maybeSpecial(this.line.charAt(this.nextNonspace))) {
        this.advanceNextNonspace();
        break;
      }
      const r = this.blockStart(container);
      if (r === 0) {
        this.advanceNextNonspace();
        break;
      }
      container = this.tip;
      if (r === 2) matchedLeaf = true;
    }
    if (!this.allClosed && !this.blank && this.kindOf(this.tip) === "paragraph") {
      this.addLine();
      return;
    }
    this.closeUnmatched();
    const t = this.kindOf(container);
    if (acceptsLines(t)) {
      this.addLine();
      const ht = this.nodes[container]!.htmlType;
      if (t === "html_block" && ht >= 1 && ht <= 5 && htmlBlockCloses(ht, this.line.slice(this.offset))) this.finalize(container, this.lineNumber);
    } else if (this.offset < len(this.line) && !this.blank) {
      this.addChild("paragraph");
      this.advanceNextNonspace();
      this.addLine();
    }
  }

  private findNextNonspace(this: Mut<this>): void {
    let i = this.offset;
    let cols = this.column;
    let c = this.line.charAt(i);
    while (c === " " || c === "\t") {
      cols += c === " " ? 1 : 4 - (cols % 4);
      i += 1;
      c = this.line.charAt(i);
    }
    this.blank = c === "";
    this.nextNonspace = i;
    this.nextNonspaceColumn = cols;
    this.indent = cols - this.column;
    this.indented = this.indent >= 4;
  }

  private advanceNextNonspace(this: Mut<this>): void {
    this.offset = this.nextNonspace;
    this.column = this.nextNonspaceColumn;
    this.partialTab = false;
  }

  // Moves past `count` characters, or with `columns` past `count` columns, a tab counting to the
  // next multiple of 4 and possibly only partly consumed.
  private advanceOffset(this: Mut<this>, count: i64, columns: boolean): void {
    let left = count;
    while (left > 0) {
      const c = this.line.charAt(this.offset);
      if (c === "") break;
      if (c === "\t") {
        const toTab = 4 - (this.column % 4);
        if (columns) {
          this.partialTab = toTab > left;
          const step = toTab > left ? left : toTab;
          this.column += step;
          if (!this.partialTab) this.offset += 1;
          left -= step;
        } else {
          this.partialTab = false;
          this.column += toTab;
          this.offset += 1;
          left -= 1;
        }
      } else {
        this.partialTab = false;
        this.offset += 1;
        this.column += 1;
        left -= 1;
      }
    }
  }

  private addLine(this: Mut<this>): void {
    let text = "";
    if (this.partialTab) {
      this.offset += 1;
      text = " ".repeat((4 - (this.column % 4)) as usize);
    }
    this.nodes[this.tip]!.content += text + this.line.slice(this.offset) + "\n";
  }

  private addChild(this: Mut<this>, kind: string): usize {
    while (!canContain(this.kindOf(this.tip), kind)) this.finalize(this.tip, this.lineNumber - 1);
    const n = this.node(kind);
    this.nodes[n]!.startLine = this.lineNumber;
    this.append(this.tip, n);
    this.tip = n;
    return n;
  }

  private closeUnmatched(this: Mut<this>): void {
    if (this.allClosed) return;
    while (this.oldtip !== this.lastMatched) {
      const parent = this.nodes[this.oldtip]!.parent;
      this.finalize(this.oldtip, this.lineNumber - 1);
      this.oldtip = parent;
    }
    this.allClosed = true;
  }

  // 0 when the line continues block `c`, 1 when it doesn't, 2 when it ended it (a closing fence).
  private continues(this: Mut<this>, c: usize): i64 {
    const kind = this.kindOf(c);
    if (kind === "block_quote") {
      if (this.indented || this.line.charAt(this.nextNonspace) !== ">") return 1;
      this.advanceNextNonspace();
      this.advanceOffset(1, false);
      if (isSpaceOrTab(this.line.charAt(this.offset))) this.advanceOffset(1, true);
      return 0;
    }
    if (kind === "item") {
      if (this.blank) {
        if (this.nodes[c]!.first === 0) return 1;
        this.advanceNextNonspace();
        return 0;
      }
      const need = this.nodes[c]!.markerOffset + this.nodes[c]!.padding;
      if (this.indent < need) return 1;
      this.advanceOffset(need, true);
      return 0;
    }
    if (kind === "heading" || kind === "thematic_break") return 1;
    if (kind === "code_block") return this.codeContinues(c);
    if (kind === "html_block") {
      const t = this.nodes[c]!.htmlType;
      return this.blank && (t === 6 || t === 7) ? 1 : 0;
    }
    if (kind === "paragraph") return this.blank ? 1 : 0;
    return 0;
  }

  private codeContinues(this: Mut<this>, c: usize): i64 {
    if (this.nodes[c]!.fenced) {
      const run = closingFence(this.line.slice(this.nextNonspace), this.nodes[c]!.fenceChar);
      if (this.indent <= 3 && run >= this.nodes[c]!.fenceLength) {
        this.finalize(c, this.lineNumber);
        return 2;
      }
      let i = this.nodes[c]!.fenceOffset;
      while (i > 0 && isSpaceOrTab(this.line.charAt(this.offset))) {
        this.advanceOffset(1, true);
        i -= 1;
      }
      return 0;
    }
    if (this.indent >= 4) {
      this.advanceOffset(4, true);
      return 0;
    }
    if (this.blank) {
      this.advanceNextNonspace();
      return 0;
    }
    return 1;
  }

  // Tries each kind of block start in CommonMark's order: 0 when none starts here, 1 when a
  // container started, 2 when a leaf took the rest of the line.
  private blockStart(this: Mut<this>, container: usize): i64 {
    const rest = this.line.slice(this.nextNonspace);
    const first = rest.charAt(0);
    if (!this.indented) {
      if (first === ">") {
        this.advanceNextNonspace();
        this.advanceOffset(1, false);
        if (isSpaceOrTab(this.line.charAt(this.offset))) this.advanceOffset(1, true);
        this.closeUnmatched();
        this.addChild("block_quote");
        return 1;
      }
      if (first === "#") {
        const r = this.atxHeading(rest);
        if (r !== 0) return r;
      }
      if (first === "`" || first === "~") {
        const run = openingFence(rest);
        if (run > 0) {
          this.closeUnmatched();
          const n = this.addChild("code_block");
          this.nodes[n]!.fenced = true;
          this.nodes[n]!.fenceLength = run;
          this.nodes[n]!.fenceChar = first;
          this.nodes[n]!.fenceOffset = this.indent;
          this.advanceNextNonspace();
          this.advanceOffset(run, false);
          return 2;
        }
      }
      if (first === "<" && this.html) {
        const lazy = !this.allClosed && !this.blank && this.kindOf(this.tip) === "paragraph";
        for (let t: i64 = 1; t <= 7; t++) {
          if (htmlBlockOpens(t, rest) && (t < 7 || (this.kindOf(container) !== "paragraph" && !lazy))) {
            this.closeUnmatched();
            const n = this.addChild("html_block");
            this.nodes[n]!.htmlType = t;
            return 2;
          }
        }
      }
      if ((first === "=" || first === "-") && this.kindOf(container) === "paragraph" && isSetextLine(rest)) {
        if (this.setextHeading(container, first)) return 2;
      }
      if (isThematicBreak(rest)) {
        this.closeUnmatched();
        this.addChild("thematic_break");
        this.advanceOffset(len(this.line) - this.offset, false);
        return 2;
      }
    }
    if (!this.indented || this.kindOf(container) === "list") {
      const m = this.listMarker(container);
      if (m !== null) {
        this.closeUnmatched();
        const tip = this.tip;
        if (this.kindOf(tip) !== "list" || this.nodes[tip]!.ordered !== m.ordered || this.nodes[tip]!.bullet !== m.bullet || this.nodes[tip]!.delimiter !== m.delimiter) {
          const list = this.addChild("list");
          this.setList(list, m);
        }
        const item = this.addChild("item");
        this.setList(item, m);
        return 1;
      }
    }
    if (this.indented && this.kindOf(this.tip) !== "paragraph" && !this.blank) {
      this.advanceOffset(4, true);
      this.closeUnmatched();
      this.addChild("code_block");
      return 2;
    }
    return 0;
  }

  private atxHeading(this: Mut<this>, rest: string): i64 {
    let hashes: i64 = 0;
    while (rest.charAt(hashes) === "#") hashes += 1;
    if (hashes > 6) return 0;
    let end = hashes;
    while (isSpaceOrTab(rest.charAt(end))) end += 1;
    if (end === hashes && end < len(rest)) return 0;
    this.advanceNextNonspace();
    this.advanceOffset(end, false);
    this.closeUnmatched();
    const n = this.addChild("heading");
    this.nodes[n]!.level = hashes;
    this.nodes[n]!.content = withoutClosingHashes(this.line.slice(this.offset));
    this.advanceOffset(len(this.line) - this.offset, false);
    return 2;
  }

  private setextHeading(this: Mut<this>, para: usize, ch: string): boolean {
    this.closeUnmatched();
    this.takeReferences(para);
    if (this.nodes[para]!.content === "") return false;
    const h = this.node("heading");
    this.nodes[h]!.startLine = this.nodes[para]!.startLine;
    this.nodes[h]!.level = ch === "=" ? 1 : 2;
    this.nodes[h]!.content = this.nodes[para]!.content;
    this.insertAfter(para, h);
    this.unlink(para);
    this.tip = h;
    this.advanceOffset(len(this.line) - this.offset, false);
    return true;
  }

  private setList(this: Mut<this>, n: usize, m: Ref<ListMarker>): void {
    this.nodes[n]!.ordered = m.ordered;
    this.nodes[n]!.bullet = m.bullet;
    this.nodes[n]!.start = m.start;
    this.nodes[n]!.delimiter = m.delimiter;
    this.nodes[n]!.padding = m.padding;
    this.nodes[n]!.markerOffset = m.markerOffset;
  }

  private listMarker(this: Mut<this>, container: usize): ListMarker | null {
    if (this.indent >= 4) return null;
    const rest = this.line.slice(this.nextNonspace);
    const first = rest.charAt(0);
    let m: ListMarker = { ordered: false, bullet: "", start: 0, delimiter: "", padding: 0, markerOffset: this.indent };
    let markerLength: i64 = 1;
    if (first === "*" || first === "+" || first === "-") {
      m.bullet = first;
    } else {
      let digits: i64 = 0;
      while (digits < 10 && isDigit(rest.charAt(digits))) digits += 1;
      const d = rest.charAt(digits);
      if (digits === 0 || digits > 9 || (d !== "." && d !== ")")) return null;
      const start = parseInt(rest.slice(0, digits), 10) ?? 0;
      if (this.kindOf(container) === "paragraph" && start !== 1) return null;
      m.ordered = true;
      m.start = start;
      m.delimiter = d;
      markerLength = digits + 1;
    }
    const after = rest.charAt(markerLength);
    if (after !== "" && !isSpaceOrTab(after)) return null;
    if (this.kindOf(container) === "paragraph" && isBlank(rest.slice(markerLength))) return null;
    this.advanceNextNonspace();
    this.advanceOffset(markerLength, true);
    const spacesStartCol = this.column;
    const spacesStartOffset = this.offset;
    while (true) {
      this.advanceOffset(1, true);
      if (!(this.column - spacesStartCol < 5 && isSpaceOrTab(this.line.charAt(this.offset)))) break;
    }
    const blankItem = this.line.charAt(this.offset) === "";
    const spaces = this.column - spacesStartCol;
    if (spaces >= 5 || spaces < 1 || blankItem) {
      m.padding = markerLength + 1;
      this.column = spacesStartCol;
      this.offset = spacesStartOffset;
      if (isSpaceOrTab(this.line.charAt(this.offset))) this.advanceOffset(1, true);
    } else {
      m.padding = markerLength + spaces;
    }
    return m;
  }

  private finalize(this: Mut<this>, block: usize, lineNumber: i64): void {
    const above = this.nodes[block]!.parent;
    this.nodes[block]!.open = false;
    this.nodes[block]!.endLine = lineNumber;
    const kind = this.kindOf(block);
    if (kind === "paragraph") {
      this.takeReferences(block);
      if (isBlank(this.nodes[block]!.content)) this.unlink(block);
    } else if (kind === "code_block") {
      this.finalizeCode(block);
    } else if (kind === "html_block") {
      this.nodes[block]!.literal = withoutTrailingBlankLines(this.nodes[block]!.content);
    } else if (kind === "list") {
      this.finalizeList(block);
    } else if (kind === "item") {
      const last = this.nodes[block]!.last;
      this.nodes[block]!.endLine = last !== 0 ? this.nodes[last]!.endLine : this.nodes[block]!.startLine;
    }
    this.tip = above;
  }

  private finalizeCode(this: Mut<this>, block: usize): void {
    const content = this.nodes[block]!.content;
    if (this.nodes[block]!.fenced) {
      const nl = content.indexOf("\n");
      this.nodes[block]!.info = this.unescape(trimMd(content.slice(0, nl)));
      this.nodes[block]!.literal = content.slice(nl + 1);
      return;
    }
    let lines = content.split("\n");
    while (lines.length > 0 && isBlank(lines[lines.length - 1]!)) lines.pop();
    this.nodes[block]!.literal = lines.join("\n") + "\n";
    this.nodes[block]!.endLine = this.nodes[block]!.startLine + (lines.length as i64) - 1;
  }

  // A list is loose when a blank line separates two of its items or two blocks in an item.
  private finalizeList(this: Mut<this>, block: usize): void {
    let item = this.nodes[block]!.first;
    while (item !== 0) {
      if (this.endsWithBlankLine(item)) {
        this.nodes[block]!.tight = false;
        break;
      }
      let sub = this.nodes[item]!.first;
      while (sub !== 0) {
        if (this.endsWithBlankLine(sub)) {
          this.nodes[block]!.tight = false;
          break;
        }
        sub = this.nodes[sub]!.next;
      }
      item = this.nodes[item]!.next;
    }
    const last = this.nodes[block]!.last;
    if (last !== 0) this.nodes[block]!.endLine = this.nodes[last]!.endLine;
  }

  private endsWithBlankLine(n: usize): boolean {
    const next = this.nodes[n]!.next;
    return next !== 0 && this.nodes[n]!.endLine !== this.nodes[next]!.startLine - 1;
  }

  // Link reference definitions at the start of a paragraph, recorded and removed from it.
  private takeReferences(this: Mut<this>, para: usize): void {
    while (this.nodes[para]!.content.startsWith("[")) {
      const used = this.reference(this.nodes[para]!.content);
      if (used === 0) break;
      this.nodes[para]!.content = this.nodes[para]!.content.slice(used);
    }
  }

  private inlines(this: Mut<this>, block: usize): void {
    this.subject = trimMd(this.nodes[block]!.content);
    this.pos = 0;
    this.delims = [new Delim("", 0, 0, 0, false, false)];
    this.delimTop = 0;
    this.brackets = [new Bracket(0, 0, 0, 0, false)];
    this.bracketTop = 0;
    while (this.pos < len(this.subject)) this.inline(block);
    this.processEmphasis(0);
  }

  private text(this: Mut<this>, parent: usize, s: string): usize {
    const n = this.node("text");
    this.nodes[n]!.literal = s;
    this.append(parent, n);
    return n;
  }

  private inline(this: Mut<this>, block: usize): void {
    const c = this.subject.charAt(this.pos);
    if (c === "\n") this.newline(block);
    else if (c === "\\") this.backslash(block);
    else if (c === "`") this.backticks(block);
    else if (c === "*" || c === "_") this.delim(block, c);
    else if (c === "[") this.openBracket(block, false);
    else if (c === "!") this.bang(block);
    else if (c === "]") this.closeBracket(block);
    else if (c === "<") {
      if (!this.autolink(block) && !this.htmlTag(block)) this.literalChar(block);
    } else if (c === "&") {
      if (!this.entity(block)) this.literalChar(block);
    } else {
      this.plain(block);
    }
  }

  private literalChar(this: Mut<this>, block: usize): void {
    this.text(block, this.subject.charAt(this.pos));
    this.pos += 1;
  }

  private plain(this: Mut<this>, block: usize): void {
    const start = this.pos;
    const n = len(this.subject);
    while (this.pos < n && !SPECIAL.includes(this.subject.charAt(this.pos))) this.pos += 1;
    this.text(block, this.subject.slice(start, this.pos));
  }

  // A line ending: two or more spaces before it make a hard break, otherwise a soft one.
  private newline(this: Mut<this>, block: usize): void {
    this.pos += 1;
    const last = this.nodes[block]!.last;
    let hard = false;
    if (last !== 0 && this.kindOf(last) === "text" && this.nodes[last]!.literal.endsWith(" ")) {
      const lit = this.nodes[last]!.literal;
      hard = lit.endsWith("  ");
      this.nodes[last]!.literal = withoutFinalSpaces(lit);
    }
    const br = this.node(hard ? "linebreak" : "softbreak");
    this.append(block, br);
    while (this.subject.charAt(this.pos) === " ") this.pos += 1;
  }

  private backslash(this: Mut<this>, block: usize): void {
    this.pos += 1;
    const c = this.subject.charAt(this.pos);
    if (c === "\n") {
      this.pos += 1;
      const br = this.node("linebreak");
      this.append(block, br);
    } else if (c !== "" && isEscapable(c)) {
      this.text(block, c);
      this.pos += 1;
    } else {
      this.text(block, "\\");
    }
  }

  private backticks(this: Mut<this>, block: usize): void {
    const s = this.subject;
    const n = len(s);
    const start = this.pos;
    let open = start;
    while (open < n && s.charAt(open) === "`") open += 1;
    const ticks = open - start;
    let i = open;
    while (i < n) {
      if (s.charAt(i) !== "`") {
        i += 1;
        continue;
      }
      const runStart = i;
      while (i < n && s.charAt(i) === "`") i += 1;
      if (i - runStart === ticks) {
        let contents = s.slice(open, runStart).replaceAll("\n", " ");
        if (contents.length > 0 && contents.startsWith(" ") && contents.endsWith(" ") && !isAllSpaces(contents)) contents = contents.slice(1, -1);
        const code = this.node("code");
        this.nodes[code]!.literal = contents;
        this.append(block, code);
        this.pos = i;
        return;
      }
    }
    this.text(block, s.slice(start, open));
    this.pos = open;
  }

  // A run of `*` or `_`, kept as text and pushed on the delimiter stack when it can open or close.
  private delim(this: Mut<this>, block: usize, ch: string): void {
    const s = this.subject;
    const start = this.pos;
    let end = start;
    while (s.charAt(end) === ch) end += 1;
    const before = start === 0 ? 10 : codePointBefore(s, start);
    const after = end >= len(s) ? 10 : (s.codePointAt(end as usize) ?? 10) as i64;
    const afterSpace = isUnicodeSpace(after);
    const afterPunct = isPunctuation(after);
    const beforeSpace = isUnicodeSpace(before);
    const beforePunct = isPunctuation(before);
    const left = !afterSpace && (!afterPunct || beforeSpace || beforePunct);
    const right = !beforeSpace && (!beforePunct || afterSpace || afterPunct);
    const canOpen = ch === "_" ? left && (!right || beforePunct) : left;
    const canClose = ch === "_" ? right && (!left || afterPunct) : right;
    this.pos = end;
    const node = this.text(block, s.slice(start, end));
    if (canOpen || canClose) {
      this.delims.push(new Delim(ch, end - start, node, this.delimTop, canOpen, canClose));
      const d = this.delims.length - 1;
      if (this.delimTop !== 0) this.delims[this.delimTop]!.next = d;
      this.delimTop = d;
    }
  }

  private removeDelim(this: Mut<this>, d: usize): void {
    const prev = this.delims[d]!.prev;
    const next = this.delims[d]!.next;
    if (prev !== 0) this.delims[prev]!.next = next;
    if (next === 0) this.delimTop = prev;
    else this.delims[next]!.prev = prev;
  }

  // CommonMark's process emphasis procedure over the delimiters above `bottom`.
  private processEmphasis(this: Mut<this>, bottom: usize): void {
    let openersBottom: usize[] = [];
    for (let i: i64 = 0; i < 12; i++) openersBottom.push(bottom);
    let closer = this.delimTop;
    while (closer !== 0 && this.delims[closer]!.prev !== bottom) closer = this.delims[closer]!.prev;
    while (closer !== 0) {
      if (!this.delims[closer]!.canClose) {
        closer = this.delims[closer]!.next;
        continue;
      }
      const ch = this.delims[closer]!.ch;
      const closerOrig = this.delims[closer]!.orig;
      const closerOpens = this.delims[closer]!.canOpen;
      const slot = ((ch === "_" ? 0 : 6) + (closerOpens ? 3 : 0) + closerOrig % 3) as usize;
      let opener = this.delims[closer]!.prev;
      let found = false;
      while (opener !== 0 && opener !== bottom && opener !== openersBottom[slot]!) {
        const o = this.delims[opener]!.orig;
        const odd = (closerOpens || this.delims[opener]!.canClose) && closerOrig % 3 !== 0 && (o + closerOrig) % 3 === 0;
        if (this.delims[opener]!.ch === ch && this.delims[opener]!.canOpen && !odd) {
          found = true;
          break;
        }
        opener = this.delims[opener]!.prev;
      }
      const oldCloser = closer;
      if (found) {
        closer = this.emphasis(opener, closer);
      } else {
        closer = this.delims[closer]!.next;
        openersBottom[slot] = this.delims[oldCloser]!.prev;
        if (!closerOpens) this.removeDelim(oldCloser);
      }
    }
    while (this.delimTop !== 0 && this.delimTop !== bottom) this.removeDelim(this.delimTop);
  }

  // Wraps what lies between a matched opener and closer in emph or strong, giving the closer to
  // carry on from.
  private emphasis(this: Mut<this>, opener: usize, closer: usize): usize {
    const use: i64 = this.delims[closer]!.count >= 2 && this.delims[opener]!.count >= 2 ? 2 : 1;
    const openerNode = this.delims[opener]!.node;
    const closerNode = this.delims[closer]!.node;
    this.delims[opener]!.count -= use;
    this.delims[closer]!.count -= use;
    const ol = this.nodes[openerNode]!.literal;
    this.nodes[openerNode]!.literal = ol.slice(0, len(ol) - use);
    const cl = this.nodes[closerNode]!.literal;
    this.nodes[closerNode]!.literal = cl.slice(0, len(cl) - use);
    const emph = this.node(use === 1 ? "emph" : "strong");
    let tmp = this.nodes[openerNode]!.next;
    while (tmp !== 0 && tmp !== closerNode) {
      const next = this.nodes[tmp]!.next;
      this.unlink(tmp);
      this.append(emph, tmp);
      tmp = next;
    }
    this.insertAfter(openerNode, emph);
    if (this.delims[opener]!.next !== closer) {
      this.delims[opener]!.next = closer;
      this.delims[closer]!.prev = opener;
    }
    if (this.delims[opener]!.count === 0) {
      this.unlink(openerNode);
      this.removeDelim(opener);
    }
    if (this.delims[closer]!.count === 0) {
      this.unlink(closerNode);
      const next = this.delims[closer]!.next;
      this.removeDelim(closer);
      return next;
    }
    return closer;
  }

  private bang(this: Mut<this>, block: usize): void {
    if (this.subject.charAt(this.pos + 1) === "[") {
      this.pos += 1;
      this.openBracket(block, true);
      return;
    }
    this.literalChar(block);
  }

  private openBracket(this: Mut<this>, block: usize, image: boolean): void {
    const index = this.pos;
    this.pos += 1;
    const node = this.text(block, image ? "![" : "[");
    if (this.bracketTop !== 0) this.brackets[this.bracketTop]!.bracketAfter = true;
    this.brackets.push(new Bracket(node, this.bracketTop, this.delimTop, index, image));
    this.bracketTop = this.brackets.length - 1;
  }

  private closeBracket(this: Mut<this>, block: usize): void {
    this.pos += 1;
    const startpos = this.pos;
    const opener = this.bracketTop;
    if (opener === 0) {
      this.text(block, "]");
      return;
    }
    if (!this.brackets[opener]!.active) {
      this.text(block, "]");
      this.bracketTop = this.brackets[opener]!.prev;
      return;
    }
    const image = this.brackets[opener]!.image;
    let found: LinkRef | null = this.inlineLink();
    if (found === null) {
      const beforeLabel = this.pos;
      const n = this.linkLabel();
      let label = "";
      if (n > 2) label = this.subject.slice(beforeLabel, beforeLabel + n);
      else if (!this.brackets[opener]!.bracketAfter) label = this.subject.slice(this.brackets[opener]!.index, startpos);
      if (n === 0) this.pos = startpos;
      if (label !== "") {
        const ref = this.refs.get(normalizeLabel(label));
        if (ref !== undefined) found = { dest: ref!.dest, title: ref!.title };
      }
    }
    if (found === null) {
      this.bracketTop = this.brackets[opener]!.prev;
      this.pos = startpos;
      this.text(block, "]");
      return;
    }
    const link = this.node(image ? "image" : "link");
    this.nodes[link]!.dest = found!.dest;
    this.nodes[link]!.title = found!.title;
    const openerNode = this.brackets[opener]!.node;
    let tmp = this.nodes[openerNode]!.next;
    while (tmp !== 0) {
      const next = this.nodes[tmp]!.next;
      this.unlink(tmp);
      this.append(link, tmp);
      tmp = next;
    }
    this.append(block, link);
    this.processEmphasis(this.brackets[opener]!.prevDelim);
    this.bracketTop = this.brackets[opener]!.prev;
    this.unlink(openerNode);
    // No links in links: every earlier `[` can no longer open one.
    if (!image) {
      let b = this.bracketTop;
      while (b !== 0) {
        if (!this.brackets[b]!.image) this.brackets[b]!.active = false;
        b = this.brackets[b]!.prev;
      }
    }
  }

  // `(destination "title")` after the `]`, leaving the position after it, or null with the
  // position unchanged.
  private inlineLink(this: Mut<this>): LinkRef | null {
    if (this.subject.charAt(this.pos) !== "(") return null;
    const save = this.pos;
    this.pos += 1;
    this.spnl();
    const dest = this.linkDestination();
    if (dest !== null) {
      this.spnl();
      let title = "";
      if (isWhitespaceChar(this.subject.charAt(this.pos - 1))) title = this.linkTitle() ?? "";
      this.spnl();
      if (this.subject.charAt(this.pos) === ")") {
        this.pos += 1;
        return { dest: dest!, title };
      }
    }
    this.pos = save;
    return null;
  }

  // Spaces or tabs, with at most one line ending.
  private spnl(this: Mut<this>): void {
    const s = this.subject;
    while (isSpaceOrTab(s.charAt(this.pos))) this.pos += 1;
    if (s.charAt(this.pos) === "\n") {
      this.pos += 1;
      while (isSpaceOrTab(s.charAt(this.pos))) this.pos += 1;
    }
  }

  private linkDestination(this: Mut<this>): string | null {
    const s = this.subject;
    const n = len(s);
    if (s.charAt(this.pos) === "<") {
      let i = this.pos + 1;
      while (i < n) {
        const c = s.charAt(i);
        if (c === ">") {
          const raw = s.slice(this.pos + 1, i);
          this.pos = i + 1;
          return encodeUrl(this.unescape(raw));
        }
        if (c === "\\" && i + 1 < n && s.charAt(i + 1) !== "\n") i += 2;
        else if (c === "<" || c === "\n" || c === "\\") return null;
        else i += 1;
      }
      return null;
    }
    const start = this.pos;
    let parens: i64 = 0;
    let i = start;
    while (i < n) {
      const c = s.charAt(i);
      const code = charCode(s, i);
      if (c === "\\" && isEscapable(s.charAt(i + 1))) {
        i += 2;
      } else if (c === "(") {
        parens += 1;
        i += 1;
      } else if (c === ")") {
        if (parens < 1) break;
        parens -= 1;
        i += 1;
      } else if (code <= 0x20 || code === 0x7f) {
        break;
      } else {
        i += 1;
      }
    }
    if (i === start && s.charAt(i) !== ")") return null;
    if (parens !== 0) return null;
    this.pos = i;
    return encodeUrl(this.unescape(s.slice(start, i)));
  }

  private linkTitle(this: Mut<this>): string | null {
    const s = this.subject;
    const open = s.charAt(this.pos);
    const close = open === "(" ? ")" : open;
    if (open !== "\"" && open !== "'" && open !== "(") return null;
    const n = len(s);
    let i = this.pos + 1;
    while (i < n) {
      const c = s.charAt(i);
      if (c === "\\" && i + 1 < n) {
        i += 2;
      } else if (c === close) {
        const raw = s.slice(this.pos + 1, i);
        this.pos = i + 1;
        return this.unescape(raw);
      } else if (open === "(" && c === "(") {
        return null;
      } else {
        i += 1;
      }
    }
    return null;
  }

  // The length of the link label `[...]` at the position, or 0 when there is none.
  private linkLabel(this: Mut<this>): i64 {
    const s = this.subject;
    if (s.charAt(this.pos) !== "[") return 0;
    const n = len(s);
    let i = this.pos + 1;
    let units: i64 = 0;
    while (i < n && units <= 1000) {
      const c = s.charAt(i);
      if (c === "]") {
        const length = i + 1 - this.pos;
        this.pos = i + 1;
        return length;
      }
      if (c === "[") return 0;
      i += c === "\\" && i + 1 < n ? 2 : 1;
      units += 1;
    }
    return 0;
  }

  // A link reference definition at the start of `s`, recorded unless its label already is: the
  // characters it takes, or 0 when `s` doesn't start with one.
  private reference(this: Mut<this>, s: string): i64 {
    this.subject = s;
    this.pos = 0;
    const labelLength = this.linkLabel();
    if (labelLength === 0) return 0;
    const raw = s.slice(0, labelLength);
    if (s.charAt(this.pos) !== ":") return 0;
    this.pos += 1;
    this.spnl();
    const dest = this.linkDestination();
    if (dest === null) return 0;
    const beforeTitle = this.pos;
    this.spnl();
    let title: string | null = null;
    if (this.pos !== beforeTitle) title = this.linkTitle();
    if (title === null || !this.atLineEnd()) {
      title = "";
      this.pos = beforeTitle;
      if (!this.atLineEnd()) return 0;
    }
    const label = normalizeLabel(raw);
    if (label === "") return 0;
    if (!this.refs.has(label)) this.refs.set(label, { dest: dest!, title: title! });
    return this.pos;
  }

  // Skips spaces or tabs to the end of the line, if nothing else is left on it.
  private atLineEnd(this: Mut<this>): boolean {
    let i = this.pos;
    while (isSpaceOrTab(this.subject.charAt(i))) i += 1;
    const c = this.subject.charAt(i);
    if (c !== "" && c !== "\n") return false;
    this.pos = c === "\n" ? i + 1 : i;
    return true;
  }

  private autolink(this: Mut<this>, block: usize): boolean {
    const s = this.subject;
    const close = s.indexOf(">", this.pos + 1);
    if (close < 0) return false;
    const inner = s.slice(this.pos + 1, close);
    let dest = "";
    if (EMAIL_AUTOLINK.test(inner)) dest = "mailto:" + inner;
    else if (URI_AUTOLINK.test(inner)) dest = inner;
    else return false;
    const link = this.node("link");
    this.nodes[link]!.dest = encodeUrl(dest);
    this.append(block, link);
    this.text(link, inner);
    this.pos = close + 1;
    return true;
  }

  private htmlTag(this: Mut<this>, block: usize): boolean {
    if (!this.html) return false;
    // ponytail: matched against a slice of the rest of the paragraph, quadratic in a paragraph
    // holding many `<`; a sticky regex would avoid the copy.
    const m = HTML_TAG.exec(this.subject.slice(this.pos));
    if (m === null) return false;
    const tag = m![0]!;
    const n = this.node("html_inline");
    this.nodes[n]!.literal = tag;
    this.append(block, n);
    this.pos += len(tag);
    return true;
  }

  private entity(this: Mut<this>, block: usize): boolean {
    const end = entityEnd(this.subject, this.pos);
    if (end < 0) return false;
    this.text(block, decodeEntity(this.subject.slice(this.pos, end)));
    this.pos = end;
    return true;
  }

  // Backslash escapes and entity references replaced, as in destinations, titles and info strings.
  private unescape(s: string): string {
    if (!s.includes("\\") && !s.includes("&")) return s;
    let out = "";
    const n = len(s);
    let i: i64 = 0;
    while (i < n) {
      const c = s.charAt(i);
      if (c === "\\" && isEscapable(s.charAt(i + 1))) {
        out += s.charAt(i + 1);
        i += 2;
        continue;
      }
      if (c === "&") {
        const end = entityEnd(s, i);
        if (end > 0) {
          out += decodeEntity(s.slice(i, end));
          i = end;
          continue;
        }
      }
      out += c;
      i += 1;
    }
    return out;
  }

  // HTML, written as commonmark.js's renderer writes it.
  render(this: Mut<this>): string {
    this.walk(DOC);
    return this.out;
  }

  private lit(this: Mut<this>, s: string): void {
    this.out += s;
    this.lastOut = s;
  }

  private cr(this: Mut<this>): void {
    if (this.lastOut !== "\n") this.lit("\n");
  }

  private tag(this: Mut<this>, s: string): void {
    if (this.disableTags === 0) this.lit("<" + s + ">");
  }

  private walk(this: Mut<this>, n: usize): void {
    this.enter(n);
    let c = this.nodes[n]!.first;
    while (c !== 0) {
      this.walk(c);
      c = this.nodes[c]!.next;
    }
    this.exit(n);
  }

  private inTightList(n: usize): boolean {
    const parent = this.nodes[n]!.parent;
    const grand = parent === 0 ? 0 : this.nodes[parent]!.parent;
    return grand !== 0 && this.kindOf(grand) === "list" && this.nodes[grand]!.tight;
  }

  private enter(this: Mut<this>, n: usize): void {
    const kind = this.kindOf(n);
    if (kind === "text") {
      this.lit(escapeHtml(this.nodes[n]!.literal));
    } else if (kind === "softbreak") {
      this.lit("\n");
    } else if (kind === "linebreak") {
      this.tag("br /");
      this.cr();
    } else if (kind === "emph") {
      this.tag("em");
    } else if (kind === "strong") {
      this.tag("strong");
    } else if (kind === "code") {
      this.tag("code");
      this.lit(escapeHtml(this.nodes[n]!.literal));
      this.tag("/code");
    } else if (kind === "html_inline") {
      this.lit(this.nodes[n]!.literal);
    } else if (kind === "link") {
      const dest = this.nodes[n]!.dest;
      let attrs = this.html || !unsafeUrl(dest) ? ` href="${escapeHtml(dest)}"` : "";
      if (this.nodes[n]!.title !== "") attrs += ` title="${escapeHtml(this.nodes[n]!.title)}"`;
      this.tag("a" + attrs);
    } else if (kind === "image") {
      if (this.disableTags === 0) {
        const dest = this.nodes[n]!.dest;
        this.lit(`<img src="${this.html || !unsafeUrl(dest) ? escapeHtml(dest) : ""}" alt="`);
      }
      this.disableTags += 1;
    } else if (kind === "paragraph") {
      if (!this.inTightList(n)) {
        this.cr();
        this.tag("p");
      }
    } else if (kind === "heading") {
      this.cr();
      this.tag(`h${this.nodes[n]!.level}`);
    } else if (kind === "code_block") {
      const word = firstWord(this.nodes[n]!.info);
      this.cr();
      this.tag("pre");
      this.tag(word === "" ? "code" : `code class="language-${escapeHtml(word)}"`);
      this.lit(escapeHtml(this.nodes[n]!.literal));
      this.tag("/code");
      this.tag("/pre");
      this.cr();
    } else if (kind === "thematic_break") {
      this.cr();
      this.tag("hr /");
      this.cr();
    } else if (kind === "block_quote") {
      this.cr();
      this.tag("blockquote");
      this.cr();
    } else if (kind === "list") {
      const start = this.nodes[n]!.start;
      this.cr();
      this.tag(this.nodes[n]!.ordered ? (start !== 1 ? `ol start="${start}"` : "ol") : "ul");
      this.cr();
    } else if (kind === "item") {
      this.tag("li");
    } else if (kind === "html_block") {
      this.cr();
      this.lit(this.nodes[n]!.literal);
      this.cr();
    }
  }

  private exit(this: Mut<this>, n: usize): void {
    const kind = this.kindOf(n);
    if (kind === "emph") {
      this.tag("/em");
    } else if (kind === "strong") {
      this.tag("/strong");
    } else if (kind === "link") {
      this.tag("/a");
    } else if (kind === "image") {
      this.disableTags -= 1;
      if (this.disableTags === 0) {
        const title = this.nodes[n]!.title;
        if (title !== "") this.lit(`" title="${escapeHtml(title)}`);
        this.lit("\" />");
      }
    } else if (kind === "paragraph") {
      if (!this.inTightList(n)) {
        this.tag("/p");
        this.cr();
      }
    } else if (kind === "heading") {
      this.tag(`/h${this.nodes[n]!.level}`);
      this.cr();
    } else if (kind === "block_quote") {
      this.cr();
      this.tag("/blockquote");
      this.cr();
    } else if (kind === "list") {
      this.cr();
      this.tag(this.nodes[n]!.ordered ? "/ol" : "/ul");
      this.cr();
    } else if (kind === "item") {
      this.tag("/li");
      this.cr();
    }
  }
}

// The characters that may start an inline other than text.
const SPECIAL = "\n`[]\\!<&*_";

const EMAIL_AUTOLINK = /^[a-zA-Z0-9.!#$%&'*+\/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$/;
const URI_AUTOLINK = /^[A-Za-z][A-Za-z0-9.+-]{1,31}:[^<>\x00-\x20]*$/;

// CommonMark's raw HTML: an open or closing tag, a comment, a processing instruction, a
// declaration or a CDATA section.
const HTML_TAG = /^(?:<[A-Za-z][A-Za-z0-9-]*(?:[ \t\n]+[a-zA-Z_:][a-zA-Z0-9:._-]*(?:[ \t\n]*=[ \t\n]*(?:[^"'=<>`\x00-\x20]+|'[^']*'|"[^"]*"))?)*[ \t\n]*\/?>|<\/[A-Za-z][A-Za-z0-9-]*[ \t\n]*>|<!-->|<!--->|<!--[\s\S]*?-->|<\?[\s\S]*?\?>|<![A-Za-z][^>]*>|<!\[CDATA\[[\s\S]*?\]\]>)/;

const HTML_BLOCK_6 = /^<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:[ \t]|\/?>|$)/i;
const HTML_BLOCK_7 = /^(?:<[A-Za-z][A-Za-z0-9-]*(?:[ \t]+[a-zA-Z_:][a-zA-Z0-9:._-]*(?:[ \t]*=[ \t]*(?:[^"'=<>`\x00-\x20]+|'[^']*'|"[^"]*"))?)*[ \t]*\/?>|<\/[A-Za-z][A-Za-z0-9-]*[ \t]*>)[ \t]*$/;

function charCode(s: string, i: i64): i64 {
  return s.charCodeAt(i as usize) as i64;
}

function len(s: string): i64 {
  return s.length as i64;
}

function acceptsLines(kind: string): boolean {
  return kind === "paragraph" || kind === "code_block" || kind === "html_block";
}

function canContain(parent: string, child: string): boolean {
  if (parent === "document" || parent === "block_quote" || parent === "item") return child !== "item";
  if (parent === "list") return child === "item";
  return false;
}

function maybeSpecial(c: string): boolean {
  return c !== "" && "#`~*+_=<>-0123456789".includes(c);
}

function isSpaceOrTab(c: string): boolean {
  return c === " " || c === "\t";
}

function isWhitespaceChar(c: string): boolean {
  return c === " " || c === "\t" || c === "\n" || c === "\u000B" || c === "\u000C" || c === "\r";
}

function isDigit(c: string): boolean {
  return c !== "" && c >= "0" && c <= "9";
}

function isBlank(s: string): boolean {
  const n = len(s);
  for (let i: i64 = 0; i < n; i++) if (!isWhitespaceChar(s.charAt(i))) return false;
  return true;
}

function isAllSpaces(s: string): boolean {
  const n = len(s);
  for (let i: i64 = 0; i < n; i++) if (s.charAt(i) !== " ") return false;
  return true;
}

// Leading and trailing spaces, tabs and line endings removed.
function trimMd(s: string): string {
  let start: i64 = 0;
  let end = len(s);
  while (start < end && isWhitespaceChar(s.charAt(start))) start += 1;
  while (end > start && isWhitespaceChar(s.charAt(end - 1))) end -= 1;
  return s.slice(start, end);
}

function withoutFinalSpaces(s: string): string {
  let end = len(s);
  while (end > 0 && s.charAt(end - 1) === " ") end -= 1;
  return s.slice(0, end);
}

// An HTML block's text without the blank lines after it.
function withoutTrailingBlankLines(s: string): string {
  let end = len(s);
  while (true) {
    let k = end;
    while (k > 0 && s.charAt(k - 1) === " ") k -= 1;
    if (k > 0 && s.charAt(k - 1) === "\n") end = k - 1;
    else break;
  }
  return s.slice(0, end);
}

// An ATX heading's text without its optional closing sequence of `#`s.
function withoutClosingHashes(s: string): string {
  let end = len(s);
  while (end > 0 && isSpaceOrTab(s.charAt(end - 1))) end -= 1;
  let j = end;
  while (j > 0 && s.charAt(j - 1) === "#") j -= 1;
  if (j === end) return s;
  if (j === 0) return "";
  if (isSpaceOrTab(s.charAt(j - 1))) return s.slice(0, j);
  return s;
}

function isThematicBreak(s: string): boolean {
  const c = s.charAt(0);
  if (c !== "*" && c !== "_" && c !== "-") return false;
  let count: i64 = 0;
  const n = len(s);
  for (let i: i64 = 0; i < n; i++) {
    const d = s.charAt(i);
    if (d === c) count += 1;
    else if (!isSpaceOrTab(d)) return false;
  }
  return count >= 3;
}

function isSetextLine(s: string): boolean {
  const c = s.charAt(0);
  const n = len(s);
  let i: i64 = 0;
  while (i < n && s.charAt(i) === c) i += 1;
  while (i < n && isSpaceOrTab(s.charAt(i))) i += 1;
  return i === n;
}

// The length of an opening code fence, or 0: three or more backticks with none in the info
// string, or three or more tildes.
function openingFence(s: string): i64 {
  const c = s.charAt(0);
  let run: i64 = 0;
  while (s.charAt(run) === c) run += 1;
  if (run < 3) return 0;
  if (c === "`" && s.indexOf("`", run) >= 0) return 0;
  return run;
}

// The length of a closing fence of `ch`s followed only by spaces or tabs, or 0.
function closingFence(s: string, ch: string): i64 {
  let run: i64 = 0;
  while (s.charAt(run) === ch) run += 1;
  if (run < 3) return 0;
  const n = len(s);
  for (let i = run; i < n; i++) if (!isSpaceOrTab(s.charAt(i))) return 0;
  return run;
}

function htmlBlockOpens(t: i64, s: string): boolean {
  const lower = s.toLowerCase();
  if (t === 1) {
    for (const name of ["script", "pre", "textarea", "style"]) {
      if (lower.startsWith("<" + name)) {
        const after = lower.charAt(name.length as i64 + 1);
        if (after === "" || after === ">" || isWhitespaceChar(after)) return true;
      }
    }
    return false;
  }
  if (t === 2) return s.startsWith("<!--");
  if (t === 3) return s.startsWith("<?");
  if (t === 4) return s.startsWith("<!") && isAsciiLetter(s.charAt(2));
  if (t === 5) return s.startsWith("<![CDATA[");
  if (t === 6) return HTML_BLOCK_6.test(s);
  return HTML_BLOCK_7.test(s);
}

function htmlBlockCloses(t: i64, s: string): boolean {
  if (t === 1) {
    const lower = s.toLowerCase();
    return lower.includes("</script>") || lower.includes("</pre>") || lower.includes("</textarea>") || lower.includes("</style>");
  }
  if (t === 2) return s.includes("-->");
  if (t === 3) return s.includes("?>");
  if (t === 4) return s.includes(">");
  return s.includes("]]>");
}

function isAsciiLetter(c: string): boolean {
  return c !== "" && ((c >= "a" && c <= "z") || (c >= "A" && c <= "Z"));
}

function isAsciiAlnum(c: string): boolean {
  return isAsciiLetter(c) || isDigit(c);
}

function isEscapable(c: string): boolean {
  return c !== "" && "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".includes(c);
}

function isUnicodeSpace(cp: i64): boolean {
  return cp === 9 || cp === 10 || cp === 12 || cp === 13 || cp === 32 || cp === 0xA0 || cp === 0x1680 || (cp >= 0x2000 && cp <= 0x200A) || cp === 0x202F || cp === 0x205F || cp === 0x3000;
}

// CommonMark 0.31's Unicode punctuation: General_Category P or S.
function isPunctuation(cp: i64): boolean {
  if (cp < 0x80) return isEscapable(String.fromCharCode(cp as u16));
  return /^[\p{P}\p{S}]/u.test(String.fromCodePoint(cp as u32));
}

function codePointBefore(s: string, i: i64): i64 {
  const c = charCode(s, i - 1);
  if (c >= 0xDC00 && c <= 0xDFFF && i >= 2) {
    const h = charCode(s, i - 2);
    if (h >= 0xD800 && h <= 0xDBFF) return (h - 0xD800) * 0x400 + (c - 0xDC00) + 0x10000;
  }
  return c;
}

// The first word of a code block's info string, its language.
function firstWord(info: string): string {
  const n = len(info);
  let i: i64 = 0;
  while (i < n && !isWhitespaceChar(info.charAt(i))) i += 1;
  return info.slice(0, i);
}

// A link label as definitions and references match it: brackets dropped, whitespace collapsed,
// case folded.
function normalizeLabel(raw: string): string {
  const inner = trimMd(raw.slice(1, -1));
  let out = "";
  let space = false;
  const n = len(inner);
  for (let i: i64 = 0; i < n; i++) {
    const c = inner.charAt(i);
    if (isWhitespaceChar(c)) {
      space = true;
      continue;
    }
    if (space) out += " ";
    space = false;
    out += c;
  }
  return out.toLowerCase().toUpperCase();
}

function escapeHtml(s: string): string {
  if (!s.includes("&") && !s.includes("<") && !s.includes(">") && !s.includes("\"")) return s;
  return s.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll("\"", "&quot;");
}

function unsafeUrl(url: string): boolean {
  const lower = url.toLowerCase();
  if (lower.startsWith("javascript:") || lower.startsWith("vbscript:") || lower.startsWith("file:")) return true;
  if (!lower.startsWith("data:")) return false;
  return !(lower.startsWith("data:image/png") || lower.startsWith("data:image/gif") || lower.startsWith("data:image/jpeg") || lower.startsWith("data:image/webp"));
}

const HEX = "0123456789ABCDEF";

function percent(b: i64): string {
  return "%" + HEX.charAt(b >> 4) + HEX.charAt(b & 15);
}

// A destination percent-encoded as commonmark.js's mdurl encodes it: characters a URL may hold
// and existing `%XX` escapes are kept, everything else is encoded as UTF-8.
function encodeUrl(s: string): string {
  let out = "";
  const n = len(s);
  let i: i64 = 0;
  while (i < n) {
    const c = charCode(s, i);
    if (c === 0x25 && i + 2 < n && isHex(s.charAt(i + 1)) && isHex(s.charAt(i + 2))) {
      out += s.slice(i, i + 3);
      i += 3;
      continue;
    }
    if (c < 0x80) {
      const ch = s.charAt(i);
      out += isAsciiAlnum(ch) || ";/?:@&=+$,-_.!~*'()#".includes(ch) ? ch : percent(c);
      i += 1;
      continue;
    }
    let cp = c;
    let width: i64 = 1;
    if (c >= 0xD800 && c <= 0xDBFF && i + 1 < n) {
      const lo = charCode(s, i + 1);
      if (lo >= 0xDC00 && lo <= 0xDFFF) {
        cp = (c - 0xD800) * 0x400 + (lo - 0xDC00) + 0x10000;
        width = 2;
      }
    }
    if (cp >= 0xD800 && cp <= 0xDFFF) cp = 0xFFFD;
    out += utf8Percent(cp);
    i += width;
  }
  return out;
}

function utf8Percent(cp: i64): string {
  if (cp < 0x800) return percent(0xC0 | (cp >> 6)) + percent(0x80 | (cp & 63));
  if (cp < 0x10000) return percent(0xE0 | (cp >> 12)) + percent(0x80 | ((cp >> 6) & 63)) + percent(0x80 | (cp & 63));
  return percent(0xF0 | (cp >> 18)) + percent(0x80 | ((cp >> 12) & 63)) + percent(0x80 | ((cp >> 6) & 63)) + percent(0x80 | (cp & 63));
}

function isHex(c: string): boolean {
  return isDigit(c) || (c >= "a" && c <= "f") || (c >= "A" && c <= "F");
}

// Where the entity or numeric character reference at `i` ends, or -1 when there is none.
function entityEnd(s: string, i: i64): i64 {
  let j = i + 1;
  if (s.charAt(j) === "#") {
    j += 1;
    const hex = s.charAt(j) === "x" || s.charAt(j) === "X";
    if (hex) j += 1;
    const start = j;
    while (j - start < 7 && (hex ? isHex(s.charAt(j)) : isDigit(s.charAt(j)))) j += 1;
    const digits = j - start;
    if (digits === 0 || digits > (hex ? 6 : 7)) return -1;
  } else {
    if (!isAsciiLetter(s.charAt(j))) return -1;
    const start = j;
    while (j - start < 33 && isAsciiAlnum(s.charAt(j))) j += 1;
    if (j - start < 2 || j - start > 32) return -1;
  }
  return s.charAt(j) === ";" ? j + 1 : -1;
}

// The text an entity or numeric reference stands for; an unknown entity stays as written.
function decodeEntity(ref: string): string {
  if (ref.charAt(1) === "#") {
    const hex = ref.charAt(2) === "x" || ref.charAt(2) === "X";
    const cp = parseInt(ref.slice(hex ? 3 : 2, -1), hex ? 16 : 10) ?? 0;
    if (cp === 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) return "�";
    return String.fromCodePoint(cp as u32);
  }
  return ENTITIES.get(ref.slice(1, -1)) ?? ref;
}

const ENTITIES: Map<string, string> = entityTable();

function entityTable(): Map<string, string> {
  let m = new Map<string, string>();
  for (const entry of ENTITY_TABLE.replaceAll("\n", " ").split(" ")) {
    const colon = entry.indexOf(":");
    if (colon < 0) continue;
    let value = "";
    for (const hex of entry.slice(colon + 1).split(".")) value += String.fromCodePoint(hexValue(hex) as u32);
    m.set(entry.slice(0, colon), value);
  }
  return m;
}

function hexValue(s: string): i64 {
  let v: i64 = 0;
  const n = len(s);
  for (let i: i64 = 0; i < n; i++) v = v * 16 + (HEX.indexOf(s.charAt(i).toUpperCase()) as i64);
  return v;
}

// HTML's named character references that end in `;`, as name:code points in hex, from WHATWG's
// entities.json.
const ENTITY_TABLE = `
AElig:c6 AMP:26 Aacute:c1 Abreve:102 Acirc:c2 Acy:410 Afr:1d504 Agrave:c0 Alpha:391 Amacr:100
And:2a53 Aogon:104 Aopf:1d538 ApplyFunction:2061 Aring:c5 Ascr:1d49c Assign:2254 Atilde:c3 Auml:c4
Backslash:2216 Barv:2ae7 Barwed:2306 Bcy:411 Because:2235 Bernoullis:212c Beta:392 Bfr:1d505
Bopf:1d539 Breve:2d8 Bscr:212c Bumpeq:224e CHcy:427 COPY:a9 Cacute:106 Cap:22d2
CapitalDifferentialD:2145 Cayleys:212d Ccaron:10c Ccedil:c7 Ccirc:108 Cconint:2230 Cdot:10a
Cedilla:b8 CenterDot:b7 Cfr:212d Chi:3a7 CircleDot:2299 CircleMinus:2296 CirclePlus:2295
CircleTimes:2297 ClockwiseContourIntegral:2232 CloseCurlyDoubleQuote:201d CloseCurlyQuote:2019
Colon:2237 Colone:2a74 Congruent:2261 Conint:222f ContourIntegral:222e Copf:2102 Coproduct:2210
CounterClockwiseContourIntegral:2233 Cross:2a2f Cscr:1d49e Cup:22d3 CupCap:224d DD:2145
DDotrahd:2911 DJcy:402 DScy:405 DZcy:40f Dagger:2021 Darr:21a1 Dashv:2ae4 Dcaron:10e Dcy:414
Del:2207 Delta:394 Dfr:1d507 DiacriticalAcute:b4 DiacriticalDot:2d9 DiacriticalDoubleAcute:2dd
DiacriticalGrave:60 DiacriticalTilde:2dc Diamond:22c4 DifferentialD:2146 Dopf:1d53b Dot:a8
DotDot:20dc DotEqual:2250 DoubleContourIntegral:222f DoubleDot:a8 DoubleDownArrow:21d3
DoubleLeftArrow:21d0 DoubleLeftRightArrow:21d4 DoubleLeftTee:2ae4 DoubleLongLeftArrow:27f8
DoubleLongLeftRightArrow:27fa DoubleLongRightArrow:27f9 DoubleRightArrow:21d2 DoubleRightTee:22a8
DoubleUpArrow:21d1 DoubleUpDownArrow:21d5 DoubleVerticalBar:2225 DownArrow:2193 DownArrowBar:2913
DownArrowUpArrow:21f5 DownBreve:311 DownLeftRightVector:2950 DownLeftTeeVector:295e
DownLeftVector:21bd DownLeftVectorBar:2956 DownRightTeeVector:295f DownRightVector:21c1
DownRightVectorBar:2957 DownTee:22a4 DownTeeArrow:21a7 Downarrow:21d3 Dscr:1d49f Dstrok:110
ENG:14a ETH:d0 Eacute:c9 Ecaron:11a Ecirc:ca Ecy:42d Edot:116 Efr:1d508 Egrave:c8 Element:2208
Emacr:112 EmptySmallSquare:25fb EmptyVerySmallSquare:25ab Eogon:118 Eopf:1d53c Epsilon:395
Equal:2a75 EqualTilde:2242 Equilibrium:21cc Escr:2130 Esim:2a73 Eta:397 Euml:cb Exists:2203
ExponentialE:2147 Fcy:424 Ffr:1d509 FilledSmallSquare:25fc FilledVerySmallSquare:25aa Fopf:1d53d
ForAll:2200 Fouriertrf:2131 Fscr:2131 GJcy:403 GT:3e Gamma:393 Gammad:3dc Gbreve:11e Gcedil:122
Gcirc:11c Gcy:413 Gdot:120 Gfr:1d50a Gg:22d9 Gopf:1d53e GreaterEqual:2265 GreaterEqualLess:22db
GreaterFullEqual:2267 GreaterGreater:2aa2 GreaterLess:2277 GreaterSlantEqual:2a7e
GreaterTilde:2273 Gscr:1d4a2 Gt:226b HARDcy:42a Hacek:2c7 Hat:5e Hcirc:124 Hfr:210c
HilbertSpace:210b Hopf:210d HorizontalLine:2500 Hscr:210b Hstrok:126 HumpDownHump:224e
HumpEqual:224f IEcy:415 IJlig:132 IOcy:401 Iacute:cd Icirc:ce Icy:418 Idot:130 Ifr:2111 Igrave:cc
Im:2111 Imacr:12a ImaginaryI:2148 Implies:21d2 Int:222c Integral:222b Intersection:22c2
InvisibleComma:2063 InvisibleTimes:2062 Iogon:12e Iopf:1d540 Iota:399 Iscr:2110 Itilde:128
Iukcy:406 Iuml:cf Jcirc:134 Jcy:419 Jfr:1d50d Jopf:1d541 Jscr:1d4a5 Jsercy:408 Jukcy:404 KHcy:425
KJcy:40c Kappa:39a Kcedil:136 Kcy:41a Kfr:1d50e Kopf:1d542 Kscr:1d4a6 LJcy:409 LT:3c Lacute:139
Lambda:39b Lang:27ea Laplacetrf:2112 Larr:219e Lcaron:13d Lcedil:13b Lcy:41b LeftAngleBracket:27e8
LeftArrow:2190 LeftArrowBar:21e4 LeftArrowRightArrow:21c6 LeftCeiling:2308 LeftDoubleBracket:27e6
LeftDownTeeVector:2961 LeftDownVector:21c3 LeftDownVectorBar:2959 LeftFloor:230a
LeftRightArrow:2194 LeftRightVector:294e LeftTee:22a3 LeftTeeArrow:21a4 LeftTeeVector:295a
LeftTriangle:22b2 LeftTriangleBar:29cf LeftTriangleEqual:22b4 LeftUpDownVector:2951
LeftUpTeeVector:2960 LeftUpVector:21bf LeftUpVectorBar:2958 LeftVector:21bc LeftVectorBar:2952
Leftarrow:21d0 Leftrightarrow:21d4 LessEqualGreater:22da LessFullEqual:2266 LessGreater:2276
LessLess:2aa1 LessSlantEqual:2a7d LessTilde:2272 Lfr:1d50f Ll:22d8 Lleftarrow:21da Lmidot:13f
LongLeftArrow:27f5 LongLeftRightArrow:27f7 LongRightArrow:27f6 Longleftarrow:27f8
Longleftrightarrow:27fa Longrightarrow:27f9 Lopf:1d543 LowerLeftArrow:2199 LowerRightArrow:2198
Lscr:2112 Lsh:21b0 Lstrok:141 Lt:226a Map:2905 Mcy:41c MediumSpace:205f Mellintrf:2133 Mfr:1d510
MinusPlus:2213 Mopf:1d544 Mscr:2133 Mu:39c NJcy:40a Nacute:143 Ncaron:147 Ncedil:145 Ncy:41d
NegativeMediumSpace:200b NegativeThickSpace:200b NegativeThinSpace:200b NegativeVeryThinSpace:200b
NestedGreaterGreater:226b NestedLessLess:226a NewLine:a Nfr:1d511 NoBreak:2060 NonBreakingSpace:a0
Nopf:2115 Not:2aec NotCongruent:2262 NotCupCap:226d NotDoubleVerticalBar:2226 NotElement:2209
NotEqual:2260 NotEqualTilde:2242.338 NotExists:2204 NotGreater:226f NotGreaterEqual:2271
NotGreaterFullEqual:2267.338 NotGreaterGreater:226b.338 NotGreaterLess:2279
NotGreaterSlantEqual:2a7e.338 NotGreaterTilde:2275 NotHumpDownHump:224e.338 NotHumpEqual:224f.338
NotLeftTriangle:22ea NotLeftTriangleBar:29cf.338 NotLeftTriangleEqual:22ec NotLess:226e
NotLessEqual:2270 NotLessGreater:2278 NotLessLess:226a.338 NotLessSlantEqual:2a7d.338
NotLessTilde:2274 NotNestedGreaterGreater:2aa2.338 NotNestedLessLess:2aa1.338 NotPrecedes:2280
NotPrecedesEqual:2aaf.338 NotPrecedesSlantEqual:22e0 NotReverseElement:220c NotRightTriangle:22eb
NotRightTriangleBar:29d0.338 NotRightTriangleEqual:22ed NotSquareSubset:228f.338
NotSquareSubsetEqual:22e2 NotSquareSuperset:2290.338 NotSquareSupersetEqual:22e3
NotSubset:2282.20d2 NotSubsetEqual:2288 NotSucceeds:2281 NotSucceedsEqual:2ab0.338
NotSucceedsSlantEqual:22e1 NotSucceedsTilde:227f.338 NotSuperset:2283.20d2 NotSupersetEqual:2289
NotTilde:2241 NotTildeEqual:2244 NotTildeFullEqual:2247 NotTildeTilde:2249 NotVerticalBar:2224
Nscr:1d4a9 Ntilde:d1 Nu:39d OElig:152 Oacute:d3 Ocirc:d4 Ocy:41e Odblac:150 Ofr:1d512 Ograve:d2
Omacr:14c Omega:3a9 Omicron:39f Oopf:1d546 OpenCurlyDoubleQuote:201c OpenCurlyQuote:2018 Or:2a54
Oscr:1d4aa Oslash:d8 Otilde:d5 Otimes:2a37 Ouml:d6 OverBar:203e OverBrace:23de OverBracket:23b4
OverParenthesis:23dc PartialD:2202 Pcy:41f Pfr:1d513 Phi:3a6 Pi:3a0 PlusMinus:b1
Poincareplane:210c Popf:2119 Pr:2abb Precedes:227a PrecedesEqual:2aaf PrecedesSlantEqual:227c
PrecedesTilde:227e Prime:2033 Product:220f Proportion:2237 Proportional:221d Pscr:1d4ab Psi:3a8
QUOT:22 Qfr:1d514 Qopf:211a Qscr:1d4ac RBarr:2910 REG:ae Racute:154 Rang:27eb Rarr:21a0
Rarrtl:2916 Rcaron:158 Rcedil:156 Rcy:420 Re:211c ReverseElement:220b ReverseEquilibrium:21cb
ReverseUpEquilibrium:296f Rfr:211c Rho:3a1 RightAngleBracket:27e9 RightArrow:2192
RightArrowBar:21e5 RightArrowLeftArrow:21c4 RightCeiling:2309 RightDoubleBracket:27e7
RightDownTeeVector:295d RightDownVector:21c2 RightDownVectorBar:2955 RightFloor:230b RightTee:22a2
RightTeeArrow:21a6 RightTeeVector:295b RightTriangle:22b3 RightTriangleBar:29d0
RightTriangleEqual:22b5 RightUpDownVector:294f RightUpTeeVector:295c RightUpVector:21be
RightUpVectorBar:2954 RightVector:21c0 RightVectorBar:2953 Rightarrow:21d2 Ropf:211d
RoundImplies:2970 Rrightarrow:21db Rscr:211b Rsh:21b1 RuleDelayed:29f4 SHCHcy:429 SHcy:428
SOFTcy:42c Sacute:15a Sc:2abc Scaron:160 Scedil:15e Scirc:15c Scy:421 Sfr:1d516
ShortDownArrow:2193 ShortLeftArrow:2190 ShortRightArrow:2192 ShortUpArrow:2191 Sigma:3a3
SmallCircle:2218 Sopf:1d54a Sqrt:221a Square:25a1 SquareIntersection:2293 SquareSubset:228f
SquareSubsetEqual:2291 SquareSuperset:2290 SquareSupersetEqual:2292 SquareUnion:2294 Sscr:1d4ae
Star:22c6 Sub:22d0 Subset:22d0 SubsetEqual:2286 Succeeds:227b SucceedsEqual:2ab0
SucceedsSlantEqual:227d SucceedsTilde:227f SuchThat:220b Sum:2211 Sup:22d1 Superset:2283
SupersetEqual:2287 Supset:22d1 THORN:de TRADE:2122 TSHcy:40b TScy:426 Tab:9 Tau:3a4 Tcaron:164
Tcedil:162 Tcy:422 Tfr:1d517 Therefore:2234 Theta:398 ThickSpace:205f.200a ThinSpace:2009
Tilde:223c TildeEqual:2243 TildeFullEqual:2245 TildeTilde:2248 Topf:1d54b TripleDot:20db
Tscr:1d4af Tstrok:166 Uacute:da Uarr:219f Uarrocir:2949 Ubrcy:40e Ubreve:16c Ucirc:db Ucy:423
Udblac:170 Ufr:1d518 Ugrave:d9 Umacr:16a UnderBar:5f UnderBrace:23df UnderBracket:23b5
UnderParenthesis:23dd Union:22c3 UnionPlus:228e Uogon:172 Uopf:1d54c UpArrow:2191 UpArrowBar:2912
UpArrowDownArrow:21c5 UpDownArrow:2195 UpEquilibrium:296e UpTee:22a5 UpTeeArrow:21a5 Uparrow:21d1
Updownarrow:21d5 UpperLeftArrow:2196 UpperRightArrow:2197 Upsi:3d2 Upsilon:3a5 Uring:16e
Uscr:1d4b0 Utilde:168 Uuml:dc VDash:22ab Vbar:2aeb Vcy:412 Vdash:22a9 Vdashl:2ae6 Vee:22c1
Verbar:2016 Vert:2016 VerticalBar:2223 VerticalLine:7c VerticalSeparator:2758 VerticalTilde:2240
VeryThinSpace:200a Vfr:1d519 Vopf:1d54d Vscr:1d4b1 Vvdash:22aa Wcirc:174 Wedge:22c0 Wfr:1d51a
Wopf:1d54e Wscr:1d4b2 Xfr:1d51b Xi:39e Xopf:1d54f Xscr:1d4b3 YAcy:42f YIcy:407 YUcy:42e Yacute:dd
Ycirc:176 Ycy:42b Yfr:1d51c Yopf:1d550 Yscr:1d4b4 Yuml:178 ZHcy:416 Zacute:179 Zcaron:17d Zcy:417
Zdot:17b ZeroWidthSpace:200b Zeta:396 Zfr:2128 Zopf:2124 Zscr:1d4b5 aacute:e1 abreve:103 ac:223e
acE:223e.333 acd:223f acirc:e2 acute:b4 acy:430 aelig:e6 af:2061 afr:1d51e agrave:e0 alefsym:2135
aleph:2135 alpha:3b1 amacr:101 amalg:2a3f amp:26 and:2227 andand:2a55 andd:2a5c andslope:2a58
andv:2a5a ang:2220 ange:29a4 angle:2220 angmsd:2221 angmsdaa:29a8 angmsdab:29a9 angmsdac:29aa
angmsdad:29ab angmsdae:29ac angmsdaf:29ad angmsdag:29ae angmsdah:29af angrt:221f angrtvb:22be
angrtvbd:299d angsph:2222 angst:c5 angzarr:237c aogon:105 aopf:1d552 ap:2248 apE:2a70 apacir:2a6f
ape:224a apid:224b apos:27 approx:2248 approxeq:224a aring:e5 ascr:1d4b6 ast:2a asymp:2248
asympeq:224d atilde:e3 auml:e4 awconint:2233 awint:2a11 bNot:2aed backcong:224c backepsilon:3f6
backprime:2035 backsim:223d backsimeq:22cd barvee:22bd barwed:2305 barwedge:2305 bbrk:23b5
bbrktbrk:23b6 bcong:224c bcy:431 bdquo:201e becaus:2235 because:2235 bemptyv:29b0 bepsi:3f6
bernou:212c beta:3b2 beth:2136 between:226c bfr:1d51f bigcap:22c2 bigcirc:25ef bigcup:22c3
bigodot:2a00 bigoplus:2a01 bigotimes:2a02 bigsqcup:2a06 bigstar:2605 bigtriangledown:25bd
bigtriangleup:25b3 biguplus:2a04 bigvee:22c1 bigwedge:22c0 bkarow:290d blacklozenge:29eb
blacksquare:25aa blacktriangle:25b4 blacktriangledown:25be blacktriangleleft:25c2
blacktriangleright:25b8 blank:2423 blk12:2592 blk14:2591 blk34:2593 block:2588 bne:3d.20e5
bnequiv:2261.20e5 bnot:2310 bopf:1d553 bot:22a5 bottom:22a5 bowtie:22c8 boxDL:2557 boxDR:2554
boxDl:2556 boxDr:2553 boxH:2550 boxHD:2566 boxHU:2569 boxHd:2564 boxHu:2567 boxUL:255d boxUR:255a
boxUl:255c boxUr:2559 boxV:2551 boxVH:256c boxVL:2563 boxVR:2560 boxVh:256b boxVl:2562 boxVr:255f
boxbox:29c9 boxdL:2555 boxdR:2552 boxdl:2510 boxdr:250c boxh:2500 boxhD:2565 boxhU:2568 boxhd:252c
boxhu:2534 boxminus:229f boxplus:229e boxtimes:22a0 boxuL:255b boxuR:2558 boxul:2518 boxur:2514
boxv:2502 boxvH:256a boxvL:2561 boxvR:255e boxvh:253c boxvl:2524 boxvr:251c bprime:2035 breve:2d8
brvbar:a6 bscr:1d4b7 bsemi:204f bsim:223d bsime:22cd bsol:5c bsolb:29c5 bsolhsub:27c8 bull:2022
bullet:2022 bump:224e bumpE:2aae bumpe:224f bumpeq:224f cacute:107 cap:2229 capand:2a44
capbrcup:2a49 capcap:2a4b capcup:2a47 capdot:2a40 caps:2229.fe00 caret:2041 caron:2c7 ccaps:2a4d
ccaron:10d ccedil:e7 ccirc:109 ccups:2a4c ccupssm:2a50 cdot:10b cedil:b8 cemptyv:29b2 cent:a2
centerdot:b7 cfr:1d520 chcy:447 check:2713 checkmark:2713 chi:3c7 cir:25cb cirE:29c3 circ:2c6
circeq:2257 circlearrowleft:21ba circlearrowright:21bb circledR:ae circledS:24c8 circledast:229b
circledcirc:229a circleddash:229d cire:2257 cirfnint:2a10 cirmid:2aef cirscir:29c2 clubs:2663
clubsuit:2663 colon:3a colone:2254 coloneq:2254 comma:2c commat:40 comp:2201 compfn:2218
complement:2201 complexes:2102 cong:2245 congdot:2a6d conint:222e copf:1d554 coprod:2210 copy:a9
copysr:2117 crarr:21b5 cross:2717 cscr:1d4b8 csub:2acf csube:2ad1 csup:2ad0 csupe:2ad2 ctdot:22ef
cudarrl:2938 cudarrr:2935 cuepr:22de cuesc:22df cularr:21b6 cularrp:293d cup:222a cupbrcap:2a48
cupcap:2a46 cupcup:2a4a cupdot:228d cupor:2a45 cups:222a.fe00 curarr:21b7 curarrm:293c
curlyeqprec:22de curlyeqsucc:22df curlyvee:22ce curlywedge:22cf curren:a4 curvearrowleft:21b6
curvearrowright:21b7 cuvee:22ce cuwed:22cf cwconint:2232 cwint:2231 cylcty:232d dArr:21d3
dHar:2965 dagger:2020 daleth:2138 darr:2193 dash:2010 dashv:22a3 dbkarow:290f dblac:2dd dcaron:10f
dcy:434 dd:2146 ddagger:2021 ddarr:21ca ddotseq:2a77 deg:b0 delta:3b4 demptyv:29b1 dfisht:297f
dfr:1d521 dharl:21c3 dharr:21c2 diam:22c4 diamond:22c4 diamondsuit:2666 diams:2666 die:a8
digamma:3dd disin:22f2 div:f7 divide:f7 divideontimes:22c7 divonx:22c7 djcy:452 dlcorn:231e
dlcrop:230d dollar:24 dopf:1d555 dot:2d9 doteq:2250 doteqdot:2251 dotminus:2238 dotplus:2214
dotsquare:22a1 doublebarwedge:2306 downarrow:2193 downdownarrows:21ca downharpoonleft:21c3
downharpoonright:21c2 drbkarow:2910 drcorn:231f drcrop:230c dscr:1d4b9 dscy:455 dsol:29f6
dstrok:111 dtdot:22f1 dtri:25bf dtrif:25be duarr:21f5 duhar:296f dwangle:29a6 dzcy:45f
dzigrarr:27ff eDDot:2a77 eDot:2251 eacute:e9 easter:2a6e ecaron:11b ecir:2256 ecirc:ea ecolon:2255
ecy:44d edot:117 ee:2147 efDot:2252 efr:1d522 eg:2a9a egrave:e8 egs:2a96 egsdot:2a98 el:2a99
elinters:23e7 ell:2113 els:2a95 elsdot:2a97 emacr:113 empty:2205 emptyset:2205 emptyv:2205
emsp13:2004 emsp14:2005 emsp:2003 eng:14b ensp:2002 eogon:119 eopf:1d556 epar:22d5 eparsl:29e3
eplus:2a71 epsi:3b5 epsilon:3b5 epsiv:3f5 eqcirc:2256 eqcolon:2255 eqsim:2242 eqslantgtr:2a96
eqslantless:2a95 equals:3d equest:225f equiv:2261 equivDD:2a78 eqvparsl:29e5 erDot:2253 erarr:2971
escr:212f esdot:2250 esim:2242 eta:3b7 eth:f0 euml:eb euro:20ac excl:21 exist:2203
expectation:2130 exponentiale:2147 fallingdotseq:2252 fcy:444 female:2640 ffilig:fb03 fflig:fb00
ffllig:fb04 ffr:1d523 filig:fb01 fjlig:66.6a flat:266d fllig:fb02 fltns:25b1 fnof:192 fopf:1d557
forall:2200 fork:22d4 forkv:2ad9 fpartint:2a0d frac12:bd frac13:2153 frac14:bc frac15:2155
frac16:2159 frac18:215b frac23:2154 frac25:2156 frac34:be frac35:2157 frac38:215c frac45:2158
frac56:215a frac58:215d frac78:215e frasl:2044 frown:2322 fscr:1d4bb gE:2267 gEl:2a8c gacute:1f5
gamma:3b3 gammad:3dd gap:2a86 gbreve:11f gcirc:11d gcy:433 gdot:121 ge:2265 gel:22db geq:2265
geqq:2267 geqslant:2a7e ges:2a7e gescc:2aa9 gesdot:2a80 gesdoto:2a82 gesdotol:2a84 gesl:22db.fe00
gesles:2a94 gfr:1d524 gg:226b ggg:22d9 gimel:2137 gjcy:453 gl:2277 glE:2a92 gla:2aa5 glj:2aa4
gnE:2269 gnap:2a8a gnapprox:2a8a gne:2a88 gneq:2a88 gneqq:2269 gnsim:22e7 gopf:1d558 grave:60
gscr:210a gsim:2273 gsime:2a8e gsiml:2a90 gt:3e gtcc:2aa7 gtcir:2a7a gtdot:22d7 gtlPar:2995
gtquest:2a7c gtrapprox:2a86 gtrarr:2978 gtrdot:22d7 gtreqless:22db gtreqqless:2a8c gtrless:2277
gtrsim:2273 gvertneqq:2269.fe00 gvnE:2269.fe00 hArr:21d4 hairsp:200a half:bd hamilt:210b
hardcy:44a harr:2194 harrcir:2948 harrw:21ad hbar:210f hcirc:125 hearts:2665 heartsuit:2665
hellip:2026 hercon:22b9 hfr:1d525 hksearow:2925 hkswarow:2926 hoarr:21ff homtht:223b
hookleftarrow:21a9 hookrightarrow:21aa hopf:1d559 horbar:2015 hscr:1d4bd hslash:210f hstrok:127
hybull:2043 hyphen:2010 iacute:ed ic:2063 icirc:ee icy:438 iecy:435 iexcl:a1 iff:21d4 ifr:1d526
igrave:ec ii:2148 iiiint:2a0c iiint:222d iinfin:29dc iiota:2129 ijlig:133 imacr:12b image:2111
imagline:2110 imagpart:2111 imath:131 imof:22b7 imped:1b5 in:2208 incare:2105 infin:221e
infintie:29dd inodot:131 int:222b intcal:22ba integers:2124 intercal:22ba intlarhk:2a17
intprod:2a3c iocy:451 iogon:12f iopf:1d55a iota:3b9 iprod:2a3c iquest:bf iscr:1d4be isin:2208
isinE:22f9 isindot:22f5 isins:22f4 isinsv:22f3 isinv:2208 it:2062 itilde:129 iukcy:456 iuml:ef
jcirc:135 jcy:439 jfr:1d527 jmath:237 jopf:1d55b jscr:1d4bf jsercy:458 jukcy:454 kappa:3ba
kappav:3f0 kcedil:137 kcy:43a kfr:1d528 kgreen:138 khcy:445 kjcy:45c kopf:1d55c kscr:1d4c0
lAarr:21da lArr:21d0 lAtail:291b lBarr:290e lE:2266 lEg:2a8b lHar:2962 lacute:13a laemptyv:29b4
lagran:2112 lambda:3bb lang:27e8 langd:2991 langle:27e8 lap:2a85 laquo:ab larr:2190 larrb:21e4
larrbfs:291f larrfs:291d larrhk:21a9 larrlp:21ab larrpl:2939 larrsim:2973 larrtl:21a2 lat:2aab
latail:2919 late:2aad lates:2aad.fe00 lbarr:290c lbbrk:2772 lbrace:7b lbrack:5b lbrke:298b
lbrksld:298f lbrkslu:298d lcaron:13e lcedil:13c lceil:2308 lcub:7b lcy:43b ldca:2936 ldquo:201c
ldquor:201e ldrdhar:2967 ldrushar:294b ldsh:21b2 le:2264 leftarrow:2190 leftarrowtail:21a2
leftharpoondown:21bd leftharpoonup:21bc leftleftarrows:21c7 leftrightarrow:2194
leftrightarrows:21c6 leftrightharpoons:21cb leftrightsquigarrow:21ad leftthreetimes:22cb leg:22da
leq:2264 leqq:2266 leqslant:2a7d les:2a7d lescc:2aa8 lesdot:2a7f lesdoto:2a81 lesdotor:2a83
lesg:22da.fe00 lesges:2a93 lessapprox:2a85 lessdot:22d6 lesseqgtr:22da lesseqqgtr:2a8b
lessgtr:2276 lesssim:2272 lfisht:297c lfloor:230a lfr:1d529 lg:2276 lgE:2a91 lhard:21bd lharu:21bc
lharul:296a lhblk:2584 ljcy:459 ll:226a llarr:21c7 llcorner:231e llhard:296b lltri:25fa lmidot:140
lmoust:23b0 lmoustache:23b0 lnE:2268 lnap:2a89 lnapprox:2a89 lne:2a87 lneq:2a87 lneqq:2268
lnsim:22e6 loang:27ec loarr:21fd lobrk:27e6 longleftarrow:27f5 longleftrightarrow:27f7
longmapsto:27fc longrightarrow:27f6 looparrowleft:21ab looparrowright:21ac lopar:2985 lopf:1d55d
loplus:2a2d lotimes:2a34 lowast:2217 lowbar:5f loz:25ca lozenge:25ca lozf:29eb lpar:28 lparlt:2993
lrarr:21c6 lrcorner:231f lrhar:21cb lrhard:296d lrm:200e lrtri:22bf lsaquo:2039 lscr:1d4c1
lsh:21b0 lsim:2272 lsime:2a8d lsimg:2a8f lsqb:5b lsquo:2018 lsquor:201a lstrok:142 lt:3c ltcc:2aa6
ltcir:2a79 ltdot:22d6 lthree:22cb ltimes:22c9 ltlarr:2976 ltquest:2a7b ltrPar:2996 ltri:25c3
ltrie:22b4 ltrif:25c2 lurdshar:294a luruhar:2966 lvertneqq:2268.fe00 lvnE:2268.fe00 mDDot:223a
macr:af male:2642 malt:2720 maltese:2720 map:21a6 mapsto:21a6 mapstodown:21a7 mapstoleft:21a4
mapstoup:21a5 marker:25ae mcomma:2a29 mcy:43c mdash:2014 measuredangle:2221 mfr:1d52a mho:2127
micro:b5 mid:2223 midast:2a midcir:2af0 middot:b7 minus:2212 minusb:229f minusd:2238 minusdu:2a2a
mlcp:2adb mldr:2026 mnplus:2213 models:22a7 mopf:1d55e mp:2213 mscr:1d4c2 mstpos:223e mu:3bc
multimap:22b8 mumap:22b8 nGg:22d9.338 nGt:226b.20d2 nGtv:226b.338 nLeftarrow:21cd
nLeftrightarrow:21ce nLl:22d8.338 nLt:226a.20d2 nLtv:226a.338 nRightarrow:21cf nVDash:22af
nVdash:22ae nabla:2207 nacute:144 nang:2220.20d2 nap:2249 napE:2a70.338 napid:224b.338 napos:149
napprox:2249 natur:266e natural:266e naturals:2115 nbsp:a0 nbump:224e.338 nbumpe:224f.338
ncap:2a43 ncaron:148 ncedil:146 ncong:2247 ncongdot:2a6d.338 ncup:2a42 ncy:43d ndash:2013 ne:2260
neArr:21d7 nearhk:2924 nearr:2197 nearrow:2197 nedot:2250.338 nequiv:2262 nesear:2928
nesim:2242.338 nexist:2204 nexists:2204 nfr:1d52b ngE:2267.338 nge:2271 ngeq:2271 ngeqq:2267.338
ngeqslant:2a7e.338 nges:2a7e.338 ngsim:2275 ngt:226f ngtr:226f nhArr:21ce nharr:21ae nhpar:2af2
ni:220b nis:22fc nisd:22fa niv:220b njcy:45a nlArr:21cd nlE:2266.338 nlarr:219a nldr:2025 nle:2270
nleftarrow:219a nleftrightarrow:21ae nleq:2270 nleqq:2266.338 nleqslant:2a7d.338 nles:2a7d.338
nless:226e nlsim:2274 nlt:226e nltri:22ea nltrie:22ec nmid:2224 nopf:1d55f not:ac notin:2209
notinE:22f9.338 notindot:22f5.338 notinva:2209 notinvb:22f7 notinvc:22f6 notni:220c notniva:220c
notnivb:22fe notnivc:22fd npar:2226 nparallel:2226 nparsl:2afd.20e5 npart:2202.338 npolint:2a14
npr:2280 nprcue:22e0 npre:2aaf.338 nprec:2280 npreceq:2aaf.338 nrArr:21cf nrarr:219b
nrarrc:2933.338 nrarrw:219d.338 nrightarrow:219b nrtri:22eb nrtrie:22ed nsc:2281 nsccue:22e1
nsce:2ab0.338 nscr:1d4c3 nshortmid:2224 nshortparallel:2226 nsim:2241 nsime:2244 nsimeq:2244
nsmid:2224 nspar:2226 nsqsube:22e2 nsqsupe:22e3 nsub:2284 nsubE:2ac5.338 nsube:2288
nsubset:2282.20d2 nsubseteq:2288 nsubseteqq:2ac5.338 nsucc:2281 nsucceq:2ab0.338 nsup:2285
nsupE:2ac6.338 nsupe:2289 nsupset:2283.20d2 nsupseteq:2289 nsupseteqq:2ac6.338 ntgl:2279 ntilde:f1
ntlg:2278 ntriangleleft:22ea ntrianglelefteq:22ec ntriangleright:22eb ntrianglerighteq:22ed nu:3bd
num:23 numero:2116 numsp:2007 nvDash:22ad nvHarr:2904 nvap:224d.20d2 nvdash:22ac nvge:2265.20d2
nvgt:3e.20d2 nvinfin:29de nvlArr:2902 nvle:2264.20d2 nvlt:3c.20d2 nvltrie:22b4.20d2 nvrArr:2903
nvrtrie:22b5.20d2 nvsim:223c.20d2 nwArr:21d6 nwarhk:2923 nwarr:2196 nwarrow:2196 nwnear:2927
oS:24c8 oacute:f3 oast:229b ocir:229a ocirc:f4 ocy:43e odash:229d odblac:151 odiv:2a38 odot:2299
odsold:29bc oelig:153 ofcir:29bf ofr:1d52c ogon:2db ograve:f2 ogt:29c1 ohbar:29b5 ohm:3a9
oint:222e olarr:21ba olcir:29be olcross:29bb oline:203e olt:29c0 omacr:14d omega:3c9 omicron:3bf
omid:29b6 ominus:2296 oopf:1d560 opar:29b7 operp:29b9 oplus:2295 or:2228 orarr:21bb ord:2a5d
order:2134 orderof:2134 ordf:aa ordm:ba origof:22b6 oror:2a56 orslope:2a57 orv:2a5b oscr:2134
oslash:f8 osol:2298 otilde:f5 otimes:2297 otimesas:2a36 ouml:f6 ovbar:233d par:2225 para:b6
parallel:2225 parsim:2af3 parsl:2afd part:2202 pcy:43f percnt:25 period:2e permil:2030 perp:22a5
pertenk:2031 pfr:1d52d phi:3c6 phiv:3d5 phmmat:2133 phone:260e pi:3c0 pitchfork:22d4 piv:3d6
planck:210f planckh:210e plankv:210f plus:2b plusacir:2a23 plusb:229e pluscir:2a22 plusdo:2214
plusdu:2a25 pluse:2a72 plusmn:b1 plussim:2a26 plustwo:2a27 pm:b1 pointint:2a15 popf:1d561 pound:a3
pr:227a prE:2ab3 prap:2ab7 prcue:227c pre:2aaf prec:227a precapprox:2ab7 preccurlyeq:227c
preceq:2aaf precnapprox:2ab9 precneqq:2ab5 precnsim:22e8 precsim:227e prime:2032 primes:2119
prnE:2ab5 prnap:2ab9 prnsim:22e8 prod:220f profalar:232e profline:2312 profsurf:2313 prop:221d
propto:221d prsim:227e prurel:22b0 pscr:1d4c5 psi:3c8 puncsp:2008 qfr:1d52e qint:2a0c qopf:1d562
qprime:2057 qscr:1d4c6 quaternions:210d quatint:2a16 quest:3f questeq:225f quot:22 rAarr:21db
rArr:21d2 rAtail:291c rBarr:290f rHar:2964 race:223d.331 racute:155 radic:221a raemptyv:29b3
rang:27e9 rangd:2992 range:29a5 rangle:27e9 raquo:bb rarr:2192 rarrap:2975 rarrb:21e5 rarrbfs:2920
rarrc:2933 rarrfs:291e rarrhk:21aa rarrlp:21ac rarrpl:2945 rarrsim:2974 rarrtl:21a3 rarrw:219d
ratail:291a ratio:2236 rationals:211a rbarr:290d rbbrk:2773 rbrace:7d rbrack:5d rbrke:298c
rbrksld:298e rbrkslu:2990 rcaron:159 rcedil:157 rceil:2309 rcub:7d rcy:440 rdca:2937 rdldhar:2969
rdquo:201d rdquor:201d rdsh:21b3 real:211c realine:211b realpart:211c reals:211d rect:25ad reg:ae
rfisht:297d rfloor:230b rfr:1d52f rhard:21c1 rharu:21c0 rharul:296c rho:3c1 rhov:3f1
rightarrow:2192 rightarrowtail:21a3 rightharpoondown:21c1 rightharpoonup:21c0 rightleftarrows:21c4
rightleftharpoons:21cc rightrightarrows:21c9 rightsquigarrow:219d rightthreetimes:22cc ring:2da
risingdotseq:2253 rlarr:21c4 rlhar:21cc rlm:200f rmoust:23b1 rmoustache:23b1 rnmid:2aee roang:27ed
roarr:21fe robrk:27e7 ropar:2986 ropf:1d563 roplus:2a2e rotimes:2a35 rpar:29 rpargt:2994
rppolint:2a12 rrarr:21c9 rsaquo:203a rscr:1d4c7 rsh:21b1 rsqb:5d rsquo:2019 rsquor:2019
rthree:22cc rtimes:22ca rtri:25b9 rtrie:22b5 rtrif:25b8 rtriltri:29ce ruluhar:2968 rx:211e
sacute:15b sbquo:201a sc:227b scE:2ab4 scap:2ab8 scaron:161 sccue:227d sce:2ab0 scedil:15f
scirc:15d scnE:2ab6 scnap:2aba scnsim:22e9 scpolint:2a13 scsim:227f scy:441 sdot:22c5 sdotb:22a1
sdote:2a66 seArr:21d8 searhk:2925 searr:2198 searrow:2198 sect:a7 semi:3b seswar:2929
setminus:2216 setmn:2216 sext:2736 sfr:1d530 sfrown:2322 sharp:266f shchcy:449 shcy:448
shortmid:2223 shortparallel:2225 shy:ad sigma:3c3 sigmaf:3c2 sigmav:3c2 sim:223c simdot:2a6a
sime:2243 simeq:2243 simg:2a9e simgE:2aa0 siml:2a9d simlE:2a9f simne:2246 simplus:2a24
simrarr:2972 slarr:2190 smallsetminus:2216 smashp:2a33 smeparsl:29e4 smid:2223 smile:2323 smt:2aaa
smte:2aac smtes:2aac.fe00 softcy:44c sol:2f solb:29c4 solbar:233f sopf:1d564 spades:2660
spadesuit:2660 spar:2225 sqcap:2293 sqcaps:2293.fe00 sqcup:2294 sqcups:2294.fe00 sqsub:228f
sqsube:2291 sqsubset:228f sqsubseteq:2291 sqsup:2290 sqsupe:2292 sqsupset:2290 sqsupseteq:2292
squ:25a1 square:25a1 squarf:25aa squf:25aa srarr:2192 sscr:1d4c8 ssetmn:2216 ssmile:2323
sstarf:22c6 star:2606 starf:2605 straightepsilon:3f5 straightphi:3d5 strns:af sub:2282 subE:2ac5
subdot:2abd sube:2286 subedot:2ac3 submult:2ac1 subnE:2acb subne:228a subplus:2abf subrarr:2979
subset:2282 subseteq:2286 subseteqq:2ac5 subsetneq:228a subsetneqq:2acb subsim:2ac7 subsub:2ad5
subsup:2ad3 succ:227b succapprox:2ab8 succcurlyeq:227d succeq:2ab0 succnapprox:2aba succneqq:2ab6
succnsim:22e9 succsim:227f sum:2211 sung:266a sup1:b9 sup2:b2 sup3:b3 sup:2283 supE:2ac6
supdot:2abe supdsub:2ad8 supe:2287 supedot:2ac4 suphsol:27c9 suphsub:2ad7 suplarr:297b
supmult:2ac2 supnE:2acc supne:228b supplus:2ac0 supset:2283 supseteq:2287 supseteqq:2ac6
supsetneq:228b supsetneqq:2acc supsim:2ac8 supsub:2ad4 supsup:2ad6 swArr:21d9 swarhk:2926
swarr:2199 swarrow:2199 swnwar:292a szlig:df target:2316 tau:3c4 tbrk:23b4 tcaron:165 tcedil:163
tcy:442 tdot:20db telrec:2315 tfr:1d531 there4:2234 therefore:2234 theta:3b8 thetasym:3d1
thetav:3d1 thickapprox:2248 thicksim:223c thinsp:2009 thkap:2248 thksim:223c thorn:fe tilde:2dc
times:d7 timesb:22a0 timesbar:2a31 timesd:2a30 tint:222d toea:2928 top:22a4 topbot:2336
topcir:2af1 topf:1d565 topfork:2ada tosa:2929 tprime:2034 trade:2122 triangle:25b5
triangledown:25bf triangleleft:25c3 trianglelefteq:22b4 triangleq:225c triangleright:25b9
trianglerighteq:22b5 tridot:25ec trie:225c triminus:2a3a triplus:2a39 trisb:29cd tritime:2a3b
trpezium:23e2 tscr:1d4c9 tscy:446 tshcy:45b tstrok:167 twixt:226c twoheadleftarrow:219e
twoheadrightarrow:21a0 uArr:21d1 uHar:2963 uacute:fa uarr:2191 ubrcy:45e ubreve:16d ucirc:fb
ucy:443 udarr:21c5 udblac:171 udhar:296e ufisht:297e ufr:1d532 ugrave:f9 uharl:21bf uharr:21be
uhblk:2580 ulcorn:231c ulcorner:231c ulcrop:230f ultri:25f8 umacr:16b uml:a8 uogon:173 uopf:1d566
uparrow:2191 updownarrow:2195 upharpoonleft:21bf upharpoonright:21be uplus:228e upsi:3c5 upsih:3d2
upsilon:3c5 upuparrows:21c8 urcorn:231d urcorner:231d urcrop:230e uring:16f urtri:25f9 uscr:1d4ca
utdot:22f0 utilde:169 utri:25b5 utrif:25b4 uuarr:21c8 uuml:fc uwangle:29a7 vArr:21d5 vBar:2ae8
vBarv:2ae9 vDash:22a8 vangrt:299c varepsilon:3f5 varkappa:3f0 varnothing:2205 varphi:3d5 varpi:3d6
varpropto:221d varr:2195 varrho:3f1 varsigma:3c2 varsubsetneq:228a.fe00 varsubsetneqq:2acb.fe00
varsupsetneq:228b.fe00 varsupsetneqq:2acc.fe00 vartheta:3d1 vartriangleleft:22b2
vartriangleright:22b3 vcy:432 vdash:22a2 vee:2228 veebar:22bb veeeq:225a vellip:22ee verbar:7c
vert:7c vfr:1d533 vltri:22b2 vnsub:2282.20d2 vnsup:2283.20d2 vopf:1d567 vprop:221d vrtri:22b3
vscr:1d4cb vsubnE:2acb.fe00 vsubne:228a.fe00 vsupnE:2acc.fe00 vsupne:228b.fe00 vzigzag:299a
wcirc:175 wedbar:2a5f wedge:2227 wedgeq:2259 weierp:2118 wfr:1d534 wopf:1d568 wp:2118 wr:2240
wreath:2240 wscr:1d4cc xcap:22c2 xcirc:25ef xcup:22c3 xdtri:25bd xfr:1d535 xhArr:27fa xharr:27f7
xi:3be xlArr:27f8 xlarr:27f5 xmap:27fc xnis:22fb xodot:2a00 xopf:1d569 xoplus:2a01 xotime:2a02
xrArr:27f9 xrarr:27f6 xscr:1d4cd xsqcup:2a06 xuplus:2a04 xutri:25b3 xvee:22c1 xwedge:22c0
yacute:fd yacy:44f ycirc:177 ycy:44b yen:a5 yfr:1d536 yicy:457 yopf:1d56a yscr:1d4ce yucy:44e
yuml:ff zacute:17a zcaron:17e zcy:437 zdot:17c zeetrf:2128 zeta:3b6 zfr:1d537 zhcy:436
zigrarr:21dd zopf:1d56b zscr:1d4cf zwj:200d zwnj:200c
`;
