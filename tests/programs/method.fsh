// case: method_as_value
class Counter {
  value(): i64 {
    return 1
  }
}

function main() {
  const f = new Counter().value
}
// error: a method used as a value needs its object in a variable
// case: method_chain
class C {
  n = 1

  me(): C {
    return this.clone()
  }
}

function main() {
  const c = new C()
  print(c.me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().me().n)
}
// expect: 1
// case: method_const_receiver
class Counter {
  count = 0

  bump(this: Mut<this>) {
    this.count++
  }
}

function main() {
  const c = new Counter()
  c.bump()
}
// error: cannot call 'bump' on 'c' because it is a constant
// case: method_parameter_receiver
class Counter {
  count = 0

  bump(this: Mut<this>) {
    this.count++
  }
}

// An owned parameter is the body's own, so its mutating methods may be called.
function grow(c: Counter): i64 {
  c.bump()
  return c.count
}

function main() {
  console.log(grow(new Counter()))
}
// expect: 1
// case: method_readonly_call
class Counter {
  count = 0

  bump(this: Mut<this>) {
    this.count++
  }

  twice() {
    this.bump()
  }
}

function main() {}
// error: cannot call 'bump' on 'this' because 'this' is read-only here; declare 'this: Mut<this>'
// case: method_readonly_write
class Counter {
  count = 0

  bump() {
    this.count++
  }
}

function main() {}
// error: cannot assign to 'this.count' because 'this' is read-only here; declare 'this: Mut<this>'
// case: method_receiver_form
class Counter {
  close(this: Box<this>) {}
}

function main() {}
// error: receivers other than 'this: Ref<this>', 'this: Mut<this>' and 'this: Own<this>' are not supported yet
// case: method_static_unknown
class Counter {}

function main() {
  Counter.make()
}
// error: property 'make' does not exist on type 'typeof Counter'
// case: method_unknown
class Counter {}

function main() {
  new Counter().bump()
}
// error: 'Counter' has no method 'bump'

// case: method_assigned_in_a_generic_class
// error: 'change'
type Wide = { alpha: string; bravo: string; charlie: string; delta: string; echo: string; foxtrot: string; golf: string; hotel: string; india: string; juliet: string };
class Box<T> {
  held: T;
  #seen = 0;
  constructor(held: T) { this.held = held; }
  change(this: Mut<this>, n: i64): void { this.#seen += n; }
  get seen(): i64 { return this.#seen; }
}
function wide(): Wide {
  return { alpha: "a", bravo: "b", charlie: "c", delta: "d", echo: "e", foxtrot: "f", golf: "g", hotel: "h", india: "i", juliet: "j" };
}
function main() {
  let b = new Box<Wide>(wide());
  b.change = 3;
}
