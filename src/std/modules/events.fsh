// Node's node:events: EventEmitter<Events> typed by an event map with one payload per event.
// Listeners own what they capture and are added through a `const` EventEmitter. Both sync and
// async listeners are allowed; `emitAsync` awaits async listeners in the order added, one at a
// time, while `emit` panics when the event has an active async listener. Throwing listeners are
// refused while compiling.

export type EventEmitterListenerOptions = {
  signal?: AbortSignal;
};

interface __EmitterTypeMarker {
  __emitterMark(): void;
}

class __EmitterTypeTag<T> {
  __emitterMark(): void {}
}

function __emitterTypeVtable<T>(): u64 {
  const d: Dyn<__EmitterTypeMarker> = new __EmitterTypeTag<T>();
  const p = unsafe { ptrOf(d) as Ptr<u64> };
  return unsafe { p.offset(1).read() };
}

function __errorMessage<T>(_value: Ref<T>): string {
  return "";
}

type __EmitterSyncInvoker = (slotPtr: MutPtr<u64>) => void;
type __EmitterAsyncInvoker = (slotPtr: MutPtr<u64>) => Promise<void>;

type __EmitterEntry = shared<{
  id: i64;
  fnId: u64;
  typeTag: u64;
  isAsync: boolean;
  syncInvoke: __EmitterSyncInvoker | undefined;
  asyncInvoke: __EmitterAsyncInvoker | undefined;
  once: boolean;
  fired: Atomic<i64>;
  signal: AbortSignal | undefined;
}>;

export class EventEmitter<Events> {
  #listeners: Lock<Map<string, __EmitterEntry[]>> = new Lock<
    Map<string, __EmitterEntry[]>
  >(new Map<string, __EmitterEntry[]>());
  #nextId: Atomic<i64> = new Atomic<i64>(1);

  on<K extends keyof Events, R = void>(
    event: K,
    listener: (payload: Events[K]) => R,
    options?: EventEmitterListenerOptions,
  ): void {
    // Calls to EventEmitter.on are routed by the checker to __onSync or __onAsync.
    const _e = event;
    const _l = listener;
    const _o = options;
  }

  once<K extends keyof Events, R = void>(
    event: K,
    listener: (payload: Events[K]) => R,
    options?: EventEmitterListenerOptions,
  ): void {
    // Calls to EventEmitter.once are routed by the checker to __onceSync or __onceAsync.
    const _e = event;
    const _l = listener;
    const _o = options;
  }

  off<K extends keyof Events, R = void>(
    event: K,
    listener: (payload: Events[K]) => R,
  ): void {
    const fnId = __fnId(listener);
    const key: string = event;
    this.#removeByFnId(key, fnId);
  }

  removeListener<K extends keyof Events, R = void>(
    event: K,
    listener: (payload: Events[K]) => R,
  ): void {
    const fnId = __fnId(listener);
    const key: string = event;
    this.#removeByFnId(key, fnId);
  }

  __onSync<K extends keyof Events>(
    event: K,
    listener: (payload: Events[K]) => void,
    options?: EventEmitterListenerOptions,
  ): void {
    this.#addSync(event, listener, false, options);
  }

  __onAsync<K extends keyof Events>(
    event: K,
    listener: (payload: Events[K]) => Promise<void>,
    options?: EventEmitterListenerOptions,
  ): void {
    this.#addAsync(event, listener, false, options);
  }

  __onceSync<K extends keyof Events>(
    event: K,
    listener: (payload: Events[K]) => void,
    options?: EventEmitterListenerOptions,
  ): void {
    this.#addSync(event, listener, true, options);
  }

  __onceAsync<K extends keyof Events>(
    event: K,
    listener: (payload: Events[K]) => Promise<void>,
    options?: EventEmitterListenerOptions,
  ): void {
    this.#addAsync(event, listener, true, options);
  }

  #addSync<K extends keyof Events>(
    event: K,
    listener: (payload: Events[K]) => void,
    once: boolean,
    options?: EventEmitterListenerOptions,
  ): void {
    const signal: AbortSignal | undefined =
      options !== undefined ? options.signal : undefined;
    if (signal !== undefined && signal.aborted) return;
    const fnId = __fnId(listener);
    const key: string = event;
    const syncInvoke: __EmitterSyncInvoker = (slotPtr: MutPtr<u64>) => {
      let box: Events[K][] = [];
      unsafe {
        const minePtr = mutPtrOf(box) as MutPtr<u64>;
        const m0 = minePtr.read();
        const m1 = minePtr.offset(1).read();
        const m2 = minePtr.offset(2).read();
        const t0 = slotPtr.read();
        const t1 = slotPtr.offset(1).read();
        const t2 = slotPtr.offset(2).read();
        minePtr.write(t0);
        minePtr.offset(1).write(t1);
        minePtr.offset(2).write(t2);
        slotPtr.write(m0);
        slotPtr.offset(1).write(m1);
        slotPtr.offset(2).write(m2);
      }
      if (box.length > 0) {
        const payload = box.pop()!;
        listener(payload);
      }
    };
    const id = this.#nextId.add(1);
    const entry: __EmitterEntry = shared({
      id,
      fnId,
      typeTag: __emitterTypeVtable<Events[K]>(),
      isAsync: false,
      syncInvoke,
      asyncInvoke: undefined,
      once,
      fired: new Atomic<i64>(0),
      signal,
    });
    this.#pushEntry(key, entry);
  }

  #addAsync<K extends keyof Events>(
    event: K,
    listener: (payload: Events[K]) => Promise<void>,
    once: boolean,
    options?: EventEmitterListenerOptions,
  ): void {
    const signal: AbortSignal | undefined =
      options !== undefined ? options.signal : undefined;
    if (signal !== undefined && signal.aborted) return;
    const fnId = __fnId(listener);
    const key: string = event;
    const asyncInvoke: __EmitterAsyncInvoker = async (slotPtr: MutPtr<u64>) => {
      let box: Events[K][] = [];
      unsafe {
        const minePtr = mutPtrOf(box) as MutPtr<u64>;
        const m0 = minePtr.read();
        const m1 = minePtr.offset(1).read();
        const m2 = minePtr.offset(2).read();
        const t0 = slotPtr.read();
        const t1 = slotPtr.offset(1).read();
        const t2 = slotPtr.offset(2).read();
        minePtr.write(t0);
        minePtr.offset(1).write(t1);
        minePtr.offset(2).write(t2);
        slotPtr.write(m0);
        slotPtr.offset(1).write(m1);
        slotPtr.offset(2).write(m2);
      }
      if (box.length > 0) {
        const payload = box.pop()!;
        await listener(payload);
      }
    };
    const id = this.#nextId.add(1);
    const entry: __EmitterEntry = shared({
      id,
      fnId,
      typeTag: __emitterTypeVtable<Events[K]>(),
      isAsync: true,
      syncInvoke: undefined,
      asyncInvoke,
      once,
      fired: new Atomic<i64>(0),
      signal,
    });
    this.#pushEntry(key, entry);
  }

  #pushEntry(key: string, entry: __EmitterEntry): void {
    this.#listeners.update((map) => {
      const existing = map.get(key.clone());
      let list: __EmitterEntry[] = [];
      if (existing !== undefined) {
        for (const item of existing) {
          const dead =
            (item.signal !== undefined && item.signal!.aborted) ||
            item.fired.load() !== 0;
          if (!dead) list.push(item.clone());
        }
      }
      list.push(entry);
      map.set(key, list);
    });
  }

  #snapshot(key: Ref<string>, tag: u64): __EmitterEntry[] {
    return this.#listeners.update((map): __EmitterEntry[] => {
      const existing = map.get(key.clone());
      if (existing === undefined) return [];
      let run: __EmitterEntry[] = [];
      let kept: __EmitterEntry[] = [];
      for (const entry of existing) {
        const dead =
          (entry.signal !== undefined && entry.signal!.aborted) ||
          entry.fired.load() !== 0;
        if (dead) continue;
        kept.push(entry.clone());
        if (entry.typeTag === tag) run.push(entry.clone());
      }
      if (kept.length === 0) map.delete(key.clone());
      else map.set(key.clone(), kept);
      return run;
    });
  }

  #removeById(key: Ref<string>, removeId: i64): void {
    this.#listeners.update((map) => {
      const existing = map.get(key.clone());
      if (existing === undefined) return;
      let kept: __EmitterEntry[] = [];
      for (const item of existing) {
        if (item.id !== removeId) kept.push(item.clone());
      }
      if (kept.length === 0) map.delete(key.clone());
      else map.set(key.clone(), kept);
    });
  }

  #removeByFnId(key: string, targetFnId: u64): void {
    this.#listeners.update((map) => {
      const existing = map.get(key.clone());
      if (existing === undefined) return;
      let live: __EmitterEntry[] = [];
      let matchIdx: i64 = -1;
      for (const item of existing) {
        const dead =
          (item.signal !== undefined && item.signal!.aborted) ||
          item.fired.load() !== 0;
        if (dead) continue;
        if (item.fnId === targetFnId) matchIdx = live.length as i64;
        live.push(item.clone());
      }
      let kept: __EmitterEntry[] = [];
      let i: i64 = 0;
      for (const item of live) {
        if (i !== matchIdx) kept.push(item.clone());
        i++;
      }
      if (kept.length === 0) map.delete(key);
      else map.set(key, kept);
    });
  }

  emit<K extends keyof Events>(event: K, value: Events[K]): boolean {
    const key: string = event;
    const tag = __emitterTypeVtable<Events[K]>();
    const snapshot = this.#snapshot(key, tag);
    for (const entry of snapshot) {
      if (entry.isAsync) {
        panic(
          "EventEmitter.emit cannot run async listeners for '" +
            key +
            "'; use await emitAsync instead",
        );
      }
    }
    if (snapshot.length === 0) {
      if (key === "error") panic(__errorMessage(value));
      return false;
    }
    let holder: Events[K][] = [value];
    let ran = false;
    for (const entry of snapshot) {
      if (entry.signal !== undefined && entry.signal!.aborted) continue;
      if (entry.once) {
        if (entry.fired.compareExchange(0, 1) !== 0) continue;
        this.#removeById(key, entry.id);
      }
      ran = true;
      let box: Events[K][] = holder.slice();
      const slotPtr = unsafe { mutPtrOf(box) as MutPtr<u64> };
      entry.syncInvoke!(slotPtr);
    }
    if (!ran && key === "error") {
      const errVal = holder.pop()!;
      panic(__errorMessage(errVal));
    }
    return ran;
  }

  async emitAsync<K extends keyof Events>(
    event: K,
    value: Events[K],
  ): Promise<boolean> {
    const key: string = event;
    const tag = __emitterTypeVtable<Events[K]>();
    const snapshot = this.#snapshot(key, tag);
    if (snapshot.length === 0) {
      if (key === "error") panic(__errorMessage(value));
      return false;
    }
    let holder: Events[K][] = [value];
    let ran = false;
    for (const entry of snapshot) {
      if (entry.signal !== undefined && entry.signal!.aborted) continue;
      if (entry.once) {
        if (entry.fired.compareExchange(0, 1) !== 0) continue;
        this.#removeById(key, entry.id);
      }
      ran = true;
      let box: Events[K][] = holder.slice();
      const slotPtr = unsafe { mutPtrOf(box) as MutPtr<u64> };
      if (entry.isAsync) {
        const pending = entry.asyncInvoke!(slotPtr);
        await pending;
      } else {
        entry.syncInvoke!(slotPtr);
      }
    }
    if (!ran && key === "error") {
      const errVal = holder.pop()!;
      panic(__errorMessage(errVal));
    }
    return ran;
  }

  listenerCount(event: string): usize {
    return this.#listeners.update((map): usize => {
      const existing = map.get(event.clone());
      if (existing === undefined) return 0;
      let kept: __EmitterEntry[] = [];
      for (const entry of existing) {
        const dead =
          (entry.signal !== undefined && entry.signal!.aborted) ||
          entry.fired.load() !== 0;
        if (!dead) kept.push(entry.clone());
      }
      const count = kept.length;
      if (count === 0) map.delete(event);
      else map.set(event, kept);
      return count;
    });
  }

  removeAllListeners(event?: string): void {
    this.#listeners.update((map) => {
      if (event === undefined) map.clear();
      else map.delete(event!);
    });
  }
}
