<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme-header-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/readme-header-light.svg">
    <img alt="Fish — TypeScript syntax. Rust ownership. Native binaries." src="assets/readme-header-light.svg" width="100%">
  </picture>
</p>

Fish (`.fsh`) is a memory-safe language that compiles to native binaries. Its syntax is
TypeScript's, and its semantics are Rust's: ownership and borrowing, no garbage collector, no
`null`. It's aimed at TypeScript developers who want one fast binary instead of a Node or Bun
backend, and HTTP services are the first target.

```ts
class Account {
  owner: string = ""
  balance: i64 = 0

  deposit(this: Mut<this>, amount: i64) {
    this.balance += amount
  }
}

enum Event { Deposit(i64), Close }

function describe(a: Ref<Account>): string {
  return `${a.owner}: ${a.balance}`
}

function main() {
  let account: Account = { owner: "ada", balance: 0 }
  const events = [Event.Deposit(40), Event.Deposit(2), Event.Close]
  for (const e of events) {
    match (e) {
      case Deposit(n) => account.deposit(n),
      case Close => console.log("closing", describe(account)),
    }
  }
}
```

Ownership errors read in TypeScript terms:

```
main.fsh:6:15: error[E0201]: 'account.balance' can't be used here because 'account' was moved
 6 |   console.log(account.balance)
   |               ^^^^^^^^^^^^^^^
main.fsh:5:9: note: 'account' moved here: passing it to 'close' hands it over, as if 'close' kept it; pass 'account.clone()' to keep a copy
```

Every error has a code, and `fishc explain E0201` says what it means, what TypeScript would
have done, and how to fix it.

## Status

Fish is pre-release and built by one person. This repository holds the compiler, `fishc`,
written in Fish and built by an earlier `fishc`. It parses Fish, checks types and borrows, emits
LLVM IR as text, and links it with clang into a native executable.

Working today:
- classes, structural types, interfaces, generics, enums with data, `match`, pipes (`x |> f(%)`)
- `Ref<T>`, `Mut<T>`, `Own<T>`, explicit lifetimes, moves, and `Dyn<T>`
- `throws` clauses and error propagation
- `async`/`await` on a multithreaded runtime, `spawn`, `shared<T>`, `Atomic`, `Lock`, `Cell`
- comptime, macros and decorators
- typed JSON, regular expressions, TCP and HTTP, modules, and C FFI behind `unsafe`
- generators with lazy iterator helpers (`map`, `filter`, `take`, ...)
- npm packages, Rust crates and `.d.ts` declarations
- `fishc test` with in-file `test()` blocks, `fishc fmt`, the package manager, the migration
  lint and `fishc survey`
- `fishc lsp` and a VS Code extension, with hover, go to definition, references, call hierarchy, go to implementation, completion and
  formatting

Designed but not built yet: the `@route` registry, lazy iterators over arrays (`arr.iter()`), and
operator-overloading traits.

## Installing

```sh
curl -fsSL https://raw.githubusercontent.com/fishlang-dev/fish/main/install.sh | sh
```

This downloads the latest release for your machine, checks its sha256, unpacks it under `~/.fishc`,
links `fishc` into `~/.local/bin`, adds that to `PATH` in your shell's startup file, and builds a
hello world to check it works. Releases are built for macOS and Linux, on x86-64 and ARM64. `fishc`
needs clang 15 or newer (`xcode-select --install` on macOS). `FISHC_VERSION=0.1.0` picks a release,
and `FISHC_NO_MODIFY_PATH=1` leaves your startup file alone. To uninstall, `rm -rf ~/.fishc
~/.local/bin/fishc`.

Or with Homebrew, from this repository's formula, named `fishc` so it never clashes with the fish
shell's:

```sh
brew tap fishlang-dev/fish https://github.com/fishlang-dev/fish
brew install fishc
```

`brew upgrade fishc` moves it to a new release, and `fishc upgrade` leaves a Homebrew install to it.

A package can pin the release it builds with: `toolchain = "0.1.5"` under `[package]` in
`fish.toml`. Any installed `fishc` run inside the package then runs that release in its place,
downloading it under `~/.fishc` and checking its sha256 the first time, and leaving the global
`fishc` link alone.

In GitHub Actions, the `setup-fish` action in this repository installs a release and a clang 15 or
newer and puts both on `PATH`, caching the download:

```yaml
- uses: fishlang-dev/fish/setup-fish@main
  with:
    version: latest # or a release, as in 0.1.4
    clang: true     # find clang 15 or newer, installing it with apt on Linux if there is none
    cache: true
- run: fishc build main.fsh -o main && ./main
```

The `survey-fish` action, for a TypeScript project being ported, comments on each pull request how
`fishc survey`'s grade, score and blocked lines changed against the base commit, editing its own
comment as the pull request moves. It needs fishc 0.1.5 or newer from `setup-fish` first:

```yaml
on: pull_request
permissions:
  contents: read
  pull-requests: write
jobs:
  survey:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: fishlang-dev/fish/setup-fish@main
        with:
          clang: false       # a survey builds nothing
      - uses: fishlang-dev/fish/survey-fish@main
        with:
          path: .            # the project, from the repository's root
          fail-on-worse: false # true fails the check when the grade, score or rejected constructs get worse
```

A pull request from a fork gets a read-only token, so the comment is skipped with a warning and the
report is in the job's summary.

## Quickstart

Check that the machine is ready, then make a package and run it:

```sh
fishc doctor          # clang, the linker and each target, with how to fix what's missing
fishc new hello
cd hello
fishc run             # prints: Hello from hello!
```

`fishc new` writes `fish.toml` and `src/main.fsh`. `fishc init` makes a package in the directory
it runs in; beside a `package.json` it takes that package's name and version, and notes each
dependency in `fish.toml` with what replaces it in Fish, listing those with no counterpart. A
program starts at `main`:

```ts
function main() {
  const names = ["ada", "grace"]
  for (const name of names) console.log(`hello, ${name}`)
}
```

A small HTTP server, with `Router`, `Request`, `Response` and `serve` from std:

```ts
async function main(): Promise<void> throws IoError {
  let app = new Router()
  app.get("/", async (_req) => new Response("hello from Fish\n"))
  app.get("/hello/:name", async (req) => new Response(`hello, ${req.param("name")}\n`))
  const server = await serve({ port: 8080 }, app.handler())
  await server.finished
}
```

```sh
fishc build server.fsh -o server --release
./server &
curl localhost:8080/hello/ada    # hello, ada
```

`examples/` holds small programs to start from, each a package of its own that the unit tests
build and run: `hello`, `wordcount` (standard input), `search` (arguments and files) and `greeter`
(an HTTP service). The [design doc](https://claude.ai/code/artifact/f1446df3-4947-4955-8ef3-ea443fe6a719) is the source of
truth for the language: what each feature means and why.

## Building fishc

You need clang 15 or newer, on Linux or macOS (x86-64 or ARM64). `fishc` is built by stage 0,
an earlier `fishc` that `stage0.toml` pins by commit and checksum, kept in `~/.cache/fish`.

With a `fishc` already:

```sh
fishc run scripts/build.fsh
```

With none: this downloads the release `stage0.toml` pins for your machine, checks its sha256, and
builds `fishc` with it. It needs curl and git.

```sh
sh scripts/bootstrap.sh
```

Either way `fishc` is written to `build/fishc`, and `-o <path>` puts it elsewhere.

## Building a program

```sh
build/fishc build hello.fsh -o hello
./hello
```

`fishc build` also takes `--release`, `--panic=abort`, `--link <library>`, `--lib[=static|shared]`
(a C library, with a header) and `--emit-llvm`. `--emit-ast` prints a file's parsed tree and
`--emit-types` each of its expressions with its checked type. A package whose C functions come from
a library names it in its `fish.toml`, as `links = ["sqlite3"]` under `[package]`, and every program
built from it links that library with no `--link`.

The first build compiles the `Math` runtime once into `~/.cache/fish` (or `$FISH_CACHE_DIR`).
Its functions are correctly rounded, so a program prints the same numbers on every platform.
`fishc cache` shows how many compiled objects that cache holds and their size, and `fishc cache clean`
removes them; a clean refuses while a build, `fishc watch` or the daemon is using the cache.

`FISH_SHARED_CACHE` shares compiled objects between machines: a directory, or an `http://` or
`https://` base URL answering GET and PUT. An object the local cache lacks is fetched from it and
used only if it matches the SHA-256 stored beside it (`<name>.sha256`); an object built here is
written back.

## Docker

`docker/builder.Dockerfile` is a builder image: a released Linux `fishc` installed by
`install.sh`, clang, lld, and a musl sysroot in `FISH_SYSROOT` for static binaries, on
linux/arm64 or linux/amd64. `docker/example` builds an HTTP service in it with `--release --static`
and ships the binary alone in `FROM scratch`:

```sh
docker build -f docker/builder.Dockerfile -t fishc-builder .
docker build -t fish-server docker/example
docker run --rm -p 8080:8080 fish-server
curl localhost:8080/hello/ada    # hello, ada
```

`--build-arg FISHC_VERSION=<version>` picks the release the builder installs.

## Tests

```sh
build/fishc run tests/run.fsh -- --fishc "$PWD/build/fishc"    # every program in tests/programs
cd tests/unit && FISHC="$PWD/../../build/fishc" ../../build/fishc test --release   # unit tests
```

Each program in `tests/programs` states what it expects in comments: `// expect:` for output,
and `// error:` or `// panic:` for a failure, which the golden runner, `tests/run.fsh`, checks.

## Layout

| Path | What it holds |
| --- | --- |
| `src/main.fsh` | the `fishc` command |
| `src/parser.fsh`, `src/check.fsh`, `src/values.fsh`, `src/moves.fsh` | parsing, type checking, and the borrow checker |
| `src/codegen.fsh` | LLVM IR generation |
| `src/native.fsh` | the C half of the runtime: allocation, strings, tasks, I/O |
| `src/runtime/math.cpp`, `vendor/` | the correctly rounded `Math` functions (see `vendor/README.md`) |
| `tests/programs` | the `.fsh` test programs |
| `tests/unit` | the unit tests, run by `fishc test` |
| `stage0.toml`, `scripts/build.fsh`, `scripts/bootstrap.sh` | building `fishc` with stage 0 |

## Licence

Fish is dual-licensed under either of

- the MIT licence ([LICENSE-MIT](LICENSE-MIT)), or
- the Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE)),

at your option. Unless you say otherwise, any contribution you submit for inclusion is
dual-licensed in the same way, with no additional terms or conditions.

The vendored code in `vendor/` keeps its own licences: Apache-2.0 WITH LLVM-exception for LLVM
libc, and MIT for CORE-MATH.
