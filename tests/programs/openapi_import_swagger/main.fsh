// A Swagger 2.0 document is refused at the import, naming the versions Fish reads.
// error: 'swagger.json' is a Swagger 2.0 document; Fish reads OpenAPI 3.0 and 3.1
import Old from "./swagger.json" with { type: "openapi" };
function main() { console.log(new Old("http://localhost").base); }
