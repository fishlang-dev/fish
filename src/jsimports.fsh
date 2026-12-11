// What a JS file imports and exports, read from its tokens as es-module-lexer and Node's
// cjs-module-lexer read them, without parsing: a package's JS may use any syntax the engine
// takes, so the scan keeps going past whatever it doesn't follow.

// An import of another module. `names` are those a static import or re-export takes from it:
// "default", "*" for its whole namespace, or an exported name.
// `start` and `end` are the byte offsets of the specifier's string literal, quotes included.
export type JsImport = {
  specifier: string;
  kind: "import" | "dynamic" | "require";
  names: string[];
  start: usize;
  end: usize;
};

// `esm`: the file has a top-level import or export, or reads `import.meta`, as Node detects an
// ES module. `exported` and `reexported` are a CommonJS file's names and the modules it exports
// whole, as cjs-module-lexer finds them.
export type JsScan = {
  imports: JsImport[];
  esm: boolean;
  exported: string[];
  reexported: string[];
};

// A token: an identifier or keyword, a string's value, a punctuator, or anything else (numbers,
// regexes and template pieces). `top` marks one outside every brace; `start` and `end` are its
// byte offsets.
type Tok = {
  kind: "ident" | "string" | "punct" | "other";
  text: string;
  top: boolean;
  start: usize;
  end: usize;
};

// The punctuators the scan tells apart, longest first; any other character is one of its own.
const PUNCT = [
  "...",
  "===",
  "!==",
  "**=",
  "<<=",
  ">>=",
  ">>>",
  "&&=",
  "||=",
  "??=",
  "=>",
  "==",
  "!=",
  "<=",
  ">=",
  "&&",
  "||",
  "??",
  "?.",
  "++",
  "--",
  "+=",
  "-=",
  "*=",
  "/=",
  "%=",
  "&=",
  "|=",
  "^=",
  "**",
  "<<",
  ">>",
];

// Keywords after which a `/` starts a regex rather than dividing.
const BEFORE_EXPRESSION = new Set([
  "return",
  "typeof",
  "instanceof",
  "in",
  "of",
  "new",
  "delete",
  "void",
  "throw",
  "case",
  "do",
  "else",
  "yield",
  "await",
  "extends",
]);
// Punctuators after which a `{` opens an object rather than a block.
const BEFORE_OBJECT = new Set([
  "(",
  ",",
  "=",
  ":",
  "[",
  "?",
  "!",
  "&&",
  "||",
  "??",
  "+",
  "-",
  "*",
  "%",
  "<",
  ">",
  "==",
  "===",
  "!=",
  "!==",
  "...",
  "+=",
  "-=",
  "||=",
  "&&=",
  "??=",
]);

function identByte(c: u8): boolean {
  return (
    (c >= 97 && c <= 122) ||
    (c >= 65 && c <= 90) ||
    (c >= 48 && c <= 57) ||
    c === 95 ||
    c === 36 ||
    c === 92 ||
    c >= 128
  );
}

function isSpace(c: u8): boolean {
  return c === 32 || c === 9 || c === 10 || c === 13 || c === 11 || c === 12;
}

// Splits JS source into tokens, deciding a `/` by what precedes it.
function tokens(bytes: Ref<u8[]>): Tok[] {
  let out: Tok[] = [];
  const decoder = new TextDecoder();
  // What each open `{` is: a block, an object, or a template's substitution, whose `}` resumes
  // the template.
  let braces: string[] = [];
  // Whether each open `(` follows `if`, `while`, `for` or `with`, after which a regex may start.
  let parens: boolean[] = [];
  let closedCondition = false;
  let closedBlock = false;
  let i: usize = 0;
  const n = bytes.length;
  let resumeTemplate = false;
  while (i < n || resumeTemplate) {
    if (resumeTemplate) {
      resumeTemplate = false;
      const [end, more] = templateEnd(bytes, i);
      const resumed = i;
      i = end;
      if (more) braces.push("template");
      out.push({
        kind: "other",
        text: "`",
        top: braces.length === 0,
        start: resumed,
        end,
      });
      continue;
    }
    const c = bytes[i]!;
    if (isSpace(c)) {
      i++;
      continue;
    }
    const next: u8 = i + 1 < n ? bytes[i + 1]! : 0;
    if (c === 47 && next === 47) {
      while (i < n && bytes[i]! !== 10) i++;
      continue;
    }
    if (c === 47 && next === 42) {
      i += 2;
      while (i < n && !(bytes[i]! === 42 && i + 1 < n && bytes[i + 1]! === 47))
        i++;
      i += 2;
      continue;
    }
    if (c === 35 && next === 33 && i === 0) {
      while (i < n && bytes[i]! !== 10) i++;
      continue;
    }
    const top = braces.length === 0;
    const from = i;
    if (c === 34 || c === 39) {
      const start = i + 1;
      i++;
      while (i < n && bytes[i]! !== c && bytes[i]! !== 10)
        i += bytes[i]! === 92 ? 2 : 1;
      i++;
      out.push({
        kind: "string",
        text: unescaped(
          decoder.decode(
            bytes.slice(start as i64, (i - 1 < n ? i - 1 : n) as i64),
          ),
        ),
        top,
        start: from,
        end: i < n ? i : n,
      });
      continue;
    }
    if (c === 96) {
      const [end, more] = templateEnd(bytes, i + 1);
      i = end;
      if (more) braces.push("template");
      out.push({ kind: "other", text: "`", top, start: from, end: i });
      continue;
    }
    if (identByte(c) && !(c >= 48 && c <= 57)) {
      const start = i;
      while (i < n && identByte(bytes[i]!)) i++;
      out.push({
        kind: "ident",
        text: decoder.decode(bytes.slice(start as i64, i as i64)),
        top,
        start,
        end: i,
      });
      continue;
    }
    if ((c >= 48 && c <= 57) || (c === 46 && next >= 48 && next <= 57)) {
      while (
        i < n &&
        (identByte(bytes[i]!) ||
          bytes[i]! === 46 ||
          ((bytes[i]! === 43 || bytes[i]! === 45) &&
            (bytes[i - 1]! === 101 || bytes[i - 1]! === 69)))
      )
        i++;
      out.push({ kind: "other", text: "0", top, start: from, end: i });
      continue;
    }
    if (c === 47 && regexAllowed(out, closedCondition, closedBlock)) {
      i = regexEnd(bytes, i + 1);
      out.push({ kind: "other", text: "/", top, start: from, end: i });
      continue;
    }
    let p = String.fromCharCode(c as u16);
    for (const q of PUNCT) {
      if (startsWith(bytes, i, q)) {
        p = q;
        break;
      }
    }
    i += p.length;
    closedCondition = false;
    closedBlock = false;
    if (p === "(") {
      const last = out.length > 0 ? out[out.length - 1]!.text : "";
      parens.push(
        out.length > 0 &&
          out[out.length - 1]!.kind === "ident" &&
          (last === "if" ||
            last === "while" ||
            last === "for" ||
            last === "with"),
      );
    } else if (p === ")") {
      closedCondition = parens.length > 0 && parens.pop()!;
    } else if (p === "{") {
      braces.push(opensObject(out) ? "object" : "block");
    } else if (p === "}") {
      const open = braces.pop();
      if (open === "template") {
        resumeTemplate = true;
        continue;
      }
      closedBlock = open !== "object";
    }
    out.push({
      kind: "punct",
      text: p,
      top: braces.length === 0,
      start: from,
      end: i,
    });
  }
  out.push({ kind: "other", text: "", top: true, start: n, end: n });
  return out;
}

function startsWith(bytes: Ref<u8[]>, at: usize, s: string): boolean {
  if (at + s.length > bytes.length) return false;
  for (let k: usize = 0; k < s.length; k++)
    if (bytes[at + k]! !== (s.charCodeAt(k) as u8)) return false;
  return true;
}

// Where a template piece starting at `from` ends, past its closing backtick or its `${`, and
// whether a substitution follows.
function templateEnd(bytes: Ref<u8[]>, from: usize): [usize, boolean] {
  let i = from;
  while (i < bytes.length) {
    const c = bytes[i]!;
    if (c === 92) i += 2;
    else if (c === 96) return [i + 1, false];
    else if (c === 36 && i + 1 < bytes.length && bytes[i + 1]! === 123)
      return [i + 2, true];
    else i++;
  }
  return [bytes.length, false];
}

// Where a regex whose body starts at `from` ends, past its flags.
function regexEnd(bytes: Ref<u8[]>, from: usize): usize {
  let i = from;
  let inClass = false;
  while (i < bytes.length) {
    const c = bytes[i]!;
    if (c === 10) return i;
    if (c === 92) i += 2;
    else {
      if (c === 91) inClass = true;
      else if (c === 93) inClass = false;
      else if (c === 47 && !inClass) break;
      i++;
    }
  }
  i++;
  while (i < bytes.length && identByte(bytes[i]!)) i++;
  return i;
}

// Whether a `/` after these tokens starts a regex: at the start, after an operator, a keyword
// that an expression follows, a block's `}` or a condition's `)`.
function regexAllowed(
  out: Ref<Tok[]>,
  closedCondition: boolean,
  closedBlock: boolean,
): boolean {
  if (out.length === 0) return true;
  const last: Ref<Tok> = out[out.length - 1]!;
  if (last.kind === "string" || last.kind === "other") return false;
  if (last.kind === "ident") return BEFORE_EXPRESSION.has(last.text);
  if (last.text === ")") return closedCondition;
  if (last.text === "}") return closedBlock;
  return last.text !== "]" && last.text !== "++" && last.text !== "--";
}

function opensObject(out: Ref<Tok[]>): boolean {
  if (out.length === 0) return false;
  const last: Ref<Tok> = out[out.length - 1]!;
  if (last.kind === "ident")
    return (
      last.text === "return" ||
      last.text === "typeof" ||
      last.text === "yield" ||
      last.text === "await"
    );
  return last.kind === "punct" && BEFORE_OBJECT.has(last.text);
}

// A string's value with its common escapes undone; a specifier rarely has any.
function unescaped(raw: string): string {
  if (!raw.includes("\\")) return raw;
  return raw.replace(
    /\\(u\{[0-9a-fA-F]+\}|u[0-9a-fA-F]{4}|x[0-9a-fA-F]{2}|\r?\n|.)/g,
    (_m, e: string) => {
      if (e.startsWith("u{"))
        return String.fromCodePoint((parseInt(e.slice(2, -1), 16) ?? 0) as u32);
      if (e.startsWith("u") && e.length === 5)
        return String.fromCharCode((parseInt(e.slice(1), 16) ?? 0) as u16);
      if (e.startsWith("x") && e.length === 3)
        return String.fromCharCode((parseInt(e.slice(1), 16) ?? 0) as u16);
      if (e === "n") return "\n";
      if (e === "t") return "\t";
      if (e === "\n" || e === "\r\n") return "";
      return e;
    },
  );
}

function isPunct(t: Ref<Tok>, text: string): boolean {
  return t.kind === "punct" && t.text === text;
}

function isIdent(t: Ref<Tok>, text: string): boolean {
  return t.kind === "ident" && t.text === text;
}

// Whether the token before `i` is a member access, so `i` is a property name, not a keyword.
function afterDot(ts: Ref<Tok[]>, i: usize): boolean {
  return i > 0 && (isPunct(ts[i - 1]!, ".") || isPunct(ts[i - 1]!, "?."));
}

// The token at `k`, or past the end the empty one `tokens` ends with.
function tokAt(ts: Ref<Tok[]>, k: usize): Ref<Tok> {
  return ts[k < ts.length ? k : ts.length - 1]!;
}

// The imports, exports and module kind of JS source.
export function scanJs(src: string): JsScan {
  const bytes = [...new TextEncoder().encode(src)];
  const ts = tokens(bytes);
  let scan: JsScan = { imports: [], esm: false, exported: [], reexported: [] };
  for (let i: usize = 0; i < ts.length; i++) {
    const t: Ref<Tok> = ts[i]!;
    if (t.kind !== "ident") continue;
    if (afterDot(ts, i)) {
      if (t.text === "defineProperty") commonJsExport(ts, i, scan);
      continue;
    }
    if (t.text === "import") {
      const next = tokAt(ts, i + 1);
      if (isPunct(next, "(")) {
        if (
          tokAt(ts, i + 2).kind === "string" &&
          (isPunct(tokAt(ts, i + 3), ")") || isPunct(tokAt(ts, i + 3), ","))
        )
          scan.imports.push({
            specifier: tokAt(ts, i + 2).text,
            kind: "dynamic",
            names: [],
            start: tokAt(ts, i + 2).start,
            end: tokAt(ts, i + 2).end,
          });
      } else if (isPunct(next, ".")) {
        if (isIdent(tokAt(ts, i + 2), "meta")) scan.esm = true;
      } else if (t.top) {
        staticImport(ts, i + 1, true, scan);
      }
    } else if (t.text === "export" && t.top) {
      scan.esm = true;
      const next = tokAt(ts, i + 1);
      if (isPunct(next, "*") || isPunct(next, "{"))
        staticImport(ts, i + 1, false, scan);
    } else if (
      t.text === "require" &&
      isPunct(tokAt(ts, i + 1), "(") &&
      tokAt(ts, i + 2).kind === "string" &&
      isPunct(tokAt(ts, i + 3), ")") &&
      !(i > 0 && isIdent(ts[i - 1]!, "function"))
    ) {
      scan.imports.push({
        specifier: tokAt(ts, i + 2).text,
        kind: "require",
        names: [],
        start: tokAt(ts, i + 2).start,
        end: tokAt(ts, i + 2).end,
      });
    } else {
      commonJsExport(ts, i, scan);
    }
  }
  return scan;
}

// An import or re-export statement whose clause starts at `from`: the names it takes, up to its
// `from` and specifier. A local `export { a }` has no specifier and imports nothing.
function staticImport(
  ts: Ref<Tok[]>,
  from: usize,
  importing: boolean,
  scan: Mut<JsScan>,
): void {
  let names: string[] = [];
  let inBraces = false;
  let k = from;
  if (importing && k < ts.length && ts[k]!.kind === "string") {
    scan.esm = true;
    scan.imports.push({
      specifier: ts[k]!.text,
      kind: "import",
      names,
      start: ts[k]!.start,
      end: ts[k]!.end,
    });
    return;
  }
  for (; k < ts.length; k++) {
    const t: Ref<Tok> = ts[k]!;
    if (inBraces) {
      if (isPunct(t, "}")) inBraces = false;
      else if (
        (t.kind === "ident" || t.kind === "string") &&
        (isPunct(ts[k - 1]!, "{") || isPunct(ts[k - 1]!, ","))
      )
        names.push(t.text);
      continue;
    }
    if (isPunct(t, "{")) inBraces = true;
    else if (isPunct(t, "*")) names.push("*");
    else if (
      isIdent(t, "from") &&
      k + 1 < ts.length &&
      ts[k + 1]!.kind === "string"
    ) {
      scan.esm = true;
      scan.imports.push({
        specifier: ts[k + 1]!.text,
        kind: "import",
        names,
        start: ts[k + 1]!.start,
        end: ts[k + 1]!.end,
      });
      return;
    } else if (t.kind === "ident" && importing && k === from)
      names.push("default");
    else if (isPunct(t, ";") || (t.kind !== "ident" && !isPunct(t, ","))) {
      if (importing) scan.esm = true;
      return;
    }
  }
}

// A CommonJS export at `i`, as cjs-module-lexer reads one: `exports.a =`, `module.exports.a =`,
// `exports["a"] =`, `Object.defineProperty(exports, "a", ...)`, the keys of
// `module.exports = { ... }`, and `module.exports = require("m")` or `__exportStar(require("m"))`,
// which export the names of `m`.
function commonJsExport(ts: Ref<Tok[]>, i: usize, scan: Mut<JsScan>): void {
  const t: Ref<Tok> = ts[i]!;
  let k = i;
  if (
    t.text === "module" &&
    isPunct(tokAt(ts, i + 1), ".") &&
    isIdent(tokAt(ts, i + 2), "exports")
  )
    k = i + 2;
  else if (t.text !== "exports") {
    if (
      t.text === "defineProperty" &&
      i >= 2 &&
      isIdent(ts[i - 2]!, "Object") &&
      isPunct(ts[i - 1]!, ".") &&
      isPunct(tokAt(ts, i + 1), "(")
    ) {
      let e = i + 2;
      if (
        isIdent(tokAt(ts, e), "module") &&
        isPunct(tokAt(ts, e + 1), ".") &&
        isIdent(tokAt(ts, e + 2), "exports")
      )
        e += 3;
      else if (isIdent(tokAt(ts, e), "exports")) e += 1;
      else return;
      if (isPunct(tokAt(ts, e), ",") && tokAt(ts, e + 1).kind === "string")
        scan.exported.push(tokAt(ts, e + 1).text);
      return;
    }
    if (
      (t.text.endsWith("__exportStar") || t.text === "__export") &&
      isPunct(tokAt(ts, i + 1), "(") &&
      isIdent(tokAt(ts, i + 2), "require") &&
      isPunct(tokAt(ts, i + 3), "(") &&
      tokAt(ts, i + 4).kind === "string"
    ) {
      scan.reexported.push(tokAt(ts, i + 4).text);
    }
    return;
  }
  const after = tokAt(ts, k + 1);
  if (
    isPunct(after, ".") &&
    tokAt(ts, k + 2).kind === "ident" &&
    isPunct(tokAt(ts, k + 3), "=")
  ) {
    scan.exported.push(tokAt(ts, k + 2).text);
  } else if (
    isPunct(after, "[") &&
    tokAt(ts, k + 2).kind === "string" &&
    isPunct(tokAt(ts, k + 3), "]") &&
    isPunct(tokAt(ts, k + 4), "=")
  ) {
    scan.exported.push(tokAt(ts, k + 2).text);
  } else if (k !== i && isPunct(after, "=")) {
    if (
      isIdent(tokAt(ts, k + 2), "require") &&
      isPunct(tokAt(ts, k + 3), "(") &&
      tokAt(ts, k + 4).kind === "string"
    )
      scan.reexported.push(tokAt(ts, k + 4).text);
    else if (isPunct(tokAt(ts, k + 2), "{")) objectKeys(ts, k + 3, scan);
  }
}

// The keys of an object literal whose first key is at `from`, values skipped, a spread of
// `require("m")` exporting the names of `m`.
function objectKeys(ts: Ref<Tok[]>, from: usize, scan: Mut<JsScan>): void {
  let depth: usize = 0;
  let expectKey = true;
  for (let k = from; k < ts.length; k++) {
    const t: Ref<Tok> = ts[k]!;
    if (
      t.kind === "punct" &&
      (t.text === "{" || t.text === "(" || t.text === "[")
    )
      depth++;
    else if (
      t.kind === "punct" &&
      (t.text === "}" || t.text === ")" || t.text === "]")
    ) {
      if (depth === 0) return;
      depth--;
    } else if (depth === 0 && isPunct(t, ",")) expectKey = true;
    else if (depth === 0 && expectKey) {
      expectKey = false;
      if (
        isPunct(t, "...") &&
        k + 3 < ts.length &&
        isIdent(ts[k + 1]!, "require") &&
        ts[k + 3]!.kind === "string"
      )
        scan.reexported.push(ts[k + 3]!.text);
      else if (
        t.kind === "ident" &&
        (t.text === "get" || t.text === "set" || t.text === "async") &&
        k + 1 < ts.length &&
        ts[k + 1]!.kind === "ident"
      )
        scan.exported.push(ts[k + 1]!.text);
      else if (t.kind === "ident" || t.kind === "string")
        scan.exported.push(t.text);
    }
  }
}
