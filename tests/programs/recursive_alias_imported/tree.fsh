export type Item = { name: string; next: Alias | null; kids: Alias[]; a: i64 };
export type Alias = Item;

export function item(name: string): Alias {
  return { name, next: null, kids: [], a: 1 };
}
