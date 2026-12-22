const source = {
  toString(): string {
    return String(unsafe { 1 });
  },
};

export const text = "at " + source;

export function one(): i64 {
  return 1;
}
