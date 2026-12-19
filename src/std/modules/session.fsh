import { hmac, randomBytes } from "crypto";
import { RedisClient, type RedisError } from "std:redis";

// secret signs the session cookie and name names it; maxAge is the seconds a session lasts from
// its last change; secure sends the cookie over HTTPS only; store holds the sessions, in process
// memory by default.
export type SessionOptions = {
  secret: string;
  name?: string;
  maxAge?: i64;
  secure?: boolean;
  store?: MemoryStore | RedisStore;
};

type StoredSession = { values: Map<string, string>; expires: i64 };
type StoredSessions = { sessions: Map<string, StoredSession>; sweepAt: usize };

// Sessions held in process memory, lost when it exits. Expired ones are dropped as they are
// read, and all of them whenever the table has doubled since the last sweep.
export class MemoryStore {
  private state: Lock<StoredSessions> = new Lock<StoredSessions>({
    sessions: new Map<string, StoredSession>(),
    sweepAt: 1024,
  });

  // The session's values, or null when there is none or it expired before now, in milliseconds.
  load(id: string, now: i64): Map<string, string> | null {
    return this.state.update((s): Map<string, string> | null => {
      const found = s.sessions.get(id);
      if (found === undefined) return null;
      if (found.expires <= now) {
        s.sessions.delete(id);
        return null;
      }
      return found.values;
    });
  }

  save(id: string, values: Map<string, string>, expires: i64, now: i64) {
    this.state.update((s) => {
      if (s.sessions.size >= s.sweepAt) {
        let expired: string[] = [];
        for (const [k, v] of s.sessions)
          if (v.expires <= now) expired.push(k.clone());
        for (const k of expired) s.sessions.delete(k);
        s.sweepAt = s.sessions.size * 2 < 1024 ? 1024 : s.sessions.size * 2;
      }
      s.sessions.set(id, { values, expires });
    });
  }

  destroy(id: string) {
    this.state.update((s) => {
      s.sessions.delete(id);
    });
  }

  get size(): i64 {
    return this.state.update((s) => s.sessions.size as i64);
  }
}

// Sessions in Redis under prefix plus the session ID, "sess:" as connect-redis's, each a JSON
// array of names and values that Redis expires itself.
export class RedisStore {
  readonly client: RedisClient;
  readonly prefix: string;
  constructor(client: RedisClient, prefix: string = "sess:") {
    this.client = client;
    this.prefix = prefix;
  }

  // A value that isn't such an array is no session.
  async load(
    this: Ref<this>,
    id: string,
  ): Promise<Map<string, string> | null> throws
    RedisError | IoError | AbortError {
    const text = await this.client.get(this.prefix + id);
    if (text === null) return null;
    let pairs: string[] = [];
    try {
      pairs = JSON.parse<string[]>(text);
    } catch (e) {
      return null;
    }
    let values = new Map<string, string>();
    for (let i: usize = 0; i + 1 < pairs.length; i += 2)
      values.set(pairs[i].clone(), pairs[i + 1].clone());
    return values;
  }

  async save(
    this: Ref<this>,
    id: string,
    values: Ref<Map<string, string>>,
    seconds: i64,
  ): Promise<void> throws RedisError | IoError | AbortError {
    let pairs: string[] = [];
    for (const [k, v] of values) {
      pairs.push(k.clone());
      pairs.push(v.clone());
    }
    await this.client.set(this.prefix + id, JSON.stringify(pairs), {
      EX: seconds,
    });
  }

  async destroy(
    this: Ref<this>,
    id: string,
  ): Promise<void> throws RedisError | IoError | AbortError {
    await this.client.del(this.prefix + id);
  }
}

// The cookie value for a session ID, as express-session signs one with cookie-signature: "s:", the
// ID, ".", and its HMAC-SHA256 under secret in base64 without padding.
export function sign(id: string, secret: string): string {
  return "s:" + id + "." + mac(id, secret);
}

// The session ID a signed cookie value holds, or null when the signature doesn't match.
export function unsign(value: string, secret: string): string | null {
  if (!value.startsWith("s:")) return null;
  const dot = value.lastIndexOf(".");
  if (dot < 2) return null;
  const id = value.slice(2, dot);
  return same(value.slice(dot + 1), mac(id, secret)) ? id : null;
}

function mac(id: string, secret: string): string {
  const text = hmac("sha256", secret, id).toBase64();
  let end = text.length as i64;
  while (end > 0 && text.charCodeAt((end - 1) as usize) === 61) end--;
  return text.slice(0, end);
}

// Whether two strings are equal, taking the same time wherever they differ.
function same(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  let diff: u8 = 0;
  for (let i: usize = 0; i < x.length; i++) diff = diff | (x[i] ^ y[i]);
  return diff === 0;
}

// 24 random bytes, as express-session's uid-safe IDs.
function newId(): string {
  return randomBytes(24).toBase64({ alphabet: "base64url", omitPadding: true });
}

async function loaded(
  store: Ref<MemoryStore | RedisStore>,
  id: string,
): Promise<Map<string, string> | null> throws
  RedisError | IoError | AbortError {
  if (store instanceof MemoryStore) return store.load(id, Date.now());
  return await store.load(id);
}

async function saved(
  store: Ref<MemoryStore | RedisStore>,
  id: string,
  values: Map<string, string>,
  seconds: i64,
): Promise<void> throws RedisError | IoError | AbortError {
  if (store instanceof MemoryStore) {
    const now = Date.now();
    store.save(id, values, now + seconds * 1000, now);
  } else await store.save(id, values, seconds);
}

async function dropped(
  store: Ref<MemoryStore | RedisStore>,
  id: string,
): Promise<void> throws RedisError | IoError | AbortError {
  if (store instanceof MemoryStore) store.destroy(id);
  else await store.destroy(id);
}

// A Router middleware giving each request req.session, as express-session does: the ID travels in
// a signed, HttpOnly, SameSite=Lax cookie and the values stay in the store. A session is stored,
// and its cookie sent, only once a handler changes it; regenerate() moves it to a new ID and
// destroy() removes it and its cookie. A store that fails answers 500.
export function session(
  options: SessionOptions,
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  assert(
    options.secret.length > 0,
    "session() needs a secret to sign its cookie with",
  );
  const state = shared({ store: options.store ?? new MemoryStore() });
  const secret = options.secret.clone();
  const name = options.name ?? "sid";
  const maxAge = options.maxAge ?? 86400;
  const secure = options.secure ?? false;
  return async (req, next) => {
    const signed = req.cookies.get(name);
    let id = "";
    let values = new Map<string, string>();
    try {
      const sid = signed === null ? null : unsign(signed, secret);
      if (sid !== null) {
        const found = await loaded(state.store, sid.clone());
        if (found !== null) {
          id = sid;
          values = found;
        }
      }
    } catch (e) {
      return new Response("Internal Server Error", { status: 500 });
    }
    const handle = Session.__open(
      id === "" ? newId() : id.clone(),
      values,
      newId(),
    );
    req.session = handle.clone();
    let res = await next(req);
    const end = handle.__close();
    try {
      if (id !== "" && (end.destroyed || end.id !== id))
        await dropped(state.store, id.clone());
      if (end.destroyed) {
        if (signed !== null) res.cookies.delete(name.clone());
        return res;
      }
      if (!end.changed || (id === "" && end.values.size === 0)) return res;
      await saved(state.store, end.id.clone(), end.values, maxAge);
    } catch (e) {
      return new Response("Internal Server Error", { status: 500 });
    }
    res.cookies.set(name.clone(), sign(end.id, secret), {
      path: "/",
      maxAge: maxAge,
      httpOnly: true,
      sameSite: "lax",
      secure: secure,
    });
    return res;
  };
}
