<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Unions and narrowing

A union holds one of its members, tagged. `typeof`, literal comparisons, discriminants and `instanceof` narrow it, and `===` compares by value.

### union_compare

Comparing unions and their members by value.

```ts
type Mixed = i64 | boolean | "up"

function check(x: Mixed) {
  print(x === 3, x !== true, x === "up", 3 === x, x === false)
}

function main() {
  check(3)
  check(4)
  check(true)
  check(false)
  check("up")
  const n = 3
  const m: Mixed = n
  print(m === n, m !== n)
}
```

It prints:

```text
true true false true false
false true false false false
false false false false false
false true false false true
false true true false false
true false
```

Checked as `union.fsh > union_compare` in [tests/programs/union.fsh](../../tests/programs/union.fsh).

### narrowing_kind_among_literals

A discriminant comparison narrows to the members it allows.

```ts
// A member whose discriminant is one of several literals is left out by a test for another.
type T = { kind: "ref"; name: string } | { kind: "union" | "intersection"; n: i64 };
function show(t: T): string {
  switch (t.kind) {
    case "ref": return t.name;
    case "union": return `union ${t.n}`;
  }
  if (t.kind === "intersection") return `intersection ${t.n}`;
  return "none";
}
function main() {
  print(show({ kind: "ref", name: "a" }), show({ kind: "union", n: 1 }), show({ kind: "intersection", n: 2 }))
}
```

It prints:

```text
a union 1 intersection 2
```

Checked as `narrowing.fsh > narrowing_kind_among_literals` in [tests/programs/narrowing.fsh](../../tests/programs/narrowing.fsh).

### narrowing_needed

An operator one member doesn't take needs the union narrowed first.

```ts
function f(x: i64 | boolean): i64 {
  return x * 2
}

function main() {}
```

It fails to compile with:

```text
operator '*' cannot be applied to types 'boolean | i64' and 'i64'
```

Checked as `narrowing.fsh > narrowing_needed` in [tests/programs/narrowing.fsh](../../tests/programs/narrowing.fsh).
