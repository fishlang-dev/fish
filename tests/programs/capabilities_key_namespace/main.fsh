// A key in a namespace reads the namespace's const, not the file's.
// error: the package 'files' uses fs here, by 'static', which its fish.toml doesn't state
import { add } from "files";

function main(): void {
  let app = new Router();
  add(app);
}
