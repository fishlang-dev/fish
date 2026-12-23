// A static method's key another file holds may be any name.
// error: the package 'files' uses fs here, by 'KvStore', which its fish.toml doesn't state
import { go } from "files";

function main(): void {
  console.log(go("missing/store"));
}
