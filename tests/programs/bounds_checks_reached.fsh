// A counting loop keeps its index checks when something reaches its array without naming it as an
// expression: a shorthand property, or a nested function each call lends what it captures.

// case: bounds_shorthand_read
// panic: index out of bounds: the len is 0 but the index is 0
type Held = { xs: Mut<string[]> };
function clear(h: Mut<Held>) {
  h.xs.splice(0, 2);
}
function total(xs: Mut<string[]>): i64 {
  let sum = 0;
  for (let i = 0; i < xs.length; i++) {
    let h: Held = { xs };
    clear(h);
    sum += xs[i]!.length as i64;
  }
  return sum;
}
function main() {
  let xs = ["a".repeat(40), "b".repeat(40)];
  console.log(total(xs));
}

// case: bounds_shorthand_write_release
// mode: release
// panic: index out of bounds: the len is 0 but the index is 0
type Held = { xs: Mut<string[]> };
function clear(h: Mut<Held>) {
  h.xs.splice(0, 2);
}
function fill(xs: Mut<string[]>) {
  for (let i = 0; i < xs.length; i++) {
    let h: Held = { xs };
    clear(h);
    xs[i] = "c".repeat(40);
  }
}
function main() {
  let xs = ["a".repeat(40), "b".repeat(40)];
  fill(xs);
}

// case: bounds_shorthand_counter
// A copy of the counter can't move it, but any use the pass doesn't know keeps the check.
// mode: llvm
// ir: panicked at bounds_shorthand_counter.fsh:8:12:\0A\00
function total(xs: i64[]): i64 {
  let sum = 0;
  for (let i = 0; i < xs.length; i++) {
    const at = { i };
    sum += xs[i] + (at.i as i64);
  }
  return sum;
}
function main() {
  console.log(total([1, 2, 3]));
}

// case: bounds_nested_function
// panic: index out of bounds: the len is 0 but the index is 0
function main() {
  let xs = ["a".repeat(40), "b".repeat(40)];
  let sum = 0;
  function clear() {
    xs = [];
  }
  for (let i = 0; i < xs.length; i++) {
    clear();
    sum += xs[i]!.length as i64;
  }
  console.log(sum);
}

// case: bounds_nested_function_sibling
// The loop is in a nested function calling another, whose own body holds no closure.
// panic: index out of bounds: the len is 0 but the index is 0
function main() {
  let xs = ["a".repeat(40), "b".repeat(40)];
  function clear() {
    xs = [];
  }
  function total(): i64 {
    let sum = 0;
    for (let i = 0; i < xs.length; i++) {
      clear();
      sum += xs[i]!.length as i64;
    }
    return sum;
  }
  console.log(total());
}

// case: bounds_nested_function_calls_itself
// panic: index out of bounds: the len is 0 but the index is 0
function main() {
  let xs = ["a".repeat(40), "b".repeat(40)];
  function total(depth: i64): i64 {
    if (depth > 0) {
      xs = [];
      return 0;
    }
    let sum = 0;
    for (let i = 0; i < xs.length; i++) {
      sum += total(depth + 1);
      sum += xs[i]!.length as i64;
    }
    return sum;
  }
  console.log(total(0));
}

// case: bounds_nested_function_across_await
// panic: index out of bounds: the len is 0 but the index is 0
async function main() {
  let xs = ["a".repeat(40), "b".repeat(40)];
  let sum = 0;
  function clear() {
    xs = [];
  }
  for (let i = 0; i < xs.length; i++) {
    clear();
    await sleep(1);
    sum += xs[i]!.length as i64;
  }
  console.log(sum);
}

// case: bounds_closure_captures
// mode: llvm
// ir: panicked at bounds_closure_captures.fsh:7:12:\0A\00
function total(xs: i64[]): i64 {
  let sum = 0;
  const count = () => xs.length;
  for (let i = 0; i < xs.length; i++) {
    sum += xs[i];
  }
  return sum + (count() as i64);
}
function main() {
  console.log(total([1, 2, 3]));
}
