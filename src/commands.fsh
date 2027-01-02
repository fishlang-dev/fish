import { nearest } from "./suggest.fsh";

// fishc's version and its commands: what `--version`, `fishc help` and every usage error print.
// scripts/release.fsh sets VERSION to fish.toml's version when it cuts a release.
export const VERSION = "0.1.5";

export type Command = { name: string; summary: string; usage: string[] };

// In the order `fishc help` lists them. Each usage line is printed as written.
export const COMMANDS: Command[] = [
  {
    name: "build",
    summary:
      "compile a program, a library, a unikernel image, a desktop app, a WebAssembly UI bundle, a Node addon, a Python module, a Postgres extension or a mobile module",
    usage: [
      "fishc build [<file.fsh>] [-p <member>] [-o <out>] [--release[=size]] [--lto[=thin|off]] [--opt=0|1|2|3|s|z] [--target-cpu native|<cpu>] [--overflow-checks] [--verify-contracts] [-g] [--locked] [--offline] [--panic=unwind|abort] [--link <library>]... [--prebuilt <file.fshabi.json>]... [--lib[=static|shared|prebuilt|prebuilt-shared]] [--target <triple>] [--sysroot <dir>] [--arena <bytes>] [--static [--dockerfile [--expose <port>]... [--ca-certs]]] [--leaks | --copies] [--sim] [--timings[=functions]] [--error-format human|github] [--explain] [--emit-llvm | --emit-bc | --emit-asm | --emit-obj | --emit-c | --emit-ptx | --emit-spirv] [--emit-unit-manifest <path>] [--sbom] [--sign [<key>] [--sign-out <path>]] [--attest [<path>] [--sign-key <key>]] [--json] [--deny-warnings] [--check-all] [--sandbox [--allow-cap <cap>]...] [--profile] [--heap-profile] [--trace-runtime] [--fn-reach] [--sanitize address|thread|undefined|memory|ownership] [--allocator mimalloc|jemalloc|fish] [--pgo-instrument | --pgo <profile>... | --pgo-from <pprof>] [--linker system|lld|mold|fish] [--backend native|llvm] [--runtime-unit <unit|all>=<c|fish>]... [--timings-json <path>] [--all-errors] [--comptime-steps <n>] [--comptime-depth <n>] [--move-workers <n>] [--check-workers <n>] [--trace-comptime [--trace-format tree|json] [--trace-filter <name>]] [--flag <name>[=<value>]]...",
      "fishc build --app [<file.fsh>] [-o <dir>] [--release] [-g]",
      "fishc build --wasm-ui <file.fsh> [-o <dir>] [--release[=size]] [-g] [--sysroot <dir>]",
      "fishc build --islands <file.fsh> [-o <dir>] [--release]",
      "fishc build --addon <file.fsh> [-o <out.node>] [--release] [-g]",
      "fishc build --addon <file.fsh> --cache [--release]",
      "fishc build --npm [<file.fsh>] [-o <dir>] [--release] [-g] [--npm-name <name>] [--npm-version <version>] [--npm-platform-pkg]",
      "fishc build --python <file.fsh> [-o <name.abi3.so>] [--release] [-g]",
      "fishc build --pg-extension <file.fsh> [-o <dir>] [--release] [-g]",
      "fishc build --emit-ast|--emit-types <file.fsh>",
      "fishc build --mobile ios|android|react-native <file.fsh> [-o <dir>] [--release] [-g] [--sysroot <ndk>]",
    ],
  },
  {
    name: "check",
    summary:
      "check a program without building it, check a TypeScript project for type errors alone, or check each file of a package against a baseline",
    usage: [
      "fishc check [<file.fsh>] [-p <member>] [--json] [--effects] [--deny-warnings] [--check-all] [--verify-contracts] [--sandbox [--allow-cap <cap>]...] [--portable] [--offline] [--timings[=functions]] [--timings-json <path>] [--no-check-cache] [--runtime-unit <unit|all>=<c|fish>]... [--all-errors] [--comptime-steps <n>] [--comptime-depth <n>] [--move-workers <n>] [--check-workers <n>] [--flag <name>[=<value>]]...",
      "fishc check --ts [<file.ts|dir>] [--json]",
      "fishc check --files [<dir>] [--update]",
    ],
  },
  {
    name: "run",
    summary: "build a program and run it, or run a script fish.toml names",
    usage: [
      "fishc run [<file.fsh>] [--interpret] [--release] [--overflow-checks] [--verify-contracts] [-g] [--offline] [--leaks] [--check-all] [--sandbox [--allow-cap <cap>]...] [--profile] [--heap-profile] [--trace-runtime] [--linker system|lld|mold|fish] [--backend native|llvm] [--runtime-unit <unit|all>=<c|fish>]... [--timings[=functions]] [--timings-json <path>] [--all-errors] [--comptime-steps <n>] [--comptime-depth <n>] [--move-workers <n>] [--flag <name>[=<value>]]... [-- <args>...]",
      "fishc run -e '<code>' [-- <args>...]",
      "fishc run <script> [<args>...]",
    ],
  },
  {
    name: "debug",
    summary:
      "open a program, a running process, or a core dump in lldb, showing Fish values",
    usage: [
      "fishc debug [<file.fsh>] [--release] [--offline] [--locked] [-- <args>...]",
      "fishc debug --attach <pid> [--symbols <dir>]",
      "fishc debug --core <file> <binary> [--symbols <dir>]",
    ],
  },
  {
    name: "watch",
    summary: "rebuild and rerun a program whenever its files change",
    usage: [
      "fishc watch [<file.fsh>] [--release] [-g] [--leaks] [--check-all] [--profile] [--heap-profile] [--trace-runtime] [--timings[=functions]] [--clear] [--debounce <ms>] [--verify] [--all-errors] [--watch <path>]... [--flag <name>[=<value>]]... [-- <args>...]",
      "fishc watch [<file.fsh>] --check [--timings[=functions]] [--all-errors]",
    ],
  },
  {
    name: "dev",
    summary:
      "serve a program, swapping in its changed handlers while connections and state stay",
    usage: ["fishc dev [<file.fsh>] [--locked]"],
  },
  {
    name: "repl",
    summary: "try lines of Fish one at a time",
    usage: ["fishc repl"],
  },
  {
    name: "jupyter",
    summary:
      "run a Jupyter kernel for Fish notebooks, or install its kernelspec",
    usage: ["fishc jupyter <connection-file>", "fishc jupyter install"],
  },
  {
    name: "new",
    summary: "make a package in a new directory",
    usage: ["fishc new <name> [--lib] [--template api|cli|worker|lib]"],
  },
  {
    name: "init",
    summary: "make a package in this directory",
    usage: ["fishc init [<name>] [--lib] [--template api|cli|worker|lib]"],
  },
  {
    name: "add",
    summary:
      "add a dependency from the registry, a path or git, or a Rust crate from crates.io",
    usage: [
      "fishc add <name>[@<range>] [-p <member>]",
      "fishc add --rust <crate>[@<version>] [-p <member>]",
      "fishc add [<name>] --path <dir> [-p <member>]",
      "fishc add [<name>] --git <url> [--rev <commit>] [-p <member>]",
    ],
  },
  {
    name: "remove",
    summary: "remove a dependency from the manifest and the lockfile",
    usage: ["fishc remove <name> [-p <member>]"],
  },
  {
    name: "update",
    summary:
      "move dependencies to the newest versions their ranges allow, saying what changed",
    usage: ["fishc update [<name>] [--dry-run]"],
  },
  {
    name: "vendor",
    summary:
      "copy every Fish, npm and Rust dependency in fish.lock into a local directory, or check that it matches fish.lock",
    usage: ["fishc vendor [--dir <path>] [--check]"],
  },
  {
    name: "search",
    summary: "find registry packages by name and description",
    usage: ["fishc search <query>... [--limit <n>]"],
  },
  {
    name: "info",
    summary: "show a package's versions, its dependencies and which use unsafe",
    usage: ["fishc info <name>"],
  },
  {
    name: "outdated",
    summary:
      "list dependencies with newer versions, within their range and beyond it",
    usage: ["fishc outdated"],
  },
  {
    name: "tree",
    summary: "print the resolved dependency graph",
    usage: ["fishc tree"],
  },
  {
    name: "why",
    summary: "show which packages bring a dependency into the graph",
    usage: ["fishc why <name>"],
  },
  {
    name: "yank",
    summary: "mark a published version yanked, so new resolutions pass it by",
    usage: ["fishc yank <name>@<version> [--submit [--fork <url>] [--yes]]"],
  },
  {
    name: "audit",
    summary:
      "list security advisories for fish.lock and node_modules, fix vulnerable Fish packages, or verify a signed SLSA provenance statement",
    usage: [
      "fishc audit [--offline] [--fix [--dry-run]]",
      "fishc audit --provenance <file.provenance.json> [--artifact <path>] [--verify-key <key>]",
    ],
  },
  {
    name: "audit-unsafe",
    summary:
      "list the unsafe code, C calls and capabilities in a program and its dependencies, and what changed since the last fish.lock",
    usage: [
      "fishc audit-unsafe [<file.fsh>] [--since <fish.lock>] [--offline] [--locked]",
    ],
  },
  {
    name: "capabilities",
    summary:
      "list the network, file, FFI, unsafe and process capabilities a program and each dependency reach, or what changed since a saved report",
    usage: ["fishc capabilities [<file.fsh>] [--json] [--since <report.json>]"],
  },
  {
    name: "licenses",
    summary:
      "list each dependency's license and check it against [licenses] allow in fish.toml",
    usage: ["fishc licenses [<dir>] [--json] [--check]"],
  },
  {
    name: "boundaries",
    summary:
      "inspect the resolved module import graph and check [boundaries] rules in fish.toml",
    usage: ["fishc boundaries [<file.fsh>] [--json] [--locked] [--offline]"],
  },
  {
    name: "package-graph",
    summary:
      "inspect the compiler's 5-package split graph and emit a workspace package plan",
    usage: ["fishc package-graph [<src-dir>] [--json] [--emit-plan]"],
  },
  {
    name: "publish",
    summary: "pack a package and submit it to the registry",
    usage: [
      "fishc publish [-p <member>] [--dry-run] [--allow-dirty] [--attest [<path>]] [--sign-key <key>] [--submit [--fork <url>] [--yes]]",
    ],
  },
  {
    name: "login",
    summary: "save an authentication token for a registry",
    usage: ["fishc login [<registry>] [--token <token>] [--no-keychain]"],
  },
  {
    name: "logout",
    summary: "remove a saved authentication token for a registry",
    usage: ["fishc logout [<registry>] [--no-keychain]"],
  },
  {
    name: "dist",
    summary:
      "build release binaries for the targets fish.toml lists, each packed as a .tar.gz with its sha256",
    usage: ["fishc dist [-p <member>] [-o <dir>] [--locked] [--offline]"],
  },
  {
    name: "fmt",
    summary: "format Fish source",
    usage: [
      "fishc fmt [<path>...] [-p <member>] [--check] [--diff] [--exclude <glob>]...",
      "fishc fmt - [--check] [--diff]",
      "fishc fmt <file>|- --range <start>:<end> [--check]",
    ],
  },
  {
    name: "lint",
    summary:
      "report TypeScript habits that mean something else in Fish, needless clones and borrows, and ownership hazards in plain TypeScript",
    usage: [
      "fishc lint [<path>...] [--fix [--diff]] [--rule <id>]... [--json]",
      "fishc lint --ownership [<path>...] [--json]",
      "fishc lint --list",
      "fishc lint --explain <rule>",
    ],
  },
  {
    name: "fix",
    summary:
      "apply the fixes the compiler suggests for borrow, move and mutability errors, or remove needless clones",
    usage: ["fishc fix [<file.fsh>] [--clones] [--dry-run] [--check]"],
  },
  {
    name: "reduce",
    summary:
      "shrink a program that makes fishc fail inside itself to a small test program failing the same way",
    usage: ["fishc reduce <file.fsh> [-o <out.fsh>]"],
  },
  {
    name: "test",
    summary: "run a package's test blocks",
    usage: [
      "fishc test [<file> | <filter>] [-p <member>] [--release] [--offline] [--timeout <ms>] [--jobs <n>] [--shard <i>/<n>] [--repeat <n>] [--failed] [--fail-on-skip] [--bail] [--shuffle] [-u | --update] [--no-doc] [--no-cache] [--check-all] [--link-units <manifest>] [--seed <n>] [--sim [--seed <n>] [--seeds <count>]] [--show-output] [--reporter junit|json|github] [--since <commit>] [--comptime-steps <n>] [--comptime-depth <n>] [--move-workers <n>] [--runtime-unit <unit|all>=<c|fish>]... [--target <triple> [--sysroot <dir>]] [--watch [--live] | --live | --interpret | --check-unsafe | --coverage [--coverage-reporter text|lcov] [--min <percent>] | --mutate]",
      "fishc test [<file> | <filter>] -g -o <out> [--release]",
      "fishc test [<file> | <filter>] --list [--shard <i>/<n>] [--no-doc]",
    ],
  },
  {
    name: "bench",
    summary: "time a package's bench blocks",
    usage: [
      "fishc bench [<file.fsh>] [<filter>] [--list] [--debug] [--save [<name>]] [--compare [<name>]] [--fail-above <percent>]",
    ],
  },
  {
    name: "bisect",
    summary:
      "bisect a benchmark or budget regression across git commits with confidence bounds",
    usage: [
      "fishc bisect --bench --good <rev> --bad <rev> [--cmd <command> | --bench-name <name>] [--runs <n>] [--threshold <pct>] [--confidence <pct>] [--json]",
    ],
  },
  {
    name: "fuzz",
    summary:
      "run a package's fuzz blocks, or send its routes requests made from their types",
    usage: [
      "fishc fuzz [<file.fsh>] [<filter>] [--runs <n>] [--max-time <sec>] [--corpus <dir>] [--artifacts <dir>] [--replay <file>] [--no-asan] [--list]",
      "fishc fuzz routes [<file.fsh>] [--runs <n>] [--seed <n>]",
    ],
  },
  {
    name: "survey",
    summary: "grade how much of a TypeScript project ports to Fish",
    usage: [
      "fishc survey <dir> [--compare <old.json> [--fail-on-worse]] [--format text|md|json] [--json] [--exclude <glob>]...",
      "fishc survey <dir> --html [-o <out.html>] [--exclude <glob>]...",
      "fishc survey --compare <old.json> <new.json> [--fail-on-worse] [--format text|md|json] [--json]",
      "fishc survey <dir> --files [--json] [--exclude <glob>]...",
      "fishc survey [<dir>] --profile <cpu.cpuprofile> [--json]",
      "fishc survey <dir> --try [--json]",
      "fishc survey <dir> --ownership [--json]",
      "fishc survey --rank <dir>... [--try] [--self <dir>] [--plan <build-plan.md>] [--json] [--exclude <glob>]...",
      "fishc survey --node-std [<dir>] [--module <name>]... [--all] [--json]",
      "fishc survey --deps [<dir>] [--all] [--json]",
      "fishc survey --check-rules --plan <build-plan.md> [--json]",
    ],
  },
  {
    name: "port",
    summary:
      "write a Fish skeleton of a TypeScript project, or its Jest, Vitest and bun:test suites as Fish tests, todo() where the checker refuses a body; converge todo() bodies with the auto-fixer; check equivalence of ported pure functions against Bun; or port a C file as unsafe Fish, checked against its C tests",
    usage: [
      "fishc port --skeleton <dir> [-o <out>]",
      "fishc port --tests <dir> [-o <out>]",
      "fishc port --skeleton --tests <dir> [-o <out>]",
      "fishc port --converge <dir> [-o <out>] [--max-steps <n>]",
      "fishc port --skeleton --converge <dir> [-o <out>] [--max-steps <n>]",
      "fishc port --tests --converge <dir> [-o <out>] [--max-steps <n>]",
      "fishc port --equiv <dir> [-o <out>] [--samples <n>] [--seed <n>]",
      "fishc port --converge --equiv <dir> [-o <out>] [--max-steps <n>] [--samples <n>] [--seed <n>]",
      "fishc port --from-c <lib.c> [-o <out.fsh>] [--compare <test.c>] [-- <clang flags>...]",
    ],
  },
  {
    name: "compare",
    summary:
      "run a TypeScript program under Bun and its Fish port alike, comparing output, exit code, and with --time, wall time and peak memory",
    usage: [
      "fishc compare <original.ts> <port.fsh> [--time [--runs <n>]] [--release] [--json] [-- <args>...]",
    ],
  },
  {
    name: "unused",
    summary:
      "list a package's files, exports and dependencies its entry points never reach",
    usage: ["fishc unused [<dir>] [--json]"],
  },
  {
    name: "explain",
    summary: "explain an error code",
    usage: ["fishc explain [<code>]"],
  },
  {
    name: "explore",
    summary:
      "serve a page linking a file's source, LLVM IR and assembly, with moves, loans and drops marked",
    usage: [
      "fishc explore <file.fsh> [--port <n>] [--release] [--out <page.html>]",
    ],
  },
  {
    name: "ownership-diff",
    summary:
      "show the ownership changes between two commits: borrow modes, clones, new moves",
    usage: ["fishc ownership-diff <base> <head> [<file.fsh>] [--json]"],
  },
  {
    name: "review",
    summary:
      "summarize exported API changes, newly moving parameters, new unsafe blocks and C calls, capabilities gained, and new hidden copies between two commits",
    usage: [
      "fishc review <base>..<head> [<file.fsh>] [--markdown | --md] [--json]",
      "fishc review <base> [<file.fsh>] [--markdown | --md] [--json]",
    ],
  },
  {
    name: "merge-driver",
    summary:
      "semantic 3-way git merge driver for .fsh files, merging imports, declarations and object-literal entries",
    usage: [
      "fishc merge-driver <base> <ours> <theirs> [--label-ours <label>] [--label-theirs <label>] [--marker-size <n>] [--check]",
      "fishc merge-driver --install",
      "fishc merge-driver --print-config",
    ],
  },
  {
    name: "explain-borrows",
    summary: "show where ownership moves and lends values, line by line",
    usage: [
      "fishc explain-borrows <file.fsh> [--fn <name> | --line <start>[-<end>]] [--json | --html]",
    ],
  },
  {
    name: "learn",
    summary: "work through the exercises that teach Fish",
    usage: ["fishc learn [hint] [--check]"],
  },
  {
    name: "doc",
    summary: "write HTML documentation for a package",
    usage: ["fishc doc [<file.fsh>] [-o <dir>]"],
  },
  {
    name: "openapi",
    summary:
      "write the OpenAPI document of a program's routes, diff two documents, or write a server's stubs from one",
    usage: [
      "fishc openapi <file.fsh> [--pretty] [--title <title>] [--version <version>] [--strict] [-o <out>] [--diff <baseline.json>]",
      "fishc openapi diff <old> <new> [--json]",
      "fishc openapi import <api.yaml|api.json> [-o <out.fsh>]",
    ],
  },
  {
    name: "trace-to-test",
    summary: "write a test file replaying the requests an OTLP trace recorded",
    usage: [
      "fishc trace-to-test <trace.json> [--app <file.fsh>[:<function>]] [-o <test.fsh>]",
    ],
  },
  {
    name: "schema",
    summary:
      "write the JSON Schema of a type, Fish types from one, or a .proto file from gRPC services",
    usage: [
      "fishc schema <file.fsh> <TypeName> [--pretty] [-o <out>]",
      "fishc schema import <file.json> [-o <out.fsh>] [--name <TypeName>]",
      "fishc schema proto <file.fsh> [-o <out.proto>] [--package <pkg>] [--previous <old.proto>]",
    ],
  },
  {
    name: "eval",
    summary:
      "compute a configuration file's default export while compiling and print it as JSON, YAML or TOML",
    usage: [
      "fishc eval <file.fsh> [--format json|yaml|toml] [-o <out>] [--comptime-steps <n>]",
    ],
  },
  {
    name: "env",
    summary:
      "list environment variables named by loadEnv<T>() types and process.env reads, or check .env.example",
    usage: [
      "fishc env <file.fsh> [--format text|json|dotenv] [--json] [--out <path> | -o <path>] [--check [<path>]]",
    ],
  },
  {
    name: "deploy",
    summary:
      "generate Kubernetes YAML or Terraform HCL derived from a program's ports, config types, migrations and routes",
    usage: [
      "fishc deploy --emit k8s|terraform [--out <dir> | -o <dir>] [--name <app>] [--image <ref>] [--namespace <ns>] [--replicas <n>] [<entry>]",
    ],
  },
  {
    name: "load",
    summary:
      "load-test with virtual users, ramping stages, checks and thresholds, as k6 runs a scenario",
    usage: ["fishc load <scenario.fsh> [--json <path>]"],
  },
  {
    name: "proxy",
    summary:
      "serve a program's routes and forward every other request to the service it replaces",
    usage: ["fishc proxy [<file.fsh>] --fallback <url> [--shadow]"],
  },
  {
    name: "mock",
    summary:
      "serve made-up answers for a program's routes or an OpenAPI document",
    usage: ["fishc mock <file.fsh|spec.json> [--port <n>] [--seed <n>]"],
  },
  {
    name: "routes",
    summary:
      "list the routes a program's routers serve, in the order each tries them",
    usage: ["fishc routes <file.fsh>"],
  },
  {
    name: "client",
    summary: "write a TypeScript client for a program's routes",
    usage: [
      "fishc client <file.fsh> [-o <out.ts>]",
      "fishc client --types <file.fsh> [-o <out.d.ts>]",
      "fishc client",
    ],
  },
  {
    name: "site",
    summary:
      "render a site's Markdown pages through its JSX layout, or serve it reloading as it changes",
    usage: [
      "fishc site build [<dir>] [-o <out>]",
      "fishc site serve [<dir>] [-o <out>] [--port <n>]",
    ],
  },
  {
    name: "db",
    summary:
      "write Fish types for a database's tables, the SQL migrating one set of tables to another, plan a program's sql queries with EXPLAIN, or apply a directory's SQL migrations",
    usage: [
      "fishc db pull <postgres-url | sqlite-file> [-o <out.fsh>]",
      "fishc db diff <from> <to> [--dialect postgres|sqlite] [-o <out.sql>]",
      "fishc db check <file.fsh> [--url <postgres url>] [--strict]",
      "fishc db migrate <url> [--dir <dir>] [--status] [--dry-run] [--yes]",
    ],
  },
  {
    name: "durable",
    summary:
      "list, inspect, retry and cancel workflows recorded in std:durable's SQLite journal",
    usage: [
      "fishc durable list <db> [--status <status>] [--json]",
      "fishc durable show <db> <id> [--json]",
      "fishc durable retry <db> <id> [--force] [--json]",
      "fishc durable cancel <db> <id> [--reason <text>] [--json]",
    ],
  },
  {
    name: "i18n",
    summary:
      "write each locale's missing std:i18n message keys into its catalog, marked for translation",
    usage: ["fishc i18n extract [<file.fsh>] [--dry-run] [--json]"],
  },
  {
    name: "wit",
    summary:
      "print the WIT a wasm32-wasip2 build of a file exports and imports",
    usage: ["fishc wit <file.fsh>"],
  },
  {
    name: "bind",
    summary: "write Fish declarations for a C header or a Rust crate",
    usage: [
      "fishc bind c <header.h> [-o <out.fsh>] [-- <clang flags>...]",
      "fishc bind rust <crate> [-o <out.fsh>]",
    ],
  },
  {
    name: "bloat",
    summary: "list a program's functions and generic instances by code size",
    usage: [
      "fishc bloat <file.fsh> [--release] [--top <n>] [--why] [--json]",
      "fishc bloat <binary> [--top <n>] [--json]",
      "fishc bloat --diff <before.json> <after.json> [--top <n>]",
    ],
  },
  {
    name: "allocs",
    summary: "list where a program allocates on the heap, by function",
    usage: [
      "fishc allocs <file.fsh> [--release] [--top <n>] [--json]",
      "fishc allocs --diff <before.json> <after.json> [--top <n>]",
    ],
  },
  {
    name: "sandbox",
    summary: "write an OS sandbox profile allowing only what a program uses",
    usage: [
      "fishc sandbox <file.fsh> [--os macos|linux] [-o <profile>]",
      "fishc sandbox --learn [--os macos|linux] [-o <profile>] -- <program> [args...]",
    ],
  },
  {
    name: "layout",
    summary: "print a type's size, alignment and field offsets",
    usage: ["fishc layout <file.fsh> <type> [--json]"],
  },
  {
    name: "demangle",
    summary: "rewrite the compiler's symbols in a tool's output as Fish names",
    usage: ["fishc demangle [<binary>] [--names <file.fshnames>]"],
  },
  {
    name: "crash",
    summary:
      "resolve a crash report's backtrace to Fish function names and source lines",
    usage: [
      "fishc crash <report> [--symbols <dir>] [--binary <path>] [--json]",
    ],
  },
  {
    name: "heap",
    summary: "compare two heap profiles",
    usage: ["fishc heap diff <before.pb> <after.pb>"],
  },
  {
    name: "parse",
    summary: "print a file's syntax tree",
    usage: ["fishc parse <file.fsh>"],
  },
  {
    name: "expand",
    summary: "print a file with its macros, decorators and derives expanded",
    usage: ["fishc expand <file.fsh>"],
  },
  {
    name: "codemod",
    summary:
      "rewrite files with a macro function over each file's syntax tree, keeping comments",
    usage: ["fishc codemod <transform.fsh> <path>... [--dry-run]"],
  },
  {
    name: "type",
    summary: "print the type and declaration site at a position in a file",
    usage: ["fishc type <file.fsh>:<line>:<col>"],
  },
  {
    name: "dts",
    summary:
      "write a fish.d.ts of Fish's built-ins and std, so tsc and editors check .fsh files",
    usage: ["fishc dts [-o <out>]"],
  },
  {
    name: "lsp",
    summary: "serve the language server over stdio",
    usage: ["fishc lsp [--log <path>]"],
  },
  {
    name: "mcp",
    summary:
      "serve checks, types, borrow explanations, surveys and fixes to coding agents over MCP on stdio",
    usage: ["fishc mcp"],
  },
  {
    name: "daemon",
    summary: "keep builds warm in the background for later builds and checks",
    usage: ["fishc daemon"],
  },
  {
    name: "worker",
    summary:
      "serve sequential build, check and parse requests over JSON lines on stdio",
    usage: ["fishc worker", "fishc build --batch"],
  },
  {
    name: "cache",
    summary: "show the object cache's size, or clean its objects",
    usage: ["fishc cache [clean]"],
  },
  {
    name: "upgrade",
    summary:
      "install the latest fishc release, or the one named, as install.sh does",
    usage: ["fishc upgrade [<version>]"],
  },
  {
    name: "doctor",
    summary:
      "check that clang, the linker and each target are ready to build with",
    usage: ["fishc doctor [--sysroot <dir>]"],
  },
  {
    name: "completions",
    summary: "print a shell's completion script for fishc",
    usage: ["fishc completions bash|zsh|fish"],
  },
  {
    name: "help",
    summary: "list the commands, or show one's usage",
    usage: ["fishc help [<command>]"],
  },
  {
    name: "emit-std-image",
    summary:
      "write a saved binary image of std's checked declarations and instance summaries for fast startup",
    usage: ["fishc emit-std-image [-o <out.fshimg> | <out.fshimg>]"],
  },
];

export function commandNamed(name: string): Command | undefined {
  return COMMANDS.find((c) => c.name === name);
}

// What fishc says of a word given as a command that isn't one, after `prefix`, as "fishc:".
export function notACommand(prefix: string, name: string): string {
  const near = nearest(
    name,
    COMMANDS.map((c) => c.name),
  );
  return near !== undefined
    ? `${prefix} '${name}' isn't a command; did you mean '${near}'?`
    : `${prefix} '${name}' isn't a command; run 'fishc help' for the list`;
}

// The flag closest to `given`, an option fishc doesn't know, among `command`'s own flags or, with no
// command or one fishc doesn't have, every command's.
export function flagSuggestion(
  given: string,
  command: string | undefined,
): string | undefined {
  const flag = given.split("=")[0]!;
  if (command !== undefined && commandNamed(command!) !== undefined)
    return nearest(flag, flagsOf(command!));
  let all: string[] = [];
  for (const c of COMMANDS)
    for (const f of flagsOf(c.name)) if (!all.includes(f)) all.push(f);
  return nearest(flag, all);
}

// The usage text a command prints when it is given arguments it doesn't take.
export function usageOf(name: string): string {
  const lines = commandNamed(name)!.usage;
  let out = "";
  for (let i: usize = 0; i < lines.length; i++)
    out += `${i === 0 ? "usage: " : "\n       "}${lines[i]!}`;
  return out;
}

// What `fishc help <command>` prints, or undefined for a name that isn't a command.
export function helpOf(name: string): string | undefined {
  const c = commandNamed(name);
  if (c === undefined) return undefined;
  return `fishc ${c.name}: ${c.summary}\n\n${usageOf(name)}`;
}

// What `fishc help` prints: every command and what it does.
export function overview(): string {
  let width: usize = 0;
  for (const c of COMMANDS) if (c.name.length > width) width = c.name.length;
  let out = `fishc ${VERSION}, the Fish compiler\n\nusage: fishc <command> [<args>...]\n       fishc <file.fsh> [<args>...]\n\ncommands:\n`;
  for (const c of COMMANDS) out += `  ${c.name.padEnd(width)}  ${c.summary}\n`;
  return `${out}\nrun 'fishc help <command>' for a command's usage`;
}

// Every flag a command's usage lines write, once each in the order written: `[--x[=y]]`,
// `[--a | --b <v>]` and `--k=a|b` give `--x`, `--a`, `--b` and `--k`. `-` and `--` aren't flags.
export function flagsOf(name: string): string[] {
  let out: string[] = [];
  const lines = commandNamed(name)!.usage;
  for (const line of lines) {
    let spaced = "";
    for (const ch of line)
      spaced += ch === "[" || ch === "]" || ch === "|" || ch === "=" ? " " : ch;
    for (const word of spaced.split(" ")) {
      // A flag starts with a letter after its dashes; `-<end>` in `<start>[-<end>]` is part of a value.
      if (/^--?[a-z]/i.test(word) && !out.includes(word)) out.push(word);
    }
  }
  return out;
}

// `s` inside single quotes in any of the three shells.
function quoted(s: string): string {
  return `'${s.replaceAll("'", "'\\''")}'`;
}

// What `fishc completions <shell>` prints, or undefined for a shell it has no script for.
export function completionScript(shell: string): string | undefined {
  const names = COMMANDS.map((c) => c.name).join(" ");
  if (shell === "bash") {
    let cases = "";
    for (const c of COMMANDS)
      cases += `    ${c.name}) flags=${quoted(flagsOf(c.name).join(" "))} ;;\n`;
    return `# fishc completions for bash: source this file, or save it as fishc in bash-completion's completions directory.
_fishc() {
  local cur="\${COMP_WORDS[COMP_CWORD]}" flags=""
  if [ "$COMP_CWORD" -eq 1 ] || { [ "$COMP_CWORD" -eq 2 ] && [ "\${COMP_WORDS[1]}" = help ]; }; then
    COMPREPLY=($(compgen -W ${quoted(names)} -- "$cur"))
    [ "$COMP_CWORD" -eq 1 ] && COMPREPLY+=($(compgen -f -X '!*.fsh' -- "$cur") $(compgen -d -- "$cur"))
    return
  fi
  case "\${COMP_WORDS[1]}" in
${cases}  esac
  if [[ "$cur" == -* ]]; then
    COMPREPLY=($(compgen -W "$flags" -- "$cur"))
  else
    COMPREPLY=($(compgen -f -X '!*.fsh' -- "$cur") $(compgen -d -- "$cur"))
  fi
}
complete -o filenames -F _fishc fishc
`;
  }
  if (shell === "zsh") {
    let described = "";
    let cases = "";
    for (const c of COMMANDS) {
      described += `    ${quoted(`${c.name}:${c.summary}`)}\n`;
      cases += `    ${c.name}) flags=(${flagsOf(c.name).map(quoted).join(" ")}) ;;\n`;
    }
    return `#compdef fishc
# fishc completions for zsh: save this file as _fishc in a directory on $fpath.
_fishc() {
  local -a commands flags
  commands=(
${described}  )
  if (( CURRENT == 2 )); then
    _describe command commands
    _files -g '*.fsh'
    return
  fi
  if [[ $words[2] == help ]] && (( CURRENT == 3 )); then
    _describe command commands
    return
  fi
  case $words[2] in
${cases}  esac
  if [[ $PREFIX == -* ]]; then
    compadd -a flags
  else
    _files -g '*.fsh'
  fi
}
if [[ $funcstack[1] == _fishc ]]; then _fishc "$@"; else compdef _fishc fishc; fi
`;
  }
  if (shell === "fish") {
    let out = `# fishc completions for fish: save this file as fishc.fish in ~/.config/fish/completions.
complete -c fishc -f
complete -c fishc -k -a '(__fish_complete_suffix .fsh)'
`;
    for (const c of COMMANDS)
      out += `complete -c fishc -n __fish_use_subcommand -a ${c.name} -d ${quoted(c.summary)}\n`;
    out += `complete -c fishc -n '__fish_seen_subcommand_from help' -a ${quoted(names)}\n`;
    for (const c of COMMANDS) {
      for (const flag of flagsOf(c.name)) {
        const option = flag.startsWith("--")
          ? `-l ${flag.slice(2)}`
          : `-s ${flag.slice(1)}`;
        out += `complete -c fishc -n '__fish_seen_subcommand_from ${c.name}' ${option}\n`;
      }
    }
    return out;
  }
  return undefined;
}
