// FISH_STATS=1: a program's run time, allocations, peak heap, tasks and worker threads on stderr
// at exit. The run time and the heap's bytes vary, so only the counts are checked.
// case: runtime_stats_sync
// env: FISH_STATS=1
// expect: 3
// stderr: fish: tasks spawned 0
// stderr: fish: worker threads 0
// A synchronous main starts no runtime: no tasks and no workers.
function main(): void {
  const xs: i64[] = [1, 2, 3];
  console.log(xs.length);
}
// case: runtime_stats_tasks
// env: FISH_STATS=1
// env: FISH_WORKERS=2
// expect: 6
// stderr: fish: tasks spawned 3
// stderr: fish: worker threads 2
// An async main is not counted among the tasks it spawns.
async function one(n: i64): Promise<i64> { return n; }
async function main() {
  const a = spawn(one(1));
  const b = spawn(one(2));
  const c = spawn(one(3));
  console.log((await a) + (await b) + (await c));
}
// case: runtime_stats_panic
// env: FISH_STATS=1
// panic: attempt to divide by zero
// stderr: fish: tasks spawned 0
// stderr: fish: worker threads 0
// A panic's exit still prints the figures.
function zero(): i64 { return 0; }
function main(): void {
  console.log(1 / zero());
}
