# Fish for TypeScript developers

Fish reads like TypeScript and runs like Rust: the syntax, the type annotations and most of the
standard library are the ones you know, but a program is compiled ahead of time to a native
binary, and values follow Rust's ownership rules instead of being shared through a garbage
collector. This guide covers the six places where code that looks right to a TypeScript developer
behaves differently.

Every example marked `ts run` below is compiled and run by `fishc test`, and its output must
match the block after it; every example marked `ts error` must fail to compile with the message
shown. They are kept true by `tests/unit/guides.fsh`.

## Ownership: assigning a value moves it

In TypeScript, `const b = a` makes two names for one array. In Fish, it moves the array: `b` owns
it now, and `a` can't be used again. Nothing is copied, and nothing needs collecting later,
because exactly one name owns each value and it is freed when that name goes out of scope.

```ts error
function main() {
  const names = ["ada", "grace"];
  const moved = names;
  console.log(moved.length);
  console.log(names.length);
}
```

```text
'names.length' can't be used here because 'names' was moved
```

To keep both, ask for a copy with `clone()`. To let a function use a value without taking it,
borrow it: `Ref<T>` lends it read-only, `Mut<T>` lends it with permission to change it. The caller
keeps ownership and goes on using the value after the call.

```ts run
function total(xs: Ref<i64[]>): i64 {
  let sum = 0;
  for (const x of xs) sum += x;
  return sum;
}

function push(xs: Mut<i64[]>, x: i64): void {
  xs.push(x);
}

function main() {
  let xs = [1, 2];
  push(xs, 3);
  console.log(total(xs), xs.length);
  const copy = xs.clone();
  console.log(copy, xs);
}
```

```text
6 3
[ 1, 2, 3 ] [ 1, 2, 3 ]
```

Numbers, booleans and other small values are copied rather than moved, so they behave exactly as
in TypeScript.

## No truthiness

A condition must be a `boolean`. `if (count)`, `if (name)` and `while (node)` are compile errors,
because each hides a choice: is `0` absent? is `""`? Say which you mean.

```ts error
function main() {
  const n = 3;
  if (n) console.log("yes");
}
```

```text
condition must be a boolean, not 'i64'; compare explicitly, e.g. 'n !== 0'
```

The same goes for the operands of `&&`, `||` and `!`. `??` still works on `null` and `undefined`,
since it asks exactly one question.

## `===` compares values

TypeScript's `===` on objects and arrays asks whether two references point at the same thing.
Fish has no shared references to ask about, so `===` compares what the values hold: two objects
with equal fields are equal, as are two arrays with equal elements.

```ts run
type Point = { x: i64; y: i64 };

function main() {
  const a: Point = { x: 1, y: 2 };
  const b: Point = { x: 1, y: 2 };
  console.log(a === b);
  console.log([1, 2] === [1, 2]);
  console.log("ab" + "c" === "abc");
}
```

```text
true
true
true
```

## `as` converts numbers and checks the rest

In TypeScript `as` only changes what the checker believes. In Fish it changes the value, or checks it
as the program runs:

- A number becomes the type you name. An integer keeps its low bits, so an `i64` of 300 becomes 44 as
  a `u8`. A float drops its fraction and stops at the nearest value the type holds, so an `f64` of
  300.0 becomes 255.
- A union cast to a number converts whichever number it holds in the same way. Text, `null`, a boolean
  or an object in it panics, and the cast is refused while compiling unless the union has the type you
  name among its members. A union of numbers alone casts to any number type.
- A union cast to a union with one number type converts its numbers to that type and keeps the other
  members. Every member you name must be one the union has, so `i32 | i64` as `i64 | null` is refused
  while compiling. So is a number that is none of several number types you name.
- A cast to a refinement, such as `i64 & Range<0, 100>`, panics when the value is outside it. A union
  is only checked: another kind of number than the refinement's own panics rather than being
  converted.

```ts run
function byte(x: u8 | i64 | f64 | string): u8 {
  return x as u8;
}

function whole(x: i32 | i64 | null): i64 | null {
  return x as i64 | null;
}

function main() {
  console.log(byte(300), byte(300.0), byte(2.9));
  console.log(whole(4 as i32), whole(null));
}
```

```text
44 255 2
4 null
```

`byte("7")` compiles and panics, since text isn't a number: use `parseInt` for that.

JavaScript has one kind of number, so in a js build nothing tells the `300` in `i64 | f64` from the
`300.0`. A cast there whose answer depends on which it is, such as `byte`'s, is refused while
compiling. Cast to `f64` or `i64` first to say which you mean, as in `(x as f64) as u8`.

## Templates write strings, numbers, booleans and bigints

A template, `+` with a string and `String()` take a value of these types, or of a union made only of
them. Anything else, an object or a `null` among them, is a compile error rather than
`[object Object]`.

```ts run
function label(id: i64 | string | boolean): string {
  return `id ${id}`;
}

function main() {
  console.log(label(7), label("a"), label(true));
}
```

```text
id 7 id a id true
```

## `Option` for absence

A value that may be missing has the type `Option<T>`, written in TypeScript's own spelling too:
`T | null` and an optional `x?: T` field mean the same thing. The checker makes you handle the
missing case before using the value, through a comparison with `null`, `??`, or `?.`, so a
`Cannot read properties of null` has nowhere to happen.

```ts run
function find(names: Ref<string[]>, prefix: string): Option<string> {
  for (const n of names) if (n.startsWith(prefix)) return n;
  return null;
}

function main() {
  const hit = find(["ada", "grace"], "gr");
  console.log(hit ?? "nobody");
  const miss = find(["ada"], "z");
  if (miss === null) console.log("no match");
}
```

```text
grace
no match
```

Because `null` and `undefined` are one value in Fish, `typeof` on `null` evaluates to `"undefined"`,
not `"object"` as in TypeScript. Code ported from TypeScript that checks `typeof x === "object"`
evaluates to `false` when `x` is `null` (while `typeof x === "undefined"` is `true`), so compare
with `null` explicitly when you want to handle `null`.

A `match` pattern naming a class takes instances of its subclasses too, as `instanceof` does, so put
the subclass's `case` first.

## Promises are lazy

Calling an `async` function in TypeScript starts it at once. In Fish, as in Rust, it gives back a
promise that does nothing until it is awaited (or handed to `spawn`, to run alongside). Code that
relied on a call starting work in the background needs a `spawn`.

An async function, or any other giving a Promise, does start at each call where a callback returning
nothing is wanted, such as a `process.on` listener or a `() => void` parameter of your own, as in
TypeScript, and the program waits for it before it ends. Nothing awaits it, so it has to catch its own
errors: one that can throw is refused.

An `exit` listener is the exception, as in Node: nothing waits for it. It runs in full, however long it
computes, up to the first `await` that really waits, such as for a timer, a file, `yieldNow()` or a task
it spawned; what comes after that isn't run, nor is a timer it sets. An `await` of an async function
that finishes without waiting goes straight on. Do work that has to wait in a `beforeExit` listener,
which the program does wait for, or before calling `process.exit()`, which runs only `exit`'s listeners.
Neither kind runs when the program ends with a panic, an error `main` throws, or a signal nothing
listens for. A panic in an `exit` listener ends the program with 101, and the listeners left don't run;
in an async one it is only printed. When a listener waits for a lock, a `lazy` value or an npm package's
JavaScript whose holder has itself stopped at `process.exit()`, that wait can never end, so the program
ends there, with the code it has; a holder that is only slow is waited for. An async `setPanicHook` hook
runs up to its first wait in the same way, and past it only while the program is still running.

```ts run
async function greet(name: string): Promise<string> {
  console.log(`making a greeting for ${name}`);
  return `hello, ${name}`;
}

async function main() {
  const later = greet("ada");
  console.log("nothing has run yet");
  const greeting = await later;
  console.log(greeting);
}
```

```text
nothing has run yet
making a greeting for ada
hello, ada
```

What a statement reads before an `await` is read first, as in TypeScript: `total + (await next())`
adds to the `total` from before the wait. So does a variable the wait gives another value: in
`show(items, await run(() => { items = []; }))`, `show` gets a copy of the `items` from before. What
the wait changes in place shows, though, and so does whatever a function does to a `Mut` it is lent,
a whole new value included. A wait that may do both to one variable is refused. An object read
there, or one a method reads, as in `cache.items.get(await next())`, can't be replaced or changed
through its owner during the wait, and the error says so. What is spread there, as in
`[...items, await next()]`, is copied before the wait, and so is what `a ?? b` gives a call, so they
may change. What the statement changes or looks into is reached once the wait is over:
`this.items.push(await next())`, `xs[0] = await next()` and `xs[await next()]` use the array that is
there then, where TypeScript would use the one from before.

When an async function is cancelled at an `await` (by an abort, a lost `Promise.race`,
`withTimeout`, or dropping the future), any synchronous `using` disposer (`[Symbol.dispose]`) and
`try`/`finally` still run, while an `await using` value is freed without awaiting its
`[Symbol.asyncDispose]` (unlike a `throw` at the same `await`, which does await it). Put cleanup
that must run on cancellation in a synchronous `[Symbol.dispose]` or a `finally` block.

In a plain assignment (`=`) whose target contains a call, such as `t.view().n = v()`,
`f().v = g()`, or `t.a.me().ar()[k(0)][k(1)] = v()`, Fish evaluates the right-hand side (and any
index expressions after the last call) before running the call in the target, where JavaScript runs
the call first. Compound assignments (`+=`, etc.) evaluate the target before the right-hand side,
as in JavaScript.

Similarly, when an index expression or right-hand side replaces the array being indexed (such as
`h.a[0][set(h)]` or `h.a[0][set(h)] = v`, where `set(h)` replaces `h.a` or `h.a[0]`), Fish reads
or writes the current array slot after evaluating the index or right-hand side, rather than
snapshotting the old array reference beforehand as JavaScript does. Bind the array to a `const`
first when the old array is intended.

## Errors are values, declared with `throws`

`throw`, `try` and `catch` look the same, but a function that can throw says what in its
signature, with `throws`, and a caller must catch it or declare it in turn. What is thrown is an
ordinary value of the type named, so `catch (e)` knows `e`'s type and its fields. A bug that
should end the program, like an index out of bounds or an integer overflow, is a panic instead,
which no `catch` sees.

```ts run
class ParseError {
  message: string;
  constructor(message: string) {
    this.message = message;
  }
}

function port(text: string): u16 throws ParseError {
  const n = parseInt(text);
  if (n === null || n < 0 || n > 65535) throw new ParseError(`'${text}' isn't a port`);
  return n as u16;
}

function main() {
  try {
    console.log(port("8080"));
    console.log(port("http"));
  } catch (e) {
    console.log(e.message);
  }
}
```

```text
8080
'http' isn't a port
```

### A stream that fails

In JavaScript, `for await` over a `ReadableStream` throws the error the stream fails with. In Fish
such a loop doesn't declare that it can throw, so it panics with the error's message instead, and
inside a server's handler that request answers 500. The same goes for a body's `text()` and
`bytes()`. Where a failure is to be handled, read with `getReader().read()`, which throws it:

```ts run
async function main() {
  const source = new ReadableStream<string>({
    start(c: ReadableStreamDefaultController<string>) {
      c.enqueue("part 1");
      setTimeout(() => {
        c.error(new Error("the disk went"));
      }, 10);
    },
  });
  try {
    const reader = source.getReader();
    while (true) {
      const r = await reader.read();
      if (r.done === true) break;
      console.log(r.value);
    }
  } catch (e) {
    console.log("failed:", e.message);
  }
}
```

```text
part 1
failed: the disk went
```

## Building for JavaScript

`fishc build --target js` writes a program as a JavaScript module and its `.d.ts`. An `i64` there is
a number, and a number holds whole values exactly only up to 9007199254740991 (2^53 - 1). A bigger
one is never rounded:

- `JSON.parse<T>` throws a `JsonError`, as in "9007199254740993 doesn't fit i64 at $.id". Ids such as
  Snowflake's are that big, so read them as a `string`, or as a `u64`, which is a BigInt there.
- Arithmetic whose result is past it panics as an overflow.

A program that needs the native runtime is refused while compiling, at the line that needs it:
threads, locks, `shared` values, sockets and unsafe code; a class whose `[Symbol.dispose]` does
something, since JavaScript wouldn't run it when a value goes out of scope; and a generator with a
`finally` stepped with `next()` that some way out of the function leaves unclosed. Clean up in a
method the program calls itself, and step such a generator in a `try` whose `finally` calls its
`return()`.

`Promise.race`, `Promise.any`, a `Promise.all` that fails and `withTimeout` stop waiting for some of
the functions they were given. A native build stops those at their next `await`, and JavaScript lets
them run to their end, `finally` included, as it does in TypeScript. Such a call gives a warning in a
js build, `W0023`. If what one of them does later mustn't happen, have it check a flag after each
`await`, or await them one at a time. `// fish-ignore-next-line unstopped` above the call, or
`@allow("unstopped")` on the function it is in, turns the warning off.

The module exports what the program does: functions, consts, classes, enums, namespaces, a default
and re-exports, each typed in the `.d.ts`. With `--lib` it needs no `main`. A generic function or
class, or a parameter typed as an interface, can't be exported, since each type it is used with
compiles to a function of its own. `--lib` refuses one of those, and any export the js target can't
run, at its line. A program with a `main` is built without it, with a `W0024` warning, which
`// fish-ignore-next-line js-export` or `@allow("js-export")` turns off. A const that start-up awaits
is left out too, since a module gives its consts as it loads.

An exported async function starts when JavaScript calls it. An async method, or an async function an
export hands over, starts when its promise is awaited.

An export treats what JavaScript passes as a Fish call does. A parameter typed `T` gets a copy of its
own, so changing the array afterwards on either side doesn't reach the other. A `Ref<T>` or `Mut<T>`
shares the caller's, which also saves the copy of a large one. An exported const is a copy too.
Objects from JavaScript are otherwise taken as they are, unchecked, so read ones you don't trust with
`JSON.parse<T>`. For a `Ref<A>`, pass an `A` itself: Fish refuses an instance of a class extending
`A` there, and the module doesn't check, so which of its overrides run isn't settled.

A few rarer edges also follow the host JavaScript engine rather than native builds: `i128` and
`u128` are both JavaScript `BigInt` values, so comparing them in a union compares numeric value
rather than distinguishing the two types; `instanceof` on a union holding an interface (`Dyn`)
tests the underlying instance's class; generators resumed with `next()` without a value receive
`undefined` instead of panicking, and `next()` after a generator returns gives `undefined`;
and `asserts` functions that return without throwing, `Array.prototype.sort` comparator call order,
and the last decimal digit of `Math` functions follow JavaScript.

## Where to go next

- The [language reference](reference/README.md) shows each feature as a test program and the
  output it is checked against.
- `fishc survey <dir>` reads a TypeScript project and says how much of it ports as it is, and
  what each remaining construct needs; `--exclude <glob>` leaves generated, vendored or test
  folders out.
