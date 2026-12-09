// Full-text search in memory, imported as std:search: an inverted index from each term to the
// documents holding it, ranked by BM25 as Lucene scores it, and changed one document at a time.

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
export const ENGLISH_STOP_WORDS: string[] = ["a", "an", "and", "are", "as", "at", "be", "but", "by", "for", "if", "in", "into", "is", "it", "no", "not", "of", "on", "or", "such", "that", "the", "their", "then", "there", "these", "they", "this", "to", "was", "will", "with"];

type Posting = { doc: usize; tf: i64 };

// The terms of text, in order and repeated as often as they occur, as an index built with these
// options sees them.
export function tokenize(text: string, options: SearchOptions = {}): string[] {
  const kind = options.tokenizer ?? "standard";
  const n = options.ngram ?? 3;
  assert(n >= 1, `an ngram tokenizer needs grams of at least 1 character, not ${n}`);
  let stop = new Set<string>();
  const given = options.stopWords;
  if (given !== null) for (const w of given) stop.add(w.clone());
  return terms(text, kind, n, stop);
}

function terms(text: string, kind: string, n: i64, stop: Ref<Set<string>>): string[] {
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
    if (chars.length as i64 <= n) {
      out.push(w.clone());
      continue;
    }
    for (let i: i64 = 0; i + n <= (chars.length as i64); i++) out.push(chars.slice(i, i + n).join(""));
  }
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
    assert(this.#ngram >= 1, `an ngram tokenizer needs grams of at least 1 character, not ${this.#ngram}`);
    assert(this.#k1 >= 0.0, `BM25's k1 can't be negative, not ${this.#k1}`);
    assert(this.#b >= 0.0 && this.#b <= 1.0, `BM25's b is between 0 and 1, not ${this.#b}`);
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
  search(this: Ref<this>, query: string, options: QueryOptions = {}): SearchHit[] {
    let wanted: string[] = [];
    let seen = new Set<string>();
    for (const t of this.tokenize(query)) {
      if (seen.has(t)) continue;
      seen.add(t.clone());
      wanted.push(t.clone());
    }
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
      const idf = Math.log(1.0 + (docs - (df as f64) + 0.5) / ((df as f64) + 0.5));
      for (const p of this.#lists[slot]) {
        const tf = p.tf as f64;
        const norm = avg > 0.0 ? 1.0 - this.#b + this.#b * (this.#lengths[p.doc] as f64) / avg : 1.0;
        const s = idf * tf * (this.#k1 + 1.0) / (tf + this.#k1 * norm);
        scores.set(p.doc, (scores.get(p.doc) ?? 0.0) + s);
        matched.set(p.doc, (matched.get(p.doc) ?? 0) + 1);
      }
    }
    let hits: SearchHit[] = [];
    for (const [doc, score] of scores) {
      if (all && (matched.get(doc) ?? 0) !== (wanted.length as i64)) continue;
      hits.push({ id: this.#ids[doc].clone(), score });
    }
    hits.sort((x, y) => x.score !== y.score ? (y.score > x.score ? 1 : -1) : (x.id < y.id ? -1 : x.id > y.id ? 1 : 0));
    const limit = options.limit ?? 10;
    if (limit > 0) while ((hits.length as i64) > limit) hits.pop();
    return hits;
  }
}
