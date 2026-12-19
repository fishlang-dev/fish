// A text file's contents are its only export.
// error: a file imported as text has its text as its only export
import { a } from "./a.txt" with { type: "text" };
function main() { console.log(a); }
