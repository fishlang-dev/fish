// Global Event, CustomEvent<T>, and EventTarget<Events> typed by an event map.
// Listeners own what they capture and are added through a `const` EventTarget;
// async and throwing listeners are refused while compiling.

type EventInit = {
  cancelable?: boolean;
};

type CustomEventInit<T> = {
  detail: T;
  cancelable?: boolean;
};

type EventListenerOptions = {
  once?: boolean;
  signal?: AbortSignal;
};

type AddEventListenerOptions = EventListenerOptions;

class __EventState {
  defaultPrevented: boolean = false;
  stopped: boolean = false;
}

class Event {
  type: string;
  cancelable: boolean;
  __state: Rc<__EventState>;

  constructor(type: string, options?: EventInit) {
    this.type = type;
    this.cancelable = options !== undefined && options.cancelable === true;
    this.__state = new Rc(new __EventState());
  }

  get defaultPrevented(): boolean {
    return this.__state.read((s) => s.defaultPrevented);
  }

  preventDefault(): void {
    if (!this.cancelable) return;
    this.__state.update((s) => {
      s.defaultPrevented = true;
    });
  }

  stopImmediatePropagation(): void {
    this.__state.update((s) => {
      s.stopped = true;
    });
  }
}

class CustomEvent<T> extends Event {
  detail: T;

  constructor(type: string, options: CustomEventInit<T>) {
    super(type, { cancelable: options.cancelable });
    this.detail = options.detail;
  }

  __shareClone(): CustomEvent<T> {
    let copy = new CustomEvent<T>(this.type.clone(), {
      detail: this.detail.clone(),
      cancelable: this.cancelable,
    });
    copy.__state = this.__state.clone();
    return copy;
  }
}

interface __EventTypeMarker {
  __mark(): void;
}

class __EventTypeTag<T> {
  __mark(): void {}
}

function __eventTypeVtable<T>(): u64 {
  const d: Dyn<__EventTypeMarker> = new __EventTypeTag<T>();
  const p = unsafe { ptrOf(d) as Ptr<u64> };
  return unsafe { p.offset(1).read() };
}

type __EventInvoker = (slotPtr: MutPtr<u64>) => void;

type __EventListenerEntry = shared<{
  id: i64;
  fnId: u64;
  typeTag: u64;
  invoke: __EventInvoker;
  once: boolean;
  fired: Atomic<i64>;
  removed: Atomic<i64>;
  signal: AbortSignal | undefined;
}>;

class EventTarget<Events> {
  #listeners: Lock<Map<string, __EventListenerEntry[]>> = new Lock<
    Map<string, __EventListenerEntry[]>
  >(new Map<string, __EventListenerEntry[]>());
  #nextId: Atomic<i64> = new Atomic<i64>(1);

  addEventListener<K extends keyof Events>(
    type: K,
    listener: (event: CustomEvent<Events[K]>) => void,
    options?: AddEventListenerOptions,
  ): void {
    let once = false;
    let signal: AbortSignal | undefined = undefined;
    if (options !== undefined) {
      once = options.once === true;
      signal = options.signal;
    }
    if (signal !== undefined && signal.aborted) return;
    const fnId = __fnId(listener);
    const key: string = type;
    const invoke: __EventInvoker = (slotPtr: MutPtr<u64>) => {
      let box = new Rc<CustomEvent<Events[K]>[]>([]);
      unsafe {
        const mine = (ptrOf(box) as Ptr<u64>).read();
        const theirs = slotPtr.read();
        (mutPtrOf(box) as MutPtr<u64>).write(theirs);
        slotPtr.write(mine);
      }
      if (box.read((xs) => xs.length > 0)) {
        const ev = box.update((xs): CustomEvent<Events[K]> => xs.pop()!);
        listener(ev);
      }
    };
    const id = this.#nextId.add(1);
    const entry: __EventListenerEntry = shared({
      id,
      fnId,
      typeTag: __eventTypeVtable<Events[K]>(),
      invoke,
      once,
      fired: new Atomic<i64>(0),
      removed: new Atomic<i64>(0),
      signal,
    });
    this.#listeners.update((map) => {
      const existing = map.get(key.clone());
      let list: __EventListenerEntry[] = [];
      let duplicate = false;
      if (existing !== undefined) {
        for (const item of existing) {
          const dead =
            (item.signal !== undefined && item.signal!.aborted) ||
            item.fired.load() !== 0 ||
            item.removed.load() !== 0;
          if (!dead) {
            if (item.fnId === fnId) duplicate = true;
            list.push(item.clone());
          }
        }
      }
      if (!duplicate) list.push(entry);
      map.set(key, list);
    });
  }

  removeEventListener<K extends keyof Events>(
    type: K,
    listener: (event: CustomEvent<Events[K]>) => void,
  ): void {
    const fnId = __fnId(listener);
    const key: string = type;
    this.#listeners.update((map) => {
      const existing = map.get(key.clone());
      if (existing === undefined) return;
      let kept: __EventListenerEntry[] = [];
      for (const item of existing) {
        if (item.fnId === fnId && item.removed.load() === 0) {
          item.removed.store(1);
          continue;
        }
        const dead =
          (item.signal !== undefined && item.signal!.aborted) ||
          item.fired.load() !== 0 ||
          item.removed.load() !== 0;
        if (!dead) kept.push(item.clone());
      }
      if (kept.length === 0) map.delete(key);
      else map.set(key, kept);
    });
  }

  dispatchEvent<T>(event: Ref<CustomEvent<T>>): boolean {
    const tag = __eventTypeVtable<T>();
    const snapshot = this.#listeners.update((map): __EventListenerEntry[] => {
      const existing = map.get(event.type.clone());
      if (existing === undefined) return [];
      let run: __EventListenerEntry[] = [];
      let kept: __EventListenerEntry[] = [];
      for (const entry of existing) {
        const dead =
          (entry.signal !== undefined && entry.signal!.aborted) ||
          entry.fired.load() !== 0 ||
          entry.removed.load() !== 0;
        if (dead) continue;
        kept.push(entry.clone());
        if (entry.typeTag === tag) run.push(entry.clone());
      }
      if (kept.length === 0) map.delete(event.type.clone());
      else map.set(event.type.clone(), kept);
      return run;
    });
    for (const entry of snapshot) {
      if (event.__state.read((s) => s.stopped)) break;
      if (entry.signal !== undefined && entry.signal!.aborted) continue;
      if (entry.removed.load() !== 0) continue;
      if (entry.once) {
        if (entry.fired.compareExchange(0, 1) !== 0) continue;
        const removeId = entry.id;
        this.#listeners.update((map) => {
          const existing = map.get(event.type.clone());
          if (existing === undefined) return;
          let kept: __EventListenerEntry[] = [];
          for (const item of existing) {
            if (item.id !== removeId) kept.push(item.clone());
          }
          if (kept.length === 0) map.delete(event.type.clone());
          else map.set(event.type.clone(), kept);
        });
      }
      let box = new Rc<CustomEvent<T>[]>([event.__shareClone()]);
      const slotPtr = unsafe { mutPtrOf(box) as MutPtr<u64> };
      entry.invoke(slotPtr);
    }
    return !event.defaultPrevented;
  }
}
