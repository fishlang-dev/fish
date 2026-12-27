// A macro in a dependency's own file that places its call in another package's file is still found out.
// error: the package 'files' uses net here, by 'open', which its fish.toml doesn't state
import { go } from "files";
import { hello } from "other";
import { KvStore } from "std:kv";

function main(): void {
  try {
    hello();
    go(KvStore.open("missing/own.kv"));
  } catch (e) {
    console.log(e.message);
  }
}
