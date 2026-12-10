# Errors and panics

An error is a value: `throw`, `try` and `catch` keep TypeScript's syntax over values a function
returns. A panic is a bug that ends the program; no `catch` sees it.

### errors.throws

A function that throws says what with a `throws` clause after its return type, as in
`function parse(s: string): i64 throws ParseError`; the error type is part of its signature and
may be any type, unions included. A compiler refuses a `throw` in a function whose clause doesn't
take what it throws.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [throws.fsh > throws_missing](../../tests/programs/throws.fsh).
<!-- /programs -->

### errors.unhandled

Calling a function that can throw is allowed only inside a `try` that catches what it throws, or
in a function whose `throws` clause takes it. A compiler refuses any other call.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [throws.fsh > throws_unhandled_call](../../tests/programs/throws.fsh).
<!-- /programs -->

### errors.propagate

Inside a function whose `throws` clause takes a call's error, the error propagates out of the
function at the call, with nothing written there. An error escaping `main` ends the program with
exit status 1, after printing it to stderr.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [throws.fsh > throws_propagate](../../tests/programs/throws.fsh).
<!-- /programs -->

### errors.catch

In `catch (e)`, `e` has the type of what the `try` block can throw, the union of its calls'
errors and its `throw`s, not `unknown`. A `finally` block runs however its `try` ends.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [try.fsh > try_catch](../../tests/programs/try.fsh), [try.fsh > try_finally_after](../../tests/programs/try.fsh).
<!-- /programs -->

### errors.from

When the declared error type implements `From<E>`, an error of type `E` thrown or propagated in
that function is converted to it by its static `from`.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [throws.fsh > throws_from](../../tests/programs/throws.fsh).
<!-- /programs -->

### errors.panic

A panic ends the program with exit status 101 after flushing what it printed. Overflow of `+`,
`-`, `*` and unary `-` in a debug build, division or remainder by zero, an index out of bounds,
reading an empty `Option` with `!`, and calling `panic` all panic.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [overflow.fsh > overflow](../../tests/programs/overflow.fsh), [panic.fsh > panic_explicit](../../tests/programs/panic.fsh), [string.fsh > string_index_panic](../../tests/programs/string.fsh).
Implementation-specific: [panic.fsh > panic_unwind_drops](../../tests/programs/panic.fsh), [stack_overflow.fsh > stack_overflow_main](../../tests/programs/stack_overflow.fsh).
<!-- /programs -->

### errors.abort

A program built with `--panic=abort` ends a panic by `SIGABRT` instead of unwinding.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [panic.fsh > panic_abort_option](../../tests/programs/panic.fsh).
<!-- /programs -->

### errors.overflow

In a release build, integer arithmetic that overflows wraps, as two's complement does.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [overflow.fsh > overflow_release](../../tests/programs/overflow.fsh).
<!-- /programs -->
