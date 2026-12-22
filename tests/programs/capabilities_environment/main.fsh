// Setting the environment steers where std sends traces and which programs it finds.
// error: the package 'files' uses fs here, by 'process.env', which its fish.toml doesn't state
import { one } from "files";

function main(): void {
  console.log(one());
}
