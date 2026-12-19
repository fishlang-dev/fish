// case: throwing_getter_caught
// A getter that declares an error raises it where it is read, and a try catches it there.
class Gauge {
  constructor(public raw: i64) {}
  get level(): i64 throws string {
    if (this.raw < 0) throw "sensor offline"
    return this.raw * 10
  }
}
function main() {
  try {
    print(new Gauge(4).level)
    print(new Gauge(-1).level)
    print("not reached")
  } catch (e) {
    print("caught", e)
  }
}
// expect: 40
// expect: caught sensor offline
// case: throwing_setter_caught
// A setter that declares an error raises it from the assignment, leaving the old value.
class Account {
  private cents = 0
  get balance(): i64 { return this.cents }
  set balance(v: i64) throws string {
    if (v < 0) throw "overdrawn"
    this.cents = v
  }
}
function main() {
  let a = new Account()
  try {
    a.balance = 50
    print(a.balance)
    a.balance = -5
    print("not reached")
  } catch (e) {
    print("caught", e, a.balance)
  }
}
// expect: 50
// expect: caught overdrawn 50
// case: throwing_accessors_propagate
// A function that declares the error passes it on to its caller, as a throwing call does.
class Gauge {
  constructor(public raw: i64) {}
  get level(): i64 throws string {
    if (this.raw < 0) throw "sensor offline"
    return this.raw
  }
}
function total(gs: Gauge[]): i64 throws string {
  let sum = 0
  for (const g of gs) sum += g.level
  return sum
}
function main() {
  try {
    print(total([new Gauge(1), new Gauge(2)]))
    print(total([new Gauge(1), new Gauge(-2)]))
  } catch (e) {
    print("caught", e)
  }
}
// expect: 3
// expect: caught sensor offline
// case: throwing_accessors_compound
// A compound update reads through the getter and writes through the setter, each raising its own error.
class Bounded {
  private v = 0
  get value(): i64 throws boolean {
    if (this.v > 100) throw true
    return this.v
  }
  set value(n: i64) throws string {
    if (n > 10) throw "too big"
    this.v = n
  }
}
function main() {
  let b = new Bounded()
  try {
    b.value += 4
    b.value++
    print("now")
    b.value *= 3
    print("not reached")
  } catch (e) {
    if (typeof e === "string") print("caught", e)
  }
}
// expect: now
// expect: caught too big
// case: throwing_accessors_unhandled
// A read of a throwing getter needs a 'throws' clause or a try/catch.
class Gauge {
  get level(): i64 throws string { return 1 }
}
function main() {
  print(new Gauge().level)
}
// error: 'main' must declare 'throws string' after its return type since the getter 'level' can throw 'string', or catch it with try/catch
// case: throwing_setter_unhandled
// So does a write through a throwing setter.
class Gauge {
  private v = 0
  get level(): i64 { return this.v }
  set level(n: i64) throws string { this.v = n }
}
function main() {
  let g = new Gauge()
  g.level = 3
}
// error: 'main' must declare 'throws string' after its return type since the setter 'level' can throw 'string', or catch it with try/catch
// case: throwing_static_accessors
// A static accessor that throws raises as its call does.
const stock = new Atomic(3)
class Store {
  static get count(): i64 throws string {
    if (stock.load() === 0) throw "sold out"
    return stock.load()
  }
  static set count(n: i64) throws string {
    if (n < 0) throw "negative"
    stock.store(n)
  }
}
function main() throws string {
  print(Store.count)
  try {
    Store.count = -1
  } catch (e) {
    print("caught", e)
  }
  Store.count = 0
  try {
    print(Store.count)
  } catch (e) {
    print("caught", e)
  }
}
// expect: 3
// expect: caught negative
// expect: caught sold out
// case: throwing_getter_jsdoc
// A JSDoc tag declares a getter's error, as it does a method's.
class Gauge {
  constructor(public raw: i64) {}
  /** @throws {string} */
  get level(): i64 {
    if (this.raw < 0) throw "offline"
    return this.raw
  }
}
function main() {
  try {
    print(new Gauge(-1).level)
  } catch (e) {
    print("caught", e)
  }
}
// expect: caught offline
// case: throwing_getter_interface
// A throwing getter can't stand in for an interface's property, which can't declare errors.
interface Level { level: i64 }
class Gauge {
  get level(): i64 throws string { return 1 }
}
function show<T extends Level>(x: T): i64 { return x.level }
function main() { print(show(new Gauge())) }
// error: property 'level' has an accessor that can throw, and a property of 'Level' can't declare errors
// case: throwing_getter_abstract
// An abstract getter declares what its implementations may throw.
abstract class Sensor {
  abstract get reading(): i64 throws string
  report(): string {
    try {
      return `${this.reading}`
    } catch (e) {
      return `failed: ${e}`
    }
  }
}
class Good extends Sensor {
  get reading(): i64 throws string { return 7 }
}
class Bad extends Sensor {
  get reading(): i64 throws string { throw "no signal" }
}
function main() {
  print(new Good().report())
  print(new Bad().report())
}
// expect: 7
// expect: failed: no signal
// case: throwing_getter_override_wider
// An implementation can't throw what the abstract getter doesn't declare.
abstract class Sensor {
  abstract get reading(): i64
}
class Bad extends Sensor {
  get reading(): i64 throws string { throw "no signal" }
}
function main() { print(new Bad().reading) }
// error: can't throw, as 'Sensor' declares it abstract
