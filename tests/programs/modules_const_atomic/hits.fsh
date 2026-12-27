export class Hits {
  n = 1;
  a: Atomic<i64> = new Atomic(3);
}
export const hits: Hits = new Hits();
export function hit() {
  hits.a.add(2);
}
