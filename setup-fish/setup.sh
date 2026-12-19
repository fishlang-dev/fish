#!/bin/sh
# The steps of the setup-fish action, run as `setup.sh resolve|clang|install`. The download, its
# sha256 check and the hello-world build are install.sh's; this adds what a runner needs around
# them: a version fixed before the cache is looked up, a clang 15 or newer, and GITHUB_PATH.
set -eu

repo="https://github.com/fishlang-dev/fish"
home="${FISHC_HOME:-$HOME/.fishc}"
bin="$home/bin"

fail() { printf '::error::setup-fish: %s\n' "$*" >&2; exit 1; }

case "$(uname -m)" in
  x86_64 | amd64) arch=x64 ;;
  arm64 | aarch64) arch=arm64 ;;
  *) fail "fishc has no release for $(uname -m) processors" ;;
esac
case "$(uname -s)" in
  Darwin) os=darwin ;;
  Linux) os=linux ;;
  *) fail "fishc runs on macOS and Linux runners, not $(uname -s)" ;;
esac

clang_major() { "$1" --version 2>/dev/null | sed -n 's/.*clang version \([0-9][0-9]*\).*/\1/p' | head -n 1; }

# The newest clang 15 or newer on PATH, plain or versioned as Ubuntu installs them.
find_clang() {
  best='' best_major=0
  for cc in clang clang-21 clang-20 clang-19 clang-18 clang-17 clang-16 clang-15; do
    path=$(command -v "$cc" 2>/dev/null) || continue
    major=$(clang_major "$path")
    [ -n "$major" ] && [ "$major" -ge 15 ] && [ "$major" -gt "$best_major" ] && { best=$path; best_major=$major; }
  done
  [ -n "$best" ] && printf '%s\n' "$best"
}

case "${1:-}" in
  resolve)
    version="${INPUT_VERSION:-latest}"
    if [ "$version" = latest ]; then
      latest=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$repo/releases/latest") || fail "couldn't reach $repo"
      version=${latest##*/}
      case "$version" in v*) ;; *) fail "$repo has no release yet" ;; esac
    fi
    version=${version#v}
    printf 'version=%s\nname=fishc-%s-%s-%s\nhome=%s\n' "$version" "$version" "$arch" "$os" "$home" >>"$GITHUB_OUTPUT"
    ;;
  clang)
    cc=$(find_clang) || true
    if [ -z "$cc" ] && [ "$os" = linux ] && command -v apt-get >/dev/null; then
      sudo apt-get update -qq && sudo apt-get install -y -qq clang >/dev/null
      cc=$(find_clang) || true
    fi
    if [ -z "$cc" ]; then
      if [ "$os" = darwin ]; then fail "fishc needs clang 15 or newer; this runner has none (xcode-select --install)"
      else fail "fishc needs clang 15 or newer, and none could be found or installed"; fi
    fi
    mkdir -p "$bin"
    # fishc runs `clang` from PATH, so a versioned one is linked under that name.
    [ "$(basename "$cc")" = clang ] || ln -sf "$cc" "$bin/clang"
    printf '%s\n' "$bin" >>"$GITHUB_PATH"
    echo "using $cc, clang $(clang_major "$cc")"
    ;;
  install)
    name="fishc-$INPUT_RESOLVED-$arch-$os"
    mkdir -p "$bin"
    export PATH="$bin:$PATH"
    if [ -x "$home/$name/bin/fishc" ]; then
      ln -sf "$home/$name/bin/fishc" "$bin/fishc"
      echo "fishc $INPUT_RESOLVED restored from the cache"
    else
      FISHC_VERSION="$INPUT_RESOLVED" FISHC_HOME="$home" FISHC_BIN_DIR="$bin" FISHC_NO_MODIFY_PATH=1 \
        sh "$(dirname "$0")/../install.sh"
    fi
    printf '%s\n' "$bin" >>"$GITHUB_PATH"
    printf 'fishc=%s\n' "$home/$name/bin/fishc" >>"$GITHUB_OUTPUT"
    "$bin/fishc" --version
    ;;
  *) fail "usage: setup.sh resolve|clang|install" ;;
esac
