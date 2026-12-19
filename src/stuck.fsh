// Where users get stuck: the language server keeps, on this machine only, how often each error code
// was hit and how many edits it outlived, and notes the explainer or fix on the errors that have
// cost the most edits. The record is a JSON file nothing sends anywhere.
import { readFileSync, writeFileSync } from "std:fs";
import { homedir } from "std:os";
import { join } from "std:path";
import { CODES } from "./codes.fsh";
import { isOwnershipCode } from "./fix.fsh";
import { message } from "./messages.fsh";

// One error code's record: how many times a document came to show it, and how many edits in all
// it outlived there before it went away.
export type Cost = { code: string; hits: i64; edits: i64 };

// How many of the costliest codes get a note, and the fewest edits a code must have outlived to be
// one of them, so an error fixed at the first try is never called costly.
const COSTLIEST: usize = 5;
const FOUGHT: i64 = 3;

// The record's file: FISH_STUCK when it is set, where an empty value keeps no record, else
// `~/.fishc_stuck.json`.
export function stuckFile(): string {
  const named = process.env.FISH_STUCK;
  if (named !== undefined) return named!;
  return join(homedir(), ".fishc_stuck.json");
}

// The record kept at `path`; a missing or unreadable one starts the record afresh.
export function readCosts(path: string): Cost[] {
  try {
    return JSON.parse<{ codes: Cost[] }>(readFileSync(path, "utf8")).codes;
  } catch (_e) {
    return [];
  }
}

export function costsJson(costs: Ref<Cost[]>): string {
  const lines = costs.map(
    (c) =>
      `    { "code": ${JSON.stringify(c.code)}, "hits": ${c.hits}, "edits": ${c.edits} }`,
  );
  return `{\n  "codes": [\n${lines.join(",\n")}\n  ]\n}\n`;
}

// The codes worth a note: the COSTLIEST by edits outlived, among those that outlived FOUGHT.
export function costliest(costs: Ref<Cost[]>): Cost[] {
  let out: Cost[] = [];
  for (const c of costs)
    if (c.edits >= FOUGHT)
      out.push({ code: c.code, hits: c.hits, edits: c.edits });
  out.sort((a, b) =>
    b.edits !== a.edits ? b.edits - a.edits : a.code < b.code ? -1 : 1,
  );
  while (out.length > COSTLIEST) out.pop();
  return out;
}

// The note for an error with `code` that has outlived `edits` edits on this machine: where its
// explanation is, and that `fishc fix` can fix it when it is an ownership error; none when there
// is neither.
export function noteFor(code: string, edits: i64): string | undefined {
  const explained = CODES[code] !== undefined;
  const fixable = isOwnershipCode(code);
  const args = [String(edits), code];
  if (explained && fixable) return message("stuck.explainAndFix", args);
  if (explained) return message("stuck.explain", args);
  if (fixable) return message("stuck.fix", args);
  return undefined;
}

// What the language server has seen: the record, and for each open document the text it was last
// checked with and the error codes it showed then, keyed by the document's URI and the code, each
// with how many edits it has outlived so far.
export class Stuck {
  path: string;
  costs: Cost[];
  texts: Map<string, string>;
  fighting: Map<string, i64>;

  constructor(path: string) {
    this.path = path;
    this.costs = path === "" ? [] : readCosts(path);
    this.texts = new Map<string, string>();
    this.fighting = new Map<string, i64>();
  }

  // Records the error codes the document at `uri` shows when checked with `text`. A code it still
  // shows after an edit has outlived one more edit, a code it newly shows is a hit, and one it no
  // longer shows is over. Text checked again unchanged, as when another document changed, counts
  // nothing.
  seen(this: Mut<this>, uri: string, text: string, codes: Ref<string[]>) {
    const last = this.texts.get(uri);
    if (last !== undefined && last! === text) return;
    this.texts.set(uri, text);
    const prefix = `${uri}\n`;
    let now = new Map<string, i64>();
    for (const [k, v] of this.fighting)
      if (!k.startsWith(prefix)) now.set(k, v);
    let changed = false;
    for (const code of codes) {
      const key = `${prefix}${code}`;
      if (code === "" || now.has(key)) continue;
      const before = this.fighting.get(key);
      if (before === undefined) {
        this.add(code, 1, 0);
        now.set(key, 0);
      } else {
        this.add(code, 0, 1);
        now.set(key, before! + 1);
      }
      changed = true;
    }
    this.fighting = now;
    if (changed) this.save();
  }

  // Forgets a closed document; an error still showing in it is over.
  closed(this: Mut<this>, uri: string) {
    this.texts.delete(uri);
    const prefix = `${uri}\n`;
    let now = new Map<string, i64>();
    for (const [k, v] of this.fighting)
      if (!k.startsWith(prefix)) now.set(k, v);
    this.fighting = now;
  }

  // The note for an error with `code`, when the code is one of the costliest.
  note(code: string): string | undefined {
    for (const c of costliest(this.costs))
      if (c.code === code) return noteFor(code, c.edits);
    return undefined;
  }

  add(this: Mut<this>, code: string, hits: i64, edits: i64) {
    for (let i: usize = 0; i < this.costs.length; i++) {
      if (this.costs[i]!.code === code) {
        this.costs[i]!.hits += hits;
        this.costs[i]!.edits += edits;
        return;
      }
    }
    this.costs.push({ code, hits, edits });
  }

  // Writes the record; one that can't be written is left as it was, since a record is never worth
  // interrupting an edit for.
  save() {
    if (this.path === "") return;
    try {
      writeFileSync(this.path, costsJson(this.costs));
    } catch (_e) {
      // Recording is best effort.
    }
  }
}
