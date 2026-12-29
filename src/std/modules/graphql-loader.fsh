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

// One request's keys: loaded, failed, waiting for the next batch, and keys whose batch runs now.
type GqlInFlight = { id: i64; done: Channel<boolean> };

class GqlLoads<K, V> {
  // Each value in a shared array of its own, as V may be nullable and cached values are dropped
  // outside the lock.
  done: Map<K, shared<{ items: V[] }>> = new Map<K, shared<{ items: V[] }>>();
  // An Error's message, as an Error doesn't clone.
  failed: Map<K, string> = new Map<K, string>();
  pending: Set<K> = new Set<K>();
  // Each key currently in a running batch maps to that batch's id and channel.
  inFlight: Map<K, GqlInFlight> = new Map<K, GqlInFlight>();
  nextBatch: i64 = 0;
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
  batchId: i64 = 0;
  done: Channel<boolean> | null = null;
  wait: Channel<boolean> | null = null;
}

// A loader made once and handed to the objects whose resolvers load through it; clones share it.
// Outside a request each load is a batch of its own, with nothing cached.
export class DataLoader<K, V> {
  private state: shared<{
    batcher: Dyn<BatchLoad<K, V>>;
    held: Lock<Map<i64, shared<{ now: Lock<GqlLoads<K, V>> }>>>;
  }>;

  constructor(batcher: Dyn<BatchLoad<K, V>>) {
    this.state = shared<{
      batcher: Dyn<BatchLoad<K, V>>;
      held: Lock<Map<i64, shared<{ now: Lock<GqlLoads<K, V>> }>>>;
    }>({
      batcher,
      held: new Lock<Map<i64, shared<{ now: Lock<GqlLoads<K, V>> }>>>(
        new Map<i64, shared<{ now: Lock<GqlLoads<K, V>> }>>(),
      ),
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
    const loads = this.loads(req);
    loads.now.update((s) => gqlWant(s, keys));
    // Every resolver of the level reaches its own loads before the first batch goes.
    await yieldNow();
    while (true) {
      const step = loads.now.update((s): GqlLoadStep<K, V> => {
        let out = new GqlLoadStep<K, V>();
        let lacks = false;
        for (const k of keys) {
          const value = s.done.get(k.clone());
          const failed = s.failed.get(k.clone());
          if (value !== undefined)
            for (const v of value.items) out.values.push(v.clone());
          else if (failed !== undefined) {
            if (out.failed === null) out.failed = failed.clone();
          } else {
            const running = s.inFlight.get(k.clone());
            if (running !== undefined && !running.done.isClosed) {
              if (out.wait === null) out.wait = running.done.clone();
            } else {
              lacks = true;
            }
          }
        }
        if (lacks) {
          out.wait = null;
          // One cleared since it was asked for is asked for again.
          gqlWant(s, keys);
          let batch: K[] = [];
          for (const k of s.pending) {
            const running = s.inFlight.get(k.clone());
            if (
              !s.done.has(k.clone()) &&
              !s.failed.has(k.clone()) &&
              (running === undefined || running.done.isClosed)
            )
              batch.push(k.clone());
          }
          s.pending.clear();
          s.nextBatch += 1;
          const batchId = s.nextBatch;
          const done = new Channel<boolean>(1);
          for (const k of batch)
            s.inFlight.set(k.clone(), { id: batchId, done: done.clone() });
          out.batch = batch;
          out.batchId = batchId;
          out.done = done;
        }
        return out;
      });
      const wait = step.wait;
      if (wait !== null) {
        await wait.receive();
        // A batch dropped before it ended took its keys with it: every load that waited on it asks
        // again before the next one goes.
        if (loads.now.update((s) => gqlWant(s, keys))) await yieldNow();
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
      let gone: shared<{ items: V[] }>[] = [];
      let ready: (shared<{ items: V[] }> | string)[] = [];
      for (const v of got) {
        if (v instanceof Error) ready.push(v.message.clone());
        else ready.push(shared<{ items: V[] }>({ items: [v.clone()] }));
      }
      const batchId = step.batchId;
      loads.now.update((s) => {
        let i: usize = 0;
        for (const r of ready) {
          const k = batch[i].clone();
          if (typeof r === "string") s.failed.set(k.clone(), r.clone());
          else {
            const prev = s.done.get(k.clone());
            if (prev !== undefined) gone.push(prev.clone());
            s.done.set(k.clone(), r.clone());
          }
          const cur = s.inFlight.get(k.clone());
          if (cur !== undefined && cur.id === batchId) s.inFlight.delete(k);
          i++;
        }
      });
    }
  }

  // What the request has loaded, shared, so each load changes it in place.
  private loads(
    this: Ref<this>,
    req: i64,
  ): shared<{ now: Lock<GqlLoads<K, V>> }> {
    // Dropped once both locks are released: a cached value's disposer may use a loader.
    let gone: shared<{ now: Lock<GqlLoads<K, V>> }>[] = [];
    return this.state.held.update((m) => {
      const kept = m.get(req);
      if (kept !== undefined) return kept.clone();
      // Dropping the requests that ended waits until they outnumber the others running, so a new
      // request doesn't look at every one of those. None may be live: a task a resolver left running
      // loads after its own has ended.
      const ended = gqlLive.update((live) => {
        let ids: i64[] = [];
        if (m.size + 2 > 2 * live.size)
          for (const k of m.keys()) if (!live.has(k)) ids.push(k);
        return ids;
      });
      for (const k of ended) {
        const state = m.get(k);
        if (state !== undefined) gone.push(state.clone());
        m.delete(k);
      }
      const made = shared<{ now: Lock<GqlLoads<K, V>> }>({
        now: new Lock<GqlLoads<K, V>>(new GqlLoads<K, V>()),
      });
      m.set(req, made.clone());
      return made;
    });
  }

  // Forgets a key this request loaded, so its next load asks the batcher again, as after a
  // mutation changed it.
  clear(this: Ref<this>, key: K) {
    const req = gqlRequest.getStore() ?? 0;
    if (req === 0) return;
    let gone: shared<{ items: V[] }>[] = [];
    this.loads(req).now.update((s) => {
      const prev = s.done.get(key.clone());
      if (prev !== undefined) gone.push(prev.clone());
      s.done.delete(key.clone());
      s.failed.delete(key.clone());
      s.inFlight.delete(key.clone());
    });
  }

  clearAll(this: Ref<this>) {
    const req = gqlRequest.getStore() ?? 0;
    let gone: shared<{ now: Lock<GqlLoads<K, V>> }>[] = [];
    this.state.held.update((m) => {
      const state = m.get(req);
      if (state !== undefined) gone.push(state.clone());
      m.delete(req);
    });
  }

  // Caches a value for this request, unless the key has one.
  prime(this: Ref<this>, key: K, value: V) {
    const req = gqlRequest.getStore() ?? 0;
    if (req === 0) return;
    const entry = shared<{ items: V[] }>({ items: [value] });
    this.loads(req).now.update((s) => {
      if (!s.done.has(key.clone())) s.done.set(key.clone(), entry.clone());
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

// Puts the keys the request has no value or running batch for in its next batch; gives whether there were any.
function gqlWant<K, V>(s: Mut<GqlLoads<K, V>>, keys: Ref<K[]>): boolean {
  let lacks = false;
  for (const k of keys) {
    if (s.done.has(k.clone()) || s.failed.has(k.clone())) continue;
    const running = s.inFlight.get(k.clone());
    if (running !== undefined && !running.done.isClosed) continue;
    if (running !== undefined) s.inFlight.delete(k.clone());
    s.pending.add(k.clone());
    lacks = true;
  }
  return lacks;
}

function gqlLoaded<V>(got: (V | Error)[]): V[] throws Error {
  let out: V[] = [];
  let xs = got;
  xs.reverse();
  while (xs.length > 0) {
    const v = xs.pop() as V | Error;
    if (v instanceof Error) throw v;
    out.push(v);
  }
  return out;
}

// Takes a request out of the live ones when it ends, finished or dropped.
class GqlLiveRequest {
  private id: i64;
  constructor(id: i64) {
    this.id = id;
  }
  [Symbol.dispose](): void {
    gqlLive.update((s) => {
      s.delete(this.id);
    });
  }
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
  using _live = new GqlLiveRequest(id);
  return await gqlRequest.run(id, async () => {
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
}
