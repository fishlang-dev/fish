# Changelog

Each release's changes, newest first, from its conventional commits.

## 0.1.4 - 2026-11-29

### Added

- A registry server in Fish, and fishc reading an index over HTTP (#289)
- Std:log writes JSON lines with each request's ID (#288)
- Route handlers may throw, and a router can give its handlers state (#286)
- Benchmarks/run.fsh --compare and --fail-on-regression check a run against the recorded history (#251)
- Fishc layout prints a type's LLVM type, size, alignment, part offsets and union tag and words (#250)
- Fishc demangle names the compiler's symbols in any tool's output as Fish does, from a .fshnames table each build writes beside its binary (#248)
- Fishc allocs lists every heap allocation site in a program's IR by runtime function, function and generic body (#245)
- Fishc bloat lists a program's functions and generic bodies by IR bytes, or a binary's by machine code, with instance counts per generic (#238)
- Memsites writes its report as a JSON snapshot and diffs two snapshots by function and by site (#234)
- --timings prints a build's stages in the order they run, instrument and split included (#233)
- --timings gives each file's parse, check and codegen time and instance count, and --timings-json writes the times as JSON (#232)
- A self-build budget gate, with each stage's CPU time and peaks under FISH_USAGE (#229)
- Deterministic simulation runtime, fish:sim module, and fishc test --sim (#223)
- Fishc fix command for borrow-first ownership repairs (#221)
- Fuzz() blocks and fishc fuzz with libFuzzer (#217)
- Sampling profiler with --profile and flame graph output (#215)
- The tree-sitter corpus check is a Fish script (#214)
- Live task inspector via fish:inspect and FISH_INSPECT (#210)
- Std's modules are imported as std:<name>, with node: and bare names kept for ported code and fish: names gone (#208)
- JSX in a .fsh file builds server-side HTML (#204)
- Fishc repl answers lines, keeping declarations and bindings between them (#202)
- Arena<T> lends back each value moved into it for as long as the arena lives (#199)

### Fixed

- Prevent fsh_injected.ring UAF during async teardown (F-2493) (#267)
- Align match ownership with Codegen.fresh (F-2444) (#266)
- Resolve P0 borrow, switch, escape, and comparison loan findings (#264)
- Resolve P0 IR escaping, bigint, optional, string, and array UAF findings (#263)
- Fix readInto overflow and tar/zip symlink-chain escape (F-2393, F-2394) (#249)
- Std compares C declarations by their types, without importing the formatter (#230)
- A recursive union's tuple members and literals are laid out as their values are (#222)
- A destructuring assignment from a literal keeps each part's borrow to its end and reads a nested literal in its place (#218)
- The sanitizer runtime is found where clang links it from, as on Ubuntu 26.04, and one registry test's limit fits a slow machine
- A comment inside a JSX element is formatted once, and the unit suite's lists name the new files
- A WebSocket keeps the client's close code before its messages end, a recursive remove passes over what is already gone, a relative command is spawned by its whole path, and the runtime's end waits for blocking tasks still being freed
- Unoptimized ARM64 Linux code unwinds correctly past a block clang keeps for a branch it dropped
- Three golden programs that failed on Linux

### Faster

- Sort through a merge sort emitted per comparator, and faster string hashing, number printing and searching (#315)
- Strings of seven bytes or fewer held in their pointer word, with no block or count (#312)
- String and bigint parameters lent to the body, and map lookup keys read in place (#306)
- IR independent of the order bodies are checked in (#300)
- Fishc check checks with a plain session, emptying the tables of instances nothing compiles (#294)
- A plain build drops the checked program before the split, and keeps no node copies in borrowsFrom, caught and patterns (#287)
- The module's IR kept in pieces through the split, --emit-llvm and the build (#284)
- Members of generic class instances with placeholder arguments checked only when asked (#282)
- Clang's units compiled side by side within a 4 GB budget, cut at 2 MiB and ordered by scalar uses (#278)
- Fish functions take and return values over 128 bytes through pointers (#269)
- Codegen moves union values without stack slots, src's IR from 597 MB to 264 MB (#262)
- An instance that differs from a checked one only in callbacks its body calls takes that one's check (#203)
- Instances of one function with the same text are compiled once in a split build (#198)
- A program counts its live allocations only when asked for its leaks
- Clang compiles a build's units several at once, and a file's functions over 16 MiB of IR are divided into units

### Changed

- The Intel runner runs the unit tests two at a time, and the timer program's second timeout leaves a wider gap after the first
- Fishc dev's host serves with no idle or header timeout, so a connection it keeps outlasts a slow reload, and the thread sanitizer test gives the second task 30 s to start
- The dev reload test's server has no header timeout either, so a slow rebuild doesn't close the kept connection, and the git dependency tests get two minutes
- The signal listener program waits for each delivery's listener before sending the next, so a slow runner doesn't read the count early
- The profiler's sync test burns long enough to be sampled on a busy runner, and the async generator races leave a wider gap between their sleeps
- The dev reload test's server has no idle timeout, so a slow runner's rebuild doesn't close the kept connection, and the codes test has the time the learn test has
- The self-hosting checks pass on every runner
- The changelog lists commits without a conventional prefix under Changed, as squashed pull requests' subjects have none
- Fix the failing golden program and unit tests
- The unit suite passes again: Rust arguments keep constant union values, a concurrent unpack leaves another build's fresh copy alone, and tests read small strings through views (#342)
- The executor wakes workers only when none is looking for a task, and the run queues, timers and kqueue arming take less locking, raising HTTP throughput from 28,700 to 78,300 requests per second (#341)
- Fishc watch --check rechecks the program from the check it kept each time a file it read changes, printing the errors or a clean line and building nothing (#340)
- Fishc test --interpret runs each test in the comptime interpreter, linking a native build only for the tests it refuses, such as I/O, and marks each line with the way its test ran (#339)
- Fishc test --watch reruns only the test files that import a changed file, directly or through others (#338)
- Cache.fsh's split against one-module comparison of sampled programs runs as 16 tests, each building every 16th program one at a time, so the programs spread across the run's jobs (#337)
- The unit package compiles again: tests read the IR and std's split parts as lists, and fishc layout's tests keep IoError inside their helpers (#336)
- Fishc test <file> builds and runs only that file's tests, and a name filter builds only the files declaring a test it matches (#335)
- Shared build cache: FISH_SHARED_CACHE names a directory or HTTP store that objects missing locally are fetched from, checked against the SHA-256 stored beside them, and objects built here are written back to (#334)
- Fishc daemon: a process on a Unix socket in the cache directory that fishc build and fishc check hand plain builds to, rebuilding from what its last build kept (#333)
- Fishc watch takes the kept units and the last build's define uses over instead of copying them (#332)
- Size-tuned release builds: fishc build --release=size with -Oz, LTO, dead-code stripping and a stripped symbol table (#331)
- Dev builds go to LLVM unless --backend native or FISH_BACKEND=native chooses the native backend (#330)
- Profile-guided optimization: fishc build --pgo-instrument and --release --pgo <profile> (#329)
- Response.redirect without a default parameter, and goldens for the new forms (#327)
- Fast dev backend: IR units to arm64 Mach-O objects without clang (#326)
- Comma expressions in statements and for heads (#325)
- Instantiation expressions as values (#324)
- Methods and accessors in object literals, borrowing this as class methods do (#323)
- Response.redirect, Response.error and Request.clone (#322)
- For...in over object and dictionary keys (#321)
- Default type arguments on functions, classes, interfaces and aliases (#319)
- Function expressions as values (#318)
- ToString on numbers: radix digits as JavaScript prints them (#317)
- Router: 405 with Allow, automatic OPTIONS, trailing * routes and notFound (#316)
- End-of-run repairs: inferred borrows, std:durable, std:mcu, tests (#313)
- Reference-counted edition: shared objects per file (#311)
- Comptime file reads: [comptime] reads in fish.toml and std:comptime's readText and readBytes (#310)
- Microcontroller targets: Cortex-M4F and ESP32-C3 images with no runtime (#309)
- @durable async functions: each await recorded by std:durable so a run resumes after a crash (#308)
- Fishc build --target js: a checked program as a JavaScript module and its .d.ts (#307)
- Ownership inference: borrow modes for package-private functions (#305)
- Fishc build --mobile: iOS, Android and React Native modules from a file's exports (#304)
- Fishc dev: serve a program and swap in changed handlers, keeping connections and router state (#303)
- Workspaces: shared manifest and lock, commands across members, -p, publishing members (#301)
- Fishc --version, fishc help and --help for every command (#298)
- Repairs from the end-of-run suite: std:log quoting, throwing and untyped route handlers, test fixes (#296)
- Serverless and edge targets: a Router app as a Lambda bootstrap or an edge module (#295)
- Windows targets over MinGW: an IOCP reactor and SEH unwinding (#293)
- Paper-test study app: Rust programs beside their Fish translations, with an anonymous record of where people get stuck (#292)
- Hosted playground: check, explain, run and share Fish in a browser (#291)
- WebAssembly targets: wasm32-wasip1 modules and a browser loader (#290)
- Capability security for packages: dependencies state and are granted net, fs, ffi, unsafe and spawn (#285)
- Blocking-call detection: @blocking and W0004 for async functions that block their thread (#281)
- The formatter corpus lists elide.fsh and perfect.fsh, and an intersection with a type parameter, now accepted, runs (#279)
- Refcount elision for a local moved out by its last copy (#277)
- ConcurrentMap: a map sharded over RwLocks by its keys' hash (#276)
- Many-armed string switch and match entered by a perfect hash built while compiling (#273)
- Profile-guided optimization: fishc build --pgo-instrument and --release --pgo <profile> (#272)
- Lock-order checking in debug builds (#271)
- Each instance of a generic function checked per instance gets its own copy of the body
- Ignore the Antigravity agent files, .agent/ and GEMINI.md
- A computed key through a type parameter bound to a literal reads the literal; a placeholder instance's per-instance types go unreported
- A per-instance bound binds its parameter to the inferred type, and a definition needing per-instance types drops what its check reported
- Fishc learn: exercises that fail to compile until their ownership problem is fixed (#260)
- Fishc client writes a typed TypeScript client of a program's routes, and .d.ts for its types (#259)
- Fishc doc renders doc comments as HTML, and fishc test runs their examples (#258)
- A generic function checked per instance doesn't fail its calls with its definition's error
- Keyof bounds and T[K] over placeholders stand in while a call infers, each instance computing them
- Keyof and indexed access over a generic function's own type parameters, checked per instance
- Heap profiler: fishc build --heap-profile and fishc heap diff (#256)
- SIMD vector types (#255)
- Serve's restart option: SIGUSR2 hands the listener to a new copy of the program (#253)
- Property shrinking works in a program that declares its own Math, and the unit tests follow the new sources and flags (#246)
- Read the command line into a type with parseArgs<T>() (#244)
- Build Node and Bun addons with fishc build --addon (#243)
- Run a .fsh file directly as fishc <file>, so #!/usr/bin/env fishc scripts work (#240)
- C header import (#237)
- HTTP/2 in serve and fetch: ALPN, frames, HPACK and flow control (#236)
- C structs across FFI (#235)
- A program importing postgres keeps std's HTTP library (#228)
- A package's interface referring to itself is compared once, not followed without end (#227)
- A Number predicate on a number narrowed from a wider union converts whichever number it holds (#226)
- A generic class's instance reads the futures and generators its callees compile to (#225)
- The unit tests' peers are Fish programs, OpenSSL and curl, not Node or Bun (#211)
- The unit tests read Node's and Bun's answers from recordings (#209)

## 0.1.3 - 2026-11-24

Nothing a user would notice changed.

## 0.1.2 - 2026-11-24

### Added

- Tracing, with a span per request from serve and spans in user code, exported as OTLP JSON (#181)
- A std sqlite module over the system's SQLite, linked only when used (#179)
- Using and await using declarations, disposing a value where its scope ends (#178)
- Task groups, whose tasks can't outlive the await that runs them (#177)
- Router handlers that say their types, and fishc openapi (#176)
- Fishc explain-borrows annotates a file with its moves and loans (#173)

### Fixed

- A narrowed field held in a block is lent as the block, not as the place holding its pointer (#187)
- The instance `shed` empties is not named like a tree node (#186)

### Faster

- An instance made with placeholder types is checked only when a caller needs what its body tells (#185)
- Codegen holds the module's text once (#184)
- A plain build's instance tables keep a value per node id, not a site or a copy of the node (#183)
- A body's tree is written once, and an instance that lowers more is compiled from its own copy (#180)
- A release build over 64 MiB of IR is compiled a file at a time (#175)
- A plain build empties the tables of instances it never compiles as each one's check ends (#174)

## 0.1.1 - 2026-11-23

### Added

- Read what fishc holds live as a stage ends (#164)
- Install fishc from a release with one curl command
- FISH_MEM=1 prints what fishc holds as each stage ends
- Stage 0 as a released fishc, with scripts/promote.fsh

### Fixed

- Link fishc into a directory already on PATH when installing
- FISH_MEM reads memory through POSIX rather than a new runtime function
- A release's fishc is built at the fixed path its commit unpacks to

### Faster

- A plain build drops the checked program before clang runs (#171)
- An instance is found by a number for each binding's type key, not by the keys written out (#170)
- An instance takes its body's id without cloning the body (#169)
- A field naming an object or union of objects of its own group of aliases is stored behind a pointer (#168)
- Codegen empties what the check recorded of each expression before it assembles the module (#167)
- The checked program and its IR are taken from a call, not unwrapped from a local (#166)
- An importer holds a handle to the module it names, not a copy of it (#165)
- Calls and coercions keep each expression's site, not a copy of it
- A jump's target is kept by id and span, and FISH_MEM counts the checker's tables
- An instance's types table keeps each expression's site, not a copy of it

## 0.1.0 - 2026-11-22

The first release.
