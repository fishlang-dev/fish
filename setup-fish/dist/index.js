import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  accessSync,
  appendFileSync,
  constants,
  mkdirSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { delimiter, join } from "node:path";
import { runSetup } from "./core.js";

function isExecutable(p) {
  try {
    if (!statSync(p).isFile()) return false;
    accessSync(p, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function which(cmd, pathPrepend) {
  const basePath = process.env.PATH ?? "";
  const fullPath = pathPrepend ? `${pathPrepend}${delimiter}${basePath}` : basePath;
  for (const dir of fullPath.split(delimiter)) {
    if (!dir) continue;
    const candidate = join(dir, cmd);
    if (isExecutable(candidate)) return candidate;
  }
  return "";
}

const host = {
  env: (name) => process.env[name] ?? "",
  platform: () => process.platform,
  arch: () => process.arch,
  pid: () => process.pid,
  which,
  exec: (cmd, args, pathPrepend) => {
    const env = pathPrepend
      ? { ...process.env, PATH: `${pathPrepend}${delimiter}${process.env.PATH ?? ""}` }
      : process.env;
    const res = spawnSync(cmd, args, { env, encoding: "utf8" });
    return {
      status: res.status ?? 1,
      stdout: res.stdout ?? "",
      stderr: res.stderr ?? (res.error ? String(res.error.message) : ""),
    };
  },
  isExecutable,
  mkdir: (p) => mkdirSync(p, { recursive: true }),
  rmrf: (p) => rmSync(p, { recursive: true, force: true }),
  symlink: (target, linkPath) => {
    rmSync(linkPath, { force: true });
    symlinkSync(target, linkPath);
  },
  readFile: (p) => readFileSync(p, "utf8"),
  writeFile: (p, content) => writeFileSync(p, content, "utf8"),
  appendFile: (p, content) => appendFileSync(p, content, "utf8"),
  sha256File: (p) => createHash("sha256").update(readFileSync(p)).digest("hex"),
  log: (msg) => console.log(msg),
  error: (msg) => console.error(msg),
};

process.exitCode = runSetup(host);
