// case: stale_copy_async_arrow
// expect: 2
// warning: stale_copy_async_arrow.fsh:8:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// note: the closure takes its copy of 'n' here
// An async arrow takes its own copy of a number, so a change it doesn't see warns.
async function main(): Promise<void> {
  let n: i64 = 2;
  const a = async () => console.log(n);
  n = 5;
  await a();
}

// case: stale_copy_loop
// expect: 0
// expect: 0
// warning: stale_copy_loop.fsh:9:5: warning[W0022]: a closure that runs after this change reads the copy of 'n'
async function main(): Promise<void> {
  let n: i64 = 0;
  const a = async () => console.log(n);
  while (n < 2) {
    await a();
    n++;
  }
}

// case: stale_copy_string
// expect: x
// expect: y
// warning: stale_copy_string.fsh:8:3: warning[W0022]: a closure that runs after this change reads the copy of 's' it took when it was made; keep 's' in a 'shared' value both use, as 'shared({ s: new Lock(s) })'
// An 'Atomic' holds only an integer or a boolean, so a 'Lock' is what to use for a string.
async function main(): Promise<void> {
  let s = "x";
  const a = async () => console.log(s);
  s = "y";
  await a();
  const state = shared({ s: new Lock("x") });
  const seen = state.clone();
  const b = async () => {
    seen.s.update((held) => {
      console.log(held);
    });
  };
  state.s.update((held) => {
    held = "y";
  });
  await b();
}

// case: stale_copy_lent
// expect: 2
// warning: stale_copy_lent.fsh:9:7: warning[W0022]: a closure that runs after this change reads the copy of 'n'
function put(x: Mut<i64>): void {
  x = 5;
}
async function main(): Promise<void> {
  let n: i64 = 2;
  const a = async () => console.log(n);
  put(n);
  await a();
}

// case: stale_copy_changed_by_another
// expect: 2
// expect: 2
// warning: stale_copy_changed_by_another.fsh:10:5: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_changed_by_another.fsh:17:5: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// The change is in another closure, or a nested function, called after the copy was taken.
async function main(): Promise<void> {
  let n: i64 = 2;
  const a = async () => console.log(n);
  const g = () => {
    n = 5;
  };
  g();
  await a();
  let k: i64 = 2;
  const b = async () => console.log(k);
  function change(): void {
    k = 5;
  }
  change();
  await b();
}

// case: stale_copy_other_names
// expect: 2
// expect: 2
// warning: stale_copy_other_names.fsh:9:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_other_names.fsh:16:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
async function main(): Promise<void> {
  let n: i64 = 2;
  const a = async () => console.log(n);
  const b = a;
  n = 5;
  await b();
  let k: i64 = 2;
  const c = async () => console.log(k);
  const d = async () => {
    await c();
  };
  k = 5;
  await d();
}

// case: stale_copy_started
// expect: spawned 2
// expect: timer 2
// expect: awaited 2
// expect: exit 2
// warning: stale_copy_started.fsh:16:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_started.fsh:20:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// warning: stale_copy_started.fsh:28:3: warning[W0022]: a closure that runs after this change reads the copy of 'm'
// warning: stale_copy_started.fsh:32:3: warning[W0022]: a closure that runs after this change reads the copy of 'x'
async function main(): Promise<void> {
  let n: i64 = 2;
  const work = async () => {
    await sleep(1);
    console.log("spawned", n);
  };
  spawn(work());
  n = 5;
  await sleep(10);
  let k: i64 = 2;
  setTimeout(() => console.log("timer", k), 1);
  k = 5;
  await sleep(10);
  let m: i64 = 2;
  const slow = async () => {
    await sleep(1);
    console.log("awaited", m);
  };
  const p = slow();
  m = 5;
  await p;
  let x: i64 = 2;
  process.on("exit", () => console.log("exit", x));
  x = 5;
}

// case: stale_copy_made_inside
// expect: timer 1
// expect: nested 1
// expect: named 1
// warning: stale_copy_made_inside.fsh:13:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_made_inside.fsh:20:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// warning: stale_copy_made_inside.fsh:27:3: warning[W0022]: a closure that runs after this change reads the copy of 'm'
// A closure made by a callback, a nested function or a named arrow takes its copy there.
async function main(): Promise<void> {
  let n: i64 = 1;
  [1].forEach(() => {
    setTimeout(() => console.log("timer", n), 1);
  });
  n = 6;
  await sleep(10);
  let k: i64 = 1;
  function later(): void {
    setTimeout(() => console.log("nested", k), 1);
  }
  later();
  k = 6;
  await sleep(10);
  let m: i64 = 1;
  const soon = () => {
    setTimeout(() => console.log("named", m), 1);
  };
  soon();
  m = 6;
  await sleep(10);
}

// case: stale_copy_kept
// expect: array 1
// expect: null 1
// expect: lent 1
// expect: inner 1
// expect: mapped 1
// warning: stale_copy_kept.fsh:29:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_kept.fsh:34:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// warning: stale_copy_kept.fsh:39:3: warning[W0022]: a closure that runs after this change reads the copy of 'm'
// warning: stale_copy_kept.fsh:44:3: warning[W0022]: a closure that runs after this change reads the copy of 'q'
// warning: stale_copy_kept.fsh:48:3: warning[W0022]: a closure that runs after this change reads the copy of 'r'
// A closure kept in a list, a field, what a call is lent or what a call gives back.
type Job = () => Promise<void>;
class Jobs {
  all: Job[] = [];
  add(this: Mut<this>, job: Job): void {
    this.all.push(job);
  }
}
class Queue {
  jobs: Jobs = new Jobs();
}
function add(jobs: Mut<Job[]>, job: Job): void {
  jobs.push(job);
}
async function main(): Promise<void> {
  let n: i64 = 1;
  let jobs: Job[] = [];
  jobs.push(async () => console.log("array", n));
  n = 6;
  for (const job of jobs) await job();
  let k: i64 = 1;
  let o: { done: Job | null } = { done: null };
  o.done = async () => console.log("null", k);
  k = 6;
  if (o.done !== null) await o.done();
  let m: i64 = 1;
  let more: Job[] = [];
  add(more, async () => console.log("lent", m));
  m = 6;
  for (const job of more) await job();
  let q: i64 = 1;
  let queue = new Queue();
  queue.jobs.add(async () => console.log("inner", q));
  q = 6;
  for (const job of queue.jobs.all) await job();
  let r: i64 = 1;
  const made = [1].map(() => async () => console.log("mapped", r));
  r = 6;
  for (const job of made) await job();
}

// case: stale_copy_done
// expect: 2
// expect: 5
// expect: settled 1
// expect: 2
// expect: 0
// expect: 1
// expect: 0
// expect: 1
// expect: 4
// expect: 6
// expect: aborted 1
// expect: then 1
// expect: last 2
// warning: stale_copy_done.fsh:67:3: warning[W0022]: a closure that runs after this change reads the copy of 'z'
// A change is fine once nothing runs the closure any more, and only the last one here isn't.
function use(o: { cb: () => i64 }): i64 {
  return o.cb();
}
async function main(): Promise<void> {
  let n: i64 = 2;
  const a = async () => console.log(n);
  await a();
  n = 5;
  console.log(n);
  let w: i64 = 1;
  await new Promise<void>((resolve) => {
    setTimeout(() => {
      console.log("settled", w);
      resolve();
    }, 1);
  });
  w = 2;
  console.log(w);
  for (let i: i64 = 0; i < 2; i++) {
    const b = async () => console.log(i);
    await b();
  }
  let k: i64 = 0;
  while (k < 2) {
    const b = async () => console.log(k);
    await b();
    k++;
  }
  let m: i64 = 2;
  while (m < 4) {
    console.log(use({ cb: () => m * 2 }));
    m++;
  }
  let tries: i64 = 0;
  while (tries < 2) {
    const timer = setTimeout(() => console.log("timed out", tries), 5000);
    clearTimeout(timer);
    tries++;
  }
  let q: i64 = 1;
  const stop = new AbortController();
  stop.signal.addEventListener("abort", () => console.log("aborted", q));
  stop.abort();
  q = 2;
  let r: i64 = 1;
  if (q > 1) {
    const b = async () => console.log("then", r);
    await b();
  } else r = 3;
  let z: i64 = 2;
  const last = async () => console.log("last", z);
  z = 5;
  await last();
}

// case: stale_copy_read_first
// expect: first 2
// expect: second 2
// expect: late 2
// warning: stale_copy_read_first.fsh:22:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// An async closure called before the change has read what it reads before its first 'await'.
async function main(): Promise<void> {
  let n: i64 = 2;
  const first = async () => {
    console.log("first", n);
    await sleep(1);
  };
  const p = first();
  n = 5;
  await p;
  let k: i64 = 2;
  const second = async () => {
    console.log("second", k);
    await sleep(1);
    console.log("late", k);
  };
  const q = second();
  k = 5;
  await q;
}

// case: stale_copy_quiet
// expect: 2 5
// expect: 2
// expect: 5
// expect: 2
// warning: stale_copy_quiet.fsh:21:3: warning[W0022]: a closure that runs after this change reads the copy of 'm'
// 'move' says the closure keeps the value it had, and a comment turns one warning off.
async function main(): Promise<void> {
  let n: i64 = 2;
  const a = move async () => n;
  setTimeout(move () => console.log(n), 1);
  n = 5;
  console.log(await a(), n);
  await sleep(10);
  let k: i64 = 5;
  const b = async () => console.log(k);
  // fish-ignore-next-line stale-copy
  k = 6;
  await b();
  let m: i64 = 2;
  const c = async () => console.log(m);
  m = 5;
  await c();
}

// case: stale_copy_shared
// expect: 5
// expect: 7
// What the warning says to do, which reaches the closure.
async function main(): Promise<void> {
  const n: i64 = 2;
  const state = shared({ n: new Atomic(n) });
  const seen = state.clone();
  const a = async () => console.log(seen.n.load());
  state.n.store(5);
  await a();
  const held = state.clone();
  setTimeout(() => console.log(held.n.load()), 1);
  state.n.store(7);
  await sleep(10);
}

// case: stale_copy_settles
// expect: 1
// expect: 2
// expect: 1
// expect: 2
// expect: 3
// expect: 4
// expect: 3
// expect: 1
// warning: stale_copy_settles.fsh:54:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// A timer that only settles its promise shows nothing by itself, wherever that is awaited, so the
// one warning is for the arrow at the end.
async function quick(n: i64): Promise<i64> {
  await sleep(1);
  return n;
}
async function main(): Promise<void> {
  let tries: i64 = 1;
  while (tries < 3) {
    const got = await Promise.race([
      quick(tries),
      new Promise<i64>((resolve) => {
        setTimeout(() => resolve(100 + tries), 30);
      }),
    ]);
    console.log(got);
    tries++;
  }
  let n: i64 = 1;
  const p = new Promise<i64>((resolve) => {
    setTimeout(() => resolve(n), 1);
  });
  console.log(await p);
  n = 2;
  const wait = () =>
    new Promise<i64>((resolve) => {
      setTimeout(() => resolve(n), 1);
    });
  console.log(await wait());
  n = 3;
  console.log(n);
  const both = await Promise.any([
    quick(n + 1),
    new Promise<i64>((resolve) => {
      setTimeout(() => resolve(n), 30);
    }),
  ]);
  console.log(both);
  const t = { id: setTimeout(() => console.log(n), 1000) };
  clearTimeout(t.id);
  n = 3;
  console.log(n);
  let k: i64 = 1;
  const late = async () => console.log(k);
  k = 2;
  await late();
}

// case: stale_copy_settled_late
// expect: 1
// expect: 1
// expect: 1
// expect: late 1
// warning: stale_copy_settled_late.fsh:14:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_settled_late.fsh:22:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// warning: stale_copy_settled_late.fsh:34:3: warning[W0022]: a closure that runs after this change reads the copy of 'm'
// The promise is awaited after the change, or the timer left behind by a race shows the copy.
async function main(): Promise<void> {
  let n: i64 = 1;
  const p = new Promise<i64>((resolve) => {
    setTimeout(() => resolve(n), 1);
  });
  n = 5;
  console.log(await p);
  let k: i64 = 1;
  const wait = () =>
    new Promise<i64>((resolve) => {
      setTimeout(() => resolve(k), 1);
    });
  const q = wait();
  k = 5;
  console.log(await q);
  let m: i64 = 1;
  const first = await Promise.race([
    new Promise<i64>((resolve) => resolve(1)),
    new Promise<i64>((resolve) => {
      setTimeout(() => {
        console.log("late", m);
        resolve(m);
      }, 20);
    }),
  ]);
  m = 5;
  console.log(first);
  await sleep(50);
}

// case: stale_copy_settles_then_makes
// expect: 1
// expect: 1
// expect: made 1
// warning: stale_copy_settles_then_makes.fsh:31:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// A constructor of the program's own may show the copy, and an Error's doesn't.
class Made {
  constructor(n: i64) {
    console.log("made", n);
  }
}
async function main(): Promise<void> throws Error {
  let ms: i64 = 20;
  const one = await Promise.race([
    new Promise<i64>((resolve) => resolve(1)),
    new Promise<i64>((_, reject) => {
      setTimeout(() => reject(new Error("no answer in " + ms)), 20);
    }),
  ]);
  ms = 30;
  console.log(one);
  let n: i64 = 1;
  const two = await Promise.race([
    new Promise<i64>((resolve) => resolve(1)),
    new Promise<i64>((resolve) => {
      setTimeout(() => {
        resolve(2);
        const _made = new Made(n);
      }, ms);
    }),
  ]);
  n = 2;
  console.log(two);
  await sleep(60);
}

// case: timer_move_owned
// expect: 1 [ 1, 2 ]
// expect: x 1
// expect: 1
// expect: 1 tick
// expect: 0 tick
// A timer's 'move' callback keeps what it takes, an array, an object or a Map too, for every run.
async function main(): Promise<void> {
  let n: i64 = 1;
  const xs: i64[] = [1, 2];
  setTimeout(move () => console.log(n, xs), 0);
  n = 2;
  await sleep(10);
  const o = { name: "x", list: [n] };
  setTimeout(move () => console.log(o.name, o.list.length), 0);
  await sleep(10);
  const m = new Map<string, i64>([["a", 1]]);
  setTimeout(move () => console.log(m.get("a")), 0);
  await sleep(10);
  const words: string[] = ["tick"];
  const runs = shared({ left: new Atomic(2) });
  const seen = runs.clone();
  const t = setInterval(move () => {
    if (seen.left.load() === 0) return;
    seen.left.sub(1);
    console.log(seen.left.load(), words[0]!);
  }, 5);
  while (runs.left.load() > 0) await sleep(5);
  clearInterval(t);
}

// case: timer_move_changed
// error: a timer's function owns what it captures, so changing 'k' would change only its own copy
async function main(): Promise<void> {
  let k: i64 = 0;
  const t = setInterval(move () => {
    k += 1;
    console.log(k);
  }, 5);
  await sleep(20);
  clearInterval(t);
}

// case: stale_copy_task_timer
// expect: 1
// expect: 1
// expect: 1
// expect: 1 2
// expect: late 1
// expect: 1
// expect: lost 1
// warning: stale_copy_task_timer.fsh:21:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_task_timer.fsh:34:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// warning: stale_copy_task_timer.fsh:57:3: warning[W0022]: a closure that runs after this change reads the copy of 'm'
// warning: stale_copy_task_timer.fsh:71:3: warning[W0022]: a closure that runs after this change reads the copy of 'q'
// A timer set in a task still running at the change, or that the task left behind. One whose task
// has finished doesn't warn, nor one the task cleared.
async function main(): Promise<void> {
  let n: i64 = 1;
  const f = async () =>
    await new Promise<i64>((resolve) => {
      setTimeout(() => resolve(n), 5);
    });
  const t = f();
  n = 2;
  console.log(await t);
  let k: i64 = 1;
  const g = async () => {
    const id = setTimeout(() => console.log("slow"), 1000);
    const p = new Promise<i64>((resolve) => {
      setTimeout(() => resolve(k), 5);
    });
    const got = await p;
    clearTimeout(id);
    return got;
  };
  const u = g();
  k = 2;
  console.log(await u);
  let done: i64 = 1;
  const h = async () => {
    const id = setTimeout(() => console.log("slow", done), 1000);
    try {
      return await new Promise<i64>((resolve) => {
        setTimeout(() => resolve(done), 5);
      });
    } finally {
      clearTimeout(id);
    }
  };
  const before = await h();
  console.log(before);
  done = 2;
  console.log(before, done);
  let m: i64 = 1;
  const left = async () => {
    setTimeout(() => console.log("late", m), 20);
    await sleep(1);
  };
  await left();
  m = 2;
  await sleep(50);
  let q: i64 = 1;
  const raced = async () =>
    await Promise.race([
      new Promise<i64>((resolve) => resolve(1)),
      new Promise<i64>((resolve) => {
        setTimeout(() => {
          console.log("lost", q);
          resolve(q);
        }, 20);
      }),
    ]);
  console.log(await raced());
  q = 2;
  await sleep(50);
}

// case: stale_copy_task_forever
// expect: group 1
// expect: 2
// expect: 1
// warning: stale_copy_task_forever.fsh:27:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// What follows a call of an async closure that never finishes is still looked at, and a task group
// has finished what it started.
async function main(): Promise<void> {
  let n: i64 = 1;
  const poll = async () => {
    while (true) {
      await sleep(5);
      if (n > 5) continue;
    }
  };
  spawn(poll());
  let r: i64 = 1;
  await taskGroup(async (group) => {
    group.spawn(async () => {
      await sleep(1);
      console.log("group", r);
    });
  });
  r = 2;
  console.log(r);
  let k: i64 = 1;
  const a = async () => console.log(k);
  k = 2;
  await a();
}

// case: stale_copy_settles_divided
// expect: 1
// expect: 2
// warning: stale_copy_settles_divided.fsh:13:3: warning[W0022]: a closure that runs after this change reads the copy of 'd'
// Dividing by the copy may panic, which shows however the promise settles.
async function main(): Promise<void> {
  let d: i64 = 1;
  const got = await Promise.race([
    new Promise<i64>((resolve) => resolve(1)),
    new Promise<i64>((resolve) => {
      setTimeout(() => resolve(10 / d), 10);
    }),
  ]);
  d = 2;
  console.log(got);
  await sleep(30);
  console.log(d);
}

// case: timer_named_changed
// error: timer_named_changed.fsh:8:25: error[E0210]: a timer's function owns what it captures, so changing 'k' would change only its own copy
// A 'move' closure given by name starts over on each run too.
async function main(): Promise<void> {
  let k: i64 = 0;
  const go = move () => {
    k += 1;
  };
  const t = setInterval(go, 3);
  await sleep(20);
  clearInterval(t);
}

// case: timer_named_changed_inside
// error: timer_named_changed_inside.fsh:9:32: error[E0210]: a timer's function owns what it captures, so changing 'xs' would change only its own copy
// So does one another closure holds, wherever the timer's function calls it.
async function main(): Promise<void> {
  let xs: string[] = ["a"];
  const go = move () => {
    xs.push("b");
    return xs.length;
  };
  setTimeout(() => console.log(go()), 3);
  await sleep(20);
}

// case: timer_named_kept
// expect: 1
// expect: 2
// expect: 0
// expect: 1 1
// expect: 2 1
// Called directly it keeps its changes, and one that changes nothing of its own may be a timer's.
async function main(): Promise<void> {
  let k: i64 = 0;
  const go = move () => {
    k += 1;
    console.log(k);
  };
  go();
  go();
  console.log(k);
  const xs: i64[] = [1];
  const runs = shared({ count: new Atomic(0) });
  const seen = runs.clone();
  const tick = move () => {
    if (seen.count.load() === 2) return;
    seen.count.add(1);
    console.log(seen.count.load(), xs.length);
  };
  const t = setInterval(tick, 3);
  while (runs.count.load() < 2) await sleep(3);
  clearInterval(t);
}

// case: stale_copy_finally
// expect: 0
// expect: failed
// expect: 2
// expect: inner
// expect: 7
// expect: inner
// expect: failed
// expect: 7
// expect: handled
// expect: failed
// expect: last 1
// warning: stale_copy_finally.fsh:105:3: warning[W0022]: a closure that runs after this change reads the copy of 'last'
// A timer cleared in a `finally` is gone however the `try` is left: by its end, a throw, a return, a
// `break` or a `continue`, in a task or in place, and through another `finally` around it. Only the
// change at the end is reported.
async function get(n: i64): Promise<i64> throws Error {
  await sleep(1);
  if (n === 1) throw new Error("down");
  return n;
}
async function main(): Promise<void> {
  let n: i64 = 0;
  const load = async () => {
    const id = setTimeout(() => console.log("slow", n), 1000);
    try {
      return await get(n);
    } finally {
      clearTimeout(id);
    }
  };
  try {
    console.log(await load());
  } catch {
    console.log("failed");
  }
  n = 5;
  let k: i64 = 1;
  try {
    const id = setTimeout(() => console.log("slow", k), 1000);
    try {
      console.log(await get(k));
    } finally {
      console.log("failed");
      clearTimeout(id);
    }
  } catch {}
  k = 5;
  let tries: i64 = 1;
  while (true) {
    const at = tries;
    const id = setTimeout(() => console.log("slow", tries), 1000);
    try {
      console.log(await get(at + 1));
      break;
    } catch {
      continue;
    } finally {
      clearTimeout(id);
    }
  }
  tries = 5;
  let m: i64 = 7;
  const nested = async (of: i64) => {
    const id = setTimeout(() => console.log("slow", m), 1000);
    try {
      try {
        return await get(of);
      } finally {
        console.log("inner");
      }
    } finally {
      clearTimeout(id);
    }
  };
  for (const of of [7, 1]) {
    try {
      console.log(await nested(of));
    } catch {
      console.log("failed");
    }
  }
  m = 5;
  let r: i64 = 7;
  const again = async (of: i64) => {
    const id = setTimeout(() => console.log("slow", r), 1000);
    try {
      return await get(of);
    } catch {
      console.log("handled");
      return await get(of);
    } finally {
      clearTimeout(id);
    }
  };
  for (const of of [7, 1]) {
    try {
      console.log(await again(of));
    } catch {
      console.log("failed");
    }
  }
  r = 5;
  let last: i64 = 1;
  setTimeout(() => console.log("last", last), 1);
  last = 2;
  await sleep(10);
}

// case: stale_copy_finally_left
// expect: failed
// expect: trying
// expect: failed
// expect: failed
// expect: some 1
// expect: thrown 1
// expect: plain 1
// warning: stale_copy_finally_left.fsh:36:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_finally_left.fsh:52:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// warning: stale_copy_finally_left.fsh:65:3: warning[W0022]: a closure that runs after this change reads the copy of 'm'
// A timer the `finally` leaves on one of its ways out may still run: one cleared only sometimes, one
// a throw in the `finally` itself passes over, and one set before a call that throws.
async function get(n: i64): Promise<i64> throws Error {
  await sleep(1);
  if (n === 1) throw new Error("down");
  return n;
}
function flush(n: i64): void throws Error {
  if (n === 1) throw new Error("full");
}
async function main(): Promise<void> {
  let n: i64 = 1;
  const some = async (keep: boolean) => {
    const id = setTimeout(() => console.log("some", n), 20);
    try {
      return await get(n);
    } finally {
      if (!keep) clearTimeout(id);
    }
  };
  try {
    console.log(await some(true));
  } catch {
    console.log("failed");
  }
  n = 2;
  let k: i64 = 1;
  const thrown = async () => {
    const id = setTimeout(() => console.log("thrown", k), 20);
    try {
      console.log("trying");
    } finally {
      flush(k);
      clearTimeout(id);
    }
  };
  try {
    await thrown();
  } catch {
    console.log("failed");
  }
  k = 2;
  let m: i64 = 1;
  const plain = async () => {
    const id = setTimeout(() => console.log("plain", m), 20);
    const got = await get(m);
    clearTimeout(id);
    return got;
  };
  try {
    console.log(await plain());
  } catch {
    console.log("failed");
  }
  m = 2;
  await sleep(60);
}

// case: stale_copy_thrown_deep
// expect: read 1
// expect: changed 1
// warning: stale_copy_thrown_deep.fsh:21:3: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_thrown_deep.fsh:29:3: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// What throws inside an index or a getter's chain still reaches the `catch`, and what follows it.
class Row {
  a: i64 = 1;
}
function at(n: i64): i64 throws Error {
  if (n > 0) throw new Error("down");
  return n;
}
async function main(): Promise<void> {
  const rows = [new Row()];
  let n: i64 = 1;
  try {
    console.log(rows[at(1) as usize]!.a);
  } catch {
    setTimeout(() => console.log("read", n), 5);
  }
  n = 2;
  let xs: i64[] = [1];
  let k: i64 = 1;
  try {
    xs[at(1) as usize]++;
  } catch {
    setTimeout(() => console.log("changed", k), 15);
  }
  k = 2;
  await sleep(40);
}

// case: stale_copy_thrown_loop
// expect: 1
// expect: late 1
// expect: pass 1
// expect: pass 1
// warning: stale_copy_thrown_loop.fsh:24:5: warning[W0022]: a closure that runs after this change reads the copy of 'n'
// warning: stale_copy_thrown_loop.fsh:31:5: warning[W0022]: a closure that runs after this change reads the copy of 'k'
// What a loop throws between its passes reaches the `catch` with the timers set so far.
function* once(): Generator<i64> throws Error {
  yield 1;
  throw new Error("down");
}
function next(k: i64): i64 throws Error {
  if (k > 0) throw new Error("done");
  return k + 1;
}
async function main(): Promise<void> {
  let n: i64 = 1;
  try {
    for (const x of once()) {
      setTimeout(() => console.log("late", n), 5);
      console.log(x);
    }
  } catch {
    n = 2;
  }
  let k: i64 = 1;
  try {
    for (let j: i64 = 0; ; j = next(j))
      setTimeout(() => console.log("pass", k), 15);
  } catch {
    k = 2;
  }
  await sleep(40);
}

// case: closure_copy_panics_part_way
// expect: stuck part -1
// expect: one 194 all dropped
// expect: many 582 all dropped
// expect: pair 388 all dropped
// expect: mapped 388 all dropped
// expect: boxed 776 all dropped
// expect: stuck part 0
// expect: one panicked all dropped
// expect: many panicked all dropped
// expect: pair panicked all dropped
// expect: mapped panicked all dropped
// expect: boxed panicked all dropped
// expect: stuck part 1
// expect: one panicked all dropped
// expect: many panicked all dropped
// expect: pair panicked all dropped
// expect: mapped panicked all dropped
// expect: boxed panicked all dropped
// expect: stuck part 2
// expect: one panicked all dropped
// expect: many panicked all dropped
// expect: pair panicked all dropped
// expect: mapped panicked all dropped
// expect: boxed panicked all dropped
// expect: stuck part 3
// expect: one panicked all dropped
// expect: many panicked all dropped
// expect: pair panicked all dropped
// expect: mapped panicked all dropped
// expect: boxed panicked all dropped
// expect: stuck part 4
// expect: one panicked all dropped
// expect: many panicked all dropped
// expect: pair panicked all dropped
// expect: mapped panicked all dropped
// expect: boxed panicked all dropped
// Calling an async closure copies what it holds, and a Dyn holding an Atomic panics when it is copied.
// What was copied before it is dropped once, in the part it was copied to, and the closure still drops
// all it holds. A part dropped twice or never is seen in whether the token outlives them all.
interface Bump {
  bump(this: Mut<this>): i64;
}
class Fine {
  n: i64 = 0;
  bump(this: Mut<this>): i64 {
    this.n++;
    return this.n;
  }
}
class Stuck {
  n: Atomic<i64> = new Atomic(0);
  bump(this: Mut<this>): i64 {
    return this.n.add(1);
  }
}
type Pad = {
  w0: i64;
  w1: i64;
  w2: i64;
  w3: i64;
  w4: i64;
  w5: i64;
  w6: i64;
  w7: i64;
  w8: i64;
  w9: i64;
  w10: i64;
  w11: i64;
  w12: i64;
  w13: i64;
  w14: i64;
  w15: i64;
  w16: i64;
  w17: i64;
  w18: i64;
  w19: i64;
  w20: i64;
  w21: i64;
  w22: i64;
  w23: i64;
  w24: i64;
  w25: i64;
  w26: i64;
  w27: i64;
  w28: i64;
  w29: i64;
  w30: i64;
  w31: i64;
  w32: i64;
  w33: i64;
  w34: i64;
  w35: i64;
  w36: i64;
  w37: i64;
  w38: i64;
  w39: i64;
  w40: i64;
  w41: i64;
  w42: i64;
  w43: i64;
  w44: i64;
  w45: i64;
  w46: i64;
  w47: i64;
  w48: i64;
  w49: i64;
  w50: i64;
  w51: i64;
  w52: i64;
  w53: i64;
  w54: i64;
  w55: i64;
  w56: i64;
  w57: i64;
  w58: i64;
  w59: i64;
  w60: i64;
  w61: i64;
  w62: i64;
  w63: i64;
  w64: i64;
  w65: i64;
  w66: i64;
  w67: i64;
  w68: i64;
  w69: i64;
  w70: i64;
  w71: i64;
  w72: i64;
  w73: i64;
  w74: i64;
  w75: i64;
  w76: i64;
  w77: i64;
  w78: i64;
  w79: i64;
  w80: i64;
  w81: i64;
  w82: i64;
  w83: i64;
  w84: i64;
  w85: i64;
  w86: i64;
  w87: i64;
  w88: i64;
  w89: i64;
  w90: i64;
  w91: i64;
  w92: i64;
  w93: i64;
  w94: i64;
  w95: i64;
  w96: i64;
  w97: i64;
  w98: i64;
  w99: i64;
  w100: i64;
  w101: i64;
  w102: i64;
  w103: i64;
  w104: i64;
  w105: i64;
  w106: i64;
  w107: i64;
  w108: i64;
  w109: i64;
  w110: i64;
  w111: i64;
  w112: i64;
  w113: i64;
  w114: i64;
  w115: i64;
  w116: i64;
  w117: i64;
  w118: i64;
  w119: i64;
  w120: i64;
  w121: i64;
  w122: i64;
  w123: i64;
  w124: i64;
  w125: i64;
  w126: i64;
  w127: i64;
  w128: i64;
  w129: i64;
  w130: i64;
  w131: i64;
  w132: i64;
  w133: i64;
  w134: i64;
  w135: i64;
  w136: i64;
  w137: i64;
  w138: i64;
  w139: i64;
};
function pad(n: i64): Pad {
  return {
    w0: n,
    w1: n,
    w2: n,
    w3: n,
    w4: n,
    w5: n,
    w6: n,
    w7: n,
    w8: n,
    w9: n,
    w10: n,
    w11: n,
    w12: n,
    w13: n,
    w14: n,
    w15: n,
    w16: n,
    w17: n,
    w18: n,
    w19: n,
    w20: n,
    w21: n,
    w22: n,
    w23: n,
    w24: n,
    w25: n,
    w26: n,
    w27: n,
    w28: n,
    w29: n,
    w30: n,
    w31: n,
    w32: n,
    w33: n,
    w34: n,
    w35: n,
    w36: n,
    w37: n,
    w38: n,
    w39: n,
    w40: n,
    w41: n,
    w42: n,
    w43: n,
    w44: n,
    w45: n,
    w46: n,
    w47: n,
    w48: n,
    w49: n,
    w50: n,
    w51: n,
    w52: n,
    w53: n,
    w54: n,
    w55: n,
    w56: n,
    w57: n,
    w58: n,
    w59: n,
    w60: n,
    w61: n,
    w62: n,
    w63: n,
    w64: n,
    w65: n,
    w66: n,
    w67: n,
    w68: n,
    w69: n,
    w70: n,
    w71: n,
    w72: n,
    w73: n,
    w74: n,
    w75: n,
    w76: n,
    w77: n,
    w78: n,
    w79: n,
    w80: n,
    w81: n,
    w82: n,
    w83: n,
    w84: n,
    w85: n,
    w86: n,
    w87: n,
    w88: n,
    w89: n,
    w90: n,
    w91: n,
    w92: n,
    w93: n,
    w94: n,
    w95: n,
    w96: n,
    w97: n,
    w98: n,
    w99: n,
    w100: n,
    w101: n,
    w102: n,
    w103: n,
    w104: n,
    w105: n,
    w106: n,
    w107: n,
    w108: n,
    w109: n,
    w110: n,
    w111: n,
    w112: n,
    w113: n,
    w114: n,
    w115: n,
    w116: n,
    w117: n,
    w118: n,
    w119: n,
    w120: n,
    w121: n,
    w122: n,
    w123: n,
    w124: n,
    w125: n,
    w126: n,
    w127: n,
    w128: n,
    w129: n,
    w130: n,
    w131: n,
    w132: n,
    w133: n,
    w134: n,
    w135: n,
    w136: n,
    w137: n,
    w138: n,
    w139: n,
  };
}
class Token {
  name: string = "token";
  left: shared<{ dropped: Atomic<boolean> }>;
  constructor(left: shared<{ dropped: Atomic<boolean> }>) {
    this.left = left;
  }
  [Symbol.dispose](): void {
    this.left.dropped.store(true);
  }
}
type Bag = {
  a: shared<Token>;
  b: string[];
  d: Dyn<Bump>;
  p: Pad;
  z: shared<Token>;
};
type Whole = {
  a: shared<Token>;
  b: Dyn<Bump>;
  c: Bag;
  d: Map<string, shared<Token>>;
  e: () => usize;
  f: Dyn<Bump>;
  g: Bag | null;
  h: Dyn<Bump>;
  i: shared<Token>;
};
function dyn(at: i64, bad: i64): Dyn<Bump> {
  if (at === bad) return new Stuck();
  return new Fine();
}
function bag(t: Ref<shared<Token>>, at: i64, bad: i64): Bag {
  return {
    a: t.clone(),
    b: ["one".repeat(9), "two".repeat(9)],
    d: dyn(at, bad),
    p: pad(at),
    z: t.clone(),
  };
}
function whole(t: Ref<shared<Token>>, bad: i64): Whole {
  const kept = t.clone();
  return {
    a: t.clone(),
    b: dyn(0, bad),
    c: bag(t, 1, bad),
    d: new Map([["k", t.clone()]]),
    e: () => kept.name.length,
    f: dyn(2, bad),
    g: bag(t, 3, bad),
    h: dyn(4, bad),
    i: t.clone(),
  };
}
function sum(w: Ref<Whole>): usize {
  const g =
    w.g === null
      ? 0
      : w.g.a.name.length +
        w.g.b[1]!.length +
        w.g.z.name.length +
        (w.g.p.w139 as usize);
  return (
    w.a.name.length +
    w.c.a.name.length +
    w.c.b[0]!.length +
    w.c.z.name.length +
    w.d.get("k")!.name.length +
    w.e() +
    g +
    w.i.name.length
  );
}
type Later = () => Promise<usize>;
function one(w: Whole): Later {
  return async () => {
    await sleep(0);
    return sum(w);
  };
}
function many(ws: Whole[]): Later {
  return async () => {
    await sleep(0);
    return sum(ws[0]!) + sum(ws[1]!) + sum(ws[2]!);
  };
}
function pair(ws: FixedArray<Whole, 2>): Later {
  return async () => {
    await sleep(0);
    return sum(ws[0]!) + sum(ws[1]!);
  };
}
function mapped(ws: Map<string, Whole>): Later {
  return async () => {
    await sleep(0);
    return sum(ws.get("x")!) + sum(ws.get("y")!);
  };
}
function boxed(before: Later, inner: Later, after: Later, w: Whole): Later {
  return async () => {
    const all = [await before(), await inner(), await after()];
    return all[0]! + all[1]! + all[2]! + sum(w);
  };
}
async function called(f: Later): Promise<usize> {
  const first = await f();
  return first + (await f());
}
function release(_token: shared<Token>): void {}
async function run(
  name: string,
  make: (t: Ref<shared<Token>>) => Later,
): Promise<void> {
  const left = shared({ dropped: new Atomic(false) });
  const token = shared(new Token(left.clone()));
  const h = spawn(called(make(token)));
  let out = "panicked";
  try {
    out = `${await h.join()}`;
  } catch (e) {}
  const early = left.dropped.load();
  release(token);
  console.log(
    name,
    out,
    early
      ? "dropped early"
      : left.dropped.load()
        ? "all dropped"
        : "still held",
  );
}
async function main(): Promise<void> {
  for (let bad = -1; bad < 5; bad++) {
    console.log("stuck part", bad);
    await run("one", (t) => one(whole(t, bad)));
    await run("many", (t) => many([whole(t, -1), whole(t, bad), whole(t, -1)]));
    await run("pair", (t) => pair([whole(t, -1), whole(t, bad)]));
    await run("mapped", (t) =>
      mapped(
        new Map([
          ["x", whole(t, -1)],
          ["y", whole(t, bad)],
          ["z", whole(t, -1)],
        ]),
      ),
    );
    await run("boxed", (t) =>
      boxed(
        one(whole(t, -1)),
        one(whole(t, bad)),
        one(whole(t, -1)),
        whole(t, -1),
      ),
    );
  }
}
