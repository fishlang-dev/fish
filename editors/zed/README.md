# Fish Lang for Zed

Zed extension for Fish Lang (`.fsh`): syntax highlighting, indentation, bracket matching, outline,
text objects, and the `fishc lsp` language server.

The extension and grammar are named `fsh` so they do not conflict with the `fish` shell.

## Requirements

- [Zed](https://zed.dev)
- `fishc` on `PATH` (or configured in Zed's `settings.json`)
- Rust toolchain with the `wasm32-wasip1` target (when installing as a dev extension)

## Installing as a Dev Extension

This extension is ready to publish to the Zed extension registry, but is not published yet.
To use it from a local checkout:

1. Open Zed and run **zed: install dev extension** from the command palette.
2. Select `editors/zed` inside this repository.

## Configuration

If `fishc` is not on your `PATH`, set its path in Zed's `settings.json`:

```json
{
  "lsp": {
    "fishc": {
      "binary": {
        "path": "/path/to/fishc",
        "arguments": ["lsp"]
      }
    }
  }
}
```
