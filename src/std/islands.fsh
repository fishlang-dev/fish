// Interactive JSX islands runtime: SSR marker wrapper with XSS-safe JSON escaping and
// lightweight reactive state hooks (`useState`, `useIslandEvent`) that run on both server SSR
// and browser JS bundles compiled by `fishc build --islands`.
type IslandEvent = {
  type: string;
  action: string;
  id: string;
  value: string;
  checked: boolean;
  payload: string;
  form: Record<string, string>;
};

type __IslandRuntime = {
  active: boolean;
  passId: i64;
  slots: string[];
  cursor: usize;
  dirty: boolean;
  event: IslandEvent;
};

function __islandEmptyEvent(): IslandEvent {
  return {
    type: "",
    action: "",
    id: "",
    value: "",
    checked: false,
    payload: "",
    form: {},
  };
}

// Lock-free counter of active client hydration passes. During native SSR this stays 0 so
// concurrent SSR requests return immediately without touching the global Lock.
const __islandActivePasses = new Atomic<i64>(0);
const __islandPassSeq = new Atomic<i64>(0);

const __islandState = new Lock<__IslandRuntime>({
  active: false,
  passId: 0,
  slots: [],
  cursor: 0,
  dirty: false,
  event: __islandEmptyEvent(),
});

// Escapes JSON so it cannot break out of an HTML attribute or `<script>` block.
function __islandSafeJson(json: string): string {
  return json
    .replaceAll("<", "\\u003c")
    .replaceAll(">", "\\u003e")
    .replaceAll("&", "\\u0026")
    .replaceAll("\u2028", "\\u2028")
    .replaceAll("\u2029", "\\u2029");
}

// Wraps server-rendered island HTML in a `<fish-island>` marker with escaped name and props.
function __islandWrap(name: string, propsJson: string, inner: Html): Html {
  const safeName = __htmlEscape(name);
  const safeProps = __htmlEscape(__islandSafeJson(propsJson));
  return Html.raw(
    '<fish-island data-island="' +
      safeName +
      '" data-props="' +
      safeProps +
      '">' +
      inner.toString() +
      "</fish-island>",
  );
}

// Begins a client hydration or event-dispatch render pass for one island instance.
function islandBeginPass(slotsJson: string, eventJson: string): void {
  let parsedSlots: string[] = [];
  try {
    parsedSlots = JSON.parse<string[]>(slotsJson);
  } catch (_e) {
    parsedSlots = [];
  }
  let parsedEvent = __islandEmptyEvent();
  try {
    parsedEvent = JSON.parse<IslandEvent>(eventJson);
  } catch (_e) {
    parsedEvent = __islandEmptyEvent();
  }
  const passId = __islandPassSeq.add(1) + 1;
  __islandState.update((s) => {
    s.active = true;
    s.passId = passId;
    s.cursor = 0;
    s.dirty = false;
    s.slots = parsedSlots;
    s.event = parsedEvent;
  });
  __islandActivePasses.add(1);
}

// Finishes a client render pass and returns the updated state slots and dirty flag as JSON.
function islandEndPass(): string {
  const out = __islandState.update((s) => {
    const encoded = JSON.stringify({
      slots: s.slots.clone(),
      dirty: s.dirty,
    });
    s.active = false;
    s.passId = 0;
    s.cursor = 0;
    s.dirty = false;
    s.slots = [];
    s.event = __islandEmptyEvent();
    return encoded;
  });
  if (__islandActivePasses.load() > 0) {
    __islandActivePasses.sub(1);
  }
  return out;
}

// Returns the current browser event during a client dispatch pass, or an empty event during SSR.
function useIslandEvent(): IslandEvent {
  if (__islandActivePasses.load() === 0) return __islandEmptyEvent();
  return __islandState.update((s) => {
    if (!s.active) return __islandEmptyEvent();
    return {
      type: s.event.type,
      action: s.event.action,
      id: s.event.id,
      value: s.event.value,
      checked: s.event.checked,
      payload: s.event.payload,
      form: s.event.form.clone(),
    };
  });
}

// Reactive state hook for `@client` islands. Returns `[initial, noop]` during SSR without
// taking any lock, and persists JSON-serialized state slots across event dispatches in the
// browser hydration runtime.
function useState<T>(initial: T): [T, (next: T) => void] {
  if (__islandActivePasses.load() === 0) {
    return [initial, (_next: T): void => {}];
  }
  const step = __islandState.update((s) => {
    if (!s.active)
      return { active: false, passId: 0 as i64, idx: 0 as usize, raw: "" };
    const idx = s.cursor;
    s.cursor = s.cursor + 1;
    if (idx < s.slots.length) {
      return { active: true, passId: s.passId, idx, raw: s.slots[idx]! };
    }
    return { active: true, passId: s.passId, idx, raw: "" };
  });
  if (!step.active) {
    return [initial, (_next: T): void => {}];
  }
  const idx = step.idx;
  const passId = step.passId;
  let current = initial;
  if (step.raw !== "") {
    try {
      current = JSON.parse<T>(step.raw);
    } catch (_e) {
      const encoded = JSON.stringify(current);
      __islandState.update((s) => {
        if (!s.active || s.passId !== passId) return;
        while (s.slots.length <= idx) s.slots.push("null");
        s.slots[idx] = encoded;
      });
    }
  } else {
    const encoded = JSON.stringify(current);
    __islandState.update((s) => {
      if (!s.active || s.passId !== passId) return;
      while (s.slots.length <= idx) s.slots.push("null");
      s.slots[idx] = encoded;
    });
  }
  return [
    current,
    move (next: T): void => {
      const encoded = JSON.stringify(next);
      __islandState.update((s) => {
        if (!s.active || s.passId !== passId) return;
        while (s.slots.length <= idx) s.slots.push("null");
        if (s.slots[idx]! !== encoded) {
          s.slots[idx] = encoded;
          s.dirty = true;
        }
      });
    },
  ];
}
