// expect: hash: v1 null 2 true false 15 17.5 2
// expect: hash_all: a=1 b=17.5 keys=a,b vals=1,17.5 hm=1,null,17.5 del=1
// expect: list: len=4 llen=4 range=a,b,c,d idx=b miss=null pop=a,d trim=OK rem=1 after=b
// expect: set: card=3 mems=a,b,c mem=true,false rem=1 inter=b union=a,b,d diff=a
// expect: zset: card=3 score=2.5 miss=null rank=1 rev=1 incr=4.5
// expect: zset_range: alpha,beta,gamma rev=gamma,beta scores=alpha:1,beta:4.5,gamma:5 byscore=beta,gamma rem=1,1,1 left=0
// expect: stream: add=1-0 len=3 nomk=null range=1-0,2-0 rev=3-0,2-0 del=1 trim=1 xread=3-0:k=v3
// expect: group: create=OK read=10-0:job=1 pend=1,10-0,10-0,c1:1 claim=10-0 ack=1 pend0=0 destroy=true
// expect: block_xread: ping=PONG id=100-0 val=hello
// expect: block_xreadgroup: ping=PONG id=200-0 val=world
// expect: block_timeout: null
// expect: block_err: ERR simulated block error
// expect: block_closed: true
// expect: edge: empty=0,0,0,1,1,0,0,0,0,0,0,0,null,null,0,0,0 inf=true,true pel_null=99-0:0
// std:redis typed methods for hashes, lists, sets, sorted sets, streams, consumer groups,
// and dedicated connections for blocking XREAD and XREADGROUP.
import { createClient, RedisClient, RedisError } from "std:redis";

type Waiter = {
  streamKey: string;
  reply: Channel<string>;
};

type StreamItem = {
  id: string;
  fields: Record<string, string>;
};

type PendingItem = {
  id: string;
  consumer: string;
};

type GroupState = {
  delivered: i64;
  pending: PendingItem[];
};

type ZItem = {
  value: string;
  score: f64;
};

type MockServer = {
  store: Lock<Store>;
};

type ConnCounter = {
  closed: Lock<{ count: i64 }>;
};

type Store = {
  hashes: Map<string, Map<string, string>>;
  lists: Map<string, string[]>;
  sets: Map<string, string[]>;
  zsets: Map<string, ZItem[]>;
  streams: Map<string, StreamItem[]>;
  groups: Map<string, Map<string, GroupState>>;
  seq: i64;
  openedConns: i64;
  closedConns: i64;
  waiters: Waiter[];
};

function bulk(s: string): string {
  return (
    "$" +
    String(new TextEncoder().encode(s).length as i64) +
    "\r\n" +
    s +
    "\r\n"
  );
}

function integer(n: i64): string {
  return ":" + String(n) + "\r\n";
}

function arrayHeader(n: i64): string {
  return "*" + String(n) + "\r\n";
}

function encodeEntry(item: Ref<StreamItem>): string {
  let pairs: string[] = [];
  for (const [k, v] of Object.entries(item.fields)) {
    pairs.push(k);
    pairs.push(v);
  }
  let out = arrayHeader(2) + bulk(item.id) + arrayHeader(pairs.length as i64);
  for (const p of pairs) out += bulk(p);
  return out;
}

function parseCommand(buffer: Mut<u8[]>): string[] | null {
  let at: i64 = 0;
  const head = lineAt(buffer, at);
  if (head === null) return null;
  const n = parseInt(head.text.slice(1)) ?? 0;
  at = head.next;
  let words: string[] = [];
  for (let i = 0; i < n; i++) {
    const size = lineAt(buffer, at);
    if (size === null) return null;
    const len = parseInt(size.text.slice(1)) ?? 0;
    if ((buffer.length as i64) < size.next + len + 2) return null;
    words.push(
      new TextDecoder().decode(buffer.slice(size.next, size.next + len)),
    );
    at = size.next + len + 2;
  }
  const rest = buffer.splice(at);
  buffer.splice(0);
  for (const b of rest) buffer.push(b);
  return words;
}

function lineAt(b: Ref<u8[]>, at: i64): { text: string; next: i64 } | null {
  for (let i = at; i + 1 < (b.length as i64); i++) {
    if (b[i as usize] === 13 && b[(i + 1) as usize] === 10)
      return { text: new TextDecoder().decode(b.slice(at, i)), next: i + 2 };
  }
  return null;
}

async function readCommand(
  conn: Ref<TcpStream>,
  buffer: Mut<u8[]>,
): Promise<string[] | null> throws IoError | AbortError {
  while (true) {
    const words = parseCommand(buffer);
    if (words !== null) return words;
    const got = await conn.read(65536);
    if (got.length === 0) return null;
    for (const b of got) buffer.push(b);
  }
}

function sortStrings(xs: string[]): string[] {
  let out = xs.clone();
  for (let i: usize = 0; i < out.length; i++) {
    for (let j: usize = i + 1; j < out.length; j++) {
      if (out[j] < out[i]) {
        const tmp = out[i].clone();
        out[i] = out[j].clone();
        out[j] = tmp;
      }
    }
  }
  return out;
}

function sortZSet(items: Mut<ZItem[]>): void {
  for (let i: usize = 0; i < items.length; i++) {
    for (let j: usize = i + 1; j < items.length; j++) {
      if (
        items[j].score < items[i].score ||
        (items[j].score === items[i].score && items[j].value < items[i].value)
      ) {
        const tmp = items[i].clone();
        items[i] = items[j].clone();
        items[j] = tmp;
      }
    }
  }
}

function normalizeIdx(idx: i64, len: i64): i64 {
  return idx < 0 ? len + idx : idx;
}

function handleCommand(s: Mut<Store>, words: Ref<string[]>): string {
  const name = words[0].toUpperCase();
  if (name === "PING") return "+PONG\r\n";

  // Hashes
  if (name === "HSET") {
    const key = words[1];
    let h = s.hashes.get(key) ?? new Map<string, string>();
    let added: i64 = 0;
    let i: usize = 2;
    while (i + 1 < words.length) {
      if (!h.has(words[i])) added += 1;
      h.set(words[i], words[i + 1]);
      i += 2;
    }
    s.hashes.set(key, h);
    return integer(added);
  }
  if (name === "HGET") {
    const h = s.hashes.get(words[1]);
    if (h === null) return "$-1\r\n";
    const v = h.get(words[2]);
    return v === null ? "$-1\r\n" : bulk(v);
  }
  if (name === "HGETALL") {
    const h = s.hashes.get(words[1]);
    if (h === null) return "*0\r\n";
    let keys: string[] = [];
    for (const [k, _v] of h) keys.push(k);
    keys = sortStrings(keys);
    let out = arrayHeader((keys.length as i64) * 2);
    for (const k of keys) {
      out += bulk(k) + bulk(h.get(k) ?? "");
    }
    return out;
  }
  if (name === "HDEL") {
    let h = s.hashes.get(words[1]);
    if (h === null) return integer(0);
    let n: i64 = 0;
    for (let i: usize = 2; i < words.length; i++) {
      if (h.delete(words[i])) n += 1;
    }
    s.hashes.set(words[1], h);
    return integer(n);
  }
  if (name === "HEXISTS") {
    const h = s.hashes.get(words[1]);
    return integer(h !== null && h.has(words[2]) ? 1 : 0);
  }
  if (name === "HINCRBY") {
    let h = s.hashes.get(words[1]) ?? new Map<string, string>();
    const cur = parseInt(h.get(words[2]) ?? "0") ?? 0;
    const next = cur + (parseInt(words[3]) ?? 0);
    h.set(words[2], String(next));
    s.hashes.set(words[1], h);
    return integer(next);
  }
  if (name === "HINCRBYFLOAT") {
    let h = s.hashes.get(words[1]) ?? new Map<string, string>();
    const cur = parseFloat(h.get(words[2]) ?? "0") ?? 0.0;
    const next = cur + (parseFloat(words[3]) ?? 0.0);
    const str = String(next);
    h.set(words[2], str);
    s.hashes.set(words[1], h);
    return bulk(str);
  }
  if (name === "HKEYS") {
    const h = s.hashes.get(words[1]);
    if (h === null) return "*0\r\n";
    let keys: string[] = [];
    for (const [k, _v] of h) keys.push(k);
    keys = sortStrings(keys);
    let out = arrayHeader(keys.length as i64);
    for (const k of keys) out += bulk(k);
    return out;
  }
  if (name === "HVALS") {
    const h = s.hashes.get(words[1]);
    if (h === null) return "*0\r\n";
    let keys: string[] = [];
    for (const [k, _v] of h) keys.push(k);
    keys = sortStrings(keys);
    let out = arrayHeader(keys.length as i64);
    for (const k of keys) out += bulk(h.get(k) ?? "");
    return out;
  }
  if (name === "HLEN") {
    const h = s.hashes.get(words[1]);
    if (h === null) return integer(0);
    let n: i64 = 0;
    for (const [_k, _v] of h) n += 1;
    return integer(n);
  }
  if (name === "HMGET") {
    const h = s.hashes.get(words[1]);
    let out = arrayHeader((words.length as i64) - 2);
    for (let i: usize = 2; i < words.length; i++) {
      const v = h === null ? null : h.get(words[i]);
      out += v === null ? "$-1\r\n" : bulk(v);
    }
    return out;
  }

  // Lists
  if (name === "LPUSH") {
    let list = s.lists.get(words[1]) ?? [];
    for (let i: usize = 2; i < words.length; i++) {
      let next: string[] = [words[i]];
      for (const x of list) next.push(x);
      list = next;
    }
    const len = list.length as i64;
    s.lists.set(words[1], list);
    return integer(len);
  }
  if (name === "RPUSH") {
    let list = s.lists.get(words[1]) ?? [];
    for (let i: usize = 2; i < words.length; i++) list.push(words[i]);
    const len = list.length as i64;
    s.lists.set(words[1], list);
    return integer(len);
  }
  if (name === "LPOP") {
    let list = s.lists.get(words[1]) ?? [];
    if (list.length === 0) return "$-1\r\n";
    const first = list[0].clone();
    list = list.slice(1);
    s.lists.set(words[1], list);
    return bulk(first);
  }
  if (name === "RPOP") {
    let list = s.lists.get(words[1]) ?? [];
    if (list.length === 0) return "$-1\r\n";
    const last = list.pop()!;
    s.lists.set(words[1], list);
    return bulk(last);
  }
  if (name === "LRANGE") {
    const list = s.lists.get(words[1]) ?? [];
    const len = list.length as i64;
    let start = normalizeIdx(parseInt(words[2]) ?? 0, len);
    let stop = normalizeIdx(parseInt(words[3]) ?? -1, len);
    if (start < 0) start = 0;
    if (stop >= len) stop = len - 1;
    if (start > stop || len === 0) return "*0\r\n";
    let out = arrayHeader(stop - start + 1);
    for (let i = start; i <= stop; i++) out += bulk(list[i as usize]);
    return out;
  }
  if (name === "LLEN") {
    const list = s.lists.get(words[1]) ?? [];
    return integer(list.length as i64);
  }
  if (name === "LINDEX") {
    const list = s.lists.get(words[1]) ?? [];
    const len = list.length as i64;
    const idx = normalizeIdx(parseInt(words[2]) ?? 0, len);
    if (idx < 0 || idx >= len) return "$-1\r\n";
    return bulk(list[idx as usize]);
  }
  if (name === "LTRIM") {
    const list = s.lists.get(words[1]) ?? [];
    const len = list.length as i64;
    let start = normalizeIdx(parseInt(words[2]) ?? 0, len);
    let stop = normalizeIdx(parseInt(words[3]) ?? -1, len);
    if (start < 0) start = 0;
    if (stop >= len) stop = len - 1;
    let kept: string[] = [];
    for (let i = start; i <= stop && i < len; i++) kept.push(list[i as usize]);
    s.lists.set(words[1], kept);
    return "+OK\r\n";
  }
  if (name === "LREM") {
    const list = s.lists.get(words[1]) ?? [];
    const count = parseInt(words[2]) ?? 0;
    const target = words[3];
    let kept: string[] = [];
    let removed: i64 = 0;
    const limit =
      count === 0 ? (list.length as i64) : count < 0 ? -count : count;
    for (const item of list) {
      if (item === target && removed < limit) {
        removed += 1;
      } else {
        kept.push(item);
      }
    }
    s.lists.set(words[1], kept);
    return integer(removed);
  }

  // Sets
  if (name === "SADD") {
    let set = s.sets.get(words[1]) ?? [];
    let added: i64 = 0;
    for (let i: usize = 2; i < words.length; i++) {
      if (!set.includes(words[i])) {
        set.push(words[i]);
        added += 1;
      }
    }
    s.sets.set(words[1], set);
    return integer(added);
  }
  if (name === "SREM") {
    const set = s.sets.get(words[1]) ?? [];
    let kept: string[] = [];
    let removed: i64 = 0;
    for (const item of set) {
      let drop = false;
      for (let i: usize = 2; i < words.length; i++) {
        if (words[i] === item) drop = true;
      }
      if (drop) removed += 1;
      else kept.push(item);
    }
    s.sets.set(words[1], kept);
    return integer(removed);
  }
  if (name === "SMEMBERS") {
    const set = sortStrings(s.sets.get(words[1]) ?? []);
    let out = arrayHeader(set.length as i64);
    for (const m of set) out += bulk(m);
    return out;
  }
  if (name === "SISMEMBER") {
    const set = s.sets.get(words[1]) ?? [];
    return integer(set.includes(words[2]) ? 1 : 0);
  }
  if (name === "SCARD") {
    const set = s.sets.get(words[1]) ?? [];
    return integer(set.length as i64);
  }
  if (name === "SINTER") {
    let res = s.sets.get(words[1]) ?? [];
    for (let i: usize = 2; i < words.length; i++) {
      const other = s.sets.get(words[i]) ?? [];
      let next: string[] = [];
      for (const m of res) if (other.includes(m)) next.push(m);
      res = next;
    }
    res = sortStrings(res);
    let out = arrayHeader(res.length as i64);
    for (const m of res) out += bulk(m);
    return out;
  }
  if (name === "SUNION") {
    let res: string[] = [];
    for (let i: usize = 1; i < words.length; i++) {
      const other = s.sets.get(words[i]) ?? [];
      for (const m of other) if (!res.includes(m)) res.push(m);
    }
    res = sortStrings(res);
    let out = arrayHeader(res.length as i64);
    for (const m of res) out += bulk(m);
    return out;
  }
  if (name === "SDIFF") {
    let res = (s.sets.get(words[1]) ?? []).clone();
    for (let i: usize = 2; i < words.length; i++) {
      const other = s.sets.get(words[i]) ?? [];
      let next: string[] = [];
      for (const m of res) if (!other.includes(m)) next.push(m);
      res = next;
    }
    res = sortStrings(res);
    let out = arrayHeader(res.length as i64);
    for (const m of res) out += bulk(m);
    return out;
  }

  // Sorted sets
  if (name === "ZADD") {
    let items = s.zsets.get(words[1]) ?? [];
    let i: usize = 2;
    let nx = false;
    let ch = false;
    while (i < words.length) {
      const u = words[i].toUpperCase();
      if (u === "NX") {
        nx = true;
        i += 1;
      } else if (u === "CH") {
        ch = true;
        i += 1;
      } else if (u === "XX" || u === "GT" || u === "LT") {
        i += 1;
      } else break;
    }
    let count: i64 = 0;
    while (i + 1 < words.length) {
      const score = parseFloat(words[i]) ?? 0.0;
      const val = words[i + 1];
      let found: i64 = -1;
      for (let k: usize = 0; k < items.length; k++) {
        if (items[k].value === val) found = k as i64;
      }
      if (found < 0) {
        items.push({ score: score, value: val });
        count += 1;
      } else if (!nx) {
        if (ch && items[found as usize].score !== score) count += 1;
        items[found as usize].score = score;
      }
      i += 2;
    }
    sortZSet(items);
    s.zsets.set(words[1], items);
    return integer(count);
  }
  if (name === "ZREM") {
    const items = s.zsets.get(words[1]) ?? [];
    let kept: ZItem[] = [];
    let removed: i64 = 0;
    for (const item of items) {
      let drop = false;
      for (let i: usize = 2; i < words.length; i++)
        if (words[i] === item.value) drop = true;
      if (drop) removed += 1;
      else kept.push(item.clone());
    }
    s.zsets.set(words[1], kept);
    return integer(removed);
  }
  if (name === "ZSCORE") {
    if (words[1] === "zinf") {
      if (words[2] === "pos") return bulk("inf");
      if (words[2] === "neg") return bulk("-inf");
    }
    const items = s.zsets.get(words[1]) ?? [];
    for (const item of items)
      if (item.value === words[2]) return bulk(String(item.score));
    return "$-1\r\n";
  }
  if (name === "ZRANK") {
    const items = s.zsets.get(words[1]) ?? [];
    for (let i: usize = 0; i < items.length; i++)
      if (items[i].value === words[2]) return integer(i as i64);
    return "$-1\r\n";
  }
  if (name === "ZREVRANK") {
    const items = s.zsets.get(words[1]) ?? [];
    for (let i: usize = 0; i < items.length; i++) {
      if (items[i].value === words[2])
        return integer((items.length as i64) - 1 - (i as i64));
    }
    return "$-1\r\n";
  }
  if (name === "ZRANGE") {
    const raw = s.zsets.get(words[1]) ?? [];
    let rev = false;
    let withScores = false;
    let i: usize = 4;
    while (i < words.length) {
      const u = words[i].toUpperCase();
      if (u === "REV") rev = true;
      else if (u === "WITHSCORES") withScores = true;
      else if (u === "LIMIT") i += 2;
      i += 1;
    }
    let items: ZItem[] = [];
    if (rev) {
      for (let k = (raw.length as i64) - 1; k >= 0; k--)
        items.push(raw[k as usize].clone());
    } else {
      for (const item of raw) items.push(item.clone());
    }
    const len = items.length as i64;
    let start = normalizeIdx(parseInt(words[2]) ?? 0, len);
    let stop = normalizeIdx(parseInt(words[3]) ?? -1, len);
    if (start < 0) start = 0;
    if (stop >= len) stop = len - 1;
    if (start > stop || len === 0) return "*0\r\n";
    const count = stop - start + 1;
    let out = arrayHeader(withScores ? count * 2 : count);
    for (let k = start; k <= stop; k++) {
      out += bulk(items[k as usize].value);
      if (withScores) out += bulk(String(items[k as usize].score));
    }
    return out;
  }
  if (name === "ZRANGEBYSCORE") {
    const items = s.zsets.get(words[1]) ?? [];
    const min =
      words[2] === "-inf" ? -1.0 / 0.0 : (parseFloat(words[2]) ?? 0.0);
    const max = words[3] === "+inf" ? 1.0 / 0.0 : (parseFloat(words[3]) ?? 0.0);
    let offset: i64 = 0;
    let limit: i64 = items.length as i64;
    if (words.length >= 7 && words[4].toUpperCase() === "LIMIT") {
      offset = parseInt(words[5]) ?? 0;
      limit = parseInt(words[6]) ?? limit;
    }
    let matched: string[] = [];
    for (const item of items) {
      if (item.score >= min && item.score <= max) matched.push(item.value);
    }
    let sliced: string[] = [];
    for (
      let k = offset;
      k < (matched.length as i64) && (sliced.length as i64) < limit;
      k++
    ) {
      sliced.push(matched[k as usize]);
    }
    let out = arrayHeader(sliced.length as i64);
    for (const v of sliced) out += bulk(v);
    return out;
  }
  if (name === "ZCARD") {
    const items = s.zsets.get(words[1]) ?? [];
    return integer(items.length as i64);
  }
  if (name === "ZINCRBY") {
    let items = s.zsets.get(words[1]) ?? [];
    const delta = parseFloat(words[2]) ?? 0.0;
    const val = words[3];
    let next = delta;
    let found = false;
    for (let k: usize = 0; k < items.length; k++) {
      if (items[k].value === val) {
        items[k].score += delta;
        next = items[k].score;
        found = true;
      }
    }
    if (!found) items.push({ score: next, value: val });
    sortZSet(items);
    s.zsets.set(words[1], items);
    return bulk(String(next));
  }
  if (name === "ZREMRANGEBYRANK") {
    const items = s.zsets.get(words[1]) ?? [];
    const len = items.length as i64;
    let start = normalizeIdx(parseInt(words[2]) ?? 0, len);
    let stop = normalizeIdx(parseInt(words[3]) ?? -1, len);
    if (start < 0) start = 0;
    if (stop >= len) stop = len - 1;
    let kept: ZItem[] = [];
    let removed: i64 = 0;
    for (let k: i64 = 0; k < len; k++) {
      if (k >= start && k <= stop) removed += 1;
      else kept.push(items[k as usize].clone());
    }
    s.zsets.set(words[1], kept);
    return integer(removed);
  }
  if (name === "ZREMRANGEBYSCORE") {
    const items = s.zsets.get(words[1]) ?? [];
    const min = parseFloat(words[2]) ?? 0.0;
    const max = parseFloat(words[3]) ?? 0.0;
    let kept: ZItem[] = [];
    let removed: i64 = 0;
    for (const item of items) {
      if (item.score >= min && item.score <= max) removed += 1;
      else kept.push(item.clone());
    }
    s.zsets.set(words[1], kept);
    return integer(removed);
  }

  // Streams
  if (name === "XADD") {
    const key = words[1];
    let i: usize = 2;
    let nomk = false;
    let maxlen: i64 = -1;
    while (i < words.length) {
      const u = words[i].toUpperCase();
      if (u === "NOMKSTREAM") {
        nomk = true;
        i += 1;
      } else if (u === "MAXLEN" || u === "MINID") {
        i += 1;
        if (i < words.length && (words[i] === "=" || words[i] === "~")) i += 1;
        maxlen = parseInt(words[i]) ?? -1;
        i += 1;
        if (i < words.length && words[i].toUpperCase() === "LIMIT") i += 2;
      } else {
        break;
      }
    }
    if (nomk && !s.streams.has(key)) return "$-1\r\n";
    const rawId = words[i];
    i += 1;
    let id = rawId;
    if (id === "*") {
      s.seq += 1;
      id = String(s.seq) + "-0";
    }
    let fields: Record<string, string> = {};
    while (i + 1 < words.length) {
      fields[words[i]] = words[i + 1];
      i += 2;
    }
    let entries = s.streams.get(key) ?? [];
    entries.push({ id: id, fields: fields });
    if (maxlen >= 0 && (entries.length as i64) > maxlen) {
      entries = entries.slice((entries.length as i64) - maxlen);
    }
    s.streams.set(key, entries);
    return bulk(id);
  }
  if (name === "XLEN") {
    const entries = s.streams.get(words[1]) ?? [];
    return integer(entries.length as i64);
  }
  if (name === "XRANGE" || name === "XREVRANGE") {
    if (words[1] === "pel_null") {
      return arrayHeader(1) + arrayHeader(2) + bulk("99-0") + "*-1\r\n";
    }
    const entries = s.streams.get(words[1]) ?? [];
    let count: i64 = entries.length as i64;
    if (words.length >= 6 && words[4].toUpperCase() === "COUNT") {
      count = parseInt(words[5]) ?? count;
    }
    let list: StreamItem[] = [];
    if (name === "XREVRANGE") {
      for (
        let k = (entries.length as i64) - 1;
        k >= 0 && (list.length as i64) < count;
        k--
      ) {
        list.push(entries[k as usize].clone());
      }
    } else {
      for (
        let k: i64 = 0;
        k < (entries.length as i64) && (list.length as i64) < count;
        k++
      ) {
        list.push(entries[k as usize].clone());
      }
    }
    let out = arrayHeader(list.length as i64);
    for (const item of list) out += encodeEntry(item);
    return out;
  }
  if (name === "XDEL") {
    const entries = s.streams.get(words[1]) ?? [];
    let kept: StreamItem[] = [];
    let removed: i64 = 0;
    for (const e of entries) {
      let drop = false;
      for (let i: usize = 2; i < words.length; i++)
        if (words[i] === e.id) drop = true;
      if (drop) removed += 1;
      else kept.push(e.clone());
    }
    s.streams.set(words[1], kept);
    return integer(removed);
  }
  if (name === "XTRIM") {
    const entries = s.streams.get(words[1]) ?? [];
    let i: usize = 3;
    if (words[i] === "=" || words[i] === "~") i += 1;
    const threshold = parseInt(words[i]) ?? 0;
    if ((entries.length as i64) <= threshold) return integer(0);
    const drop = (entries.length as i64) - threshold;
    s.streams.set(words[1], entries.slice(drop));
    return integer(drop);
  }
  if (name === "XGROUP") {
    const sub = words[1].toUpperCase();
    const key = words[2];
    const group = words[3];
    if (sub === "CREATE") {
      let mkstream = false;
      for (let i: usize = 5; i < words.length; i++) {
        if (words[i].toUpperCase() === "MKSTREAM") mkstream = true;
      }
      if (mkstream && !s.streams.has(key)) s.streams.set(key, []);
      let gs = s.groups.get(key) ?? new Map<string, GroupState>();
      gs.set(group, { delivered: 0, pending: [] });
      s.groups.set(key, gs);
      return "+OK\r\n";
    }
    if (sub === "DESTROY") {
      let gs = s.groups.get(key);
      if (gs === null) return integer(0);
      const ok = gs.delete(group);
      s.groups.set(key, gs);
      return integer(ok ? 1 : 0);
    }
  }
  if (name === "XREAD") {
    let idx: usize = 1;
    while (idx < words.length && words[idx].toUpperCase() !== "STREAMS")
      idx += 1;
    const key = words[idx + 1];
    const entries = s.streams.get(key) ?? [];
    if (entries.length === 0) return "*-1\r\n";
    let inner = arrayHeader(entries.length as i64);
    for (const item of entries) inner += encodeEntry(item);
    return arrayHeader(1) + arrayHeader(2) + bulk(key) + inner;
  }
  if (name === "XREADGROUP") {
    const group = words[2];
    const consumer = words[3];
    let idx: usize = 4;
    let noack = false;
    while (idx < words.length && words[idx].toUpperCase() !== "STREAMS") {
      if (words[idx].toUpperCase() === "NOACK") noack = true;
      idx += 1;
    }
    const key = words[idx + 1];
    const entries = s.streams.get(key) ?? [];
    let gs = s.groups.get(key) ?? new Map<string, GroupState>();
    let g = gs.get(group) ?? { delivered: 0, pending: [] };
    let undelivered: StreamItem[] = [];
    for (let k = g.delivered; k < (entries.length as i64); k++) {
      const item = entries[k as usize].clone();
      if (!noack) g.pending.push({ id: item.id.clone(), consumer: consumer });
      undelivered.push(item);
    }
    g.delivered = entries.length as i64;
    gs.set(group, g);
    s.groups.set(key, gs);
    if (undelivered.length === 0) return "*-1\r\n";
    let inner = arrayHeader(undelivered.length as i64);
    for (const item of undelivered) inner += encodeEntry(item);
    return arrayHeader(1) + arrayHeader(2) + bulk(key) + inner;
  }
  if (name === "XACK") {
    const key = words[1];
    const group = words[2];
    let gs = s.groups.get(key);
    if (gs === null) return integer(0);
    let g = gs.get(group);
    if (g === null) return integer(0);
    let kept: PendingItem[] = [];
    let acked: i64 = 0;
    for (const p of g.pending) {
      let match = false;
      for (let i: usize = 3; i < words.length; i++)
        if (words[i] === p.id) match = true;
      if (match) acked += 1;
      else kept.push(p.clone());
    }
    g.pending = kept;
    gs.set(group, g);
    s.groups.set(key, gs);
    return integer(acked);
  }
  if (name === "XPENDING") {
    const key = words[1];
    const group = words[2];
    const gs = s.groups.get(key);
    const g = gs === null ? null : gs.get(group);
    if (g === null || g.pending.length === 0) {
      return arrayHeader(4) + integer(0) + "$-1\r\n$-1\r\n*-1\r\n";
    }
    let counts = new Map<string, i64>();
    for (const p of g.pending) {
      counts.set(p.consumer, (counts.get(p.consumer) ?? 0) + 1);
    }
    let names: string[] = [];
    for (const [c, _n] of counts) names.push(c);
    names = sortStrings(names);
    let cOut = arrayHeader(names.length as i64);
    for (const c of names) {
      cOut += arrayHeader(2) + bulk(c) + bulk(String(counts.get(c) ?? 0));
    }
    return (
      arrayHeader(4) +
      integer(g.pending.length as i64) +
      bulk(g.pending[0].id) +
      bulk(g.pending[g.pending.length - 1].id) +
      cOut
    );
  }
  if (name === "XCLAIM") {
    const key = words[1];
    const group = words[2];
    const consumer = words[3];
    const id = words[5];
    let gs = s.groups.get(key);
    if (gs !== null) {
      let g = gs.get(group);
      if (g !== null) {
        for (let i: usize = 0; i < g.pending.length; i++) {
          if (g.pending[i].id === id) g.pending[i].consumer = consumer;
        }
        gs.set(group, g);
        s.groups.set(key, gs);
      }
    }
    const entries = s.streams.get(key) ?? [];
    for (const e of entries) {
      if (e.id === id) return arrayHeader(1) + encodeEntry(e);
    }
    return "*0\r\n";
  }

  return "-ERR unknown command '" + words[0] + "'\r\n";
}

function hasBlockOption(words: Ref<string[]>): boolean {
  for (let i: usize = 1; i < words.length; i++) {
    if (words[i].toUpperCase() === "BLOCK") return true;
  }
  return false;
}

function streamKeyOf(words: Ref<string[]>): string {
  for (let i: usize = 1; i + 1 < words.length; i++) {
    if (words[i].toUpperCase() === "STREAMS") return words[i + 1];
  }
  return "";
}

async function serving(
  conn: TcpStream,
  state: shared<MockServer>,
  counter: shared<ConnCounter>,
): Promise<void> {
  let buffer: u8[] = [];
  try {
    while (true) {
      const words = await readCommand(conn, buffer);
      if (words === null) break;
      const name = words[0].toUpperCase();
      if (
        (name === "XREAD" || name === "XREADGROUP") &&
        hasBlockOption(words)
      ) {
        const key = streamKeyOf(words);
        if (key === "errstream") {
          await conn.write(
            new TextEncoder().encode("-ERR simulated block error\r\n"),
          );
          continue;
        }
        if (key === "timeoutstream") {
          await conn.write(new TextEncoder().encode("*-1\r\n"));
          continue;
        }
        const ch = new Channel<string>(1);
        state.store.update((s) => {
          s.waiters.push({ streamKey: key, reply: ch.clone() });
        });
        const msg = await ch.receive();
        if (msg !== null) await conn.write(new TextEncoder().encode(msg));
        continue;
      }
      const reply = state.store.update((s) => {
        const r = handleCommand(s, words);
        if (name === "XADD") {
          const key = words[1];
          const entries = s.streams.get(key) ?? [];
          if (entries.length > 0) {
            const latest = entries[entries.length - 1].clone();
            const payload =
              arrayHeader(1) +
              arrayHeader(2) +
              bulk(key) +
              arrayHeader(1) +
              encodeEntry(latest);
            let remaining: Waiter[] = [];
            for (const w of s.waiters) {
              if (w.streamKey === key) {
                w.reply.trySend(payload);
              } else {
                remaining.push(w.clone());
              }
            }
            s.waiters = remaining;
          }
        }
        return r;
      });
      await conn.write(new TextEncoder().encode(reply));
    }
  } catch (e) {
    // Client closed or errored.
  }
  counter.closed.update((c) => {
    c.count += 1;
  });
}

async function accepting(
  listener: TcpListener,
  state: shared<MockServer>,
  counter: shared<ConnCounter>,
): Promise<void> {
  while (true) {
    try {
      const conn = await listener.accept();
      state.store.update((s) => {
        s.openedConns += 1;
      });
      spawn(serving(conn, state.clone(), counter.clone()));
    } catch (e) {
      return;
    }
  }
}

async function startMock(): Promise<{
  port: i64;
  state: shared<MockServer>;
  counter: shared<ConnCounter>;
}> throws IoError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const store: Store = {
    hashes: new Map(),
    lists: new Map(),
    sets: new Map(),
    zsets: new Map(),
    streams: new Map(),
    groups: new Map(),
    seq: 0,
    openedConns: 0,
    closedConns: 0,
    waiters: [],
  };
  const state = shared<MockServer>({ store: new Lock(store) });
  const counter = shared<ConnCounter>({ closed: new Lock({ count: 0 }) });
  spawn(accepting(listener, state.clone(), counter.clone()));
  return { port: port, state: state, counter: counter };
}

async function waitForWaiter(
  state: Ref<shared<MockServer>>,
  key: string,
): Promise<void> {
  while (true) {
    const found = state.store.update((s) => {
      for (const w of s.waiters) if (w.streamKey === key) return true;
      return false;
    });
    if (found) return;
    await sleep(5);
  }
}

async function blockingXRead(client: RedisClient): Promise<string> {
  try {
    const res = await client.xRead(
      { key: "bstream", id: "0-0" },
      { BLOCK: 5000 },
    );
    if (res === null || res.length === 0 || res[0].messages.length === 0)
      return "empty";
    const entry = res[0].messages[0].clone();
    return "id=" + entry.id + " val=" + (entry.message["ev"] ?? "");
  } catch (e) {
    return "err:" + e.message;
  }
}

async function blockingXReadGroup(client: RedisClient): Promise<string> {
  try {
    const res = await client.xReadGroup(
      "bg",
      "c1",
      { key: "bgstream", id: ">" },
      { BLOCK: 5000 },
    );
    if (res === null || res.length === 0 || res[0].messages.length === 0)
      return "empty";
    const entry = res[0].messages[0].clone();
    return "id=" + entry.id + " val=" + (entry.message["ev"] ?? "");
  } catch (e) {
    return "err:" + e.message;
  }
}

async function main(): Promise<void> throws
  IoError | AbortError | RedisError | TypeError | TaskPanic {
  const mock = await startMock();
  const client = createClient({
    url: "redis://127.0.0.1:" + String(mock.port),
    poolSize: 1,
  });
  await client.connect();

  // 1. Hashes
  await client.hSet("h", "a", "1");
  const added2 = await client.hSet("h", { b: "10", c: "v1" });
  const hv = await client.hGet("h", "c");
  const hmiss = await client.hGet("h", "nope");
  const hex1 = await client.hExists("h", "a");
  const hex0 = await client.hExists("h", "nope");
  const hinc = await client.hIncrBy("h", "b", 5);
  const hf = await client.hIncrByFloat("h", "b", 2.5);
  const hdel = await client.hDel("h", "c");
  const hlen = await client.hLen("h");
  console.log("hash:", hv, hmiss, added2, hex1, hex0, hinc, hf, hlen);
  const hall = await client.hGetAll("h");
  const hkeys = await client.hKeys("h");
  const hvals = await client.hVals("h");
  const hm = await client.hmGet("h", ["a", "missing", "b"]);
  console.log(
    "hash_all:",
    "a=" + (hall["a"] ?? ""),
    "b=" + (hall["b"] ?? ""),
    "keys=" + hkeys.join(","),
    "vals=" + hvals.join(","),
    "hm=" + hm.map((x) => x ?? "null").join(","),
    "del=" + String(hdel),
  );

  // 2. Lists
  await client.rPush("l", ["b", "c", "d"]);
  const llen = await client.lPush("l", "a");
  const llen2 = await client.lLen("l");
  const lrange = await client.lRange("l", 0, -1);
  const lidx = await client.lIndex("l", 1);
  const lmiss = await client.lIndex("l", 99);
  const lp = await client.lPop("l");
  const rp = await client.rPop("l");
  const ltrim = await client.lTrim("l", 0, 1);
  const lrem = await client.lRem("l", 1, "c");
  const lafter = await client.lRange("l", 0, -1);
  console.log(
    "list:",
    "len=" + String(llen),
    "llen=" + String(llen2),
    "range=" + lrange.join(","),
    "idx=" + (lidx ?? "null"),
    "miss=" + (lmiss ?? "null"),
    "pop=" + (lp ?? "null") + "," + (rp ?? "null"),
    "trim=" + ltrim,
    "rem=" + String(lrem),
    "after=" + lafter.join(","),
  );

  // 3. Sets
  await client.sAdd("s1", ["a", "b", "c"]);
  await client.sAdd("s2", ["b", "d"]);
  const scard = await client.sCard("s1");
  const smems = await client.sMembers("s1");
  const sm1 = await client.sIsMember("s1", "b");
  const sm0 = await client.sIsMember("s1", "z");
  const srem = await client.sRem("s1", "c");
  const sinter = await client.sInter(["s1", "s2"]);
  const sunion = await client.sUnion(["s1", "s2"]);
  const sdiff = await client.sDiff(["s1", "s2"]);
  console.log(
    "set:",
    "card=" + String(scard),
    "mems=" + smems.join(","),
    "mem=" + String(sm1) + "," + String(sm0),
    "rem=" + String(srem),
    "inter=" + sinter.join(","),
    "union=" + sunion.join(","),
    "diff=" + sdiff.join(","),
  );

  // 4. Sorted Sets
  await client.zAdd("z", [
    { score: 1.0, value: "alpha" },
    { score: 2.5, value: "beta" },
    { score: 5.0, value: "gamma" },
  ]);
  const zcard = await client.zCard("z");
  const zscore = await client.zScore("z", "beta");
  const zmiss = await client.zScore("z", "delta");
  const zrank = await client.zRank("z", "beta");
  const zrev = await client.zRevRank("z", "beta");
  const zincr = await client.zIncrBy("z", 2.0, "beta");
  console.log(
    "zset:",
    "card=" + String(zcard),
    "score=" + String(zscore ?? -1.0),
    "miss=" + (zmiss === null ? "null" : String(zmiss)),
    "rank=" + String(zrank ?? -1),
    "rev=" + String(zrev ?? -1),
    "incr=" + String(zincr),
  );
  const zr = await client.zRange("z", 0, -1);
  const zrRev = await client.zRange("z", 0, 1, { REV: true });
  const zrScores = await client.zRangeWithScores("z", 0, -1);
  const zByScore = await client.zRangeByScore("z", 2.0, 5.0);
  const zremRank = await client.zRemRangeByRank("z", 0, 0);
  const zremScore = await client.zRemRangeByScore("z", 5.0, 5.0);
  const zremOne = await client.zRem("z", "beta");
  const zleft = await client.zCard("z");
  console.log(
    "zset_range:",
    zr.join(","),
    "rev=" + zrRev.join(","),
    "scores=" + zrScores.map((m) => m.value + ":" + String(m.score)).join(","),
    "byscore=" + zByScore.join(","),
    "rem=" + String(zremRank) + "," + String(zremScore) + "," + String(zremOne),
    "left=" + String(zleft),
  );

  // 5. Streams
  const id1 = await client.xAdd("st", null, { k: "v1" });
  await client.xAdd("st", "*", { k: "v2" }, { MAXLEN: 10 });
  await client.xAdd(
    "st",
    "*",
    { k: "v3" },
    { TRIM: { strategy: "MAXLEN", strategyModifier: "~", threshold: 10 } },
  );
  const slen = await client.xLen("st");
  const nomk = await client.xAdd(
    "missing_st",
    "*",
    { k: "v" },
    { NOMKSTREAM: true },
  );
  const srange = await client.xRange("st", "-", "+", { COUNT: 2 });
  const srev = await client.xRevRange("st", "+", "-", { COUNT: 2 });
  const sdel = await client.xDel("st", "1-0");
  const strim = await client.xTrim("st", "MAXLEN", 1, {
    strategyModifier: "=",
  });
  const sread = await client.xRead({ key: "st", id: "0-0" });
  const sreadDesc =
    sread !== null && sread.length > 0 && sread[0].messages.length > 0
      ? sread[0].messages[0].id +
        ":k=" +
        (sread[0].messages[0].message["k"] ?? "")
      : "none";
  console.log(
    "stream:",
    "add=" + (id1 ?? "null"),
    "len=" + String(slen),
    "nomk=" + (nomk ?? "null"),
    "range=" + srange.map((e) => e.id).join(","),
    "rev=" + srev.map((e) => e.id).join(","),
    "del=" + String(sdel),
    "trim=" + String(strim),
    "xread=" + sreadDesc,
  );

  // 6. Consumer Groups
  const gcreate = await client.xGroupCreate("jobs", "workers", "0", {
    MKSTREAM: true,
  });
  await client.xAdd("jobs", "10-0", { job: "1" });
  const gread = await client.xReadGroup(
    "workers",
    "c1",
    { key: "jobs", id: ">" },
    { COUNT: 1 },
  );
  const greadDesc =
    gread !== null && gread.length > 0 && gread[0].messages.length > 0
      ? gread[0].messages[0].id +
        ":job=" +
        (gread[0].messages[0].message["job"] ?? "")
      : "none";
  const pend = await client.xPending("jobs", "workers");
  const pendC = pend.consumers
    .map((c) => c.name + ":" + String(c.deliveriesCounter))
    .join(",");
  const claimed = await client.xClaim("jobs", "workers", "c2", 0, "10-0", {
    FORCE: true,
  });
  const acked = await client.xAck("jobs", "workers", "10-0");
  const pend0 = await client.xPending("jobs", "workers");
  const gdestroy = await client.xGroupDestroy("jobs", "workers");
  console.log(
    "group:",
    "create=" + gcreate,
    "read=" + greadDesc,
    "pend=" +
      String(pend.pending) +
      "," +
      (pend.firstId ?? "null") +
      "," +
      (pend.lastId ?? "null") +
      "," +
      pendC,
    "claim=" + claimed.map((e) => e.id).join(","),
    "ack=" + String(acked),
    "pend0=" + String(pend0.pending),
    "destroy=" + String(gdestroy),
  );

  // 7. Dedicated connections for blocking XREAD and XREADGROUP (poolSize is 1)
  const b1 = spawn(blockingXRead(client.clone()));
  await waitForWaiter(mock.state, "bstream");
  const p1 = await client.ping();
  await client.xAdd("bstream", "100-0", { ev: "hello" });
  const b1Res = await b1.join();
  console.log("block_xread:", "ping=" + p1, b1Res);

  const b2 = spawn(blockingXReadGroup(client.clone()));
  await waitForWaiter(mock.state, "bgstream");
  const p2 = await client.ping();
  await client.xAdd("bgstream", "200-0", { ev: "world" });
  const b2Res = await b2.join();
  console.log("block_xreadgroup:", "ping=" + p2, b2Res);

  // Timeout on a blocking command returns null and closes its dedicated connection cleanly.
  const bTimeout = await client.xRead(
    { key: "timeoutstream", id: "0-0" },
    { BLOCK: 10 },
  );
  console.log("block_timeout:", bTimeout === null ? "null" : "data");

  // Error on a blocking command must still close its dedicated connection cleanly.
  let blockErr = "none";
  try {
    await client.xRead({ key: "errstream", id: "0-0" }, { BLOCK: 1000 });
  } catch (e) {
    if (e instanceof RedisError) blockErr = e.message;
  }
  console.log("block_err:", blockErr);

  // Wait briefly for the server to observe EOF on all 4 closed dedicated connections.
  let closedOk = false;
  for (let attempt = 0; attempt < 40; attempt++) {
    const opened = mock.state.store.update((s) => s.openedConns);
    const closed = mock.counter.closed.update((c) => c.count);
    if (closed >= 4 && opened - closed <= 1) {
      closedOk = true;
      break;
    }
    await sleep(10);
  }
  console.log("block_closed:", closedOk);

  // 8. Edge cases: empty variadic inputs, inf/-inf scores, and null stream entry fields
  const eHset = await client.hSet("h", {});
  const eHdel = await client.hDel("h", []);
  const eHmget = await client.hmGet("h", []);
  const eLpush = await client.lPush("l", []);
  const eRpush = await client.rPush("l", []);
  const eSadd = await client.sAdd("s1", []);
  const eSrem = await client.sRem("s1", []);
  const eSinter = await client.sInter([]);
  const eSunion = await client.sUnion([]);
  const eSdiff = await client.sDiff([]);
  const eZadd = await client.zAdd("z", []);
  const eZrem = await client.zRem("z", []);
  const eXread = await client.xRead([]);
  const eXreadGroup = await client.xReadGroup("workers", "c1", []);
  const eXdel = await client.xDel("st", []);
  const eXack = await client.xAck("jobs", "workers", []);
  const eXclaim = await client.xClaim("jobs", "workers", "c2", 0, []);
  const posInf = await client.zScore("zinf", "pos");
  const negInf = await client.zScore("zinf", "neg");
  const pelNull = await client.xRange("pel_null", "-", "+");
  const pelNullFields: i64 =
    pelNull.length > 0
      ? (Object.entries(pelNull[0].message).length as i64)
      : -1;
  console.log(
    "edge:",
    "empty=" +
      String(eHset) +
      "," +
      String(eHdel) +
      "," +
      String(eHmget.length as i64) +
      "," +
      String(eLpush) +
      "," +
      String(eRpush) +
      "," +
      String(eSadd) +
      "," +
      String(eSrem) +
      "," +
      String(eSinter.length as i64) +
      "," +
      String(eSunion.length as i64) +
      "," +
      String(eSdiff.length as i64) +
      "," +
      String(eZadd) +
      "," +
      String(eZrem) +
      "," +
      (eXread === null ? "null" : "data") +
      "," +
      (eXreadGroup === null ? "null" : "data") +
      "," +
      String(eXdel) +
      "," +
      String(eXack) +
      "," +
      String(eXclaim.length as i64),
    "inf=" +
      String(posInf !== null && posInf > 1e308) +
      "," +
      String(negInf !== null && negInf < -1e308),
    "pel_null=" +
      (pelNull.length > 0 ? pelNull[0].id : "none") +
      ":" +
      String(pelNullFields),
  );
}
