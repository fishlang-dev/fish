// Worker count and os.availableParallelism() under FISH_WORKERS, CPU affinity, and cgroup v2/v1
// CPU quotas. Tests the live runtime C in src/runtime/start.c directly so both pure cgroup/quota
// helpers and an end-to-end native Fish binary (linked with the live runtime and run under
// FISH_LEAKS=1) are verified on macOS and Linux.
import { spawnSync } from "std:child_process";
import { mkdirSync } from "std:fs";
import { join } from "std:path";
import {
  fishc,
  read,
  removed,
  root,
  same,
  scratch,
  text,
  write,
} from "./support.fsh";

const RUNTIME_FILES: string[] = [
  "prelude.c",
  "strings.c",
  "profile.c",
  "collections.c",
  "sim_fs.c",
  "values.c",
  "numbers.c",
  "json.c",
  "process.c",
  "format.c",
  "CASEMAP",
  "casing.c",
  "timeline.c",
  "tasks.c",
  "sync.c",
  "signals.c",
  "reactor.c",
  "fs.c",
  "child.c",
  "net.c",
  "inspector.c",
  "start.c",
  "regex.c",
];

function extractCasemap(): string {
  const src = read(join(root(), "src", "casemap.fsh"));
  const marker = "String.raw`";
  const start = src.indexOf(marker);
  assert(start >= 0, "casemap.fsh should contain String.raw`");
  const end = src.lastIndexOf("`");
  assert(end > start, "casemap.fsh should close template literal");
  return src.slice(start + (marker.length as i64), end);
}

function assembleRuntime(): string {
  const r = root();
  let parts: string[] = [];
  for (const name of RUNTIME_FILES) {
    if (name === "CASEMAP") {
      parts.push(extractCasemap());
    } else {
      parts.push(read(join(r, "src", "runtime", name)));
    }
  }
  return parts.join("");
}

function workerCountSlice(): string {
  const src = read(join(root(), "src", "runtime", "start.c"));
  const beginMarker =
    "static __attribute__((unused)) int64_t fsh_quota_ceil(";
  const endMarker = "int64_t fsh_rt_worker_count(";
  const start = src.indexOf(beginMarker);
  const end = src.indexOf(endMarker);
  assert(start >= 0, "start.c should define fsh_quota_ceil");
  assert(end > start, "start.c should define fsh_rt_worker_count after fsh_quota_ceil");
  return src.slice(start, end);
}

test(
  "worker count C helpers compile cleanly with -Wall -Wextra -Werror on host and Linux paths",
  () => {
    const dir = scratch("fish-workers-syntax-");
    const slice = workerCountSlice();
    const hostSrc =
      `#include <errno.h>\n#include <limits.h>\n#include <stdint.h>\n#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include <unistd.h>\n` +
      slice;
    const hostFile = join(dir, "host_check.c");
    write(hostFile, hostSrc);
    const hostRun = spawnSync("clang", [
      "-x",
      "c",
      "-fsyntax-only",
      "-Wall",
      "-Wextra",
      "-Werror",
      hostFile,
    ]);
    assert(
      (hostRun.status ?? -1) === 0,
      `host clang -Wall -Wextra -Werror failed:\n${text(hostRun.stderr)}`,
    );

    const linuxSrc =
      `#include <errno.h>\n#include <limits.h>\n#include <stdint.h>\n#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include <unistd.h>\n` +
      `typedef struct { unsigned long bits[16]; } cpu_set_t;\n` +
      `static int sched_getaffinity(int pid, size_t size, cpu_set_t *set) { (void)pid; (void)size; (void)set; return 0; }\n` +
      `static int CPU_COUNT(const cpu_set_t *set) { (void)set; return 4; }\n` +
      `static size_t CPU_ALLOC_SIZE(int n) { return (size_t)n / 8; }\n` +
      `static cpu_set_t *CPU_ALLOC(int n) { return (cpu_set_t *)calloc(1, CPU_ALLOC_SIZE(n)); }\n` +
      `static int CPU_COUNT_S(size_t size, const cpu_set_t *set) { (void)size; (void)set; return 4; }\n` +
      `static void CPU_FREE(cpu_set_t *set) { free(set); }\n` +
      `#define __linux__ 1\n` +
      slice;
    const linuxFile = join(dir, "linux_check.c");
    write(linuxFile, linuxSrc);
    const linuxRun = spawnSync("clang", [
      "-x",
      "c",
      "-fsyntax-only",
      "-Wall",
      "-Wextra",
      "-Werror",
      linuxFile,
    ]);
    assert(
      (linuxRun.status ?? -1) === 0,
      `linux clang -Wall -Wextra -Werror failed:\n${text(linuxRun.stderr)}`,
    );
    removed(dir);
  },
  { timeout: 30_000 },
);

function makeDir(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't create ${path}: ${e.message}`);
  }
}

test(
  "cgroup v2/v1 quota parsing, hierarchy walk, and CPU limit combination",
  () => {
    const dir = scratch("fish-workers-helpers-");

    // Create fake cgroup v2 hierarchy:
    //   v2/cpu.max = "400000 100000\n" (4)
    //   v2/parent/cpu.max = "250000 100000\n" (3)
    //   v2/parent/child/cpu.max = "max 100000\n" (unlimited -> inherits parent's 3)
    //   v2/tight/cpu.max = "150000 100000\n" (2)
    //   v2/tight/leaf/cpu.max = "400000 100000\n" (4 -> parent's 2 is tighter)
    const v2Root = join(dir, "v2");
    makeDir(join(v2Root, "parent", "child"));
    makeDir(join(v2Root, "tight", "leaf"));
    write(join(v2Root, "cpu.max"), "400000 100000\n");
    write(join(v2Root, "parent", "cpu.max"), "250000 100000\n");
    write(join(v2Root, "parent", "child", "cpu.max"), "max 100000\n");
    write(join(v2Root, "tight", "cpu.max"), "150000 100000\n");
    write(join(v2Root, "tight", "leaf", "cpu.max"), "400000 100000\n");

    // Create fake cgroup v1 hierarchy:
    //   v1/cpu.cfs_quota_us = "-1\n", cpu.cfs_period_us = "100000\n" (unlimited)
    //   v1/slice/cpu.cfs_quota_us = "100001\n", cpu.cfs_period_us = "100000\n" (2)
    //   v1/slice/pod/cpu.cfs_quota_us = "-1\n", cpu.cfs_period_us = "100000\n" (inherits 2)
    const v1Root = join(dir, "v1");
    makeDir(join(v1Root, "slice", "pod"));
    write(join(v1Root, "cpu.cfs_quota_us"), "-1\n");
    write(join(v1Root, "cpu.cfs_period_us"), "100000\n");
    write(join(v1Root, "slice", "cpu.cfs_quota_us"), "100001\n");
    write(join(v1Root, "slice", "cpu.cfs_period_us"), "100000\n");
    write(join(v1Root, "slice", "pod", "cpu.cfs_quota_us"), "-1\n");
    write(join(v1Root, "slice", "pod", "cpu.cfs_period_us"), "100000\n");

    const driver = `
#include <assert.h>
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

${workerCountSlice()}

static void check_eq(int64_t got, int64_t want, const char *label) {
  if (got != want) {
    fprintf(stderr, "FAIL %s: got %lld, want %lld\\n", label, (long long)got, (long long)want);
    exit(1);
  }
}

int main(int argc, char **argv) {
  assert(argc == 3);
  const char *v2_root = argv[1];
  const char *v1_root = argv[2];

  // cgroup v2 cpu.max parsing and ceiling division
  check_eq(fsh_parse_cgroup_v2_cpu_max("50000 100000\\n"), 1, "v2 50000/100000");
  check_eq(fsh_parse_cgroup_v2_cpu_max("100000 100000\\n"), 1, "v2 100000/100000");
  check_eq(fsh_parse_cgroup_v2_cpu_max("100001 100000\\n"), 2, "v2 100001/100000");
  check_eq(fsh_parse_cgroup_v2_cpu_max("250000 100000\\n"), 3, "v2 250000/100000");
  check_eq(fsh_parse_cgroup_v2_cpu_max("max 100000\\n"), 0, "v2 max");
  check_eq(fsh_parse_cgroup_v2_cpu_max("max\\n"), 0, "v2 bare max");
  check_eq(fsh_parse_cgroup_v2_cpu_max("100000 0\\n"), 0, "v2 zero period");
  check_eq(fsh_parse_cgroup_v2_cpu_max("0 100000\\n"), 0, "v2 zero quota");
  check_eq(fsh_parse_cgroup_v2_cpu_max("-1 100000\\n"), 0, "v2 negative quota");
  check_eq(fsh_parse_cgroup_v2_cpu_max("9223372036854775807 100000\\n"), 92233720368548LL, "v2 huge quota no overflow");
  check_eq(fsh_parse_cgroup_v2_cpu_max("9223372036854775807 1\\n"), 9223372036854775807LL, "v2 INT64_MAX/1 no overflow");
  check_eq(fsh_parse_cgroup_v2_cpu_max("99999999999999999999999999 100000\\n"), 0, "v2 overflow ignored");
  check_eq(fsh_parse_cgroup_v2_cpu_max(""), 0, "v2 empty");
  check_eq(fsh_parse_cgroup_v2_cpu_max("garbage"), 0, "v2 garbage");

  // cgroup v1 cfs_quota_us / cfs_period_us parsing
  check_eq(fsh_parse_cgroup_v1_quota("50000\\n", "100000\\n"), 1, "v1 50000/100000");
  check_eq(fsh_parse_cgroup_v1_quota("100001\\n", "100000\\n"), 2, "v1 100001/100000");
  check_eq(fsh_parse_cgroup_v1_quota("250000\\n", "100000\\n"), 3, "v1 250000/100000");
  check_eq(fsh_parse_cgroup_v1_quota("-1\\n", "100000\\n"), 0, "v1 unlimited -1");
  check_eq(fsh_parse_cgroup_v1_quota("100000\\n", "0\\n"), 0, "v1 zero period");
  check_eq(fsh_parse_cgroup_v1_quota("9223372036854775807\\n", "100000\\n"), 92233720368548LL, "v1 huge quota no overflow");

  // /proc/self/cgroup parsing (distinguishing cpu from cpuset)
  char rel[PATH_MAX];
  const char *hybrid = "6:cpuset:/ignored\\n4:cpu,cpuacct:/docker/abc\\n0::/user.slice/app.scope\\n";
  assert(fsh_parse_proc_cgroup(hybrid, 1, rel, sizeof rel) == 1);
  assert(strcmp(rel, "/user.slice/app.scope") == 0);
  assert(fsh_parse_proc_cgroup(hybrid, 0, rel, sizeof rel) == 1);
  assert(strcmp(rel, "/docker/abc") == 0);
  assert(fsh_parse_proc_cgroup("6:cpuset:/only-cpuset\\n", 0, rel, sizeof rel) == 0);

  // /proc/self/mountinfo parsing and mount root stripping
  char mroot[PATH_MAX], mpnt[PATH_MAX];
  const char *m_v2 = "29 22 0:26 / /sys/fs/cgroup rw,nosuid - cgroup2 cgroup2 rw\\n";
  const char *m_v1 = "35 28 0:30 /docker/abc /sys/fs/cgroup/cpu,cpuacct rw - cgroup cgroup rw,cpu,cpuacct\\n";
  const char *m_cpuset = "36 28 0:31 / /sys/fs/cgroup/cpuset rw - cgroup cgroup rw,cpuset\\n";
  assert(fsh_parse_mountinfo_line(m_v2, 1, mroot, sizeof mroot, mpnt, sizeof mpnt) == 1);
  assert(strcmp(mroot, "/") == 0 && strcmp(mpnt, "/sys/fs/cgroup") == 0);
  assert(fsh_parse_mountinfo_line(m_v1, 0, mroot, sizeof mroot, mpnt, sizeof mpnt) == 1);
  assert(strcmp(mroot, "/docker/abc") == 0 && strcmp(mpnt, "/sys/fs/cgroup/cpu,cpuacct") == 0);
  assert(fsh_parse_mountinfo_line(m_cpuset, 0, mroot, sizeof mroot, mpnt, sizeof mpnt) == 0);
  assert(strcmp(fsh_strip_mount_root("/docker/abc", "/docker/abc"), "/") == 0);
  assert(strcmp(fsh_strip_mount_root("/docker/abc/sub", "/docker/abc"), "/sub") == 0);
  assert(strcmp(fsh_strip_mount_root("/other", "/docker/abc"), "/other") == 0);

  // Directory hierarchy walking on real temporary cgroup trees
  check_eq(fsh_cgroup_v2_quota_in(v2_root, "/parent/child"), 3, "v2 child inherits parent 3");
  check_eq(fsh_cgroup_v2_quota_in(v2_root, "/tight/leaf"), 2, "v2 parent 2 tighter than leaf 4");
  check_eq(fsh_cgroup_v2_quota_in(v2_root, "/missing/container/path"), 4, "v2 missing leaf falls back to root 4");
  check_eq(fsh_cgroup_v1_quota_in(v1_root, "/slice/pod"), 2, "v1 pod inherits slice 2");
  check_eq(fsh_cgroup_v1_quota_in(v1_root, "/"), 0, "v1 root unlimited");

  // Combining online CPUs, affinity, and cgroup quota
  check_eq(fsh_effective_cpu_count(8, 4, 2), 2, "min(8,4,2)");
  check_eq(fsh_effective_cpu_count(8, 2, 4), 2, "min(8,2,4)");
  check_eq(fsh_effective_cpu_count(2, 4, 4), 2, "min(2,4,4)");
  check_eq(fsh_effective_cpu_count(8, 0, 0), 8, "online only");
  check_eq(fsh_effective_cpu_count(8, 0, 3), 3, "quota limits online");
  check_eq(fsh_effective_cpu_count(8, 3, 0), 3, "affinity limits online");
  check_eq(fsh_effective_cpu_count(0, 0, 0), 1, "all zero clamps to 1");
  check_eq(fsh_effective_cpu_count(-1, -1, -1), 1, "all negative clamps to 1");
  check_eq(fsh_effective_cpu_count(0, 4, 0), 4, "affinity when online unknown");
  check_eq(fsh_effective_cpu_count(0, 0, 2), 2, "quota when online unknown");

  puts("ok");
  return 0;
}
`;
    const cFile = join(dir, "driver.c");
    const bin = join(dir, "driver");
    write(cFile, driver);
    const compile = spawnSync("clang", [
      "-Wall",
      "-Wextra",
      "-Werror",
      cFile,
      "-o",
      bin,
    ]);
    assert(
      (compile.status ?? -1) === 0,
      `compiling helper driver failed:\n${text(compile.stderr)}`,
    );
    const run = spawnSync(bin, [v2Root, v1Root]);
    assert(
      (run.status ?? -1) === 0,
      `helper driver failed:\n${text(run.stderr)}`,
    );
    same(text(run.stdout).trim(), "ok", "helper driver output");
    removed(dir);
  },
  { timeout: 30_000 },
);

test(
  "availableParallelism matches fsh_worker_count, respects FISH_WORKERS, and has zero leaks under FISH_LEAKS=1",
  () => {
    const dir = scratch("fish-workers-e2e-");
    const mainFsh = join(dir, "main.fsh");
    write(
      mainFsh,
      `import { availableParallelism } from "std:os";
declare function fsh_rt_worker_count(): i64;

async function main(): Promise<void> {
  const p = availableParallelism();
  const w = unsafe { fsh_rt_worker_count() };
  console.log(p, w);
}
`,
    );
    const irRun = fishc(dir, ["build", "main.fsh", "--emit-llvm"]);
    assert(
      irRun.code === 0,
      `emitting LLVM IR failed (${irRun.code}):\n${irRun.err}`,
    );
    const llFile = join(dir, "main.ll");
    const rtFile = join(dir, "runtime.c");
    const bin = join(dir, "prog");
    write(llFile, irRun.out);
    write(rtFile, assembleRuntime());

    let clangArgs: string[] = [
      "-DFSH_LOCK_ORDER",
      llFile,
      rtFile,
      "-lm",
      "-lpthread",
      "-o",
      bin,
    ];
    if (process.platform === "linux") clangArgs.push("-ldl");
    const link = spawnSync("clang", clangArgs);
    assert(
      (link.status ?? -1) === 0,
      `linking native test binary failed:\n${text(link.stderr)}`,
    );

    // FISH_WORKERS=3 with FISH_LEAKS=1
    const r3 = spawnSync("env", ["FISH_WORKERS=3", "FISH_LEAKS=1", bin]);
    assert(
      (r3.status ?? -1) === 0,
      `FISH_WORKERS=3 failed (${r3.status ?? -1}):\n${text(r3.stderr)}`,
    );
    same(text(r3.stdout).trim(), "3 3", "FISH_WORKERS=3 availableParallelism and workers");
    assert(
      !text(r3.stderr).includes("leaked"),
      `FISH_WORKERS=3 leaked memory:\n${text(r3.stderr)}`,
    );

    // FISH_WORKERS=1 with FISH_LEAKS=1
    const r1 = spawnSync("env", ["FISH_WORKERS=1", "FISH_LEAKS=1", bin]);
    assert(
      (r1.status ?? -1) === 0,
      `FISH_WORKERS=1 failed (${r1.status ?? -1}):\n${text(r1.stderr)}`,
    );
    same(text(r1.stdout).trim(), "1 1", "FISH_WORKERS=1 availableParallelism and workers");
    assert(
      !text(r1.stderr).includes("leaked"),
      `FISH_WORKERS=1 leaked memory:\n${text(r1.stderr)}`,
    );

    // FISH_WORKERS unset with FISH_LEAKS=1: both agree and are >= 1
    const rDefault = spawnSync("env", ["-u", "FISH_WORKERS", "FISH_LEAKS=1", bin]);
    assert(
      (rDefault.status ?? -1) === 0,
      `default workers failed (${rDefault.status ?? -1}):\n${text(rDefault.stderr)}`,
    );
    const parts = text(rDefault.stdout).trim().split(" ");
    assert(parts.length === 2, `expected two numbers, got: ${text(rDefault.stdout)}`);
    same(parts[0]!, parts[1]!, "default availableParallelism equals fsh_rt_worker_count");
    assert((parseInt(parts[0]!) ?? 0) >= 1, "default worker count >= 1");
    assert(
      !text(rDefault.stderr).includes("leaked"),
      `default workers leaked memory:\n${text(rDefault.stderr)}`,
    );

    // Invalid FISH_WORKERS=0 is refused with exit 101
    const rBad = spawnSync("env", ["FISH_WORKERS=0", bin]);
    assert((rBad.status ?? -1) === 101, `FISH_WORKERS=0 should exit 101, got ${rBad.status ?? -1}`);
    assert(
      text(rBad.stderr).includes(
        "FISH_WORKERS must be a whole number of worker threads, at least 1, not '0'",
      ),
      `unexpected error for FISH_WORKERS=0:\n${text(rBad.stderr)}`,
    );

    removed(dir);
  },
  { timeout: 60_000 },
);
