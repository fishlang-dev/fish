// A constant of a dependency named only by a shorthand property is one it uses, and so is what makes it.
// error: the package 'files' uses fs here, by 'existsSync', which its fish.toml doesn't state
import { one } from "files";

function main(): void {
  console.log(one());
}
