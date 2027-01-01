import {
  resolveSrv as dnsResolveSrv,
  resolveTxt as dnsResolveTxt,
} from "std:dns/promises";

declare function fsh_rt_crypto_digest(
  which: i64,
  key: Ptr<u8>,
  keyLength: i64,
  data: Ptr<u8>,
  length: i64,
  rounds: i64,
  out: MutPtr<u8>,
): i64;
declare function fsh_rt_crypto_missing(): Ptr<u8>;
declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

// What the server said went wrong: its message, its numeric code, as 11000 for a duplicate key,
// the code's name when it gave one, and any errorLabels (such as TransientTransactionError).
export class MongoError extends Error {
  code: i64;
  codeName: string;
  errorLabels: string[];
  constructor(
    message: string,
    code: i64,
    codeName: string,
    errorLabels: string[] = [],
  ) {
    super(message);
    this.name = "MongoError";
    this.code = code;
    this.codeName = codeName;
    this.errorLabels = errorLabels;
  }

  hasErrorLabel(this: Ref<this>, label: string): boolean {
    for (const l of this.errorLabels) {
      if (l === label) return true;
    }
    return false;
  }
}

// A document that can't be written as BSON or read as the type asked for, or BSON that is malformed.
export class BsonError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "BsonError";
  }
}

// BSON's ObjectId and date as MongoDB's Extended JSON writes them, which is how a document's type
// names them: a field typed ObjectId reads and writes an ObjectId, and one typed BsonDate a date.
export type ObjectId = { $oid: string };
export type BsonDate = { $date: string };
export type BsonValue = Json;
export type BsonDoc = Map<string, Json>;

// Read preference mode: "primary" (default), "primaryPreferred", "secondary",
// "secondaryPreferred", or "nearest".
export type ReadPreferenceMode = string;

// A DNS SRV record returned when resolving mongodb+srv:// seedlists.
export type MongoSrvRecord = {
  name: string;
  port: i64;
  priority: i64;
  weight: i64;
};

// Optional DNS resolver hook for mongodb+srv:// discovery (defaults to std:dns/promises).
export type SrvResolver = {
  resolveSrv: (hostname: string) => Promise<MongoSrvRecord[]> throws IoError;
  resolveTxt: (hostname: string) => Promise<string[][]> throws IoError;
};

// Options for MongoClient.connect.
export type MongoClientOptions = {
  replicaSet?: string;
  readPreference?: ReadPreferenceMode;
  retryReads?: boolean;
  retryWrites?: boolean;
  directConnection?: boolean;
  srvResolver?: SrvResolver;
  hostAliases?: Map<string, string>;
};

// Options for Db.collection.
export type CollectionOptions = {
  readPreference?: ReadPreferenceMode;
};

// Discovered state of a single MongoDB server in a topology.
export type ServerDescription = {
  address: string;
  host: string;
  port: i64;
  type: string;
  setName: string;
  primary: string;
  hosts: string[];
  electionId: string;
  setVersion: i64;
  maxWireVersion: i64;
  roundTripTimeMS: i64;
  lastUpdateTime: i64;
  error: string;
};

// Snapshot of the client's discovered topology.
export type TopologyDescription = {
  type: string;
  setName: string;
  servers: Map<string, ServerDescription>;
};

// A find's sort as Mongoose writes it, field names in order, each with a leading '-' when it sorts
// descending, as "-age name"; and how many documents to skip, give at most, and fetch per round trip.
export type FindOptions = {
  sort?: string;
  limit?: i64;
  skip?: i64;
  batchSize?: i64;
  readPreference?: ReadPreferenceMode;
  session?: ClientSession;
};
// Whether an update or replace that matches nothing inserts instead, plus optional arrayFilters and hint.
export type UpdateOptions = {
  upsert?: boolean;
  arrayFilters?: BsonValue[];
  hint?: BsonValue;
  session?: ClientSession;
};
// Options for Collection.aggregate.
export type AggregateOptions = {
  allowDiskUse?: boolean;
  maxTimeMS?: i64;
  batchSize?: i64;
  comment?: string;
  hint?: BsonValue;
  readPreference?: ReadPreferenceMode;
  session?: ClientSession;
};
// Options for Collection.createIndex.
export type CreateIndexOptions = {
  name?: string;
  unique?: boolean;
  sparse?: boolean;
  expireAfterSeconds?: i64;
  partialFilterExpression?: BsonValue;
  background?: boolean;
  session?: ClientSession;
};
// Options for Collection.listIndexes.
export type ListIndexesOptions = {
  batchSize?: i64;
  maxTimeMS?: i64;
  readPreference?: ReadPreferenceMode;
  session?: ClientSession;
};
// One index descriptor returned by Collection.listIndexes.
export type IndexInfo = {
  v?: i64;
  key: BsonDoc;
  name: string;
  unique?: boolean;
  sparse?: boolean;
  expireAfterSeconds?: i64;
  partialFilterExpression?: BsonValue;
  background?: boolean;
};
// Options for Collection.findOneAndUpdate.
export type FindOneAndUpdateOptions = {
  returnDocument?: string;
  upsert?: boolean;
  sort?: BsonValue;
  projection?: BsonValue;
  arrayFilters?: BsonValue[];
  hint?: BsonValue;
  maxTimeMS?: i64;
  session?: ClientSession;
};
// Options for Collection.findOneAndReplace.
export type FindOneAndReplaceOptions = {
  returnDocument?: string;
  upsert?: boolean;
  sort?: BsonValue;
  projection?: BsonValue;
  hint?: BsonValue;
  maxTimeMS?: i64;
  session?: ClientSession;
};
// Options for Collection.findOneAndDelete.
export type FindOneAndDeleteOptions = {
  sort?: BsonValue;
  projection?: BsonValue;
  hint?: BsonValue;
  maxTimeMS?: i64;
  session?: ClientSession;
};
// Options for Collection.distinct.
export type DistinctOptions = {
  maxTimeMS?: i64;
  comment?: string;
  readPreference?: ReadPreferenceMode;
  session?: ClientSession;
};
// Options for commands that take a session (and optional readPreference for reads).
export type CommandSessionOptions = {
  readPreference?: ReadPreferenceMode;
  session?: ClientSession;
};
// Read concern for a transaction.
export type ReadConcern = {
  level: string;
};
// Write concern for commitTransaction and abortTransaction.
export type WriteConcern = {
  w?: BsonValue;
  j?: boolean;
  wtimeout?: i64;
};
// Options for startTransaction and withTransaction.
export type TransactionOptions = {
  readConcern?: ReadConcern;
  writeConcern?: WriteConcern;
  maxCommitTimeMS?: i64;
  maxRetries?: i64;
  retryTimeoutMS?: i64;
};
// Options for MongoClient.startSession.
export type SessionOptions = {
  defaultTransactionOptions?: TransactionOptions;
};
// Resume token carried on change stream events and cursor replies.
export type ResumeToken = BsonValue;
// Namespace of a change stream event.
export type ChangeStreamNamespace = {
  db: string;
  coll?: string;
};
// Fields modified or removed by an update change stream event.
export type ChangeStreamUpdateDescription = {
  updatedFields?: BsonDoc;
  removedFields?: string[];
  truncatedArrays?: BsonValue[];
};
// One event yielded by Collection.watch.
export type ChangeStreamEvent<T = BsonDoc> = {
  _id: ResumeToken;
  operationType: string;
  fullDocument?: T | null;
  fullDocumentBeforeChange?: T | null;
  ns?: ChangeStreamNamespace;
  documentKey?: BsonDoc;
  updateDescription?: ChangeStreamUpdateDescription;
  clusterTime?: BsonValue;
};
// Options for Collection.watch.
export type ChangeStreamOptions = {
  fullDocument?: string;
  fullDocumentBeforeChange?: string;
  resumeAfter?: ResumeToken;
  startAfter?: ResumeToken;
  startAtOperationTime?: BsonValue;
  batchSize?: i64;
  maxAwaitTimeMS?: i64;
  maxResumeAttempts?: i64;
  readPreference?: ReadPreferenceMode;
  session?: ClientSession;
};
// Individual operations accepted by Collection.bulkWrite.
export type BulkInsertOne<T> = { document: T };
export type BulkUpdateOne = {
  filter: BsonValue;
  update: BsonValue;
  upsert?: boolean;
  arrayFilters?: BsonValue[];
  hint?: BsonValue;
};
export type BulkUpdateMany = {
  filter: BsonValue;
  update: BsonValue;
  upsert?: boolean;
  arrayFilters?: BsonValue[];
  hint?: BsonValue;
};
export type BulkReplaceOne<T> = {
  filter: BsonValue;
  replacement: T;
  upsert?: boolean;
  hint?: BsonValue;
};
export type BulkDeleteOne = {
  filter: BsonValue;
  hint?: BsonValue;
};
export type BulkDeleteMany = {
  filter: BsonValue;
  hint?: BsonValue;
};
export type BulkWriteOperation<T> = {
  insertOne?: BulkInsertOne<T>;
  updateOne?: BulkUpdateOne;
  updateMany?: BulkUpdateMany;
  replaceOne?: BulkReplaceOne<T>;
  deleteOne?: BulkDeleteOne;
  deleteMany?: BulkDeleteMany;
};
export type BulkWriteOptions = {
  ordered?: boolean;
  session?: ClientSession;
};
export type BulkWriteResult = {
  insertedCount: i64;
  matchedCount: i64;
  modifiedCount: i64;
  deletedCount: i64;
  upsertedCount: i64;
  upsertedIds: Map<i64, BsonValue>;
};
// The _id the driver gave a document written without one, or null when it had its own.
export type InsertOneResult = { insertedId: ObjectId | null };
export type InsertManyResult = {
  insertedCount: i64;
  insertedIds: (ObjectId | null)[];
};
export type UpdateResult = {
  matchedCount: i64;
  modifiedCount: i64;
  upsertedCount: i64;
  upsertedId: BsonValue;
};
export type DeleteResult = { deletedCount: i64 };

// A new ObjectId: four bytes of the time in seconds, then eight random ones.
// ponytail: random bytes in place of the spec's process id and counter; add the counter if ids
// made in one second need to sort by when they were made.
export function objectId(): ObjectId {
  let bytes: u8[] = new Array(12).fill(0 as u8);
  return objectIdInto(bytes);
}

// A date as BsonDate writes it.
export function bsonDate(date: Ref<Date>): BsonDate {
  return { $date: date.toISOString() };
}

// Fills twelve bytes with a new ObjectId's and gives it.
function objectIdInto(bytes: Mut<u8[]>): ObjectId {
  const now = Date.now() / 1000;
  for (let i = 0; i < 4; i++)
    bytes[i as usize] = ((now >> (8 * (3 - i))) & 255) as u8;
  unsafe {
    fsh_rt_random_fill(mutPtrOf(bytes[4]), 8);
  }
  return { $oid: bytes.toHex() };
}

// A value as a BSON document, through its JSON form: what JSON.stringify writes for it, fields in
// the order it writes them, whole numbers as int32 or int64 and others as doubles.
export function serialize<T>(doc: Ref<T>): u8[] throws BsonError {
  return bsonOf(JSON.stringify(doc));
}

// A BSON document read as a T, through its JSON form, as JSON.parse<T> reads it.
export function deserialize<T>(bytes: Ref<u8[]>): T throws BsonError {
  const [json, end] = documentJson(bytes, 0, false, 0);
  if (end !== (bytes.length as i64))
    throw new BsonError(
      "the BSON document ends at byte " +
        String(end) +
        " of " +
        String(bytes.length as i64),
    );
  return readAs<T>(json);
}

function readAs<T>(json: string): T throws BsonError {
  try {
    return JSON.parse<T>(json);
  } catch (e) {
    throw new BsonError(
      "the document can't be read as the type asked for: " + e.message,
    );
  }
}

function le32(out: Mut<u8[]>, n: i64) {
  for (let i = 0; i < 4; i++) out.push(((n >> (8 * i)) & 255) as u8);
}

function le64(out: Mut<u8[]>, n: i64) {
  for (let i = 0; i < 8; i++) out.push(((n >> (8 * i)) & 255) as u8);
}

function get32(b: Ref<u8[]>, at: i64): i64 {
  let n: i64 = 0;
  for (let i = 3; i >= 0; i--) n = (n << 8) | (b[(at + i) as usize] as i64);
  return n >= 2147483648 ? n - 4294967296 : n;
}

function get64(b: Ref<u8[]>, at: i64): i64 {
  let n: i64 = 0;
  for (let i = 7; i >= 0; i--) n = (n << 8) | (b[(at + i) as usize] as i64);
  return n;
}

// A BSON document as it is written: its elements, then framed by done with its length and end.
// count, key and text say what it holds so far, for the Extended JSON forms of ObjectId and date.
class Doc {
  body: u8[] = [];
  count: i64 = 0;
  key: string = "";
  text: string = "";

  head(this: Mut<this>, kind: u8, name: string): void throws BsonError {
    this.body.push(kind);
    for (const b of new TextEncoder().encode(name)) {
      if (b === 0)
        throw new BsonError("a BSON field name can't hold a NUL character");
      this.body.push(b);
    }
    this.body.push(0);
    this.count += 1;
    this.key = name;
  }

  string(this: Mut<this>, name: string, value: string): void throws BsonError {
    this.head(2, name);
    const bytes = new TextEncoder().encode(value);
    le32(this.body, (bytes.length as i64) + 1);
    for (const b of bytes) this.body.push(b);
    this.body.push(0);
    this.text = value;
  }

  int32(this: Mut<this>, name: string, value: i64): void throws BsonError {
    this.head(16, name);
    le32(this.body, value);
  }

  int64(this: Mut<this>, name: string, value: i64): void throws BsonError {
    this.head(18, name);
    le64(this.body, value);
  }

  double(this: Mut<this>, name: string, value: f64): void throws BsonError {
    this.head(1, name);
    le64(this.body, unsafe { (ptrOf(value) as Ptr<i64>).read() });
  }

  bool(this: Mut<this>, name: string, value: boolean): void throws BsonError {
    this.head(8, name);
    this.body.push(value ? 1 : 0);
  }

  null(this: Mut<this>, name: string): void throws BsonError {
    this.head(10, name);
  }

  // A framed document or array, kind 3 or 4.
  nested(
    this: Mut<this>,
    kind: u8,
    name: string,
    framed: Ref<u8[]>,
  ): void throws BsonError {
    this.head(kind, name);
    for (const b of framed) this.body.push(b);
  }

  // Documents as an array's elements, named 0, 1 and on.
  array(
    this: Mut<this>,
    name: string,
    docs: Ref<u8[][]>,
  ): void throws BsonError {
    let items = new Doc();
    for (let i: usize = 0; i < docs.length; i++)
      items.nested(3, String(i as i64), docs[i]);
    this.nested(4, name, items.done());
  }

  binary(
    this: Mut<this>,
    name: string,
    bytes: Ref<u8[]>,
  ): void throws BsonError {
    this.binaryWithSubtype(name, 0, bytes);
  }

  binaryWithSubtype(
    this: Mut<this>,
    name: string,
    subtype: u8,
    bytes: Ref<u8[]>,
  ): void throws BsonError {
    this.head(5, name);
    le32(this.body, bytes.length as i64);
    this.body.push(subtype);
    for (const b of bytes) this.body.push(b);
  }

  done(this: Ref<this>): u8[] {
    let out: u8[] = [];
    le32(out, (this.body.length as i64) + 5);
    for (const b of this.body) out.push(b);
    out.push(0);
    return out;
  }
}

// JSON text read a value at a time, as JSON.stringify writes it.
class JsonText {
  bytes: u8[];
  at: i64 = 0;
  constructor(text: string) {
    this.bytes = new TextEncoder().encode(text);
  }

  // The next byte past any whitespace, 0 at the end.
  peek(this: Mut<this>): u8 {
    while (this.at < (this.bytes.length as i64)) {
      const b = this.bytes[this.at as usize];
      if (b !== 32 && b !== 9 && b !== 10 && b !== 13) return b;
      this.at += 1;
    }
    return 0;
  }

  expect(this: Mut<this>, b: u8): void throws BsonError {
    if (this.peek() !== b)
      throw new BsonError(
        "the value's JSON form is malformed at byte " + String(this.at),
      );
    this.at += 1;
  }

  string(this: Mut<this>): string throws BsonError {
    this.peek();
    const start = this.at;
    this.expect(34);
    while (
      this.at < (this.bytes.length as i64) &&
      this.bytes[this.at as usize] !== 34
    )
      this.at += this.bytes[this.at as usize] === 92 ? 2 : 1;
    this.expect(34);
    try {
      return JSON.parse<string>(
        new TextDecoder().decode(this.bytes.slice(start, this.at)),
      );
    } catch (e) {
      throw new BsonError(
        "the value's JSON form has a malformed string: " + e.message,
      );
    }
  }

  // The text of a number, true, false or null.
  word(this: Mut<this>): string {
    this.peek();
    const start = this.at;
    while (this.at < (this.bytes.length as i64)) {
      const b = this.bytes[this.at as usize];
      if (
        b === 44 ||
        b === 93 ||
        b === 125 ||
        b === 32 ||
        b === 10 ||
        b === 13 ||
        b === 9
      )
        break;
      this.at += 1;
    }
    return new TextDecoder().decode(this.bytes.slice(start, this.at));
  }
}

// Milliseconds since the epoch of an ISO 8601 time in UTC, YYYY-MM-DDTHH:MM:SS with optional
// fractional seconds and a Z, or null when the text isn't one.
function isoMillis(text: string): i64 | null {
  const m =
    /^(-?[0-9]{4,6})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]{1,9})?Z$/.exec(
      text,
    );
  if (m === null) return null;
  const y = parseInt(m[1]) ?? 0;
  const mo = parseInt(m[2]) ?? 0;
  const d = parseInt(m[3]) ?? 0;
  if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
  // Days from 1970-01-01 to the date, by Howard Hinnant's days_from_civil.
  const yy = mo <= 2 ? y - 1 : y;
  const era = (yy >= 0 ? yy : yy - 399) / 400;
  const yoe = yy - era * 400;
  const doy = (153 * (mo > 2 ? mo - 3 : mo + 9) + 2) / 5 + d - 1;
  const doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  const days = era * 146097 + doe - 719468;
  const seconds =
    ((parseInt(m[4]) ?? 0) * 60 + (parseInt(m[5]) ?? 0)) * 60 +
    (parseInt(m[6]) ?? 0);
  const fraction = m[7] ?? "";
  const ms =
    fraction.length === 0
      ? 0
      : (parseInt((fraction.slice(1) + "00").slice(0, 3)) ?? 0);
  return (days * 86400 + seconds) * 1000 + ms;
}

// A value's JSON text as a BSON document; it must be a JSON object.
function bsonOf(json: string): u8[] throws BsonError {
  let r = new JsonText(json);
  if (r.peek() !== 123)
    throw new BsonError(
      "a BSON document is written from an object, and this value's JSON form isn't one: " +
        json,
    );
  const doc = objectDoc(r, 0);
  if (r.peek() !== 0)
    throw new BsonError("the value's JSON form has more after its object");
  return doc.done();
}

// A value nests no deeper than this, as the server's own limit is 100.
const MAX_DEPTH = 100;

// The object at the reader as a document's elements.
function objectDoc(r: Mut<JsonText>, depth: i64): Doc throws BsonError {
  if (depth > MAX_DEPTH)
    throw new BsonError(
      "the document nests over " + String(MAX_DEPTH) + " deep",
    );
  let d = new Doc();
  r.expect(123);
  if (r.peek() === 125) {
    r.at += 1;
    return d;
  }
  while (true) {
    const name = r.string();
    r.expect(58);
    element(r, d, name, depth);
    const b = r.peek();
    r.at += 1;
    if (b === 125) return d;
    if (b !== 44)
      throw new BsonError(
        "the value's JSON form is malformed at byte " + String(r.at - 1),
      );
  }
}

// The value at the reader written to d as the element name.
function element(
  r: Mut<JsonText>,
  d: Mut<Doc>,
  name: string,
  depth: i64,
): void throws BsonError {
  const b = r.peek();
  if (b === 34) {
    d.string(name, r.string());
    return;
  }
  if (b === 123) {
    const inner = objectDoc(r, depth + 1);
    if (inner.count === 1 && inner.key === "$oid") {
      let id: u8[] = [];
      try {
        id = u8.fromHex(inner.text);
      } catch (e) {
        id = [];
      }
      if (id.length !== 12)
        throw new BsonError(
          "an ObjectId's $oid is 24 hex digits, not '" + inner.text + "'",
        );
      d.head(7, name);
      for (const x of id) d.body.push(x);
      return;
    }
    if (inner.count === 1 && inner.key === "$date") {
      const ms = isoMillis(inner.text);
      if (ms === null)
        throw new BsonError(
          "a date's $date is an ISO 8601 time in UTC, as toISOString writes it, not '" +
            inner.text +
            "'",
        );
      d.head(9, name);
      le64(d.body, ms);
      return;
    }
    d.nested(3, name, inner.done());
    return;
  }
  if (b === 91) {
    if (depth + 1 > MAX_DEPTH)
      throw new BsonError(
        "the document nests over " + String(MAX_DEPTH) + " deep",
      );
    let items = new Doc();
    r.expect(91);
    if (r.peek() === 93) r.at += 1;
    else {
      while (true) {
        const key = String(items.count);
        element(r, items, key, depth + 1);
        const c = r.peek();
        r.at += 1;
        if (c === 93) break;
        if (c !== 44)
          throw new BsonError(
            "the value's JSON form is malformed at byte " + String(r.at - 1),
          );
      }
    }
    d.nested(4, name, items.done());
    return;
  }
  const word = r.word();
  if (word === "true" || word === "false") d.bool(name, word === "true");
  else if (word === "null") d.null(name);
  else if (/^-?[0-9]+$/.test(word) && parseInt(word) !== null) {
    const n = parseInt(word) ?? 0;
    if (n >= -2147483648 && n <= 2147483647) d.int32(name, n);
    else d.int64(name, n);
  } else {
    const f = parseFloat(word);
    if (f === null)
      throw new BsonError(
        "the value's JSON form has '" + word + "' where a value goes",
      );
    d.double(name, f);
  }
}

// The document starting at at as JSON text, an array's as a JSON array, and where it ends.
function documentJson(
  b: Ref<u8[]>,
  at: i64,
  array: boolean,
  depth: i64,
): [string, i64] throws BsonError {
  if (depth > MAX_DEPTH)
    throw new BsonError(
      "the BSON document nests over " + String(MAX_DEPTH) + " deep",
    );
  if (at + 5 > (b.length as i64))
    throw new BsonError(
      "the BSON document at byte " + String(at) + " is cut short",
    );
  const length = get32(b, at);
  const end = at + length;
  if (length < 5 || end > (b.length as i64) || b[(end - 1) as usize] !== 0)
    throw new BsonError(
      "the BSON document at byte " + String(at) + " has a malformed length",
    );
  let out = array ? "[" : "{";
  let p = at + 4;
  let first = true;
  while (p < end - 1) {
    const kind = b[p as usize];
    let nameEnd = p + 1;
    while (nameEnd < end && b[nameEnd as usize] !== 0) nameEnd++;
    if (nameEnd >= end - 1)
      throw new BsonError(
        "the BSON element at byte " + String(p) + " has no end to its name",
      );
    if (!first) out += ",";
    first = false;
    if (!array)
      out +=
        JSON.stringify(new TextDecoder().decode(b.slice(p + 1, nameEnd))) + ":";
    const [text, next] = valueJson(b, kind, nameEnd + 1, end - 1, depth);
    out += text;
    p = next;
  }
  if (p !== end - 1)
    throw new BsonError(
      "the BSON document at byte " + String(at) + " runs past its length",
    );
  return [out + (array ? "]" : "}"), end];
}

// Throws unless n bytes from at fit before limit.
function fits(at: i64, n: i64, limit: i64): void throws BsonError {
  if (n < 0 || at + n > limit)
    throw new BsonError(
      "the BSON value at byte " + String(at) + " runs past its document",
    );
}

// The value of a kind at at as JSON text, and where the next element starts.
function valueJson(
  b: Ref<u8[]>,
  kind: u8,
  at: i64,
  limit: i64,
  depth: i64,
): [string, i64] throws BsonError {
  if (kind === 1) {
    fits(at, 8, limit);
    const bits = get64(b, at);
    const f = unsafe { (ptrOf(bits) as Ptr<f64>).read() };
    return [Number.isFinite(f) ? String(f) : "null", at + 8];
  }
  if (kind === 2 || kind === 13 || kind === 14) {
    fits(at, 4, limit);
    const n = get32(b, at);
    fits(at + 4, n, limit);
    if (n < 1 || b[(at + 3 + n) as usize] !== 0)
      throw new BsonError(
        "the BSON string at byte " + String(at) + " has a malformed length",
      );
    return [
      JSON.stringify(new TextDecoder().decode(b.slice(at + 4, at + 3 + n))),
      at + 4 + n,
    ];
  }
  if (kind === 3 || kind === 4) {
    const [text, end] = documentJson(b, at, kind === 4, depth + 1);
    if (end > limit)
      throw new BsonError(
        "the BSON value at byte " + String(at) + " runs past its document",
      );
    return [text, end];
  }
  if (kind === 5) {
    fits(at, 5, limit);
    const n = get32(b, at);
    fits(at + 5, n, limit);
    const bytes = b.slice(at + 5, at + 5 + n);
    return [JSON.stringify(bytes), at + 5 + n];
  }
  if (kind === 6 || kind === 10) return ["null", at];
  if (kind === 7) {
    fits(at, 12, limit);
    return ['{"$oid":"' + b.slice(at, at + 12).toHex() + '"}', at + 12];
  }
  if (kind === 8) {
    fits(at, 1, limit);
    return [b[at as usize] === 0 ? "false" : "true", at + 1];
  }
  if (kind === 9) {
    fits(at, 8, limit);
    const ms = get64(b, at);
    // A Date panics on a time it can't hold.
    if (ms < -8640000000000000 || ms > 8640000000000000)
      throw new BsonError(
        "the BSON date at byte " +
          String(at) +
          " is " +
          String(ms) +
          " milliseconds from 1970, further than a Date holds",
      );
    return ['{"$date":"' + new Date(ms).toISOString() + '"}', at + 8];
  }
  if (kind === 11) {
    let p = at;
    let parts: string[] = [];
    for (let i = 0; i < 2; i++) {
      const start = p;
      while (p < limit && b[p as usize] !== 0) p++;
      if (p >= limit)
        throw new BsonError(
          "the BSON regular expression at byte " +
            String(at) +
            " runs past its document",
        );
      parts.push(JSON.stringify(new TextDecoder().decode(b.slice(start, p))));
      p++;
    }
    return [
      '{"$regularExpression":{"pattern":' +
        parts[0] +
        ',"options":' +
        parts[1] +
        "}}",
      p,
    ];
  }
  if (kind === 16) {
    fits(at, 4, limit);
    return [String(get32(b, at)), at + 4];
  }
  if (kind === 17) {
    fits(at, 8, limit);
    return [
      '{"$timestamp":{"t":' +
        String(get32(b, at + 4) & 4294967295) +
        ',"i":' +
        String(get32(b, at) & 4294967295) +
        "}}",
      at + 8,
    ];
  }
  if (kind === 18) {
    fits(at, 8, limit);
    return [String(get64(b, at)), at + 8];
  }
  if (kind === 127) return ['{"$maxKey":1}', at];
  if (kind === 255) return ['{"$minKey":1}', at];
  throw new BsonError(
    "BSON type " +
      String(kind as i64) +
      " at byte " +
      String(at) +
      " isn't one Fish reads yet",
  );
}

// A reply's fields every command shares: ok, and what went wrong when it isn't 1, or a write
// that failed in part.
type WriteFailure = { index: i64; code: i64; errmsg: string };
type Status = {
  ok: f64;
  errmsg?: string;
  code?: i64;
  codeName?: string;
  errorLabels?: string[];
  writeErrors?: WriteFailure[];
};

// A reply's JSON, thrown as a MongoError when the command failed.
function checked(json: string): string throws MongoError | BsonError {
  const s = readAs<Status>(json);
  const labels: string[] =
    s.errorLabels !== undefined ? s.errorLabels.clone() : [];
  if (s.ok !== 1)
    throw new MongoError(
      s.errmsg ?? "the command failed",
      s.code ?? 0,
      s.codeName ?? "",
      labels,
    );
  const failures = s.writeErrors;
  if (failures !== undefined && failures.length > 0)
    throw new MongoError(
      failures[0].errmsg.clone(),
      failures[0].code,
      "",
      labels,
    );
  return json;
}

function digest(
  which: i64,
  key: Ref<u8[]>,
  data: Ref<u8[]>,
  rounds: i64,
): u8[] throws IoError {
  // A pointer is taken to an element, so an empty input is passed as one byte of length 0.
  const k: u8[] = key.length === 0 ? [0 as u8] : key.clone();
  const d: u8[] = data.length === 0 ? [0 as u8] : data.clone();
  let out: u8[] = new Array(32).fill(0 as u8);
  const ok = unsafe {
    fsh_rt_crypto_digest(
      which,
      ptrOf(k[0]),
      key.length as i64,
      ptrOf(d[0]),
      data.length as i64,
      rounds,
      mutPtrOf(out[0]),
    )
  };
  if (ok !== 1) {
    const why = unsafe { fromCString(fsh_rt_crypto_missing()) };
    throw new IoError(
      why.length > 0
        ? "MongoDB's password authentication hashes with OpenSSL: " + why
        : "OpenSSL couldn't hash the password for MongoDB's authentication",
    );
  }
  return out;
}

function hmac(key: Ref<u8[]>, data: string): u8[] throws IoError {
  return digest(1, key, new TextEncoder().encode(data), 0);
}

type SeedHost = {
  host: string;
  port: i64;
};

// What a URL asks for: authSource is the database the user is defined in.
type Config = {
  seeds: SeedHost[];
  user: string;
  password: string;
  database: string;
  authSource: string;
  tls: boolean;
  max: i64;
  replicaSet: string;
  readPreference: ReadPreferenceMode;
  retryReads: boolean;
  retryWrites: boolean;
  directConnection: boolean;
  hostAliases: Map<string, string>;
};

type HelloReply = {
  isWritablePrimary?: boolean;
  ismaster?: boolean;
  secondary?: boolean;
  arbiterOnly?: boolean;
  setName?: string;
  hosts?: string[];
  passives?: string[];
  arbiters?: string[];
  primary?: string;
  me?: string;
  electionId?: BsonValue;
  setVersion?: i64;
  maxWireVersion?: i64;
  msg?: string;
};

type OpenHostResult = {
  conn: Conn;
  hello: HelloReply;
  rttMs: i64;
};

type Sasl = { conversationId: i64; done: boolean; payload: u8[] };

// A server's reply as OP_MSG frames it, past the 16-byte header, the flags and a section of kind 0.
const OP_MSG = 2013;
// The largest message a server sends: 48 MB, its maxMessageSizeBytes, and room for the header.
const MAX_MESSAGE = 48000000 + 16384;

// One connection, holding what it read past the last reply.
class Conn {
  stream: TcpStream;
  buffer: u8[] = [];
  requests: i64 = 0;

  constructor(stream: TcpStream) {
    this.stream = stream;
  }

  // Opens a connection to one host, running hello (with isMaster fallback) and SCRAM-SHA-256.
  static async openHost(
    c: Ref<Config>,
    host: string,
    port: i64,
  ): Promise<OpenHostResult> throws
    MongoError | BsonError | IoError | AbortError {
    const alias = c.hostAliases.get(host.toLowerCase());
    const dialHost = alias !== null ? alias : host.clone();
    const stream = await TcpStream.connect(dialHost, port);
    if (c.tls)
      await __tlsClient(stream, host, "", new AbortController().signal);
    let conn = new Conn(stream);
    const t0 = Date.now();
    let hello = new Doc();
    hello.int32("hello", 1);
    hello.string("$db", "admin");
    const helloBytes = hello.done();
    let replyJson = "";
    try {
      const raw = await conn.exchange(helloBytes);
      replyJson = checked(raw);
    } catch (e) {
      if (e instanceof MongoError && e.code === 59) {
        let im = new Doc();
        im.int32("isMaster", 1);
        im.string("$db", "admin");
        const imBytes = im.done();
        const rawIm = await conn.exchange(imBytes);
        replyJson = checked(rawIm);
      } else {
        throw e;
      }
    }
    const rttMs = Date.now() - t0;
    const reply = readAs<HelloReply>(replyJson);
    const wire = reply.maxWireVersion ?? 0;
    if (wire < 6)
      throw new MongoError(
        "the server speaks wire version " +
          String(wire) +
          "; Fish's driver needs MongoDB 3.6 or newer, version 6",
        0,
        "",
      );
    if (c.user.length > 0) await conn.scram(c);
    return { conn: conn, hello: reply, rttMs: rttMs < 0 ? 0 : rttMs };
  }

  // Sends a command document and gives its reply as JSON text, whatever its ok.
  async exchange(
    this: Mut<this>,
    body: Ref<u8[]>,
  ): Promise<string> throws BsonError | IoError | AbortError {
    this.requests += 1;
    let message: u8[] = [];
    le32(message, (body.length as i64) + 21);
    le32(message, this.requests);
    le32(message, 0);
    le32(message, OP_MSG);
    le32(message, 0);
    message.push(0);
    for (const b of body) message.push(b);
    await this.stream.write(message);
    while (true) {
      if (this.buffer.length >= 4) {
        const n = get32(this.buffer, 0);
        if (n < 21 || n > MAX_MESSAGE)
          throw new IoError("the MongoDB server sent a malformed message");
        if ((this.buffer.length as i64) >= n) {
          const reply = this.buffer.splice(0, n);
          if (get32(reply, 12) !== OP_MSG || reply[20] !== 0)
            throw new IoError(
              "the MongoDB server sent a reply other than OP_MSG's",
            );
          const [json, _end] = documentJson(reply, 21, false, 0);
          return json;
        }
      }
      const got = await this.stream.read(65536);
      if (got.length === 0)
        throw new IoError("the MongoDB server closed the connection");
      for (const b of got) this.buffer.push(b);
    }
  }

  async command(
    this: Mut<this>,
    body: Ref<u8[]>,
  ): Promise<string> throws MongoError | BsonError | IoError | AbortError {
    const reply = await this.exchange(body);
    return checked(reply);
  }

  // SCRAM-SHA-256, RFC 5802 and 7677, through saslStart and saslContinue against authSource.
  // ponytail: the password isn't SASLprep'd, so one outside ASCII may not match what the server holds.
  async scram(
    this: Mut<this>,
    c: Ref<Config>,
  ): Promise<void> throws MongoError | BsonError | IoError | AbortError {
    let random: u8[] = new Array(18).fill(0 as u8);
    unsafe {
      fsh_rt_random_fill(mutPtrOf(random[0]), 18);
    }
    const nonce = random.toBase64();
    const first =
      "n=" +
      c.user.replaceAll("=", "=3D").replaceAll(",", "=2C") +
      ",r=" +
      nonce;
    let options = new Doc();
    options.bool("skipEmptyExchange", true);
    let start = new Doc();
    start.int32("saslStart", 1);
    start.string("mechanism", "SCRAM-SHA-256");
    start.binary("payload", new TextEncoder().encode("n,," + first));
    start.nested(3, "options", options.done());
    start.string("$db", c.authSource);
    const startBytes = start.done();

    const startReply = await this.command(startBytes);
    const started = readAs<Sasl>(startReply);
    const challenge = new TextDecoder().decode(started.payload);
    let serverNonce = "";
    let salt = "";
    let rounds: i64 = 0;
    for (const part of challenge.split(",")) {
      if (part.startsWith("r=")) serverNonce = part.slice(2);
      else if (part.startsWith("s=")) salt = part.slice(2);
      else if (part.startsWith("i=")) rounds = parseInt(part.slice(2)) ?? 0;
    }
    let saltBytes: u8[] = [];
    try {
      saltBytes = u8.fromBase64(salt);
    } catch (e) {
      saltBytes = [];
    }
    if (!serverNonce.startsWith(nonce) || saltBytes.length === 0 || rounds <= 0)
      throw new IoError("the MongoDB server sent a malformed SCRAM challenge");
    // MongoDB's default is 15000; a count near INT_MAX would hold a thread for minutes.
    if (rounds > 10000000)
      throw new IoError(
        "the MongoDB server asks for " +
          String(rounds) +
          " SCRAM iterations, more than the 10000000 Fish allows",
      );
    const salted = digest(
      2,
      new TextEncoder().encode(c.password),
      saltBytes,
      rounds,
    );
    const clientKey = hmac(salted, "Client Key");
    const none: u8[] = [];
    const storedKey = digest(0, none, clientKey, 0);
    const final = "c=biws,r=" + serverNonce;
    const message = first + "," + challenge + "," + final;
    const signature = hmac(storedKey, message);
    let proof: u8[] = [];
    for (let i: usize = 0; i < 32; i++) proof.push(clientKey[i] ^ signature[i]);
    let step = new Doc();
    step.int32("saslContinue", 1);
    step.int32("conversationId", started.conversationId);
    step.binary(
      "payload",
      new TextEncoder().encode(final + ",p=" + proof.toBase64()),
    );
    step.string("$db", c.authSource);
    const stepBytes = step.done();

    const stepReply = await this.command(stepBytes);
    let answer = readAs<Sasl>(stepReply);
    const expected =
      "v=" + hmac(hmac(salted, "Server Key"), message).toBase64();
    if (new TextDecoder().decode(answer.payload).split(",")[0] !== expected)
      throw new IoError(
        "the MongoDB server's SCRAM signature doesn't match: it may not know the password",
      );
    while (!answer.done) {
      let more = new Doc();
      more.int32("saslContinue", 1);
      more.int32("conversationId", started.conversationId);
      more.binary("payload", none);
      more.string("$db", c.authSource);
      const moreBytes = more.done();

      const moreReply = await this.command(moreBytes);
      answer = readAs<Sasl>(moreReply);
    }
  }
}

// A URL's user, password or database name with its percent escapes decoded, '+' staying itself.
function decoded(text: string): string {
  return new URLSearchParams("v=" + text.replaceAll("+", "%2B")).get("v") ?? "";
}

// A URL option's value, its name read in any case, as MongoDB's connection string rules have it.
function option(params: Ref<URLSearchParams>, name: string): string | null {
  for (const [key, value] of params.entries())
    if (key.toLowerCase() === name.toLowerCase()) return value;
  return null;
}

// Normalizes a readPreference mode string to its canonical MongoDB name.
function normalizeReadPreference(
  mode: string,
): ReadPreferenceMode throws TypeError {
  const lower = mode.toLowerCase();
  if (lower === "primary") return "primary";
  if (lower === "primarypreferred") return "primaryPreferred";
  if (lower === "secondary") return "secondary";
  if (lower === "secondarypreferred") return "secondaryPreferred";
  if (lower === "nearest") return "nearest";
  throw new TypeError(
    "readPreference must be primary, primaryPreferred, secondary, secondaryPreferred, or nearest, not " +
      __shown(mode),
  );
}

// Parses a boolean URL option ("true" or "false").
function boolOption(
  params: Ref<URLSearchParams>,
  name: string,
  defaultVal: boolean,
): boolean throws TypeError {
  const val = option(params, name);
  if (val === null) return defaultVal;
  if (val === "true") return true;
  if (val === "false") return false;
  throw new TypeError(name + " is 'true' or 'false', not " + __shown(val));
}

// Whether the URL asks for TLS, by tls or its older name ssl. Every certificate is verified, so
// the options that loosen that are only checked for being well formed.
function wantsTls(
  params: Ref<URLSearchParams>,
  defaultTls: boolean,
): boolean throws TypeError {
  let given: string | null = null;
  for (const [key, value] of params.entries()) {
    const name = key.toLowerCase();
    const switches = name === "tls" || name === "ssl";
    if (
      !switches &&
      name !== "tlsinsecure" &&
      name !== "tlsallowinvalidcertificates" &&
      name !== "tlsallowinvalidhostnames"
    )
      continue;
    if (value !== "true" && value !== "false")
      throw new TypeError(key + " is 'true' or 'false', not " + __shown(value));
    if (!switches) continue;
    if (given !== null && given !== value)
      throw new TypeError(
        "the MongoDB URL gives tls or ssl as both 'true' and 'false'",
      );
    given = value;
  }
  if (given === null) {
    if (!defaultTls) __plainText(params, "", "tls=true");
    return defaultTls;
  }
  return given === "true";
}

function stripTrailingDot(name: string): string {
  if (name.endsWith(".")) return name.slice(0, (name.length as i64) - 1);
  return name;
}

// Normalizes a host and port into a canonical map key ("host:port" or "[ipv6]:port").
function addrKey(host: string, port: i64): string {
  const h = host.toLowerCase();
  if (h.includes(":")) return "[" + h + "]:" + String(port);
  return h + ":" + String(port);
}

// Parses a single host[:port] or [ipv6][:port] seed entry.
function parseHostPort(entry: string): SeedHost throws TypeError {
  const trimmed = entry.trim();
  if (trimmed.length === 0)
    throw new TypeError("the MongoDB URL contains an empty host entry");
  if (trimmed.startsWith("[")) {
    const close = trimmed.indexOf("]");
    if (close < 0)
      throw new TypeError("the MongoDB URL has an unclosed IPv6 host literal");
    const host = trimmed.slice(1, close);
    if (host.length === 0)
      throw new TypeError("the MongoDB URL contains an empty IPv6 host");
    const rest = trimmed.slice(close + 1);
    if (rest.length === 0) return { host: host, port: 27017 };
    if (!rest.startsWith(":"))
      throw new TypeError(
        "the MongoDB URL has invalid characters after IPv6 host",
      );
    const portText = rest.slice(1);
    const port = /^[0-9]+$/.test(portText) ? (parseInt(portText) ?? -1) : -1;
    if (port < 1 || port > 65535)
      throw new TypeError(
        "the MongoDB URL has an invalid port " + __shown(portText),
      );
    return { host: host, port: port };
  }
  const colon = trimmed.lastIndexOf(":");
  if (colon >= 0) {
    const host = trimmed.slice(0, colon);
    const portText = trimmed.slice(colon + 1);
    if (host.length === 0)
      throw new TypeError("the MongoDB URL contains an empty host");
    if (portText.length === 0) return { host: host, port: 27017 };
    const port = /^[0-9]+$/.test(portText) ? (parseInt(portText) ?? -1) : -1;
    if (port < 1 || port > 65535)
      throw new TypeError(
        "the MongoDB URL has an invalid port " + __shown(portText),
      );
    return { host: host, port: port };
  }
  return { host: trimmed, port: 27017 };
}

function parseAddrString(addr: string): SeedHost | null {
  try {
    return parseHostPort(addr);
  } catch (_e) {
    return null;
  }
}

// Validates an SRV target against the parent domain per MongoDB's Initial DNS Seedlist Discovery spec.
function validateSrvTarget(
  target: string,
  parentDomain: string,
): string throws TypeError {
  const norm = stripTrailingDot(target).toLowerCase();
  const suffix = "." + parentDomain;
  if (!norm.endsWith(suffix) || norm.length <= suffix.length)
    throw new TypeError(
      "SRV target '" +
        target +
        "' does not share parent domain '" +
        parentDomain +
        "'",
    );
  return norm;
}

// Parses a mongodb:// or mongodb+srv:// URL (resolving SRV and TXT records when needed).
async function resolveConfig(
  url: string,
  options: Ref<MongoClientOptions>,
): Promise<Config> throws TypeError | IoError {
  const isSrv = url.startsWith("mongodb+srv://");
  const isStd = url.startsWith("mongodb://");

  if (!isSrv && !isStd) {
    let bad = new URL("mongodb://localhost");
    try {
      bad = new URL(url);
    } catch (e) {
      throw new TypeError(
        "the MongoDB URL can't be read as a URL: " + e.message,
      );
    }
    throw new TypeError(
      "a MongoDB URL starts with mongodb://, not " + bad.protocol,
    );
  }

  let seeds: SeedHost[] = [];
  let user = "";
  let password = "";
  let database = "";
  let params = new URLSearchParams();

  if (isSrv) {
    const rest = url.slice(14);
    let authEnd = rest.length as i64;
    const slashIdx = rest.indexOf("/");
    const qIdx = rest.indexOf("?");
    if (slashIdx >= 0 && slashIdx < authEnd) authEnd = slashIdx;
    if (qIdx >= 0 && qIdx < authEnd) authEnd = qIdx;
    const authority = rest.slice(0, authEnd);
    const tail = rest.slice(authEnd);

    let hostsPart = authority;
    const atIdx = authority.lastIndexOf("@");
    if (atIdx >= 0) {
      const userinfo = authority.slice(0, atIdx);
      hostsPart = authority.slice(atIdx + 1);
      const colonIdx = userinfo.indexOf(":");
      if (colonIdx >= 0) {
        user = decoded(userinfo.slice(0, colonIdx));
        password = decoded(userinfo.slice(colonIdx + 1));
      } else {
        user = decoded(userinfo);
      }
    }

    if (hostsPart.includes(","))
      throw new TypeError(
        "a mongodb+srv:// URL must name a single hostname, not multiple hosts",
      );
    if (hostsPart.includes(":") || hostsPart.includes("["))
      throw new TypeError("a mongodb+srv:// URL must not specify a port");
    const normHost = stripTrailingDot(hostsPart).toLowerCase();
    const labels = normHost.split(".");
    let validLabels = labels.length >= 3;
    for (const lbl of labels) {
      if (lbl.length === 0) validLabels = false;
    }
    if (!validLabels)
      throw new TypeError(
        "a mongodb+srv:// hostname must have at least three dot-separated parts",
      );
    const parentDomain = labels.slice(1).join(".");

    let tailUrl = new URL("mongodb://localhost");
    try {
      const normTail =
        tail.length === 0 ? "/" : tail.startsWith("/") ? tail : "/" + tail;
      tailUrl = new URL("mongodb://localhost" + normTail);
    } catch (e) {
      throw new TypeError(
        "the MongoDB URL can't be read as a URL: " + e.message,
      );
    }
    database = decoded(
      tailUrl.pathname.startsWith("/")
        ? tailUrl.pathname.slice(1)
        : tailUrl.pathname,
    );

    const srvQuery = "_mongodb._tcp." + normHost;
    let srvRecords: MongoSrvRecord[] = [];
    if (options.srvResolver !== undefined) {
      srvRecords = await options.srvResolver.resolveSrv(srvQuery);
    } else {
      const nativeSrv = await dnsResolveSrv(srvQuery);
      for (const r of nativeSrv) {
        srvRecords.push({
          name: r.name,
          port: r.port,
          priority: r.priority,
          weight: r.weight,
        });
      }
    }
    if (srvRecords.length === 0)
      throw new IoError(
        "DNS SRV lookup for " + srvQuery + " returned no records",
      );
    for (const rec of srvRecords) {
      const validHost = validateSrvTarget(rec.name, parentDomain);
      if (rec.port < 1 || rec.port > 65535)
        throw new TypeError(
          "SRV record for '" +
            rec.name +
            "' has invalid port " +
            String(rec.port),
        );
      seeds.push({ host: validHost, port: rec.port });
    }

    // Optional TXT record for default options (authSource, replicaSet, loadBalanced).
    let txtRecords: string[][] = [];
    try {
      if (options.srvResolver !== undefined) {
        txtRecords = await options.srvResolver.resolveTxt(normHost);
      } else {
        txtRecords = await dnsResolveTxt(normHost);
      }
    } catch (_e) {
      txtRecords = [];
    }
    if (txtRecords.length > 1)
      throw new TypeError(
        "DNS TXT lookup for " +
          normHost +
          " returned multiple TXT records; at most one is allowed",
      );
    if (txtRecords.length === 1) {
      const txtParams = new URLSearchParams(txtRecords[0].join(""));
      for (const [k, v] of txtParams.entries()) {
        const lower = k.toLowerCase();
        if (
          lower !== "authsource" &&
          lower !== "replicaset" &&
          lower !== "loadbalanced"
        )
          throw new TypeError(
            "DNS TXT option " +
              __shown(k) +
              " is not allowed; only authSource, replicaSet, and loadBalanced are permitted",
          );
        params.set(k, v);
      }
    }
    // Connection string query parameters override TXT record options.
    for (const [k, v] of tailUrl.searchParams.entries()) {
      let existingKey = "";
      for (const [ek, _ev] of params.entries()) {
        if (ek.toLowerCase() === k.toLowerCase()) existingKey = ek;
      }
      if (existingKey.length > 0) params.delete(existingKey);
      params.append(k, v);
    }
  } else {
    const rest = url.slice(10);
    let authEnd = rest.length as i64;
    const slashIdx = rest.indexOf("/");
    const qIdx = rest.indexOf("?");
    if (slashIdx >= 0 && slashIdx < authEnd) authEnd = slashIdx;
    if (qIdx >= 0 && qIdx < authEnd) authEnd = qIdx;
    const authority = rest.slice(0, authEnd);
    const tail = rest.slice(authEnd);

    const atIdx = authority.lastIndexOf("@");
    const hostsPart = atIdx >= 0 ? authority.slice(atIdx + 1) : authority;

    if (hostsPart.includes(",")) {
      if (atIdx >= 0) {
        const userinfo = authority.slice(0, atIdx);
        const colonIdx = userinfo.indexOf(":");
        if (colonIdx >= 0) {
          user = decoded(userinfo.slice(0, colonIdx));
          password = decoded(userinfo.slice(colonIdx + 1));
        } else {
          user = decoded(userinfo);
        }
      }
      for (const part of hostsPart.split(",")) {
        seeds.push(parseHostPort(part));
      }
      let tailUrl = new URL("mongodb://localhost");
      try {
        const normTail =
          tail.length === 0 ? "/" : tail.startsWith("/") ? tail : "/" + tail;
        tailUrl = new URL("mongodb://localhost" + normTail);
      } catch (e) {
        throw new TypeError(
          "the MongoDB URL can't be read as a URL: " + e.message,
        );
      }
      database = decoded(
        tailUrl.pathname.startsWith("/")
          ? tailUrl.pathname.slice(1)
          : tailUrl.pathname,
      );
      params = tailUrl.searchParams;
    } else {
      let u = new URL("mongodb://localhost");
      try {
        u = new URL(url);
      } catch (e) {
        // The URL itself isn't repeated, as it may hold a password.
        throw new TypeError(
          "the MongoDB URL can't be read as a URL: " + e.message,
        );
      }
      if (u.protocol !== "mongodb:")
        throw new TypeError(
          "a MongoDB URL starts with mongodb://, not " + u.protocol,
        );
      const port = u.port.length === 0 ? 27017 : (parseInt(u.port) ?? 27017);
      const host = u.hostname.startsWith("[")
        ? u.hostname.slice(1, (u.hostname.length as i64) - 1)
        : u.hostname;
      seeds.push({ host: host.length === 0 ? "localhost" : host, port: port });
      user = decoded(u.username);
      password = decoded(u.password);
      database = decoded(
        u.pathname.startsWith("/") ? u.pathname.slice(1) : u.pathname,
      );
      params = u.searchParams;
    }
  }

  const maxText = option(params, "maxPoolSize") ?? "100";
  const max = /^[0-9]+$/.test(maxText) ? (parseInt(maxText) ?? 0) : 0;
  if (max < 1)
    throw new TypeError(
      "maxPoolSize is a whole number of at least 1, not " + __shown(maxText),
    );
  const mechanism = option(params, "authMechanism") ?? "SCRAM-SHA-256";
  if (mechanism !== "SCRAM-SHA-256")
    throw new TypeError(
      "authMechanism " +
        __shown(mechanism) +
        " isn't one Fish's driver speaks; it speaks SCRAM-SHA-256",
    );
  const tls = wantsTls(params, isSrv);
  const authSource =
    option(params, "authSource") ??
    (database.length === 0 ? "admin" : database);

  const replicaSet =
    options.replicaSet !== undefined
      ? options.replicaSet.clone()
      : (option(params, "replicaSet") ?? "");
  const readPrefRaw =
    options.readPreference !== undefined
      ? options.readPreference.clone()
      : (option(params, "readPreference") ?? "primary");
  const readPreference = normalizeReadPreference(readPrefRaw);
  const retryReads =
    options.retryReads !== undefined
      ? options.retryReads
      : boolOption(params, "retryReads", true);
  const retryWrites =
    options.retryWrites !== undefined
      ? options.retryWrites
      : boolOption(params, "retryWrites", true);
  const directConnection =
    options.directConnection !== undefined
      ? options.directConnection
      : boolOption(params, "directConnection", false);

  let hostAliases = new Map<string, string>();
  if (options.hostAliases !== undefined) {
    for (const [k, v] of options.hostAliases) {
      hostAliases.set(k.toLowerCase(), v.clone());
    }
  }

  return {
    seeds: seeds,
    user: user,
    password: password,
    database: database.length === 0 ? "test" : database,
    authSource: authSource,
    tls: tls,
    max: max,
    replicaSet: replicaSet,
    readPreference: readPreference,
    retryReads: retryReads,
    retryWrites: retryWrites,
    directConnection: directConnection,
    hostAliases: hostAliases,
  };
}

// Appends raw BSON element bytes to an already-framed BSON document.
function appendBsonFields(
  baseDoc: Ref<u8[]>,
  extraBody: Ref<u8[]>,
): u8[] throws BsonError {
  if ((baseDoc.length as i64) < 5)
    throw new BsonError("cannot append fields to a malformed BSON document");
  const baseLen = baseDoc.length as i64;
  const newLen = baseLen + (extraBody.length as i64);
  let out: u8[] = [];
  le32(out, newLen);
  for (let i: i64 = 4; i < baseLen - 1; i++) out.push(baseDoc[i as usize]);
  for (const b of extraBody) out.push(b);
  out.push(0);
  return out;
}

// Appends $readPreference: { mode } to a command document.
function appendReadPreference(
  baseDoc: Ref<u8[]>,
  mode: ReadPreferenceMode,
): u8[] throws BsonError {
  let rp = new Doc();
  rp.string("mode", mode);
  let extra = new Doc();
  extra.nested(3, "$readPreference", rp.done());
  return appendBsonFields(baseDoc, extra.body);
}

// Appends lsid (if not already present) and txnNumber for a retryable write outside a transaction.
function appendRetryWriteFields(
  baseDoc: Ref<u8[]>,
  lsidBytes: Ref<u8[]>,
  txnNumber: i64,
  hasLsid: boolean,
): u8[] throws BsonError {
  let extra = new Doc();
  if (!hasLsid) writeLsid(extra, lsidBytes);
  extra.int64("txnNumber", txnNumber);
  return appendBsonFields(baseDoc, extra.body);
}

// Returns true when a MongoError indicates the target server stepped down or became unreachable.
function isTopologyChangeMongoError(e: Ref<MongoError>): boolean {
  const code = e.code;
  return (
    code === 91 || // ShutdownInProgress
    code === 189 || // PrimarySteppedDown
    code === 10107 || // NotWritablePrimary
    code === 11600 || // InterruptedAtShutdown
    code === 11602 || // InterruptedDueToReplStateChange
    code === 13435 || // NotPrimaryNoSecondaryOk
    code === 13436
  ); // NotPrimaryOrSecondary
}

// Returns true when a read MongoError is retryable once after failover per MongoDB's Retryable Reads spec.
function isRetryableReadMongoError(e: Ref<MongoError>): boolean {
  if (e.hasErrorLabel("RetryableReadError")) return true;
  const code = e.code;
  return (
    code === 6 || // HostUnreachable
    code === 7 || // HostNotFound
    code === 89 || // NetworkTimeout
    code === 91 || // ShutdownInProgress
    code === 133 || // FailedToSatisfyReadPreference
    code === 189 || // PrimarySteppedDown
    code === 9001 || // SocketException
    code === 10107 || // NotWritablePrimary
    code === 11600 || // InterruptedAtShutdown
    code === 11602 || // InterruptedDueToReplStateChange
    code === 13435 || // NotPrimaryNoSecondaryOk
    code === 13436
  ); // NotPrimaryOrSecondary
}

// Returns true when a write MongoError is retryable once after failover per MongoDB's Retryable Writes spec.
function isRetryableWriteMongoError(e: Ref<MongoError>): boolean {
  if (e.hasErrorLabel("RetryableWriteError")) return true;
  const code = e.code;
  return (
    code === 6 || // HostUnreachable
    code === 7 || // HostNotFound
    code === 89 || // NetworkTimeout
    code === 91 || // ShutdownInProgress
    code === 189 || // PrimarySteppedDown
    code === 9001 || // SocketException
    code === 10107 || // NotWritablePrimary
    code === 11600 || // InterruptedAtShutdown
    code === 11602 || // InterruptedDueToReplStateChange
    code === 13435 || // NotPrimaryNoSecondaryOk
    code === 13436
  ); // NotPrimaryOrSecondary
}

type HostPool = shared<{
  host: string;
  port: i64;
  gate: Semaphore;
  idle: Lock<Conn[]>;
}>;

type TopologyState = {
  type: string;
  setName: string;
  maxElectionId: string;
  maxSetVersion: i64;
  servers: Map<string, ServerDescription>;
  pools: Map<string, HostPool>;
  rrCounter: i64;
  implicitSessionId: u8[];
  implicitTxnNumber: i64;
};

type Shared = { lock: Lock<TopologyState> };

type ReadCommandResult = {
  replyJson: string;
  serverAddr: string;
};

function makeUnknownServer(host: string, port: i64): ServerDescription {
  return {
    address: addrKey(host, port),
    host: host,
    port: port,
    type: "unknown",
    setName: "",
    primary: "",
    hosts: [],
    electionId: "",
    setVersion: -1,
    maxWireVersion: 0,
    roundTripTimeMS: 0,
    lastUpdateTime: 0,
    error: "",
  };
}

function electionIdText(v: Ref<BsonValue | undefined>): string {
  if (v === undefined || v === null) return "";
  if (typeof v === "string") return v.clone();
  if (v instanceof Map) {
    const oid = v.get("$oid");
    if (oid !== null && typeof oid === "string") return oid.clone();
  }
  return JSON.stringify(v);
}

// Compares two (setVersion, electionId) tuples: <0 if a < b, 0 if equal, >0 if a > b.
function compareElection(
  setVerA: i64,
  elecA: string,
  setVerB: i64,
  elecB: string,
): i64 {
  if (setVerA !== setVerB) return setVerA < setVerB ? -1 : 1;
  if (elecA === elecB) return 0;
  return elecA < elecB ? -1 : 1;
}

function ensureHostPool(
  topo: Mut<TopologyState>,
  host: string,
  port: i64,
  maxPoolSize: i64,
): HostPool {
  const key = addrKey(host, port);
  const existing = topo.pools.get(key);
  if (existing !== null) return existing.clone();
  const empty: Conn[] = [];
  const pool: HostPool = shared({
    host: host.clone(),
    port: port,
    gate: new Semaphore(maxPoolSize),
    idle: new Lock<Conn[]>(empty),
  });
  topo.pools.set(key, pool.clone());
  return pool;
}

function recomputeTopologyType(
  topo: Mut<TopologyState>,
  directConnection: boolean,
): void {
  if (directConnection) {
    topo.type = "single";
    return;
  }
  let hasPrimary = false;
  let hasRsMember = false;
  let hasStandaloneOrMongos = false;
  for (const [_k, sd] of topo.servers) {
    if (sd.type === "rsPrimary") {
      hasPrimary = true;
      hasRsMember = true;
    } else if (
      sd.type === "rsSecondary" ||
      sd.type === "rsArbiter" ||
      sd.type === "rsOther"
    ) {
      hasRsMember = true;
    } else if (sd.type === "standalone" || sd.type === "mongos") {
      hasStandaloneOrMongos = true;
    }
  }
  if (hasPrimary) topo.type = "replicaSetWithPrimary";
  else if (hasRsMember || topo.setName.length > 0)
    topo.type = "replicaSetNoPrimary";
  else if (hasStandaloneOrMongos) topo.type = "single";
  else topo.type = "unknown";
}

// Updates topology state with a hello/isMaster reply and returns newly discovered hosts to probe.
function applyHello(
  topo: Mut<TopologyState>,
  config: Ref<Config>,
  host: string,
  port: i64,
  reply: Ref<HelloReply>,
  rttMs: i64,
): SeedHost[] {
  const key = addrKey(host, port);
  const replySetName = reply.setName ?? "";
  const isWritablePrimary =
    reply.isWritablePrimary === true || reply.ismaster === true;
  const isSecondary = reply.secondary === true;
  const isArbiter = reply.arbiterOnly === true;
  const isMongos = reply.msg === "isdbgrid";

  let serverType = "unknown";
  if (isMongos) {
    serverType = "mongos";
  } else if (replySetName.length > 0) {
    if (isWritablePrimary) serverType = "rsPrimary";
    else if (isSecondary) serverType = "rsSecondary";
    else if (isArbiter) serverType = "rsArbiter";
    else serverType = "rsOther";
  } else {
    serverType = "standalone";
  }

  // Verify replicaSet name matches configured replicaSet if any.
  if (config.replicaSet.length > 0 && replySetName !== config.replicaSet) {
    let bad = makeUnknownServer(host.clone(), port);
    bad.error =
      "replicaSet name mismatch: expected '" +
      config.replicaSet +
      "', got '" +
      replySetName +
      "'";
    bad.lastUpdateTime = Date.now();
    topo.servers.set(key, bad);
    recomputeTopologyType(topo, config.directConnection);
    return [];
  }

  if (topo.setName.length === 0 && replySetName.length > 0) {
    topo.setName = replySetName.clone();
  }

  const elecId = electionIdText(reply.electionId);
  const setVer = reply.setVersion ?? -1;

  // SDAM election staleness check for rsPrimary.
  if (serverType === "rsPrimary") {
    if (elecId.length > 0 && topo.maxElectionId.length > 0) {
      const cmp = compareElection(
        setVer,
        elecId,
        topo.maxSetVersion,
        topo.maxElectionId,
      );
      if (cmp < 0) {
        // Stale primary from an older election; ignore its primary claim.
        let stale = makeUnknownServer(host.clone(), port);
        stale.setName = replySetName.clone();
        stale.electionId = elecId;
        stale.setVersion = setVer;
        stale.lastUpdateTime = Date.now();
        stale.error = "stale primary electionId";
        topo.servers.set(key, stale);
        recomputeTopologyType(topo, config.directConnection);
        return [];
      }
    }
    if (elecId.length > 0) {
      topo.maxElectionId = elecId.clone();
      topo.maxSetVersion = setVer;
    }
    // Demote any other server previously recorded as rsPrimary.
    let oldPrimaries: string[] = [];
    for (const [k, sd] of topo.servers) {
      if (k !== key && sd.type === "rsPrimary") oldPrimaries.push(k);
    }
    for (const k of oldPrimaries) {
      const old = topo.servers.get(k);
      if (old !== null) {
        let updated = old.clone();
        updated.type = "unknown";
        topo.servers.set(k, updated);
      }
    }
  }

  let discoveredHosts: string[] = [];
  if (reply.hosts !== undefined) {
    for (const h of reply.hosts) discoveredHosts.push(h.clone());
  }
  let primaryNorm = "";
  if (reply.primary !== undefined && reply.primary.length > 0) {
    const parsed = parseAddrString(reply.primary);
    primaryNorm =
      parsed !== null
        ? addrKey(parsed.host, parsed.port)
        : reply.primary.clone();
  }

  const desc: ServerDescription = {
    address: key.clone(),
    host: host.clone(),
    port: port,
    type: serverType,
    setName: replySetName,
    primary: primaryNorm,
    hosts: discoveredHosts.clone(),
    electionId: elecId,
    setVersion: setVer,
    maxWireVersion: reply.maxWireVersion ?? 0,
    roundTripTimeMS: rttMs,
    lastUpdateTime: Date.now(),
    error: "",
  };
  topo.servers.set(key, desc);
  ensureHostPool(topo, host, port, config.max);

  let toProbe: SeedHost[] = [];
  if (!config.directConnection) {
    let candidates: string[] = [];
    for (const h of discoveredHosts) candidates.push(h);
    if (reply.primary !== undefined && reply.primary.length > 0)
      candidates.push(reply.primary.clone());
    for (const cand of candidates) {
      const parsed = parseAddrString(cand);
      if (parsed === null) continue;
      const ck = addrKey(parsed.host, parsed.port);
      if (!topo.servers.has(ck)) {
        topo.servers.set(
          ck,
          makeUnknownServer(parsed.host.clone(), parsed.port),
        );
        ensureHostPool(topo, parsed.host, parsed.port, config.max);
        toProbe.push(parsed);
      }
    }
  }

  recomputeTopologyType(topo, config.directConnection);
  return toProbe;
}

// Marks a server as unknown and drops its idle connections.
function markServerUnknown(
  topo: Mut<TopologyState>,
  key: string,
  errMsg: string,
  directConnection: boolean,
): void {
  const existing = topo.servers.get(key);
  if (existing !== null) {
    let updated = existing.clone();
    updated.type = "unknown";
    updated.error = errMsg;
    updated.lastUpdateTime = Date.now();
    topo.servers.set(key, updated);
  }
  const pool = topo.pools.get(key);
  if (pool !== null) {
    pool.idle.update((cs) => {
      while (cs.length > 0) cs.pop();
    });
  }
  recomputeTopologyType(topo, directConnection);
}

// Selects a server key from the current topology for a read or write operation.
function selectServer(
  topo: Mut<TopologyState>,
  readPref: ReadPreferenceMode,
  isWrite: boolean,
  inTransaction: boolean,
): { key: string; serverType: string } | null {
  let primaries: ServerDescription[] = [];
  let secondaries: ServerDescription[] = [];
  let standalones: ServerDescription[] = [];

  for (const [_k, sd] of topo.servers) {
    if (sd.type === "rsPrimary") primaries.push(sd.clone());
    else if (sd.type === "rsSecondary") secondaries.push(sd.clone());
    else if (sd.type === "standalone" || sd.type === "mongos")
      standalones.push(sd.clone());
  }

  // Writes and in-transaction operations always route to primary (or standalone/mongos).
  if (isWrite || inTransaction) {
    if (primaries.length > 0) {
      return {
        key: primaries[0].address.clone(),
        serverType: primaries[0].type.clone(),
      };
    }
    if (standalones.length > 0) {
      return {
        key: standalones[0].address.clone(),
        serverType: standalones[0].type.clone(),
      };
    }
    return null;
  }

  // Single-server topology (standalone, mongos, or directConnection).
  if (topo.type === "single") {
    if (primaries.length > 0)
      return {
        key: primaries[0].address.clone(),
        serverType: primaries[0].type.clone(),
      };
    if (standalones.length > 0)
      return {
        key: standalones[0].address.clone(),
        serverType: standalones[0].type.clone(),
      };
    if (secondaries.length > 0)
      return {
        key: secondaries[0].address.clone(),
        serverType: secondaries[0].type.clone(),
      };
    return null;
  }

  // Replica set read preferences.
  if (readPref === "primary") {
    if (primaries.length > 0)
      return {
        key: primaries[0].address.clone(),
        serverType: primaries[0].type.clone(),
      };
    if (standalones.length > 0)
      return {
        key: standalones[0].address.clone(),
        serverType: standalones[0].type.clone(),
      };
    return null;
  }

  if (readPref === "primaryPreferred") {
    if (primaries.length > 0)
      return {
        key: primaries[0].address.clone(),
        serverType: primaries[0].type.clone(),
      };
    if (secondaries.length > 0) {
      const idx = (topo.rrCounter % (secondaries.length as i64)) as usize;
      topo.rrCounter += 1;
      return {
        key: secondaries[idx].address.clone(),
        serverType: secondaries[idx].type.clone(),
      };
    }
    if (standalones.length > 0)
      return {
        key: standalones[0].address.clone(),
        serverType: standalones[0].type.clone(),
      };
    return null;
  }

  if (readPref === "secondary") {
    if (secondaries.length > 0) {
      const idx = (topo.rrCounter % (secondaries.length as i64)) as usize;
      topo.rrCounter += 1;
      return {
        key: secondaries[idx].address.clone(),
        serverType: secondaries[idx].type.clone(),
      };
    }
    return null;
  }

  if (readPref === "secondaryPreferred") {
    if (secondaries.length > 0) {
      const idx = (topo.rrCounter % (secondaries.length as i64)) as usize;
      topo.rrCounter += 1;
      return {
        key: secondaries[idx].address.clone(),
        serverType: secondaries[idx].type.clone(),
      };
    }
    if (primaries.length > 0)
      return {
        key: primaries[0].address.clone(),
        serverType: primaries[0].type.clone(),
      };
    if (standalones.length > 0)
      return {
        key: standalones[0].address.clone(),
        serverType: standalones[0].type.clone(),
      };
    return null;
  }

  // "nearest": pick among all eligible primaries and secondaries within 15ms of lowest RTT.
  let eligible: ServerDescription[] = [];
  for (const p of primaries) eligible.push(p.clone());
  for (const s of secondaries) eligible.push(s.clone());
  if (eligible.length === 0) {
    if (standalones.length > 0)
      return {
        key: standalones[0].address.clone(),
        serverType: standalones[0].type.clone(),
      };
    return null;
  }
  let minRtt = eligible[0].roundTripTimeMS;
  for (const s of eligible) {
    if (s.roundTripTimeMS < minRtt) minRtt = s.roundTripTimeMS;
  }
  let near: ServerDescription[] = [];
  for (const s of eligible) {
    if (s.roundTripTimeMS <= minRtt + 15) near.push(s.clone());
  }
  const idx = (topo.rrCounter % (near.length as i64)) as usize;
  topo.rrCounter += 1;
  return { key: near[idx].address.clone(), serverType: near[idx].type.clone() };
}

// A client of a MongoDB deployment (standalone or replica set), as the Node driver's MongoClient:
// commands run on per-host pools of at most maxPoolSize connections, with SDAM topology discovery,
// read preferences, and single-retry failover for retryable reads and writes. Clones share state.
export class MongoClient {
  private config: Config;
  private state: shared<Shared>;

  private constructor(config: Config, state: shared<Shared>) {
    this.config = config;
    this.state = state;
  }

  // Connects to the standalone server or replica set named by url (mongodb:// or mongodb+srv://),
  // probing seeds to discover the topology before returning.
  static async connect(
    url: string,
    options: MongoClientOptions = {},
  ): Promise<MongoClient> throws
    MongoError | BsonError | IoError | AbortError | TypeError {
    const c = await resolveConfig(url, options);
    let servers = new Map<string, ServerDescription>();
    let pools = new Map<string, HostPool>();
    for (const seed of c.seeds) {
      const key = addrKey(seed.host, seed.port);
      if (!servers.has(key)) {
        servers.set(key, makeUnknownServer(seed.host.clone(), seed.port));
        const empty: Conn[] = [];
        pools.set(
          key,
          shared({
            host: seed.host.clone(),
            port: seed.port,
            gate: new Semaphore(c.max),
            idle: new Lock<Conn[]>(empty),
          }),
        );
      }
    }
    const init: TopologyState = {
      type: c.directConnection
        ? "single"
        : c.replicaSet.length > 0
          ? "replicaSetNoPrimary"
          : "unknown",
      setName: c.replicaSet.clone(),
      maxElectionId: "",
      maxSetVersion: -1,
      servers: servers,
      pools: pools,
      rrCounter: 0,
      implicitSessionId: newSessionUuid(),
      implicitTxnNumber: 0,
    };
    const client = new MongoClient(
      c,
      shared<Shared>({ lock: new Lock<TopologyState>(init) }),
    );
    await client.initialDiscover();
    return client;
  }

  // Returns a snapshot of the client's discovered topology.
  topologyDescription(this: Ref<this>): TopologyDescription {
    return this.state.lock.update((t): TopologyDescription => {
      let copy = new Map<string, ServerDescription>();
      for (const [k, v] of t.servers) copy.set(k, v.clone());
      return {
        type: t.type.clone(),
        setName: t.setName.clone(),
        servers: copy,
      };
    });
  }

  // Default read preference configured on this client.
  get readPreference(): ReadPreferenceMode {
    return this.config.readPreference.clone();
  }

  // Whether retryable reads are enabled on this client.
  get retryReads(): boolean {
    return this.config.retryReads;
  }

  // Whether retryable writes are enabled on this client.
  get retryWrites(): boolean {
    return this.config.retryWrites;
  }

  // Re-probes all known servers in the topology to discover elections or recovered nodes.
  async refreshTopology(this: Ref<this>): Promise<void> {
    let queue: SeedHost[] = this.state.lock.update((t): SeedHost[] => {
      let out: SeedHost[] = [];
      for (const [_k, sd] of t.servers) {
        out.push({ host: sd.host.clone(), port: sd.port });
      }
      return out;
    });
    let probed = new Set<string>();
    while (queue.length > 0) {
      const target = queue.shift()!;
      const key = addrKey(target.host, target.port);
      if (probed.has(key)) continue;
      probed.add(key);
      try {
        const opened = await Conn.openHost(
          this.config,
          target.host,
          target.port,
        );
        const conn = opened.conn;
        const hello = opened.hello;
        const rttMs = opened.rttMs;
        const more = this.state.lock.update((t): SeedHost[] => {
          const added = applyHello(
            t,
            this.config,
            target.host,
            target.port,
            hello,
            rttMs,
          );
          const pool = ensureHostPool(
            t,
            target.host,
            target.port,
            this.config.max,
          );
          pool.idle.update((cs) => cs.push(conn));
          return added;
        });
        for (const m of more) queue.push(m.clone());
      } catch (e) {
        this.state.lock.update((t) => {
          markServerUnknown(t, key, e.message, this.config.directConnection);
        });
      }
    }
  }

  // A database by name, the URL's when none is given, and "test" when it names none either.
  db(this: Ref<this>, name?: string): Db {
    return new Db(this.clone(), name ?? this.config.database.clone());
  }

  // Starts a client session with a fresh 16-byte UUID lsid for multi-document transactions.
  startSession(this: Ref<this>, options: SessionOptions = {}): ClientSession {
    return new ClientSession(
      this.clone(),
      options.defaultTransactionOptions !== undefined
        ? options.defaultTransactionOptions.clone()
        : null,
    );
  }

  // Runs fn inside a transaction on a fresh session, committing on success, retrying on
  // TransientTransactionError / UnknownTransactionCommitResult, aborting on throw, and ending
  // the session when done.
  async withTransaction<T, E>(
    this: Ref<this>,
    fn: (session: ClientSession) => Promise<T> throws E,
    options: TransactionOptions = {},
  ): Promise<T> throws E | MongoError | BsonError | IoError | AbortError {
    const session = this.startSession();
    try {
      const result = await session.withTransaction<T, E>(fn, options);
      await session.endSession();
      return result;
    } catch (e) {
      await session.endSession();
      throw e;
    }
  }

  // Closes idle connections across all discovered hosts; a command after this opens new ones.
  async close(this: Ref<this>): Promise<void> {
    this.state.lock.update((t) => {
      for (const [_k, pool] of t.pools) {
        pool.idle.update((cs) => {
          while (cs.length > 0) cs.pop();
        });
      }
    });
  }

  // Runs a command document on the primary, what names it shown in its trace span, and gives its reply's JSON.
  async run(
    this: Ref<this>,
    what: string,
    body: Ref<u8[]>,
    session: ClientSession | undefined = undefined,
  ): Promise<string> throws MongoError | BsonError | IoError | AbortError {
    const asked = new Atomic(false);
    return await this.asking(what, body, asked, session);
  }

  // Runs a command document on the primary, with asked set once the command may have reached the server.
  async asking(
    this: Ref<this>,
    what: string,
    body: Ref<u8[]>,
    asked: Ref<Atomic<boolean>>,
    session: ClientSession | undefined = undefined,
  ): Promise<string> throws MongoError | BsonError | IoError | AbortError {
    let traced = __traceQuery("mongodb", what);
    try {
      const picked = await this.selectPrimaryOrRefresh();
      const out = await this.exchangeOnHost(picked.key, body, asked);
      __traceDone(traced, null);
      return out;
    } catch (e) {
      if (
        session !== undefined &&
        e instanceof MongoError &&
        e.hasErrorLabel("TransientTransactionError")
      ) {
        session.__markTransientError();
      }
      __traceDone(traced, e.message);
      throw e;
    }
  }

  // Runs a read command according to readPreference (or primary inside a transaction),
  // retrying once after a failover when retryable and retryReads is enabled.
  async __runRead(
    this: Ref<this>,
    what: string,
    baseBody: Ref<u8[]>,
    readPref: ReadPreferenceMode | undefined,
    session: ClientSession | undefined,
    retryable: boolean,
    asked: Ref<Atomic<boolean>>,
  ): Promise<ReadCommandResult> throws
    MongoError | BsonError | IoError | AbortError {
    let traced = __traceQuery("mongodb", what);
    const inTxn = session !== undefined && session.inTransaction;
    let effectiveMode: ReadPreferenceMode = this.config.readPreference.clone();
    if (inTxn) {
      effectiveMode = "primary";
    } else if (readPref !== undefined) {
      try {
        effectiveMode = normalizeReadPreference(readPref);
      } catch (e) {
        __traceDone(traced, e.message);
        throw new MongoError(e.message, 0, "InvalidReadPreference");
      }
    }
    const canRetry = retryable && this.config.retryReads && !inTxn;
    let attempt: i64 = 0;

    while (true) {
      try {
        const picked = await this.selectForReadOrRefresh(effectiveMode, inTxn);
        const attachRp =
          !inTxn &&
          (picked.serverType === "rsSecondary" ||
            (effectiveMode !== "primary" && this.isReplicaSetOrMongos()));
        const wireBody = attachRp
          ? appendReadPreference(baseBody, effectiveMode)
          : baseBody.clone();
        const replyJson = await this.exchangeOnHost(
          picked.key,
          wireBody,
          asked,
        );
        __traceDone(traced, null);
        return { replyJson: replyJson, serverAddr: picked.key };
      } catch (e) {
        let retryableErr = false;
        if (e instanceof IoError) retryableErr = e.message !== PASSED;
        else if (e instanceof MongoError)
          retryableErr = isRetryableReadMongoError(e);
        if (canRetry && attempt === 0 && retryableErr) {
          attempt += 1;
          asked.store(false);
          await this.refreshTopology();
          continue;
        }
        if (
          session !== undefined &&
          e instanceof MongoError &&
          e.hasErrorLabel("TransientTransactionError")
        ) {
          session.__markTransientError();
        }
        __traceDone(traced, e.message);
        throw e;
      }
    }
  }

  // Runs a command pinned to a specific server (used for getMore and killCursors).
  async __runPinned(
    this: Ref<this>,
    what: string,
    body: Ref<u8[]>,
    serverAddr: string,
    session: ClientSession | undefined,
    asked: Ref<Atomic<boolean>>,
  ): Promise<string> throws MongoError | BsonError | IoError | AbortError {
    if (serverAddr.length === 0)
      return await this.asking(what, body, asked, session);
    let traced = __traceQuery("mongodb", what);
    try {
      const out = await this.exchangeOnHost(serverAddr, body, asked);
      __traceDone(traced, null);
      return out;
    } catch (e) {
      if (
        session !== undefined &&
        e instanceof MongoError &&
        e.hasErrorLabel("TransientTransactionError")
      ) {
        session.__markTransientError();
      }
      __traceDone(traced, e.message);
      throw e;
    }
  }

  // Runs a write command on the primary, attaching lsid + txnNumber and retrying once with
  // the same lsid + txnNumber after a failover when retryable and retryWrites is enabled.
  async __runWrite(
    this: Ref<this>,
    what: string,
    baseBody: Ref<u8[]>,
    session: ClientSession | undefined,
    retryable: boolean,
  ): Promise<string> throws MongoError | BsonError | IoError | AbortError {
    let traced = __traceQuery("mongodb", what);
    const inTxn = session !== undefined && session.inTransaction;
    const useRetryWrite =
      retryable &&
      this.config.retryWrites &&
      !inTxn &&
      this.isReplicaSetOrMongos();

    let wireBody = baseBody.clone();
    if (useRetryWrite) {
      if (session !== undefined) {
        const info = session.__nextTxnNumber();
        if (info.ended)
          throw new MongoError(
            "Cannot use a session that has ended",
            0,
            "SessionEnded",
          );
        wireBody = appendRetryWriteFields(
          baseBody,
          info.id,
          info.txnNumber,
          true,
        );
      } else {
        const implicit = this.state.lock.update(
          (t): { id: u8[]; txnNumber: i64 } => {
            t.implicitTxnNumber += 1;
            return {
              id: t.implicitSessionId.clone(),
              txnNumber: t.implicitTxnNumber,
            };
          },
        );
        wireBody = appendRetryWriteFields(
          baseBody,
          implicit.id,
          implicit.txnNumber,
          false,
        );
      }
    }

    let attempt: i64 = 0;
    while (true) {
      try {
        const picked = await this.selectPrimaryOrRefresh();
        const asked = new Atomic(false);
        const out = await this.exchangeOnHost(picked.key, wireBody, asked);
        __traceDone(traced, null);
        return out;
      } catch (e) {
        let retryableErr = false;
        if (e instanceof IoError) retryableErr = e.message !== PASSED;
        else if (e instanceof MongoError)
          retryableErr = isRetryableWriteMongoError(e);
        if (useRetryWrite && attempt === 0 && retryableErr) {
          attempt += 1;
          await this.refreshTopology();
          continue;
        }
        if (
          session !== undefined &&
          e instanceof MongoError &&
          e.hasErrorLabel("TransientTransactionError")
        ) {
          session.__markTransientError();
        }
        __traceDone(traced, e.message);
        throw e;
      }
    }
  }

  private isReplicaSetOrMongos(this: Ref<this>): boolean {
    return this.state.lock.update((t): boolean => {
      if (
        t.type === "replicaSetWithPrimary" ||
        t.type === "replicaSetNoPrimary"
      )
        return true;
      for (const [_k, sd] of t.servers) {
        if (
          sd.type === "rsPrimary" ||
          sd.type === "rsSecondary" ||
          sd.type === "mongos"
        )
          return true;
      }
      return false;
    });
  }

  private async initialDiscover(
    this: Ref<this>,
  ): Promise<void> throws MongoError | BsonError | IoError | AbortError {
    let queue: SeedHost[] = [];
    for (const s of this.config.seeds) queue.push(s.clone());
    let probed = new Set<string>();
    let anySucceeded = false;
    let anyAccepted = false;
    let lastMongoErr: MongoError | null = null;
    let lastIoErr: IoError | null = null;
    let lastBsonErr: BsonError | null = null;

    while (queue.length > 0) {
      const target = queue.shift()!;
      const key = addrKey(target.host, target.port);
      if (probed.has(key)) continue;
      probed.add(key);
      try {
        const opened = await Conn.openHost(
          this.config,
          target.host,
          target.port,
        );
        anySucceeded = true;
        const conn = opened.conn;
        const hello = opened.hello;
        const rttMs = opened.rttMs;
        const res = this.state.lock.update(
          (t): { added: SeedHost[]; accepted: boolean } => {
            const added = applyHello(
              t,
              this.config,
              target.host,
              target.port,
              hello,
              rttMs,
            );
            const sd = t.servers.get(key);
            const okServer = sd !== null && sd.type !== "unknown";
            if (okServer) {
              const pool = ensureHostPool(
                t,
                target.host,
                target.port,
                this.config.max,
              );
              pool.idle.update((cs) => cs.push(conn));
            }
            return { added: added, accepted: okServer };
          },
        );
        if (res.accepted) anyAccepted = true;
        for (const m of res.added) queue.push(m.clone());
      } catch (e) {
        const errMsg = e.message;
        if (e instanceof MongoError) lastMongoErr = e;
        else if (e instanceof BsonError) lastBsonErr = e;
        else if (e instanceof IoError) lastIoErr = e;
        else throw e;
        this.state.lock.update((t) => {
          markServerUnknown(t, key, errMsg, this.config.directConnection);
        });
      }
    }

    if (!anySucceeded) {
      if (lastMongoErr !== null) throw lastMongoErr;
      if (lastBsonErr !== null) throw lastBsonErr;
      if (lastIoErr !== null) throw lastIoErr;
      throw new IoError("could not connect to any MongoDB server in seed list");
    }
    if (this.config.replicaSet.length > 0 && !anyAccepted) {
      throw new MongoError(
        "no server matched replicaSet '" + this.config.replicaSet + "'",
        0,
        "ReplicaSetMismatch",
      );
    }
  }

  private async selectPrimaryOrRefresh(
    this: Ref<this>,
  ): Promise<{ key: string; serverType: string }> throws MongoError {
    const first = this.state.lock.update((t) =>
      selectServer(t, "primary", true, false),
    );
    if (first !== null) return first;
    await this.refreshTopology();
    const second = this.state.lock.update((t) =>
      selectServer(t, "primary", true, false),
    );
    if (second !== null) return second;
    throw new MongoError(
      "no primary server available",
      10107,
      "NotWritablePrimary",
    );
  }

  private async selectForReadOrRefresh(
    this: Ref<this>,
    readPref: ReadPreferenceMode,
    inTxn: boolean,
  ): Promise<{ key: string; serverType: string }> throws MongoError {
    const first = this.state.lock.update((t) =>
      selectServer(t, readPref, false, inTxn),
    );
    if (first !== null) return first;
    await this.refreshTopology();
    const second = this.state.lock.update((t) =>
      selectServer(t, readPref, false, inTxn),
    );
    if (second !== null) return second;
    throw new MongoError(
      "no suitable server available for readPreference '" + readPref + "'",
      133,
      "FailedToSatisfyReadPreference",
    );
  }

  private async exchangeOnHost(
    this: Ref<this>,
    key: string,
    body: Ref<u8[]>,
    asked: Ref<Atomic<boolean>>,
  ): Promise<string> throws MongoError | BsonError | IoError | AbortError {
    const pool = this.state.lock.update((t): HostPool | null => {
      const p = t.pools.get(key);
      return p !== null ? p.clone() : null;
    });
    if (pool === null)
      throw new IoError("unknown MongoDB server '" + key + "'");
    const _permit = await pool.gate.acquire();
    const idle = pool.idle.update((cs) => cs.pop());
    let conn: Conn;
    if (idle === null) {
      try {
        const opened = await Conn.openHost(this.config, pool.host, pool.port);
        conn = opened.conn;
      } catch (e) {
        const topoErr =
          (e instanceof IoError && e.message !== PASSED) ||
          (e instanceof MongoError && isTopologyChangeMongoError(e));
        if (topoErr) {
          this.state.lock.update((t) => {
            markServerUnknown(t, key, e.message, this.config.directConnection);
          });
        }
        throw e;
      }
    } else {
      conn = idle;
    }
    if (asked.exchange(true)) throw new IoError(PASSED);
    let reply = "";
    try {
      reply = await conn.exchange(body);
    } catch (e) {
      if (e instanceof IoError && e.message !== PASSED) {
        this.state.lock.update((t) => {
          markServerUnknown(t, key, e.message, this.config.directConnection);
        });
      }
      throw e;
    }
    // The server answered, so the connection is whole and goes back to the pool.
    pool.idle.update((cs) => cs.push(conn));
    try {
      return checked(reply);
    } catch (e) {
      // A command the server refused did nothing, so it may be asked again.
      if (e instanceof MongoError) {
        asked.store(false);
        if (isTopologyChangeMongoError(e)) {
          this.state.lock.update((t) => {
            markServerUnknown(t, key, e.message, this.config.directConnection);
          });
        }
      }
      throw e;
    }
  }
}

// Generates a 16-byte RFC 4122 version-4 UUID for a ClientSession lsid.
function newSessionUuid(): u8[] {
  let bytes: u8[] = new Array(16).fill(0 as u8);
  unsafe {
    fsh_rt_random_fill(mutPtrOf(bytes[0]), 16);
  }
  bytes[6] = ((bytes[6] & 15) | 64) as u8;
  bytes[8] = ((bytes[8] & 63) | 128) as u8;
  return bytes;
}

// Writes lsid: { id: Binary(subtype 4, uuid) } onto d.
function writeLsid(d: Mut<Doc>, uuidBytes: Ref<u8[]>): void throws BsonError {
  let lsid = new Doc();
  lsid.binaryWithSubtype("id", 4, uuidBytes);
  d.nested(3, "lsid", lsid.done());
}

// Writes writeConcern onto d when present.
function writeWriteConcern(
  d: Mut<Doc>,
  wc: Ref<WriteConcern>,
): void throws BsonError {
  let out = new Doc();
  const w = wc.w.clone();
  if (w !== undefined) {
    if (typeof w === "string") out.string("w", w);
    else if (typeof w === "number") out.int32("w", w as i64);
    else out.nested(3, "w", serialize(w));
  }
  if (wc.j !== undefined) out.bool("j", wc.j);
  if (wc.wtimeout !== undefined) out.int64("wtimeout", wc.wtimeout);
  d.nested(3, "writeConcern", out.done());
}

type SessionState = {
  id: u8[];
  txnNumber: i64;
  // "none" | "starting" | "inProgress" | "committed" | "aborted"
  txnState: string;
  ended: boolean;
  txnOptions: TransactionOptions | null;
  transientErrorTxn: i64;
};

type SessionAttachInfo = {
  ended: boolean;
  id: u8[];
  inTxn: boolean;
  txnNumber: i64;
  startTxn: boolean;
  readConcernLevel: string;
};

const DEFAULT_TXN_MAX_RETRIES: i64 = 10;
const DEFAULT_TXN_RETRY_TIMEOUT_MS: i64 = 120000;

// A MongoDB client session carrying a 16-byte UUID lsid and multi-document transaction state.
// Clones share the same underlying session state so passing { session } to commands updates
// transaction progress across the session handle.
export class ClientSession {
  readonly id: u8[];
  private client: MongoClient;
  private state: shared<{ lock: Lock<SessionState> }>;
  private defaultTransactionOptions: TransactionOptions | null;

  constructor(
    client: MongoClient,
    defaultTransactionOptions: TransactionOptions | null = null,
  ) {
    const id = newSessionUuid();
    this.id = id.clone();
    this.client = client;
    this.defaultTransactionOptions = defaultTransactionOptions;
    const init: SessionState = {
      id: id,
      txnNumber: 0,
      txnState: "none",
      ended: false,
      txnOptions: null,
      transientErrorTxn: 0,
    };
    this.state = shared<{ lock: Lock<SessionState> }>({
      lock: new Lock<SessionState>(init),
    });
  }

  // The current monotonic transaction number (0 before any transaction has started).
  get txnNumber(): i64 {
    return this.state.lock.update((s) => s.txnNumber);
  }

  // Current transaction state: "none", "starting", "inProgress", "committed", or "aborted".
  get transactionState(): string {
    return this.state.lock.update((s) => s.txnState.clone());
  }

  // Whether a transaction is currently active ("starting" or "inProgress").
  get inTransaction(): boolean {
    return this.state.lock.update(
      (s) => s.txnState === "starting" || s.txnState === "inProgress",
    );
  }

  // Whether endSession() has been called.
  get hasEnded(): boolean {
    return this.state.lock.update((s) => s.ended);
  }

  // Begins a new multi-document transaction on this session, incrementing txnNumber.
  startTransaction(
    this: Ref<this>,
    options?: TransactionOptions,
  ): void throws MongoError {
    const merged: TransactionOptions | null =
      options !== undefined
        ? options.clone()
        : this.defaultTransactionOptions !== null
          ? this.defaultTransactionOptions.clone()
          : null;
    const err = this.state.lock.update((s): string => {
      if (s.ended) return "ended";
      if (s.txnState === "starting" || s.txnState === "inProgress")
        return "active";
      s.txnNumber += 1;
      s.txnState = "starting";
      s.txnOptions = merged;
      s.transientErrorTxn = 0;
      return "";
    });
    if (err === "ended")
      throw new MongoError(
        "Cannot use a session that has ended",
        0,
        "SessionEnded",
      );
    if (err === "active")
      throw new MongoError(
        "Transaction already in progress",
        0,
        "TransactionAlreadyInProgress",
      );
  }

  // Commits the active transaction on admin. If no operation ran in the transaction yet,
  // transitions locally to committed without a server round trip.
  async commitTransaction(
    this: Ref<this>,
  ): Promise<void> throws MongoError | BsonError | IoError | AbortError {
    const snap = this.state.lock.update(
      (
        s,
      ): {
        err: string;
        noop: boolean;
        id: u8[];
        txnNumber: i64;
        opts: TransactionOptions | null;
      } => {
        if (s.ended)
          return {
            err: "ended",
            noop: false,
            id: [],
            txnNumber: 0,
            opts: null,
          };
        if (s.txnState === "none")
          return {
            err: "none",
            noop: false,
            id: [],
            txnNumber: 0,
            opts: null,
          };
        if (s.txnState === "aborted")
          return {
            err: "aborted",
            noop: false,
            id: [],
            txnNumber: 0,
            opts: null,
          };
        if (s.txnState === "starting") {
          s.txnState = "committed";
          return {
            err: "",
            noop: true,
            id: [],
            txnNumber: s.txnNumber,
            opts: null,
          };
        }
        // "inProgress" or "committed" (commit retry on UnknownTransactionCommitResult).
        s.txnState = "committed";
        return {
          err: "",
          noop: false,
          id: s.id.clone(),
          txnNumber: s.txnNumber,
          opts: s.txnOptions !== null ? s.txnOptions.clone() : null,
        };
      },
    );
    if (snap.err === "ended")
      throw new MongoError(
        "Cannot use a session that has ended",
        0,
        "SessionEnded",
      );
    if (snap.err === "none")
      throw new MongoError("No transaction started", 0, "NoSuchTransaction");
    if (snap.err === "aborted")
      throw new MongoError(
        "Cannot call commitTransaction after calling abortTransaction",
        0,
        "TransactionAborted",
      );
    if (snap.noop) return;

    let d = new Doc();
    d.int32("commitTransaction", 1);
    writeLsid(d, snap.id);
    d.int64("txnNumber", snap.txnNumber);
    d.bool("autocommit", false);
    if (snap.opts !== null) {
      if (snap.opts.writeConcern !== undefined)
        writeWriteConcern(d, snap.opts.writeConcern);
      if (snap.opts.maxCommitTimeMS !== undefined)
        d.int64("maxTimeMS", snap.opts.maxCommitTimeMS);
    }
    d.string("$db", "admin");
    const dBytes = d.done();
    await this.client.run("commitTransaction", dBytes);
  }

  // Aborts the active transaction on admin. If no operation ran in the transaction yet,
  // transitions locally to aborted without a server round trip.
  async abortTransaction(
    this: Ref<this>,
  ): Promise<void> throws MongoError | BsonError | IoError | AbortError {
    const snap = this.state.lock.update(
      (
        s,
      ): {
        err: string;
        noop: boolean;
        id: u8[];
        txnNumber: i64;
        opts: TransactionOptions | null;
      } => {
        if (s.ended)
          return {
            err: "ended",
            noop: false,
            id: [],
            txnNumber: 0,
            opts: null,
          };
        if (s.txnState === "none")
          return {
            err: "none",
            noop: false,
            id: [],
            txnNumber: 0,
            opts: null,
          };
        if (s.txnState === "committed")
          return {
            err: "committed",
            noop: false,
            id: [],
            txnNumber: 0,
            opts: null,
          };
        if (s.txnState === "aborted")
          return {
            err: "aborted",
            noop: false,
            id: [],
            txnNumber: 0,
            opts: null,
          };
        if (s.txnState === "starting") {
          s.txnState = "aborted";
          return {
            err: "",
            noop: true,
            id: [],
            txnNumber: s.txnNumber,
            opts: null,
          };
        }
        s.txnState = "aborted";
        return {
          err: "",
          noop: false,
          id: s.id.clone(),
          txnNumber: s.txnNumber,
          opts: s.txnOptions !== null ? s.txnOptions.clone() : null,
        };
      },
    );
    if (snap.err === "ended")
      throw new MongoError(
        "Cannot use a session that has ended",
        0,
        "SessionEnded",
      );
    if (snap.err === "none")
      throw new MongoError("No transaction started", 0, "NoSuchTransaction");
    if (snap.err === "committed")
      throw new MongoError(
        "Cannot call abortTransaction after calling commitTransaction",
        0,
        "TransactionCommitted",
      );
    if (snap.err === "aborted")
      throw new MongoError(
        "Cannot call abortTransaction twice",
        0,
        "TransactionAborted",
      );
    if (snap.noop) return;

    let d = new Doc();
    d.int32("abortTransaction", 1);
    writeLsid(d, snap.id);
    d.int64("txnNumber", snap.txnNumber);
    d.bool("autocommit", false);
    if (snap.opts !== null && snap.opts.writeConcern !== undefined)
      writeWriteConcern(d, snap.opts.writeConcern);
    d.string("$db", "admin");
    const dBytes = d.done();
    await this.client.run("abortTransaction", dBytes);
  }

  // Runs fn inside a transaction, committing on success and aborting on throw.
  // Retries the whole transaction on TransientTransactionError and retries commitTransaction
  // on UnknownTransactionCommitResult (or transient IoError during commit), within bounds.
  async withTransaction<T, E>(
    this: Ref<this>,
    fn: (session: ClientSession) => Promise<T> throws E,
    options: TransactionOptions = {},
  ): Promise<T> throws E | MongoError | BsonError | IoError | AbortError {
    const startMs = Date.now();
    const maxRetries = options.maxRetries ?? DEFAULT_TXN_MAX_RETRIES;
    const retryTimeoutMS =
      options.retryTimeoutMS ?? DEFAULT_TXN_RETRY_TIMEOUT_MS;
    let txnAttempts: i64 = 0;

    while (true) {
      this.startTransaction(options.clone());
      let hasResult = false;
      let resultSlot: T[] = [];
      let retryTxn = false;

      try {
        const value = await fn(this.clone());
        resultSlot.push(value);
        hasResult = true;
      } catch (err) {
        if (this.inTransaction) {
          try {
            await this.abortTransaction();
          } catch (_abortErr) {
            // Preserve the original callback error.
          }
        }
        const isTransient =
          err instanceof MongoError && this.__consumeTransientError();
        const canRetry =
          isTransient &&
          txnAttempts < maxRetries &&
          Date.now() - startMs < retryTimeoutMS;
        if (canRetry) {
          txnAttempts += 1;
          retryTxn = true;
        } else {
          throw err;
        }
      }

      if (retryTxn) continue;

      if (!this.inTransaction) {
        if (hasResult) return resultSlot.pop()!;
      }

      let commitAttempts: i64 = 0;
      while (true) {
        try {
          await this.commitTransaction();
          return resultSlot.pop()!;
        } catch (commitErr) {
          const isUnknownCommit =
            ((commitErr instanceof MongoError &&
              commitErr.hasErrorLabel("UnknownTransactionCommitResult") &&
              commitErr.code !== 50) ||
              commitErr instanceof IoError) &&
            commitAttempts < maxRetries &&
            Date.now() - startMs < retryTimeoutMS;
          if (isUnknownCommit) {
            commitAttempts += 1;
            continue;
          }
          const isTransient =
            commitErr instanceof MongoError &&
            commitErr.hasErrorLabel("TransientTransactionError") &&
            txnAttempts < maxRetries &&
            Date.now() - startMs < retryTimeoutMS;
          if (isTransient) {
            txnAttempts += 1;
            retryTxn = true;
            break;
          }
          throw commitErr;
        }
      }

      if (retryTxn) continue;
    }
  }

  // Ends the session, aborting any active transaction best-effort.
  async endSession(this: Ref<this>): Promise<void> {
    if (this.inTransaction) {
      try {
        await this.abortTransaction();
      } catch (_e) {
        // Best-effort abort during session cleanup.
      }
    }
    this.state.lock.update((s) => {
      s.ended = true;
    });
  }

  // Internal: records that a server command in the current transaction returned TransientTransactionError.
  __markTransientError(this: Ref<this>): void {
    this.state.lock.update((s) => {
      s.transientErrorTxn = s.txnNumber;
    });
  }

  // Internal: returns true once if the current transaction saw a server TransientTransactionError.
  __consumeTransientError(this: Ref<this>): boolean {
    return this.state.lock.update((s): boolean => {
      if (s.transientErrorTxn !== 0 && s.transientErrorTxn === s.txnNumber) {
        s.transientErrorTxn = 0;
        return true;
      }
      return false;
    });
  }

  // Internal: allocates the next monotonic txnNumber for a retryable write outside a transaction.
  __nextTxnNumber(this: Ref<this>): {
    ended: boolean;
    id: u8[];
    txnNumber: i64;
  } {
    return this.state.lock.update(
      (s): { ended: boolean; id: u8[]; txnNumber: i64 } => {
        if (s.ended) return { ended: true, id: [], txnNumber: 0 };
        s.txnNumber += 1;
        return { ended: false, id: s.id.clone(), txnNumber: s.txnNumber };
      },
    );
  }

  // Internal: reads and transitions session/transaction wire state for one outgoing command.
  __prepareCommand(this: Ref<this>): SessionAttachInfo {
    return this.state.lock.update((s): SessionAttachInfo => {
      if (s.ended)
        return {
          ended: true,
          id: [],
          inTxn: false,
          txnNumber: 0,
          startTxn: false,
          readConcernLevel: "",
        };
      if (s.txnState === "starting") {
        s.txnState = "inProgress";
        let rc = "";
        if (s.txnOptions !== null && s.txnOptions.readConcern !== undefined)
          rc = s.txnOptions.readConcern.level.clone();
        return {
          ended: false,
          id: s.id.clone(),
          inTxn: true,
          txnNumber: s.txnNumber,
          startTxn: true,
          readConcernLevel: rc,
        };
      }
      if (s.txnState === "inProgress") {
        return {
          ended: false,
          id: s.id.clone(),
          inTxn: true,
          txnNumber: s.txnNumber,
          startTxn: false,
          readConcernLevel: "",
        };
      }
      return {
        ended: false,
        id: s.id.clone(),
        inTxn: false,
        txnNumber: 0,
        startTxn: false,
        readConcernLevel: "",
      };
    });
  }
}

// Attaches lsid and active transaction fields to an outgoing command document.
function attachSession(
  d: Mut<Doc>,
  session: ClientSession | undefined,
): void throws MongoError | BsonError {
  if (session === undefined) return;
  const info = session.__prepareCommand();
  if (info.ended)
    throw new MongoError(
      "Cannot use a session that has ended",
      0,
      "SessionEnded",
    );
  writeLsid(d, info.id);
  if (info.inTxn) {
    d.int64("txnNumber", info.txnNumber);
    d.bool("autocommit", false);
    if (info.startTxn) {
      d.bool("startTransaction", true);
      if (info.readConcernLevel.length > 0) {
        let rc = new Doc();
        rc.string("level", info.readConcernLevel);
        d.nested(3, "readConcern", rc.done());
      }
    }
  }
}

// One database of a client's server.
export class Db {
  readonly databaseName: string;
  private client: MongoClient;

  constructor(client: MongoClient, name: string) {
    this.client = client;
    this.databaseName = name;
  }

  // A collection whose documents read and write as T.
  collection<T>(
    this: Ref<this>,
    name: string,
    options: CollectionOptions = {},
  ): Collection<T> {
    return new Collection<T>(
      this.client.clone(),
      this.databaseName.clone(),
      name,
      options.readPreference.clone(),
    );
  }
}

type Inserted = { n: i64 };
type UpsertedEntry = { index: i64; _id?: BsonValue };
type Updated = { n: i64; nModified: i64; upserted?: UpsertedEntry[] };
type Cursor<T> = { cursor: { id: i64; firstBatch?: T[]; nextBatch?: T[] } };
type FindAndModifyReply<T> = { value?: T | null };
type DistinctReply = { values: BsonValue[] };

// Parses a Mongoose-style sort string ("-age name") into a BSON sort document.
function sortDoc(sort: string): u8[] throws BsonError {
  let s = new Doc();
  for (const field of sort.split(" ")) {
    if (field.length === 0) continue;
    if (field.startsWith("-")) s.int32(field.slice(1), -1);
    else s.int32(field, 1);
  }
  return s.done();
}

// Writes a sort option (string or BSON document) to d under "sort".
function writeSort(d: Mut<Doc>, sort: Ref<BsonValue>): void throws BsonError {
  if (typeof sort === "string") d.nested(3, "sort", sortDoc(sort));
  else d.nested(3, "sort", serialize(sort));
}

// Writes a hint option (index name string or key document) to d under "hint".
function writeHint(d: Mut<Doc>, hint: Ref<BsonValue>): void throws BsonError {
  if (typeof hint === "string") d.string("hint", hint);
  else d.nested(3, "hint", serialize(hint));
}

// Writes an arrayFilters option to d under "arrayFilters".
function writeArrayFilters(
  d: Mut<Doc>,
  filters: Ref<BsonValue[]>,
): void throws BsonError {
  let docs: u8[][] = [];
  for (const f of filters) docs.push(serialize(f));
  d.array("arrayFilters", docs);
}

// Generates the standard MongoDB index name ("k1_1_k2_-1") from a serialized key specification.
function indexNameFromKeys(doc: Ref<u8[]>): string throws BsonError {
  if ((doc.length as i64) < 5)
    throw new BsonError("the index key document is malformed");
  const end = (doc.length as i64) - 1;
  let p: i64 = 4;
  let parts: string[] = [];
  while (p < end) {
    const kind = doc[p as usize];
    let nameEnd = p + 1;
    while (nameEnd < end && doc[nameEnd as usize] !== 0) nameEnd++;
    if (nameEnd >= end)
      throw new BsonError(
        "the index key document has an unterminated field name",
      );
    const field = new TextDecoder().decode(doc.slice(p + 1, nameEnd));
    const [text, next] = valueJson(doc, kind, nameEnd + 1, end, 0);
    let suffix = text;
    if (kind === 2) suffix = readAs<string>(text);
    parts.push(field + "_" + suffix);
    p = next;
  }
  return parts.join("_");
}

// A document's elements but a null _id, which is how JSON.stringify writes an optional one left out,
// and whether it has an _id of its own.
function ownId(doc: Ref<u8[]>): [u8[], boolean] throws BsonError {
  const end = (doc.length as i64) - 1;
  let p: i64 = 4;
  let elements: u8[] = [];
  let has = false;
  while (p < end) {
    const kind = doc[p as usize];
    let nameEnd = p + 1;
    while (nameEnd < end && doc[nameEnd as usize] !== 0) nameEnd++;
    const [_text, next] = valueJson(doc, kind, nameEnd + 1, end, 0);
    const isId =
      nameEnd - p === 4 &&
      doc[(p + 1) as usize] === 95 &&
      doc[(p + 2) as usize] === 105 &&
      doc[(p + 3) as usize] === 100;
    if (isId && kind !== 10) has = true;
    if (!isId || kind !== 10)
      for (let i = p; i < next; i++) elements.push(doc[i as usize]);
    p = next;
  }
  return [elements, has];
}

// A document with an _id: its own, or a new ObjectId put in front, given back too.
function withId(doc: Ref<u8[]>): [u8[], ObjectId | null] throws BsonError {
  const [elements, has] = ownId(doc);
  let d = new Doc();
  if (has) {
    d.body = elements;
    return [d.done(), null];
  }
  let raw: u8[] = new Array(12).fill(0 as u8);
  const id = objectIdInto(raw);
  d.head(7, "_id");
  for (const b of raw) d.body.push(b);
  for (const b of elements) d.body.push(b);
  return [d.done(), id];
}

// A replacement document, which keeps the _id it replaces unless it has its own.
function replacement(doc: Ref<u8[]>): u8[] throws BsonError {
  const [elements, _has] = ownId(doc);
  let d = new Doc();
  d.body = elements;
  return d.done();
}

// A collection of documents read and written as T, the way the Node driver's Collection works.
export class Collection<T> {
  readonly collectionName: string;
  private client: MongoClient;
  private database: string;
  private defaultReadPreference: ReadPreferenceMode | undefined;

  constructor(
    client: MongoClient,
    database: string,
    name: string,
    defaultReadPreference: ReadPreferenceMode | undefined = undefined,
  ) {
    this.client = client;
    this.database = database;
    this.collectionName = name;
    this.defaultReadPreference = defaultReadPreference;
  }

  private effectiveReadPref(
    this: Ref<this>,
    opPref: ReadPreferenceMode | undefined,
  ): ReadPreferenceMode | undefined {
    if (opPref !== undefined) return opPref.clone();
    return this.defaultReadPreference.clone();
  }

  // Writes a document, given an ObjectId _id when it has none.
  async insertOne(
    this: Ref<this>,
    doc: T,
    options: CommandSessionOptions = {},
  ): Promise<InsertOneResult> throws
    MongoError | BsonError | IoError | AbortError {
    const [written, id] = withId(serialize(doc));
    const docs: u8[][] = [written];
    await this.write(
      "insert",
      "documents",
      docs,
      true,
      options.session.clone(),
      true,
    );
    return { insertedId: id };
  }

  async insertMany(
    this: Ref<this>,
    docs: T[],
    options: CommandSessionOptions = {},
  ): Promise<InsertManyResult> throws
    MongoError | BsonError | IoError | AbortError {
    let written: u8[][] = [];
    let ids: (ObjectId | null)[] = [];
    for (const doc of docs) {
      const [w, id] = withId(serialize(doc));
      written.push(w);
      ids.push(id);
    }
    const replyJson = await this.write(
      "insert",
      "documents",
      written,
      true,
      options.session.clone(),
      true,
    );
    const reply = readAs<Inserted>(replyJson);
    return { insertedCount: reply.n, insertedIds: ids };
  }

  // The documents matching filter, fetched batch by batch as the cursor is read.
  find<F>(
    this: Ref<this>,
    filter: F,
    options: FindOptions = {},
  ): FindCursor<T> throws BsonError {
    const rp = this.effectiveReadPref(options.readPreference.clone());
    return new FindCursor<T>(
      this.client.clone(),
      this.database.clone(),
      this.collectionName.clone(),
      serialize(filter),
      options,
      rp,
    );
  }

  // The first document matching filter, or null when none does.
  async findOne<F>(
    this: Ref<this>,
    filter: F,
    options: FindOptions = {},
  ): Promise<T | null> throws MongoError | BsonError | IoError | AbortError {
    let one = options.clone();
    one.limit = 1;
    let cursor = this.find(filter, one);
    return await cursor.next();
  }

  // Applies update operators, as { $set: { ... } }, to the first document matching filter.
  async updateOne<F, U>(
    this: Ref<this>,
    filter: F,
    update: U,
    options: UpdateOptions = {},
  ): Promise<UpdateResult> throws
    MongoError | BsonError | IoError | AbortError {
    return await this.update(
      serialize(filter),
      serialize(update),
      false,
      options,
    );
  }

  async updateMany<F, U>(
    this: Ref<this>,
    filter: F,
    update: U,
    options: UpdateOptions = {},
  ): Promise<UpdateResult> throws
    MongoError | BsonError | IoError | AbortError {
    return await this.update(
      serialize(filter),
      serialize(update),
      true,
      options,
    );
  }

  // Puts doc in place of the first document matching filter, keeping its _id.
  async replaceOne<F>(
    this: Ref<this>,
    filter: F,
    doc: T,
    options: UpdateOptions = {},
  ): Promise<UpdateResult> throws
    MongoError | BsonError | IoError | AbortError {
    const written = serialize(doc);
    return await this.update(
      serialize(filter),
      replacement(written),
      false,
      options,
    );
  }

  async deleteOne<F>(
    this: Ref<this>,
    filter: F,
    options: CommandSessionOptions = {},
  ): Promise<DeleteResult> throws
    MongoError | BsonError | IoError | AbortError {
    return await this.delete(serialize(filter), 1, options.session.clone());
  }

  async deleteMany<F>(
    this: Ref<this>,
    filter: F,
    options: CommandSessionOptions = {},
  ): Promise<DeleteResult> throws
    MongoError | BsonError | IoError | AbortError {
    return await this.delete(serialize(filter), 0, options.session.clone());
  }

  // How many documents match filter.
  async countDocuments<F>(
    this: Ref<this>,
    filter: F,
    options: CommandSessionOptions = {},
  ): Promise<i64> throws MongoError | BsonError | IoError | AbortError {
    let d = new Doc();
    d.string("count", this.collectionName);
    d.nested(3, "query", serialize(filter));
    const session = options.session.clone();
    attachSession(d, session.clone());
    d.string("$db", this.database);
    const dBytes = d.done();

    const asked = new Atomic(false);
    const res = await this.client.__runRead(
      "count " + this.collectionName,
      dBytes,
      this.effectiveReadPref(options.readPreference.clone()),
      session,
      true,
      asked,
    );
    const reply = readAs<Inserted>(res.replyJson);
    return reply.n;
  }

  // Runs an aggregation pipeline and drains all cursor batches into R[].
  async aggregate<R = BsonDoc, P = BsonValue>(
    this: Ref<this>,
    pipeline: P[],
    options: AggregateOptions = {},
  ): Promise<R[]> throws MongoError | BsonError | IoError | AbortError {
    let stages: u8[][] = [];
    let isWriteStage = false;
    for (const stage of pipeline) {
      const stageJson = JSON.stringify(stage);
      if (stageJson.includes('"$out"') || stageJson.includes('"$merge"'))
        isWriteStage = true;
      stages.push(bsonOf(stageJson));
    }
    let d = new Doc();
    d.string("aggregate", this.collectionName);
    d.array("pipeline", stages);
    let cursor = new Doc();
    const batchSize = options.batchSize;
    if (batchSize !== undefined) cursor.int64("batchSize", batchSize);
    d.nested(3, "cursor", cursor.done());
    if (options.allowDiskUse !== undefined)
      d.bool("allowDiskUse", options.allowDiskUse);
    if (options.maxTimeMS !== undefined)
      d.int64("maxTimeMS", options.maxTimeMS);
    if (options.comment !== undefined) d.string("comment", options.comment);
    const hint = options.hint.clone();
    if (hint !== undefined) writeHint(d, hint);
    const session = options.session.clone();
    attachSession(d, session.clone());
    d.string("$db", this.database);
    const dBytes = d.done();

    let replyJson = "";
    let serverAddr = "";
    if (isWriteStage) {
      replyJson = await this.client.run(
        "aggregate " + this.collectionName,
        dBytes,
        session.clone(),
      );
    } else {
      const asked = new Atomic(false);
      const res = await this.client.__runRead(
        "aggregate " + this.collectionName,
        dBytes,
        this.effectiveReadPref(options.readPreference.clone()),
        session.clone(),
        true,
        asked,
      );
      replyJson = res.replyJson;
      serverAddr = res.serverAddr;
    }
    return await this.drainCursor<R>(
      replyJson,
      this.collectionName,
      batchSize,
      session,
      serverAddr,
    );
  }

  // Opens a change stream on this collection, yielding typed ChangeStreamEvent<T> items
  // and transparently resuming after dropped connections or resumable server errors.
  watch<P = BsonValue>(
    this: Ref<this>,
    pipeline: P[] = [],
    options: ChangeStreamOptions = {},
  ): ChangeStream<T> throws BsonError {
    let stages: u8[][] = [];
    for (const stage of pipeline) stages.push(serialize(stage));
    let merged = options.clone();
    if (
      merged.readPreference === undefined &&
      this.defaultReadPreference !== undefined
    ) {
      merged.readPreference = this.defaultReadPreference.clone();
    }
    return new ChangeStream<T>(
      this.client.clone(),
      this.database.clone(),
      this.collectionName.clone(),
      stages,
      merged,
    );
  }

  // Creates an index on the collection and returns its name.
  async createIndex<K>(
    this: Ref<this>,
    keys: K,
    options: CreateIndexOptions = {},
  ): Promise<string> throws MongoError | BsonError | IoError | AbortError {
    const keyBytes = serialize(keys);
    const name =
      options.name !== undefined
        ? options.name.clone()
        : indexNameFromKeys(keyBytes);
    let spec = new Doc();
    spec.nested(3, "key", keyBytes);
    spec.string("name", name);
    if (options.unique !== undefined) spec.bool("unique", options.unique);
    if (options.sparse !== undefined) spec.bool("sparse", options.sparse);
    if (options.expireAfterSeconds !== undefined)
      spec.int64("expireAfterSeconds", options.expireAfterSeconds);
    if (options.partialFilterExpression !== undefined)
      spec.nested(
        3,
        "partialFilterExpression",
        serialize(options.partialFilterExpression),
      );
    if (options.background !== undefined)
      spec.bool("background", options.background);
    const indexes: u8[][] = [spec.done()];
    let d = new Doc();
    d.string("createIndexes", this.collectionName);
    d.array("indexes", indexes);
    const session = options.session.clone();
    attachSession(d, session.clone());
    d.string("$db", this.database);
    const dBytes = d.done();

    await this.client.run(
      "createIndexes " + this.collectionName,
      dBytes,
      session,
    );
    return name;
  }

  // Drops a named index from the collection.
  async dropIndex(
    this: Ref<this>,
    indexName: string,
    options: CommandSessionOptions = {},
  ): Promise<void> throws MongoError | BsonError | IoError | AbortError {
    let d = new Doc();
    d.string("dropIndexes", this.collectionName);
    d.string("index", indexName);
    const session = options.session.clone();
    attachSession(d, session.clone());
    d.string("$db", this.database);
    const dBytes = d.done();

    await this.client.run(
      "dropIndexes " + this.collectionName,
      dBytes,
      session,
    );
  }

  // Lists all indexes on the collection, draining getMore batches if present.
  async listIndexes(
    this: Ref<this>,
    options: ListIndexesOptions = {},
  ): Promise<IndexInfo[]> throws MongoError | BsonError | IoError | AbortError {
    let d = new Doc();
    d.string("listIndexes", this.collectionName);
    let cursor = new Doc();
    const batchSize = options.batchSize;
    if (batchSize !== undefined) cursor.int64("batchSize", batchSize);
    d.nested(3, "cursor", cursor.done());
    if (options.maxTimeMS !== undefined)
      d.int64("maxTimeMS", options.maxTimeMS);
    const session = options.session.clone();
    attachSession(d, session.clone());
    d.string("$db", this.database);
    const dBytes = d.done();

    const asked = new Atomic(false);
    const res = await this.client.__runRead(
      "listIndexes " + this.collectionName,
      dBytes,
      this.effectiveReadPref(options.readPreference.clone()),
      session.clone(),
      true,
      asked,
    );
    return await this.drainCursor<IndexInfo>(
      res.replyJson,
      this.collectionName,
      batchSize,
      session,
      res.serverAddr,
    );
  }

  // Atomically finds one document matching filter, applies update, and returns the document before or after.
  async findOneAndUpdate<F, U>(
    this: Ref<this>,
    filter: F,
    update: U,
    options: FindOneAndUpdateOptions = {},
  ): Promise<T | null> throws MongoError | BsonError | IoError | AbortError {
    return await this.findAndModify(
      serialize(filter),
      serialize(update),
      false,
      options.returnDocument,
      options.upsert ?? false,
      options.sort.clone(),
      options.projection.clone(),
      options.arrayFilters.clone(),
      options.hint.clone(),
      options.maxTimeMS,
      options.session.clone(),
    );
  }

  // Atomically finds one document matching filter, replaces it with doc, and returns the document before or after.
  async findOneAndReplace<F>(
    this: Ref<this>,
    filter: F,
    doc: T,
    options: FindOneAndReplaceOptions = {},
  ): Promise<T | null> throws MongoError | BsonError | IoError | AbortError {
    return await this.findAndModify(
      serialize(filter),
      replacement(serialize(doc)),
      false,
      options.returnDocument,
      options.upsert ?? false,
      options.sort.clone(),
      options.projection.clone(),
      undefined,
      options.hint.clone(),
      options.maxTimeMS,
      options.session.clone(),
    );
  }

  // Atomically finds one document matching filter, deletes it, and returns the deleted document.
  async findOneAndDelete<F>(
    this: Ref<this>,
    filter: F,
    options: FindOneAndDeleteOptions = {},
  ): Promise<T | null> throws MongoError | BsonError | IoError | AbortError {
    const empty: u8[] = [];
    return await this.findAndModify(
      serialize(filter),
      empty,
      true,
      undefined,
      false,
      options.sort.clone(),
      options.projection.clone(),
      undefined,
      options.hint.clone(),
      options.maxTimeMS,
      options.session.clone(),
    );
  }

  // Finds distinct values for a specified field across the collection.
  async distinct<F = BsonDoc>(
    this: Ref<this>,
    field: string,
    filter?: F,
    options: DistinctOptions = {},
  ): Promise<BsonValue[]> throws MongoError | BsonError | IoError | AbortError {
    let d = new Doc();
    d.string("distinct", this.collectionName);
    d.string("key", field);
    if (filter !== undefined) d.nested(3, "query", serialize(filter));
    if (options.maxTimeMS !== undefined)
      d.int64("maxTimeMS", options.maxTimeMS);
    if (options.comment !== undefined) d.string("comment", options.comment);
    const session = options.session.clone();
    attachSession(d, session.clone());
    d.string("$db", this.database);
    const dBytes = d.done();

    const asked = new Atomic(false);
    const res = await this.client.__runRead(
      "distinct " + this.collectionName,
      dBytes,
      this.effectiveReadPref(options.readPreference.clone()),
      session,
      true,
      asked,
    );
    const reply = readAs<DistinctReply>(res.replyJson);
    return reply.values;
  }

  // Executes an array of write operations in bulk, ordered by default.
  async bulkWrite(
    this: Ref<this>,
    operations: BulkWriteOperation<T>[],
    options: BulkWriteOptions = {},
  ): Promise<BulkWriteResult> throws
    MongoError | BsonError | IoError | AbortError {
    const ordered = options.ordered ?? true;
    let result: BulkWriteResult = {
      insertedCount: 0,
      matchedCount: 0,
      modifiedCount: 0,
      deletedCount: 0,
      upsertedCount: 0,
      upsertedIds: new Map<i64, BsonValue>(),
    };
    if (operations.length === 0) return result;

    // 1 = insert, 2 = update, 3 = delete
    let batchKinds: i64[] = [];
    let batchDocs: u8[][][] = [];
    let batchIndices: i64[][] = [];
    let batchRetryable: boolean[] = [];

    for (let i: usize = 0; i < operations.length; i++) {
      const op = operations[i].clone();
      let present: i64 = 0;
      if (op.insertOne !== undefined) present += 1;
      if (op.updateOne !== undefined) present += 1;
      if (op.updateMany !== undefined) present += 1;
      if (op.replaceOne !== undefined) present += 1;
      if (op.deleteOne !== undefined) present += 1;
      if (op.deleteMany !== undefined) present += 1;
      if (present !== 1)
        throw new BsonError(
          "bulkWrite operation at index " +
            String(i as i64) +
            " must specify exactly one write action",
        );

      let kind: i64 = 0;
      let opRetryable = false;
      let encoded: u8[] = [];
      if (op.insertOne !== undefined) {
        kind = 1;
        opRetryable = true;
        const [written, _id] = withId(serialize(op.insertOne.document));
        encoded = written;
      } else if (op.updateOne !== undefined) {
        kind = 2;
        opRetryable = true;
        encoded = this.encodeUpdateEntry(
          serialize(op.updateOne.filter),
          serialize(op.updateOne.update),
          false,
          op.updateOne.upsert ?? false,
          op.updateOne.arrayFilters.clone(),
          op.updateOne.hint.clone(),
        );
      } else if (op.updateMany !== undefined) {
        kind = 2;
        opRetryable = false;
        encoded = this.encodeUpdateEntry(
          serialize(op.updateMany.filter),
          serialize(op.updateMany.update),
          true,
          op.updateMany.upsert ?? false,
          op.updateMany.arrayFilters.clone(),
          op.updateMany.hint.clone(),
        );
      } else if (op.replaceOne !== undefined) {
        kind = 2;
        opRetryable = true;
        encoded = this.encodeUpdateEntry(
          serialize(op.replaceOne.filter),
          replacement(serialize(op.replaceOne.replacement)),
          false,
          op.replaceOne.upsert ?? false,
          undefined,
          op.replaceOne.hint.clone(),
        );
      } else if (op.deleteOne !== undefined) {
        kind = 3;
        opRetryable = true;
        encoded = this.encodeDeleteEntry(
          serialize(op.deleteOne.filter),
          1,
          op.deleteOne.hint.clone(),
        );
      } else if (op.deleteMany !== undefined) {
        kind = 3;
        opRetryable = false;
        encoded = this.encodeDeleteEntry(
          serialize(op.deleteMany.filter),
          0,
          op.deleteMany.hint.clone(),
        );
      }

      if (ordered) {
        const last = batchKinds.length;
        if (last > 0 && batchKinds[last - 1] === kind) {
          batchDocs[last - 1].push(encoded);
          batchIndices[last - 1].push(i as i64);
          if (!opRetryable) batchRetryable[last - 1] = false;
        } else {
          batchKinds.push(kind);
          batchDocs.push([encoded]);
          batchIndices.push([i as i64]);
          batchRetryable.push(opRetryable);
        }
      } else {
        let slot: i64 = -1;
        for (let b: usize = 0; b < batchKinds.length; b++) {
          if (batchKinds[b] === kind) {
            slot = b as i64;
            break;
          }
        }
        if (slot >= 0) {
          batchDocs[slot as usize].push(encoded);
          batchIndices[slot as usize].push(i as i64);
          if (!opRetryable) batchRetryable[slot as usize] = false;
        } else {
          batchKinds.push(kind);
          batchDocs.push([encoded]);
          batchIndices.push([i as i64]);
          batchRetryable.push(opRetryable);
        }
      }
    }

    let firstError: MongoError | null = null;
    const session = options.session.clone();
    for (let b: usize = 0; b < batchKinds.length; b++) {
      const kind = batchKinds[b];
      const canRetryBatch = batchRetryable[b];
      try {
        if (kind === 1) {
          const replyJson = await this.write(
            "insert",
            "documents",
            batchDocs[b],
            ordered,
            session.clone(),
            canRetryBatch,
          );
          const reply = readAs<Inserted>(replyJson);
          result.insertedCount += reply.n;
        } else if (kind === 2) {
          const replyJson = await this.write(
            "update",
            "updates",
            batchDocs[b],
            ordered,
            session.clone(),
            canRetryBatch,
          );
          const reply = readAs<Updated>(replyJson);
          const upsertedList = reply.upserted;
          const upsertedCount =
            upsertedList === undefined ? 0 : (upsertedList.length as i64);
          if (reply.n < upsertedCount)
            throw new BsonError(
              "the MongoDB server's reply counts fewer documents than it upserted",
            );
          result.matchedCount += reply.n - upsertedCount;
          result.modifiedCount += reply.nModified;
          result.upsertedCount += upsertedCount;
          if (upsertedList !== undefined) {
            for (const entry of upsertedList) {
              const idx = entry.index;
              const origIdx =
                idx >= 0 && (idx as usize) < batchIndices[b].length
                  ? batchIndices[b][idx as usize]
                  : idx;
              result.upsertedIds.set(
                origIdx,
                entry._id !== undefined ? entry._id.clone() : null,
              );
            }
          }
        } else {
          const replyJson = await this.write(
            "delete",
            "deletes",
            batchDocs[b],
            ordered,
            session.clone(),
            canRetryBatch,
          );
          const reply = readAs<Inserted>(replyJson);
          result.deletedCount += reply.n;
        }
      } catch (e) {
        if (ordered) throw e;
        if (e instanceof MongoError) {
          if (firstError === null) firstError = e;
        } else {
          throw e;
        }
      }
    }
    if (firstError !== null) throw firstError;
    return result;
  }

  private async findAndModify(
    this: Ref<this>,
    filter: u8[],
    update: u8[],
    remove: boolean,
    returnDocument: string | undefined,
    upsert: boolean,
    sort: BsonValue | undefined,
    projection: BsonValue | undefined,
    arrayFilters: BsonValue[] | undefined,
    hint: BsonValue | undefined,
    maxTimeMS: i64 | undefined,
    session: ClientSession | undefined,
  ): Promise<T | null> throws MongoError | BsonError | IoError | AbortError {
    let wantNew = false;
    if (returnDocument !== undefined) {
      if (returnDocument === "after") wantNew = true;
      else if (returnDocument !== "before")
        throw new BsonError(
          "returnDocument must be 'before' or 'after', not " +
            __shown(returnDocument),
        );
    }
    let d = new Doc();
    d.string("findAndModify", this.collectionName);
    d.nested(3, "query", filter);
    if (sort !== undefined) writeSort(d, sort);
    if (remove) {
      d.bool("remove", true);
    } else {
      d.nested(3, "update", update);
      d.bool("new", wantNew);
      if (upsert) d.bool("upsert", true);
      if (arrayFilters !== undefined) writeArrayFilters(d, arrayFilters);
    }
    if (projection !== undefined) d.nested(3, "fields", serialize(projection));
    if (hint !== undefined) writeHint(d, hint);
    if (maxTimeMS !== undefined) d.int64("maxTimeMS", maxTimeMS);
    attachSession(d, session.clone());
    d.string("$db", this.database);
    const dBytes = d.done();

    const replyJson = await this.client.__runWrite(
      "findAndModify " + this.collectionName,
      dBytes,
      session,
      true,
    );
    const reply = readAs<FindAndModifyReply<T>>(replyJson);
    const v = reply.value;
    if (v === undefined) return null;
    return v;
  }

  private async drainCursor<R>(
    this: Ref<this>,
    initialJson: string,
    collectionName: string,
    batchSize: i64 | undefined,
    session: ClientSession | undefined = undefined,
    serverAddr: string = "",
  ): Promise<R[]> throws MongoError | BsonError | IoError | AbortError {
    let out: R[] = [];
    let reply = readAs<Cursor<R>>(initialJson);
    const first = reply.cursor.firstBatch;
    if (first !== undefined) {
      let docs: R[] = first;
      docs.reverse();
      while (docs.length > 0) out.push(docs.pop()!);
    }
    let id = reply.cursor.id;
    while (id !== 0) {
      let gm = new Doc();
      gm.int64("getMore", id);
      gm.string("collection", collectionName);
      if (batchSize !== undefined) gm.int64("batchSize", batchSize);
      attachSession(gm, session.clone());
      gm.string("$db", this.database);
      const gmBytes = gm.done();
      const gmAsked = new Atomic(false);
      const moreJson = await this.client.__runPinned(
        "getMore " + collectionName,
        gmBytes,
        serverAddr,
        session.clone(),
        gmAsked,
      );
      reply = readAs<Cursor<R>>(moreJson);
      const next = reply.cursor.nextBatch;
      if (next !== undefined) {
        let docs: R[] = next;
        docs.reverse();
        while (docs.length > 0) out.push(docs.pop()!);
      }
      id = reply.cursor.id;
    }
    return out;
  }

  private encodeUpdateEntry(
    this: Ref<this>,
    filter: Ref<u8[]>,
    update: Ref<u8[]>,
    multi: boolean,
    upsert: boolean,
    arrayFilters: BsonValue[] | undefined,
    hint: BsonValue | undefined,
  ): u8[] throws BsonError {
    let one = new Doc();
    one.nested(3, "q", filter);
    one.nested(3, "u", update);
    one.bool("upsert", upsert);
    one.bool("multi", multi);
    if (arrayFilters !== undefined) writeArrayFilters(one, arrayFilters);
    if (hint !== undefined) writeHint(one, hint);
    return one.done();
  }

  private encodeDeleteEntry(
    this: Ref<this>,
    filter: Ref<u8[]>,
    limit: i64,
    hint: BsonValue | undefined,
  ): u8[] throws BsonError {
    let one = new Doc();
    one.nested(3, "q", filter);
    one.int32("limit", limit);
    if (hint !== undefined) writeHint(one, hint);
    return one.done();
  }

  private async update(
    this: Ref<this>,
    filter: u8[],
    update: u8[],
    multi: boolean,
    options: Ref<UpdateOptions>,
  ): Promise<UpdateResult> throws
    MongoError | BsonError | IoError | AbortError {
    const entry = this.encodeUpdateEntry(
      filter,
      update,
      multi,
      options.upsert ?? false,
      options.arrayFilters.clone(),
      options.hint.clone(),
    );
    const updates: u8[][] = [entry];
    const replyJson = await this.write(
      "update",
      "updates",
      updates,
      true,
      options.session.clone(),
      !multi,
    );
    const reply = readAs<Updated>(replyJson);
    const upsertedList = reply.upserted;
    const upserted =
      upsertedList === undefined ? 0 : (upsertedList.length as i64);
    if (reply.n < upserted)
      throw new BsonError(
        "the MongoDB server's reply counts fewer documents than it upserted",
      );
    let upsertedId: BsonValue = null;
    if (upsertedList !== undefined && upsertedList.length > 0) {
      const id = upsertedList[0]._id.clone();
      if (id !== undefined) upsertedId = id;
    }
    return {
      matchedCount: reply.n - upserted,
      modifiedCount: reply.nModified,
      upsertedCount: upserted,
      upsertedId: upsertedId,
    };
  }

  private async delete(
    this: Ref<this>,
    filter: u8[],
    limit: i64,
    session: ClientSession | undefined = undefined,
  ): Promise<DeleteResult> throws
    MongoError | BsonError | IoError | AbortError {
    const entry = this.encodeDeleteEntry(filter, limit, undefined);
    const deletes: u8[][] = [entry];
    const replyJson = await this.write(
      "delete",
      "deletes",
      deletes,
      true,
      session,
      limit === 1,
    );
    const reply = readAs<Inserted>(replyJson);
    return { deletedCount: reply.n };
  }

  // Runs insert, update or delete with its documents as the array field.
  private async write(
    this: Ref<this>,
    command: string,
    field: string,
    docs: Ref<u8[][]>,
    ordered: boolean = true,
    session: ClientSession | undefined = undefined,
    retryable: boolean = false,
  ): Promise<string> throws MongoError | BsonError | IoError | AbortError {
    let d = new Doc();
    d.string(command, this.collectionName);
    d.array(field, docs);
    d.bool("ordered", ordered);
    attachSession(d, session.clone());
    d.string("$db", this.database);
    const dBytes = d.done();

    return await this.client.__runWrite(
      command + " " + this.collectionName,
      dBytes,
      session,
      retryable,
    );
  }
}

const PASSED =
  "the next documents of this MongoDB cursor are lost: an earlier read was cancelled or failed part way, or a clone of the cursor read on; run the find again";

// A find's documents, fetched a batch at a time: the first batch on the first read, then getMore
// while the server holds the cursor open.
export class FindCursor<T> {
  private client: MongoClient;
  private database: string;
  private collection: string;
  private filter: u8[];
  private options: FindOptions;
  private readPreference: ReadPreferenceMode | undefined;
  private serverAddr: string = "";
  private id: i64 = 0;
  private started: boolean = false;
  // The batch not yet given out, in reverse, so the next document is popped off its end.
  private batch: T[] = [];
  // Whether the batch after this one was asked for, which the server gives once. A clone holds the
  // same flag until either reads on, so only one of them gets that batch and the other is told.
  private after: shared<{ asked: Atomic<boolean> }> = shared({
    asked: new Atomic(false),
  });

  constructor(
    client: MongoClient,
    database: string,
    collection: string,
    filter: u8[],
    options: FindOptions,
    readPreference: ReadPreferenceMode | undefined = undefined,
  ) {
    this.client = client;
    this.database = database;
    this.collection = collection;
    this.filter = filter;
    this.options = options;
    this.readPreference = readPreference;
  }

  // The next document, or null once there are no more.
  async next(
    this: Mut<this>,
  ): Promise<T | null> throws MongoError | BsonError | IoError | AbortError {
    while (this.batch.length === 0) {
      if (this.started && this.id === 0) return null;
      await this.fetch(false);
    }
    return this.batch.pop();
  }

  // Every document left.
  async toArray(
    this: Mut<this>,
  ): Promise<T[]> throws MongoError | BsonError | IoError | AbortError {
    let all: T[] = [];
    while (true) {
      while (this.batch.length > 0) all.push(this.batch.pop()!);
      if (this.started && this.id === 0) return all;
      await this.fetch(all.length > 0);
    }
  }

  // Tells the server it may drop the cursor, when it still holds one; the rest isn't read.
  async close(
    this: Mut<this>,
  ): Promise<void> throws MongoError | BsonError | IoError | AbortError {
    this.batch = [];
    if (this.id === 0) {
      this.started = true;
      return;
    }
    let ids = new Doc();
    ids.int64("0", this.id);
    let d = new Doc();
    d.string("killCursors", this.collection);
    d.nested(4, "cursors", ids.done());
    d.string("$db", this.database);
    const pinned = this.serverAddr.clone();
    this.id = 0;
    this.started = true;
    const dBytes = d.done();

    const killAsked = new Atomic(false);
    await this.client.__runPinned(
      "killCursors " + this.collection,
      dBytes,
      pinned,
      undefined,
      killAsked,
    );
  }

  // Fetches the next batch, holding saying whether the caller has documents it hasn't given out.
  private async fetch(
    this: Mut<this>,
    holding: boolean,
  ): Promise<void> throws MongoError | BsonError | IoError | AbortError {
    // A find starts a cursor of its own on the server, whatever its clones do.
    if (!this.started) this.after = shared({ asked: new Atomic(false) });
    const after = this.after.clone();
    // What toArray gathered is lost with a fetch that fails, whether or not the server was asked.
    if (holding ? after.asked.exchange(true) : after.asked.load())
      throw new IoError(PASSED);
    let d = new Doc();
    const batchSize = this.options.batchSize;
    if (!this.started) {
      d.string("find", this.collection);
      d.nested(3, "filter", this.filter);
      const sort = this.options.sort.clone();
      if (sort !== undefined) d.nested(3, "sort", sortDoc(sort));
      const skip = this.options.skip;
      if (skip !== undefined) d.int64("skip", skip);
      const limit = this.options.limit;
      if (limit !== undefined) {
        d.int64("limit", limit);
        if (limit === 1) d.bool("singleBatch", true);
      }
    } else {
      d.int64("getMore", this.id);
      d.string("collection", this.collection);
    }
    if (batchSize !== undefined) d.int64("batchSize", batchSize);
    const session = this.options.session.clone();
    attachSession(d, session.clone());
    d.string("$db", this.database);
    const what = (this.started ? "getMore " : "find ") + this.collection;
    const dBytes = d.done();
    let replyJson = "";
    if (!this.started) {
      if (holding) {
        const findAsked = new Atomic(false);
        const res = await this.client.__runRead(
          what,
          dBytes,
          this.readPreference.clone(),
          session,
          true,
          findAsked,
        );
        replyJson = res.replyJson;
        this.serverAddr = res.serverAddr;
      } else {
        const res = await this.client.__runRead(
          what,
          dBytes,
          this.readPreference.clone(),
          session,
          true,
          after.asked,
        );
        replyJson = res.replyJson;
        this.serverAddr = res.serverAddr;
      }
    } else {
      if (holding) {
        const gmAsked = new Atomic(false);
        replyJson = await this.client.__runPinned(
          what,
          dBytes,
          this.serverAddr,
          session,
          gmAsked,
        );
      } else {
        replyJson = await this.client.__runPinned(
          what,
          dBytes,
          this.serverAddr,
          session,
          after.asked,
        );
      }
    }
    const reply = readAs<Cursor<T>>(replyJson);
    this.after = shared({ asked: new Atomic(false) });
    this.started = true;
    this.id = reply.cursor.id;
    const first = reply.cursor.firstBatch;
    const next = reply.cursor.nextBatch;
    let docs: T[] = [];
    if (first !== undefined) docs = first;
    else if (next !== undefined) docs = next;
    while (docs.length > 0) this.batch.push(docs.pop()!);
  }
}

type ChangeStreamCursorReply<T> = {
  cursor: {
    id: i64;
    firstBatch?: ChangeStreamEvent<T>[];
    nextBatch?: ChangeStreamEvent<T>[];
    postBatchResumeToken?: ResumeToken;
  };
};

type ChangeStreamState<T> = {
  id: i64;
  serverAddr: string;
  started: boolean;
  closed: boolean;
  invalidated: boolean;
  batch: ChangeStreamEvent<T>[];
  resumeToken: ResumeToken | null;
  hasYieldedOrPostBatch: boolean;
  pendingPostBatchToken: ResumeToken | null;
};

const DEFAULT_CHANGE_STREAM_MAX_RESUMES: i64 = 10;

// Returns true when a change stream failure is resumable per MongoDB's Change Streams spec.
function isResumableChangeStreamError(
  err: Ref<MongoError>,
  isGetMore: boolean,
): boolean {
  if (err.hasErrorLabel("ResumableChangeStreamError")) return true;
  const code = err.code;
  if (isGetMore && code === 43) return true; // CursorNotFound
  return (
    code === 6 || // HostUnreachable
    code === 7 || // HostNotFound
    code === 63 || // StaleShardVersion
    code === 89 || // NetworkTimeout
    code === 91 || // ShutdownInProgress
    code === 133 || // FailedToSatisfyReadPreference
    code === 150 || // StaleEpoch
    code === 189 || // PrimarySteppedDown
    code === 234 || // RetryChangeStream
    code === 262 || // ExceededTimeLimit
    code === 9001 || // SocketException
    code === 10107 || // NotWritablePrimary
    code === 11600 || // InterruptedAtShutdown
    code === 11602 || // InterruptedDueToReplStateChange
    code === 13388 || // StaleConfig
    code === 13435 || // NotPrimaryNoSecondaryOk
    code === 13436
  ); // NotPrimaryOrSecondary
}

// A collection change stream yielding typed ChangeStreamEvent<T> items over aggregate($changeStream)
// and getMore. Tracks the latest resume token and transparently reconnects and resumes after
// dropped connections or resumable server errors.
export class ChangeStream<T> {
  private client: MongoClient;
  private database: string;
  private collection: string;
  private pipeline: u8[][];
  private options: ChangeStreamOptions;
  private state: shared<{ lock: Lock<ChangeStreamState<T>> }>;

  constructor(
    client: MongoClient,
    database: string,
    collection: string,
    pipeline: u8[][],
    options: ChangeStreamOptions,
  ) {
    this.client = client;
    this.database = database;
    this.collection = collection;
    this.pipeline = pipeline;
    const initialToken: ResumeToken | null =
      options.resumeAfter !== undefined
        ? options.resumeAfter.clone()
        : options.startAfter !== undefined
          ? options.startAfter.clone()
          : null;
    this.options = options;
    const init: ChangeStreamState<T> = {
      id: 0,
      serverAddr: "",
      started: false,
      closed: false,
      invalidated: false,
      batch: [],
      resumeToken: initialToken,
      hasYieldedOrPostBatch: false,
      pendingPostBatchToken: null,
    };
    this.state = shared<{ lock: Lock<ChangeStreamState<T>> }>({
      lock: new Lock<ChangeStreamState<T>>(init),
    });
  }

  // The latest resume token observed from yielded events or postBatchResumeToken, or null.
  get resumeToken(): ResumeToken | null {
    return this.state.lock.update((s) =>
      s.resumeToken !== null ? s.resumeToken.clone() : null,
    );
  }

  // Whether close() has been called or the stream reached a terminal state.
  get closed(): boolean {
    return this.state.lock.update((s) => s.closed || s.invalidated);
  }

  // Yields the next change event, or null once the stream is closed or invalidated.
  async next(
    this: Ref<this>,
  ): Promise<ChangeStreamEvent<T> | null> throws
    MongoError | BsonError | IoError | AbortError {
    const maxResumes =
      this.options.maxResumeAttempts ?? DEFAULT_CHANGE_STREAM_MAX_RESUMES;
    let resumeAttempts: i64 = 0;

    while (true) {
      const pop = this.state.lock.update(
        (
          s,
        ): {
          done: boolean;
          hasEvent: boolean;
          events: ChangeStreamEvent<T>[];
          started: boolean;
          id: i64;
          serverAddr: string;
          resumeToken: ResumeToken | null;
          hasYieldedOrPostBatch: boolean;
        } => {
          if (s.batch.length > 0) {
            const ev = s.batch.pop()!;
            s.resumeToken = ev._id.clone();
            s.hasYieldedOrPostBatch = true;
            if (s.batch.length === 0 && s.pendingPostBatchToken !== null) {
              s.resumeToken = s.pendingPostBatchToken.clone();
              s.pendingPostBatchToken = null;
            }
            if (ev.operationType === "invalidate") {
              s.invalidated = true;
              s.closed = true;
              s.id = 0;
            }
            return {
              done: false,
              hasEvent: true,
              events: [ev],
              started: s.started,
              id: s.id,
              serverAddr: s.serverAddr.clone(),
              resumeToken: null,
              hasYieldedOrPostBatch: s.hasYieldedOrPostBatch,
            };
          }
          if (s.closed || s.invalidated) {
            return {
              done: true,
              hasEvent: false,
              events: [],
              started: s.started,
              id: s.id,
              serverAddr: s.serverAddr.clone(),
              resumeToken: null,
              hasYieldedOrPostBatch: s.hasYieldedOrPostBatch,
            };
          }
          if (s.started && s.id === 0) {
            s.closed = true;
            return {
              done: true,
              hasEvent: false,
              events: [],
              started: true,
              id: 0,
              serverAddr: s.serverAddr.clone(),
              resumeToken: null,
              hasYieldedOrPostBatch: s.hasYieldedOrPostBatch,
            };
          }
          return {
            done: false,
            hasEvent: false,
            events: [],
            started: s.started,
            id: s.id,
            serverAddr: s.serverAddr.clone(),
            resumeToken: s.resumeToken !== null ? s.resumeToken.clone() : null,
            hasYieldedOrPostBatch: s.hasYieldedOrPostBatch,
          };
        },
      );

      if (pop.hasEvent) {
        let evs = pop.events;
        return evs.pop()!;
      }
      if (pop.done) return null;

      const isGetMore = pop.started && pop.id !== 0;
      try {
        const cmdWhat = !isGetMore
          ? "aggregate $changeStream " + this.collection
          : "getMore " + this.collection;
        const cmdBytes = !isGetMore
          ? this.buildAggregateCommand(
              pop.resumeToken,
              pop.hasYieldedOrPostBatch,
            )
          : this.buildGetMoreCommand(pop.id);
        let replyJson = "";
        let newServerAddr = pop.serverAddr.clone();
        if (!isGetMore) {
          const asked = new Atomic(false);
          const res = await this.client.__runRead(
            cmdWhat,
            cmdBytes,
            this.options.readPreference.clone(),
            this.options.session.clone(),
            false,
            asked,
          );
          replyJson = res.replyJson;
          newServerAddr = res.serverAddr;
        } else {
          const asked = new Atomic(false);
          replyJson = await this.client.__runPinned(
            cmdWhat,
            cmdBytes,
            pop.serverAddr,
            this.options.session.clone(),
            asked,
          );
        }

        const reply = readAs<ChangeStreamCursorReply<T>>(replyJson);
        const newId = reply.cursor.id;
        const first = reply.cursor.firstBatch;
        const next = reply.cursor.nextBatch;
        const pbrt = reply.cursor.postBatchResumeToken;
        let docs: ChangeStreamEvent<T>[] = [];
        if (first !== undefined) docs = first;
        else if (next !== undefined) docs = next;

        const emptyAndEnded = this.state.lock.update((s): boolean => {
          s.started = true;
          s.id = newId;
          s.serverAddr = newServerAddr;
          if (docs.length === 0) {
            if (pbrt !== undefined) {
              s.resumeToken = pbrt.clone();
              s.hasYieldedOrPostBatch = true;
            }
            if (newId === 0) {
              s.closed = true;
              return true;
            }
            return false;
          }
          if (pbrt !== undefined) s.pendingPostBatchToken = pbrt.clone();
          else s.pendingPostBatchToken = null;
          while (docs.length > 0) s.batch.push(docs.pop()!);
          return false;
        });

        resumeAttempts = 0;
        if (emptyAndEnded) return null;
      } catch (e) {
        let resumable = false;
        if (e instanceof IoError) resumable = true;
        else if (e instanceof MongoError)
          resumable = isResumableChangeStreamError(e, isGetMore);
        if (!resumable || resumeAttempts >= maxResumes) throw e;

        resumeAttempts += 1;
        const prev = this.state.lock.update(
          (s): { id: i64; serverAddr: string } => {
            const p = { id: s.id, serverAddr: s.serverAddr.clone() };
            s.id = 0;
            s.serverAddr = "";
            s.started = false;
            return p;
          },
        );
        if (prev.id !== 0) {
          await this.killCursorBestEffort(prev.id, prev.serverAddr);
        }
      }
    }
  }

  // Async iteration via `for await (const event of stream)`.
  async *[Symbol.asyncIterator](): AsyncGenerator<ChangeStreamEvent<T>> throws
    MongoError | BsonError | IoError | AbortError {
    while (true) {
      const ev = await this.next();
      if (ev === null) return;
      yield ev;
    }
  }

  // Closes the change stream and issues killCursors best-effort if a server cursor is open.
  async close(this: Ref<this>): Promise<void> {
    const prev = this.state.lock.update(
      (s): { id: i64; serverAddr: string } => {
        const p = { id: s.id, serverAddr: s.serverAddr.clone() };
        s.id = 0;
        s.serverAddr = "";
        s.closed = true;
        s.started = true;
        s.batch = [];
        return p;
      },
    );
    if (prev.id !== 0) {
      await this.killCursorBestEffort(prev.id, prev.serverAddr);
    }
  }

  private buildAggregateCommand(
    this: Ref<this>,
    token: ResumeToken | null,
    hasYieldedOrPostBatch: boolean,
  ): u8[] throws MongoError | BsonError {
    let cs = new Doc();
    if (this.options.fullDocument !== undefined)
      cs.string("fullDocument", this.options.fullDocument);
    if (this.options.fullDocumentBeforeChange !== undefined)
      cs.string(
        "fullDocumentBeforeChange",
        this.options.fullDocumentBeforeChange,
      );
    if (hasYieldedOrPostBatch && token !== null) {
      cs.nested(3, "resumeAfter", serialize(token));
    } else if (this.options.startAfter !== undefined) {
      cs.nested(3, "startAfter", serialize(this.options.startAfter));
    } else if (this.options.resumeAfter !== undefined) {
      cs.nested(3, "resumeAfter", serialize(this.options.resumeAfter));
    } else if (this.options.startAtOperationTime !== undefined) {
      cs.nested(
        3,
        "startAtOperationTime",
        serialize(this.options.startAtOperationTime),
      );
    }
    let csStage = new Doc();
    csStage.nested(3, "$changeStream", cs.done());

    let stages: u8[][] = [csStage.done()];
    for (const s of this.pipeline) stages.push(s.clone());

    let d = new Doc();
    d.string("aggregate", this.collection);
    d.array("pipeline", stages);
    let cursor = new Doc();
    if (this.options.batchSize !== undefined)
      cursor.int64("batchSize", this.options.batchSize);
    d.nested(3, "cursor", cursor.done());
    attachSession(d, this.options.session.clone());
    d.string("$db", this.database);
    return d.done();
  }

  private buildGetMoreCommand(
    this: Ref<this>,
    cursorId: i64,
  ): u8[] throws MongoError | BsonError {
    let d = new Doc();
    d.int64("getMore", cursorId);
    d.string("collection", this.collection);
    if (this.options.batchSize !== undefined)
      d.int64("batchSize", this.options.batchSize);
    if (this.options.maxAwaitTimeMS !== undefined)
      d.int64("maxTimeMS", this.options.maxAwaitTimeMS);
    attachSession(d, this.options.session.clone());
    d.string("$db", this.database);
    return d.done();
  }

  private async killCursorBestEffort(
    this: Ref<this>,
    cursorId: i64,
    serverAddr: string = "",
  ): Promise<void> {
    try {
      let ids = new Doc();
      ids.int64("0", cursorId);
      let d = new Doc();
      d.string("killCursors", this.collection);
      d.nested(4, "cursors", ids.done());
      d.string("$db", this.database);
      const dBytes = d.done();
      const asked = new Atomic(false);
      await this.client.__runPinned(
        "killCursors " + this.collection,
        dBytes,
        serverAddr,
        undefined,
        asked,
      );
    } catch (_e) {
      // Best-effort cleanup; ignore errors on dead connections or expired cursors.
    }
  }
}
