// A dependency whose fish.toml states no capabilities list is refused at what it uses, saying to add one.
// error: the package 'files' uses unsafe here, by an unsafe expression, and its fish.toml states no capabilities list; add one under [package] naming what it uses, as in capabilities = ["unsafe"]
import { one } from "files";

function main(): void {
  console.log(one());
}
