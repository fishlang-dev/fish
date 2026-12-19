// `fishc explore`: a local page showing a file's source beside the LLVM IR of its own functions and
// the assembly clang makes of that IR, each piece linked to the others by the source span it came
// from, with moves, loans and drops marked on the source. The IR is codegen's with its `-g` marks,
// which give every instruction its span; the assembly is clang's from the same IR with its line
// tables, whose `.loc` line and column is the start of that span.
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { lineStarts } from "./diag.fsh";
import { cacheDir } from "./target.fsh";

// A line of a pane and the span it came from, as offsets into the source, -1 for none. An
// assembly line knows only where its span starts.
export type IrLine = { text: string; start: i64; end: i64 };
export type AsmLine = { text: string; at: i64 };
export type Drop = { start: usize; end: usize; text: string };
export type Explored = { ir: IrLine[]; asm: AsmLine[]; drops: Drop[] };

const FN = /^ {2};fsh\.fn (\d+) \d+$/;
const AT = /^ {2};fsh\.at (\d+) (\d+)$/;
const DROP =
  /^ {2}(?:call|invoke) void @(?:fsh\.(?:element\.)?drop\.|fsh_rt_\w+_(?:release|drop)\()/;
// A binding's slot is named `%<name>.<id>`; a temporary has no dot.
const SLOT = /^%([A-Za-z_$][\w$]*)\.\d+$/;
const LOAD = /^ {2}(%[\w.$-]+) = load .*, ptr (%[\w.$-]+)$/;
const ARG = /^[^,)]*?(%[\w.$-]+)[,)]/;
const LABEL = /^(?:"_?(fsh\.[^"]*)"|_?(fsh\.[^\s:"]+)):/;
const FILE = /^\s*\.file\s+(\d+)\s+"([^"]*)"(?:\s+"([^"]*)")?/;
const LOC = /^\s*\.loc\s+(\d+)\s+(\d+)\s+(\d+)/;

// What a drop call gives back, said from the slot it reads when it reads one.
function dropText(
  line: string,
  loads: Ref<Map<string, string>>,
  unwinding: boolean,
): string {
  const arg = ARG.exec(line.slice(line.indexOf("(") + 1));
  let operand = arg === null ? "" : arg[1]!;
  if (!SLOT.test(operand)) operand = loads.get(operand) ?? "";
  const slot = SLOT.exec(operand);
  const what = slot === null ? "a temporary" : `'${slot[1]!}'`;
  return `${what} is dropped here${unwinding ? " while unwinding" : ""}`;
}

// The IR of the functions whose marks put them in the first `length` offsets, the entry file's
// own, with the marks left out and each instruction given its span; the drops they make; and the
// functions' symbols.
export function exploredIr(
  ir: string,
  length: usize,
): { lines: IrLine[]; drops: Drop[]; symbols: Set<string> } {
  let lines: IrLine[] = [];
  let drops: Drop[] = [];
  let symbols = new Set<string>();
  let held: IrLine[] = [];
  let found: Drop[] = [];
  let loads = new Map<string, string>();
  let inside = false;
  let kept = false;
  let unwinding = false;
  let start: i64 = -1;
  let end: i64 = -1;
  for (const line of ir.split("\n")) {
    if (line.startsWith("define ")) {
      inside = true;
      kept = false;
      unwinding = false;
      start = -1;
      end = -1;
      held = [{ text: line, start: -1, end: -1 }];
      found = [];
      loads.clear();
      continue;
    }
    if (!inside) continue;
    const fn = FN.exec(line);
    if (fn !== null) {
      kept = (Number(fn[1]!)! as usize) < length;
      const header = held[0]!.text;
      if (kept)
        symbols.add(
          header
            .slice(header.indexOf("@") + 1, header.indexOf("("))
            .replaceAll('"', ""),
        );
      continue;
    }
    const at = AT.exec(line);
    if (at !== null) {
      start = Number(at[1]!)! as i64;
      end = Number(at[2]!)! as i64;
      continue;
    }
    if (line.startsWith("  ;fsh.")) continue;
    if (/^[\w.$-]+:$/.test(line)) unwinding = false;
    else if (line.includes(" landingpad ")) unwinding = true;
    const load = LOAD.exec(line);
    if (load !== null) loads.set(load[1]!, load[2]!);
    if (start >= 0 && DROP.test(line))
      found.push({
        start: start as usize,
        end: end as usize,
        text: dropText(line, loads, unwinding),
      });
    held.push(
      line.startsWith("  ")
        ? { text: line, start, end }
        : { text: line, start: -1, end: -1 },
    );
    if (line !== "}") continue;
    inside = false;
    if (!kept) continue;
    if (lines.length > 0) lines.push({ text: "", start: -1, end: -1 });
    for (const l of held) lines.push({ ...l });
    for (const d of found) drops.push({ ...d });
  }
  return { lines, drops, symbols };
}

// The assembly of the functions `symbols` names, without its call-frame and line directives, each
// instruction given where in `src`, the text of `file`, its span starts.
export function exploredAsm(
  asm: string,
  file: string,
  src: string,
  symbols: Ref<Set<string>>,
): AsmLine[] {
  const starts = lineStarts(src);
  let lines: AsmLine[] = [];
  let files = new Set<string>();
  let kept = false;
  let at: i64 = -1;
  for (const line of asm.split("\n")) {
    const named = FILE.exec(line);
    if (named !== null) {
      const path =
        named[3] === undefined ? named[2]! : join(named[2]!, named[3]!);
      if (resolve(path) === resolve(file)) files.add(named[1]!);
      continue;
    }
    const label = LABEL.exec(line);
    if (label !== null) {
      kept = symbols.has(label[1] ?? label[2]!);
      at = -1;
      if (kept && lines.length > 0) lines.push({ text: "", at: -1 });
    }
    if (!kept) continue;
    const loc = LOC.exec(line);
    if (loc !== null) {
      const row = Number(loc[2]!)! as usize;
      at =
        files.has(loc[1]!) && row >= 1 && row <= starts.length
          ? ((starts[row - 1]! +
              Math.max(1, Number(loc[3]!)! as usize) -
              1) as i64)
          : -1;
      continue;
    }
    if (line.includes(".cfi_endproc")) kept = false;
    if (/^\s*\.cfi_/.test(line)) continue;
    lines.push({ text: line, at: label !== null ? -1 : at });
  }
  return lines;
}

// `src`, the text of `file`, its moves and loans as `explain-borrows --json` gives them, and its
// code, as one self-contained page. `note` says why there is no code, when there is none.
export function explorePage(
  src: string,
  file: string,
  borrows: string,
  code: Ref<Explored>,
  note: string,
): string {
  const ir = code.ir
    .map((l) => `[${JSON.stringify(l.text)},${l.start},${l.end}]`)
    .join(",");
  const asm = code.asm
    .map((l) => `[${JSON.stringify(l.text)},${l.at}]`)
    .join(",");
  const drops = code.drops
    .map((d) => `[${d.start},${d.end},${JSON.stringify(d.text)}]`)
    .join(",");
  const data = `{"file":${JSON.stringify(file)},"src":${JSON.stringify(src)},"borrows":${borrows},"drops":[${drops}],"ir":[${ir}],"asm":[${asm}],"note":${JSON.stringify(note)}}`;
  const title = file.replaceAll("&", "&amp;").replaceAll("<", "&lt;");
  // `<` escaped keeps a `</script>` in the source from ending the data early.
  return `<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>Explore ${title}</title>
<style>
:root{--move:#d97706;--shared:#2563eb;--mut:#c026d3;--drop:#059669;--conflict:#dc2626;--on:#facc15;--bg:#fff;--fg:#1f2328;--dim:#6e7781;--line:#eaeef2}
@media (prefers-color-scheme:dark){:root{--bg:#0d1117;--fg:#e6edf3;--dim:#8b949e;--line:#21262d;--on:#854d0e}}
body{margin:0;font:14px/1.4 system-ui,sans-serif;background:var(--bg);color:var(--fg);height:100vh;display:flex;flex-direction:column}
header{padding:10px 16px;border-bottom:1px solid var(--line)}h1{font-size:16px;margin:0 0 4px}
.key span{margin-right:14px}.key i{display:inline-block;width:10px;height:10px;border-radius:5px;margin-right:4px;vertical-align:-1px}
main{flex:1;display:flex;min-height:0}
section{flex:1;min-width:0;display:flex;flex-direction:column;border-right:1px solid var(--line)}
h2{font-size:13px;margin:0;padding:6px 12px;border-bottom:1px solid var(--line);color:var(--dim)}
.pane{flex:1;overflow:auto;font:12px/18px ui-monospace,SFMono-Regular,Menlo,monospace;white-space:pre;padding:4px 0}
.l{min-height:18px;padding-right:12px}.n{display:inline-block;width:4ch;margin-right:2ch;text-align:right;color:var(--dim);user-select:none}
.linked{cursor:pointer}.pane .l.linked:hover,.on{background:var(--on)}
.move{background:color-mix(in srgb,var(--move) 25%,transparent)}.shared{background:color-mix(in srgb,var(--shared) 20%,transparent)}
.mut{background:color-mix(in srgb,var(--mut) 22%,transparent)}.drop{border-bottom:2px dotted var(--drop)}.conflict{text-decoration:wavy underline var(--conflict)}
.empty{padding:8px 12px;color:var(--dim);white-space:normal}
</style></head><body>
<header><h1>${title}</h1><div class="key"><span><i style="background:var(--move)"></i>move</span><span><i style="background:var(--shared)"></i>shared loan</span><span><i style="background:var(--mut)"></i>mutable loan</span><span><i style="background:var(--drop)"></i>drop</span><span><i style="background:var(--conflict)"></i>conflict</span> hover or click anything to see what it became</div></header>
<main><section><h2>Source</h2><div class="pane" id="src"></div></section><section><h2>LLVM IR</h2><div class="pane" id="ir"></div></section><section><h2>Assembly</h2><div class="pane" id="asm"></div></section></main>
<script type="application/json" id="data">${data.replaceAll("<", "\\u003c")}</script>
<script>
var D = JSON.parse(document.getElementById("data").textContent);
var src = D.src;
var marks = [];
D.borrows.events.forEach(function (e) {
  var kind = e.kind === "borrow" ? (e.mutable ? "mut" : "shared") : e.kind;
  marks.push({ start: e.start, end: Math.max(e.end, e.start + 1), kind: kind, text: e.message + (e.note ? "\\nline " + e.note.line + ": " + e.note.message : "") });
});
D.drops.forEach(function (d) { marks.push({ start: d[0], end: Math.max(d[1], d[0] + 1), kind: "drop", text: d[2] }); });
var spans = {};
D.ir.forEach(function (l) { if (l[1] >= 0) spans[l[1] + "-" + l[2]] = [l[1], l[2]]; });
var ranges = Object.keys(spans).map(function (k) { return spans[k]; });
function innermost(test) {
  var best = null;
  ranges.forEach(function (r) { if (test(r) && (best === null || r[1] - r[0] < best[1] - best[0])) best = r; });
  return best;
}
var pieces = [], irLines = [], asmLines = [];
function line(pane, n) {
  var div = document.createElement("div");
  div.className = "l";
  if (n !== null) { var num = document.createElement("span"); num.className = "n"; num.textContent = n; div.appendChild(num); }
  pane.appendChild(div);
  return div;
}
var cuts = {};
cuts[src.length] = true;
var starts = [0];
for (var i = 0; i < src.length; i++) if (src[i] === "\\n") { starts.push(i + 1); cuts[i] = true; cuts[i + 1] = true; }
ranges.concat(marks.map(function (m) { return [m.start, m.end]; })).forEach(function (r) { cuts[r[0]] = true; cuts[r[1]] = true; });
var at = Object.keys(cuts).map(Number).sort(function (a, b) { return a - b; });
var srcPane = document.getElementById("src");
starts.forEach(function (from, n) {
  var to = n + 1 < starts.length ? starts[n + 1] - 1 : src.length;
  if (n + 1 === starts.length && from === src.length && n > 0) return;
  var div = line(srcPane, n + 1);
  at.forEach(function (a, k) {
    var b = at[k + 1];
    if (b === undefined || a < from || b > to || a === b) return;
    var piece = document.createElement("span");
    piece.textContent = src.slice(a, b);
    var over = marks.filter(function (m) { return m.start <= a && m.end >= b; });
    piece.className = over.map(function (m) { return m.kind; }).join(" ");
    if (over.length > 0) piece.title = over.map(function (m) { return m.text; }).join("\\n");
    piece.dataset.a = a;
    div.appendChild(piece);
    pieces.push(piece);
  });
});
function fill(pane, rows, link, list, why) {
  if (rows.length === 0) { var p = document.createElement("div"); p.className = "empty"; p.textContent = why; pane.appendChild(p); return; }
  rows.forEach(function (r) {
    var div = line(pane, null);
    div.appendChild(document.createTextNode(r[0]));
    var span = link(r);
    if (span !== null) { div.classList.add("linked"); div.span = span; }
    list.push(div);
  });
}
fill(document.getElementById("ir"), D.ir, function (r) { return r[1] >= 0 ? [r[1], r[2]] : null; }, irLines, D.note || "no code of this file's own");
fill(document.getElementById("asm"), D.asm, function (r) { return r[1] >= 0 ? innermost(function (s) { return s[0] === r[1]; }) || [r[1], r[1] + 1] : null; }, asmLines, D.note || "no code of this file's own");
var lit = [];
function show(span, from) {
  lit.forEach(function (el) { el.classList.remove("on"); });
  lit = [];
  if (span === null) return;
  pieces.forEach(function (p) { var a = Number(p.dataset.a); if (a >= span[0] && a < Math.max(span[1], span[0] + 1)) lit.push(p); });
  irLines.forEach(function (d) { if (d.span && d.span[0] === span[0] && d.span[1] === span[1]) lit.push(d); });
  asmLines.forEach(function (d) { if (d.span && d.span[0] === span[0]) lit.push(d); });
  lit.forEach(function (el) { el.classList.add("on"); });
  if (from === undefined) return;
  ["src", "ir", "asm"].forEach(function (id) {
    if (id === from) return;
    var first = document.querySelector("#" + id + " .on");
    if (first) first.scrollIntoView({ block: "nearest" });
  });
}
pieces.forEach(function (p) {
  var a = Number(p.dataset.a);
  var span = innermost(function (r) { return r[0] <= a && a < r[1]; });
  if (span === null) return;
  p.classList.add("linked");
  p.addEventListener("mouseenter", function () { show(span); });
  p.addEventListener("click", function () { show(span, "src"); });
});
[[irLines, "ir"], [asmLines, "asm"]].forEach(function (pair) {
  pair[0].forEach(function (d) {
    if (!d.span) return;
    d.addEventListener("mouseenter", function () { show(d.span); });
    d.addEventListener("click", function () { show(d.span, pair[1]); });
  });
});
</script></body></html>
`;
}

// The server's source. It holds no backtick, backslash or dollar-brace, so it is kept here as written.
const SERVER = `// The server 'fishc explore' runs: one page, read once and answered at every path.
//   server <page.html> <port>
import { readFileSync } from "node:fs";

function answer(page: string): Response {
  let headers = new Headers();
  headers.set("content-type", "text/html; charset=utf-8");
  return new Response(page, { status: 200, headers });
}

async function main(): Promise<void> throws IoError {
  const args = process.argv.slice(2);
  const page = readFileSync(args[0]!, "utf8");
  const port = parseInt(args[1]!) ?? 4020;
  const server = await serve({ port, hostname: "127.0.0.1", onListen: (info: ServeInfo) => console.error("compiler explorer on http://127.0.0.1:" + String(info.port)) }, async (_req: Request) => answer(page));
  await server.finished;
}
`;

function exploreDir(): string {
  return join(cacheDir(), "explore");
}

// The server's source where the script cache builds and keeps it, written only when it changed.
/** @throws {IoError} */
export function exploreServer(): string {
  mkdirSync(exploreDir(), { recursive: true });
  const path = join(exploreDir(), "server.fsh");
  if (!existsSync(path) || readFileSync(path, "utf8") !== SERVER)
    writeFileSync(path, SERVER);
  return path;
}

// `page` kept beside the server under its hash, for the server to read.
/** @throws {IoError} */
export function explorePagePath(page: string): string {
  let hash = createHash("sha256");
  hash.update(page);
  mkdirSync(exploreDir(), { recursive: true });
  const path = join(exploreDir(), `${hash.digest("hex").slice(0, 16)}.html`);
  writeFileSync(path, page);
  return path;
}
