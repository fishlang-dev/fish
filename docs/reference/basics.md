<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Programs and printing

A program is a file whose `main` function runs. `console.log` and `print` write a line; integer arithmetic panics on overflow rather than losing precision.

### hello

Both print spellings, and a call to a function declared further down.

```ts
// Both print spellings, string and i64 literals, and a call to a function declared later.
function main() {
  console.log("hello, world")  // expect: hello, world
  print("answer:", 42);        // expect: answer: 42
  greet()
}

function greet() {
  console.log('100% fish')     // expect: 100% fish
}
```

It prints:

```text
hello, world
answer: 42
100% fish
```

Checked as `hello.fsh` in [tests/programs/hello.fsh](../../tests/programs/hello.fsh).

### overflow

An `i64` that overflows is a panic in a debug build, as in Rust.

```ts
// Debug builds panic on overflow; output printed before the panic still appears.
function main() {
  const max = 9223372036854775807
  print("before")  // expect: before
  print(max + 1)   // panic: overflow.fsh:5:9:
}                  // panic: attempt to add with overflow
```

It prints:

```text
before
```

Then it panics with:

```text
overflow.fsh:5:9:
attempt to add with overflow
```

Checked as `overflow.fsh > overflow` in [tests/programs/overflow.fsh](../../tests/programs/overflow.fsh).
