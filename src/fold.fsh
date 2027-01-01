// IR-level identical function folding for emitted LLVM IR modules.
// Groups internal functions with identical signatures, attributes, and normalized
// bodies, keeps one canonical definition, and rewrites all module references to it.
// Top-level function identity uses distinct `@fsh.fnid.*` globals (never folded),
// and closures carry runtime atomic IDs, so folding identical function bodies
// preserves Fish's function identity semantics.

export type FoldResult = {
  ir: string;
  folded: usize;
  groups: usize;
};

type ParsedHeader = {
  sym: string;
  key: string;
  retPrefix: string;
  params: string;
  attrs: string;
};

type Block = {
  isDefine: boolean;
  lines: string[];
};

const AT: u16 = 64;
const PERCENT: u16 = 37;
const QUOTE: u16 = 34;
const LPAREN: u16 = 40;
const RPAREN: u16 = 41;
const SEMICOLON: u16 = 59;
const LT: u16 = 60;

// Whether `ir` carries DWARF debug metadata, in which case IR-level folding is skipped
// so line tables and subprogram metadata remain intact.
export function hasDebugInfo(ir: string): boolean {
  return ir.includes("!DICompileUnit") || ir.includes(", !dbg !");
}

function isSymChar(c: u16): boolean {
  return (
    (c >= 48 && c <= 57) ||
    (c >= 65 && c <= 90) ||
    (c >= 97 && c <= 122) ||
    c === 95 ||
    c === 46 ||
    c === 36 ||
    c === 45
  );
}

// End index (exclusive) of an LLVM `@...` symbol starting at `at`.
function readAtSymbol(line: string, at: usize): usize {
  let i = at + 1;
  if (i < line.length && line.charCodeAt(i) === QUOTE) {
    i++;
    while (i < line.length && line.charCodeAt(i) !== QUOTE) i++;
    if (i < line.length) i++;
    return i;
  }
  while (i < line.length && isSymChar(line.charCodeAt(i))) i++;
  return i;
}

// End index (exclusive) of an LLVM `%...` identifier starting at `at`.
function readPercentIdent(line: string, at: usize): usize {
  let i = at + 1;
  if (i < line.length && line.charCodeAt(i) === QUOTE) {
    i++;
    while (i < line.length && line.charCodeAt(i) !== QUOTE) i++;
    if (i < line.length) i++;
    return i;
  }
  while (i < line.length && isSymChar(line.charCodeAt(i))) i++;
  return i;
}

// End index (exclusive) of a quoted `"..."` literal starting at opening `"`.
function readQuotedString(line: string, at: usize): usize {
  let i = at + 1;
  while (i < line.length && line.charCodeAt(i) !== QUOTE) i++;
  if (i < line.length) i++;
  return i;
}

function unquoteSym(sym: string): string {
  const bare = sym.startsWith("@") ? sym.slice(1) : sym;
  return bare.length >= 2 && bare.startsWith('"') && bare.endsWith('"')
    ? bare.slice(1, -1)
    : bare;
}

// Unquoted symbol names referenced by LLVM special globals that must not be removed or renamed.
function pinnedSymbols(lines: Ref<string[]>): Set<string> {
  let pinned = new Set<string>();
  for (const line of lines) {
    if (
      !line.startsWith("@llvm.global_ctors") &&
      !line.startsWith("@llvm.global_dtors") &&
      !line.startsWith("@llvm.used") &&
      !line.startsWith("@llvm.compiler.used")
    )
      continue;
    let i: usize = 0;
    while (i < line.length) {
      const c = line.charCodeAt(i);
      if (c === SEMICOLON) break;
      if (c === QUOTE) {
        i = readQuotedString(line, i);
      } else if (c === PERCENT) {
        i = readPercentIdent(line, i);
      } else if (c === AT) {
        const end = readAtSymbol(line, i);
        pinned.add(unquoteSym(line.slice(i as i64, end as i64)));
        i = end;
      } else {
        i++;
      }
    }
  }
  return pinned;
}

// Parses a `define internal ...` header line if the function is eligible for folding.
function parseHeader(
  header: string,
  pinned: Ref<Set<string>>,
): ParsedHeader | undefined {
  const prefix = "define internal ";
  if (!header.startsWith(prefix) || !header.endsWith("{")) return undefined;
  const atIdx = header.indexOf("@", prefix.length as i64);
  if (atIdx < 0) return undefined;
  const at = atIdx as usize;
  const symEnd = readAtSymbol(header, at);
  if (symEnd >= header.length || header.charCodeAt(symEnd) !== LPAREN)
    return undefined;
  const sym = header.slice(at as i64, symEnd as i64);
  const key = unquoteSym(sym);
  if (
    key === "" ||
    key === "fsh.init" ||
    key === "fsh.constants" ||
    key === "fsh.main" ||
    pinned.has(key)
  )
    return undefined;

  let depth: i64 = 0;
  let closeParen: usize = symEnd;
  let inQuote = false;
  for (let i: usize = symEnd; i < header.length; i++) {
    const c = header.charCodeAt(i);
    if (c === QUOTE) {
      inQuote = !inQuote;
      continue;
    }
    if (inQuote) continue;
    if (c === LPAREN) depth++;
    else if (c === RPAREN) {
      depth--;
      if (depth === 0) {
        closeParen = i;
        break;
      }
    }
  }
  if (depth !== 0) return undefined;

  const retPrefix = header.slice(prefix.length as i64, at as i64).trim();
  const params = header.slice((symEnd + 1) as i64, closeParen as i64);
  const attrs = header
    .slice((closeParen + 1) as i64, (header.length - 1) as i64)
    .trim();

  if (
    attrs.includes("section ") ||
    attrs.includes("comdat") ||
    attrs.includes("gc ") ||
    attrs.includes("prefix ") ||
    attrs.includes("prologue ") ||
    attrs.includes("!dbg") ||
    attrs.includes("naked")
  )
    return undefined;

  return { sym, key, retPrefix, params, attrs };
}

// Normalizes function attributes for equality comparison, ignoring unnamed_addr
// since folded functions are address-insignificant.
function normalizeAttrs(attrs: string): string {
  if (attrs === "") return "";
  let kept: string[] = [];
  for (const tok of attrs.split(" ")) {
    if (tok === "" || tok === "unnamed_addr" || tok === "local_unnamed_addr")
      continue;
    kept.push(tok);
  }
  return kept.join(" ");
}

// Ensures a canonical folded function carries `unnamed_addr` after its parameter list.
function ensureUnnamedAddr(header: string): string {
  const atIdx = header.indexOf("@");
  if (atIdx < 0) return header;
  const symEnd = readAtSymbol(header, atIdx as usize);
  if (symEnd >= header.length || header.charCodeAt(symEnd) !== LPAREN)
    return header;
  let depth: i64 = 0;
  let closeParen: usize = symEnd;
  let inQuote = false;
  for (let i: usize = symEnd; i < header.length; i++) {
    const c = header.charCodeAt(i);
    if (c === QUOTE) {
      inQuote = !inQuote;
      continue;
    }
    if (inQuote) continue;
    if (c === LPAREN) depth++;
    else if (c === RPAREN) {
      depth--;
      if (depth === 0) {
        closeParen = i;
        break;
      }
    }
  }
  if (depth !== 0) return header;
  const after = header.slice((closeParen + 1) as i64);
  if (
    after.startsWith(" unnamed_addr ") ||
    after.startsWith(" unnamed_addr{") ||
    after.startsWith(" local_unnamed_addr ") ||
    after.startsWith(" local_unnamed_addr{")
  )
    return header;
  return `${header.slice(0, (closeParen + 1) as i64)} unnamed_addr${after}`;
}

// Normalizes `%...` local identifiers (leaving `%"<...>"` struct types intact)
// and self-references matching `selfKey` inside an LLVM IR fragment.
// Skips quoted strings (`"..."`, including `c"..."` and inline-asm templates) and `;` comments.
function normalizeText(
  text: string,
  selfKey: string,
  locals: Mut<Map<string, string>>,
): string {
  let out: string[] = [];
  let segStart: usize = 0;
  let i: usize = 0;
  while (i < text.length) {
    const c = text.charCodeAt(i);
    if (c === SEMICOLON) break;
    if (c === QUOTE) {
      i = readQuotedString(text, i);
      continue;
    }
    if (c === AT) {
      const end = readAtSymbol(text, i);
      const sym = text.slice(i as i64, end as i64);
      if (unquoteSym(sym) === selfKey) {
        if (i > segStart) out.push(text.slice(segStart as i64, i as i64));
        out.push("@__SELF__");
        segStart = end;
      }
      i = end;
      continue;
    }
    if (c === PERCENT) {
      const end = readPercentIdent(text, i);
      // Named Fish struct types start with `%"<` and must stay verbatim.
      if (
        i + 2 < text.length &&
        text.charCodeAt(i + 1) === QUOTE &&
        text.charCodeAt(i + 2) === LT
      ) {
        i = end;
        continue;
      }
      const ident = text.slice(i as i64, end as i64);
      let mapped = locals.get(ident);
      if (mapped === undefined) {
        mapped = `%__v${locals.size}`;
        locals.set(ident, mapped);
      }
      if (i > segStart) out.push(text.slice(segStart as i64, i as i64));
      out.push(mapped);
      segStart = end;
      i = end;
      continue;
    }
    i++;
  }
  if (segStart === 0) return text;
  if (segStart < text.length) out.push(text.slice(segStart as i64));
  return out.join("");
}

// Canonical equivalence key for a function definition, or undefined if ineligible.
function canonicalKey(
  parsed: Ref<ParsedHeader>,
  lines: Ref<string[]>,
): string | undefined {
  let locals = new Map<string, string>();
  const normParams = normalizeText(parsed.params, parsed.key, locals);
  const normAttrs = normalizeAttrs(parsed.attrs);
  let bodyParts: string[] = [];
  for (let i: usize = 1; i + 1 < lines.length; i++) {
    const line = lines[i]!;
    if (line === "" || line.startsWith(";")) continue;
    if (line.includes("blockaddress(")) return undefined;
    // Basic block label definition: non-indented line ending with `:`.
    if (!line.startsWith(" ") && !line.startsWith("\t") && line.endsWith(":")) {
      const label = `%${line.slice(0, -1)}`;
      let mapped = locals.get(label);
      if (mapped === undefined) {
        mapped = `%__v${locals.size}`;
        locals.set(label, mapped);
      }
      bodyParts.push(`${mapped.slice(1)}:`);
      continue;
    }
    bodyParts.push(normalizeText(line, parsed.key, locals));
  }
  return `${parsed.retPrefix}\0${normParams}\0${normAttrs}\0${bodyParts.join("\n")}`;
}

// Rewrites `@dup` references in `line` according to `redirects` (keyed by unquoted symbol name),
// skipping `;` comments, quoted `"..."` strings, and `%...` local identifiers.
function rewriteLine(
  line: string,
  redirects: Ref<Map<string, string>>,
): string {
  if (!line.includes("@")) return line;
  let out: string[] = [];
  let segStart: usize = 0;
  let i: usize = 0;
  while (i < line.length) {
    const c = line.charCodeAt(i);
    if (c === SEMICOLON) break;
    if (c === QUOTE) {
      i = readQuotedString(line, i);
      continue;
    }
    if (c === PERCENT) {
      i = readPercentIdent(line, i);
      continue;
    }
    if (c === AT) {
      const end = readAtSymbol(line, i);
      const sym = line.slice(i as i64, end as i64);
      const target = redirects.get(unquoteSym(sym));
      if (target !== undefined) {
        if (i > segStart) out.push(line.slice(segStart as i64, i as i64));
        out.push(target);
        segStart = end;
      }
      i = end;
      continue;
    }
    i++;
  }
  if (segStart === 0) return line;
  if (segStart < line.length) out.push(line.slice(segStart as i64));
  return out.join("");
}

function splitBlocks(lines: Ref<string[]>): Block[] {
  let blocks: Block[] = [];
  let i: usize = 0;
  while (i < lines.length) {
    const line = lines[i]!;
    if (line.startsWith("define ")) {
      let fnLines: string[] = [line];
      i++;
      while (i < lines.length) {
        const cur = lines[i]!;
        fnLines.push(cur);
        i++;
        if (cur === "}") break;
      }
      blocks.push({ isDefine: true, lines: fnLines });
    } else {
      blocks.push({ isDefine: false, lines: [line] });
      i++;
    }
  }
  return blocks;
}

// Folds identical internal function definitions within an LLVM IR module.
// Runs up to 4 fixed-point passes so callers of folded callees also fold.
export function foldIdenticalFunctions(ir: string): FoldResult {
  if (ir === "" || hasDebugInfo(ir)) return { ir, folded: 0, groups: 0 };

  let lines = ir.split("\n");
  const pinned = pinnedSymbols(lines);
  let totalFolded: usize = 0;
  let totalGroups: usize = 0;

  for (let pass: usize = 0; pass < 4; pass++) {
    const blocks = splitBlocks(lines);
    let canonicalByKey = new Map<string, string>();
    let redirects = new Map<string, string>();
    let absorbed = new Set<string>();
    let dropped = new Set<usize>();

    for (let bi: usize = 0; bi < blocks.length; bi++) {
      const b: Ref<Block> = blocks[bi]!;
      if (!b.isDefine || b.lines.length < 2) continue;
      const parsed = parseHeader(b.lines[0]!, pinned);
      if (parsed === undefined) continue;
      const key = canonicalKey(parsed, b.lines);
      if (key === undefined) continue;
      const canon = canonicalByKey.get(key);
      if (canon === undefined) {
        canonicalByKey.set(key, parsed.sym);
      } else {
        redirects.set(parsed.key, canon);
        absorbed.add(unquoteSym(canon));
        dropped.add(bi);
      }
    }

    if (redirects.size === 0) break;
    totalFolded += redirects.size;
    totalGroups += absorbed.size;

    let nextLines: string[] = [];
    for (let bi: usize = 0; bi < blocks.length; bi++) {
      if (dropped.has(bi)) continue;
      const b: Ref<Block> = blocks[bi]!;
      if (b.isDefine) {
        let header = b.lines[0]!;
        const parsed = parseHeader(header, pinned);
        if (parsed !== undefined && absorbed.has(parsed.key)) {
          header = ensureUnnamedAddr(header);
        }
        nextLines.push(header);
        for (let li: usize = 1; li < b.lines.length; li++) {
          nextLines.push(rewriteLine(b.lines[li]!, redirects));
        }
      } else {
        nextLines.push(rewriteLine(b.lines[0]!, redirects));
      }
    }
    lines = nextLines;
  }

  return {
    ir: totalFolded === 0 ? ir : lines.join("\n"),
    folded: totalFolded,
    groups: totalGroups,
  };
}
