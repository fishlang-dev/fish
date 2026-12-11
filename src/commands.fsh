// fishc's version and its commands: what `--version`, `fishc help` and every usage error print.
// scripts/release.fsh sets VERSION to fish.toml's version when it cuts a release.
export const VERSION = "0.1.4";

export type Command = { name: string; summary: string; usage: string[] };

// In the order `fishc help` lists them. Each usage line is printed as written.
export const COMMANDS: Command[] = [
  {
    name: "build",
    summary:
      "compile a program, a library, a Node addon, a Python module or a mobile module",
    usage: [
      "fishc build [<file.fsh>] [-p <member>] [-o <out>] [--release[=size]] [--opt=0|1|2|3|s|z] [--target-cpu native|<cpu>] [--overflow-checks] [-g] [--locked] [--offline] [--panic=unwind|abort] [--link <library>]... [--lib[=static|shared]] [--target <triple>] [--sysroot <dir>] [--arena <bytes>] [--static [--dockerfile [--expose <port>]... [--ca-certs]]] [--leaks] [--timings] [--error-format human|github] [--emit-llvm | --emit-asm | --emit-obj] [--sbom] [--json] [--profile] [--heap-profile] [--trace-runtime] [--sanitize address|thread|undefined|memory|ownership] [--allocator mimalloc|jemalloc] [--pgo-instrument | --pgo <profile>...] [--linker system|lld|mold] [--backend native|llvm] [--timings-json <path>] [--all-errors] [--comptime-steps <n>] [--comptime-depth <n>] [--flag <name>[=<value>]]...",
      "fishc build --addon <file.fsh> [-o <out.node>] [--release] [-g]",
      "fishc build --python <file.fsh> [-o <name.abi3.so>] [--release] [-g]",
      "fishc build --emit-ast|--emit-types <file.fsh>",
      "fishc build --mobile ios|android|react-native <file.fsh> [-o <dir>] [--release] [-g] [--sysroot <ndk>]",
    ],
  },
  {
    name: "check",
    summary:
      "check a program without building it, or each file of a package against a baseline",
    usage: [
      "fishc check [<file.fsh>] [-p <member>] [--portable] [--offline] [--timings] [--timings-json <path>] [--no-check-cache] [--all-errors] [--comptime-steps <n>] [--comptime-depth <n>] [--flag <name>[=<value>]]...",
      "fishc check --files [<dir>] [--update]",
    ],
  },
  {
    name: "run",
    summary: "build a program and run it",
    usage: [
      "fishc run [<file.fsh>] [--release] [--overflow-checks] [-g] [--offline] [--leaks] [--profile] [--heap-profile] [--trace-runtime] [--linker system|lld|mold] [--backend native|llvm] [--timings] [--timings-json <path>] [--all-errors] [--comptime-steps <n>] [--comptime-depth <n>] [--flag <name>[=<value>]]... [-- <args>...]",
      "fishc run -e '<code>' [-- <args>...]",
    ],
  },
  {
    name: "watch",
    summary: "rebuild and rerun a program whenever its files change",
    usage: [
      "fishc watch [<file.fsh>] [--release] [-g] [--leaks] [--profile] [--heap-profile] [--trace-runtime] [--timings] [--clear] [--debounce <ms>] [--verify] [--watch <path>]... [--flag <name>[=<value>]]... [-- <args>...]",
      "fishc watch [<file.fsh>] --check [--timings]",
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
    usage: ["fishc new <name> [--template api]"],
  },
  {
    name: "init",
    summary: "make a package in this directory",
    usage: ["fishc init [<name>] [--template api]"],
  },
  {
    name: "add",
    summary: "add a dependency from the registry, a path or git",
    usage: [
      "fishc add <name>[@<range>] [-p <member>]",
      "fishc add [<name>] --path <dir> [-p <member>]",
      "fishc add [<name>] --git <url> [--rev <commit>] [-p <member>]",
    ],
  },
  {
    name: "update",
    summary:
      "move dependencies to the newest versions their ranges allow, saying what changed",
    usage: ["fishc update [<name>] [--dry-run]"],
  },
  {
    name: "audit",
    summary:
      "list the security advisories the registry has on the packages fish.lock holds, and npm's on the packages node_modules holds",
    usage: ["fishc audit [--offline]"],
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
    name: "publish",
    summary: "pack a package and submit it to the registry",
    usage: [
      "fishc publish [-p <member>] [--dry-run] [--allow-dirty] [--submit [--fork <url>] [--yes]]",
    ],
  },
  {
    name: "fmt",
    summary: "format Fish source",
    usage: [
      "fishc fmt [<path>...] [-p <member>] [--check] [--exclude <glob>]...",
      "fishc fmt - [--check]",
      "fishc fmt <file>|- --range <start>:<end> [--check]",
    ],
  },
  {
    name: "lint",
    summary:
      "report TypeScript habits that mean something else in Fish, and needless clones and borrows",
    usage: ["fishc lint [<path>...] [--fix] [--rule <id>]... [--json]"],
  },
  {
    name: "fix",
    summary:
      "apply the fixes the compiler suggests for borrow, move and mutability errors",
    usage: ["fishc fix [<file.fsh>] [--dry-run] [--check]"],
  },
  {
    name: "test",
    summary: "run a package's test blocks",
    usage: [
      "fishc test [<file> | <filter>] [-p <member>] [--release] [--offline] [--timeout <ms>] [--jobs <n>] [--shard <i>/<n>] [--repeat <n>] [--failed] [--fail-on-skip] [-u | --update] [--no-doc] [--seed <n>] [--sim [--seed <n>] [--seeds <count>]] [--show-output] [--comptime-steps <n>] [--comptime-depth <n>] [--watch | --interpret | --coverage [--coverage-reporter text|lcov] | --mutate]",
      "fishc test [<file> | <filter>] -g -o <out> [--release]",
    ],
  },
  {
    name: "bench",
    summary: "time a package's bench blocks",
    usage: ["fishc bench [<file.fsh>] [<filter>] [--list]"],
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
      "fishc survey <dir> [--compare <old.json> [--fail-on-worse]] [--format text|md|json] [--json]",
      "fishc survey --compare <old.json> <new.json> [--fail-on-worse] [--format text|md|json] [--json]",
      "fishc survey <dir> --files [--json]",
      "fishc survey <dir> --try [--json]",
      "fishc survey <dir> --ownership [--json]",
      "fishc survey --rank <dir>... [--try] [--self <dir>] [--plan <build-plan.md>] [--json]",
      "fishc survey --node-std [<dir>] [--module <name>]... [--all] [--json]",
      "fishc survey --deps [<dir>] [--all] [--json]",
      "fishc survey --check-rules --plan <build-plan.md> [--json]",
    ],
  },
  {
    name: "port",
    summary:
      "write a Fish skeleton of a TypeScript project, or its Jest, Vitest and bun:test suites as Fish tests, todo() where the checker refuses a body; or a C file as unsafe Fish, checked against its C tests",
    usage: [
      "fishc port --skeleton <dir> [-o <out>]",
      "fishc port --tests <dir> [-o <out>]",
      "fishc port --skeleton --tests <dir> [-o <out>]",
      "fishc port --from-c <lib.c> [-o <out.fsh>] [--compare <test.c>] [-- <clang flags>...]",
    ],
  },
  {
    name: "compare",
    summary:
      "run a TypeScript program under Bun and its Fish port alike, and compare what each prints and exits with",
    usage: ["fishc compare <original.ts> <port.fsh> [-- <args>...]"],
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
    usage: ["fishc explain <code>"],
  },
  {
    name: "ownership-diff",
    summary:
      "show the ownership changes between two commits: borrow modes, clones, new moves",
    usage: ["fishc ownership-diff <base> <head> [<file.fsh>] [--json]"],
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
    summary: "write the OpenAPI document of a program's routes",
    usage: [
      "fishc openapi <file.fsh> [--pretty] [--title <title>] [--version <version>] [--strict] [-o <out>] [--diff <baseline.json>]",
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
    summary: "write the JSON Schema of a type",
    usage: ["fishc schema <file.fsh> <TypeName> [--pretty] [-o <out>]"],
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
    name: "load",
    summary:
      "load-test with virtual users, ramping stages and checks, as k6 runs a scenario",
    usage: ["fishc load <scenario.fsh>"],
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
      "write Fish types for a database's tables, the SQL migrating one set of tables to another, or plan a program's sql queries with EXPLAIN",
    usage: [
      "fishc db pull <postgres-url | sqlite-file> [-o <out.fsh>]",
      "fishc db diff <from> <to> [--dialect postgres|sqlite] [-o <out.sql>]",
      "fishc db check <file.fsh> [--url <postgres url>] [--strict]",
    ],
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
      "fishc bloat <file.fsh> [--release] [--top <n>] [--json]",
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
];

export function commandNamed(name: string): Command | undefined {
  return COMMANDS.find((c) => c.name === name);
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
