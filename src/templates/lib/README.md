# {{name}}

A library package made by `fishc new --template lib`: exported functions in `src/lib.fsh`,
unit tests in `tests/lib.fsh`, and `bench()` blocks in `benches/lib.fsh`.

## Test it

    fishc test

## Benchmark it

    fishc bench
    fishc bench --list

## Check it

    fishc check src/lib.fsh

## Where things are

- `src/lib.fsh` - the library's exported functions
- `tests/lib.fsh` - `test()` blocks, run by `fishc test`
- `benches/lib.fsh` - `bench()` blocks, timed by `fishc bench`
