// case: typeof_local_object
// expect: 2 t
function main() {
  const x = { a: 1, b: "s" };
  const y: typeof x = { a: 2, b: "t" };
  console.log(y.a, y.b);
}
// case: typeof_local_number
// expect: 12
function main() {
  let n = 5;
  let m: typeof n = 7;
  console.log(m + n);
}
// case: typeof_local_inner_block
// expect: x
function main() {
  const s = "x";
  if (true) {
    const t: typeof s = s;
    console.log(t);
  }
}
