// Bytes imported are a u8[], not a string.
// error: is not assignable to type 'string'
import a from "./a.bin" with { type: "bytes" };
function main() { const s: string = a; console.log(s); }
