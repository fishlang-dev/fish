// std:services's checks that need no container runtime; tests/unit/services.fsh starts real ones.
// case: services_refusals
// expect: TypeError: port is the port the image listens on, from 1 to 65535, not 0
// expect: TypeError: port is the port the image listens on, from 1 to 65535, not 70000
// expect: TypeError: container needs an image to run
// A port or image container can't use is a TypeError before anything is started.
import { container, ServiceError } from "std:services";

async function attempt(image: string, port: i64): Promise<void> {
  try {
    const _c = await container(image, { port: port });
    console.log("started");
  } catch (e) {
    if (e instanceof TypeError) console.log("TypeError:", e.message);
    else console.log("other:", e.message);
  }
}

async function main(): Promise<void> {
  await attempt("alpine:3", 0);
  await attempt("alpine:3", 70000);
  await attempt("", 5432);
}
// case: services_no_runtime
// env: PATH=/nonexistent
// expect: ServiceError: Postgres couldn't be started: neither Docker nor Postgres's initdb was found; start Docker or put initdb on PATH
// expect: ServiceError: Redis couldn't be started: docker isn't on PATH
// With neither Docker nor a local Postgres on PATH, starting one says what to install.
import { postgres, redis, ServiceError } from "std:services";

async function main(): Promise<void> {
  try {
    const _pg = await postgres();
  } catch (e) {
    if (e instanceof ServiceError) console.log("ServiceError:", e.message);
  }
  try {
    const _r = await redis();
  } catch (e) {
    if (e instanceof ServiceError) console.log("ServiceError:", e.message);
  }
}
