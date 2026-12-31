# tree-sitter-fsh

A [tree-sitter](https://tree-sitter.github.io) grammar for Fish Lang (`.fsh`). It is
tree-sitter-typescript's grammar with Fish's own forms added: `match` and its patterns, `|>` and
`%`, `comptime`, `unsafe`, `macro function`, `throws`, `move` closures, `using` and `await using`
declarations, enums whose variants carry values, decorators on functions, types and enums, and
server-side JSX elements and fragments, read beside `<T>x` assertions as Fish's parser reads them.

The language is named `fsh` because the fish shell already owns `fish` and `tree-sitter-fish`.

## Developing

```sh
npm install
npm run generate   # src/parser.c from grammar.js
npm test           # the cases in test/corpus
npm run corpus     # every .fsh file in src, scripts and tests parses with no ERROR or MISSING node
```

`npm run corpus` runs `fishc run script/corpus.fsh`, so it needs `fishc` on `PATH`; npm puts the
pinned `tree-sitter` there for it.

`src/` is generated and committed, so editors can build the parser without the CLI.

## Queries

`queries/` holds the shared self-contained queries for Fish Lang (`highlights.scm`, `indents.scm`,
`textobjects.scm`, `locals.scm`, `folds.scm`, and `tags.scm`), covering TypeScript, JSX, and Fish's
own forms without external inheritance.

Ready-to-use editor configurations built on this grammar and `fishc lsp` live alongside it:

- **Neovim**: [`editors/neovim/`](../neovim/)
- **Helix**: [`editors/helix/`](../helix/)
- **Zed**: [`editors/zed/`](../zed/)

Run `sh editors/verify-queries.sh` from the repository root to check query syntax, node types,
editor configs, and cross-editor query sync.
