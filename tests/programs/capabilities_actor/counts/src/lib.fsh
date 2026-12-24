@actor
export class Counter {
  n: i64 = 0;
  inc(): i64 {
    this.n++;
    return this.n;
  }
  reset(): void {
    this.n = 0;
  }
}
