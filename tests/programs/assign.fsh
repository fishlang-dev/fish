// case: assign_call_field
function origin() {
  return { x: 0 }
}

function main() {
  origin().x = 1
}
// error: can only assign to a variable or a field
// case: assign_operator
// '**=' assigns a power.
function main() {
  let x = 2
  x **= 3
  print(x)
}
// expect: 8
// case: assign_index_panics_drops_the_value
function main() {
  let xs: string[] = ["a"];
  const i: usize = 5;
  xs[i] = "a string too long to sit in a pointer " + `${i}`;
}
// panic: index out of bounds: the len is 1 but the index is 5
