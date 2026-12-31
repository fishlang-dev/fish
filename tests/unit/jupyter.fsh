// `fishc jupyter`: the wire format in process through the compiler's jupyter module, and a whole
// session through the fishc binary, as a Jupyter client talks to it.
import { spawnSync, spawn, type ChildProcess } from "std:child_process";
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  answered,
  completion,
  cursorOf,
  dataDir,
  displayed,
  executeOf,
  failure,
  framed,
  greeting,
  imageType,
  inspection,
  kernelSpec,
  pointsAt,
  ready,
  received,
  sent,
  signature,
  tableOf,
  unitsAt,
  Wire,
  type Message,
} from "../../src/jupyter.fsh";
import { fishcPath, freePort, removed, same, scratch } from "./support.fsh";

const KEY = "a0436f6c-1916-498b-8eb9-e81ab9368e84";

test("frames carry a more flag, and an 8-byte size past 255 bytes", () => {
  const short: u8[][] = [[1, 2], [3]];
  same(JSON.stringify(framed(short)), "[1,2,1,2,0,1,3]", "two short frames");
  let long: u8[] = [];
  for (let i = 0; i < 300; i++) long.push(7);
  const one: u8[][] = [long];
  const bytes = framed(one);
  same(
    JSON.stringify(bytes.slice(0, 9)),
    "[2,0,0,0,0,0,0,1,44]",
    "a long frame's flags and size",
  );
  assert(bytes.length === 309, `a long frame is ${bytes.length} bytes`);
});

test("the greeting is ZMTP 3.0 with the NULL mechanism, and READY names the socket type", () => {
  const g = greeting();
  assert(
    g.length === 64 &&
      g[0] === 0xff &&
      g[9] === 0x7f &&
      g[10] === 3 &&
      g[11] === 0,
    "the greeting's signature and version",
  );
  same(new TextDecoder().decode(g.slice(12, 16)), "NULL", "the mechanism");
  const r = ready("ROUTER");
  assert(
    r[0] === 4 && (r[1] as usize) === r.length - 2,
    "READY is a short command frame",
  );
  same(new TextDecoder().decode(r.slice(3, 8)), "READY", "the command's name");
  same(
    new TextDecoder().decode(r.slice((r.length - 6) as i64)),
    "ROUTER",
    "the socket type",
  );
});

test("messages are signed with HMAC-SHA256 over their four parts, and an empty key turns signing off", () => {
  const parts = [
    `{"msg_type":"execute_request"}`,
    "{}",
    "{}",
    `{"code":"1 + 1"}`,
  ];
  same(
    signature("k", parts),
    "5c4c9a501089cac42ba8bbb1a8a78c09184c28c6062c75cce772e6963eaecce0",
    "the signature pyzmq's client gives",
  );
  same(signature("", parts), "", "no key");
});

test("a message sent reads back, and one with a wrong signature or no delimiter is dropped", () => {
  const frames = sent(KEY, "s", "kernel_info_request", "{}", "{}", "");
  const got = received(KEY, frames);
  assert(got !== null, "a signed message reads back");
  same(got.type, "kernel_info_request", "its type");
  same(got.parent, "{}", "its parent");
  const wrong = received("other key", frames);
  assert(wrong === null, "a message signed with another key");
  const topped = sent(
    KEY,
    "s",
    "status",
    "{}",
    `{"execution_state":"idle"}`,
    "kernel.status",
  );
  same(
    new TextDecoder().decode(topped[0]),
    "kernel.status",
    "an iopub topic comes first",
  );
  const topic = received(KEY, topped);
  assert(topic !== null, "a topic before the delimiter is skipped");
  const bare: u8[][] = [new TextEncoder().encode("{}")];
  const undelimited = received(KEY, bare);
  assert(undelimited === null, "no delimiter");
});

test("requests that need nothing of the session are answered from their content alone", () => {
  try {
    const info = answered("kernel_info_request", "{}", "9.9.9", true);
    assert(
      info !== undefined &&
        info.type === "kernel_info_reply" &&
        info.content.includes(`"file_extension":".fsh"`),
      "kernel_info",
    );
    const open = answered(
      "is_complete_request",
      `{"code":"f("}`,
      "9.9.9",
      false,
    );
    same(open!.content, `{"status":"incomplete","indent":""}`, "an open cell");
    same(
      answered("shutdown_request", `{"restart":true}`, "9.9.9", true)!.content,
      `{"status":"ok","restart":true}`,
      "a restart",
    );
    assert(
      answered(
        "complete_request",
        `{"code":"ab","cursor_pos":2}`,
        "9.9.9",
        true,
      ) === undefined,
      "completion is the session's",
    );
    assert(
      answered("made_up_request", "{}", "9.9.9", true) === undefined,
      "an unknown request is left unanswered",
    );
    const run = executeOf(
      `{"code":"1","silent":true,"store_history":true,"user_expressions":{}}`,
    );
    assert(run.silent && run.storeHistory, "silent and store_history read");
    assert(
      executeOf(`{"code":"1","silent":true}`).storeHistory === false,
      "a silent cell isn't counted unless it asks",
    );
  } catch (e) {
    assert(false, e.message);
  }
  same(
    failure("repl:1:1: error: x\n  1 | y\n"),
    `"ename":"Error","evalue":"repl:1:1: error: x","traceback":["repl:1:1: error: x","  1 | y"]`,
    "a failure's value and traceback",
  );
});

test("the kernelspec starts this fishc, and goes where Jupyter looks for it", () => {
  same(
    kernelSpec("/bin/fishc"),
    `{\n  "argv": ["/bin/fishc", "jupyter", "{connection_file}"],\n  "display_name": "Fish",\n  "language": "fish",\n  "interrupt_mode": "signal"\n}\n`,
    "kernel.json",
  );
  same(dataDir("/j", "/x", "linux", "/h"), "/j", "JUPYTER_DATA_DIR");
  same(dataDir("", "", "darwin", "/h"), "/h/Library/Jupyter", "macOS");
  same(dataDir("", "/x", "linux", "/h"), "/x/jupyter", "XDG_DATA_HOME");
  same(dataDir("", "", "linux", "/h"), "/h/.local/share/jupyter", "Linux");
});

test("a value's display data adds HTML, a table or an image to the text console.log prints", () => {
  same(displayed("42", ""), `{"text/plain":"42"}`, "a number has text only");
  same(
    displayed("Html { text: '<b>x</b>' }", "html\n<b>x</b>"),
    `{"text/plain":"Html { text: '<b>x</b>' }","text/html":"<b>x</b>"}`,
    "Html as markup",
  );
  same(
    displayed("Chart", "svg\n<svg></svg>"),
    `{"text/plain":"Chart","image/svg+xml":"<svg></svg>","text/html":"<svg></svg>"}`,
    "SVG chart as image/svg+xml and text/html",
  );
  same(
    displayed("Html", "html\n<svg></svg>"),
    `{"text/plain":"Html","image/svg+xml":"<svg></svg>","text/html":"<svg></svg>"}`,
    "Html wrapping an SVG also emits image/svg+xml",
  );
  same(
    displayed("[...]", `table\n["a","b"]\n["1","x<y"]`),
    `{"text/plain":"[...]","text/html":"<table>\\n<thead><tr><th>a</th><th>b</th></tr></thead>\\n<tbody>\\n<tr><td>1</td><td>x&lt;y</td></tr>\\n</tbody>\\n</table>"}`,
    "rows as a table, escaped",
  );
  same(
    displayed("[ 137, 80 ]", "image\niVBORw0KGgo="),
    `{"text/plain":"[ 137, 80 ]","image/png":"iVBORw0KGgo="}`,
    "PNG bytes as an image",
  );
  same(
    displayed("[ 1, 2 ]", "image\nAQI="),
    `{"text/plain":"[ 1, 2 ]"}`,
    "bytes that aren't an image stay text",
  );
  same(imageType("/9j/4AAQ") ?? "", "image/jpeg", "JPEG");
  same(imageType("R0lGODlhAQ") ?? "", "image/gif", "GIF");
  assert(
    tableOf("not json") === undefined,
    "a table that doesn't read is left out",
  );
});

test("completion and inspection count the cursor in code points, and say where the match goes", () => {
  try {
    const c = cursorOf(`{"code":"\u{1F41F}.le","cursor_pos":4}`);
    same(`${c.at}`, "5", "an astral character is two UTF-16 units");
    same(`${unitsAt("ab", 9)}`, "2", "past the end is the end");
    same(`${pointsAt("\u{1F41F}x", 3)}`, "2", "back to code points");
    same(
      completion("\u{1F41F}.le", ["length"], 3, 5),
      `{"status":"ok","matches":["length"],"cursor_start":2,"cursor_end":4,"metadata":{}}`,
      "completion's range",
    );
  } catch (e) {
    assert(false, e.message);
  }
  same(
    inspection(undefined),
    `{"status":"ok","found":false,"data":{},"metadata":{}}`,
    "nothing there",
  );
  same(
    inspection("a: i64"),
    `{"status":"ok","found":true,"data":{"text/plain":"a: i64","text/markdown":"\`\`\`typescript\\na: i64\\n\`\`\`"},"metadata":{}}`,
    "a name's type",
  );
});

// A request sent on a connection and the reply read back, by its type and content.
async function asked(
  w: Mut<Wire>,
  type: string,
  content: string,
): Promise<Message | null> throws IoError | AbortError {
  await w.stream.write(framed(sent(KEY, "test", type, "{}", content, "")));
  const frames = await w.message();
  return received(KEY, frames);
}

// The iopub messages up to the next idle status, as `type content` lines.
async function published(
  sub: Mut<Wire>,
): Promise<string[]> throws IoError | AbortError {
  let seen: string[] = [];
  while (true) {
    const frames = await sub.message();
    const m = received(KEY, frames);
    if (m === null) continue;
    if (m.type === "status" && m.content.includes("idle")) return seen;
    if (m.type !== "status") seen.push(`${m.type} ${m.content}`);
  }
}

async function connected(port: i64): Promise<TcpStream> throws IoError {
  for (let i = 0; i < 300; i++) {
    try {
      return await TcpStream.connect("127.0.0.1", port);
    } catch (_e) {
      await sleep(100);
    }
  }
  return await TcpStream.connect("127.0.0.1", port);
}

// A session: kernel_info, a binding kept from one cell to the next, a value computed while
// compiling, one a built program prints after its own output, a compile error, an array of
// objects shown as a table, completion of a kept name and a member, and inspection of a name.
async function session(
  ports: Ref<i64[]>,
): Promise<string> throws IoError | AbortError {
  const shellStream = await connected(ports[0]);
  let shell = new Wire(shellStream);
  await shell.open("DEALER");
  const subStream = await connected(ports[1]);
  let sub = new Wire(subStream);
  await sub.open("SUB");
  const hbStream = await connected(ports[4]);
  let hb = new Wire(hbStream);
  await hb.open("REQ");
  const info = await asked(shell, "kernel_info_request", "{}");
  if (info === null || !info.content.includes(`"implementation":"fishc"`))
    return "no kernel_info_reply";
  await published(sub);
  const ping: u8[][] = [[], new TextEncoder().encode("ping")];
  await hb.stream.write(framed(ping));
  const pong = await hb.message();
  if (pong.length !== 2 || new TextDecoder().decode(pong[1]) !== "ping")
    return "the heartbeat didn't echo";
  const cells: [string, string, string][] = [
    ["const a = 20 + 1;", "ok", ""],
    [
      "a * 2",
      "ok",
      `execute_result {"execution_count":2,"data":{"text/plain":"42"},"metadata":{}}`,
    ],
    [
      `function f(): i64 {\n  console.log("working");\n  return a;\n}\nf()`,
      "ok",
      `stream {"name":"stdout","text":"working\\n"}|execute_result {"execution_count":3,"data":{"text/plain":"21"},"metadata":{}}`,
    ],
    ["a + true", "error", "error "],
    [
      '[{ n: a, s: "<x>" }]',
      "ok",
      `execute_result {"execution_count":5,"data":{"text/plain":"[ { n: 21, s: '<x>' } ]","text/html":"<table>\\n<thead><tr><th>n</th><th>s</th></tr></thead>\\n<tbody>\\n<tr><td>21</td><td>&lt;x&gt;</td></tr>\\n</tbody>\\n</table>"},"metadata":{}}`,
    ],
  ];
  for (const [code, status, wanted] of cells) {
    const reply = await asked(
      shell,
      "execute_request",
      `{"code":${JSON.stringify(code)},"silent":false}`,
    );
    if (reply === null || !reply.content.includes(`"status":"${status}"`))
      return `'${code}': ${reply === null ? "no reply" : reply.content}`;
    const all = await published(sub);
    const seen = all.filter((s) => !s.startsWith("execute_input "));
    const got = seen.join("|");
    if (wanted === "error ") {
      if (!got.startsWith("error ")) return `'${code}' published ${got}`;
    } else if (got !== wanted)
      return `'${code}' published ${got}, not ${wanted}`;
  }
  const names = await asked(
    shell,
    "complete_request",
    `{"code":"1 + a","cursor_pos":5}`,
  );
  if (
    names === null ||
    !names.content.includes(`"matches":["a"],"cursor_start":4,"cursor_end":5`)
  )
    return `completing a kept name: ${names === null ? "no reply" : names.content}`;
  const members = await asked(
    shell,
    "complete_request",
    `{"code":"\\"hi\\".len","cursor_pos":8}`,
  );
  if (
    members === null ||
    !members.content.includes(
      `"matches":["length"],"cursor_start":5,"cursor_end":8`,
    )
  )
    return `completing a member: ${members === null ? "no reply" : members.content}`;
  const inspected = await asked(
    shell,
    "inspect_request",
    `{"code":"a + 1","cursor_pos":1,"detail_level":0}`,
  );
  if (
    inspected === null ||
    !inspected.content.includes(`"text/plain":"a: i64"`)
  )
    return `inspecting a name: ${inspected === null ? "no reply" : inspected.content}`;
  const bye = await asked(shell, "shutdown_request", `{"restart":false}`);
  if (bye === null || bye.type !== "shutdown_reply") return "no shutdown_reply";
  return "";
}

test(
  "fishc jupyter answers a client's kernel_info, heartbeat and cells, keeping bindings between cells",
  async () => {
    const root = scratch("fish-jupyter-");
    // Ports the system gives: ones picked from the clock can be taken by another test's
    // connections, which the system numbers from the same range.
    let ports: i64[] = [];
    while (ports.length < 5) {
      const port = freePort();
      if (!ports.includes(port)) ports.push(port);
    }
    const connection = join(root, "kernel.json");
    const log = join(root, "kernel.log");
    try {
      writeFileSync(
        connection,
        `{"ip":"127.0.0.1","transport":"tcp","key":"${KEY}","signature_scheme":"hmac-sha256","shell_port":${ports[0]},"iopub_port":${ports[1]},"stdin_port":${ports[2]},"control_port":${ports[3]},"hb_port":${ports[4]},"kernel_name":"fish"}`,
      );
    } catch (e) {
      assert(false, e.message);
    }
    let child: ChildProcess | null = null;
    try {
      // The kernel's stderr goes to a file, so a session it ends early says why.
      child = spawn(
        "sh",
        ["-c", 'exec "$0" jupyter "$1" 2>"$2"', fishcPath(), connection, log],
        { cwd: root, stdio: "ignore" },
      );
    } catch (e) {
      assert(false, `can't run fishc: ${e.message}`);
    }
    let failed = "";
    try {
      failed = await session(ports);
    } catch (e) {
      failed = `the client failed: ${e.message}`;
    }
    // A session that stopped early never asked the kernel to shut down.
    if (failed !== "") child!.kill("SIGTERM");
    const code = await child!.exited;
    if (failed !== "" && existsSync(log)) {
      try {
        failed += `\nthe kernel's stderr:\n${readFileSync(log, "utf8")}`;
      } catch (_e) {}
    }
    spawnSync("pkill", ["-9", "-f", root]);
    assert(failed === "", failed);
    assert(code === 0, `fishc jupyter exited with ${code}`);
    removed(root);
  },
  { timeout: 600_000 },
);
