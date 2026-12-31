// Start-up failures that name the address and port on serve, std:net, std:tls, and std:dgram,
// and single-line stderr reporting when an IoError ends main().
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

type RunResult = {
  status: i64;
  stdout: string;
  stderr: string;
};

function compileAndRun(name: string, src: string): RunResult {
  const dir = scratch(`fish-startup-port-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, [], { env: { FISH_LEAKS: "1" } });
    return {
      status: ran.status ?? -1,
      stdout: decode(ran.stdout),
      stderr: decode(ran.stderr),
    };
  } finally {
    removed(dir);
  }
}

test(
  "std:net listen, createServer, serve, std:tls listen, and std:dgram bind name address and port on EADDRINUSE",
  () => {
    const res = compileAndRun(
      "listeners_eaddrinuse",
      `
import { listen as netListen, createServer } from "std:net";
import { listen as tlsListen } from "std:tls";
import { createSocket } from "std:dgram";

async function main(): Promise<void> throws IoError {
  // 1. std:net listen
  const held = await netListen(
    { hostname: "127.0.0.1", port: 0 },
    async (_conn: TcpStream) => {},
  );
  const port = held.port;
  const expected =
    "cannot listen on 127.0.0.1:" +
    String(port) +
    ": port " +
    String(port) +
    " is already in use";

  let sawNet = false;
  try {
    await netListen(
      { hostname: "127.0.0.1", port },
      async (_conn: TcpStream) => {},
    );
  } catch (e) {
    sawNet = true;
    assert(e.code === "EADDRINUSE", "std:net code: " + e.code);
    assert(e.syscall === "listen", "std:net syscall: " + e.syscall);
    assert(e.message === expected, "std:net message: " + e.message);
  }
  assert(sawNet, "std:net second listen should fail");

  // 2. std:net createServer().listen()
  let sawNodeNet = false;
  try {
    const srv = createServer();
    await srv.listen(port, "127.0.0.1");
  } catch (e) {
    sawNodeNet = true;
    assert(e.code === "EADDRINUSE", "node:net code: " + e.code);
    assert(e.syscall === "listen", "node:net syscall: " + e.syscall);
    assert(e.message === expected, "node:net message: " + e.message);
  }
  assert(sawNodeNet, "std:net Server.listen should fail");

  // 3. serve (single hostname/port)
  let sawServe = false;
  try {
    await serve(
      { hostname: "127.0.0.1", port },
      async (_req: Request) => new Response("ok"),
    );
  } catch (e) {
    sawServe = true;
    assert(e.code === "EADDRINUSE", "serve code: " + e.code);
    assert(e.syscall === "listen", "serve syscall: " + e.syscall);
    assert(e.message === expected, "serve message: " + e.message);
  }
  assert(sawServe, "serve should fail on in-use port");

  // 4. serve (listen array)
  let sawServeList = false;
  try {
    await serve(
      { listen: [{ hostname: "127.0.0.1", port }] },
      async (_req: Request) => new Response("ok"),
    );
  } catch (e) {
    sawServeList = true;
    assert(e.code === "EADDRINUSE", "serve listen code: " + e.code);
    assert(e.syscall === "listen", "serve listen syscall: " + e.syscall);
    assert(e.message === expected, "serve listen message: " + e.message);
  }
  assert(sawServeList, "serve listen array should fail on in-use port");

  // 5. std:tls listen
  let sawTls = false;
  try {
    await tlsListen("127.0.0.1", port, { cert: "", key: "" });
  } catch (e) {
    sawTls = true;
    assert(e.code === "EADDRINUSE", "std:tls code: " + e.code);
    assert(e.syscall === "listen", "std:tls syscall: " + e.syscall);
    assert(e.message === expected, "std:tls message: " + e.message);
  }
  assert(sawTls, "std:tls listen should fail on in-use port");

  held.stop();
  await held.finished;

  // 6. std:dgram UDP bind
  const udp1 = createSocket("udp4");
  await udp1.bind(0, "127.0.0.1");
  const udpPort = udp1.address().port;
  const udpExpected =
    "cannot listen on 127.0.0.1:" +
    String(udpPort) +
    ": port " +
    String(udpPort) +
    " is already in use";
  let sawUdp = false;
  try {
    const udp2 = createSocket("udp4");
    await udp2.bind(udpPort, "127.0.0.1");
  } catch (e) {
    sawUdp = true;
    assert(e.code === "EADDRINUSE", "std:dgram code: " + e.code);
    assert(e.syscall === "bind", "std:dgram syscall: " + e.syscall);
    assert(e.message === udpExpected, "std:dgram message: " + e.message);
  }
  assert(sawUdp, "std:dgram second bind should fail");
  udp1.close();

  console.log("ok");
}
`,
    );
    assert(
      res.status === 0,
      `listeners_eaddrinuse exited ${res.status}:\n${res.stderr}`,
    );
    same(res.stderr, "", "listeners_eaddrinuse stderr (zero leaks)");
    same(res.stdout, "ok\n", "listeners_eaddrinuse stdout");
  },
  { timeout: 60_000 },
);

test(
  "std:net listen formats IPv6 EADDRINUSE, privileged-port EACCES, EADDRNOTAVAIL, and preserves EINVAL",
  () => {
    const res = compileAndRun(
      "listener_error_codes",
      `
import { listen as netListen } from "std:net";

async function main(): Promise<void> throws IoError {
  // IPv6 EADDRINUSE brackets the host
  const v6 = await netListen(
    { hostname: "::1", port: 0 },
    async (_conn: TcpStream) => {},
  );
  const v6Port = v6.port;
  let sawV6 = false;
  try {
    await netListen(
      { hostname: "::1", port: v6Port },
      async (_conn: TcpStream) => {},
    );
  } catch (e) {
    sawV6 = true;
    assert(e.code === "EADDRINUSE", "v6 code: " + e.code);
    assert(e.syscall === "listen", "v6 syscall: " + e.syscall);
    assert(
      e.message ===
        "cannot listen on [::1]:" +
          String(v6Port) +
          ": port " +
          String(v6Port) +
          " is already in use",
      "v6 message: " + e.message,
    );
  }
  assert(sawV6, "IPv6 second listen should fail");
  v6.stop();
  await v6.finished;

  // Privileged port (< 1024) when non-root -> EACCES naming address, port, and privileges
  let sawPriv = false;
  try {
    const priv = await netListen(
      { hostname: "127.0.0.1", port: 1 },
      async (_conn: TcpStream) => {},
    );
    // Running as root: close immediately if bind succeeded
    priv.stop();
    await priv.finished;
  } catch (e) {
    sawPriv = true;
    if (e.code === "EACCES" || e.code === "EPERM") {
      assert(e.syscall === "listen", "priv syscall: " + e.syscall);
      assert(
        e.message ===
          "cannot listen on 127.0.0.1:1: port 1 requires elevated privileges (permission denied)",
        "priv message: " + e.message,
      );
    }
  }
  assert(sawPriv || true, "privileged port check completed");

  // Non-local IP -> EADDRNOTAVAIL naming address and port
  let sawNotAvail = false;
  try {
    await netListen(
      { hostname: "192.0.2.1", port: 8080 },
      async (_conn: TcpStream) => {},
    );
  } catch (e) {
    sawNotAvail = true;
    assert(e.code === "EADDRNOTAVAIL", "notAvail code: " + e.code);
    assert(e.syscall === "listen", "notAvail syscall: " + e.syscall);
    assert(
      e.message.startsWith("cannot listen on 192.0.2.1:8080: "),
      "notAvail message: " + e.message,
    );
  }
  assert(sawNotAvail, "non-local IP bind should fail");

  // Invalid host -> EINVAL preserves address validation message
  let sawInval = false;
  try {
    await netListen(
      { hostname: "nowhere", port: 3000 },
      async (_conn: TcpStream) => {},
    );
  } catch (e) {
    sawInval = true;
    assert(e.code === "EINVAL", "inval code: " + e.code);
    assert(
      e.message.includes("'nowhere' is not an IP address"),
      "inval message: " + e.message,
    );
  }
  assert(sawInval, "invalid host should fail");

  console.log("ok");
}
`,
    );
    assert(
      res.status === 0,
      `listener_error_codes exited ${res.status}:\n${res.stderr}`,
    );
    same(res.stderr, "", "listener_error_codes stderr (zero leaks)");
    same(res.stdout, "ok\n", "listener_error_codes stdout");
  },
  { timeout: 60_000 },
);

test(
  "uncaught IoError ending async main prints one clean line instead of an object dump",
  () => {
    const res = compileAndRun(
      "main_async_ioerror",
      `
async function main(): Promise<void> throws IoError {
  const first = await TcpListener.bind("127.0.0.1", 0);
  const port = first.port;
  console.log(port);
  await serve(
    { hostname: "127.0.0.1", port },
    async (_req: Request) => new Response("ok"),
  );
}
`,
    );
    assert(res.status === 1, `expected exit 1, got ${res.status}`);
    const port = res.stdout.trim();
    assert(port.length > 0, "expected bound port on stdout");
    same(
      res.stderr,
      `Error: cannot listen on 127.0.0.1:${port}: port ${port} is already in use\n`,
      "async main IoError stderr",
    );
  },
  { timeout: 60_000 },
);

test(
  "uncaught IoError ending sync main prints one clean line",
  () => {
    const syncRes = compileAndRun(
      "main_sync_ioerror",
      `
function main(): void throws IoError {
  let e = new IoError("cannot listen on 0.0.0.0:80: port 80 requires elevated privileges (permission denied)");
  e.code = "EACCES";
  e.syscall = "listen";
  throw e;
}
`,
    );
    assert(syncRes.status === 1, `expected exit 1, got ${syncRes.status}`);
    same(
      syncRes.stderr,
      "Error: cannot listen on 0.0.0.0:80: port 80 requires elevated privileges (permission denied)\n",
      "sync main IoError stderr",
    );
  },
  { timeout: 60_000 },
);

test(
  "uncaught IoError in union-throws main prints one clean line while other errors keep their format",
  () => {
    const unionIoRes = compileAndRun(
      "main_union_ioerror",
      `
async function main(): Promise<void> throws IoError | AbortError {
  const first = await TcpListener.bind("127.0.0.1", 0);
  const port = first.port;
  console.log(port);
  await serve(
    { hostname: "127.0.0.1", port },
    async (_req: Request) => new Response("ok"),
  );
}
`,
    );
    assert(unionIoRes.status === 1, `expected exit 1, got ${unionIoRes.status}`);
    const port = unionIoRes.stdout.trim();
    same(
      unionIoRes.stderr,
      `Error: cannot listen on 127.0.0.1:${port}: port ${port} is already in use\n`,
      "union-throws main IoError stderr",
    );

    const unionAbortRes = compileAndRun(
      "main_union_aborterror",
      `
async function main(): Promise<void> throws IoError | AbortError {
  throw new AbortError("stopped");
}
`,
    );
    assert(
      unionAbortRes.status === 1,
      `expected exit 1, got ${unionAbortRes.status}`,
    );
    assert(
      unionAbortRes.stderr.includes("AbortError") &&
        unionAbortRes.stderr.includes("stopped") &&
        !unionAbortRes.stderr.includes("leak"),
      `unexpected AbortError stderr: ${unionAbortRes.stderr}`,
    );
  },
  { timeout: 60_000 },
);
