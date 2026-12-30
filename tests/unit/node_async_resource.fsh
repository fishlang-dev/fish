// Unit tests for node:async_hooks AsyncResource, executionAsyncId, and triggerAsyncId.
import {
  AsyncLocalStorage,
  AsyncResource,
  executionAsyncId,
  triggerAsyncId,
  type AsyncResourceOptions,
} from "../../src/std/modules/async_hooks.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { same } from "./support.fsh";

function makeResource(
  type: string,
  opts?: i64 | AsyncResourceOptions,
): AsyncResource {
  try {
    return opts === undefined
      ? new AsyncResource(type)
      : new AsyncResource(type, opts);
  } catch (e) {
    panic(`unexpected error creating AsyncResource: ${e.message}`);
  }
}

test("node:async_hooks exports AsyncResource and async IDs, needs no capability, and keeps createHook out", () => {
  const src = STD_MODULES["async_hooks"] ?? "";
  assert(src !== "", "STD_MODULES entry for async_hooks");
  same(stdModule("node:async_hooks") ?? "", "async_hooks", "node:async_hooks");
  same(stdModule("std:async_hooks") ?? "", "async_hooks", "std:async_hooks");
  same(stdModule("async_hooks") ?? "", "async_hooks", "bare async_hooks");

  for (const name of [
    "AsyncLocalStorage",
    "AsyncResource",
    "executionAsyncId",
    "triggerAsyncId",
  ]) {
    assert(
      src.includes("export function " + name) ||
        src.includes("export class " + name),
      "async_hooks exports " + name,
    );
    const needs = moduleNeeds("async_hooks", name);
    assert(
      needs !== undefined && needs.length === 0,
      "async_hooks." + name + " needs no capability",
    );
  }

  for (const refused of ["createHook", "AsyncHook"]) {
    assert(
      !src.includes("export function " + refused) &&
        !src.includes("export const " + refused) &&
        !src.includes("export class " + refused),
      "async_hooks must not export " + refused,
    );
  }
});

function sameId(actual: i64, expected: i64, label: string): void {
  same(String(actual), String(expected), label);
}

test("executionAsyncId and triggerAsyncId return 1 and 0 at root and nest/restore across runInAsyncScope", () => {
  sameId(executionAsyncId(), 1, "root executionAsyncId");
  sameId(triggerAsyncId(), 0, "root triggerAsyncId");

  const outer = makeResource("OuterJob");
  const innerSibling = makeResource("SiblingJob");
  assert(outer.asyncId() > 1, "outer asyncId > 1");
  assert(
    innerSibling.asyncId() > outer.asyncId(),
    "asyncIds are monotonically increasing",
  );
  sameId(outer.triggerAsyncId(), 1, "outer default triggerAsyncId is root 1");

  let observedOuterExec: i64 = 0;
  let observedOuterTrig: i64 = 0;
  let observedInnerExec: i64 = 0;
  let observedInnerTrig: i64 = 0;
  let observedAfterInnerExec: i64 = 0;
  let observedAfterInnerTrig: i64 = 0;
  let childId: i64 = 0;

  const returned = outer.runInAsyncScope((): string => {
    observedOuterExec = executionAsyncId();
    observedOuterTrig = triggerAsyncId();

    const child = makeResource("ChildJob");
    childId = child.asyncId();
    sameId(
      child.triggerAsyncId(),
      outer.asyncId(),
      "child default triggerAsyncId captures outer executionAsyncId",
    );

    child.runInAsyncScope(() => {
      observedInnerExec = executionAsyncId();
      observedInnerTrig = triggerAsyncId();
    });

    observedAfterInnerExec = executionAsyncId();
    observedAfterInnerTrig = triggerAsyncId();
    child.emitDestroy();
    return "done";
  });

  same(returned, "done", "runInAsyncScope return value");
  sameId(observedOuterExec, outer.asyncId(), "outer executionAsyncId");
  sameId(observedOuterTrig, 1, "outer triggerAsyncId");
  sameId(observedInnerExec, childId, "child executionAsyncId");
  sameId(observedInnerTrig, outer.asyncId(), "child triggerAsyncId");
  sameId(observedAfterInnerExec, outer.asyncId(), "restored outer executionAsyncId");
  sameId(observedAfterInnerTrig, 1, "restored outer triggerAsyncId");
  sameId(executionAsyncId(), 1, "restored root executionAsyncId");
  sameId(triggerAsyncId(), 0, "restored root triggerAsyncId");

  outer.emitDestroy();
  innerSibling.emitDestroy();
});

test("runInAsyncScope restores executionAsyncId, triggerAsyncId, and AsyncLocalStorage when fn throws", () => {
  const als = new AsyncLocalStorage<string>();
  let captured: AsyncResource | undefined = undefined;
  als.run("captured-store", () => {
    captured = makeResource("ThrowJob");
  });
  const res = captured!;

  als.run("outer-store", () => {
    const outerRes = makeResource("OuterScope");
    outerRes.runInAsyncScope(() => {
      let caught = "";
      let insideStore = "";
      let insideExec: i64 = 0;
      try {
        res.runInAsyncScopeThrows((): void throws Error => {
          insideStore = als.getStore() ?? "none";
          insideExec = executionAsyncId();
          throw new Error("boom in scope");
        });
      } catch (e) {
        caught = e.message;
      }

      same(caught, "boom in scope", "error propagated");
      same(insideStore, "captured-store", "store active before throw");
      sameId(insideExec, res.asyncId(), "execId active before throw");
      same(
        als.getStore() ?? "none",
        "outer-store",
        "AsyncLocalStorage restored after throw",
      );
      sameId(
        executionAsyncId(),
        outerRes.asyncId(),
        "executionAsyncId restored after throw",
      );
      sameId(
        triggerAsyncId(),
        outerRes.triggerAsyncId(),
        "triggerAsyncId restored after throw",
      );
    });
    outerRes.emitDestroy();
  });

  same(als.getStore() ?? "none", "none", "root store clean");
  sameId(executionAsyncId(), 1, "root executionAsyncId clean");
  sameId(triggerAsyncId(), 0, "root triggerAsyncId clean");
  res.emitDestroy();
});

test("AsyncResource captures AsyncLocalStorage snapshot at construction and isolates it from caller context", () => {
  const reqId = new AsyncLocalStorage<string>();
  const tenant = new AsyncLocalStorage<string>();

  let captured: AsyncResource | undefined = undefined;
  reqId.run("req-42", () => {
    captured = makeResource("CapturedQuery");
  });
  const res = captured!;

  // Original als.run has exited; outside it, reqId is undefined.
  same(reqId.getStore() ?? "none", "none", "outside original run");

  // Running res outside any als.run restores req-42.
  const direct = res.runInAsyncScope(() => reqId.getStore() ?? "none");
  same(direct, "req-42", "direct runInAsyncScope sees captured store");
  same(reqId.getStore() ?? "none", "none", "restored to none after direct run");

  // Running res inside a different als.run + another ALS sees only the snapshot.
  reqId.run("req-other", () => {
    tenant.run("tenant-other", () => {
      let seenReq = "";
      let seenTenant = "";
      res.runInAsyncScope(() => {
        seenReq = reqId.getStore() ?? "none";
        seenTenant = tenant.getStore() ?? "none";
      });
      same(seenReq, "req-42", "snapshot overrides caller reqId");
      same(
        seenTenant,
        "none",
        "caller tenant not present in snapshot is hidden",
      );
      same(
        reqId.getStore() ?? "none",
        "req-other",
        "caller reqId restored after runInAsyncScope",
      );
      same(
        tenant.getStore() ?? "none",
        "tenant-other",
        "caller tenant restored after runInAsyncScope",
      );
    });
  });

  // Argument-forwarding helpers runInAsyncScope1/2/3.
  same(
    res.runInAsyncScope1((x: i64) => `${reqId.getStore() ?? "none"}:${String(x)}`, 7),
    "req-42:7",
    "runInAsyncScope1",
  );
  same(
    res.runInAsyncScope2(
      (a: i64, b: i64) => `${reqId.getStore() ?? "none"}:${String(a + b)}`,
      3,
      4,
    ),
    "req-42:7",
    "runInAsyncScope2",
  );
  same(
    res.runInAsyncScope3(
      (a: i64, b: i64, c: i64) =>
        `${reqId.getStore() ?? "none"}:${String(a + b + c)}`,
      1,
      2,
      4,
    ),
    "req-42:7",
    "runInAsyncScope3",
  );

  res.emitDestroy();
});

const taskTrace = new AsyncLocalStorage<string>();

test("AsyncResource restores snapshot across spawned tasks and propagates scope to child tasks", async () => {
  let captured: AsyncResource | undefined = undefined;
  taskTrace.run("trace-alpha", () => {
    captured = makeResource("CrossTask");
  });
  const res = captured!;
  const boundRead = res.bind((): string => {
    return `${taskTrace.getStore() ?? "none"}#${String(executionAsyncId())}`;
  });

  // Run the bound callback inside a separate spawned task that has a different ALS value.
  const worker = spawn(async (): Promise<string> => {
    await sleep(5);
    return taskTrace.run("trace-worker", () => {
      const inside = boundRead();
      const after = taskTrace.getStore() ?? "none";
      return `${inside}|${after}`;
    });
  });

  let workerOut = "";
  try {
    workerOut = await worker.join();
  } catch (e) {
    panic(`worker panicked: ${e.message}`);
  }
  same(
    workerOut,
    `trace-alpha#${String(res.asyncId())}|trace-worker`,
    "bound callback restores snapshot in spawned task and restores task store",
  );

  // A resource constructed inside a spawned task under an ALS run captures that task's
  // ALS store and restores it when invoked back on the caller task.
  const childTask = spawn(async (): Promise<() => string> => {
    await sleep(5);
    return taskTrace.run("trace-child-task", () => {
      const childRes = makeResource("ChildTaskResource");
      return childRes.bind(
        () =>
          `${taskTrace.getStore() ?? "none"}:${String(executionAsyncId() > 1)}:${String(triggerAsyncId())}`,
      );
    });
  });

  let childBound: (() => string) | undefined = undefined;
  try {
    childBound = await childTask.join();
  } catch (e) {
    panic(`child panicked: ${e.message}`);
  }
  same(
    taskTrace.run("caller-store", () => childBound!()),
    "trace-child-task:true:1",
    "bound callback created in spawned task restores its captured ALS snapshot",
  );
  same(taskTrace.getStore() ?? "none", "none", "root trace store clean");

  res.emitDestroy();
});

const bindAls = new AsyncLocalStorage<string>();

test("instance bind and static AsyncResource.bind preserve snapshot and async IDs", () => {
  let bound0: (() => string) | undefined = undefined;
  let bound1: ((n: i64) => string) | undefined = undefined;
  let bound2: ((a: string, b: i64) => string) | undefined = undefined;
  let staticBound: (() => string) | undefined = undefined;
  let staticBound1: ((n: i64) => string) | undefined = undefined;
  let resId: i64 = 0;

  bindAls.run("bound-ctx", () => {
    const res = makeResource("BindResource");
    resId = res.asyncId();
    bound0 = res.bind(() => `${bindAls.getStore() ?? "none"}:${String(executionAsyncId())}`);
    bound1 = res.bind1((n: i64) => `${bindAls.getStore() ?? "none"}:${String(n)}`);
    bound2 = res.bind2(
      (a: string, b: i64) => `${bindAls.getStore() ?? "none"}:${a}:${String(b)}`,
    );

    try {
      staticBound = AsyncResource.bind(
        () => `${bindAls.getStore() ?? "none"}:${String(executionAsyncId() > 1)}:${String(triggerAsyncId())}`,
        "StaticBind",
      );
      staticBound1 = AsyncResource.bind1(
        (n: i64) => `${bindAls.getStore() ?? "none"}:${String(n * 2)}`,
      );
    } catch (e) {
      panic(`unexpected error in AsyncResource.bind: ${e.message}`);
    }
  });

  bindAls.run("other-ctx", () => {
    same(bound0!(), `bound-ctx:${String(resId)}`, "instance bind()");
    same(bound1!(9), "bound-ctx:9", "instance bind1()");
    same(bound2!("k", 3), "bound-ctx:k:3", "instance bind2()");
    same(staticBound!(), "bound-ctx:true:1", "static AsyncResource.bind()");
    same(staticBound1!(6), "bound-ctx:12", "static AsyncResource.bind1()");
    same(bindAls.getStore() ?? "none", "other-ctx", "caller store intact after bound calls");
    sameId(executionAsyncId(), 1, "caller executionAsyncId intact");
  });

  // Empty type in static AsyncResource.bind throws TypeError.
  let staticThrew = false;
  try {
    const _bad = AsyncResource.bind(() => 1, "");
  } catch (e) {
    staticThrew = true;
    assert(e.message.includes("non-empty"), `expected non-empty error, got: ${e.message}`);
  }
  assert(staticThrew, "AsyncResource.bind rejects empty type");
});

test("explicit triggerAsyncId options, validation, and idempotent emitDestroy", () => {
  const byNumber = makeResource("NumericTrigger", 55);
  sameId(byNumber.triggerAsyncId(), 55, "numeric triggerAsyncId");

  const byOptions = makeResource("OptionsTrigger", {
    triggerAsyncId: 88,
    requireManualDestroy: true,
  });
  sameId(byOptions.triggerAsyncId(), 88, "options triggerAsyncId");

  const zeroTrigger = makeResource("ZeroTrigger", 0);
  sameId(zeroTrigger.triggerAsyncId(), 0, "zero triggerAsyncId");

  const defaultByMinusOne = makeResource("DefaultTrigger", -1);
  sameId(
    defaultByMinusOne.triggerAsyncId(),
    1,
    "-1 triggerAsyncId falls back to executionAsyncId()",
  );

  // Validation: empty type throws TypeError.
  let emptyThrew = false;
  try {
    const _r = new AsyncResource("");
  } catch (e) {
    emptyThrew = true;
    assert(e.message.includes("non-empty"), `unexpected empty type error: ${e.message}`);
  }
  assert(emptyThrew, "empty type must throw");

  // Validation: triggerAsyncId < -1 throws RangeError.
  let badTriggerThrew = false;
  try {
    const _r = new AsyncResource("BadTrigger", -2);
  } catch (e) {
    badTriggerThrew = true;
    assert(e.message.includes("Invalid triggerAsyncId"), `unexpected trigger error: ${e.message}`);
  }
  assert(badTriggerThrew, "triggerAsyncId < -1 must throw");

  // emitDestroy is chainable and idempotent, and safe inside runInAsyncScope.
  const id = byNumber.asyncId();
  sameId(byNumber.emitDestroy().asyncId(), id, "emitDestroy returns this");
  sameId(byNumber.emitDestroy().asyncId(), id, "emitDestroy is idempotent");

  const als = new AsyncLocalStorage<string>();
  let selfDestroyRes: AsyncResource | undefined = undefined;
  als.run("live-during-run", () => {
    selfDestroyRes = makeResource("SelfDestroy");
  });
  const sdr = selfDestroyRes!;
  const sawAfterSelfDestroy = sdr.runInAsyncScope((): string => {
    sdr.emitDestroy();
    return `${als.getStore() ?? "none"}:${String(executionAsyncId())}`;
  });
  same(
    sawAfterSelfDestroy,
    `live-during-run:${String(sdr.asyncId())}`,
    "emitDestroy inside runInAsyncScope keeps active scope intact until exit",
  );
  same(als.getStore() ?? "none", "none", "context clean after self-destroy run");
  sameId(executionAsyncId(), 1, "executionAsyncId clean after self-destroy run");

  byOptions.emitDestroy();
  zeroTrigger.emitDestroy();
  defaultByMinusOne.emitDestroy();
});

declare function fsh_rt_context_get(): i64;
declare function fsh_rt_context_live(id: i64): i32;

const lifecycleAls = new AsyncLocalStorage<string>();

test("runInAsyncScope after emitDestroy is safe and dropping AsyncResource/bind releases captured context", () => {
  let destroyedRes: AsyncResource | undefined = undefined;
  let capturedCtx: i64 = 0;
  lifecycleAls.run("before-destroy", () => {
    capturedCtx = unsafe { fsh_rt_context_get() };
    destroyedRes = makeResource("PostDestroy", 42);
  });
  const res = destroyedRes!;
  assert(
    unsafe { fsh_rt_context_live(capturedCtx) } !== 0,
    "captured context stays live while AsyncResource is alive",
  );

  res.emitDestroy();
  assert(
    unsafe { fsh_rt_context_live(capturedCtx) } === 0,
    "emitDestroy releases captured context",
  );

  // Calling runInAsyncScope after emitDestroy must not UAF, sees empty ALS store,
  // preserves asyncId/triggerAsyncId, and restores outer ALS + async IDs on exit.
  lifecycleAls.run("caller-outer", () => {
    let seenStore = "";
    let seenExec: i64 = 0;
    let seenTrig: i64 = 0;
    res.runInAsyncScope(() => {
      seenStore = lifecycleAls.getStore() ?? "none";
      seenExec = executionAsyncId();
      seenTrig = triggerAsyncId();
    });
    same(seenStore, "none", "post-destroy runInAsyncScope sees empty ALS store");
    sameId(seenExec, res.asyncId(), "post-destroy executionAsyncId preserved");
    sameId(seenTrig, 42, "post-destroy triggerAsyncId preserved");
    same(
      lifecycleAls.getStore() ?? "none",
      "caller-outer",
      "caller ALS store restored after post-destroy runInAsyncScope",
    );
    sameId(executionAsyncId(), 1, "root executionAsyncId restored");
  });

  // Dropping an AsyncResource without calling emitDestroy automatically releases its snapshot.
  let droppedResCtx: i64 = 0;
  {
    let temp: AsyncResource | undefined = undefined;
    lifecycleAls.run("auto-drop-res", () => {
      droppedResCtx = unsafe { fsh_rt_context_get() };
      temp = makeResource("AutoDropResource");
    });
    assert(
      unsafe { fsh_rt_context_live(droppedResCtx) } !== 0,
      "context live while temp AsyncResource is in scope",
    );
    same(
      temp!.runInAsyncScope(() => lifecycleAls.getStore() ?? "none"),
      "auto-drop-res",
      "temp resource reads snapshot before drop",
    );
  }
  assert(
    unsafe { fsh_rt_context_live(droppedResCtx) } === 0,
    "dropping AsyncResource releases captured context automatically",
  );

  // Dropping a static AsyncResource.bind closure automatically releases its snapshot.
  let droppedBindCtx: i64 = 0;
  {
    let fn: (() => string) | undefined = undefined;
    lifecycleAls.run("auto-drop-bind", () => {
      droppedBindCtx = unsafe { fsh_rt_context_get() };
      try {
        fn = AsyncResource.bind(
          () => lifecycleAls.getStore() ?? "none",
          "AutoDropBind",
        );
      } catch (e) {
        panic(`unexpected bind error: ${e.message}`);
      }
    });
    assert(
      unsafe { fsh_rt_context_live(droppedBindCtx) } !== 0,
      "context live while bound closure is in scope",
    );
    same(fn!(), "auto-drop-bind", "bound closure reads snapshot before drop");
  }
  assert(
    unsafe { fsh_rt_context_live(droppedBindCtx) } === 0,
    "dropping AsyncResource.bind closure releases captured context automatically",
  );
});
