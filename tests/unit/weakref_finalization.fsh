// WeakRef and FinalizationRegistry over Rc: runtime behavior under FISH_LEAKS=1 and compile-time
// refusals of non-Rc targets, tokens, and callbacks that touch the target.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

// Builds `source` with the compiler under test, runs the native binary with FISH_LEAKS=1, and
// asserts clean exit, empty stderr (no leaks or panics), and exact stdout.
function runClean(name: string, source: string, wantStdout: string): void {
  const dir = scratch("fish-weakref-");
  const program = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(program, source);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${program}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), program, out))
      warnings.push(formatError(w, program, source, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, `build ${name} failed:\n${formatError(e, program, source)}`);
    assert(false, `build ${name} failed: ${(e as { message: string }).message}`);
  }
  same(warnings.join("\n"), "", `warnings building ${name}`);
  const run = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(run.stdout);
  const stderr = text(run.stderr);
  const status = run.status ?? -1;
  removed(dir);
  same(stderr, "", `${name} stderr (leaks or panics)`);
  assert(status === 0, `${name} exited with ${status}\nstdout:\n${stdout}`);
  same(stdout, wantStdout, `${name} stdout`);
}

// Checks `source` and asserts at least one compile error containing `want`.
function refuses(name: string, source: string, want: string): void {
  const dir = scratch("fish-weakref-err-");
  const program = join(dir, `${name}.fsh`);
  try {
    writeFileSync(program, source);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${program}: ${e.message}`);
  }
  let formatted: string[] = [];
  let count: usize = 0;
  try {
    const errors = checkProgram(cachedSession(), program);
    count = errors.length;
    for (const e of errors) formatted.push(formatError(e, program, source));
  } catch (e) {
    if (e instanceof CompileError) {
      count = 1;
      formatted.push(formatError(e, program, source));
    } else {
      removed(dir);
      assert(false, `${name}: unexpected error: ${(e as { message: string }).message}`);
    }
  }
  const all = formatted.join("\n");
  removed(dir);
  assert(
    count > 0 && all.includes(want),
    `${name}: expected compile error containing:\n${want}\n--- got (${count} errors):\n${all}`,
  );
}

test(
  "WeakRef deref returns Rc while alive, undefined after drop, and supports multiple WeakRefs",
  () => {
    runClean(
      "weakref_basic",
      `class Node {
  name: string;
  constructor(name: string) { this.name = name; }
  label(): string { return "node:" + this.name; }
}

function peek<T>(w: Ref<WeakRef<Rc<T>>>): boolean {
  return w.deref() !== undefined;
}

function main() {
  let w1: WeakRef<Rc<Node>>;
  let w2: WeakRef<Rc<Node>>;
  {
    const a = new Rc(new Node("alpha"));
    const b = a.clone();
    const r1 = new WeakRef(a);
    const r2 = new WeakRef<Rc<Node>>(b);
    const d1 = r1.deref();
    const d2 = r2.deref();
    if (d1 !== undefined && d2 !== undefined) {
      console.log(d1.name, d1.label(), Rc.ptrEq(d1, d2), peek(r1));
      d1.update((n) => { n.name = "updated"; });
      console.log(a.name, b.name);
    }
    w1 = r1;
    w2 = r2;
  }
  console.log(w1.deref() === undefined, w2.deref() === undefined, peek(w1));
  console.log(w1.deref() === undefined);
}
`,
      "alpha node:alpha true true\nupdated updated\ntrue true false\ntrue\n",
    );
  },
  { timeout: 120_000 },
);

test(
  "FinalizationRegistry runs deterministically on last strong Rc drop and supports multiple registrations",
  () => {
    runClean(
      "finalization_deterministic",
      `class Item {
  name: string;
  constructor(name: string) { this.name = name; }
}

function main() {
  const reg = new FinalizationRegistry<string>((held) => {
    console.log("finalized", held);
  });
  {
    const a = new Rc(new Item("a"));
    const b = a.clone();
    reg.register(a, "first");
    reg.register(a, "second");
    {
      const c = b.clone();
      console.log("inner", c.name);
    }
    console.log("still alive", a.name, b.name);
  }
  console.log("after scope");
}
`,
      "inner a\nstill alive a a\nfinalized first\nfinalized second\nafter scope\n",
    );
  },
  { timeout: 120_000 },
);

test(
  "FinalizationRegistry unregister cancels callbacks by token and handles shared/self tokens",
  () => {
    runClean(
      "finalization_unregister",
      `class Item {
  name: string;
  constructor(name: string) { this.name = name; }
}

class Token {
  id: i64;
  constructor(id: i64) { this.id = id; }
}

function main() {
  const reg = new FinalizationRegistry<string>((held) => {
    console.log("finalized", held);
  });
  {
    const a = new Rc(new Item("a"));
    const b = new Rc(new Item("b"));
    const c = new Rc(new Item("c"));
    const tok = new Rc(new Token(1));
    const other = new Rc(new Token(2));
    reg.register(a, "a-shared", tok);
    reg.register(b, "b-shared", tok);
    reg.register(b, "b-kept");
    reg.register(c, "c-self", c);
    console.log("unreg other", reg.unregister(other));
    console.log("unreg tok", reg.unregister(tok));
    console.log("unreg tok again", reg.unregister(tok));
    console.log("unreg self", reg.unregister(c));
  }
  console.log("done");
}
`,
      "unreg other false\nunreg tok true\nunreg tok again false\nunreg self true\nfinalized b-kept\ndone\n",
    );
  },
  { timeout: 120_000 },
);

test(
  "FinalizationRegistry cannot resurrect target via WeakRef, supports re-entrant callbacks and clean drop",
  () => {
    runClean(
      "finalization_safety_and_drop",
      `class Item {
  name: string;
  constructor(name: string) { this.name = name; }
}

function main() {
  // 1. Inside cleanup, a WeakRef to the target passed in heldValue already returns undefined.
  {
    const reg = new FinalizationRegistry<{ label: string; w: WeakRef<Rc<Item>> }>((held) => {
      console.log("cleanup", held.label, held.w.deref() === undefined);
    });
    {
      const target = new Rc(new Item("t"));
      const wr = new WeakRef(target);
      reg.register(target, { label: "t-held", w: wr });
    }
  }

  // 2. Dropping a FinalizationRegistry before its target unwatches cleanly with no callback.
  {
    const kept = new Rc(new Item("kept"));
    {
      const brief = new FinalizationRegistry<string>((held) => {
        console.log("should not run", held);
      });
      brief.register(kept, "brief");
    }
    console.log("brief dropped", kept.name);
  }

  // 3. Chained drop: a held value's drop releases another registered Rc on the same registry.
  {
    const reg = new FinalizationRegistry<{ label: string; keep: Rc<Item>[] }>((held) => {
      console.log("chain", held.label);
    });
    {
      const a = new Rc(new Item("a"));
      {
        const b = new Rc(new Item("b"));
        reg.register(b, { label: "b", keep: [] });
        reg.register(a, { label: "a", keep: [b.clone()] });
      }
      console.log("a dropping");
    }
  }
  console.log("all clean");
}
`,
      "cleanup t-held true\nbrief dropped kept\na dropping\nchain a\nchain b\nall clean\n",
    );
  },
  { timeout: 120_000 },
);

test(
  "WeakRef and FinalizationRegistry refuse non-Rc arguments and callbacks touching the target at compile time",
  () => {
    refuses(
      "weakref_non_rc_arg",
      `function main() {
  const x = { n: 1 };
  const w = new WeakRef(x);
}
`,
      "'WeakRef' tracks an Rc<T>",
    );

    refuses(
      "weakref_non_rc_type_arg",
      `function main() {
  const x = new Rc({ n: 1 });
  const w = new WeakRef<{ n: i64 }>(x);
}
`,
      "write 'Rc<{ n: i64 }>' in place of '{ n: i64 }'",
    );

    refuses(
      "finalization_non_rc_target",
      `function main() {
  const reg = new FinalizationRegistry<string>((_h) => {});
  const x = { n: 1 };
  reg.register(x, "held");
}
`,
      "'FinalizationRegistry.register' tracks an Rc<T> target",
    );

    refuses(
      "finalization_non_rc_token",
      `function main() {
  const reg = new FinalizationRegistry<string>((_h) => {});
  const x = new Rc({ n: 1 });
  reg.register(x, "held", "not-an-rc");
}
`,
      "'FinalizationRegistry' unregister tokens must be an Rc<T>",
    );

    refuses(
      "finalization_unregister_non_rc",
      `function main() {
  const reg = new FinalizationRegistry<string>((_h) => {});
  reg.unregister("not-an-rc");
}
`,
      "'FinalizationRegistry' unregister tokens must be an Rc<T>",
    );

    refuses(
      "finalization_callback_borrows_target",
      `class Node {
  name: string;
  constructor(name: string) { this.name = name; }
}

function main() {
  const target = new Rc(new Node("a"));
  const reg = new FinalizationRegistry<string>((_h) => {
    console.log(target.name);
  });
  reg.register(target, "a");
}
`,
      "borrows 'target'",
    );

    refuses(
      "finalization_callback_moves_target",
      `class Node {
  name: string;
  constructor(name: string) { this.name = name; }
}

function main() {
  const target = new Rc(new Node("a"));
  const reg = new FinalizationRegistry<string>(move (_h) => {
    console.log(target.name);
  });
  reg.register(target, "a");
}
`,
      "moved",
    );

    refuses(
      "finalization_callback_two_params",
      `function main() {
  const reg = new FinalizationRegistry<string>((_h, _target) => {});
}
`,
      "passes 1 argument",
    );

    refuses(
      "finalization_callback_captures_rc_clone",
      `class Node {
  name: string;
  constructor(name: string) { this.name = name; }
}

function main() {
  const target = new Rc(new Node("a"));
  const copy = target.clone();
  const reg = new FinalizationRegistry<string>(move (_h) => {
    console.log(copy.name);
  });
  reg.register(target, "a");
}
`,
      "can't hold a 'Rc<Node>'",
    );
  },
  { timeout: 120_000 },
);
