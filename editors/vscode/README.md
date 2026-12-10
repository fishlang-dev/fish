# Fish Lang for VS Code

Support for Fish Lang (`.fsh`) files:

- **Highlighting** from TypeScript's grammar, with Fish's own forms marked: `match`, `|>` and `%`,
  `comptime`, `unsafe`, `macro function`, `throws`, `move`, the sized number and borrow types, and
  server-side JSX elements and fragments, whose text is never read as keywords.
- **The fishc language server** (`fishc lsp`): errors and warnings as you type, hints on calls
  that can throw, hover types, go to definition, find all references, the call hierarchy, go to implementation between interfaces and the classes satisfying them, member completion after
  `.`, a string's, an array's, a Map's and a Set's built-in members included, name completion offering the names in scope and the exports of the package's other files and std's modules, adding the `import` for one picked, and formatting, on save by default (`editor.formatOnSave` under `[fsh]` turns it off).
- **Code lenses**: **Run** above `main` and **Run test** above each `test(...)`, run as fishc tasks.
  A test runs as `fishc test <name>` in its package, which also runs any test whose name contains
  that name.
- **Debugging**: **Debug** above `main` and **Debug test** above each `test(...)`, F5 on an open
  `.fsh` file, or a `fsh` launch configuration (`program`, and `test` to debug one test). The
  program is built with `fishc build -g`, a test's package with `fishc test <name> -g -o <out>`,
  and launched under [CodeLLDB](https://marketplace.visualstudio.com/items?itemName=vadimcn.vscode-lldb)
  when it is installed, otherwise under the C/C++ extension's debugger (lldb on macOS, gdb
  elsewhere). Breakpoints and stepping are in the `.fsh` source, through the DWARF line tables `-g`
  writes. One of the two debugger extensions must be installed.
- **Explain Borrows** (command palette or the editor's context menu): the file, as it reads with
  unsaved edits, with where each value moves, who borrows it until when, and each ownership error,
  line by line, in a read-only pane beside it, as `fishc explain-borrows` prints it. Turn on
  `fsh.explainBorrows.codeLens` for an **Explain borrows** lens above each function, which shows
  just that function. The server answers it as the custom request `fish/explainBorrows`, given
  `{ textDocument: { uri }, name? }` and giving `{ text }`.
- **Tasks**: `fishc build`, `fishc run` and `fishc check` on the open file, from **Run Task**, with
  errors and warnings linked to their source.

`fishc` must be on `PATH`, or named by the `fsh.fishc.path` setting.

`fsh.inlayHints.enabled` and `fsh.codeLens.enabled` turn the server's hints and lenses off and on
without a reload. `fsh.lsp.logPath` names a file the server appends its JSON-RPC traffic and errors
to, each line timestamped, as `fishc lsp --log <path>` does; it helps when reporting a server bug.

The server keeps a record, on this machine only, of which error codes you hit and how many edits
each outlived before it went away, in `~/.fishc_stuck.json` (or the file `FISH_STUCK` names; set it
empty to keep none). Nothing is sent anywhere. The five codes that have cost the most edits, each at
least three, get a note on their errors pointing at `fishc explain <code>`, and at `fishc fix` for
the ownership errors it can fix.

## Developing

```sh
npm install
npm run test:grammar   # the grammar's assertion tests
npm run package        # fish-lang-<version>.vsix, installed with "Extensions: Install from VSIX"
```
