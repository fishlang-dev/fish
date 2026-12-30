import { parseArgs } from "std:util";
import { type Options, formatGreeting } from "./format.fsh";

function main() {
  const options = parseArgs<Options>();
  const out = formatGreeting(options);
  if (out !== "") console.log(out);
}
