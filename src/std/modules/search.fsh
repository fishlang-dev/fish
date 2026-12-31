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
// hold every term of the query rather than any. fuzzy: true chooses edit distance from word length
// (<4 exact, 4..7 distance 1, >=8 distance 2); a positive number sets the maximum edit distance;
// false or 0 requires exact matches. maxFuzzyTerms: maximum fuzzy candidate terms expanded per
// query term (default 64).
export type QueryOptions = {
  limit?: i64;
  all?: boolean;
  fuzzy?: boolean | i64;
  maxFuzzyTerms?: i64;
};

export type SearchHit = { id: string; score: f64 };

// A matched word's slice [start, end) within a text or snippet, using string indices suitable for
// text.slice(start, end).
export type MatchRange = { start: i64; end: i64 };

// Options for finding match ranges and extracting excerpts around matched terms.
export type ExcerptOptions = {
  tokenizer?: "standard" | "whitespace" | "ngram";
  ngram?: i64;
  stopWords?: string[];
  fuzzy?: boolean | i64;
  maxLength?: i64;
  ellipsis?: string;
};

// An excerpt of a document around its matched terms, with the ranges of matched words inside text.
export type Snippet = { text: string; matches: MatchRange[] };

// Options for rendering HTML-highlighted text.
export type HighlightOptions = {
  tag?: string;
  className?: string;
};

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

const DEFAULT_MAX_FUZZY_TERMS: i64 = 64;

type FuzzyTerm = { term: string; dist: i64 };

// Damerau-Levenshtein (optimal string alignment) edit distance between two strings, stopping early
// and returning maxDist + 1 whenever no alignment can fit within maxDist.
export function editDistance(a: string, b: string, maxDist: i64 = 2): i64 {
  if (a === b) return 0;
  if (maxDist <= 0) return 1;
  const ac = Array.from(a);
  const bc = Array.from(b);
  return editDistanceChars(ac, bc, maxDist);
}

function editDistanceChars(
  a: Ref<string[]>,
  b: Ref<string[]>,
  maxDist: i64,
): i64 {
  const m = a.length as i64;
  const n = b.length as i64;
  const diff = m > n ? m - n : n - m;
  if (diff > maxDist) return maxDist + 1;
  if (m === 0) return n;
  if (n === 0) return m;
  const cap = maxDist + 1;
  let prev2: i64[] = [];
  let prev: i64[] = [];
  let curr: i64[] = [];
  for (let j: i64 = 0; j <= n; j++) {
    prev2.push(cap);
    prev.push(j);
    curr.push(0);
  }
  for (let i: i64 = 1; i <= m; i++) {
    curr[0] = i;
    let rowMin = i;
    const ai = a[(i - 1) as usize].clone();
    for (let j: i64 = 1; j <= n; j++) {
      const bj = b[(j - 1) as usize].clone();
      const cost: i64 = ai === bj ? 0 : 1;
      let best = prev[j as usize] + 1;
      const ins = curr[(j - 1) as usize] + 1;
      if (ins < best) best = ins;
      const sub = prev[(j - 1) as usize] + cost;
      if (sub < best) best = sub;
      if (
        i > 1 &&
        j > 1 &&
        ai === b[(j - 2) as usize] &&
        a[(i - 2) as usize] === bj
      ) {
        const trans = prev2[(j - 2) as usize] + 1;
        if (trans < best) best = trans;
      }
      curr[j as usize] = best;
      if (best < rowMin) rowMin = best;
    }
    if (rowMin > maxDist) return cap;
    const tmp = prev2;
    prev2 = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[n as usize] <= maxDist ? prev[n as usize] : cap;
}

// Maximum edit distance allowed for a term of termLen characters under fuzzy.
function maxEditsFor(termLen: i64, fuzzy: Ref<boolean | i64 | null>): i64 {
  if (fuzzy === null) return 0;
  if (typeof fuzzy === "boolean") {
    if (!fuzzy) return 0;
    if (termLen < 4) return 0;
    if (termLen < 8) return 1;
    return 2;
  }
  return fuzzy > 0 ? fuzzy : 0;
}

// Multiplicative score penalty for a fuzzy match at edit distance dist >= 1.
function fuzzyPenalty(dist: i64): f64 {
  let p = 1.0;
  for (let i: i64 = 0; i < dist; i++) p *= 0.5;
  return p;
}

// Order fuzzy candidates by smallest edit distance first, then lexicographically, keeping at most
// limit entries.
function capFuzzyTerms(terms: FuzzyTerm[], limit: i64): FuzzyTerm[] {
  let out = terms;
  out.sort((x, y) =>
    x.dist !== y.dist
      ? x.dist < y.dist
        ? -1
        : 1
      : x.term < y.term
        ? -1
        : x.term > y.term
          ? 1
          : 0,
  );
  if (limit >= 0) while ((out.length as i64) > limit) out.pop();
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
    const maxFuzzy = options.maxFuzzyTerms ?? DEFAULT_MAX_FUZZY_TERMS;
    const docs = this.#numbers.size as f64;
    const avg = docs > 0.0 ? (this.#total as f64) / docs : 0.0;
    let scores = new Map<usize, f64>();
    let matched = new Map<usize, i64>();
    for (const t of wanted) {
      const slot = this.#slots.get(t);
      const exactDf =
        slot === undefined ? 0 : (this.#lists[slot].length as i64);
      const qChars = Array.from(t);
      const maxEdits = maxEditsFor(qChars.length as i64, options.fuzzy);
      let termExact = new Map<usize, f64>();
      let minExact = 0.0;
      let hasExact = false;
      if (slot !== undefined && exactDf > 0) {
        const idf = idfOf(docs, exactDf);
        for (const p of this.#lists[slot]) {
          const s = this.__bm25(idf, p.tf, this.#lengths[p.doc], avg);
          termExact.set(p.doc, s);
          if (!hasExact || s < minExact) {
            minExact = s;
            hasExact = true;
          }
        }
      }
      let termFuzzyScore = new Map<usize, f64>();
      let termFuzzyDist = new Map<usize, i64>();
      if (maxEdits > 0 && maxFuzzy > 0) {
        let candidates: FuzzyTerm[] = [];
        for (const [cand, cSlot] of this.#slots) {
          if (cand === t || this.#lists[cSlot].length === 0) continue;
          const cChars = Array.from(cand);
          const d = editDistanceChars(qChars, cChars, maxEdits);
          if (d >= 1 && d <= maxEdits) {
            candidates.push({ term: cand.clone(), dist: d });
          }
        }
        const chosen = capFuzzyTerms(candidates, maxFuzzy);
        for (const ft of chosen) {
          const cSlot = this.#slots.get(ft.term);
          if (cSlot === undefined) continue;
          const candDf = this.#lists[cSlot].length as i64;
          if (candDf === 0) continue;
          const effDf = exactDf > candDf ? exactDf : candDf;
          const idf = idfOf(docs, effDf);
          const penalty = fuzzyPenalty(ft.dist);
          for (const p of this.#lists[cSlot]) {
            if (termExact.has(p.doc)) continue;
            const s =
              this.__bm25(idf, p.tf, this.#lengths[p.doc], avg) * penalty;
            const prevDist = termFuzzyDist.get(p.doc);
            const prevScore = termFuzzyScore.get(p.doc) ?? 0.0;
            if (
              prevDist === undefined ||
              ft.dist < prevDist ||
              (ft.dist === prevDist && s > prevScore)
            ) {
              termFuzzyDist.set(p.doc, ft.dist);
              termFuzzyScore.set(p.doc, s);
            }
          }
        }
        if (hasExact && termFuzzyScore.size > 0) {
          let maxFuzzyScore = 0.0;
          for (const [_, s] of termFuzzyScore) {
            if (s > maxFuzzyScore) maxFuzzyScore = s;
          }
          if (maxFuzzyScore >= minExact && maxFuzzyScore > 0.0) {
            const scale = (minExact * 0.9) / maxFuzzyScore;
            let scaled = new Map<usize, f64>();
            for (const [doc, s] of termFuzzyScore) {
              scaled.set(doc, s * scale);
            }
            termFuzzyScore = scaled;
          }
        }
      }
      if (termExact.size === 0 && termFuzzyScore.size === 0) {
        if (all) return [];
        continue;
      }
      for (const [doc, s] of termExact) {
        scores.set(doc, (scores.get(doc) ?? 0.0) + s);
        matched.set(doc, (matched.get(doc) ?? 0) + 1);
      }
      for (const [doc, s] of termFuzzyScore) {
        scores.set(doc, (scores.get(doc) ?? 0.0) + s);
        matched.set(doc, (matched.get(doc) ?? 0) + 1);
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
    if (!this.#built(tx)) {
      tx.put(this.#prefix + "m", this.#settings);
      tx.put(this.#prefix + "vf", "1");
    } else {
      this.#ensureVocab(tx);
    }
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
      const vk = this.#vocab(t);
      const prevDf = parseInt(stored(tx, vk)) ?? 0;
      tx.put(vk, String(prevDf + 1));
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
    this.#ensureVocab(tx);
    const cut = record.indexOf(SEP);
    const length = parseInt(record.slice(0, cut)) ?? 0;
    for (const t of unpack(record.slice(cut + 1))) {
      tx.delete(this.#term(t) + id);
      const vk = this.#vocab(t);
      const prevDf = parseInt(stored(tx, vk)) ?? 0;
      if (prevDf <= 1) tx.delete(vk);
      else tx.put(vk, String(prevDf - 1));
    }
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
    const maxFuzzy = options.maxFuzzyTerms ?? DEFAULT_MAX_FUZZY_TERMS;
    const n = this.#counts(tx);
    const docs = n[0] as f64;
    const avg = docs > 0.0 ? (n[1] as f64) / docs : 0.0;
    let scores = new Map<string, f64>();
    let matched = new Map<string, i64>();
    for (const t of wanted) {
      const prefix = this.#term(t);
      const postings = tx.range({ prefix: prefix.clone() });
      const exactDf = postings.length as i64;
      const qChars = Array.from(t);
      const maxEdits = maxEditsFor(qChars.length as i64, options.fuzzy);
      let termExact = new Map<string, f64>();
      let minExact = 0.0;
      let hasExact = false;
      if (exactDf > 0) {
        const idf = idfOf(docs, exactDf);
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
          termExact.set(id.clone(), s);
          if (!hasExact || s < minExact) {
            minExact = s;
            hasExact = true;
          }
        }
      }
      let termFuzzyScore = new Map<string, f64>();
      let termFuzzyDist = new Map<string, i64>();
      if (maxEdits > 0 && maxFuzzy > 0) {
        let candidates: FuzzyTerm[] = [];
        if (tx.has(this.#prefix + "vf")) {
          const vocabPrefix = this.#prefix + "v" + SEP;
          const vocabEntries = tx.range({ prefix: vocabPrefix.clone() });
          let byDistCount = new Map<i64, i64>();
          for (const entry of vocabEntries) {
            if ((byDistCount.get(1) ?? 0) >= maxFuzzy) break;
            const key = entry.key.clone();
            if (typeof key !== "string") continue;
            const cand = key.slice(vocabPrefix.length as i64);
            if (cand === t) continue;
            const cChars = Array.from(cand);
            const d = editDistanceChars(qChars, cChars, maxEdits);
            if (d >= 1 && d <= maxEdits) {
              const seenForDist = byDistCount.get(d) ?? 0;
              if (seenForDist < maxFuzzy) {
                byDistCount.set(d, seenForDist + 1);
                candidates.push({ term: cand, dist: d });
              }
            }
          }
        } else if (n[1] > 0) {
          const termPrefix = this.#prefix + "t" + SEP;
          const allPostings = tx.range({ prefix: termPrefix.clone() });
          let seen = new Set<string>();
          for (const entry of allPostings) {
            const key = entry.key.clone();
            if (typeof key !== "string") continue;
            const cand = unpackLeadingPart(key.slice(termPrefix.length as i64));
            if (cand === "" || cand === t || seen.has(cand)) continue;
            seen.add(cand.clone());
            const cChars = Array.from(cand);
            const d = editDistanceChars(qChars, cChars, maxEdits);
            if (d >= 1 && d <= maxEdits) {
              candidates.push({ term: cand, dist: d });
            }
          }
        }
        const chosen = capFuzzyTerms(candidates, maxFuzzy);
        for (const ft of chosen) {
          const cPrefix = this.#term(ft.term);
          const cPostings = tx.range({ prefix: cPrefix.clone() });
          const candDf = cPostings.length as i64;
          if (candDf === 0) continue;
          const effDf = exactDf > candDf ? exactDf : candDf;
          const idf = idfOf(docs, effDf);
          const penalty = fuzzyPenalty(ft.dist);
          for (const p of cPostings) {
            const key = p.key.clone();
            const value = p.value.clone();
            if (typeof key !== "string" || typeof value !== "string") continue;
            const id = key.slice(cPrefix.length as i64);
            if (termExact.has(id)) continue;
            const fields = value.split(" ");
            const s =
              this.#shape.__bm25(
                idf,
                parseInt(fields[0]) ?? 0,
                parseInt(fields[1]) ?? 0,
                avg,
              ) * penalty;
            const prevDist = termFuzzyDist.get(id);
            const prevScore = termFuzzyScore.get(id) ?? 0.0;
            if (
              prevDist === undefined ||
              ft.dist < prevDist ||
              (ft.dist === prevDist && s > prevScore)
            ) {
              termFuzzyDist.set(id.clone(), ft.dist);
              termFuzzyScore.set(id.clone(), s);
            }
          }
        }
        if (hasExact && termFuzzyScore.size > 0) {
          let maxFuzzyScore = 0.0;
          for (const [_, s] of termFuzzyScore) {
            if (s > maxFuzzyScore) maxFuzzyScore = s;
          }
          if (maxFuzzyScore >= minExact && maxFuzzyScore > 0.0) {
            const scale = (minExact * 0.9) / maxFuzzyScore;
            let scaled = new Map<string, f64>();
            for (const [id, s] of termFuzzyScore) {
              scaled.set(id.clone(), s * scale);
            }
            termFuzzyScore = scaled;
          }
        }
      }
      if (termExact.size === 0 && termFuzzyScore.size === 0) {
        if (all) return [];
        continue;
      }
      for (const [id, s] of termExact) {
        scores.set(id.clone(), (scores.get(id) ?? 0.0) + s);
        matched.set(id.clone(), (matched.get(id) ?? 0) + 1);
      }
      for (const [id, s] of termFuzzyScore) {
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

  // Vocabulary entry holding a live term's document frequency.
  #vocab(this: Ref<this>, t: string): string {
    return this.#prefix + "v" + SEP + t;
  }

  // Backfills vocabulary counts once for a pre-existing index that has no vf marker yet.
  #ensureVocab(this: Ref<this>, tx: Mut<KvTx>): void throws IoError {
    if (tx.has(this.#prefix + "vf")) return;
    const termPrefix = this.#prefix + "t" + SEP;
    let df = new Map<string, i64>();
    for (const entry of tx.range({ prefix: termPrefix.clone() })) {
      const key = entry.key.clone();
      if (typeof key !== "string") continue;
      const term = unpackLeadingPart(key.slice(termPrefix.length as i64));
      if (term === "") continue;
      df.set(term.clone(), (df.get(term) ?? 0) + 1);
    }
    for (const [term, count] of df) {
      tx.put(this.#vocab(term), String(count));
    }
    tx.put(this.#prefix + "vf", "1");
  }
}

// Reads the first length-prefixed part from a posting key suffix "<len><SEP><term><SEP><id>".
function unpackLeadingPart(rest: string): string {
  const j = rest.indexOf(SEP);
  if (j < 0) return "";
  const n = parseInt(rest.slice(0, j)) ?? 0;
  return rest.slice(j + 1, j + 1 + n);
}

type WordSpan = { norm: string; start: i64; end: i64 };

function wordSpans(
  text: string,
  kind: string,
  stop: Ref<Set<string>>,
): WordSpan[] {
  let out: WordSpan[] = [];
  if (kind === "whitespace") {
    for (const m of text.matchAll(/\S+/gu)) {
      const w = m[0].clone();
      if (stop.has(w)) continue;
      const start = m.index as i64;
      out.push({ norm: w, start, end: start + (m[0].length as i64) });
    }
  } else {
    for (const m of text.matchAll(/[\p{L}\p{M}\p{N}]+/gu)) {
      const w = m[0].toLowerCase();
      if (stop.has(w)) continue;
      const start = m.index as i64;
      out.push({ norm: w, start, end: start + (m[0].length as i64) });
    }
  }
  return out;
}

function wordMatchesTerm(
  word: string,
  kind: string,
  ngram: i64,
  queryTerm: string,
  qChars: Ref<string[]>,
  maxEdits: i64,
): boolean {
  if (kind !== "ngram") {
    if (word === queryTerm) return true;
    if (maxEdits <= 0) return false;
    const wChars = Array.from(word);
    return editDistanceChars(qChars, wChars, maxEdits) <= maxEdits;
  }
  const wChars = Array.from(word);
  if ((wChars.length as i64) <= ngram) {
    if (word === queryTerm) return true;
    if (maxEdits <= 0) return false;
    return editDistanceChars(qChars, wChars, maxEdits) <= maxEdits;
  }
  for (let i: i64 = 0; i + ngram <= (wChars.length as i64); i++) {
    const gram = wChars.slice(i, i + ngram).join("");
    if (gram === queryTerm) return true;
    if (maxEdits > 0) {
      const gChars = Array.from(gram);
      if (editDistanceChars(qChars, gChars, maxEdits) <= maxEdits) return true;
    }
  }
  return false;
}

// The [start, end) ranges in text of every word matching query, in order. Supports exact and fuzzy
// matching according to options.
export function matchRanges(
  text: string,
  query: string,
  options: ExcerptOptions = {},
): MatchRange[] {
  const kind = options.tokenizer ?? "standard";
  const n = options.ngram ?? 3;
  assert(
    n >= 1,
    `an ngram tokenizer needs grams of at least 1 character, not ${n}`,
  );
  let stop = new Set<string>();
  const given = options.stopWords;
  if (given !== null) for (const w of given) stop.add(w.clone());
  const wanted = uniqueTerms(terms(query, kind, n, stop));
  if (wanted.length === 0) return [];
  let qCharList: string[][] = [];
  let qEdits: i64[] = [];
  for (const qt of wanted) {
    const chars = Array.from(qt);
    qEdits.push(maxEditsFor(chars.length as i64, options.fuzzy));
    qCharList.push(chars);
  }
  const spans = wordSpans(text, kind, stop);
  let ranges: MatchRange[] = [];
  for (const span of spans) {
    let hit = false;
    for (let i: usize = 0; i < wanted.length; i++) {
      if (
        wordMatchesTerm(span.norm, kind, n, wanted[i], qCharList[i], qEdits[i])
      ) {
        hit = true;
        break;
      }
    }
    if (hit) ranges.push({ start: span.start, end: span.end });
  }
  return ranges;
}

function isSpaceChar(ch: string): boolean {
  return ch === " " || ch === "\t" || ch === "\n" || ch === "\r";
}

// Extracts an excerpt of text centered around the densest cluster of matched words, along with the
// exact [start, end) ranges of those matched words within the returned snippet text.
export function excerpt(
  text: string,
  query: string,
  options: ExcerptOptions = {},
): Snippet {
  const len = text.length as i64;
  const maxLen = options.maxLength ?? 160;
  const ellipsis = options.ellipsis ?? "...";
  const allMatches = matchRanges(text, query, options);
  if (maxLen <= 0 || len <= maxLen) {
    return { text: text.clone(), matches: allMatches };
  }
  let winStart: i64 = 0;
  let winEnd: i64 = maxLen;
  if (allMatches.length === 0) {
    const half = maxLen / 2;
    let cut = winEnd;
    while (cut > half && !isSpaceChar(text.slice(cut - 1, cut))) cut -= 1;
    if (cut > half) {
      while (cut > 0 && isSpaceChar(text.slice(cut - 1, cut))) cut -= 1;
      if (cut > 0) winEnd = cut;
    }
  } else {
    let bestI: usize = 0;
    let bestJ: usize = 0;
    let bestCount: i64 = 0;
    for (let i: usize = 0; i < allMatches.length; i++) {
      let j: usize = i;
      while (
        j + 1 < allMatches.length &&
        allMatches[j + 1].end - allMatches[i].start <= maxLen
      ) {
        j += 1;
      }
      const count = (j - i + 1) as i64;
      if (count > bestCount) {
        bestCount = count;
        bestI = i;
        bestJ = j;
      }
    }
    const clusterStart = allMatches[bestI].start;
    const clusterEnd = allMatches[bestJ].end;
    const clusterLen = clusterEnd - clusterStart;
    if (clusterLen >= maxLen) {
      winStart = clusterStart;
      winEnd = bestI === bestJ ? clusterEnd : clusterStart + maxLen;
    } else {
      const pad = (maxLen - clusterLen) / 2;
      winStart = clusterStart - pad;
      winEnd = winStart + maxLen;
      if (winStart < 0) {
        winStart = 0;
        winEnd = maxLen;
      }
      if (winEnd > len) {
        winEnd = len;
        winStart = len - maxLen;
        if (winStart < 0) winStart = 0;
      }
      // Snap start forward to a word boundary when trimming the beginning.
      if (winStart > 0 && winStart < clusterStart) {
        let s = winStart;
        while (s < clusterStart && !isSpaceChar(text.slice(s, s + 1))) s += 1;
        while (s < clusterStart && isSpaceChar(text.slice(s, s + 1))) s += 1;
        if (s <= clusterStart) winStart = s;
      }
      // Snap end backward to a word boundary when trimming the end.
      if (winEnd < len && winEnd > clusterEnd) {
        let e = winEnd;
        while (e > clusterEnd && !isSpaceChar(text.slice(e - 1, e))) e -= 1;
        while (e > clusterEnd && isSpaceChar(text.slice(e - 1, e))) e -= 1;
        if (e >= clusterEnd) winEnd = e;
      }
    }
  }
  const lead = winStart > 0 ? ellipsis.clone() : "";
  const trail = winEnd < len ? ellipsis.clone() : "";
  const snipText = lead + text.slice(winStart, winEnd) + trail;
  const offset = (lead.length as i64) - winStart;
  let outMatches: MatchRange[] = [];
  for (const m of allMatches) {
    if (m.start >= winStart && m.end <= winEnd) {
      outMatches.push({ start: m.start + offset, end: m.end + offset });
    }
  }
  return { text: snipText, matches: outMatches };
}

function escapeHtml(s: string): string {
  return s
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

// Renders text as HTML with each matched range wrapped in <mark>...</mark> (or options.tag).
// Every character of text (both outside and inside highlight tags) is HTML-escaped to prevent XSS.
export function highlightHtml(
  text: string,
  matches: Ref<MatchRange[]>,
  options: HighlightOptions = {},
): string {
  const tag = options.tag ?? "mark";
  assert(
    /^[a-zA-Z][a-zA-Z0-9-]*$/.test(tag),
    `highlight tag must be a valid HTML tag name, not ${tag}`,
  );
  const cls = options.className;
  const openTag =
    cls !== null && cls.length > 0
      ? `<${tag} class="${escapeHtml(cls)}">`
      : `<${tag}>`;
  const closeTag = `</${tag}>`;
  const len = text.length as i64;
  if (matches.length === 0) return escapeHtml(text);
  let sorted: MatchRange[] = [];
  for (const r of matches) {
    const s = r.start < 0 ? 0 : r.start;
    const e = r.end > len ? len : r.end;
    if (s >= e) continue;
    sorted.push({ start: s, end: e });
  }
  if (sorted.length === 0) return escapeHtml(text);
  sorted.sort((a, b) =>
    a.start !== b.start
      ? a.start < b.start
        ? -1
        : 1
      : a.end < b.end
        ? -1
        : a.end > b.end
          ? 1
          : 0,
  );
  let merged: MatchRange[] = [];
  for (const r of sorted) {
    if (merged.length === 0) {
      merged.push({ start: r.start, end: r.end });
    } else {
      const last = merged.length - 1;
      if (r.start <= merged[last].end) {
        if (r.end > merged[last].end) merged[last].end = r.end;
      } else {
        merged.push({ start: r.start, end: r.end });
      }
    }
  }
  let out = "";
  let pos: i64 = 0;
  for (const r of merged) {
    if (r.start > pos) out += escapeHtml(text.slice(pos, r.start));
    out += openTag + escapeHtml(text.slice(r.start, r.end)) + closeTag;
    pos = r.end;
  }
  if (pos < len) out += escapeHtml(text.slice(pos, len));
  return out;
}
