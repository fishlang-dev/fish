// A JSON value is typed from the file: a string field isn't a number.
// error: type 'string' is not assignable to type 'i64'
import config from "./config.json";
function main() { const port: i64 = config.port; console.log(port); }
