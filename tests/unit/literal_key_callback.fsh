// Literal keys inferred beside a callback: `on<K extends keyof M>(name: K, f: (v: M[K]) => void)`
// preserves the literal key when widening would violate the bound, in both generic functions and
// generic class methods, while unconstrained type parameters still widen normally.
import { check } from "../../src/check.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";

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

function accepts(name: string, src: string): void {
  const err = checkSource(src);
  if (err !== undefined)
    assert(false, `${name}: expected to check, got ${err.code}: ${err.message}`);
}

function rejects(name: string, src: string, code: string): void {
  const err = checkSource(src);
  assert(err !== undefined, `${name}: expected ${code}, but it checked`);
  assert(
    err!.code === code,
    `${name}: expected ${code}, got ${err!.code}: ${err!.message}`,
  );
}

test("top-level generic function infers literal key beside callback", () => {
  accepts(
    "top-level on with object, primitive, and array payloads",
    `type Events = {
      data: string;
      count: i64;
      saved: { id: i64; title: string };
      tags: string[];
    };
    function on<M, K extends keyof M>(_m: Ref<M>, _k: K, _f: (v: M[K]) => void): void {}
    function onOwned<M, K extends keyof M>(_m: M, _k: K, _f: (v: M[K]) => void): void {}
    function main() {
      const ev: Events = {
        data: "hello",
        count: 3,
        saved: { id: 1, title: "ok" },
        tags: ["a", "b"],
      };
      on(ev, "data", (s) => {
        const len: usize = s.length;
        console.log(len);
      });
      on(ev, "count", (n) => {
        const doubled: i64 = n * 2;
        console.log(doubled);
      });
      on(ev, "saved", (u) => {
        const id: i64 = u.id;
        const title: string = u.title;
        console.log(id, title);
      });
      on(ev, "tags", (xs) => {
        const n: usize = xs.length;
        console.log(n);
      });
      onOwned(ev, "data", (s) => {
        const len: usize = s.length;
        console.log(len);
      });
    }`,
  );
});

test("generic class method infers literal key beside callback", () => {
  accepts(
    "Bus<M>.on with multiple payload shapes",
    `type User = { id: i64; name: string };
    type Events = {
      data: string;
      count: i64;
      ready: boolean;
      saved: User;
      scores: i64[];
    };
    class Bus<M> {
      count: i64 = 0;
      on<K extends keyof M>(this: Mut<this>, _name: K, _f: (v: M[K]) => void): void {
        this.count += 1;
      }
    }
    function main() {
      let bus = new Bus<Events>();
      bus.on("data", (s) => {
        const len: usize = s.length;
        console.log(len);
      });
      bus.on("count", (n) => {
        const next: i64 = n + 1;
        console.log(next);
      });
      bus.on("ready", (ok) => {
        const flipped: boolean = !ok;
        console.log(flipped);
      });
      bus.on("saved", (u) => {
        const id: i64 = u.id;
        const name: string = u.name;
        console.log(id, name);
      });
      bus.on("scores", (xs) => {
        const total: usize = xs.length;
        console.log(total);
      });
    }`,
  );
});

test("callback with return type depending on M[K] infers both K and R", () => {
  accepts(
    "transform in top-level function and generic class method",
    `type User = { id: i64; name: string };
    type Events = {
      data: string;
      saved: User;
      scores: i64[];
    };
    function mapKey<M, K extends keyof M, R>(
      _m: Ref<M>,
      _k: K,
      _f: (v: M[K]) => R,
      fallback: R,
    ): R {
      return fallback;
    }
    class Bus<M> {
      transform<K extends keyof M, R>(
        _k: K,
        _f: (v: M[K]) => R,
        fallback: R,
      ): R {
        return fallback;
      }
    }
    function main() {
      const ev: Events = {
        data: "abc",
        saved: { id: 7, name: "ada" },
        scores: [1, 2, 3],
      };
      const a: usize = mapKey(ev, "data", (s) => s.length, 0 as usize);
      const b: i64 = mapKey(ev, "saved", (u) => u.id, 0);
      const bus = new Bus<Events>();
      const c: string = bus.transform("saved", (u) => u.name, "");
      const d: usize = bus.transform("scores", (xs) => xs.length, 0 as usize);
      console.log(a, b, c, d);
    }`,
  );
});

test("numeric and boolean literal keys constrained to literal bounds are preserved beside callbacks", () => {
  accepts(
    "numeric and boolean literal bounds",
    `function pickNum<K extends 0 | 1>(_k: K, _f: (v: K) => void): void {}
    function pickBool<K extends true>(_k: K, _f: (v: K) => void): void {}
    function main() {
      pickNum(0, (v) => {
        const x: 0 = v;
        console.log(x);
      });
      pickBool(true, (v) => {
        const y: true = v;
        console.log(y);
      });
    }`,
  );
});

test("unconstrained type parameter still widens string literal beside callback", () => {
  accepts(
    "unconstrained T widens to string",
    `function apply<T>(x: T, f: (v: T) => T): T {
      return f(x);
    }
    function main() {
      let out = apply("hi", (s) => {
        let copy: string = s;
        copy = "other";
        return copy;
      });
      out = "changed";
      console.log(out);
    }`,
  );
});

test("interface-constrained type parameter still widens string literal beside callback", () => {
  accepts(
    "interface bound widens string literal to string",
    `interface Any {}
    function apply<T extends Any>(x: T, f: (v: T) => T): T {
      return f(x);
    }
    function main() {
      let out = apply("hi", (s) => {
        let copy: string = s;
        copy = "other";
        return copy;
      });
      out = "changed";
      console.log(out);
    }`,
  );
});

test("invalid literal key and mismatched callback usage are rejected cleanly", () => {
  rejects(
    "invalid key in generic class method",
    `type Events = { data: string; count: i64 };
    class Bus<M> {
      count: i64 = 0;
      on<K extends keyof M>(this: Mut<this>, _name: K, _f: (v: M[K]) => void): void {
        this.count += 1;
      }
    }
    function main() {
      let bus = new Bus<Events>();
      bus.on("bogus", (s) => {
        console.log(s);
      });
    }`,
    "E0107",
  );
  rejects(
    "invalid key in top-level generic function",
    `type Events = { data: string; count: i64 };
    function on<M, K extends keyof M>(_m: M, _k: K, _f: (v: M[K]) => void): void {}
    function main() {
      const ev: Events = { data: "hi", count: 1 };
      on(ev, "bogus", (s) => {
        console.log(s);
      });
    }`,
    "E0107",
  );
  rejects(
    "wrong operation on contextually typed callback parameter",
    `type Events = { data: string; count: i64 };
    class Bus<M> {
      count: i64 = 0;
      on<K extends keyof M>(this: Mut<this>, _name: K, _f: (v: M[K]) => void): void {
        this.count += 1;
      }
    }
    function main() {
      let bus = new Bus<Events>();
      bus.on("count", (n) => {
        const len: usize = n.length;
        console.log(len);
      });
    }`,
    "E0502",
  );
  const narrowErr = checkSource(
    `function take<T>(_x: T, _f: (v: T) => void): void {}
    function main() {
      const n: i64 = 1;
      take(n, (_v: 1) => {});
    }`,
  );
  assert(
    narrowErr !== undefined,
    "non-literal i64 variable with (v: 1) => void callback should be rejected",
  );
});
