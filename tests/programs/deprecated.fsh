// Deprecation: a call, `new`, or accessor use of a declaration whose JSDoc has a `@deprecated`
// tag warns with the tag's note, and a note points at the declaration.
// case: deprecated_function
// expect: 3
// expect: 1
// warning: deprecated_function.fsh:17:15: warning[W0006]: 'sum' is deprecated: use 'total', which also takes a list
// warning: deprecated_function.fsh:18:15: warning[W0006]: 'old' is deprecated
// note: 'sum' is marked deprecated here
// note: 'old' is marked deprecated here
/**
 * Adds two numbers.
 * @deprecated use 'total',
 *   which also takes a list
 * @param a the first
 */
export function sum(a: i64, b: i64): i64 { return a + b; }
/** @deprecated */
function old(): i64 { return 1; }
function main() {
  console.log(sum(1, 2));
  console.log(old());
}
// case: deprecated_members
// expect: 1 2 3 4 5
// warning: deprecated_members.fsh:26:11: warning[W0006]: 'Meter' is deprecated: pass centimetres
// warning: deprecated_members.fsh:27:13: warning[W0006]: 'Spot' is deprecated: make a 'Point'
// warning: deprecated_members.fsh:28:3: warning[W0006]: 'Meter.old' is deprecated
// warning: deprecated_members.fsh:29:18: warning[W0006]: 'Meter.old' is deprecated: read 'value'
// warning: deprecated_members.fsh:29:34: warning[W0006]: 'Meter.double' is deprecated: use 'twice'
// warning: deprecated_members.fsh:29:46: warning[W0006]: 'Meter.none' is deprecated: use 'Meter.zero'
/** @deprecated make a 'Point' */
class Spot {
  n: i64 = 1;
}
class Meter {
  v: i64;
  /** @deprecated pass centimetres */
  constructor(v: i64) { this.v = v; }
  /** @deprecated read 'value' */
  get old(): i64 { return this.v; }
  /** @deprecated */
  set old(n: i64) { this.v = n; }
  /** @deprecated use 'twice' */
  double(): i64 { return this.v * 2; }
  /** @deprecated use 'Meter.zero' */
  static none(): i64 { return 5; }
}
function main() {
  let m = new Meter(1);
  const a = new Spot().n;
  m.old = 2;
  console.log(a, m.old, m.v + 1, m.double(), Meter.none());
}
// case: deprecated_generic
// expect: 1 1
// expect: 3
// warning: deprecated_generic.fsh:16:15: warning[W0006]: 'Box.one' is deprecated: read 'v'
// warning: deprecated_generic.fsh:16:38: warning[W0006]: 'count' is deprecated: use 'size'
// warning: deprecated_generic.fsh:17:15: warning[W0006]: 'count' is deprecated: use 'size'
// warning: deprecated_generic.fsh:17:31: warning[W0006]: 'Box.one' is deprecated: read 'v'
class Box<T> {
  v: T;
  constructor(v: T) { this.v = v; }
  /** @deprecated read 'v' */
  one(): i64 { return 1; }
}
/** @deprecated use 'size' */
function count<T>(xs: Ref<T[]>): i64 { return xs.length as i64; }
function main() {
  console.log(new Box<i64>(1).one(), count(["a"]));
  console.log(count([1, 2]) + new Box<string>("b").one());
}
// case: deprecated_quiet
// expect: 2
// warning: deprecated_quiet.fsh:10:9: warning[W0001]: unused variable 'unused'
/** Not deprecated, though this says deprecated. */
function a(): i64 { return 1; }
/** @deprecatedSoon */
function b(): i64 { return 1; }
/* @deprecated a plain comment is no doc */
function c(): i64 { return 0; }
function main() {
  const unused = 1;
  console.log(a() + b() + c());
}
