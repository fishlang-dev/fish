<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Absence and Option

A value that may be missing is `T | null`, also spelled `Option<T>`. It must be checked before it is used, with a comparison, `??` or `?.`.

### option_read_through

Reading through an optional value once it is checked.

```ts
// Reading through '!' and '??' doesn't change anything, so it is allowed.
class C { n: i64 = 0; next(this: Mut<this>): i64 { this.n += 1; return this.n }; peek(): i64 { return this.n } }
type H = { c: C | null }
function look(c: Ref<C>): i64 { return c.n }
function main() {
  const o: C | null = new C()
  const d = new C()
  print(look(o!), (o ?? d).n, (o ?? d).peek(), o!.peek(), o!.n)
  const h: H = { c: new C() }
  print(look(h.c!), h.c!.peek())
  print(o?.n, d.n)
}
```

It prints:

```text
0 0 0 0 0
0 0
0 0
```

Checked as `option.fsh > option_read_through` in [tests/programs/option.fsh](../../tests/programs/option.fsh).

### option_unchecked

Using it unchecked is a compile error.

```ts
// An Option's value is used once it is checked.
function main() {
  const x: i64 | null = 1
  print(x + 1)
}
```

It fails to compile with:

```text
operator '+' can't use the Option 'i64 | null' until it is checked
```

Checked as `option.fsh > option_unchecked` in [tests/programs/option.fsh](../../tests/programs/option.fsh).
