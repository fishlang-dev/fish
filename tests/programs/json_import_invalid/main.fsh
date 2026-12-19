// A file that isn't JSON is refused at the import, even one Fish would take as a literal.
// error: 'bad.json' isn't valid JSON
import bad from "./bad.json";
function main() { console.log(bad.a); }
