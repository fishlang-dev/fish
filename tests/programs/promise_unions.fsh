// case: promise_union_instanceof
// expect: 1
// expect: 2
async function slow(): Promise<i64> {
  await yieldNow();
  return 2;
}

async function get(v: i64 | Promise<i64>): Promise<i64> {
  if (v instanceof Promise) {
    const n = await v;
    return n;
  }
  return v;
}

async function main() {
  const a = await get(1);
  console.log(a);
  const b = await get(slow());
  console.log(b);
}
// case: promise_union_typeof
// expect: now
// expect: later
async function word(): Promise<string> {
  await sleep(1);
  return "later";
}

async function show(x: string | Promise<string>) {
  if (typeof x === "string") {
    console.log(x);
  } else {
    const s = await x;
    console.log(s);
  }
}

async function main() {
  await show("now");
  await show(word());
}
// case: promise_union_lazy
// expect: made
// expect: ran
// expect: 7
async function seven(): Promise<i64> {
  console.log("ran");
  return 7;
}

async function main() {
  const x: i64 | Promise<i64> = seven();
  console.log("made");
  if (x instanceof Promise) {
    const n = await x;
    console.log(n);
  }
}
// case: promise_union_returned
// expect: 1 3
async function three(): Promise<i64> {
  await yieldNow();
  return 3;
}

function either(fast: boolean): i64 | Promise<i64> {
  if (fast) return 1;
  return three();
}

async function settle(v: i64 | Promise<i64>): Promise<i64> {
  if (typeof v === "number") return v;
  const n = await v;
  return n;
}

async function main() {
  const a = await settle(either(true));
  const b = await settle(either(false));
  console.log(a, b);
}
// case: promise_union_dropped
async function slow(): Promise<i64> {
  return 2;
}

function either(fast: boolean): i64 | Promise<i64> {
  if (fast) return 1;
  return slow();
}

async function main() {
  either(false);
}
// error: this Promise does nothing until it's awaited
// case: promise_union_instanceof_never
function main() {
  const n: i64 = 1;
  if (n instanceof Promise) console.log("never");
}
// error: 'instanceof' tests an object, and a 'i64' is never a Promise
