// The topology file: which of a workspace's services are linked into the binary being built and
// which are reached over HTTP, by the name each service function is declared with.
import { existsSync, readFileSync, realpathSync } from "std:fs";
import { dirname, join, relative, resolve } from "std:path";
import type { SqlSchemaFile } from "./compilation.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import { findManifest, parseToml } from "./manifest.fsh";
import { workspaceAbove } from "./workspace.fsh";

export const TOPOLOGY = "topology.toml";

function withText(written: string, path: string): SqlSchemaFile {
  try {
    return { written, path, text: readFileSync(path, "utf8") };
  } catch (_e) {
    return { written, path };
  }
}

// The topology file of the program whose entry is `entry`: the one FISH_TOPOLOGY names, so the same
// code can be built either way, else the nearest `topology.toml` from the entry's directory up to
// its workspace's root, or its package's directory outside a workspace. With none, the file is
// where one would go at the top, with no text, so a build's cache is keyed by its absence.
export function topologyFileOf(entry: string): SqlSchemaFile | undefined {
  const named = process.env.FISH_TOPOLOGY;
  if (named !== undefined && named !== "")
    return withText(named!, resolve(named!));
  let from = dirname(resolve(entry));
  try {
    from = realpathSync(from);
  } catch (_e) {
    return undefined;
  }
  let top = from;
  try {
    const ws = workspaceAbove(from);
    if (ws !== undefined) top = ws.dir;
    else {
      const manifest = findManifest(from);
      if (manifest !== undefined) top = dirname(manifest!);
    }
  } catch (_e) {}
  for (let dir = from; ; dir = dirname(dir)) {
    const path = join(dir, TOPOLOGY);
    if (existsSync(path)) return withText(TOPOLOGY, path);
    if (dir === top || dirname(dir) === dir)
      return { written: "", path: join(top, TOPOLOGY) };
  }
}

// Each service the topology names, by name: the base URL it is reached at when deployed apart, or
// "" when it is linked into this binary; none when there is no file. A file FISH_TOPOLOGY names
// that can't be read is an error at `start`..`end`, the client needing it; any other is an error
// in the file.
/** @throws {CompileError} */
export function servicePlaces(
  file: Ref<SqlSchemaFile>,
  start: usize,
  end: usize,
): Map<string, string> {
  if (file.text === undefined && file.written === "")
    return new Map<string, string>();
  if (file.text === undefined)
    throw catalogued(
      "E0516",
      "topology.unreadable",
      [file.written],
      start,
      end,
    );
  const text = file.text!;
  try {
    return placesIn(text);
  } catch (e) {
    // Shown against the topology file, as a manifest's errors are against it.
    if (e.sources.length === 0) {
      const shown = relative(resolve(), file.path);
      e.sources = [
        { base: 0, src: text, file: shown !== "" ? shown : file.path },
      ];
    }
    throw e;
  }
}

/** @throws {CompileError} */
export function placesIn(text: string): Map<string, string> {
  let places = new Map<string, string>();
  for (const [name, found] of parseToml(text)) {
    if (Array.isArray(found))
      throw catalogued(
        "E0516",
        "topology.table",
        [name],
        found[0]!.start,
        found[0]!.end,
      );
    if (name === "" && found.keys.size === 0) continue;
    const service = name.startsWith("services.") ? name.slice(9) : "";
    if (service === "" || service.includes("."))
      throw catalogued(
        "E0516",
        "topology.table",
        [name],
        found.start,
        found.end,
      );
    let url: string | undefined = undefined;
    let linked = false;
    for (const { key, value } of found.keys.values()) {
      if (key.value === "url") {
        if (typeof value.value !== "string" || value.value === "")
          throw catalogued(
            "E0516",
            "topology.urlForm",
            [],
            value.start,
            value.end,
          );
        url = `${value.value}`;
      } else if (key.value === "linked") {
        if (typeof value.value !== "boolean")
          throw catalogued(
            "E0516",
            "topology.linkedForm",
            [],
            value.start,
            value.end,
          );
        linked = value.value === true;
      } else
        throw catalogued(
          "E0516",
          "topology.key",
          [key.value],
          key.start,
          key.end,
        );
    }
    if (url !== undefined && linked)
      throw catalogued(
        "E0516",
        "topology.both",
        [service],
        found.start,
        found.end,
      );
    if (url === undefined && !linked)
      throw catalogued(
        "E0516",
        "topology.neither",
        [service],
        found.start,
        found.end,
      );
    places.set(service, url ?? "");
  }
  return places;
}
