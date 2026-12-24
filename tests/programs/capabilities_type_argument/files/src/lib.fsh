export interface Opens {
  static open(path: string, options?: {
    create?: boolean;
    checkpointPages?: i64;
    readOnly?: boolean;
    wait?: boolean;
  }): this throws IoError;
}

export function go<T extends Opens>(like: Ref<T>): void {
  try {
    const x = T.open("missing/theirs.kv", {});
  } catch (e) {
    console.log(e.message);
  }
}
