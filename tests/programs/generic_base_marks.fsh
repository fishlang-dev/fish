// case: generic_base_bang_per_subclass
// expect: 1
// expect: 4
// expect: none here
// Whether a `!` can fail is each subclass's own: `T` may be empty in one and not in another.
abstract class Base<T> {
  abstract get(): T;
  show() { const x = this.get()!; return x; }
}
class Maybe extends Base<i64 | undefined> { get(): i64 | undefined { return 1; } }
class Always extends Base<i64> { get(): i64 { return 4; } }
class Text extends Base<string> { get(): string { return "none here"; } }
function main() {
  console.log(new Maybe().show());
  console.log(new Always().show());
  console.log(new Text().show());
}
// case: generic_base_bang_fails_in_its_subclass
// expect: 4
// panic: called `Option::unwrap()` on a `None` value
// The subclass that can't be empty is checked first, and the other's `!` still fails.
abstract class Base<T> {
  abstract get(): T;
  show() { const x = this.get()!; return x; }
}
class Always extends Base<i64> { get(): i64 { return 4; } }
class Never extends Base<i64 | undefined> { get(): i64 | undefined { return undefined; } }
function main() {
  console.log(new Always().show());
  console.log(new Never().show());
}
