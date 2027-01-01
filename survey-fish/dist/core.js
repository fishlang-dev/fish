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
    if ((op === "/" || op === "%") && (b === 0 || b === 0n)) return panic(op === "/" ? "attempt to divide by zero" : "attempt to calculate the remainder with a divisor of zero", at);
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
  const TUPLES = new G.WeakSet();
  const array = (v) => G.Array.isArray(v) && !TUPLES.has(v);
  const tag = (v) => (TUPLES.add(v), v);
  const alike = (v, to) => (TUPLES.has(v) ? tag(to) : to);
  function count(n, reason, at) {
    return n < 0 ? panic(reason, at) : n;
  }
  function tup(v, required, count) {
    while (G.Array.isArray(v) && v.length > required && v.length <= count && (v[v.length - 1] === null || v[v.length - 1] === undefined)) v.pop();
    for (let k = required; G.Array.isArray(v) && k < v.length; k++) v[k] ??= null;
    return v;
  }
  function rest(v, first, last) {
    return v === null || v === undefined ? v : v.slice(first, v.length - last);
  }
  function own(o, k, v) {
    if (k === "__proto__") G.Object.defineProperty(o, k, { value: v, writable: true, enumerable: true, configurable: true });
    else o[k] = v;
  }
  const BLANK = {};
  function clone(v) {
    if (typeof v !== "object" || v === null) return v;
    if (G.Array.isArray(v)) return alike(v, v.map(clone));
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
  let T = [];
  function types(shapes) {
    T = shapes;
  }
  const same = (v, x) => v === x || (typeof v === "bigint" && typeof x === "number" && v == x) || (typeof v === "number" && typeof x === "bigint" && v == x);
  const within = (n, s) => (s[2] === undefined || n >= s[2]) && (s[3] === undefined || n <= s[3]);
  const NO = {};
  const CLEAR = { error: undefined, errorAt: -1, weak: false, settled: false, forgot: false };
  const reader = (s) => ({ s, at: 0, depth: 0, path: "$", quiet: 0, lost: undefined, loss: 0, notes: new G.Map(), ...CLEAR });
  const bytes = (r) => new G.TextEncoder().encode(r.s.slice(0, r.at)).length;
  const digit = (r, i) => r.s[i] >= "0" && r.s[i] <= "9";
  function fail(r, message, weak = false) {
    if (r.quiet === 0 && (r.error === undefined || r.at > r.errorAt || (r.at === r.errorAt && r.weak && !weak))) {
      r.error = message();
      r.errorAt = r.at;
      r.weak = weak;
      r.settled = false;
    }
    return NO;
  }
  const expected = (r, what, weak) => fail(r, () => "expected " + what + " at " + r.path, weak);
  const syntax = (r) => fail(r, () => (r.at >= r.s.length ? "Unexpected end of JSON input" : "Unexpected token " + G.String.fromCodePoint(r.s.codePointAt(r.at)) + " in JSON at position " + bytes(r)));
  function peek(r) {
    while (r.s[r.at] === " " || r.s[r.at] === "\t" || r.s[r.at] === "\n" || r.s[r.at] === "\r") r.at++;
    return r.at < r.s.length ? r.s[r.at] : "";
  }
  const wrong = (r, what) => (peek(r) !== "" && '{["-0123456789tfn'.includes(r.s[r.at]) ? expected(r, what, true) : syntax(r));
  function word(r, text, v) {
    if (!r.s.startsWith(text, r.at)) return NO;
    r.at += text.length;
    return v;
  }
  function truth(r) {
    const c = peek(r);
    const v = c === "t" ? word(r, "true", true) : c === "f" ? word(r, "false", false) : NO;
    return v === NO ? wrong(r, "boolean") : v;
  }
  function number(r) {
    let i = r.at;
    let whole = true;
    const digits = () => {
      if (!digit(r, i)) return false;
      while (digit(r, i)) i++;
      return true;
    };
    const bad = () => {
      r.at = i;
      return syntax(r);
    };
    if (r.s[i] === "-") i++;
    if (r.s[i] === "0") i++;
    else if (!digits()) return bad();
    if (r.s[i] === ".") {
      i++;
      whole = false;
      if (!digits()) return bad();
    }
    if (r.s[i] === "e" || r.s[i] === "E") {
      i++;
      whole = false;
      if (r.s[i] === "+" || r.s[i] === "-") i++;
      if (!digits()) return bad();
    }
    return { text: r.s.slice(r.at, i), whole };
  }
  const LOST = 4294967296;
  function shortest(v) {
    for (let p = 1; p < 9; p++) if (G.Math.fround(v.toPrecision(p)) === v) return G.Number(v.toPrecision(p));
    return G.Number(v.toPrecision(9));
  }
  function numeric(r, t) {
    const c = peek(r);
    if (c !== "-" && !digit(r, r.at)) return wrong(r, t);
    const n = number(r);
    if (n === NO) return NO;
    const x = G.Number(n.text);
    let v = t === "f32" ? G.Math.fround(x) : x;
    if (WIDTH[t] !== undefined) {
      const [lo, hi] = limits(t);
      const exact = n.whole ? n.text.length <= 40 : G.Number.isInteger(x) && G.Math.abs(x) <= 9007199254740992;
      v = exact ? G.BigInt(n.whole ? n.text : x) : 0n;
      const unfit = n.text + " doesn't fit " + t + " at " + r.path;
      if (!exact || v < lo || v > hi) return fail(r, () => unfit);
      if (BIG[t] !== true) v = G.Number(v);
      if (typeof v === "number" && !G.Number.isSafeInteger(v)) r.lost ??= unfit;
    }
    if (t === "f32" ? shortest(v) !== x && G.Number.isFinite(x) : t === "f64" && n.whole && G.Math.abs(x) >= 9007199254740992 && G.String(x) !== n.text) r.loss += LOST;
    r.at += n.text.length;
    return v;
  }
  function string(r, what) {
    if (peek(r) !== '"') return wrong(r, what);
    let out = "";
    let i = r.at + 1;
    for (;;) {
      const from = i;
      while (i < r.s.length && r.s[i] !== '"' && r.s[i] !== "\\" && r.s[i] >= " ") i++;
      out += r.s.slice(from, i);
      if (r.s[i] === '"') break;
      const e = r.s[i + 1];
      const simple = r.s[i] === "\\" && e !== undefined ? '"\\/bfnrt'.indexOf(e) : -1;
      const hex = r.s.slice(i + 2, i + 6);
      if (simple >= 0) {
        out += '"\\/\b\f\n\r\t'[simple];
        i += 2;
      } else if (r.s[i] === "\\" && e === "u" && /^[0-9a-fA-F]{4}$/.test(hex)) {
        out += G.String.fromCharCode(G.parseInt(hex, 16));
        i += 6;
      } else {
        r.at = r.s[i] === "\\" ? i + 1 : i;
        return syntax(r);
      }
    }
    r.at = i + 1;
    return out;
  }
  function open(r, c, what) {
    if (peek(r) !== c) return wrong(r, what);
    if (r.depth >= 512) return ((r.deep = r.at), fail(r, () => "JSON nested more than 512 deep at position " + bytes(r)));
    r.depth++;
    r.at++;
    return true;
  }
  function more(r, close, first) {
    const c = peek(r);
    if (c === close) {
      r.at++;
      r.depth--;
      return false;
    }
    if (first) return true;
    if (c !== ",") return syntax(r);
    r.at++;
    return peek(r) === close ? syntax(r) : true;
  }
  function key(r) {
    if (peek(r) !== '"') return syntax(r);
    const k = string(r, "a key");
    if (k === NO) return NO;
    if (peek(r) !== ":") return syntax(r);
    r.at++;
    return k;
  }
  function entries(r, entry) {
    if (open(r, "{", "object") === NO) return NO;
    for (let first = true; ; first = false) {
      const m = more(r, "}", first);
      if (m !== true) return m;
      const k = key(r);
      if (k === NO || entry(k) === NO) return NO;
    }
  }
  function inside(r, step, i) {
    const path = r.path;
    r.path += step;
    const v = read(r, i);
    if (v !== NO) r.path = path;
    return v;
  }
  function skip(r) {
    const c = peek(r);
    if (c !== "{" && c !== "[") return skipped(r, c);
    const { at: start, loss } = r;
    let note = r.notes.get(start);
    if (note === undefined) {
      const v = skipped(r, c);
      note = { v: v === NO ? v : true, end: r.at, loss: r.loss - loss, deep: r.deep === r.at };
      if (r.at - start >= 64) r.notes.set(start, note);
      return v;
    }
    r.at = note.end;
    r.loss += note.loss;
    if (note.v !== NO) return true;
    if (!note.deep) return syntax(r);
    r.depth = 512;
    return open(r, r.s[r.at], "a value");
  }
  function skipped(r, c) {
    r.loss += LOST;
    if (c === '"') return string(r, "a string");
    if (c === "{") return entries(r, () => skip(r));
    if (c === "[") {
      if (open(r, "[", "a value") === NO) return NO;
      for (let first = true; ; first = false) {
        const m = more(r, "]", first);
        if (m !== true) return m;
        if (skip(r) === NO) return NO;
      }
    }
    if (c === "-" || digit(r, r.at)) {
      const n = number(r);
      if (n !== NO) r.at += n.text.length;
      return n;
    }
    for (const w of ["true", "false", "null"]) if (word(r, w, w) !== NO) return w;
    return syntax(r);
  }
  function takes(k, i) {
    const s = T[i];
    return s === "string" || (s[0] === "lit" ? k === s[1] : s[0] === "ref" ? within(k.length, s) : s[1].some((m) => takes(k, m)));
  }
  function isoDate(r) {
    const { at, path, depth, lost } = r;
    const text = string(r, "an ISO 8601 date-time");
    if (text === NO) return NO;
    const m = /^([+-]\d{6}|\d{4})(?:-(\d{2})(?:-(\d{2}))?)?(?:T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(Z|[+-]\d{2}:\d{2})?)?$/.exec(text);
    if (m !== null && m[1] !== "-000000") {
      const year = G.Number(m[1]);
      const month = m[2] === undefined ? 1 : G.Number(m[2]);
      const day = m[3] === undefined ? 1 : G.Number(m[3]);
      const dim = month === 2 ? (year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0) ? 29 : 28) : (month === 4 || month === 6 || month === 9 || month === 11 ? 30 : 31);
      const hour = m[4] === undefined ? 0 : G.Number(m[4]);
      const minute = m[5] === undefined ? 0 : G.Number(m[5]);
      const second = m[6] === undefined ? 0 : G.Number(m[6]);
      const ms = m[7] === undefined ? 0 : G.Number(m[7].slice(0, 3).padEnd(3, "0"));
      const tz = m[8];
      let tzOk = true;
      let tzOffset = 0;
      if (tz !== undefined && tz !== "Z") {
        const th = G.Number(tz.slice(1, 3));
        const tm = G.Number(tz.slice(4, 6));
        tzOk = th <= 23 && tm <= 59;
        tzOffset = (tz[0] === "+" ? -1 : 1) * (th * 60 + tm) * 60000;
      }
      if (month >= 1 && month <= 12 && day >= 1 && day <= dim && hour <= 24 && minute <= 59 && second <= 59 && (hour < 24 || minute + second + ms === 0) && tzOk) {
        let t;
        if (m[4] === undefined || tz !== undefined) {
          const d = new G.Date(0);
          d.setUTCFullYear(year, month - 1, day);
          d.setUTCHours(hour, minute, second, ms);
          t = d.getTime() + tzOffset;
        } else {
          const d = new G.Date(0);
          d.setFullYear(year, month - 1, day);
          d.setHours(hour, minute, second, ms);
          t = d.getTime();
        }
        if (G.Number.isFinite(t) && t >= -8640000000000000 && t <= 8640000000000000) return new G.Date(t);
      }
    }
    G.Object.assign(r, { at, path, depth, lost });
    return expected(r, "an ISO 8601 date-time", true);
  }
  function read(r, i) {
    const s = T[i];
    if (s === "null") return peek(r) === "n" && word(r, s, true) !== NO ? null : wrong(r, s);
    if (s === "boolean") return truth(r);
    if (s === "string") return string(r, s);
    if (typeof s === "string") return numeric(r, s);
    switch (s[0]) {
      case "lit":
      case "ref": {
        if (s[0] === "lit") peek(r);
        const { at, path, depth, lost } = r;
        const v = s[0] === "ref" ? read(r, s[1]) : typeof s[1] === "string" ? string(r, "string") : typeof s[1] === "boolean" ? truth(r) : numeric(r, "i64");
        if (v === NO || (s[0] === "lit" ? same(v, s[1]) : within(typeof v === "string" ? v.length : v, s))) return v;
        G.Object.assign(r, { at, path, depth, lost });
        return expected(r, s[0] === "lit" ? s[2] : s[4], true);
      }
      case "or":
        return union(r, i, s);
      case "arr":
      case "fix":
      case "tup":
        return elements(r, s);
      case "in":
        if (s[1] === "Date") return isoDate(r);
        break;
      case "map": {
        const out = new G.Map();
        const done = entries(r, (k) => {
          const v = takes(k, s[1]) ? inside(r, "." + k, s[2]) : (G.Object.assign(r, { path: r.path + "." + k }), expected(r, s[3]));
          if (v !== NO) out.set(k, v);
          return v;
        });
        return done === NO ? NO : out;
      }
    }
    return fields(r, s);
  }
  function elements(r, s) {
    const [kind, of] = s;
    const count = kind === "tup" ? of.length : kind === "fix" ? s[2] : 0;
    const needed = kind === "arr" ? 0 : s[2];
    const rest = kind === "tup" ? s[3] : kind === "arr" ? of : undefined;
    const what = rest !== undefined ? "an array of at least " + count : needed === count ? "an array of " + count : "an array of " + needed + " to " + count;
    if (open(r, "[", "array") === NO) return NO;
    const out = [];
    for (;;) {
      const n = out.length;
      const m = more(r, "]", n === 0);
      if (m === NO) return NO;
      if (!m) {
        if (n < needed) return expected(r, what);
        return kind === "tup" ? tup(tag(out), needed, count) : out;
      }
      if (n >= count && rest === undefined) return expected(r, what);
      const v = inside(r, "[" + n + "]", kind === "tup" ? (n < count ? of[n] : rest) : of);
      if (v === NO) return NO;
      out.push(v);
    }
  }
  function nearField(k, names) {
    let best, bestDist = 3;
    for (const p of names) {
      const an = k.length, bn = p.length, maxLen = an > bn ? an : bn;
      let limit = maxLen <= 1 ? 0 : maxLen <= 3 ? 1 : 2;
      if (limit > 0 && bestDist - 1 < limit) limit = bestDist - 1;
      if (limit === 0 && !(an === 1 && bn === 1)) continue;
      const lim = limit > 0 ? limit : 1;
      let d = lim + 1;
      if (an === bn && k.toLowerCase() === p.toLowerCase()) d = 1;
      else if (G.Math.abs(an - bn) <= lim && maxLen > 1) {
        let prev2 = new G.Array(bn + 1).fill(0), prev = G.Array.from({ length: bn + 1 }, (_, j) => j), curr = new G.Array(bn + 1);
        let ok = true;
        for (let i = 1; i <= an; i++) {
          curr[0] = i; let rowMin = i;
          for (let j = 1; j <= bn; j++) {
            let v = prev[j] + 1;
            if (curr[j - 1] + 1 < v) v = curr[j - 1] + 1;
            const s = prev[j - 1] + (k[i - 1] === p[j - 1] ? 0 : 1);
            if (s < v) v = s;
            if (i > 1 && j > 1 && k[i - 1] === p[j - 2] && k[i - 2] === p[j - 1] && prev2[j - 2] + 1 < v) v = prev2[j - 2] + 1;
            curr[j] = v; if (v < rowMin) rowMin = v;
          }
          if (rowMin > lim) { ok = false; break; }
          [prev2, prev, curr] = [prev, curr, prev2];
        }
        if (ok) d = prev[bn];
      }
      if (d <= lim && d < bestDist) { bestDist = d; best = p; }
    }
    return best;
  }
  function fields(r, s) {
    const got = new G.Map();
    const by = new G.Map(s[1].filter((f) => !(f[2] & 4)).map((f) => [f[0], f]));
    const strict = s[0] === "obj" ? s[2] === true : s[5] === true;
    const done = entries(r, (k) => {
      const f = by.get(k);
      if (f === undefined) {
        if (!strict) return skip(r);
        const near = nearField(k, by.keys());
        return fail(r, () => "unexpected field '" + k + "' at " + r.path + (near !== undefined ? "; did you mean '" + near + "'?" : ""));
      }
      if (f[2] & 2 && peek(r) === "n") r.loss++;
      const v = inside(r, "." + k, f[1]);
      if (v !== NO) got.set(f, v);
      return v;
    });
    if (done === NO) return NO;
    const out = s[0] === "cls" ? G.Object.create(s[2]().prototype) : {};
    let missing;
    for (const f of s[1]) {
      const [name, t, flags, prop = name, fallback] = f;
      if (!got.has(f) && !(flags & 4) && (fallback !== undefined || !(flags & 3))) r.loss++;
      let v = got.has(f) ? got.get(f) : fallback !== undefined ? (typeof fallback === "function" ? fallback() : read(reader(fallback), t)) : flags & 1 ? NO : null;
      if (v === NO && (missing === undefined || (s[0] === "obj" && name < missing))) missing = name;
      if (v !== null || !(flags & 2)) own(out, prop, v);
    }
    if (missing !== undefined) return fail(r, () => "missing field '" + missing + "' at " + r.path);
    return out;
  }
  function union(r, i, s) {
    peek(r);
    const { at: start, path, depth, lost, loss } = r;
    const back = () => G.Object.assign(r, { at: start, path, depth, lost, loss });
    const place = start + ":" + i;
    let note = r.notes.get(place);
    if (note === undefined) {
      note = { v: NO };
      r.quiet++;
      for (const m of s[1]) {
        const v = read(r, m);
        if (v !== NO && (note.v === NO || r.loss - loss < note.loss)) G.Object.assign(note, { v, end: r.at, lost: r.lost, loss: r.loss - loss });
        back();
        if (note.loss === 0) break;
      }
      r.quiet--;
      if (r.s[start] === "{" || r.s[start] === "[") r.notes.set(place, note);
    }
    if (note.v !== NO) {
      r.at = note.end;
      r.lost ??= note.lost;
      r.loss += note.loss;
      if (r.quiet === 0) G.Object.assign(r, CLEAR, { forgot: true });
      return note.v;
    }
    if (r.quiet > 0) return NO;
    const state = ({ error, errorAt, weak, settled, forgot }) => ({ error, errorAt, weak, settled, forgot });
    const was = state(r);
    if (note.said === undefined) {
      G.Object.assign(r, CLEAR);
      for (const m of s[1]) {
        read(r, m);
        back();
      }
      if (r.error !== undefined && r.weak && r.errorAt === r.at) {
        r.error = undefined;
        expected(r, s[2], true);
        r.settled = true;
      }
      note.said = state(r);
    }
    const now = note.said;
    const ours = now.forgot || was.error === undefined || now.errorAt > was.errorAt || (now.errorAt === was.errorAt && was.weak && (!now.weak || now.settled));
    G.Object.assign(r, ours ? now : was, { forgot: now.forgot || was.forgot });
    return NO;
  }
  function json(s, i, Failed) {
    const r = reader(s);
    const v = read(r, i);
    if (v !== NO && peek(r) === "" && r.lost === undefined) return v;
    if (v !== NO && r.at < r.s.length) fail(r, () => "Unexpected non-whitespace character after JSON at position " + bytes(r));
    throw G.Object.assign(G.Object.create(Failed.prototype), { message: r.error ?? r.lost });
  }
  return { types, array, tag, json, Panic, panic, ar, cast, at, count, tup, rest, clone, BLANK, own, pass, once, go, start, text };
})();

$fsh.types([["arr", 1], ["arr", 2], ["obj", [["id", 3, 1], ["body", 4, 2]]], "i64", ["or", [5, 6], "null | string"], "null", "string"]);
class Error {
  #frames;
  name;
  message;
  cause;
  constructor(message = null, options = null) {
    if (arguments[0] === $fsh.BLANK) {
      return;
    }
    (this.name = "Error");
    (this.cause = null);
    (this.#frames = []);
    (this.message = (message ?? ""));
    (this.cause = (options?.cause ?? null));
  }
  __captureStack(skip) {
    (this.#frames = []);
  }
  get stack() {
    return (this.message === "" ? this.name : this.name + ": " + this.message);
  }
  $fsh_copy($o, $f) {
    this.#frames = $f($o.#frames);
  }
}
class JsonError extends Error {
  constructor(message) {
    if (arguments[0] === $fsh.BLANK) {
      super($fsh.BLANK);
      return;
    }
    super(message);
    (this.name = "JsonError");
  }
  $fsh_copy($o, $f) {
    super.$fsh_copy($o, $f);
  }
}
function parseWorseReasons(stderr) {
  let out = [];
  for (const raw of stderr.split("\n")) {
    const line = (raw.endsWith("\r") ? raw.slice(0, $fsh.ar("-", 0, 1, "i64", "survey-fish/src/main.fsh:42:52", "negate")) : raw);
    if (line.startsWith(const_WORSE_PREFIX$const())) {
      out.push(`- ${line.slice($fsh.cast(const_WORSE_PREFIX$const().length, "usize", "i64", "survey-fish/src/main.fsh:44:32"))}`);
    }
  }
  return out;
}
const const_WORSE_PREFIX$const = $fsh.once(function () {
  return "fishc survey: worse than the baseline: ";
});
function findCommentId(commentsJson, marker) {
  const trimmed = commentsJson.trim();
  if ((trimmed === "")) {
    return "";
  }
  try {
    const pages = $fsh.json(trimmed, 0, JsonError);
    for (const page of pages) {
      const hit = matchInPage(page, marker);
      if ((hit !== "")) {
        return hit;
      }
    }
    return "";
  } catch ($e) {
    $fsh.pass($e);
  }
  try {
    const page = $fsh.json(trimmed, 1, JsonError);
    return matchInPage(page, marker);
  } catch ($e) {
    $fsh.pass($e);
    return "";
  }
}
function matchInPage(page, marker) {
  for (const item of page) {
    const body = (item.body ?? "");
    if (body.startsWith(marker)) {
      return item.id.toString();
    }
  }
  return "";
}
function runSurvey(host) {
  const fishcEnv = host.env("FISHC").trim();
  const fishc = ((fishcEnv === "") ? "fishc" : fishcEnv);
  const pathEnv = host.env("INPUT_PATH").trim();
  const path = ((pathEnv === "") ? "." : pathEnv);
  const base = host.env("INPUT_BASE").trim();
  if ((!hasFishc(host, fishc))) {
    return fail(host, "fishc isn't on PATH; run fishlang-dev/fish/setup-fish first");
  }
  if ((base === "")) {
    return fail(host, "no base commit to compare with; run on pull_request events or give the base input");
  }
  if ((!isValidBase(base))) {
    return fail(host, `invalid base commit '${base}'`);
  }
  const runnerTemp = host.env("RUNNER_TEMP").trim();
  const tmpDir = host.env("TMPDIR").trim();
  const tmpBase = ((runnerTemp !== "") ? runnerTemp : ((tmpDir !== "") ? tmpDir : "/tmp"));
  const work = join(tmpBase, `survey-fish-${host.pid()}`);
  $fsh.start(host.rmrf(work));
  $fsh.start(host.mkdir(work));
  const report = join(work, "report.md");
  const baseDir = join(work, "base");
  const baseJson = join(work, "base.json");
  const marker = `<!-- fishc-survey ${path} -->`;
  const hasBase = host.exec("git", ["cat-file", "-e", `${base}^{commit}`], "");
  if ((hasBase.status !== 0)) {
    const fetched = host.exec("git", ["fetch", "-q", "--no-tags", "--depth=1", "origin", base], "");
    if ((fetched.status !== 0)) {
      if ((fetched.stderr !== "")) {
        $fsh.start(host.error(fetched.stderr.trim()));
      }
      return fail(host, `couldn't fetch base commit ${base}`);
    }
  }
  const added = host.exec("git", ["worktree", "add", "-q", "--detach", baseDir, base], "");
  if ((added.status !== 0)) {
    if ((added.stderr !== "")) {
      $fsh.start(host.error(added.stderr.trim()));
    }
    return fail(host, `couldn't check out base commit ${base}`);
  }
  let reportText = `${marker}\n`;
  let worse = false;
  {
  let $fshOver4574 = false;
  try {
    const baseProject = join(baseDir, path);
    let compared = false;
    if (host.isDir(baseProject)) {
      const baseSurvey = host.exec(fishc, ["survey", baseProject, "--json"], "");
      if ((baseSurvey.status === 0)) {
        (compared = true);
        $fsh.start(host.writeFile(baseJson, baseSurvey.stdout));
        const cmp = host.exec(fishc, ["survey", path, "--compare", baseJson, "--format", "md", "--fail-on-worse"], "");
        if ((cmp.status === 0)) {
          (reportText += cmp.stdout);
        } else {
          if ((cmp.status === 1)) {
            (worse = true);
            (reportText += cmp.stdout);
            (reportText += "\n**Worse than the base branch:**\n\n");
            const reasons = parseWorseReasons(cmp.stderr);
            for (const line of reasons) {
              (reportText += `${line}\n`);
            }
          } else {
            if ((cmp.stderr !== "")) {
              $fsh.start(host.error(cmp.stderr.trim()));
            }
            return fail(host, `fishc survey couldn't compare ${path} with the base`);
          }
        }
      }
    }
    if ((!compared)) {
      const fresh = host.exec(fishc, ["survey", path, "--format", "md"], "");
      if ((fresh.status !== 0)) {
        if ((fresh.stderr !== "")) {
          $fsh.start(host.error(fresh.stderr.trim()));
        }
        return fail(host, `fishc survey couldn't survey ${path}`);
      }
      (reportText += fresh.stdout);
      (reportText += `\nThe base commit has no project at \`${path}\` to survey, so nothing is compared.\n`);
    }
  } catch ($e) {
    $fshOver4574 = $e instanceof $fsh.Panic;
    throw $e;
  } finally {
    if (!$fshOver4574) {
      $fsh.start(host.exec("git", ["worktree", "remove", "--force", baseDir], ""));
    }
  }
  }
  $fsh.start(host.writeFile(report, reportText));
  const stepSummary = host.env("GITHUB_STEP_SUMMARY");
  if ((stepSummary !== "")) {
    $fsh.start(host.appendFile(stepSummary, reportText));
  }
  const githubOutput = host.env("GITHUB_OUTPUT");
  if ((githubOutput !== "")) {
    const flag = (worse ? "true" : "false");
    $fsh.start(host.appendFile(githubOutput, `worse=${flag}\nreport=${report}\n`));
  }
  const commentEnv = host.env("INPUT_COMMENT").trim();
  const shouldComment = ((commentEnv === "") ? true : (commentEnv === "true"));
  const pr = host.env("INPUT_PR").trim();
  if ((shouldComment && (pr !== ""))) {
    const inputToken = host.env("INPUT_TOKEN").trim();
    const ghToken = ((inputToken !== "") ? inputToken : host.env("GH_TOKEN").trim());
    const repo = `repos/${host.env("GITHUB_REPOSITORY").trim()}/issues`;
    const list = host.exec("gh", ["api", "--paginate", "--slurp", `${repo}/${pr}/comments`], ghToken);
    const id = ((list.status === 0) ? findCommentId(list.stdout, marker) : "");
    if ((id !== "")) {
      const edit = host.exec("gh", ["api", "-X", "PATCH", `${repo}/comments/${id}`, "-F", `body=@${report}`], ghToken);
      if ((edit.status !== 0)) {
        const msg = ((edit.stderr !== "") ? edit.stderr : edit.stdout).trim();
        $fsh.start(host.log(`::warning::survey-fish: couldn't edit the comment: ${msg}`));
      }
    } else {
      const post = host.exec("gh", ["api", `${repo}/${pr}/comments`, "-F", `body=@${report}`], ghToken);
      if ((post.status !== 0)) {
        const msg = ((post.stderr !== "") ? post.stderr : post.stdout).trim();
        $fsh.start(host.log(`::warning::survey-fish: couldn't comment (a fork's token can't): ${msg}`));
      }
    }
  }
  const failHyph = host.env("INPUT_FAIL-ON-WORSE").trim();
  const failUnder = host.env("INPUT_FAIL_ON_WORSE").trim();
  const failOnWorse = ((failHyph !== "") ? failHyph : failUnder);
  if ((worse && (failOnWorse === "true"))) {
    return fail(host, "the survey is worse than the base branch");
  }
  return 0;
}
function hasFishc(host, fishc) {
  if (fishc.includes("/")) {
    return host.isExecutable(fishc);
  }
  return (host.which(fishc) !== "");
}
function fail(host, message) {
  $fsh.start(host.error(`::error::survey-fish: ${message}`));
  return 1;
}
function isValidBase(base) {
  if (((base === "") || base.startsWith("-"))) {
    return false;
  }
  for (let i = 0; (i < base.length); (($fshOld) => (i = $fsh.ar("+", $fshOld, 1, "usize", "survey-fish/src/main.fsh:86:43"), $fshOld))(i)) {
    const c = $fsh.at(base, i, "survey-fish/src/main.fsh:87:15").charCodeAt(0);
    if (((c <= 32) || (c >= 127))) {
      return false;
    }
  }
  return true;
}
function join(...args) {
  let parts = [];
  for (const arg of args) {
    if ((size(arg) > 0)) {
      parts.push(arg);
    }
  }
  if ((parts.length === 0)) {
    return ".";
  }
  return normalize(parts.join("/"));
}
function size(s) {
  return $fsh.cast(s.length, "usize", "i64", "std:path:5:10");
}
function normalize(path) {
  if ((size(path) === 0)) {
    return ".";
  }
  const $v_isAbsolute = (at(path, 0) === 47);
  const trailingSeparator = (at(path, $fsh.ar("-", size(path), 1, "i64", "std:path:119:38")) === 47);
  let out = normalizeString(path, (!$v_isAbsolute));
  if ((size(out) === 0)) {
    if ($v_isAbsolute) {
      return "/";
    }
    return (trailingSeparator ? "./" : ".");
  }
  if (trailingSeparator) {
    (out = (out + "/"));
  }
  return ($v_isAbsolute ? ("/" + out) : out);
}
function at(s, i) {
  return (((i >= 0) && (i < size(s))) ? $fsh.cast($fsh.at(s, $fsh.cast(i, "i64", "usize", "std:path:10:48"), "std:path:10:35").charCodeAt(0), "u16", "i64", "std:path:10:35") : $fsh.ar("-", 0, 1, "i64", "std:path:10:70", "negate"));
}
function normalizeString(path, allowAboveRoot) {
  let res = "";
  let lastSegmentLength = 0;
  let lastSlash = $fsh.ar("-", 0, 1, "i64", "std:path:26:24", "negate");
  let dots = 0;
  let code = 0;
  for (let i = 0; (i <= size(path)); (i = $fsh.ar("+", i, 1, "i64", "std:path:29:41"))) {
    if ((i < size(path))) {
      (code = at(path, i));
    } else {
      if ((code === 47)) {
        break;
      } else {
        (code = 47);
      }
    }
    if ((code === 47)) {
      if (((lastSlash === $fsh.ar("-", i, 1, "i64", "std:path:34:25")) || (dots === 1))) {
      } else {
        if ((dots === 2)) {
          if (((((size(res) < 2) || (lastSegmentLength !== 2)) || (at(res, $fsh.ar("-", size(res), 1, "i64", "std:path:39:19")) !== 46)) || (at(res, $fsh.ar("-", size(res), 2, "i64", "std:path:40:19")) !== 46))) {
            if ((size(res) > 2)) {
              const lastSlashIndex = $fsh.ar("-", $fsh.ar("-", size(res), lastSegmentLength, "i64", "std:path:43:36"), 1, "i64", "std:path:43:36");
              if ((lastSlashIndex === $fsh.ar("-", 0, 1, "i64", "std:path:44:36", "negate"))) {
                (res = "");
                (lastSegmentLength = 0);
              } else {
                (res = res.slice(0, lastSlashIndex));
                (lastSegmentLength = $fsh.ar("-", $fsh.ar("-", size(res), 1, "i64", "std:path:49:35"), lastSlashOf(res), "i64", "std:path:49:35"));
              }
              (lastSlash = i);
              (dots = 0);
              continue;
            } else {
              if ((size(res) !== 0)) {
                (res = "");
                (lastSegmentLength = 0);
                (lastSlash = i);
                (dots = 0);
                continue;
              }
            }
          }
          if (allowAboveRoot) {
            (res = ((size(res) > 0) ? (res + "/..") : ".."));
            (lastSegmentLength = 2);
          }
        } else {
          if ((size(res) > 0)) {
            (res = ((res + "/") + path.slice($fsh.ar("+", lastSlash, 1, "i64", "std:path:67:57"), i)));
          } else {
            (res = path.slice($fsh.ar("+", lastSlash, 1, "i64", "std:path:68:31"), i));
          }
          (lastSegmentLength = $fsh.ar("-", $fsh.ar("-", i, lastSlash, "i64", "std:path:69:29"), 1, "i64", "std:path:69:29"));
        }
      }
      (lastSlash = i);
      (dots = 0);
    } else {
      if (((code === 46) && (dots !== $fsh.ar("-", 0, 1, "i64", "std:path:73:40", "negate")))) {
        (dots = $fsh.ar("+", dots, 1, "i64", "std:path:74:7"));
      } else {
        (dots = $fsh.ar("-", 0, 1, "i64", "std:path:76:14", "negate"));
      }
    }
  }
  return res;
}
function lastSlashOf(s) {
  for (let i = $fsh.ar("-", size(s), 1, "i64", "std:path:14:16"); (i >= 0); (($fshOld) => (i = $fsh.ar("-", $fshOld, 1, "i64", "std:path:14:37"), $fshOld))(i)) {
    if ((at(s, i) === 47)) {
      return i;
    }
  }
  return $fsh.ar("-", 0, 1, "i64", "std:path:15:10", "negate");
}
function runSurvey$2(...$v) {
  $v[0] = $fsh.clone($v[0]);
  return runSurvey(...$v);
}
export { parseWorseReasons as parseWorseReasons, findCommentId as findCommentId, runSurvey$2 as runSurvey };
