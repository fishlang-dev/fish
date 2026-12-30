# {{name}}

A command-line tool made by `fishc new --template cli`: typed flags and positional arguments
parsed by `parseArgs<T>()` from `std:util`, with `--help`, `--completions` and `--man` generated
from the options type.

## Run it

    fishc run -- --name Fish --count 2 --shout
    fishc run -- --help

## Build it

    fishc build
    ./target/debug/{{name}} --help

## Test it

    fishc test

## Where things are

- `src/main.fsh` - parses command-line options with `parseArgs<Options>()` and prints the result
- `src/format.fsh` - the `Options` type and the formatting logic
- `tests/cli.fsh` - `test()` blocks, run by `fishc test`
