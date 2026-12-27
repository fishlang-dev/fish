// expect: [ 1234568, 7, 'a', [ 100 ] ] [ 1234568, 7, 'a', [ 100 ] ]
// expect: [1,"b",[2,null],{"k":"c"}]
// Another file's own `Json` beside values JSON.parse gives untyped.
import { mine } from "./tree.fsh";
import type { Json } from "./tree.fsh";
function main() {
  const one: Json = mine();
  const copies: Json[] = [one.clone()];
  console.log(one, copies[0]);
  try {
    console.log(JSON.stringify(JSON.parse('[1,"b",[2,null],{"k":"c"}]')));
  } catch (e) {
    console.log(e.message);
  }
}
