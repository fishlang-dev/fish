// case: union_lent_by_name
// expect: a1 b2 none
// A reference kept by name to a value converted for it still reads that value in later statements.
type A = { kind: "a"; g: string; next: T };
type B = { kind: "b"; g: string; next: T };
type T = A | B | undefined;
type Step = { kind: "ret"; value: T } | { kind: "thr"; value: A | B };

function text(s: Ref<Step>): string {
  const value: Ref<T> = s.value;
  return value === undefined ? "none" : value.kind + value.g;
}

function main() {
  const a: T = { kind: "a", g: "1", next: undefined };
  const b: A | B = { kind: "b", g: "2", next: undefined };
  console.log(
    text({ kind: "ret", value: a }),
    text({ kind: "thr", value: b }),
    text({ kind: "ret", value: undefined }),
  );
}
