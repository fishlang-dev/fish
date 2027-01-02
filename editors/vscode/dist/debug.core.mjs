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

const const_CODELLDB$const = $fsh.once(function () {
  return "vadimcn.vscode-lldb";
});
const const_CPPTOOLS$const = $fsh.once(function () {
  return "ms-vscode.cpptools";
});
const const_DEFAULT_CONFIG_NAME$const = $fsh.once(function () {
  return "Debug the open .fsh file";
});
function defaultLaunchConfig() {
  return ({ type: "fsh", request: "launch", name: const_DEFAULT_CONFIG_NAME$const(), program: "${file}" });
}
function substituteVariables(value, activeFile, workspaceFolder) {
  const fileVal = ((activeFile !== "") ? activeFile : "${file}");
  const folderVal = ((workspaceFolder !== "") ? workspaceFolder : "${workspaceFolder}");
  return value.replaceAll("${file}", fileVal).replaceAll("${workspaceFolder}", folderVal);
}
function debugBinaryName(file, suffix) {
  const base = basename(file);
  const stem = (base.endsWith(".fsh") ? base.slice(0, $fsh.ar("-", 0, 4, "i64", "editors/vscode/src/debug.fsh:46:54", "negate")) : base);
  return `${stem}${suffix}`;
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
function size(s) {
  return $fsh.cast(s.length, "usize", "i64", "std:path:5:10");
}
function at(s, i) {
  return (((i >= 0) && (i < size(s))) ? $fsh.cast($fsh.at(s, $fsh.cast(i, "i64", "usize", "std:path:10:48"), "std:path:10:35").charCodeAt(0), "u16", "i64", "std:path:10:35") : $fsh.ar("-", 0, 1, "i64", "std:path:10:70", "negate"));
}
function validateDebugProgram(file) {
  if (((file === "") || (!file.endsWith(".fsh")))) {
    return "A fsh debug configuration names the .fsh file to debug as \"program\".";
  }
  return "";
}
function validateDebuggerInstalled(hasCodeLldb, hasCppTools) {
  if (((!hasCodeLldb) && (!hasCppTools))) {
    return "Debugging Fish needs CodeLLDB (vadimcn.vscode-lldb) or C/C++ (ms-vscode.cpptools) installed.";
  }
  return "";
}
function nativeDebuggerKind(hasCodeLldb, hasCppTools) {
  if (hasCodeLldb) {
    return "lldb";
  }
  if (hasCppTools) {
    return "cppdbg";
  }
  return "";
}
function cppdbgMiMode(platform) {
  return ((platform === "darwin") ? "lldb" : "gdb");
}
function findTestIndex(stdout, testName) {
  for (const raw of stdout.split("\n")) {
    const line = (raw.endsWith("\r") ? raw.slice(0, $fsh.ar("-", 0, 1, "i64", "editors/vscode/src/debug.fsh:83:52", "negate")) : raw);
    const sp = line.indexOf(" ");
    if ((sp < 0)) {
      continue;
    }
    if ((line.slice($fsh.ar("+", sp, 1, "i64", "editors/vscode/src/debug.fsh:86:20")) === testName)) {
      return line.slice(0, sp);
    }
  }
  return "";
}
function buildDebugArgs(file, program) {
  return ["build", file, "-g", "-o", program];
}
function buildTestDebugArgs(testName, program) {
  return ["test", testName, "-g", "-o", program];
}
function formatBuildFailure(output) {
  return `fishc couldn't build the program to debug: ${output.trim()}`;
}
function formatMissingPackage(file) {
  return `No fish.toml above ${file}; tests run inside a package.`;
}
function formatMissingTest(testName) {
  return `no test is named '${testName}'`;
}
function debugFileCommandName(file) {
  return `Debug ${basename(file)}`;
}
function debugTestCommandName(testName) {
  return `Debug test ${testName}`;
}
export { CODELLDB as CODELLDB, CPPTOOLS as CPPTOOLS, DEFAULT_CONFIG_NAME as DEFAULT_CONFIG_NAME, defaultLaunchConfig as defaultLaunchConfig, substituteVariables as substituteVariables, debugBinaryName as debugBinaryName, validateDebugProgram as validateDebugProgram, validateDebuggerInstalled as validateDebuggerInstalled, nativeDebuggerKind as nativeDebuggerKind, cppdbgMiMode as cppdbgMiMode, findTestIndex as findTestIndex, buildDebugArgs as buildDebugArgs, buildTestDebugArgs as buildTestDebugArgs, formatBuildFailure as formatBuildFailure, formatMissingPackage as formatMissingPackage, formatMissingTest as formatMissingTest, debugFileCommandName as debugFileCommandName, debugTestCommandName as debugTestCommandName };
const CODELLDB = const_CODELLDB$const();
const CPPTOOLS = const_CPPTOOLS$const();
const DEFAULT_CONFIG_NAME = const_DEFAULT_CONFIG_NAME$const();
