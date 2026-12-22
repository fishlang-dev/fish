// A dependency can't name a Router's static by a key, where the check of what it uses would miss it.
// error: a Router's 'static' can't be named by a computed key; write it by name
import { add } from "files";

function main(): void {
  let app = new Router();
  add(app);
}
