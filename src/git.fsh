// Whether a git URL or path points at this machine's disk rather than a network host.
export function isLocalGit(url: string): boolean {
  return (
    /^file:\/\//i.test(url) ||
    /^[A-Za-z]:[\\/]/.test(url) ||
    !/^[^/\\]*:/.test(url)
  );
}

// Runs git on what a manifest or registry names: never the user's hooks, Git LFS, global config,
// or a GIT_* variable pointing at another repository, and never prompting for a password.
/** @throws {IoError} */
export function git(cwd: string, ...args: string[]) {
  return gitWith(cwd, false, ...args);
}

// Like `git`, with an explicit opt-in for local `file://` transport when the caller names a local
// repository URL or path.
/** @throws {IoError} */
export function gitWith(cwd: string, allowFile: boolean, ...args: string[]) {
  let env: { [name: string]: string } = {};
  for (const [k, v] of Object.entries(process.env) as [string, string][])
    if (!k.startsWith("GIT_")) env[k] = v;
  env.GIT_TERMINAL_PROMPT = "0";
  env.GIT_CONFIG_NOSYSTEM = "1";
  env.GIT_CONFIG_GLOBAL = "/dev/null";
  const quiet = [
    "-c",
    "core.hooksPath=/dev/null",
    "-c",
    "filter.lfs.process=",
    "-c",
    "filter.lfs.smudge=",
    "-c",
    "filter.lfs.required=false",
  ];
  // Only transports that fetch from a server (and `file` when opted in); `fd::` and `ext::` could hang or run commands.
  const allowed = allowFile
    ? ["https", "http", "ssh", "git", "file"]
    : ["https", "http", "ssh", "git"];
  const transports = [
    "-c",
    "protocol.allow=never",
    ...allowed.flatMap((p) => ["-c", `protocol.${p}.allow=always`]),
  ];
  return Bun.spawnSync(["git", ...quiet, ...transports, ...args], {
    cwd,
    stderr: "pipe",
    stdout: "pipe",
    env,
  });
}

// The line of git's output that says what went wrong, skipping a push's "To <url>" and hints.
export const firstLine = (text: string) =>
  text
    .trim()
    .split("\n")
    .find((l) => l.trim() !== "" && !/^(To |hint: )/.test(l))
    ?.trim()
    .replace(/^fatal: /, "") ?? "git failed";
