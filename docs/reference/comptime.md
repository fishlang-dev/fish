<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Compile-time evaluation

`comptime` runs code while compiling and puts its result in the program.

### comptime_mut_let

The same function run while the program runs and while it compiles.

```ts
// A Mut kept in a variable writes through, at comptime too.
function all(): string {
  let x = 1;
  let r: Mut<i64> = x;
  r += 5;
  return `${x}`;
}
function main() { console.log(all()); console.log(comptime all()); }
```

It prints:

```text
6
6
```

Checked as `comptime.fsh > comptime_mut_let` in [tests/programs/comptime.fsh](../../tests/programs/comptime.fsh).

### comptime_divide

A panic while compiling is a compile error.

```ts
// Division by zero while compiling is a compile error.
function div(a: i64, b: i64): i64 { return a / b; }
function main() { console.log(comptime div(1, 0)); }
```

It fails to compile with:

```text
this comptime code panicked: attempt to divide by zero
```

Checked as `comptime.fsh > comptime_divide` in [tests/programs/comptime.fsh](../../tests/programs/comptime.fsh).
