# Fish Lang for Helix

Helix language configuration and tree-sitter queries for Fish Lang (`.fsh`), wired to `fishc lsp`
and `tree-sitter-fsh`.

The language and grammar are named `fsh` so they do not conflict with the `fish` shell.

## Requirements

- [Helix](https://helix-editor.com)
- `fishc` on `PATH`
- A C compiler (`cc` / `clang`) for building the tree-sitter grammar

## Installation

1. Merge `languages.toml` into `~/.config/helix/languages.toml` (or place it in
   `.helix/languages.toml` inside a Fish workspace).
   If you are working from a local clone, you can point `[[grammar]]` at the local path instead:

   ```toml
   [[grammar]]
   name = "fsh"
   source = { path = "/path/to/fish/editors/tree-sitter-fsh" }
   ```

2. Copy the queries into Helix's runtime directory:

   ```sh
   mkdir -p ~/.config/helix/runtime/queries/fsh
   cp runtime/queries/fsh/*.scm ~/.config/helix/runtime/queries/fsh/
   ```

3. Fetch and build the grammar:

   ```sh
   hx --grammar fetch
   hx --grammar build
   ```

4. Verify the setup:

   ```sh
   hx --health fsh
   ```

   Both the `fsh` tree-sitter grammar (`highlight`, `indent`, `textobject`, `locals`) and the
   `fishc` language server should report as configured.
