// A JSON file imported is a constant typed from its value, as the same literal written in Fish is,
// with or without the import's type, and a file imported twice is one value.
// expect: demo 8081 true
// expect: 0.5
// expect: b.example 3
// expect: red,green,blue 3
// expect: 2
import config from "./config.json";
import tags from "./tags.json" with { type: "json" };
import again from "./config.json";

function main() {
  console.log(config.name, config.port + 1, config.debug);
  console.log(config.ratio);
  console.log(config.servers[1]!.host, config.servers[0]!.weight + config.servers[1]!.weight);
  console.log(tags.join(","), tags.length);
  console.log(again.servers.length);
}
