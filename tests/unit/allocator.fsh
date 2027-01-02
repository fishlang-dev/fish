// `fishc build --allocator=mimalloc|jemalloc`: the runtime's fsh_rt_alloc built over the library
// found on the system. Finding it is tested in process; the builds are the native fishc's, and a
// library this machine lacks skips its build rather than failing it.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { findAllocator, hostTarget } from "../../src/target.fsh";
import {
  built,
  fishc,
  removed,
  runtimeArgs,
  same,
  scratch,
  text,
  write,
} from "./support.fsh";

test("an allocator for another target is looked for only in its sysroot", () => {
  let target = hostTarget();
  target.triple = "x86_64-unknown-linux-gnu";
  target.compile = ["-target", "x86_64-unknown-linux-gnu"];
  const found = findAllocator(target, "mimalloc");
  assert(
    "missing" in found &&
      found.missing.includes(
        "needs mimalloc built for x86_64-unknown-linux-gnu, and no sysroot was given",
      ),
    `found: ${JSON.stringify(found)}`,
  );
});

test(
  "--allocator refused where it can't apply",
  () => {
    const root = scratch("fish-allocator-");
    write(
      join(root, "main.fsh"),
      `function main() {\n  console.log("hi");\n}\n`,
    );
    const checks: [string[], string][] = [
      [
        ["build", "main.fsh", "--allocator=tcmalloc"],
        "2 fishc build: '--allocator' takes mimalloc, jemalloc or fish, not 'tcmalloc'; leave it out for the system allocator\n",
      ],
      [
        ["run", "main.fsh", "--allocator=mimalloc"],
        "2 fishc run: '--allocator' chooses the allocator a built binary links; build with 'fishc build --allocator=mimalloc|jemalloc|fish', then run the binary it writes\n",
      ],
    ];
    for (const [args, want] of checks) {
      const got = fishc(root, args.clone());
      same(`${got.code} ${got.err}`, want, `fishc ${args.join(" ")}`);
    }
    removed(root);
  },
  { timeout: 120_000 },
);

function allocatorBuild(name: string): void {
  if ("missing" in findAllocator(hostTarget(), name))
    skip(
      `${name} isn't installed (brew install ${name}, or apt install lib${name}-dev)`,
    );
  const root = scratch("fish-allocator-");
  const file = join(root, "main.fsh");
  write(
    file,
    `function main() {\n  let words: string[] = [];\n  for (let i = 0; i < 1000; i++) words.push(\`w\${i}\`);\n  console.log(words.length, words[999]);\n}\n`,
  );
  const [args, object] = runtimeArgs(root, file, [`--allocator=${name}`]);
  assert(
    args.includes(`-DFSH_ALLOC_${name.toUpperCase()}`),
    `the runtime's flags: ${args}`,
  );
  same(object, `runtime-${name}`, "the runtime's object name");
  const plain = built(
    root,
    "plain",
    `function main() {\n  console.log("plain");\n}\n`,
  );
  same(
    text(spawnSync(plain, []).stdout),
    "plain\n",
    "the system allocator's build",
  );
  const out = join(root, "main");
  const build = fishc(root, ["build", file, "-o", out, `--allocator=${name}`]);
  same(`${build.code} ${build.err}`, "0 ", `building with --allocator=${name}`);
  same(
    text(spawnSync(out, []).stdout),
    "1000 w999\n",
    `the ${name} build's output`,
  );
  removed(root);
}

test(
  "--allocator=mimalloc builds the runtime over mimalloc",
  () => allocatorBuild("mimalloc"),
  { timeout: 300_000 },
);
test(
  "--allocator=jemalloc builds the runtime over jemalloc",
  () => allocatorBuild("jemalloc"),
  { timeout: 300_000 },
);
