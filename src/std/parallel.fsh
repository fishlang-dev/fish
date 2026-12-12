declare function fsh_rt_worker_count(): i64;

// The function a parallel map runs, held once and shared by every chunk's task.
class __ParallelJob<T, U> {
  run: (x: T) => U;
  constructor(run: (x: T) => U) {
    this.run = run;
  }
}

function __parallelChunk<T, U>(
  chunk: T[],
  job: shared<__ParallelJob<T, U>>,
): U[] {
  let out: U[] = [];
  chunk.reverse();
  while (true) {
    const x = chunk.pop();
    if (x === null) break;
    out.push(job.run(x));
  }
  return out;
}

// Items to be worked on across the runtime's worker threads, as Rayon's par_iter.
class Parallel<T> {
  private items: T[];
  constructor(items: T[]) {
    this.items = items;
  }

  // Each item's result, in the items' order, computed by tasks spread over the worker pool. The
  // items are split into a few chunks per worker, so a worker that finishes early takes another.
  // The function runs on other threads, so an arrow given here owns what it captures.
  async map<U>(this: Own<this>, fn: (x: T) => U): Promise<U[]> {
    let rest = this.items;
    const chunks = (unsafe { fsh_rt_worker_count() } as usize) * 4;
    const per = (rest.length + chunks - 1) / chunks;
    const job = shared(new __ParallelJob<T, U>(fn));
    let handles: JoinHandle<U[]>[] = [];
    while (rest.length > 0) {
      const chunk = rest.splice(0, per as i64);
      const mine = job.clone();
      handles.push(
        spawn(async (): Promise<U[]> => __parallelChunk(chunk, mine)),
      );
    }
    let all: U[] = [];
    handles.reverse();
    while (true) {
      const h = handles.pop();
      if (h === null) break;
      let part = await h;
      part.reverse();
      while (true) {
        const y = part.pop();
        if (y === null) break;
        all.push(y);
      }
    }
    return all;
  }
}

// Starts a data-parallel pipeline over `items`, which it takes.
function parallel<T>(items: T[]): Parallel<T> {
  return new Parallel(items);
}
