
// The file at the path, relative to the directory holding fish.toml, as UTF-8 text.
export function readText(path: string): string {
  assert(false, "readText runs only while compiling: call it in a comptime block or expression, or a top-level const");
  return path;
}

// The file at the path, relative to the directory holding fish.toml, as its bytes.
export function readBytes(path: string): u8[] {
  assert(false, "readBytes runs only while compiling: call it in a comptime block or expression, or a top-level const");
  return [];
}
