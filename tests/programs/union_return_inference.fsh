// case: union_return_object_or_null
// expect: 1
// expect: none
function pick(b: boolean) {
  if (b) return { a: 1 };
  return null;
}
function main() {
  const x = pick(true);
  console.log(x !== null ? `${x.a}` : "none");
  const y = pick(false);
  console.log(y !== null ? `${y.a}` : "none");
}

// case: union_return_string_or_i64
// expect: s:hello
// expect: n:42
function value(b: boolean, s: string) {
  if (b) return s;
  return 42;
}
function main() {
  const a = value(true, "hello");
  console.log(typeof a === "string" ? `s:${a}` : `n:${a}`);
  const b = value(false, "hello");
  console.log(typeof b === "string" ? `s:${b}` : `n:${b}`);
}

// case: union_return_tagged_objects
// expect: ok:7
// expect: err:bad
type Ok = { kind: "ok"; value: i64 };
type Err = { kind: "err"; message: string };
function parse(ok: boolean) {
  if (ok) {
    const res: Ok = { kind: "ok", value: 7 };
    return res;
  }
  const err: Err = { kind: "err", message: "bad" };
  return err;
}
function main() {
  const r1 = parse(true);
  console.log(r1.kind === "ok" ? `ok:${r1.value}` : `err:${r1.message}`);
  const r2 = parse(false);
  console.log(r2.kind === "ok" ? `ok:${r2.value}` : `err:${r2.message}`);
}

// case: union_return_arrow_and_method
// expect: 9 none
// expect: box:3 none
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
  maybe(b: boolean) {
    if (b) return { a: this.v };
    return null;
  }
}
function main() {
  const f = (b: boolean) => {
    if (b) return { a: 9 };
    return null;
  };
  const x = f(true);
  const y = f(false);
  console.log(
    x !== null ? `${x.a}` : "none",
    y !== null ? `${y.a}` : "none",
  );
  const box = new Box(3);
  const m1 = box.maybe(true);
  const m2 = box.maybe(false);
  console.log(
    m1 !== null ? `box:${m1.a}` : "none",
    m2 !== null ? `box:${m2.a}` : "none",
  );
}

// case: union_return_async
// expect: 5 none
// expect: s:async n:11
async function fetchItem(b: boolean) {
  if (b) return { a: 5 };
  return null;
}
async function fetchValue(b: boolean, s: string) {
  if (b) return s;
  return 11;
}
async function main() {
  const a = await fetchItem(true);
  const b = await fetchItem(false);
  console.log(
    a !== null ? `${a.a}` : "none",
    b !== null ? `${b.a}` : "none",
  );
  const c = await fetchValue(true, "async");
  const d = await fetchValue(false, "async");
  console.log(
    typeof c === "string" ? `s:${c}` : `n:${c}`,
    typeof d === "string" ? `s:${d}` : `n:${d}`,
  );
}

// case: annotated_return_still_rejects_mismatch
// error: type 'null' is not assignable to return type '{ a: i64 }'
function pick(b: boolean): { a: i64 } {
  if (b) return { a: 1 };
  return null;
}
function main() {
  console.log(pick(true).a);
}

// case: missing_return_path_still_refused
// error: not all code paths return a value
function partial(b: boolean) {
  if (b) return { a: 1 };
}
function main() {
  console.log(partial(true).a);
}

// case: void_mixed_with_value_still_refused
// error: type 'i64' is not assignable to return type 'void'
function mixed(b: boolean) {
  if (b) return;
  return 1;
}
function main() {
  mixed(true);
}
