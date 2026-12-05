# Fish Lang for VS Code

Support for Fish Lang (`.fsh`) files:

- **Highlighting** from TypeScript's grammar, with Fish's own forms marked: `match`, `|>` and `%`,
  `comptime`, `unsafe`, `macro function`, `throws`, `move`, the sized number and borrow types, and
  server-side JSX elements and fragments, whose text is never read as keywords.
- **The fishc language server** (`fishc lsp`): errors and warnings as you type, hints on calls
  that can throw, hover types, go to definition, find all references, member completion after
  `.`, a string's, an array's, a Map's and a Set's built-in members included, and formatting, on save by default (`editor.formatOnSave` under `[fsh]` turns it off).
- **Code lenses**: **Run** above `main` and **Run test** above each `test(...)`, run as fishc tasks.
  A test runs as `fishc test <name>` in its package, which also runs any test whose name contains
  that name.
- **Explain Borrows** (command palette or the editor's context menu): the file, as it reads with
  unsaved edits, with where each value moves, who borrows it until when, and each ownership error,
  line by line, in a read-only pane beside it, as `fishc explain-borrows` prints it. Turn on
  `fsh.explainBorrows.codeLens` for an **Explain borrows** lens above each function, which shows
  just that function. The server answers it as the custom request `fish/explainBorrows`, given
  `{ textDocument: { uri }, name? }` and giving `{ text }`.
- **Tasks**: `fishc build`, `fishc run` and `fishc check` on the open file, from **Run Task**, with
  errors and warnings linked to their source.

`fishc` must be on `PATH`, or named by the `fsh.fishc.path` setting.

## Developing

```sh
npm install
npm run test:grammar   # the grammar's assertion tests
npm run package        # fish-lang-<version>.vsix, installed with "Extensions: Install from VSIX"
```
