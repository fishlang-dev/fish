// expect: 3
// expect: 7
// expect: hello-world
// expect: 4
// expect: 12
import { geo, text } from "./index.fsh";

function main() {
  const p: geo.Point = geo.make(1, 2);
  console.log(p.x + p.y);
  console.log(geo.LIMIT);
  console.log(text.Text.slug("Hello World"));
  console.log(geo.area(2, 2));
  console.log(geo.base.double(6));
}
