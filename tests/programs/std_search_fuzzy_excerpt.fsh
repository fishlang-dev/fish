// std:search: fuzzy edit-distance matching, candidate capping, match excerpts, and HTML-safe highlighting.
// case: search_fuzzy_basic
// Edit distance handles substitutions, insertions, deletions, transpositions, and early cutoff;
// fuzzy: true keeps short words (<4) exact, allows 1 edit for 4..7 chars, and 2 edits for >=8.
// expect: 0 1 1 1 1 2 3 1
// expect: 0 1
// expect: 1 0
// expect: 1 1 0
// expect: 1 1 0
import { SearchIndex, editDistance } from "std:search";

function main(): void {
  console.log(
    editDistance("search", "search", 2),
    editDistance("search", "searcx", 2),
    editDistance("search", "searchs", 2),
    editDistance("search", "searc", 2),
    editDistance("search", "serach", 2),
    editDistance("algorithm", "algorthim", 2),
    editDistance("abcdef", "zzzzzz", 2),
    editDistance("café", "cafe", 1),
  );
  let idx = new SearchIndex();
  idx.add("short", "the red fox jumped over a cat");
  idx.add("mid", "quick brown searching engine");
  idx.add("long", "deterministic algorithm implementation");
  // Length < 4 stays exact under fuzzy: true, but fuzzy: 1 explicitly allows 1 edit.
  console.log(
    idx.search("car", { fuzzy: true }).length,
    idx.search("car", { fuzzy: 1 }).length,
  );
  // Length 4..7 allows 1 edit (transposition) under fuzzy: true, rejects 2 edits.
  console.log(
    idx.search("quikc", { fuzzy: true }).length,
    idx.search("quzzz", { fuzzy: true }).length,
  );
  // Length >= 8 allows up to 2 edits under fuzzy: true, rejects 3 edits.
  console.log(
    idx.search("algoritm", { fuzzy: true }).length,
    idx.search("algortihms", { fuzzy: true }).length,
    idx.search("algzzzzzz", { fuzzy: true }).length,
  );
  // all: true requires every query term to match (exact or fuzzy).
  console.log(
    idx.search("quikc brown", { all: true, fuzzy: true }).length,
    idx.search("quick brwon", { all: true, fuzzy: true }).length,
    idx.search("quikc missing", { all: true, fuzzy: true }).length,
  );
}
// case: search_fuzzy_exact_outranks
// Exact matches always rank strictly above fuzzy matches even when a fuzzy document has higher
// term frequency and a rarer term; distance-1 fuzzy matches outrank distance-2 matches.
// expect: exact2 exact1 fuzzy1 fuzzy2
// expect: true true true
// expect: 1
import { SearchIndex, type SearchHit } from "std:search";

function ids(hits: Ref<SearchHit[]>): string {
  let out: string[] = [];
  for (const h of hits) out.push(h.id.clone());
  return out.join(" ");
}

function main(): void {
  let idx = new SearchIndex();
  // Common exact term in long docs vs rare typo term repeated many times in a tiny doc.
  idx.add("exact1", "the algorithm is described in this longer document with extra filler words");
  idx.add("exact2", "another longer document mentioning algorithm once among several filler words");
  idx.add("fuzzy1", "algoritm algoritm algoritm algoritm algoritm");
  idx.add("fuzzy2", "algortihms algortihms algortihms algortihms");
  idx.add("noise1", "unrelated filler text about gardens");
  idx.add("noise2", "more unrelated filler text about oceans");
  const hits = idx.search("algorithm", { fuzzy: true, limit: 0 });
  console.log(ids(hits));
  console.log(
    hits[0].score > hits[2].score,
    hits[1].score > hits[2].score,
    hits[2].score > hits[3].score,
  );
  // A document holding both exact and fuzzy forms still counts the query term once for all: true.
  let dup = new SearchIndex();
  dup.add("both", "search serach");
  console.log(dup.search("search serach", { all: true, fuzzy: true }).length);
}
// case: search_fuzzy_cap
// maxFuzzyTerms caps how many fuzzy candidate terms are expanded per query term.
// expect: 5 12 64 0
import { SearchIndex } from "std:search";

function main(): void {
  let idx = new SearchIndex();
  const letters = "bcdefghijklmnopqrstuvwxyz";
  let n: i64 = 0;
  // Create 100 distinct terms at edit distance 1 from "aaaa".
  for (let pos: i64 = 0; pos < 4; pos++) {
    for (let i: i64 = 0; i < (letters.length as i64); i++) {
      const ch = letters.slice(i, i + 1);
      const term =
        "aaaa".slice(0, pos) + ch + "aaaa".slice(pos + 1, 4);
      idx.add("d" + String(n), term);
      n += 1;
    }
  }
  console.log(
    idx.search("aaaa", { fuzzy: true, maxFuzzyTerms: 5, limit: 0 }).length,
    idx.search("aaaa", { fuzzy: true, maxFuzzyTerms: 12, limit: 0 }).length,
    idx.search("aaaa", { fuzzy: true, limit: 0 }).length,
    idx.search("aaaa", { fuzzy: true, maxFuzzyTerms: 0, limit: 0 }).length,
  );
}
// case: search_fuzzy_kv
// KvSearchIndex matches SearchIndex on fuzzy queries, exact-over-fuzzy ranking, maxFuzzyTerms,
// reopenings, and removals.
// expect: true true true true true
// expect: 0
import { KvSearchIndex, SearchIndex, type SearchHit } from "std:search";
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function show(hits: Ref<SearchHit[]>): string {
  let out: string[] = [];
  for (const h of hits) out.push(h.id + "=" + h.score.toFixed(9));
  return out.join(" ");
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-search-fuzzy-"));
  const path = join(dir, "store");
  let mem = new SearchIndex();
  const kv = new KvSearchIndex("docs");
  const docs: string[][] = [
    ["exact1", "the algorithm is described in this longer document with extra filler words"],
    ["exact2", "another longer document mentioning algorithm once among several filler words"],
    ["fuzzy1", "algoritm algoritm algoritm algoritm algoritm"],
    ["fuzzy2", "algortihms algortihms algortihms algortihms"],
    ["short", "red fox and lazy cat"],
    ["cap1", "baaa"],
    ["cap2", "caaa"],
    ["cap3", "daaa"],
    ["cap4", "eaaa"],
    ["cap5", "faaa"],
    ["cap6", "gaaa"],
  ];
  for (const d of docs) mem.add(d[0].clone(), d[1].clone());
  {
    using store = KvStore.open(path);
    store.update((tx) => {
      for (const d of docs) kv.add(tx, d[0].clone(), d[1].clone());
    });
  }
  using store = KvStore.open(path);
  const q1 = show(mem.search("algorithm", { fuzzy: true, limit: 0 })) ===
    store.view((tx) => show(kv.search(tx, "algorithm", { fuzzy: true, limit: 0 })));
  const q2 = show(mem.search("car", { fuzzy: true, limit: 0 })) ===
    store.view((tx) => show(kv.search(tx, "car", { fuzzy: true, limit: 0 })));
  const q3 = show(mem.search("car", { fuzzy: 1, limit: 0 })) ===
    store.view((tx) => show(kv.search(tx, "car", { fuzzy: 1, limit: 0 })));
  const q4 = show(mem.search("aaaa", { fuzzy: true, maxFuzzyTerms: 3, limit: 0 })) ===
    store.view((tx) => show(kv.search(tx, "aaaa", { fuzzy: true, maxFuzzyTerms: 3, limit: 0 })));
  const q5 = show(mem.search("algoritm filler", { all: true, fuzzy: true, limit: 0 })) ===
    store.view((tx) => show(kv.search(tx, "algoritm filler", { all: true, fuzzy: true, limit: 0 })));
  console.log(q1, q2, q3, q4, q5);
  // Removing a document removes its unique vocabulary term from KV fuzzy search.
  store.update((tx) => {
    kv.remove(tx, "fuzzy1");
  });
  console.log(store.view((tx) => kv.search(tx, "algoritm", { fuzzy: false }).length));
  rmSync(dir, { recursive: true });
}
// case: search_excerpt_and_highlight
// Excerpts center on matched terms with exact slice ranges, and highlightHtml escapes all
// document text to prevent XSS.
// expect: Quick|fox|quikc
// expect: true true true
// expect: true true
// expect: Safe &lt;script&gt;alert(&quot;xss&quot;)&lt;/script&gt; &amp; &#39;<mark>search</mark>&#39; &gt; 0
// expect: <span class="hl &quot;x&quot;">&lt;script&gt;</span>
import { excerpt, highlightHtml, matchRanges } from "std:search";

function slices(text: string, ranges: Ref<{ start: i64; end: i64 }[]>): string {
  let out: string[] = [];
  for (const r of ranges) out.push(text.slice(r.start, r.end));
  return out.join("|");
}

function main(): void {
  // matchRanges finds both exact and fuzzy-matched words with exact slice offsets.
  const line = "The Quick brown fox met a quikc dog.";
  const ranges = matchRanges(line, "quick fox", { fuzzy: true });
  console.log(slices(line, ranges));

  // excerpt centers on matches in a long document and preserves exact slice offsets.
  const longDoc =
    "Introductory filler words at the beginning of this document that do not match anything at all. " +
    "Right here in the middle we talk about search and algoritm design with care. " +
    "Trailing filler words at the very end of this document that also do not match the query.";
  const snip = excerpt(longDoc, "serach algorithm", { fuzzy: true, maxLength: 70 });
  const words = slices(snip.text, snip.matches);
  console.log(
    snip.text.startsWith("..."),
    snip.text.endsWith("..."),
    words === "search|algoritm",
  );

  // excerpt with no matches returns leading text with empty matches.
  const none = excerpt(longDoc, "zzzzzz", { maxLength: 30 });
  console.log(none.matches.length === 0, none.text.endsWith("..."));

  // highlightHtml strictly escapes HTML special characters in non-tag text.
  const xss = `Safe <script>alert("xss")</script> & 'search' > 0`;
  const xssRanges = matchRanges(xss, "search");
  console.log(highlightHtml(xss, xssRanges));

  // highlightHtml escapes matched text itself too (whitespace tokenizer matching "<script>").
  const rawTag = "<script>";
  const rawRanges = matchRanges(rawTag, "<script>", { tokenizer: "whitespace" });
  console.log(highlightHtml(rawTag, rawRanges, { tag: "span", className: `hl "x"` }));
}
// case: search_fuzzy_kv_legacy
// A pre-existing KV index without vocabulary keys supports read-only fuzzy search and backfills
// vocabulary counts on the next add or remove.
// expect: true true
// expect: true true
import { KvSearchIndex, SearchIndex, type SearchHit } from "std:search";
import { KvStore } from "std:kv";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function show(hits: Ref<SearchHit[]>): string {
  let out: string[] = [];
  for (const h of hits) out.push(h.id + "=" + h.score.toFixed(9));
  return out.join(" ");
}

function stripVocab(store: Mut<KvStore>, name: string): void throws IoError {
  const sep = "\u001f";
  const prefix = `${name.length}${sep}${name}${sep}`;
  store.update((tx) => {
    tx.delete(prefix + "vf");
    for (const e of tx.range({ prefix: prefix + "v" + sep })) {
      const k = e.key.clone();
      if (typeof k === "string") tx.delete(k);
    }
  });
}

function main(): void throws IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-search-legacy-"));
  const path = join(dir, "store");
  let mem = new SearchIndex();
  const kv = new KvSearchIndex("legacy");
  mem.add("a", "deterministic algorithm engine");
  mem.add("b", "algoritm search helper");
  using store = KvStore.open(path);
  store.update((tx) => {
    kv.add(tx, "a", "deterministic algorithm engine");
    kv.add(tx, "b", "algoritm search helper");
  });
  // Simulate a store written before vocabulary keys existed.
  stripVocab(store, "legacy");
  const readOnlyOk =
    show(mem.search("algorithm", { fuzzy: true, limit: 0 })) ===
    store.view((tx) =>
      show(kv.search(tx, "algorithm", { fuzzy: true, limit: 0 })),
    );
  // Adding a new document backfills existing vocabulary entries and indexes the new one.
  mem.add("c", "searching algortihms fast");
  store.update((tx) => {
    kv.add(tx, "c", "searching algortihms fast");
  });
  const afterAddOk =
    show(mem.search("algorithm", { fuzzy: true, limit: 0 })) ===
    store.view((tx) =>
      show(kv.search(tx, "algorithm", { fuzzy: true, limit: 0 })),
    );
  console.log(readOnlyOk, afterAddOk);

  // Strip vocabulary again to exercise backfill on remove().
  stripVocab(store, "legacy");
  mem.remove("b");
  store.update((tx) => {
    kv.remove(tx, "b");
  });
  const afterRemoveOk =
    show(mem.search("algorithm", { fuzzy: true, limit: 0 })) ===
    store.view((tx) =>
      show(kv.search(tx, "algorithm", { fuzzy: true, limit: 0 })),
    );
  const removedGone =
    store.view((tx) => kv.search(tx, "helper", { fuzzy: true }).length) === 0;
  console.log(afterRemoveOk, removedGone);
  rmSync(dir, { recursive: true });
}
// case: search_highlight_bad_tag
// Invalid highlight tag names panic to prevent tag or attribute injection.
// panic: highlight tag must be a valid HTML tag name
import { highlightHtml } from "std:search";

function main(): void {
  console.log(highlightHtml("hello", [{ start: 0, end: 5 }], { tag: "mark onclick=alert(1)" }));
}
