// A constant made as the program starts runs its operands' toString.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import { one } from "files";

function main(): void {
  console.log(one());
}
