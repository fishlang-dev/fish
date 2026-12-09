<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Errors and panics

A function that can throw says what with `throws`, and its caller catches it or declares it in turn. A bug that should end the program is a panic, which no `catch` sees.

### throws_missing

Throwing without declaring it is a compile error.

```ts
// 'throw' needs a 'throws' clause.
function f() {
  throw 1
}
function main() {}
```

It fails to compile with:

```text
'f' must declare 'throws i64' after its return type to throw here
```

Checked as `throws.fsh > throws_missing` in [tests/programs/throws.fsh](../../tests/programs/throws.fsh).

### try_finally_after

`finally` runs however the `try` ends.

```ts
// The code after a finally carries on from its normal way out.
class O { constructor(public n: i64) {} }
function take(o: O) {}
function f(c: boolean) {
  const o = new O(1)
  try {
    if (c) {
      take(o)
      return
    }
  } finally {
    print("done")
  }
  print(o.n)
}
function main() { f(false) }
```

It prints:

```text
done
1
```

Checked as `try.fsh > try_finally_after` in [tests/programs/try.fsh](../../tests/programs/try.fsh).

### string_index_panic

Indexing past the end is a panic.

```ts
function main() {
  const s = "ab";
  const i: usize = 2;
  console.log(s[1]);
  console.log(s[i]);
}
```

It prints:

```text
b
```

Then it panics with:

```text
index out of bounds: the len is 2 but the index is 2
```

Checked as `string.fsh > string_index_panic` in [tests/programs/string.fsh](../../tests/programs/string.fsh).
