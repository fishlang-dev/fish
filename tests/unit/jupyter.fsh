// `fishc jupyter`: the wire format in process through the compiler's jupyter module, and a whole
// session through the fishc binary, as a Jupyter client talks to it.
import type { Subprocess } from "bun";
import { spawnSync } from "node:child_process";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { answered, dataDir, executeOf, failure, framed, greeting, kernelSpec, ready, received, sent, signature, Wire, type Message } from "../../src/jupyter.fsh";
import { fishcPath, removed, same, scratch } from "./support.fsh";

const KEY = "a0436f6c-1916-498b-8eb9-e81ab9368e84";

test("frames carry a more flag, and an 8-byte size past 255 bytes", () => {
  const short: u8[][] = [[1, 2], [3]];
  same(JSON.stringify(framed(short)), "[1,2,1,2,0,1,3]", "two short frames");
  let long: u8[] = [];
  for (let i = 0; i < 300; i++) long.push(7);
  const one: u8[][] = [long];
  const bytes = framed(one);
  same(JSON.stringify(bytes.slice(0, 9)), "[2,0,0,0,0,0,0,1,44]", "a long frame's flags and size");
  assert(bytes.length === 309, `a long frame is ${bytes.length} bytes`);
});

test("the greeting is ZMTP 3.0 with the NULL mechanism, and READY names the socket type", () => {
  const g = greeting();
  assert(g.length === 64 && g[0] === 0xff && g[9] === 0x7f && g[10] === 3 && g[11] === 0, "the greeting's signature and version");
  same(new TextDecoder().decode(g.slice(12, 16)), "NULL", "the mechanism");
  const r = ready("ROUTER");
  assert(r[0] === 4 && (r[1] as usize) === r.length - 2, "READY is a short command frame");
  same(new TextDecoder().decode(r.slice(3, 8)), "READY", "the command's name");
  same(new TextDecoder().decode(r.slice(r.length - 6)), "ROUTER", "the socket type");
});

test("messages are signed with HMAC-SHA256 over their four parts, and an empty key turns signing off", () => {
  const parts = [`{"msg_type":"execute_request"}`, "{}", "{}", `{"code":"1 + 1"}`];
  same(signature("k", parts), "5c4c9a501089cac42ba8bbb1a8a78c09184c28c6062c75cce772e6963eaecce0", "the signature pyzmq's client gives");
  same(signature("", parts), "", "no key");
});

test("a message sent reads back, and one with a wrong signature or no delimiter is dropped", () => {
  const frames = sent(KEY, "s", "kernel_info_request", "{}", "{}", "");
  const got = received(KEY, frames);
  assert(got !== null, "a signed message reads back");
  if (got !== null) {
    same(got.type, "kernel_info_request", "its type");
    same(got.parent, "{}", "its parent");
  }
  assert(received("other key", frames) === null, "a message signed with another key");
  const topped = sent(KEY, "s", "status", "{}", `{"execution_state":"idle"}`, "kernel.status");
  same(new TextDecoder().decode(topped[0]), "kernel.status", "an iopub topic comes first");
  assert(received(KEY, topped) !== null, "a topic before the delimiter is skipped");
  const bare: u8[][] = [new TextEncoder().encode("{}")];
  assert(received(KEY, bare) === null, "no delimiter");
});

test("requests that need nothing of the session are answered from their content alone", () => {
  try {
    const info = answered("kernel_info_request", "{}", "9.9.9", true);
    assert(info !== undefined && info.type === "kernel_info_reply" && info.content.includes(`"file_extension":".fsh"`), "kernel_info");
    const open = answered("is_complete_request", `{"code":"f("}`, "9.9.9", false);
    same(open!.content, `{"status":"incomplete","indent":""}`, "an open cell");
    same(answered("shutdown_request", `{"restart":true}`, "9.9.9", true)!.content, `{"status":"ok","restart":true}`, "a restart");
    same(answered("complete_request", `{"code":"ab","cursor_pos":2}`, "9.9.9", true)!.content, `{"status":"ok","matches":[],"cursor_start":2,"cursor_end":2,"metadata":{}}`, "no completions yet");
    assert(answered("made_up_request", "{}", "9.9.9", true) === undefined, "an unknown request is left unanswered");
    const run = executeOf(`{"code":"1","silent":true,"store_history":true,"user_expressions":{}}`);
    assert(run.silent && run.storeHistory, "silent and store_history read");
    assert(executeOf(`{"code":"1","silent":true}`).storeHistory === false, "a silent cell isn't counted unless it asks");
  } catch (e) {
    assert(false, e.message);
  }
  same(failure("repl:1:1: error: x\n  1 | y\n"), `"ename":"Error","evalue":"repl:1:1: error: x","traceback":["repl:1:1: error: x","  1 | y"]`, "a failure's value and traceback");
});

test("the kernelspec starts this fishc, and goes where Jupyter looks for it", () => {
  same(kernelSpec("/bin/fishc"), `{\n  "argv": ["/bin/fishc", "jupyter", "{connection_file}"],\n  "display_name": "Fish",\n  "language": "fish",\n  "interrupt_mode": "signal"\n}\n`, "kernel.json");
  same(dataDir("/j", "/x", "linux", "/h"), "/j", "JUPYTER_DATA_DIR");
  same(dataDir("", "", "darwin", "/h"), "/h/Library/Jupyter", "macOS");
  same(dataDir("", "/x", "linux", "/h"), "/x/jupyter", "XDG_DATA_HOME");
  same(dataDir("", "", "linux", "/h"), "/h/.local/share/jupyter", "Linux");
});

// A request sent on a connection and the reply read back, by its type and content.
async function asked(w: Mut<Wire>, type: string, content: string): Promise<Message | null> throws IoError | AbortError {
  await w.stream.write(framed(sent(KEY, "test", type, "{}", content, "")));
  const frames = await w.message();
  return received(KEY, frames);
}

// The iopub messages up to the next idle status, as `type content` lines.
async function published(sub: Mut<Wire>): Promise<string[]> throws IoError | AbortError {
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
// compiling, one a built program prints after its own output, and a compile error.
async function session(base: i64): Promise<string> throws IoError | AbortError {
  const shellStream = await connected(base);
  let shell = new Wire(shellStream);
  await shell.open("DEALER");
  const subStream = await connected(base + 1);
  let sub = new Wire(subStream);
  await sub.open("SUB");
  const hbStream = await connected(base + 4);
  let hb = new Wire(hbStream);
  await hb.open("REQ");
  const info = await asked(shell, "kernel_info_request", "{}");
  if (info === null || !info.content.includes(`"implementation":"fishc"`)) return "no kernel_info_reply";
  await published(sub);
  const ping: u8[][] = [[], new TextEncoder().encode("ping")];
  await hb.stream.write(framed(ping));
  const pong = await hb.message();
  if (pong.length !== 2 || new TextDecoder().decode(pong[1]) !== "ping") return "the heartbeat didn't echo";
  const cells: [string, string, string][] = [
    ["const a = 20 + 1;", "ok", ""],
    ["a * 2", "ok", `execute_result {"execution_count":2,"data":{"text/plain":"42"},"metadata":{}}`],
    [`function f(): i64 {\n  console.log("working");\n  return a;\n}\nf()`, "ok", `stream {"name":"stdout","text":"working\\n"}|execute_result {"execution_count":3,"data":{"text/plain":"21"},"metadata":{}}`],
    ["a + true", "error", "error "],
  ];
  for (const [code, status, wanted] of cells) {
    const reply = await asked(shell, "execute_request", `{"code":${JSON.stringify(code)},"silent":false}`);
    if (reply === null || !reply.content.includes(`"status":"${status}"`)) return `'${code}': ${reply === null ? "no reply" : reply.content}`;
    const all = await published(sub);
    const seen = all.filter((s) => !s.startsWith("execute_input "));
    const got = seen.join("|");
    if (wanted === "error ") {
      if (!got.startsWith("error ")) return `'${code}' published ${got}`;
    } else if (got !== wanted) return `'${code}' published ${got}, not ${wanted}`;
  }
  const bye = await asked(shell, "shutdown_request", `{"restart":false}`);
  if (bye === null || bye.type !== "shutdown_reply") return "no shutdown_reply";
  return "";
}

test("fishc jupyter answers a client's kernel_info, heartbeat and cells, keeping bindings between cells", async () => {
  const root = scratch("fish-jupyter-");
  const base: i64 = 40000 + Date.now() % 20000;
  const connection = join(root, "kernel.json");
  try {
    writeFileSync(connection, `{"ip":"127.0.0.1","transport":"tcp","key":"${KEY}","signature_scheme":"hmac-sha256","shell_port":${base},"iopub_port":${base + 1},"stdin_port":${base + 2},"control_port":${base + 3},"hb_port":${base + 4},"kernel_name":"fish"}`);
  } catch (e) {
    assert(false, e.message);
  }
  let child: Subprocess | null = null;
  try {
    child = Bun.spawn([fishcPath(), "jupyter", connection], { cwd: root, stdout: "ignore", stderr: "ignore" });
  } catch (e) {
    assert(false, `can't run fishc: ${e.message}`);
  }
  let failed = "";
  try {
    failed = await session(base);
  } catch (e) {
    failed = `the client failed: ${e.message}`;
  }
  const code = await child!.exited;
  spawnSync("pkill", ["-9", "-f", root]);
  assert(failed === "", failed);
  assert(code === 0, `fishc jupyter exited with ${code}`);
  removed(root);
}, { timeout: 600_000 });
