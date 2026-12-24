// DataLoader, as the dataloader package has it: loads by key made while one execution level of a
// request runs go to the batcher together, once each, and what they gave is cached for the rest of
// the request. The executor resolves a level's fields together and runs each request under its own
// id, which a loader keeps its keys and values under.

import { AsyncLocalStorage } from "std:async_hooks";

const gqlRequest = new AsyncLocalStorage<i64>();
const gqlRequests = new Atomic(0);
// The ids of the requests running now; a loader drops what it keeps for any other.
const gqlLive = new Lock<Set<i64>>(new Set<i64>());

// What a DataLoader calls with the keys of a batch: a value for each key, in the keys' order, or
// an Error for a key it couldn't load, which that key's load throws.
export interface BatchLoad<K, V> {
  batch(this: Ref<this>, keys: K[]): Promise<(V | Error)[]>;
}

// One request's keys: loaded, failed, waiting for the next batch, and the batch running now.
class GqlLoads<K, V> {
  // Each value in an array of its own, as V may be nullable.
  done: Map<K, V[]> = new Map<K, V[]>();
  // An Error's message, as an Error doesn't clone.
  failed: Map<K, string> = new Map<K, string>();
  pending: Set<K> = new Set<K>();
  // Closed when the running batch ends, or is dropped before it does; null while none runs.
  running: Channel<boolean> | null = null;
}

// Closes a batch's channel when it ends, finished or dropped, so the loads waiting on it wake.
class GqlBatchDone {
  private done: Channel<boolean>;
  constructor(done: Channel<boolean>) {
    this.done = done;
  }
  [Symbol.dispose](): void {
    this.done.close();
  }
}

class GqlLoadStep<K, V> {
  values: V[] = [];
  failed: string | null = null;
  batch: K[] | null = null;
  done: Channel<boolean> | null = null;
  wait: Channel<boolean> | null = null;
}

// A loader made once and handed to the objects whose resolvers load through it; clones share it.
// Outside a request each load is a batch of its own, with nothing cached.
export class DataLoader<K, V> {
  private state: shared<{
    batcher: Dyn<BatchLoad<K, V>>;
    held: Lock<Map<i64, GqlLoads<K, V>>>;
  }>;

  constructor(batcher: Dyn<BatchLoad<K, V>>) {
    this.state = shared<{
      batcher: Dyn<BatchLoad<K, V>>;
      held: Lock<Map<i64, GqlLoads<K, V>>>;
    }>({
      batcher,
      held: new Lock<Map<i64, GqlLoads<K, V>>>(new Map<i64, GqlLoads<K, V>>()),
    });
  }

  async load(key: K): Promise<V> throws Error {
    const keys: K[] = [key];
    const got = await this.loadMany(keys);
    return got[0].clone();
  }

  // The keys' values in order; throws the first failed key's Error.
  async loadMany(keys: K[]): Promise<V[]> throws Error {
    const req = gqlRequest.getStore() ?? 0;
    if (req === 0) {
      const now = await this.call(keys);
      return gqlLoaded(now);
    }
    this.want(req, keys);
    // Every resolver of the level reaches its own loads before the first batch goes.
    await yieldNow();
    while (true) {
      const step = this.state.held.update((m): GqlLoadStep<K, V> => {
        let s = m.get(req) ?? new GqlLoads<K, V>();
        let out = new GqlLoadStep<K, V>();
        const running = s.running.clone();
        if (running !== null && !running.isClosed) {
          out.wait = running;
          return out;
        }
        // A batch dropped before it ended took its keys with it, so what this load still lacks is
        // asked for again.
        let lacks = false;
        for (const k of keys) {
          const value = s.done.get(k.clone());
          const failed = s.failed.get(k.clone());
          if (value !== undefined)
            for (const v of value) out.values.push(v.clone());
          else if (failed === undefined) {
            s.pending.add(k.clone());
            lacks = true;
          } else if (out.failed === null) out.failed = failed.clone();
        }
        if (lacks) {
          let batch: K[] = [];
          for (const k of s.pending)
            if (!s.done.has(k.clone()) && !s.failed.has(k.clone()))
              batch.push(k.clone());
          s.pending.clear();
          const done = new Channel<boolean>(1);
          s.running = done.clone();
          out.batch = batch;
          out.done = done;
        }
        m.set(req, s);
        return out;
      });
      const wait = step.wait;
      if (wait !== null) {
        await wait.receive();
        // If the batch was dropped, every load that waited on it asks before the next one goes.
        this.want(req, keys);
        await yieldNow();
        continue;
      }
      const batch = step.batch;
      if (batch === null) {
        const failed = step.failed;
        if (failed !== null) throw new Error(failed);
        return step.values;
      }
      using _done = new GqlBatchDone(step.done!);
      const got = await this.call(batch.clone());
      this.state.held.update((m) => {
        let s = m.get(req) ?? new GqlLoads<K, V>();
        let i: usize = 0;
        for (const v of got) {
          if (v instanceof Error)
            s.failed.set(batch[i].clone(), v.message.clone());
          else s.done.set(batch[i].clone(), [v.clone()]);
          i++;
        }
        s.running = null;
        m.set(req, s);
      });
    }
  }

  // Puts the keys the request has no value for in its next batch.
  private want(this: Ref<this>, req: i64, keys: Ref<K[]>): void {
    const live = gqlLive.update((s) => s.clone());
    this.state.held.update((m) => {
      if (!m.has(req)) {
        let gone: i64[] = [];
        for (const k of m.keys()) if (!live.has(k)) gone.push(k);
        for (const k of gone) m.delete(k);
      }
      let s = m.get(req) ?? new GqlLoads<K, V>();
      for (const k of keys)
        if (!s.done.has(k.clone()) && !s.failed.has(k.clone()))
          s.pending.add(k.clone());
      m.set(req, s);
    });
  }

  // Forgets a key this request loaded, so its next load asks the batcher again, as after a
  // mutation changed it.
  clear(this: Ref<this>, key: K) {
    const req = gqlRequest.getStore() ?? 0;
    this.state.held.update((m) => {
      let s = m.get(req);
      if (s === undefined) return;
      s.done.delete(key.clone());
      s.failed.delete(key.clone());
      m.set(req, s);
    });
  }

  clearAll(this: Ref<this>) {
    const req = gqlRequest.getStore() ?? 0;
    this.state.held.update((m) => {
      m.delete(req);
    });
  }

  // Caches a value for this request, unless the key has one.
  prime(this: Ref<this>, key: K, value: V) {
    const req = gqlRequest.getStore() ?? 0;
    if (req === 0) return;
    this.state.held.update((m) => {
      let s = m.get(req) ?? new GqlLoads<K, V>();
      if (!s.done.has(key.clone())) s.done.set(key, [value]);
      m.set(req, s);
    });
  }

  private async call(this: Ref<this>, keys: K[]): Promise<(V | Error)[]> {
    const n = keys.length;
    let vals = await this.state.batcher.batch(keys);
    if (vals.length === n) return vals;
    const message =
      "DataLoader's batch gave " +
      String(vals.length) +
      " values for " +
      String(n) +
      " keys";
    vals = [];
    for (let i: usize = 0; i < n; i++) vals.push(new Error(message));
    return vals;
  }
}

function gqlLoaded<V>(got: (V | Error)[]): V[] throws Error {
  let out: V[] = [];
  let xs = got;
  xs.reverse();
  while (xs.length > 0) {
    const v = xs.pop()!;
    if (v instanceof Error) throw v;
    out.push(v);
  }
  return out;
}

// Runs a request's execution, or a subscription event's when one is given, under an id of its
// own, which its loads are kept under.
async function gqlLoading(
  state: shared<GqlState>,
  root: shared<GqlHeld>,
  rootType: string,
  op: GqlOperation,
  doc: GqlDocument,
  types: GqlTypes,
  vars: Map<string, Json>,
  event: GqlOut | null,
): Promise<Json> {
  const id = gqlRequests.add(1) + 1;
  gqlLive.update((s) => {
    s.add(id);
  });
  const out = await gqlRequest.run(id, async () => {
    if (event === null)
      return await gqlExecute(state, root, rootType, op, doc, types, vars);
    return await gqlExecuteEvent(
      state,
      root,
      rootType,
      op,
      doc,
      types,
      vars,
      event,
    );
  });
  gqlLive.update((s) => {
    s.delete(id);
  });
  return out;
}
