// What `parseArgs<T>()` programs print for `--completions bash|zsh|fish` and `--man`, written
// while compiling from T. `@PROG@` stands for the program's name and `@FUNC@` for it as a shell
// function name, both known only when it runs.

// An option as the command line takes it: its long name without dashes, what its value is called
// ("" for a flag), and its doc comment.
export type CliOption = { long: string; value: string; doc: string };
// A command and its options; a program without commands is one with no name.
export type CliCommand = {
  name: string;
  doc: string;
  options: CliOption[];
  positionals: boolean;
};

// `s` inside single quotes in any of the three shells.
function quoted(s: string): string {
  return `'${s.replaceAll("'", "'\\''")}'`;
}

function flagsOf(c: Ref<CliCommand>): string {
  return [...c.options.map((o) => `--${o.long}`), "-h", "--help"].join(" ");
}

function bash(commands: Ref<CliCommand[]>): string {
  const top = commands.length === 1 && commands[0]!.name === "";
  let body: string;
  if (top)
    body = `  [[ "$cur" == -* ]] && COMPREPLY=($(compgen -W ${quoted(`${flagsOf(commands[0]!)} --completions --man`)} -- "$cur"))\n`;
  else {
    const names = [
      ...commands.map((c) => c.name),
      "-h",
      "--help",
      "--completions",
      "--man",
    ].join(" ");
    let cases = "";
    for (const c of commands)
      cases += `    ${c.name}) flags=${quoted(flagsOf(c))} ;;\n`;
    body = `  if [ "$COMP_CWORD" -eq 1 ]; then
    COMPREPLY=($(compgen -W ${quoted(names)} -- "$cur"))
    return
  fi
  case "\${COMP_WORDS[1]}" in
${cases}  esac
  [[ "$cur" == -* ]] && COMPREPLY=($(compgen -W "$flags" -- "$cur"))
`;
  }
  return `# @PROG@ completions for bash: source this file, or save it as @PROG@ in bash-completion's completions directory.
_@FUNC@() {
  local cur="\${COMP_WORDS[COMP_CWORD]}" flags=""
${body}  return 0
}
complete -o default -F _@FUNC@ @PROG@
`;
}

// One command's options as _arguments specs.
function zshSpecs(c: Ref<CliCommand>, top: boolean): string {
  let specs: string[] = [];
  for (const o of c.options)
    specs.push(
      quoted(
        `--${o.long}[${o.doc.replaceAll("[", "\\[").replaceAll("]", "\\]")}]${o.value === "" ? "" : `:${o.value}:`}`,
      ),
    );
  specs.push(`'(- *)'{-h,--help}'[Show this help]'`);
  if (top) {
    specs.push(
      quoted(
        "(- *)--completions[Print a completion script]:shell:(bash zsh fish)",
      ),
    );
    specs.push(quoted("(- *)--man[Print a man page]"));
  }
  if (c.positionals) specs.push(quoted("*:file:_files"));
  return specs.join(" ");
}

function zsh(commands: Ref<CliCommand[]>): string {
  const top = commands.length === 1 && commands[0]!.name === "";
  let body: string;
  if (top) body = `  _arguments -s ${zshSpecs(commands[0]!, true)}\n`;
  else {
    let described = "";
    let cases = "";
    for (const c of commands) {
      described += `    ${quoted(`${c.name}:${c.doc}`)}\n`;
      cases += `    ${c.name}) _arguments -s ${zshSpecs(c, false)} ;;\n`;
    }
    body = `  local -a commands
  commands=(
${described}  )
  if (( CURRENT == 2 )); then
    if [[ $PREFIX == -* ]]; then
      compadd -- -h --help --completions --man
    else
      _describe command commands
    fi
    return
  fi
  local name=$words[2]
  shift words
  (( CURRENT-- ))
  case $name in
${cases}  esac
`;
  }
  return `#compdef @PROG@
# @PROG@ completions for zsh: save this file as _@PROG@ in a directory on $fpath.
_@FUNC@() {
${body}}
if [[ $funcstack[1] == _@FUNC@ ]]; then _@FUNC@ "$@"; else compdef _@FUNC@ @PROG@; fi
`;
}

function fishOptions(c: Ref<CliCommand>, when: string): string {
  let out = "";
  for (const o of c.options)
    out += `complete -c @PROG@${when} -l ${o.long}${o.value === "" ? "" : " -r"}${o.doc === "" ? "" : ` -d ${quoted(o.doc)}`}\n`;
  out += `complete -c @PROG@${when} -s h -l help -d 'Show this help'\n`;
  return out;
}

function fish(commands: Ref<CliCommand[]>): string {
  const top = commands.length === 1 && commands[0]!.name === "";
  let out = `# @PROG@ completions for fish: save this file as @PROG@.fish in ~/.config/fish/completions.\n`;
  const first = top ? "" : " -n __fish_use_subcommand";
  out += `complete -c @PROG@${first} -l completions -x -a 'bash zsh fish' -d 'Print a completion script'\n`;
  out += `complete -c @PROG@${first} -l man -d 'Print a man page'\n`;
  if (top) {
    if (!commands[0]!.positionals) out += "complete -c @PROG@ -f\n";
    return out + fishOptions(commands[0]!, "");
  }
  out += "complete -c @PROG@ -f\n";
  for (const c of commands)
    out += `complete -c @PROG@ -n __fish_use_subcommand -a ${c.name}${c.doc === "" ? "" : ` -d ${quoted(c.doc)}`}\n`;
  for (const c of commands) {
    const when = ` -n ${quoted(`__fish_seen_subcommand_from ${c.name}`)}`;
    if (c.positionals) out += `complete -c @PROG@${when} -F\n`;
    out += fishOptions(c, when);
  }
  return out;
}

// Text as roff reads it: backslashes and dashes escaped, and a line that would start a request
// kept as text.
function roff(s: string): string {
  const t = s.replaceAll("\\", "\\e").replaceAll("-", "\\-");
  return t.startsWith(".") || t.startsWith("'") ? `\\&${t}` : t;
}

// The options every program answers at its top level, as man page entries.
const OWN =
  ".TP\n\\fB\\-\\-completions\\fR \\fIshell\\fR\nPrint a bash, zsh or fish completion script\n.TP\n\\fB\\-\\-man\\fR\nPrint a man page\n";

function manOptions(c: Ref<CliCommand>, top: boolean): string {
  let out = "";
  for (const o of c.options)
    out += `.TP\n\\fB\\-\\-${roff(o.long)}\\fR${o.value === "" ? "" : ` \\fI${roff(o.value)}\\fR`}\n${o.doc === "" ? "" : `${roff(o.doc)}\n`}`;
  return `${out}${top ? OWN : ""}.TP\n\\fB\\-h\\fR, \\fB\\-\\-help\\fR\nShow this help\n`;
}

function man(commands: Ref<CliCommand[]>, about: string): string {
  const top = commands.length === 1 && commands[0]!.name === "";
  let out = `.TH @PROG@ 1\n.SH NAME\n@PROG@${about === "" ? "" : ` \\- ${roff(about)}`}\n.SH SYNOPSIS\n\\fB@PROG@\\fR `;
  if (top) {
    out += `[\\fIoptions\\fR]${commands[0]!.positionals ? " [\\fIargs\\fR...]" : ""}\n.SH OPTIONS\n${manOptions(commands[0]!, true)}`;
  } else {
    out += "\\fIcommand\\fR [\\fIoptions\\fR]\n.SH COMMANDS\n";
    for (const c of commands) {
      out += `.SS ${c.name}\n\\fB@PROG@ ${c.name}\\fR [\\fIoptions\\fR]${c.positionals ? " [\\fIargs\\fR...]" : ""}\n.PP\n${c.doc === "" ? "" : `${roff(c.doc)}\n`}`;
      out += `.RS\n${manOptions(c, false)}.RE\n`;
    }
    out += `.SH OPTIONS\n${OWN}.TP\n\\fB\\-h\\fR, \\fB\\-\\-help\\fR\nShow this help\n`;
  }
  return out;
}

// The completion scripts for bash, zsh and fish, and the man page, in that order.
export function cliScripts(
  commands: Ref<CliCommand[]>,
  about: string,
): string[] {
  return [bash(commands), zsh(commands), fish(commands), man(commands, about)];
}
