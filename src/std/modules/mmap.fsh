import { closeSync, fstatSync, openSync } from "std:fs";

export declare function fsh_rt_mmap_map(fd: i64, length: i64): i64;
export declare function fsh_rt_mmap_unmap(at: i64, length: i64): void;
declare function fsh_rt_errno_words(
  number: i64,
  code: MutPtr<u8>,
  codeSize: i64,
  text: MutPtr<u8>,
  textSize: i64,
): void;

// What a mapped view's elements may be: a number, a '@c' struct, or a fixed array of those, for
// which any bytes are a valid value. The checker holds every type argument bounded by it to that.
export interface PlainData {}

// A file mapped read-only. Its views borrow the map, so none outlives the mapping, which goes when
// the map does. A file another process shrinks while it is mapped panics at the first read past
// its new end, rather than reading pages that are gone.
export class Mmap<T extends PlainData = u8> {
  // Array headers pointing into the mapping, written in open and zeroed before the mapping goes,
  // so their own drops free nothing.
  #items: T[] = [];
  #bytes: u8[] = [];
  #at: i64 = 0;
  #length: i64 = 0;

  // The file's length in bytes, as mapped.
  get length(): i64 {
    return this.#length;
  }

  // Maps the whole file at path. items() views it from byteOffset as records of T, leaving out a
  // partial record at the end; byteOffset is a multiple of T's size, which keeps every record
  // aligned in a page-aligned mapping.
  static open<T extends PlainData = u8>(
    path: string,
    byteOffset: i64 = 0,
  ): Mmap<T> throws IoError {
    const fd = openSync(path, "r");
    let made = new Mmap<T>();
    try {
      made.#length = fstatSync(fd).size;
      if (made.#length > 0) {
        const at = unsafe { fsh_rt_mmap_map(fd, made.#length) };
        if (at < 0) throw mapFailed(at, path);
        made.#at = at;
      }
    } catch (e) {
      closeSync(fd);
      throw e;
    }
    closeSync(fd);
    const size = unsafe { nullPtr<T>().offset(1) as usize } as i64;
    assert(
      byteOffset >= 0 && byteOffset <= made.#length,
      "RangeError: Start offset " +
        String(byteOffset) +
        " is outside the bounds of the mapped file",
    );
    assert(
      byteOffset % size === 0,
      "RangeError: start offset of a mapped view should be a multiple of its element's size, " +
        String(size),
    );
    unsafe {
      viewAt(mutPtrOf(made.#bytes) as MutPtr<i64>, made.#at, made.#length);
      viewAt(
        mutPtrOf(made.#items) as MutPtr<i64>,
        made.#at + byteOffset,
        (made.#length - byteOffset) / size,
      );
    }
    return made;
  }

  // The file's bytes, read in place.
  bytes(): Ref<u8[]> {
    return this.#bytes;
  }

  // The file's records from the offset it was opened at, read in place.
  items(): Ref<T[]> {
    return this.#items;
  }

  [Symbol.dispose](this: Mut<this>) {
    unsafe {
      viewAt(mutPtrOf(this.#bytes) as MutPtr<i64>, 0, 0);
      viewAt(mutPtrOf(this.#items) as MutPtr<i64>, 0, 0);
      if (this.#at !== 0) fsh_rt_mmap_unmap(this.#at, this.#length);
    }
  }
}

// Points the array header at header to count elements at address at, as its own data.
function viewAt(header: MutPtr<i64>, at: i64, count: i64): void {
  unsafe {
    header.write(at);
    header.offset(1).write(count);
    header.offset(2).write(count);
  }
}

// As std:fs's failed: the code and words of the -errno mmap gave.
function mapFailed(result: i64, path: string): IoError {
  let code: u8[] = new Array(32).fill(0 as u8);
  let text: u8[] = new Array(200).fill(0 as u8);
  unsafe {
    fsh_rt_errno_words(-result, mutPtrOf(code[0]), 32, mutPtrOf(text[0]), 200);
  }
  const name = unsafe { fromCString(ptrOf(code[0])) };
  let e = new IoError(
    name +
      ": " +
      unsafe { fromCString(ptrOf(text[0])) } +
      ", mmap '" +
      path +
      "'",
  );
  e.code = name;
  e.syscall = "mmap";
  e.path = path;
  return e;
}
