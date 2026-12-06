// case: nullish_assign
// '??=' assigns only when the Option is empty, and runs its right side only then.
function loud(n: i64): i64 {
  print("ran", n)
  return n
}
function main() {
  let a: i64 | null = null
  a ??= loud(1)
  a ??= loud(2)
  print(a)
  let s: string | undefined = undefined
  s ??= "first"
  s ??= "second"
  print(s)
}
// expect: ran 1
// expect: 1
// expect: first
// case: nullish_assign_fields
// '??=' fills an empty field of an object, of an instance and of 'this', and an empty element.
class Point {
  constructor(public x: i64, public y: i64) {}
}
class Cache {
  hit: Point | null = null
  name: string | null = "kept"
  fill(this: Mut<this>): i64 {
    this.hit ??= new Point(1, 2)
    this.hit ??= new Point(3, 4)
    this.name ??= "replaced"
    return this.hit!.x + this.hit!.y
  }
}
function main() {
  let c = new Cache()
  print(c.fill(), c.name)
  let o: { n: i64 | null } = { n: null }
  o.n ??= 5
  o.n ??= 6
  print(o.n)
  let list: (i64 | null)[] = [null, 2]
  const i: usize = 0
  list[i] ??= 7
  list[1] ??= 8
  print(list[0], list[1])
}
// expect: 3 kept
// expect: 5
// expect: 7 2
// case: nullish_assign_value
// A '??=' assignment used as a value is refused for now.
function main() {
  let a: i64 | null = null
  const b = (a ??= 1)
  print(b)
}
// error: a '??=' assignment gives no value to use yet, so write it as a statement of its own
// case: nullish_assign_call
// A place found through a call would run the call twice, so it is refused.
class Box {
  v: i64 | null = null
}
function box(b: Mut<Box>): Mut<Box> {
  return b
}
function main() {
  let b = new Box()
  box(b).v ??= 1
  print(b.v)
}
// error: '??=' can only assign to a variable, or a field or element reached through variables, for now
