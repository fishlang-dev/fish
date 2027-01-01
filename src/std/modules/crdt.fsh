import { randomBytes } from "std:crypto";

// Conflict-free replicated data types, imported as std:crdt: counters, a map, text, and typed
// @document classes that reach the same value on every replica however often and in whatever order
// replicas merge or exchange deltas. Each replica is named by a string unique among the replicas;
// state() gives a plain value JSON.stringify can send, seen() says what a replica has observed,
// changes(since) gives only what another copy lacks, and apply(delta) merges those changes.

export class CrdtError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "CrdtError";
  }
}

// Thrown when an incremental sync (merge, apply, or changes) involves a peer whose state
// predates this replica's GC horizon. Tombstones needed for safe incremental convergence have
// already been compacted, so the stale peer must resync from a full snapshot (resync / from).
export class StaleSyncError extends CrdtError {
  constructor(message: string) {
    super(message);
    this.name = "StaleSyncError";
  }
}

export type ReplicaCount = { replica: string; count: i64 };
export type CounterState = { counts: ReplicaCount[] };
export type PNCounterState = { up: CounterState; down: CounterState };

// Per-replica highest Lamport clock observed, for computing minimal deltas.
export type ReplicaClock = { replica: string; clock: i64 };
export type SeenClocks = { clocks: ReplicaClock[] };

// Causal GC horizon recording the point up to which tombstones have been compacted.
// `clock` is a Lamport clock floor (from clock-windowed compaction); `clocks` is a per-replica
// vector clock floor (from peer-acknowledged compaction).
export type GcHorizon = {
  clock: i64;
  clocks: ReplicaClock[];
};

// Options for tombstone compaction on LWWMap and Text.
// Provide `horizon` (minimum SeenClocks acknowledged by all active peers) for causally stable GC,
// `beforeClock` for Lamport clock-windowed GC, or both. When omitted, compacts up to this
// replica's own seen clocks.
export type CompactOptions = {
  horizon?: SeenClocks;
  beforeClock?: i64;
};

// Summary returned by compact(), gc(), and gcBefore().
export type CompactResult = {
  removed: usize;
  remaining: usize;
  horizon: GcHorizon;
};

// Size and tombstone metrics for a CRDT.
export type CrdtStats = {
  live: usize;
  tombstones: usize;
  total: usize;
  horizon: GcHorizon;
};

// Non-throwing outcome for tryMerge() and tryApply().
export type SyncResult = {
  changed: boolean;
  needsFullResync: boolean;
  reason: string;
};

// Computes the component-wise minimum SeenClocks across all given peers (their causal stability
// horizon). A replica appears in the result only if every peer in `peers` has observed it.
export function minSeen(peers: Ref<SeenClocks[]>): SeenClocks {
  if (peers.length === 0) return { clocks: [] };
  let floor = clockMapOf(peers[0]);
  for (let i: usize = 1; i < peers.length; i++) {
    const peer = clockMapOf(peers[i]);
    let next = new Map<string, i64>();
    for (const [r, c] of floor) {
      const pc = peer.get(r) ?? 0;
      if (pc > 0) next.set(r.clone(), c < pc ? c : pc);
    }
    floor = next;
  }
  return { clocks: sortedClocks(floor) };
}

function horizonHasFloor(clock: i64, clocks: Ref<Map<string, i64>>): boolean {
  if (clock > 0) return true;
  for (const [_r, c] of clocks) if (c > 0) return true;
  return false;
}

function horizonMaxClock(clock: i64, clocks: Ref<Map<string, i64>>): i64 {
  let maxClock = clock;
  for (const [_r, c] of clocks) {
    if (c > maxClock) maxClock = c;
  }
  return maxClock;
}

function horizonSnapshot(clock: i64, clocks: Ref<Map<string, i64>>): GcHorizon {
  return { clock, clocks: sortedClocks(clocks) };
}

function stampCoveredByHorizon(
  stamp: Ref<Stamp>,
  gcClock: i64,
  gcClocks: Ref<Map<string, i64>>,
): boolean {
  if (gcClock > 0 && stamp.clock <= gcClock) return true;
  const floor = gcClocks.get(stamp.replica) ?? 0;
  return floor > 0 && stamp.clock <= floor;
}

// Returns true if a non-empty peer's seen vector lags behind the given GC horizon.
// An empty peer (no clocks observed yet) is not stale: it receives a full snapshot.
function seenBehindHorizon(
  peerSeen: Ref<Map<string, i64>>,
  gcClock: i64,
  gcClocks: Ref<Map<string, i64>>,
): boolean {
  if (peerSeen.size === 0) return false;
  for (const [r, h] of gcClocks) {
    if (h > 0 && (peerSeen.get(r) ?? 0) < h) return true;
  }
  if (gcClock > 0) {
    let maxPeer: i64 = 0;
    for (const [_r, c] of peerSeen) if (c > maxPeer) maxPeer = c;
    if (maxPeer < gcClock) return true;
  }
  return false;
}

function seenBehindGcHorizon(
  peerSeen: Ref<Map<string, i64>>,
  horizon: Ref<GcHorizon>,
): boolean {
  let map = new Map<string, i64>();
  for (const e of horizon.clocks) {
    const prev = map.get(e.replica) ?? 0;
    if (e.clock > prev) map.set(e.replica.clone(), e.clock);
  }
  return seenBehindHorizon(peerSeen, horizon.clock, map);
}

function sortedCounts(map: Ref<Map<string, i64>>): ReplicaCount[] {
  let names: string[] = [];
  for (const [r, _n] of map) names.push(r.clone());
  names.sort();
  let out: ReplicaCount[] = [];
  for (const r of names) out.push({ replica: r.clone(), count: map.get(r)! });
  return out;
}

function sortedClocks(map: Ref<Map<string, i64>>): ReplicaClock[] {
  let names: string[] = [];
  for (const [r, _c] of map) names.push(r.clone());
  names.sort();
  let out: ReplicaClock[] = [];
  for (const r of names) out.push({ replica: r.clone(), clock: map.get(r)! });
  return out;
}

function clockMapOf(seen: Ref<SeenClocks> | null): Map<string, i64> {
  let out = new Map<string, i64>();
  if (seen === null) return out;
  for (const e of seen.clocks) {
    const prev = out.get(e.replica) ?? 0;
    if (e.clock > prev) out.set(e.replica.clone(), e.clock);
  }
  return out;
}

function countMapOf(seen: Ref<CounterState> | null): Map<string, i64> {
  let out = new Map<string, i64>();
  if (seen === null) return out;
  for (const e of seen.counts) {
    const prev = out.get(e.replica) ?? 0;
    if (e.count > prev) out.set(e.replica.clone(), e.count);
  }
  return out;
}

// A counter that only grows: each replica counts its own increments, and the value is their sum.
export class GCounter {
  readonly replica: string;
  #counts: Map<string, i64> = new Map<string, i64>();

  constructor(replica: string) {
    this.replica = replica;
  }

  static from(replica: string, state: Ref<CounterState>): GCounter {
    let c = new GCounter(replica);
    for (const e of state.counts) c.#counts.set(e.replica.clone(), e.count);
    return c;
  }

  get value(): i64 {
    let sum = 0;
    for (const [_r, n] of this.#counts) sum += n;
    return sum;
  }

  // Panics on a negative amount: a GCounter only grows.
  increment(this: Mut<this>, by: i64 = 1): void {
    assert(
      by >= 0,
      `a GCounter only grows, so it can't be incremented by ${by}; use a PNCounter`,
    );
    this.#counts.set(
      this.replica.clone(),
      (this.#counts.get(this.replica) ?? 0) + by,
    );
  }

  // Takes each replica's larger count, so merging twice, or merging an older state, changes nothing.
  merge(this: Mut<this>, other: Ref<GCounter>): void {
    for (const [r, n] of other.#counts) {
      if (n > (this.#counts.get(r) ?? 0)) this.#counts.set(r.clone(), n);
    }
  }

  state(): CounterState {
    let counts: ReplicaCount[] = [];
    for (const [r, n] of this.#counts)
      counts.push({ replica: r.clone(), count: n });
    return { counts };
  }

  // What this counter has seen from every replica.
  seen(): CounterState {
    return { counts: sortedCounts(this.#counts) };
  }

  // Only the replica counts strictly ahead of since, or all counts when since is omitted.
  changes(since: Ref<CounterState> | null = null): CounterState {
    const known = countMapOf(since);
    let counts: ReplicaCount[] = [];
    for (const e of sortedCounts(this.#counts)) {
      if (e.count > (known.get(e.replica) ?? 0)) counts.push(e.clone());
    }
    return { counts };
  }

  // Applies a delta, returning true if any replica count increased.
  apply(this: Mut<this>, delta: Ref<CounterState>): boolean {
    let changed = false;
    for (const e of delta.counts) {
      if (e.count > (this.#counts.get(e.replica) ?? 0)) {
        this.#counts.set(e.replica.clone(), e.count);
        changed = true;
      }
    }
    return changed;
  }
}

// A counter that goes up and down: two GCounters, the value being increments less decrements.
export class PNCounter {
  readonly replica: string;
  #up: GCounter;
  #down: GCounter;

  constructor(replica: string) {
    this.replica = replica;
    this.#up = new GCounter(replica.clone());
    this.#down = new GCounter(replica.clone());
  }

  static from(replica: string, state: Ref<PNCounterState>): PNCounter {
    let c = new PNCounter(replica.clone());
    c.#up = GCounter.from(replica.clone(), state.up);
    c.#down = GCounter.from(replica, state.down);
    return c;
  }

  get value(): i64 {
    return this.#up.value - this.#down.value;
  }

  increment(this: Mut<this>, by: i64 = 1): void {
    if (by >= 0) this.#up.increment(by);
    else this.#down.increment(-by);
  }

  decrement(this: Mut<this>, by: i64 = 1): void {
    this.increment(-by);
  }

  merge(this: Mut<this>, other: Ref<PNCounter>): void {
    this.#up.merge(other.#up);
    this.#down.merge(other.#down);
  }

  state(): PNCounterState {
    return { up: this.#up.state(), down: this.#down.state() };
  }

  seen(): PNCounterState {
    return { up: this.#up.seen(), down: this.#down.seen() };
  }

  changes(since: Ref<PNCounterState> | null = null): PNCounterState {
    if (since === null)
      return { up: this.#up.changes(), down: this.#down.changes() };
    return {
      up: this.#up.changes(since.up),
      down: this.#down.changes(since.down),
    };
  }

  apply(this: Mut<this>, delta: Ref<PNCounterState>): boolean {
    const u = this.#up.apply(delta.up);
    const d = this.#down.apply(delta.down);
    return u || d;
  }
}

// When a write happened: a Lamport clock, ties between replicas broken by replica name.
export type Stamp = { clock: i64; replica: string };

function later(a: Ref<Stamp>, b: Ref<Stamp>): boolean {
  return a.clock > b.clock || (a.clock === b.clock && a.replica > b.replica);
}

export type LWWEntry<V> = { key: string; stamp: Stamp; value: V };
export type LWWRemoval = { key: string; stamp: Stamp };
export type LWWMapState<V> = {
  clock: i64;
  entries: LWWEntry<V>[];
  removed: LWWRemoval[];
  gcHorizon?: GcHorizon;
};

// A map from strings whose every key holds the last write to it, set or delete, by Lamport clock.
// A deleted key keeps its stamp (tombstone) so an older set merged in later cannot resurrect it,
// until compact() / gc() / gcBefore() drops tombstones below the GC horizon.
// Offline-device contract: if a peer was offline longer than tombstones were kept (its seen clock
// or delta lags behind gcHorizon), checked sync (mergeChecked, applyChecked, changesChecked,
// tryMerge, tryApply, and @document changes/apply) detects the stale sync and requires a full
// snapshot resync via resync(state) or LWWMap.from(replica, state).
export class LWWMap<V> {
  readonly replica: string;
  #clock: i64 = 0;
  #values: Map<string, V> = new Map<string, V>();
  #stamps: Map<string, Stamp> = new Map<string, Stamp>();
  #seen: Map<string, i64> = new Map<string, i64>();
  #gcClock: i64 = 0;
  #gcHorizon: Map<string, i64> = new Map<string, i64>();

  constructor(replica: string) {
    this.replica = replica;
  }

  static from<V>(replica: string, state: Ref<LWWMapState<V>>): LWWMap<V> {
    let m = new LWWMap<V>(replica);
    m.resync(state);
    return m;
  }

  get(key: string): V | undefined {
    return this.#values.get(key);
  }

  has(key: string): boolean {
    return this.#values.has(key);
  }

  get size(): usize {
    return this.#values.size;
  }

  // Number of deleted-key tombstones currently retained.
  tombstoneCount(): usize {
    return this.#stamps.size - this.#values.size;
  }

  // Current causal GC horizon up to which tombstones have been compacted.
  gcHorizon(): GcHorizon {
    return horizonSnapshot(this.#gcClock, this.#gcHorizon);
  }

  // Live entry count, tombstone count, total tracked keys, and current GC horizon.
  stats(): CrdtStats {
    const live = this.#values.size;
    const total = this.#stamps.size;
    return {
      live,
      tombstones: total - live,
      total,
      horizon: this.gcHorizon(),
    };
  }

  // Returns true if a non-empty peer's seen clocks lag behind this map's GC horizon,
  // meaning incremental sync is unsafe and the peer must resync from a full snapshot.
  isStale(peerSeen: Ref<SeenClocks>): boolean {
    if (!horizonHasFloor(this.#gcClock, this.#gcHorizon)) return false;
    const map = clockMapOf(peerSeen);
    return seenBehindHorizon(map, this.#gcClock, this.#gcHorizon);
  }

  // Replaces this replica's state with a full snapshot (including its GC horizon), used to
  // recover an offline peer after StaleSyncError.
  resync(this: Mut<this>, snapshot: Ref<LWWMapState<V>>): void {
    this.#clock = snapshot.clock;
    this.#values = new Map<string, V>();
    this.#stamps = new Map<string, Stamp>();
    this.#seen = new Map<string, i64>();
    this.#gcClock = 0;
    this.#gcHorizon = new Map<string, i64>();
    for (const e of snapshot.entries) {
      if (e.stamp.clock > this.#clock) this.#clock = e.stamp.clock;
      this.#values.set(e.key.clone(), e.value.clone());
      this.#stamps.set(e.key.clone(), e.stamp.clone());
      this.#recordSeen(e.stamp);
    }
    for (const r of snapshot.removed) {
      if (r.stamp.clock > this.#clock) this.#clock = r.stamp.clock;
      this.#stamps.set(r.key.clone(), r.stamp.clone());
      this.#recordSeen(r.stamp);
    }
    if (snapshot.gcHorizon !== null) {
      const h: Ref<GcHorizon> = snapshot.gcHorizon!;
      this.#mergeGcHorizon(h);
      for (const e of h.clocks) {
        if (e.clock > (this.#seen.get(e.replica) ?? 0))
          this.#seen.set(e.replica.clone(), e.clock);
      }
    }
  }

  // Drops tombstones at or below the requested horizon and advances this replica's GC horizon.
  // When options is omitted, compacts up to this replica's own seen clocks.
  compact(
    this: Mut<this>,
    options: Ref<CompactOptions> | null = null,
  ): CompactResult {
    if (options === null) {
      for (const [r, c] of this.#seen) {
        if (c > (this.#gcHorizon.get(r) ?? 0))
          this.#gcHorizon.set(r.clone(), c);
      }
    } else {
      if (options.horizon !== null) {
        const h: Ref<SeenClocks> = options.horizon!;
        for (const e of h.clocks) {
          const seen = this.#seen.get(e.replica) ?? 0;
          const eff = e.clock < seen ? e.clock : seen;
          if (eff > (this.#gcHorizon.get(e.replica) ?? 0))
            this.#gcHorizon.set(e.replica.clone(), eff);
        }
      }
      if (options.beforeClock !== null) {
        const cutoff: i64 = options.beforeClock!;
        const effClock = cutoff < this.#clock ? cutoff : this.#clock;
        if (effClock > this.#gcClock) this.#gcClock = effClock;
        for (const [r, c] of this.#seen) {
          const eff = effClock < c ? effClock : c;
          if (eff > (this.#gcHorizon.get(r) ?? 0))
            this.#gcHorizon.set(r.clone(), eff);
        }
      }
    }
    const removed = this.#sweepTombstones();
    return {
      removed,
      remaining: this.tombstoneCount(),
      horizon: this.gcHorizon(),
    };
  }

  // Compacts tombstones causally at or below the peer-acknowledged horizon.
  gc(this: Mut<this>, horizon: Ref<SeenClocks>): CompactResult {
    return this.compact({ horizon: horizon.clone() });
  }

  // Compacts tombstones with Lamport clock at or below cutoffClock.
  gcBefore(this: Mut<this>, cutoffClock: i64): CompactResult {
    return this.compact({ beforeClock: cutoffClock });
  }

  keys(): string[] {
    let out: string[] = [];
    for (const [k, _v] of this.#values) out.push(k.clone());
    out.sort();
    return out;
  }

  set(this: Mut<this>, key: string, value: V): void {
    const stamp = this.#tick();
    this.#recordSeen(stamp);
    this.#stamps.set(key.clone(), stamp);
    this.#values.set(key, value);
  }

  delete(this: Mut<this>, key: string): boolean {
    const stamp = this.#tick();
    this.#recordSeen(stamp);
    this.#stamps.set(key.clone(), stamp);
    return this.#values.delete(key);
  }

  // Takes each key whose write in other is later than this one's.
  // Never resurrects keys whose stamps are at or below this replica's GC horizon clock floor.
  merge(this: Mut<this>, other: Ref<LWWMap<V>>): void {
    const wasEmpty = this.#seen.size === 0;
    const localFloor = horizonMaxClock(this.#gcClock, this.#gcHorizon);
    if (other.#clock > this.#clock) this.#clock = other.#clock;
    for (const [r, c] of other.#seen) {
      if (c > (this.#seen.get(r) ?? 0)) this.#seen.set(r.clone(), c);
    }
    for (const [k, stamp] of other.#stamps) {
      this.#recordSeen(stamp);
      const mine = this.#stamps.get(k);
      if (mine !== undefined && !later(stamp, mine)) continue;
      const value = other.#values.get(k);
      const isLive = value !== undefined || other.#values.has(k);
      if (
        !wasEmpty &&
        mine === undefined &&
        localFloor > 0 &&
        stamp.clock <= localFloor
      ) {
        continue;
      }
      if (isLive) {
        this.#stamps.set(k.clone(), stamp.clone());
        this.#values.set(k.clone(), value as V);
      } else {
        this.#values.delete(k);
        if (stampCoveredByHorizon(stamp, this.#gcClock, this.#gcHorizon))
          this.#stamps.delete(k);
        else this.#stamps.set(k.clone(), stamp.clone());
      }
    }
    this.#mergeGcHorizonRaw(other.#gcClock, other.#gcHorizon);
    this.#sweepTombstones();
  }

  // Merges other into this map, throwing StaleSyncError if either replica lags behind the
  // other's GC horizon or carries an unseen live key at or below the compacted clock floor.
  mergeChecked(
    this: Mut<this>,
    other: Ref<LWWMap<V>>,
  ): void throws StaleSyncError {
    if (this.isStale(other.seen())) {
      throw new StaleSyncError(
        "peer state predates local GC horizon; full snapshot resync required",
      );
    }
    if (other.isStale(this.seen())) {
      throw new StaleSyncError(
        "local state predates peer GC horizon; full snapshot resync required",
      );
    }
    const localFloor = horizonMaxClock(this.#gcClock, this.#gcHorizon);
    if (this.#seen.size > 0 && localFloor > 0) {
      for (const [k, stamp] of other.#stamps) {
        if (
          other.#values.has(k) &&
          !this.#stamps.has(k) &&
          stamp.clock <= localFloor
        ) {
          throw new StaleSyncError(
            `incoming key '${k}' predates local GC horizon floor ${localFloor}; full snapshot resync required`,
          );
        }
      }
    }
    const otherFloor = horizonMaxClock(other.#gcClock, other.#gcHorizon);
    if (other.#seen.size > 0 && otherFloor > 0) {
      for (const [k, stamp] of this.#stamps) {
        if (
          this.#values.has(k) &&
          !other.#stamps.has(k) &&
          stamp.clock <= otherFloor
        ) {
          throw new StaleSyncError(
            `local key '${k}' predates peer GC horizon floor ${otherFloor}; full snapshot resync required`,
          );
        }
      }
    }
    this.merge(other);
  }

  // Non-throwing variant of mergeChecked(), reporting needsFullResync when a peer is stale.
  tryMerge(this: Mut<this>, other: Ref<LWWMap<V>>): SyncResult {
    try {
      const beforeClock = this.#clock;
      const beforeLive = this.#values.size;
      const beforeTotal = this.#stamps.size;
      this.mergeChecked(other);
      const changed =
        this.#clock !== beforeClock ||
        this.#values.size !== beforeLive ||
        this.#stamps.size !== beforeTotal;
      return { changed, needsFullResync: false, reason: "" };
    } catch (e) {
      return { changed: false, needsFullResync: true, reason: e.message };
    }
  }

  state(): LWWMapState<V> {
    let entries: LWWEntry<V>[] = [];
    let removed: LWWRemoval[] = [];
    for (const [k, stamp] of this.#stamps) {
      const value = this.#values.get(k);
      if (value !== undefined || this.#values.has(k))
        entries.push({
          key: k.clone(),
          stamp: stamp.clone(),
          value: value as V,
        });
      else removed.push({ key: k.clone(), stamp: stamp.clone() });
    }
    let out: LWWMapState<V> = { clock: this.#clock, entries, removed };
    if (horizonHasFloor(this.#gcClock, this.#gcHorizon)) {
      out.gcHorizon = this.gcHorizon();
    }
    return out;
  }

  seen(): SeenClocks {
    return { clocks: sortedClocks(this.#seen) };
  }

  // Only the entries and removals stamped past since, or the whole state when since is omitted.
  changes(since: Ref<SeenClocks> | null = null): LWWMapState<V> {
    const known = clockMapOf(since);
    let entries: LWWEntry<V>[] = [];
    let removed: LWWRemoval[] = [];
    for (const [k, stamp] of this.#stamps) {
      if (stamp.clock <= (known.get(stamp.replica) ?? 0)) continue;
      const value = this.#values.get(k);
      if (value !== undefined || this.#values.has(k))
        entries.push({
          key: k.clone(),
          stamp: stamp.clone(),
          value: value as V,
        });
      else removed.push({ key: k.clone(), stamp: stamp.clone() });
    }
    const hasChanges = entries.length > 0 || removed.length > 0;
    const clock = hasChanges ? this.#clock : 0;
    let out: LWWMapState<V> = { clock, entries, removed };
    if (horizonHasFloor(this.#gcClock, this.#gcHorizon)) {
      out.gcHorizon = this.gcHorizon();
    }
    return out;
  }

  // Like changes(since), but throws StaleSyncError if since lags behind this map's GC horizon.
  changesChecked(
    since: Ref<SeenClocks> | null = null,
  ): LWWMapState<V> throws StaleSyncError {
    if (since !== null && this.isStale(since)) {
      throw new StaleSyncError(
        "peer state predates GC horizon; full snapshot resync required",
      );
    }
    return this.changes(since);
  }

  // Applies a delta (or full state), returning true if any key changed.
  apply(this: Mut<this>, delta: Ref<LWWMapState<V>>): boolean {
    const wasEmpty = this.#seen.size === 0;
    const localFloor = horizonMaxClock(this.#gcClock, this.#gcHorizon);
    let changed = false;
    if (delta.clock > this.#clock) this.#clock = delta.clock;
    for (const e of delta.entries) {
      if (e.stamp.clock > this.#clock) this.#clock = e.stamp.clock;
      this.#recordSeen(e.stamp);
      const mine = this.#stamps.get(e.key);
      if (mine !== undefined && !later(e.stamp, mine)) continue;
      if (
        !wasEmpty &&
        mine === undefined &&
        localFloor > 0 &&
        e.stamp.clock <= localFloor
      ) {
        continue;
      }
      this.#stamps.set(e.key.clone(), e.stamp.clone());
      this.#values.set(e.key.clone(), e.value.clone());
      changed = true;
    }
    for (const r of delta.removed) {
      if (r.stamp.clock > this.#clock) this.#clock = r.stamp.clock;
      this.#recordSeen(r.stamp);
      const mine = this.#stamps.get(r.key);
      if (mine !== undefined && !later(r.stamp, mine)) continue;
      const hadValue = this.#values.delete(r.key);
      if (
        !wasEmpty &&
        stampCoveredByHorizon(r.stamp, this.#gcClock, this.#gcHorizon)
      ) {
        this.#stamps.delete(r.key);
        if (hadValue) changed = true;
      } else {
        this.#stamps.set(r.key.clone(), r.stamp.clone());
        changed = true;
      }
    }
    if (delta.gcHorizon !== null) {
      const h: Ref<GcHorizon> = delta.gcHorizon!;
      this.#mergeGcHorizon(h);
      for (const e of h.clocks) {
        if (e.clock > (this.#seen.get(e.replica) ?? 0))
          this.#seen.set(e.replica.clone(), e.clock);
      }
      this.#sweepTombstones();
    }
    return changed;
  }

  // Applies a delta, throwing StaleSyncError without mutating if an unseen entry is at or below
  // this map's GC horizon clock floor or this non-empty map predates the delta's GC horizon.
  applyChecked(
    this: Mut<this>,
    delta: Ref<LWWMapState<V>>,
  ): boolean throws StaleSyncError {
    if (
      delta.gcHorizon !== null &&
      this.#seen.size > 0 &&
      seenBehindGcHorizon(this.#seen, delta.gcHorizon!)
    ) {
      throw new StaleSyncError(
        "local state predates incoming GC horizon; full snapshot resync required",
      );
    }
    const localFloor = horizonMaxClock(this.#gcClock, this.#gcHorizon);
    if (this.#seen.size > 0 && localFloor > 0) {
      for (const e of delta.entries) {
        if (!this.#stamps.has(e.key) && e.stamp.clock <= localFloor) {
          throw new StaleSyncError(
            `incoming entry '${e.key}' predates GC horizon floor ${localFloor}; full snapshot resync required`,
          );
        }
      }
    }
    return this.apply(delta);
  }

  // Non-throwing variant of applyChecked(), reporting needsFullResync when a delta is stale.
  tryApply(this: Mut<this>, delta: Ref<LWWMapState<V>>): SyncResult {
    try {
      const changed = this.applyChecked(delta);
      return { changed, needsFullResync: false, reason: "" };
    } catch (e) {
      return { changed: false, needsFullResync: true, reason: e.message };
    }
  }

  #tick(this: Mut<this>): Stamp {
    this.#clock += 1;
    return { clock: this.#clock, replica: this.replica.clone() };
  }

  #recordSeen(this: Mut<this>, stamp: Ref<Stamp>): void {
    if (stamp.clock > (this.#seen.get(stamp.replica) ?? 0))
      this.#seen.set(stamp.replica.clone(), stamp.clock);
  }

  #mergeGcHorizon(this: Mut<this>, horizon: Ref<GcHorizon>): void {
    if (horizon.clock > this.#gcClock) this.#gcClock = horizon.clock;
    for (const e of horizon.clocks) {
      if (e.clock > (this.#gcHorizon.get(e.replica) ?? 0))
        this.#gcHorizon.set(e.replica.clone(), e.clock);
    }
  }

  #mergeGcHorizonRaw(
    this: Mut<this>,
    gcClock: i64,
    gcHorizon: Ref<Map<string, i64>>,
  ): void {
    if (gcClock > this.#gcClock) this.#gcClock = gcClock;
    for (const [r, c] of gcHorizon) {
      if (c > (this.#gcHorizon.get(r) ?? 0)) this.#gcHorizon.set(r.clone(), c);
    }
  }

  #sweepTombstones(this: Mut<this>): usize {
    if (!horizonHasFloor(this.#gcClock, this.#gcHorizon)) return 0;
    let toDrop: string[] = [];
    for (const [k, stamp] of this.#stamps) {
      if (this.#values.has(k)) continue;
      if (stampCoveredByHorizon(stamp, this.#gcClock, this.#gcHorizon)) {
        toDrop.push(k.clone());
      }
    }
    for (const k of toDrop) this.#stamps.delete(k);
    return toDrop.length;
  }
}

// One code point of a Text: its id, the id of the character it was typed after (clock 0 for the
// start), whether it has been deleted, and the stamp of that deletion when stamped. Deleted
// characters stay, as places to insert after. Text saved without deletedAt still loads.
export type TextItem = {
  id: Stamp;
  after: Stamp;
  char: string;
  deleted: boolean;
  deletedAt?: Stamp;
};
export type TextState = {
  clock: i64;
  items: TextItem[];
  gcHorizon?: GcHorizon;
};
export type TextDeletion = { id: Stamp; deletedAt?: Stamp };
export type TextDelta = {
  clock: i64;
  items: TextItem[];
  deletions: TextDeletion[];
  gcHorizon?: GcHorizon;
};

function key(id: Ref<Stamp>): string {
  return `${id.clock}@${id.replica}`;
}

// Text edited on many replicas at once, as an RGA: each character remembers the one it was typed
// after, and characters typed after the same one at once are ordered by id, later first. Indices
// count code points, so no edit splits a surrogate pair.
// Deleted characters remain as tombstones until compact() / gc() / gcBefore() drops tombstones
// causally at or below the GC horizon, re-parenting surviving items to their immediately preceding
// surviving item so RGA insertion order is preserved.
// Offline-device contract: if a peer was offline longer than tombstones were kept (its seen clock
// or delta lags behind gcHorizon), checked sync (mergeChecked, applyChecked, changesChecked,
// tryMerge, tryApply, and @document changes/apply) detects the stale sync and requires a full
// snapshot resync via resync(state) or Text.from(replica, state).
// ponytail: finding an index or an id scans the items, O(n) per edit; index them when documents grow large.
export class Text {
  readonly replica: string;
  #clock: i64 = 0;
  #items: TextItem[] = [];
  #ids: Set<string> = new Set<string>();
  #seen: Map<string, i64> = new Map<string, i64>();
  #pendingDeletes: Map<string, TextDeletion> = new Map<string, TextDeletion>();
  #gcClock: i64 = 0;
  #gcHorizon: Map<string, i64> = new Map<string, i64>();

  constructor(replica: string) {
    this.replica = replica;
  }

  static from(replica: string, state: Ref<TextState>): Text {
    let t = new Text(replica);
    t.resync(state);
    return t;
  }

  get length(): usize {
    let n: usize = 0;
    for (const item of this.#items) if (!item.deleted) n += 1;
    return n;
  }

  // Number of deleted-character tombstones currently retained.
  tombstoneCount(): usize {
    let n: usize = 0;
    for (const item of this.#items) if (item.deleted) n += 1;
    return n;
  }

  // Current causal GC horizon up to which tombstones have been compacted.
  gcHorizon(): GcHorizon {
    return horizonSnapshot(this.#gcClock, this.#gcHorizon);
  }

  // Live character count, tombstone count, total RGA items, and current GC horizon.
  stats(): CrdtStats {
    const total = this.#items.length;
    let tombstones: usize = 0;
    for (const item of this.#items) if (item.deleted) tombstones += 1;
    return {
      live: total - tombstones,
      tombstones,
      total,
      horizon: this.gcHorizon(),
    };
  }

  // Returns true if a non-empty peer's seen clocks lag behind this text's GC horizon,
  // meaning incremental sync is unsafe and the peer must resync from a full snapshot.
  isStale(peerSeen: Ref<SeenClocks>): boolean {
    if (!horizonHasFloor(this.#gcClock, this.#gcHorizon)) return false;
    const map = clockMapOf(peerSeen);
    return seenBehindHorizon(map, this.#gcClock, this.#gcHorizon);
  }

  // Replaces this replica's state with a full snapshot (including its GC horizon), used to
  // recover an offline peer after StaleSyncError.
  resync(this: Mut<this>, snapshot: Ref<TextState>): void {
    this.#clock = snapshot.clock;
    this.#items = [];
    this.#ids = new Set<string>();
    this.#seen = new Map<string, i64>();
    this.#pendingDeletes = new Map<string, TextDeletion>();
    this.#gcClock = 0;
    this.#gcHorizon = new Map<string, i64>();
    for (const item of snapshot.items) {
      if (item.id.clock > this.#clock) this.#clock = item.id.clock;
      this.#ids.add(key(item.id));
      this.#recordSeen(item.id);
      if (item.deletedAt !== null) {
        const ds: Ref<Stamp> = item.deletedAt!;
        if (ds.clock > this.#clock) this.#clock = ds.clock;
        this.#recordSeen(ds);
      }
      this.#items.push(item.clone());
    }
    if (snapshot.gcHorizon !== null) {
      const h: Ref<GcHorizon> = snapshot.gcHorizon!;
      this.#mergeGcHorizon(h);
      for (const e of h.clocks) {
        if (e.clock > (this.#seen.get(e.replica) ?? 0))
          this.#seen.set(e.replica.clone(), e.clock);
      }
    }
  }

  // Drops tombstones causally at or below the requested horizon, safely re-parenting surviving
  // items to their immediately preceding surviving item while preserving any tombstone still
  // referenced by an item not yet covered by the horizon. When options is omitted, compacts up
  // to this replica's own seen clocks.
  compact(
    this: Mut<this>,
    options: Ref<CompactOptions> | null = null,
  ): CompactResult {
    if (options === null) {
      for (const [r, c] of this.#seen) {
        if (c > (this.#gcHorizon.get(r) ?? 0))
          this.#gcHorizon.set(r.clone(), c);
      }
    } else {
      if (options.horizon !== null) {
        const h: Ref<SeenClocks> = options.horizon!;
        for (const e of h.clocks) {
          const seen = this.#seen.get(e.replica) ?? 0;
          const eff = e.clock < seen ? e.clock : seen;
          if (eff > (this.#gcHorizon.get(e.replica) ?? 0))
            this.#gcHorizon.set(e.replica.clone(), eff);
        }
      }
      if (options.beforeClock !== null) {
        const cutoff: i64 = options.beforeClock!;
        const effClock = cutoff < this.#clock ? cutoff : this.#clock;
        if (effClock > this.#gcClock) this.#gcClock = effClock;
        for (const [r, c] of this.#seen) {
          const eff = effClock < c ? effClock : c;
          if (eff > (this.#gcHorizon.get(r) ?? 0))
            this.#gcHorizon.set(r.clone(), eff);
        }
      }
    }
    const removed = this.#sweepTombstones();
    return {
      removed,
      remaining: this.tombstoneCount(),
      horizon: this.gcHorizon(),
    };
  }

  // Compacts tombstones causally at or below the peer-acknowledged horizon.
  gc(this: Mut<this>, horizon: Ref<SeenClocks>): CompactResult {
    return this.compact({ horizon: horizon.clone() });
  }

  // Compacts tombstones with Lamport clock at or below cutoffClock.
  gcBefore(this: Mut<this>, cutoffClock: i64): CompactResult {
    return this.compact({ beforeClock: cutoffClock });
  }

  toString(): string {
    let out = "";
    for (const item of this.#items) if (!item.deleted) out += item.char;
    return out;
  }

  // Inserts text before the code point at index; index may be the length, to append.
  insert(this: Mut<this>, index: usize, text: string): void throws CrdtError {
    const length = this.length;
    if (index > length)
      throw new CrdtError(
        `can't insert at ${index} in text of length ${length}`,
      );
    let after: Stamp = { clock: 0, replica: "" };
    if (index > 0) after = this.#items[this.#visible(index - 1)].id.clone();
    for (const ch of text) {
      this.#clock += 1;
      const id: Stamp = { clock: this.#clock, replica: this.replica.clone() };
      this.#recordSeen(id);
      this.#integrate({ id: id.clone(), after, char: ch, deleted: false });
      after = id;
    }
  }

  // Deletes count code points from index on, stamping each deletion so deltas can carry it.
  delete(
    this: Mut<this>,
    index: usize,
    count: usize = 1,
  ): void throws CrdtError {
    const length = this.length;
    if (index > length || count > length - index)
      throw new CrdtError(
        `can't delete ${count} at ${index} in text of length ${length}`,
      );
    for (let i: usize = 0; i < count; i++) {
      const at = this.#visible(index);
      this.#clock += 1;
      const stamp: Stamp = {
        clock: this.#clock,
        replica: this.replica.clone(),
      };
      this.#recordSeen(stamp);
      this.#items[at].deleted = true;
      this.#items[at].deletedAt = stamp;
    }
  }

  // Adds the characters other has that this doesn't, and its deletions. Other's items are in
  // document order, so each comes after the character it was typed after.
  merge(this: Mut<this>, other: Ref<Text>): void {
    const wasEmpty = this.#seen.size === 0;
    const localFloor = horizonMaxClock(this.#gcClock, this.#gcHorizon);
    if (other.#clock > this.#clock) this.#clock = other.#clock;
    for (const [r, c] of other.#seen) {
      if (c > (this.#seen.get(r) ?? 0)) this.#seen.set(r.clone(), c);
    }
    for (const item of other.#items) {
      this.#recordSeen(item.id);
      if (item.deletedAt !== null) this.#recordSeen(item.deletedAt!);
      if (!this.#ids.has(key(item.id))) {
        if (!wasEmpty && localFloor > 0 && item.id.clock <= localFloor) {
          continue;
        }
        this.#integrate(item.clone());
      } else if (item.deleted) {
        const at = this.#find(item.id);
        this.#markDeleted(at, item.deletedAt);
      }
    }
    for (const [_k, d] of other.#pendingDeletes) {
      if (
        !wasEmpty &&
        !this.#ids.has(key(d.id)) &&
        localFloor > 0 &&
        d.id.clock <= localFloor
      ) {
        if (d.deletedAt !== null) this.#recordSeen(d.deletedAt!);
        continue;
      }
      this.#applyDeletion(d);
    }
    this.#mergeGcHorizonRaw(other.#gcClock, other.#gcHorizon);
    this.#sweepTombstones();
  }

  // Merges other into this text, throwing StaleSyncError if either replica lags behind the
  // other's GC horizon or carries an unseen live item at or below the compacted clock floor.
  mergeChecked(this: Mut<this>, other: Ref<Text>): void throws StaleSyncError {
    if (this.isStale(other.seen())) {
      throw new StaleSyncError(
        "peer state predates local GC horizon; full snapshot resync required",
      );
    }
    if (other.isStale(this.seen())) {
      throw new StaleSyncError(
        "local state predates peer GC horizon; full snapshot resync required",
      );
    }
    const localFloor = horizonMaxClock(this.#gcClock, this.#gcHorizon);
    if (this.#seen.size > 0 && localFloor > 0) {
      for (const item of other.#items) {
        if (item.deleted) continue;
        const k = key(item.id);
        if (!this.#ids.has(k)) {
          if (item.id.clock <= localFloor) {
            throw new StaleSyncError(
              `incoming item '${k}' predates local GC horizon floor ${localFloor}; full snapshot resync required`,
            );
          }
          if (
            item.after.clock !== 0 &&
            !this.#ids.has(key(item.after)) &&
            item.after.clock <= localFloor
          ) {
            throw new StaleSyncError(
              `incoming item '${k}' references compacted parent '${key(item.after)}'; full snapshot resync required`,
            );
          }
        }
      }
    }
    const otherFloor = horizonMaxClock(other.#gcClock, other.#gcHorizon);
    if (other.#seen.size > 0 && otherFloor > 0) {
      for (const item of this.#items) {
        if (item.deleted) continue;
        const k = key(item.id);
        if (!other.#ids.has(k)) {
          if (item.id.clock <= otherFloor) {
            throw new StaleSyncError(
              `local item '${k}' predates peer GC horizon floor ${otherFloor}; full snapshot resync required`,
            );
          }
          if (
            item.after.clock !== 0 &&
            !other.#ids.has(key(item.after)) &&
            item.after.clock <= otherFloor
          ) {
            throw new StaleSyncError(
              `local item '${k}' references compacted parent '${key(item.after)}'; full snapshot resync required`,
            );
          }
        }
      }
    }
    this.merge(other);
  }

  // Non-throwing variant of mergeChecked(), reporting needsFullResync when a peer is stale.
  tryMerge(this: Mut<this>, other: Ref<Text>): SyncResult {
    try {
      const beforeClock = this.#clock;
      const beforeItems = this.#items.length;
      const beforeLen = this.length;
      this.mergeChecked(other);
      const changed =
        this.#clock !== beforeClock ||
        this.#items.length !== beforeItems ||
        this.length !== beforeLen;
      return { changed, needsFullResync: false, reason: "" };
    } catch (e) {
      return { changed: false, needsFullResync: true, reason: e.message };
    }
  }

  state(): TextState {
    let out: TextState = { clock: this.#clock, items: this.#items.clone() };
    if (horizonHasFloor(this.#gcClock, this.#gcHorizon)) {
      out.gcHorizon = this.gcHorizon();
    }
    return out;
  }

  seen(): SeenClocks {
    return { clocks: sortedClocks(this.#seen) };
  }

  // Only the characters and deletions another copy lacks, or all items when since is omitted.
  changes(since: Ref<SeenClocks> | null = null): TextDelta {
    const known = clockMapOf(since);
    let items: TextItem[] = [];
    let deletions: TextDeletion[] = [];
    for (const item of this.#items) {
      const hasItem = item.id.clock <= (known.get(item.id.replica) ?? 0);
      if (!hasItem) {
        items.push(item.clone());
        continue;
      }
      if (!item.deleted) continue;
      if (item.deletedAt === null) {
        // Unstamped deletion loaded from earlier format: send it so peers converge.
        deletions.push({ id: item.id.clone() });
      } else {
        const ds: Ref<Stamp> = item.deletedAt!;
        if (ds.clock > (known.get(ds.replica) ?? 0))
          deletions.push({ id: item.id.clone(), deletedAt: ds.clone() });
      }
    }
    for (const [_k, d] of this.#pendingDeletes) {
      if (d.deletedAt === null) {
        deletions.push({ id: d.id.clone() });
      } else {
        const ds: Ref<Stamp> = d.deletedAt!;
        if (ds.clock > (known.get(ds.replica) ?? 0))
          deletions.push({ id: d.id.clone(), deletedAt: ds.clone() });
      }
    }
    const hasChanges = items.length > 0 || deletions.length > 0;
    const clock = hasChanges ? this.#clock : 0;
    let out: TextDelta = { clock, items, deletions };
    if (horizonHasFloor(this.#gcClock, this.#gcHorizon)) {
      out.gcHorizon = this.gcHorizon();
    }
    return out;
  }

  // Like changes(since), but throws StaleSyncError if since lags behind this text's GC horizon.
  changesChecked(
    since: Ref<SeenClocks> | null = null,
  ): TextDelta throws StaleSyncError {
    if (since !== null && this.isStale(since)) {
      throw new StaleSyncError(
        "peer state predates GC horizon; full snapshot resync required",
      );
    }
    return this.changes(since);
  }

  // Applies a delta, returning true if any character was inserted or newly deleted.
  apply(this: Mut<this>, delta: Ref<TextDelta>): boolean {
    const wasEmpty = this.#seen.size === 0;
    const localFloor = horizonMaxClock(this.#gcClock, this.#gcHorizon);
    let changed = false;
    if (delta.clock > this.#clock) this.#clock = delta.clock;
    for (const item of delta.items) {
      if (item.id.clock > this.#clock) this.#clock = item.id.clock;
      this.#recordSeen(item.id);
      if (item.deletedAt !== null) {
        const ds: Ref<Stamp> = item.deletedAt!;
        if (ds.clock > this.#clock) this.#clock = ds.clock;
        this.#recordSeen(ds);
      }
      if (!this.#ids.has(key(item.id))) {
        if (!wasEmpty && localFloor > 0 && item.id.clock <= localFloor) {
          continue;
        }
        this.#integrate(item.clone());
        changed = true;
      } else if (item.deleted) {
        const at = this.#find(item.id);
        if (this.#markDeleted(at, item.deletedAt)) changed = true;
      }
    }
    for (const d of delta.deletions) {
      if (
        !wasEmpty &&
        !this.#ids.has(key(d.id)) &&
        localFloor > 0 &&
        d.id.clock <= localFloor
      ) {
        if (d.deletedAt !== null) {
          const ds: Ref<Stamp> = d.deletedAt!;
          if (ds.clock > this.#clock) this.#clock = ds.clock;
          this.#recordSeen(ds);
        }
        continue;
      }
      if (this.#applyDeletion(d)) changed = true;
    }
    if (delta.gcHorizon !== null) {
      const h: Ref<GcHorizon> = delta.gcHorizon!;
      this.#mergeGcHorizon(h);
      for (const e of h.clocks) {
        if (e.clock > (this.#seen.get(e.replica) ?? 0))
          this.#seen.set(e.replica.clone(), e.clock);
      }
      this.#sweepTombstones();
    }
    return changed;
  }

  // Applies a delta, throwing StaleSyncError without mutating if an unseen item is at or below
  // this text's GC horizon clock floor, references a compacted parent tombstone, or this
  // non-empty text predates the delta's GC horizon.
  applyChecked(
    this: Mut<this>,
    delta: Ref<TextDelta>,
  ): boolean throws StaleSyncError {
    if (
      delta.gcHorizon !== null &&
      this.#seen.size > 0 &&
      seenBehindGcHorizon(this.#seen, delta.gcHorizon!)
    ) {
      throw new StaleSyncError(
        "local state predates incoming GC horizon; full snapshot resync required",
      );
    }
    const localFloor = horizonMaxClock(this.#gcClock, this.#gcHorizon);
    if (this.#seen.size > 0 && localFloor > 0) {
      let incomingIds = new Set<string>();
      for (const item of delta.items) {
        const k = key(item.id);
        if (!this.#ids.has(k)) {
          if (item.id.clock <= localFloor) {
            throw new StaleSyncError(
              `incoming item '${k}' predates GC horizon floor ${localFloor}; full snapshot resync required`,
            );
          }
          if (item.after.clock !== 0) {
            const ak = key(item.after);
            if (
              !this.#ids.has(ak) &&
              !incomingIds.has(ak) &&
              item.after.clock <= localFloor
            ) {
              throw new StaleSyncError(
                `incoming item '${k}' references compacted parent '${ak}'; full snapshot resync required`,
              );
            }
          }
        }
        incomingIds.add(k);
      }
    }
    return this.apply(delta);
  }

  // Non-throwing variant of applyChecked(), reporting needsFullResync when a delta is stale.
  tryApply(this: Mut<this>, delta: Ref<TextDelta>): SyncResult {
    try {
      const changed = this.applyChecked(delta);
      return { changed, needsFullResync: false, reason: "" };
    } catch (e) {
      return { changed: false, needsFullResync: true, reason: e.message };
    }
  }

  #recordSeen(this: Mut<this>, stamp: Ref<Stamp>): void {
    if (stamp.clock > (this.#seen.get(stamp.replica) ?? 0))
      this.#seen.set(stamp.replica.clone(), stamp.clock);
  }

  #mergeGcHorizon(this: Mut<this>, horizon: Ref<GcHorizon>): void {
    if (horizon.clock > this.#gcClock) this.#gcClock = horizon.clock;
    for (const e of horizon.clocks) {
      if (e.clock > (this.#gcHorizon.get(e.replica) ?? 0))
        this.#gcHorizon.set(e.replica.clone(), e.clock);
    }
  }

  #mergeGcHorizonRaw(
    this: Mut<this>,
    gcClock: i64,
    gcHorizon: Ref<Map<string, i64>>,
  ): void {
    if (gcClock > this.#gcClock) this.#gcClock = gcClock;
    for (const [r, c] of gcHorizon) {
      if (c > (this.#gcHorizon.get(r) ?? 0)) this.#gcHorizon.set(r.clone(), c);
    }
  }

  #sweepTombstones(this: Mut<this>): usize {
    if (!horizonHasFloor(this.#gcClock, this.#gcHorizon)) return 0;
    let indexMap = new Map<string, usize>();
    let droppable: boolean[] = [];
    for (let i: usize = 0; i < this.#items.length; i++) {
      const item: Ref<TextItem> = this.#items[i];
      indexMap.set(key(item.id), i);
      if (!item.deleted) {
        droppable.push(false);
      } else {
        const idCov = stampCoveredByHorizon(
          item.id,
          this.#gcClock,
          this.#gcHorizon,
        );
        const delCov =
          item.deletedAt === null
            ? idCov
            : stampCoveredByHorizon(
                item.deletedAt!,
                this.#gcClock,
                this.#gcHorizon,
              );
        droppable.push(idCov && delCov);
      }
    }
    // Preserve any tombstone still referenced as `after` by an item not yet covered by the horizon.
    for (let i: usize = 0; i < this.#items.length; i++) {
      const item: Ref<TextItem> = this.#items[i];
      if (item.after.clock === 0) continue;
      if (!stampCoveredByHorizon(item.id, this.#gcClock, this.#gcHorizon)) {
        const p = indexMap.get(key(item.after));
        if (p !== undefined) droppable[p] = false;
      }
    }
    let kept: TextItem[] = [];
    let newIds = new Set<string>();
    let lastKept: Stamp = { clock: 0, replica: "" };
    let removed: usize = 0;
    for (let i: usize = 0; i < this.#items.length; i++) {
      if (droppable[i]) {
        removed += 1;
        continue;
      }
      let item = this.#items[i].clone();
      if (item.after.clock !== 0 && !newIds.has(key(item.after))) {
        item.after = lastKept.clone();
      }
      lastKept = item.id.clone();
      newIds.add(key(item.id));
      kept.push(item);
    }
    this.#items = kept;
    this.#ids = newIds;
    let dropPending: string[] = [];
    for (const [k, d] of this.#pendingDeletes) {
      const idCov = stampCoveredByHorizon(d.id, this.#gcClock, this.#gcHorizon);
      const delCov =
        d.deletedAt === null
          ? idCov
          : stampCoveredByHorizon(d.deletedAt!, this.#gcClock, this.#gcHorizon);
      if (idCov && delCov) dropPending.push(k.clone());
    }
    for (const k of dropPending) this.#pendingDeletes.delete(k);
    return removed;
  }

  #markDeleted(this: Mut<this>, at: usize, stamp: Ref<Stamp | null>): boolean {
    const wasDeleted = this.#items[at].deleted;
    this.#items[at].deleted = true;
    if (stamp !== null) {
      const s: Ref<Stamp> = stamp!;
      const cur: Ref<Stamp | null> = this.#items[at].deletedAt;
      if (cur === null || later(s, cur!)) this.#items[at].deletedAt = s.clone();
    }
    return !wasDeleted;
  }

  #applyDeletion(this: Mut<this>, d: Ref<TextDeletion>): boolean {
    if (d.deletedAt !== null) {
      const ds: Ref<Stamp> = d.deletedAt!;
      if (ds.clock > this.#clock) this.#clock = ds.clock;
      this.#recordSeen(ds);
    }
    const k = key(d.id);
    if (this.#ids.has(k)) {
      const at = this.#find(d.id);
      return this.#markDeleted(at, d.deletedAt);
    }
    const prev = this.#pendingDeletes.get(k);
    if (prev === undefined) {
      this.#pendingDeletes.set(k, d.clone());
    } else if (d.deletedAt !== null) {
      const ds: Ref<Stamp> = d.deletedAt!;
      if (prev.deletedAt === null || later(ds, prev.deletedAt!))
        this.#pendingDeletes.set(k, d.clone());
    }
    return false;
  }

  // The array index of the visible code point at index, which must exist.
  #visible(index: usize): usize {
    let seen: usize = 0;
    for (let i: usize = 0; i < this.#items.length; i++) {
      if (this.#items[i].deleted) continue;
      if (seen === index) return i;
      seen += 1;
    }
    return this.#items.length;
  }

  #find(id: Ref<Stamp>): usize {
    for (let i: usize = 0; i < this.#items.length; i++) {
      const it: Ref<Stamp> = this.#items[i].id;
      if (it.clock === id.clock && it.replica === id.replica) return i;
    }
    return this.#items.length;
  }

  // Places item just after the character it was typed after, past any typed after that one at
  // once with a later id, and their own followers, whose clocks are later still.
  #integrate(this: Mut<this>, item: TextItem): void {
    let entry = item;
    const k = key(entry.id);
    const pending = this.#pendingDeletes.get(k);
    if (pending !== undefined) {
      entry.deleted = true;
      if (pending.deletedAt !== null) {
        const ps: Ref<Stamp> = pending.deletedAt!;
        if (entry.deletedAt === null || later(ps, entry.deletedAt!))
          entry.deletedAt = ps.clone();
      }
      this.#pendingDeletes.delete(k);
    }
    let at: usize = 0;
    if (entry.after.clock !== 0) {
      const found = this.#find(entry.after);
      at = found < this.#items.length ? found + 1 : this.#items.length;
    }
    while (at < this.#items.length && later(this.#items[at].id, entry.id))
      at += 1;
    this.#ids.add(k);
    this.#items.splice(at as i64, 0, entry);
  }
}

// --- Typed documents ---

// What one field of a document has seen: counts for a counter, clocks for a map or text.
export type FieldSeen =
  | { kind: "gcounter"; counts: ReplicaCount[] }
  | { kind: "pncounter"; up: ReplicaCount[]; down: ReplicaCount[] }
  | { kind: "lwwmap"; clocks: ReplicaClock[] }
  | { kind: "text"; clocks: ReplicaClock[] };

// What a document has seen across its fields, keyed by field name.
export type DocSeen = {
  fields: Map<string, FieldSeen>;
};

// The changes to one field of a document since another copy's seen state.
export type FieldChange =
  | { kind: "gcounter"; delta: CounterState }
  | { kind: "pncounter"; delta: PNCounterState }
  | { kind: "text"; delta: TextDelta }
  | { kind: "lwwmap"; json: string };

// Only the fields that changed since another copy's seen state.
export type DocDelta = {
  fields: Map<string, FieldChange>;
};

// The full state of one field of a document.
export type FieldState =
  | { kind: "gcounter"; state: CounterState }
  | { kind: "pncounter"; state: PNCounterState }
  | { kind: "text"; state: TextState }
  | { kind: "lwwmap"; json: string };

// The full state of every field in a document.
export type DocState = {
  fields: Map<string, FieldState>;
};

// An empty seen summary, for a brand-new copy asking for a document's whole state.
export function emptyDocSeen(): DocSeen {
  return { fields: new Map<string, FieldSeen>() };
}

// The common shape every @document class implements, so sync transports can work with any document.
export interface SyncDocument {
  readonly replica: string;
  seen(): DocSeen;
  changes(since?: Ref<DocSeen> | null): DocDelta throws CrdtError;
  apply(delta: Ref<DocDelta>): boolean throws CrdtError | JsonError;
  state(): DocState;
}

function __docSeenGCounter(c: Ref<GCounter>): FieldSeen {
  return { kind: "gcounter", counts: c.seen().counts };
}

function __docSeenPNCounter(c: Ref<PNCounter>): FieldSeen {
  const s = c.seen();
  return { kind: "pncounter", up: s.up.counts, down: s.down.counts };
}

function __docSeenLWWMap<V>(m: Ref<LWWMap<V>>): FieldSeen {
  return { kind: "lwwmap", clocks: m.seen().clocks };
}

function __docSeenText(t: Ref<Text>): FieldSeen {
  return { kind: "text", clocks: t.seen().clocks };
}

function __docChangesGCounter(
  name: string,
  c: Ref<GCounter>,
  since: Ref<DocSeen> | null,
  out: Mut<Map<string, FieldChange>>,
): void throws CrdtError {
  let delta: CounterState;
  if (since === null) {
    delta = c.changes();
  } else {
    const f = since.fields.get(name);
    if (f === undefined) {
      delta = c.changes();
    } else if (f.kind !== "gcounter") {
      throw new CrdtError(
        `field '${name}' expects gcounter seen state, got ${f.kind}`,
      );
    } else {
      delta = c.changes({ counts: f.counts.clone() });
    }
  }
  if (delta.counts.length > 0) out.set(name, { kind: "gcounter", delta });
}

function __docChangesPNCounter(
  name: string,
  c: Ref<PNCounter>,
  since: Ref<DocSeen> | null,
  out: Mut<Map<string, FieldChange>>,
): void throws CrdtError {
  let delta: PNCounterState;
  if (since === null) {
    delta = c.changes();
  } else {
    const f = since.fields.get(name);
    if (f === undefined) {
      delta = c.changes();
    } else if (f.kind !== "pncounter") {
      throw new CrdtError(
        `field '${name}' expects pncounter seen state, got ${f.kind}`,
      );
    } else {
      delta = c.changes({
        up: { counts: f.up.clone() },
        down: { counts: f.down.clone() },
      });
    }
  }
  if (delta.up.counts.length > 0 || delta.down.counts.length > 0)
    out.set(name, { kind: "pncounter", delta });
}

function __docChangesLWWMap<V>(
  name: string,
  m: Ref<LWWMap<V>>,
  since: Ref<DocSeen> | null,
  out: Mut<Map<string, FieldChange>>,
): void throws CrdtError {
  let delta: LWWMapState<V>;
  if (since === null) {
    delta = m.changes();
  } else {
    const f = since.fields.get(name);
    if (f === undefined) {
      delta = m.changes();
    } else if (f.kind !== "lwwmap") {
      throw new CrdtError(
        `field '${name}' expects lwwmap seen state, got ${f.kind}`,
      );
    } else {
      try {
        delta = m.changesChecked({ clocks: f.clocks.clone() });
      } catch (e) {
        let err = new CrdtError(e.message);
        err.name = "StaleSyncError";
        throw err;
      }
    }
  }
  if (delta.entries.length > 0 || delta.removed.length > 0)
    out.set(name, { kind: "lwwmap", json: JSON.stringify(delta) });
}

function __docChangesText(
  name: string,
  t: Ref<Text>,
  since: Ref<DocSeen> | null,
  out: Mut<Map<string, FieldChange>>,
): void throws CrdtError {
  let delta: TextDelta;
  if (since === null) {
    delta = t.changes();
  } else {
    const f = since.fields.get(name);
    if (f === undefined) {
      delta = t.changes();
    } else if (f.kind !== "text") {
      throw new CrdtError(
        `field '${name}' expects text seen state, got ${f.kind}`,
      );
    } else {
      try {
        delta = t.changesChecked({ clocks: f.clocks.clone() });
      } catch (e) {
        let err = new CrdtError(e.message);
        err.name = "StaleSyncError";
        throw err;
      }
    }
  }
  if (delta.items.length > 0 || delta.deletions.length > 0)
    out.set(name, { kind: "text", delta });
}

function __docApplyGCounter(
  name: string,
  c: Mut<GCounter>,
  change: Ref<FieldChange>,
): boolean throws CrdtError {
  if (change.kind !== "gcounter")
    throw new CrdtError(
      `field '${name}' expects gcounter change, got ${change.kind}`,
    );
  return c.apply(change.delta);
}

function __docApplyPNCounter(
  name: string,
  c: Mut<PNCounter>,
  change: Ref<FieldChange>,
): boolean throws CrdtError {
  if (change.kind !== "pncounter")
    throw new CrdtError(
      `field '${name}' expects pncounter change, got ${change.kind}`,
    );
  return c.apply(change.delta);
}

function __docApplyLWWMap<V>(
  name: string,
  m: Mut<LWWMap<V>>,
  change: Ref<FieldChange>,
): boolean throws CrdtError | JsonError {
  if (change.kind !== "lwwmap")
    throw new CrdtError(
      `field '${name}' expects lwwmap change, got ${change.kind}`,
    );
  const parsed = JSON.parse<LWWMapState<V>>(change.json);
  try {
    return m.applyChecked(parsed);
  } catch (e) {
    let err = new CrdtError(e.message);
    err.name = "StaleSyncError";
    throw err;
  }
}

function __docApplyText(
  name: string,
  t: Mut<Text>,
  change: Ref<FieldChange>,
): boolean throws CrdtError {
  if (change.kind !== "text")
    throw new CrdtError(
      `field '${name}' expects text change, got ${change.kind}`,
    );
  try {
    return t.applyChecked(change.delta);
  } catch (e) {
    let err = new CrdtError(e.message);
    err.name = "StaleSyncError";
    throw err;
  }
}

function __docStateGCounter(c: Ref<GCounter>): FieldState {
  return { kind: "gcounter", state: c.state() };
}

function __docStatePNCounter(c: Ref<PNCounter>): FieldState {
  return { kind: "pncounter", state: c.state() };
}

function __docStateLWWMap<V>(m: Ref<LWWMap<V>>): FieldState {
  return { kind: "lwwmap", json: JSON.stringify(m.state()) };
}

function __docStateText(t: Ref<Text>): FieldState {
  return { kind: "text", state: t.state() };
}

function __docFromGCounter(
  name: string,
  replica: string,
  state: Ref<DocState>,
): GCounter throws CrdtError {
  const f = state.fields.get(name);
  if (f === undefined)
    throw new CrdtError(`document state is missing field '${name}'`);
  if (f.kind !== "gcounter")
    throw new CrdtError(
      `field '${name}' expects gcounter state, got ${f.kind}`,
    );
  return GCounter.from(replica, f.state);
}

function __docFromPNCounter(
  name: string,
  replica: string,
  state: Ref<DocState>,
): PNCounter throws CrdtError {
  const f = state.fields.get(name);
  if (f === undefined)
    throw new CrdtError(`document state is missing field '${name}'`);
  if (f.kind !== "pncounter")
    throw new CrdtError(
      `field '${name}' expects pncounter state, got ${f.kind}`,
    );
  return PNCounter.from(replica, f.state);
}

function __docFromLWWMap<V>(
  name: string,
  replica: string,
  state: Ref<DocState>,
): LWWMap<V> throws CrdtError | JsonError {
  const f = state.fields.get(name);
  if (f === undefined)
    throw new CrdtError(`document state is missing field '${name}'`);
  if (f.kind !== "lwwmap")
    throw new CrdtError(`field '${name}' expects lwwmap state, got ${f.kind}`);
  const parsed = JSON.parse<LWWMapState<V>>(f.json);
  return LWWMap.from<V>(replica, parsed);
}

function __docFromText(
  name: string,
  replica: string,
  state: Ref<DocState>,
): Text throws CrdtError {
  const f = state.fields.get(name);
  if (f === undefined)
    throw new CrdtError(`document state is missing field '${name}'`);
  if (f.kind !== "text")
    throw new CrdtError(`field '${name}' expects text state, got ${f.kind}`);
  return Text.from(replica, f.state);
}

function __docCheckSeenKnown(
  docName: string,
  known: Ref<string[]>,
  since: Ref<DocSeen> | null,
): void throws CrdtError {
  if (since === null) return;
  for (const [k, _v] of since.fields) {
    if (!known.includes(k))
      throw new CrdtError(`unknown field '${k}' in document '${docName}'`);
  }
}

function __docCheckStateKnown(
  docName: string,
  known: Ref<string[]>,
  state: Ref<DocState>,
): void throws CrdtError {
  for (const [k, _v] of state.fields) {
    if (!known.includes(k))
      throw new CrdtError(`unknown field '${k}' in document '${docName}'`);
  }
}

function __docCheckDeltaKnown(
  docName: string,
  known: Ref<string[]>,
  kinds: Ref<string[]>,
  delta: Ref<DocDelta>,
): void throws CrdtError {
  for (const [k, ch] of delta.fields) {
    let idx: i64 = -1;
    for (let i: usize = 0; i < known.length; i++) {
      if (known[i]! === k) {
        idx = i as i64;
        break;
      }
    }
    if (idx < 0)
      throw new CrdtError(`unknown field '${k}' in document '${docName}'`);
    const expected = kinds[idx as usize]!;
    if (ch.kind !== expected)
      throw new CrdtError(
        `field '${k}' expects ${expected} change, got ${ch.kind}`,
      );
  }
}

// --- @document macro ---

type DocFieldSpec = {
  name: string;
  kind: "gcounter" | "pncounter" | "lwwmap" | "text";
  type: AstType;
  valueType: AstType | null;
};

function docStr(value: string): AstExpr {
  return { kind: "string", value, start: 0, end: 0 };
}

function docFieldKind(
  t: Ref<AstType>,
  fieldName: string,
): {
  kind: "gcounter" | "pncounter" | "lwwmap" | "text";
  valueType: AstType | null;
} {
  assert(
    t.kind === "ref",
    `'${fieldName}' must be GCounter, PNCounter, LWWMap<V>, or Text`,
  );
  if (t.kind !== "ref") return { kind: "text", valueType: null };
  if (t.name === "GCounter") {
    assert(
      t.args.length === 0,
      `'${fieldName}': GCounter takes no type arguments`,
    );
    return { kind: "gcounter", valueType: null };
  }
  if (t.name === "PNCounter") {
    assert(
      t.args.length === 0,
      `'${fieldName}': PNCounter takes no type arguments`,
    );
    return { kind: "pncounter", valueType: null };
  }
  if (t.name === "Text") {
    assert(t.args.length === 0, `'${fieldName}': Text takes no type arguments`);
    return { kind: "text", valueType: null };
  }
  if (t.name === "LWWMap") {
    assert(
      t.args.length === 1,
      `'${fieldName}': LWWMap needs one value type argument, as in LWWMap<string>`,
    );
    return { kind: "lwwmap", valueType: t.args[0]!.clone() };
  }
  assert(
    false,
    `'${fieldName}' has type '${t.name}'; a @document field must be GCounter, PNCounter, LWWMap<V>, or Text`,
  );
  return { kind: "text", valueType: null };
}

function docNewExpr(spec: Ref<DocFieldSpec>, rep: AstExpr): AstExpr {
  if (spec.kind === "lwwmap") {
    let e = quote`new LWWMap(${rep})`;
    if (e.kind === "new") e.typeArgs = [spec.valueType!.clone()];
    return e;
  }
  if (spec.kind === "gcounter") return quote`new GCounter(${rep})`;
  if (spec.kind === "pncounter") return quote`new PNCounter(${rep})`;
  return quote`new Text(${rep})`;
}

function docReservedMember(name: string): boolean {
  return (
    name === "replica" ||
    name === "seen" ||
    name === "changes" ||
    name === "apply" ||
    name === "merge" ||
    name === "state" ||
    name === "from"
  );
}

// @document: turns a class, type alias of an object type, or interface of CRDT fields
// (GCounter, PNCounter, LWWMap<V>, Text) into a typed document with seen(), changes(since?),
// apply(delta), merge(other), state(), and static from(replica, state).
export macro function document(input: AstStmt): AstStmt {
  let docName = "";
  let specs: DocFieldSpec[] = [];
  let extraMembers: AstClassMember[] = [];
  let docComment: string | null = null;
  let start: i64 = input.start;
  let end: i64 = input.end;

  if (input.kind === "class") {
    assert(input.name !== null, "'@document' needs a named class");
    if (input.name === null) return input;
    assert(
      !input.abstract,
      "'@document' cannot be applied to an abstract class",
    );
    assert(
      input.typeParams.length === 0,
      "'@document' classes cannot be generic",
    );
    assert(
      input.extends === null,
      "'@document' classes cannot extend another class",
    );
    assert(
      input.implements.length === 0,
      "'@document' classes cannot have an implements clause",
    );
    docName = input.name;
    if (input.doc !== null) docComment = input.doc;
    for (const m of input.members) {
      if (m.kind === "field") {
        assert(
          typeof m.name === "string",
          "'@document' fields must have simple names",
        );
        if (typeof m.name !== "string") continue;
        assert(
          !docReservedMember(m.name),
          `'${m.name}' is reserved by '@document'`,
        );
        assert(
          m.modifiers.length === 0,
          `'${m.name}': @document fields are public instance fields without modifiers`,
        );
        assert(
          !m.optional,
          `'${m.name}': @document fields are fixed and cannot be optional`,
        );
        assert(
          m.type !== null,
          `'${m.name}' needs a written CRDT type for '@document'`,
        );
        if (m.type === null) continue;
        const info = docFieldKind(m.type, m.name);
        specs.push({
          name: m.name,
          kind: info.kind,
          type: m.type.clone(),
          valueType: info.valueType,
        });
      } else if (m.kind === "constructor") {
        assert(
          false,
          "'@document' generates its own constructor(replica: string)",
        );
      } else {
        if (m.kind === "method" || m.kind === "get" || m.kind === "set") {
          const mname = m.name.clone();
          if (typeof mname === "string") {
            assert(
              !docReservedMember(mname),
              `'${mname}' collides with a member generated by '@document'`,
            );
          }
        }
        extraMembers.push(m.clone());
      }
    }
  } else if (input.kind === "typeAlias") {
    assert(
      input.typeParams.length === 0,
      "'@document' type aliases cannot be generic",
    );
    docName = input.name;
    if (input.doc !== null) docComment = input.doc;
    assert(
      input.type.kind === "object",
      "'@document' on a type alias needs an object type of CRDT fields",
    );
    if (input.type.kind !== "object") return input;
    for (const m of input.type.members) {
      assert(
        m.kind === "property",
        "'@document' type aliases may only hold named CRDT fields",
      );
      if (m.kind !== "property") continue;
      assert(
        typeof m.name === "string",
        "'@document' fields must have simple names",
      );
      if (typeof m.name !== "string") continue;
      assert(
        !docReservedMember(m.name),
        `'${m.name}' is reserved by '@document'`,
      );
      assert(
        !m.optional,
        `'${m.name}': @document fields are fixed and cannot be optional`,
      );
      assert(
        m.type !== null,
        `'${m.name}' needs a written CRDT type for '@document'`,
      );
      if (m.type === null) continue;
      const info = docFieldKind(m.type, m.name);
      specs.push({
        name: m.name,
        kind: info.kind,
        type: m.type.clone(),
        valueType: info.valueType,
      });
    }
  } else if (input.kind === "interface") {
    assert(
      input.typeParams.length === 0,
      "'@document' interfaces cannot be generic",
    );
    assert(
      input.extends.length === 0,
      "'@document' interfaces cannot extend another interface",
    );
    docName = input.name;
    if (input.doc !== null) docComment = input.doc;
    for (const m of input.members) {
      assert(
        m.kind === "property",
        "'@document' interfaces may only hold named CRDT fields",
      );
      if (m.kind !== "property") continue;
      assert(
        typeof m.name === "string",
        "'@document' fields must have simple names",
      );
      if (typeof m.name !== "string") continue;
      assert(
        !docReservedMember(m.name),
        `'${m.name}' is reserved by '@document'`,
      );
      assert(
        !m.optional,
        `'${m.name}': @document fields are fixed and cannot be optional`,
      );
      assert(
        m.type !== null,
        `'${m.name}' needs a written CRDT type for '@document'`,
      );
      if (m.type === null) continue;
      const info = docFieldKind(m.type, m.name);
      specs.push({
        name: m.name,
        kind: info.kind,
        type: m.type.clone(),
        valueType: info.valueType,
      });
    }
  } else {
    assert(
      false,
      "'@document' applies to a class, type alias, or interface of CRDT fields",
    );
    return input;
  }

  let knownNamesExprs: (AstExpr | null)[] = [];
  let knownKindsExprs: (AstExpr | null)[] = [];
  let ctorStmts: AstStmt[] = [
    quote`this.replica = ${ident("replica")}.clone();`,
  ];
  let seenStmts: AstStmt[] = [
    quote`let ${ident("crdtFields")} = new Map<string, FieldSeen>();`,
  ];
  let changesStmts: AstStmt[] = [];
  let applyChecks: AstStmt[] = [];
  let mergeStmts: AstStmt[] = [];
  let stateStmts: AstStmt[] = [
    quote`let ${ident("crdtFields")} = new Map<string, FieldState>();`,
  ];
  let fromStmts: AstStmt[] = [];

  for (const spec of specs) {
    const f = ident(spec.name);
    const nameLit = docStr(spec.name);
    knownNamesExprs.push(nameLit.clone());
    knownKindsExprs.push(docStr(spec.kind));

    const initExpr = docNewExpr(spec, quote`${ident("replica")}.clone()`);
    ctorStmts.push(quote`this.${f.clone()} = ${initExpr};`);

    mergeStmts.push(
      quote`this.${f.clone()}.merge(${ident("other")}.${f.clone()});`,
    );

    if (spec.kind === "gcounter") {
      seenStmts.push(
        quote`${ident("crdtFields")}.set(${nameLit.clone()}, __docSeenGCounter(this.${f.clone()}));`,
      );
      changesStmts.push(
        quote`__docChangesGCounter(${nameLit.clone()}, this.${f.clone()}, ${ident("since")}, ${ident("crdtOut")});`,
      );
      applyChecks.push(
        quote`if (${ident("crdtKey")} === ${nameLit.clone()}) { if (__docApplyGCounter(${nameLit.clone()}, this.${f.clone()}, ${ident("crdtCh")})) ${ident("crdtChanged")} = true; continue; }`,
      );
      stateStmts.push(
        quote`${ident("crdtFields")}.set(${nameLit.clone()}, __docStateGCounter(this.${f.clone()}));`,
      );
      fromStmts.push(
        quote`${ident("crdtDoc")}.${f.clone()} = __docFromGCounter(${nameLit.clone()}, ${ident("replica")}.clone(), ${ident("state")});`,
      );
    } else if (spec.kind === "pncounter") {
      seenStmts.push(
        quote`${ident("crdtFields")}.set(${nameLit.clone()}, __docSeenPNCounter(this.${f.clone()}));`,
      );
      changesStmts.push(
        quote`__docChangesPNCounter(${nameLit.clone()}, this.${f.clone()}, ${ident("since")}, ${ident("crdtOut")});`,
      );
      applyChecks.push(
        quote`if (${ident("crdtKey")} === ${nameLit.clone()}) { if (__docApplyPNCounter(${nameLit.clone()}, this.${f.clone()}, ${ident("crdtCh")})) ${ident("crdtChanged")} = true; continue; }`,
      );
      stateStmts.push(
        quote`${ident("crdtFields")}.set(${nameLit.clone()}, __docStatePNCounter(this.${f.clone()}));`,
      );
      fromStmts.push(
        quote`${ident("crdtDoc")}.${f.clone()} = __docFromPNCounter(${nameLit.clone()}, ${ident("replica")}.clone(), ${ident("state")});`,
      );
    } else if (spec.kind === "text") {
      seenStmts.push(
        quote`${ident("crdtFields")}.set(${nameLit.clone()}, __docSeenText(this.${f.clone()}));`,
      );
      changesStmts.push(
        quote`__docChangesText(${nameLit.clone()}, this.${f.clone()}, ${ident("since")}, ${ident("crdtOut")});`,
      );
      applyChecks.push(
        quote`if (${ident("crdtKey")} === ${nameLit.clone()}) { if (__docApplyText(${nameLit.clone()}, this.${f.clone()}, ${ident("crdtCh")})) ${ident("crdtChanged")} = true; continue; }`,
      );
      stateStmts.push(
        quote`${ident("crdtFields")}.set(${nameLit.clone()}, __docStateText(this.${f.clone()}));`,
      );
      fromStmts.push(
        quote`${ident("crdtDoc")}.${f.clone()} = __docFromText(${nameLit.clone()}, ${ident("replica")}.clone(), ${ident("state")});`,
      );
    } else {
      const vt = spec.valueType!.clone();
      seenStmts.push(
        quote`${ident("crdtFields")}.set(${nameLit.clone()}, __docSeenLWWMap(this.${f.clone()}));`,
      );
      changesStmts.push(
        quote`__docChangesLWWMap(${nameLit.clone()}, this.${f.clone()}, ${ident("since")}, ${ident("crdtOut")});`,
      );
      let applyCall = quote`__docApplyLWWMap(${nameLit.clone()}, this.${f.clone()}, ${ident("crdtCh")})`;
      if (applyCall.kind === "call") applyCall.typeArgs = [vt.clone()];
      applyChecks.push(
        quote`if (${ident("crdtKey")} === ${nameLit.clone()}) { if (${applyCall}) ${ident("crdtChanged")} = true; continue; }`,
      );
      stateStmts.push(
        quote`${ident("crdtFields")}.set(${nameLit.clone()}, __docStateLWWMap(this.${f.clone()}));`,
      );
      let fromCall = quote`__docFromLWWMap(${nameLit.clone()}, ${ident("replica")}.clone(), ${ident("state")})`;
      if (fromCall.kind === "call") fromCall.typeArgs = [vt];
      fromStmts.push(quote`${ident("crdtDoc")}.${f.clone()} = ${fromCall};`);
    }
  }

  seenStmts.push(quote`return { fields: ${ident("crdtFields")} };`);
  stateStmts.push(quote`return { fields: ${ident("crdtFields")} };`);

  let knownArr = quote`[]`;
  if (knownArr.kind === "array") {
    for (const e of knownNamesExprs) knownArr.elements.push(e.clone());
  }
  let kindsArr = quote`[]`;
  if (kindsArr.kind === "array") {
    for (const e of knownKindsExprs) kindsArr.elements.push(e.clone());
  }
  const docNameLit = docStr(docName);

  let fullChangesStmts: AstStmt[] = [
    quote`const ${ident("crdtKnown")}: string[] = ${knownArr.clone()};`,
    quote`__docCheckSeenKnown(${docNameLit.clone()}, ${ident("crdtKnown")}, ${ident("since")});`,
    quote`let ${ident("crdtOut")} = new Map<string, FieldChange>();`,
  ];
  for (const s of changesStmts) fullChangesStmts.push(s.clone());
  fullChangesStmts.push(quote`return { fields: ${ident("crdtOut")} };`);

  const self = ident(docName);
  const selfType: AstType = {
    kind: "ref",
    name: docName,
    args: [],
    start: 0,
    end: 0,
  };

  let fullFromStmts: AstStmt[] = [
    quote`const ${ident("crdtKnown")}: string[] = ${knownArr.clone()};`,
    quote`__docCheckStateKnown(${docNameLit.clone()}, ${ident("crdtKnown")}, ${ident("state")});`,
    quote`let ${ident("crdtDoc")} = new ${self.clone()}(${ident("replica")}.clone());`,
  ];
  for (const s of fromStmts) fullFromStmts.push(s.clone());
  fullFromStmts.push(quote`return ${ident("crdtDoc")};`);

  let members: AstClassMember[] = [];
  for (const spec of specs) {
    const fHolder = quote`class X { f: string; }`;
    if (fHolder.kind === "class" && fHolder.members.length > 0) {
      let fm = fHolder.members[0]!.clone();
      if (fm.kind === "field") {
        fm.name = spec.name;
        fm.type = spec.type.clone();
      }
      members.push(fm);
    }
  }
  for (const m of extraMembers) members.push(m.clone());

  const template = quote`class X {
    readonly replica: string;
    constructor(${ident("replica")}: string) {}
    seen(this: Ref<this>): DocSeen {
      return emptyDocSeen();
    }
    changes(this: Ref<this>, ${ident("since")}: Ref<DocSeen> | null = null): DocDelta throws CrdtError {
      return { fields: new Map<string, FieldChange>() };
    }
    apply(this: Mut<this>, ${ident("delta")}: Ref<DocDelta>): boolean throws CrdtError | JsonError {
      const ${ident("crdtKnown")}: string[] = ${knownArr};
      const ${ident("crdtKinds")}: string[] = ${kindsArr};
      __docCheckDeltaKnown(${docNameLit.clone()}, ${ident("crdtKnown")}, ${ident("crdtKinds")}, ${ident("delta")});
      let ${ident("crdtChanged")} = false;
      for (const [${ident("crdtKey")}, ${ident("crdtCh")}] of ${ident("delta")}.fields) {
        throw new CrdtError("unknown field '" + ${ident("crdtKey")} + "' in document '" + ${docNameLit} + "'");
      }
      return ${ident("crdtChanged")};
    }
    merge(this: Mut<this>, ${ident("other")}: Ref<${selfType.clone()}>): void {}
    state(this: Ref<this>): DocState {
      return { fields: new Map<string, FieldState>() };
    }
    static from(${ident("replica")}: string, ${ident("state")}: Ref<DocState>): ${selfType} throws CrdtError | JsonError {
      return new ${self}(${ident("replica")});
    }
  }`;

  if (template.kind === "class") {
    for (const member of template.members) {
      let made = member.clone();
      if (made.kind === "constructor") {
        made.body = ctorStmts.clone();
      } else if (made.kind === "method" && typeof made.name === "string") {
        if (made.name === "seen") {
          made.body = seenStmts.clone();
        } else if (made.name === "changes") {
          made.body = fullChangesStmts.clone();
        } else if (made.name === "apply" && made.body !== null) {
          let body = made.body.clone();
          let loop = body[4].clone();
          if (loop.kind === "forOf") {
            let inner: AstStmt[] = [];
            for (const s of applyChecks) inner.push(s.clone());
            inner.push(loop.body[0].clone());
            loop.body = inner;
          }
          body[4] = loop;
          made.body = body;
        } else if (made.name === "merge") {
          made.body = mergeStmts.clone();
        } else if (made.name === "state") {
          made.body = stateStmts.clone();
        } else if (made.name === "from") {
          made.body = fullFromStmts.clone();
        }
      }
      members.push(made);
    }
  }

  let out: AstStmt = {
    kind: "class",
    name: docName,
    abstract: false,
    decorators: [],
    typeParams: [],
    extends: null,
    implements: [],
    members,
    start,
    end,
  };
  if (out.kind === "class" && docComment !== null) out.doc = docComment;
  return out;
}

// --- WebSocket document sync ---

// Access level returned by a sync server's authorize callback.
export type SyncAccess = "none" | "read" | "write";

// Connection lifecycle state of a SyncClient.
export type SyncStatus = "connecting" | "connected" | "reconnecting" | "closed";

// Authorization callback required by SyncServer: runs before upgrading a WebSocket (or before
// serving a direct ServerWebSocket). Returning "none" rejects the client with 403 / 4403.
export type SyncAuthorize = (
  req: Request,
  docId: string,
) => Promise<SyncAccess>;

// Persistence interface for SyncServer documents.
export interface DocStore {
  load(docId: string): Promise<DocState | null>;
  save(docId: string, state: DocState): Promise<void>;
  delete(docId: string): Promise<void>;
}

// In-memory DocStore, safe to share across concurrent sync sessions.
export class MemoryDocStore {
  #docs: shared<{ map: Lock<Map<string, DocState>> }>;

  constructor() {
    this.#docs = shared({
      map: new Lock<Map<string, DocState>>(new Map<string, DocState>()),
    });
  }

  async load(docId: string): Promise<DocState | null> {
    return this.#docs.map.update((m): DocState | null => {
      const found = m.get(docId);
      return found === undefined ? null : found.clone();
    });
  }

  async save(docId: string, state: DocState): Promise<void> {
    this.#docs.map.update((m) => {
      m.set(docId.clone(), state.clone());
    });
  }

  async delete(docId: string): Promise<void> {
    this.#docs.map.update((m) => {
      m.delete(docId);
    });
  }

  has(docId: string): boolean {
    return this.#docs.map.update((m) => m.has(docId));
  }

  keys(): string[] {
    return this.#docs.map.update((m) => {
      let out: string[] = [];
      for (const [k, _v] of m) out.push(k.clone());
      out.sort();
      return out;
    });
  }

  clone(): MemoryDocStore {
    let copy = new MemoryDocStore();
    copy.#docs = this.#docs.clone();
    return copy;
  }
}

// Wire messages sent from a sync client to a sync server.
export type SyncClientMessage =
  | { type: "hello"; replica: string; seen: DocSeen }
  | { type: "delta"; delta: DocDelta };

// Wire messages sent from a sync server to a sync client.
export type SyncServerMessage =
  | { type: "delta"; delta: DocDelta }
  | { type: "ack"; seen: DocSeen }
  | { type: "error"; code: string; message: string };

// Converts a persisted DocState into a DocDelta so a fresh SyncDocument can restore via apply().
export function docStateToDelta(state: Ref<DocState>): DocDelta {
  let fields = new Map<string, FieldChange>();
  for (const [k, f] of state.fields) {
    if (f.kind === "gcounter") {
      fields.set(k.clone(), { kind: "gcounter", delta: f.state.clone() });
    } else if (f.kind === "pncounter") {
      fields.set(k.clone(), { kind: "pncounter", delta: f.state.clone() });
    } else if (f.kind === "lwwmap") {
      fields.set(k.clone(), { kind: "lwwmap", json: f.json.clone() });
    } else if (f.kind === "text") {
      let td: TextDelta = {
        clock: f.state.clock,
        items: f.state.items.clone(),
        deletions: [],
      };
      if (f.state.gcHorizon !== null) td.gcHorizon = f.state.gcHorizon!.clone();
      fields.set(k.clone(), {
        kind: "text",
        delta: td,
      });
    }
  }
  return { fields };
}

// Generates a 128-bit random replica identifier.
export function randomReplicaId(): string {
  const bytes = randomBytes(16);
  const hex = "0123456789abcdef";
  let out = "r_";
  for (const b of bytes) {
    out += hex.charAt(((b as i64) >> 4) & 15);
    out += hex.charAt((b as i64) & 15);
  }
  return out;
}

export type SyncServerOptions = {
  store?: Dyn<DocStore>;
  replica?: string;
};

type __SyncRoom<D extends SyncDocument> = {
  doc: Lock<D>;
  peers: Lock<Map<i64, WebSocketSender>>;
  saveLock: Semaphore;
};

type __SyncServerState<D extends SyncDocument> = {
  store: Dyn<DocStore>;
  replica: string;
  rooms: Lock<Map<string, shared<__SyncRoom<D>>>>;
  roomsLoad: Semaphore;
  nextPeer: Atomic<i64>;
};

function __extractDocId(req: Ref<Request>): string {
  const param = req.param("docId");
  if (param.length > 0) return param;
  const parts = req.path.split("/");
  for (let i = (parts.length as i64) - 1; i >= 0; i--) {
    const seg = parts[i as usize]!;
    if (seg.length > 0) return seg.clone();
  }
  return "";
}

// Keeps @document instances in step across connected WebSocket peers, backed by a DocStore and
// gated by an authorize(req, docId) callback returning "none", "read", or "write".
export class SyncServer<D extends SyncDocument> {
  #inner: shared<__SyncServerState<D>>;
  #create: (replica: string) => D;
  #authorize: SyncAuthorize;

  constructor(
    create: (replica: string) => D,
    authorize: SyncAuthorize,
    options?: SyncServerOptions,
  ) {
    let store: Dyn<DocStore> = new MemoryDocStore();
    let replica = randomReplicaId();
    if (options !== null) {
      if (options.store !== null) store = options.store!;
      if (options.replica !== null) replica = options.replica!;
    }
    this.#create = create;
    this.#authorize = authorize;
    this.#inner = shared<__SyncServerState<D>>({
      store,
      replica,
      rooms: new Lock<Map<string, shared<__SyncRoom<D>>>>(
        new Map<string, shared<__SyncRoom<D>>>(),
      ),
      roomsLoad: new Semaphore(1),
      nextPeer: new Atomic<i64>(0),
    });
  }

  // Creates a SyncServer backed by an explicit DocStore implementation.
  static withStore<T extends SyncDocument>(
    create: (replica: string) => T,
    authorize: SyncAuthorize,
    store: Dyn<DocStore>,
    replica?: string,
  ): SyncServer<T> {
    let opts: SyncServerOptions = { store };
    if (replica !== null) opts.replica = replica!;
    return new SyncServer<T>(create, authorize, opts);
  }

  // Another handle sharing the same live rooms and store.
  clone(): SyncServer<D> {
    let copy = new SyncServer<D>(
      this.#create.clone(),
      this.#authorize.clone(),
      {
        store: this.#inner.store.clone(),
        replica: this.#inner.replica.clone(),
      },
    );
    copy.#inner = this.#inner.clone();
    return copy;
  }

  // HTTP/WebSocket handler for serve() or a Router GET route (e.g. router.get("/docs/:docId", server.handler())).
  // Checks authorize(req, docId) before upgrading; "none" is rejected with 403 Forbidden.
  handler(): (req: Request) => Promise<Response> {
    const inner = this.#inner.clone();
    const create = this.#create.clone();
    const authorize = this.#authorize.clone();
    return async (req: Request): Promise<Response> => {
      const docId = __extractDocId(req);
      if (docId.length === 0)
        return new Response("Missing document id\n", { status: 400 });
      const access = await authorize(req.clone(), docId.clone());
      if (access === "none")
        return new Response("Forbidden\n", { status: 403 });
      let room: shared<__SyncRoom<D>>;
      try {
        room = await __loadSyncRoom<D>(
          inner.clone(),
          create.clone(),
          docId.clone(),
        );
      } catch (e) {
        return new Response("Document load failed: " + e.message + "\n", {
          status: 500,
        });
      }
      let router = new Router();
      const targetDoc = docId.clone();
      const sessionInner = inner.clone();
      const sessionRoom = room.clone();
      router.ws("/*", async (ws: ServerWebSocket, _r: Request) => {
        await __syncSession<D>(
          sessionInner.clone(),
          sessionRoom.clone(),
          ws,
          targetDoc.clone(),
          access,
        );
      });
      return await router.handle(req);
    };
  }

  // Mounts this sync server on a Router at path (default "/:docId").
  mount(router: Mut<Router>, path: string = "/:docId"): void {
    router.get(path, this.handler());
  }

  // Serves an already-upgraded ServerWebSocket, enforcing authorize(req, docId).
  async serveWebSocket(
    ws: ServerWebSocket,
    req: Request,
    docId: string,
  ): Promise<void> {
    const access = await this.#authorize(req, docId.clone());
    if (access === "none") {
      ws.close(4403, "Forbidden");
      return;
    }
    let room: shared<__SyncRoom<D>>;
    try {
      room = await __loadSyncRoom<D>(
        this.#inner.clone(),
        this.#create.clone(),
        docId.clone(),
      );
    } catch (e) {
      const errMsg: SyncServerMessage = {
        type: "error",
        code: "load_failed",
        message: e.message,
      };
      ws.send(JSON.stringify(errMsg));
      ws.close(1011, "Document load failed");
      return;
    }
    await __syncSession<D>(this.#inner.clone(), room, ws, docId, access);
  }

  // Returns the current persisted or live state for docId, or null if not yet created.
  async getState(docId: string): Promise<DocState | null> {
    const existing = this.#inner.rooms.update(
      (rooms): shared<__SyncRoom<D>> | null => {
        const found = rooms.get(docId);
        return found === undefined ? null : found.clone();
      },
    );
    if (existing !== null) {
      return existing.doc.update((d) => d.state());
    }
    return await this.#inner.store.load(docId);
  }

  // Closes active peer connections for docId, or for all documents when docId is omitted.
  disconnectAll(docId: string | null = null): void {
    let targets: shared<__SyncRoom<D>>[] = [];
    this.#inner.rooms.update((rooms) => {
      if (docId !== null) {
        const found = rooms.get(docId);
        if (found !== undefined) targets.push(found.clone());
      } else {
        for (const [_k, room] of rooms) targets.push(room.clone());
      }
    });
    for (const room of targets) {
      room.peers.update((peers) => {
        for (const [_id, sender] of peers)
          sender.close(1000, "Server disconnect");
      });
    }
  }
}

async function __loadSyncRoom<D extends SyncDocument>(
  inner: shared<__SyncServerState<D>>,
  create: (replica: string) => D,
  docId: string,
): Promise<shared<__SyncRoom<D>>> throws CrdtError | JsonError {
  const cached = inner.rooms.update((rooms): shared<__SyncRoom<D>> | null => {
    const found = rooms.get(docId);
    return found === undefined ? null : found.clone();
  });
  if (cached !== null) return cached;
  const _permit = await inner.roomsLoad.acquire();
  const again = inner.rooms.update((rooms): shared<__SyncRoom<D>> | null => {
    const found = rooms.get(docId);
    return found === undefined ? null : found.clone();
  });
  if (again !== null) return again;
  let doc = create(inner.replica.clone());
  const saved = await inner.store.load(docId.clone());
  if (saved !== null) {
    doc.apply(docStateToDelta(saved));
  }
  const room = shared<__SyncRoom<D>>({
    doc: new Lock<D>(doc),
    peers: new Lock<Map<i64, WebSocketSender>>(new Map<i64, WebSocketSender>()),
    saveLock: new Semaphore(1),
  });
  inner.rooms.update((rooms) => {
    rooms.set(docId.clone(), room.clone());
  });
  return room;
}

async function __syncSession<D extends SyncDocument>(
  inner: shared<__SyncServerState<D>>,
  room: shared<__SyncRoom<D>>,
  ws: ServerWebSocket,
  docId: string,
  access: SyncAccess,
): Promise<void> {
  const peerId = inner.nextPeer.add(1) + 1;
  const sender = ws.sender();
  room.peers.update((peers) => {
    peers.set(peerId, sender.clone());
  });

  for await (const raw of ws) {
    if (typeof raw !== "string") continue;
    let msg: SyncClientMessage;
    try {
      msg = JSON.parse<SyncClientMessage>(raw);
    } catch (e) {
      const errMsg: SyncServerMessage = {
        type: "error",
        code: "invalid_message",
        message: e.message,
      };
      ws.send(JSON.stringify(errMsg));
      continue;
    }

    if (msg.type === "hello") {
      const peerSeen = msg.seen;
      let delta: DocDelta = { fields: new Map<string, FieldChange>() };
      let serverSeen: DocSeen = emptyDocSeen();
      let errText = "";
      let errCode = "invalid_seen";
      room.doc.update((doc) => {
        try {
          delta = doc.changes(peerSeen);
          serverSeen = doc.seen();
        } catch (e) {
          errText = e.message;
          if (e.name === "StaleSyncError") errCode = "stale_sync";
        }
      });
      if (errText.length > 0) {
        const errMsg: SyncServerMessage = {
          type: "error",
          code: errCode,
          message: errText,
        };
        ws.send(JSON.stringify(errMsg));
        continue;
      }
      if (delta.fields.size > 0) {
        const deltaMsg: SyncServerMessage = { type: "delta", delta };
        ws.send(JSON.stringify(deltaMsg));
      }
      const ackMsg: SyncServerMessage = { type: "ack", seen: serverSeen };
      ws.send(JSON.stringify(ackMsg));
    } else if (msg.type === "delta") {
      if (access !== "write") {
        const errMsg: SyncServerMessage = {
          type: "error",
          code: "forbidden",
          message: "read-only access cannot apply changes",
        };
        ws.send(JSON.stringify(errMsg));
        continue;
      }
      const incomingDelta = msg.delta;
      let changed = false;
      let serverSeen: DocSeen = emptyDocSeen();
      let errText = "";
      let errCode = "invalid_delta";
      room.doc.update((doc) => {
        try {
          changed = doc.apply(incomingDelta);
          serverSeen = doc.seen();
        } catch (e) {
          errText = e.message;
          if (e.name === "StaleSyncError") errCode = "stale_sync";
        }
      });
      if (errText.length > 0) {
        const errMsg: SyncServerMessage = {
          type: "error",
          code: errCode,
          message: errText,
        };
        ws.send(JSON.stringify(errMsg));
        continue;
      }
      if (changed) {
        {
          const _savePermit = await room.saveLock.acquire();
          const latestState = room.doc.update((doc) => doc.state());
          await inner.store.save(docId.clone(), latestState);
        }
        const broadcastMsg: SyncServerMessage = {
          type: "delta",
          delta: incomingDelta.clone(),
        };
        const wire = JSON.stringify(broadcastMsg);
        let others: WebSocketSender[] = [];
        room.peers.update((peers) => {
          for (const [id, peer] of peers) {
            if (id !== peerId) others.push(peer.clone());
          }
        });
        for (const peer of others) peer.send(wire.clone());
      }
      const ackMsg: SyncServerMessage = { type: "ack", seen: serverSeen };
      ws.send(JSON.stringify(ackMsg));
    }
  }

  room.peers.update((peers) => {
    peers.delete(peerId);
  });
}

export type SyncClientOptions = {
  replica?: string;
  headers?: Headers;
  onChange?: (delta: DocDelta) => void;
  onStatus?: (status: SyncStatus) => void;
  onError?: (code: string, message: string) => void;
  reconnectDelayMs?: i64;
  maxReconnectDelayMs?: i64;
};

type __SyncClientMeta = {
  status: SyncStatus;
  started: boolean;
  closed: boolean;
  serverSeen: DocSeen | null;
  inFlight: boolean;
  activeWs: WebSocket[];
};

type __SyncClientState<D extends SyncDocument> = {
  url: string;
  replica: string;
  headers: Headers | null;
  doc: Lock<D>;
  meta: Lock<__SyncClientMeta>;
  wake: Notify;
  statusChanged: Notify;
  synced: Notify;
  stop: AbortController;
  ended: Channel<boolean>;
  onChange: ((delta: DocDelta) => void) | null;
  onStatus: ((status: SyncStatus) => void) | null;
  onError: ((code: string, message: string) => void) | null;
  reconnectDelayMs: i64;
  maxReconnectDelayMs: i64;
};

function __setSyncStatus<D extends SyncDocument>(
  state: Ref<shared<__SyncClientState<D>>>,
  next: SyncStatus,
): void {
  const changed = state.meta.update((m): boolean => {
    if ((m.closed && next !== "closed") || m.status === next) return false;
    m.status = next;
    return true;
  });
  if (changed) {
    state.statusChanged.notifyAll();
    if (state.onStatus !== null) {
      const cb = state.onStatus!.clone();
      cb(next);
    }
  }
}

function __tryPushDelta<D extends SyncDocument>(
  state: Ref<shared<__SyncClientState<D>>>,
  ws: Ref<WebSocket>,
): void {
  let serverSeen: DocSeen | null = null;
  const canSend = state.meta.update((m): boolean => {
    if (m.closed || m.inFlight || m.serverSeen === null) return false;
    serverSeen = m.serverSeen!.clone();
    return true;
  });
  if (!canSend || serverSeen === null) return;
  const seenArg: DocSeen = serverSeen!;
  let delta: DocDelta = { fields: new Map<string, FieldChange>() };
  let failed = false;
  state.doc.update((doc) => {
    try {
      delta = doc.changes(seenArg);
    } catch (_e) {
      failed = true;
    }
  });
  if (failed || delta.fields.size === 0) {
    state.synced.notifyAll();
    return;
  }
  const claimed = state.meta.update((m): boolean => {
    if (m.closed || m.inFlight || m.serverSeen === null) return false;
    m.inFlight = true;
    return true;
  });
  if (!claimed) return;
  const outMsg: SyncClientMessage = { type: "delta", delta };
  ws.send(JSON.stringify(outMsg));
}

async function __syncClientSleep(ms: i64, stop: AbortSignal): Promise<void> {
  if (ms <= 0 || stop.aborted) return;
  try {
    await sleep(ms, stop);
  } catch (_e) {}
}

async function __syncClientSender<D extends SyncDocument>(
  state: shared<__SyncClientState<D>>,
  ws: WebSocket,
  connEnded: AbortSignal,
): Promise<void> {
  while (!connEnded.aborted && !state.stop.signal.aborted) {
    await state.wake.notified();
    if (connEnded.aborted || state.stop.signal.aborted) return;
    __tryPushDelta(state, ws);
  }
}

async function __syncClientLoop<D extends SyncDocument>(
  state: shared<__SyncClientState<D>>,
): Promise<void> {
  let delay = state.reconnectDelayMs;
  const maxDelay = state.maxReconnectDelayMs;
  let everConnected = false;

  while (!state.stop.signal.aborted) {
    __setSyncStatus(state, everConnected ? "reconnecting" : "connecting");
    let init: WebSocketInit = {};
    if (state.headers !== null) init.headers = state.headers!.clone();
    let ws = new WebSocket(state.url.clone(), init);
    const alreadyClosed = state.meta.update((m): boolean => {
      if (m.closed) return true;
      m.activeWs = [ws.clone()];
      return false;
    });
    if (alreadyClosed) {
      ws.close(1000, "Client closed");
      break;
    }

    let openErr = "";
    try {
      await ws.opened();
    } catch (e) {
      openErr = e.message;
    }

    if (state.stop.signal.aborted) {
      ws.close();
      break;
    }

    if (openErr.length > 0) {
      state.meta.update((m) => {
        m.activeWs = [];
      });
      if (openErr.includes(" 403 ") || openErr.includes(" 401 ")) {
        if (state.onError !== null) {
          const errCb = state.onError!.clone();
          errCb("forbidden", openErr);
        }
        state.meta.update((m) => {
          m.closed = true;
        });
        __setSyncStatus(state, "closed");
        state.ended.close();
        return;
      }
      __setSyncStatus(state, "reconnecting");
      await __syncClientSleep(delay, state.stop.signal.clone());
      delay = delay * 2 > maxDelay ? maxDelay : delay * 2;
      continue;
    }

    everConnected = true;
    delay = state.reconnectDelayMs;
    state.meta.update((m) => {
      m.serverSeen = null;
      m.inFlight = false;
    });
    __setSyncStatus(state, "connected");

    const connEnd = new AbortController();
    const senderTask = spawn(
      __syncClientSender(state.clone(), ws.clone(), connEnd.signal.clone()),
    );

    const initialSeen = state.doc.update((doc) => doc.seen());
    const hello: SyncClientMessage = {
      type: "hello",
      replica: state.replica.clone(),
      seen: initialSeen,
    };
    ws.send(JSON.stringify(hello));

    for await (const raw of ws) {
      if (state.stop.signal.aborted) break;
      if (typeof raw !== "string") continue;
      let msg: SyncServerMessage;
      try {
        msg = JSON.parse<SyncServerMessage>(raw);
      } catch (_e) {
        continue;
      }
      if (msg.type === "delta") {
        const incomingDelta = msg.delta;
        let changed = false;
        let errText = "";
        state.doc.update((doc) => {
          try {
            changed = doc.apply(incomingDelta);
          } catch (e) {
            errText = e.message;
          }
        });
        if (errText.length > 0) {
          if (state.onError !== null) {
            const errCb = state.onError!.clone();
            errCb("apply_failed", errText);
          }
        } else if (changed) {
          if (state.onChange !== null) {
            const cb = state.onChange!.clone();
            cb(incomingDelta.clone());
          }
        }
      } else if (msg.type === "ack") {
        const ackSeen = msg.seen;
        state.meta.update((m) => {
          m.serverSeen = ackSeen.clone();
          m.inFlight = false;
        });
        __tryPushDelta(state, ws);
      } else if (msg.type === "error") {
        state.meta.update((m) => {
          m.inFlight = false;
        });
        if (state.onError !== null) {
          const errCb = state.onError!.clone();
          errCb(msg.code.clone(), msg.message.clone());
        }
      }
    }

    connEnd.abort();
    state.wake.notifyAll();
    await senderTask;

    const closeCode = ws.closeCode;
    const closeReason = ws.closeReason;
    state.meta.update((m) => {
      m.activeWs = [];
      m.serverSeen = null;
      m.inFlight = false;
    });

    if (state.stop.signal.aborted) break;
    if (closeCode === 4403 || closeCode === 4401) {
      if (state.onError !== null) {
        const errCb = state.onError!.clone();
        errCb("forbidden", closeReason.length > 0 ? closeReason : "Forbidden");
      }
      state.meta.update((m) => {
        m.closed = true;
      });
      __setSyncStatus(state, "closed");
      state.ended.close();
      return;
    }

    __setSyncStatus(state, "reconnecting");
    await __syncClientSleep(delay, state.stop.signal.clone());
    delay = delay * 2 > maxDelay ? maxDelay : delay * 2;
  }

  state.meta.update((m) => {
    m.closed = true;
    m.activeWs = [];
  });
  __setSyncStatus(state, "closed");
  state.ended.close();
}

async function __syncClientFinished(ended: Channel<boolean>): Promise<void> {
  await ended.receive();
}

// Keeps a local @document synced with a SyncServer over WebSocket in the background, reconnecting
// with exponential backoff until close() is called, and preserving a random replica name.
export class SyncClient<D extends SyncDocument> {
  #inner: shared<__SyncClientState<D>>;

  constructor(
    url: string,
    create: (replica: string) => D,
    options?: SyncClientOptions,
  ) {
    const replica =
      options !== null && options.replica !== null
        ? options.replica!
        : randomReplicaId();
    const doc = create(replica.clone());
    const reconnectDelayMs =
      options !== null && options.reconnectDelayMs !== null
        ? options.reconnectDelayMs!
        : 100;
    const maxReconnectDelayMs =
      options !== null && options.maxReconnectDelayMs !== null
        ? options.maxReconnectDelayMs!
        : 5000;
    assert(
      reconnectDelayMs >= 0 && maxReconnectDelayMs >= reconnectDelayMs,
      "reconnectDelayMs must be non-negative and at most maxReconnectDelayMs",
    );
    const state = shared<__SyncClientState<D>>({
      url: url.clone(),
      replica,
      headers:
        options !== null && options.headers !== null
          ? options.headers!.clone()
          : null,
      doc: new Lock<D>(doc),
      meta: new Lock<__SyncClientMeta>({
        status: "connecting",
        started: false,
        closed: false,
        serverSeen: null,
        inFlight: false,
        activeWs: [],
      }),
      wake: new Notify(),
      statusChanged: new Notify(),
      synced: new Notify(),
      stop: new AbortController(),
      ended: new Channel<boolean>(1),
      onChange:
        options !== null && options.onChange !== null
          ? options.onChange!.clone()
          : null,
      onStatus:
        options !== null && options.onStatus !== null
          ? options.onStatus!.clone()
          : null,
      onError:
        options !== null && options.onError !== null
          ? options.onError!.clone()
          : null,
      reconnectDelayMs,
      maxReconnectDelayMs,
    });
    this.#inner = state.clone();
  }

  // Starts the background sync and reconnect loop.
  async start(): Promise<void> {
    const shouldStart = this.#inner.meta.update((m): boolean => {
      if (m.started || m.closed) return false;
      m.started = true;
      return true;
    });
    if (shouldStart) spawn(__syncClientLoop(this.#inner.clone()));
  }

  // Creates a SyncClient and starts syncing in the background.
  static async connect<T extends SyncDocument>(
    url: string,
    create: (replica: string) => T,
    options?: SyncClientOptions,
  ): Promise<SyncClient<T>> {
    const client = new SyncClient<T>(url, create, options);
    await client.start();
    return client;
  }

  // Persistent random replica name used by this client across reconnects.
  get replica(): string {
    return this.#inner.replica.clone();
  }

  // Current connection status: "connecting", "connected", "reconnecting", or "closed".
  get status(): SyncStatus {
    return this.#inner.meta.update((m) => m.status);
  }

  // Reads the local document safely under its lock.
  read<R>(fn: (doc: Ref<D>) => R): R {
    return this.#inner.doc.update((doc) => fn(doc));
  }

  // Mutates the local document and schedules a background delta push.
  update<R>(fn: (doc: Mut<D>) => R): R {
    const out = this.#inner.doc.update((doc) => fn(doc));
    this.#inner.wake.notifyOne();
    return out;
  }

  // Nudges the background sync task to push any unacked local changes.
  sync(): void {
    this.#inner.wake.notifyOne();
  }

  // Waits until status reaches target, or returns false if timeoutMs elapses first.
  async waitForStatus(
    target: SyncStatus,
    timeoutMs: i64 = 5000,
  ): Promise<boolean> {
    const deadline = Date.now() + timeoutMs;
    while (true) {
      if (this.status === target) return true;
      const left = deadline - Date.now();
      if (left <= 0) return false;
      const wait = left < 20 ? left : 20;
      await sleep(wait);
    }
  }

  // Waits until connected and all local changes have been acknowledged by the server.
  async waitForSync(timeoutMs: i64 = 5000): Promise<boolean> {
    const deadline = Date.now() + timeoutMs;
    while (true) {
      let ready = false;
      let serverSeen: DocSeen | null = null;
      this.#inner.meta.update((m) => {
        if (m.status === "connected" && !m.inFlight && m.serverSeen !== null) {
          ready = true;
          serverSeen = m.serverSeen!.clone();
        }
      });
      if (ready && serverSeen !== null) {
        const seenArg: DocSeen = serverSeen!;
        const pending = this.#inner.doc.update((doc): boolean => {
          try {
            return doc.changes(seenArg).fields.size > 0;
          } catch (_e) {
            return false;
          }
        });
        if (!pending) return true;
        this.#inner.wake.notifyOne();
      }
      const left = deadline - Date.now();
      if (left <= 0) return false;
      const wait = left < 15 ? left : 15;
      await sleep(wait);
    }
  }

  // Stops background sync and reconnection, closing any open WebSocket.
  close(): void {
    let sockets: WebSocket[] = [];
    let wasStarted = false;
    this.#inner.meta.update((m) => {
      m.closed = true;
      wasStarted = m.started;
      sockets = m.activeWs.clone();
      m.activeWs = [];
    });
    this.#inner.stop.abort();
    for (const ws of sockets) ws.close(1000, "Client closed");
    this.#inner.wake.notifyAll();
    __setSyncStatus(this.#inner, "closed");
    if (!wasStarted) this.#inner.ended.close();
  }

  // Settles once the background sync loop has stopped and closed its socket.
  get finished(): Promise<void> {
    return __syncClientFinished(this.#inner.ended.clone());
  }
}

// Convenience helper creating and starting a background SyncClient for a @document.
export async function connectDocument<D extends SyncDocument>(
  url: string,
  create: (replica: string) => D,
  options?: SyncClientOptions,
): Promise<SyncClient<D>> {
  const client = new SyncClient<D>(url, create, options);
  await client.start();
  return client;
}

// --- Browser and WebAssembly document sync bridge ---

// Outcome of feeding one server WebSocket message into a SyncBridge.
export type BrowserSyncEvent = {
  kind: "delta" | "ack" | "error";
  changed: boolean;
  outgoing: string | null;
  errorCode: string;
  errorMessage: string;
  deltaJson: string;
};

// Socket-free sync state machine for a @document, intended for WebAssembly components and
// browser pages where JavaScript owns the WebSocket connection and IndexedDB persistence.
export class SyncBridge<D extends SyncDocument> {
  #doc: D;
  #serverSeen: DocSeen | null;
  #inFlight: boolean;
  #connected: boolean;

  constructor(doc: D) {
    this.#doc = doc;
    this.#serverSeen = null;
    this.#inFlight = false;
    this.#connected = false;
  }

  // Creates a SyncBridge with a fresh @document using the given replica or a random one.
  static create<T extends SyncDocument>(
    create: (replica: string) => T,
    replica?: string,
  ): SyncBridge<T> {
    const id =
      replica !== null && replica!.length > 0
        ? replica!.clone()
        : randomReplicaId();
    return new SyncBridge<T>(create(id));
  }

  // Restores a SyncBridge from a persisted DocState JSON snapshot under the given replica id.
  static fromSnapshot<T extends SyncDocument>(
    create: (replica: string) => T,
    replica: string,
    snapshotJson: string,
  ): SyncBridge<T> throws CrdtError | JsonError {
    const id = replica.length > 0 ? replica.clone() : randomReplicaId();
    let bridge = new SyncBridge<T>(create(id));
    if (snapshotJson.length > 0) {
      bridge.loadSnapshotJson(snapshotJson);
    }
    return bridge;
  }

  // Replica identifier of the wrapped @document.
  get replica(): string {
    return this.#doc.replica.clone();
  }

  // True while the host WebSocket is connected.
  get connected(): boolean {
    return this.#connected;
  }

  // True while an outgoing delta message is awaiting a server ack.
  get inFlight(): boolean {
    return this.#inFlight;
  }

  // True when connected, no delta is in flight, and the server has seen all local changes.
  get synced(): boolean {
    if (!this.#connected || this.#inFlight || this.#serverSeen === null) {
      return false;
    }
    try {
      return this.#doc.changes(this.#serverSeen!).fields.size === 0;
    } catch (_e) {
      return false;
    }
  }

  // True when the local document holds changes not yet acknowledged by the server.
  get hasPending(): boolean {
    try {
      if (this.#serverSeen === null) {
        return this.#doc.changes().fields.size > 0;
      }
      return this.#doc.changes(this.#serverSeen!).fields.size > 0;
    } catch (_e) {
      return false;
    }
  }

  // Reads the local document without mutating it.
  read<R>(fn: (doc: Ref<D>) => R): R {
    return fn(this.#doc);
  }

  // Mutates the local document. Call pollOutgoing() afterwards to send deltas when connected.
  update<R>(this: Mut<this>, fn: (doc: Mut<D>) => R): R {
    return fn(this.#doc);
  }

  // Serializes the local seen summary as JSON.
  seenJson(): string {
    return JSON.stringify(this.#doc.seen());
  }

  // Serializes the full document state as JSON for IndexedDB or local snapshot storage.
  snapshotJson(): string {
    return JSON.stringify(this.#doc.state());
  }

  // Restores or merges a persisted DocState JSON snapshot into the local document.
  loadSnapshotJson(
    this: Mut<this>,
    snapshotJson: string,
  ): boolean throws CrdtError | JsonError {
    const state = JSON.parse<DocState>(snapshotJson);
    return this.#doc.apply(docStateToDelta(state));
  }

  // Serializes the last server-acknowledged seen summary, or null if not yet acknowledged.
  serverSeenJson(): string | null {
    if (this.#serverSeen === null) return null;
    return JSON.stringify(this.#serverSeen!);
  }

  // Restores the last server-acknowledged seen summary (for stateless per-call wasm hosts).
  restoreServerSeenJson(
    this: Mut<this>,
    seenJson: string | null,
  ): void throws JsonError {
    if (seenJson === null || seenJson!.length === 0) {
      this.#serverSeen = null;
      this.#connected = false;
      this.#inFlight = false;
      return;
    }
    this.#serverSeen = JSON.parse<DocSeen>(seenJson!);
    this.#connected = true;
    this.#inFlight = false;
  }

  // Exports unacknowledged local changes as a DocDelta JSON string, or null when none exist.
  exportPendingDeltaJson(): string | null throws CrdtError {
    const delta =
      this.#serverSeen === null
        ? this.#doc.changes()
        : this.#doc.changes(this.#serverSeen!);
    if (delta.fields.size === 0) return null;
    return JSON.stringify(delta);
  }

  // Applies a serialized DocDelta JSON string (for example replaying offline edits on startup).
  applyDeltaJson(
    this: Mut<this>,
    deltaJson: string,
  ): boolean throws CrdtError | JsonError {
    const delta = JSON.parse<DocDelta>(deltaJson);
    return this.#doc.apply(delta);
  }

  // Called by the JS host when the WebSocket opens. Returns the JSON "hello" message to send.
  onConnect(this: Mut<this>): string {
    this.#connected = true;
    this.#serverSeen = null;
    this.#inFlight = false;
    const hello: SyncClientMessage = {
      type: "hello",
      replica: this.#doc.replica.clone(),
      seen: this.#doc.seen(),
    };
    return JSON.stringify(hello);
  }

  // Called by the JS host when the WebSocket closes.
  onDisconnect(this: Mut<this>): void {
    this.#connected = false;
    this.#serverSeen = null;
    this.#inFlight = false;
  }

  // Produces the next outgoing "delta" JSON message if connected, idle, and changes are pending.
  pollOutgoing(this: Mut<this>): string | null {
    if (!this.#connected || this.#inFlight || this.#serverSeen === null) {
      return null;
    }
    let delta: DocDelta = { fields: new Map<string, FieldChange>() };
    try {
      delta = this.#doc.changes(this.#serverSeen!);
    } catch (_e) {
      return null;
    }
    if (delta.fields.size === 0) return null;
    this.#inFlight = true;
    const msg: SyncClientMessage = { type: "delta", delta };
    return JSON.stringify(msg);
  }

  // Handles one JSON text frame received from SyncServer over the host WebSocket.
  onMessage(this: Mut<this>, raw: string): BrowserSyncEvent {
    let msg: SyncServerMessage;
    try {
      msg = JSON.parse<SyncServerMessage>(raw);
    } catch (e) {
      return {
        kind: "error",
        changed: false,
        outgoing: null,
        errorCode: "invalid_message",
        errorMessage: e.message,
        deltaJson: "",
      };
    }
    if (msg.type === "delta") {
      const incoming = msg.delta;
      let changed = false;
      try {
        changed = this.#doc.apply(incoming);
      } catch (e) {
        return {
          kind: "error",
          changed: false,
          outgoing: null,
          errorCode: "apply_failed",
          errorMessage: e.message,
          deltaJson: "",
        };
      }
      return {
        kind: "delta",
        changed,
        outgoing: null,
        errorCode: "",
        errorMessage: "",
        deltaJson: JSON.stringify(incoming),
      };
    }
    if (msg.type === "ack") {
      this.#connected = true;
      this.#serverSeen = msg.seen.clone();
      this.#inFlight = false;
      const next = this.pollOutgoing();
      return {
        kind: "ack",
        changed: false,
        outgoing: next,
        errorCode: "",
        errorMessage: "",
        deltaJson: "",
      };
    }
    this.#inFlight = false;
    return {
      kind: "error",
      changed: false,
      outgoing: null,
      errorCode: msg.code.clone(),
      errorMessage: msg.message.clone(),
      deltaJson: "",
    };
  }
}

// Stateless JSON command accepted by a browser wasm module or component using dispatchBrowserSync.
export type BrowserSyncCommand = {
  op: string;
  replica: string;
  snapshotJson?: string;
  serverSeenJson?: string;
  rawMessage?: string;
  deltaJson?: string;
  editJson?: string;
};

// Stateless JSON reply returned by dispatchBrowserSync to the JavaScript page loader.
export type BrowserSyncReply = {
  ok: boolean;
  replica: string;
  snapshotJson: string;
  serverSeenJson: string;
  outgoing: string;
  pendingDeltaJson: string;
  changed: boolean;
  eventKind: string;
  errorCode: string;
  errorMessage: string;
  valueJson: string;
};

function __emptyBrowserReply(replica: string): BrowserSyncReply {
  return {
    ok: true,
    replica,
    snapshotJson: "",
    serverSeenJson: "",
    outgoing: "",
    pendingDeltaJson: "",
    changed: false,
    eventKind: "",
    errorCode: "",
    errorMessage: "",
    valueJson: "",
  };
}

function __errorBrowserReply(
  replica: string,
  code: string,
  message: string,
): string {
  let reply = __emptyBrowserReply(replica);
  reply.ok = false;
  reply.errorCode = code;
  reply.errorMessage = message;
  return JSON.stringify(reply);
}

// Processes one BrowserSyncCommand JSON payload against a @document and returns a JSON
// BrowserSyncReply. Suitable for both `--target browser` stdin/stdout modules and
// `@component.export` wasm components.
export function dispatchBrowserSync<D extends SyncDocument>(
  create: (replica: string) => D,
  cmdJson: string,
  applyEdit?: (doc: Mut<D>, editJson: string) => void throws Error,
  readValue?: (doc: Ref<D>) => string,
): string {
  let cmd: BrowserSyncCommand;
  try {
    cmd = JSON.parse<BrowserSyncCommand>(cmdJson);
  } catch (e) {
    return __errorBrowserReply("", "invalid_command", e.message);
  }

  const replica =
    cmd.replica.length > 0 ? cmd.replica.clone() : randomReplicaId();
  const snapshotIn = cmd.snapshotJson !== null ? cmd.snapshotJson! : "";

  let bridge: SyncBridge<D>;
  try {
    bridge = SyncBridge.fromSnapshot<D>(create, replica.clone(), snapshotIn);
    if (cmd.serverSeenJson !== null && cmd.serverSeenJson!.length > 0) {
      bridge.restoreServerSeenJson(cmd.serverSeenJson!);
    }
  } catch (e) {
    return __errorBrowserReply(replica, "restore_failed", e.message);
  }

  let reply = __emptyBrowserReply(bridge.replica);

  if (cmd.op === "init" || cmd.op === "read") {
    if (
      cmd.op === "init" &&
      cmd.deltaJson !== null &&
      cmd.deltaJson!.length > 0
    ) {
      try {
        reply.changed = bridge.applyDeltaJson(cmd.deltaJson!);
      } catch (e) {
        return __errorBrowserReply(bridge.replica, "apply_failed", e.message);
      }
    }
    reply.snapshotJson = bridge.snapshotJson();
    const seenOut = bridge.serverSeenJson();
    if (seenOut !== null) reply.serverSeenJson = seenOut!;
    if (readValue !== null) {
      const reader = readValue!;
      reply.valueJson = bridge.read((d) => reader(d));
    }
    return JSON.stringify(reply);
  }

  if (cmd.op === "hello") {
    reply.outgoing = bridge.onConnect();
    reply.snapshotJson = bridge.snapshotJson();
    if (readValue !== null) {
      const reader = readValue!;
      reply.valueJson = bridge.read((d) => reader(d));
    }
    return JSON.stringify(reply);
  }

  if (cmd.op === "poll") {
    const out = bridge.pollOutgoing();
    if (out !== null) reply.outgoing = out!;
    reply.snapshotJson = bridge.snapshotJson();
    const seenOut = bridge.serverSeenJson();
    if (seenOut !== null) reply.serverSeenJson = seenOut!;
    if (readValue !== null) {
      const reader = readValue!;
      reply.valueJson = bridge.read((d) => reader(d));
    }
    return JSON.stringify(reply);
  }

  if (cmd.op === "merge") {
    const deltaIn = cmd.deltaJson !== null ? cmd.deltaJson! : "";
    if (deltaIn.length === 0) {
      return __errorBrowserReply(
        bridge.replica,
        "missing_delta",
        "merge requires deltaJson",
      );
    }
    try {
      reply.changed = bridge.applyDeltaJson(deltaIn);
    } catch (e) {
      return __errorBrowserReply(bridge.replica, "apply_failed", e.message);
    }
    reply.snapshotJson = bridge.snapshotJson();
    const seenOut = bridge.serverSeenJson();
    if (seenOut !== null) reply.serverSeenJson = seenOut!;
    if (readValue !== null) {
      const reader = readValue!;
      reply.valueJson = bridge.read((d) => reader(d));
    }
    return JSON.stringify(reply);
  }

  if (cmd.op === "edit") {
    if (applyEdit === null) {
      return __errorBrowserReply(
        bridge.replica,
        "unsupported_op",
        "no edit handler provided",
      );
    }
    const beforeSeen = bridge.read((d) => d.seen());
    const editText = cmd.editJson !== null ? cmd.editJson! : "";
    const editor = applyEdit!;
    let editErr = "";
    bridge.update((d) => {
      try {
        editor(d, editText);
      } catch (e) {
        editErr = e.message;
      }
    });
    if (editErr.length > 0) {
      return __errorBrowserReply(bridge.replica, "edit_failed", editErr);
    }
    let deltaErr = "";
    let pendingDelta = "";
    bridge.read((d) => {
      try {
        const editDelta = d.changes(beforeSeen);
        if (editDelta.fields.size > 0) {
          pendingDelta = JSON.stringify(editDelta);
        }
      } catch (e) {
        deltaErr = e.message;
      }
    });
    if (deltaErr.length > 0) {
      return __errorBrowserReply(bridge.replica, "delta_failed", deltaErr);
    }
    if (pendingDelta.length > 0) {
      reply.pendingDeltaJson = pendingDelta;
      reply.changed = true;
    }
    const out = bridge.pollOutgoing();
    if (out !== null) reply.outgoing = out!;
    reply.snapshotJson = bridge.snapshotJson();
    const seenOut = bridge.serverSeenJson();
    if (seenOut !== null) reply.serverSeenJson = seenOut!;
    if (readValue !== null) {
      const reader = readValue!;
      reply.valueJson = bridge.read((d) => reader(d));
    }
    return JSON.stringify(reply);
  }

  if (cmd.op === "receive") {
    const raw = cmd.rawMessage !== null ? cmd.rawMessage! : "";
    if (raw.length === 0) {
      return __errorBrowserReply(
        bridge.replica,
        "missing_message",
        "receive requires rawMessage",
      );
    }
    const ev = bridge.onMessage(raw);
    reply.eventKind = ev.kind;
    reply.changed = ev.changed;
    reply.errorCode = ev.errorCode;
    reply.errorMessage = ev.errorMessage;
    if (ev.outgoing !== null) reply.outgoing = ev.outgoing!;
    reply.snapshotJson = bridge.snapshotJson();
    const seenOut = bridge.serverSeenJson();
    if (seenOut !== null) reply.serverSeenJson = seenOut!;
    if (readValue !== null) {
      const reader = readValue!;
      reply.valueJson = bridge.read((d) => reader(d));
    }
    return JSON.stringify(reply);
  }

  return __errorBrowserReply(
    bridge.replica,
    "unknown_op",
    `unknown browser sync op '${cmd.op}'`,
  );
}
