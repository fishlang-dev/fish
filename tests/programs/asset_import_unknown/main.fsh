// An import type other than json, text, bytes and openapi is refused.
// error: an import's type 'css' isn't supported; Fish takes 'json', 'text', 'bytes' and 'openapi'
import sheet from "./main.fsh" with { type: "css" };
function main() { console.log(sheet); }
