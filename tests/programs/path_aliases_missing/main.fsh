// An alias leading to no file is refused at the import, naming the files looked for.
// error: can't find the file './src/nothing' imports from
import { x } from "@/nothing";

function main() {
  console.log(x);
}
