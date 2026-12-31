// Completion and hover for `fish.toml`, driven by the shared schema in `src/manifest_schema.fsh`
// and lint rule metadata in `src/rules.fsh`.
import {
  DEPENDENCY_KEY_SPECS,
  LINT_LEVEL_VALUES,
  MANIFEST_SECTIONS,
  RUST_DEPENDENCY_KEY_SPECS,
  manifestSectionIndex,
  type ManifestKeySpec,
  type ManifestValueSpec,
} from "./manifest_schema.fsh";
import { LINT_RULES } from "./rules.fsh";

// LSP CompletionItemKind constants.
const KIND_MODULE: i64 = 9;
const KIND_PROPERTY: i64 = 10;
const KIND_VALUE: i64 = 12;

export type ManifestPosition = { line: usize; character: usize };
export type ManifestRange = { start: ManifestPosition; end: ManifestPosition };

export type ManifestCompletionItem = {
  label: string;
  kind: i64;
  detail?: string;
  documentation: { kind: "markdown"; value: string };
  insertText?: string;
};

export type ManifestHover = {
  value: string;
  range: ManifestRange;
};

type TokenSpan = {
  text: string;
  start: usize;
  end: usize;
  quoted: boolean;
};

type SectionState = {
  section: string;
  headerLine: i64;
  existingKeys: Set<string>;
  openArrayKey: string;
  openArrayValues: Set<string>;
};

function splitLines(text: string): string[] {
  let raw = text.split("\n");
  let out: string[] = [];
  for (const l of raw) {
    if (l.endsWith("\r")) out.push(l.slice(0, (l.length - 1) as i64));
    else out.push(l);
  }
  return out;
}

// Index of the first `#` outside quotes on `line`, or -1 when there is no comment.
function commentStart(line: string): i64 {
  let quote = "";
  let escaped = false;
  for (let i: usize = 0; i < line.length; i++) {
    const c = line.charAt(i as i64);
    if (quote === '"') {
      if (escaped) escaped = false;
      else if (c === "\\") escaped = true;
      else if (c === '"') quote = "";
    } else if (quote === "'") {
      if (c === "'") quote = "";
    } else if (c === '"' || c === "'") {
      quote = c;
    } else if (c === "#") {
      return i as i64;
    }
  }
  return -1;
}

function stripComment(line: string): string {
  const c = commentStart(line);
  return c < 0 ? line : line.slice(0, c);
}

// Index of the first top-level `=` (outside quotes, `[]`, and `{}`), or -1.
function topLevelEquals(code: string): i64 {
  let quote = "";
  let escaped = false;
  let brace: i64 = 0;
  let bracket: i64 = 0;
  for (let i: usize = 0; i < code.length; i++) {
    const c = code.charAt(i as i64);
    if (quote === '"') {
      if (escaped) escaped = false;
      else if (c === "\\") escaped = true;
      else if (c === '"') quote = "";
    } else if (quote === "'") {
      if (c === "'") quote = "";
    } else if (c === '"' || c === "'") {
      quote = c;
    } else if (c === "{") {
      brace++;
    } else if (c === "}") {
      if (brace > 0) brace--;
    } else if (c === "[") {
      bracket++;
    } else if (c === "]") {
      if (bracket > 0) bracket--;
    } else if (c === "=" && brace === 0 && bracket === 0) {
      return i as i64;
    }
  }
  return -1;
}

function unquote(raw: string): string {
  const t = raw.trim();
  if (
    t.length >= 2 &&
    ((t.startsWith('"') && t.endsWith('"')) ||
      (t.startsWith("'") && t.endsWith("'")))
  )
    return t.slice(1, (t.length - 1) as i64);
  return t;
}

// If `code` is a `[section]` header line (not `[[array]]`), return its trimmed name and bracket
// positions; otherwise undefined.
function sectionHeaderOf(
  code: string,
): { name: string; open: usize; close: usize } | undefined {
  let start: usize = 0;
  while (
    start < code.length &&
    (code.charAt(start as i64) === " " || code.charAt(start as i64) === "\t")
  )
    start++;
  if (start >= code.length || code.charAt(start as i64) !== "[")
    return undefined;
  if (start + 1 < code.length && code.charAt((start + 1) as i64) === "[")
    return undefined;
  const close = code.indexOf("]", (start + 1) as i64);
  if (close < 0) return undefined;
  const name = code.slice((start + 1) as i64, close).trim();
  return { name, open: start, close: close as usize };
}

// Collect quoted string literals appearing in `s` into `out`.
function collectQuotedStrings(s: string, out: Mut<Set<string>>): void {
  let i: usize = 0;
  while (i < s.length) {
    const c = s.charAt(i as i64);
    if (c === '"' || c === "'") {
      const q = c;
      let j = i + 1;
      let escaped = false;
      while (j < s.length) {
        const ch = s.charAt(j as i64);
        if (q === '"' && escaped) {
          escaped = false;
        } else if (q === '"' && ch === "\\") {
          escaped = true;
        } else if (ch === q) {
          out.add(s.slice((i + 1) as i64, j as i64));
          j++;
          break;
        }
        j++;
      }
      i = j;
    } else {
      i++;
    }
  }
}

// Net change in `[` vs `]` outside quotes on `s`.
function bracketDelta(s: string): i64 {
  let quote = "";
  let escaped = false;
  let delta: i64 = 0;
  for (let i: usize = 0; i < s.length; i++) {
    const c = s.charAt(i as i64);
    if (quote === '"') {
      if (escaped) escaped = false;
      else if (c === "\\") escaped = true;
      else if (c === '"') quote = "";
    } else if (quote === "'") {
      if (c === "'") quote = "";
    } else if (c === '"' || c === "'") {
      quote = c;
    } else if (c === "[") {
      delta++;
    } else if (c === "]") {
      delta--;
    }
  }
  return delta;
}

// Analyze the section surrounding `targetLine`: active section name, keys already defined in
// that section (excluding `targetLine`), and whether `targetLine` sits inside a multi-line array.
function sectionStateAt(lines: Ref<string[]>, targetLine: usize): SectionState {
  let section = "";
  let headerLine: i64 = -1;
  for (let i: usize = 0; i < targetLine; i++) {
    const h = sectionHeaderOf(stripComment(lines[i]!));
    if (h !== undefined) {
      section = h!.name;
      headerLine = i as i64;
    }
  }
  let sectionEnd = lines.length;
  for (let i = targetLine + 1; i < lines.length; i++) {
    if (sectionHeaderOf(stripComment(lines[i]!)) !== undefined) {
      sectionEnd = i;
      break;
    }
  }
  let existingKeys = new Set<string>();
  let openArrayKey = "";
  let openArrayValues = new Set<string>();
  let arrayDepth: i64 = 0;
  const startLine: usize = headerLine < 0 ? 0 : ((headerLine + 1) as usize);
  for (let i = startLine; i < sectionEnd; i++) {
    const code = stripComment(lines[i]!);
    if (i < targetLine) {
      if (arrayDepth > 0) {
        collectQuotedStrings(code, openArrayValues);
        arrayDepth += bracketDelta(code);
        if (arrayDepth <= 0) {
          arrayDepth = 0;
          openArrayKey = "";
          openArrayValues = new Set<string>();
        }
      } else {
        const eq = topLevelEquals(code);
        if (eq > 0) {
          const k = unquote(code.slice(0, eq));
          if (k !== "") existingKeys.add(k);
          const rhs = code.slice(eq + 1);
          const d = bracketDelta(rhs);
          if (d > 0) {
            arrayDepth = d;
            openArrayKey = k;
            openArrayValues = new Set<string>();
            collectQuotedStrings(rhs, openArrayValues);
          }
        }
      }
    } else if (i > targetLine) {
      const eq = topLevelEquals(code);
      if (eq > 0) {
        const k = unquote(code.slice(0, eq));
        if (k !== "") existingKeys.add(k);
      }
    }
  }
  return { section, headerLine, existingKeys, openArrayKey, openArrayValues };
}

function parentDependencySection(section: string): string | undefined {
  if (section.startsWith("dependencies.")) return "dependencies";
  if (section.startsWith("dev-dependencies.")) return "dev-dependencies";
  if (section.startsWith("overrides.")) return "overrides";
  if (section.startsWith("workspace.dependencies."))
    return "workspace.dependencies";
  return undefined;
}

function findKeyIn(
  specs: Ref<ManifestKeySpec[]>,
  name: string,
): ManifestKeySpec | undefined {
  for (const k of specs) {
    if (k.name === name) return k.clone();
  }
  return undefined;
}

function keySpecsForSection(
  section: string,
  inInlineTable: boolean,
): ManifestKeySpec[] {
  if (inInlineTable) {
    if (
      section === "dependencies" ||
      section === "dev-dependencies" ||
      section === "overrides" ||
      section === "workspace.dependencies"
    )
      return DEPENDENCY_KEY_SPECS.clone();
    if (section === "rust-dependencies")
      return RUST_DEPENDENCY_KEY_SPECS.clone();
    return [];
  }
  if (parentDependencySection(section) !== undefined)
    return DEPENDENCY_KEY_SPECS.clone();
  const idx = manifestSectionIndex(section);
  if (idx < 0) return [];
  return MANIFEST_SECTIONS[idx as usize]!.keys.clone();
}

function keySpecFor(
  section: string,
  key: string,
  inInlineTable: boolean,
): ManifestKeySpec | undefined {
  const specs = keySpecsForSection(section, inInlineTable);
  return findKeyIn(specs, key);
}

function isWordChar(c: string): boolean {
  return /^[A-Za-z0-9_.-]$/.test(c);
}

// Inspect `before` (slice of `code` up to cursor) to determine if the cursor is currently inside
// an unclosed quote, and what partial prefix has been typed.
function valueCursorInfo(before: string): {
  inQuote: boolean;
  quoteChar: string;
  prefix: string;
  inArray: boolean;
} {
  let quote = "";
  let escaped = false;
  let quoteStart: usize = 0;
  let bracket: i64 = 0;
  for (let i: usize = 0; i < before.length; i++) {
    const c = before.charAt(i as i64);
    if (quote === '"') {
      if (escaped) escaped = false;
      else if (c === "\\") escaped = true;
      else if (c === '"') quote = "";
    } else if (quote === "'") {
      if (c === "'") quote = "";
    } else if (c === '"' || c === "'") {
      quote = c;
      quoteStart = i;
    } else if (c === "[") {
      bracket++;
    } else if (c === "]") {
      if (bracket > 0) bracket--;
    }
  }
  if (quote !== "") {
    return {
      inQuote: true,
      quoteChar: quote,
      prefix: before.slice((quoteStart + 1) as i64),
      inArray: bracket > 0,
    };
  }
  let p = before.length;
  while (p > 0 && isWordChar(before.charAt((p - 1) as i64))) p--;
  return {
    inQuote: false,
    quoteChar: "",
    prefix: before.slice(p as i64),
    inArray: bracket > 0,
  };
}

function completeValues(
  values: Ref<ManifestValueSpec[]>,
  prefix: string,
  inQuote: boolean,
  used: Ref<Set<string>>,
): ManifestCompletionItem[] {
  const lower = prefix.toLowerCase();
  let out: ManifestCompletionItem[] = [];
  for (const v of values) {
    if (used.has(v.value)) continue;
    if (lower !== "" && !v.value.toLowerCase().startsWith(lower)) continue;
    const insertText =
      v.kind === "string" && !inQuote ? `"${v.value}"` : v.value;
    out.push({
      label: v.value,
      kind: KIND_VALUE,
      documentation: { kind: "markdown", value: v.doc },
      insertText,
    });
  }
  return out;
}

function completeKeys(
  specs: Ref<ManifestKeySpec[]>,
  prefix: string,
  existing: Ref<Set<string>>,
): ManifestCompletionItem[] {
  const lower = prefix.toLowerCase();
  let out: ManifestCompletionItem[] = [];
  for (const k of specs) {
    if (existing.has(k.name)) continue;
    if (lower !== "" && !k.name.toLowerCase().startsWith(lower)) continue;
    out.push({
      label: k.name,
      kind: KIND_PROPERTY,
      detail: k.valueType,
      documentation: { kind: "markdown", value: k.doc },
    });
  }
  return out;
}

function completeLintRules(
  prefix: string,
  existing: Ref<Set<string>>,
): ManifestCompletionItem[] {
  const lower = prefix.toLowerCase();
  let out: ManifestCompletionItem[] = [];
  for (const r of LINT_RULES) {
    if (existing.has(r.id)) continue;
    if (lower !== "" && !r.id.toLowerCase().startsWith(lower)) continue;
    out.push({
      label: r.id,
      kind: KIND_PROPERTY,
      detail: `lint rule (${r.action})`,
      documentation: { kind: "markdown", value: r.title },
    });
  }
  return out;
}

// Find the innermost unclosed `{` in `s` (outside quotes), returning its index or -1.
function openInlineBrace(s: string): i64 {
  let quote = "";
  let escaped = false;
  let opens: usize[] = [];
  for (let i: usize = 0; i < s.length; i++) {
    const c = s.charAt(i as i64);
    if (quote === '"') {
      if (escaped) escaped = false;
      else if (c === "\\") escaped = true;
      else if (c === '"') quote = "";
    } else if (quote === "'") {
      if (c === "'") quote = "";
    } else if (c === '"' || c === "'") {
      quote = c;
    } else if (c === "{") {
      opens.push(i);
    } else if (c === "}" && opens.length > 0) {
      const _popped = opens.pop();
    }
  }
  return opens.length > 0 ? (opens[opens.length - 1]! as i64) : -1;
}

// Split an inline table body (after `{`) by top-level commas (outside quotes and `[]`).
function splitInlineEntries(body: string): { text: string; offset: usize }[] {
  let out: { text: string; offset: usize }[] = [];
  let quote = "";
  let escaped = false;
  let bracket: i64 = 0;
  let brace: i64 = 0;
  let segStart: usize = 0;
  for (let i: usize = 0; i < body.length; i++) {
    const c = body.charAt(i as i64);
    if (quote === '"') {
      if (escaped) escaped = false;
      else if (c === "\\") escaped = true;
      else if (c === '"') quote = "";
    } else if (quote === "'") {
      if (c === "'") quote = "";
    } else if (c === '"' || c === "'") {
      quote = c;
    } else if (c === "[") {
      bracket++;
    } else if (c === "]") {
      if (bracket > 0) bracket--;
    } else if (c === "{") {
      brace++;
    } else if (c === "}") {
      if (brace > 0) brace--;
    } else if (c === "," && bracket === 0 && brace === 0) {
      out.push({ text: body.slice(segStart as i64, i as i64), offset: segStart });
      segStart = i + 1;
    }
  }
  out.push({ text: body.slice(segStart as i64), offset: segStart });
  return out;
}

// Completion items at `(line, character)` in a `fish.toml` document.
export function manifestCompletions(
  text: string,
  line: usize,
  character: usize,
): ManifestCompletionItem[] {
  const lines = splitLines(text);
  if (line >= lines.length) return [];
  const rawLine = lines[line]!;
  const col: usize = Math.min(character, rawLine.length);
  const comment = commentStart(rawLine);
  if (comment >= 0 && col > (comment as usize)) return [];
  const code = comment >= 0 ? rawLine.slice(0, comment) : rawLine;
  const before = code.slice(0, Math.min(col, code.length) as i64);
  const state = sectionStateAt(lines, line);

  // 1. Inside a multi-line array for a key opened on an earlier line.
  if (state.openArrayKey !== "") {
    const spec = keySpecFor(state.section, state.openArrayKey, false);
    if (spec === undefined || spec!.values === undefined) return [];
    let used = state.openArrayValues.clone();
    collectQuotedStrings(before, used);
    const info = valueCursorInfo(before);
    return completeValues(spec!.values!, info.prefix, info.inQuote, used);
  }

  // 2. Section header position: `[` or `[pac` before any `]`.
  const trimmedBefore = before.trimStart();
  if (
    trimmedBefore.startsWith("[") &&
    !trimmedBefore.startsWith("[[") &&
    !trimmedBefore.includes("]")
  ) {
    const prefix = trimmedBefore.slice(1).trimStart().toLowerCase();
    let out: ManifestCompletionItem[] = [];
    for (const s of MANIFEST_SECTIONS) {
      if (s.containerOnly === true) continue;
      if (prefix !== "" && !s.name.toLowerCase().startsWith(prefix)) continue;
      out.push({
        label: s.name,
        kind: KIND_MODULE,
        detail: `[${s.name}]`,
        documentation: { kind: "markdown", value: s.doc },
      });
    }
    return out;
  }

  // 3. Top-level key vs value position on this line.
  const eq = topLevelEquals(before);
  if (eq < 0) {
    if (state.section === "") return [];
    const prefix = trimmedBefore;
    if (state.section === "lint")
      return completeLintRules(prefix, state.existingKeys);
    const specs = keySpecsForSection(state.section, false);
    return completeKeys(specs, prefix, state.existingKeys);
  }

  // 4. After top-level `=`: check inline table `{ ... }` first.
  const topKey = unquote(before.slice(0, eq));
  const afterEq = before.slice(eq + 1);
  const brace = openInlineBrace(afterEq);
  if (brace >= 0) {
    const inlineBody = afterEq.slice(brace + 1);
    const entries = splitInlineEntries(inlineBody);
    let inlineExisting = new Set<string>();
    for (let i: usize = 0; i + 1 < entries.length; i++) {
      const segEq = topLevelEquals(entries[i]!.text);
      if (segEq > 0) {
        const k = unquote(entries[i]!.text.slice(0, segEq));
        if (k !== "") inlineExisting.add(k);
      }
    }
    const lastSeg = entries[entries.length - 1]!.text;
    const segEq = topLevelEquals(lastSeg);
    if (segEq < 0) {
      const specs = keySpecsForSection(state.section, true);
      return completeKeys(specs, lastSeg.trimStart(), inlineExisting);
    }
    const inlineKey = unquote(lastSeg.slice(0, segEq));
    const inlineValBefore = lastSeg.slice(segEq + 1);
    const spec = keySpecFor(state.section, inlineKey, true);
    if (spec === undefined || spec!.values === undefined) return [];
    let used = new Set<string>();
    const info = valueCursorInfo(inlineValBefore);
    if (info.inArray) collectQuotedStrings(inlineValBefore, used);
    return completeValues(spec!.values!, info.prefix, info.inQuote, used);
  }

  // 5. Direct value (or single-line array) after `topKey = `.
  const info = valueCursorInfo(afterEq);
  if (state.section === "lint") {
    return completeValues(
      LINT_LEVEL_VALUES,
      info.prefix,
      info.inQuote,
      new Set<string>(),
    );
  }
  const spec = keySpecFor(state.section, topKey, false);
  if (spec === undefined || spec!.values === undefined) return [];
  let used = new Set<string>();
  if (info.inArray) collectQuotedStrings(afterEq, used);
  return completeValues(spec!.values!, info.prefix, info.inQuote, used);
}

// Find the token (quoted string or bare word) containing `col` inside `code`, if any.
function tokenAt(code: string, col: usize): TokenSpan | undefined {
  let i: usize = 0;
  while (i < code.length) {
    const c = code.charAt(i as i64);
    if (c === '"' || c === "'") {
      const q = c;
      let j = i + 1;
      let escaped = false;
      while (j < code.length) {
        const ch = code.charAt(j as i64);
        if (q === '"' && escaped) escaped = false;
        else if (q === '"' && ch === "\\") escaped = true;
        else if (ch === q) {
          j++;
          break;
        }
        j++;
      }
      if (col >= i && col < j) {
        const innerEnd = j > i + 1 && code.charAt((j - 1) as i64) === q ? j - 1 : j;
        return {
          text: code.slice((i + 1) as i64, innerEnd as i64),
          start: i,
          end: j,
          quoted: true,
        };
      }
      i = j;
      continue;
    }
    if (isWordChar(c)) {
      let j = i + 1;
      while (j < code.length && isWordChar(code.charAt(j as i64))) j++;
      if (col >= i && col < j) {
        return {
          text: code.slice(i as i64, j as i64),
          start: i,
          end: j,
          quoted: false,
        };
      }
      i = j;
      continue;
    }
    i++;
  }
  return undefined;
}

function makeRange(line: usize, start: usize, end: usize): ManifestRange {
  return {
    start: { line, character: start },
    end: { line, character: end },
  };
}

function formatKeyHover(key: Ref<ManifestKeySpec>): string {
  let text = `**\`${key.name}\`** (\`${key.valueType}\`)\n\n${key.doc}`;
  if (key.values !== undefined && key.values!.length > 0) {
    let shown: string[] = [];
    for (const v of key.values!) {
      shown.push(v.kind === "string" ? `\`"${v.value}"\`` : `\`${v.value}\``);
    }
    text += `\n\nAllowed values: ${shown.join(", ")}`;
  }
  return text;
}

function formatValueHover(
  section: string,
  keyName: string,
  val: Ref<ManifestValueSpec>,
): string {
  const rendered = val.kind === "string" ? `"${val.value}"` : val.value;
  const qualified = section === "" ? keyName : `${section}.${keyName}`;
  return `**\`${rendered}\`** (\`${qualified}\`)\n\n${val.doc}`;
}

function hoverForValue(
  section: string,
  keyName: string,
  values: Ref<ManifestValueSpec[]>,
  tok: Ref<TokenSpan>,
  line: usize,
): ManifestHover | undefined {
  for (const v of values) {
    if (v.value === tok.text) {
      return {
        value: formatValueHover(section, keyName, v),
        range: makeRange(line, tok.start, tok.end),
      };
    }
  }
  return undefined;
}

// Find the `{ ... }` span on `code` that contains `col`, if any.
function enclosingInlineTable(
  code: string,
  col: usize,
): { open: usize; close: usize } | undefined {
  let quote = "";
  let escaped = false;
  let opens: usize[] = [];
  for (let i: usize = 0; i < code.length; i++) {
    const c = code.charAt(i as i64);
    if (quote === '"') {
      if (escaped) escaped = false;
      else if (c === "\\") escaped = true;
      else if (c === '"') quote = "";
    } else if (quote === "'") {
      if (c === "'") quote = "";
    } else if (c === '"' || c === "'") {
      quote = c;
    } else if (c === "{") {
      opens.push(i);
    } else if (c === "}" && opens.length > 0) {
      const open = opens.pop()!;
      if (col > open && col < i) return { open, close: i };
    }
  }
  if (opens.length > 0) {
    const open = opens[opens.length - 1]!;
    if (col > open) return { open, close: code.length };
  }
  return undefined;
}

// Hover documentation at `(line, character)` in a `fish.toml` document, or undefined.
export function manifestHover(
  text: string,
  line: usize,
  character: usize,
): ManifestHover | undefined {
  const lines = splitLines(text);
  if (line >= lines.length) return undefined;
  const rawLine = lines[line]!;
  if (character >= rawLine.length) return undefined;
  const comment = commentStart(rawLine);
  if (comment >= 0 && character >= (comment as usize)) return undefined;
  const code = comment >= 0 ? rawLine.slice(0, comment) : rawLine;
  if (character >= code.length) return undefined;

  // 1. Section header `[section]`
  const header = sectionHeaderOf(code);
  if (header !== undefined) {
    if (character < header!.open || character > header!.close) return undefined;
    const secName = header!.name;
    if (secName === "") return undefined;
    const idx = manifestSectionIndex(secName);
    if (idx >= 0) {
      const spec = MANIFEST_SECTIONS[idx as usize]!.clone();
      return {
        value: "```toml\n[" + spec.name + "]\n```\n\n" + spec.doc,
        range: makeRange(line, header!.open, header!.close + 1),
      };
    }
    const parent = parentDependencySection(secName);
    if (parent !== undefined) {
      const pIdx = manifestSectionIndex(parent!);
      if (pIdx >= 0) {
        const spec = MANIFEST_SECTIONS[pIdx as usize]!.clone();
        return {
          value: "```toml\n[" + secName + "]\n```\n\n" + spec.doc,
          range: makeRange(line, header!.open, header!.close + 1),
        };
      }
    }
    return undefined;
  }

  const state = sectionStateAt(lines, line);

  // 2. Multi-line array value hover.
  if (state.openArrayKey !== "") {
    const tok = tokenAt(code, character);
    if (tok === undefined) return undefined;
    const spec = keySpecFor(state.section, state.openArrayKey, false);
    if (spec === undefined || spec!.values === undefined) return undefined;
    return hoverForValue(state.section, spec!.name, spec!.values!, tok!, line);
  }

  if (state.section === "") return undefined;

  const eq = topLevelEquals(code);
  const tok = tokenAt(code, character);
  if (tok === undefined) return undefined;

  // 3. Key name hover (before top-level `=`, or a bare key line without `=` yet).
  if (eq < 0 || character < (eq as usize)) {
    if (state.section === "lint") {
      for (const r of LINT_RULES) {
        if (r.id === tok!.text) {
          return {
            value: `**\`${r.id}\`** (lint rule, \`${r.action}\`)\n\n${r.title}`,
            range: makeRange(line, tok!.start, tok!.end),
          };
        }
      }
      return undefined;
    }
    const spec = keySpecFor(state.section, tok!.text, false);
    if (spec === undefined) return undefined;
    return {
      value: formatKeyHover(spec!),
      range: makeRange(line, tok!.start, tok!.end),
    };
  }

  // 4. Value side (after top-level `=`).
  if (character === (eq as usize)) return undefined;
  const topKey = unquote(code.slice(0, eq));

  // 4a. Inline table `{ key = value, ... }`
  const inline = enclosingInlineTable(code, character);
  if (inline !== undefined && inline!.open > (eq as usize)) {
    const bodyStart = inline!.open + 1;
    const body = code.slice(bodyStart as i64, inline!.close as i64);
    const entries = splitInlineEntries(body);
    const relCol = character - bodyStart;
    for (const seg of entries) {
      const segEnd = seg.offset + seg.text.length;
      if (relCol < seg.offset || relCol > segEnd) continue;
      const segEq = topLevelEquals(seg.text);
      const localCol = relCol - seg.offset;
      if (segEq < 0 || localCol < (segEq as usize)) {
        const spec = keySpecFor(state.section, tok!.text, true);
        if (spec === undefined) return undefined;
        return {
          value: formatKeyHover(spec!),
          range: makeRange(line, tok!.start, tok!.end),
        };
      }
      if (localCol === (segEq as usize)) return undefined;
      const inlineKey = unquote(seg.text.slice(0, segEq));
      const spec = keySpecFor(state.section, inlineKey, true);
      if (spec === undefined || spec!.values === undefined) return undefined;
      return hoverForValue(state.section, spec!.name, spec!.values!, tok!, line);
    }
    return undefined;
  }

  // 4b. Direct value or single-line array value.
  if (state.section === "lint") {
    return hoverForValue(state.section, topKey, LINT_LEVEL_VALUES, tok!, line);
  }
  const spec = keySpecFor(state.section, topKey, false);
  if (spec === undefined || spec!.values === undefined) return undefined;
  return hoverForValue(state.section, spec!.name, spec!.values!, tok!, line);
}
