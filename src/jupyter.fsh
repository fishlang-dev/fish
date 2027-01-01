import { createHmac, randomUUID } from "std:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { homedir } from "std:os";
import { join } from "std:path";

// `fishc jupyter`: Jupyter's messaging protocol (version 5.3) over ZMTP 3.0, the framing ZeroMQ
// speaks, with its NULL mechanism and each message signed with HMAC-SHA256 under the connection
// file's key. A kernel only binds, so only the server side is here, on the runtime's TCP sockets;
// running a cell is the repl's, in main.fsh.

// What Jupyter's connection file says: where to listen and the key messages are signed with.
export type Connection = {
  ip: string;
  transport: string;
  key: string;
  signature_scheme: string;
  shell_port: i64;
  iopub_port: i64;
  stdin_port: i64;
  control_port: i64;
  hb_port: i64;
};

/** @throws {Error | IoError} */
export function readConnection(path: string): Connection {
  const c = connectionOf(path);
  if (c.transport !== "tcp")
    throw new Error(
      `fishc jupyter: the connection file asks for transport '${c.transport}'; only 'tcp' is supported`,
    );
  if (c.key !== "" && c.signature_scheme !== "hmac-sha256")
    throw new Error(
      `fishc jupyter: the connection file asks for signature scheme '${c.signature_scheme}'; only 'hmac-sha256' is supported`,
    );
  return c;
}

/** @throws {Error} */
function connectionOf(path: string): Connection {
  try {
    return JSON.parse<Connection>(readFileSync(path, "utf8"));
  } catch (e) {
    throw new Error(
      `fishc jupyter: can't read the connection file '${path}': ${(e as { message: string }).message}`,
    );
  }
}

// A message's parts as Jupyter's JSON text, and its type from the header.
export type Message = {
  header: string;
  parent: string;
  metadata: string;
  content: string;
  type: string;
};

const DELIMITER = "<IDS|MSG>";

// The signature of a message's four JSON parts, or nothing when the key is empty, which turns
// signing off.
export function signature(key: string, parts: Ref<string[]>): string {
  if (key === "") return "";
  let h = createHmac("sha256", key);
  for (const p of parts) h.update(p);
  return h.digest("hex");
}

// Whether two signatures are equal, taking the same time wherever they differ, so comparing
// leaks nothing of the right one. Stage 0's std has no timingSafeEqual.
function same(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  let diff: u8 = 0;
  for (let i: usize = 0; i < a.length; i++) diff = diff | (a[i] ^ b[i]);
  return diff === 0;
}

// A message's frames read as a Message, or null when it has no delimiter, too few parts, a header
// without a type, or a signature that doesn't match, all of which are dropped unanswered.
export function received(key: string, frames: Ref<u8[][]>): Message | null {
  let text: string[] = [];
  for (const f of frames) text.push(new TextDecoder().decode(f));
  const at = text.indexOf(DELIMITER);
  if (at < 0 || (text.length as i64) < at + 6) return null;
  const parts = text.slice(at + 2, at + 6);
  if (
    !same(
      new TextEncoder().encode(signature(key, parts)),
      frames[(at + 1) as usize],
    )
  )
    return null;
  let type: string;
  try {
    type = JSON.parse<{ msg_type: string }>(parts[0]).msg_type;
  } catch (_e) {
    return null;
  }
  return {
    header: parts[0],
    parent: parts[1],
    metadata: parts[2],
    content: parts[3],
    type,
  };
}

// A message's frames: the topic an iopub message is published under, the delimiter, the signature,
// a new header, the request it answers as parent, no metadata, and the content.
export function sent(
  key: string,
  session: string,
  type: string,
  parent: string,
  content: string,
  topic: string,
): u8[][] {
  const header = `{"msg_id":${JSON.stringify(randomUUID())},"session":${JSON.stringify(session)},"username":"fishc","date":${JSON.stringify(new Date().toISOString())},"msg_type":${JSON.stringify(type)},"version":"5.3"}`;
  const parts = [header, parent, "{}", content];
  let out: u8[][] = [];
  if (topic !== "") out.push(new TextEncoder().encode(topic));
  out.push(new TextEncoder().encode(DELIMITER));
  out.push(new TextEncoder().encode(signature(key, parts)));
  for (const p of parts) out.push(new TextEncoder().encode(p));
  return out;
}

// Frames as ZMTP writes them: a flags byte (1 when more frames follow, 2 for an 8-byte size), the
// size, then the bytes.
export function framed(frames: Ref<u8[][]>): u8[] {
  let out: u8[] = [];
  for (let i: usize = 0; i < frames.length; i++) {
    const f: Ref<u8[]> = frames[i];
    const more: u8 = i + 1 < frames.length ? 1 : 0;
    if (f.length > 255) {
      out.push(more | 2);
      for (let k: i64 = 7; k >= 0; k--)
        out.push(((f.length as u64) >> ((k * 8) as u64)) as u8);
    } else {
      out.push(more);
      out.push(f.length as u8);
    }
    for (const b of f) out.push(b);
  }
  return out;
}

// ZMTP 3.0's greeting: the signature, version 3.0, the NULL mechanism, and as-server unset, which
// NULL ignores.
export function greeting(): u8[] {
  let g: u8[] = [0xff, 0, 0, 0, 0, 0, 0, 0, 0, 0x7f, 3, 0];
  for (const b of new TextEncoder().encode("NULL")) g.push(b);
  while (g.length < 64) g.push(0);
  return g;
}

// The NULL mechanism's READY command, naming this end's socket type.
export function ready(socketType: string): u8[] {
  const name = new TextEncoder().encode("Socket-Type");
  const value = new TextEncoder().encode(socketType);
  let body: u8[] = [5];
  for (const b of new TextEncoder().encode("READY")) body.push(b);
  body.push(name.length as u8);
  for (const b of name) body.push(b);
  body.push(0);
  body.push(0);
  body.push(0);
  body.push(value.length as u8);
  for (const b of value) body.push(b);
  let out: u8[] = [4, body.length as u8];
  for (const b of body) out.push(b);
  return out;
}

// One ZMTP peer, holding what it read past the last frame. Either end greets the same way, so the
// tests use it as a client too.
export class Wire {
  stream: TcpStream;
  buffer: u8[] = [];

  constructor(stream: TcpStream) {
    this.stream = stream;
  }

  // Greets the peer and says what kind of socket this end is.
  async open(
    this: Mut<this>,
    socketType: string,
  ): Promise<void> throws IoError | AbortError {
    await this.stream.write(greeting());
    await this.take(64);
    await this.stream.write(ready(socketType));
  }

  async take(
    this: Mut<this>,
    n: usize,
  ): Promise<u8[]> throws IoError | AbortError {
    while (this.buffer.length < n) {
      const got = await this.stream.read(65536);
      if (got.length === 0)
        throw new IoError("the Jupyter client closed the connection");
      for (const b of got) this.buffer.push(b);
    }
    const rest = this.buffer.splice(n as i64);
    const head = this.buffer.clone();
    this.buffer = rest;
    return head;
  }

  // The next message's frames, skipping commands: the peer's READY, and a subscriber's SUBSCRIBE.
  async message(this: Mut<this>): Promise<u8[][]> throws IoError | AbortError {
    let frames: u8[][] = [];
    while (true) {
      const head = await this.take(1);
      const flags = head[0];
      let size: usize = 0;
      const sized = await this.take((flags & 2) !== 0 ? 8 : 1);
      for (const b of sized) size = size * 256 + (b as usize);
      const body = await this.take(size);
      if ((flags & 4) !== 0) continue;
      frames.push(body);
      if ((flags & 1) === 0) return frames;
    }
  }
}

// A request on the shell or control socket, and where its reply goes back to the connection it
// came on.
export type Request = { message: Message; back: Channel<u8[]> };

// What the iopub task is handed: a subscriber that connected, or a message to publish.
type Published = { peer: Wire | null; bytes: u8[] };

// The kernel's sockets, bound: requests arrive on `requests` one at a time, in the order the
// connections' tasks read them.
export class Kernel {
  key: string;
  session: string;
  requests: Channel<Request>;
  iopub: Channel<Published>;

  constructor(
    key: string,
    requests: Channel<Request>,
    iopub: Channel<Published>,
  ) {
    this.key = key;
    this.session = randomUUID();
    this.requests = requests;
    this.iopub = iopub;
  }

  /** @throws {IoError} */
  static async open(c: Ref<Connection>): Promise<Kernel> throws IoError {
    const requests = new Channel<Request>(16);
    const iopub = new Channel<Published>(64);
    const shell = await TcpListener.bind(c.ip, c.shell_port);
    const control = await TcpListener.bind(c.ip, c.control_port);
    const stdin = await TcpListener.bind(c.ip, c.stdin_port);
    const publisher = await TcpListener.bind(c.ip, c.iopub_port);
    const hb = await TcpListener.bind(c.ip, c.hb_port);
    spawn(routed(shell, c.key, requests.clone()));
    spawn(routed(control, c.key, requests.clone()));
    spawn(ignored(stdin));
    spawn(subscribed(publisher, iopub.clone()));
    spawn(publishing(iopub.clone()));
    spawn(beating(hb));
    return new Kernel(c.key, requests, iopub);
  }

  // Publishes a message on iopub, as an answer to `parent`.
  async publish(
    this: Ref<this>,
    parent: Ref<Message>,
    type: string,
    content: string,
  ): Promise<void> {
    const frames = sent(
      this.key,
      this.session,
      type,
      parent.header,
      content,
      `kernel.${type}`,
    );
    await this.iopub.send({ peer: null, bytes: framed(frames) });
  }

  // Answers a request on the connection it came from.
  async reply(
    this: Ref<this>,
    request: Ref<Request>,
    type: string,
    content: string,
  ): Promise<void> {
    const frames = sent(
      this.key,
      this.session,
      type,
      request.message.header,
      content,
      "",
    );
    await request.back.send(framed(frames));
  }
}

// Each ROUTER connection's requests, handed on one at a time; the next is read once this one's
// reply is written.
async function routed(
  listener: TcpListener,
  key: string,
  requests: Channel<Request>,
): Promise<void> {
  while (true) {
    try {
      const stream = await listener.accept();
      spawn(routing(new Wire(stream), key, requests.clone()));
    } catch (_e) {
      return;
    }
  }
}

async function routing(
  wire: Wire,
  key: string,
  requests: Channel<Request>,
): Promise<void> {
  let w = wire;
  try {
    await w.open("ROUTER");
    while (true) {
      const frames = await w.message();
      const message = received(key, frames);
      if (message === null) continue;
      const back = new Channel<u8[]>(1);
      await requests.send({ message, back: back.clone() });
      const answer = await back.receive();
      if (answer === null) return;
      await w.stream.write(answer);
    }
  } catch (_e) {}
}

// Input requests aren't made, so stdin connections are greeted and read to their end.
async function ignored(listener: TcpListener): Promise<void> {
  while (true) {
    try {
      const stream = await listener.accept();
      spawn(drained(new Wire(stream), "ROUTER"));
    } catch (_e) {
      return;
    }
  }
}

async function drained(wire: Wire, socketType: string): Promise<void> {
  let w = wire;
  try {
    await w.open(socketType);
    while (true) await w.message();
  } catch (_e) {}
}

// Each subscriber, greeted, handed to the task publishing.
async function subscribed(
  listener: TcpListener,
  iopub: Channel<Published>,
): Promise<void> {
  while (true) {
    try {
      const stream = await listener.accept();
      spawn(greeted(new Wire(stream), iopub.clone()));
    } catch (_e) {
      return;
    }
  }
}

async function greeted(wire: Wire, iopub: Channel<Published>): Promise<void> {
  let w = wire;
  try {
    await w.open("PUB");
    await iopub.send({ peer: w, bytes: [] });
  } catch (_e) {}
}

// Writes each published message to every subscriber, as a PUB socket does, dropping one whose
// connection fails. Subscriptions aren't read: every subscriber gets everything, and Jupyter's
// clients subscribe to everything.
async function publishing(iopub: Channel<Published>): Promise<void> {
  let peers: Wire[] = [];
  while (true) {
    const next = await iopub.receive();
    if (next === null) return;
    if (next.peer !== null) {
      peers.push(next.peer);
      continue;
    }
    let kept: Wire[] = [];
    while (peers.length > 0) {
      let p = peers.shift()!;
      try {
        await p.stream.write(next.bytes.clone());
        kept.push(p);
      } catch (_e) {}
    }
    peers = kept;
  }
}

// The heartbeat: every message echoed back, from tasks of its own so a cell that takes a while
// doesn't make the frontend think the kernel died.
async function beating(listener: TcpListener): Promise<void> {
  while (true) {
    try {
      const stream = await listener.accept();
      spawn(echoing(new Wire(stream)));
    } catch (_e) {
      return;
    }
  }
}

async function echoing(wire: Wire): Promise<void> {
  let w = wire;
  try {
    await w.open("REP");
    while (true) {
      const frames = await w.message();
      await w.stream.write(framed(frames));
    }
  } catch (_e) {}
}

// What `execute_request` asks for.
export type Execute = { code: string; silent: boolean; storeHistory: boolean };

/** @throws {JsonError} */
export function executeOf(content: string): Execute {
  const c = JSON.parse<{
    code: string;
    silent?: boolean;
    store_history?: boolean;
  }>(content);
  const silent = c.silent ?? false;
  return { code: c.code, silent, storeHistory: c.store_history ?? !silent };
}

// The language a notebook says its cells are in. TypeScript's highlighting fits Fish's syntax.
export function kernelInfo(version: string): string {
  return `{"status":"ok","protocol_version":"5.3","implementation":"fishc","implementation_version":${JSON.stringify(version)},"language_info":{"name":"fish","version":${JSON.stringify(version)},"mimetype":"text/x-fish","file_extension":".fsh","codemirror_mode":"typescript","pygments_lexer":"typescript"},"banner":${JSON.stringify(`Fish ${version}`)},"help_links":[]}`;
}

// The reply to a request that needs nothing of the session, or nothing for a type the kernel
// doesn't answer here, which the protocol lets it leave unanswered. `complete` is the repl's test for
// whether a cell's brackets, strings and comments are all closed.
/** @throws {JsonError} */
export function answered(
  type: string,
  content: string,
  version: string,
  complete: boolean,
): { type: string; content: string } | undefined {
  if (type === "kernel_info_request")
    return { type: "kernel_info_reply", content: kernelInfo(version) };
  if (type === "is_complete_request")
    return {
      type: "is_complete_reply",
      content: complete
        ? `{"status":"complete"}`
        : `{"status":"incomplete","indent":""}`,
    };
  if (type === "comm_info_request")
    return { type: "comm_info_reply", content: `{"status":"ok","comms":{}}` };
  if (type === "history_request")
    return { type: "history_reply", content: `{"status":"ok","history":[]}` };
  if (type === "shutdown_request") {
    const restart = JSON.parse<{ restart?: boolean }>(content).restart ?? false;
    return {
      type: "shutdown_reply",
      content: `{"status":"ok","restart":${restart}}`,
    };
  }
  return undefined;
}

// What `complete_request` and `inspect_request` ask about: a cell's code and the cursor in it, as
// UTF-16 offsets the compiler's are, from the code points Jupyter counts.
export type Cursor = { code: string; at: usize };

/** @throws {JsonError} */
export function cursorOf(content: string): Cursor {
  const c = JSON.parse<{ code: string; cursor_pos: i64 }>(content);
  return {
    code: c.code,
    at: unitsAt(c.code, c.cursor_pos < 0 ? 0 : (c.cursor_pos as usize)),
  };
}

// The UTF-16 offset of the code point `points` into `text`, clamped to its end.
export function unitsAt(text: string, points: usize): usize {
  let units: usize = 0;
  let n: usize = 0;
  for (const c of text) {
    if (n === points) break;
    units += c.length;
    n++;
  }
  return units;
}

// The code points in `text` before the UTF-16 offset `units`.
export function pointsAt(text: string, units: usize): usize {
  let at: usize = 0;
  let n: usize = 0;
  for (const c of text) {
    if (at >= units) break;
    at += c.length;
    n++;
  }
  return n;
}

// `complete_reply`'s content: `matches` replace the code from `start` to the cursor, both UTF-16
// offsets into `code`.
export function completion(
  code: string,
  matches: Ref<string[]>,
  start: usize,
  end: usize,
): string {
  return `{"status":"ok","matches":${JSON.stringify(matches)},"cursor_start":${pointsAt(code, start)},"cursor_end":${pointsAt(code, end)},"metadata":{}}`;
}

// `inspect_reply`'s content: what is at the cursor, as hovering names it, or nothing found.
export function inspection(shown: string | undefined): string {
  if (shown === undefined)
    return `{"status":"ok","found":false,"data":{},"metadata":{}}`;
  return `{"status":"ok","found":true,"data":{"text/plain":${JSON.stringify(shown)},"text/markdown":${JSON.stringify("```typescript\n" + shown + "\n```")}},"metadata":{}}`;
}

// A cell's value as Jupyter's display data: the text `console.log` prints it as, and the richer
// form its program printed, `rich`, when its type has one: its form's name on a line, then markup
// for `html`, SVG markup for `svg`, base64 for `image`, shown only when the bytes are a PNG, JPEG
// or GIF, or for `table` a JSON array of the columns' names and one per row.
export function displayed(plain: string, rich: string): string {
  let data = `{"text/plain":${JSON.stringify(plain)}`;
  const nl = rich.indexOf("\n");
  const kind = nl < 0 ? rich : rich.slice(0, nl);
  const body = nl < 0 ? "" : rich.slice(nl + 1);
  if (kind === "html") {
    if (body.trimStart().startsWith("<svg"))
      data += `,"image/svg+xml":${JSON.stringify(body)}`;
    data += `,"text/html":${JSON.stringify(body)}`;
  } else if (kind === "svg") {
    data += `,"image/svg+xml":${JSON.stringify(body)},"text/html":${JSON.stringify(body)}`;
  } else if (kind === "image") {
    const mime = imageType(body.trim());
    if (mime !== undefined)
      data += `,${JSON.stringify(mime)}:${JSON.stringify(body.trim())}`;
  } else if (kind === "table") {
    const html = tableOf(body);
    if (html !== undefined) data += `,"text/html":${JSON.stringify(html)}`;
  }
  return data + "}";
}

// The image type base64 text holds, by the signature its first bytes encode.
export function imageType(base64: string): string | undefined {
  if (base64.startsWith("iVBORw0KGgo")) return "image/png";
  if (base64.startsWith("/9j/")) return "image/jpeg";
  if (base64.startsWith("R0lGODdh") || base64.startsWith("R0lGODlh"))
    return "image/gif";
  return undefined;
}

// A table's lines, each a JSON array of strings, the first the columns' names, as an HTML table.
export function tableOf(lines: string): string | undefined {
  let rows: string[][] = [];
  try {
    for (const line of lines.split("\n"))
      if (line !== "") rows.push(JSON.parse<string[]>(line));
  } catch (_e) {
    return undefined;
  }
  if (rows.length === 0) return undefined;
  let html = "<table>\n<thead><tr>";
  for (const name of rows[0]) html += `<th>${escaped(name)}</th>`;
  html += "</tr></thead>\n<tbody>\n";
  for (let i: usize = 1; i < rows.length; i++) {
    html += "<tr>";
    for (const cell of rows[i]) html += `<td>${escaped(cell)}</td>`;
    html += "</tr>\n";
  }
  return html + "</tbody>\n</table>";
}

function escaped(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

// What `execute_reply` says, and what `error` publishes, for a cell that failed: the error's first
// line as its value and the whole text as its traceback.
export function failure(stderr: string): string {
  const text = stderr.trim() === "" ? "the cell failed" : stderr.trimEnd();
  return `"ename":"Error","evalue":${JSON.stringify(text.split("\n")[0])},"traceback":${JSON.stringify(text.split("\n"))}`;
}

// The kernelspec that tells Jupyter how to start this fishc as a kernel. Jupyter interrupts a
// kernel by signalling its process group, which stops the program a cell is running.
export function kernelSpec(fishc: string): string {
  return `{\n  "argv": [${JSON.stringify(fishc)}, "jupyter", "{connection_file}"],\n  "display_name": "Fish",\n  "language": "fish",\n  "interrupt_mode": "signal"\n}\n`;
}

// Where Jupyter looks for a user's kernelspecs: JUPYTER_DATA_DIR, else the platform's data
// directory, as `jupyter --data-dir` prints it.
export function dataDir(
  jupyterDataDir: string,
  xdgDataHome: string,
  platform: string,
  home: string,
): string {
  if (jupyterDataDir !== "") return jupyterDataDir;
  if (platform === "darwin") return join(home, "Library", "Jupyter");
  return join(
    xdgDataHome !== "" ? xdgDataHome : join(home, ".local", "share"),
    "jupyter",
  );
}

// Writes the kernelspec for the user and gives where it went.
/** @throws {IoError} */
export function install(fishc: string): string {
  const dir = join(
    dataDir(
      process.env.JUPYTER_DATA_DIR ?? "",
      process.env.XDG_DATA_HOME ?? "",
      process.platform,
      homedir(),
    ),
    "kernels",
    "fish",
  );
  mkdirSync(dir, { recursive: true });
  const file = join(dir, "kernel.json");
  writeFileSync(file, kernelSpec(fishc));
  return file;
}
