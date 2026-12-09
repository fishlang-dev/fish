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
// case: cli_progress_piped
// expect: line between
// expect: copied 5
// stderr: copy [>                             ] 0/5 0%
// stderr: copy [======>                       ] 1/5 20%
// stderr: copy [============>                 ] 2/5 40%
// stderr: copy [==================>           ] 3/5 60%
// stderr: copy [========================>     ] 4/5 80%
// stderr: copy [==============================] 5/5 100%
// stderr: indexing
// stderr: indexed 3 files
import { ProgressBar, Spinner } from "std:cli";
function main() {
  let copied: i64 = 0;
  {
    using bar = new ProgressBar(5, "copy");
    for (let i = 0; i < 5; i++) {
      bar.inc();
      copied++;
      if (i === 2) console.log("line between");
    }
  }
  console.log(`copied ${copied}`);
  let s = new Spinner("indexing");
  s.tick();
  s.finish("indexed 3 files");
}
// case: cli_progress_line
// expect: [>                             ] 0/0 0%
// expect: big [==============================] 4/4 100%
// expect: big [===============>              ] 2/4 50%
import { ProgressBar } from "std:cli";
function main() {
  let empty = new ProgressBar(0);
  empty.set(-3);
  console.log(empty.line());
  empty.finish();
  let bar = new ProgressBar(4, "big");
  bar.inc(9);
  console.log(bar.line());
  bar.set(2);
  console.log(bar.line());
  bar.finish();
}
// case: cli_display_width
// expect: 3 4 3 1 2 2 0
// expect: name      size
// expect: 日本.txt  10
// expect: a         2000  x
// expect: ^[31mred^[0m  1
// expect: 👍   2
import { displayWidth, formatTable, printTable } from "std:cli";
function main() {
  console.log(displayWidth("abc"), displayWidth("日本"), displayWidth("\u001b[31mred\u001b[0m"), displayWidth("e\u0301"), displayWidth("👍🏽"), displayWidth("👨‍👩‍👧"), displayWidth(""));
  printTable([["name", "size"], ["日本.txt", "10"], ["a", "2000", "x"]]);
  console.log(formatTable([["\u001b[31mred\u001b[0m", "1"], ["👍", "2"]]).replaceAll("\u001b", "^"));
  printTable([]);
}
// case: cli_app_dirs
// env: XDG_CONFIG_HOME=/x/config
// env: XDG_DATA_HOME=relative/data
// env: XDG_CACHE_HOME=
// env: XDG_STATE_HOME=
// env: LOCALAPPDATA=
// env: APPDATA=C:\Users\u\AppData\Roaming
// expect: /x/config/tool /home/u/.local/share/tool /home/u/.cache/tool /home/u/.local/state/tool
// expect: /Users/u/Library/Application Support/tool /Users/u/Library/Caches/tool
// expect: C:\Users\u\AppData\Roaming\tool\config C:\Users\u\AppData\Local\tool\cache
// expect: true
import { appDirs, appDirsFor } from "std:cli";
import { homedir } from "std:os";
function main() {
  const l = appDirsFor("tool", "linux", "/home/u");
  console.log(l.config, l.data, l.cache, l.state);
  const m = appDirsFor("tool", "darwin", "/Users/u");
  console.log(m.config, m.cache);
  const w = appDirsFor("tool", "win32", "C:\\Users\\u");
  console.log(w.config, w.cache);
  const here = appDirs("tool");
  const want = appDirsFor("tool", process.platform, homedir());
  console.log(here.config === want.config && here.data === want.data && here.cache === want.cache && here.state === want.state);
}
// case: cli_open_external
// expect: opening [https://example.com/a b?x=1&y=$(id)] 1
// expect: opened
// expect: opening [/missing/file] 1
// expect: couldn't open '/missing/file' (exit 3)
// expect: openExternal won't open '': it must not be empty or start with '-'
// expect: openExternal won't open '--help': it must not be empty or start with '-'
import { openExternal } from "std:cli";
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
// A stand-in for the system's opener, first on PATH, that shows the arguments it was given.
function main(): void throws IoError {
  const dir = mkdtempSync(`${tmpdir()}/opener-`);
  for (const name of ["open", "xdg-open"]) {
    writeFileSync(`${dir}/${name}`, "#!/bin/sh\necho \"opening [$1] $#\"\ncase \"$1\" in *missing*) exit 3;; esac\n");
    chmodSync(`${dir}/${name}`, 0o755);
  }
  process.env["PATH"] = dir;
  for (const target of ["https://example.com/a b?x=1&y=$(id)", "/missing/file", "", "--help"]) {
    try {
      openExternal(target);
      console.log("opened");
    } catch (e) {
      console.log(e.message.startsWith("openExternal") ? e.message : e.message.slice(e.message.indexOf(" ") + 1));
    }
  }
  rmSync(dir, { recursive: true });
}
