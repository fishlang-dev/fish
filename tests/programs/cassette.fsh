// case: cassette_record_then_replay
// expect: recording true
// expect: 200 {"name":"ada","token":"sk-live-123"}
// expect: 0,255,7
// expect: {"version":1,"exchanges":[
// expect: {"method":"GET","url":"http://HOST/user?api_key=[scrubbed]&page=2","final":"http://HOST/user?api_key=[scrubbed]&page=2","status":200,"statusText":"OK","headers":[["content-length","36"],["content-type","application/json"],["date","DATE"],["set-cookie","[scrubbed]"],["x-request-id","ID"]],"body":"{\"name\":\"ada\",\"token\":\"[scrubbed]\"}","base64":false},
// expect: {"method":"GET","url":"http://HOST/bin","final":"http://HOST/bin","status":200,"statusText":"OK","headers":[["content-length","3"],["date","DATE"],["x-request-id","ID"]],"body":"AP8H","base64":true}
// expect: ]}
// expect: recording false
// expect: 200 [scrubbed] {"name":"ada","token":"[scrubbed]"}
// expect: 0,255,7
// expect: hits 2
// The first cassette records both exchanges, scrubbing the secret, the api_key parameter and
// Set-Cookie, and keeps the binary body as base64 (the server's Date and request ID shown as DATE and ID); the second replays them with the server never
// asked again.
import { cassette } from "std:cassette";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-cassette-");
  const path = dir + "/tapes/user.json";
  const found = shared({ port: new Atomic(0), hits: new Atomic(0) });
  const kept = found.clone();
  const counted = found.clone();
  const binned = found.clone();
  let app = new Router();
  app.get("/user", async (_req: Request) => {
    counted.hits.add(1);
    let headers = new Headers();
    headers.set("content-type", "application/json");
    headers.set("set-cookie", "sid=abc");
    return new Response("{\"name\":\"ada\",\"token\":\"sk-live-123\"}", { headers });
  });
  app.get("/bin", async (_req: Request) => {
    binned.hits.add(1);
    return new Response([0 as u8, 255 as u8, 7 as u8]);
  });
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info) => { kept.port.store(info.port); } }, app.handler()));
  while (found.port.load() === 0) await sleep(1);
  const host = "127.0.0.1:" + String(found.port.load());
  {
    using tape = cassette(path, { secrets: ["sk-live-123"] });
    console.log("recording", tape.recording);
    const a = await fetch("http://" + host + "/user?api_key=k1&page=2");
    const text = await a.text();
    console.log(a.status, text);
    const b = await fetch("http://" + host + "/bin");
    const bytes = await b.bytes();
    console.log(bytes.join(","));
  }
  console.log(new TextDecoder().decode(readFileSync(path)).replaceAll(host, "HOST").replace(/\["date","[^"]*"\]/g, "[\"date\",\"DATE\"]").replace(/\["x-request-id","[^"]*"\]/g, "[\"x-request-id\",\"ID\"]").trimEnd());
  {
    using tape = cassette(path, { secrets: ["sk-live-123"] });
    console.log("recording", tape.recording);
    const a = await fetch("http://" + host + "/user?api_key=k2&page=2");
    const text = await a.text();
    console.log(a.status, a.headers.get("set-cookie"), text);
    const b = await fetch("http://" + host + "/bin");
    const bytes = await b.bytes();
    console.log(bytes.join(","));
  }
  console.log("hits", found.hits.load());
  rmSync(dir, { recursive: true });
}
// case: cassette_replay_offline
// expect: 201 Created true https://api.example.invalid/v2/user
// expect: application/json {"id":1}
// expect: 200 second
// expect: can't fetch 'https://api.example.invalid/user?token=[scrubbed]': the cassette 'CASSETTE' has no recorded GET of it left to replay; delete the cassette to record it again
// expect: can't fetch 'https://api.example.invalid/other': the cassette 'CASSETTE' has no recorded GET of it left to replay; delete the cassette to record it again
// A cassette written by hand replays with no network: the host doesn't exist. Matching scrubs the
// live URL's token as recording did, each exchange plays once in order, and a request with none
// left is an IoError.
import { cassette } from "std:cassette";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-cassette-");
  const path = dir + "/user.json";
  writeFileSync(path, `{"version":1,"exchanges":[
{"base64":false,"body":"{\\"id\\":1}","final":"https://api.example.invalid/v2/user","headers":[["content-type","application/json"]],"method":"POST","status":201,"statusText":"Created","url":"https://api.example.invalid/user?token=[scrubbed]"},
{"base64":false,"body":"second","final":"https://api.example.invalid/user?token=[scrubbed]","headers":[],"method":"GET","status":200,"statusText":"OK","url":"https://api.example.invalid/user?token=[scrubbed]"}
]}
`);
  using tape = cassette(path);
  const posted = await fetch("https://api.example.invalid/user?token=t0ps3cret", { method: "POST", body: "{}" });
  const body = await posted.text();
  console.log(posted.status, posted.statusText, posted.redirected, posted.url);
  console.log(posted.headers.get("content-type"), body);
  const got = await fetch("https://api.example.invalid/user?token=other");
  const text = await got.text();
  console.log(got.status, text);
  for (const url of ["https://api.example.invalid/user?token=again", "https://api.example.invalid/other"]) {
    try {
      await fetch(url);
    } catch (e) {
      console.log(e.message.replaceAll(path, "CASSETTE"));
    }
  }
  rmSync(dir, { recursive: true });
}
// case: cassette_modes
// expect: can't replay the cassette 'CASSETTE': it doesn't exist; record it with the mode "once" or FISH_CASSETTES=record
// expect: can't put in the cassette 'CASSETTE': another is in; drop it first
// expect: recording true
// A replay-only cassette must exist, and only one cassette is in at a time.
import { cassette } from "std:cassette";
import { mkdtempSync, rmSync } from "node:fs";
async function main(): Promise<void> throws IoError | AbortError {
  const dir = mkdtempSync("/tmp/fish-cassette-");
  const path = dir + "/missing.json";
  try {
    using tape = cassette(path, { mode: "replay" });
    console.log("recording", tape.recording);
  } catch (e) {
    console.log(e.message.replaceAll(path, "CASSETTE"));
  }
  {
    using first = cassette(path);
    try {
      using second = cassette(path);
      console.log("recording", second.recording);
    } catch (e) {
      console.log(e.message.replaceAll(path, "CASSETTE"));
    }
    console.log("recording", first.recording);
  }
  rmSync(dir, { recursive: true });
}
// case: cassette_forced_mode
// env: FISH_CASSETTES=sometimes
// expect: FISH_CASSETTES is 'sometimes': set it to once, replay or record
import { cassette } from "std:cassette";
async function main(): Promise<void> {
  try {
    using tape = cassette("/tmp/fish-cassette-unused.json");
    console.log("recording", tape.recording);
  } catch (e) {
    console.log(e.message);
  }
}
