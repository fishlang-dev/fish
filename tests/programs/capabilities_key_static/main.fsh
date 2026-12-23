// An interface's method written as a quoted key can be a Router's static.
// error: the package 'files' uses fs here, by 'static', which its fish.toml doesn't state
import { add } from "files";

function main(): void {
  let app = new Router();
  add(app);
}
