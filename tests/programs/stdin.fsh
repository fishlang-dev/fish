// Reading standard input: readLine, and the stdin module's lines, text and bytes, from one buffer.

// case: stdin_lines
// stdin: "one\ntwo\nthree\n"
// expect: [one]
// expect: [two]
// expect: [three]
// expect: done
async function main() {
  for await (const line of stdin.lines()) console.log(`[${line}]`);
  console.log("done");
}

// case: stdin_empty
// stdin: ""
// expect: none
// expect: lines: 0
// expect: text: []
// expect: bytes: 0
async function main() {
  const line = await readLine();
  console.log(line ?? "none");
  let n = 0;
  for await (const _ of stdin.lines()) n++;
  console.log(`lines: ${n}`);
  const text = await stdin.text();
  console.log(`text: [${text}]`);
  const bytes = await stdin.bytes();
  console.log(`bytes: ${bytes.length}`);
}

// case: stdin_no_trailing_newline
// stdin: "a\nlast"
// expect: [a]
// expect: [last]
// expect: end
async function main() {
  while (true) {
    const line = await readLine();
    if (line === null) break;
    console.log(`[${line}]`);
  }
  console.log("end");
}

// case: stdin_crlf
// stdin: "dos\r\nline\r\n\r\nbare\r"
// expect: [dos]
// expect: [line]
// expect: []
// expect: [bare]
async function main() {
  for await (const line of stdin.lines()) console.log(`[${line}]`);
}

// case: stdin_blank_lines
// stdin: "\n\nx\n"
// expect: 3 lines, the last [x]
async function main() {
  let all: string[] = [];
  for await (const line of stdin.lines()) all.push(line);
  console.log(`${all.length} lines, the last [${all[2]}]`);
}

// case: stdin_mixed
// stdin: "head\nmiddle\nnext\ntail one\ntail two"
// expect: head
// expect: middle
// expect: next
// expect: [tail one\ntail two]
async function main() {
  const head = await readLine();
  console.log(head ?? "none");
  for await (const line of stdin.lines()) {
    console.log(line);
    if (line === "middle") break;
  }
  const next = await readLine();
  console.log(next ?? "none");
  const rest = await stdin.text();
  console.log(`[${rest.replaceAll("\n", "\\n")}]`);
}

// case: stdin_utf8
// stdin: "héllo wörld\n日本語\n👍🏽\n"
// expect: héllo wörld 11
// expect: 日本語 3
// expect: 👍🏽 4
async function main() {
  for await (const line of stdin.lines()) console.log(`${line} ${line.length}`);
}

// case: stdin_bytes
// stdin: "ab\né"
// expect: 97 98 10 195 169
async function main() {
  const bytes = await stdin.bytes();
  console.log(bytes.map((b) => String(b)).join(" "));
}

// case: stdin_import
// stdin: "x\ny\n"
// expect: x+y
import { text } from "stdin";
async function main() {
  const all = await text();
  console.log(all.trim().split("\n").join("+"));
}


// case: stdin_read_file_sync
// stdin: "first\nhé rest\n"
// expect: first
// expect: 9 [hé rest]
// expect: 0
// readFileSync(0) reads through readLine's buffer, so it gives what a line read left.
import { readFileSync } from "node:fs";
async function main(): Promise<void> throws IoError {
  const first = await readLine();
  console.log(first);
  const rest = readFileSync(0);
  console.log(rest.length, `[${new TextDecoder().decode(rest).trim()}]`);
  console.log(readFileSync(0, "utf8").length);
}

// case: stdin_line_a_dropped_read_waited_for
// stdin: "first\nsecond\nrest\n"
// expect: lost
// expect: first
// expect: second
// expect: [rest]
// A read dropped while it waits takes nothing: the next one gives what it would have given.
async function lost(): Promise<string | null> {
  return "lost";
}

async function main() {
  const a = await Promise.race([readLine(), lost()]);
  console.log(a ?? "none");
  await sleep(50);
  const b = await readLine();
  console.log(b ?? "none");
  await Promise.race([stdin.text(), lost()]);
  await sleep(50);
  const c = await readLine();
  console.log(c ?? "none");
  const d = await stdin.text();
  console.log(`[${d.trim()}]`);
}

// case: stdin_readers_at_once
// stdin: "a\nb\nc\n"
// expect: a b c none
async function main() {
  const [a, b, c, d] = await Promise.all([readLine(), readLine(), readLine(), readLine()]);
  console.log(a ?? "none", b ?? "none", c ?? "none", d ?? "none");
}
// case: stdin_lines_paused_while_waiting
// stdin: "one\ntwo\n"
// expect: late
// expect: one
// expect: two
// A generator left waiting for a line holds up no other reader, and takes nothing until it goes on.
import { lines } from "std:stdin";

async function next(g: Mut<AsyncGenerator<string>>): Promise<string> {
  const step = await g.next();
  return step.done === false ? step.value : "end";
}

async function late(): Promise<string> {
  return "late";
}

async function main() {
  let g = lines();
  const first = await Promise.race([next(g), late()]);
  console.log(first);
  await sleep(30);
  const line = await readLine();
  console.log(line ?? "none");
  const second = await next(g);
  console.log(second);
}
// case: stdin_keys_left_early
// stdin: "a\u001b[Bbname\nlast"
// expect: a
// expect: down
// expect: bname
// expect: l
// expect: a s t
// A loop over keys left early leaves what was typed after its last key to the next reader.
import { keys } from "std:cli";

async function main() {
  for await (const k of keys()) {
    console.log(k.name);
    if (k.name === "down") break;
  }
  const line = await readLine();
  console.log(line ?? "none");
  for await (const k of keys()) {
    console.log(k.name);
    break;
  }
  let rest: string[] = [];
  for await (const k of keys()) rest.push(k.name);
  console.log(rest.join(" "));
}
