// expect: emitter-top: 5,5,0
// expect: emitter-identical: 2,1,1,0
// expect: emitter-closure: f:1,0,0
// expect: emitter-loop: 2,1,1,0,loop1:7
// expect: emitter-dup-once-async: 0,2,1,0,0
// expect: target-top: 3,3
// expect: target-closure-loop: c:9,tloop1:4
// expect: target-dedup-mid: 1,0,first
// expect: nested-and-union: 2,1,0,12
import { EventEmitter } from "std:events";

type TickEvents = {
  tick: i64;
};

const topCount = shared({ n: new Atomic<i64>(0) });
const targetCount = shared({ n: new Atomic<i64>(0) });

function onTop(x: i64): void {
  topCount.n.add(x);
}

function sameA(_x: i64): void {}

function sameB(_x: i64): void {}

async function onAsync(x: i64): Promise<void> {
  topCount.n.add(x);
}

function onTargetPing(e: CustomEvent<i64>): void {
  targetCount.n.add(e.detail);
}

function targetSameA(_e: CustomEvent<i64>): void {}

function targetSameB(_e: CustomEvent<i64>): void {}

function main(): void {
  const emitter = new EventEmitter<TickEvents>();

  // 1. Top-level function on/off
  emitter.on("tick", onTop);
  emitter.emit("tick", 5);
  const afterFirst = topCount.n.load();
  emitter.off("tick", onTop);
  emitter.emit("tick", 10);
  const afterOff = topCount.n.load();
  const countAfterTop = emitter.listenerCount("tick");
  console.log(
    `emitter-top: ${String(afterFirst)},${String(afterOff)},${String(countAfterTop)}`,
  );

  // 2. Identical top-level functions have distinct identities
  emitter.on("tick", sameA);
  emitter.on("tick", sameB);
  const bothCount = emitter.listenerCount("tick");
  emitter.off("tick", sameA);
  const afterA = emitter.listenerCount("tick");
  emitter.off("tick", sameA);
  const afterA2 = emitter.listenerCount("tick");
  emitter.off("tick", sameB);
  const afterB = emitter.listenerCount("tick");
  console.log(
    `emitter-identical: ${String(bothCount)},${String(afterA)},${String(afterA2)},${String(afterB)}`,
  );

  // 3. Closures keep identity across clone and copy
  const log = shared({ xs: new Lock<string[]>([]) });
  const logF = log.clone();
  const f = (x: i64) => {
    logF.xs.update((a) => {
      a.push("f:" + String(x));
    });
  };
  emitter.on("tick", f.clone());
  emitter.emit("tick", 1);
  emitter.off("tick", f);
  emitter.emit("tick", 2);
  const closureLog = log.xs.read((a) => a.join("|"));
  const g = (_x: i64) => {};
  emitter.on("tick", g);
  emitter.off("tick", g);
  const countAfterG = emitter.listenerCount("tick");
  const boxed: (x: i64) => void = (_x: i64) => {};
  emitter.on("tick", boxed.clone());
  emitter.off("tick", boxed);
  const countAfterBoxed = emitter.listenerCount("tick");
  console.log(
    `emitter-closure: ${closureLog},${String(countAfterG)},${String(countAfterBoxed)}`,
  );

  // 4. Closures created in a loop body have distinct identities
  let loopHandlers: ((x: i64) => void)[] = [];
  for (let i: i64 = 0; i < 2; i++) {
    const h = (_x: i64) => {};
    emitter.on("tick", h.clone());
    loopHandlers.push(h);
  }
  const lBoth = emitter.listenerCount("tick");
  emitter.off("tick", loopHandlers[0]!.clone());
  const lAfter0 = emitter.listenerCount("tick");
  emitter.off("tick", loopHandlers[0]!.clone());
  const lAfter0Again = emitter.listenerCount("tick");
  emitter.off("tick", loopHandlers[1]!.clone());
  const lAfter1 = emitter.listenerCount("tick");

  const loopLog = shared({ xs: new Lock<string[]>([]) });
  let capHandlers: ((x: i64) => void)[] = [];
  for (let i: i64 = 0; i < 2; i++) {
    const idx = i;
    const cLog = loopLog.clone();
    const h = (x: i64) => {
      cLog.xs.update((a) => {
        a.push("loop" + String(idx) + ":" + String(x));
      });
    };
    emitter.on("tick", h.clone());
    capHandlers.push(h);
  }
  emitter.off("tick", capHandlers[0]!.clone());
  emitter.emit("tick", 7);
  emitter.off("tick", capHandlers[1]!.clone());
  const capOut = loopLog.xs.read((a) => a.join("|"));
  console.log(
    `emitter-loop: ${String(lBoth)},${String(lAfter0)},${String(lAfter0Again)},${String(lAfter1)},${capOut}`,
  );

  // 5. once, duplicate registrations, and async listeners removed by off
  emitter.once("tick", onTop);
  emitter.off("tick", onTop);
  const afterOnceOff = emitter.listenerCount("tick");
  emitter.on("tick", onTop);
  emitter.on("tick", onTop);
  const dupBoth = emitter.listenerCount("tick");
  emitter.off("tick", onTop);
  const dupOne = emitter.listenerCount("tick");
  emitter.removeListener("tick", onTop);
  const dupZero = emitter.listenerCount("tick");
  emitter.on("tick", onAsync);
  emitter.off("tick", onAsync);
  const afterAsyncOff = emitter.listenerCount("tick");
  console.log(
    `emitter-dup-once-async: ${String(afterOnceOff)},${String(dupBoth)},${String(dupOne)},${String(dupZero)},${String(afterAsyncOff)}`,
  );

  // 6. EventTarget top-level addEventListener / removeEventListener
  const target = new EventTarget<TickEvents>();
  target.addEventListener("tick", onTargetPing);
  target.addEventListener("tick", targetSameA);
  target.addEventListener("tick", targetSameB);
  target.dispatchEvent(new CustomEvent<i64>("tick", { detail: 3 }));
  const tFirst = targetCount.n.load();
  target.removeEventListener("tick", onTargetPing);
  target.removeEventListener("tick", targetSameA);
  target.removeEventListener("tick", targetSameB);
  target.dispatchEvent(new CustomEvent<i64>("tick", { detail: 10 }));
  const tAfter = targetCount.n.load();
  console.log(`target-top: ${String(tFirst)},${String(tAfter)}`);

  // 7. EventTarget closures and loop closures
  const tLog = shared({ xs: new Lock<string[]>([]) });
  const tLogC = tLog.clone();
  const tf = (e: CustomEvent<i64>) => {
    tLogC.xs.update((a) => {
      a.push("c:" + String(e.detail));
    });
  };
  target.addEventListener("tick", tf.clone());
  target.dispatchEvent(new CustomEvent<i64>("tick", { detail: 9 }));
  target.removeEventListener("tick", tf);
  target.dispatchEvent(new CustomEvent<i64>("tick", { detail: 11 }));
  const tClosureOut = tLog.xs.read((a) => a.join("|"));

  const tLoopLog = shared({ xs: new Lock<string[]>([]) });
  let tLoopHandlers: ((e: CustomEvent<i64>) => void)[] = [];
  for (let i: i64 = 0; i < 2; i++) {
    const idx = i;
    const cLog = tLoopLog.clone();
    const h = (e: CustomEvent<i64>) => {
      cLog.xs.update((a) => {
        a.push("tloop" + String(idx) + ":" + String(e.detail));
      });
    };
    target.addEventListener("tick", h.clone());
    tLoopHandlers.push(h);
  }
  target.removeEventListener("tick", tLoopHandlers[0]!.clone());
  target.dispatchEvent(new CustomEvent<i64>("tick", { detail: 4 }));
  target.removeEventListener("tick", tLoopHandlers[1]!.clone());
  const tLoopOut = tLoopLog.xs.read((a) => a.join("|"));
  console.log(`target-closure-loop: ${tClosureOut},${tLoopOut}`);

  // 8. EventTarget deduplication and removing a listener while dispatching
  const dedupHits = shared({ n: new Atomic<i64>(0) });
  const dedupHitsRef = dedupHits.clone();
  const dedupFn = (_e: CustomEvent<i64>) => {
    dedupHitsRef.n.add(1);
  };
  target.addEventListener("tick", dedupFn.clone());
  target.addEventListener("tick", dedupFn.clone());
  target.dispatchEvent(new CustomEvent<i64>("tick", { detail: 1 }));
  const hitsOnce = dedupHits.n.load();
  target.removeEventListener("tick", dedupFn);
  target.dispatchEvent(new CustomEvent<i64>("tick", { detail: 1 }));
  const hitsAfterRemove = dedupHits.n.load() - hitsOnce;

  const midLog = shared({ xs: new Lock<string[]>([]) });
  const midTarget = shared({ target: new EventTarget<TickEvents>() });
  const midLog2 = midLog.clone();
  const second = (_e: CustomEvent<i64>) => {
    midLog2.xs.update((a) => {
      a.push("second");
    });
  };
  const midLog1 = midLog.clone();
  const midTargetRef = midTarget.clone();
  const secondForRemove = second.clone();
  midTarget.target.addEventListener("tick", (_e: CustomEvent<i64>) => {
    midLog1.xs.update((a) => {
      a.push("first");
    });
    midTargetRef.target.removeEventListener("tick", secondForRemove.clone());
  });
  midTarget.target.addEventListener("tick", second);
  midTarget.target.dispatchEvent(new CustomEvent<i64>("tick", { detail: 1 }));
  const midOut = midLog.xs.read((a) => a.join("|"));
  console.log(
    `target-dedup-mid: ${String(hitsOnce)},${String(hitsAfterRemove)},${midOut}`,
  );

  // 9. Distinct nested function declarations and a union holding a closure
  function nestedA(_x: i64): void {}
  function nestedB(_x: i64): void {}
  emitter.on("tick", nestedA);
  emitter.on("tick", nestedB);
  const nestedBoth = emitter.listenerCount("tick");
  emitter.off("tick", nestedA);
  const nestedAfterA = emitter.listenerCount("tick");
  emitter.off("tick", nestedB);
  const nestedAfterB = emitter.listenerCount("tick");

  const maybeFn: ((x: i64) => i64) | undefined = (x: i64) => x + 5;
  const unionVal = maybeFn !== undefined ? maybeFn(7) : 0;
  console.log(
    `nested-and-union: ${String(nestedBoth)},${String(nestedAfterA)},${String(nestedAfterB)},${String(unionVal)}`,
  );
}
