<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Pattern matching

`match` tests a value against patterns in order, binding what they name, and must cover every case.

### match_enum_bare

Matching an enum's members by name.

```ts
enum Color {
  Red,
  Green,
  Blue,
}

function name(c: Color): string {
  return match (c) {
    case Red => "red",
    case Green => "green",
    case Blue => "blue",
  };
}

function main() {
  console.log(name(Color.Red), name(Color.Green), name(Color.Blue));
}
```

It prints:

```text
red green blue
```

Checked as `match.fsh > match_enum_bare` in [tests/programs/match.fsh](../../tests/programs/match.fsh).

### match_missing_enum

A member no arm covers is a compile error.

```ts
enum Color {
  Red,
  Green,
  Blue,
}

function f(c: Color): i64 {
  return match (c) {
    case Color.Red => 1,
    case Color.Green => 2,
  };
}

function main() {}
```

It fails to compile with:

```text
this match doesn't cover Color.Blue; add 'case Color.Blue =>', or 'case _ =>' for the rest
```

Checked as `match.fsh > match_missing_enum` in [tests/programs/match.fsh](../../tests/programs/match.fsh).
