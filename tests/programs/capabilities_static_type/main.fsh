// A dependency's class named only as a type argument runs the static method called on that type.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import { one } from "files";

function main(): void {
  console.log(one());
}
