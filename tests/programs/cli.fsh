// case: cli_prompts_need_terminal
// stdin: "y\n"
// expect: confirm needs a terminal to answer it, and standard input isn't one
// expect: input needs a terminal to answer it, and standard input isn't one
// expect: password needs a terminal to answer it, and standard input isn't one
// expect: select needs a terminal to answer it, and standard input isn't one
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
