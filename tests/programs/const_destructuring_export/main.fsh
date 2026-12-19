// expect: example.com 443
// A destructured const exported from one file is imported by name in another.
import { host, port } from "./config.fsh";
function main() {
  console.log(host, port);
}
