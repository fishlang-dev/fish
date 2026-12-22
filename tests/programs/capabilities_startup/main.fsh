// A constant whose value is made as the program starts is one its dependency uses, though nothing names it.
// error: the package 'files' uses fs here, by 'existsSync', which its fish.toml doesn't state
import { one } from "files";

function main(): void {
  console.log(one());
}
