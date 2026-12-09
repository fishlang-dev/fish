// Stability: `@stable` and `@unstable <feature>` JSDoc tags. A package uses its own unstable
// declarations freely; another package's are refused (E0912) until its fish.toml enables the
// feature, which tests/unit/stability.fsh checks with packages of their own.
// case: unstable_own_package
// expect: 3 2
/** @stable */
function steady(): i64 { return 1 + fast(); }
/** @unstable fast-io may change */
function fast(): i64 { return 2; }
class Meter {
  /** @unstable */
  get twice(): i64 { return 2; }
}
function main() {
  console.log(steady(), new Meter().twice);
}
