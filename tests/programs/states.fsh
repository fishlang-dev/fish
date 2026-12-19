// case: states_door
// expect: front is open
// expect: front is closed
// expect: front is locked
// expect: front is closed
// expect: front is locked
// Each method returning a state takes its object over; one that doesn't still borrows it.
@states
type Door = Open | Closed | Locked;

class Open {
  name: string;
  constructor(name: string) { this.name = name; }
  close(): Closed { return new Closed(this.name); }
  describe(): string { return `${this.name} is open`; }
}

class Closed {
  name: string;
  constructor(name: string) { this.name = name; }
  open(): Open { return new Open(this.name); }
  lock(code: i64): Locked { return new Locked(this.name, code); }
}

class Locked {
  name: string;
  code: i64;
  constructor(name: string, code: i64) { this.name = name; this.code = code; }
  unlock(code: i64): Locked | Closed {
    if (code === this.code) return new Closed(this.name);
    return new Locked(this.name, this.code);
  }
}

function show(d: Ref<Door>): string {
  return match (d) {
    case o: Open => o.describe(),
    case c: Closed => `${c.name} is closed`,
    case l: Locked => `${l.name} is locked`,
  };
}

// A match binds its arms' names by reference to a place it reads, so narrowing moves the state.
function step(d: Door): Door {
  if (d instanceof Open) return d.close();
  if (d instanceof Closed) return d.lock(42);
  return d.unlock(42);
}

function main() {
  let d: Door = new Open("front");
  for (let i = 0; i < 4; i++) {
    console.log(show(d));
    d = step(d);
  }
  console.log(show(d));
}
// case: states_exported
// expect: b
// The alias and its classes may be exported, and a transition may be async.
@states
export type Light = Off | On;

export class Off {
  async on(): Promise<On> { return new On("b"); }
}

export class On {
  level: string;
  constructor(level: string) { this.level = level; }
  off(): Off { return new Off(); }
}

async function main() {
  const on = await new Off().on();
  console.log(on.level);
}
// case: states_written_this
// expect: x x
// A method writing its own 'this' parameter keeps it.
@states
type S = A | B;

class A {
  name: string;
  constructor(name: string) { this.name = name; }
  peek(this: Ref<this>): B { return new B(this.name.clone()); }
}

class B {
  name: string;
  constructor(name: string) { this.name = name; }
  back(): A { return new A(this.name); }
}

function main() {
  const a = new A("x");
  const b = a.peek();
  console.log(a.name, b.name);
}
// case: states_used_after_transition
@states
type S = A | B;

class A {
  go(): B { return new B(); }
  name(): string { return "a"; }
}

class B {
  back(): A { return new A(); }
}

function main() {
  const a = new A();
  const b = a.go();
  console.log(a.name());
  b.back();
}
// error: 'a' was moved, so it can't be used here
// case: states_transition_twice
@states
type S = A | B;

class A {
  go(): B { return new B(); }
}

class B {
  back(): A { return new A(); }
}

function main() {
  const a = new A();
  a.go();
  a.go();
}
// error: 'a' was moved, so it can't be used here
// case: states_wrong_transition
@states
type S = A | B | C;

class A {
  go(): B { return new B(); }
}

class B {
  finish(): C { return new C(); }
}

class C {}

function main() {
  const a = new A();
  a.finish();
}
// error: 'A' has no method 'finish'
// case: states_uncovered
@states
type S = A | B | C;

class A {
  go(): B { return new B(); }
}

class B {
  finish(): C { return new C(); }
}

class C {}

function name(s: Ref<S>): string {
  return match (s) {
    case a: A => "a",
    case b: B => "b",
  };
}

function main() {
  console.log(name(new A()));
}
// error: this match doesn't cover
// case: states_not_a_class
@states
type S = A | string;

class A {}

function main() {}
// error: error[E1126]: each member of 'S' is a class this file declares
// case: states_not_a_union
@states
type S = A;

class A {}

function main() {}
// error: error[E1126]: '@states' marks a type alias of a union of classes
// case: states_on_a_class
@states
class A {}

function main() {}
// error: error[E1126]: '@states' marks a type alias of a union of classes
// case: states_arguments
@states({ start: "A" })
type S = A | B;

class A {}
class B {}

function main() {}
// error: error[E1126]: '@states' takes no arguments
// case: states_generic
@states
type S<T> = A | B;

class A {}
class B {}

function main() {}
// error: error[E1126]: a '@states' union takes no type parameters
