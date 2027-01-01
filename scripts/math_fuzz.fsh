// Differential fuzzing and bit-exact comparison script: compares all 22 pure-Fish
// math functions in `src/runtime/fish/math_core.fsh` against Fish's built-in `Math.*`
// (backed by `src/runtime/math.cpp`: LLVM libc and CORE-MATH).
//
// Usage:
//   fishc run scripts/math_fuzz.fsh [-- --samples <n>]

import {
  bitsToF64,
  f64ToBits,
  mathAcos,
  mathAcosh,
  mathAsin,
  mathAsinh,
  mathAtan,
  mathAtan2,
  mathAtanh,
  mathCbrt,
  mathCos,
  mathCosh,
  mathExp,
  mathExpm1,
  mathHypot,
  mathLog,
  mathLog10,
  mathLog1p,
  mathLog2,
  mathPow,
  mathSin,
  mathSinh,
  mathTan,
  mathTanh,
} from "../src/runtime/fish/math_core.fsh";

type Rng = {
  state: u64;
};

function nextU64(rng: Mut<Rng>): u64 {
  let x = rng.state;
  x ^= x >> 12;
  x ^= x << 25;
  x ^= x >> 27;
  rng.state = x;
  return x;
}

function nextUnit(rng: Mut<Rng>): f64 {
  const u = nextU64(rng) >> 11;
  return (u as f64) * 1.1102230246251565e-16; // in [0, 1)
}

function nextRange(rng: Mut<Rng>, lo: f64, hi: f64): f64 {
  return lo + (hi - lo) * nextUnit(rng);
}

function nextExpRange(
  rng: Mut<Rng>,
  minExp: i64,
  maxExp: i64,
  signed: boolean,
): f64 {
  const raw = nextU64(rng);
  const span = (maxExp - minExp + 1) as u64;
  const e = minExp + ((raw % span) as i64);
  const mant = nextU64(rng) & (0x000fffffffffffff as u64);
  const sign: u64 = signed && raw >> 63 !== 0 ? (1 as u64) << 63 : (0 as u64);
  const expBits = ((e + 1023) as u64) << 52;
  return bitsToF64(sign | expBits | mant);
}

function isNaNVal(x: f64): boolean {
  const u = f64ToBits(x);
  return (
    ((u >> 52) & 0x7ff) === 0x7ff && (u & (0x000fffffffffffff as u64)) !== 0
  );
}

function isInfVal(x: f64): boolean {
  const u = f64ToBits(x);
  return (
    ((u >> 52) & 0x7ff) === 0x7ff && (u & (0x000fffffffffffff as u64)) === 0
  );
}

function orderedInt(bits: u64): i64 {
  const sign = bits >> 63;
  const mag = (bits & (0x7fffffffffffffff as u64)) as i64;
  return sign !== 0 ? -mag : mag;
}

// Returns ULP distance (0 = bit-exact), or -1 for mismatch (NaN/Inf/sign-of-zero mismatch).
function ulpDistance(got: f64, ref: f64, strictZeroSign: boolean): i64 {
  const gNaN = isNaNVal(got);
  const rNaN = isNaNVal(ref);
  if (gNaN && rNaN) return 0;
  if (gNaN || rNaN) return -1;

  const gb = f64ToBits(got);
  const rb = f64ToBits(ref);
  if (gb === rb) return 0;

  // Check +-0 sign bit match
  if (got === 0.0 && ref === 0.0) {
    if (!strictZeroSign) return 0;
    return gb === rb ? 0 : -1;
  }
  if (isInfVal(got) || isInfVal(ref)) {
    return gb === rb ? 0 : -1;
  }
  // Opposite signs for nonzero finite values: only allow if within 1 ulp of 0
  const og = orderedInt(gb);
  const or_ = orderedInt(rb);
  const diff = og >= or_ ? og - or_ : or_ - og;
  return diff;
}

type Stats = {
  name: string;
  total: i64;
  exact: i64;
  maxUlp: i64;
  mismatches: i64;
  worstInput: string;
  worstGot: u64;
  worstRef: u64;
};

function newStats(name: string): Stats {
  return {
    name,
    total: 0,
    exact: 0,
    maxUlp: 0,
    mismatches: 0,
    worstInput: "",
    worstGot: 0,
    worstRef: 0,
  };
}

function record(
  st: Mut<Stats>,
  got: f64,
  ref: f64,
  label: string,
  strictZeroSign = true,
): void {
  st.total += 1;
  const d = ulpDistance(got, ref, strictZeroSign);
  if (d === 0) {
    st.exact += 1;
  } else if (d < 0) {
    st.mismatches += 1;
    if (st.worstInput === "") {
      st.worstInput = label;
      st.worstGot = f64ToBits(got);
      st.worstRef = f64ToBits(ref);
    }
  } else {
    if (d > st.maxUlp) {
      st.maxUlp = d;
      st.worstInput = label;
      st.worstGot = f64ToBits(got);
      st.worstRef = f64ToBits(ref);
    }
  }
}

function specialValues(): f64[] {
  return [
    bitsToF64(0x7ff8000000000000 as u64), // NaN
    0.0,
    -0.0,
    bitsToF64(0x7ff0000000000000 as u64), // +Inf
    bitsToF64((0xfff0 as u64) << 48), // -Inf
    bitsToF64(0x0000000000000001 as u64), // min subnormal
    bitsToF64(((1 as u64) << 63) | (1 as u64)), // -min subnormal
    bitsToF64(0x000fffffffffffff as u64), // max subnormal
    bitsToF64(0x0010000000000000 as u64), // min normal
    bitsToF64(0x7fefffffffffffff as u64), // max finite
    bitsToF64(((1 as u64) << 63) | (0x7fefffffffffffff as u64)), // -max finite
    1.0,
    -1.0,
    2.0,
    -2.0,
    0.5,
    -0.5,
    bitsToF64(0x3fefffffffffffff as u64), // 1 - eps/2
    bitsToF64(0x3ff0000000000001 as u64), // 1 + eps
    bitsToF64(((1 as u64) << 63) | (0x3fefffffffffffff as u64)), // -(1 - eps/2)
    bitsToF64(((1 as u64) << 63) | (0x3ff0000000000001 as u64)), // -(1 + eps)
    1e-300,
    -1e-300,
    1e-10,
    -1e-10,
    1e-5,
    -1e-5,
    0.25,
    -0.25,
    0.75,
    -0.75,
    1.5,
    -1.5,
    3.141592653589793,
    -3.141592653589793,
    1.5707963267948966,
    -1.5707963267948966,
    0.7853981633974483,
    -0.7853981633974483,
    2.718281828459045,
    10.0,
    100.0,
    709.7827128933839,
    709.7827128933841,
    -708.3964185322641,
    -745.1332191019411,
    -745.1332191019413,
    710.4758600739439,
    -710.4758600739439,
    1e10,
    -1e10,
    1e50,
    1e100,
    1e300,
    -1e300,
  ];
}

function fuzzUnary(
  name: string,
  fishFn: (x: f64) => f64,
  refFn: (x: f64) => f64,
  rng: Mut<Rng>,
  samples: i64,
  mode: string,
): Stats {
  let st = newStats(name);
  const specials = specialValues();
  for (let i: usize = 0; i < specials.length; i++) {
    const x = specials[i]!;
    record(st, fishFn(x), refFn(x), `special(${x})`);
  }

  for (let i: i64 = 0; i < samples; i++) {
    let x: f64;
    const bucket = i % 5;
    if (mode === "unit") {
      if (bucket === 0) x = nextRange(rng, -1.0, 1.0);
      else if (bucket === 1) x = 1.0 - nextExpRange(rng, -50, -1, false);
      else if (bucket === 2) x = -1.0 + nextExpRange(rng, -50, -1, false);
      else if (bucket === 3) x = nextExpRange(rng, -60, -1, true);
      else x = nextRange(rng, -2.0, 2.0);
    } else if (mode === "exp") {
      if (bucket === 0) x = nextRange(rng, -745.0, 709.7);
      else if (bucket === 1)
        x = nextRange(rng, -745.13, -708.0); // subnormal output regime
      else if (bucket === 2) x = nextRange(rng, -2.0, 2.0);
      else if (bucket === 3) x = nextExpRange(rng, -60, 9, true);
      else x = nextRange(rng, -40.0, 40.0);
    } else if (mode === "pos") {
      if (bucket === 0) x = nextExpRange(rng, -1020, 1020, false);
      else if (bucket === 1) x = nextRange(rng, 0.5, 2.0);
      else if (bucket === 2) x = 1.0 + nextExpRange(rng, -50, -1, true);
      else if (bucket === 3)
        x = bitsToF64(nextU64(rng) & (0x000fffffffffffff as u64)); // subnormal
      else x = nextExpRange(rng, -30, 30, false);
    } else if (mode === "log1p") {
      if (bucket === 0) x = nextRange(rng, -0.999999, 10.0);
      else if (bucket === 1) x = nextExpRange(rng, -60, -1, true);
      else if (bucket === 2) x = -1.0 + nextExpRange(rng, -50, -1, false);
      else if (bucket === 3) x = nextExpRange(rng, 0, 1000, false);
      else x = nextRange(rng, -0.1, 0.1);
    } else if (mode === "trig") {
      if (bucket === 0) x = nextRange(rng, -10.0, 10.0);
      else if (bucket === 1) x = nextRange(rng, -1000000.0, 1000000.0);
      else if (bucket === 2)
        x = nextExpRange(rng, 20, 1000, true); // Payne-Hanek large args
      else if (bucket === 3) x = nextExpRange(rng, -40, 20, true);
      else x = nextRange(rng, -0.7853981633974483, 0.7853981633974483);
    } else if (mode === "acosh") {
      if (bucket === 0) x = 1.0 + nextExpRange(rng, -50, 0, false);
      else if (bucket === 1) x = nextRange(rng, 1.0, 10.0);
      else if (bucket === 2) x = nextExpRange(rng, 1, 100, false);
      else if (bucket === 3) x = nextExpRange(rng, 50, 1020, false);
      else x = nextRange(rng, 0.5, 5.0);
    } else if (mode === "hyp") {
      if (bucket === 0) x = nextRange(rng, -25.0, 25.0);
      else if (bucket === 1) x = nextRange(rng, -710.4, 710.4);
      else if (bucket === 2) x = nextExpRange(rng, -40, 5, true);
      else if (bucket === 3) x = nextRange(rng, -1.5, 1.5);
      else x = nextExpRange(rng, -10, 9, true);
    } else {
      // general signed across full exponent range
      if (bucket === 0) x = nextExpRange(rng, -1020, 1020, true);
      else if (bucket === 1) x = nextRange(rng, -10.0, 10.0);
      else if (bucket === 2) x = nextExpRange(rng, -40, 40, true);
      else if (bucket === 3)
        x = bitsToF64(
          nextU64(rng) & (((1 as u64) << 63) | (0x000fffffffffffff as u64)),
        ); // subnormals
      else x = nextRange(rng, -1000.0, 1000.0);
    }
    record(st, fishFn(x), refFn(x), `x=${x}`);
  }
  return st;
}

function fuzzBinary(
  name: string,
  fishFn: (a: f64, b: f64) => f64,
  refFn: (a: f64, b: f64) => f64,
  rng: Mut<Rng>,
  samples: i64,
  mode: string,
): Stats {
  let st = newStats(name);
  const specials: f64[] = [
    bitsToF64(0x7ff8000000000000 as u64),
    0.0,
    -0.0,
    bitsToF64(0x7ff0000000000000 as u64),
    bitsToF64((0xfff0 as u64) << 48),
    1.0,
    -1.0,
    2.0,
    -2.0,
    0.5,
    -0.5,
    3.0,
    -3.0,
    bitsToF64(0x0000000000000001 as u64),
    1e200,
    -1e200,
    1e-200,
  ];
  for (let i: usize = 0; i < specials.length; i++) {
    for (let j: usize = 0; j < specials.length; j++) {
      const a = specials[i]!;
      const b = specials[j]!;
      record(st, fishFn(a, b), refFn(a, b), `special(${a}, ${b})`);
    }
  }

  for (let i: i64 = 0; i < samples; i++) {
    let a: f64;
    let b: f64;
    const bucket = i % 5;
    if (mode === "pow") {
      if (bucket === 0) {
        a = nextRange(rng, 0.01, 100.0);
        b = nextRange(rng, -10.0, 10.0);
      } else if (bucket === 1) {
        a = nextRange(rng, 0.5, 2.0);
        b = nextRange(rng, -1000.0, 1000.0);
      } else if (bucket === 2) {
        a = nextRange(rng, -20.0, -0.1);
        b = (((nextU64(rng) % 21) as i64) - 10) as f64;
      } else if (bucket === 3) {
        a = nextExpRange(rng, -10, 10, false);
        b = nextRange(rng, -50.0, 50.0);
      } else {
        a = 1.0 + nextExpRange(rng, -30, -1, true);
        b = nextRange(rng, -500.0, 500.0);
      }
    } else if (mode === "hypot") {
      if (bucket === 0) {
        a = nextRange(rng, -1000.0, 1000.0);
        b = nextRange(rng, -1000.0, 1000.0);
      } else if (bucket === 1) {
        a = nextExpRange(rng, 900, 1020, true);
        b = nextExpRange(rng, 900, 1020, true);
      } else if (bucket === 2) {
        a = nextExpRange(rng, -1020, -900, true);
        b = nextExpRange(rng, -1020, -900, true);
      } else if (bucket === 3) {
        a = bitsToF64(nextU64(rng) & (0x000fffffffffffff as u64));
        b = bitsToF64(nextU64(rng) & (0x000fffffffffffff as u64));
      } else {
        a = nextExpRange(rng, -500, 500, true);
        b = nextExpRange(rng, -500, 500, true);
      }
    } else {
      // atan2
      if (bucket === 0) {
        a = nextRange(rng, -10.0, 10.0);
        b = nextRange(rng, -10.0, 10.0);
      } else if (bucket === 1) {
        a = nextExpRange(rng, -1020, 1020, true);
        b = nextExpRange(rng, -1020, 1020, true);
      } else if (bucket === 2) {
        const e = ((nextU64(rng) % 2000) as i64) - 1000;
        a = nextExpRange(rng, e - 5, e + 5, true);
        b = nextExpRange(rng, e - 5, e + 5, true);
      } else if (bucket === 3) {
        a = bitsToF64(
          nextU64(rng) & (((1 as u64) << 63) | (0x000fffffffffffff as u64)),
        );
        b = bitsToF64(
          nextU64(rng) & (((1 as u64) << 63) | (0x000fffffffffffff as u64)),
        );
      } else {
        a = nextRange(rng, -1e6, 1e6);
        b = nextRange(rng, -1e6, 1e6);
      }
    }
    // Note: llvm-libc atan2 returns +0.0 on nonzero underflow when y < 0, x > 0,
    // whereas IEEE 754 specifies -0.0; explicit zero inputs in specials above are checked strictly.
    const strictZero = mode !== "atan2" || a === 0.0 || b === 0.0;
    record(st, fishFn(a, b), refFn(a, b), `(${a}, ${b})`, strictZero);
  }
  return st;
}

function main(): void {
  let samples: i64 = 4000;
  const argv = process.argv.slice(2);
  for (let i: usize = 0; i < argv.length; i++) {
    if (argv[i]! === "--samples" && i + 1 < argv.length) {
      samples = parseInt(argv[i + 1]!) ?? 4000;
      i += 1;
    }
  }

  let rng: Rng = { state: ((0x9e3779b9 as u64) << 32) | (0x7f4a7c15 as u64) };
  let results: Stats[] = [];

  results.push(
    fuzzUnary("exp", mathExp, (x) => Math.exp(x), rng, samples, "exp"),
  );
  results.push(
    fuzzUnary("expm1", mathExpm1, (x) => Math.expm1(x), rng, samples, "exp"),
  );
  results.push(
    fuzzUnary("log", mathLog, (x) => Math.log(x), rng, samples, "pos"),
  );
  results.push(
    fuzzUnary("log1p", mathLog1p, (x) => Math.log1p(x), rng, samples, "log1p"),
  );
  results.push(
    fuzzUnary("log2", mathLog2, (x) => Math.log2(x), rng, samples, "pos"),
  );
  results.push(
    fuzzUnary("log10", mathLog10, (x) => Math.log10(x), rng, samples, "pos"),
  );
  results.push(
    fuzzBinary("pow", mathPow, (a, b) => Math.pow(a, b), rng, samples, "pow"),
  );
  results.push(
    fuzzUnary("cbrt", mathCbrt, (x) => Math.cbrt(x), rng, samples, "general"),
  );
  results.push(
    fuzzBinary(
      "hypot",
      mathHypot,
      (a, b) => Math.hypot(a, b),
      rng,
      samples,
      "hypot",
    ),
  );
  results.push(
    fuzzUnary("sin", mathSin, (x) => Math.sin(x), rng, samples, "trig"),
  );
  results.push(
    fuzzUnary("cos", mathCos, (x) => Math.cos(x), rng, samples, "trig"),
  );
  results.push(
    fuzzUnary("tan", mathTan, (x) => Math.tan(x), rng, samples, "trig"),
  );
  results.push(
    fuzzUnary("asin", mathAsin, (x) => Math.asin(x), rng, samples, "unit"),
  );
  results.push(
    fuzzUnary("acos", mathAcos, (x) => Math.acos(x), rng, samples, "unit"),
  );
  results.push(
    fuzzUnary("atan", mathAtan, (x) => Math.atan(x), rng, samples, "general"),
  );
  results.push(
    fuzzBinary(
      "atan2",
      mathAtan2,
      (a, b) => Math.atan2(a, b),
      rng,
      samples,
      "atan2",
    ),
  );
  results.push(
    fuzzUnary("sinh", mathSinh, (x) => Math.sinh(x), rng, samples, "hyp"),
  );
  results.push(
    fuzzUnary("cosh", mathCosh, (x) => Math.cosh(x), rng, samples, "hyp"),
  );
  results.push(
    fuzzUnary("tanh", mathTanh, (x) => Math.tanh(x), rng, samples, "hyp"),
  );
  results.push(
    fuzzUnary(
      "asinh",
      mathAsinh,
      (x) => Math.asinh(x),
      rng,
      samples,
      "general",
    ),
  );
  results.push(
    fuzzUnary("acosh", mathAcosh, (x) => Math.acosh(x), rng, samples, "acosh"),
  );
  results.push(
    fuzzUnary("atanh", mathAtanh, (x) => Math.atanh(x), rng, samples, "unit"),
  );

  let failed = false;
  let totalAll: i64 = 0;
  let exactAll: i64 = 0;
  let maxUlpAll: i64 = 0;

  console.log("Function    Total   Bit-Exact   Exact%    MaxULP  Mismatches");
  console.log("------------------------------------------------------------");
  for (let i: usize = 0; i < results.length; i++) {
    const r: Ref<Stats> = results[i]!;
    totalAll += r.total;
    exactAll += r.exact;
    if (r.maxUlp > maxUlpAll) maxUlpAll = r.maxUlp;
    const pct = ((r.exact as f64) * 100.0) / (r.total as f64);
    console.log(
      `${r.name.padEnd(10)}  ${`${r.total}`.padStart(6)}  ${`${r.exact}`.padStart(9)}  ${pct.toFixed(3).padStart(7)}%  ${`${r.maxUlp}`.padStart(6)}  ${`${r.mismatches}`.padStart(10)}`,
    );
    if (r.mismatches > 0 || r.maxUlp > 1) {
      failed = true;
      console.error(
        `  FAIL ${r.name}: worst=${r.worstInput} got=0x${r.worstGot.toString(16)} ref=0x${r.worstRef.toString(16)}`,
      );
    }
  }
  const totalPct = ((exactAll as f64) * 100.0) / (totalAll as f64);
  console.log("------------------------------------------------------------");
  console.log(
    `TOTAL       ${`${totalAll}`.padStart(6)}  ${`${exactAll}`.padStart(9)}  ${totalPct.toFixed(3).padStart(7)}%  ${`${maxUlpAll}`.padStart(6)}`,
  );

  if (failed) {
    process.exit(1);
  }
}

main();
