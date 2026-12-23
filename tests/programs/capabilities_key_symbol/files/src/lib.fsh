import { KvStore, type KvOptions } from "std:kv";

enum Symbol {
  made = "open",
}

interface Opens {
  static [Symbol.made](
    path: string,
    options?: KvOptions,
  ): KvStore throws IoError;
}

function opened<T extends Opens>(path: string): boolean {
  try {
    const store = T.open(path, {});
    return true;
  } catch {
    return false;
  }
}

export function go(path: string): boolean {
  return opened<KvStore>(path);
}
