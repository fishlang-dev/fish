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
Normative: [move.fsh > move_after_call](../../tests/programs/move.fsh), [move.fsh > move_after_let](../../tests/programs/move.fsh).
<!-- /programs -->

### memory.copy

Numbers, booleans, enum members and literal values are copied rather than moved, so the old
binding stays usable. `clone()` makes a second, independent owner of a value.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [moves.fsh](../../tests/programs/moves.fsh).
<!-- /programs -->

### memory.borrow

`Ref<T>` lends a value read-only and `Mut<T>` lends it with leave to change it; the owner keeps
it. A borrow lasts from where it is made to its last use, and a call lends only for the call.
While a borrow is still used, the owner can't change, move or mutably lend what it lent, and a
compiler refuses a program that does.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [borrow.fsh > borrow_change](../../tests/programs/borrow.fsh), [borrows.fsh](../../tests/programs/borrows.fsh).
<!-- /programs -->

### memory.lifetimes

A lifetime is a type parameter bounded by the built-in `Lifetime`, as in
`function first<A extends Lifetime>(x: Ref<P, A>, y: Ref<P>): Ref<P, A>`, and ties a returned
reference to the arguments it may point into. Where a function returns a reference and takes
exactly one, the lifetime is elided and ties to that one. A compiler refuses a function returning
a reference while taking several with none named, and refuses a caller changing what a returned
reference still points into.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [lifetime.fsh > lifetime_ambiguous](../../tests/programs/lifetime.fsh), [lifetime.fsh > lifetime_caller](../../tests/programs/lifetime.fsh).
<!-- /programs -->

### memory.captures

A closure borrows, mutably borrows or moves each variable it captures, whichever the closure's
body needs, and a captured variable is subject to `memory.borrow` while the closure can still be
called. A compiler refuses a closure capturing a binding whose value has moved.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [closure.fsh > closure_capture_moved](../../tests/programs/closure.fsh), [closure.fsh > closure_captures](../../tests/programs/closure.fsh).
<!-- /programs -->

### memory.move-closures

A `move` closure moves every variable it captures into itself, whatever its body needs, so the
captured bindings follow `memory.ownership` afterwards.

<!-- programs: written by `fishc run scripts/speclinks.fsh` from the `// spec:` lines in tests/programs -->
Normative: [closure.fsh > closure_move_keyword](../../tests/programs/closure.fsh).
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
Normative: [array.fsh > array_const_push](../../tests/programs/array.fsh), [const_assign.fsh](../../tests/programs/const_assign.fsh).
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
Normative: [cell.fsh > cell_spawn](../../tests/programs/cell.fsh).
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
