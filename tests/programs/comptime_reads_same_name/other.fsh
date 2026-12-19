export function readText(path: string): string {
  return `ours ${path}`;
}
export function readBytes(path: string): u8[] {
  return [];
}
export function other(): string {
  return readBytes("y").length === 0 ? readText("x") : "";
}
