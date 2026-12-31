import {
  spawn as spawnProcess,
  spawnSync,
  type ChildExit,
  type ChildProcess,
  type StopOptions,
} from "std:child_process";
import { readlinkSync, realpathSync } from "std:fs";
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

// A host path or volume mounted into a container. Mounted read-only (:ro) by default;
// set readOnly: false explicitly to request a writable (:rw) mount.
export type ContainerMount = {
  source: string;
  target: string;
  readOnly?: boolean;
};

// A container port published on the host (defaults to 127.0.0.1 when hostIp is omitted).
export type ContainerPort = {
  container: i64;
  host?: i64;
  hostIp?: string;
  protocol?: "tcp" | "udp";
};

// Options for starting a container with startContainer().
//
// Safe defaults:
// - No ports are exposed unless `ports` is provided.
// - Networking is disabled (`--network=none`) unless `network: true` (default bridge)
//   or an explicit network name is requested.
// - Mounted folders are read-only (`:ro`) unless `readOnly: false` is explicitly set.
// - Privileged mode (`privileged: true`) and Docker socket mounts (`docker.sock`) are
//   unconditionally refused.
//
// What Docker isolation does NOT promise:
// Docker containers isolate processes with OS namespaces and cgroups, not a hardware
// hypervisor. Containers share the host OS kernel (or the shared Linux VM kernel on
// macOS and Windows), so a container is not a hard VM boundary against hostile code
// exploiting kernel vulnerabilities. Writable host mounts (`readOnly: false`), sensitive
// host paths, or enabled networking widen what a compromised process can reach. Resource
// limits (`cpus`, `memory`, `pidsLimit`, `timeoutMs`) provide defense-in-depth against
// runaway workloads rather than VM-grade isolation.
export type StartContainerOptions = {
  image: string;
  name?: string;
  command?: string[];
  entrypoint?: string;
  workdir?: string;
  user?: string;
  env?: { [name: string]: string };
  ports?: ContainerPort[];
  mounts?: ContainerMount[];
  network?: boolean | string;
  cpus?: f64;
  memory?: string;
  pidsLimit?: i64;
  timeoutMs?: i64;
  privileged?: boolean;
};

// Options for running a command inside a running container via Container.exec().
export type ContainerExecOptions = {
  workdir?: string;
  user?: string;
  env?: { [name: string]: string };
  timeoutMs?: i64;
  signal?: AbortSignal;
};

// Collected output and exit status from ExecProcess.collect().
export type ContainerExecResult = {
  stdout: string;
  stderr: string;
  exitCode: i64;
  signal: string | null;
  timedOut: boolean;
};

// Options for reading or streaming container logs via Container.logs() / Container.logsStream().
export type ContainerLogsOptions = {
  tail?: i64;
  since?: string;
  timestamps?: boolean;
  follow?: boolean;
  signal?: AbortSignal;
};

function requireNoNul(value: string, label: string): void throws TypeError {
  if (value.includes("\0"))
    throw new TypeError(`${label} must not contain NUL bytes`);
}

function requireNoLeadingDash(
  value: string,
  label: string,
): void throws TypeError {
  if (value.startsWith("-"))
    throw new TypeError(`${label} must not start with '-'`);
}

function hasWhitespace(value: string): boolean {
  return (
    value.includes(" ") ||
    value.includes("\t") ||
    value.includes("\n") ||
    value.includes("\r")
  );
}

function normalizeMountPath(raw: string): string {
  const isAbs = raw.startsWith("/");
  let parts: string[] = [];
  for (const seg of raw.split("/")) {
    if (seg === "" || seg === ".") continue;
    if (seg === "..") {
      if (parts.length > 0 && parts[parts.length - 1]! !== "..") {
        parts.pop();
      } else if (!isAbs) {
        parts.push("..");
      }
    } else {
      parts.push(seg);
    }
  }
  return (isAbs ? "/" : "") + parts.join("/");
}

function isForbiddenDockerPath(raw: string): boolean {
  const lowerRaw = raw.toLowerCase();
  if (lowerRaw.includes("docker.sock")) return true;
  const norm = normalizeMountPath(raw).toLowerCase();
  if (norm.includes("docker.sock")) return true;
  return (
    norm === "/" ||
    norm === "/var" ||
    norm === "/var/run" ||
    norm === "/run" ||
    norm === "/private" ||
    norm === "/private/var" ||
    norm === "/private/var/run"
  );
}

function parentDirOf(path: string): string {
  const idx = path.lastIndexOf("/");
  if (idx < 0) return ".";
  if (idx === 0) return "/";
  return path.slice(0, idx);
}

function checkHostMountSymlinks(sources: string[]): boolean {
  for (const src of sources) {
    try {
      const resolved = realpathSync(src);
      if (isForbiddenDockerPath(resolved)) return true;
    } catch (_e) {}
    try {
      const target = readlinkSync(src);
      const full = target.startsWith("/")
        ? target
        : `${parentDirOf(src)}/${target}`;
      if (isForbiddenDockerPath(full)) return true;
    } catch (_e) {}
  }
  return false;
}

function isValidMemoryLimit(value: string): boolean {
  const len = value.length as i64;
  if (len === 0) return false;
  let i: i64 = 0;
  let hasDigit = false;
  let allZero = true;
  while (i < len) {
    const ch = value.slice(i, i + 1);
    if (ch >= "0" && ch <= "9") {
      hasDigit = true;
      if (ch !== "0") allZero = false;
      i = i + 1;
    } else {
      break;
    }
  }
  if (!hasDigit || allZero) return false;
  if (i === len) return true;
  const suffix = value.slice(i).toLowerCase();
  return (
    suffix === "b" ||
    suffix === "k" ||
    suffix === "m" ||
    suffix === "g" ||
    suffix === "kb" ||
    suffix === "mb" ||
    suffix === "gb"
  );
}

function validateEnvMap(
  env: Ref<{ [name: string]: string }>,
  args: Mut<string[]>,
): void throws TypeError {
  for (const [key, value] of Object.entries(env)) {
    if (key === "") throw new TypeError("env variable name must not be empty");
    requireNoNul(key, "env variable name");
    requireNoNul(value, `env['${key}']`);
    requireNoLeadingDash(key, "env variable name");
    if (key.includes("="))
      throw new TypeError(`env variable name '${key}' must not contain '='`);
    args.push("-e");
    args.push(`${key}=${value}`);
  }
}

function buildDockerRunArgs(
  options: Ref<StartContainerOptions>,
): string[] throws TypeError {
  if (options.privileged === true)
    throw new TypeError("privileged containers are not allowed");

  if (options.image === "")
    throw new TypeError("container needs an image to run");
  requireNoNul(options.image, "image");
  requireNoLeadingDash(options.image, "image");
  if (hasWhitespace(options.image))
    throw new TypeError("image must not contain whitespace");

  if (options.timeoutMs !== undefined && options.timeoutMs < 1)
    throw new TypeError("timeoutMs must be at least 1");

  let args: string[] = ["run", "-d", "--label", `fish.services=${pid()}`];

  if (options.name !== undefined) {
    if (options.name === "")
      throw new TypeError("container name must not be empty");
    requireNoNul(options.name, "name");
    requireNoLeadingDash(options.name, "name");
    if (hasWhitespace(options.name))
      throw new TypeError("container name must not contain whitespace");
    args.push(`--name=${options.name}`);
  }

  const network = options.network;
  if (network === undefined || network === false) {
    args.push("--network=none");
  } else if (typeof network === "string") {
    if (network === "") throw new TypeError("network name must not be empty");
    requireNoNul(network, "network");
    requireNoLeadingDash(network, "network");
    if (hasWhitespace(network))
      throw new TypeError("network name must not contain whitespace");
    args.push(`--network=${network}`);
  }

  if (options.cpus !== undefined) {
    const cpus = options.cpus;
    if (!(cpus > 0.0) || cpus !== cpus || cpus === 1.0 / 0.0)
      throw new TypeError("cpus must be a positive finite number");
    args.push(`--cpus=${cpus}`);
  }

  if (options.memory !== undefined) {
    requireNoNul(options.memory, "memory");
    requireNoLeadingDash(options.memory, "memory");
    if (!isValidMemoryLimit(options.memory))
      throw new TypeError(
        `memory must be a positive limit such as '256m' or '1g', not '${options.memory}'`,
      );
    args.push(`--memory=${options.memory}`);
  }

  if (options.pidsLimit !== undefined) {
    if (options.pidsLimit < 1)
      throw new TypeError("pidsLimit must be at least 1");
    args.push(`--pids-limit=${options.pidsLimit}`);
  }

  if (options.workdir !== undefined) {
    if (options.workdir === "")
      throw new TypeError("workdir must not be empty");
    requireNoNul(options.workdir, "workdir");
    requireNoLeadingDash(options.workdir, "workdir");
    args.push(`--workdir=${options.workdir}`);
  }

  if (options.user !== undefined) {
    if (options.user === "") throw new TypeError("user must not be empty");
    requireNoNul(options.user, "user");
    requireNoLeadingDash(options.user, "user");
    args.push(`--user=${options.user}`);
  }

  if (options.entrypoint !== undefined) {
    requireNoNul(options.entrypoint, "entrypoint");
    args.push(`--entrypoint=${options.entrypoint}`);
  }

  const mounts: Ref<ContainerMount[] | undefined> = options.mounts;
  if (mounts !== undefined) {
    for (const mount of mounts) {
      if (mount.source === "" || mount.target === "")
        throw new TypeError("mount source and target must not be empty");
      requireNoNul(mount.source, "mount.source");
      requireNoNul(mount.target, "mount.target");
      requireNoLeadingDash(mount.source, "mount.source");
      requireNoLeadingDash(mount.target, "mount.target");
      if (mount.source.includes(":") || mount.target.includes(":"))
        throw new TypeError("mount source and target must not contain ':'");
      if (
        isForbiddenDockerPath(mount.source) ||
        isForbiddenDockerPath(mount.target)
      ) {
        throw new TypeError("mounting the Docker socket is not allowed");
      }
      const mode = mount.readOnly === false ? "rw" : "ro";
      args.push("-v");
      args.push(`${mount.source}:${mount.target}:${mode}`);
    }
  }

  const ports: Ref<ContainerPort[] | undefined> = options.ports;
  if (ports !== undefined) {
    for (const port of ports) {
      if (port.container < 1 || port.container > 65535)
        throw new TypeError(
          `port.container must be from 1 to 65535, not ${port.container}`,
        );
      if (port.host !== undefined && (port.host < 1 || port.host > 65535))
        throw new TypeError(
          `port.host must be from 1 to 65535, not ${port.host}`,
        );
      const hostIp = port.hostIp ?? "127.0.0.1";
      if (hostIp === "") throw new TypeError("port.hostIp must not be empty");
      requireNoNul(hostIp, "port.hostIp");
      requireNoLeadingDash(hostIp, "port.hostIp");
      if (hasWhitespace(hostIp))
        throw new TypeError("port.hostIp must not contain whitespace");
      const hostPart = port.host !== undefined ? `${port.host}` : "";
      const protoPart = port.protocol !== undefined ? `/${port.protocol}` : "";
      args.push("-p");
      args.push(`${hostIp}:${hostPart}:${port.container}${protoPart}`);
    }
  }

  const env: Ref<{ [name: string]: string } | undefined> = options.env;
  if (env !== undefined) validateEnvMap(env, args);

  args.push(options.image);

  const command: Ref<string[] | undefined> = options.command;
  if (command !== undefined) {
    for (const arg of command) {
      requireNoNul(arg, "command argument");
      args.push(arg);
    }
  }

  return args;
}

function runDockerSync(args: string[]): string throws ServiceError {
  const run = spawnSync("docker", args);
  if (run.error !== null) {
    const code = run.error.code;
    if (code === "ENOENT")
      throw new ServiceError(
        "container couldn't be started: docker isn't on PATH",
      );
    throw new ServiceError(
      `container couldn't be started: ${run.error.message}`,
    );
  }
  const out = new TextDecoder().decode(run.stdout).trim();
  const err = new TextDecoder().decode(run.stderr).trim();
  if (run.status !== 0) {
    throw new ServiceError(
      `container couldn't be started: ${err !== "" ? err : out !== "" ? out : "docker run failed"}`,
    );
  }
  const lines = out.split("\n");
  const firstLine = lines.length > 0 ? lines[0]! : "";
  const id = firstLine.trim();
  if (id === "")
    throw new ServiceError(
      "container couldn't be started: docker run printed no container id",
    );
  return id;
}

function removeContainerSync(id: string): void {
  const _ = spawnSync("docker", ["rm", "-f", id]);
}

async function sleepThenFalse(ms: i64): Promise<boolean> {
  await sleep(ms);
  return false;
}

async function receiveCancel(chan: Channel<boolean>): Promise<boolean> {
  const _ = await chan.receive();
  return true;
}

async function collectTextStream(
  stream: Dyn<AsyncGenerator<string>>,
): Promise<string> {
  let parts: string[] = [];
  for await (const chunk of stream) parts.push(chunk);
  return parts.join("");
}

async function waitChildExit(wait: Promise<i64>): Promise<boolean> {
  const _ = await wait;
  return true;
}

class ExecTimerState {
  readonly timedOut: Atomic<boolean> = new Atomic(false);
  readonly done: Atomic<boolean> = new Atomic(false);
  readonly cancel: Channel<boolean> = new Channel<boolean>(1);
}

async function watchExecTimeout(
  timeoutMs: i64,
  childExited: Promise<i64>,
  userSignal: AbortSignal | null,
  stopController: shared<AbortController>,
  state: shared<ExecTimerState>,
): Promise<void> {
  if (state.done.load()) return;
  let shouldAbort = false;
  let timedOut = false;
  let finished = false;
  if (userSignal !== null) {
    if (userSignal.aborted) {
      shouldAbort = true;
    } else {
      try {
        const picked = await select([
          sleepThenFalse(timeoutMs),
          receiveCancel(state.cancel.clone()),
          waitChildExit(childExited),
          userSignal,
        ]);
        if (picked.value) {
          finished = true;
        } else {
          timedOut = true;
          shouldAbort = true;
        }
      } catch (_e) {
        if (userSignal.aborted) shouldAbort = true;
      }
    }
  } else {
    const picked = await select([
      sleepThenFalse(timeoutMs),
      receiveCancel(state.cancel.clone()),
      waitChildExit(childExited),
    ]);
    if (picked.value) {
      finished = true;
    } else {
      timedOut = true;
      shouldAbort = true;
    }
  }
  if (finished) {
    state.done.store(true);
    return;
  }
  if (shouldAbort && !state.done.load()) {
    if (timedOut) state.timedOut.store(true);
    stopController.update((c) => c.abort());
  }
}

class ExitFuture {
  readonly wait: Promise<i64>;
  constructor(wait: Promise<i64>) {
    this.wait = wait;
  }
}

async function watchExecTimeoutBoxed(
  timeoutMs: i64,
  exitChan: Channel<ExitFuture>,
  userSignal: AbortSignal | null,
  stopController: shared<AbortController>,
  state: shared<ExecTimerState>,
): Promise<void> {
  const future = exitChan.tryReceive();
  if (future === null) return;
  await watchExecTimeout(
    timeoutMs,
    future.wait,
    userSignal,
    stopController,
    state,
  );
}

async function finishExecWait(
  wait: Promise<i64>,
  state: shared<ExecTimerState>,
): Promise<i64> {
  const code = await wait;
  state.done.store(true);
  const _ = state.cancel.trySend(true);
  return code;
}

// A running command inside a container (from Container.exec() or Container.logsStream()).
// stdout and stderr yield decoded UTF-8 chunks as they arrive; exited resolves to the exit code.
export class ExecProcess {
  readonly pid: i64;
  #child: ChildProcess;
  #state: shared<ExecTimerState>;

  constructor(child: ChildProcess, state: shared<ExecTimerState>) {
    this.pid = child.pid;
    this.#child = child;
    this.#state = state;
  }

  async writeStdin(data: string): Promise<boolean> throws IoError {
    return await this.#child.stdin.write(data);
  }

  async endStdin(data: string = ""): Promise<void> throws IoError {
    if (data !== "") await this.#child.stdin.end(data);
    else await this.#child.stdin.end();
  }

  get stdout(): Dyn<AsyncGenerator<string>> {
    return this.#child.stdout;
  }

  get stderr(): Dyn<AsyncGenerator<string>> {
    return this.#child.stderr;
  }

  get exited(): Promise<i64> {
    return finishExecWait(this.#child.exited, this.#state.clone());
  }

  get exitCode(): i64 | null {
    return this.#child.exitCode;
  }

  get signalCode(): string | null {
    return this.#child.signalCode;
  }

  get timedOut(): boolean {
    return this.#state.timedOut.load();
  }

  // Stops the underlying docker exec/logs client process group (SIGTERM, then SIGKILL after grace).
  async stop(options: StopOptions = {}): Promise<ChildExit> throws IoError {
    this.#state.done.store(true);
    const _ = this.#state.cancel.trySend(true);
    return await this.#child.stop(options);
  }

  // Drains stdout and stderr concurrently and waits for exit, returning both streams and status.
  async collect(): Promise<ContainerExecResult> {
    const [stdout, stderr] = await Promise.all([
      collectTextStream(this.#child.stdout),
      collectTextStream(this.#child.stderr),
    ]);
    const exitCode = await this.exited;
    return {
      stdout,
      stderr,
      exitCode,
      signal: this.#child.signalCode,
      timedOut: this.#state.timedOut.load(),
    };
  }
}

class ContainerState {
  readonly id: string;
  readonly closed: Atomic<boolean> = new Atomic(false);
  readonly cancel: Channel<boolean> = new Channel<boolean>(1);

  constructor(id: string) {
    this.id = id;
  }
}

async function watchContainerTimeout(
  timeoutMs: i64,
  state: shared<ContainerState>,
): Promise<void> {
  if (state.closed.load()) return;
  const picked = await select([
    sleepThenFalse(timeoutMs),
    receiveCancel(state.cancel.clone()),
  ]);
  if (picked.value) return;
  if (!state.closed.exchange(true)) {
    const id = state.id.clone();
    await spawnBlocking(() => removeContainerSync(id));
  }
}

function buildLogsArgs(
  id: string,
  options: Ref<ContainerLogsOptions>,
): string[] throws TypeError {
  let args: string[] = ["logs"];
  if (options.follow === true) args.push("--follow");
  if (options.timestamps === true) args.push("--timestamps");
  if (options.tail !== undefined) {
    if (options.tail < 0) throw new TypeError("logs tail must be non-negative");
    args.push(`--tail=${options.tail}`);
  }
  if (options.since !== undefined) {
    if (options.since === "")
      throw new TypeError("logs since must not be empty");
    requireNoNul(options.since, "since");
    requireNoLeadingDash(options.since, "since");
    args.push(`--since=${options.since}`);
  }
  args.push(id);
  return args;
}

// A Docker container started for running commands via exec() and reading logs().
// Usable outside tests; removed cleanly (`docker rm -f`) on close() or disposal (`using` /
// `await using`). Disposal is idempotent.
//
// Security note: Docker containers share the host OS kernel and are not a hardware VM boundary.
// See StartContainerOptions for details on what Docker isolation does and does not promise.
export class Container {
  readonly id: string;
  readonly image: string;
  #state: shared<ContainerState>;

  constructor(id: string, image: string, state: shared<ContainerState>) {
    this.id = id;
    this.image = image;
    this.#state = state;
  }

  get closed(): boolean {
    return this.#state.closed.load();
  }

  // Runs `command` with `args` inside this container via `docker exec`, returning an ExecProcess
  // whose stdout and stderr yield chunks as they arrive.
  exec(
    command: string,
    args: string[] = [],
    options: ContainerExecOptions = {},
  ): ExecProcess throws ServiceError | TypeError | IoError {
    if (this.#state.closed.load())
      throw new ServiceError("container is already closed");
    if (command === "") throw new TypeError("exec command must not be empty");
    requireNoNul(command, "command");
    for (const a of args) requireNoNul(a, "exec argument");
    if (options.timeoutMs !== undefined && options.timeoutMs < 1)
      throw new TypeError("timeoutMs must be at least 1");

    let execArgs: string[] = ["exec", "-i"];
    if (options.workdir !== undefined) {
      if (options.workdir === "")
        throw new TypeError("workdir must not be empty");
      requireNoNul(options.workdir, "workdir");
      requireNoLeadingDash(options.workdir, "workdir");
      execArgs.push(`--workdir=${options.workdir}`);
    }
    if (options.user !== undefined) {
      if (options.user === "") throw new TypeError("user must not be empty");
      requireNoNul(options.user, "user");
      requireNoLeadingDash(options.user, "user");
      execArgs.push(`--user=${options.user}`);
    }
    const env: Ref<{ [name: string]: string } | undefined> = options.env;
    if (env !== undefined) validateEnvMap(env, execArgs);

    execArgs.push(this.id);
    execArgs.push(command);
    for (const a of args) execArgs.push(a);

    const timerState = shared(new ExecTimerState());
    if (options.timeoutMs !== undefined) {
      const rawController = new AbortController();
      const stopSignal = rawController.signal;
      const stopController = shared(rawController);
      const child = spawnProcess("docker", execArgs, {
        processGroup: true,
        signal: stopSignal,
        stopGrace: 1000,
      });
      const exitChan = new Channel<ExitFuture>(1);
      const _sent = exitChan.trySend(new ExitFuture(child.exited));
      const userSig =
        options.signal !== undefined ? options.signal.clone() : null;
      const ms = options.timeoutMs;
      const watchState = timerState.clone();
      setTimeout(
        () =>
          watchExecTimeoutBoxed(
            ms,
            exitChan.clone(),
            userSig !== null ? userSig.clone() : null,
            stopController.clone(),
            watchState.clone(),
          ),
        0,
      );
      return new ExecProcess(child, timerState);
    }

    const child =
      options.signal !== undefined
        ? spawnProcess("docker", execArgs, {
            processGroup: true,
            signal: options.signal.clone(),
            stopGrace: 1000,
          })
        : spawnProcess("docker", execArgs, {
            processGroup: true,
            stopGrace: 1000,
          });
    return new ExecProcess(child, timerState);
  }

  // Streams container logs via `docker logs`, returning an ExecProcess for live consumption
  // (for example with `follow: true`).
  logsStream(
    options: ContainerLogsOptions = {},
  ): ExecProcess throws ServiceError | TypeError | IoError {
    if (this.#state.closed.load())
      throw new ServiceError("container is already closed");
    const logArgs = buildLogsArgs(this.id, options);
    const timerState = shared(new ExecTimerState());
    const child =
      options.signal !== undefined
        ? spawnProcess("docker", logArgs, {
            processGroup: true,
            signal: options.signal.clone(),
            stopGrace: 1000,
          })
        : spawnProcess("docker", logArgs, {
            processGroup: true,
            stopGrace: 1000,
          });
    return new ExecProcess(child, timerState);
  }

  // Reads container logs via `docker logs` and returns the combined stdout and stderr text.
  async logs(
    options: ContainerLogsOptions = {},
  ): Promise<string> throws ServiceError | TypeError | IoError {
    const sig = options.signal !== undefined ? options.signal.clone() : null;
    const proc = this.logsStream(options);
    const result = await proc.collect();
    const aborted = sig !== null && sig.aborted;
    if (result.exitCode !== 0 && !aborted) {
      throw new ServiceError(
        `docker logs failed (exit ${result.exitCode}): ${result.stderr.trim() !== "" ? result.stderr.trim() : result.stdout.trim()}`,
      );
    }
    return result.stdout + result.stderr;
  }

  // Removes the container (`docker rm -f <id>`). Safe to call more than once.
  async close(): Promise<void> {
    if (this.#state.closed.exchange(true)) return;
    const _ = this.#state.cancel.trySend(true);
    const id = this.id.clone();
    await spawnBlocking(() => removeContainerSync(id));
  }

  async [Symbol.asyncDispose](): Promise<void> {
    await this.close();
  }

  [Symbol.dispose](): void {
    if (this.#state.closed.exchange(true)) return;
    const _ = this.#state.cancel.trySend(true);
    removeContainerSync(this.id);
  }
}

// Starts a Docker container usable outside tests with safe-by-default isolation: no exposed
// ports, networking disabled (`--network=none`), and mounts read-only (`:ro`) unless asked.
// Refuses privileged mode and Docker socket mounts. Dispose with `using`, `await using`, or
// `await container.close()` to remove the container (`docker rm -f`).
export async function startContainer(
  options: StartContainerOptions,
): Promise<Container> throws ServiceError | TypeError {
  const args = buildDockerRunArgs(options);
  let mountSources: string[] = [];
  const mounts: Ref<ContainerMount[] | undefined> = options.mounts;
  if (mounts !== undefined) {
    for (const mount of mounts) mountSources.push(mount.source.clone());
  }
  if (mountSources.length > 0) {
    const forbidden = await spawnBlocking(() =>
      checkHostMountSymlinks(mountSources),
    );
    if (forbidden)
      throw new TypeError("mounting the Docker socket is not allowed");
  }
  const image = options.image.clone();
  const timeoutMs = options.timeoutMs;
  const id = await spawnBlocking(() => runDockerSync(args));
  const state = shared(new ContainerState(id.clone()));
  if (timeoutMs !== undefined) {
    spawn(watchContainerTimeout(timeoutMs, state.clone()));
  }
  return new Container(id, image, state);
}
