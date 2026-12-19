// A parameter typed like Rust's `&T` is an intersection of one type, an owned `T`, and warns.
// case: rust_borrow_param
// expect: 2
// warning: rust_borrow_param.fsh:3:18: warning[W0011]: '&string[]' is an intersection of one type, so this parameter takes 'string[]' owned; to borrow it, write 'Ref<string[]>', or 'Mut<string[]>' for Rust's '&mut'
function len(xs: &string[]): usize {
  return xs.length;
}
function main() {
  const names = ["a", "b"];
  console.log(len(names));
}
// case: rust_borrow_ref_quiet
// expect: 2
// expect: 2
function len(xs: Ref<string[]>): usize {
  return xs.length;
}
function main() {
  let names = ["a", "b"];
  console.log(len(names));
  console.log(len(names));
}
