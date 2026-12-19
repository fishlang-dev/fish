// expect: hello-world
// expect: 3
// expect: 7
import { Text as T } from "./text.fsh";

function main() {
  console.log(T.slug("Hello World"));
  const p: T.Shapes.Point = T.Shapes.make(1, 2);
  console.log(p.x + p.y);
  console.log(T.Shapes.LIMIT);
}
