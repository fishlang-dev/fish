// A private function of the same name as an export doesn't stand for it.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import { one } from "files";

function main(): void {
  console.log(one());
}
