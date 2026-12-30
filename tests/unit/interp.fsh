// std:interp: sandboxed Fish script interpreter unit tests.
import {
  evalScript,
  Interpreter,
  InterpError,
  InterpValue,
  type InterpErrorCode,
} from "../../src/std/modules/interp.fsh";

function expectErrorCode(
  source: string,
  want: InterpErrorCode,
  maxSteps: i64 = 100_000,
  maxMemoryBytes: i64 = 4 * 1024 * 1024,
  maxDepth: i64 = 128,
): string {
  try {
    evalScript(source, { maxSteps, maxMemoryBytes, maxDepth });
    assert(false, `expected ${want} for script: ${source}`);
    return "";
  } catch (e) {
    assert(
      e.code === want,
      `expected ${want}, got ${e.code} (${e.message}) for script: ${source}`,
    );
    return e.message;
  }
}

test("evaluates arithmetic, bitwise, boolean, comparison, and type-annotated expressions", () => {
  try {
    assert(evalScript("1 + 2 * 3").asInt() === 7, "precedence");
    assert(evalScript("(1 + 2) * 3").asInt() === 9, "grouping");
    assert(evalScript("2 ** 3 ** 2").asInt() === 512, "right-assoc pow");
    assert(evalScript("17 % 5").asInt() === 2, "modulo");
    assert(evalScript("0xff + 0b1010 + 0o10").asInt() === 273, "radices");
    assert(evalScript("1_000 + 2_500").asInt() === 3500, "underscores");
    assert(evalScript("(5 & 3) | (1 << 3)").asInt() === 9, "bitwise");
    assert(evalScript("true && !false || false").asBool() === true, "logical");
    assert(evalScript("null ?? undefined ?? 42").asInt() === 42, "nullish");
    assert(evalScript("0 ?? 99").asInt() === 0, "nullish keeps 0");
    assert(evalScript("3 < 5 ? 'yes' : 'no'").asString() === "yes", "ternary");
    assert(evalScript("typeof 42").asString() === "number", "typeof num");
    assert(evalScript("typeof undeclaredName").asString() === "undefined", "typeof undeclared");
    const typed = evalScript(`
      type Pair = { x: i64; y: i64 };
      function add(a: i64, b: i64): i64 {
        const sum: i64 = (a + b) as i64;
        return sum;
      }
      add(19, 23);
    `);
    assert(typed.asInt() === 42, "type annotations ignored cleanly");
  } catch (e) {
    assert(false, `unexpected error: ${e.code}: ${e.message}`);
  }
});

test("supports variables, scoping, control flow, and loops", () => {
  try {
    const res = evalScript(`
      let total = 0;
      for (let i = 1; i <= 10; i++) {
        if (i % 2 === 0) continue;
        total += i;
      }
      let n = 5;
      while (n > 0) {
        if (n === 2) break;
        total += n;
        n--;
      }
      const xs = [10, 20, 30];
      for (const x of xs) total += x;
      const obj = { a: 1, b: 2 };
      let keys = "";
      for (const k in obj) keys += k;
      return { total, keys };
    `);
    assert(res.isObject(), "returns object");
    assert(res.get("total")!.asInt() === 25 + 12 + 60, "loop sum");
    assert(res.get("keys")!.asString() === "ab", "for..in keys");
  } catch (e) {
    assert(false, `unexpected error: ${e.code}: ${e.message}`);
  }
});

test("supports functions, closures, recursion, default and rest params", () => {
  try {
    const res = evalScript(`
      // Hoisted recursive function
      const f6 = fact(6);
      function fact(n) {
        if (n <= 1) return 1;
        return n * fact(n - 1);
      }

      // Closure mutating captured state
      function makeCounter(start = 0) {
        let count = start;
        return (step = 1) => {
          count += step;
          return count;
        };
      }
      const c = makeCounter(10);
      const a = c();
      const b = c(5);

      // Rest parameters
      const sumAll = (...nums) => nums.reduce((acc, x) => acc + x, 0);
      return [f6, a, b, sumAll(1, 2, 3, 4)];
    `);
    assert(res.toJson() === "[720,11,16,10]", `got ${res.toJson()}`);
  } catch (e) {
    assert(false, `unexpected error: ${e.code}: ${e.message}`);
  }
});

test("supports strings, template literals, arrays, objects, Math, and JSON", () => {
  try {
    const res = evalScript(`
      const name = "  Fish Lang  ".trim().toLowerCase();
      const greeting = \`hello \${name.replace("fish", "fast")}!\`;
      const parts = "a,b,c".split(",");
      const nums = [3, 1, 4, 1, 5, 9];
      const doubled = nums.filter(x => x > 2).map(x => x * 2);
      const sorted = [...nums].sort((a, b) => a - b);
      const base = { a: 1, b: 2 };
      const merged = { ...base, b: 20, c: 30 };
      const opt = null;
      const safe = opt?.missing ?? "fallback";
      const parsed = JSON.parse('{"k":[1,2]}');
      return {
        greeting,
        joined: parts.join("-"),
        doubled,
        sorted,
        keys: Object.keys(merged),
        safe,
        sqrt: Math.sqrt(81),
        parsedK: parsed.k[1],
        hasB: "b" in merged,
      };
    `);
    assert(res.get("greeting")!.asString() === "hello fast lang!", "template & replace");
    assert(res.get("joined")!.asString() === "a-b-c", "split & join");
    assert(res.get("doubled")!.toJson() === "[6,8,10,18]", "filter & map");
    assert(res.get("sorted")!.toJson() === "[1,1,3,4,5,9]", "spread & sort");
    assert(res.get("keys")!.toJson() === '["a","b","c"]', "Object.keys");
    assert(res.get("safe")!.asString() === "fallback", "optional chaining");
    assert(res.get("sqrt")!.asInt() === 9, "Math.sqrt");
    assert(res.get("parsedK")!.asInt() === 2, "JSON.parse");
    assert(res.get("hasB")!.asBool() === true, "in operator");
  } catch (e) {
    assert(false, `unexpected error: ${e.code}: ${e.message}`);
  }
});

test("supports try/catch/finally and throw", () => {
  try {
    const res = evalScript(`
      let log = [];
      try {
        log.push("try");
        throw new Error("boom");
        log.push("unreachable");
      } catch (e) {
        log.push("catch:" + e.message);
      } finally {
        log.push("finally");
      }
      try {
        const x = 1;
        x = 2;
      } catch (e) {
        log.push("const-err");
      }
      return log;
    `);
    assert(
      res.toJson() === '["try","catch:boom","finally","const-err"]',
      `got ${res.toJson()}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.code}: ${e.message}`);
  }
});

test("supports host globals and host functions while remaining sandboxed", () => {
  try {
    let interp = new Interpreter({ maxSteps: 50_000, maxMemoryBytes: 1024 * 1024 });
    let cfg = new Map<string, InterpValue>();
    cfg.set("multiplier", InterpValue.int(3));
    cfg.set("label", InterpValue.string("ok"));
    interp.setGlobal("config", InterpValue.object(cfg));
    interp.setGlobal("offset", InterpValue.int(7));
    interp.registerFunction("hostAdd", (args: Ref<InterpValue[]>): InterpValue throws InterpError => {
      const a = args.length > 0 ? args[0]!.asNumber() : 0;
      const b = args.length > 1 ? args[1]!.asNumber() : 0;
      return InterpValue.number(a + b);
    });

    const out = interp.eval(`
      const v = hostAdd(offset, 5) * config.multiplier;
      return config.label + ":" + String(v);
    `);
    assert(out.asString() === "ok:36", `got ${out.asString()}`);
    assert(interp.stepsUsed() > 0, "stepsUsed > 0");
    assert(interp.memoryUsed() > 0, "memoryUsed > 0");

    // Verify pure sandbox: no fs, process, fetch, or Bun globals exist.
    const sandboxed = interp.eval(`
      return [
        typeof fs,
        typeof process,
        typeof fetch,
        typeof Bun,
        typeof require,
      ];
    `);
    assert(
      sandboxed.toJson() ===
        '["undefined","undefined","undefined","undefined","undefined"]',
      `sandbox leaked: ${sandboxed.toJson()}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.code}: ${e.message}`);
  }
});

test("enforces maxSteps on infinite loops and prevents try/catch bypass", () => {
  expectErrorCode("while (true) {}", "STEP_LIMIT", 500);
  expectErrorCode("for (;;) {}", "STEP_LIMIT", 500);
  // Script must NOT be able to catch STEP_LIMIT
  expectErrorCode("try { while (true) {} } catch (e) { return 1; }", "STEP_LIMIT", 500);
});

test("enforces maxMemoryBytes on string doubling, repeat, and array growth bombs", () => {
  // String doubling bomb
  expectErrorCode(
    'let s = "abcdefgh"; for (let i = 0; i < 30; i++) { s = s + s; } s;',
    "MEMORY_LIMIT",
    100_000,
    64 * 1024,
  );
  // String repeat bomb
  expectErrorCode(
    '"x".repeat(10000000);',
    "MEMORY_LIMIT",
    100_000,
    64 * 1024,
  );
  // Unbounded array growth bomb
  expectErrorCode(
    "let a = []; for (let i = 0; i < 100000; i++) { a.push(i); } a.length;",
    "MEMORY_LIMIT",
    5_000_000,
    32 * 1024,
  );
  // Script must NOT be able to catch MEMORY_LIMIT
  expectErrorCode(
    'try { "x".repeat(10000000); } catch (e) { return 1; }',
    "MEMORY_LIMIT",
    100_000,
    64 * 1024,
  );
});

test("enforces maxDepth on infinite recursion and prevents try/catch bypass", () => {
  expectErrorCode("function f(n) { return f(n + 1); } f(0);", "DEPTH_LIMIT", 100_000, 4 * 1024 * 1024, 32);
  // Script must NOT be able to catch DEPTH_LIMIT
  expectErrorCode(
    "function f() { return f(); } try { f(); } catch (e) { return 1; }",
    "DEPTH_LIMIT",
    100_000,
    4 * 1024 * 1024,
    32,
  );
});

test("reports parse and runtime errors cleanly without panicking host", () => {
  expectErrorCode("let = ;", "PARSE_ERROR");
  expectErrorCode('const s = "unterminated', "PARSE_ERROR");
  expectErrorCode("1 + * 2", "PARSE_ERROR");
  expectErrorCode("unknownVar + 1", "RUNTIME_ERROR");
  expectErrorCode("const x = 1; x();", "RUNTIME_ERROR");
  expectErrorCode("const x = null; x.foo;", "RUNTIME_ERROR");
  expectErrorCode('throw "custom failure";', "RUNTIME_ERROR");
});

test("enforces parser DEPTH_LIMIT on deeply nested expressions, literals, and JSON.parse", () => {
  const deepArrays = "[".repeat(120) + "1" + "]".repeat(120);
  expectErrorCode(deepArrays, "DEPTH_LIMIT", 100_000, 4 * 1024 * 1024, 64);

  const deepNot = "!".repeat(120) + "true";
  expectErrorCode(deepNot, "DEPTH_LIMIT", 100_000, 4 * 1024 * 1024, 64);

  const deepPow = "2 ** ".repeat(120) + "2";
  expectErrorCode(deepPow, "DEPTH_LIMIT", 100_000, 4 * 1024 * 1024, 64);

  const deepParens = "(".repeat(120) + "1" + ")".repeat(120);
  expectErrorCode(deepParens, "DEPTH_LIMIT", 100_000, 4 * 1024 * 1024, 64);

  const deepJson = `JSON.parse('${"[".repeat(120)}1${"]".repeat(120)}');`;
  expectErrorCode(deepJson, "DEPTH_LIMIT", 100_000, 4 * 1024 * 1024, 64);
});

test("blocks DAG explosion and circular structures in JSON.stringify and return values", () => {
  // 30-level DAG in JSON.stringify hits STEP_LIMIT or MEMORY_LIMIT
  try {
    evalScript(
      "let a = [1, 1]; for (let i = 0; i < 30; i++) a = [a, a]; JSON.stringify(a);",
      { maxSteps: 20_000, maxMemoryBytes: 512 * 1024 },
    );
    assert(false, "expected limit error on DAG JSON.stringify");
  } catch (e) {
    assert(
      e.code === "STEP_LIMIT" || e.code === "MEMORY_LIMIT",
      `expected STEP_LIMIT or MEMORY_LIMIT, got ${e.code}`,
    );
  }

  // 30-level DAG returned directly to host (toPublic) hits STEP_LIMIT or MEMORY_LIMIT
  try {
    evalScript(
      "let a = [1, 1]; for (let i = 0; i < 30; i++) a = [a, a]; return a;",
      { maxSteps: 20_000, maxMemoryBytes: 512 * 1024 },
    );
    assert(false, "expected limit error on DAG return");
  } catch (e) {
    assert(
      e.code === "STEP_LIMIT" || e.code === "MEMORY_LIMIT",
      `expected STEP_LIMIT or MEMORY_LIMIT, got ${e.code}`,
    );
  }

  // Cyclic JSON.stringify throws catchable TypeError
  try {
    const caught = evalScript(`
      const o = {};
      o.self = o;
      try {
        JSON.stringify(o);
        return "missed";
      } catch (e) {
        return e.message;
      }
    `);
    assert(
      caught.asString().includes("TypeError") &&
        caught.asString().includes("circular"),
      `got ${caught.asString()}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.code}: ${e.message}`);
  }

  // Cyclic return value to host throws RUNTIME_ERROR cleanly
  expectErrorCode("const a = []; a.push(a); return a;", "RUNTIME_ERROR");
});

test("enforces MEMORY_LIMIT on replaceAll, split, concat, and large/non-finite array indices", () => {
  // replaceAll non-empty bomb
  expectErrorCode(
    'const big = "a".repeat(2000); const s = "x".repeat(2000); s.replaceAll("x", big);',
    "MEMORY_LIMIT",
    500_000,
    128 * 1024,
  );
  // replaceAll empty-needle bomb
  expectErrorCode(
    'const big = "a".repeat(2000); const s = "x".repeat(2000); s.replaceAll("", big);',
    "MEMORY_LIMIT",
    500_000,
    128 * 1024,
  );
  // split bomb
  expectErrorCode(
    'const s = "a".repeat(5000); s.split("");',
    "MEMORY_LIMIT",
    500_000,
    64 * 1024,
  );
  // concat bomb
  expectErrorCode(
    "let a = []; for (let i = 0; i < 200; i++) a.push(i); let b = a; for (let i = 0; i < 20; i++) b = b.concat(b); b.length;",
    "MEMORY_LIMIT",
    500_000,
    64 * 1024,
  );
  // Huge array index (would overflow grow * 24 without pre-check)
  expectErrorCode("const a = []; a[4e17] = 1;", "MEMORY_LIMIT", 100_000, 64 * 1024);
  // Non-finite array indices raise RangeError cleanly without UB
  expectErrorCode("const a = []; a[Infinity] = 1;", "RUNTIME_ERROR");
  expectErrorCode("const a = []; a[NaN] = 1;", "RUNTIME_ERROR");
});

test("preserves registered host functions if Interpreter.eval fails during setup", () => {
  let interp = new Interpreter({ maxSteps: 50_000, maxMemoryBytes: 16 * 1024 });
  interp.registerFunction(
    "hostSum",
    (args: Ref<InterpValue[]>): InterpValue throws InterpError => {
      return InterpValue.number(args[0]!.asNumber() + args[1]!.asNumber());
    },
  );
  // Oversized global triggers MEMORY_LIMIT during VM setup (before execProgram).
  interp.setGlobal("huge", InterpValue.string("x".repeat(32 * 1024)));
  let threwSetup = false;
  try {
    interp.eval("1");
  } catch (e) {
    assert(e.code === "MEMORY_LIMIT", `expected MEMORY_LIMIT, got ${e.code}`);
    threwSetup = true;
  }
  assert(threwSetup, "setup should have thrown MEMORY_LIMIT");

  // Replace huge global and verify host function is still intact and callable.
  interp.setGlobal("huge", InterpValue.string("small"));
  try {
    const res = interp.eval("hostSum(19, 23)");
    assert(res.asInt() === 42, `expected 42, got ${res.toString()}`);
  } catch (e) {
    assert(false, `host function lost after setup error: ${e.code}: ${e.message}`);
  }
});
