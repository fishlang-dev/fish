#!/bin/sh
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

python3 "$ROOT/verify.py"

TS=""
if command -v tree-sitter >/dev/null 2>&1; then
  TS="$(command -v tree-sitter)"
elif [ -x "$ROOT/tree-sitter-fsh/node_modules/.bin/tree-sitter" ]; then
  TS="$ROOT/tree-sitter-fsh/node_modules/.bin/tree-sitter"
fi

if [ -n "$TS" ]; then
  echo "Running tree-sitter test against corpus..."
  (cd "$ROOT/tree-sitter-fsh" && "$TS" test)
  echo "Running tree-sitter highlight smoke check..."
  TMP_FSH="$(mktemp "${TMPDIR:-/tmp}/fish-highlight-XXXXXX.fsh")"
  trap 'rm -f "$TMP_FSH"' EXIT
  cat >"$TMP_FSH" <<'EOF'
macro function id(x: i64): i64 throws string {
  using res = open("a");
  const out = x |> match (%) {
    case Some(v) if v > 0 => v,
    case _ => 0,
  };
  return unsafe { out };
}
EOF
  (cd "$ROOT/tree-sitter-fsh" && "$TS" highlight "$TMP_FSH" >/dev/null)
  echo "OK: tree-sitter test and highlight passed."
else
  echo "NOTE: tree-sitter CLI not installed; skipped live tree-sitter test/highlight."
fi
