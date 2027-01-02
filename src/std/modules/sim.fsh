declare function fsh_rt_sim_enabled(): i32;
declare function fsh_rt_sim_seed(): u64;
declare function fsh_rt_sim_now(): i64;
declare function fsh_rt_sim_advance(ms: i64): void;
declare function fsh_rt_sim_partition(a: Ptr<u8>, b: Ptr<u8>): void;
declare function fsh_rt_sim_heal(a: Ptr<u8>, b: Ptr<u8>): void;
declare function fsh_rt_sim_set_delay(minMs: i64, maxMs: i64): void;
declare function fsh_rt_sim_set_drop_rate(rate: f64): void;
declare function fsh_rt_sim_reset_faults(): void;
declare function fsh_rt_sim_fs_set_faults(
  diskFull: i32,
  diskLimit: i64,
  ioErrorRate: f64,
  partialWriteRate: f64,
  slowFsyncMinMs: i64,
  slowFsyncMaxMs: i64,
): void;
declare function fsh_rt_sim_fs_reset_faults(): void;
declare function fsh_rt_sim_fs_reset(): void;

// Whether the runtime is executing in deterministic simulation mode (FISH_SIM_SEED set).
export function enabled(): boolean {
  return unsafe { fsh_rt_sim_enabled() !== 0 };
}

// The active simulation seed (0 when simulation mode is not enabled).
export function seed(): u64 {
  return unsafe { fsh_rt_sim_seed() };
}

// Current virtual monotonic clock in milliseconds (or real monotonic ms outside sim mode).
export function now(): i64 {
  return unsafe { fsh_rt_sim_now() };
}

// Advances the virtual clock by ms milliseconds and fires any newly due timers and network events.
export function advance(ms: i64): void {
  unsafe {
    fsh_rt_sim_advance(ms);
  }
}

// Injects a symmetric network partition between endpoints a and b (host, host:port, or "*").
export function partition(a: string, b: string): void {
  assert(
    !a.startsWith("@") && !b.startsWith("@"),
    "std:sim endpoint cannot start with '@'",
  );
  unsafe {
    fsh_rt_sim_partition(cString(a), cString(b));
  }
}

// Removes a symmetric network partition between endpoints a and b.
export function heal(a: string, b: string): void {
  assert(
    !a.startsWith("@") && !b.startsWith("@"),
    "std:sim endpoint cannot start with '@'",
  );
  unsafe {
    fsh_rt_sim_heal(cString(a), cString(b));
  }
}

// Sets simulated network latency range in milliseconds for virtual TCP delivery.
export function setDelay(minMs: i64, maxMs: i64 = minMs): void {
  unsafe {
    fsh_rt_sim_set_delay(minMs, maxMs);
  }
}

// Sets simulated network drop/reset probability in [0.0, 1.0] for virtual TCP operations.
export function setDropRate(rate: f64): void {
  unsafe {
    fsh_rt_sim_set_drop_rate(rate);
  }
}

// Clears all partitions, delays, drop-rate, and filesystem faults.
export function resetFaults(): void {
  unsafe {
    fsh_rt_sim_reset_faults();
  }
}

export type FsFaultOptions = {
  diskFull?: boolean;
  diskLimitBytes?: i64;
  ioErrorRate?: f64;
  partialWriteRate?: f64;
  slowFsyncMs?: i64;
  slowFsyncMaxMs?: i64;
};

// Configures injectable faults on the in-memory simulated filesystem (active under FISH_SIM_SEED).
// Omitted fields keep their current setting; pass resetFsFaults() or resetFaults() to clear all.
export function setFsFaults(options: FsFaultOptions): void {
  const diskFull: i32 =
    options.diskFull === undefined ? -1 : options.diskFull ? 1 : 0;
  const diskLimit: i64 = options.diskLimitBytes ?? -2;
  const ioErrorRate: f64 = options.ioErrorRate ?? -1.0;
  const partialWriteRate: f64 = options.partialWriteRate ?? -1.0;
  const slowFsyncMinMs: i64 = options.slowFsyncMs ?? -1;
  const slowFsyncMaxMs: i64 = options.slowFsyncMaxMs ?? -1;
  unsafe {
    fsh_rt_sim_fs_set_faults(
      diskFull,
      diskLimit,
      ioErrorRate,
      partialWriteRate,
      slowFsyncMinMs,
      slowFsyncMaxMs,
    );
  }
}

// Clears all injected filesystem faults without wiping the in-memory filesystem contents.
export function resetFsFaults(): void {
  unsafe {
    fsh_rt_sim_fs_reset_faults();
  }
}

// Resets the in-memory simulated filesystem back to an empty root (with /tmp) and cwd "/".
export function resetFs(): void {
  unsafe {
    fsh_rt_sim_fs_reset();
  }
}

// Sets the calling task's virtual source IP in simulation mode (inherited by spawned child tasks).
// Pass an empty string to clear the override and fall back to loopback.
export function setNodeIp(ip: string): void {
  unsafe {
    fsh_rt_sim_partition(cString("@node.ip"), cString(ip));
  }
}

// Registers a simulated DNS hostname -> virtual IP mapping (used by TcpStream.connect,
// UdpSocket.send, and dns.lookup under FISH_SIM_SEED).
export function registerHost(hostname: string, ip: string): void {
  if (hostname.length === 0 || ip.length === 0) return;
  unsafe {
    fsh_rt_sim_partition(cString(`@dns:${hostname}`), cString(ip));
  }
}

// Removes a simulated DNS hostname mapping.
export function unregisterHost(hostname: string): void {
  if (hostname.length === 0) return;
  unsafe {
    fsh_rt_sim_heal(cString(`@dns:${hostname}`), cString(""));
  }
}

// Clears all simulated DNS hostname mappings.
export function clearHosts(): void {
  unsafe {
    fsh_rt_sim_heal(cString("@dns"), cString(""));
  }
}

// Injects a directional (asymmetric) partition blocking traffic from `from` to `to`,
// while leaving traffic from `to` to `from` unblocked.
export function partitionOneWay(from: string, to: string): void {
  assert(
    !from.startsWith("@") && !to.startsWith("@"),
    "std:sim endpoint cannot start with '@'",
  );
  unsafe {
    fsh_rt_sim_partition(cString(`@dir:${from}`), cString(to));
  }
}

// Removes a directional partition blocking traffic from `from` to `to`.
export function healOneWay(from: string, to: string): void {
  assert(
    !from.startsWith("@") && !to.startsWith("@"),
    "std:sim endpoint cannot start with '@'",
  );
  unsafe {
    fsh_rt_sim_heal(cString(`@dir:${from}`), cString(to));
  }
}

export type LinkFaultOptions = {
  delayMinMs?: i64;
  delayMaxMs?: i64;
  dropRate?: f64;
  reorderRate?: f64;
  directional?: boolean;
};

// Configures per-link delay, drop rate, and/or UDP reorder rate between endpoints `from` and `to`
// (host, host:port, or "*"). Symmetric by default; set `directional: true` for `from -> to` only.
export function setLinkFaults(
  from: string,
  to: string,
  options: LinkFaultOptions,
): void {
  assert(
    !from.startsWith("@") &&
      !to.startsWith("@") &&
      !from.includes("|") &&
      !to.includes("|"),
    "std:sim link endpoint cannot start with '@' or contain '|'",
  );
  const dir = options.directional === true ? "1" : "0";
  if (options.delayMinMs !== undefined || options.delayMaxMs !== undefined) {
    const minMs: i64 = options.delayMinMs ?? options.delayMaxMs ?? 0;
    const maxMs: i64 = options.delayMaxMs ?? minMs;
    const spec = `${from}|${to}|${dir}|${minMs}|${maxMs}`;
    unsafe {
      fsh_rt_sim_partition(cString("@link.delay"), cString(spec));
    }
  }
  if (options.dropRate !== undefined) {
    const rate: f64 = options.dropRate!;
    const spec = `${from}|${to}|${dir}|${rate}`;
    unsafe {
      fsh_rt_sim_partition(cString("@link.drop"), cString(spec));
    }
  }
  if (options.reorderRate !== undefined) {
    const rate: f64 = options.reorderRate!;
    const spec = `${from}|${to}|${dir}|${rate}`;
    unsafe {
      fsh_rt_sim_partition(cString("@link.reorder"), cString(spec));
    }
  }
}

// Clears per-link fault rules between `from` and `to`.
export function clearLinkFaults(
  from: string,
  to: string,
  directional: boolean = false,
): void {
  assert(
    !from.startsWith("@") &&
      !to.startsWith("@") &&
      !from.includes("|") &&
      !to.includes("|"),
    "std:sim link endpoint cannot start with '@' or contain '|'",
  );
  const dir = directional ? "1" : "0";
  const spec = `${from}|${to}|${dir}`;
  unsafe {
    fsh_rt_sim_heal(cString("@link"), cString(spec));
  }
}

// Clears all per-link fault rules without touching global delay/drop settings or partitions.
export function clearAllLinkFaults(): void {
  unsafe {
    fsh_rt_sim_heal(cString("@link"), cString(""));
  }
}

export type SimEvent = {
  timeMs: i64;
  node: string;
  kind: string;
  detail: string;
};

type __SimShared = {
  hosts: Lock<Map<string, string>>;
  eventLog: Lock<SimEvent[]>;
  running: Lock<Map<string, boolean>>;
  stopping: Lock<Map<string, boolean>>;
};

export class SimNodeContext {
  readonly name: string;
  readonly ip: string;
  readonly signal: AbortSignal;
  readonly restartCount: i64;
  private state: shared<__SimShared>;

  constructor(
    name: string,
    ip: string,
    signal: AbortSignal,
    restartCount: i64,
    state: shared<__SimShared>,
  ) {
    this.name = name;
    this.ip = ip;
    this.signal = signal;
    this.restartCount = restartCount;
    this.state = state;
  }

  // Records a deterministic event entry attributed to this node at the current virtual clock.
  log(this: Ref<this>, kind: string, detail: string): void {
    const nodeName = this.name.clone();
    const ts = now();
    this.state.eventLog.update((events) => {
      events.push({ timeMs: ts, node: nodeName, kind, detail });
    });
  }

  // Resolves a registered service name or hostname alias to its virtual IP.
  resolve(this: Ref<this>, nameOrHost: string): string | undefined {
    let found: string | undefined = undefined;
    this.state.hosts.update((m) => {
      const hit = m.get(nameOrHost);
      if (hit !== undefined) found = hit.clone();
    });
    return found;
  }

  // Returns true once this node has been crashed or stopped.
  isAborted(this: Ref<this>): boolean {
    return this.signal.aborted;
  }
}

export type SimNodeHandler = (ctx: SimNodeContext) => Promise<void> throws IoError;

class __SimNodeEntry {
  name: string;
  ip: string;
  handler: SimNodeHandler;
  restarts: i64;
  controller: AbortController | undefined;
  handles: JoinHandle<void>[];

  constructor(name: string, ip: string, handler: SimNodeHandler) {
    this.name = name;
    this.ip = ip;
    this.handler = handler;
    this.restarts = 0;
    this.controller = undefined;
    this.handles = [];
  }
}

type __SimClusterInner = {
  entries: __SimNodeEntry[];
  nextHostId: i64;
};

async function __simRunNode(
  name: string,
  ip: string,
  ctx: SimNodeContext,
  handler: SimNodeHandler,
  state: shared<__SimShared>,
): Promise<void> {
  setNodeIp(ip);
  try {
    await handler(ctx);
  } catch (_e) {
    // Node exited with an I/O error (for example during crash or partition).
  } finally {
    const k = name.clone();
    state.running.update((m) => {
      m.set(k, false);
    });
  }
}

function __simResolveEndpoint(
  state: Ref<shared<__SimShared>>,
  endpoint: string,
): string {
  if (endpoint === "*" || endpoint.length === 0) return endpoint;
  let direct: string | undefined = undefined;
  state.hosts.update((m) => {
    const hit = m.get(endpoint);
    if (hit !== undefined) direct = hit.clone();
  });
  if (direct !== undefined) return direct!;

  // Support "serviceName:port" by resolving the host prefix when not bracketed IPv6.
  if (!endpoint.startsWith("[")) {
    const colon = endpoint.indexOf(":");
    if (colon > 0 && endpoint.indexOf(":", colon + 1) < 0) {
      const hostPart = endpoint.slice(0, colon);
      const portPart = endpoint.slice(colon);
      let mapped: string | undefined = undefined;
      state.hosts.update((m) => {
        const hit = m.get(hostPart);
        if (hit !== undefined) mapped = hit.clone();
      });
      if (mapped !== undefined) return `${mapped!}${portPart}`;
    }
  }
  return endpoint;
}

function __simFindIndex(entries: Ref<__SimNodeEntry[]>, name: string): i64 {
  for (let i: usize = 0; i < entries.length; i++) {
    if (entries[i]!.name === name) return i as i64;
  }
  return -1;
}

function __simAllocIp(inner: Mut<__SimClusterInner>): string {
  const id = inner.nextHostId;
  inner.nextHostId = id + 1;
  const third = Math.floor(id / 254) % 256;
  const fourth = (id % 254) + 1;
  return `10.0.${third}.${fourth}`;
}

// Multi-service deterministic simulation cluster. Registers named services with distinct
// virtual IPs and simulated DNS hostnames, injects symmetric/asymmetric partitions and per-link
// faults, manages independent node start/crash/restart lifecycles, and records a deterministic
// event log reproducible from FISH_SIM_SEED.
function __simClearHosts(state: Ref<shared<__SimShared>>): void {
  state.hosts.update((m) => {
    m.clear();
  });
}

async function __simFinishCrash(
  name: string,
  handle: JoinHandle<void>,
  state: shared<__SimShared>,
): Promise<void> {
  try {
    await sleep(0);
    handle.abort();
    try {
      await handle.join();
    } catch (_e) {
      // Expected when the node task was aborted.
    }
  } finally {
    const sk = name.clone();
    state.stopping.update((m) => {
      m.set(sk, false);
    });
    const rk = name.clone();
    state.running.update((m) => {
      m.set(rk, false);
    });
  }
}

export class SimCluster {
  private inner: Lock<__SimClusterInner> = new Lock<__SimClusterInner>({
    entries: [],
    nextHostId: 1,
  });
  private state: shared<__SimShared> = shared<__SimShared>({
    hosts: new Lock<Map<string, string>>(new Map<string, string>()),
    eventLog: new Lock<SimEvent[]>([]),
    running: new Lock<Map<string, boolean>>(new Map<string, boolean>()),
    stopping: new Lock<Map<string, boolean>>(new Map<string, boolean>()),
  });

  // Registers a named service node with an explicit virtual IP and async handler.
  node(
    this: Ref<this>,
    name: string,
    ip: string,
    handler: SimNodeHandler,
  ): void {
    let resolvedIp = "";
    const nodeName = name.clone();
    const rawIp = ip.clone();
    this.inner.update((inner) => {
      const chosen = rawIp.length > 0 ? rawIp : __simAllocIp(inner);
      resolvedIp = chosen.clone();
      const existing = __simFindIndex(inner.entries, nodeName);
      if (existing >= 0) {
        const idx = existing as usize;
        inner.entries[idx]!.ip = chosen;
        inner.entries[idx]!.handler = handler;
      } else {
        inner.entries.push(
          new __SimNodeEntry(nodeName.clone(), chosen, handler),
        );
      }
    });
    registerHost(name, resolvedIp);
    const key = name.clone();
    const val = resolvedIp.clone();
    this.state.hosts.update((m) => {
      m.set(key, val);
    });
    const runKey = name.clone();
    this.state.running.update((m) => {
      if (m.get(runKey) === undefined) m.set(runKey, false);
    });
    this.record(name, "node.register", resolvedIp);
  }

  // Registers a named service node, auto-assigning a distinct 10.0.x.y virtual IP if omitted.
  addNode(
    this: Ref<this>,
    name: string,
    handler: SimNodeHandler,
    ip?: string,
  ): string {
    let chosen = "";
    if (ip !== undefined && ip!.length > 0) {
      chosen = ip!;
    } else {
      this.inner.update((inner) => {
        chosen = __simAllocIp(inner);
      });
    }
    this.node(name, chosen.clone(), handler);
    return chosen;
  }

  // Registers an additional simulated DNS hostname alias for a node name or virtual IP.
  addAlias(this: Ref<this>, alias: string, targetNameOrIp: string): void {
    const targetIp = __simResolveEndpoint(this.state, targetNameOrIp);
    registerHost(alias, targetIp);
    const k = alias.clone();
    const v = targetIp.clone();
    this.state.hosts.update((m) => {
      m.set(k, v);
    });
  }

  // Resolves a registered service name or hostname alias to its virtual IP.
  resolve(this: Ref<this>, nameOrHost: string): string | undefined {
    let found: string | undefined = undefined;
    this.state.hosts.update((m) => {
      const hit = m.get(nameOrHost);
      if (hit !== undefined) found = hit.clone();
    });
    return found;
  }

  // Returns the virtual IP assigned to `name`, or "" if not registered.
  ipOf(this: Ref<this>, name: string): string {
    let found = "";
    this.inner.update((inner) => {
      const idx = __simFindIndex(inner.entries, name);
      if (idx >= 0) found = inner.entries[idx as usize]!.ip.clone();
    });
    return found;
  }

  // Starts a registered service node if it is not already running or stopping.
  async start(this: Ref<this>, name: string): Promise<void> {
    if (this.isRunning(name)) return;
    let isStopping = false;
    this.state.stopping.update((m) => {
      const v = m.get(name);
      if (v !== undefined) isStopping = v!;
    });
    if (isStopping) return;
    let startedDetail = "";
    let didStart = false;
    let ipCopy = "";
    let nameCopy = "";
    let handlerRef: SimNodeHandler | undefined = undefined;
    let ctxRef: SimNodeContext | undefined = undefined;
    const stateClone = this.state.clone();
    this.inner.update((inner) => {
      const idx = __simFindIndex(inner.entries, name);
      if (idx < 0) return;
      const i = idx as usize;
      inner.entries[i]!.handles.length = 0;
      inner.entries[i]!.controller = undefined;
      const ctrl = new AbortController();
      const sig = ctrl.signal;
      ctxRef = new SimNodeContext(
        inner.entries[i]!.name.clone(),
        inner.entries[i]!.ip.clone(),
        sig,
        inner.entries[i]!.restarts,
        stateClone.clone(),
      );
      const runKey = inner.entries[i]!.name.clone();
      stateClone.running.update((m) => {
        m.set(runKey, true);
      });
      ipCopy = inner.entries[i]!.ip.clone();
      nameCopy = inner.entries[i]!.name.clone();
      handlerRef = inner.entries[i]!.handler.clone();
      inner.entries[i]!.controller = ctrl;
      startedDetail = `${inner.entries[i]!.ip}#${inner.entries[i]!.restarts}`;
      didStart = true;
    });
    if (didStart && handlerRef !== undefined && ctxRef !== undefined) {
      const handle = spawn(
        __simRunNode(nameCopy, ipCopy, ctxRef!, handlerRef!, stateClone),
      );
      this.inner.update((inner) => {
        const idx = __simFindIndex(inner.entries, name);
        if (idx >= 0) {
          inner.entries[idx as usize]!.handles.push(handle);
        }
      });
      this.record(name, "node.start", startedDetail);
    }
  }

  // Starts all registered service nodes that are not currently running.
  async startAll(this: Ref<this>): Promise<void> {
    let names: string[] = [];
    this.inner.update((inner) => {
      for (let i: usize = 0; i < inner.entries.length; i++) {
        names.push(inner.entries[i]!.name.clone());
      }
    });
    for (let i: usize = 0; i < names.length; i++) {
      await this.start(names[i]!.clone());
    }
  }

  // Crashes a single running service node by aborting its AbortController and task handle,
  // leaving all other nodes running.
  async crash(this: Ref<this>, name: string): Promise<void> {
    let found = false;
    let ipCopy = "";
    let ctrl: AbortController | undefined = undefined;
    let handle: JoinHandle<void> | undefined = undefined;
    this.inner.update((inner) => {
      const idx = __simFindIndex(inner.entries, name);
      if (idx < 0) return;
      found = true;
      const i = idx as usize;
      ipCopy = inner.entries[i]!.ip.clone();
      if (inner.entries[i]!.controller !== undefined) {
        ctrl = inner.entries[i]!.controller!.clone();
      }
      inner.entries[i]!.controller = undefined;
      if (inner.entries[i]!.handles.length > 0) {
        handle = inner.entries[i]!.handles.pop();
      }
    });
    if (!found) return;
    if (ctrl !== undefined) {
      ctrl!.abort();
    }
    this.record(name, "node.crash", ipCopy);
    if (handle === undefined) {
      const rk = name.clone();
      this.state.running.update((m) => {
        m.set(rk, false);
      });
      return;
    }
    const sk = name.clone();
    this.state.stopping.update((m) => {
      m.set(sk, true);
    });
    const stateClone = this.state.clone();
    await __simFinishCrash(name.clone(), handle!, stateClone);
  }

  // Crashes (if running) and restarts a single service node with a fresh AbortController.
  async restart(this: Ref<this>, name: string): Promise<void> {
    await this.crash(name);
    let detail = "";
    let exists = false;
    this.inner.update((inner) => {
      const idx = __simFindIndex(inner.entries, name);
      if (idx < 0) return;
      exists = true;
      inner.entries[idx as usize]!.restarts =
        inner.entries[idx as usize]!.restarts + 1;
      detail = `${inner.entries[idx as usize]!.ip}#${inner.entries[idx as usize]!.restarts}`;
    });
    if (!exists) return;
    await this.start(name);
    this.record(name, "node.restart", detail);
  }

  // Cleanly stops all running nodes, clears registered DNS entries, and resets network faults.
  async stopAll(this: Ref<this>): Promise<void> {
    let toStop: string[] = [];
    this.inner.update((inner) => {
      for (let i: usize = 0; i < inner.entries.length; i++) {
        if (
          inner.entries[i]!.handles.length > 0 ||
          inner.entries[i]!.controller !== undefined
        ) {
          toStop.push(inner.entries[i]!.name.clone());
        }
      }
    });
    for (let i: usize = 0; i < toStop.length; i++) {
      await this.crash(toStop[i]!.clone());
    }
    clearHosts();
    __simClearHosts(this.state);
    resetFaults();
  }

  // Returns whether the named node is currently running.
  isRunning(this: Ref<this>, name: string): boolean {
    let alive = false;
    this.state.running.update((m) => {
      const v = m.get(name);
      if (v !== undefined) alive = v!;
    });
    return alive;
  }

  // Returns how many times the named node has been restarted.
  restartCount(this: Ref<this>, name: string): i64 {
    let count: i64 = 0;
    this.inner.update((inner) => {
      const idx = __simFindIndex(inner.entries, name);
      if (idx >= 0) count = inner.entries[idx as usize]!.restarts;
    });
    return count;
  }

  // Partitions two nodes or endpoints (accepts service names, "name:port", IPs, or "*").
  // Set `directional: true` to block only `a -> b` while allowing `b -> a`.
  partition(
    this: Ref<this>,
    a: string,
    b: string,
    directional: boolean = false,
  ): void {
    const epA = __simResolveEndpoint(this.state, a);
    const epB = __simResolveEndpoint(this.state, b);
    if (directional) {
      partitionOneWay(epA, epB);
      this.record("net", "partition.one_way", `${a}(${epA})->${b}(${epB})`);
    } else {
      partition(epA, epB);
      this.record("net", "partition", `${a}(${epA})<->${b}(${epB})`);
    }
  }

  // Heals a symmetric or directional partition between two nodes or endpoints.
  heal(
    this: Ref<this>,
    a: string,
    b: string,
    directional: boolean = false,
  ): void {
    const epA = __simResolveEndpoint(this.state, a);
    const epB = __simResolveEndpoint(this.state, b);
    if (directional) {
      healOneWay(epA, epB);
      this.record("net", "heal.one_way", `${a}(${epA})->${b}(${epB})`);
    } else {
      heal(epA, epB);
      this.record("net", "heal", `${a}(${epA})<->${b}(${epB})`);
    }
  }

  // Configures per-link delay, drop rate, and/or UDP reorder rate between two nodes or endpoints.
  setLinkFaults(
    this: Ref<this>,
    a: string,
    b: string,
    options: LinkFaultOptions,
  ): void {
    const epA = __simResolveEndpoint(this.state, a);
    const epB = __simResolveEndpoint(this.state, b);
    setLinkFaults(epA, epB, options);
    this.record("net", "link_faults", `${a}(${epA})->${b}(${epB})`);
  }

  // Clears per-link faults between two nodes or endpoints.
  clearLinkFaults(
    this: Ref<this>,
    a: string,
    b: string,
    directional: boolean = false,
  ): void {
    const epA = __simResolveEndpoint(this.state, a);
    const epB = __simResolveEndpoint(this.state, b);
    clearLinkFaults(epA, epB, directional);
    this.record("net", "clear_link_faults", `${a}(${epA})->${b}(${epB})`);
  }

  // Clears all partitions, global delays/drop-rates, per-link faults, and filesystem faults.
  resetFaults(this: Ref<this>): void {
    resetFaults();
    this.record("net", "reset_faults", "*");
  }

  // Appends an event entry to the cluster's deterministic event log.
  record(this: Ref<this>, node: string, kind: string, detail: string): void {
    const ts = now();
    this.state.eventLog.update((events) => {
      events.push({ timeMs: ts, node, kind, detail });
    });
  }

  // Returns a snapshot copy of all recorded simulation events in order.
  events(this: Ref<this>): SimEvent[] {
    let out: SimEvent[] = [];
    this.state.eventLog.update((events) => {
      for (let i: usize = 0; i < events.length; i++) {
        out.push({
          timeMs: events[i]!.timeMs,
          node: events[i]!.node.clone(),
          kind: events[i]!.kind.clone(),
          detail: events[i]!.detail.clone(),
        });
      }
    });
    return out;
  }

  // Formats the deterministic event log as newline-separated lines for replay verification.
  formatEvents(this: Ref<this>): string {
    const list = this.events();
    let lines: string[] = [];
    for (let i: usize = 0; i < list.length; i++) {
      lines.push(
        `[t=${list[i]!.timeMs}] ${list[i]!.node} ${list[i]!.kind}: ${list[i]!.detail}`,
      );
    }
    return lines.join("\n");
  }

  // Clears all recorded events from the cluster's event log.
  clearEvents(this: Ref<this>): void {
    this.state.eventLog.update((events) => {
      events.length = 0;
    });
  }
}

// Creates a new multi-service simulation cluster.
export function cluster(): SimCluster {
  return new SimCluster();
}
