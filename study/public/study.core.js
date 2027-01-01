const $fsh = (() => {
  const G = globalThis;
  const WIDTH = { i8: 8, i16: 16, i32: 32, i64: 64, isize: 64, i128: 128, u8: 8, u16: 16, u32: 32, u64: 64, usize: 64, u128: 128 };
  const SIGNED = { i8: true, i16: true, i32: true, i64: true, isize: true, i128: true };
  const BIG = { i128: true, u64: true, u128: true, bigint: true };
  const SAFE = { i64: true, isize: true, usize: true };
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
  function ix(xs, i, place) {
    at(xs, i, place);
    return i;
  }
  function count(n, reason, at) {
    return n < 0 ? panic(reason, at) : n;
  }
  function most(name, xs, at) {
    return xs.length === 0 ? panic("'Math." + name + "' of no numbers", at) : xs.reduce((a, b) => ((name === "max" ? b > a : b < a) ? b : a));
  }
  function tup(v, required, count) {
    while (G.Array.isArray(v) && v.length > required && v.length <= count && (v[v.length - 1] === null || v[v.length - 1] === undefined)) v.pop();
    for (let k = required; G.Array.isArray(v) && k < v.length; k++) v[k] ??= null;
    return v;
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
  function put(o, k, v, place) {
    return (o[ix(o, k, place)] = v);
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
  let T = [];
  function types(shapes) {
    T = shapes;
  }
  const element = (s, k, n) => (k < s[1].length ? s[1][k] : s[4] !== undefined && k >= n - s[4].length ? s[4][k - n + s[4].length] : s[3]);
  let asked;
  function stringify(v, i, keys, indent) {
    const most = typeof indent === "string" ? indent : " ".repeat(indent >= 1 ? G.Math.min(10, G.Math.trunc(G.Number(indent))) : 0);
    const gap = most.slice(0, 10).replace(/[\uD800-\uDBFF]$/, "");
    asked = new G.Map();
    try {
      return write(v, i, keys === null || keys === undefined ? undefined : [...new G.Set(keys)], gap, "");
    } finally {
      asked = undefined;
    }
  }
  function single(v) {
    for (let p = 1; p < 9; p++) if (G.Math.fround(v.toPrecision(p)) === v) return G.Number(v.toPrecision(p));
    return v;
  }
  const shorter = (s, v) => G.Number.isFinite(v) && (s === "f32" || (s[0] === "ref" && T[s[1]] === "f32") || (s[0] === "or" && s[1].some((m) => shorter(T[m], v)) && s[1].every((m) => shorter(T[m], v) || !is(v, m))));
  function write(v, i, keys, gap, pad) {
    const s = T[i];
    if (v === null || v === undefined) return "null";
    if (typeof v !== "object") return typeof v === "bigint" ? G.String(v) : G.JSON.stringify(shorter(s, v) ? single(v) : v);
    const deeper = pad + gap;
    const put = (x, t) => write(x, t, keys, gap, deeper);
    const wrap = (open, parts, close) => {
      if (gap === "" || parts.length === 0) return open + parts.join(",") + close;
      return open + "\n" + deeper + parts.join(",\n" + deeper) + "\n" + pad + close;
    };
    const object = (entries) => {
      const kept = keys === undefined ? entries : keys.flatMap((k) => entries.filter((e) => e[0] === k).slice(0, 1));
      return wrap("{", kept.map(([k, x, t]) => G.JSON.stringify(k) + (gap === "" ? ":" : ": ") + put(x, t)), "}");
    };
    if (s[3] === true) return v.rawJSON;
    if (s[0] === "cls" && s[4] !== undefined) return write(v[s[4][0]](), s[4][1], keys, gap, pad);
    switch (s[0]) {
      case "or": {
        const held = s[1].filter((m) => G.Array.isArray(T[m]) && T[m][0] !== "lit" && T[m][0] !== "ref");
        const ks = held.length > 1 ? holds(v, i, held) : [0];
        return write(v, held[ks.find((k) => ks.length > 1 && is(v, held[k], 2)) ?? ks[0]], keys, gap, pad);
      }
      case "arr":
      case "fix":
        return wrap("[", G.Array.from(v, (x) => put(x, s[1])), "]");
      case "tup":
        return wrap("[", v.map((x, k) => put(x, element(s, k, v.length))), "]");
      case "in":
        if (s[1] === "Date") return G.Number.isNaN(v.getTime()) ? "null" : G.JSON.stringify(v.toISOString());
        break;
      case "map":
        return object((s[4] ? G.Object.entries(G.Object.fromEntries(v)) : [...v]).map(([k, x]) => [k, x, s[2]]));
    }
    return object(s[1].filter(([k, , flags, prop = k]) => !(flags & 4) && (!(flags & 2) || (v[prop] !== null && v[prop] !== undefined))).map(([k, t, , prop = k]) => [k, v[prop], t]));
  }
  return { types, stringify, Panic, panic, cast, at, ix, count, most, tup, clone, BLANK, own, put, pass, once, go, start, text };
})();

$fsh.types([["obj", [["session", 1, 1], ["task", 1, 1], ["kind", 1, 1], ["codes", 2, 1], ["ms", 3, 1]]], "string", ["arr", 1], "i64"]);
const const_WORKER_MISSING_VERDICT$const = $fsh.once(function () {
  return "the compiler isn't here: build it with 'fishc run scripts/playground.fsh'";
});
const const_GIVEUP_VERDICT$const = $fsh.once(function () {
  return "Here is a translation that compiles; run it to see why.";
});
function formatDiagnostic(d) {
  return `${d.line}:${d.col} ${d.severity}[${d.code}]: ${d.message}`;
}
function formatOutput(answer) {
  const printed = answer.output.join("\n");
  if ((answer.note !== "")) {
    return ((printed === "") ? `(${answer.note})` : `${printed}\n(${answer.note})`);
  }
  return printed;
}
function extractErrorCodes(diagnostics) {
  let codes = [];
  for (const d of diagnostics) {
    if ((d.severity === "error")) {
      codes.push(d.code);
      if ((codes.length >= 20)) {
        break;
      }
    }
  }
  return codes;
}
function evaluateVerdict(errorCount, ran, printed, expected) {
  if ((((errorCount === 0) && ran) && (printed.trim() === expected))) {
    return "Solved: it prints what the Rust program prints.";
  }
  if (((errorCount === 0) && ran)) {
    return `It runs, but the Rust program prints: ${expected}`;
  }
  return "";
}
function isSolved(errorCount, ran, printed, expected) {
  return (((errorCount === 0) && ran) && (printed.trim() === expected));
}
function renderStudyAnswer(host, answer, expected) {
  $fsh.start(host.clearProblems());
  for (const d of answer.diagnostics) {
    $fsh.start(host.addProblem(d.severity, formatDiagnostic(d)));
  }
  const printed = answer.output.join("\n");
  $fsh.start(host.setOutput(formatOutput(answer)));
  const codes = extractErrorCodes(answer.diagnostics);
  const errorCount = $fsh.cast(codes.length, "usize", "i64", "study/src/study.fsh:103:22");
  $fsh.start(host.recordEvent("compile", codes));
  const verdict = evaluateVerdict(errorCount, answer.ran, printed, expected);
  if ((verdict !== "")) {
    $fsh.start(host.setVerdict(verdict));
  }
  if (isSolved(errorCount, answer.ran, printed, expected)) {
    $fsh.start(host.recordEvent("solved", []));
  }
}
function encodeEvent(session, task, kind, codes, ms) {
  const payload = ({ session: session, task: task, kind: kind, codes: codes, ms: ms });
  return $fsh.stringify(payload, 0);
}
function isRunShortcut(key, ctrlKey, metaKey) {
  return ((key === "Enter") && (ctrlKey || metaKey));
}
function renderStudyAnswer$2(...$v) {
  $v[0] = $fsh.clone($v[0]);
  $v[1] = $fsh.clone($v[1]);
  return renderStudyAnswer(...$v);
}
function encodeEvent$2(...$v) {
  $v[3] = $fsh.clone($v[3]);
  return encodeEvent(...$v);
}
export { WORKER_MISSING_VERDICT as WORKER_MISSING_VERDICT, GIVEUP_VERDICT as GIVEUP_VERDICT, formatDiagnostic as formatDiagnostic, formatOutput as formatOutput, extractErrorCodes as extractErrorCodes, evaluateVerdict as evaluateVerdict, isSolved as isSolved, renderStudyAnswer$2 as renderStudyAnswer, encodeEvent$2 as encodeEvent, isRunShortcut as isRunShortcut };
const WORKER_MISSING_VERDICT = const_WORKER_MISSING_VERDICT$const();
const GIVEUP_VERDICT = const_GIVEUP_VERDICT$const();
