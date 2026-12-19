// The runner's process directives: the arguments, environment and stdin a program runs with, and
// the exit code and stderr it must end with.

// case: directives_exit
// expect: before
// exit: 3
function main() {
  console.log("before");
  process.exit(3);
}

// case: directives_exit_with_stderr
// stdin: "one\n"
// stdin: "two\n"
// expect: read one
// expect: read two
// stderr: bad input
// stderr: giving up
// exit: 2
async function main() {
  for await (const line of stdin.lines()) console.log(`read ${line}`);
  console.error("bad input");
  console.error("giving up");
  process.exit(2);
}

// case: directives_args
// args: "first"
// args: "with space"
// args: ""
// args: "quote \" and \\ slash"
// expect: 4
// expect: [first]
// expect: [with space]
// expect: []
// expect: [quote " and \ slash]
function main() {
  const args = process.argv.slice(2);
  console.log(args.length);
  for (const a of args) console.log(`[${a}]`);
}

// case: directives_env
// env: FISH_DIRECTIVE_ONE=1
// env: FISH_DIRECTIVE_TWO=a=b c
// expect: 1
// expect: a=b c
// expect: unset
function main() {
  console.log(process.env.FISH_DIRECTIVE_ONE ?? "unset");
  console.log(process.env.FISH_DIRECTIVE_TWO ?? "unset");
  console.log(process.env.FISH_DIRECTIVE_THREE ?? "unset");
}

// case: directives_panic_exit
// A stated exit code agrees with what a panic implies.
// panic: attempt to divide by zero
// exit: 101
function main() {
  const zero = process.argv.length as i64 - 2;
  console.log(1 / zero);
}
