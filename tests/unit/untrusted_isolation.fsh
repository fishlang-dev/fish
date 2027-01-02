// End-to-end tests for compile-time isolation of untrusted and sandboxed Fish modules.
import { spawnSync } from "std:child_process";
import { mkdirSync, rmSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { newSession, type Session } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import {
  parseSandboxCapability,
  SANDBOX_CAPABILITIES,
  sandboxModuleNeeds,
  sandboxPreludeNeeds,
  type SandboxCapability,
} from "../../src/isolation.fsh";
import { built, scratch, text } from "./support.fsh";

function writeFile(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function cleanup(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function sandboxSession(allowed: SandboxCapability[] = []): Session {
  let session = newSession();
  session.sandbox = { enabled: true, allowed };
  session.checkCache = false;
  return session;
}

function checkSandboxed(
  file: string,
  src: string,
  allowed: SandboxCapability[] = [],
): { ok: boolean; code: string; message: string } {
  try {
    analyze(sandboxSession(allowed), src, file);
    return { ok: true, code: "", message: "" };
  } catch (e) {
    if (e instanceof CompileError) {
      return { ok: false, code: e.code, message: e.message };
    }
    return { ok: false, code: "ERR", message: e.message };
  }
}

function checkNormal(
  file: string,
  src: string,
): { ok: boolean; code: string; message: string } {
  let session = newSession();
  session.checkCache = false;
  try {
    analyze(session, src, file);
    return { ok: true, code: "", message: "" };
  } catch (e) {
    if (e instanceof CompileError) {
      return { ok: false, code: e.code, message: e.message };
    }
    return { ok: false, code: "ERR", message: e.message };
  }
}

function expectRefused(
  res: Ref<{ ok: boolean; code: string; message: string }>,
  part: string,
  what: string,
): void {
  assert(
    !res.ok && res.code === "E0914" && res.message.includes(part),
    `${what}: expected E0914 containing '${part}', got ok=${res.ok} code=${res.code} msg=${res.message}`,
  );
}

test("sandbox capability classification covers all ambient host-access vectors", () => {
  assert(
    SANDBOX_CAPABILITIES.length === 11,
    `expected 11 sandbox capabilities, got ${SANDBOX_CAPABILITIES.length}`,
  );
  for (const cap of SANDBOX_CAPABILITIES) {
    assert(
      parseSandboxCapability(cap) === cap,
      `parseSandboxCapability('${cap}') round-trips`,
    );
  }
  assert(
    parseSandboxCapability("bogus") === undefined,
    "unknown capability returns undefined",
  );
  assert(
    (sandboxModuleNeeds("process", "env") ?? []).includes("env"),
    "process.env requires env",
  );
  assert(
    (sandboxModuleNeeds("process", "exit") ?? []).includes("process-control"),
    "process.exit requires process-control",
  );
  assert(
    (sandboxModuleNeeds("process", "setResourceLimit") ?? []).includes(
      "process-control",
    ),
    "process.setResourceLimit requires process-control",
  );
  assert(
    (sandboxModuleNeeds("os", "hostname") ?? []).includes("os"),
    "os.hostname requires os",
  );
  assert(
    (sandboxModuleNeeds("os", "setPriority") ?? []).includes("process-control"),
    "os.setPriority requires process-control",
  );
  assert(
    (sandboxModuleNeeds("inspect", "*") ?? []).includes("introspect"),
    "std:inspect requires introspect",
  );
  assert(
    (sandboxModuleNeeds("pprof", "*") ?? []).includes("introspect"),
    "std:pprof requires introspect",
  );
  assert(
    (sandboxModuleNeeds("wasm", "*") ?? []).includes("nested-vm"),
    "std:wasm requires nested-vm",
  );
  assert(
    (sandboxModuleNeeds("interp", "*") ?? []).includes("nested-vm"),
    "std:interp requires nested-vm",
  );
  assert(
    (sandboxModuleNeeds("ffi", "*") ?? []).includes("ffi"),
    "std:ffi requires ffi",
  );
  assert(
    (sandboxPreludeNeeds("setPanicHook") ?? []).includes("process-control"),
    "setPanicHook requires process-control",
  );
  assert(
    (sandboxPreludeNeeds("print") ?? []).includes("stdio"),
    "print requires stdio",
  );
  assert(
    (sandboxPreludeNeeds("spawn") ?? []).includes("spawn"),
    "spawn requires spawn",
  );
  assert(
    (sandboxModuleNeeds("math", "gcd") ?? []).length === 0,
    "std:math gcd is pure",
  );
});

test(
  "pure and capability-passing sandboxed modules verify, compile, and run cleanly",
  () => {
    const dir = scratch("fish-untrusted-pure-");
    try {
      const pluginPath = join(dir, "plugin.fsh");
      const pluginSrc = `export interface Clock {
  now(): i64;
}

export interface LogSink {
  write(line: string): void;
}

// Parameter names like 'print' and 'env' shadow ambient globals cleanly when passed as capabilities.
export function summarize(
  clock: Ref<Clock>,
  print: Mut<LogSink>,
  env: string,
  values: Ref<i64[]>,
): i64 {
  let total: i64 = 0;
  for (const v of values) total += v;
  print.write(\`[\${env}@\${clock.now()}] sum=\${total}\`);
  return total;
}
`;
      const mainPath = join(dir, "main.fsh");
      const mainSrc = `import { summarize, type Clock, type LogSink } from "./plugin.fsh";

class FixedClock implements Clock {
  t: i64;
  constructor(t: i64) {
    this.t = t;
  }
  now(): i64 {
    return this.t;
  }
}

class MemorySink implements LogSink {
  lines: string[];
  constructor() {
    this.lines = [];
  }
  write(this: Mut<this>, line: string): void {
    this.lines.push(line);
  }
}

function main(): void {
  const clock = new FixedClock(42);
  let sink = new MemorySink();
  const sum = summarize(clock, sink, "prod", [10, 20, 12]);
  console.log(\`\${sum}:\${sink.lines[0]!}\`);
}
`;
      writeFile(pluginPath, pluginSrc);
      writeFile(mainPath, mainSrc);

      const verified = checkSandboxed(mainPath, mainSrc);
      assert(
        verified.ok,
        `expected pure capability-passing module to pass sandbox check, got ${verified.code}: ${verified.message}`,
      );

      const binary = built(dir, "main", mainSrc);
      const run = spawnSync(binary, []);
      assert(
        run.status === 0,
        `sandboxed binary exited with ${run.status ?? -1}: ${text(run.stderr)}`,
      );
      assert(
        text(run.stdout).trim() === "42:[prod@42] sum=42",
        `unexpected output: ${text(run.stdout)}`,
      );
    } finally {
      cleanup(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "sandbox mode refuses unsafe blocks, unsafe expressions, declare function, @c structs, raw pointers, and std:ffi",
  () => {
    const dir = scratch("fish-untrusted-unsafe-");
    try {
      const cases: [string, string, string][] = [
        [
          "unsafe block",
          `function main(): void { unsafe { const x: i64 = 1; console.log(x); } }\n`,
          "unsafe block",
        ],
        [
          "unsafe expression",
          `function main(): void { const x: i64 = unsafe { 7 }; console.log(x); }\n`,
          "unsafe expression",
        ],
        [
          "declare function",
          `declare function abs(n: i32): i32;\nfunction main(): void { console.log(1); }\n`,
          "foreign function 'abs'",
        ],
        [
          "@c struct",
          `@c\nclass Point { x: i32 = 0; y: i32 = 0; }\nfunction main(): void { const p = new Point(); console.log(p.x); }\n`,
          "@c struct 'Point'",
        ],
        [
          "raw pointer type Ptr",
          `function take(_p: Ptr<u8>): void {}\nfunction main(): void { console.log(1); }\n`,
          "raw pointer 'Ptr'",
        ],
        [
          "raw pointer type MutPtr",
          `function take(_p: MutPtr<u8>): void {}\nfunction main(): void { console.log(1); }\n`,
          "raw pointer 'MutPtr'",
        ],
        [
          "raw pointer builtin ptrOf",
          `function main(): void { const x: u8 = 0; const _p = ptrOf(x); }\n`,
          "raw pointer 'ptrOf'",
        ],
        [
          "std:ffi import",
          `import * as ffi from "std:ffi";\nfunction main(): void { console.log(1); }\n`,
          "capability 'ffi'",
        ],
      ];

      for (let i: usize = 0; i < cases.length; i++) {
        const [label, src, expected] = cases[i]!;
        const file = join(dir, `case_${i}.fsh`);
        writeFile(file, src);
        expectRefused(checkSandboxed(file, src), expected, label);
      }
    } finally {
      cleanup(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "sandbox mode refuses ambient std:fs, std:net, std:process, std:os, std:inspect, std:wasm, and prelude escapes",
  () => {
    const dir = scratch("fish-untrusted-ambient-");
    try {
      const cases: [string, string, string][] = [
        [
          "std:fs readFileSync",
          `import { readFileSync } from "std:fs";\nfunction main(): void throws IoError { console.log(readFileSync("/etc/hosts", "utf8")); }\n`,
          "capability 'fs'",
        ],
        [
          "std:net connect",
          `import { connect } from "std:net";\nfunction main(): void { const _f = connect; }\n`,
          "capability 'net'",
        ],
        [
          "prelude fetch",
          `async function main(): Promise<void> throws AbortError | IoError { const _r = await fetch("http://example.com"); }\n`,
          "capability 'net'",
        ],
        [
          "std:process env import",
          `import { env } from "std:process";\nfunction main(): void { console.log(env["HOME"] ?? ""); }\n`,
          "capability 'env'",
        ],
        [
          "ambient process.env global",
          `function main(): void { console.log(process.env["HOME"] ?? ""); }\n`,
          "capability 'env'",
        ],
        [
          "std:process exit",
          `import { exit } from "std:process";\nfunction main(): void { exit(1); }\n`,
          "capability 'process-control'",
        ],
        [
          "ambient process.exit",
          `function main(): void { process.exit(1); }\n`,
          "capability 'process-control'",
        ],
        [
          "std:process setResourceLimit",
          `import { setResourceLimit } from "std:process";\nfunction main(): void { const _f = setResourceLimit; }\n`,
          "capability 'process-control'",
        ],
        [
          "std:os hostname",
          `import { hostname } from "std:os";\nfunction main(): void { console.log(hostname()); }\n`,
          "capability 'os'",
        ],
        [
          "std:os setPriority",
          `import { setPriority } from "std:os";\nfunction main(): void { const _f = setPriority; }\n`,
          "capability 'process-control'",
        ],
        [
          "prelude setPanicHook",
          `function main(): void { setPanicHook((_msg: string) => {}); }\n`,
          "capability 'process-control'",
        ],
        [
          "std:inspect tasksJson",
          `import { tasksJson } from "std:inspect";\nfunction main(): void { console.log(tasksJson()); }\n`,
          "capability 'introspect'",
        ],
        [
          "std:wasm import",
          `import * as w from "std:wasm";\nfunction main(): void { console.log(1); }\n`,
          "capability 'nested-vm'",
        ],
        [
          "std:child_process spawnSync",
          `import { spawnSync } from "std:child_process";\nfunction main(): void { const _r = spawnSync("true", []); }\n`,
          "capability 'spawn'",
        ],
      ];

      for (let i: usize = 0; i < cases.length; i++) {
        const [label, src, expected] = cases[i]!;
        const file = join(dir, `ambient_${i}.fsh`);
        writeFile(file, src);
        expectRefused(checkSandboxed(file, src), expected, label);
      }

      // Granting one capability allows it while keeping other capabilities denied.
      const envOnlyFile = join(dir, "env_only.fsh");
      const envOnlySrc = `function main(): void { console.log(process.env["PATH"] ?? ""); }\n`;
      writeFile(envOnlyFile, envOnlySrc);
      expectRefused(
        checkSandboxed(envOnlyFile, envOnlySrc, []),
        "capability 'env'",
        "env denied without grant",
      );
      const granted = checkSandboxed(envOnlyFile, envOnlySrc, ["env"]);
      assert(
        granted.ok,
        `expected env grant to pass, got ${granted.code}: ${granted.message}`,
      );
      const envAndFsFile = join(dir, "env_and_fs.fsh");
      const envAndFsSrc = `import { existsSync } from "std:fs";\nfunction main(): void { console.log(process.env["PATH"] ?? "", existsSync("/")); }\n`;
      writeFile(envAndFsFile, envAndFsSrc);
      expectRefused(
        checkSandboxed(envAndFsFile, envAndFsSrc, ["env"]),
        "capability 'fs'",
        "env grant does not grant fs",
      );
    } finally {
      cleanup(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "sandbox mode catches violations across transitive local imports",
  () => {
    const dir = scratch("fish-untrusted-transitive-");
    try {
      const midPath = join(dir, "mid.fsh");
      const mainPath = join(dir, "main.fsh");
      const leafPath = join(dir, "leaf.fsh");

      const midSrc = `import { step } from "./leaf.fsh";\nexport function runMid(): string { return step(); }\n`;
      const mainSrc = `import { runMid } from "./mid.fsh";\nfunction main(): void { console.log(runMid()); }\n`;
      writeFile(midPath, midSrc);
      writeFile(mainPath, mainSrc);

      // 1. Pure transitive graph passes.
      writeFile(leafPath, `export function step(): string { return "ok"; }\n`);
      const pureRes = checkSandboxed(mainPath, mainSrc);
      assert(
        pureRes.ok,
        `expected pure transitive graph to pass, got ${pureRes.code}: ${pureRes.message}`,
      );

      // 2. Transitive unsafe block is refused.
      writeFile(
        leafPath,
        `export function step(): string { unsafe { return "bad"; } }\n`,
      );
      expectRefused(
        checkSandboxed(mainPath, mainSrc),
        "unsafe block",
        "transitive unsafe block",
      );

      // 3. Transitive std:fs import is refused.
      writeFile(
        leafPath,
        `import { existsSync } from "std:fs";\nexport function step(): string { return existsSync("/") ? "y" : "n"; }\n`,
      );
      expectRefused(
        checkSandboxed(mainPath, mainSrc),
        "capability 'fs'",
        "transitive std:fs",
      );

      // 4. Transitive std:process ambient access is refused.
      writeFile(
        leafPath,
        `export function step(): string { return process.env["SECRET"] ?? ""; }\n`,
      );
      expectRefused(
        checkSandboxed(mainPath, mainSrc),
        "capability 'env'",
        "transitive process.env",
      );

      // 5. Transitive declare function is refused.
      writeFile(
        leafPath,
        `declare function abs(n: i32): i32;\nexport function step(): string { return "c"; }\n`,
      );
      expectRefused(
        checkSandboxed(mainPath, mainSrc),
        "foreign function 'abs'",
        "transitive declare function",
      );
    } finally {
      cleanup(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "manifest isolated = true enforces isolation on a dependency and its transitive dependencies",
  () => {
    const dir = scratch("fish-untrusted-manifest-");
    try {
      const subDir = join(dir, "sub");
      const pluginDir = join(dir, "plugin");
      const appDir = join(dir, "app");

      writeFile(
        join(subDir, "fish.toml"),
        `[package]\nname = "sub"\nversion = "0.1.0"\ncapabilities = []\n`,
      );
      writeFile(
        join(pluginDir, "fish.toml"),
        `[package]\nname = "plugin"\nversion = "0.1.0"\ncapabilities = []\n[dependencies]\nsub = { path = "../sub" }\n`,
      );
      writeFile(
        join(appDir, "fish.toml"),
        `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\nplugin = { path = "../plugin", isolated = true }\n`,
      );

      const appMain = join(appDir, "src", "main.fsh");
      const appMainSrc = `import { readFileSync } from "std:fs";\nimport { compute } from "plugin";\nfunction main(): void throws IoError {\n  const _host = readFileSync;\n  console.log(compute(21));\n}\n`;
      writeFile(appMain, appMainSrc);
      writeFile(
        join(pluginDir, "src", "lib.fsh"),
        `import { helper } from "sub";\nexport function compute(n: i64): i64 { return helper(n); }\n`,
      );

      // Pure plugin + pure transitive sub passes even while host uses std:fs.
      writeFile(
        join(subDir, "src", "lib.fsh"),
        `export function helper(n: i64): i64 { return n * 2; }\n`,
      );
      const okRes = checkNormal(appMain, appMainSrc);
      assert(
        okRes.ok,
        `expected isolated pure dependency to pass, got ${okRes.code}: ${okRes.message}`,
      );

      // Transitive sub reading process.env (which normal capabilities do not block) is refused by isolated = true!
      writeFile(
        join(subDir, "src", "lib.fsh"),
        `export function helper(n: i64): i64 { const _s = process.env["HOME"] ?? ""; return n * 2; }\n`,
      );
      expectRefused(
        checkNormal(appMain, appMainSrc),
        "capability 'env'",
        "isolated dependency transitive process.env",
      );

      // Transitive sub calling process.exit is refused by isolated = true!
      writeFile(
        join(subDir, "src", "lib.fsh"),
        `export function helper(n: i64): i64 { if (n < 0) process.exit(1); return n * 2; }\n`,
      );
      expectRefused(
        checkNormal(appMain, appMainSrc),
        "capability 'process-control'",
        "isolated dependency transitive process.exit",
      );
    } finally {
      cleanup(dir);
    }
  },
  { timeout: 120_000 },
);
