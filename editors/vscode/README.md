# Fish Lang for VS Code

Support for Fish Lang (`.fsh`) files:

- **Highlighting** from TypeScript's grammar, with Fish's own forms marked: `match`, `|>` and `%`,
  `comptime`, `unsafe`, `macro function`, `throws`, `move`, the sized number and borrow types, and
  server-side JSX elements and fragments, whose text is never read as keywords.
- **The fishc language server** (`fishc lsp`): errors and warnings as you type, hints on calls
  that can throw and on the inferred type of an unannotated `let` or `const`, hover types, go to definition, find all references, rename, the call hierarchy, go to implementation between interfaces and the classes satisfying them, member completion after
  `.`, a string's, an array's, a Map's and a Set's built-in members included, name completion offering the names in scope and the exports of the package's other files and std's modules, adding the `import` for one picked, signature help while a call is typed, every overload's included, the document outline with overloads folded, workspace symbol search (Go to Symbol in Workspace) across the folder's `.fsh` files, formatting, on save by default (`editor.formatOnSave` under `[fsh]` turns it off), and quick
  fixes renaming an unused variable to `_x` and replacing a misspelled name with the one suggested.
- **Semantic highlighting**: each binding marked as a variable or a parameter, with the `readonly`
  modifier on one that can't be assigned again, `mutable` on one that can, and `mutableBorrow` on
  one holding a `Mut` borrow, for a theme's `semanticTokenColors` to style.
- **Code lenses**: **Run** above `main` and **Run test** above each `test(...)`, run as fishc tasks.
  A test runs as `fishc test <name>` in its package, which also runs any test whose name contains
  that name.
- **Test Explorer**: lists each package's tests in VS Code's Testing view via `fishc test --list`,
  runs all tests or a selection via `fishc test --reporter json`, and marks each failure at the
  file and line where it happened.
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
- **Error explanations**: hovering an error or warning shows what `fishc explain` says about its
  code, and its **Explain** quick fix opens the whole explanation, examples included, in a
  read-only pane beside the code. The server answers it as the custom request `fish/explain`,
  given `{ code }` and giving `{ text }`.
- **Migration hints** in TypeScript files being ported: what `fishc lint` and `fishc survey` find,
  as you type, Fish's rejected and unsupported constructs as warnings and the rewrites to make as
  information. A `// fish-ignore-next-line` comment turns a lint rule off as it does for `fishc lint`;
  `fsh.migrationHints.enabled` turns the hints off after a reload.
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
