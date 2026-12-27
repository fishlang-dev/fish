// case: recursive_union_destructured_out_of_an_array
// expect: 0 null text 0
// expect: 1 1
// expect: 1 null text 1
// expect: 2 2
// An element holding its own union beside null, taken out by an array pattern, leaves no block.
type Wrapped = { kind: "wrapped"; value: Value };
type Value = i64 | string | null | Wrapped;

function made(k: i64): Value[] {
  return [{ kind: "wrapped", value: k }, null, `text ${k}`];
}

function shown(v: Ref<Value>): string {
  if (v === null) return "null";
  if (typeof v === "object") return shown(v.value);
  return `${v}`;
}

function opened(v: Value): Value {
  if (v !== null && typeof v === "object") return v.value;
  return v;
}

function main() {
  for (let k = 0; k < 2; k++) {
    const [a, b, c] = made(k);
    console.log(shown(a), shown(b), shown(c));
    let xs = made(k + 1);
    const [old] = xs.splice(0, 1, null);
    const [[inner]] = [made(k + 1)];
    console.log(shown(opened(old)), shown(inner));
  }
}
