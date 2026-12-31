// CommonMark 0.31.2, imported as std:markdown: markdownToHtml renders a document to HTML as the
// reference implementation, commonmark.js, does. Unless `html` is set, raw HTML in the input is
// read as text, so it is written escaped, and links to javascript:, vbscript:, file: and non-image
// data: URLs lose their destination: untrusted Markdown gives inert HTML by default.

export type MarkdownOptions = {
  html?: boolean;
  headingIds?: boolean;
  headingAnchors?: boolean;
  highlight?: boolean;
};

export type Heading = {
  level: i64;
  text: string;
  id: string;
};

export type MarkdownResult = {
  html: string;
  headings: Heading[];
};

export function markdownToHtml(
  text: string,
  options: MarkdownOptions = {},
): string {
  const anchors = options.headingAnchors === true;
  const ids = options.headingIds === true || anchors;
  let md = new Markdown(
    options.html === true,
    ids,
    anchors,
    options.highlight === true,
  );
  md.parse(text);
  return md.render();
}

export function renderMarkdown(
  text: string,
  options: MarkdownOptions = {},
): MarkdownResult {
  const anchors = options.headingAnchors === true;
  const ids = options.headingIds !== false || anchors;
  let md = new Markdown(
    options.html === true,
    ids,
    anchors,
    options.highlight !== false,
  );
  md.parse(text);
  const html = md.render();
  return { html, headings: md.headings };
}

export function tableOfContents(
  text: string,
  options: MarkdownOptions = {},
): Heading[] {
  let md = new Markdown(options.html === true, true, false, false);
  md.parse(text);
  return md.headings;
}

type LinkRef = { dest: string; title: string };

type ListMarker = {
  ordered: boolean;
  bullet: string;
  start: i64;
  delimiter: string;
  padding: i64;
  markerOffset: i64;
};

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
  headingId: string = "";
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

  constructor(
    ch: string,
    count: i64,
    node: usize,
    prev: usize,
    canOpen: boolean,
    canClose: boolean,
  ) {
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

  constructor(
    node: usize,
    prev: usize,
    prevDelim: usize,
    index: i64,
    image: boolean,
  ) {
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
  headingIds: boolean;
  headingAnchors: boolean;
  highlight: boolean;
  headings: Heading[] = [];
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
  noBackticks: Set<i64> = new Set<i64>();
  noCloseAngle: boolean = false;
  noCloseDouble: boolean = false;
  noCloseSingle: boolean = false;
  noCloseParen: boolean = false;
  thematicFail: i64 = -1;
  out: string = "";
  lastOut: string = "\n";
  disableTags: i64 = 0;

  constructor(
    html: boolean,
    headingIds: boolean = false,
    headingAnchors: boolean = false,
    highlight: boolean = false,
  ) {
    this.html = html;
    this.headingIds = headingIds;
    this.headingAnchors = headingAnchors;
    this.highlight = highlight;
    this.nodes.push(new MdNode("none"));
    this.nodes.push(new MdNode("document"));
  }

  parse(this: Mut<this>, text: string): void {
    let src = text.includes("\r")
      ? text.replaceAll("\r\n", "\n").replaceAll("\r", "\n")
      : text;
    if (src.includes("\u0000")) src = src.replaceAll("\u0000", "�");
    const lines = src.split("\n");
    let count = lines.length as i64;
    if (src.endsWith("\n")) count -= 1;
    for (let i: i64 = 0; i < count; i++) this.incorporate(lines[i as usize]!);
    while (this.tip !== 0) this.finalize(this.tip, count);
    const total = this.nodes.length;
    for (let i: usize = 2; i < total; i++) {
      const kind = this.nodes[i]!.kind;
      if (
        (kind === "paragraph" || kind === "heading") &&
        this.nodes[i]!.parent !== 0
      )
        this.inlines(i);
    }
    if (this.headingIds) this.collectHeadings();
  }

  private collectHeadings(this: Mut<this>): void {
    let used = new Set<string>();
    let counts = new Map<string, i64>();
    let stack: usize[] = [DOC];
    while (stack.length > 0) {
      const n = stack.pop()!;
      if (this.kindOf(n) === "heading") {
        const text = this.headingPlainText(n);
        const base = slugifyHeading(text);
        let id = base.clone();
        if (used.has(id)) {
          let seq = counts.get(base) ?? 0;
          while (true) {
            seq += 1;
            const candidate = base + "-" + String(seq);
            if (!used.has(candidate)) {
              id = candidate;
              counts.set(base.clone(), seq);
              break;
            }
          }
        }
        used.add(id.clone());
        this.nodes[n]!.headingId = id.clone();
        this.headings.push({ level: this.nodes[n]!.level, text, id });
        continue;
      }
      let c = this.nodes[n]!.last;
      while (c !== 0) {
        stack.push(c);
        c = this.nodes[c]!.prev;
      }
    }
  }

  private headingPlainText(heading: usize): string {
    let out = "";
    let stack: usize[] = [];
    let c = this.nodes[heading]!.last;
    while (c !== 0) {
      stack.push(c);
      c = this.nodes[c]!.prev;
    }
    while (stack.length > 0) {
      const n = stack.pop()!;
      const kind = this.kindOf(n);
      if (kind === "text" || kind === "code") {
        out += this.nodes[n]!.literal;
      } else if (kind === "softbreak" || kind === "linebreak") {
        out += " ";
      } else if (kind !== "html_inline") {
        let child = this.nodes[n]!.last;
        while (child !== 0) {
          stack.push(child);
          child = this.nodes[child]!.prev;
        }
      }
    }
    return trimMd(out);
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
    this.thematicFail = -1;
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
    let matchedLeaf =
      this.kindOf(container) !== "paragraph" &&
      acceptsLines(this.kindOf(container));
    while (!matchedLeaf) {
      this.findNextNonspace();
      if (
        !this.indented &&
        !maybeSpecial(this.line.charAt(this.nextNonspace))
      ) {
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
    if (
      !this.allClosed &&
      !this.blank &&
      this.kindOf(this.tip) === "paragraph"
    ) {
      this.addLine();
      return;
    }
    this.closeUnmatched();
    const t = this.kindOf(container);
    if (acceptsLines(t)) {
      this.addLine();
      const ht = this.nodes[container]!.htmlType;
      if (
        t === "html_block" &&
        ht >= 1 &&
        ht <= 5 &&
        htmlBlockCloses(ht, this.line.slice(this.offset))
      )
        this.finalize(container, this.lineNumber);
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
    while (!canContain(this.kindOf(this.tip), kind))
      this.finalize(this.tip, this.lineNumber - 1);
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
      if (this.indented || this.line.charAt(this.nextNonspace) !== ">")
        return 1;
      this.advanceNextNonspace();
      this.advanceOffset(1, false);
      if (isSpaceOrTab(this.line.charAt(this.offset)))
        this.advanceOffset(1, true);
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
      const run = closingFence(
        this.line.slice(this.nextNonspace),
        this.nodes[c]!.fenceChar,
      );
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
    const first = this.line.charAt(this.nextNonspace);
    if (!this.indented) {
      if (first === ">") {
        this.advanceNextNonspace();
        this.advanceOffset(1, false);
        if (isSpaceOrTab(this.line.charAt(this.offset)))
          this.advanceOffset(1, true);
        this.closeUnmatched();
        this.addChild("block_quote");
        return 1;
      }
      if (first === "#") {
        const r = this.atxHeading(this.line.slice(this.nextNonspace));
        if (r !== 0) return r;
      }
      if (first === "`" || first === "~") {
        const run = openingFence(this.line.slice(this.nextNonspace));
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
        const rest = this.line.slice(this.nextNonspace);
        const lazy =
          !this.allClosed &&
          !this.blank &&
          this.kindOf(this.tip) === "paragraph";
        for (let t: i64 = 1; t <= 7; t++) {
          if (
            htmlBlockOpens(t, rest) &&
            (t < 7 || (this.kindOf(container) !== "paragraph" && !lazy))
          ) {
            this.closeUnmatched();
            const n = this.addChild("html_block");
            this.nodes[n]!.htmlType = t;
            return 2;
          }
        }
      }
      if (
        (first === "=" || first === "-") &&
        this.kindOf(container) === "paragraph" &&
        isSetextLine(this.line.slice(this.nextNonspace))
      ) {
        if (this.setextHeading(container, first)) return 2;
      }
      if (
        (first === "*" || first === "_" || first === "-") &&
        this.thematicFail <= this.nextNonspace
      ) {
        const bad = thematicBreakFail(this.line, this.nextNonspace);
        if (bad === -1) {
          this.closeUnmatched();
          this.addChild("thematic_break");
          this.advanceOffset(len(this.line) - this.offset, false);
          return 2;
        }
        if (bad >= 0) this.thematicFail = bad;
      }
    }
    if (!this.indented || this.kindOf(container) === "list") {
      const m = this.listMarker(container);
      if (m !== null) {
        this.closeUnmatched();
        const tip = this.tip;
        if (
          this.kindOf(tip) !== "list" ||
          this.nodes[tip]!.ordered !== m.ordered ||
          this.nodes[tip]!.bullet !== m.bullet ||
          this.nodes[tip]!.delimiter !== m.delimiter
        ) {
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
    const base = this.nextNonspace;
    const first = this.line.charAt(base);
    let m: ListMarker = {
      ordered: false,
      bullet: "",
      start: 0,
      delimiter: "",
      padding: 0,
      markerOffset: this.indent,
    };
    let markerLength: i64 = 1;
    if (first === "*" || first === "+" || first === "-") {
      m.bullet = first;
    } else {
      let digits: i64 = 0;
      while (digits < 10 && isDigit(this.line.charAt(base + digits)))
        digits += 1;
      const d = this.line.charAt(base + digits);
      if (digits === 0 || digits > 9 || (d !== "." && d !== ")")) return null;
      const start = parseInt(this.line.slice(base, base + digits), 10) ?? 0;
      if (this.kindOf(container) === "paragraph" && start !== 1) return null;
      m.ordered = true;
      m.start = start;
      m.delimiter = d;
      markerLength = digits + 1;
    }
    const after = this.line.charAt(base + markerLength);
    if (after !== "" && !isSpaceOrTab(after)) return null;
    if (this.kindOf(container) === "paragraph") {
      let k = base + markerLength;
      const n = len(this.line);
      while (k < n && isSpaceOrTab(this.line.charAt(k))) k += 1;
      if (k === n) return null;
    }
    this.advanceNextNonspace();
    this.advanceOffset(markerLength, true);
    const spacesStartCol = this.column;
    const spacesStartOffset = this.offset;
    while (true) {
      this.advanceOffset(1, true);
      if (!(
        this.column - spacesStartCol < 5 &&
        isSpaceOrTab(this.line.charAt(this.offset))
      ))
        break;
    }
    const blankItem = this.line.charAt(this.offset) === "";
    const spaces = this.column - spacesStartCol;
    if (spaces >= 5 || spaces < 1 || blankItem) {
      m.padding = markerLength + 1;
      this.column = spacesStartCol;
      this.offset = spacesStartOffset;
      if (isSpaceOrTab(this.line.charAt(this.offset)))
        this.advanceOffset(1, true);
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
      this.nodes[block]!.literal = withoutTrailingBlankLines(
        this.nodes[block]!.content,
      );
    } else if (kind === "list") {
      this.finalizeList(block);
    } else if (kind === "item") {
      const last = this.nodes[block]!.last;
      this.nodes[block]!.endLine =
        last !== 0 ? this.nodes[last]!.endLine : this.nodes[block]!.startLine;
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
    this.nodes[block]!.endLine =
      this.nodes[block]!.startLine + (lines.length as i64) - 1;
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
    return (
      next !== 0 && this.nodes[n]!.endLine !== this.nodes[next]!.startLine - 1
    );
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
    this.noBackticks = new Set<i64>();
    this.noCloseAngle = false;
    this.noCloseDouble = false;
    this.noCloseSingle = false;
    this.noCloseParen = false;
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
      if (!this.autolink(block) && !this.htmlTag(block))
        this.literalChar(block);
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
    while (this.pos < n && !SPECIAL.includes(this.subject.charAt(this.pos)))
      this.pos += 1;
    this.text(block, this.subject.slice(start, this.pos));
  }

  // A line ending: two or more spaces before it make a hard break, otherwise a soft one.
  private newline(this: Mut<this>, block: usize): void {
    this.pos += 1;
    const last = this.nodes[block]!.last;
    let hard = false;
    if (
      last !== 0 &&
      this.kindOf(last) === "text" &&
      this.nodes[last]!.literal.endsWith(" ")
    ) {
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
    if (this.noBackticks.has(ticks)) {
      this.text(block, s.slice(start, open));
      this.pos = open;
      return;
    }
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
        if (
          contents.length > 0 &&
          contents.startsWith(" ") &&
          contents.endsWith(" ") &&
          !isAllSpaces(contents)
        )
          contents = contents.slice(1, -1);
        const code = this.node("code");
        this.nodes[code]!.literal = contents;
        this.append(block, code);
        this.pos = i;
        return;
      }
    }
    this.noBackticks.add(ticks);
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
    const after =
      end >= len(s) ? 10 : ((s.codePointAt(end as usize) ?? 10) as i64);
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
      this.delims.push(
        new Delim(ch, end - start, node, this.delimTop, canOpen, canClose),
      );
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
    while (closer !== 0 && this.delims[closer]!.prev !== bottom)
      closer = this.delims[closer]!.prev;
    while (closer !== 0) {
      if (!this.delims[closer]!.canClose) {
        closer = this.delims[closer]!.next;
        continue;
      }
      const ch = this.delims[closer]!.ch;
      const closerOrig = this.delims[closer]!.orig;
      const closerOpens = this.delims[closer]!.canOpen;
      const slot = ((ch === "_" ? 0 : 6) +
        (closerOpens ? 3 : 0) +
        (closerOrig % 3)) as usize;
      let opener = this.delims[closer]!.prev;
      let found = false;
      while (
        opener !== 0 &&
        opener !== bottom &&
        opener !== openersBottom[slot]!
      ) {
        const o = this.delims[opener]!.orig;
        const odd =
          (closerOpens || this.delims[opener]!.canClose) &&
          closerOrig % 3 !== 0 &&
          (o + closerOrig) % 3 === 0;
        if (
          this.delims[opener]!.ch === ch &&
          this.delims[opener]!.canOpen &&
          !odd
        ) {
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
    while (this.delimTop !== 0 && this.delimTop !== bottom)
      this.removeDelim(this.delimTop);
  }

  // Wraps what lies between a matched opener and closer in emph or strong, giving the closer to
  // carry on from.
  private emphasis(this: Mut<this>, opener: usize, closer: usize): usize {
    const use: i64 =
      this.delims[closer]!.count >= 2 && this.delims[opener]!.count >= 2
        ? 2
        : 1;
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
    if (this.bracketTop !== 0)
      this.brackets[this.bracketTop]!.bracketAfter = true;
    this.brackets.push(
      new Bracket(node, this.bracketTop, this.delimTop, index, image),
    );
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
    if (found === null && this.refs.size > 0) {
      const beforeLabel = this.pos;
      const n = this.linkLabel();
      let label = "";
      if (n > 2) label = this.subject.slice(beforeLabel, beforeLabel + n);
      else if (!this.brackets[opener]!.bracketAfter)
        label = this.subject.slice(this.brackets[opener]!.index, startpos);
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
      if (isWhitespaceChar(this.subject.charAt(this.pos - 1)))
        title = this.linkTitle() ?? "";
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
      if (this.noCloseAngle) return null;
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
      this.noCloseAngle = true;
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
        if (parens > 32) return null;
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
    if (open !== '"' && open !== "'" && open !== "(") return null;
    if (
      (open === '"' && this.noCloseDouble) ||
      (open === "'" && this.noCloseSingle) ||
      (open === "(" && this.noCloseParen)
    )
      return null;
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
    if (open === '"') this.noCloseDouble = true;
    else if (open === "'") this.noCloseSingle = true;
    else this.noCloseParen = true;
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
    if (!this.refs.has(label))
      this.refs.set(label, { dest: dest!, title: title! });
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

  private walk(this: Mut<this>, root: usize): void {
    let stack: usize[] = [root];
    let leaving: boolean[] = [false];
    while (stack.length > 0) {
      const n = stack.pop()!;
      const out = leaving.pop()!;
      if (out) {
        this.exit(n);
        continue;
      }
      this.enter(n);
      stack.push(n);
      leaving.push(true);
      let c = this.nodes[n]!.last;
      while (c !== 0) {
        stack.push(c);
        leaving.push(false);
        c = this.nodes[c]!.prev;
      }
    }
  }

  private inTightList(n: usize): boolean {
    const parent = this.nodes[n]!.parent;
    const grand = parent === 0 ? 0 : this.nodes[parent]!.parent;
    return (
      grand !== 0 && this.kindOf(grand) === "list" && this.nodes[grand]!.tight
    );
  }

  private enter(this: Mut<this>, n: usize): void {
    const kind = this.kindOf(n);
    if (kind === "text") {
      this.lit(escapeMarkup(this.nodes[n]!.literal));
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
      this.lit(escapeMarkup(this.nodes[n]!.literal));
      this.tag("/code");
    } else if (kind === "html_inline") {
      this.lit(this.nodes[n]!.literal);
    } else if (kind === "link") {
      const dest = this.nodes[n]!.dest;
      let attrs =
        this.html || !unsafeUrl(dest) ? ` href="${escapeMarkup(dest)}"` : "";
      if (this.nodes[n]!.title !== "")
        attrs += ` title="${escapeMarkup(this.nodes[n]!.title)}"`;
      this.tag("a" + attrs);
    } else if (kind === "image") {
      if (this.disableTags === 0) {
        const dest = this.nodes[n]!.dest;
        this.lit(
          `<img src="${this.html || !unsafeUrl(dest) ? escapeMarkup(dest) : ""}" alt="`,
        );
      }
      this.disableTags += 1;
    } else if (kind === "paragraph") {
      if (!this.inTightList(n)) {
        this.cr();
        this.tag("p");
      }
    } else if (kind === "heading") {
      this.cr();
      if (this.headingIds) {
        this.tag(
          `h${this.nodes[n]!.level} id="${escapeMarkup(this.nodes[n]!.headingId)}"`,
        );
      } else {
        this.tag(`h${this.nodes[n]!.level}`);
      }
    } else if (kind === "code_block") {
      const word = firstWord(this.nodes[n]!.info);
      this.cr();
      this.tag("pre");
      this.tag(
        word === "" ? "code" : `code class="language-${escapeMarkup(word)}"`,
      );
      if (this.highlight && word !== "") {
        this.lit(highlightCode(this.nodes[n]!.literal, word));
      } else {
        this.lit(escapeMarkup(this.nodes[n]!.literal));
      }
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
      this.tag(
        this.nodes[n]!.ordered
          ? start !== 1
            ? `ol start="${start}"`
            : "ol"
          : "ul",
      );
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
        if (title !== "") this.lit(`" title="${escapeMarkup(title)}`);
        this.lit('" />');
      }
    } else if (kind === "paragraph") {
      if (!this.inTightList(n)) {
        this.tag("/p");
        this.cr();
      }
    } else if (kind === "heading") {
      if (this.headingAnchors) {
        this.lit(
          ` <a class="heading-anchor" href="#${escapeMarkup(this.nodes[n]!.headingId)}" aria-hidden="true">#</a>`,
        );
      }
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

const EMAIL_AUTOLINK =
  /^[a-zA-Z0-9.!#$%&'*+\/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$/;
const URI_AUTOLINK = /^[A-Za-z][A-Za-z0-9.+-]{1,31}:[^<>\x00-\x20]*$/;

// CommonMark's raw HTML: an open or closing tag, a comment, a processing instruction, a
// declaration or a CDATA section.
const HTML_TAG =
  /^(?:<[A-Za-z][A-Za-z0-9-]*(?:[ \t\n]+[a-zA-Z_:][a-zA-Z0-9:._-]*(?:[ \t\n]*=[ \t\n]*(?:[^"'=<>`\x00-\x20]+|'[^']*'|"[^"]*"))?)*[ \t\n]*\/?>|<\/[A-Za-z][A-Za-z0-9-]*[ \t\n]*>|<!-->|<!--->|<!--[\s\S]*?-->|<\?[\s\S]*?\?>|<![A-Za-z][^>]*>|<!\[CDATA\[[\s\S]*?\]\]>)/;

const HTML_BLOCK_6 =
  /^<\/?(?:address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)(?:[ \t]|\/?>|$)/i;
const HTML_BLOCK_7 =
  /^(?:<[A-Za-z][A-Za-z0-9-]*(?:[ \t]+[a-zA-Z_:][a-zA-Z0-9:._-]*(?:[ \t]*=[ \t]*(?:[^"'=<>`\x00-\x20]+|'[^']*'|"[^"]*"))?)*[ \t]*\/?>|<\/[A-Za-z][A-Za-z0-9-]*[ \t]*>)[ \t]*$/;

function acceptsLines(kind: string): boolean {
  return kind === "paragraph" || kind === "code_block" || kind === "html_block";
}

function canContain(parent: string, child: string): boolean {
  if (parent === "document" || parent === "block_quote" || parent === "item")
    return child !== "item";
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
  return (
    c === " " ||
    c === "\t" ||
    c === "\n" ||
    c === "\u000B" ||
    c === "\u000C" ||
    c === "\r"
  );
}

function isBlank(s: string): boolean {
  const n = len(s);
  for (let i: i64 = 0; i < n; i++)
    if (!isWhitespaceChar(s.charAt(i))) return false;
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

// -1 when `s` from `from` is a thematic break; -2 when it fails only due to count; otherwise the
// index of the first character that rules out a thematic break starting before it.
function thematicBreakFail(s: string, from: i64): i64 {
  const c = s.charAt(from);
  if (c !== "*" && c !== "_" && c !== "-") return -2;
  let count: i64 = 0;
  const n = len(s);
  for (let i = from; i < n; i++) {
    const d = s.charAt(i);
    if (d === c) count += 1;
    else if (!isSpaceOrTab(d)) return i;
  }
  return count >= 3 ? -1 : -2;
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
        const after = lower.charAt((name.length as i64) + 1);
        if (after === "" || after === ">" || isWhitespaceChar(after))
          return true;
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
    return (
      lower.includes("</script>") ||
      lower.includes("</pre>") ||
      lower.includes("</textarea>") ||
      lower.includes("</style>")
    );
  }
  if (t === 2) return s.includes("-->");
  if (t === 3) return s.includes("?>");
  if (t === 4) return s.includes(">");
  return s.includes("]]>");
}

function isEscapable(c: string): boolean {
  return c !== "" && "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".includes(c);
}

function isUnicodeSpace(cp: i64): boolean {
  return (
    cp === 9 ||
    cp === 10 ||
    cp === 12 ||
    cp === 13 ||
    cp === 32 ||
    cp === 0xa0 ||
    cp === 0x1680 ||
    (cp >= 0x2000 && cp <= 0x200a) ||
    cp === 0x202f ||
    cp === 0x205f ||
    cp === 0x3000
  );
}

// CommonMark 0.31's Unicode punctuation: General_Category P or S.
function isPunctuation(cp: i64): boolean {
  if (cp < 0x80) return isEscapable(String.fromCharCode(cp as u16));
  return /^[\p{P}\p{S}]/u.test(String.fromCodePoint(cp as u32));
}

function codePointBefore(s: string, i: i64): i64 {
  const c = charCode(s, i - 1);
  if (c >= 0xdc00 && c <= 0xdfff && i >= 2) {
    const h = charCode(s, i - 2);
    if (h >= 0xd800 && h <= 0xdbff)
      return (h - 0xd800) * 0x400 + (c - 0xdc00) + 0x10000;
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

function unsafeUrl(url: string): boolean {
  const scheme = urlScheme(url);
  if (scheme === "javascript" || scheme === "vbscript" || scheme === "file")
    return true;
  if (scheme !== "data") return false;
  const lower = url.toLowerCase();
  return !(
    lower.startsWith("data:image/png") ||
    lower.startsWith("data:image/gif") ||
    lower.startsWith("data:image/jpeg") ||
    lower.startsWith("data:image/webp")
  );
}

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
    if (
      c === 0x25 &&
      i + 2 < n &&
      isHex(s.charAt(i + 1)) &&
      isHex(s.charAt(i + 2))
    ) {
      out += s.slice(i, i + 3);
      i += 3;
      continue;
    }
    if (c < 0x80) {
      const ch = s.charAt(i);
      out +=
        isAsciiAlnum(ch) || ";/?:@&=+$,-_.!~*'()#".includes(ch)
          ? ch
          : percent(c);
      i += 1;
      continue;
    }
    let cp = c;
    let width: i64 = 1;
    if (c >= 0xd800 && c <= 0xdbff && i + 1 < n) {
      const lo = charCode(s, i + 1);
      if (lo >= 0xdc00 && lo <= 0xdfff) {
        cp = (c - 0xd800) * 0x400 + (lo - 0xdc00) + 0x10000;
        width = 2;
      }
    }
    if (cp >= 0xd800 && cp <= 0xdfff) cp = 0xfffd;
    out += utf8Percent(cp);
    i += width;
  }
  return out;
}

function utf8Percent(cp: i64): string {
  if (cp < 0x800) return percent(0xc0 | (cp >> 6)) + percent(0x80 | (cp & 63));
  if (cp < 0x10000)
    return (
      percent(0xe0 | (cp >> 12)) +
      percent(0x80 | ((cp >> 6) & 63)) +
      percent(0x80 | (cp & 63))
    );
  return (
    percent(0xf0 | (cp >> 18)) +
    percent(0x80 | ((cp >> 12) & 63)) +
    percent(0x80 | ((cp >> 6) & 63)) +
    percent(0x80 | (cp & 63))
  );
}

const HEADING_SLUG_LETTERS: Map<string, string> = new Map<string, string>([
  ["ß", "ss"],
  ["æ", "ae"],
  ["Æ", "ae"],
  ["ø", "o"],
  ["Ø", "o"],
  ["œ", "oe"],
  ["Œ", "oe"],
  ["đ", "d"],
  ["Đ", "d"],
  ["ð", "d"],
  ["Ð", "d"],
  ["ł", "l"],
  ["Ł", "l"],
  ["þ", "th"],
  ["Þ", "th"],
  ["ı", "i"],
]);

// Deterministic URL slug for a heading's plain text; falls back to "section" when empty.
export function slugifyHeading(text: string): string {
  let spelled = "";
  for (const c of text.normalize("NFKD").replace(/\p{M}+/gu, "")) {
    spelled += HEADING_SLUG_LETTERS.get(c) ?? c;
  }
  let parts: string[] = [];
  for (const word of spelled.split(/[^\p{L}\p{N}]+/u)) {
    if (word.length > 0) parts.push(word);
  }
  const slug = parts.join("-").toLowerCase();
  return slug === "" ? "section" : slug;
}

const FISH_KEYWORDS: Set<string> = new Set<string>([
  "as",
  "async",
  "await",
  "break",
  "case",
  "catch",
  "class",
  "comptime",
  "const",
  "continue",
  "declare",
  "default",
  "defer",
  "do",
  "else",
  "enum",
  "export",
  "extends",
  "false",
  "finally",
  "for",
  "from",
  "function",
  "if",
  "implements",
  "import",
  "in",
  "interface",
  "is",
  "keyof",
  "let",
  "macro",
  "match",
  "new",
  "null",
  "of",
  "private",
  "protected",
  "public",
  "quote",
  "readonly",
  "return",
  "spawn",
  "static",
  "super",
  "switch",
  "this",
  "throw",
  "throws",
  "true",
  "try",
  "type",
  "typeof",
  "undefined",
  "unquote",
  "unsafe",
  "while",
  "yield",
]);

const FISH_TYPES: Set<string> = new Set<string>([
  "i8",
  "i16",
  "i32",
  "i64",
  "i128",
  "u8",
  "u16",
  "u32",
  "u64",
  "u128",
  "isize",
  "usize",
  "f16",
  "f32",
  "f64",
  "string",
  "boolean",
  "number",
  "void",
  "never",
  "unknown",
  "any",
  "object",
  "bigint",
  "symbol",
  "Ref",
  "Mut",
  "Ptr",
  "MutPtr",
  "Own",
  "Promise",
  "Map",
  "Set",
  "Array",
  "Result",
  "Option",
  "Html",
  "Error",
  "IoError",
]);

const TS_KEYWORDS: Set<string> = new Set<string>([
  "abstract",
  "as",
  "async",
  "await",
  "break",
  "case",
  "catch",
  "class",
  "const",
  "continue",
  "debugger",
  "declare",
  "default",
  "delete",
  "do",
  "else",
  "enum",
  "export",
  "extends",
  "false",
  "finally",
  "for",
  "from",
  "function",
  "get",
  "if",
  "implements",
  "import",
  "in",
  "infer",
  "instanceof",
  "interface",
  "is",
  "keyof",
  "let",
  "namespace",
  "new",
  "null",
  "of",
  "override",
  "private",
  "protected",
  "public",
  "readonly",
  "return",
  "satisfies",
  "set",
  "static",
  "super",
  "switch",
  "this",
  "throw",
  "true",
  "try",
  "type",
  "typeof",
  "undefined",
  "var",
  "void",
  "while",
  "with",
  "yield",
]);

const TS_TYPES: Set<string> = new Set<string>([
  "string",
  "number",
  "boolean",
  "void",
  "never",
  "unknown",
  "any",
  "object",
  "bigint",
  "symbol",
  "Promise",
  "Array",
  "Map",
  "Set",
  "Record",
  "Partial",
  "Required",
  "Readonly",
  "Pick",
  "Omit",
  "Error",
  "Date",
  "RegExp",
]);

const SHELL_KEYWORDS: Set<string> = new Set<string>([
  "break",
  "case",
  "continue",
  "do",
  "done",
  "elif",
  "else",
  "esac",
  "exit",
  "export",
  "false",
  "fi",
  "for",
  "function",
  "if",
  "in",
  "local",
  "readonly",
  "return",
  "set",
  "shift",
  "then",
  "true",
  "unset",
  "until",
  "while",
]);

function tokSpan(cls: string, s: string): string {
  return `<span class="${cls}">${escapeMarkup(s)}</span>`;
}

function isIdentStart(c: string): boolean {
  return isAsciiLetter(c) || c === "_" || c === "$";
}

function isIdentPart(c: string): boolean {
  return isAsciiAlnum(c) || c === "_" || c === "$";
}

function isPascalType(word: string): boolean {
  const n = len(word);
  if (n < 2) return false;
  const first = word.charAt(0);
  if (first < "A" || first > "Z") return false;
  for (let i: i64 = 1; i < n; i++) {
    const c = word.charAt(i);
    if (c >= "a" && c <= "z") return true;
  }
  return false;
}

// Highlights a fenced code block into HTML-escaped `<span class="tok-...">` tokens for Fish,
// TypeScript/JavaScript, JSON/JSONC and shell; any other language is returned plain HTML-escaped.
export function highlightCode(code: string, lang: string): string {
  const l = lang.toLowerCase();
  if (l === "fish" || l === "fsh") return highlightCodeLike(code, true);
  if (
    l === "ts" ||
    l === "typescript" ||
    l === "tsx" ||
    l === "js" ||
    l === "javascript"
  )
    return highlightCodeLike(code, false);
  if (l === "json") return highlightJson(code, false);
  if (l === "jsonc") return highlightJson(code, true);
  if (l === "sh" || l === "bash" || l === "zsh" || l === "shell")
    return highlightShell(code);
  return escapeMarkup(code);
}

function scanNumber(s: string, start: i64, n: i64): i64 {
  let i = start;
  if (s.charAt(i) === "0" && i + 1 < n) {
    const next = s.charAt(i + 1);
    if (next === "x" || next === "X") {
      i += 2;
      while (i < n && (isHex(s.charAt(i)) || s.charAt(i) === "_")) i += 1;
      return i;
    }
    if (next === "b" || next === "B") {
      i += 2;
      while (
        i < n &&
        (s.charAt(i) === "0" || s.charAt(i) === "1" || s.charAt(i) === "_")
      )
        i += 1;
      return i;
    }
    if (next === "o" || next === "O") {
      i += 2;
      while (
        i < n &&
        ((s.charAt(i) >= "0" && s.charAt(i) <= "7") || s.charAt(i) === "_")
      )
        i += 1;
      return i;
    }
  }
  while (i < n && (isDigit(s.charAt(i)) || s.charAt(i) === "_")) i += 1;
  if (i + 1 < n && s.charAt(i) === "." && isDigit(s.charAt(i + 1))) {
    i += 1;
    while (i < n && (isDigit(s.charAt(i)) || s.charAt(i) === "_")) i += 1;
  }
  if (i < n && (s.charAt(i) === "e" || s.charAt(i) === "E")) {
    let j = i + 1;
    if (j < n && (s.charAt(j) === "+" || s.charAt(j) === "-")) j += 1;
    if (j < n && isDigit(s.charAt(j))) {
      i = j;
      while (i < n && (isDigit(s.charAt(i)) || s.charAt(i) === "_")) i += 1;
    }
  }
  if (i < n && s.charAt(i) === "n") i += 1;
  return i;
}

function matchCodeOp(s: string, i: i64, n: i64): i64 {
  if (i + 2 < n) {
    const t3 = s.slice(i, i + 3);
    if (t3 === "===" || t3 === "!==" || t3 === "...") return 3;
  }
  if (i + 1 < n) {
    const t2 = s.slice(i, i + 2);
    if (
      t2 === "=>" ||
      t2 === "==" ||
      t2 === "!=" ||
      t2 === "<=" ||
      t2 === ">=" ||
      t2 === "&&" ||
      t2 === "||" ||
      t2 === "??" ||
      t2 === "?." ||
      t2 === "+=" ||
      t2 === "-=" ||
      t2 === "*=" ||
      t2 === "/=" ||
      t2 === "%=" ||
      t2 === "<<" ||
      t2 === ">>" ||
      t2 === "++" ||
      t2 === "--"
    )
      return 2;
  }
  const c = s.charAt(i);
  if ("+-*/%=<>!&|^~?:".includes(c)) return 1;
  return 0;
}

function highlightCodeLike(code: string, isFish: boolean): string {
  const n = len(code);
  let out = "";
  let i: i64 = 0;
  while (i < n) {
    const c = code.charAt(i);
    // Line comment
    if (c === "/" && i + 1 < n && code.charAt(i + 1) === "/") {
      const start = i;
      i += 2;
      while (i < n && code.charAt(i) !== "\n") i += 1;
      out += tokSpan("tok-comment", code.slice(start, i));
      continue;
    }
    // Block comment
    if (c === "/" && i + 1 < n && code.charAt(i + 1) === "*") {
      const start = i;
      i += 2;
      while (i < n) {
        if (code.charAt(i) === "*" && i + 1 < n && code.charAt(i + 1) === "/") {
          i += 2;
          break;
        }
        i += 1;
      }
      out += tokSpan("tok-comment", code.slice(start, i));
      continue;
    }
    // Quoted strings and template strings
    if (c === '"' || c === "'" || c === "`") {
      const quote = c;
      const start = i;
      i += 1;
      while (i < n) {
        const ch = code.charAt(i);
        if (ch === "\\" && i + 1 < n) {
          i += 2;
          continue;
        }
        if (ch === quote) {
          i += 1;
          break;
        }
        if (quote !== "`" && ch === "\n") break;
        i += 1;
      }
      out += tokSpan("tok-str", code.slice(start, i));
      continue;
    }
    // Numeric literal
    if (isDigit(c)) {
      const start = i;
      i = scanNumber(code, start, n);
      out += tokSpan("tok-num", code.slice(start, i));
      continue;
    }
    // Identifier, keyword, or type
    if (isIdentStart(c)) {
      const start = i;
      i += 1;
      while (i < n && isIdentPart(code.charAt(i))) i += 1;
      const word = code.slice(start, i);
      const isKw = isFish ? FISH_KEYWORDS.has(word) : TS_KEYWORDS.has(word);
      if (isKw) {
        out += tokSpan("tok-kw", word);
      } else if (
        (isFish ? FISH_TYPES.has(word) : TS_TYPES.has(word)) ||
        isPascalType(word)
      ) {
        out += tokSpan("tok-type", word);
      } else {
        out += escapeMarkup(word);
      }
      continue;
    }
    // Operator
    const opLen = matchCodeOp(code, i, n);
    if (opLen > 0) {
      out += tokSpan("tok-op", code.slice(i, i + opLen));
      i += opLen;
      continue;
    }
    out += escapeMarkup(c);
    i += 1;
  }
  return out;
}

function highlightJson(code: string, allowComments: boolean): string {
  const n = len(code);
  let out = "";
  let i: i64 = 0;
  while (i < n) {
    const c = code.charAt(i);
    if (allowComments && c === "/" && i + 1 < n && code.charAt(i + 1) === "/") {
      const start = i;
      i += 2;
      while (i < n && code.charAt(i) !== "\n") i += 1;
      out += tokSpan("tok-comment", code.slice(start, i));
      continue;
    }
    if (allowComments && c === "/" && i + 1 < n && code.charAt(i + 1) === "*") {
      const start = i;
      i += 2;
      while (i < n) {
        if (code.charAt(i) === "*" && i + 1 < n && code.charAt(i + 1) === "/") {
          i += 2;
          break;
        }
        i += 1;
      }
      out += tokSpan("tok-comment", code.slice(start, i));
      continue;
    }
    if (c === '"') {
      const start = i;
      i += 1;
      while (i < n) {
        const ch = code.charAt(i);
        if (ch === "\\" && i + 1 < n) {
          i += 2;
          continue;
        }
        if (ch === '"') {
          i += 1;
          break;
        }
        if (ch === "\n") break;
        i += 1;
      }
      let look = i;
      while (look < n && isWhitespaceChar(code.charAt(look))) look += 1;
      const cls = look < n && code.charAt(look) === ":" ? "tok-key" : "tok-str";
      out += tokSpan(cls, code.slice(start, i));
      continue;
    }
    if (isDigit(c) || (c === "-" && i + 1 < n && isDigit(code.charAt(i + 1)))) {
      const start = i;
      if (c === "-") i += 1;
      while (i < n && isDigit(code.charAt(i))) i += 1;
      if (i + 1 < n && code.charAt(i) === "." && isDigit(code.charAt(i + 1))) {
        i += 1;
        while (i < n && isDigit(code.charAt(i))) i += 1;
      }
      if (i < n && (code.charAt(i) === "e" || code.charAt(i) === "E")) {
        let j = i + 1;
        if (j < n && (code.charAt(j) === "+" || code.charAt(j) === "-")) j += 1;
        if (j < n && isDigit(code.charAt(j))) {
          i = j;
          while (i < n && isDigit(code.charAt(i))) i += 1;
        }
      }
      out += tokSpan("tok-num", code.slice(start, i));
      continue;
    }
    if (isAsciiLetter(c)) {
      const start = i;
      i += 1;
      while (i < n && isAsciiLetter(code.charAt(i))) i += 1;
      const word = code.slice(start, i);
      if (word === "true" || word === "false" || word === "null") {
        out += tokSpan("tok-kw", word);
      } else {
        out += escapeMarkup(word);
      }
      continue;
    }
    out += escapeMarkup(c);
    i += 1;
  }
  return out;
}

function isShellCommentBoundary(c: string): boolean {
  return (
    c === "" ||
    isWhitespaceChar(c) ||
    c === ";" ||
    c === "|" ||
    c === "&" ||
    c === "("
  );
}

function highlightShell(code: string): string {
  const n = len(code);
  let out = "";
  let i: i64 = 0;
  while (i < n) {
    const c = code.charAt(i);
    // Comment
    if (c === "#" && (i === 0 || isShellCommentBoundary(code.charAt(i - 1)))) {
      const start = i;
      while (i < n && code.charAt(i) !== "\n") i += 1;
      out += tokSpan("tok-comment", code.slice(start, i));
      continue;
    }
    // Single-quoted string (no backslash escaping in POSIX sh)
    if (c === "'") {
      const start = i;
      i += 1;
      while (i < n) {
        if (code.charAt(i) === "'") {
          i += 1;
          break;
        }
        i += 1;
      }
      out += tokSpan("tok-str", code.slice(start, i));
      continue;
    }
    // Double-quoted string
    if (c === '"') {
      const start = i;
      i += 1;
      while (i < n) {
        const ch = code.charAt(i);
        if (ch === "\\" && i + 1 < n) {
          i += 2;
          continue;
        }
        if (ch === '"') {
          i += 1;
          break;
        }
        i += 1;
      }
      out += tokSpan("tok-str", code.slice(start, i));
      continue;
    }
    // Variable expansion: $VAR, ${VAR}, $1, $?
    if (c === "$" && i + 1 < n) {
      const next = code.charAt(i + 1);
      if (next === "{") {
        const start = i;
        i += 2;
        while (i < n && code.charAt(i) !== "}" && code.charAt(i) !== "\n")
          i += 1;
        if (i < n && code.charAt(i) === "}") i += 1;
        out += tokSpan("tok-var", code.slice(start, i));
        continue;
      }
      if (isAsciiLetter(next) || next === "_") {
        const start = i;
        i += 2;
        while (
          i < n &&
          (isAsciiAlnum(code.charAt(i)) || code.charAt(i) === "_")
        )
          i += 1;
        out += tokSpan("tok-var", code.slice(start, i));
        continue;
      }
      if (isDigit(next) || "?$@#*!-".includes(next)) {
        out += tokSpan("tok-var", code.slice(i, i + 2));
        i += 2;
        continue;
      }
    }
    // Standalone number
    if (
      isDigit(c) &&
      (i === 0 ||
        isWhitespaceChar(code.charAt(i - 1)) ||
        "=([,:;".includes(code.charAt(i - 1)))
    ) {
      const start = i;
      while (i < n && isDigit(code.charAt(i))) i += 1;
      if (
        i === n ||
        isWhitespaceChar(code.charAt(i)) ||
        ";|&)]},".includes(code.charAt(i))
      ) {
        out += tokSpan("tok-num", code.slice(start, i));
        continue;
      }
      out += escapeMarkup(code.slice(start, i));
      continue;
    }
    // Word / keyword
    if (isAsciiLetter(c) || c === "_") {
      const start = i;
      i += 1;
      while (
        i < n &&
        (isAsciiAlnum(code.charAt(i)) ||
          code.charAt(i) === "_" ||
          code.charAt(i) === "-")
      )
        i += 1;
      const word = code.slice(start, i);
      if (SHELL_KEYWORDS.has(word)) {
        out += tokSpan("tok-kw", word);
      } else {
        out += escapeMarkup(word);
      }
      continue;
    }
    // Two-character shell operators
    if (i + 1 < n) {
      const t2 = code.slice(i, i + 2);
      if (
        t2 === "&&" ||
        t2 === "||" ||
        t2 === ">>" ||
        t2 === "<<" ||
        t2 === ";;"
      ) {
        out += tokSpan("tok-op", t2);
        i += 2;
        continue;
      }
    }
    // Single-character shell operators
    if ("|&;><=".includes(c)) {
      out += tokSpan("tok-op", c);
      i += 1;
      continue;
    }
    out += escapeMarkup(c);
    i += 1;
  }
  return out;
}
