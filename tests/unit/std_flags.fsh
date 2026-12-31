// Unit tests for std:flags: global on/off, named users, deterministic SHA-256 percentage
// rollouts, typed variants, error handling, file loading, manual reload, and live reload.
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { STD_MODULES, STD_ONLY } from "../../src/std.fsh";
import {
  FlagsError,
  flagBucket,
  loadFlags,
  loadTypedFlags,
  parseFlags,
  parseTypedFlags,
} from "../../src/std/modules/flags.fsh";

type AppFlag = "dark_mode" | "legacy" | "beta_ui" | "banner" | "missing_on";
type LiveFlag = "feature_a" | "feature_b";

function expectFlagsError(
  label: string,
  fn: () => void throws FlagsError,
): void {
  let caught = false;
  try {
    fn();
  } catch (e) {
    if (e instanceof FlagsError) caught = true;
  }
  assert(caught, "expected FlagsError for " + label);
}

test("std:flags is registered in std and requires fs capability", () => {
  assert(STD_MODULES["flags"] !== undefined, "flags in STD_MODULES");
  assert(STD_ONLY.has("flags"), "flags in STD_ONLY");
  const needs = moduleNeeds("flags", "*");
  assert(
    needs !== undefined && needs.length === 1 && needs[0] === "fs",
    "flags requires fs capability",
  );
});

test("global on/off, named users, allowlist/denylist, and kill switch", () => {
  try {
    const json = JSON.stringify({
      dark_mode: true,
      legacy: false,
      global_obj: { enabled: true, denyUsers: ["banned"] },
      beta_ui: { enabled: true, users: ["alice", "bob"], denyUsers: ["bob"] },
      users_only: { users: ["carol"] },
      killed: { enabled: false, users: ["alice"], percentage: 100 },
      hybrid: {
        enabled: true,
        users: ["vip"],
        denyUsers: ["blocked"],
        percentage: 0,
      },
    });
    const store = parseFlags(json);

    assert(store.isEnabled("dark_mode") === true, "dark_mode global on");
    assert(store.isEnabled("dark_mode", "anyone") === true, "dark_mode user on");
    assert(store.isEnabled("legacy") === false, "legacy global off");
    assert(store.isEnabled("legacy", "alice") === false, "legacy user off");
    assert(store.isEnabled("unknown_flag") === false, "unknown defaults false");
    assert(
      store.isEnabled("unknown_flag", "alice", true) === true,
      "unknown fallback true",
    );

    assert(store.isEnabled("global_obj") === true, "global_obj anonymous on");
    assert(store.isEnabled("global_obj", "alice") === true, "global_obj alice");
    assert(
      store.isEnabled("global_obj", "banned") === false,
      "global_obj banned",
    );

    assert(store.isEnabled("beta_ui", "alice") === true, "beta_ui alice");
    assert(store.isEnabled("beta_ui", "bob") === false, "beta_ui denied bob");
    assert(store.isEnabled("beta_ui", "dave") === false, "beta_ui dave");
    assert(store.isEnabled("beta_ui") === false, "beta_ui anonymous");
    assert(store.isEnabled("users_only", "carol") === true, "users_only carol");
    assert(
      store.isEnabled("users_only", "alice") === false,
      "users_only alice",
    );

    assert(
      store.isEnabled("killed", "alice") === false,
      "killed overrides user",
    );
    assert(
      store.isEnabled("killed", "anyone") === false,
      "killed overrides 100%",
    );

    assert(store.isEnabled("hybrid", "vip") === true, "hybrid vip allowed");
    assert(
      store.isEnabled("hybrid", "blocked") === false,
      "hybrid blocked denied",
    );
    assert(
      store.isEnabled("hybrid", "regular") === false,
      "hybrid 0% rollout off",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("deterministic SHA-256 percentage rollout, stability, distribution, and independence", () => {
  try {
    const json = JSON.stringify({
      rollout_zero: { percentage: 0 },
      rollout_full: { rollout: 100, denyUsers: ["excluded"] },
      rollout_half: { percentage: 50 },
      rollout_other: { rollout: 50 },
    });
    const store = parseFlags(json);

    assert(store.isEnabled("rollout_zero") === false, "0% anonymous false");
    assert(store.isEnabled("rollout_full") === true, "100% anonymous true");
    assert(
      store.isEnabled("rollout_full", "excluded") === false,
      "100% respects denyUsers",
    );
    assert(store.isEnabled("rollout_half") === false, "50% anonymous false");

    let halfCount: i64 = 0;
    let differCount: i64 = 0;
    for (let i: i64 = 0; i < 200; i++) {
      const uid = "user-" + String(i);
      assert(
        store.isEnabled("rollout_zero", uid) === false,
        "0% always false",
      );
      assert(store.isEnabled("rollout_full", uid) === true, "100% always true");

      const b1 = flagBucket("rollout_half", uid);
      const b2 = flagBucket("rollout_half", uid);
      assert(b1 >= 0 && b1 < 100, "bucket in 0..99");
      assert(b1 === b2, "bucket deterministic for same user");

      const r1 = store.isEnabled("rollout_half", uid);
      const r2 = store.isEnabled("rollout_half", uid);
      assert(r1 === r2, "rollout stable for same user");
      if (r1) halfCount += 1;

      const other = store.isEnabled("rollout_other", uid);
      if (r1 !== other) differCount += 1;
    }
    assert(
      halfCount >= 70 && halfCount <= 130,
      "50% rollout distribution sanity: " + String(halfCount),
    );
    assert(
      differCount >= 50,
      "different flags hash independently: " + String(differCount),
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("typed variants, Flags<K> defaults, and validation errors", () => {
  try {
    const json = JSON.stringify({
      dark_mode: true,
      legacy: false,
      beta_ui: { enabled: true, users: ["alice"] },
      banner: { enabled: true, value: "welcome-v2" },
      limit: { enabled: true, value: 42 },
      ratio: { enabled: true, value: 0.75 },
      disabled_val: { enabled: false, value: "hidden" },
    });
    const store = parseFlags(json);

    assert(
      store.getString("banner", "default") === "welcome-v2",
      "getString enabled",
    );
    assert(
      store.getString("disabled_val", "default") === "default",
      "getString disabled",
    );
    assert(
      store.getString("limit", "default") === "default",
      "getString wrong type",
    );
    assert(store.getInt("limit", 0) === 42, "getInt enabled");
    assert(store.getInt("ratio", 9) === 9, "getInt rejects float");
    assert(store.getNumber("ratio", 0.0) === 0.75, "getNumber enabled");
    assert(store.getRule("dark_mode") !== null, "getRule present");
    assert(store.getRule("nope") === null, "getRule absent");
    assert(store.names().length === 7, "names count");

    const typed = parseTypedFlags<AppFlag>(json, [
      { name: "missing_on", enabled: true },
    ]);
    assert(typed.isEnabled("dark_mode") === true, "typed dark_mode");
    assert(typed.isEnabled("legacy") === false, "typed legacy");
    assert(typed.isEnabled("beta_ui", "alice") === true, "typed beta_ui alice");
    assert(typed.isEnabled("missing_on") === true, "typed default true");
    assert(
      typed.getString("banner", "none") === "welcome-v2",
      "typed getString",
    );

    expectFlagsError("missing file", () => {
      loadFlags("/nonexistent/path/to/flags.json");
    });
    expectFlagsError("malformed json", () => {
      parseFlags("{not json");
    });
    expectFlagsError("array root", () => {
      parseFlags("[true, false]");
    });
    expectFlagsError("bad rule type", () => {
      parseFlags('{"a": 123}');
    });
    expectFlagsError("negative percentage", () => {
      parseFlags('{"a": {"percentage": -1}}');
    });
    expectFlagsError("over 100 percentage", () => {
      parseFlags('{"a": {"percentage": 101}}');
    });
    expectFlagsError("fractional percentage", () => {
      parseFlags('{"a": {"rollout": 12.5}}');
    });
    expectFlagsError("both percentage and rollout", () => {
      parseFlags('{"a": {"percentage": 10, "rollout": 20}}');
    });
    expectFlagsError("bad enabled type", () => {
      parseFlags('{"a": {"enabled": "yes"}}');
    });
    expectFlagsError("bad users type", () => {
      parseFlags('{"a": {"users": [1, 2]}}');
    });
  } catch (e) {
    assert(false, e.message);
  }
});

test(
  "file loading, manual reload, live reload on edit, malformed recovery, and clean close",
  async () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-flags-live-"));
      const file = join(dir, "flags.json");
      writeFileSync(
        file,
        JSON.stringify({
          feature_a: false,
          feature_b: { enabled: true, users: ["alice"] },
        }),
      );

      const store = loadFlags(file);
      assert(store.version() === 1, "initial version 1");
      assert(store.lastError() === null, "initial lastError null");
      assert(store.isEnabled("feature_a") === false, "initial feature_a false");
      assert(
        store.isEnabled("feature_b", "alice") === true,
        "initial feature_b alice true",
      );

      writeFileSync(
        file,
        JSON.stringify({
          feature_a: true,
          feature_b: { enabled: true, users: ["bob"] },
        }),
      );
      const err1 = store.reload();
      assert(err1 === null, "valid reload returns null");
      assert(store.version() === 2, "version incremented to 2");
      assert(store.isEnabled("feature_a") === true, "reloaded feature_a true");
      assert(
        store.isEnabled("feature_b", "alice") === false,
        "reloaded feature_b alice false",
      );
      assert(
        store.isEnabled("feature_b", "bob") === true,
        "reloaded feature_b bob true",
      );

      // Malformed edit during manual reload keeps last valid config.
      writeFileSync(file, "{ broken json");
      const err2 = store.reload();
      assert(err2 !== null, "malformed reload returns error");
      assert(store.lastError() !== null, "lastError recorded");
      assert(store.version() === 2, "version unchanged on bad reload");
      assert(
        store.isEnabled("feature_a") === true,
        "last valid feature_a preserved",
      );
      assert(
        store.isEnabled("feature_b", "bob") === true,
        "last valid feature_b preserved",
      );

      // Invalid percentage during manual reload keeps last valid config.
      writeFileSync(file, '{"feature_a": {"percentage": 150}}');
      const err3 = store.reload();
      assert(err3 !== null, "out-of-range percentage reload returns error");
      assert(store.version() === 2, "version still 2");
      assert(
        store.isEnabled("feature_a") === true,
        "still preserving valid config",
      );

      // Live reload via watch() with a cloned reader handle.
      writeFileSync(file, '{"feature_a": false, "feature_b": false}');
      const err4 = store.reload();
      assert(err4 === null, "reset before watch");
      assert(store.version() === 3, "version 3");

      const reader = store.clone();
      store.watch(10);

      // Malformed live edit should not crash and should keep last valid config.
      writeFileSync(file, "{ still broken");
      let waitedBad: i64 = 0;
      while (reader.lastError() === null && waitedBad < 200) {
        await sleep(10);
        waitedBad += 1;
      }
      assert(
        reader.lastError() !== null,
        "live watch recorded malformed error",
      );
      assert(
        reader.version() === 3,
        "live watch kept version 3 on malformed edit",
      );
      assert(
        reader.isEnabled("feature_a") === false,
        "live watch kept last valid state",
      );

      // Next valid live edit should be picked up automatically by the clone.
      writeFileSync(
        file,
        '{"feature_a": true, "feature_b": {"users": ["eve"]}}',
      );
      let waitedGood: i64 = 0;
      while (!reader.isEnabled("feature_a") && waitedGood < 200) {
        await sleep(10);
        waitedGood += 1;
      }
      assert(
        reader.isEnabled("feature_a") === true,
        "live watch picked up valid edit",
      );
      assert(
        reader.isEnabled("feature_b", "eve") === true,
        "live watch picked up user rule",
      );
      assert(reader.version() === 4, "live watch incremented version to 4");
      assert(reader.lastError() === null, "live watch cleared lastError");

      store.close();

      // Scoped disposal via using on typed Flags<K>.
      {
        using typed = loadTypedFlags<LiveFlag>(file);
        typed.watch(10);
        assert(typed.isEnabled("feature_a") === true, "typed live feature_a");
      }
    } catch (e) {
      assert(false, e.message);
    } finally {
      try {
        if (dir !== "") rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  },
  { timeout: 60_000 },
);
