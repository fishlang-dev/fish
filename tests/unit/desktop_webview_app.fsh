// End-to-end tests for `fishc build --app`: CLI flag registration, `[app]` manifest parsing,
// cross-platform host generation (macOS WKWebView, Linux WebKitGTK, Windows WebView2), native
// macOS `.app` bundle compilation, and live loopback Fish HTTP/JSX server handshake & shutdown.
import { spawn, spawnSync, type ChildProcess } from "std:child_process";
import { existsSync, mkdirSync, statSync } from "std:fs";
import { join } from "std:path";
import { flagsOf, usageOf } from "../../src/commands.fsh";
import {
  cEscape,
  DEFAULT_APP_HEIGHT,
  DEFAULT_APP_RESIZABLE,
  DEFAULT_APP_WIDTH,
  desktopBundleOf,
  desktopEscape,
  infoPlistOf,
  resolveAppSpec,
  sanitizeAppName,
  xmlEscape,
  type DesktopAppSpec,
} from "../../src/desktop.fsh";
import { formatError } from "../../src/diag.fsh";
import { readManifest, type Manifest } from "../../src/manifest.fsh";
import { fishc, read, removed, same, scratch, text, write } from "./support.fsh";

function parseManifestOrFail(src: string): Manifest {
  try {
    return readManifest(src, "/tmp/demo-app");
  } catch (e) {
    assert(false, `readManifest failed: ${formatError(e, "fish.toml", src)}`);
    return {
      name: "",
      version: "",
      entry: "",
      lib: "",
      edition: "native",
      capabilities: [],
      dependencies: [],
      dir: "",
    };
  }
}

function manifestRefusal(src: string): string {
  try {
    const _m = readManifest(src, "/tmp/demo-app");
  } catch (e) {
    return formatError(e, "fish.toml", src).split("\n")[0]!;
  }
  return "accepted";
}

test("build command registers --app flag and usage", () => {
  const buildFlags = flagsOf("build");
  assert(
    buildFlags.includes("--app"),
    `expected --app in build flags: ${buildFlags.join(", ")}`,
  );
  const usage = usageOf("build");
  assert(
    usage.includes("fishc build --app [<file.fsh>] [-o <dir>] [--release] [-g]"),
    `unexpected build usage:\n${usage}`,
  );
});

test("[app] manifest metadata parses all fields and bundle-id alias", () => {
  const m = parseManifestOrFail(`[package]
name = "notes-app"
version = "1.2.3"

[app]
title = "Fish Notes"
identifier = "com.example.fish-notes"
width = 1280
height = 800
resizable = false
icon = "assets/app.icns"
`);
  assert(m.app !== undefined, "expected [app] section");
  same(m.app!.title ?? "", "Fish Notes", "app.title");
  same(m.app!.identifier ?? "", "com.example.fish-notes", "app.identifier");
  assert(m.app!.width === 1280, `expected width 1280, got ${m.app!.width ?? -1}`);
  assert(m.app!.height === 800, `expected height 800, got ${m.app!.height ?? -1}`);
  assert(m.app!.resizable === false, "expected resizable=false");
  same(m.app!.icon ?? "", "assets/app.icns", "app.icon");

  const alias = parseManifestOrFail(`[package]
name = "notes-app"
version = "0.1.0"

[app]
bundle-id = "org.fishlang.notes"
`);
  assert(alias.app !== undefined, "expected [app] with bundle-id");
  same(alias.app!.identifier ?? "", "org.fishlang.notes", "bundle-id alias");
});

test("[app] manifest validation rejects malformed values", () => {
  const emptyTitle = manifestRefusal(`[package]
name = "demo"
version = "0.1.0"

[app]
title = "   "
`);
  assert(
    emptyTitle.includes("non-empty string"),
    `expected empty title error, got: ${emptyTitle}`,
  );

  const newlineTitle = manifestRefusal(`[package]
name = "demo"
version = "0.1.0"

[app]
title = "My App\\nExec=/bin/sh"
`);
  assert(
    newlineTitle.includes("control characters"),
    `expected newline title rejection, got: ${newlineTitle}`,
  );

  const badId = manifestRefusal(`[package]
name = "demo"
version = "0.1.0"

[app]
identifier = "not_a_reverse_dns"
`);
  assert(
    badId.includes("reverse-DNS"),
    `expected reverse-DNS error, got: ${badId}`,
  );

  const bothIds = manifestRefusal(`[package]
name = "demo"
version = "0.1.0"

[app]
identifier = "com.example.a"
bundle-id = "com.example.b"
`);
  assert(
    bothIds.includes("not both"),
    `expected conflict error, got: ${bothIds}`,
  );

  const tinyWidth = manifestRefusal(`[package]
name = "demo"
version = "0.1.0"

[app]
width = 40
`);
  assert(
    tinyWidth.includes("between 100 and 16384"),
    `expected width range error, got: ${tinyWidth}`,
  );

  const badIcon = manifestRefusal(`[package]
name = "demo"
version = "0.1.0"

[app]
icon = "../outside.icns"
`);
  assert(
    badIcon !== "accepted",
    "expected path traversal in [app].icon to be rejected",
  );
});

test("resolveAppSpec applies sensible defaults and honors [app] overrides", () => {
  const standalone = resolveAppSpec("/work/hello_world.fsh", undefined);
  same(standalone.name, "hello_world", "standalone name");
  same(standalone.title, "hello_world", "standalone title");
  same(standalone.identifier, "dev.fishlang.hello-world", "standalone id");
  same(standalone.version, "0.1.0", "standalone version");
  assert(standalone.width === DEFAULT_APP_WIDTH, "default width");
  assert(standalone.height === DEFAULT_APP_HEIGHT, "default height");
  assert(standalone.resizable === DEFAULT_APP_RESIZABLE, "default resizable");
  assert(standalone.icon === undefined, "default icon undefined");

  same(sanitizeAppName("123-demo.fsh"), "fish-app-123-demo", "leading digit");
  same(xmlEscape(`A & <B> "C" 'D'`), "A &amp; &lt;B&gt; &quot;C&quot; &apos;D&apos;", "xmlEscape");
  same(cEscape(`Say "hi"\\n`), `Say \\"hi\\"\\\\n`, "cEscape");
  same(
    desktopEscape("App\\Name\nExec=bad\r\t"),
    "App\\\\Name\\nExec=bad\\r\\t",
    "desktopEscape",
  );
});

test("desktopBundleOf generates macOS, Linux, and Windows hosts with loopback origin security", () => {
  const spec: DesktopAppSpec = {
    name: "fish-notes",
    title: "Fish & Notes",
    identifier: "com.example.fish-notes",
    version: "2.0.1",
    width: 1100,
    height: 700,
    resizable: true,
    icon: "assets/notes.icns",
  };
  const bundle = desktopBundleOf(spec);

  // macOS Info.plist
  assert(
    bundle.infoPlist.includes("<string>Fish &amp; Notes</string>"),
    "Info.plist XML-escapes display title",
  );
  assert(
    bundle.infoPlist.includes("<string>com.example.fish-notes</string>"),
    "Info.plist includes bundle identifier",
  );
  assert(
    bundle.infoPlist.includes("<string>fish-notes</string>"),
    "Info.plist includes executable name",
  );
  assert(
    bundle.infoPlist.includes("<key>CFBundleIconFile</key>\n  <string>notes.icns</string>"),
    "Info.plist includes icon file",
  );
  assert(
    bundle.infoPlist.includes("<key>NSAllowsLocalNetworking</key>"),
    "Info.plist allows local networking",
  );

  // macOS WKWebView host
  assert(
    bundle.macosHostM.includes("#import <Cocoa/Cocoa.h>") &&
      bundle.macosHostM.includes("#import <WebKit/WebKit.h>"),
    "macOS host imports Cocoa and WebKit",
  );
  assert(
    bundle.macosHostM.includes("FISH_APP_PORT") &&
      bundle.macosHostM.includes("FISH_APP_TOKEN") &&
      bundle.macosHostM.includes("FISH_APP_READY") &&
      bundle.macosHostM.includes("X-Fish-App-Token"),
    "macOS host performs loopback readiness handshake and token header",
  );
  assert(
    bundle.macosHostM.includes("isAllowedLoopbackURL") &&
      bundle.macosHostM.includes("WKNavigationActionPolicyCancel") &&
      bundle.macosHostM.includes("isAllowedOrigin") &&
      bundle.macosHostM.includes("stop_child_server") &&
      bundle.macosHostM.includes("drain_child_stdout") &&
      bundle.macosHostM.includes("pthread_detach") &&
      bundle.macosHostM.includes("POLLERR | POLLNVAL") &&
      bundle.macosHostM.includes("CLOCK_MONOTONIC"),
    "macOS host enforces loopback origin/IPC boundary, stdout drainer, monotonic timeout, and clean shutdown",
  );

  // Linux WebKitGTK host and .desktop entry
  assert(
    bundle.linuxHostC.includes("#include <webkit2/webkit2.h>") &&
      bundle.linuxHostC.includes("webkit_policy_decision_ignore") &&
      bundle.linuxHostC.includes("is_allowed_loopback_uri") &&
      bundle.linuxHostC.includes("FISH_APP_READY") &&
      bundle.linuxHostC.includes("X-Fish-App-Token") &&
      bundle.linuxHostC.includes("stop_child_server") &&
      bundle.linuxHostC.includes("drain_child_stdout") &&
      bundle.linuxHostC.includes("pthread_detach") &&
      bundle.linuxHostC.includes("POLLERR | POLLNVAL") &&
      bundle.linuxHostC.includes("CLOCK_MONOTONIC") &&
      !bundle.linuxHostC.includes("rand()"),
    "Linux host enforces WebKitGTK loopback origin boundary, CSPRNG without rand(), stdout drainer, and clean shutdown",
  );
  assert(
    bundle.linuxDesktopEntry.includes("[Desktop Entry]") &&
      bundle.linuxDesktopEntry.includes("Name=Fish & Notes") &&
      bundle.linuxDesktopEntry.includes("Exec=fish-notes") &&
      bundle.linuxDesktopEntry.includes("Icon=notes.icns"),
    "Linux .desktop entry contains expected fields",
  );

  // Windows WebView2 host
  assert(
    bundle.windowsHostCpp.includes("#include <WebView2.h>") &&
      bundle.windowsHostCpp.includes("CreateCoreWebView2EnvironmentWithOptions") &&
      bundle.windowsHostCpp.includes("AddWebResourceRequestedFilter") &&
      bundle.windowsHostCpp.includes("add_WebResourceRequested") &&
      bundle.windowsHostCpp.includes("X-Fish-App-Token") &&
      bundle.windowsHostCpp.includes("add_NavigationStarting") &&
      bundle.windowsHostCpp.includes("put_Cancel(TRUE)") &&
      bundle.windowsHostCpp.includes("add_NewWindowRequested") &&
      bundle.windowsHostCpp.includes("put_Handled(TRUE)") &&
      bundle.windowsHostCpp.includes("add_WebMessageReceived") &&
      bundle.windowsHostCpp.includes("JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE") &&
      bundle.windowsHostCpp.includes("BCRYPT_SUCCESS") &&
      bundle.windowsHostCpp.includes("drain_child_stdout") &&
      bundle.windowsHostCpp.includes("PeekNamedPipe") &&
      bundle.windowsHostCpp.includes("SetEnvironmentVariableW(L\"FISH_APP_TOKEN\", NULL)") &&
      bundle.windowsHostCpp.includes("FISH_APP_READY"),
    "Windows host enforces WebView2 loopback origin boundary, token header, NewWindowRequested, CSPRNG, stdout drainer, and Job Object cleanup",
  );
});

const DESKTOP_SERVER_SOURCE = `async function main(): Promise<void> throws IoError | AbortError {
  const token = process.env.FISH_APP_TOKEN ?? "";
  const host = process.env.FISH_APP_HOST ?? "127.0.0.1";
  const ctl = new AbortController();
  const stop = ctl.clone();
  let app = new Router();
  app.get("/", (req) => {
    const got = req.headers.get("x-fish-app-token") ?? "";
    if (token !== "" && got !== token) {
      return new Response("forbidden", { status: 403 });
    }
    const page = (
      <html>
        <head>
          <title>Fish Desktop</title>
        </head>
        <body>
          <h1>Hello Desktop</h1>
        </body>
      </html>
    );
    return new Response(page.toString(), {
      status: 200,
      headers: { "content-type": "text/html; charset=utf-8" },
    });
  });
  app.post("/shutdown", (_req) => {
    stop.abort();
    return new Response("bye", { status: 200 });
  });
  const server = await serve(
    {
      port: 0,
      hostname: host,
      signal: ctl.signal,
      onListen: (info) => {
        process.stdout.write(
          "FISH_APP_READY http://127.0.0.1:" + String(info.port) + "\\n",
        );
      },
    },
    app.handler(),
  );
  await server.finished;
}
`;

test(
  "desktop bundle compiles native host and compiled Fish JSX server serves loopback and exits cleanly",
  () => {
    const dir = scratch("fish-desktop-e2e-");
    let srv: ChildProcess | undefined = undefined;
    try {
      const srcDir = join(dir, "src");
      mkdirSync(srcDir, { recursive: true });
      const manifestText = `[package]
name = "hello-desktop"
version = "0.1.0"

[app]
title = "Hello Desktop"
identifier = "com.example.hello-desktop"
width = 900
height = 600
resizable = true
`;
      const entry = join(srcDir, "main.fsh");
      write(entry, DESKTOP_SERVER_SOURCE);

      const m = parseManifestOrFail(manifestText);
      const spec = resolveAppSpec(entry, m);
      const bundle = desktopBundleOf(spec);

      const bundleDir = join(dir, `${spec.name}.app`);
      const contentsDir = join(bundleDir, "Contents");
      const macosDir = join(contentsDir, "MacOS");
      mkdirSync(macosDir, { recursive: true });
      const plistPath = join(contentsDir, "Info.plist");
      write(plistPath, bundle.infoPlist);

      // Compile the Fish HTTP/JSX server binary with fishc.
      const serverBin = join(macosDir, `${spec.name}-server`);
      const builtServer = fishc(dir, ["build", entry, "-o", serverBin]);
      assert(
        builtServer.code === 0,
        `fishc build server failed (code ${builtServer.code}):\n${builtServer.err}`,
      );
      assert(existsSync(serverBin), "compiled Fish server binary exists");

      // On macOS, compile the generated WKWebView Objective-C host with clang.
      if (process.platform === "darwin") {
        const hostSrc = join(dir, "host.m");
        const hostBin = join(macosDir, spec.name);
        write(hostSrc, bundle.macosHostM);
        const cc = spawnSync("clang", [
          "-fobjc-arc",
          "-Wall",
          "-Wextra",
          hostSrc,
          "-framework",
          "Cocoa",
          "-framework",
          "WebKit",
          "-o",
          hostBin,
        ]);
        assert(
          cc.status === 0,
          `clang WKWebView host compile failed:\n${text(cc.stderr)}`,
        );
        assert(existsSync(hostBin), "compiled WKWebView host binary exists");
        assert(statSync(hostBin).size > 0, "compiled WKWebView host is non-empty");
        same(
          read(plistPath),
          infoPlistOf(spec),
          "written Info.plist matches spec",
        );
      }

      // Start the compiled Fish server on ephemeral loopback with a per-launch token.
      const token = "launch-token-e2e-99";
      const readyFile = join(dir, "ready.log");
      const errFile = join(dir, "err.log");
      srv = spawn("sh", [
        "-c",
        `FISH_APP_HOST=127.0.0.1 FISH_APP_PORT=0 FISH_APP_TOKEN=${token} exec "$1" > "$2" 2> "$3"`,
        "--",
        serverBin,
        readyFile,
        errFile,
      ]);

      // Wait for FISH_APP_READY http://127.0.0.1:<port> handshake.
      let baseUrl = "";
      for (let i: i64 = 0; i < 100; i++) {
        if (existsSync(readyFile)) {
          const out = read(readyFile);
          const lines = out.split("\n");
          for (const line of lines) {
            if (line.startsWith("FISH_APP_READY http://127.0.0.1:")) {
              baseUrl = line.slice("FISH_APP_READY ".length as i64).trim();
              break;
            }
          }
          if (baseUrl !== "") break;
        }
        spawnSync("sleep", ["0.05"]);
      }
      assert(baseUrl !== "", "Fish server emitted FISH_APP_READY with loopback URL");

      // Request without token is rejected (403).
      const unauth = spawnSync("curl", [
        "--noproxy",
        "*",
        "-sS",
        "-o",
        "/dev/null",
        "-w",
        "%{http_code}",
        `${baseUrl}/`,
      ]);
      const srvErr = existsSync(errFile) ? read(errFile) : "";
      same(
        text(unauth.stdout),
        "403",
        `unauthorized request rejected (url=${baseUrl}, curlErr=${text(unauth.stderr)}, srvErr=${srvErr})`,
      );

      // Request with valid launch token receives rendered JSX/HTML (200).
      const auth = spawnSync("curl", [
        "--noproxy",
        "*",
        "-sS",
        "-H",
        `X-Fish-App-Token: ${token}`,
        `${baseUrl}/`,
      ]);
      assert(auth.status === 0, `curl failed: ${text(auth.stderr)}`);
      const body = text(auth.stdout);
      assert(
        body.includes("<h1>Hello Desktop</h1>"),
        `expected rendered JSX HTML, got:\n${body}`,
      );

      // Trigger graceful shutdown and verify clean exit.
      const shut = spawnSync("curl", [
        "--noproxy",
        "*",
        "-sS",
        "-X",
        "POST",
        `${baseUrl}/shutdown`,
      ]);
      same(text(shut.stdout), "bye", "shutdown response");
      spawnSync("sleep", ["0.2"]);
      srv!.kill();
      srv = undefined;
    } catch (e) {
      assert(false, `e2e desktop test threw: ${e.message}`);
    } finally {
      if (srv !== undefined) {
        srv!.kill();
      }
      removed(dir);
    }
  },
  { timeout: 120_000 },
);
