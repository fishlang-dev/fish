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

const __islandState = new Lock<__IslandRuntime>({
  active: false,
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
  __islandState.update((s) => {
    s.active = true;
    s.cursor = 0;
    s.dirty = false;
    s.slots = parsedSlots;
    s.event = parsedEvent;
  });
}

// Finishes a client render pass and returns the updated state slots and dirty flag as JSON.
function islandEndPass(): string {
  return __islandState.update((s) => {
    const out = JSON.stringify({
      slots: s.slots.clone(),
      dirty: s.dirty,
    });
    s.active = false;
    s.cursor = 0;
    s.dirty = false;
    s.slots = [];
    s.event = __islandEmptyEvent();
    return out;
  });
}

// Returns the current browser event during a client dispatch pass, or an empty event during SSR.
function useIslandEvent(): IslandEvent {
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

// Reactive state hook for `@client` islands. Returns `[initial, noop]` during SSR and persists
// JSON-serialized state slots across event dispatches in the browser hydration runtime.
function useState<T>(initial: T): [T, (next: T) => void] {
  const step = __islandState.update((s) => {
    if (!s.active) return { active: false, idx: 0 as usize, raw: "" };
    const idx = s.cursor;
    s.cursor = s.cursor + 1;
    if (idx < s.slots.length) {
      return { active: true, idx, raw: s.slots[idx]! };
    }
    return { active: true, idx, raw: "" };
  });
  if (!step.active) {
    return [initial, (_next: T): void => {}];
  }
  const idx = step.idx;
  let current = initial;
  if (step.raw !== "") {
    try {
      current = JSON.parse<T>(step.raw);
    } catch (_e) {
      const encoded = JSON.stringify(current);
      __islandState.update((s) => {
        while (s.slots.length <= idx) s.slots.push("null");
        s.slots[idx] = encoded;
      });
    }
  } else {
    const encoded = JSON.stringify(current);
    __islandState.update((s) => {
      while (s.slots.length <= idx) s.slots.push("null");
      s.slots[idx] = encoded;
    });
  }
  return [
    current,
    move (next: T): void => {
      const encoded = JSON.stringify(next);
      __islandState.update((s) => {
        if (!s.active) return;
        while (s.slots.length <= idx) s.slots.push("null");
        if (s.slots[idx]! !== encoded) {
          s.slots[idx] = encoded;
          s.dirty = true;
        }
      });
    },
  ];
}
