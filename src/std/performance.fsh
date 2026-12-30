// The User Timing API's marks and measures on the global performance, as Node and browsers have
// them; performance.now() itself is the checker's clock call. A mark's or measure's detail is any
// JavaScript value, which Fish has no type for, so entries carry none. What the platform throws
// for a bad call, a mark that was never set included, panics here, as std:metrics does for prom-client's.
declare function fsh_rt_performance_time_origin(): f64;

class PerformanceEntry {
  name: string;
  entryType: string;
  startTime: f64;
  duration: f64;
  constructor(name: string, entryType: string, startTime: f64, duration: f64) {
    this.name = name;
    this.entryType = entryType;
    this.startTime = startTime;
    this.duration = duration;
  }
}
type PerformanceMark = PerformanceEntry;
type PerformanceMeasure = PerformanceEntry;
type PerformanceMarkOptions = { startTime?: f64 };
type PerformanceMeasureOptions = {
  start?: string | f64;
  end?: string | f64;
  duration?: f64;
};
type PerformanceObserverOptions = {
  entryTypes?: string[];
  type?: string;
  buffered?: boolean;
};
type PerformanceObserverCallback = (
  list: PerformanceObserverEntryList,
  observer: PerformanceObserver,
) => void;

type __performanceRecord = {
  name: string;
  entryType: string;
  startTime: f64;
  duration: f64;
};
// Every mark and measure, in the order they were made, shared by every thread.
const __performanceEntries = new Lock<__performanceRecord[]>([]);

type __performanceObserverHandle = {
  id: i64;
  callbacks: PerformanceObserverCallback[];
};

type __performanceObserverOwner = shared<{
  inner: Lock<__performanceObserverHandle>;
}>;

type __performanceObserverState = {
  id: i64;
  callbacks: PerformanceObserverCallback[];
  types: string[];
  active: boolean;
  delivering: boolean;
  disconnected: boolean;
  pending: __performanceRecord[];
  owner: __performanceObserverOwner;
};

const __performanceObservers = lazy(
  () =>
    new Lock<{
      nextId: i64;
      items: __performanceObserverState[];
    }>({
      nextId: 1,
      items: [],
    }),
);

function __performanceCloneRecord(
  r: Ref<__performanceRecord>,
): __performanceRecord {
  return {
    name: r.name.clone(),
    entryType: r.entryType.clone(),
    startTime: r.startTime,
    duration: r.duration,
  };
}

function __performanceToEntries(
  records: __performanceRecord[],
): PerformanceEntry[] {
  let entries: PerformanceEntry[] = [];
  for (const r of records)
    entries.push(
      new PerformanceEntry(r.name, r.entryType, r.startTime, r.duration),
    );
  entries.sort((a, b) =>
    a.startTime < b.startTime ? -1 : a.startTime > b.startTime ? 1 : 0,
  );
  return entries;
}

class PerformanceObserverEntryList {
  private entries: __performanceRecord[];
  constructor(entries: __performanceRecord[]) {
    this.entries = entries;
  }
  getEntries(): PerformanceEntry[] {
    let out: __performanceRecord[] = [];
    for (const e of this.entries) out.push(__performanceCloneRecord(e));
    return __performanceToEntries(out);
  }
  getEntriesByName(name: string, entryType?: string): PerformanceEntry[] {
    let out: __performanceRecord[] = [];
    for (const e of this.entries)
      if (
        e.name === name &&
        (entryType === undefined || e.entryType === entryType)
      )
        out.push(__performanceCloneRecord(e));
    return __performanceToEntries(out);
  }
  getEntriesByType(entryType: string): PerformanceEntry[] {
    let out: __performanceRecord[] = [];
    for (const e of this.entries)
      if (e.entryType === entryType) out.push(__performanceCloneRecord(e));
    return __performanceToEntries(out);
  }
}

class PerformanceObserver {
  private handle: __performanceObserverOwner;
  constructor(callback: PerformanceObserverCallback) {
    this.handle = shared({
      inner: new Lock<__performanceObserverHandle>({
        id: 0,
        callbacks: [callback],
      }),
    });
  }
  static __fromOwner(owner: __performanceObserverOwner): PerformanceObserver {
    let h = new PerformanceObserver((_l, _o) => {});
    h.handle = owner;
    return h;
  }
  static __deliver(id: i64): void {
    for (;;) {
      let checkedOut = __performanceObservers.update(
        (
          s,
        ): {
          callbacks: PerformanceObserverCallback[];
          owners: __performanceObserverOwner[];
        } => {
          for (let i: usize = 0; i < s.items.length; i++) {
            if (s.items[i].id === id) {
              if (s.items[i].disconnected) {
                const savedCb = s.items[i].callbacks.pop();
                const savedOwner = s.items[i].owner.clone();
                s.items.splice(i as i64, 1);
                savedOwner.inner.update((h) => {
                  h.id = 0;
                  if (savedCb !== undefined) h.callbacks.push(savedCb);
                });
                return { callbacks: [], owners: [] };
              }
              if (!s.items[i].active || s.items[i].pending.length === 0) {
                s.items[i].delivering = false;
                return { callbacks: [], owners: [] };
              }
              const cb = s.items[i].callbacks.pop();
              if (cb === undefined) return { callbacks: [], owners: [] };
              return {
                callbacks: [cb],
                owners: [s.items[i].owner.clone()],
              };
            }
          }
          return { callbacks: [], owners: [] };
        },
      );
      const cb = checkedOut.callbacks.pop();
      const owner = checkedOut.owners.pop();
      if (cb === undefined || owner === undefined) return;
      try {
        for (;;) {
          const batch = __performanceObservers.update(
            (s): __performanceRecord[] => {
              for (let i: usize = 0; i < s.items.length; i++) {
                if (s.items[i].id === id) {
                  if (!s.items[i].active || s.items[i].pending.length === 0)
                    return [];
                  let out: __performanceRecord[] = [];
                  for (const r of s.items[i].pending)
                    out.push(__performanceCloneRecord(r));
                  s.items[i].pending = [];
                  return out;
                }
              }
              return [];
            },
          );
          if (batch.length === 0) break;
          const list = new PerformanceObserverEntryList(batch);
          cb(list, PerformanceObserver.__fromOwner(owner.clone()));
        }
      } finally {
        const more = __performanceObservers.update((s): boolean => {
          for (let i: usize = 0; i < s.items.length; i++) {
            if (s.items[i].id === id) {
              if (s.items[i].disconnected) {
                s.items.splice(i as i64, 1);
                owner.inner.update((h) => {
                  h.id = 0;
                  h.callbacks.push(cb);
                });
                return false;
              }
              s.items[i].callbacks.push(cb);
              if (s.items[i].active && s.items[i].pending.length > 0)
                return true;
              s.items[i].delivering = false;
              return false;
            }
          }
          return false;
        });
        if (!more) return;
      }
    }
  }
  observe(options: PerformanceObserverOptions): void {
    const hasTypes = options.entryTypes !== undefined;
    const hasType = options.type !== undefined;
    assert(
      hasTypes || hasType,
      "PerformanceObserver.observe requires either 'entryTypes' or 'type'",
    );
    assert(
      !(hasTypes && hasType),
      "PerformanceObserver.observe cannot specify both 'entryTypes' and 'type'",
    );
    let types: string[] = [];
    if (options.entryTypes !== undefined) {
      assert(
        options.entryTypes.length > 0,
        "PerformanceObserver.observe 'entryTypes' cannot be empty",
      );
      for (const t of options.entryTypes) types.push(t.clone());
    } else if (options.type !== undefined) {
      types.push(options.type.clone());
    }
    const buffered = options.buffered ?? false;
    let id = this.handle.inner.update((h): i64 => h.id);
    if (id === 0) {
      const cbs = this.handle.inner.update(
        (h): PerformanceObserverCallback[] => {
          const cb = h.callbacks.pop();
          return cb !== undefined ? [cb] : [];
        },
      );
      const owner = this.handle.clone();
      const ownerRef = this.handle.clone();
      id = __performanceObservers.update((s): i64 => {
        const assigned = s.nextId;
        s.nextId += 1;
        ownerRef.inner.update((h) => {
          h.id = assigned;
        });
        s.items.push({
          id: assigned,
          callbacks: cbs,
          types,
          active: true,
          delivering: false,
          disconnected: false,
          pending: [],
          owner,
        });
        return assigned;
      });
    } else {
      __performanceObservers.update((s) => {
        for (let i: usize = 0; i < s.items.length; i++) {
          if (s.items[i].id === id) {
            s.items[i].types = types;
            s.items[i].active = true;
            s.items[i].disconnected = false;
            break;
          }
        }
      });
    }
    if (buffered) {
      const wanted = __performanceObservers.update((s): string[] => {
        for (let i: usize = 0; i < s.items.length; i++) {
          if (s.items[i].id === id) {
            let copy: string[] = [];
            for (const t of s.items[i].types) copy.push(t.clone());
            return copy;
          }
        }
        return [];
      });
      const existing = __performanceEntries.update(
        (es): __performanceRecord[] => {
          let out: __performanceRecord[] = [];
          for (const e of es)
            if (wanted.includes(e.entryType))
              out.push(__performanceCloneRecord(e));
          return out;
        },
      );
      if (existing.length > 0) {
        const startDeliver = __performanceObservers.update((s): boolean => {
          for (let i: usize = 0; i < s.items.length; i++) {
            if (s.items[i].id === id && s.items[i].active) {
              for (const r of existing)
                s.items[i].pending.push(__performanceCloneRecord(r));
              if (!s.items[i].delivering) {
                s.items[i].delivering = true;
                return true;
              }
              return false;
            }
          }
          return false;
        });
        if (startDeliver) PerformanceObserver.__deliver(id);
      }
    }
  }
  disconnect(): void {
    const id = this.handle.inner.update((h): i64 => h.id);
    if (id === 0) return;
    let restored = __performanceObservers.update(
      (s): PerformanceObserverCallback[] => {
        for (let i: usize = 0; i < s.items.length; i++) {
          if (s.items[i].id === id) {
            if (s.items[i].delivering) {
              s.items[i].active = false;
              s.items[i].disconnected = true;
              s.items[i].pending = [];
              return [];
            }
            const cb = s.items[i].callbacks.pop();
            s.items.splice(i as i64, 1);
            return cb !== undefined ? [cb] : [];
          }
        }
        return [];
      },
    );
    const cb = restored.pop();
    if (cb !== undefined) {
      this.handle.inner.update((h) => {
        h.id = 0;
        h.callbacks.push(cb);
      });
    }
  }
  takeRecords(): PerformanceEntry[] {
    const id = this.handle.inner.update((h): i64 => h.id);
    if (id === 0) return [];
    const taken = __performanceObservers.update((s): __performanceRecord[] => {
      for (let i: usize = 0; i < s.items.length; i++) {
        if (s.items[i].id === id) {
          let out: __performanceRecord[] = [];
          for (const r of s.items[i].pending)
            out.push(__performanceCloneRecord(r));
          s.items[i].pending = [];
          return out;
        }
      }
      return [];
    });
    return __performanceToEntries(taken);
  }
}

function __performanceNotify(record: Ref<__performanceRecord>): void {
  const targets = __performanceObservers.update((s): i64[] => {
    let ids: i64[] = [];
    for (let i: usize = 0; i < s.items.length; i++) {
      if (s.items[i].active && s.items[i].types.includes(record.entryType)) {
        s.items[i].pending.push(__performanceCloneRecord(record));
        if (!s.items[i].delivering) {
          s.items[i].delivering = true;
          ids.push(s.items[i].id);
        }
      }
    }
    return ids;
  });
  for (const id of targets) {
    PerformanceObserver.__deliver(id);
  }
}

function __performanceAdd(
  name: string,
  entryType: string,
  startTime: f64,
  duration: f64,
): PerformanceEntry {
  const record: __performanceRecord = {
    name: name.clone(),
    entryType: entryType.clone(),
    startTime,
    duration,
  };
  const notifyCopy = __performanceCloneRecord(record);
  __performanceEntries.update((es) => {
    es.push(record);
  });
  __performanceNotify(notifyCopy);
  return new PerformanceEntry(name, entryType, startTime, duration);
}

// The latest mark named `name`'s time, as measure reads a mark name.
function __performanceMarkTime(name: string): f64 {
  const wanted = name.clone();
  const found = __performanceEntries.update((es): f64 => {
    for (let i = es.length; i > 0; i--)
      if (es[i - 1].entryType === "mark" && es[i - 1].name === wanted)
        return es[i - 1].startTime;
    return -1;
  });
  assert(found >= 0, `The "${name}" performance mark has not been set`);
  return found;
}

function __performanceTime(at: string | f64): f64 {
  if (typeof at === "string") return __performanceMarkTime(at);
  assert(at >= 0, "a performance timestamp can't be negative");
  return at;
}

// The entries named `name`, if it isn't null, of type `entryType`, if it isn't null, by start time.
function __performanceList(
  name: string | null,
  entryType: string | null,
): PerformanceEntry[] {
  const records = __performanceEntries.update((es): __performanceRecord[] => {
    let out: __performanceRecord[] = [];
    for (const e of es)
      if (
        (name === null || e.name === name) &&
        (entryType === null || e.entryType === entryType)
      )
        out.push({
          name: e.name.clone(),
          entryType: e.entryType.clone(),
          startTime: e.startTime,
          duration: e.duration,
        });
    return out;
  });
  let entries: PerformanceEntry[] = [];
  for (const r of records)
    entries.push(
      new PerformanceEntry(r.name, r.entryType, r.startTime, r.duration),
    );
  entries.sort((a, b) =>
    a.startTime < b.startTime ? -1 : a.startTime > b.startTime ? 1 : 0,
  );
  return entries;
}

function __performanceClear(name: string | null, entryType: string): void {
  __performanceEntries.update((es) => {
    for (let i = es.length; i > 0; i--)
      if (
        es[i - 1].entryType === entryType &&
        (name === null || es[i - 1].name === name)
      )
        es.splice((i - 1) as i64, 1);
  });
}

class Performance {
  // The Unix time in milliseconds, with fractions, that performance.now() counts from.
  get timeOrigin(): f64 {
    return unsafe { fsh_rt_performance_time_origin() };
  }
  now(): f64 {
    return performance.now();
  }
  mark(name: string, options?: PerformanceMarkOptions): PerformanceMark {
    const startTime = options?.startTime ?? performance.now();
    assert(startTime >= 0, `'${name}' cannot have a negative start time`);
    return __performanceAdd(name, "mark", startTime, 0);
  }
  // The time between two marks or times, as the User Timing spec reads its arguments: with neither,
  // from timeOrigin to now; an end with no start, or a start with no end, runs from timeOrigin or to now.
  measure(
    name: string,
    startOrOptions?: string | PerformanceMeasureOptions,
    endMark?: string,
  ): PerformanceMeasure {
    let start: f64 = 0;
    let end: f64 = -1;
    if (endMark !== undefined) end = __performanceMarkTime(endMark);
    if (startOrOptions !== undefined && typeof startOrOptions !== "string") {
      const from = startOrOptions.start;
      const to = startOrOptions.end;
      const duration = startOrOptions.duration;
      if (from !== undefined || to !== undefined || duration !== undefined) {
        assert(
          endMark === undefined,
          "measure can't take both options and an end mark",
        );
        assert(
          from !== undefined || to !== undefined,
          "measure's options need a start or an end",
        );
        assert(
          from === undefined || to === undefined || duration === undefined,
          "measure's options can't give a start, an end and a duration together",
        );
      }
      if (to !== undefined) end = __performanceTime(to);
      else if (from !== undefined && duration !== undefined)
        end = __performanceTime(from) + duration;
      if (from !== undefined) start = __performanceTime(from);
      else if (duration !== undefined && to !== undefined)
        start = end - duration;
    } else if (startOrOptions !== undefined) {
      start = __performanceMarkTime(startOrOptions);
    }
    if (end < 0) end = performance.now();
    return __performanceAdd(name, "measure", start, end - start);
  }
  getEntries(): PerformanceEntry[] {
    return __performanceList(null, null);
  }
  getEntriesByName(name: string, entryType?: string): PerformanceEntry[] {
    return __performanceList(name, entryType ?? null);
  }
  getEntriesByType(entryType: string): PerformanceEntry[] {
    return __performanceList(null, entryType);
  }
  clearMarks(name?: string): void {
    __performanceClear(name ?? null, "mark");
  }
  clearMeasures(name?: string): void {
    __performanceClear(name ?? null, "measure");
  }
  timerify<R>(fn: () => R, name?: string): () => R {
    const label = name ?? "function";
    return (): R => {
      const start = performance.now();
      try {
        return fn();
      } finally {
        __performanceAdd(
          label.clone(),
          "function",
          start,
          performance.now() - start,
        );
      }
    };
  }
}

const performance = new Performance();
