// A loop in an async function may stop where it comes round, when nothing it lends is held over,
// so a task that computes for long doesn't keep the others on its worker from running.

// case: preempt_one_worker
// env: FISH_WORKERS=1
// expect: tick
// expect: spun
async function spin(): Promise<i64> {
  const start = Date.now();
  let n = 0;
  while (Date.now() - start < 300) n++;
  return n;
}
async function tick(): Promise<void> {}
async function main() {
  const began = Date.now();
  const spinning = spawn(spin());
  await sleep(20);
  const ticking = spawn(tick());
  await ticking;
  // Had the spinning task kept the worker, nothing else would run until it ended.
  console.log(Date.now() - began < 200 ? "tick" : "late");
  const n = await spinning;
  console.log(n > 0 ? "spun" : "never");
}
// case: preempt_loops
// mode: llvm
// ir: call i32 @fsh_rt_preempt()
async function count(limit: i64): Promise<i64> {
  let total = 0;
  for (let i = 0; i < limit; i++) total += i;
  let j = 0;
  do {
    j++;
  } while (j < limit);
  return total + j;
}
async function main() {
  console.log(await count(10));
}
// case: preempt_not_while_lent
// mode: llvm
// ir-not: call i32 @fsh_rt_preempt()
async function sum(xs: Ref<i64[]>): Promise<i64> {
  let total = 0;
  let i: usize = 0;
  while (i < xs.length) {
    total += xs[i];
    i++;
  }
  return total;
}
async function main() {
  const xs = [1, 2, 3];
  console.log(await sum(xs));
}
// case: preempt_not_sync
// mode: llvm
// ir-not: call i32 @fsh_rt_preempt()
function count(limit: i64): i64 {
  let total = 0;
  for (let i = 0; i < limit; i++) total += i;
  return total;
}
async function main() {
  console.log(count(10));
}
