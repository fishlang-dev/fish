// case: relent_replaced_array_pattern
// A generic function assigning a captured variable through an array pattern may give it another member.
// error: property 'length' does not exist on type 'null | string'
function pair(): [string | null, i64] {
  return [null, 3];
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  let q: i64 = 0;
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      [s, q] = pair();
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
  console.log(q);
}

// case: relent_replaced_array_pattern_mutual
// So may one of two functions calling each other.
// error: property 'length' does not exist on type 'null | string'
function pair(): [string | null, i64] {
  return [null, 3];
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  let q: i64 = 0;
  function step(n: i64): void {
    if (n === 0) {
      [s, q] = pair();
      return;
    }
    if (s === null) return;
    again(n - 1);
    console.log(s.length);
  }
  function again(n: i64): void {
    step(n);
  }
  step(1);
  console.log(q);
}

// case: relent_replaced_object_pattern
// An object pattern's shorthand assigns the variable.
// error: property 'length' does not exist on type 'null | string'
function named(): { s: string | null } {
  return { s: null };
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      ({ s } = named());
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
}

// case: relent_replaced_object_pattern_mutual
// error: property 'length' does not exist on type 'null | string'
function named(): { s: string | null } {
  return { s: null };
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step(n: i64): void {
    if (n === 0) {
      ({ s } = named());
      return;
    }
    if (s === null) return;
    again(n - 1);
    console.log(s.length);
  }
  function again(n: i64): void {
    step(n);
  }
  step(1);
}

// case: relent_replaced_renamed_pattern
// So does a field given to it by name.
// error: property 'length' does not exist on type 'null | string'
function other(): { a: string | null } {
  return { a: null };
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      ({ a: s } = other());
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
}

// case: relent_replaced_nested_pattern
// And a pattern inside another.
// error: property 'length' does not exist on type 'null | string'
function deep(): { p: [string | null, i64] } {
  return { p: [null, 3] };
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  let q: i64 = 0;
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      ({
        p: [s, q],
      } = deep());
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
  console.log(q);
}

// case: relent_replaced_default_pattern
// And one with a default.
// error: property 'length' does not exist on type 'null | string'
function pair(): [string | null, i64] {
  return [null, 3];
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  let q: i64 = 0;
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      [s = "d", q] = pair();
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
  console.log(q);
}

// case: relent_replaced_loop_head
// A loop's head without a declaration assigns the variable.
// error: property 'length' does not exist on type 'null | string'
function none(): string | null {
  return null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      for (s of [none()]) {
      }
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
}

// case: relent_replaced_loop_head_mutual
// error: property 'length' does not exist on type 'null | string'
function none(): string | null {
  return null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step(n: i64): void {
    if (n === 0) {
      for (s of [none()]) {
      }
      return;
    }
    if (s === null) return;
    again(n - 1);
    console.log(s.length);
  }
  function again(n: i64): void {
    step(n);
  }
  step(1);
}

// case: relent_replaced_loop_head_pattern
// And so does a pattern there.
// error: property 'length' does not exist on type 'null | string'
function pair(): [string | null, i64] {
  return [null, 3];
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  let q: i64 = 0;
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      for ([s, q] of [pair()]) {
      }
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
  console.log(q);
}

// case: relent_replaced_for_head
// The parts of a `for` head can assign it too.
// error: property 'length' does not exist on type 'null | string'
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      for (let i = 0; i < 1; i++, s = null) {}
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
}

// case: relent_replaced_logical_assignment
// error: property 'length' does not exist on type 'null | string'
function none(): string | null {
  return null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      s = null;
      s ??= none();
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
}

// case: relent_replaced_in_closure
// A closure in the function assigns what the function captured.
// error: property 'length' does not exist on type 'null | string'
function pair(): [string | null, i64] {
  return [null, 3];
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  let q: i64 = 0;
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      const c = (): void => {
        [s, q] = pair();
      };
      c();
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
  console.log(q);
}

// case: relent_replaced_by_function_lifted_before
// error: property 'length' does not exist on type 'null | string'
function pair(): [string | null, i64] {
  return [null, 3];
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  let q: i64 = 0;
  function clear<T>(t: T): void {
    [s, q] = pair();
  }
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      clear(t);
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
  console.log(q);
}

// case: relent_replaced_by_copied_reference
// A copy of the captured variable refers to it.
// error: property 'length' does not exist on type 'null | string'
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      let u = s;
      u = null;
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    console.log(s.length);
  }
  step("x", 1);
}

// case: relent_replaced_through_own_console
// A `console` of the program's own may change what it is given.
// error: property 'length' does not exist on type 'null | string'
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): void {
    if (n === 0) {
      console.log(s);
      return;
    }
    if (s === null) return;
    step(t, n - 1);
    print(s.length);
  }
  step("x", 1);
}
namespace console {
  export function log(s: Mut<string | null>): void {
    s = null;
  }
}

// case: relent_replaced_through_parameter
// A parameter named as a function of the program that only reads is still its own.
// error: property 'length' does not exist on type 'null | string'
function empty(s: Ref<string | null>): boolean {
  return s === null;
}
function clear(s: Mut<string | null>): void {
  s = null;
}
function main(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, empty: (v: Mut<string | null>) => void, n: i64): void {
    if (n === 0) {
      empty(s);
      return;
    }
    if (s === null) return;
    step(t, empty, n - 1);
    console.log(s.length);
  }
  console.log(empty(s));
  step("x", clear, 1);
}

// case: relent_replaced_never
// A variable the functions can only read stays as it was checked.
// expect: 36 true
// expect: 36 true
// expect: 36
// expect: 36
// expect: 36
function empty(s: Ref<string | null>): boolean {
  return s === null;
}
function constant(): void {
  const s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): boolean {
    if (s === null) return false;
    const u = s;
    const more = n === 0 || step(t, n - 1);
    if (n > 0) console.log(s.length, more);
    return u !== "";
  }
  step("x", 1);
}
function borrowed(s: Ref<string | null>): void {
  function step(n: i64): boolean {
    if (s === null) return false;
    const more = n === 0 || again(n - 1);
    if (n > 0) console.log(s.length, more);
    return !empty(s);
  }
  function again(n: i64): boolean {
    return step(n);
  }
  step(1);
}
function lent(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): void {
    if (s === null || empty(s)) return;
    if (n > 0) {
      step(t, n - 1);
      console.log(s.length);
    }
  }
  step("x", 1);
  s = null;
}
function owned(s: string | null): void {
  function step<T>(t: T, n: i64): void {
    if (s === null || empty(s!)) return;
    if (n > 0) {
      step(t, n - 1);
      console.log(s.length);
    }
  }
  step("x", 1);
}
function shapes(): void {
  let s: string | null = "kept".repeat(9);
  function step<T>(t: T, n: i64): void {
    switch (s) {
      case null:
        return;
      default:
    }
    if (s === null || [...s].length === 0) return;
    if (n > 0) {
      step(t, n - 1);
      console.log(s.length);
    }
  }
  step("x", 1);
  s = null;
}
function main(): void {
  constant();
  borrowed("kept".repeat(9));
  lent();
  owned("kept".repeat(9));
  shapes();
}
