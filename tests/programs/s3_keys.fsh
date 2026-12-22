// std:s3 sends a request only to the bucket and key it was given.
// case: s3_dot_segments_refused
// expect: read an S3 key can't have a '.' or '..' path segment, which would reach another object: avatars/../../private/db.sql
// expect: write an S3 key can't have a '.' or '..' path segment, which would reach another object: ../private/db.sql
// expect: delete an S3 key can't have a '.' or '..' path segment, which would reach another object: a/..
// expect: exists an S3 key can't have a '.' or '..' path segment, which would reach another object: a/./b
// expect: presign an S3 key can't have a '.' or '..' path segment, which would reach another object: ..
// expect: hosted an S3 key can't have a '.' or '..' path segment, which would reach another object: a/../b
// expect: /public/a..b
// expect: /public/...
// expect: /public/.hidden
// expect: /public/dir/.keep
// expect: /public//lead//double/
// expect: /public/a/%252e%252e/b
// expect: /public/a%5C..%5Cb
// expect: /public/a%3Fb%23../c
// expect: 8 requests
// expect: /public?list-type=2&prefix=..%2Fprivate%2F
// Refused before anything is sent; keys that only look alike arrive as bucket plus key.
import { S3Client } from "std:s3";

async function main(): Promise<void> throws IoError | AbortError {
  const seen = shared({ port: new Atomic(0), requests: new Atomic(0) });
  const server = seen.clone();
  const listening = seen.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { listening.port.store(info.port); } }, async (req: Request) => {
    server.requests.add(1);
    const at = req.url.indexOf("/", 8);
    return new Response("<CommonPrefixes><Prefix>" + req.url.slice(at).replaceAll("&", "&amp;") + "</Prefix></CommonPrefixes>");
  }));
  while (seen.port.load() === 0) await sleep(1);
  const endpoint = "http://127.0.0.1:" + String(seen.port.load());
  const s3 = new S3Client({ endpoint: endpoint, region: "us-east-1", bucket: "public", accessKeyId: "id", secretAccessKey: "secret" });
  const hosted = new S3Client({ endpoint: "https://s3.test", region: "us-east-1", bucket: "public", accessKeyId: "id", secretAccessKey: "secret", virtualHostedStyle: true });
  try {
    const f = s3.file("avatars/../../private/db.sql");
    await f.text();
  } catch (e) {
    console.log("read", e.message);
  }
  try {
    await s3.write("../private/db.sql", "x");
  } catch (e) {
    console.log("write", e.message);
  }
  try {
    await s3.delete("a/..");
  } catch (e) {
    console.log("delete", e.message);
  }
  try {
    await s3.exists("a/./b");
  } catch (e) {
    console.log("exists", e.message);
  }
  try {
    s3.presign("..");
  } catch (e) {
    console.log("presign", e.message);
  }
  try {
    hosted.presign("a/../b");
  } catch (e) {
    console.log("hosted", e.message);
  }
  try {
    for (const key of ["a..b", "...", ".hidden", "dir/.keep", "/lead//double/", "a/%2e%2e/b", "a\\..\\b", "a?b#../c"]) {
      const f = s3.file(key);
      const text = await f.text();
      console.log(text.slice(24, text.indexOf("</")));
    }
    console.log(seen.requests.load(), "requests");
    const page = await s3.list({ prefix: "../private/" });
    console.log(page.commonPrefixes[0]);
  } catch (e) {
    console.log("unexpected", e.message);
  }
}

// case: s3_empty_key_refused
// expect: an S3 key can't be empty: the request would act on the bucket itself
// expect: an S3 key can't be empty: the request would act on the bucket itself
// expect: an S3 key can't be empty: the request would act on the bucket itself
// A delete with no key would delete the bucket, and a presigned GET would list it.
import { S3Client } from "std:s3";

async function main(): Promise<void> throws IoError | AbortError {
  const s3 = new S3Client({ endpoint: "http://127.0.0.1:1", region: "us-east-1", bucket: "public", accessKeyId: "id", secretAccessKey: "secret" });
  try {
    await s3.delete("");
  } catch (e) {
    console.log(e.message);
  }
  try {
    const f = s3.file("");
    await f.text();
  } catch (e) {
    console.log(e.message);
  }
  try {
    console.log(s3.presign(""));
  } catch (e) {
    console.log(e.message);
  }
}

// case: s3_bucket_and_endpoint_refused
// expect: not a valid S3 bucket name: ..
// expect: not a valid S3 bucket name: .
// expect: not a valid S3 bucket name: evil.test/
// expect: not a valid S3 bucket name: id@evil.test?
// expect: not a valid S3 endpoint: https://s3.test/?x=1
// expect: https://my.buck-et.s3.test/a
// expect: https://s3.test/a%2Fb/a
// A bucket name can't leave its place in the path, or name another host in virtual-hosted style.
import { S3Client } from "std:s3";

function show(endpoint: string, bucket: string, hosted: boolean): void {
  const s3 = new S3Client({ endpoint: endpoint, region: "us-east-1", bucket: bucket, accessKeyId: "id", secretAccessKey: "secret", virtualHostedStyle: hosted });
  try {
    const url = s3.presign("a");
    console.log(url.slice(0, url.indexOf("?X-Amz")));
  } catch (e) {
    console.log(e.message);
  }
}

function main(): void {
  show("https://s3.test", "..", false);
  show("https://s3.test", ".", false);
  show("https://s3.test", "evil.test/", true);
  show("https://s3.test", "id@evil.test?", true);
  show("https://s3.test/?x=1", "a", false);
  show("https://s3.test", "my.buck-et", true);
  show("https://s3.test", "a/b", false);
}
