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
