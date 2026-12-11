// Full-text search, imported as std:search: an inverted index from each term to the documents
// holding it, ranked by BM25 as Lucene scores it, and changed one document at a time, in memory or
// kept in a std:kv store.
import { KvTx } from "std:kv";

export type SearchOptions = {
  // "standard": runs of letters and digits, lowercased. "whitespace": runs of anything else but
  // whitespace, case kept. "ngram": each standard word cut into grams of `ngram` characters, a
  // shorter word kept whole, so part of a word finds it.
  tokenizer?: "standard" | "whitespace" | "ngram";
  ngram?: i64;
  // Terms left out of documents and queries alike, compared after the tokenizer has run.
  stopWords?: string[];
  // BM25's term frequency saturation and length normalization.
  k1?: f64;
  b?: f64;
};

// limit: the most hits returned, best first; 0 or less returns every match. all: a document must
// hold every term of the query rather than any.
export type QueryOptions = { limit?: i64; all?: boolean };

export type SearchHit = { id: string; score: f64 };

// Lucene's English stop words.
export const ENGLISH_STOP_WORDS: string[] = [
  "a",
  "an",
  "and",
  "are",
  "as",
  "at",
  "be",
  "but",
  "by",
  "for",
  "if",
  "in",
  "into",
  "is",
  "it",
  "no",
  "not",
  "of",
  "on",
  "or",
  "such",
  "that",
  "the",
  "their",
  "then",
  "there",
  "these",
  "they",
  "this",
  "to",
  "was",
  "will",
  "with",
];

type Posting = { doc: usize; tf: i64 };

// The terms of text, in order and repeated as often as they occur, as an index built with these
// options sees them.
export function tokenize(text: string, options: SearchOptions = {}): string[] {
  const kind = options.tokenizer ?? "standard";
  const n = options.ngram ?? 3;
  assert(
    n >= 1,
    `an ngram tokenizer needs grams of at least 1 character, not ${n}`,
  );
  let stop = new Set<string>();
  const given = options.stopWords;
  if (given !== null) for (const w of given) stop.add(w.clone());
  return terms(text, kind, n, stop);
}

function terms(
  text: string,
  kind: string,
  n: i64,
  stop: Ref<Set<string>>,
): string[] {
  let words: string[] = [];
  if (kind === "whitespace") {
    for (const w of text.split(/\s+/u)) if (w.length > 0) words.push(w.clone());
  } else {
    const found = text.toLowerCase().match(/[\p{L}\p{M}\p{N}]+/gu);
    if (found !== null) for (const w of found) words.push(w.clone());
  }
  let out: string[] = [];
  for (const w of words) {
    if (stop.has(w)) continue;
    if (kind !== "ngram") {
      out.push(w.clone());
      continue;
    }
    const chars = Array.from(w);
    if ((chars.length as i64) <= n) {
      out.push(w.clone());
      continue;
    }
    for (let i: i64 = 0; i + n <= (chars.length as i64); i++)
      out.push(chars.slice(i, i + n).join(""));
  }
  return out;
}

// Each term of terms once, in the order first seen.
function uniqueTerms(terms: string[]): string[] {
  let out: string[] = [];
  let seen = new Set<string>();
  for (const t of terms) {
    if (seen.has(t)) continue;
    seen.add(t.clone());
    out.push(t.clone());
  }
  return out;
}

// Best first, ties by id, at most limit of them unless limit is 0 or less.
function ranked(hits: SearchHit[], limit: i64): SearchHit[] {
  let out = hits;
  out.sort((x, y) =>
    x.score !== y.score
      ? y.score > x.score
        ? 1
        : -1
      : x.id < y.id
        ? -1
        : x.id > y.id
          ? 1
          : 0,
  );
  if (limit > 0) while ((out.length as i64) > limit) out.pop();
  return out;
}

// An inverted index of documents named by string ids. add and remove change it at once, so a
// search always sees the documents added and not since removed.
export class SearchIndex {
  #kind: string;
  #ngram: i64;
  #stop: Set<string> = new Set<string>();
  #k1: f64;
  #b: f64;
  // Each term's postings, by its slot in #lists; a term's slot outlives its last document.
  #slots: Map<string, usize> = new Map<string, usize>();
  #lists: Posting[][] = [];
  // Documents by number: the id, how many terms, and each distinct term. A removed document's
  // number goes to #free for the next add.
  #numbers: Map<string, usize> = new Map<string, usize>();
  #ids: string[] = [];
  #lengths: i64[] = [];
  #terms: string[][] = [];
  #free: usize[] = [];
  #total: i64 = 0;

  // Panics on options out of range: ngram under 1, k1 negative, b outside 0 to 1.
  constructor(options: SearchOptions = {}) {
    this.#kind = options.tokenizer ?? "standard";
    this.#ngram = options.ngram ?? 3;
    this.#k1 = options.k1 ?? 1.2;
    this.#b = options.b ?? 0.75;
    assert(
      this.#ngram >= 1,
      `an ngram tokenizer needs grams of at least 1 character, not ${this.#ngram}`,
    );
    assert(this.#k1 >= 0.0, `BM25's k1 can't be negative, not ${this.#k1}`);
    assert(
      this.#b >= 0.0 && this.#b <= 1.0,
      `BM25's b is between 0 and 1, not ${this.#b}`,
    );
    const given = options.stopWords;
    if (given !== null) for (const w of given) this.#stop.add(w.clone());
  }

  // How many documents the index holds.
  get size(): i64 {
    return this.#numbers.size as i64;
  }

  has(this: Ref<this>, id: string): boolean {
    return this.#numbers.has(id);
  }

  // The terms of text as this index sees them.
  tokenize(this: Ref<this>, text: string): string[] {
    return terms(text, this.#kind, this.#ngram, this.#stop);
  }

  // Indexes text as the document id, in place of what id held before.
  add(this: Mut<this>, id: string, text: string): void {
    this.remove(id);
    let counts = new Map<string, i64>();
    let length = 0;
    for (const t of this.tokenize(text)) {
      counts.set(t.clone(), (counts.get(t) ?? 0) + 1);
      length += 1;
    }
    let doc: usize = this.#ids.length;
    const reused = this.#free.pop();
    if (reused !== undefined) doc = reused;
    let distinct: string[] = [];
    for (const [t, tf] of counts) {
      const slot = this.#slots.get(t);
      if (slot === undefined) {
        this.#slots.set(t.clone(), this.#lists.length);
        this.#lists.push([{ doc, tf }]);
      } else {
        this.#lists[slot].push({ doc, tf });
      }
      distinct.push(t.clone());
    }
    if (doc === this.#ids.length) {
      this.#ids.push(id.clone());
      this.#lengths.push(length);
      this.#terms.push(distinct);
    } else {
      this.#ids[doc] = id.clone();
      this.#lengths[doc] = length;
      this.#terms[doc] = distinct;
    }
    this.#numbers.set(id.clone(), doc);
    this.#total += length;
  }

  // Takes the document id out of the index, saying whether it was there.
  remove(this: Mut<this>, id: string): boolean {
    const found = this.#numbers.get(id);
    if (found === undefined) return false;
    const doc = found;
    for (const t of this.#terms[doc]) {
      const slot = this.#slots.get(t);
      if (slot === undefined) continue;
      const n = this.#lists[slot].length;
      for (let i: usize = 0; i < n; i++) {
        if (this.#lists[slot][i].doc !== doc) continue;
        const last = this.#lists[slot].pop();
        if (last !== undefined && i < n - 1) this.#lists[slot][i] = last;
        break;
      }
    }
    this.#total -= this.#lengths[doc];
    this.#ids[doc] = "";
    this.#lengths[doc] = 0;
    this.#terms[doc] = [];
    this.#numbers.delete(id);
    this.#free.push(doc);
    return true;
  }

  // The documents matching query, best first by BM25, ties by id. Each distinct query term counts
  // once; a query with no terms left after tokenizing matches nothing.
  search(
    this: Ref<this>,
    query: string,
    options: QueryOptions = {},
  ): SearchHit[] {
    const wanted = uniqueTerms(this.tokenize(query));
    const all = options.all ?? false;
    const docs = this.#numbers.size as f64;
    const avg = docs > 0.0 ? (this.#total as f64) / docs : 0.0;
    let scores = new Map<usize, f64>();
    let matched = new Map<usize, i64>();
    for (const t of wanted) {
      const slot = this.#slots.get(t);
      const df = slot === undefined ? 0 : this.#lists[slot].length;
      if (slot === undefined || df === 0) {
        if (all) return [];
        continue;
      }
      const idf = idfOf(docs, df as i64);
      for (const p of this.#lists[slot]) {
        const s = this.__bm25(idf, p.tf, this.#lengths[p.doc], avg);
        scores.set(p.doc, (scores.get(p.doc) ?? 0.0) + s);
        matched.set(p.doc, (matched.get(p.doc) ?? 0) + 1);
      }
    }
    let hits: SearchHit[] = [];
    for (const [doc, score] of scores) {
      if (all && (matched.get(doc) ?? 0) !== (wanted.length as i64)) continue;
      hits.push({ id: this.#ids[doc].clone(), score });
    }
    return ranked(hits, options.limit ?? 10);
  }

  // One term's BM25 score in a document holding it tf times among length terms.
  __bm25(this: Ref<this>, idf: f64, tf: i64, length: i64, avg: f64): f64 {
    const f = tf as f64;
    const norm =
      avg > 0.0 ? 1.0 - this.#b + (this.#b * (length as f64)) / avg : 1.0;
    return (idf * f * (this.#k1 + 1.0)) / (f + this.#k1 * norm);
  }
}

// Lucene's idf for a term in df of docs documents.
function idfOf(docs: f64, df: i64): f64 {
  return Math.log(1.0 + (docs - (df as f64) + 0.5) / ((df as f64) + 0.5));
}

// Separates the parts of a stored index's keys. Each variable part is written as its length, SEP,
// itself and SEP, so no term, id or name can run into the next.
const SEP = "\u001f";

function part(s: string): string {
  return `${s.length}${SEP}${s}${SEP}`;
}

// The parts packed one after another, taken apart again.
function unpack(packed: string): string[] {
  let out: string[] = [];
  let i: i64 = 0;
  while (i < (packed.length as i64)) {
    const j = packed.indexOf(SEP, i);
    const n = parseInt(packed.slice(i, j)) ?? 0;
    out.push(packed.slice(j + 1, j + 1 + n));
    i = j + 2 + n;
  }
  return out;
}

// The value at key as a string, or "" when there is none.
function stored(tx: Ref<KvTx>, key: string): string throws IoError {
  const v = tx.get(key);
  if (v === null || typeof v !== "string") return "";
  return v;
}

// A search index kept in a std:kv store under keys beginning with its name, read and changed in
// the store's transactions, so documents commit or roll back with whatever else a transaction
// writes, and are there when the store is opened again. Each term's postings are keys of their
// own (the term, then the document id, holding its count and the document's length), beside a key
// per document (its length and terms), the document count and total length, and the tokenizer
// settings the index was built with.
export class KvSearchIndex {
  #prefix: string;
  #settings: string;
  // Holds no documents: its options, checked, tokenize and score for this index.
  #shape: SearchIndex;

  // Panics on options out of range, as SearchIndex does, and when the store's index of this name
  // was built with another tokenizer, ngram or stop words.
  constructor(name: string, options: SearchOptions = {}) {
    this.#prefix = part(name);
    let stop: string[] = [];
    const given = options.stopWords.clone();
    if (given !== null) for (const w of given) stop.push(w.clone());
    stop.sort();
    let settings = `${options.tokenizer ?? "standard"}${SEP}${options.ngram ?? 3}${SEP}`;
    for (const w of stop) settings += part(w);
    this.#settings = settings;
    this.#shape = new SearchIndex(options);
  }

  tokenize(this: Ref<this>, text: string): string[] {
    return this.#shape.tokenize(text);
  }

  // How many documents the index holds.
  size(this: Ref<this>, tx: Ref<KvTx>): i64 throws IoError {
    return this.#counts(tx)[0];
  }

  has(this: Ref<this>, tx: Ref<KvTx>, id: string): boolean throws IoError {
    return tx.has(this.#doc(id));
  }

  // Indexes text as the document id, in place of what id held before.
  add(
    this: Ref<this>,
    tx: Mut<KvTx>,
    id: string,
    text: string,
  ): void throws IoError {
    if (!this.#built(tx)) tx.put(this.#prefix + "m", this.#settings);
    this.remove(tx, id);
    let counts = new Map<string, i64>();
    let length: i64 = 0;
    for (const t of this.tokenize(text)) {
      counts.set(t.clone(), (counts.get(t) ?? 0) + 1);
      length += 1;
    }
    let record = `${length}${SEP}`;
    for (const [t, tf] of counts) {
      tx.put(this.#term(t) + id, `${tf} ${length}`);
      record += part(t);
    }
    tx.put(this.#doc(id), record);
    const n = this.#counts(tx);
    tx.put(this.#prefix + "n", `${n[0] + 1} ${n[1] + length}`);
  }

  // Takes the document id out of the index, saying whether it was there.
  remove(this: Ref<this>, tx: Mut<KvTx>, id: string): boolean throws IoError {
    const record = stored(tx, this.#doc(id));
    if (record === "") return false;
    const cut = record.indexOf(SEP);
    const length = parseInt(record.slice(0, cut)) ?? 0;
    for (const t of unpack(record.slice(cut + 1)))
      tx.delete(this.#term(t) + id);
    tx.delete(this.#doc(id));
    const n = this.#counts(tx);
    tx.put(this.#prefix + "n", `${n[0] - 1} ${n[1] - length}`);
    return true;
  }

  // The documents matching query, scored and ordered as SearchIndex's search does.
  search(
    this: Ref<this>,
    tx: Ref<KvTx>,
    query: string,
    options: QueryOptions = {},
  ): SearchHit[] throws IoError {
    this.#built(tx);
    const wanted = uniqueTerms(this.tokenize(query));
    const all = options.all ?? false;
    const n = this.#counts(tx);
    const docs = n[0] as f64;
    const avg = docs > 0.0 ? (n[1] as f64) / docs : 0.0;
    let scores = new Map<string, f64>();
    let matched = new Map<string, i64>();
    for (const t of wanted) {
      const prefix = this.#term(t);
      const postings = tx.range({ prefix: prefix.clone() });
      if (postings.length === 0) {
        if (all) return [];
        continue;
      }
      const idf = idfOf(docs, postings.length as i64);
      for (const p of postings) {
        const key = p.key.clone();
        const value = p.value.clone();
        if (typeof key !== "string" || typeof value !== "string") continue;
        const id = key.slice(prefix.length as i64);
        const fields = value.split(" ");
        const s = this.#shape.__bm25(
          idf,
          parseInt(fields[0]) ?? 0,
          parseInt(fields[1]) ?? 0,
          avg,
        );
        scores.set(id.clone(), (scores.get(id) ?? 0.0) + s);
        matched.set(id.clone(), (matched.get(id) ?? 0) + 1);
      }
    }
    let hits: SearchHit[] = [];
    for (const [id, score] of scores) {
      if (all && (matched.get(id) ?? 0) !== (wanted.length as i64)) continue;
      hits.push({ id: id.clone(), score });
    }
    return ranked(hits, options.limit ?? 10);
  }

  // Whether the store holds this index, panicking when it was built with other settings.
  #built(this: Ref<this>, tx: Ref<KvTx>): boolean throws IoError {
    const settings = stored(tx, this.#prefix + "m");
    assert(
      settings === "" || settings === this.#settings,
      "this search index was built with another tokenizer, ngram or stop words; open it with the options it was built with",
    );
    return settings !== "";
  }

  // The document count and their total length.
  #counts(this: Ref<this>, tx: Ref<KvTx>): i64[] throws IoError {
    const fields = stored(tx, this.#prefix + "n").split(" ");
    if (fields.length < 2) return [0, 0];
    return [parseInt(fields[0]) ?? 0, parseInt(fields[1]) ?? 0];
  }

  #doc(this: Ref<this>, id: string): string {
    return this.#prefix + "d" + SEP + id;
  }

  // The start of every key of a term's postings; the document id follows.
  #term(this: Ref<this>, t: string): string {
    return this.#prefix + "t" + SEP + part(t);
  }
}
