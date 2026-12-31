// EventEmitter<Events> from node:events / std:events: typed literal-key listeners
// through a const EventEmitter, sync and async listeners, emitAsync sequential
// ordering, emit panicking on async listeners, unhandled "error" panics, once,
// AbortSignal, listenerCount, removeAllListeners, pinned captures, re-entrancy,
// compile-time refusal of throwing listeners, and zero leaks under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-event-emitter-${name}-`);
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), file, out))
      warnings.push(formatError(w, file, src, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  if (warnings.length > 0) {
    removed(dir);
    same(warnings.join("\n"), "", `${name} build warnings`);
  }
  const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(ran.stdout);
  const stderr = text(ran.stderr);
  const code = ran.status ?? -1;
  removed(dir);
  assert(
    code === 0 && stderr === "",
    `${name} failed (exit ${code}):\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  return stdout;
}

function runProgramExpectPanic(
  name: string,
  src: string,
  expectedSubstring: string,
): string {
  const dir = scratch(`fish-event-emitter-panic-${name}-`);
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  try {
    for (const _w of build(cachedSession(), file, out)) {
    }
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  const ran = spawnSync(out, []);
  const stdout = text(ran.stdout);
  const stderr = text(ran.stderr);
  const code = ran.status ?? 0;
  removed(dir);
  assert(
    code !== 0,
    `${name}: expected non-zero exit (panic), got 0\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  const combined = stdout + "\n" + stderr;
  assert(
    combined.includes(expectedSubstring),
    `${name}: expected panic output containing '${expectedSubstring}', got:\n${combined}`,
  );
  return combined;
}

function checkSource(src: string): CompileError | undefined {
  const dir = scratch("fish-event-emitter-check-");
  const file = join(dir, "case.fsh");
  try {
    writeFileSync(file, src);
    let compilation = newCompilation(cachedSession());
    // Compile through build's loader path via check after loading node:events
    const out = join(dir, "case");
    build(cachedSession(), file, out);
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) return e;
    return new CompileError("internal", `an internal error: ${e.message}`, 0, 0);
  }
  removed(dir);
  return undefined;
}

function rejectsContaining(
  name: string,
  src: string,
  expectedCode: string,
  expectedSubstring: string,
): void {
  const err = checkSource(src);
  assert(err !== undefined, `${name}: expected compile error, but it checked`);
  if (expectedCode !== "") {
    assert(
      err!.code === expectedCode,
      `${name}: expected error code ${expectedCode}, got ${err!.code}: ${err!.message}`,
    );
  }
  assert(
    err!.message.includes(expectedSubstring),
    `${name}: expected error containing '${expectedSubstring}', got ${err!.code}: ${err!.message}`,
  );
}

test("EventEmitter sync on, once, emit, signal, listenerCount, removeAllListeners, and imports", () => {
  const out = runProgram(
    "sync",
    `import { EventEmitter } from "node:events";
import { EventEmitter as BareEmitter } from "events";
import { EventEmitter as StdEmitter } from "std:events";

type User = { id: i64; name: string };
type AppEvents = { saved: User; ping: i64 };

function main() {
  const bus = new EventEmitter<AppEvents>();
  const log = shared({ items: new Lock<string[]>([]) });

  assert(bus.listenerCount("saved") === 0);
  assert(bus.emit("saved", { id: 0, name: "nobody" }) === false);

  const l1 = log.clone();
  bus.on("saved", (u) => {
    const id: i64 = u.id;
    const name: string = u.name;
    l1.items.update((xs) => {
      xs.push("first:" + String(id) + ":" + name);
    });
  });

  const lOnce = log.clone();
  bus.once("saved", (u) => {
    lOnce.items.update((xs) => {
      xs.push("once:" + u.name);
    });
  });

  // Already-aborted signal is ignored
  const lNever = log.clone();
  bus.on(
    "saved",
    (u) => {
      lNever.items.update((xs) => {
        xs.push("never:" + u.name);
      });
    },
    { signal: AbortSignal.abort() },
  );

  // Signal aborted after first emit
  const ac = new AbortController();
  const lSig = log.clone();
  bus.on(
    "saved",
    (u) => {
      lSig.items.update((xs) => {
        xs.push("sig:" + u.name);
      });
    },
    { signal: ac.signal },
  );

  assert(bus.listenerCount("saved") === 3);
  assert(bus.emit("saved", { id: 1, name: "ada" }) === true);
  // once listener was removed
  assert(bus.listenerCount("saved") === 2);

  ac.abort();
  assert(bus.listenerCount("saved") === 1);
  assert(bus.emit("saved", { id: 2, name: "grace" }) === true);

  // removeAllListeners(event) only removes that event
  const lPing = log.clone();
  bus.on("ping", (n) => {
    lPing.items.update((xs) => {
      xs.push("ping:" + String(n * 2));
    });
  });
  assert(bus.listenerCount("ping") === 1);
  bus.removeAllListeners("saved");
  assert(bus.listenerCount("saved") === 0);
  assert(bus.listenerCount("ping") === 1);
  assert(bus.emit("saved", { id: 3, name: "gone" }) === false);
  assert(bus.emit("ping", 21) === true);

  // removeAllListeners() clears everything
  bus.removeAllListeners();
  assert(bus.listenerCount("ping") === 0);
  assert(bus.emit("ping", 99) === false);

  // Bare and std:events imports work identically
  const d = new BareEmitter<{ hi: string }>();
  const s = new StdEmitter<{ hi: string }>();
  const lDef = log.clone();
  d.on("hi", (v) => {
    lDef.items.update((xs) => {
      xs.push("def:" + v);
    });
  });
  const lStd = log.clone();
  s.on("hi", (v) => {
    lStd.items.update((xs) => {
      xs.push("std:" + v);
    });
  });
  assert(d.emit("hi", "ok") === true);
  assert(s.emit("hi", "ok") === true);

  console.log(log.items.update((xs) => xs.join("|")));
}`,
  );
  same(
    out.trim(),
    "first:1:ada|once:ada|sig:ada|first:2:grace|ping:42|def:ok|std:ok",
    "EventEmitter sync output",
  );
});

test("EventEmitter emitAsync runs mixed sync and async listeners strictly in order, one at a time", () => {
  const out = runProgram(
    "async",
    `import { EventEmitter } from "node:events";

type Events = { job: string };

async function namedAsync(msg: string): Promise<void> {
  await sleep(1);
  const _m = msg;
}

async function main() {
  const bus = new EventEmitter<Events>();
  const log = shared({ items: new Lock<string[]>([]) });

  const l1 = log.clone();
  bus.on("job", (name) => {
    l1.items.update((xs) => {
      xs.push("sync1:" + name);
    });
  });

  const l2 = log.clone();
  bus.on("job", async (name) => {
    l2.items.update((xs) => {
      xs.push("async1-start:" + name);
    });
    await sleep(15);
    l2.items.update((xs) => {
      xs.push("async1-end:" + name);
    });
  });

  const l3 = log.clone();
  bus.once("job", async (name) => {
    l3.items.update((xs) => {
      xs.push("once-async:" + name);
    });
    await sleep(1);
  });

  const l4 = log.clone();
  bus.on("job", (name) => {
    l4.items.update((xs) => {
      xs.push("sync2:" + name);
    });
  });

  const l5 = log.clone();
  bus.on("job", (name) => {
    l5.items.update((xs) => {
      xs.push("ret-promise:" + name);
    });
    return namedAsync(name);
  });

  assert(bus.listenerCount("job") === 5);
  const ran1 = await bus.emitAsync("job", "a");
  assert(ran1 === true);
  assert(bus.listenerCount("job") === 4);

  const ran2 = await bus.emitAsync("job", "b");
  assert(ran2 === true);

  console.log(log.items.update((xs) => xs.join("|")));
}`,
  );
  same(
    out.trim(),
    "sync1:a|async1-start:a|async1-end:a|once-async:a|sync2:a|ret-promise:a|sync1:b|async1-start:b|async1-end:b|sync2:b|ret-promise:b",
    "EventEmitter emitAsync sequential output",
  );
});

test("EventEmitter plain emit panics naming emitAsync when an async listener is active", () => {
  runProgramExpectPanic(
    "emit-async-panic",
    `import { EventEmitter } from "node:events";

type Events = { saved: string };

function main() {
  const bus = new EventEmitter<Events>();
  bus.on("saved", (_v) => {
    console.log("SHOULD_NOT_RUN");
  });
  bus.on("saved", async (_v) => {
    await yieldNow();
  });
  bus.emit("saved", "x");
}`,
    "emitAsync",
  );

  // Aborting or removing the async listener lets plain emit succeed again
  const out = runProgram(
    "emit-after-abort-async",
    `import { EventEmitter } from "node:events";

type Events = { saved: string };

function main() {
  const bus = new EventEmitter<Events>();
  const ac = new AbortController();
  bus.on("saved", (v) => {
    console.log("sync:" + v);
  });
  bus.on(
    "saved",
    async (_v) => {
      await yieldNow();
    },
    { signal: ac.signal },
  );
  ac.abort();
  assert(bus.emit("saved", "ok") === true);
}`,
  );
  same(out.trim(), "sync:ok", "emit succeeds after async listener aborted");
});

test("EventEmitter unhandled error panics with message and handled error delivers to listeners", () => {
  runProgramExpectPanic(
    "unhandled-error-sync",
    `import { EventEmitter } from "node:events";

type Events = { error: Error };

function main() {
  const bus = new EventEmitter<Events>();
  bus.emit("error", new Error("disk full"));
}`,
    "disk full",
  );

  runProgramExpectPanic(
    "unhandled-error-async",
    `import { EventEmitter } from "node:events";

type Events = { error: Error };

async function main() {
  const bus = new EventEmitter<Events>();
  await bus.emitAsync("error", new Error("async disk full"));
}`,
    "async disk full",
  );

  runProgramExpectPanic(
    "unhandled-error-string",
    `import { EventEmitter } from "node:events";

type Events = { error: string };

function main() {
  const bus = new EventEmitter<Events>();
  bus.emit("error", "plain string error");
}`,
    "plain string error",
  );

  const out = runProgram(
    "handled-error",
    `import { EventEmitter } from "node:events";

type Events = { error: Error };

async function main() {
  const bus = new EventEmitter<Events>();
  const log = shared({ items: new Lock<string[]>([]) });

  const l1 = log.clone();
  bus.on("error", (err) => {
    l1.items.update((xs) => {
      xs.push("h1:" + err.message);
    });
  });

  const l2 = log.clone();
  bus.on("error", (err) => {
    l2.items.update((xs) => {
      xs.push("h2:" + err.message);
    });
  });

  assert(bus.emit("error", new Error("caught sync")) === true);
  assert((await bus.emitAsync("error", new Error("caught async"))) === true);

  console.log(log.items.update((xs) => xs.join("|")));
}`,
  );
  same(
    out.trim(),
    "h1:caught sync|h2:caught sync|h1:caught async|h2:caught async",
    "handled error listeners",
  );
});

test("EventEmitter pinned captures, re-entrancy, and once atomicity", () => {
  const out = runProgram(
    "reentrant",
    `import { EventEmitter } from "node:events";

type Events = { tick: i64; chain: i64 };

function main() {
  const log = shared({ items: new Lock<string[]>([]) });

  // Direct owned Atomic<i64> capture (pinned/move-only)
  const counterBus = new EventEmitter<Events>();
  const total = new Atomic<i64>(0);
  const lCount = log.clone();
  counterBus.on("tick", (delta) => {
    const next = total.add(delta) + delta;
    lCount.items.update((xs) => {
      xs.push("atomic:" + String(next));
    });
  });
  counterBus.emit("tick", 3);
  counterBus.emit("tick", 4);

  // Same-emitter re-entrant emit + on + removeAllListeners via shared handle
  const sharedBus = shared({ bus: new EventEmitter<Events>() });
  const sb1 = sharedBus.clone();
  const lRe1 = log.clone();
  const lRe2 = log.clone();
  sharedBus.bus.once("chain", (n) => {
    lRe1.items.update((xs) => {
      xs.push("re-once:" + String(n));
    });
    const addedLog = lRe2.clone();
    sb1.bus.on("chain", (n2) => {
      addedLog.items.update((xs) => {
        xs.push("added:" + String(n2));
      });
    });
    // Re-entrant emit: re-once must not fire again; newly added listener fires
    sb1.bus.emit("chain", n + 100);
  });
  const lPersist = log.clone();
  sharedBus.bus.on("chain", (n) => {
    lPersist.items.update((xs) => {
      xs.push("persist:" + String(n));
    });
  });
  sharedBus.bus.emit("chain", 5);

  console.log(log.items.update((xs) => xs.join("|")));
}`,
  );
  same(
    out.trim(),
    "atomic:3|atomic:7|re-once:5|persist:105|added:105|persist:5",
    "EventEmitter pinned/reentrant output",
  );
});

test("EventEmitter refuses throwing listeners at compile time with E0602", () => {
  rejectsContaining(
    "inline throwing sync listener on on",
    `import { EventEmitter } from "node:events";
    function main() {
      const bus = new EventEmitter<{ saved: i64 }>();
      bus.on("saved", (n) => {
        if (n < 0) throw new Error("bad");
      });
    }`,
    "E0602",
    "throw",
  );

  rejectsContaining(
    "inline throwing async listener on on",
    `import { EventEmitter } from "node:events";
    async function main() {
      const bus = new EventEmitter<{ saved: i64 }>();
      bus.on("saved", async (n) => {
        if (n < 0) throw new Error("bad async");
      });
    }`,
    "E0602",
    "throw",
  );

  rejectsContaining(
    "inline throwing sync listener on once",
    `import { EventEmitter } from "node:events";
    function main() {
      const bus = new EventEmitter<{ saved: i64 }>();
      bus.once("saved", (n) => {
        if (n < 0) throw new Error("bad once");
      });
    }`,
    "E0602",
    "throw",
  );

  rejectsContaining(
    "named throwing sync listener on on",
    `import { EventEmitter } from "node:events";
    function onSaved(n: i64): void throws Error {
      if (n < 0) throw new Error("bad");
    }
    function main() {
      const bus = new EventEmitter<{ saved: i64 }>();
      bus.on("saved", onSaved);
    }`,
    "E0602",
    "throws",
  );

  rejectsContaining(
    "named throwing async listener on once",
    `import { EventEmitter } from "node:events";
    async function onSaved(n: i64): Promise<void> throws Error {
      if (n < 0) throw new Error("bad");
    }
    async function main() {
      const bus = new EventEmitter<{ saved: i64 }>();
      bus.once("saved", onSaved);
    }`,
    "E0602",
    "throws",
  );
});
