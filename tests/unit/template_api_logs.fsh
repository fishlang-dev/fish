// The api package template logs each request through std:logger and std:log with its method,
// path, status, duration and request id, and logs handler failures as errors with that id,
// never logging request bodies, bearer tokens or query string values.
import { spawnSync } from "std:child_process";
import { mkdirSync } from "std:fs";
import { join } from "std:path";
import { createPackage } from "../../src/manifest.fsh";
import { templateFor } from "../../src/templates.fsh";
import { fishc, read, removed, scratch, text, write } from "./support.fsh";

function scaffoldApi(root: string, name: string): string {
  const dir = join(root, name);
  try {
    mkdirSync(dir, { recursive: true });
    const picked = templateFor("api", name);
    assert(picked !== undefined, "missing template 'api'");
    createPackage(dir, name, false, picked!);
  } catch (e) {
    assert(false, `can't scaffold api: ${e.message}`);
  }
  return dir;
}

const DRIVER = `import { type MigrationError } from "std:migrations";
import { RowError, SqliteError } from "std:sqlite";
import { openDatabase } from "./db.fsh";
import { App, routes } from "./routes.fsh";

async function main(): Promise<void> throws
  IoError | AbortError | MigrationError | RowError | SqliteError {
  const db = await openDatabase(":memory:");
  const app = routes(new App(db.clone(), "jwt-signing-secret"));
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);
  const base = "http://127.0.0.1:" + String(found.port.load());

  let h1 = new Headers();
  h1.set("authorization", "Bearer supersecret");
  h1.set("x-request-id", "req-health-1");
  const r1 = await fetch(base + "/health?secret=topsecret", { headers: h1 });
  const id1 = r1.headers.get("x-request-id") ?? "";
  console.log("r1=" + String(r1.status) + " id1=" + id1);

  const r2 = await fetch(base + "/health?peek=hiddenquery");
  const id2 = r2.headers.get("x-request-id") ?? "";
  console.log("r2=" + String(r2.status) + " id2=" + id2);

  // Drop the users table so POST /users hits the unexpected-error catch path.
  await db.exec("DROP TABLE users");

  let h3 = new Headers();
  h3.set("content-type", "application/json");
  h3.set("authorization", "Bearer headersecret");
  h3.set("x-request-id", "req-fail-3");
  const r3 = await fetch(base + "/users?token=querysecret", {
    method: "POST",
    headers: h3,
    body: JSON.stringify({
      email: "ann@example.com",
      password: "bodypassword123",
    }),
  });
  const id3 = r3.headers.get("x-request-id") ?? "";
  console.log("r3=" + String(r3.status) + " id3=" + id3);
}
`;

test(
  "api template uses std:logger and std:log, checks cleanly, passes its tests, and logs requests and handler errors with requestId and no secrets",
  () => {
    const root = scratch("fish-tpl-api-logs-");
    try {
      const p = scaffoldApi(root, "shop");
      const routesSource = read(join(p, "src", "routes.fsh"));
      assert(
        routesSource.includes(`from "std:logger"`),
        `expected std:logger import in routes.fsh:\n${routesSource}`,
      );
      assert(
        routesSource.includes(`from "std:log"`),
        `expected std:log import in routes.fsh:\n${routesSource}`,
      );
      assert(
        !routesSource.includes("console.error"),
        `routes.fsh should not use console.error:\n${routesSource}`,
      );

      const checked = fishc(p, ["check", "src/main.fsh"]);
      assert(checked.code === 0, `check failed: ${checked.out}${checked.err}`);

      const tested = fishc(p, ["test"]);
      assert(
        tested.code === 0 && tested.out.includes("3 passed, 0 failed"),
        `template tests failed: ${tested.out}${tested.err}`,
      );

      write(join(p, "src", "driver.fsh"), DRIVER);
      const bin = join(p, "driver");
      const built = fishc(p, ["build", "src/driver.fsh", "-o", bin]);
      assert(built.code === 0, `driver build failed: ${built.out}${built.err}`);

      const ran = spawnSync("env", ["FISH_LEAKS=1", bin], { cwd: p });
      const stdout = text(ran.stdout);
      const stderr = text(ran.stderr);
      assert(
        ran.status === 0,
        `driver exited ${ran.status ?? -1}:\nstdout:\n${stdout}\nstderr:\n${stderr}`,
      );
      assert(
        stdout.includes("r1=200 id1=req-health-1\n"),
        `r1 output: ${stdout}`,
      );
      assert(stdout.includes("r3=500 id3=req-fail-3\n"), `r3 output: ${stdout}`);

      // Extract the generated requestId for r2.
      let id2 = "";
      for (const line of stdout.trim().split("\n")) {
        if (line.startsWith("r2=200 id2="))
          id2 = line.slice("r2=200 id2=".length as i64);
      }
      assert(id2.length > 0, `expected generated requestId for r2: ${stdout}`);

      const logLines = stderr
        .trim()
        .split("\n")
        .filter((l) => l.startsWith("{"));

      let sawHealthIn = false;
      let sawHealthOut = false;
      let sawAutoIdOut = false;
      let sawFailError = false;
      let sawFailOut = false;

      for (const line of logLines) {
        if (
          line.includes('"level":"info"') &&
          line.includes('"requestId":"req-health-1"') &&
          line.includes('"msg":"<-- GET /health"')
        ) {
          sawHealthIn = true;
        }
        if (
          line.includes('"level":"info"') &&
          line.includes('"requestId":"req-health-1"') &&
          /\"msg\":\"--> GET \/health 200 \d+m?s\"/.test(line)
        ) {
          sawHealthOut = true;
        }
        if (
          line.includes('"level":"info"') &&
          line.includes(`"requestId":"${id2}"`) &&
          /\"msg\":\"--> GET \/health 200 \d+m?s\"/.test(line)
        ) {
          sawAutoIdOut = true;
        }
        if (
          line.includes('"level":"error"') &&
          line.includes('"requestId":"req-fail-3"') &&
          line.includes('"method":"POST"') &&
          line.includes('"path":"/users"') &&
          line.includes('"error":"')
        ) {
          sawFailError = true;
        }
        if (
          line.includes('"level":"info"') &&
          line.includes('"requestId":"req-fail-3"') &&
          /\"msg\":\"--> POST \/users 500 \d+m?s\"/.test(line)
        ) {
          sawFailOut = true;
        }
      }

      assert(sawHealthIn, `missing incoming GET /health log:\n${stderr}`);
      assert(sawHealthOut, `missing outgoing GET /health log:\n${stderr}`);
      assert(
        sawAutoIdOut,
        `missing generated requestId (${id2}) log:\n${stderr}`,
      );
      assert(
        sawFailError,
        `missing error log with requestId req-fail-3:\n${stderr}`,
      );
      assert(
        sawFailOut,
        `missing outgoing POST /users 500 log:\n${stderr}`,
      );

      for (const secret of [
        "topsecret",
        "supersecret",
        "hiddenquery",
        "querysecret",
        "headersecret",
        "bodypassword123",
      ]) {
        assert(
          !stderr.includes(secret),
          `log output leaked secret '${secret}':\n${stderr}`,
        );
      }
    } finally {
      removed(root);
    }
  },
  { timeout: 180_000 },
);
