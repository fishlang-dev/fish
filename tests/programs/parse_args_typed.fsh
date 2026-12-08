// case: parse_args_typed_defaults
// expect: false null [] [] 0
// The program is run with no arguments: a missing flag is false, an Option null, an array empty.
import { parseArgs } from "node:util";
type Options = {
  /** Say more. */
  verbose: boolean;
  port?: u16;
  tags: string[];
  positionals: string[];
  levels: i64[];
};
function main() {
  const o = parseArgs<Options>();
  console.log(o.verbose, o.port ?? null, o.tags, o.positionals, o.levels.length);
}
// case: parse_args_typed_bad_field
// error: 'parseArgs<T>()' reads fields that are booleans, strings or numbers, their Options, and arrays of them
import { parseArgs } from "node:util";
function main() {
  const o = parseArgs<{ when: Map<string, i64> }>();
}
// case: parse_args_typed_bad_name
// error: 'parseArgs<T>()' reads fields named in camelCase, which it gives as --kebab-case options; 'dry_run' isn't
import { parseArgs } from "node:util";
function main() {
  const o = parseArgs<{ dry_run: boolean }>();
}
// case: parse_args_typed_bad_positionals
// error: 'parseArgs<T>()' reads 'positionals' as a 'string[]', the arguments that aren't options
import { parseArgs } from "node:util";
function main() {
  const o = parseArgs<{ positionals: i64[] }>();
}
// case: parse_args_typed_arguments
// error: 'parseArgs<T>()' takes no arguments; it reads the program's own
import { parseArgs } from "node:util";
function main() {
  const o = parseArgs<{ a: boolean }>({ args: [] });
}
// case: parse_args_typed_not_object
// error: 'parseArgs<T>()' reads an object type, an alias of one or an interface, written as its type argument
import { parseArgs } from "node:util";
function main() {
  const o = parseArgs<string>();
}
// case: parse_args_commands
// args: "add"
// args: "--name"
// args: "notes.txt"
// args: "--force"
// args: "--"
// args: "x"
// expect: add notes.txt true [ 'x' ]
// A union of object types is a set of commands, the first argument naming one.
import { parseArgs } from "node:util";
type Add = {
  /** Add a file. */
  command: "add";
  name: string;
  force: boolean;
  positionals: string[];
};
type Command = Add | { /** Remove files by id. */ command: "remove"; id: u32[] };
function main() {
  const c = parseArgs<Command>();
  match (c) {
    case { command: "add", name, force, positionals } => console.log("add", name, force, positionals),
    case { command: "remove", id } => console.log("remove", id),
  }
}
// case: parse_args_commands_second
// args: "remove"
// args: "--id"
// args: "3"
// args: "--id=4"
// expect: remove [ 3, 4 ]
import { parseArgs } from "node:util";
type Command = { command: "add"; name: string } | { command: "remove"; id: u32[] };
function main() {
  const c = parseArgs<Command>();
  if (c.command === "remove") console.log("remove", c.id);
  else console.log("add", c.name);
}
// case: parse_args_commands_help
// args: "--help"
// expect: Usage: parse_args_typed.fsh_parse_args_commands_help <command> [options]
// expect: 
// expect: Commands:
// expect:   add          Add a file.
// expect:   remove-many  Remove files.
// expect: 
// expect: Options:
// expect:   -h, --help  Show this help
import { parseArgs } from "node:util";
/** Add a file. */
type Add = { op: "add"; name: string };
type Command = Add | { /** Remove files. */ op: "remove-many" };
function main() {
  const c = parseArgs<Command>();
}
// case: parse_args_commands_command_help
// args: "add"
// args: "--help"
// expect: Usage: parse_args_typed.fsh_parse_args_commands_command_help add [options]
// expect: 
// expect: Options:
// expect:   --name <text>  The file's name.
// expect:   -h, --help     Show this help
import { parseArgs } from "node:util";
type Command = {
  command: "add";
  /** The file's name. */
  name: string;
} | { command: "remove" };
function main() {
  const c = parseArgs<Command>();
}
// case: parse_args_commands_missing
// exit: 2
// stderr: error: missing command
// stderr: 
// stderr: Usage: parse_args_typed.fsh_parse_args_commands_missing <command> [options]
import { parseArgs } from "node:util";
function main() {
  const c = parseArgs<{ command: "add" } | { command: "remove" }>();
}
// case: parse_args_commands_unknown
// args: "move"
// exit: 2
// stderr: error: unknown command 'move'
import { parseArgs } from "node:util";
function main() {
  const c = parseArgs<{ command: "add" } | { command: "remove" }>();
}
// case: parse_args_commands_bad_option
// args: "add"
// args: "--port"
// args: "x"
// exit: 2
// stderr: error: --port takes an integer from 0 to 65535, not 'x'
// stderr: 
// stderr: Usage: parse_args_typed.fsh_parse_args_commands_bad_option add [options]
import { parseArgs } from "node:util";
function main() {
  const c = parseArgs<{ command: "add"; port: u16 } | { command: "remove" }>();
}
// case: parse_args_commands_no_tag
// error: 'parseArgs<T>()' over a union reads object types that each name their command with a string literal field, like 'command: "add"'
import { parseArgs } from "node:util";
function main() {
  const c = parseArgs<{ command: "add" } | { verbose: boolean }>();
}
// case: parse_args_commands_two_tags
// error: 'parseArgs<T>()' over a union reads one field naming each command; 'command' and 'mode' both do
import { parseArgs } from "node:util";
function main() {
  const c = parseArgs<{ command: "add"; mode: "fast" } | { command: "remove" }>();
}
// case: parse_args_commands_other_tag
// error: 'parseArgs<T>()' over a union reads commands all named by the same field; this one uses 'op', not 'command'
import { parseArgs } from "node:util";
function main() {
  const c = parseArgs<{ command: "add" } | { op: "remove" }>();
}
// case: parse_args_commands_twice
// error: 'parseArgs<T>()' over a union reads each command once; 'add' is given twice
import { parseArgs } from "node:util";
function main() {
  const c = parseArgs<{ command: "add" } | { command: "add"; force: boolean }>();
}
// case: parse_args_commands_bad_name
// error: 'parseArgs<T>()' over a union reads commands named in lowercase kebab-case, like "add-file"; 'Add' isn't
import { parseArgs } from "node:util";
function main() {
  const c = parseArgs<{ command: "Add" } | { command: "remove" }>();
}
