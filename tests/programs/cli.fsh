// case: cli_prompts_need_terminal
// stdin: "y\n"
// expect: confirm needs standard input to be a terminal, and it isn't one
// expect: input needs standard input to be a terminal, and it isn't one
// expect: password needs standard input to be a terminal, and it isn't one
// expect: select needs standard input to be a terminal, and it isn't one
// Piped input isn't read as an answer: each prompt fails, saying why.
import { confirm, input, password, select } from "std:cli";
function main() {
  try {
    confirm("Continue?");
  } catch (e) {
    console.log(e.message);
  }
  try {
    input("Name?", "ada");
  } catch (e) {
    console.log(e.message);
  }
  try {
    password("Password:");
  } catch (e) {
    console.log(e.message);
  }
  try {
    select("Pick one", ["a", "b"]);
  } catch (e) {
    console.log(e.message);
  }
}
// case: cli_select_no_choices
// expect: select needs at least one choice
import { select } from "std:cli";
function main() {
  try {
    select("Pick one", []);
  } catch (e) {
    console.log(e.message);
  }
}
// case: cli_parse_keys
// expect: a a false false false
// expect: up false false false
// expect: c true false false
// expect: return false false false
// expect: right true false false
// expect: x false true false
// expect: delete false false false
// expect: z false false true
// expect: backspace false false false
// expect: 😀 false false false
// expect: tab false false true
// expect: f1 false false false
// Keys as a terminal sends them: escape sequences, ctrl as control characters, Alt as ESC first.
import { parseKeys } from "std:cli";
function main() {
  const keys = parseKeys("a\x1b[A\x03\r\x1b[1;5C\x1bx\x1b[3~Z\x7f😀\x1b[Z\x1bOP");
  console.log(keys[0].sequence, keys[0].name, keys[0].ctrl, keys[0].meta, keys[0].shift);
  for (let i: usize = 1; i < keys.length; i++) console.log(keys[i].name, keys[i].ctrl, keys[i].meta, keys[i].shift);
}
// case: cli_keys_from_input
// stdin: "hi\u001b[B"
// expect: h
// expect: i
// expect: down
import { keys } from "std:cli";
async function main() {
  for await (const k of keys()) console.log(k.name);
}
// case: cli_raw_mode_needs_terminal
// expect: rawMode needs standard input to be a terminal, and it isn't one
import { rawMode } from "std:cli";
function main() {
  try {
    using raw = rawMode();
  } catch (e) {
    console.log(e.message);
  }
}
