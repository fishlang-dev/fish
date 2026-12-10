// Text that isn't UTF-8 is refused at the import, pointing at bytes instead.
// error: 'bad.txt' isn't valid UTF-8 text
import bad from "./bad.txt" with { type: "text" };
function main() { console.log(bad); }
