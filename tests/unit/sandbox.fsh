// `fishc sandbox`: profiles from the capabilities a program's source uses, and from what a run did
// with --learn. On macOS the profiles are applied with sandbox-exec and the program's denied calls
// seen to fail; systemd's drop-ins are only read, since nothing here runs systemd.
import { spawnSync } from "std:child_process";
import { existsSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { learnedOf, systemdProfile } from "../../src/sandbox.fsh";
import { built, fishc, removed, same, scratch, text } from "./support.fsh";

// Prints what each argument asks of it: a write, a read, a run of /bin/echo or a connection.
const PROGRAM = `import { readFileSync, writeFileSync } from "node:fs";
import { spawnSync } from "node:child_process";

async function main(): Promise<void> {
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i += 2) {
    const what = args[i]!;
    const at = args[i + 1]!;
    if (what === "write") {
      try {
        writeFileSync(at, "x");
        console.log("wrote");
      } catch (_e) {
        console.log("write failed");
      }
    } else if (what === "read") {
      try {
        const _s = readFileSync(at, "utf8");
        console.log("read");
      } catch (_e) {
        console.log("read failed");
      }
    } else if (what === "spawn") {
      console.log(spawnSync(at, ["x"]).status === 0 ? "ran" : "run failed");
    } else if (what === "net") {
      try {
        const _c = await TcpStream.connect("127.0.0.1", 9);
        console.log("connected");
      } catch (e) {
        console.log(e.message.includes("not permitted") ? "connect failed" : "connect refused");
      }
    }
  }
}
`;

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

// The program's output under `profile`, run with `args`.
function under(profile: string, binary: string, args: string[]): string {
  const run = spawnSync("sandbox-exec", [
    "-D",
    `PROGRAM=${binary}`,
    "-f",
    profile,
    binary,
    ...args,
  ]);
  return text(run.stdout).trim().split("\n").join(" ");
}

test(
  "a profile from the source denies what the program doesn't import",
  () => {
    if (process.platform !== "darwin") skip("sandbox-exec is macOS's");
    const dir = scratch("fish-sandbox-");
    const binary = built(dir, "app", PROGRAM);
    write(join(dir, "data.txt"), "x");
    const only = join(dir, "only.fsh");
    write(only, `function main(): void {\n  console.log("hi");\n}\n`);
    const none = fishc(dir, ["sandbox", only, "-o", join(dir, "none.sb")]);
    same(
      none.err,
      "fishc sandbox: allowed no capabilities\n",
      "the summary with nothing used",
    );
    const all = fishc(dir, [
      "sandbox",
      join(dir, "app.fsh"),
      "-o",
      join(dir, "all.sb"),
    ]);
    assert(
      all.code === 0 &&
        all.err.includes("fs (") &&
        all.err.includes("spawn (") &&
        all.err.includes("net ("),
      `the summary for the app: ${all.err}`,
    );
    const args = [
      "write",
      join(dir, "out.txt"),
      "read",
      join(dir, "data.txt"),
      "spawn",
      "/bin/echo",
      "net",
      "-",
    ];
    same(
      under(join(dir, "none.sb"), binary, args.clone()),
      "write failed read failed run failed connect failed",
      "under the empty profile",
    );
    same(
      under(join(dir, "all.sb"), binary, args),
      "wrote read ran connect refused",
      "under the app's own profile",
    );
    removed(dir);
  },
  { timeout: 180_000 },
);

test(
  "--learn allows what a run did, and narrows fs to the directories it used",
  () => {
    if (process.platform !== "darwin") skip("sandbox-exec is macOS's");
    const dir = scratch("fish-sandbox-");
    const binary = built(dir, "app", PROGRAM);
    const out = join(dir, "out.txt");
    const learned = fishc(dir, [
      "sandbox",
      "--learn",
      "-o",
      join(dir, "learned.sb"),
      "--",
      binary,
      "write",
      out,
    ]);
    assert(
      learned.code === 0 &&
        learned.err.includes(`fs (wrote ${out})`) &&
        !learned.err.includes("spawn"),
      `the summary: ${learned.err}`,
    );
    assert(existsSync(out), "the learning run wrote its file");
    same(
      under(join(dir, "learned.sb"), binary, [
        "write",
        out,
        "write",
        "/private/var/tmp/fish-sandbox-elsewhere.txt",
        "spawn",
        "/bin/echo",
      ]),
      "wrote write failed run failed",
      "under the learned profile",
    );
    removed(dir);
  },
  { timeout: 180_000 },
);

test("a --learn log's capabilities leave out what every program reads as it starts", () => {
  const log = [
    "read /",
    "read /usr/lib/libSystem.B.dylib",
    "read /opt/app",
    "read /opt/app/Info.plist",
    "write /dev/null",
    "connect unix",
    "",
  ].join("\n");
  assert(
    learnedOf(log, "/opt/app/server").capabilities.size === 0,
    "a quiet run used no capabilities",
  );
  const busy = learnedOf(
    [
      "read /etc/app.toml",
      "write /var/lib/app/db",
      "connect inet",
      "spawn /bin/sh",
    ].join("\n"),
    "/opt/app/server",
  );
  same(
    [...busy.capabilities.keys()].join(" "),
    "fs net spawn",
    "capabilities of a busy run",
  );
  same(busy.writes.join(" "), "/var/lib/app/db", "the files written");
});

test("systemd's drop-in keeps only what the program uses", () => {
  const quiet = learnedOf("", "/opt/app/server");
  same(
    systemdProfile(quiet),
    `# fishc sandbox: a drop-in for the service running /opt/app/server
# No capabilities seen in a run of the program: no files, network or processes.
[Service]
NoNewPrivileges=yes
PrivateNetwork=yes
RestrictAddressFamilies=AF_UNIX
NoExecPaths=/
ExecPaths=/opt/app/server
ProtectSystem=strict
PrivateTmp=yes
PrivateDevices=yes
ProtectHome=yes
`,
    "the drop-in for a program using nothing",
  );
  const writer = learnedOf(
    "write /var/lib/app/db\nconnect inet",
    "/opt/app/server",
  );
  same(
    systemdProfile(writer),
    `# fishc sandbox: a drop-in for the service running /opt/app/server
# fs: wrote /var/lib/app/db
# net: made a connection
[Service]
NoNewPrivileges=yes
NoExecPaths=/
ExecPaths=/opt/app/server
ProtectSystem=strict
PrivateTmp=yes
PrivateDevices=yes
ReadWritePaths=/var/lib/app
`,
    "the drop-in for a program that wrote and connected",
  );
});
