import { spawnSync } from "node:child_process";
import {
  accessSync,
  appendFileSync,
  constants,
  mkdirSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { delimiter, join } from "node:path";
import { runSurvey } from "./core.js";

function isExecutable(p) {
  try {
    if (!statSync(p).isFile()) return false;
    accessSync(p, constants.X_OK);
    return true;
  } catch {
    return false;
  }
}

function isDir(p) {
  try {
    return statSync(p).isDirectory();
  } catch {
    return false;
  }
}

function which(cmd) {
  const fullPath = process.env.PATH ?? "";
  for (const dir of fullPath.split(delimiter)) {
    if (!dir) continue;
    const candidate = join(dir, cmd);
    if (isExecutable(candidate)) return candidate;
  }
  return "";
}

const host = {
  env: (name) => process.env[name] ?? "",
  pid: () => process.pid,
  which,
  isExecutable,
  isDir,
  mkdir: (p) => mkdirSync(p, { recursive: true }),
  rmrf: (p) => rmSync(p, { recursive: true, force: true }),
  writeFile: (p, content) => writeFileSync(p, content, "utf8"),
  appendFile: (p, content) => appendFileSync(p, content, "utf8"),
  exec: (cmd, args, ghToken) => {
    const env = ghToken ? { ...process.env, GH_TOKEN: ghToken } : process.env;
    const res = spawnSync(cmd, args, { env, encoding: "utf8" });
    return {
      status: res.status ?? 1,
      stdout: res.stdout ?? "",
      stderr: res.stderr ?? (res.error ? String(res.error.message) : ""),
    };
  },
  log: (msg) => console.log(msg),
  error: (msg) => console.error(msg),
};

process.exitCode = runSurvey(host);
