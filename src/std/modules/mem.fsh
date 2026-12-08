// Rust's std::mem: moving a value out of a place lent mutably, leaving another in it. The checker
// gives a `take` its type's empty value as `empty`, and codegen gives each call its meaning at the
// call, so these bodies never run.
export function take<T>(place: Mut<T>, empty: T): T {
  while (true) {}
}
export function replace<T>(place: Mut<T>, value: T): T {
  while (true) {}
}
export function swap<T>(a: Mut<T>, b: Mut<T>): void {
  while (true) {}
}
