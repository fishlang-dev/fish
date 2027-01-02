import assert from "std:assert";
import { createHash } from "std:crypto";
import { foldIdenticalFunctions } from "./fold.fsh";
import { atNamesIn, firstNameIn, typeNamesIn } from "./layout.fsh";
import { syncUnwind } from "./split.fsh";

// Incremental LLVM IR unit builder used while codegen emits functions.
// Each function and the glue it creates go into the active unit as codegen emits them, so
// completed std and file units are finalized and handed to clang while codegen continues.

export const STD_GROUP = "\u0000std";

export type StreamItem = {
  kind: "define" | "declare" | "global";
  name: string;
  key: string;
  text: string;
  refs: string[];
  copied: boolean;
  length: usize;
};

export type EmittedUnit = {
  name: string;
  label: string;
  text: string;
  isStd: boolean;
  isProgram: boolean;
  digest: string;
};

export interface UnitSink {
  onUnit(this: Mut<this>, unit: EmittedUnit): void;
}

export type StreamResult = {
  splitMode: boolean;
  program: string;
  units: EmittedUnit[];
  marks: string[];
  flushedCount: usize;
};

export type StreamUnitOptions = {
  stdKeys: Set<string>;
  ownKeys: Set<string>;
  externalKeys?: Set<string>;
  limit: usize;
  unwind: boolean;
  fold: boolean;
  deferUntilBytes?: usize;
  resolveDecl?: (key: string) => string | undefined;
  resolveType?: (name: string) => string | undefined;
};

type MergeTarget = {
  toKey: string;
  fromName: string;
  toName: string;
};

type BufferedGroup = {
  group: string;
  partNum: i64;
  isStd: boolean;
  isProgram: boolean;
  owned: StreamItem[];
};

export function stripQuotes(name: string): string {
  return name.length >= 2 && name.startsWith('"') && name.endsWith('"')
    ? name.slice(1, -1)
    : name;
}

// Strips generic type arguments and instance hashes so instances of one function meet.
export function writtenSymbolKey(symbol: string): string {
  let out = "";
  let depth = 0;
  for (let i: usize = 0; i < symbol.length; i++) {
    const c = symbol[i]!;
    if (c === "<") depth++;
    else if (c === ">" && depth > 0) depth--;
    else if (depth === 0) out += c;
  }
  return out.replace(/#[0-9a-z]+/g, "");
}

function closingBracket(text: string, open: usize): usize {
  let depth = 0;
  for (let i = open; i < text.length; i++) {
    if ("([{<".includes(text[i]!)) depth++;
    else if (")]}>".includes(text[i]!) && --depth === 0) return i;
  }
  assert(false, `unbalanced IR: '${text}'`);
  return text.length;
}

function typeAtStart(text: string): string {
  return "{[<".includes(text[0]!)
    ? text.slice(0, (closingBracket(text, 0) + 1) as i64)
    : text.split(" ")[0]!;
}

// Formats a definition as an external declaration for other units.
export function unitDeclaration(item: Ref<StreamItem>): string {
  if (item.kind === "declare") return item.text.clone();
  if (item.kind === "global") {
    if (item.text.includes(" = external ")) return item.text.clone();
    const found = / = (?:\w+ )*?(thread_local )?(global|constant) (.*)$/.exec(
      item.text,
    )!;
    return `@${item.name} = external ${found[1] ?? ""}${found[2]!} ${typeAtStart(found[3]!)}`;
  }
  const nl = item.text.indexOf("\n");
  const header = nl < 0 ? item.text : item.text.slice(0, nl);
  const at = header.indexOf(`@${item.name}(`);
  const open = (at as usize) + item.name.length + 1;
  const params = header
    .slice(open as i64, (closingBracket(header, open) + 1) as i64)
    .replace(/ %("[^"<][^"]*"|[\w.$-]+)/g, "");
  return `declare ${header.slice("define ".length as i64, at).replace(/^(?:internal|weak) /, "")}@${item.name}${params}`;
}

// Appends a definition with `internal` or `private` linkage removed so other units can link it.
export function exposedPieces(
  item: Ref<StreamItem>,
  out: Mut<string[]>,
): void {
  if (item.kind === "define") {
    if (!item.text.startsWith("define internal ")) out.push(item.text.clone());
    else {
      out.push("define ");
      out.push(item.text.slice("define internal ".length as i64));
    }
    return;
  }
  const internal = item.text.indexOf(" = internal ");
  const hidden = item.text.indexOf(" = private ");
  const at =
    internal < 0 || (hidden >= 0 && hidden < internal) ? hidden : internal;
  if (at < 0) {
    out.push(item.text.clone());
    return;
  }
  const word = at === hidden ? " = private " : " = internal ";
  out.push(item.text.slice(0, at));
  out.push(" = ");
  out.push(item.text.slice(at + (word.length as i64)));
}

function makeItem(
  kind: "define" | "declare" | "global",
  text: string,
  copied: boolean,
): StreamItem {
  const rawName = firstNameIn(text) ?? "";
  const k = stripQuotes(rawName);
  let seen = new Set<string>();
  for (const r of atNamesIn(text)) seen.add(stripQuotes(r));
  let refs: string[] = [];
  for (const r of seen) refs.push(r);
  return {
    kind,
    name: rawName,
    key: k,
    text,
    refs,
    copied,
    length: text.length,
  };
}

function unitFileName(group: string, part: i64): string {
  if (group === STD_GROUP) return part === 1 ? "std" : `std-${part}`;
  if (group === "") return part === 1 ? "program" : `program-${part}`;
  const label = part === 1 ? group : `${group}#${part}`;
  return `file-${label.replace(/[^\w.-]/g, "_")}`;
}

function unitLabel(group: string, part: i64): string {
  return part === 1 ? group : `${group}#${part}`;
}

export class StreamUnits {
  stdKeys: Set<string>;
  ownKeys: Set<string>;
  externalKeys: Set<string>;
  limit: usize;
  unwind: boolean;
  fold: boolean;
  deferUntilBytes: usize;
  deferring: boolean;
  totalEmittedBytes: usize;
  resolveDecl: ((key: string) => string | undefined) | undefined;
  resolveType: ((name: string) => string | undefined) | undefined;

  knownDecls: Map<string, string>;
  copiedGlobals: Map<string, StreamItem>;
  types: Map<string, string>;
  definedKeys: Set<string>;
  deferredKeys: Set<string>;
  deferredProgram: StreamItem[];
  flushedRefs: Set<string>;
  mergedTo: Map<string, MergeTarget>;

  currentGroup: string;
  currentPart: i64;
  currentSize: usize;
  stdEnds: boolean;
  currentOwned: StreamItem[];
  currentOwnedKeys: Set<string>;
  programOverflowPart: i64;

  bufferedGroups: BufferedGroup[];
  readyUnits: EmittedUnit[];
  emittedUnits: EmittedUnit[];
  flushedBeforeProgram: usize;

  marks: string[];
  marked: Set<string>;

  constructor(options: StreamUnitOptions) {
    this.stdKeys = options.stdKeys;
    this.ownKeys = options.ownKeys;
    this.externalKeys = options.externalKeys ?? new Set<string>();
    this.limit = options.limit;
    this.unwind = options.unwind;
    this.fold = options.fold;
    this.deferUntilBytes = options.deferUntilBytes ?? 0;
    this.deferring = (options.deferUntilBytes ?? 0) > 0;
    this.totalEmittedBytes = 0;
    this.resolveDecl = options.resolveDecl;
    this.resolveType = options.resolveType;

    this.knownDecls = new Map<string, string>();
    this.copiedGlobals = new Map<string, StreamItem>();
    this.types = new Map<string, string>();
    this.definedKeys = new Set<string>();
    this.deferredKeys = new Set<string>();
    this.deferredProgram = [];
    this.flushedRefs = new Set<string>();
    this.mergedTo = new Map<string, MergeTarget>();

    this.currentGroup = "";
    this.currentPart = 1;
    this.currentSize = 0;
    this.stdEnds = false;
    this.currentOwned = [];
    this.currentOwnedKeys = new Set<string>();
    this.programOverflowPart = 1;

    this.bufferedGroups = [];
    this.readyUnits = [];
    this.emittedUnits = [];
    this.flushedBeforeProgram = 0;

    this.marks = [];
    this.marked = new Set<string>();
  }

  // Registers a named struct type definition.
  addType(this: Mut<this>, name: string, line: string): void {
    if (!this.types.has(name)) this.types.set(name, line);
  }

  // Registers a declaration line (function `declare` or `@... = external ...`).
  addDeclare(this: Mut<this>, line: string): void {
    const trimmed = line.trim();
    if (trimmed === "" || trimmed.startsWith(";")) return;
    if (trimmed.startsWith('%"<')) {
      const eq = trimmed.indexOf(" = type ");
      if (eq > 0) this.types.set(trimmed.slice(0, eq), trimmed);
      return;
    }
    const rawName = firstNameIn(trimmed);
    if (rawName === undefined) return;
    const k = stripQuotes(rawName);
    if (!this.knownDecls.has(k)) this.knownDecls.set(k, trimmed);
  }

  // Registers a global created before any unit begins (such as thread-local globals).
  addInitialGlobal(this: Mut<this>, line: string): void {
    const trimmed = line.trim();
    if (trimmed === "" || trimmed.startsWith(";")) {
      if (trimmed.startsWith("; fsh.c ")) this.marks.push(trimmed);
      return;
    }
    if (trimmed.includes(" = external ")) {
      this.addDeclare(trimmed);
      return;
    }
    if (/ = private unnamed_addr constant /.test(trimmed)) {
      const it = makeItem("global", trimmed, true);
      if (!this.copiedGlobals.has(it.key)) this.copiedGlobals.set(it.key, it);
      return;
    }
    const it = makeItem("global", trimmed, false);
    if (this.externalKeys.has(it.key)) {
      if (!this.knownDecls.has(it.key))
        this.knownDecls.set(it.key, unitDeclaration(it));
      return;
    }
    if (this.deferredKeys.has(it.key) || this.definedKeys.has(it.key)) return;
    this.deferredKeys.add(it.key);
    this.knownDecls.set(it.key, unitDeclaration(it));
    this.deferredProgram.push(it);
  }

  beginGroup(this: Mut<this>, label: string): void {
    this.currentGroup = label;
    this.currentPart = 1;
    this.currentSize = 0;
    this.stdEnds = false;
    this.currentOwned = [];
    this.currentOwnedKeys = new Set<string>();
  }

  // Drains units completed since the last call, in emission order.
  takeReady(this: Mut<this>): EmittedUnit[] {
    return this.readyUnits.splice(0);
  }

  // Records output produced while emitting one or more functions in the active group.
  addInstanceOutput(
    this: Mut<this>,
    outPieces: Ref<string[]>,
    newGlobals: Ref<string[]>,
    newIntrinsics: Ref<string[]>,
    newRustDrops: Ref<string[]>,
  ): void {
    for (const line of newIntrinsics) this.addDeclare(line);
    for (const name of newRustDrops)
      this.addDeclare(`declare void ${name}(ptr, ptr)`);
    for (const line of newGlobals) this.ingestPiece(line);
    for (const piece of outPieces) this.ingestPiece(piece);
    this.maybeLeaveDeferring();
  }

  finishGroup(this: Mut<this>): void {
    if (this.currentOwned.length > 0) this.flushCurrentUnit(false);
    this.currentGroup = "";
    this.currentPart = 1;
    this.currentSize = 0;
    this.stdEnds = false;
    this.currentOwned = [];
    this.currentOwnedKeys = new Set<string>();
  }

  // Finalizes the program unit (and any overflow program-N units) with tail glue and entry code.
  finishProgram(
    this: Mut<this>,
    tailPieces: Ref<string[]>,
    tailGlobals: Ref<string[]>,
    tailIntrinsics: Ref<string[]>,
    tailRustDrops: Ref<string[]>,
    extraMarks: Ref<string[]>,
  ): StreamResult {
    for (const m of extraMarks) this.marks.push(m);
    if (this.currentGroup !== "") this.finishGroup();
    this.currentGroup = "";
    // Fold deferred items (such as initial thread-locals and std glue reaching program symbols)
    // into the program unit.
    let deferred = this.deferredProgram.splice(0);
    while (deferred.length > 0) {
      const raw = deferred.shift()!;
      this.deferredKeys.delete(raw.key);
      const item = this.applyMerges(raw);
      if (this.definedKeys.has(item.key) || this.currentOwnedKeys.has(item.key))
        continue;
      const itemKey = item.key.clone();
      const itemLen = item.length;
      this.currentOwned.push(item);
      this.currentOwnedKeys.add(itemKey);
      this.totalEmittedBytes += itemLen;
    }
    for (const line of tailIntrinsics) this.addDeclare(line);
    for (const name of tailRustDrops)
      this.addDeclare(`declare void ${name}(ptr, ptr)`);
    for (const line of tailGlobals) this.ingestPiece(line);
    for (const piece of tailPieces) this.ingestPiece(piece);
    this.maybeLeaveDeferring();

    if (this.deferring) {
      // Total emitted IR stayed below deferUntilBytes: emit one combined module without splitting.
      let allOwned: StreamItem[] = [];
      let groups = this.bufferedGroups.splice(0);
      while (groups.length > 0) {
        let bg = groups.shift()!;
        while (bg.owned.length > 0) allOwned.push(bg.owned.shift()!);
      }
      let cur = this.currentOwned.splice(0);
      while (cur.length > 0) allOwned.push(cur.shift()!);
      this.currentOwnedKeys.clear();
      const combined = this.formatSingleModule(allOwned);
      return {
        splitMode: false,
        program: combined,
        units: [],
        marks: [...this.marks],
        flushedCount: 0,
      };
    }

    const curOwned = this.currentOwned.splice(0);
    this.currentOwnedKeys.clear();
    const programText = this.formatUnitItems(curOwned, false, true);
    return {
      splitMode: true,
      program: programText,
      units: [...this.emittedUnits],
      marks: [...this.marks],
      flushedCount: this.flushedBeforeProgram,
    };
  }

  private maybeLeaveDeferring(this: Mut<this>): void {
    if (!this.deferring || this.totalEmittedBytes < this.deferUntilBytes)
      return;
    this.deferring = false;
    let groups = this.bufferedGroups.splice(0);
    while (groups.length > 0) {
      let bg = groups.shift()!;
      let rewritten: StreamItem[] = [];
      while (bg.owned.length > 0)
        rewritten.push(this.applyMerges(bg.owned.shift()!));
      const text = this.formatUnitItems(rewritten, bg.isStd, false);
      const digest = createHash("sha256").update(text).digest("hex");
      const u: EmittedUnit = {
        name: unitFileName(bg.group, bg.partNum),
        label: unitLabel(bg.group, bg.partNum),
        text,
        isStd: bg.isStd,
        isProgram: bg.isProgram,
        digest,
      };
      this.emittedUnits.push(u.clone());
      if (!bg.isProgram) this.flushedBeforeProgram++;
      this.readyUnits.push(u);
    }
  }

  private ingestPiece(this: Mut<this>, raw: string): void {
    const piece = this.unwind ? syncUnwind(raw) : raw;
    if (
      piece.startsWith("define ") &&
      piece.endsWith("\n}") &&
      piece.indexOf("\n}\n") < 0
    ) {
      this.ingestItem(makeItem("define", piece, false));
      return;
    }
    let open: string[] = [];
    for (const line of piece.split("\n")) {
      if (open.length > 0) {
        open.push(line);
        if (line !== "}") continue;
        this.ingestItem(makeItem("define", open.join("\n"), false));
        open = [];
        continue;
      }
      if (line === "") continue;
      if (line.startsWith(";")) {
        if (line.startsWith("; fsh.c ")) this.marks.push(line);
        continue;
      }
      if (line.startsWith('%"<')) {
        const eq = line.indexOf(" = type ");
        if (eq > 0) this.types.set(line.slice(0, eq), line);
      } else if (line.startsWith("define ")) {
        open.push(line);
      } else if (line.startsWith("declare ")) {
        this.addDeclare(line);
      } else if (line.startsWith("@")) {
        if (line.includes(" = external ")) {
          this.addDeclare(line);
        } else {
          const isCopied = / = private unnamed_addr constant /.test(line);
          this.ingestItem(makeItem("global", line, isCopied));
        }
      }
    }
    assert(open.length === 0, "the IR ends inside a function");
  }

  private ingestItem(this: Mut<this>, rawItem: StreamItem): void {
    if (rawItem.copied) {
      if (!this.copiedGlobals.has(rawItem.key))
        this.copiedGlobals.set(rawItem.key, this.applyMerges(rawItem));
      return;
    }
    const item = this.applyMerges(rawItem);
    this.scanRuntimeMarks(item);
    if (this.externalKeys.has(item.key)) {
      if (!this.knownDecls.has(item.key))
        this.knownDecls.set(item.key, unitDeclaration(item));
      return;
    }
    if (
      this.definedKeys.has(item.key) ||
      this.currentOwnedKeys.has(item.key) ||
      this.deferredKeys.has(item.key)
    )
      return;
    if (
      item.kind === "define" &&
      this.limit > 0 &&
      this.currentSize > 0 &&
      (this.currentSize + item.length > this.limit ||
        (this.currentGroup === STD_GROUP &&
          this.stdEnds &&
          this.currentSize > this.limit / 2))
    ) {
      this.flushCurrentUnit(this.currentGroup === "");
      if (this.currentGroup === "") this.programOverflowPart++;
      else this.currentPart++;
    }
    const itemKey = item.key.clone();
    const itemLen = item.length;
    const isDefine = item.kind === "define";
    this.currentOwned.push(item);
    this.currentOwnedKeys.add(itemKey);
    this.totalEmittedBytes += itemLen;
    if (isDefine) {
      this.currentSize += itemLen;
      if (this.currentGroup === STD_GROUP)
        this.stdEnds = itemLen % 16 === 0;
    }
  }

  private applyMerges(item: StreamItem): StreamItem {
    if (this.mergedTo.size === 0) return item;
    let changed = false;
    for (const r of item.refs) {
      if (this.mergedTo.has(r)) {
        changed = true;
        break;
      }
    }
    if (!changed) return item;
    let text = item.text;
    let seen = new Set<string>();
    for (const r of item.refs) {
      let cur = r;
      let firstFrom: string | undefined = undefined;
      let finalToName: string | undefined = undefined;
      let hops: usize = 0;
      while (this.mergedTo.has(cur) && hops < 64) {
        const m = this.mergedTo.get(cur)!;
        if (firstFrom === undefined) firstFrom = m.fromName;
        finalToName = m.toName;
        cur = m.toKey;
        hops++;
      }
      if (firstFrom !== undefined && finalToName !== undefined) {
        text = text.replaceAll(firstFrom!, finalToName!);
        seen.add(cur);
      } else {
        seen.add(r);
      }
    }
    let refs: string[] = [];
    for (const r of seen) refs.push(r);
    return {
      kind: item.kind,
      name: item.name,
      key: item.key,
      text,
      refs,
      copied: item.copied,
      length: text.length,
    };
  }

  private scanRuntimeMarks(this: Mut<this>, item: Ref<StreamItem>): void {
    for (const r of item.refs) {
      if (!/^fsh_(?:rt|uni|build)_/.test(r) || this.marked.has(r)) continue;
      let at = item.text.indexOf(r);
      while (at >= 0) {
        const after = at + (r.length as i64);
        const end = item.text.indexOf("\n", at);
        const lineEnd = end < 0 ? (item.text.length as i64) : end;
        const line = item.text.slice(
          item.text.lastIndexOf("\n", at) + 1,
          lineEnd,
        );
        const whole = !/^\w/.test(item.text.slice(after, after + 1));
        if (whole) {
          this.marks.push(line);
          if (
            r !== "fsh_rt_js_export" &&
            /^\s+(?:%\S+ = )?(?:call|invoke) /.test(line)
          ) {
            this.marked.add(r);
            break;
          }
        }
        at = item.text.indexOf(r, whole ? lineEnd : after);
      }
    }
  }

  // Flushes `currentOwned` as a completed unit into `readyUnits` (or buffers while deferring).
  private flushCurrentUnit(this: Mut<this>, isProgramOverflow: boolean): void {
    let owned = this.currentOwned.splice(0);
    this.currentOwnedKeys.clear();
    this.currentSize = 0;
    this.stdEnds = false;

    const isStd = this.currentGroup === STD_GROUP;
    if (isStd) {
      // Any glue created while emitting std that reaches a program symbol goes to the program unit
      // so std's cached unit stays independent of program code.
      owned = this.partitionStdGlue(owned);
    }
    if (owned.length === 0) return;

    const partNum = isProgramOverflow
      ? this.programOverflowPart + 1
      : this.currentPart;
    if (this.deferring) {
      this.bufferedGroups.push({
        group: this.currentGroup.clone(),
        partNum,
        isStd,
        isProgram: isProgramOverflow,
        owned,
      });
      return;
    }

    const text = this.formatUnitItems(owned, isStd, false);
    const digest = createHash("sha256").update(text).digest("hex");
    const unit: EmittedUnit = {
      name: unitFileName(this.currentGroup, partNum),
      label: unitLabel(this.currentGroup, partNum),
      text,
      isStd,
      isProgram: isProgramOverflow,
      digest,
    };
    this.emittedUnits.push(unit.clone());
    if (!isProgramOverflow) this.flushedBeforeProgram++;
    this.readyUnits.push(unit);
  }

  // Separates std glue that transitively references any program symbol into `deferredProgram`.
  private partitionStdGlue(
    this: Mut<this>,
    owned: StreamItem[],
  ): StreamItem[] {
    let glueIndices = new Map<string, usize>();
    for (let i: usize = 0; i < owned.length; i++) {
      const it: Ref<StreamItem> = owned[i]!;
      if (!this.stdKeys.has(it.key)) glueIndices.set(it.key, i);
    }
    if (glueIndices.size === 0) return owned;
    let reachesOwn = new Set<string>();
    let changed = true;
    while (changed) {
      changed = false;
      for (const [k, idx] of glueIndices) {
        if (reachesOwn.has(k)) continue;
        const it: Ref<StreamItem> = owned[idx]!;
        for (const r of it.refs) {
          if (
            this.ownKeys.has(r) ||
            this.deferredKeys.has(r) ||
            reachesOwn.has(r)
          ) {
            reachesOwn.add(k);
            changed = true;
            break;
          }
        }
      }
    }
    if (reachesOwn.size === 0) return owned;
    let kept: StreamItem[] = [];
    for (const it of owned) {
      if (reachesOwn.has(it.key)) {
        this.deferredKeys.add(it.key);
        this.knownDecls.set(it.key, unitDeclaration(it));
        this.deferredProgram.push(it.clone());
      } else {
        kept.push(it.clone());
      }
    }
    return kept;
  }

  // Deduplicates generic instances of the same function with identical masked IR text within a
  // non-std unit, skipping any symbol already referenced by an earlier flushed unit.
  private dedupWithinUnit(
    this: Mut<this>,
    owned: StreamItem[],
  ): StreamItem[] {
    let groups = new Map<string, usize[]>();
    for (let i: usize = 0; i < owned.length; i++) {
      const it: Ref<StreamItem> = owned[i]!;
      if (
        it.kind !== "define" ||
        !this.ownKeys.has(it.key) ||
        !it.key.includes("#") ||
        this.externalKeys.has(it.key)
      )
        continue;
      const base = writtenSymbolKey(it.key);
      const had = groups.get(base);
      if (had === undefined) groups.set(base, [i]);
      else {
        let list: usize[] = had;
        list.push(i);
        groups.set(base, list);
      }
    }
    let several: usize[][] = [];
    for (const members of groups.values()) {
      if (members.length < 2) continue;
      let sorted: [string, usize][] = [];
      for (const i of members) sorted.push([owned[i]!.key, i]);
      sorted.sort((a, b) => (a[0] < b[0] ? -1 : 1));
      let ordered: usize[] = [];
      for (const [_k, i] of sorted) ordered.push(i);
      several.push(ordered);
    }
    if (several.length === 0) return owned;

    let items = owned;
    let gone = new Set<usize>();
    for (;;) {
      let pairs: [usize, usize][] = [];
      for (const members of several) {
        let byHash = new Map<string, usize>();
        for (const i of members) {
          if (gone.has(i)) continue;
          const it: Ref<StreamItem> = items[i]!;
          const digest = createHash("sha256")
            .update(it.text.replaceAll(`@${it.name}`, "@"))
            .digest("hex");
          const kept = byHash.get(digest);
          if (kept === undefined) {
            byHash.set(digest, i);
          } else if (!this.flushedRefs.has(it.key)) {
            pairs.push([i, kept]);
          }
        }
      }
      if (pairs.length === 0) break;
      for (const [dropped, kept] of pairs) {
        gone.add(dropped);
        const fromKey = items[dropped]!.key;
        const toKey = items[kept]!.key;
        const fromName = `@${items[dropped]!.name}`;
        const toName = `@${items[kept]!.name}`;
        let chained: [string, MergeTarget][] = [];
        for (const [k, prev] of this.mergedTo) {
          if (prev.toKey === fromKey) {
            chained.push([
              k,
              {
                toKey: toKey.clone(),
                fromName: prev.fromName.clone(),
                toName: toName.clone(),
              },
            ]);
          }
        }
        while (chained.length > 0) {
          const [k, u] = chained.pop()!;
          this.mergedTo.set(k, u);
        }
        this.mergedTo.set(fromKey, { toKey, fromName, toName });
        for (let i: usize = 0; i < items.length; i++) {
          if (gone.has(i)) continue;
          if (!items[i]!.refs.includes(fromKey)) continue;
          const cur: Ref<StreamItem> = items[i]!;
          const nextText = cur.text.replaceAll(fromName, toName);
          let nextRefs: string[] = [];
          let seen = new Set<string>();
          for (const r of cur.refs) {
            const nr = r === fromKey ? toKey : r;
            if (!seen.has(nr)) {
              seen.add(nr);
              nextRefs.push(nr);
            }
          }
          items[i] = {
            kind: cur.kind,
            name: cur.name.clone(),
            key: cur.key.clone(),
            text: nextText,
            refs: nextRefs,
            copied: cur.copied,
            length: nextText.length,
          };
        }
      }
    }
    const count = items.length;
    items.reverse();
    let left: StreamItem[] = [];
    for (let i: usize = 0; i < count; i++) {
      const it = items.pop()!;
      if (!gone.has(i)) left.push(it);
    }
    return left;
  }

  private formatUnitItems(
    this: Mut<this>,
    rawOwned: StreamItem[],
    isStd: boolean,
    isFinalProgram: boolean,
  ): string {
    const owned = isStd ? rawOwned : this.dedupWithinUnit(rawOwned);
    let ownedSet = new Set<string>();
    for (const it of owned) {
      ownedSet.add(it.key);
      this.definedKeys.add(it.key);
      this.knownDecls.set(it.key, unitDeclaration(it));
    }

    let pending: string[] = [];
    for (const it of owned) for (const r of it.refs) pending.push(r);

    let usedCopied: StreamItem[] = [];
    let seenCopied = new Set<string>();
    let extKeys = new Set<string>();

    while (pending.length > 0) {
      const r = pending.pop()!;
      if (ownedSet.has(r)) continue;
      const c = this.copiedGlobals.get(r);
      if (c !== undefined) {
        if (seenCopied.has(r)) continue;
        seenCopied.add(r);
        const rewritten = this.applyMerges(c.clone());
        for (const cr of rewritten.refs) pending.push(cr);
        usedCopied.push(rewritten);
        continue;
      }
      extKeys.add(r);
    }

    if (!isFinalProgram) {
      for (const r of extKeys) this.flushedRefs.add(r);
    }

    usedCopied.sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
    let sortedExt: string[] = [];
    for (const r of extKeys) sortedExt.push(r);
    sortedExt.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    let sortedOwned = [...owned];
    sortedOwned.sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));

    let pieces: string[] = [];
    for (const c of usedCopied) {
      if (pieces.length > 0) pieces.push("\n");
      pieces.push(c.text.clone());
    }
    for (const r of sortedExt) {
      let decl = this.knownDecls.get(r);
      if (decl === undefined && this.resolveDecl !== undefined) {
        decl = this.resolveDecl!(r);
        if (decl !== undefined) this.knownDecls.set(r, decl);
      }
      if (decl === undefined) continue;
      if (pieces.length > 0) pieces.push("\n");
      pieces.push(decl);
    }
    for (const it of sortedOwned) {
      if (pieces.length > 0) pieces.push("\n");
      exposedPieces(it, pieces);
    }
    pieces.push("\n");

    const text = this.withTypes(pieces);
    return this.fold ? foldIdenticalFunctions(text).ir : text;
  }

  private formatSingleModule(
    this: Mut<this>,
    rawOwned: StreamItem[],
  ): string {
    const owned = this.dedupWithinUnit(rawOwned);
    let ownedSet = new Set<string>();
    for (const it of owned) ownedSet.add(it.key);

    let pending: string[] = [];
    for (const it of owned) for (const r of it.refs) pending.push(r);

    let usedCopied: StreamItem[] = [];
    let seenCopied = new Set<string>();
    let extKeys = new Set<string>();
    while (pending.length > 0) {
      const r = pending.pop()!;
      if (ownedSet.has(r)) continue;
      const c = this.copiedGlobals.get(r);
      if (c !== undefined) {
        if (seenCopied.has(r)) continue;
        seenCopied.add(r);
        const rewritten = this.applyMerges(c.clone());
        for (const cr of rewritten.refs) pending.push(cr);
        usedCopied.push(rewritten);
        continue;
      }
      extKeys.add(r);
    }

    usedCopied.sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
    let sortedExt: string[] = [];
    for (const r of extKeys) sortedExt.push(r);
    sortedExt.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    let sortedOwned = [...owned];
    sortedOwned.sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));

    let pieces: string[] = [];
    for (const c of usedCopied) {
      if (pieces.length > 0) pieces.push("\n");
      pieces.push(c.text.clone());
    }
    for (const r of sortedExt) {
      let decl = this.knownDecls.get(r);
      if (decl === undefined && this.resolveDecl !== undefined) {
        decl = this.resolveDecl!(r);
        if (decl !== undefined) this.knownDecls.set(r, decl);
      }
      if (decl === undefined) continue;
      if (pieces.length > 0) pieces.push("\n");
      pieces.push(decl);
    }
    for (const it of sortedOwned) {
      if (pieces.length > 0) pieces.push("\n");
      pieces.push(it.text.clone());
    }
    pieces.push("\n");

    const text = this.withTypes(pieces);
    return this.fold ? foldIdenticalFunctions(text).ir : text;
  }

  // Prepends definitions of every named struct type transitively used by `pieces`.
  private withTypes(this: Mut<this>, pieces: Ref<string[]>): string {
    let used = new Set<string>();
    let pending: string[] = [];
    for (const piece of pieces)
      for (const n of typeNamesIn(piece)) pending.push(n);
    while (pending.length > 0) {
      const n = pending.pop()!;
      if (used.has(n)) continue;
      used.add(n);
      let line = this.types.get(n);
      if (line === undefined && this.resolveType !== undefined) {
        line = this.resolveType!(n);
        if (line !== undefined) this.types.set(n, line);
      }
      if (line !== undefined)
        for (const m of typeNamesIn(line.slice(n.length as i64)))
          pending.push(m);
    }
    let out: string[] = [];
    for (const n of [...used].toSorted()) {
      const line = this.types.get(n);
      if (line === undefined) continue;
      out.push(line);
      out.push("\n");
    }
    for (const piece of pieces) out.push(piece.clone());
    return out.join("");
  }
}
