// What `--target browser` writes beside its module: an ES module giving it the WASI preview 1 calls
// it makes, so the program runs in a page as it does under a WASI runtime. Standard output and
// error go to callbacks, the console's by default, a line at a time; there are no files, so every
// call on a path or a directory answers that there's no such descriptor.

// Every call WASI preview 1 defines, which a module may import. Those the loader doesn't serve
// answer ENOSYS.
export const WASI_CALLS = [
  "args_get",
  "args_sizes_get",
  "environ_get",
  "environ_sizes_get",
  "clock_res_get",
  "clock_time_get",
  "fd_advise",
  "fd_allocate",
  "fd_close",
  "fd_datasync",
  "fd_fdstat_get",
  "fd_fdstat_set_flags",
  "fd_fdstat_set_rights",
  "fd_filestat_get",
  "fd_filestat_set_size",
  "fd_filestat_set_times",
  "fd_pread",
  "fd_prestat_get",
  "fd_prestat_dir_name",
  "fd_pwrite",
  "fd_read",
  "fd_readdir",
  "fd_renumber",
  "fd_seek",
  "fd_sync",
  "fd_tell",
  "fd_write",
  "path_create_directory",
  "path_filestat_get",
  "path_filestat_set_times",
  "path_link",
  "path_open",
  "path_readlink",
  "path_remove_directory",
  "path_rename",
  "path_symlink",
  "path_unlink_file",
  "poll_oneoff",
  "proc_exit",
  "proc_raise",
  "sched_yield",
  "random_get",
  "sock_accept",
  "sock_recv",
  "sock_send",
  "sock_shutdown",
];

// The files a browser build writes for `out`: the module and its loader, named alike.
export function browserFiles(out: string): { module: string; loader: string } {
  const base = out.replace(/\.(js|mjs|wasm)$/, "");
  return { module: `${base}.wasm`, loader: `${base}.js` };
}

// The loader for the module named `module`, found beside it; an edge build's also answers a
// Workers fetch through the module.
export function loader(module: string, edge = false): string {
  const text =
    LOADER.replace("__FISH_MODULE__", JSON.stringify(module)).replace(
      "__WASI_CALLS__",
      JSON.stringify(WASI_CALLS),
    ) + CRDT_CLIENT;
  return edge
    ? text + EDGE.replace("__FISH_MODULE__", JSON.stringify(`./${module}`))
    : text;
}

// poll_oneoff can't block a page's main thread, so a sleep there spins until its deadline; in a
// worker, where Atomics.wait may block, it waits.
const LOADER = String.raw`// Runs a Fish program built with 'fishc build --target browser'.
//   import { run } from "./app.js";
//   const code = await run({ args: ["a"], env: { KEY: "v" }, stdout: (line) => ..., stderr: (line) => ... });
const MODULE = __FISH_MODULE__;
const CALLS = __WASI_CALLS__;
const ESUCCESS = 0, EBADF = 8, EINVAL = 28, ENOSYS = 52, ESPIPE = 70;

class Exit {
  constructor(code) {
    this.code = code;
  }
}

function lines(write) {
  const decoder = new TextDecoder();
  let pending = "";
  return {
    push(bytes) {
      pending += decoder.decode(bytes, { stream: true });
      let at;
      while ((at = pending.indexOf("\n")) >= 0) {
        write(pending.slice(0, at));
        pending = pending.slice(at + 1);
      }
    },
    flush() {
      pending += decoder.decode();
      if (pending !== "") write(pending);
      pending = "";
    },
  };
}

function strings(list) {
  const encoder = new TextEncoder();
  return list.map((s) => {
    const bytes = encoder.encode(s);
    const out = new Uint8Array(bytes.length + 1);
    out.set(bytes);
    return out;
  });
}

let sleeper;
function sleepUntil(deadline) {
  for (;;) {
    const left = deadline - performance.now();
    if (left <= 0) return;
    try {
      sleeper ??= new Int32Array(new SharedArrayBuffer(4));
      Atomics.wait(sleeper, 0, 0, left);
    } catch (_e) {
      while (performance.now() < deadline) {}
    }
  }
}

export async function run(options = {}) {
  const args = strings([MODULE, ...(options.args ?? [])]);
  const env = strings(Object.entries(options.env ?? {}).map(([k, v]) => k + "=" + v));
  const out = lines(options.stdout ?? ((line) => console.log(line)));
  const err = lines(options.stderr ?? ((line) => console.error(line)));
  let input = options.stdin ?? new Uint8Array(0);
  let memory;
  const view = () => new DataView(memory.buffer);
  const bytes = () => new Uint8Array(memory.buffer);
  const table = (list) => ({
    sizes(countAt, sizeAt) {
      view().setUint32(countAt, list.length, true);
      view().setUint32(sizeAt, list.reduce((n, s) => n + s.length, 0), true);
      return ESUCCESS;
    },
    get(pointersAt, bufferAt) {
      for (const s of list) {
        view().setUint32(pointersAt, bufferAt, true);
        bytes().set(s, bufferAt);
        pointersAt += 4;
        bufferAt += s.length;
      }
      return ESUCCESS;
    },
  });
  const argv = table(args), environ = table(env);
  const now = (id) => (id === 0 ? BigInt(Date.now()) * 1000000n : BigInt(Math.round(performance.now() * 1e6)));
  const wasi = {
    args_sizes_get: argv.sizes,
    args_get: argv.get,
    environ_sizes_get: environ.sizes,
    environ_get: environ.get,
    clock_res_get(_id, at) {
      view().setBigUint64(at, 1000n, true);
      return ESUCCESS;
    },
    clock_time_get(id, _precision, at) {
      if (id > 3) return EINVAL;
      view().setBigUint64(at, now(id), true);
      return ESUCCESS;
    },
    fd_fdstat_get(fd, at) {
      if (fd > 2) return EBADF;
      const v = view();
      v.setUint8(at, 2);
      v.setUint16(at + 2, 0, true);
      v.setBigUint64(at + 8, 0xffffffffn, true);
      v.setBigUint64(at + 16, 0n, true);
      return ESUCCESS;
    },
    fd_prestat_get: () => EBADF,
    fd_close: (fd) => (fd > 2 ? EBADF : ESUCCESS),
    fd_seek: (fd) => (fd > 2 ? EBADF : ESPIPE),
    fd_sync: (fd) => (fd > 2 ? EBADF : ESUCCESS),
    fd_write(fd, iovs, count, writtenAt) {
      if (fd !== 1 && fd !== 2) return EBADF;
      let written = 0;
      for (let i = 0; i < count; i++) {
        const base = view().getUint32(iovs + i * 8, true);
        const length = view().getUint32(iovs + i * 8 + 4, true);
        (fd === 1 ? out : err).push(bytes().slice(base, base + length));
        written += length;
      }
      view().setUint32(writtenAt, written, true);
      return ESUCCESS;
    },
    fd_read(fd, iovs, count, readAt) {
      if (fd !== 0) return EBADF;
      let read = 0;
      for (let i = 0; i < count && input.length > 0; i++) {
        const base = view().getUint32(iovs + i * 8, true);
        const length = view().getUint32(iovs + i * 8 + 4, true);
        const taken = input.subarray(0, length);
        bytes().set(taken, base);
        input = input.subarray(taken.length);
        read += taken.length;
      }
      view().setUint32(readAt, read, true);
      return ESUCCESS;
    },
    random_get(at, length) {
      for (let i = 0; i < length; i += 65536) crypto.getRandomValues(new Uint8Array(memory.buffer, at + i, Math.min(65536, length - i)));
      return ESUCCESS;
    },
    // A subscription is 48 bytes: userdata, a tag, then a clock's id, timeout, precision and flags;
    // an event is 32: userdata, an error and its type. Descriptors are always ready.
    poll_oneoff(subscriptions, events, count, eventsAt) {
      const v = view();
      let deadline = Infinity;
      for (let i = 0; i < count; i++) {
        const s = subscriptions + i * 48;
        if (v.getUint8(s + 8) !== 0) {
          deadline = performance.now();
          continue;
        }
        const id = v.getUint32(s + 16, true);
        const timeout = v.getBigUint64(s + 24, true);
        const absolute = (v.getUint16(s + 40, true) & 1) !== 0;
        const wait = absolute ? Number(timeout - now(id)) / 1e6 : Number(timeout) / 1e6;
        deadline = Math.min(deadline, performance.now() + Math.max(0, wait));
      }
      if (deadline !== Infinity) sleepUntil(deadline);
      let n = 0;
      const after = view();
      for (let i = 0; i < count; i++) {
        const s = subscriptions + i * 48;
        const e = events + n * 32;
        after.setBigUint64(e, after.getBigUint64(s, true), true);
        after.setUint16(e + 8, 0, true);
        after.setUint8(e + 10, after.getUint8(s + 8));
        n++;
      }
      after.setUint32(eventsAt, n, true);
      return ESUCCESS;
    },
    proc_exit(code) {
      throw new Exit(code);
    },
    sched_yield: () => ESUCCESS,
  };
  const imports = {};
  for (const name of CALLS) imports[name] = wasi[name] ?? (() => ENOSYS);
  const source = options.module ?? fetch(new URL(MODULE, import.meta.url));
  const loaded = source instanceof Promise || source instanceof Response ? await WebAssembly.instantiateStreaming(source, { wasi_snapshot_preview1: imports }) : await WebAssembly.instantiate(source, { wasi_snapshot_preview1: imports });
  // A compiled WebAssembly.Module instantiates to the instance itself; bytes to it and its module.
  const instance = loaded instanceof WebAssembly.Instance ? loaded : loaded.instance;
  memory = instance.exports.memory;
  try {
    instance.exports._start();
    return 0;
  } catch (e) {
    if (e instanceof Exit) return e.code;
    throw e;
  } finally {
    out.flush();
    err.flush();
  }
}
`;

// Browser CRDT document sync client layered on the same page loader: JavaScript holds the
// WebSocket and IndexedDB persistence while the Fish wasm component performs all CRDT operations.
const CRDT_CLIENT = String.raw`
function randomReplicaId() {
  const buf = new Uint8Array(16);
  crypto.getRandomValues(buf);
  let hex = "r_";
  for (let i = 0; i < buf.length; i++) hex += buf[i].toString(16).padStart(2, "0");
  return hex;
}

export class MemoryCrdtStorage {
  constructor() {
    this._replicas = new Map();
    this._snapshots = new Map();
    this._pending = new Map();
  }
  async getReplica(docId) {
    return this._replicas.get(docId) ?? null;
  }
  async setReplica(docId, replica) {
    this._replicas.set(docId, replica);
  }
  async loadSnapshot(docId) {
    return this._snapshots.get(docId) ?? null;
  }
  async saveSnapshot(docId, snapshotJson) {
    this._snapshots.set(docId, snapshotJson);
  }
  async listPendingDeltas(docId) {
    return [...(this._pending.get(docId) ?? [])];
  }
  async appendPendingDelta(docId, deltaJson) {
    const list = this._pending.get(docId) ?? [];
    list.push(deltaJson);
    this._pending.set(docId, list);
  }
  async clearPendingDeltas(docId) {
    this._pending.delete(docId);
  }
  async close() {}
}

function idbRequest(req) {
  return new Promise((resolve, reject) => {
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error ?? new Error("IndexedDB request failed"));
  });
}

function idbTransaction(tx) {
  return new Promise((resolve, reject) => {
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error ?? new Error("IndexedDB transaction failed"));
    tx.onabort = () => reject(tx.error ?? new Error("IndexedDB transaction aborted"));
  });
}

export function createIndexedDbStorage(options = {}) {
  const dbName = options.dbName ?? "fish-crdt";
  const version = options.version ?? 1;
  const factory = options.indexedDB ?? globalThis.indexedDB;
  let dbPromise = null;

  function openDb() {
    if (dbPromise !== null) return dbPromise;
    if (!factory) {
      return Promise.reject(new Error("IndexedDB is not available in this environment"));
    }
    dbPromise = new Promise((resolve, reject) => {
      const req = factory.open(dbName, version);
      req.onupgradeneeded = () => {
        const db = req.result;
        if (!db.objectStoreNames.contains("meta")) {
          db.createObjectStore("meta", { keyPath: "key" });
        }
        if (!db.objectStoreNames.contains("snapshots")) {
          db.createObjectStore("snapshots", { keyPath: "docId" });
        }
        if (!db.objectStoreNames.contains("pending")) {
          const store = db.createObjectStore("pending", { keyPath: "id", autoIncrement: true });
          store.createIndex("byDoc", "docId", { unique: false });
        }
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error ?? new Error("Failed to open IndexedDB"));
    }).catch((err) => {
      dbPromise = null;
      throw err;
    });
    return dbPromise;
  }

  async function withStore(storeName, mode, fn) {
    const db = await openDb();
    const tx = db.transaction(storeName, mode);
    const store = tx.objectStore(storeName);
    const done = idbTransaction(tx);
    const result = await fn(store);
    await done;
    return result;
  }

  return {
    async getReplica(docId) {
      const rec = await withStore("meta", "readonly", (s) => idbRequest(s.get("replica:" + docId)));
      return rec ? rec.value : null;
    },
    async setReplica(docId, replica) {
      await withStore("meta", "readwrite", (s) => idbRequest(s.put({ key: "replica:" + docId, value: replica })));
    },
    async loadSnapshot(docId) {
      const rec = await withStore("snapshots", "readonly", (s) => idbRequest(s.get(docId)));
      return rec ? rec.snapshotJson : null;
    },
    async saveSnapshot(docId, snapshotJson) {
      await withStore("snapshots", "readwrite", (s) => idbRequest(s.put({ docId, snapshotJson, updatedAt: Date.now() })));
    },
    async listPendingDeltas(docId) {
      const rows = await withStore("pending", "readonly", (s) => idbRequest(s.index("byDoc").getAll(docId)));
      rows.sort((a, b) => (a.id ?? 0) - (b.id ?? 0));
      return rows.map((r) => r.deltaJson);
    },
    async appendPendingDelta(docId, deltaJson) {
      await withStore("pending", "readwrite", (s) => idbRequest(s.add({ docId, deltaJson, createdAt: Date.now() })));
    },
    async clearPendingDeltas(docId) {
      await withStore("pending", "readwrite", async (s) => {
        const keys = await idbRequest(s.index("byDoc").getAllKeys(docId));
        for (const key of keys) await idbRequest(s.delete(key));
      });
    },
    async close() {
      if (dbPromise === null) return;
      const db = await dbPromise;
      dbPromise = null;
      db.close();
    },
  };
}

export function createWasmComponentDriver(options = {}) {
  const runner = options.run ?? run;
  let compiledPromise = null;

  async function resolveModule() {
    if (options.module instanceof WebAssembly.Module) return options.module;
    if (compiledPromise !== null) return compiledPromise;
    compiledPromise = (async () => {
      if (options.module instanceof Uint8Array || options.module instanceof ArrayBuffer) {
        return await WebAssembly.compile(options.module);
      }
      if (options.module !== undefined) {
        const resolved = await options.module;
        if (resolved instanceof WebAssembly.Module) return resolved;
        if (resolved instanceof Response) {
          return typeof WebAssembly.compileStreaming === "function"
            ? await WebAssembly.compileStreaming(resolved)
            : await WebAssembly.compile(await resolved.arrayBuffer());
        }
        return await WebAssembly.compile(resolved);
      }
      const res = await fetch(new URL(MODULE, import.meta.url));
      return typeof WebAssembly.compileStreaming === "function"
        ? await WebAssembly.compileStreaming(res)
        : await WebAssembly.compile(await res.arrayBuffer());
    })().catch((err) => {
      compiledPromise = null;
      throw err;
    });
    return compiledPromise;
  }

  return {
    async invoke(command) {
      const mod = options.run && options.module === undefined ? undefined : await resolveModule();
      const out = [];
      const err = [];
      const stdin = new TextEncoder().encode(JSON.stringify(command));
      const code = await runner({
        module: mod,
        stdin,
        stdout: (line) => out.push(line),
        stderr: (line) => err.push(line),
      });
      if (code !== 0) {
        throw new Error("wasm component exited with " + code + (err.length > 0 ? ": " + err.join("\n") : ""));
      }
      const text = out.join("\n").trim();
      if (text === "") throw new Error("wasm component returned empty output");
      return JSON.parse(text);
    },
  };
}

export async function connectCrdt(options) {
  if (!options || !options.url) throw new Error("connectCrdt requires a WebSocket url");
  const url = options.url;
  const docId = options.docId ?? new URL(url, "http://localhost").pathname;
  const storage =
    options.storage ??
    (typeof globalThis.indexedDB !== "undefined"
      ? createIndexedDbStorage(options.indexedDb)
      : new MemoryCrdtStorage());
  const driver =
    options.driver ??
    createWasmComponentDriver({ module: options.module, run: options.run });
  const WsCtor = options.WebSocket ?? globalThis.WebSocket;
  const reconnectDelayMs = options.reconnectDelayMs ?? 100;
  const maxReconnectDelayMs = options.maxReconnectDelayMs ?? 5000;
  const autoConnect = options.autoConnect !== false;

  let replica = await storage.getReplica(docId);
  if (!replica) {
    replica = options.replica && options.replica.length > 0 ? options.replica : randomReplicaId();
    await storage.setReplica(docId, replica);
  }

  let status = autoConnect ? "connecting" : "offline";
  let snapshotJson = (await storage.loadSnapshot(docId)) ?? "";
  let serverSeenJson = "";
  let value = null;
  let activeWs = null;
  let inFlight = false;
  let everConnected = false;
  let closed = false;
  let paused = !autoConnect;
  let reconnectTimer = null;
  let delay = reconnectDelayMs;
  let queue = Promise.resolve();
  let statusWaiters = [];
  let syncWaiters = [];
  let synced = false;

  function parseValue(raw) {
    if (!raw || raw.length === 0) return null;
    try {
      return JSON.parse(raw);
    } catch (_e) {
      return raw;
    }
  }

  function setStatus(next) {
    if (status === next) return;
    if (closed && next !== "closed") return;
    status = next;
    const remaining = [];
    for (const w of statusWaiters) {
      if (w.target === next) w.resolve(true);
      else remaining.push(w);
    }
    statusWaiters = remaining;
    if (typeof options.onStatus === "function") options.onStatus(next);
  }

  function notifySynced() {
    synced = true;
    const waiters = syncWaiters;
    syncWaiters = [];
    for (const w of waiters) w.resolve(true);
  }

  function emitChange(source) {
    if (typeof options.onChange === "function") {
      options.onChange({ snapshotJson, value, replica, source });
    }
  }

  function emitError(code, message) {
    if (typeof options.onError === "function") options.onError(code, message);
  }

  function enqueue(fn) {
    const runTask = queue.then(fn, fn);
    queue = runTask.catch(() => {});
    return runTask;
  }

  async function initDoc() {
    const pending = await storage.listPendingDeltas(docId);
    const initReply = await driver.invoke({
      op: "init",
      replica,
      snapshotJson,
    });
    if (!initReply.ok) {
      throw new Error(initReply.errorMessage || initReply.errorCode || "CRDT init failed");
    }
    snapshotJson = initReply.snapshotJson ?? snapshotJson;
    value = parseValue(initReply.valueJson);
    let replayed = false;
    for (const deltaJson of pending) {
      const mergeReply = await driver.invoke({
        op: "merge",
        replica,
        snapshotJson,
        deltaJson,
      });
      if (!mergeReply.ok) {
        emitError(mergeReply.errorCode || "apply_failed", mergeReply.errorMessage || "Failed to replay offline delta");
        continue;
      }
      snapshotJson = mergeReply.snapshotJson ?? snapshotJson;
      value = parseValue(mergeReply.valueJson);
      if (mergeReply.changed) replayed = true;
    }
    if (replayed && snapshotJson.length > 0) {
      await storage.saveSnapshot(docId, snapshotJson);
    }
  }

  function clearReconnectTimer() {
    if (reconnectTimer !== null) {
      clearTimeout(reconnectTimer);
      reconnectTimer = null;
    }
  }

  function scheduleReconnect() {
    if (closed || paused) return;
    clearReconnectTimer();
    setStatus("reconnecting");
    const wait = delay;
    delay = Math.min(delay * 2, maxReconnectDelayMs);
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      if (!closed && !paused) openSocket();
    }, wait);
  }

  function openSocket() {
    if (closed || paused) return;
    if (typeof WsCtor !== "function") {
      emitError("no_websocket", "WebSocket constructor is not available");
      setStatus("offline");
      return;
    }
    clearReconnectTimer();
    setStatus(everConnected ? "reconnecting" : "connecting");
    const ws = options.protocols !== undefined ? new WsCtor(url, options.protocols) : new WsCtor(url);
    activeWs = ws;

    ws.onopen = () => {
      if (ws !== activeWs || closed) return;
      everConnected = true;
      delay = reconnectDelayMs;
      serverSeenJson = "";
      inFlight = false;
      synced = false;
      setStatus("connected");
      enqueue(async () => {
        if (ws !== activeWs || closed) return;
        const reply = await driver.invoke({
          op: "hello",
          replica,
          snapshotJson,
        });
        if (!reply.ok) {
          emitError(reply.errorCode || "hello_failed", reply.errorMessage || "hello failed");
          return;
        }
        if (ws === activeWs && ws.readyState === 1 && reply.outgoing) {
          ws.send(reply.outgoing);
        }
      });
    };

    ws.onmessage = (event) => {
      if (ws !== activeWs || closed) return;
      const rawMessage = typeof event.data === "string" ? event.data : "";
      if (rawMessage.length === 0) return;
      enqueue(async () => {
        if (ws !== activeWs || closed) return;
        const reply = await driver.invoke({
          op: "receive",
          replica,
          snapshotJson,
          serverSeenJson,
          rawMessage,
        });
        if (!reply.ok) {
          emitError(reply.errorCode || "receive_failed", reply.errorMessage || "receive failed");
          return;
        }
        if (reply.snapshotJson) {
          snapshotJson = reply.snapshotJson;
          await storage.saveSnapshot(docId, snapshotJson);
        }
        if (reply.serverSeenJson) serverSeenJson = reply.serverSeenJson;
        value = parseValue(reply.valueJson);
        if (reply.eventKind === "delta") {
          if (reply.changed) emitChange("remote");
        } else if (reply.eventKind === "ack") {
          inFlight = false;
          if (reply.outgoing) {
            if (ws === activeWs && ws.readyState === 1) {
              inFlight = true;
              synced = false;
              ws.send(reply.outgoing);
            }
          } else if (ws === activeWs && ws.readyState === 1) {
            await storage.clearPendingDeltas(docId);
            notifySynced();
          }
        } else if (reply.eventKind === "error") {
          inFlight = false;
          emitError(reply.errorCode || "server_error", reply.errorMessage || "server error");
        }
      });
    };

    ws.onerror = () => {};

    ws.onclose = (event) => {
      if (ws !== activeWs) return;
      activeWs = null;
      serverSeenJson = "";
      inFlight = false;
      synced = false;
      const code = event && typeof event.code === "number" ? event.code : 1006;
      const reason = event && typeof event.reason === "string" ? event.reason : "";
      if (closed) {
        setStatus("closed");
        return;
      }
      if (code === 4401 || code === 4403) {
        closed = true;
        emitError("forbidden", reason || "Forbidden");
        setStatus("closed");
        for (const w of statusWaiters) w.resolve(false);
        statusWaiters = [];
        for (const w of syncWaiters) w.resolve(false);
        syncWaiters = [];
        return;
      }
      if (paused) {
        setStatus("offline");
        return;
      }
      scheduleReconnect();
    };
  }

  await initDoc();
  if (autoConnect) openSocket();

  return {
    get replica() {
      return replica;
    },
    get docId() {
      return docId;
    },
    get status() {
      return status;
    },
    get snapshotJson() {
      return snapshotJson;
    },
    get value() {
      return value;
    },
    get synced() {
      return synced;
    },
    async edit(editPayload) {
      return await enqueue(async () => {
        if (closed) throw new Error("CRDT client is closed");
        const editJson = typeof editPayload === "string" ? editPayload : JSON.stringify(editPayload);
        const reply = await driver.invoke({
          op: "edit",
          replica,
          snapshotJson,
          serverSeenJson,
          editJson,
        });
        if (!reply.ok) {
          throw new Error(reply.errorMessage || reply.errorCode || "edit failed");
        }
        snapshotJson = reply.snapshotJson ?? snapshotJson;
        value = parseValue(reply.valueJson);
        synced = false;
        await storage.saveSnapshot(docId, snapshotJson);
        if (reply.pendingDeltaJson) {
          await storage.appendPendingDelta(docId, reply.pendingDeltaJson);
        }
        if (activeWs && activeWs.readyState === 1 && !inFlight && reply.outgoing) {
          inFlight = true;
          activeWs.send(reply.outgoing);
        }
        emitChange("local");
        return {
          snapshotJson,
          value,
          pendingDeltaJson: reply.pendingDeltaJson ?? "",
        };
      });
    },
    async read() {
      return await enqueue(async () => {
        const reply = await driver.invoke({
          op: "read",
          replica,
          snapshotJson,
          serverSeenJson,
        });
        if (!reply.ok) {
          throw new Error(reply.errorMessage || reply.errorCode || "read failed");
        }
        snapshotJson = reply.snapshotJson ?? snapshotJson;
        value = parseValue(reply.valueJson);
        return { snapshotJson, value };
      });
    },
    connect() {
      if (closed) return;
      paused = false;
      if (activeWs && activeWs.readyState <= 1) return;
      openSocket();
    },
    disconnect() {
      if (closed) return;
      paused = true;
      clearReconnectTimer();
      const ws = activeWs;
      activeWs = null;
      serverSeenJson = "";
      inFlight = false;
      synced = false;
      if (ws) {
        try {
          ws.close(1000, "Client offline");
        } catch (_e) {}
      }
      setStatus("offline");
    },
    close() {
      if (closed) return;
      closed = true;
      paused = true;
      clearReconnectTimer();
      const ws = activeWs;
      activeWs = null;
      serverSeenJson = "";
      inFlight = false;
      synced = false;
      if (ws) {
        try {
          ws.close(1000, "Client closed");
        } catch (_e) {}
      }
      setStatus("closed");
      for (const w of statusWaiters) w.resolve(false);
      statusWaiters = [];
      for (const w of syncWaiters) w.resolve(false);
      syncWaiters = [];
    },
    waitForStatus(target, timeoutMs = 5000) {
      if (status === target) return Promise.resolve(true);
      if (closed && target !== "closed") return Promise.resolve(false);
      return new Promise((resolve) => {
        const entry = {
          target,
          resolve: (ok) => {
            clearTimeout(timer);
            resolve(ok);
          },
        };
        const timer = setTimeout(() => {
          statusWaiters = statusWaiters.filter((w) => w !== entry);
          resolve(false);
        }, timeoutMs);
        statusWaiters.push(entry);
      });
    },
    waitForSync(timeoutMs = 5000) {
      if (synced && status === "connected" && !inFlight) return Promise.resolve(true);
      if (closed) return Promise.resolve(false);
      return new Promise((resolve) => {
        const entry = {
          resolve: (ok) => {
            clearTimeout(timer);
            resolve(ok);
          },
        };
        const timer = setTimeout(() => {
          syncWaiters = syncWaiters.filter((w) => w !== entry);
          resolve(false);
        }, timeoutMs);
        syncWaiters.push(entry);
      });
    },
  };
}
`;

// An edge build's Workers entry: each fetch runs the module once, its request as JSON on standard
// input and its response as JSON on standard output, as std's serve speaks on an edge target.
const EDGE = String.raw`
// In a Worker, with the module imported as wrangler imports one:
//   import module from __FISH_MODULE__;
//   import { edge } from "./this-file.js";
//   export default edge(module);
const base64 = (bytes) => {
  let text = "";
  for (let i = 0; i < bytes.length; i += 32768) text += String.fromCharCode(...bytes.subarray(i, i + 32768));
  return btoa(text);
};
const unbase64 = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));

export function edge(module) {
  return {
    async fetch(request) {
      const body = new Uint8Array(await request.arrayBuffer());
      const asked = JSON.stringify({ method: request.method, url: request.url, headers: [...request.headers], body: base64(body) });
      let out = "";
      const code = await run({ module, stdin: new TextEncoder().encode(asked), stdout: (line) => { out += line + "\n"; } });
      if (code !== 0) return new Response("the module exited with " + code, { status: 500 });
      const reply = JSON.parse(out);
      const nobody = reply.status === 204 || reply.status === 304 || request.method === "HEAD";
      return new Response(nobody ? null : unbase64(reply.body), { status: reply.status, headers: reply.headers });
    },
  };
}
`;
