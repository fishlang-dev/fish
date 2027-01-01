import {
  errorIn,
  MADE_BASE,
  spanIn,
  writtenIn,
  type CompileError,
  type Made,
} from "./diag.fsh";
import { CURRENT_EDITION, type Edition } from "./manifest.fsh";
import type { Span } from "./parser.fsh";

// What the checker shares with the loader and the build without importing either: where each of
// a program's files sits in the program's offsets, and the session's lockfile option.

// Each file after the entry starts at its own multiple of this, room for a 16 MiB file.
export const FILE_SPAN = 2 ** 24;

// A program's file as a compilation holds it: where its offsets start, its name as written
// relative to the entry's directory, its text, and whether it is one of std's modules. `pkg` is
// the directory of the Fish package holding it, none outside one, and `unstable` the features that
// package's fish.toml enables. `edition` is the file's, by its directive or its package, for one
// outside the current edition. The code macros made is held as a file of its own, with no text, from
// `MADE_BASE`: `made` gives where each of its offsets is written.
export type SourceFile = {
  base: usize;
  file: string;
  path?: string;
  src: string;
  std: boolean;
  pkg?: string;
  unstable?: string[];
  edition?: Edition;
  made?: Made;
};

// Where the code at `offset` is written: for code a macro made, at the macro's quote, or where the
// macro was given it; any other is written where it is.
export function writtenAt(files: Ref<SourceFile[]>, offset: usize): usize {
  if (offset < MADE_BASE || offset >= 2 * MADE_BASE) return offset;
  const i = files.findIndex((f) => f.made !== undefined);
  return i < 0 ? offset : writtenIn(files[i as usize]!.made!, offset);
}

// The span `at` as it is written.
export function writtenSpan(files: Ref<SourceFile[]>, at: Ref<Span>): Span {
  if (at.start < MADE_BASE || at.start >= 2 * MADE_BASE)
    return { start: at.start, end: at.end };
  const i = files.findIndex((f) => f.made !== undefined);
  if (i < 0) return { start: at.start, end: at.end };
  const [start, end] = spanIn(files[i as usize]!.made!, at.start, at.end);
  return { start, end };
}

// `e`, an error or a warning, and what it refers to, at the spans they are written at.
export function writtenError(
  files: Ref<SourceFile[]>,
  e: CompileError,
): CompileError {
  const i = files.findIndex((f) => f.made !== undefined);
  return i < 0 ? e : errorIn(files[i as usize]!.made!, e);
}

// Where in `files` the file holding `offset`, as it is written, is, or -1. By index, since finding
// the file itself would copy it whole.
export function fileIndexAt(files: Ref<SourceFile[]>, offset: usize): i64 {
  const at = writtenAt(files, offset);
  return files.findLastIndex((f) => f.made === undefined && at >= f.base);
}

// The file a source offset is in, among a compilation's `files`, as written relative to the
// entry's directory.
export function fileAt(files: Ref<SourceFile[]>, offset: usize): string {
  const i = fileIndexAt(files, offset);
  return i < 0 ? "" : files[i as usize]!.file;
}

// The edition of the file a source offset is in, which a change made behind an edition reads
// to decide which rule the code there follows; std and code no file holds are in the current one.
export function editionAt(files: Ref<SourceFile[]>, offset: usize): Edition {
  const i = fileIndexAt(files, offset);
  return i < 0
    ? CURRENT_EDITION
    : (files[i as usize]!.edition ?? CURRENT_EDITION);
}

// The name std's module holding a source offset is shown by, as "std:fs", or nothing when the
// offset is in a file of the program's own, whatever that file is named. std's prelude sits past
// every file, so an offset beyond the last file's span is in none of them.
export function stdModuleAt(
  files: Ref<SourceFile[]>,
  offset: usize,
): string | undefined {
  const i = fileIndexAt(files, offset);
  if (i < 0) return undefined;
  const f: Ref<SourceFile> = files[i as usize];
  return f.std && writtenAt(files, offset) - f.base < (FILE_SPAN as usize)
    ? f.file
    : undefined;
}

// The source text a span covers in the program last loaded; std's prelude is in none of its files.
export function textAt(files: Ref<SourceFile[]>, at: Ref<Span>): string {
  const i = fileIndexAt(files, at.start);
  if (i < 0) return "";
  const f: Ref<SourceFile> = files[i as usize];
  const { start, end } = writtenSpan(files, at);
  return end - f.base <= f.src.length
    ? f.src.slice((start - f.base) as i64, (end - f.base) as i64)
    : "";
}

// Whether a build may change `fish.lock`, as `fishc build --locked` says it may not, for CI;
// whether it may reach the network, which `--offline` forbids, leaving the lock and the caches;
// whether the lock is only worked out and not written, as `fishc update --dry-run` asks; and which
// registry packages `fishc update` moves past their locked versions, "all" for every one.
export type Locking = {
  locked: boolean;
  offline?: boolean;
  dryRun?: boolean;
  update?: Set<string> | "all";
  fixAdvisories?: Set<string>;
};
