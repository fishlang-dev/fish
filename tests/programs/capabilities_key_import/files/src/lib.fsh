import { method } from "./word.fsh";
import { KvStore, type KvOptions } from "std:kv";

interface Opens {
  static [method](path: string, options?: KvOptions): KvStore throws IoError;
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
