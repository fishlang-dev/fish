// `fishc durable` and std:durable SQLite journal schema versioning:
// listing workflows, filtering by status, inspecting steps and failures,
// retrying failed/cancelled workflows, cancelling active workflows,
// legacy v0 journal upgrade, and error handling.
import { join } from "std:path";
import { Database } from "std:sqlite";
import { commandNamed, flagsOf, helpOf } from "../../src/commands.fsh";
import {
  cancelWorkflow,
  DURABLE_SCHEMA_VERSION,
  formatCancelJson,
  formatCancelText,
  formatListJson,
  formatListText,
  formatRetryJson,
  formatRetryText,
  formatShowJson,
  formatShowText,
  listWorkflows,
  retryWorkflow,
  showWorkflow,
} from "../../src/durable_cli.fsh";
import {
  JOURNAL_SCHEMA_VERSION,
  SqliteStore,
} from "../../src/std/modules/durable.fsh";
import { removed, same, scratch } from "./support.fsh";

test("commands.fsh registers fishc durable with its subcommands and flags", () => {
  const cmd = commandNamed("durable");
  assert(cmd !== undefined, "durable command should be registered");
  const help = helpOf("durable")!;
  assert(
    help.includes("fishc durable list <db>"),
    "help lists list subcommand",
  );
  assert(
    help.includes("fishc durable show <db> <id>"),
    "help lists show subcommand",
  );
  assert(
    help.includes("fishc durable retry <db> <id>"),
    "help lists retry subcommand",
  );
  assert(
    help.includes("fishc durable cancel <db> <id>"),
    "help lists cancel subcommand",
  );
  const flags = flagsOf("durable");
  assert(flags.includes("--status"), "flags include --status");
  assert(flags.includes("--json"), "flags include --json");
  assert(flags.includes("--force"), "flags include --force");
  assert(flags.includes("--reason"), "flags include --reason");
});

test("SqliteStore writes schema version 2 and upgrades legacy v0 and v1 journals cleanly", async () => {
  const dir = scratch("fish-durable-cli-ver-");
  try {
    // 1. Fresh v2 journal
    const freshPath = join(dir, "fresh.db");
    const store = await SqliteStore.open(freshPath.clone());
    same(
      `${store.schemaVersion()}`,
      `${JOURNAL_SCHEMA_VERSION}`,
      "SqliteStore reports current schema version",
    );
    same(
      `${DURABLE_SCHEMA_VERSION}`,
      `${JOURNAL_SCHEMA_VERSION}`,
      "CLI and std:durable agree on schema version",
    );
    same(`${JOURNAL_SCHEMA_VERSION}`, "2", "schema version is 2");
    await store.startRun("w-1", "checkout");
    await store.record("w-1", 0, `{"order":42}`);
    const dbCheck = await Database.open(freshPath.clone(), { readonly: true });
    const uv = await dbCheck.queryOne<{ user_version: i64 }>(
      "PRAGMA user_version",
    );
    same(`${uv!.user_version}`, "2", "PRAGMA user_version is set to 2");
    const meta = await dbCheck.queryOne<{ value: string }>(
      "SELECT value FROM durable_meta WHERE key = 'schema_version'",
    );
    same(meta!.value, "2", "durable_meta records schema_version = 2");
    await dbCheck.close();

    // 2. Legacy v0 journal (only durable_steps with run, step, value; user_version = 0)
    const legacyPath = join(dir, "legacy.db");
    const legacyDb = await Database.open(legacyPath.clone());
    await legacyDb.run(
      "CREATE TABLE durable_steps (run TEXT NOT NULL, step INTEGER NOT NULL, value TEXT NOT NULL, PRIMARY KEY (run, step))",
    );
    await legacyDb.run(
      "INSERT INTO durable_steps (run, step, value) VALUES (?, ?, ?)",
      ["legacy-1", 0, `{"arg":"a"}`],
    );
    await legacyDb.run(
      "INSERT INTO durable_steps (run, step, value) VALUES (?, ?, ?)",
      ["legacy-1", 1, `"ok"`],
    );
    await legacyDb.close();

    // Read-only inspection works on v0 without mutating it
    const listedV0 = await listWorkflows(legacyPath.clone());
    same(`${listedV0.schemaVersion}`, "0", "v0 list reports schemaVersion 0");
    same(`${listedV0.workflows.length}`, "1", "v0 list finds legacy-1");
    same(listedV0.workflows[0]!.id, "legacy-1", "v0 workflow id");
    same(listedV0.workflows[0]!.status, "running", "v0 workflow status");
    same(`${listedV0.workflows[0]!.stepCount}`, "2", "v0 step count");

    const shownV0 = await showWorkflow(legacyPath.clone(), "legacy-1");
    same(`${shownV0.steps.length}`, "2", "v0 show returns both steps");
    same(shownV0.steps[0]!.value, `{"arg":"a"}`, "v0 step 0 value");
    same(shownV0.steps[1]!.value, `"ok"`, "v0 step 1 value");
    same(`${shownV0.timers.length}`, "0", "v0 show returns empty timers");
    same(
      `${shownV0.eventWaits.length}`,
      "0",
      "v0 show returns empty eventWaits",
    );
    same(`${shownV0.events.length}`, "0", "v0 show returns empty events");

    // Opening with SqliteStore upgrades v0 -> v2 in place, preserving steps
    const upgraded = await SqliteStore.open(legacyPath.clone());
    const preserved = await upgraded.steps("legacy-1");
    same(`${preserved.length}`, "2", "upgrade preserves recorded steps");
    same(preserved[0]!, `{"arg":"a"}`, "preserved step 0");
    same(preserved[1]!, `"ok"`, "preserved step 1");
    const unfinished = await upgraded.unfinished();
    same(
      JSON.stringify(unfinished),
      `["legacy-1"]`,
      "upgrade backfills durable_runs",
    );

    const listedV2 = await listWorkflows(legacyPath.clone());
    same(
      `${listedV2.schemaVersion}`,
      "2",
      "upgraded journal reports schemaVersion 2",
    );
    same(
      `${listedV2.workflows.length}`,
      "1",
      "upgraded journal still has legacy-1",
    );

    // 3. Legacy v1 journal upgrades cleanly to v2 in place
    const v1Path = join(dir, "v1.db");
    const v1Db = await Database.open(v1Path.clone());
    await v1Db.run(
      "CREATE TABLE durable_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
    );
    await v1Db.run(
      "CREATE TABLE durable_runs (id TEXT PRIMARY KEY, name TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'running', created_at INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0, finished_at INTEGER, last_error TEXT, cancel_reason TEXT)",
    );
    await v1Db.run(
      "CREATE TABLE durable_steps (run TEXT NOT NULL, step INTEGER NOT NULL, value TEXT NOT NULL, name TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'completed', error TEXT, attempts INTEGER NOT NULL DEFAULT 1, started_at INTEGER NOT NULL DEFAULT 0, finished_at INTEGER, PRIMARY KEY (run, step))",
    );
    await v1Db.run(
      "INSERT INTO durable_meta (key, value) VALUES ('schema_version', '1')",
    );
    await v1Db.run(
      "INSERT INTO durable_runs (id, name, status, created_at, updated_at) VALUES ('v1-run', 'old-job', 'running', 1000, 1000)",
    );
    await v1Db.run(
      "INSERT INTO durable_steps (run, step, value) VALUES ('v1-run', 0, '{\"x\":1}')",
    );
    await v1Db.exec("PRAGMA user_version = 1");
    await v1Db.close();

    const shownV1 = await showWorkflow(v1Path.clone(), "v1-run");
    same(
      `${shownV1.schemaVersion}`,
      "1",
      "readonly v1 inspection keeps schemaVersion 1",
    );
    same(`${shownV1.steps.length}`, "1", "v1 step count");
    same(`${shownV1.timers.length}`, "0", "v1 has empty timers");

    const upgradedV1 = await SqliteStore.open(v1Path.clone());
    const v1Steps = await upgradedV1.steps("v1-run");
    same(`${v1Steps.length}`, "1", "v1->v2 preserves recorded steps");
    const listedV1After = await listWorkflows(v1Path.clone());
    same(`${listedV1After.schemaVersion}`, "2", "v1->v2 upgraded to version 2");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("list, status filter, show, retry, and cancel work end-to-end with text and JSON output", async () => {
  const dir = scratch("fish-durable-cli-ops-");
  try {
    const dbPath = join(dir, "workflows.db");
    const store = await SqliteStore.open(dbPath.clone());

    // Running workflow with 2 completed steps
    await store.startRun("wf-running", "invoice-sync");
    await store.record("wf-running", 0, `{"customer":"c1"}`);
    await store.record("wf-running", 1, `{"fetched":true}`);

    // Failed workflow with 1 completed step and 1 failed step
    await store.startRun("wf-failed", "charge-card");
    await store.record("wf-failed", 0, `{"amount":500}`);
    await store.recordFailure("wf-failed", 1, "gateway timeout", "charge");
    await store.recordFailure("wf-failed", 1, "gateway timeout", "charge");

    // Completed workflow
    await store.startRun("wf-done", "send-welcome");
    await store.record("wf-done", 0, `{"to":"ann@example.com"}`);
    await store.finish("wf-done");

    // List all
    const all = await listWorkflows(dbPath.clone());
    same(`${all.schemaVersion}`, "2", "schema version");
    same(`${all.workflows.length}`, "3", "lists all 3 workflows");
    same(all.workflows[0]!.id, "wf-done", "sorted id 0");
    same(all.workflows[0]!.status, "completed", "wf-done status");
    same(all.workflows[1]!.id, "wf-failed", "sorted id 1");
    same(all.workflows[1]!.status, "failed", "wf-failed status");
    same(`${all.workflows[1]!.stepCount}`, "2", "wf-failed step count");
    same(
      `${all.workflows[1]!.failedSteps}`,
      "1",
      "wf-failed failed step count",
    );
    same(
      all.workflows[1]!.lastError!,
      "gateway timeout",
      "wf-failed lastError",
    );
    same(all.workflows[2]!.id, "wf-running", "sorted id 2");
    same(all.workflows[2]!.status, "running", "wf-running status");

    const listText = formatListText(all);
    assert(listText.includes("wf-failed"), "list text has wf-failed");
    assert(listText.includes("charge-card"), "list text has workflow name");
    assert(
      listText.includes("error: gateway timeout"),
      "list text has failure",
    );

    const listJson = JSON.parse<{
      schemaVersion: i64;
      workflows: { id: string; status: string }[];
    }>(formatListJson(all));
    same(`${listJson.schemaVersion}`, "2", "list JSON schemaVersion");
    same(`${listJson.workflows.length}`, "3", "list JSON count");

    // Filter by status
    const onlyFailed = await listWorkflows(dbPath.clone(), "failed");
    same(
      `${onlyFailed.workflows.length}`,
      "1",
      "status filter returns only failed",
    );
    same(onlyFailed.workflows[0]!.id, "wf-failed", "filtered id");

    const onlyCancelled = await listWorkflows(dbPath.clone(), "cancelled");
    same(
      `${onlyCancelled.workflows.length}`,
      "0",
      "no cancelled workflows yet",
    );
    same(
      formatListText(onlyCancelled, "cancelled"),
      `no workflows with status 'cancelled' in ${dbPath}`,
      "empty filtered list message",
    );

    // Show failed workflow
    const shown = await showWorkflow(dbPath.clone(), "wf-failed");
    same(shown.workflow.name, "charge-card", "show workflow name");
    same(`${shown.steps.length}`, "2", "show has 2 steps");
    same(shown.steps[0]!.status, "completed", "step 0 completed");
    same(shown.steps[0]!.value, `{"amount":500}`, "step 0 result");
    same(shown.steps[1]!.name, "charge", "step 1 name");
    same(shown.steps[1]!.status, "failed", "step 1 failed");
    same(shown.steps[1]!.error!, "gateway timeout", "step 1 error");
    same(`${shown.steps[1]!.attempts}`, "2", "step 1 attempts incremented");

    const showText = formatShowText(shown);
    assert(showText.includes("workflow: wf-failed"), "show text header");
    assert(
      showText.includes("last error: gateway timeout"),
      "show text last error",
    );
    assert(showText.includes("#1 [failed] charge"), "show text failed step");
    assert(showText.includes("attempts: 2"), "show text attempts");
    assert(showText.includes("error: gateway timeout"), "show text step error");

    const showJson = JSON.parse<{
      workflow: { id: string; lastError: string | null };
      steps: { step: i64; status: string; attempts: i64 }[];
    }>(formatShowJson(shown));
    same(showJson.workflow.id, "wf-failed", "show JSON id");
    same(
      showJson.workflow.lastError!,
      "gateway timeout",
      "show JSON lastError",
    );
    same(`${showJson.steps[1]!.attempts}`, "2", "show JSON step attempts");

    // Retry failed workflow: clears failed step, keeps completed step, sets pending
    const retried = await retryWorkflow(dbPath.clone(), "wf-failed");
    same(retried.previousStatus, "failed", "retry previousStatus");
    same(retried.status, "pending", "retry new status");
    same(`${retried.clearedFailedSteps}`, "1", "retry cleared 1 failed step");
    assert(
      formatRetryText(retried).includes(
        "cleared 1 failed step(s), now pending",
      ),
      "retry text output",
    );
    const retryJson = JSON.parse<{ status: string; clearedFailedSteps: i64 }>(
      formatRetryJson(retried),
    );
    same(retryJson.status, "pending", "retry JSON status");
    same(`${retryJson.clearedFailedSteps}`, "1", "retry JSON cleared count");

    // Runner sees completed step 0 ready for replay and wf-failed back in unfinished()
    const replaySteps = await store.steps("wf-failed");
    same(`${replaySteps.length}`, "1", "completed step 0 kept after retry");
    same(replaySteps[0]!, `{"amount":500}`, "completed step 0 value");
    const unfinishedAfterRetry = await store.unfinished();
    assert(
      unfinishedAfterRetry.includes("wf-failed"),
      "retried workflow is resumable via unfinished()",
    );

    // Retry completed workflow: refused without --force, allowed with --force
    let refusedCompleted = false;
    try {
      await retryWorkflow(dbPath.clone(), "wf-done", false);
    } catch (e) {
      refusedCompleted = e.message.includes("already completed");
    }
    assert(
      refusedCompleted,
      "retry refuses completed workflow without --force",
    );

    const forced = await retryWorkflow(dbPath.clone(), "wf-done", true);
    same(forced.previousStatus, "completed", "forced retry previousStatus");
    same(forced.status, "pending", "forced retry status");

    // Cancel running workflow with reason
    const cancelled = await cancelWorkflow(
      dbPath.clone(),
      "wf-running",
      "superseded by manual run",
    );
    same(cancelled.previousStatus, "running", "cancel previousStatus");
    same(cancelled.status, "cancelled", "cancel status");
    same(cancelled.reason!, "superseded by manual run", "cancel reason");
    assert(
      formatCancelText(cancelled).includes(
        "cancelled workflow 'wf-running' (was running): superseded by manual run",
      ),
      "cancel text output",
    );
    const cancelJson = JSON.parse<{ status: string; reason: string | null }>(
      formatCancelJson(cancelled),
    );
    same(cancelJson.status, "cancelled", "cancel JSON status");
    same(cancelJson.reason!, "superseded by manual run", "cancel JSON reason");

    const unfinishedAfterCancel = await store.unfinished();
    assert(
      !unfinishedAfterCancel.includes("wf-running"),
      "cancelled workflow is excluded from unfinished()",
    );

    // Cancelling already-cancelled workflow is refused
    let refusedDoubleCancel = false;
    try {
      await cancelWorkflow(dbPath.clone(), "wf-running");
    } catch (e) {
      refusedDoubleCancel = e.message.includes("already cancelled");
    }
    assert(refusedDoubleCancel, "double cancel is refused");

    // Retrying a cancelled workflow resets it to pending
    const retriedCancelled = await retryWorkflow(dbPath.clone(), "wf-running");
    same(
      retriedCancelled.previousStatus,
      "cancelled",
      "retry cancelled previousStatus",
    );
    same(retriedCancelled.status, "pending", "retry cancelled status");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("error handling: missing DB, non-durable DB, unknown ID, invalid status, and future journal versions", async () => {
  const dir = scratch("fish-durable-cli-err-");
  try {
    // 1. Missing DB
    const missing = join(dir, "nope.db");
    let missingErr = "";
    try {
      await listWorkflows(missing);
    } catch (e) {
      missingErr = e.message;
    }
    assert(
      missingErr.includes("does not exist"),
      `expected missing DB error, got: ${missingErr}`,
    );

    // 2. Non-durable DB
    const otherPath = join(dir, "other.db");
    const otherDb = await Database.open(otherPath.clone());
    await otherDb.run("CREATE TABLE unrelated (id INTEGER PRIMARY KEY)");
    await otherDb.close();
    let nonDurableErr = "";
    try {
      await listWorkflows(otherPath.clone());
    } catch (e) {
      nonDurableErr = e.message;
    }
    assert(
      nonDurableErr.includes("does not contain a std:durable journal"),
      `expected non-durable error, got: ${nonDurableErr}`,
    );

    // 3. Unknown ID & invalid status filter
    const validPath = join(dir, "valid.db");
    const store = await SqliteStore.open(validPath.clone());
    await store.startRun("only-one", "job");

    let badStatusErr = "";
    try {
      await listWorkflows(validPath.clone(), "bogus");
    } catch (e) {
      badStatusErr = e.message;
    }
    assert(
      badStatusErr.includes("unknown status 'bogus'"),
      `expected status error, got: ${badStatusErr}`,
    );

    let unknownShowErr = "";
    try {
      await showWorkflow(validPath.clone(), "missing-id");
    } catch (e) {
      unknownShowErr = e.message;
    }
    assert(
      unknownShowErr.includes("not found"),
      `expected unknown ID error on show, got: ${unknownShowErr}`,
    );

    let unknownRetryErr = "";
    try {
      await retryWorkflow(validPath.clone(), "missing-id");
    } catch (e) {
      unknownRetryErr = e.message;
    }
    assert(
      unknownRetryErr.includes("not found"),
      `expected unknown ID error on retry, got: ${unknownRetryErr}`,
    );

    let unknownCancelErr = "";
    try {
      await cancelWorkflow(validPath.clone(), "missing-id");
    } catch (e) {
      unknownCancelErr = e.message;
    }
    assert(
      unknownCancelErr.includes("not found"),
      `expected unknown ID error on cancel, got: ${unknownCancelErr}`,
    );

    // 4. Future journal version via PRAGMA user_version
    const futurePragmaPath = join(dir, "future-pragma.db");
    const fDb1 = await Database.open(futurePragmaPath.clone());
    await fDb1.exec("PRAGMA user_version = 99");
    await fDb1.close();

    let futureCliErr = "";
    try {
      await listWorkflows(futurePragmaPath.clone());
    } catch (e) {
      futureCliErr = e.message;
    }
    assert(
      futureCliErr.includes("unsupported durable journal schema version 99"),
      `expected future version CLI error, got: ${futureCliErr}`,
    );

    let futureStoreErr = "";
    try {
      await SqliteStore.open(futurePragmaPath.clone());
    } catch (e) {
      futureStoreErr = e.message;
    }
    assert(
      futureStoreErr.includes("unsupported durable journal schema version 99"),
      `expected future version SqliteStore error, got: ${futureStoreErr}`,
    );

    // 5. Future journal version via durable_meta
    const futureMetaPath = join(dir, "future-meta.db");
    const fDb2 = await Database.open(futureMetaPath.clone());
    await fDb2.run(
      "CREATE TABLE durable_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
    );
    await fDb2.run(
      "INSERT INTO durable_meta (key, value) VALUES ('schema_version', '42')",
    );
    await fDb2.close();

    let futureMetaErr = "";
    try {
      await showWorkflow(futureMetaPath.clone(), "any");
    } catch (e) {
      futureMetaErr = e.message;
    }
    assert(
      futureMetaErr.includes("unsupported durable journal schema version 42"),
      `expected future meta version error, got: ${futureMetaErr}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("showWorkflow inspects durable timers, event waits, and events in text and JSON", async () => {
  const dir = scratch("fish-durable-cli-te-");
  try {
    const dbPath = join(dir, "timers-events.db");
    const store = await SqliteStore.open(dbPath.clone());
    await store.startRun("wf-te", "approval-flow");
    await store.record("wf-te", 0, `{"orderId":7}`);

    const wakeAt = Date.now() + 60_000;
    await store.scheduleTimer("wf-te", 1, wakeAt);
    await store.completeTimer("wf-te", 1);
    await store.record("wf-te", 1, "null");

    const deadline = Date.now() + 120_000;
    await store.registerWait("wf-te", 2, "approved", deadline);
    await store.sendEvent("wf-te", "approved", `{"by":"alice"}`);
    const delivered = await store.pollEvent("wf-te", 2, "approved");
    same(delivered!, `{"by":"alice"}`, "pollEvent delivered payload");
    await store.record(
      "wf-te",
      2,
      `{"status":"received","value":{"by":"alice"}}`,
    );

    await store.registerWait("wf-te", 3, "shipped", Date.now() + 5000);
    await store.timeoutWait("wf-te", 3);

    const shown = await showWorkflow(dbPath.clone(), "wf-te");
    same(`${shown.schemaVersion}`, "2", "schemaVersion is 2");
    same(`${shown.timers.length}`, "1", "1 timer recorded");
    same(`${shown.timers[0]!.step}`, "1", "timer step");
    same(shown.timers[0]!.status, "fired", "timer status fired");
    same(`${shown.timers[0]!.wakeAt}`, `${wakeAt}`, "timer wakeAt matches");

    same(`${shown.eventWaits.length}`, "2", "2 event waits recorded");
    same(shown.eventWaits[0]!.name, "approved", "wait 0 name");
    same(shown.eventWaits[0]!.status, "received", "wait 0 status");
    same(shown.eventWaits[1]!.name, "shipped", "wait 1 name");
    same(shown.eventWaits[1]!.status, "timed_out", "wait 1 status");

    same(`${shown.events.length}`, "1", "1 event recorded");
    same(shown.events[0]!.name, "approved", "event name");
    same(shown.events[0]!.status, "delivered", "event status");
    same(shown.events[0]!.payload, `{"by":"alice"}`, "event payload");
    same(`${shown.events[0]!.step!}`, "2", "event bound to step 2");

    const textOut = formatShowText(shown);
    assert(textOut.includes("schema: v2"), "show text includes schema v2");
    assert(
      textOut.includes("timers (1):"),
      "show text includes timers section",
    );
    assert(
      textOut.includes("#1 [fired] wakeAt:"),
      "show text includes fired timer",
    );
    assert(
      textOut.includes("event waits (2):"),
      "show text includes event waits section",
    );
    assert(
      textOut.includes("#2 [received] approved"),
      "show text includes received wait",
    );
    assert(
      textOut.includes("#3 [timed_out] shipped"),
      "show text includes timed_out wait",
    );
    assert(
      textOut.includes("events (1):"),
      "show text includes events section",
    );
    assert(
      textOut.includes(`[delivered] approved (step: #2`),
      "show text includes delivered event",
    );
    assert(
      textOut.includes(`payload: {"by":"alice"}`),
      "show text includes event payload",
    );

    const jsonOut = JSON.parse<{
      schemaVersion: i64;
      timers: { step: i64; status: string }[];
      eventWaits: { step: i64; name: string; status: string }[];
      events: { name: string; status: string; payload: string }[];
    }>(formatShowJson(shown));
    same(`${jsonOut.schemaVersion}`, "2", "JSON schemaVersion");
    same(jsonOut.timers[0]!.status, "fired", "JSON timer status");
    same(jsonOut.eventWaits[0]!.status, "received", "JSON wait 0 status");
    same(jsonOut.eventWaits[1]!.status, "timed_out", "JSON wait 1 status");
    same(jsonOut.events[0]!.payload, `{"by":"alice"}`, "JSON event payload");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});
