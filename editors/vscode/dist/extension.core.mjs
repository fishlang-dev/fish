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
  function text(v) {
    return typeof v === "bigint" ? G.String(v) : v;
  }
  return { Panic, panic, ar, cast, at, pass, once, text };
})();

const const_BORROWS_SCHEME$const = $fsh.once(function () {
  return "fsh-borrows";
});
const const_EXPLAIN_SCHEME$const = $fsh.once(function () {
  return "fsh-explain";
});
function resolveFishcPath(configured) {
  return ((configured !== "") ? configured : "fishc");
}
function findPackageDir(file, exists) {
  let dir = dirname(file);
  while (true) {
    if (exists(join(dir, "fish.toml"))) {
      return dir;
    }
    const parent = dirname(dir);
    if ((parent === dir)) {
      return "";
    }
    (dir = parent);
  }
}
function dirname(path) {
  if ((size(path) === 0)) {
    return ".";
  }
  const hasRoot = (at(path, 0) === 47);
  let end = $fsh.ar("-", 0, 1, "i64", "std:path:174:18", "negate");
  let matchedSlash = true;
  for (let i = $fsh.ar("-", size(path), 1, "i64", "std:path:176:21"); (i >= 1); (i = $fsh.ar("-", i, 1, "i64", "std:path:176:45"))) {
    if ((at(path, i) === 47)) {
      if ((!matchedSlash)) {
        (end = i);
        break;
      }
    } else {
      (matchedSlash = false);
    }
  }
  if ((end === $fsh.ar("-", 0, 1, "i64", "std:path:186:15", "negate"))) {
    return (hasRoot ? "/" : ".");
  }
  if ((hasRoot && (end === 1))) {
    return "//";
  }
  return path.slice(0, end);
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
function at(s, i) {
  return (((i >= 0) && (i < size(s))) ? $fsh.cast($fsh.at(s, $fsh.cast(i, "i64", "usize", "std:path:10:48"), "std:path:10:35").charCodeAt(0), "u16", "i64", "std:path:10:35") : $fsh.ar("-", 0, 1, "i64", "std:path:10:70", "negate"));
}
function normalize(path) {
  if ((size(path) === 0)) {
    return ".";
  }
  const isAbsolute = (at(path, 0) === 47);
  const trailingSeparator = (at(path, $fsh.ar("-", size(path), 1, "i64", "std:path:119:38")) === 47);
  let out = normalizeString(path, (!isAbsolute));
  if ((size(out) === 0)) {
    if (isAbsolute) {
      return "/";
    }
    return (trailingSeparator ? "./" : ".");
  }
  if (trailingSeparator) {
    (out = (out + "/"));
  }
  return (isAbsolute ? ("/" + out) : out);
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
function buildTaskSpec(command, file, relativePath, folderPath, pkgDir, hasTest, testName) {
  const args = ((command === "test") ? ["test", (hasTest ? testName : "")] : [command, file]);
  const cwd = (((command === "test") && (pkgDir !== "")) ? pkgDir : folderPath);
  const label = ((command === "test") ? `test ${(hasTest ? testName : "")}` : `${command} ${relativePath}`);
  return ({ command: command, file: file, hasTest: hasTest, test: testName, args: args, cwd: cwd, label: label, isBuildGroup: (command === "build") });
}
function defaultTaskCommands() {
  return ["build", "run", "check"];
}
function borrowsUriPath(filePath, hasName, name) {
  const base = basename(filePath);
  const title = (hasName ? `${base} ${name} borrows` : `${base} borrows`);
  return `/${title}`;
}
function basename(path, suffix = null) {
  let start = 0;
  let end = $fsh.ar("-", 0, 1, "i64", "std:path:193:18", "negate");
  let matchedSlash = true;
  if ((((suffix != null) && (size(suffix) > 0)) && (size(suffix) <= size(path)))) {
    if ((suffix === path)) {
      return "";
    }
    let extIdx = $fsh.ar("-", size(suffix), 1, "i64", "std:path:197:23");
    let firstNonSlashEnd = $fsh.ar("-", 0, 1, "i64", "std:path:198:33", "negate");
    for (let i = $fsh.ar("-", size(path), 1, "i64", "std:path:199:23"); (i >= 0); (i = $fsh.ar("-", i, 1, "i64", "std:path:199:47"))) {
      const code = at(path, i);
      if ((code === 47)) {
        if ((!matchedSlash)) {
          (start = $fsh.ar("+", i, 1, "i64", "std:path:203:19"));
          break;
        }
      } else {
        if ((firstNonSlashEnd === $fsh.ar("-", 0, 1, "i64", "std:path:207:34", "negate"))) {
          (matchedSlash = false);
          (firstNonSlashEnd = $fsh.ar("+", i, 1, "i64", "std:path:209:30"));
        }
        if ((extIdx >= 0)) {
          if ((code === at(suffix, extIdx))) {
            if (((extIdx = $fsh.ar("-", extIdx, 1, "i64", "std:path:213:17")) === $fsh.ar("-", 0, 1, "i64", "std:path:213:30", "negate"))) {
              (end = i);
            }
          } else {
            (extIdx = $fsh.ar("-", 0, 1, "i64", "std:path:215:22", "negate"));
            (end = firstNonSlashEnd);
          }
        }
      }
    }
    if ((start === end)) {
      (end = firstNonSlashEnd);
    } else {
      if ((end === $fsh.ar("-", 0, 1, "i64", "std:path:222:22", "negate"))) {
        (end = size(path));
      }
    }
    return path.slice(start, end);
  }
  for (let i = $fsh.ar("-", size(path), 1, "i64", "std:path:225:21"); (i >= 0); (i = $fsh.ar("-", i, 1, "i64", "std:path:225:45"))) {
    if ((at(path, i) === 47)) {
      if ((!matchedSlash)) {
        (start = $fsh.ar("+", i, 1, "i64", "std:path:228:17"));
        break;
      }
    } else {
      if ((end === $fsh.ar("-", 0, 1, "i64", "std:path:231:24", "negate"))) {
        (matchedSlash = false);
        (end = $fsh.ar("+", i, 1, "i64", "std:path:233:13"));
      }
    }
  }
  if ((end === $fsh.ar("-", 0, 1, "i64", "std:path:236:15", "negate"))) {
    return "";
  }
  return path.slice(start, end);
}
function explainUriPath(code) {
  return `/${code}`;
}
function shouldKeepCodeLens(command, showExplainBorrows) {
  if (showExplainBorrows) {
    return true;
  }
  return (command !== "fsh.explainBorrows");
}
function configKeysToWatch() {
  return ["fsh.inlayHints.enabled", "fsh.codeLens.enabled", "fsh.lsp.logPath"];
}
function makeServerOptions(inlayHints, codeLens, logPath) {
  return ({ inlayHints: inlayHints, codeLens: codeLens, logPath: logPath });
}
function documentSelectors(migrationHintsEnabled) {
  let out = [({ scheme: "", language: "fsh", pattern: "" }), ({ scheme: "file", language: "", pattern: "**/fish.toml" })];
  if (migrationHintsEnabled) {
    out.push(({ scheme: "file", language: "typescript", pattern: "**/*.ts" }));
  }
  return out;
}
export { BORROWS_SCHEME as BORROWS_SCHEME, EXPLAIN_SCHEME as EXPLAIN_SCHEME, resolveFishcPath as resolveFishcPath, findPackageDir as findPackageDir, buildTaskSpec as buildTaskSpec, defaultTaskCommands as defaultTaskCommands, borrowsUriPath as borrowsUriPath, explainUriPath as explainUriPath, shouldKeepCodeLens as shouldKeepCodeLens, configKeysToWatch as configKeysToWatch, makeServerOptions as makeServerOptions, documentSelectors as documentSelectors };
const BORROWS_SCHEME = const_BORROWS_SCHEME$const();
const EXPLAIN_SCHEME = const_EXPLAIN_SCHEME$const();
