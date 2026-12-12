import { dirname } from "std:path";

// The file calls are std's own rather than std:fs's, as std:test's snapshots make them, so an async
// test putting in a cassette isn't warned of blocking its thread: a test's run is its process's
// only work.

// How a cassette is used, as VCR's record modes: "once" replays the file when it exists and
// records it when it doesn't; "replay" only replays, and a missing file is an error; "record"
// always records, replacing the file. FISH_CASSETTES set to one of them overrides every cassette's.
export type CassetteMode = "once" | "replay" | "record";

// The mode, "once" by default; secret values replaced with [scrubbed] wherever a kept exchange
// holds them; and the response headers and URL query parameters whose values are scrubbed, by
// default the usual credential names. Request headers and bodies are never kept.
export type CassetteOptions = {
  mode?: CassetteMode;
  secrets?: string[];
  headers?: string[];
  params?: string[];
};

type CassetteFile = { version: i64; exchanges: __FetchExchange[] };

const SCRUBBED_HEADERS = [
  "authorization",
  "cookie",
  "proxy-authorization",
  "set-cookie",
  "x-api-key",
  "x-auth-token",
];
const SCRUBBED_PARAMS = [
  "access_token",
  "api_key",
  "apikey",
  "client_secret",
  "password",
  "secret",
  "token",
];

// A cassette in: fetch replays from it or records into it until it is dropped. Dropping one being
// recorded writes its file, so a test that panics first keeps no recording.
export class Cassette {
  readonly path: string;
  readonly recording: boolean;

  constructor(path: string, recording: boolean) {
    this.path = path;
    this.recording = recording;
  }

  [Symbol.dispose](): void {
    const tape = __fetchTapeStop();
    if (tape === null || !tape.recording) return;
    // One exchange a line, so a re-recorded cassette diffs by exchange.
    let lines: string[] = [];
    for (const one of tape.exchanges) lines.push(JSON.stringify(one));
    const text =
      lines.length === 0
        ? '{"version":1,"exchanges":[]}\n'
        : '{"version":1,"exchanges":[\n' + lines.join(",\n") + "\n]}\n";
    try {
      dirMake(dirname(tape.path), true, 0o777);
      fileWriteSync(tape.path, new TextEncoder().encode(text));
    } catch (e) {
      panic("can't write the cassette '" + tape.path + "': " + e.message);
    }
  }
}

// Puts in the cassette at path, a JSON file, for fetch to replay from or record into until the
// Cassette is dropped, as `using tape = cassette("tests/cassettes/user.json")` drops it at the end
// of its scope. One cassette is in at a time.
export function cassette(
  path: string,
  options?: CassetteOptions,
): Cassette throws IoError {
  const forced = process.env["FISH_CASSETTES"] ?? "";
  const mode = forced !== "" ? forced : (options?.mode ?? "once");
  if (mode !== "once" && mode !== "replay" && mode !== "record")
    throw new IoError(
      "FISH_CASSETTES is '" + forced + "': set it to once, replay or record",
    );
  const found = pathExists(path);
  if (mode === "replay" && !found)
    throw new IoError(
      "can't replay the cassette '" +
        path +
        "': it doesn't exist; record it with the mode \"once\" or FISH_CASSETTES=record",
    );
  const recording = mode === "record" || !found;
  let exchanges: __FetchExchange[] = [];
  if (!recording) {
    try {
      const file = JSON.parse<CassetteFile>(
        new TextDecoder().decode(fileReadSync(path)),
      );
      exchanges = file.exchanges;
    } catch (e) {
      throw new IoError("can't read the cassette '" + path + "': " + e.message);
    }
  }
  let played: boolean[] = [];
  for (let i: usize = 0; i < exchanges.length; i++) played.push(false);
  const given = options?.headers;
  const headers = lowered(given !== null ? given : SCRUBBED_HEADERS);
  const named = options?.params;
  const params = lowered(named !== null ? named : SCRUBBED_PARAMS);
  const hidden = options?.secrets;
  const secrets: string[] = hidden !== null ? hidden.clone() : [];
  if (
    !__fetchTapeStart({
      path: path.clone(),
      recording,
      exchanges,
      played,
      scrub: { secrets, headers, params },
    })
  )
    throw new IoError(
      "can't put in the cassette '" + path + "': another is in; drop it first",
    );
  return new Cassette(path, recording);
}

function lowered(names: Ref<string[]>): string[] {
  let out: string[] = [];
  for (const name of names) out.push(name.toLowerCase());
  return out;
}
