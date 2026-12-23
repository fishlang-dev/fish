// case: relent_recursion_direct
// A nested function calling itself may change what it checked before the call.
// error: property 'length' does not exist on type 'null | string'
// note: 10: 'b.s' may change from here on
type N = { s: string | null };
function main(): void {
  let b: N = { s: "kept".repeat(9) };
  function c(n: i64): void {
    if (b.s === null) return;
    if (n > 0) {
      c(n - 1);
      console.log(b.s.length);
    } else b.s = null;
  }
  c(1);
}

// case: relent_recursion_arrow
// So may an arrow calling itself through a copy of a mutable reference.
// error: property 'length' does not exist on type 'null | string'
class Box {
  s: string | null = "kept".repeat(9);
}
function f(m: Mut<Box>): void {
  const c = (n: i64): void => {
    if (m.s === null) return;
    if (n > 0) {
      c(n - 1);
      console.log(m.s.length);
    } else {
      const y = m;
      y.s = null;
    }
  };
  c(1);
}
function main(): void {
  let b = new Box();
  f(b);
}

// case: relent_recursion_discriminant
// A union checked by its tag may be another member after the call.
// error: property 't' does not exist on type
type E = { kind: "a"; t: string } | { kind: "b"; n: i64 };
type U = { e: E };
function main(): void {
  let u: U = { e: { kind: "a", t: "kept".repeat(9) } };
  function c(n: i64): void {
    if (u.e.kind === "a") {
      if (n > 0) {
        c(n - 1);
        console.log(u.e.t.length);
      } else u.e = { kind: "b", n: 7 };
    }
  }
  c(1);
}

// case: relent_recursion_loop
// A read earlier in a loop comes after the call the next time round.
// error: can't change 'b.s' here: earlier in this loop
type N = { s: string | null };
function main(): void {
  let b: N = { s: "kept".repeat(9) };
  function c(n: i64): void {
    if (b.s === null) return;
    for (let i = 0; i < 2; i++) {
      console.log(b.s.length);
      if (n > 0) c(n - 1);
    }
    if (n === 0) b.s = null;
  }
  c(1);
}

// case: relent_recursion_binding
// A variable lent whole in the function may hold another member after the call.
// error: property 'length' does not exist on type 'null | string'
// note: 12: 's' may change from here on
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  function c(n: i64): void {
    if (s === null) return;
    if (n > 0) {
      c(n - 1);
      console.log(s.length);
    } else clear(s);
  }
  c(1);
}

// case: relent_recursion_mutual
// Functions calling one another change what each checked.
// error: property 'length' does not exist on type 'null | string'
function main(): void {
  let s: string | null = "kept".repeat(9);
  function c(n: i64): void {
    if (s === null) return;
    if (n > 0) {
      d(n - 1);
      console.log(s.length);
    }
  }
  function d(n: i64): void {
    if (n > 0) c(n);
    else s = null;
  }
  c(1);
}

// case: relent_recursion_nested_whole
// A nested function giving a variable another member through its reference.
// error: property 'length' does not exist on type 'null | string'
function f(s: Mut<string | null>): void {
  function clear(): void {
    s = null;
  }
  if (s === null) return;
  clear();
  console.log(s.length);
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  f(s);
}

// case: relent_recursion_kept
// A call changing something else leaves what was checked, and one checked again reads on.
// expect: 4 3 3
// expect: 4 3 3
// expect: gone
// expect: kept 2
// expect: kept 2
type N = { s: string | null; n: i64 };
function counts(): void {
  let b: N = { s: "kept", n: 0 };
  let seen: string[] = [];
  function c(n: i64): void {
    if (b.s === null) return;
    b.n += 1;
    seen.push("x");
    if (n > 0) {
      c(n - 1);
      console.log(b.s.length, b.n, seen.length);
    }
  }
  c(2);
  b.s = null;
}
function rechecks(): void {
  let b: N = { s: "kept", n: 0 };
  function c(n: i64): void {
    if (b.s === null) return;
    if (n > 0) {
      c(n - 1);
      if (b.s !== null) console.log(b.s.length);
      else console.log("gone");
    } else b.s = null;
  }
  c(1);
}
function reads(): void {
  let s: string | null = "kept";
  function c(n: i64): void {
    if (s === null) return;
    if (n > 0) {
      d(n - 1);
      console.log(s, 2);
    }
  }
  function d(n: i64): void {
    if (n > 0) c(n);
    else console.log(s, 2);
  }
  c(1);
  s = null;
}
function main(): void {
  counts();
  rechecks();
  reads();
}

// case: relent_lost_to_copy
// The error says where a copy ended the check.
// error: property 'length' does not exist on type 'null | string'
// note: 9: 'p.tok' may change from here on; check it again after this, or read it into a const before
class P {
  tok: string | null = "kept";
}
function f(p: Mut<P>): void {
  if (p.tok === null) return;
  const q = p;
  console.log(p.tok.length);
  q.tok = null;
}
function main(): void {
  let p = new P();
  f(p);
}

// case: relent_lost_to_call
// And where a call or an assignment did.
// error: property 'length' does not exist on type 'null | string'
// note: 13: 'p.tok' may change from here on; check it again after this, or read it into a const before
class P {
  tok: string | null = "kept";
}
function clear(p: Mut<P>): void {
  p.tok = null;
}
function main(): void {
  let p = new P();
  if (p.tok === null) return;
  clear(p);
  console.log(p.tok.length);
}

// case: relent_lost_to_assignment
// error: property 'length' does not exist on type 'null | string'
// note: 12: 'p.tok' may change from here on
class P {
  tok: string | null = "kept";
}
function give(): string | null {
  return null;
}
function main(): void {
  let p = new P();
  if (p.tok === null) return;
  p.tok = give();
  console.log(p.tok.length);
}
