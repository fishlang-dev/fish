// error: namespace 'geo' has no member 'secret'
import { geo } from "./index.fsh";

function main() {
  console.log(geo.secret());
}
