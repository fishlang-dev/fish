// std:search: full-text search ranked by BM25, in memory or kept in a std:kv store.
// case: search_rank
// Documents rank by BM25 with Lucene's idf; all requires every term, and limit keeps the best.
// expect: 3 b=1.083 a=0.860
// expect: b=1.083
// expect: 0 0
import { SearchIndex, type SearchHit } from "std:search";

function show(hits: Ref<SearchHit[]>): string {
  let out: string[] = [];
  for (const h of hits) out.push(h.id + "=" + h.score.toFixed(3));
  return out.join(" ");
}

function main(): void {
  let index = new SearchIndex();
  index.add("a", "The quick brown fox jumps over the lazy dog");
  index.add("b", "A quick brown dog outpaces a quick fox");
  index.add("c", "Lorem ipsum dolor sit amet");
  console.log(index.size, show(index.search("quick fox")));
  console.log(show(index.search("Quick, FOX!", { all: true, limit: 1 })));
  console.log(index.search("lorem cat", { all: true }).length, index.search("  ").length);
}
// case: search_update
// Adding an id again replaces its document, and removing one takes it out of every term it held.
// expect: c=0.606 a=0.411
// expect: 0
// expect: true false 2 false
// expect: c=0.851 b=0.584
// expect: d=0.800 b=0.364
import { SearchIndex, type SearchHit } from "std:search";

function show(hits: Ref<SearchHit[]>): string {
  let out: string[] = [];
  for (const h of hits) out.push(h.id + "=" + h.score.toFixed(3));
  return out.join(" ");
}

function main(): void {
  let index = new SearchIndex();
  index.add("a", "The quick brown fox jumps over the lazy dog");
  index.add("b", "A quick brown dog outpaces a quick fox");
  index.add("c", "Lorem ipsum dolor sit amet");
  index.add("c", "a lazy cat");
  console.log(show(index.search("lazy")));
  console.log(index.search("lorem").length);
  console.log(index.remove("a"), index.remove("a"), index.size, index.has("a"));
  console.log(show(index.search("lazy fox")));
  index.add("d", "fox fox fox");
  console.log(show(index.search("fox")));
}
// case: search_tokenizers
// The standard tokenizer keeps letters and digits lowercased, whitespace keeps case and
// punctuation, ngram cuts words into grams; stop words leave documents and queries alike.
// expect: héllo world naïve café 42x
// expect: Foo-bar baz Qux
// expect: sear earc arch rchi chin hing fun
// expect: y=0.854 x=0.843
// expect: 0
import { ENGLISH_STOP_WORDS, SearchIndex, type SearchHit, tokenize } from "std:search";

function show(hits: Ref<SearchHit[]>): string {
  let out: string[] = [];
  for (const h of hits) out.push(h.id + "=" + h.score.toFixed(3));
  return out.join(" ");
}

function main(): void {
  console.log(tokenize("Héllo, World! naïve café 42x").join(" "));
  console.log(tokenize("Foo-bar  baz\tQux", { tokenizer: "whitespace" }).join(" "));
  console.log(tokenize("Searching is fun", { tokenizer: "ngram", ngram: 4, stopWords: ENGLISH_STOP_WORDS.clone() }).join(" "));
  let grams = new SearchIndex({ tokenizer: "ngram", stopWords: ["the"] });
  grams.add("x", "the international space station");
  grams.add("y", "national parks");
  console.log(show(grams.search("nation")));
  console.log(grams.search("the").length);
}
// case: search_incremental
// An index changed by thousands of adds and removes ranks as one built fresh from what is left.
// expect: 40 0
import { SearchIndex, type SearchHit } from "std:search";

const WORDS = ["alpha", "beta", "gamma", "delta", "eps", "zeta", "eta", "theta", "iota", "kappa"];

class Rng {
  seed: i64 = 12345;

  next(this: Mut<this>, n: i64): i64 {
    this.seed = (this.seed * 1103515245 + 12345) % 2147483648;
    return this.seed % n;
  }
}

function sentence(r: Mut<Rng>): string {
  let ws: string[] = [];
  const len = 1 + r.next(12);
  for (let i = 0; i < len; i++) ws.push(WORDS[r.next(10) as usize].clone());
  return ws.join(" ");
}

function show(hits: Ref<SearchHit[]>): string {
  let out: string[] = [];
  for (const h of hits) out.push(h.id + "=" + h.score.toFixed(9));
  return out.join(" ");
}

function main(): void {
  let r = new Rng();
  let index = new SearchIndex();
  let model = new Map<string, string>();
  let bad = 0;
  for (let step = 0; step < 3000; step++) {
    const id = "d" + String(r.next(60));
    if (r.next(3) === 0) {
      if (index.remove(id) !== model.has(id)) bad += 1;
      model.delete(id);
    } else {
      const text = sentence(r);
      index.add(id, text.clone());
      model.set(id, text);
    }
    if (step % 50 === 0) {
      let fresh = new SearchIndex();
      for (const [k, v] of model) fresh.add(k.clone(), v.clone());
      const q = sentence(r);
      const all = r.next(2) === 0;
      if (show(index.search(q, { all, limit: 0 })) !== show(fresh.search(q, { all, limit: 0 }))) bad += 1;
      if (index.size !== fresh.size) bad += 1;
    }
  }
  console.log(index.size, bad);
}
// case: search_bad_options
// Options out of range panic when the index is made.
// panic: BM25's b is between 0 and 1, not 2
import { SearchIndex } from "std:search";

function main(): void {
  const index = new SearchIndex({ b: 2.0 });
  console.log(index.size);
}
// case: search_kv
// An index kept in a std:kv store ranks as the in-memory one does, is there after the store is
// opened again, and keeps nothing a transaction that throws added.
// expect: 3 b=1.083 a=0.860
// expect: 3 b=1.083 a=0.860
// expect: b=1.083
// expect: rolled back: no
// expect: 2 false true
// expect: c=0.851 b=0.584
// expect: 0 0
import { KvSearchIndex, SearchIndex, type SearchHit } from "std:search";
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

class Refused {
  constructor(public reason: string) {}
}

function show(hits: Ref<SearchHit[]>): string {
  let out: string[] = [];
  for (const h of hits) out.push(h.id + "=" + h.score.toFixed(3));
  return out.join(" ");
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-search-"));
  const path = join(dir, "store");
  let memory = new SearchIndex();
  memory.add("a", "The quick brown fox jumps over the lazy dog");
  memory.add("b", "A quick brown dog outpaces a quick fox");
  memory.add("c", "Lorem ipsum dolor sit amet");
  console.log(memory.size, show(memory.search("quick fox")));
  const index = new KvSearchIndex("docs");
  {
    using store = KvStore.open(path);
    store.update((tx) => {
      index.add(tx, "a", "The quick brown fox jumps over the lazy dog");
      index.add(tx, "b", "A quick brown dog outpaces a quick fox");
      index.add(tx, "c", "Lorem ipsum dolor sit amet");
    });
  }
  using store = KvStore.open(path);
  console.log(store.view((tx) => index.size(tx)), store.view((tx) => show(index.search(tx, "quick fox"))));
  console.log(store.view((tx) => show(index.search(tx, "Quick, FOX!", { all: true, limit: 1 }))));
  try {
    store.update((tx) => {
      index.remove(tx, "b");
      index.add(tx, "d", "quick quick quick");
      throw new Refused("no");
    });
  } catch (e) {
    if (e instanceof Refused) console.log("rolled back:", e.reason);
  }
  store.update((tx) => {
    index.remove(tx, "a");
    index.add(tx, "c", "a lazy cat");
  });
  console.log(store.view((tx) => index.size(tx)), store.view((tx) => index.has(tx, "a")), store.view((tx) => index.has(tx, "b")));
  console.log(store.view((tx) => show(index.search(tx, "lazy fox"))));
  console.log(store.view((tx) => index.search(tx, "lorem").length), store.view((tx) => index.search(tx, "lorem cat", { all: true }).length));
  rmSync(dir, { recursive: true });
}
// case: search_kv_incremental
// A stored index changed by many adds and removes in many transactions, across reopenings, ranks
// as an in-memory index given the same changes.
// expect: 0
import { KvSearchIndex, SearchIndex, type SearchHit } from "std:search";
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const WORDS = ["alpha", "beta", "gamma", "delta", "eps", "zeta", "eta", "theta", "iota", "kappa"];

class Rng {
  seed: i64 = 777;

  next(this: Mut<this>, n: i64): i64 {
    this.seed = (this.seed * 1103515245 + 12345) % 2147483648;
    return this.seed % n;
  }
}

function sentence(r: Mut<Rng>): string {
  let ws: string[] = [];
  const len = 1 + r.next(12);
  for (let i = 0; i < len; i++) ws.push(WORDS[r.next(10) as usize].clone());
  return ws.join(" ");
}

function show(hits: Ref<SearchHit[]>): string {
  let out: string[] = [];
  for (const h of hits) out.push(h.id + "=" + h.score.toFixed(9));
  return out.join(" ");
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-search-"));
  const path = join(dir, "store");
  let r = new Rng();
  let memory = new SearchIndex({ stopWords: ["eta"] });
  const index = new KvSearchIndex("words", { stopWords: ["eta"] });
  let bad = 0;
  for (let round = 0; round < 10; round++) {
    using store = KvStore.open(path, { checkpointPages: 20 });
    for (let batch = 0; batch < 10; batch++) {
      let ops: string[] = [];
      for (let k = 0; k < 5; k++) {
        const id = "d" + String(r.next(30));
        if (r.next(3) === 0) {
          memory.remove(id);
          ops.push(id);
        } else {
          const text = sentence(r);
          memory.add(id, text.clone());
          ops.push(id + " " + text);
        }
      }
      store.update((tx) => {
        for (const op of ops) {
          const space = op.indexOf(" ");
          if (space < 0) index.remove(tx, op);
          else index.add(tx, op.slice(0, space), op.slice(space + 1));
        }
      });
      const q = sentence(r);
      const all = r.next(2) === 0;
      if (show(memory.search(q, { all, limit: 0 })) !== store.view((tx) => show(index.search(tx, q, { all, limit: 0 })))) bad += 1;
      if (memory.size !== store.view((tx) => index.size(tx))) bad += 1;
      for (let d = 0; d < 30; d++) {
        const id = "d" + String(d);
        if (memory.has(id) !== store.view((tx) => index.has(tx, id))) bad += 1;
      }
    }
  }
  console.log(bad);
  rmSync(dir, { recursive: true });
}
// case: search_kv_settings
// A stored index opened with another tokenizer than it was built with panics rather than mixing
// terms of two kinds.
// panic: this search index was built with another tokenizer, ngram or stop words
import { KvSearchIndex } from "std:search";
import { KvStore } from "std:kv";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function main(): void throws IoError {
  using store = KvStore.open(join(mkdtempSync(join(tmpdir(), "fish-search-")), "store"));
  store.update((tx) => new KvSearchIndex("docs").add(tx, "a", "some words"));
  const grams = new KvSearchIndex("docs", { tokenizer: "ngram" });
  console.log(store.view((tx) => grams.search(tx, "words").length));
}
