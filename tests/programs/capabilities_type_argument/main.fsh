// A static method a dependency calls on a type it was given is charged with what that type needs.
// error: the package 'files' uses fs here, by 'KvStore', which its fish.toml doesn't state
import { go } from "files";
import { KvStore } from "std:kv";

function main(): void {
  try {
    go(KvStore.open("missing/own.kv"));
  } catch (e) {
    console.log(e.message);
  }
}
