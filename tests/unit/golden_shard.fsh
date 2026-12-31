// Golden runner --shard parsing, balanced partitioning, and CLI integration.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  keepTimings,
  parseShard,
  shardIndices,
  shardOf,
  weightsOf,
} from "../goldencache.fsh";

test("parseShard accepts valid 1-based slices and rejects malformed inputs", () => {
  const one = parseShard("1/1");
  assert(
    one !== undefined && one!.index === 1 && one!.count === 1,
    "1/1 is valid",
  );
  const mid = parseShard("2/4");
  assert(
    mid !== undefined && mid!.index === 2 && mid!.count === 4,
    "2/4 is valid",
  );
  const last = parseShard("12/12");
  assert(
    last !== undefined && last!.index === 12 && last!.count === 12,
    "12/12 is valid",
  );

  const invalid = [
    "",
    "0/2",
    "3/2",
    "1/0",
    "0/0",
    "a/b",
    "1/b",
    "a/2",
    "1/2/3",
    "-1/2",
    "1/-2",
    "2",
    "1/",
    "/2",
    "01/2",
    "1/02",
    " 1/2",
    "1/2 ",
    "1/2x",
  ];
  for (const raw of invalid) {
    assert(parseShard(raw) === undefined, `expected '${raw}' to be rejected`);
  }
});

test("shardOf balances heavy programs across shards using kept timings", () => {
  const names = [
    "heavy_a.fsh",
    "heavy_b.fsh",
    "medium_c.fsh",
    "medium_d.fsh",
    "light_e.fsh",
    "light_f.fsh",
  ];
  let times = new Map<string, f64>();
  times.set("heavy_a.fsh", 1000.0);
  times.set("heavy_b.fsh", 950.0);
  times.set("medium_c.fsh", 300.0);
  times.set("medium_d.fsh", 250.0);
  times.set("light_e.fsh", 100.0);
  times.set("light_f.fsh", 50.0);

  const s1 = shardOf(names, 1, 2, times);
  const s2 = shardOf(names, 2, 2, times);

  // Two heaviest programs must land in different shards.
  const heavyInS1 = s1.includes("heavy_a.fsh") ? 1 : 0;
  const heavyBInS1 = s1.includes("heavy_b.fsh") ? 1 : 0;
  assert(
    heavyInS1 + heavyBInS1 === 1,
    `expected heavy programs split across shards, got s1=${JSON.stringify(s1)} s2=${JSON.stringify(s2)}`,
  );

  // Total weight spread across shards should be balanced.
  let load1: f64 = 0;
  let load2: f64 = 0;
  for (const n of s1) load1 += times.get(n) ?? 0;
  for (const n of s2) load2 += times.get(n) ?? 0;
  const diff = load1 > load2 ? load1 - load2 : load2 - load1;
  assert(
    diff <= 100.0,
    `expected balanced shard loads, got load1=${load1} load2=${load2}`,
  );

  // Unseen programs fall back to the mean of known times.
  const withUnseen = ["big.fsh", "small1.fsh", "small2.fsh", "unseen.fsh"];
  let partial = new Map<string, f64>();
  partial.set("big.fsh", 100.0);
  partial.set("small1.fsh", 10.0);
  partial.set("small2.fsh", 10.0);
  // Mean of known = 40.0; LPT assigns big (100) -> s1, unseen (40) -> s2, small1 (10) -> s2, small2 (10) -> s2.
  assert(
    JSON.stringify(shardOf(withUnseen, 1, 2, partial)) === '["big.fsh"]',
    `shard 1 with unseen: ${JSON.stringify(shardOf(withUnseen, 1, 2, partial))}`,
  );
  assert(
    JSON.stringify(shardOf(withUnseen, 2, 2, partial)) ===
      '["small1.fsh","small2.fsh","unseen.fsh"]',
    `shard 2 with unseen: ${JSON.stringify(shardOf(withUnseen, 2, 2, partial))}`,
  );
});

test("shards form an exact disjoint union across 1/n .. n/n and handle n > programs.length", () => {
  const names = [
    "alpha.fsh",
    "beta.fsh",
    "gamma.fsh",
    "delta.fsh",
    "epsilon.fsh",
    "zeta.fsh",
    "eta.fsh",
  ];
  let times = new Map<string, f64>();
  times.set("alpha.fsh", 500.0);
  times.set("beta.fsh", 120.0);
  times.set("gamma.fsh", 340.0);
  times.set("delta.fsh", 80.0);
  times.set("epsilon.fsh", 210.0);
  times.set("zeta.fsh", 90.0);
  // eta.fsh intentionally unseen

  const none = new Map<string, f64>();
  for (const count of [1 as usize, 2 as usize, 3 as usize, 5 as usize, 10 as usize]) {
    for (const useTimes of [false, true]) {
      const map = useTimes ? times.clone() : none.clone();
      let seen = new Set<string>();
      let total: usize = 0;
      for (let idx: usize = 1; idx <= count; idx++) {
        const slice = shardOf(names, idx, count, map);
        const indices = shardIndices(names, idx, count, map);
        assert(
          slice.length === indices.length,
          "shardOf and shardIndices lengths match",
        );
        // Indices within each shard stay in ascending original order.
        for (let j: usize = 1; j < indices.length; j++) {
          assert(
            indices[j]! > indices[j - 1]!,
            `shard ${idx}/${count} indices not in order`,
          );
        }
        for (const item of slice) {
          assert(
            !seen.has(item),
            `duplicate '${item}' in shard ${idx}/${count}`,
          );
          seen.add(item.clone());
          total++;
        }
      }
      assert(
        total === names.length && seen.size === names.length,
        `expected union size ${names.length} for count=${count}, got ${total}`,
      );
    }
  }

  // When count exceeds names.length, higher shards are empty.
  const weights = weightsOf(names, none);
  assert(weights.length === names.length, "weights length matches");
  assert(
    JSON.stringify(shardOf(names, 8, 10, none)) === "[]",
    "shard 8/10 is empty for 7 programs",
  );
  assert(
    JSON.stringify(shardOf(names, 10, 10, none)) === "[]",
    "shard 10/10 is empty for 7 programs",
  );
});

test("tests/run.fsh --shard integrates with --list, execution, empty shards, and validation", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-golden-shard-e2e-"));
    const repo = join(import.meta.dir, "..", "..");
    const fishc = process.env.FISHC ?? "fishc";
    const cacheDir = join(dir, "cache");
    const goldensDir = join(cacheDir, "goldens");
    let env: { [name: string]: string } = {};
    for (const [k, v] of Object.entries(process.env)) env[k] = v;
    env["FISH_CACHE_DIR"] = cacheDir;
    const decoder = new TextDecoder();

    const run = (extra: string[]) => {
      let args = ["run", "tests/run.fsh", "--", "--fishc", fishc];
      for (const a of extra) args.push(a);
      return spawnSync(fishc, args, { cwd: repo, env: env.clone() });
    };

    const lines = (buf: Ref<Uint8Array>): string[] => {
      const text = decoder.decode(buf).trim();
      return text === "" ? [] : text.split("\n");
    };

    // 1. Full --list compared to union of --shard 1/3, --shard=2/3, --shard 3/3.
    const fullRes = run(["--list"]);
    assert(
      fullRes.status === 0,
      `--list failed (${fullRes.status ?? -1}): ${decoder.decode(fullRes.stderr)}`,
    );
    const fullList = lines(fullRes.stdout);
    assert(fullList.length >= 3, `expected at least 3 golden programs, got ${fullList.length}`);

    const s1Res = run(["--list", "--shard", "1/3"]);
    const s2Res = run(["--list", "--shard=2/3"]);
    const s3Res = run(["--list", "--shard", "3/3"]);
    assert(s1Res.status === 0, `shard 1/3 --list failed: ${decoder.decode(s1Res.stderr)}`);
    assert(s2Res.status === 0, `shard 2/3 --list failed: ${decoder.decode(s2Res.stderr)}`);
    assert(s3Res.status === 0, `shard 3/3 --list failed: ${decoder.decode(s3Res.stderr)}`);

    let combined = new Set<string>();
    let combinedCount: usize = 0;
    for (const part of [lines(s1Res.stdout), lines(s2Res.stdout), lines(s3Res.stdout)]) {
      assert(part.length > 0, "each of 3 shards has at least one program");
      for (const item of part) {
        assert(!combined.has(item), `duplicate program '${item}' across shards`);
        combined.add(item.clone());
        combinedCount++;
      }
    }
    assert(
      combinedCount === fullList.length,
      `expected union of 3 shards (${combinedCount}) to equal full list (${fullList.length})`,
    );
    for (const item of fullList) {
      assert(combined.has(item), `missing program '${item}' from shard union`);
    }

    // 2. Seed timings for assignment.fsh cases and verify --shard 1/2 runs a slice cleanly
    //    and --shard 5/5 (past program count) exits 0 cleanly.
    let seeded = new Map<string, f64>();
    seeded.set("assignment.fsh > assignment", 5000.0);
    seeded.set("assignment.fsh > assignment_expressions", 4800.0);
    keepTimings(goldensDir, seeded);

    const a1List = run(["--list", "--shard", "1/2", "assignment.fsh >"]);
    const a2List = run(["--list", "--shard", "2/2", "assignment.fsh >"]);
    assert(a1List.status === 0 && a2List.status === 0, "pattern sharded --list succeeded");
    const a1Items = lines(a1List.stdout);
    const a2Items = lines(a2List.stdout);
    assert(
      a1Items.length === 1 && a2Items.length === 1 && a1Items[0]! !== a2Items[0]!,
      `expected two heavy assignment cases split across 2 shards, got ${JSON.stringify(a1Items)} and ${JSON.stringify(a2Items)}`,
    );

    const exec1 = run(["--jobs", "1", "--shard", "1/2", "assignment.fsh >"]);
    assert(
      exec1.status === 0,
      `shard 1/2 execution failed (${exec1.status ?? -1}):\n${decoder.decode(exec1.stdout)}\n${decoder.decode(exec1.stderr)}`,
    );
    assert(
      decoder.decode(exec1.stdout).includes("1 pass, 0 fail"),
      `unexpected shard 1/2 output: ${decoder.decode(exec1.stdout)}`,
    );

    const emptyList = run(["--list", "--shard", "5/5", "assignment.fsh >"]);
    assert(
      emptyList.status === 0 && lines(emptyList.stdout).length === 0,
      `empty shard --list should exit 0 with empty stdout, got status=${emptyList.status ?? -1} out=${decoder.decode(emptyList.stdout)}`,
    );

    const emptyExec = run(["--shard", "5/5", "assignment.fsh >"]);
    assert(
      emptyExec.status === 0 &&
        decoder.decode(emptyExec.stdout).includes("shard 5/5 has no programs"),
      `empty shard execution failed: status=${emptyExec.status ?? -1} out=${decoder.decode(emptyExec.stdout)} err=${decoder.decode(emptyExec.stderr)}`,
    );

    // 3. Invalid --shard values exit 2 with a clear error message.
    for (const badArgs of [
      ["--shard", "0/2"],
      ["--shard", "3/2"],
      ["--shard=a/b"],
      ["--shard"],
    ]) {
      const bad = run(badArgs.clone());
      assert(
        bad.status === 2 &&
          decoder.decode(bad.stderr).includes("--shard takes <index>/<count>"),
        `expected exit 2 for ${JSON.stringify(badArgs)}, got status=${bad.status ?? -1} err=${decoder.decode(bad.stderr)}`,
      );
    }

    // 4. Pattern matching nothing still exits 1 even with --shard.
    const noMatch = run(["--list", "--shard", "1/2", "__definitely_no_such_program__"]);
    assert(
      noMatch.status === 1 && decoder.decode(noMatch.stderr).includes("no programs matched"),
      `expected exit 1 for unmatched pattern, got status=${noMatch.status ?? -1} err=${decoder.decode(noMatch.stderr)}`,
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});
