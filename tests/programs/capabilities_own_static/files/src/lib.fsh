export interface Opens {
  static open(path: string): this;
}

export function go<T extends Opens>(like: Ref<T>): T {
  return T.open("theirs");
}

export function bare(o: Ref<{ static: string | null }>): boolean {
  return o["static"] === null;
}
