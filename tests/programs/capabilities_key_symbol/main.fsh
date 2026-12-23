// A key read from an enum named Symbol is a name, not a well-known symbol.
// error: the package 'files' uses fs here, by 'KvStore', which its fish.toml doesn't state
import { go } from "files";

function main(): void {
  console.log(go("missing/store"));
}
