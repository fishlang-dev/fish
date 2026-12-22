// What a namespace import reaches is followed through what its module re-exports.
// error: the package 'files' uses unsafe here, by an unsafe expression, which its fish.toml doesn't state
import * as files from "files";

function main(): void {
  console.log(files.one());
}
