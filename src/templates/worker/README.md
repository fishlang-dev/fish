# {{name}}

A worker program made by `fishc new --template worker`: a parent process spawns an isolated child
process with `spawnWorker` from `std:worker` and exchanges typed JSON messages over a Unix socket.

## Run it

    fishc run

## Build it

    fishc build
    ./target/debug/{{name}}

## Test it

    fishc test

## Where things are

- `src/main.fsh` - spawns `./job.fsh`, sends jobs, reads results and waits for the worker to exit
- `src/job.fsh` - the `Job` and `Result` types, the `analyze` helper and the `worker` entry point
- `tests/worker.fsh` - `test()` blocks, run by `fishc test`
