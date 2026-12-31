// Typed feature flags read from a local JSON file, with global on/off, named user
// allowlists and denylists, deterministic SHA-256 percentage rollouts, optional typed
// variants, and live reload without restart.
import { sha256 } from "std:crypto";
import { readFileSyncText } from "std:fs";

declare function fsh_rt_timeout_unref(id: i64): void;

export class FlagsError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "FlagsError";
  }
}

export type FlagRule = {
  enabled: boolean;
  users: string[];
  denyUsers: string[];
  percentage: i64 | null;
  value: Json | null;
};

export type FlagDefault<K extends string> = {
  name: K;
  enabled: boolean;
};

type FlagSnapshot = {
  rules: Map<string, FlagRule>;
  rawText: string;
  version: i64;
  lastError: string | null;
  watchId: i64;
};

// Consistent 0..99 rollout bucket hashed from SHA-256(flagName + ":" + userId).
export function flagBucket(flagName: string, userId: string): i64 {
  const digest = sha256(flagName + ":" + userId);
  const n: i64 =
    ((digest[0] as i64) << 24) |
    ((digest[1] as i64) << 16) |
    ((digest[2] as i64) << 8) |
    (digest[3] as i64);
  return n % 100;
}

// Evaluates a single flag rule for an optional user id.
// Precedence when enabled: denyUsers -> users -> percentage rollout -> global on.
export function evaluateRule(
  flagName: string,
  rule: Ref<FlagRule>,
  user?: string,
): boolean {
  if (!rule.enabled) return false;
  const u = user ?? "";
  if (u !== "") {
    for (const denied of rule.denyUsers) {
      if (denied === u) return false;
    }
    for (const allowed of rule.users) {
      if (allowed === u) return true;
    }
  }
  if (rule.percentage !== null) {
    const pct = rule.percentage!;
    if (pct <= 0) return false;
    if (pct >= 100) return true;
    if (u === "") return false;
    return flagBucket(flagName, u) < pct;
  }
  if (rule.users.length > 0) return false;
  return true;
}

function parseStringList(
  flagName: string,
  field: string,
  raw: Ref<Json>,
): string[] throws FlagsError {
  if (!Array.isArray(raw)) {
    throw new FlagsError(
      `flag "${flagName}": "${field}" must be an array of strings`,
    );
  }
  let out: string[] = [];
  for (const item of raw) {
    if (typeof item !== "string") {
      throw new FlagsError(
        `flag "${flagName}": "${field}" entries must be strings`,
      );
    }
    out.push(item.clone());
  }
  return out;
}

function parsePercentage(
  flagName: string,
  field: string,
  raw: Ref<Json>,
): i64 throws FlagsError {
  if (typeof raw !== "number" || !Number.isFinite(raw)) {
    throw new FlagsError(
      `flag "${flagName}": "${field}" must be an integer from 0 to 100`,
    );
  }
  const rounded = Math.trunc(raw);
  if (rounded !== raw || rounded < 0 || rounded > 100) {
    throw new FlagsError(
      `flag "${flagName}": "${field}" must be an integer from 0 to 100, got ${String(raw)}`,
    );
  }
  return rounded as i64;
}

function parseFlagRules(text: string): Map<string, FlagRule> throws FlagsError {
  let parsed: Json = null;
  try {
    parsed = JSON.parse(text);
  } catch (e) {
    throw new FlagsError(`invalid flags JSON: ${e.message}`);
  }
  if (!(parsed instanceof Map)) {
    throw new FlagsError("flags file root must be a JSON object");
  }
  let rules = new Map<string, FlagRule>();
  for (const [flagName, rawRule] of parsed) {
    if (typeof rawRule === "boolean") {
      const rule: FlagRule = {
        enabled: rawRule === true,
        users: [],
        denyUsers: [],
        percentage: null,
        value: null,
      };
      rules.set(flagName.clone(), rule);
      continue;
    }
    if (!(rawRule instanceof Map)) {
      throw new FlagsError(
        `flag "${flagName}": expected a boolean or rule object`,
      );
    }
    let hasEnabled = false;
    let enabled = false;
    let users: string[] = [];
    let denyUsers: string[] = [];
    let percentage: i64 | null = null;
    let hasPercentage = false;
    let hasRollout = false;
    let value: Json | null = null;

    for (const [k, v] of rawRule) {
      if (k === "enabled") {
        if (typeof v !== "boolean") {
          throw new FlagsError(
            `flag "${flagName}": "enabled" must be a boolean`,
          );
        }
        hasEnabled = true;
        enabled = v;
      } else if (k === "users") {
        users = parseStringList(flagName, "users", v);
      } else if (k === "denyUsers") {
        denyUsers = parseStringList(flagName, "denyUsers", v);
      } else if (k === "percentage") {
        hasPercentage = true;
        percentage = parsePercentage(flagName, "percentage", v);
      } else if (k === "rollout") {
        hasRollout = true;
        percentage = parsePercentage(flagName, "rollout", v);
      } else if (k === "value") {
        value = v.clone();
      }
    }

    if (hasPercentage && hasRollout) {
      throw new FlagsError(
        `flag "${flagName}": specify either "percentage" or "rollout", not both`,
      );
    }

    if (!hasEnabled) {
      enabled = users.length > 0 || percentage !== null;
    }

    rules.set(flagName.clone(), {
      enabled,
      users,
      denyUsers,
      percentage,
      value,
    });
  }
  return rules;
}

function applyFlagText(
  state: Ref<shared<{ value: RwLock<FlagSnapshot> }>>,
  text: string,
): string | null {
  let nextRules: Map<string, FlagRule> | null = null;
  let errMsg: string | null = null;
  try {
    nextRules = parseFlagRules(text);
  } catch (e) {
    errMsg = e.message;
  }
  state.value.update((v) => {
    v.rawText = text;
    if (nextRules !== null) {
      v.rules = nextRules!;
      v.version += 1;
      v.lastError = null;
    } else {
      v.lastError = errMsg !== null ? errMsg!.clone() : null;
    }
  });
  return errMsg;
}

function pollFlagFile(
  state: Ref<shared<{ value: RwLock<FlagSnapshot> }>>,
  path: string,
): void {
  let text = "";
  try {
    text = readFileSyncText(path);
  } catch (e) {
    state.value.update((v) => {
      v.lastError = e.message;
    });
    return;
  }
  const changed = state.value.read((v) => v.rawText !== text);
  if (changed) {
    applyFlagText(state, text);
  }
}
export class FlagStore {
  #state: shared<{ value: RwLock<FlagSnapshot> }>;
  #path: string | null;

  constructor(
    state: shared<{ value: RwLock<FlagSnapshot> }>,
    path: string | null,
  ) {
    this.#state = state;
    this.#path = path;
  }

  static fromJson(text: string): FlagStore throws FlagsError {
    const rules = parseFlagRules(text);
    return new FlagStore(
      shared({
        value: new RwLock<FlagSnapshot>({
          rules,
          rawText: text,
          version: 1,
          lastError: null,
          watchId: -1,
        }),
      }),
      null,
    );
  }

  static fromFile(path: string): FlagStore throws FlagsError {
    let text = "";
    try {
      text = readFileSyncText(path);
    } catch (e) {
      throw new FlagsError(`failed to read flags file "${path}": ${e.message}`);
    }
    const rules = parseFlagRules(text);
    return new FlagStore(
      shared({
        value: new RwLock<FlagSnapshot>({
          rules,
          rawText: text,
          version: 1,
          lastError: null,
          watchId: -1,
        }),
      }),
      path,
    );
  }

  isEnabled(name: string, user?: string, fallback: boolean = false): boolean {
    return this.#state.value.read((v) => {
      const rule = v.rules.get(name);
      if (rule === undefined) return fallback;
      return evaluateRule(name, rule, user);
    });
  }

  getRule(name: string): FlagRule | null {
    return this.#state.value.read((v): FlagRule | null => {
      const rule = v.rules.get(name);
      if (rule === undefined) return null;
      return rule.clone();
    });
  }

  names(): string[] {
    return this.#state.value.read((v) => {
      let out: string[] = [];
      for (const k of v.rules.keys()) out.push(k.clone());
      return out;
    });
  }

  getJson(name: string, user?: string): Json | null {
    return this.#state.value.read((v): Json | null => {
      const rule = v.rules.get(name);
      if (rule === undefined || !evaluateRule(name, rule, user)) return null;
      return rule.value !== null ? rule.value!.clone() : null;
    });
  }

  getString(name: string, fallback: string, user?: string): string {
    const val = this.getJson(name, user);
    if (val !== null && typeof val === "string") return val;
    return fallback;
  }

  getNumber(name: string, fallback: f64, user?: string): f64 {
    const val = this.getJson(name, user);
    if (val !== null && typeof val === "number") return val;
    return fallback;
  }

  getInt(name: string, fallback: i64, user?: string): i64 {
    const val = this.getJson(name, user);
    if (
      val !== null &&
      typeof val === "number" &&
      Number.isFinite(val) &&
      Math.trunc(val) === val
    ) {
      return val as i64;
    }
    return fallback;
  }

  version(): i64 {
    return this.#state.value.read((v) => v.version);
  }

  lastError(): string | null {
    return this.#state.value.read((v): string | null =>
      v.lastError !== null ? v.lastError!.clone() : null,
    );
  }

  // Re-reads the backing file and swaps in the new ruleset if valid.
  // Returns null on success, or the error message while keeping the last valid ruleset.
  reload(): string | null {
    if (this.#path === null) return null;
    const path = this.#path!.clone();
    let text = "";
    try {
      text = readFileSyncText(path.clone());
    } catch (e) {
      const msg = `failed to read flags file "${path}": ${e.message}`;
      this.#state.value.update((v) => {
        v.lastError = msg.clone();
      });
      return msg;
    }
    return applyFlagText(this.#state, text);
  }

  // Polls the local file for changes every intervalMs without keeping the process alive.
  watch(intervalMs: i64 = 1000): void {
    if (this.#path === null) return;
    const ms = intervalMs < 1 ? 1 : intervalMs;
    const state = this.#state.clone();
    const path = this.#path!.clone();
    const id = setInterval(() => {
      pollFlagFile(state, path.clone());
    }, ms);
    unsafe {
      fsh_rt_timeout_unref(id);
    }
    const prev = this.#state.value.update((v): i64 => {
      const old = v.watchId;
      v.watchId = id;
      return old;
    });
    if (prev >= 0) clearInterval(prev);
  }

  unwatch(): void {
    const prev = this.#state.value.update((v): i64 => {
      const old = v.watchId;
      v.watchId = -1;
      return old;
    });
    if (prev >= 0) clearInterval(prev);
  }

  close(): void {
    this.unwatch();
  }

  [Symbol.dispose](): void {
    this.close();
  }

  clone(): FlagStore {
    return new FlagStore(
      this.#state.clone(),
      this.#path !== null ? this.#path!.clone() : null,
    );
  }
}

// Strongly typed wrapper around FlagStore restricting flag lookups to a known key union K.
export class Flags<K extends string> {
  #store: FlagStore;
  #defaults: Map<string, boolean>;

  constructor(store: FlagStore, defaults?: Map<string, boolean>) {
    this.#store = store;
    this.#defaults =
      defaults !== null ? defaults! : new Map<string, boolean>();
  }

  isEnabled(name: K, user?: string): boolean {
    const key = name as string;
    const fallback = this.#defaults.get(key) ?? false;
    return this.#store.isEnabled(key, user, fallback);
  }

  getString(name: K, fallback: string, user?: string): string {
    return this.#store.getString(name as string, fallback, user);
  }

  getNumber(name: K, fallback: f64, user?: string): f64 {
    return this.#store.getNumber(name as string, fallback, user);
  }

  getInt(name: K, fallback: i64, user?: string): i64 {
    return this.#store.getInt(name as string, fallback, user);
  }

  getJson(name: K, user?: string): Json | null {
    return this.#store.getJson(name as string, user);
  }

  getRule(name: K): FlagRule | null {
    return this.#store.getRule(name as string);
  }

  reload(): string | null {
    return this.#store.reload();
  }

  watch(intervalMs: i64 = 1000): void {
    this.#store.watch(intervalMs);
  }

  unwatch(): void {
    this.#store.unwatch();
  }

  close(): void {
    this.#store.close();
  }

  [Symbol.dispose](): void {
    this.close();
  }

  version(): i64 {
    return this.#store.version();
  }

  lastError(): string | null {
    return this.#store.lastError();
  }

  clone(): Flags<K> {
    return new Flags<K>(this.#store.clone(), this.#defaults.clone());
  }
}

function defaultsMap<K extends string>(
  entries?: FlagDefault<K>[],
): Map<string, boolean> {
  let out = new Map<string, boolean>();
  if (entries !== null) {
    for (const entry of entries!) out.set(entry.name as string, entry.enabled);
  }
  return out;
}

export function loadFlags(path: string): FlagStore throws FlagsError {
  return FlagStore.fromFile(path);
}

export function parseFlags(text: string): FlagStore throws FlagsError {
  return FlagStore.fromJson(text);
}

export function loadTypedFlags<K extends string>(
  path: string,
  defaults?: FlagDefault<K>[],
): Flags<K> throws FlagsError {
  return new Flags<K>(FlagStore.fromFile(path), defaultsMap<K>(defaults));
}

export function parseTypedFlags<K extends string>(
  text: string,
  defaults?: FlagDefault<K>[],
): Flags<K> throws FlagsError {
  return new Flags<K>(FlagStore.fromJson(text), defaultsMap<K>(defaults));
}
