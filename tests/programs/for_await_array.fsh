// case: for_await_array_literal
// expect: ran x
// expect: xa
// expect: ran y
// expect: ya
async function slow(s: string): Promise<string> {
  await sleep(1);
  console.log("ran", s);
  return s + "a";
}

async function main() {
  for await (const x of [slow("x"), slow("y")]) console.log(x);
}
// case: for_await_array_named
// expect: 2
// expect: 6
// expect: 30
// expect: total 38
async function triple(n: i64): Promise<i64> {
  await yieldNow();
  return n * 3;
}

async function two(): Promise<i64> {
  return 2;
}

async function main() {
  let ps: Promise<i64>[] = [];
  ps.push(two());
  ps.push(triple(2));
  ps.push(triple(10));
  let total = 0;
  for await (const n of ps) {
    console.log(n);
    total += n;
  }
  console.log("total", total);
}
// case: for_await_array_break_continue
// expect: 1
// expect: 3
// expect: done
async function id(n: i64): Promise<i64> {
  return n;
}

async function main() {
  outer: for await (let n of [id(1), id(2), id(3), id(4)]) {
    if (n === 2) continue outer;
    console.log(n);
    if (n === 3) break;
    n = 0;
  }
  console.log("done");
}
// case: for_await_array_moved
// error: can't be used here because 'ps' was moved
async function id(n: i64): Promise<i64> {
  return n;
}

async function main() {
  const ps: Promise<i64>[] = [id(1)];
  for await (const n of ps) console.log(n);
  console.log(ps.length);
}
// case: for_await_array_outside_async
// error: 'for await'
async function id(n: i64): Promise<i64> {
  return n;
}

function main() {
  for await (const n of [id(1)]) console.log(n);
}
