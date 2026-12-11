import { spawnSync } from "std:child_process";
import { pid } from "std:process";

// A service that couldn't be started: no container runtime or local install, an image that wouldn't
// run, or one that never became ready.
export class ServiceError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ServiceError";
  }
}

// Where a service runs: a Docker container, or for Postgres a cluster of the local install's in a
// temporary directory. Left out, Docker is used when `docker info` answers, else the local install.
export type ServiceRuntime = "docker" | "local";

export type PostgresOptions = { image?: string; runtime?: ServiceRuntime };
export type RedisOptions = { image?: string };
// port is the one the image listens on, published on a free port of 127.0.0.1. ready is a command
// run inside the container until it succeeds; without one the service may still be starting when
// the call returns. args follow the image, as the container's command.
export type ContainerOptions = {
  port: i64;
  env?: { [name: string]: string };
  ready?: string[];
  args?: string[];
};

// A started service, reached at host:port or its url. Stopped by stop() or when dropped, as at the
// end of the test that started it; a watchdog stops it too once this process is gone, so a test that
// panics or is killed leaves nothing running.
export class Service {
  readonly url: string;
  readonly host: string;
  readonly port: i64;
  private halt: string;
  private stopped: boolean = false;

  constructor(url: string, port: i64, halt: string) {
    this.url = url;
    this.host = "127.0.0.1";
    this.port = port;
    this.halt = halt;
  }

  // Stops the service now, rather than when the handle is dropped.
  async stop(this: Mut<this>): Promise<void> {
    if (this.stopped) return;
    this.stopped = true;
    const halt = this.halt.clone();
    await spawnBlocking(() => halted(halt));
  }

  [Symbol.dispose](this: Mut<this>): void {
    if (this.stopped) return;
    this.stopped = true;
    halted(this.halt);
  }
}

function halted(halt: string): void {
  spawnSync("/bin/sh", ["-c", `{ ${halt}\n} >/dev/null 2>&1`]);
}

// s as one shell word.
function quoted(s: string): string {
  return "'" + s.replaceAll("'", "'\\''") + "'";
}

// Runs script, giving its stdout's lines, or throws what it printed when it fails.
function shell(script: string, what: string): string[] throws ServiceError {
  const run = spawnSync("/bin/sh", ["-c", script]);
  const out = new TextDecoder().decode(run.stdout).trim();
  if (run.status !== 0) {
    const err = new TextDecoder().decode(run.stderr).trim();
    throw new ServiceError(
      `${what} couldn't be started: ${out !== "" ? out : err !== "" ? err : "the shell failed"}`,
    );
  }
  return out.split("\n");
}

// The script's last part, shared by every runtime: a watchdog that runs `halt` once this process is
// gone, then the port, the watchdog's pid and `halt` printed for the Service. The heredoc expands
// halt's variables and leaves its quotes, so what's printed runs on its own.
function watched(halt: string): string {
  return `( while kill -0 ${pid()} 2>/dev/null; do sleep 1; done; ${halt} ) </dev/null >/dev/null 2>&1 &
echo "$port"
echo "$!"
cat <<FISH_HALT
${halt}
FISH_HALT`;
}

// The Service a started script describes.
function serviceOf(
  lines: string[],
  scheme: string,
  path: string,
  user: string,
): Service throws ServiceError {
  if (lines.length < 3)
    throw new ServiceError(
      `the service's start printed ${lines.length} lines, not 3`,
    );
  const port = parseInt(lines[0]!, 10);
  if (port === null)
    throw new ServiceError(`the service's port '${lines[0]!}' isn't a number`);
  const halt = `kill ${lines[1]!} 2>/dev/null; ${lines.slice(2).join("\n")}`;
  const at = `127.0.0.1:${port}`;
  return new Service(
    scheme === "" ? at : `${scheme}://${user}${at}${path}`,
    port,
    halt,
  );
}

function dockerUp(): boolean {
  return (
    spawnSync("/bin/sh", ["-c", "docker info >/dev/null 2>&1"]).status === 0
  );
}

// A script starting image detached, publishing port on 127.0.0.1, and waiting up to a minute for
// ready to succeed inside it.
function containerScript(
  image: string,
  port: i64,
  flags: string,
  ready: string,
  args: string,
): string {
  const fail = `{ docker rm -f "$id" >/dev/null 2>&1; exit 1; }`;
  return `command -v docker >/dev/null 2>&1 || { echo "docker isn't on PATH"; exit 1; }
id=$(docker run -d --rm --label fish.services=${pid()} ${flags} -p 127.0.0.1::${port} ${quoted(image)} ${args} 2>&1) || { echo "docker run ${image}: $id"; exit 1; }
n=0
while :; do
  [ "$(docker inspect -f '{{.State.Running}}' "$id" 2>/dev/null)" = true ] || { echo "${image} exited: $(docker logs --tail 20 "$id" 2>&1)"; ${fail}; }
  ${ready === "" ? "break" : `docker exec "$id" ${ready} >/dev/null 2>&1 && break`}
  n=$((n + 1))
  [ $n -lt 600 ] || { echo "${image} wasn't ready after a minute: $(docker logs --tail 20 "$id" 2>&1)"; ${fail}; }
  sleep 0.1
done
port=$(docker port "$id" ${port}/tcp | head -n 1 | sed 's/.*://')
[ -n "$port" ] || { echo "${image} published no port for ${port}"; ${fail}; }
${watched(`docker rm -f $id >/dev/null 2>&1`)}`;
}

// A script starting a Postgres cluster of the local install's in a temporary directory, on port.
function localPostgresScript(port: i64): string {
  return `initdb=$(command -v initdb) || { echo "neither Docker nor Postgres's initdb was found; start Docker or put initdb on PATH"; exit 1; }
bin=$(dirname "$initdb")
port=${port}
dir=$(mktemp -d "\${TMPDIR:-/tmp}/fish-services.XXXXXX") || exit 1
"$bin/initdb" -D "$dir/data" -U fish --auth=trust -E UTF8 --no-locale > "$dir/initdb.log" 2>&1 || { echo "initdb failed: $(cat "$dir/initdb.log")"; rm -rf "$dir"; exit 1; }
LC_ALL=C "$bin/pg_ctl" -D "$dir/data" -o "-p ${port} -k $dir -c listen_addresses=127.0.0.1" -l "$dir/postgres.log" -w start > /dev/null 2>&1 || { echo "pg_ctl start failed: $(cat "$dir/postgres.log")"; rm -rf "$dir"; exit 1; }
${watched(`"$bin/pg_ctl" -D "$dir/data" -m immediate stop >/dev/null 2>&1; rm -rf "$dir"`)}`;
}

async function freePort(): Promise<i64> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  return listener.port;
}

async function started(
  script: string,
  what: string,
  scheme: string,
  path: string,
  user: string,
): Promise<Service> throws ServiceError {
  const lines = await spawnBlocking(() => shell(script, what));
  return serviceOf(lines, scheme, path, user);
}

// A throwaway Postgres, its superuser `fish` trusted without a password, reached at url's
// `postgres` database. The image defaults to postgres:18-alpine.
export async function postgres(
  options: PostgresOptions = {},
): Promise<Service> throws ServiceError | IoError {
  let runtime: ServiceRuntime = "docker";
  if (options.runtime !== undefined) runtime = options.runtime;
  else {
    const up = await spawnBlocking(() => dockerUp());
    if (!up) runtime = "local";
  }
  if (runtime === "local") {
    const port = await freePort();
    return await started(
      localPostgresScript(port),
      "Postgres",
      "postgres",
      "/postgres",
      "fish@",
    );
  }
  const flags =
    "-e POSTGRES_USER=fish -e POSTGRES_DB=postgres -e POSTGRES_HOST_AUTH_METHOD=trust";
  const script = containerScript(
    options.image ?? "postgres:18-alpine",
    5432,
    flags,
    "pg_isready -h 127.0.0.1 -U fish",
    "",
  );
  return await started(script, "Postgres", "postgres", "/postgres", "fish@");
}

// A throwaway Redis in Docker, with no password. The image defaults to redis:7-alpine.
export async function redis(
  options: RedisOptions = {},
): Promise<Service> throws ServiceError {
  const script = containerScript(
    options.image ?? "redis:7-alpine",
    6379,
    "",
    "redis-cli ping",
    "",
  );
  return await started(script, "Redis", "redis", "", "");
}

// A throwaway container of image, its port published on 127.0.0.1; url is `127.0.0.1:<port>`.
export async function container(
  image: string,
  options: ContainerOptions,
): Promise<Service> throws ServiceError | TypeError {
  if (options.port < 1 || options.port > 65535)
    throw new TypeError(
      `port is the port the image listens on, from 1 to 65535, not ${options.port}`,
    );
  if (image === "") throw new TypeError("container needs an image to run");
  let flags = "";
  const env: Ref<{ [name: string]: string } | undefined> = options.env;
  if (env !== undefined)
    for (const [key, value] of Object.entries(env))
      flags = flags + " -e " + quoted(key + "=" + value);
  const ready =
    options.ready === undefined
      ? ""
      : options.ready.map((w) => quoted(w)).join(" ");
  const args =
    options.args === undefined
      ? ""
      : options.args.map((w) => quoted(w)).join(" ");
  return await started(
    containerScript(image, options.port, flags, ready, args),
    image,
    "",
    "",
    "",
  );
}
