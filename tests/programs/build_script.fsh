// case: build_script_missing
// The module a build script gives, imported where the package has no build.fsh.
// error: add a 'build.fsh' beside fish.toml exporting 'function build(): string'
import { VERSION } from "build:";
function main(): void {
  console.log(VERSION);
}
