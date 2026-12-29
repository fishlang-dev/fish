export function one(): i64 {
  let x: i64 = 1;
  unsafe {
    x = 2;
  }
  return x;
}
