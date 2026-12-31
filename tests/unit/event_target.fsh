// EventTarget<Events>, Event, and CustomEvent<T>: typed literal-key listeners
// through a const EventTarget, once, AbortSignal, dispatchEvent, preventDefault,
// stopImmediatePropagation, owned captures, compile-time refusal of async and
// throwing listeners, and zero leaks under FISH_LEAKS=1.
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
  const dir = scratch(`fish-event-target-${name}-`);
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

function checkSource(src: string): CompileError | undefined {
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) return e;
    return new CompileError("internal", `an internal error: ${e.message}`, 0, 0);
  }
  return undefined;
}

function rejectsContaining(
  name: string,
  src: string,
  expectedSubstring: string,
): void {
  const err = checkSource(src);
  assert(err !== undefined, `${name}: expected compile error, but it checked`);
  assert(
    err!.message.includes(expectedSubstring),
    `${name}: expected error containing '${expectedSubstring}', got ${err!.code}: ${err!.message}`,
  );
}

test("EventTarget typed dispatch, ordering, preventDefault, stopImmediatePropagation, and Event", () => {
  const out = runProgram(
    "basic",
    `type User = { id: i64; name: string };
type AppEvents = { saved: User; ping: i64 };

function main() {
  // Standalone Event checks
  const raw = new Event("click", { cancelable: true });
  assert(raw.type === "click");
  assert(raw.cancelable === true);
  assert(raw.defaultPrevented === false);
  raw.preventDefault();
  assert(raw.defaultPrevented === true);

  const nonCancel = new Event("scroll");
  assert(nonCancel.cancelable === false);
  nonCancel.preventDefault();
  assert(nonCancel.defaultPrevented === false);

  // Typed EventTarget bound as const
  const target = new EventTarget<AppEvents>();
  const log = shared({ items: new Lock<string[]>([]) });

  const log1 = log.clone();
  target.addEventListener("saved", (e) => {
    const id: i64 = e.detail.id;
    const name: string = e.detail.name;
    assert(e instanceof Event);
    log1.items.update((xs) => {
      xs.push("first:" + String(id) + ":" + name + ":" + String(e.defaultPrevented));
    });
    e.preventDefault();
  });

  const log2 = log.clone();
  target.addEventListener("saved", (e) => {
    log2.items.update((xs) => {
      xs.push("second:" + e.detail.name + ":" + String(e.defaultPrevented));
    });
  });

  const logPing = log.clone();
  target.addEventListener("ping", (e) => {
    const n: i64 = e.detail * 2;
    logPing.items.update((xs) => {
      xs.push("ping:" + String(n));
    });
  });

  // Cancelable event: preventDefault flips defaultPrevented and dispatchEvent returns false
  const ev1 = new CustomEvent("saved", {
    detail: { id: 7, name: "ada" },
    cancelable: true,
  });
  const ok1 = target.dispatchEvent(ev1);
  assert(ok1 === false);
  assert(ev1.defaultPrevented === true);

  // Non-cancelable event: preventDefault is a no-op and dispatchEvent returns true
  const ev2 = new CustomEvent("saved", {
    detail: { id: 8, name: "grace" },
    cancelable: false,
  });
  const ok2 = target.dispatchEvent(ev2);
  assert(ok2 === true);
  assert(ev2.defaultPrevented === false);

  // Different event key
  const ok3 = target.dispatchEvent(new CustomEvent("ping", { detail: 21 }));
  assert(ok3 === true);

  // stopImmediatePropagation stops later listeners
  const stopTarget = new EventTarget<{ go: string }>();
  const stopLog = shared({ items: new Lock<string[]>([]) });
  const s1 = stopLog.clone();
  stopTarget.addEventListener("go", (e) => {
    s1.items.update((xs) => {
      xs.push("a:" + e.detail);
    });
    e.stopImmediatePropagation();
  });
  const s2 = stopLog.clone();
  stopTarget.addEventListener("go", (e) => {
    s2.items.update((xs) => {
      xs.push("b:" + e.detail);
    });
  });
  const okStop = stopTarget.dispatchEvent(new CustomEvent("go", { detail: "now" }));
  assert(okStop === true);

  console.log(log.items.update((xs) => xs.join("|")));
  console.log(stopLog.items.update((xs) => xs.join("|")));
}`,
  );
  same(
    out.trim(),
    "first:7:ada:false|second:ada:true|first:8:grace:false|second:grace:false|ping:42\na:now",
    "EventTarget dispatch output",
  );
});

test("EventTarget once, AbortSignal, owned captures, and re-entrant dispatch", () => {
  const out = runProgram(
    "options",
    `type Msg = { text: string };
type Events = { msg: Msg; step: i64 };

function main() {
  const target = new EventTarget<Events>();
  const log = shared({ items: new Lock<string[]>([]) });

  // Listener capturing an owned string (moved into closure)
  const prefix = "owned-" + "tag";
  const logOwned = log.clone();
  target.addEventListener(
    "msg",
    (e) => {
      logOwned.items.update((xs) => {
        xs.push(prefix + ":" + e.detail.text);
      });
    },
    { once: true },
  );

  // Persistent listener
  const logAlways = log.clone();
  target.addEventListener("msg", (e) => {
    logAlways.items.update((xs) => {
      xs.push("always:" + e.detail.text);
    });
  });

  // Already-aborted signal: listener must never run
  const logAlready = log.clone();
  target.addEventListener(
    "msg",
    (e) => {
      logAlready.items.update((xs) => {
        xs.push("never:" + e.detail.text);
      });
    },
    { signal: AbortSignal.abort() },
  );

  // Aborted before second dispatch
  const controller = new AbortController();
  const logSig = log.clone();
  target.addEventListener(
    "msg",
    (e) => {
      logSig.items.update((xs) => {
        xs.push("sig:" + e.detail.text);
      });
    },
    { signal: controller.signal },
  );

  target.dispatchEvent(new CustomEvent("msg", { detail: { text: "one" } }));
  controller.abort();
  target.dispatchEvent(new CustomEvent("msg", { detail: { text: "two" } }));

  // Earlier listener aborting a later listener's signal mid-dispatch
  const midTarget = new EventTarget<{ step: i64 }>();
  const midController = new AbortController();
  const midSignal = midController.signal;
  const midLog = shared({ items: new Lock<string[]>([]) });
  const m1 = midLog.clone();
  midTarget.addEventListener("step", (e) => {
    m1.items.update((xs) => {
      xs.push("m1:" + String(e.detail));
    });
    midController.abort();
  });
  const m2 = midLog.clone();
  midTarget.addEventListener(
    "step",
    (e) => {
      m2.items.update((xs) => {
        xs.push("m2:" + String(e.detail));
      });
    },
    { signal: midSignal },
  );
  midTarget.dispatchEvent(new CustomEvent("step", { detail: 9 }));

  console.log(log.items.update((xs) => xs.join("|")));
  console.log(midLog.items.update((xs) => xs.join("|")));
}`,
  );
  same(
    out.trim(),
    "owned-tag:one|always:one|sig:one|always:two\nm1:9",
    "EventTarget options output",
  );
});

test("EventTarget pinned captures, stopImmediatePropagation preserving once, and re-entrancy", () => {
  const out = runProgram(
    "reentrant",
    `type Events = { tick: i64; chain: i64 };

function main() {
  const log = shared({ items: new Lock<string[]>([]) });

  // 1. Direct owned Atomic<i64> capture (pinned/move-only): must not panic and must persist state
  const counterTarget = new EventTarget<Events>();
  const directCount = new Atomic<i64>(0);
  const logCount = log.clone();
  counterTarget.addEventListener("tick", (e) => {
    const next = directCount.add(e.detail) + e.detail;
    logCount.items.update((xs) => {
      xs.push("atomic:" + String(next));
    });
  });
  counterTarget.dispatchEvent(new CustomEvent("tick", { detail: 3 }));
  counterTarget.dispatchEvent(new CustomEvent("tick", { detail: 4 }));

  // 2. stopImmediatePropagation on first dispatch must NOT remove a subsequent { once: true } listener
  const onceTarget = new EventTarget<Events>();
  const shouldStop = new Atomic<i64>(1);
  const logStop = log.clone();
  onceTarget.addEventListener("tick", (e) => {
    const stopNow = shouldStop.load() === 1;
    logStop.items.update((xs) => {
      xs.push("gate:" + String(e.detail) + ":" + String(stopNow));
    });
    if (stopNow) {
      shouldStop.store(0);
      e.stopImmediatePropagation();
    }
  });
  const logOnceAfter = log.clone();
  onceTarget.addEventListener(
    "tick",
    (e) => {
      logOnceAfter.items.update((xs) => {
        xs.push("once-after:" + String(e.detail));
      });
    },
    { once: true },
  );
  // First dispatch stops before once-after; second dispatch runs once-after; third does not
  onceTarget.dispatchEvent(new CustomEvent("tick", { detail: 1 }));
  onceTarget.dispatchEvent(new CustomEvent("tick", { detail: 2 }));
  onceTarget.dispatchEvent(new CustomEvent("tick", { detail: 3 }));

  // 3. Re-entrant dispatchEvent and addEventListener from inside a listener
  const reTarget = new EventTarget<Events>();
  const reLog = shared({ items: new Lock<string[]>([]) });
  const r1 = reLog.clone();
  const lateLog = reLog.clone();
  // Use a once listener that re-entrantly dispatches and also registers a new listener
  // (using a shared wrapper to hold the EventTarget or calling a nested target)
  const nested = new EventTarget<Events>();
  const n1 = reLog.clone();
  nested.addEventListener(
    "chain",
    (e) => {
      n1.items.update((xs) => {
        xs.push("nested-once:" + String(e.detail));
      });
    },
    { once: true },
  );
  reTarget.addEventListener(
    "chain",
    (e) => {
      r1.items.update((xs) => {
        xs.push("outer-once:" + String(e.detail));
      });
      nested.dispatchEvent(new CustomEvent("chain", { detail: e.detail + 10 }));
      nested.dispatchEvent(new CustomEvent("chain", { detail: e.detail + 20 }));
    },
    { once: true },
  );
  reTarget.dispatchEvent(new CustomEvent("chain", { detail: 1 }));
  reTarget.dispatchEvent(new CustomEvent("chain", { detail: 2 }));

  // 4. Same-target re-entrant dispatchEvent + addEventListener via shared handle
  const sharedTarget = shared({ target: new EventTarget<Events>() });
  const st1 = sharedTarget.clone();
  const stLog1 = lateLog.clone();
  const stLog2 = lateLog.clone();
  sharedTarget.target.addEventListener(
    "chain",
    (e) => {
      stLog1.items.update((xs) => {
        xs.push("re-once:" + String(e.detail));
      });
      const addedLog = stLog2.clone();
      st1.target.addEventListener("chain", (e2) => {
        addedLog.items.update((xs) => {
          xs.push("added:" + String(e2.detail));
        });
      });
      // Re-entrant dispatch: re-once must not fire again; newly added listener fires on this dispatch
      st1.target.dispatchEvent(new CustomEvent("chain", { detail: e.detail + 100 }));
    },
    { once: true },
  );
  const stLogPersist = lateLog.clone();
  sharedTarget.target.addEventListener("chain", (e) => {
    stLogPersist.items.update((xs) => {
      xs.push("persist:" + String(e.detail));
    });
  });
  sharedTarget.target.dispatchEvent(new CustomEvent("chain", { detail: 5 }));

  console.log(log.items.update((xs) => xs.join("|")));
  console.log(reLog.items.update((xs) => xs.join("|")));
}`,
  );
  same(
    out.trim(),
    "atomic:3|atomic:7|gate:1:true|gate:2:false|once-after:2|gate:3:false\nouter-once:1|nested-once:11|re-once:5|persist:105|added:105|persist:5",
    "EventTarget pinned/reentrant output",
  );
});

test("EventTarget refuses async and throwing listeners at compile time", () => {
  rejectsContaining(
    "inline async arrow listener",
    `type User = { id: i64 };
    function main() {
      const target = new EventTarget<{ saved: User }>();
      target.addEventListener("saved", async (e) => {
        console.log(e.detail.id);
      });
    }`,
    "emitAsync",
  );

  rejectsContaining(
    "inline async arrow listener inside async main",
    `type User = { id: i64 };
    async function main() {
      const target = new EventTarget<{ saved: User }>();
      target.addEventListener("saved", async (e) => {
        await yieldNow();
        console.log(e.detail.id);
      });
    }`,
    "emitAsync",
  );

  rejectsContaining(
    "named async function listener",
    `type User = { id: i64 };
    async function onSaved(e: CustomEvent<User>): Promise<void> {
      console.log(e.detail.id);
    }
    async function main() {
      const target = new EventTarget<{ saved: User }>();
      target.addEventListener("saved", onSaved);
    }`,
    "emitAsync",
  );

  rejectsContaining(
    "sync arrow returning Promise listener",
    `type User = { id: i64 };
    async function work(): Promise<void> {}
    async function main() {
      const target = new EventTarget<{ saved: User }>();
      target.addEventListener("saved", (_e) => work());
    }`,
    "emitAsync",
  );

  rejectsContaining(
    "inline throwing listener",
    `type User = { id: i64 };
    function main() {
      const target = new EventTarget<{ saved: User }>();
      target.addEventListener("saved", (e) => {
        if (e.detail.id < 0) throw new Error("bad user");
      });
    }`,
    "throw",
  );

  rejectsContaining(
    "named throwing function listener",
    `type User = { id: i64 };
    function onSaved(e: CustomEvent<User>): void throws Error {
      if (e.detail.id < 0) throw new Error("bad user");
    }
    function main() {
      const target = new EventTarget<{ saved: User }>();
      target.addEventListener("saved", onSaved);
    }`,
    "throws",
  );
});
