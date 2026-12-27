// case: relent_closure_called_again
// A closure can be called again after it gave a variable another member, so a check made before it
// doesn't hold inside it.
// error: property 'length' does not exist on type 'null | string'
// note: 13: this closure may give 's' another member here
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  if (s !== null) {
    const c = (): void => {
      console.log(s.length);
      clear(s);
    };
    c();
    c();
  }
}

// case: relent_closure_passed_on
// Nor when another function calls it.
// error: property 'length' does not exist on type 'null | string'
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  if (s === null) return;
  [1, 2].forEach((x) => {
    console.log(s.length, x);
    clear(s);
  });
}

// case: relent_closure_loop
// Nor in a loop of its own, called once.
// error: property 'length' does not exist on type 'null | string'
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  if (s === null) return;
  const c = (): void => {
    for (let i = 0; i < 2; i++) {
      console.log(s.length);
      clear(s);
    }
  };
  c();
}

// case: relent_closure_inner
// The change may be made by a closure inside it, and the read by another.
// error: property 'length' does not exist on type 'null | string'
// note: 16: this closure may give 's' another member here
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  if (s === null) return;
  const c = (): void => {
    const reads = (): void => {
      console.log(s.length);
    };
    reads();
    const clears = (): void => {
      clear(s);
    };
    clears();
  };
  c();
  c();
}

// case: relent_closure_move
// A 'move' closure keeps the copy it changed.
// error: property 'length' does not exist on type 'null | string'
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  if (s === null) return;
  const c = move (): void => {
    console.log(s.length);
    clear(s);
  };
  c();
  c();
}

// case: relent_closure_discriminant
// error: property 't' does not exist on type
type E = { kind: "a"; t: string } | { kind: "b"; n: i64 };
function turn(e: Mut<E>): void {
  e = { kind: "b", n: 7 };
}
function made(): E {
  return { kind: "a", t: "kept" };
}
function main(): void {
  let e = made();
  if (e.kind === "a") {
    const c = (): void => {
      console.log(e.t);
      turn(e);
    };
    c();
    c();
  }
}

// case: relent_closure_generic
// error: is not assignable to type 'Ref<T>'
function f<T>(s: T | null): void {
  if (s === null) return;
  const set = (x: Mut<T | null>): void => {
    x = null;
  };
  const c = (): void => {
    const r: Ref<T> = s;
    console.log(r);
    set(s);
  };
  c();
  c();
}
function main(): void {
  f("kept".repeat(9));
}

// case: relent_closure_checks_again
// Checked inside the closure, or read in a way that takes any member, it is read as it then is.
// expect: 4
// expect: none
// expect: a kept
// expect: b 7
// expect: 4
// expect: 0
// expect: text
// expect: none
// expect: kept
// expect: null
// expect: 4
type E = { kind: "a"; t: string } | { kind: "b"; n: i64 };
function clear(s: Mut<string | null>): void {
  s = null;
}
function turn(e: Mut<E>): void {
  e = { kind: "b", n: 7 };
}
function text(): string | null {
  return "kept";
}
function made(): E {
  return { kind: "a", t: "kept" };
}
function main(): void {
  let s = text();
  if (s === null) return;
  const checks = (): void => {
    if (s === null) {
      console.log("none");
      return;
    }
    console.log(s.length);
    clear(s);
  };
  checks();
  checks();
  let e = made();
  if (e.kind === "a") {
    const switches = (): void => {
      switch (e.kind) {
        case "a":
          console.log("a", e.t);
          turn(e);
          break;
        case "b":
          console.log("b", e.n);
          break;
      }
    };
    switches();
    switches();
  }
  let o = text();
  if (o === null) return;
  const chains = (): void => {
    console.log(o?.length ?? 0);
    clear(o);
  };
  chains();
  chains();
  let m = text();
  if (m === null) return;
  const matches = (): void => {
    const now = match (m) {
      case null => "none",
      case string => "text",
    };
    console.log(now);
    clear(m);
  };
  matches();
  matches();
  let p = text();
  if (p === null) return;
  const prints = (): void => {
    console.log(p);
    clear(p);
  };
  prints();
  prints();
  let u = text();
  if (u === null) return;
  const unwraps = (): void => {
    console.log(u!.length);
    clear(u);
  };
  unwraps();
}

// case: relent_closure_unwraps
// A '!' is checked at each call, though the check outside made it look redundant.
// expect: 36
// panic: called `Option::unwrap()` on a `None` value
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  if (s === null) return;
  const c = (): void => {
    console.log(s!.length);
    clear(s);
  };
  c();
  c();
}

// case: relent_closure_keeps
// A closure that only reads it, or lends it as the member it holds, needs no check of its own.
// expect: 4
// expect: 5
// expect: 5
// expect: 6
// expect: 7
function add(s: Mut<string>): void {
  s += "x";
}
function text(): string | null {
  return "kept";
}
function main(): void {
  const k = text();
  if (k === null) return;
  const reads = (): void => {
    console.log(k.length);
  };
  reads();
  let s = text();
  if (s === null) return;
  const adds = (): void => {
    add(s);
    console.log(s.length);
  };
  adds();
  const inner = (): void => {
    console.log(s.length);
    const d = (): void => {
      add(s);
    };
    d();
  };
  inner();
  inner();
  const more = (): void => {
    console.log(s.length);
  };
  more();
}

// case: relent_closure_helper
// A generic function given what the closure read as narrowed, and a callback, is compiled for the
// types the closure ends up with alone.
// expect: kept
// expect: null
function clear(s: Mut<string | null>): void {
  s = null;
}
function word(): string | null {
  return "kept";
}
function apply<T>(x: T, f: (x: T) => void): void {
  f(x);
}
function main(): void {
  let s = word();
  if (s === null) return;
  const c = (): void => {
    apply(s, (x) => {
      console.log(x);
    });
    clear(s);
  };
  c();
  c();
}

// case: relent_closure_typeof
// So is a `typeof` answered, printed or switched on.
// expect: string
// expect: text 4
// expect: undefined
// expect: other
function clear(s: Mut<string | null>): void {
  s = null;
}
function word(): string | null {
  return "kept";
}
function main(): void {
  let s = word();
  if (s === null) return;
  const c = (): void => {
    console.log(typeof s);
    switch (typeof s) {
      case "string":
        console.log("text", s.length);
        break;
      default:
        console.log("other");
    }
    clear(s);
  };
  c();
  c();
}

// case: relent_closure_key
// So is a computed key, which names no one field once the closure gave it another member.
// error: a computed key has to be known while compiling
type Light = "on" | "off";
function turn(e: Mut<Light>): void {
  e = "off";
}
function first(): Light {
  return "on";
}
function main(): void {
  let e = first();
  let t = { on: 1, off: 2 };
  if (e !== "on") return;
  const c = (): void => {
    t[e] = 9;
    console.log(e, t[e]);
    turn(e);
  };
  c();
  c();
  console.log(t);
}

// case: relent_closure_first_type
// So is the type a `let` takes from its first assignment.
// expect: kept
// expect: null
function clear(s: Mut<string | null>): void {
  s = null;
}
function word(): string | null {
  return "kept";
}
function main(): void {
  let s = word();
  if (s === null) return;
  const c = (): void => {
    let t;
    t = s;
    console.log(t);
    clear(s);
  };
  c();
  c();
}

// case: relent_closure_assigns
// Nor can it assign through a `!` the check outside it made redundant.
// error: can't assign through '!' to what may be null here; check that it isn't null first
type Named = { s: string };
function clear(e: Mut<Named | null>): void {
  e = null;
}
function named(): Named | null {
  return { s: "a" };
}
function main(): void {
  let e = named();
  if (e === null) return;
  const c = (): void => {
    e!.s = "b";
    clear(e);
  };
  c();
}

// case: relent_closure_recursive
// The same holds of a nested function calling itself, checked again for what it changes.
// expect: string kept
// expect: undefined null
// expect: undefined null
function clear(s: Mut<string | null>): void {
  s = null;
}
function word(): string | null {
  return "kept";
}
function main(): void {
  let s = word();
  if (s === null) return;
  function again(n: i64): void {
    let t;
    t = s;
    console.log(typeof s, t);
    clear(s);
    if (n > 0) again(n - 1);
  }
  again(2);
}

// case: relent_closure_lowered
// What is lowered in such a body once is lowered again as it was: defaults, destructured
// parameters, and nested functions, generic ones and arrows among them.
// expect: kept 1 3 [ 'kept' ] 7
// expect: null 1 3 [ null ] 7
function clear(s: Mut<string | null>): void {
  s = null;
}
function word(): string | null {
  return "kept";
}
function main(): void {
  let s = word();
  if (s === null) return;
  function boxed<T>(x: T): T[] {
    return [x];
  }
  function again(n: i64): i64 {
    return n > 6 ? n : again(n + 1);
  }
  const c = (
    n: i64 = 1,
    { a, b = 3 }: { a: i64; b?: i64 } = { a: 1 },
  ): void => {
    const [x] = [n * a];
    console.log(s, x, b, boxed(s), again(0));
    clear(s);
  };
  c();
  c();
}

// case: relent_closure_instances
// Each instance of a generic function or class holding such a closure has the same.
// expect: string kept 1
// expect: undefined null 1
// expect: string kept x
// expect: undefined null x
// expect: string kept 2
// expect: undefined null 2
// expect: string kept y
// expect: undefined null y
function clear(s: Mut<string | null>): void {
  s = null;
}
function word(): string | null {
  return "kept";
}
function shown<T>(x: Ref<T>): void {
  let s = word();
  if (s === null) return;
  const c = (): void => {
    let t;
    t = s;
    console.log(typeof s, t, x);
    clear(s);
  };
  c();
  c();
}
class Box<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
  show(): void {
    let s = word();
    if (s === null) return;
    const c = (): void => {
      let t;
      t = s;
      console.log(typeof s, t, this.value);
      clear(s);
    };
    c();
    c();
  }
}
function main(): void {
  shown(1);
  shown("x");
  new Box(2).show();
  new Box("y").show();
}

// case: relent_beside_http_listener
// A server's listener is stored as a boxed future, made for the closure the last check of the
// body around it made.
import http from "node:http";
function word(): string | null {
  return "z";
}
function clear(s: Mut<string | null>): void {
  s = null;
}
async function main(): Promise<void> throws IoError {
  const server = http.createServer((req, res) => {
    res.end(req.method);
  });
  const stop = new AbortController();
  stop.abort();
  let s = word();
  if (s !== null) {
    const once = (): void => {
      console.log(s);
      clear(s);
    };
    once();
    once();
  }
  await server.listen(
    { port: 0, host: "127.0.0.1", signal: stop.signal },
    (address) => {
      console.log("up", address.family);
    },
  );
  // expect: z
  // expect: null
  // expect: up IPv4
  // expect: closed
  console.log("closed");
}

// case: relent_beside_router_state
type App = shared<{ hits: Atomic<i64> }>;
function word(): string | null {
  return "z";
}
function clear(s: Mut<string | null>): void {
  s = null;
}
async function main(): Promise<void> {
  const initial: App = shared({ hits: new Atomic(0) });
  let app = new Router().state(initial);
  app.use(async (req, state, next) => {
    state.hits.add(1);
    const r = await next(req);
    return r;
  });
  app.get("/hits", async (_req, state) => {
    return new Response(`${state.hits.load()}`);
  });
  let s = word();
  if (s !== null) {
    const once = (): void => {
      console.log(s);
      clear(s);
    };
    once();
    once();
  }
  const res = await app.handle(new Request("http://h/hits"));
  // expect: z
  // expect: null
  // expect: 1
  console.log(await res.text());
}

// case: relent_destructuring_default
function word(): string | null {
  return "z";
}
function clear(s: Mut<string | null>): void {
  s = null;
}
function second<T>(xs: [T, T], a0: T, b0: T): T {
  let s = word();
  if (s !== null) {
    const once = (): void => {
      console.log(s);
      clear(s);
    };
    once();
  }
  let a = a0;
  let b = b0;
  [a, b = a] = xs;
  return b;
}
function main(): void {
  // expect: z
  // expect: 7
  console.log(second<i64 | null>([7, null], 0, 0));
  // expect: z
  // expect: 2
  console.log(second<i64>([1, 2], 0, 0));
}

// case: relent_nested_generic
function word(): string | null {
  return "z";
}
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let s = word();
  if (s === null) return;
  const c = (): void => {
    const t = s;
    function g<T>(x: T): void {
      console.log(typeof t, t, x);
    }
    g(1);
    g("a");
    clear(s);
  };
  // expect: string z 1
  // expect: string z a
  c();
  // expect: undefined null 1
  // expect: undefined null a
  c();
}

// case: relent_nested_generic_per_instance
function word(): string | null {
  return "z";
}
function clear(s: Mut<string | null>): void {
  s = null;
}
function run<K>(k: K): void {
  let s = word();
  if (s === null) return;
  const c = (): void => {
    const t = s;
    function g<T>(x: T): void {
      console.log(t, x);
    }
    g(1);
    clear(s);
    console.log(k);
  };
  c();
  c();
}
function main(): void {
  // expect: z 1
  // expect: 5
  // expect: null 1
  // expect: 5
  run(5);
  // expect: z 1
  // expect: k
  // expect: null 1
  // expect: k
  run("k");
}

// case: relent_after_a_first_type
// The first check gives `t` its type; only the second finds the closure relies on a check of it.
function word(): string | null {
  return "z";
}
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let t;
  t = word();
  if (t === null) return;
  const c = (): void => {
    const v = t ?? "none";
    for (const q of [v]) console.log(q, `${v}`);
    clear(t);
  };
  // expect: z z
  c();
  // expect: none none
  c();
}

// case: relent_nested_each_level
// Every closure decides again what the one around it checked, at each level.
function word(s: string): string | null {
  return s;
}
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let a = word("a");
  if (a === null) return;
  const c = (): void => {
    console.log(a ?? "no a");
    let b = word("b");
    if (b === null) return;
    const first = (): void => {
      console.log(b ?? "no b");
      clear(b);
    };
    first();
    first();
    const second = (): void => {
      console.log(a ?? "no a", b ?? "no b");
      clear(a);
    };
    second();
    second();
  };
  // expect: a
  // expect: b
  // expect: no b
  // expect: a no b
  // expect: no a no b
  c();
  // expect: no a
  // expect: b
  // expect: no b
  // expect: no a no b
  // expect: no a no b
  c();
}

// case: relent_statement_after_a_first_type
// The first check reads `t` as never having a value, so it takes nothing after to run.
function word(): string | null {
  return "z";
}
function main(): void {
  let t;
  t = word();
  if (t === null) return;
  const c = (): void => {
    console.log(t ?? "none");
  };
  // expect: z
  c();
}

// case: relent_branch_after_a_first_type
function word(): string | null {
  return "z";
}
function pick(): i64 {
  let t;
  t = word();
  if (t !== null) return 1;
  return 4;
}
function main(): void {
  // expect: 1
  console.log(pick());
}

// case: relent_beside_a_capture_that_keeps
// The check that fails in the closure inside says nothing of the capture lent as the member it holds.
function word(): string | null {
  return "z";
}
function clear(s: Mut<string | null>): void {
  s = null;
}
function add(s: Mut<string>): void {
  s += "x";
}
function main(): void {
  let s = word();
  if (s === null) return;
  const c = (): void => {
    add(s);
    console.log(s.length);
    let t = word();
    if (t === null) return;
    const inside = (): void => {
      console.log(t ?? "none");
      clear(t);
    };
    inside();
    inside();
  };
  // expect: 2
  // expect: z
  // expect: none
  c();
  // expect: 3
  // expect: z
  // expect: none
  c();
}
