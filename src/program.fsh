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
// outside the current edition.
export type SourceFile = {
  base: usize;
  file: string;
  src: string;
  std: boolean;
  pkg?: string;
  unstable?: string[];
  edition?: Edition;
};

// The file a source offset is in, among a compilation's `files`, as written relative to the
// entry's directory.
export function fileAt(files: Ref<SourceFile[]>, offset: usize): string {
  return files.findLast((f) => offset >= f.base)?.file ?? "";
}

// The edition of the file a source offset is in, which a change made behind an edition reads
// to decide which rule the code there follows; std and code no file holds are in the current one.
export function editionAt(files: Ref<SourceFile[]>, offset: usize): Edition {
  return files.findLast((f) => offset >= f.base)?.edition ?? CURRENT_EDITION;
}

// The name std's module holding a source offset is shown by, as "std:fs", or nothing when the
// offset is in a file of the program's own, whatever that file is named. std's prelude sits past
// every file, so an offset beyond the last file's span is in none of them.
export function stdModuleAt(
  files: Ref<SourceFile[]>,
  offset: usize,
): string | undefined {
  // By index, since `findLast` would copy the whole file, its syntax tree included.
  const i = files.findLastIndex((f) => offset >= f.base);
  if (i < 0) return undefined;
  const f: Ref<SourceFile> = files[i as usize];
  return f.std && offset - f.base < (FILE_SPAN as usize) ? f.file : undefined;
}

// The source text a span covers in the program last loaded; std's prelude is in none of its files.
export function textAt(files: Ref<SourceFile[]>, at: Ref<Span>): string {
  const f = files.findLast((f) => at.start >= f.base);
  return f !== undefined && at.end - f.base <= f.src.length
    ? f.src.slice((at.start - f.base) as i64, (at.end - f.base) as i64)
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
};
