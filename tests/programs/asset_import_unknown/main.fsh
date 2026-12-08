// An import type other than json, text and bytes is refused.
// error: an import's type 'css' isn't supported; Fish takes 'json', 'text' and 'bytes'
import sheet from "./main.fsh" with { type: "css" };
function main() { console.log(sheet); }
