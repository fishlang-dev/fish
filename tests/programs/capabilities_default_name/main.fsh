// A dependency's default export used under its own name in its file is one it uses.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import { one } from "files";

function main(): void {
  console.log(one());
}
