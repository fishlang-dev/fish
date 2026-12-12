// The topology file: each service's place read from it, and the files it refuses.
import { mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { placesIn, topologyFileOf } from "../../src/topology.fsh";
import { removed, same, scratch } from "./support.fsh";

function refused(text: string): string {
  try {
    placesIn(text);
    return "accepted";
  } catch (e) {
    return e.message;
  }
}

test("a topology gives each service its URL, or '' when it is linked into the binary", () => {
  try {
    const places = placesIn(
      `[services.users]\nurl = "http://users:8080"\n\n[services.billing]\nlinked = true\n`,
    );
    same(
      places.get("users") ?? "-",
      "http://users:8080",
      "a service deployed apart",
    );
    same(places.get("billing") ?? "-", "", "a linked service");
    same(String(places.size), "2", "the services named");
    same(String(placesIn("").size), "0", "an empty file");
  } catch (e) {
    assert(false, e.message);
  }
});

test("a topology refuses tables, keys and values it doesn't have", () => {
  same(
    refused(`[users]\nurl = "http://a"\n`),
    "'[users]' isn't a table a topology file has; name each service as '[services.<name>]', with 'url = \"http://...\"' or 'linked = true'",
    "a table outside services",
  );
  same(
    refused(`[services.users]\nport = 3\n`),
    "a service's table takes 'url' or 'linked', not 'port'",
    "an unknown key",
  );
  same(
    refused(`[services.users]\nurl = 3\n`),
    "'url' is the base URL the service is reached at, a string such as \"http://users:8080\"",
    "a url that isn't a string",
  );
  same(
    refused(`[services.users]\nlinked = "yes"\n`),
    "'linked' is true or false",
    "linked that isn't a boolean",
  );
  same(
    refused(`[services.users]\nurl = "http://a"\nlinked = true\n`),
    "service 'users' is linked into this binary or reached at its 'url', not both; remove one of the two",
    "both",
  );
  same(
    refused(`[services.users]\nlinked = false\n`),
    "service 'users' says neither where it is reached nor that it is linked; give 'url = \"http://...\"' or 'linked = true'",
    "neither",
  );
});

test("the topology file is the nearest one up to the package's directory, or where one would go there", () => {
  const dir = scratch("topology");
  try {
    mkdirSync(join(dir, "pkg", "src"), { recursive: true });
    writeFileSync(
      join(dir, "topology.toml"),
      `[services.outside]\nlinked = true\n`,
    );
    writeFileSync(
      join(dir, "pkg", "fish.toml"),
      `[package]\nname = "pkg"\nversion = "0.1.0"\n`,
    );
    const none = topologyFileOf(join(dir, "pkg", "src", "main.fsh"));
    same(
      none !== undefined &&
        none.text === undefined &&
        none.path.endsWith(join("pkg", "topology.toml"))
        ? "absent"
        : "found",
      "absent",
      "a file above the package isn't its",
    );
    writeFileSync(
      join(dir, "pkg", "topology.toml"),
      `[services.users]\nurl = "http://users"\n`,
    );
    const found = topologyFileOf(join(dir, "pkg", "src", "main.fsh"));
    same(
      found !== undefined && found.text !== undefined ? found.text! : "-",
      `[services.users]\nurl = "http://users"\n`,
      "the package's own",
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    removed(dir);
  }
});
