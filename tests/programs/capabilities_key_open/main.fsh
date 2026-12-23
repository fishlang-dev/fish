// An interface's static method written as a quoted key is asked of a class as one written plainly is.
// error: the package 'files' uses fs here, by 'KvStore', which its fish.toml doesn't state
import { go } from "files";

function main(): void {
  console.log(go("missing/store"));
}
