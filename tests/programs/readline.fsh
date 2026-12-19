// node:readline: createInterface over standard input, question() and 'for await' over its lines.

// case: readline_question
// stdin: "Ada\r\n"
// expect: What is your name? Hello, Ada!
import readline from "node:readline";
import process from "node:process";
function main() {
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  rl.question("What is your name? ", (name) => {
    console.log(`Hello, ${name}!`);
    rl.close();
  });
}

// case: readline_lines
// stdin: "one\ntwo\r\nthree"
// expect: [one]
// expect: [two]
// expect: [three]
// expect: lines: 3
import { createInterface } from "node:readline";
import process from "node:process";
async function main() {
  const rl = createInterface({ input: process.stdin, crlfDelay: 100.0 });
  let n = 0;
  for await (const line of rl) {
    console.log(`[${line}]`);
    n++;
  }
  console.log(`lines: ${n}`);
}

// case: readline_question_then_lines
// stdin: "7\na\nb\n"
// expect: count? got 7
// expect: a
// expect: b
import readline from "node:readline";
import process from "node:process";
async function main() {
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
  rl.question("count? ", (answer) => console.log(`got ${answer}`));
  for await (const line of rl) console.log(line);
  rl.close();
}

// case: readline_question_no_output
// stdin: "x\n"
// expect: x
import readline from "std:readline";
import process from "node:process";
function main() {
  const rl = readline.createInterface({ input: process.stdin });
  rl.question("unseen", (answer) => console.log(answer));
}

// case: readline_question_ended
// stdin: ""
// expect: asked
import readline from "node:readline";
import process from "node:process";
function main() {
  const rl = readline.createInterface({ input: process.stdin });
  rl.question("q", (answer) => console.log(`never ${answer}`));
  console.log("asked");
}

// case: readline_closed
// stdin: "x\n"
// panic: this readline interface was closed
import readline from "node:readline";
import process from "node:process";
function main() {
  const rl = readline.createInterface({ input: process.stdin });
  rl.close();
  rl.question("q", (answer) => console.log(answer));
}
