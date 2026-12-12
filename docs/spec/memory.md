# Memory and ownership

Fish manages memory by ownership, as Rust does, with no garbage collector. Its syntax stays
TypeScript's: borrows and lifetimes are generic types, so a signature needs no new grammar.

Which allocator a program uses, and whether the package manager flags dependencies that use
`unsafe`, are the implementation's choices and not rules of the language.

### memory.ownership

Every value has one owner. Assigning an object, class instance or array to another
binding, or passing it to a parameter that takes it by value, moves it: the old binding can't be
read again until it is given a new value. A compiler refuses a program that reads a binding, or a
field of it, on any path after its value moved.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [move.fsh > move_after_call](../../tests/programs/move.fsh), [move.fsh > move_after_let](../../tests/programs/move.fsh), [rustborrowck.fsh > borrowck-reinit](../../tests/programs/rustborrowck.fsh).
<!-- /programs -->

### memory.copy

Numbers, booleans, enum members and literal values are copied rather than moved, so the old
binding stays usable. `clone()` makes a second, independent owner of a value.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [moves.fsh](../../tests/programs/moves.fsh).
<!-- /programs -->

### memory.initialized

A binding declared without a value, as in `let x: i64;`, can't be read on any path that reaches
the read without assigning it first, as TypeScript's definite assignment requires and as Rust
refuses an uninitialized read. A compiler refuses such a program.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [rustborrowck.fsh > borrowck-while-cond](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-if-no-else](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-if-with-else](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-while](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-while-break](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-break-uninit](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-uninit](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-init-plus-equal](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-init-op-equal](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-match-uninitialized](../../tests/programs/rustborrowck.fsh).
<!-- /programs -->

### memory.borrow

`Ref<T>` lends a value read-only and `Mut<T>` lends it with leave to change it; the owner keeps
it. A borrow lasts from where it is made to its last use, and a call lends only for the call.
While a borrow is still used, the owner can't change, move or mutably lend what it lent, and a
compiler refuses a program that does.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [borrow.fsh > borrow_change](../../tests/programs/borrow.fsh), [borrows.fsh](../../tests/programs/borrows.fsh), [rustborrowck.fsh > borrowck-loan-blocks-move](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-unary-move](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-move-subcomponent](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-move-from-subpath-of-borrowed-path](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-closures-mut-of-imm](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-field-sensitivity-rpass](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > two-phase-baseline](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > two-phase-multi-mut](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > two-phase-cannot-nest-mut-self-calls](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > immutable-borrow-prevents-mut-method](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-for-loop-head-linkage](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-mut-borrow-linear-errors](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > loan_ends_mid_block_vec-fail](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > loan_ends_mid_block_vec-ok](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > region-ends-after-if-condition-ok](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > region-ends-after-if-condition-fail](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > return_from_loop-fail](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > return_from_loop-ok](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > reference-carried-through-struct-field](../../tests/programs/rustborrowck.fsh).
<!-- /programs -->

### memory.lifetimes

A lifetime is a type parameter bounded by the built-in `Lifetime`, as in
`function first<A extends Lifetime>(x: Ref<P, A>, y: Ref<P>): Ref<P, A>`, and ties a returned
reference to the arguments it may point into. Where a function returns a reference and takes
exactly one, the lifetime is elided and ties to that one. A compiler refuses a function returning
a reference while taking several with none named, and refuses a caller changing what a returned
reference still points into.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [lifetime.fsh > lifetime_ambiguous](../../tests/programs/lifetime.fsh), [lifetime.fsh > lifetime_caller](../../tests/programs/lifetime.fsh), [rustborrowck.fsh > borrowck-local-borrow-outlives-fn](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > return-ref-to-temporary](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowed-local-error](../../tests/programs/rustborrowck.fsh).
<!-- /programs -->

### memory.captures

A closure borrows, mutably borrows or moves each variable it captures, whichever the closure's
body needs, and a captured variable is subject to `memory.borrow` while the closure can still be
called. A compiler refuses a closure capturing a binding whose value has moved.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [closure.fsh > closure_capture_moved](../../tests/programs/closure.fsh), [closure.fsh > closure_captures](../../tests/programs/closure.fsh), [rustborrowck.fsh > borrowck-move-by-capture-ok](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-closures-two-imm](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > borrowck-closures-mut-of-mut](../../tests/programs/rustborrowck.fsh).
<!-- /programs -->

### memory.move-closures

A `move` closure moves every variable it captures into itself, whatever its body needs, so the
captured bindings follow `memory.ownership` afterwards.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [closure.fsh > closure_move_keyword](../../tests/programs/closure.fsh), [rustborrowck.fsh > borrowck-move-moved-value-into-closure](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > closures-in-loops](../../tests/programs/rustborrowck.fsh).
<!-- /programs -->

### memory.unsafe

Reading or writing through a raw pointer, making a null pointer, and calling or reading a C
declaration happen only inside an `unsafe { }` block. A compiler refuses each outside one.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [unsafe.fsh > unsafe_operations](../../tests/programs/unsafe.fsh), [unsafe.fsh > unsafe_read_outside](../../tests/programs/unsafe.fsh).
<!-- /programs -->

### memory.const

A `const` binding is deeply immutable: neither it nor anything reached through it can be
assigned, pushed to or otherwise changed. A `let` binding is mutable.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [array.fsh > array_const_push](../../tests/programs/array.fsh), [const_assign.fsh](../../tests/programs/const_assign.fsh), [rustborrowck.fsh > borrowck-auto-mut-ref-to-immut-var](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > immutable-arg](../../tests/programs/rustborrowck.fsh), [rustborrowck.fsh > assign-imm-local-twice](../../tests/programs/rustborrowck.fsh).
<!-- /programs -->

### memory.interior

`Cell<T>`, `Lock<T>` and `Atomic<T>` from std may be changed through a `Ref`, so a value that
changes behind a shared borrow is visible in its type. These are the only exceptions to
`memory.const`.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [cell.fsh > cell_methods](../../tests/programs/cell.fsh), [lock.fsh > lock_update](../../tests/programs/lock.fsh).
<!-- /programs -->

### memory.threads

A value that may run on another thread, such as a spawned task, owns everything it uses, and
can't hold a `Cell`, a `Ref` or an `Rc`. A compiler refuses a program that sends one across, and
says which value can't cross.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [cell.fsh > cell_spawn](../../tests/programs/cell.fsh), [rustborrowck.fsh > borrowck-escaping-closure-error-1](../../tests/programs/rustborrowck.fsh).
<!-- /programs -->

### memory.lock-await

A lock is never held across an `await`: the callback given to a lock's `update` is synchronous,
and a compiler refuses an `await` inside it.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [lock.fsh > lock_await](../../tests/programs/lock.fsh).
<!-- /programs -->

### memory.graphs

std's `Arena<T>` allocates values that live and drop together, linked by handles, and `Weak<T>`
refers to an `Rc<T>` without keeping it alive, so a parent pointer doesn't make a cycle.
`upgrade()` gives the value while some `Rc` still holds it, and `null` once none does.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [arena.fsh > arena_alloc](../../tests/programs/arena.fsh), [rc.fsh > rc_parent_links](../../tests/programs/rc.fsh).
<!-- /programs -->

### memory.waiting

Asynchronous waiting on a shared resource goes through std's `Semaphore` and `Channel`, which
suspend the waiting task rather than its thread.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [channel.fsh > channel_capacity](../../tests/programs/channel.fsh), [semaphore.fsh > semaphore_limits](../../tests/programs/semaphore.fsh).
<!-- /programs -->

## Divergences from rustc

`tests/programs/rustborrowck.fsh` translates Rust's own borrow-checker tests into Fish and expects
what rustc does with each. A case where Fish deliberately does otherwise names one entry below, the
rule it follows from and why. `tests/unit/rustborrowck.fsh` fails when a case differs from rustc
without naming an entry, when an entry names no case, or when more than one case in ten differs,
since the translations are only evidence while this list stays small.

- `mutable-bindings`: a parameter, and a `let` declared without a value and assigned later, can be
  assigned again, where Rust refuses a second assignment to a binding not marked `mut`. Fish keeps
  TypeScript's bindings, in which only `const` is immutable and a `const` needs its value where it
  is declared (`memory.const`); a value that must not change is written as a `const`.
