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
// expect:   --completions <shell>  Print a bash, zsh or fish completion script
// expect:   --man                  Print a man page
// expect:   -h, --help             Show this help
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
// case: parse_args_completions_bash
// args: "--completions"
// args: "bash"
// expect: # parse_args_typed.fsh_parse_args_completions_bash completions for bash: source this file, or save it as parse_args_typed.fsh_parse_args_completions_bash in bash-completion's completions directory.
// expect: _parse_args_typed_fsh_parse_args_completions_bash() {
// expect:   local cur="${COMP_WORDS[COMP_CWORD]}" flags=""
// expect:   [[ "$cur" == -* ]] && COMPREPLY=($(compgen -W '--verbose --to -h --help --completions --man' -- "$cur"))
// expect:   return 0
// expect: }
// expect: complete -o default -F _parse_args_typed_fsh_parse_args_completions_bash parse_args_typed.fsh_parse_args_completions_bash
import { parseArgs } from "node:util";
/** Copy files somewhere. */
type Options = {
  /** Say more. */
  verbose: boolean;
  /** Where it's copied to. */
  to: string;
  positionals: string[];
};
function main() {
  const o = parseArgs<Options>();
}
// case: parse_args_completions_zsh
// args: "--completions"
// args: "zsh"
// expect: #compdef parse_args_typed.fsh_parse_args_completions_zsh
// expect: # parse_args_typed.fsh_parse_args_completions_zsh completions for zsh: save this file as _parse_args_typed.fsh_parse_args_completions_zsh in a directory on $fpath.
// expect: _parse_args_typed_fsh_parse_args_completions_zsh() {
// expect:   _arguments -s '--verbose[Say more.]' '--to[Where it'\''s copied to.]:text:' '(- *)'{-h,--help}'[Show this help]' '(- *)--completions[Print a completion script]:shell:(bash zsh fish)' '(- *)--man[Print a man page]' '*:file:_files'
// expect: }
// expect: if [[ $funcstack[1] == _parse_args_typed_fsh_parse_args_completions_zsh ]]; then _parse_args_typed_fsh_parse_args_completions_zsh "$@"; else compdef _parse_args_typed_fsh_parse_args_completions_zsh parse_args_typed.fsh_parse_args_completions_zsh; fi
import { parseArgs } from "node:util";
/** Copy files somewhere. */
type Options = {
  /** Say more. */
  verbose: boolean;
  /** Where it's copied to. */
  to: string;
  positionals: string[];
};
function main() {
  const o = parseArgs<Options>();
}
// case: parse_args_completions_fish
// args: "--completions"
// args: "fish"
// expect: # parse_args_typed.fsh_parse_args_completions_fish completions for fish: save this file as parse_args_typed.fsh_parse_args_completions_fish.fish in ~/.config/fish/completions.
// expect: complete -c parse_args_typed.fsh_parse_args_completions_fish -l completions -x -a 'bash zsh fish' -d 'Print a completion script'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_fish -l man -d 'Print a man page'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_fish -l verbose -d 'Say more.'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_fish -l to -r -d 'Where it'\''s copied to.'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_fish -s h -l help -d 'Show this help'
import { parseArgs } from "node:util";
/** Copy files somewhere. */
type Options = {
  /** Say more. */
  verbose: boolean;
  /** Where it's copied to. */
  to: string;
  positionals: string[];
};
function main() {
  const o = parseArgs<Options>();
}
// case: parse_args_completions_commands_bash
// args: "--completions=bash"
// expect: # parse_args_typed.fsh_parse_args_completions_commands_bash completions for bash: source this file, or save it as parse_args_typed.fsh_parse_args_completions_commands_bash in bash-completion's completions directory.
// expect: _parse_args_typed_fsh_parse_args_completions_commands_bash() {
// expect:   local cur="${COMP_WORDS[COMP_CWORD]}" flags=""
// expect:   if [ "$COMP_CWORD" -eq 1 ]; then
// expect:     COMPREPLY=($(compgen -W 'add remove -h --help --completions --man' -- "$cur"))
// expect:     return
// expect:   fi
// expect:   case "${COMP_WORDS[1]}" in
// expect:     add) flags='--name --force -h --help' ;;
// expect:     remove) flags='-h --help' ;;
// expect:   esac
// expect:   [[ "$cur" == -* ]] && COMPREPLY=($(compgen -W "$flags" -- "$cur"))
// expect:   return 0
// expect: }
// expect: complete -o default -F _parse_args_typed_fsh_parse_args_completions_commands_bash parse_args_typed.fsh_parse_args_completions_commands_bash
import { parseArgs } from "node:util";
type Command = { /** Add a file. */ command: "add"; /** Its name. */ name: string; force: boolean } | { /** Remove files. */ command: "remove"; positionals: string[] };
function main() {
  const c = parseArgs<Command>();
}
// case: parse_args_completions_commands_zsh
// args: "--completions=zsh"
// expect: #compdef parse_args_typed.fsh_parse_args_completions_commands_zsh
// expect: # parse_args_typed.fsh_parse_args_completions_commands_zsh completions for zsh: save this file as _parse_args_typed.fsh_parse_args_completions_commands_zsh in a directory on $fpath.
// expect: _parse_args_typed_fsh_parse_args_completions_commands_zsh() {
// expect:   local -a commands
// expect:   commands=(
// expect:     'add:Add a file.'
// expect:     'remove:Remove files.'
// expect:   )
// expect:   if (( CURRENT == 2 )); then
// expect:     if [[ $PREFIX == -* ]]; then
// expect:       compadd -- -h --help --completions --man
// expect:     else
// expect:       _describe command commands
// expect:     fi
// expect:     return
// expect:   fi
// expect:   local name=$words[2]
// expect:   shift words
// expect:   (( CURRENT-- ))
// expect:   case $name in
// expect:     add) _arguments -s '--name[Its name.]:text:' '--force[]' '(- *)'{-h,--help}'[Show this help]' ;;
// expect:     remove) _arguments -s '(- *)'{-h,--help}'[Show this help]' '*:file:_files' ;;
// expect:   esac
// expect: }
// expect: if [[ $funcstack[1] == _parse_args_typed_fsh_parse_args_completions_commands_zsh ]]; then _parse_args_typed_fsh_parse_args_completions_commands_zsh "$@"; else compdef _parse_args_typed_fsh_parse_args_completions_commands_zsh parse_args_typed.fsh_parse_args_completions_commands_zsh; fi
import { parseArgs } from "node:util";
type Command = { /** Add a file. */ command: "add"; /** Its name. */ name: string; force: boolean } | { /** Remove files. */ command: "remove"; positionals: string[] };
function main() {
  const c = parseArgs<Command>();
}
// case: parse_args_completions_commands_fish
// args: "--completions=fish"
// expect: # parse_args_typed.fsh_parse_args_completions_commands_fish completions for fish: save this file as parse_args_typed.fsh_parse_args_completions_commands_fish.fish in ~/.config/fish/completions.
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -n __fish_use_subcommand -l completions -x -a 'bash zsh fish' -d 'Print a completion script'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -n __fish_use_subcommand -l man -d 'Print a man page'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -f
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -n __fish_use_subcommand -a add -d 'Add a file.'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -n __fish_use_subcommand -a remove -d 'Remove files.'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -n '__fish_seen_subcommand_from add' -l name -r -d 'Its name.'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -n '__fish_seen_subcommand_from add' -l force
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -n '__fish_seen_subcommand_from add' -s h -l help -d 'Show this help'
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -n '__fish_seen_subcommand_from remove' -F
// expect: complete -c parse_args_typed.fsh_parse_args_completions_commands_fish -n '__fish_seen_subcommand_from remove' -s h -l help -d 'Show this help'
import { parseArgs } from "node:util";
type Command = { /** Add a file. */ command: "add"; /** Its name. */ name: string; force: boolean } | { /** Remove files. */ command: "remove"; positionals: string[] };
function main() {
  const c = parseArgs<Command>();
}
// case: parse_args_man
// args: "--man"
// expect: .TH parse_args_typed.fsh_parse_args_man 1
// expect: .SH NAME
// expect: parse_args_typed.fsh_parse_args_man \- Copy files somewhere.
// expect: .SH SYNOPSIS
// expect: \fBparse_args_typed.fsh_parse_args_man\fR [\fIoptions\fR] [\fIargs\fR...]
// expect: .SH OPTIONS
// expect: .TP
// expect: \fB\-\-verbose\fR
// expect: Say more.
// expect: .TP
// expect: \fB\-\-to\fR \fItext\fR
// expect: Where it's copied to.
// expect: .TP
// expect: \fB\-\-completions\fR \fIshell\fR
// expect: Print a bash, zsh or fish completion script
// expect: .TP
// expect: \fB\-\-man\fR
// expect: Print a man page
// expect: .TP
// expect: \fB\-h\fR, \fB\-\-help\fR
// expect: Show this help
import { parseArgs } from "node:util";
/** Copy files somewhere. */
type Options = {
  /** Say more. */
  verbose: boolean;
  /** Where it's copied to. */
  to: string;
  positionals: string[];
};
function main() {
  const o = parseArgs<Options>();
}
// case: parse_args_man_commands
// args: "--man"
// expect: .TH parse_args_typed.fsh_parse_args_man_commands 1
// expect: .SH NAME
// expect: parse_args_typed.fsh_parse_args_man_commands
// expect: .SH SYNOPSIS
// expect: \fBparse_args_typed.fsh_parse_args_man_commands\fR \fIcommand\fR [\fIoptions\fR]
// expect: .SH COMMANDS
// expect: .SS add
// expect: \fBparse_args_typed.fsh_parse_args_man_commands add\fR [\fIoptions\fR]
// expect: .PP
// expect: Add a file.
// expect: .RS
// expect: .TP
// expect: \fB\-\-name\fR \fItext\fR
// expect: Its name.
// expect: .TP
// expect: \fB\-\-force\fR
// expect: .TP
// expect: \fB\-h\fR, \fB\-\-help\fR
// expect: Show this help
// expect: .RE
// expect: .SS remove
// expect: \fBparse_args_typed.fsh_parse_args_man_commands remove\fR [\fIoptions\fR] [\fIargs\fR...]
// expect: .PP
// expect: Remove files.
// expect: .RS
// expect: .TP
// expect: \fB\-h\fR, \fB\-\-help\fR
// expect: Show this help
// expect: .RE
// expect: .SH OPTIONS
// expect: .TP
// expect: \fB\-\-completions\fR \fIshell\fR
// expect: Print a bash, zsh or fish completion script
// expect: .TP
// expect: \fB\-\-man\fR
// expect: Print a man page
// expect: .TP
// expect: \fB\-h\fR, \fB\-\-help\fR
// expect: Show this help
import { parseArgs } from "node:util";
type Command = { /** Add a file. */ command: "add"; /** Its name. */ name: string; force: boolean } | { /** Remove files. */ command: "remove"; positionals: string[] };
function main() {
  const c = parseArgs<Command>();
}
// case: parse_args_completions_bad_shell
// args: "--completions"
// args: "powershell"
// exit: 2
// stderr: error: --completions takes bash, zsh or fish
import { parseArgs } from "node:util";
function main() {
  const o = parseArgs<{ verbose: boolean }>();
}
