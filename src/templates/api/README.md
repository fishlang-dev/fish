# {{name}}

An HTTP API made by `fishc new --template api`: a router, a SQLite database with migrations,
sign-up and sign-in with hashed passwords and JWTs, a background job queue, configuration from
the environment, and tests.

## Run it

    cp .env.example .env
    fishc run

It listens on `PORT` and keeps its data in `DATABASE_PATH`, creating the file and applying the
migrations on start.

    curl -X POST localhost:3000/users -H "content-type: application/json" -d '{"email":"ann@example.com","password":"correct horse"}'
    curl -X POST localhost:3000/sessions -H "content-type: application/json" -d '{"email":"ann@example.com","password":"correct horse"}'
    curl localhost:3000/me -H "authorization: Bearer <token>"

## Test it

    fishc test

The tests send requests to the routes in process, over a database in memory.

## Where things are

- `src/main.fsh` - reads the configuration, opens the database, starts the job worker and serves
- `src/config.fsh` - the settings, read from the environment and `.env` by `std:env`
- `src/routes.fsh` - the routes, request logging, and the state each handler is given
- `src/auth.fsh` - registering, signing in, and the user a request's bearer token names
- `src/db.fsh` - opening the database and the migrations built into the binary
- `src/jobs.fsh` - the background worker, over `std:sqlite`'s job queue
- `migrations/` - SQL applied once each, in the order of their numbers
- `tests/` - `test()` blocks, run by `fishc test`

A new migration is a file in `migrations/` numbered after the last one, and a line for it in
`src/db.fsh`.
