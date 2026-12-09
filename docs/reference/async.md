<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->

# Async and await

An `async` function gives a promise that runs when it is awaited or spawned, on a multithreaded runtime.

### async_await_nested

Awaits inside other expressions.

```ts
async function twice(n: i64): Promise<i64> {
  return n * 2;
}
class Box {
  n: i64 = 0;
}
async function main() {
  console.log(await twice(await twice(1)));
  let b = new Box();
  b.n += await twice(5);
  console.log(b.n);
  const owned = [String(await twice(3))];
  console.log(owned[0]);
}
```

It prints:

```text
4
10
6
```

Checked as `async.fsh > async_await_nested` in [tests/programs/async.fsh](../../tests/programs/async.fsh).

### async_arrow_spawn_drops

A task started with `spawn` and awaited for its result.

```ts
async function main() {
  const s2 = "s" + "";
  const f = async () => s2.length as i64;
  const t = spawn(f());
  const got = await t;
  console.log(got);
}
```

It prints:

```text
1
```

Checked as `async.fsh > async_arrow_spawn_drops` in [tests/programs/async.fsh](../../tests/programs/async.fsh).
