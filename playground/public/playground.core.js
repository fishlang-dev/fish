const $fsh = (() => {
  const G = globalThis;
  const RELEASE = false;
  const WIDTH = { i8: 8, i16: 16, i32: 32, i64: 64, isize: 64, i128: 128, u8: 8, u16: 16, u32: 32, u64: 64, usize: 64, u128: 128 };
  const SIGNED = { i8: true, i16: true, i32: true, i64: true, isize: true, i128: true };
  const BIG = { i128: true, u64: true, u128: true, bigint: true };
  const SAFE = { i64: true, isize: true, usize: true };
  const VERB = { "+": "add", "-": "subtract", "*": "multiply", "**": "multiply", "/": "divide", "%": "calculate the remainder" };
  class Panic extends G.Error {}
  function panic(reason, at) {
    const text = "panicked at " + at + ":\n" + reason + "\n";
    const p = G.process;
    if (p !== undefined && p.stderr !== undefined) {
      p.stderr.write(text);
      p.exitCode = 101;
    } else G.console.error(text.slice(0, -1));
    throw new Panic(reason);
  }
  function limits(t) {
    const bits = G.BigInt(WIDTH[t]);
    return SIGNED[t] === true ? [-(1n << (bits - 1n)), (1n << (bits - 1n)) - 1n] : [0n, (1n << bits) - 1n];
  }
  function wrapped(r, t) {
    return SIGNED[t] === true ? G.BigInt.asIntN(WIDTH[t], r) : G.BigInt.asUintN(WIDTH[t], r);
  }
  function out(r, t, verb, at) {
    if (BIG[t] === true) return r;
    const n = G.Number(r);
    if (SAFE[t] === true && !G.Number.isSafeInteger(n)) return panic("attempt to " + verb + " with overflow", at);
    return n;
  }
  function fits(r, t, verb, at) {
    if (t === "bigint") return r;
    const [lo, hi] = limits(t);
    if (r < lo || r > hi) {
      if (!RELEASE) return panic("attempt to " + verb + " with overflow", at);
      r = wrapped(r, t);
    }
    return BIG[t] === true ? r : G.Number(r);
  }
  function ar(op, a, b, t, at, verb) {
    const v = verb === undefined ? VERB[op] : verb;
    if ((op === "/" || op === "%") && (b === 0 || b === 0n)) return panic(t === "bigint" ? "Division by zero" : op === "/" ? "attempt to divide by zero" : "attempt to calculate the remainder with a divisor of zero", at);
    if (SAFE[t] === true) {
      const r = (op === "+" ? a + b : op === "-" ? a - b : op === "*" ? a * b : op === "**" ? a ** b : op === "/" ? (a - (a % b)) / b : a % b) + 0;
      if (!G.Number.isSafeInteger(r) || (t === "usize" && r < 0)) return panic("attempt to " + v + " with overflow", at);
      return r;
    }
    const A = G.BigInt(a);
    const B = G.BigInt(b);
    if ((op === "/" || op === "%") && t !== "bigint" && SIGNED[t] === true && B === -1n && A === limits(t)[0]) return panic("attempt to " + v + " with overflow", at);
    if (op === "**" && B < 0n) return panic("Exponent must be non-negative", at);
    return fits(op === "+" ? A + B : op === "-" ? A - B : op === "*" ? A * B : op === "**" ? A ** B : op === "/" ? A / B : A % B, t, v, at);
  }
  function made(v, from, to) {
    if (to === "f64") return G.Number(v);
    if (to === "f32") return G.Math.fround(G.Number(v));
    if (from === "f64" || from === "f32") {
      if (G.Number.isNaN(v)) return 0n;
      if (to === "bigint") return G.BigInt(G.Math.trunc(v));
      const [lo, hi] = limits(to);
      return v <= G.Number(lo) ? lo : v >= G.Number(hi) ? hi : G.BigInt(G.Math.trunc(v));
    }
    const r = G.BigInt(v);
    return to === "bigint" ? r : wrapped(r, to);
  }
  function held(r, to, at) {
    if (BIG[to] === true || typeof r !== "bigint") return r;
    const n = G.Number(r);
    if (!G.Number.isSafeInteger(n)) return panic("attempt to convert to " + to + " with overflow", at);
    return n;
  }
  function cast(v, from, to, at) {
    return held(made(v, from, to), to, at);
  }
  function at(xs, i, place) {
    if (i < 0 || i >= xs.length) return panic("index out of bounds: the len is " + xs.length + " but the index is " + i, place);
    return xs[i];
  }
  function own(o, k, v) {
    if (k === "__proto__") G.Object.defineProperty(o, k, { value: v, writable: true, enumerable: true, configurable: true });
    else o[k] = v;
  }
  const BLANK = {};
  function clone(v) {
    if (typeof v !== "object" || v === null) return v;
    if (G.Array.isArray(v)) return v.map(clone);
    const from = G.Object.getPrototypeOf(v);
    if (from === G.Object.prototype) {
      const o = { ...v };
      for (const k in o) if (typeof o[k] === "object") o[k] = clone(o[k]);
      return o;
    }
    if (v instanceof G.Map) return new v.constructor([...v].map(([k, x]) => [clone(k), clone(x)]));
    if (v instanceof G.Set) return new v.constructor([...v].map(clone));
    if (v instanceof Lazy) return v.again();
    if (v instanceof G.Promise) {
      const p = v.then(clone);
      p.catch(() => {});
      return p;
    }
    if (v instanceof G.RegExp || v[G.Symbol.toStringTag] !== undefined) return v;
    const o = v.$fsh_copy !== undefined ? new from.constructor(BLANK) : G.Object.create(from);
    for (const k of G.Object.keys(v)) own(o, k, clone(v[k]));
    if (v.$fsh_copy !== undefined) o.$fsh_copy(v, clone);
    return o;
  }
  function pass(e) {
    if (e instanceof Panic) throw e;
  }
  class Inner {
    constructor(e) {
      this.e = e;
    }
  }
  function convert(e, wrap, inside) {
    pass(e);
    const to = e instanceof Inner ? e.e : wrap === undefined ? e : wrap(e);
    throw inside ? new Inner(to) : to;
  }
  function once(f) {
    let made = false;
    let v;
    const read = () => {
      if (!made) {
        v = f();
        made = true;
      }
      return v;
    };
    read.set = (x) => {
      v = x;
      made = true;
    };
    return read;
  }
  const Lazy = class Promise extends G.Promise {
    static get [G.Symbol.species]() {
      return G.Promise;
    }
    #run;
    #made;
    constructor(run) {
      super(() => {});
      this.#run = run;
    }
    go() {
      return (this.#made ??= this.#run());
    }
    again() {
      return new Lazy(this.#run);
    }
    then(a, b) {
      return this.go().then(a, b);
    }
  };
  const go = (v) => (v instanceof Lazy ? v.go() : v);
  function text(v) {
    return typeof v === "bigint" ? G.String(v) : v;
  }
  const failed = (e) => typeof e === "object" && e !== null && "stack" in e && "message" in e;
  const shown = (e) => (failed(e) ? "[" + e.name + ": " + e.message + "]" : typeof e === "object" && e !== null ? e.constructor.name : G.String(e));
  const ended = (e) => {
    if (e instanceof Panic) return;
    if (e instanceof G.Error) throw e;
    G.console.error("Error:", failed(e) ? shown(e) : e);
    if (G.process !== undefined) G.process.exitCode = 1;
  };
  const hold = (p, failed = ended) => {
    const alive = G.setInterval(() => {}, 1000000000);
    p.finally(() => G.clearInterval(alive)).catch(failed);
  };
  const start = (v) => (v instanceof G.Promise ? hold(go(v)) : v);
  return { Panic, panic, ar, cast, at, clone, BLANK, own, pass, once, go, start, text };
})();

const const_WORKER_MISSING_STATUS$const = $fsh.once(function () {
  return "the compiler isn't here: build it with 'fishc run scripts/playground.fsh'";
});
function sampleProgram() {
  return ["function longest(a: string, b: string): string {", "  return a.length >= b.length ? a : b;", "}", "", "function main() {", "  const words = [\"fish\", \"ownership\", \"native\"];", "  let best = \"\";", "  for (const w of words) best = longest(best, w);", "  console.log(\"the longest word is\", best);", "}", ""].join("\n");
}
function textOffset(source, line, col) {
  const lines = source.split("\n");
  let at = 0;
  let i = 0;
  const limit = ((line > 1) ? $fsh.cast($fsh.ar("-", line, 1, "i64", "playground/src/playground.fsh:67:30"), "i64", "usize", "playground/src/playground.fsh:67:30") : 0);
  while (((i < limit) && (i < lines.length))) {
    (at = $fsh.ar("+", at, $fsh.ar("+", $fsh.cast($fsh.at(lines, i, "playground/src/playground.fsh:69:12").length, "usize", "i64", "playground/src/playground.fsh:69:12"), 1, "i64", "playground/src/playground.fsh:69:12"), "i64", "playground/src/playground.fsh:69:5"));
    (i = $fsh.ar("+", i, 1, "usize", "playground/src/playground.fsh:70:5"));
  }
  return $fsh.ar("-", $fsh.ar("+", at, col, "i64", "playground/src/playground.fsh:72:10"), 1, "i64", "playground/src/playground.fsh:72:10");
}
function diagnosticSelection(source, line, col, endLine, endCol) {
  const start = textOffset(source, line, col);
  const rawEnd = textOffset(source, endLine, endCol);
  const end = ((rawEnd > $fsh.ar("+", start, 1, "i64", "playground/src/playground.fsh:84:24")) ? rawEnd : $fsh.ar("+", start, 1, "i64", "playground/src/playground.fsh:84:45"));
  return ({ start: start, end: end });
}
function formatDiagnosticDetail(d) {
  return ` ${d.severity}[${d.code}]: ${d.message}`;
}
function countErrors(diagnostics) {
  let errors = 0;
  for (const d of diagnostics) {
    if ((d.severity === "error")) {
      (errors = $fsh.ar("+", errors, 1, "i64", "playground/src/playground.fsh:95:33"));
    }
  }
  return errors;
}
function formatStatus(answer) {
  const errors = countErrors(answer.diagnostics);
  if ((errors > 0)) {
    return ((errors === 1) ? "1 error" : `${errors} errors`);
  }
  if (answer.ran) {
    return "ran";
  }
  return answer.note;
}
function formatOutput(answer) {
  const printed = answer.output.join("\n");
  const errors = countErrors(answer.diagnostics);
  if ((((answer.note !== "") && (errors === 0)) && (!answer.ran))) {
    return ((printed === "") ? `(${answer.note})` : `${printed}\n(${answer.note})`);
  }
  return printed;
}
function renderAnswer(host, answer) {
  $fsh.start(host.clearProblems());
  const source = host.getSource();
  for (const d of answer.diagnostics) {
    const sel = diagnosticSelection(source, d.line, d.col, d.endLine, d.endCol);
    $fsh.start(host.addProblem(d.severity, `${d.line}:${d.col}`, formatDiagnosticDetail(d), sel.start, sel.end));
  }
  $fsh.start(host.setExplain(answer.explain));
  $fsh.start(host.setOutput(formatOutput(answer)));
  $fsh.start(host.setStatus(formatStatus(answer)));
}
function isValidShareId(id) {
  if ((id.length !== 12)) {
    return false;
  }
  for (let i = 0; (i < id.length); (($fshOld) => (i = $fsh.ar("+", $fshOld, 1, "usize", "playground/src/playground.fsh:141:41"), $fshOld))(i)) {
    const c = $fsh.at(id, i, "playground/src/playground.fsh:142:15").charCodeAt(0);
    const hex = (((c >= 48) && (c <= 57)) || ((c >= 97) && (c <= 102)));
    if ((!hex)) {
      return false;
    }
  }
  return true;
}
function formatMissingShare(text) {
  return `// ${text}`;
}
function keyAction(key, ctrlKey, metaKey) {
  if (((key === "Enter") && (ctrlKey || metaKey))) {
    return "run";
  }
  if ((key === "Tab")) {
    return "indent";
  }
  return "";
}
function renderAnswer$2(...$v) {
  $v[0] = $fsh.clone($v[0]);
  $v[1] = $fsh.clone($v[1]);
  return renderAnswer(...$v);
}
export { WORKER_MISSING_STATUS as WORKER_MISSING_STATUS, sampleProgram as sampleProgram, textOffset as textOffset, diagnosticSelection as diagnosticSelection, formatDiagnosticDetail as formatDiagnosticDetail, countErrors as countErrors, formatStatus as formatStatus, formatOutput as formatOutput, renderAnswer$2 as renderAnswer, isValidShareId as isValidShareId, formatMissingShare as formatMissingShare, keyAction as keyAction };
const WORKER_MISSING_STATUS = const_WORKER_MISSING_STATUS$const();
