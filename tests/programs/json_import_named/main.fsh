// As in an ES module, a JSON file's value is its only export.
// error: a JSON file's value is its only export
import { name } from "./config.json";
function main() { console.log(name); }
