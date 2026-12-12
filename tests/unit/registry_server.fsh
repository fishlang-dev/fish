// The registry server in registry/, built with the native fishc and driven from one shell: a token,
// publishing, the index fishc reads, search, info, downloads with counts, `fishc yank`, and `fishc add`
// resolving through `--registry`. Each step prints one line the test compares.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import {
  fishc,
  fishcPath,
  freePort,
  removed,
  root,
  same,
  scratch,
  text,
} from "./support.fsh";

const SCRIPT = String.raw`set -u
reg="$1"; port="$2"; fishc="$3"
export REGISTRY_DB="$PWD/registry.db" REGISTRY_ARCHIVES="$PWD/archives" REGISTRY_PORT="$port" FISH_CACHE_DIR="$PWD/cache"
token=$("$reg" token ann)
other=$("$reg" token bob)
"$reg" 2>server.log & pid=$!
trap 'kill $pid 2>/dev/null' EXIT
base="http://127.0.0.1:$port"
for i in $(seq 100); do curl -s -o /dev/null "$base/index/config.json" && break; sleep 0.1; done
printf 'greet archive' | gzip -n > greet.tar.gz
put() { curl -s -o /dev/null -w "%{http_code}\n" -X PUT -H "authorization: Bearer $1" -H 'fish-dependencies: {}' -H 'fish-unsafe: false' --data-binary @greet.tar.gz "$base/api/v1/packages/greet/$2"; }
echo "publish $(put "$token" 1.0.0)"
echo "again $(put "$token" 1.0.0)"
echo "other owner $(put "$other" 1.1.0)"
echo "no token $(curl -s -o /dev/null -w '%{http_code}' -X PUT --data-binary @greet.tar.gz "$base/api/v1/packages/greet/1.2.0")"
echo "second $(put "$token" 1.1.0)"
echo "bad source $(curl -s -o /dev/null -w '%{http_code}' -X PUT -H "authorization: Bearer $token" -H 'fish-source: nothing' --data-binary @greet.tar.gz "$base/api/v1/packages/greet/1.2.0")"
echo "config $(curl -s "$base/index/config.json")"
curl -s "$base/index/gr/greet" | sed 's/"sha256":"[0-9a-f]*"/"sha256":"-"/'
echo "download $(curl -s "$base/api/v1/packages/greet/1.0.0/download" | gunzip)"
echo "yank by bob $(FISH_REGISTRY_TOKEN="$other" "$fishc" yank greet@1.1.0 --registry "sparse+$base/index" 2>&1)"
FISH_REGISTRY_TOKEN="$token" "$fishc" yank greet@1.1.0 --registry "sparse+$base/index"
echo "info $(curl -s "$base/api/v1/packages/greet" | sed 's/"published":"[^"]*"/"published":"-"/g')"
echo "search $(curl -s "$base/api/v1/search?q=ree")"
echo "missing $(curl -s -w ' %{http_code}' "$base/api/v1/packages/nothing")"
"$fishc" new app >/dev/null && cd app && "$fishc" add greet --registry "sparse+$base/index" >/dev/null && grep greet fish.toml
`;

test(
  "the registry server publishes, serves the index fishc reads, counts downloads and yanks",
  () => {
    const dir = scratch("fish-registry-server-");
    const server = join(dir, "registry");
    const made = fishc(root(), ["build", "registry/main.fsh", "-o", server]);
    same(made.err, "", "building the registry");
    const port = freePort();
    const run = spawnSync(
      "sh",
      ["-c", SCRIPT, "sh", server, String(port), fishcPath()],
      { cwd: dir },
    );
    same(
      text(run.stdout),
      [
        "publish 201",
        "again 409",
        "other owner 403",
        "no token 401",
        "second 201",
        "bad source 400",
        `config {"dl":"http://127.0.0.1:${port}/api/v1/packages/{name}/{version}/download"}`,
        `{"name":"greet","version":"1.0.0","dependencies":{},"sha256":"-","yanked":false,"unsafe":false}`,
        `{"name":"greet","version":"1.1.0","dependencies":{},"sha256":"-","yanked":false,"unsafe":false}`,
        "download greet archive",
        `yank by bob fishc yank: the registry refused yanking greet 1.1.0: {"error":"'greet' belongs to another owner"}`,
        `yanked greet 1.1.0 at http://127.0.0.1:${port}/api/v1/packages/greet`,
        `info {"name":"greet","owner":"ann","downloads":1,"versions":[{"version":"1.0.0","yanked":false,"downloads":1,"published":"-","verification":"unverified","repository":null,"commit":null,"detail":null},{"version":"1.1.0","yanked":true,"downloads":0,"published":"-","verification":"unverified","repository":null,"commit":null,"detail":null}]}`,
        `search {"packages":[{"name":"greet","downloads":1,"latest":"1.0.0"}]}`,
        `missing {"error":"no package 'nothing'"} 404`,
        `greet = { version = "^1.0.0" }`,
        "",
      ].join("\n"),
      "the session",
    );
    removed(dir);
  },
  { timeout: 600_000 },
);

// Three releases of one package published with fishc: one from a pushed commit, one with
// --allow-dirty, and one from a commit never pushed. `registry verify` packs the first again from
// its source, never tries the second, and can't fetch the third.
const VERIFY = String.raw`set -u
reg="$1"; port="$2"; fishc="$3"
export REGISTRY_DB="$PWD/registry.db" REGISTRY_ARCHIVES="$PWD/archives" REGISTRY_PORT="$port" FISH_CACHE_DIR="$PWD/cache" REGISTRY_FISHC="$fishc" REGISTRY_LOCAL_SOURCES=1
export FISH_REGISTRY_TOKEN=$("$reg" token ann)
"$reg" 2>server.log & pid=$!
trap 'kill $pid 2>/dev/null' EXIT
base="http://127.0.0.1:$port"
for i in $(seq 100); do curl -s -o /dev/null "$base/index/config.json" && break; sleep 0.1; done
g() { git -c user.name=t -c user.email=t@t "$@"; }
git init -q --bare remote.git
remote="$PWD/remote.git"
mkdir -p greet/src && cd greet && git init -q
printf '[package]\nname = "greet"\nversion = "1.0.0"\ndescription = "a test package"\nlicense = "MIT"\n\n[registry]\nurl = "sparse+%s/index"\n' "$base" > fish.toml
printf 'export function hi(): string {\n  return "hi";\n}\n' > src/lib.fsh
bump() { sed "s/^version = .*/version = \"$1\"/" fish.toml > fish.new && mv fish.new fish.toml && g commit -qam "$1"; }
g add -A && g commit -qm 1.0.0 && git remote add origin "$remote" && git push -q origin HEAD
first=$(git rev-parse HEAD)
"$fishc" publish > publish.out 2>&1 || cat publish.out
bump 1.1.0 && git push -q origin HEAD && "$fishc" publish --allow-dirty > publish.out 2>&1 || cat publish.out
bump 1.2.0 && "$fishc" publish > publish.out 2>&1 || cat publish.out
cd ..
states() { curl -s "$base/api/v1/packages/greet" | grep -o '"verification":"[a-z]*"' | sed 's/.*:"//; s/"//' | tr '\n' ' '; }
echo "before $(states)"
"$reg" verify 2>verify.log || cat verify.log
echo "after $(states)"
info=$(curl -s "$base/api/v1/packages/greet")
case "$info" in *"\"commit\":\"$first\""*"\"repository\":\"$remote\""*) echo "source recorded";; *) echo "source missing: $info";; esac
echo "$info" | grep -o '"detail":"can.t check out' | head -1
curl -s "$base/index/gr/greet" | grep -o '"version":"[^"]*"\|"verified":true' | tr '\n' ' '
echo
`;

test(
  "registry verify packs a release again from the commit it was published from, and badges it when the archive matches",
  () => {
    const dir = scratch("fish-registry-verify-");
    const server = join(dir, "registry");
    const made = fishc(root(), ["build", "registry/main.fsh", "-o", server]);
    same(made.err, "", "building the registry");
    const port = freePort();
    const run = spawnSync(
      "sh",
      ["-c", VERIFY, "sh", server, String(port), fishcPath()],
      { cwd: dir },
    );
    same(
      text(run.stdout),
      [
        "before pending unverified pending ",
        "after verified unverified failed ",
        "source recorded",
        `"detail":"can't check out`,
        `"version":"1.0.0" "verified":true "version":"1.1.0" "version":"1.2.0" `,
        "",
      ].join("\n"),
      "the session",
    );
    removed(dir);
  },
  { timeout: 600_000 },
);
