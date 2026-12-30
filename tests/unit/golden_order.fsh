// Golden runner timing persistence and slowest-first scheduling.
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  keepTimings,
  readTimings,
  slowestFirst,
  timingsPath,
} from "../goldencache.fsh";

test("timings persist in the golden cache and merge without clobbering other entries", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-golden-timings-"));
    let first = new Map<string, f64>();
    first.set("a.fsh", 120.5);
    first.set("http_slow.fsh", 4500.0);
    keepTimings(dir, first);

    const read1 = readTimings(dir);
    assert(read1.size === 2, `expected 2 timings, got ${read1.size}`);
    assert(read1.get("a.fsh") === 120.5, "a.fsh timing");
    assert(read1.get("http_slow.fsh") === 4500.0, "http_slow.fsh timing");

    let second = new Map<string, f64>();
    second.set("a.fsh", 95.0);
    second.set("b.fsh", 310.0);
    second.set("bad_neg.fsh", -5.0);
    second.set("", 50.0);
    keepTimings(dir, second);

    const read2 = readTimings(dir);
    assert(read2.size === 3, `expected 3 timings after merge, got ${read2.size}`);
    assert(read2.get("a.fsh") === 95.0, "updated a.fsh timing");
    assert(read2.get("b.fsh") === 310.0, "added b.fsh timing");
    assert(read2.get("http_slow.fsh") === 4500.0, "preserved http_slow.fsh timing");
    assert(read2.get("bad_neg.fsh") === undefined, "negative timing ignored");

    const files = readdirSync(dir);
    assert(
      files.length === 1 && files[0]! === "timings.json",
      `expected only timings.json, got ${JSON.stringify(files)}`,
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

test("slowestFirst orders slowest programs first with deterministic tie-breaking", () => {
  const names = [
    "z_fast.fsh",
    "a_unseen.fsh",
    "http_slow.fsh",
    "m_unseen.fsh",
    "b_tie.fsh",
    "a_tie.fsh",
  ];

  // With no recorded timings, every program has equal weight and orders by name ascending.
  let none = new Map<string, f64>();
  const firstRun = slowestFirst(names, none);
  assert(
    JSON.stringify(firstRun) === "[5,1,4,2,3,0]",
    `first run order: ${JSON.stringify(firstRun)}`,
  );

  // Known durations: http_slow (1000), a_tie (200), b_tie (200), z_fast (20).
  // Mean of known = (1000 + 200 + 200 + 20) / 4 = 355.
  // Unseen programs (a_unseen, m_unseen) weigh 355, after http_slow and before ties, in name order.
  let times = new Map<string, f64>();
  times.set("http_slow.fsh", 1000.0);
  times.set("a_tie.fsh", 200.0);
  times.set("b_tie.fsh", 200.0);
  times.set("z_fast.fsh", 20.0);

  const ordered = slowestFirst(names, times);
  assert(
    JSON.stringify(ordered) === "[2,1,3,5,4,0]",
    `slowest-first order: ${JSON.stringify(ordered)}`,
  );
});

test("missing and corrupt timing files are handled gracefully", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-golden-corrupt-"));
    assert(
      readTimings(join(dir, "missing")).size === 0,
      "missing directory gives empty map",
    );
    assert(readTimings(dir).size === 0, "missing timings.json gives empty map");

    const path = timingsPath(dir);
    writeFileSync(path, "{truncated json");
    assert(readTimings(dir).size === 0, "truncated JSON gives empty map");

    writeFileSync(path, "[1, 2, 3]");
    assert(readTimings(dir).size === 0, "wrong JSON shape gives empty map");

    writeFileSync(
      path,
      '{"version":999,"times":[{"name":"http_slow.fsh","ms":5000}]}',
    );
    assert(readTimings(dir).size === 0, "unknown version gives empty map");

    let fresh = new Map<string, f64>();
    fresh.set("recovered.fsh", 42.0);
    keepTimings(dir, fresh);
    const back = readTimings(dir);
    assert(
      back.size === 1 && back.get("recovered.fsh") === 42.0,
      "keepTimings recovers cleanly over a corrupt file",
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

test("golden runner writes timings and preserves them across runs", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fishc-golden-e2e-"));
    const repo = join(import.meta.dir, "..", "..");
    const fishc = process.env.FISHC ?? "fishc";
    const cacheDir = join(dir, "cache");
    const goldensDir = join(cacheDir, "goldens");
    let env: { [name: string]: string } = {};
    for (const [k, v] of Object.entries(process.env)) env[k] = v;
    env["FISH_CACHE_DIR"] = cacheDir;
    const args = [
      "run",
      "tests/run.fsh",
      "--",
      "--fishc",
      fishc,
      "--jobs",
      "2",
      "assignment.fsh",
    ];
    const decoder = new TextDecoder();

    const run1 = spawnSync(fishc, args.clone(), { cwd: repo, env: env.clone() });
    assert(
      run1.status === 0,
      `first run failed (${run1.status ?? -1}):\n${decoder.decode(run1.stdout)}\n${decoder.decode(run1.stderr)}`,
    );

    assert(existsSync(timingsPath(goldensDir)), "timings.json was created");
    const first = readTimings(goldensDir);
    const t1 = first.get("assignment.fsh > assignment");
    const t2 = first.get("assignment.fsh > assignment_expressions");
    assert(
      t1 !== undefined && t1! >= 0,
      `missing assignment timing in ${JSON.stringify([...first.keys()])}`,
    );
    assert(
      t2 !== undefined && t2! >= 0,
      `missing assignment_expressions timing in ${JSON.stringify([...first.keys()])}`,
    );

    // Seed an unrelated program and a stale generation directory to verify run 2 merges timings
    // and generation cleanup does not delete timings.json.
    let seeded = new Map<string, f64>();
    seeded.set("http_seeded.fsh", 5000.0);
    keepTimings(goldensDir, seeded);
    const stale = join(goldensDir, "stale_generation");
    mkdirSync(stale, { recursive: true });

    const run2 = spawnSync(fishc, args, { cwd: repo, env });
    assert(
      run2.status === 0,
      `second run failed (${run2.status ?? -1}):\n${decoder.decode(run2.stdout)}\n${decoder.decode(run2.stderr)}`,
    );

    assert(!existsSync(stale), "stale generation directory was cleaned up");
    assert(existsSync(timingsPath(goldensDir)), "timings.json survived cleanup");
    const second = readTimings(goldensDir);
    assert(
      second.get("http_seeded.fsh") === 5000.0,
      "seeded timing was preserved across second run",
    );
    assert(
      second.get("assignment.fsh > assignment") !== undefined,
      "assignment timing present after second run",
    );
    assert(
      second.get("assignment.fsh > assignment_expressions") !== undefined,
      "assignment_expressions timing present after second run",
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
