// case: tostring_template
class Point {
  constructor(public x: i64, public y: i64) {}
  toString(): string { return `(${this.x}, ${this.y})`; }
}

function main() {
  const p = new Point(1, 2);
  console.log(`at ${p}, then ${new Point(3, 4)} and ${p.x}`);
}
// expect: at (1, 2), then (3, 4) and 1
// case: tostring_string_call
class Money {
  constructor(public cents: i64) {}
  toString(): string { return `${this.cents} cents`; }
}

function main() {
  const m = new Money(1250);
  const s = String(m);
  console.log(s, s.length);
}
// expect: 1250 cents 10
// case: tostring_plus
class Tag {
  constructor(public name: string) {}
  toString(): string { return "#" + this.name; }
}

function main() {
  const t = new Tag("fish");
  console.log("tag " + t, t + "!");
}
// expect: tag #fish #fish!
// case: tostring_inherited
class Base {
  toString(): string { return "base"; }
}
class Derived extends Base {}

function main() {
  console.log(`${new Derived()}`);
}
// expect: base
// case: tostring_through_ref
class Name {
  constructor(public text: string) {}
  toString(): string { return this.text.toUpperCase(); }
}

function shout(n: Ref<Name>): string { return `${n}!`; }

function main() {
  const n = new Name("hi");
  console.log(shout(n), String(n));
}
// expect: HI! HI
// case: tostring_console_log_inspects
class Point {
  constructor(public x: i64, public y: i64) {}
  toString(): string { return "point"; }
}

function main() {
  console.log(new Point(1, 2));
}
// expect: Point { x: 1, y: 2 }
// case: tostring_missing
class Plain {
  constructor(public x: i64) {}
}

function main() {
  console.log(`${new Plain(1)}`);
}
// error: a template works with strings, numbers and booleans, not 'Plain'; give 'Plain' a 'toString(): string' method to write it
