const $fsh = (() => {
  const G = globalThis;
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
  function out(r, t, verb, at) {
    if (BIG[t] === true) return r;
    const n = G.Number(r);
    if (SAFE[t] === true && !G.Number.isSafeInteger(n)) return panic("attempt to " + verb + " with overflow", at);
    return n;
  }
  function held(r, to, at) {
    if (BIG[to] === true || typeof r !== "bigint") return r;
    const n = G.Number(r);
    if (!G.Number.isSafeInteger(n)) return panic("attempt to convert to " + to + " with overflow", at);
    return n;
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
  return { types, stringify, Panic, panic, at, ix, count, most, tup, clone, BLANK, own, put, pass, go, text };
})();

$fsh.types([["obj", [["source", 1, 1]]], "string"]);
function encodeRequest(source) {
  const req = ({ source: source });
  return $fsh.stringify(req, 0);
}
function checkCompilerOutput(code, stdoutLines, stderrLines) {
  const text = stdoutLines.join("\n");
  if ((text.trim() === "")) {
    const errText = stderrLines.join("\n");
    const error = ((errText !== "") ? errText : `the compiler exited with ${code} and gave no answer`);
    return ({ ok: false, text: "", error: error });
  }
  return ({ ok: true, text: text, error: "" });
}
function isStackOverflow(errorName, errorMessage, isRangeError, isWasmRuntimeError) {
  const lower = errorMessage.toLowerCase();
  if ((isRangeError && (lower.includes("stack") || lower.includes("recursion")))) {
    return true;
  }
  if ((errorName === "InternalError")) {
    return true;
  }
  if ((isWasmRuntimeError && lower.includes("stack"))) {
    return true;
  }
  return false;
}
function stackOverflowAnswer() {
  return ({ diagnostics: [], explain: "", ran: false, output: [], note: "the playground ran out of call stack; a native build runs it" });
}
function formatFailure(errorText, stderrLines) {
  if ((stderrLines.length > 0)) {
    return `${errorText}\n${stderrLines.join("\n")}`;
  }
  return errorText;
}
function checkCompilerOutput$2(...$v) {
  $v[1] = $fsh.clone($v[1]);
  $v[2] = $fsh.clone($v[2]);
  return checkCompilerOutput(...$v);
}
function formatFailure$2(...$v) {
  $v[1] = $fsh.clone($v[1]);
  return formatFailure(...$v);
}
export { encodeRequest as encodeRequest, checkCompilerOutput$2 as checkCompilerOutput, isStackOverflow as isStackOverflow, stackOverflowAnswer as stackOverflowAnswer, formatFailure$2 as formatFailure };
