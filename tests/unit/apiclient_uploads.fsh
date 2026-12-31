// File uploads, URL-encoded forms, raw bytes, and skipped-operation reporting in `src/apiclient.fsh`.
import { join } from "std:path";
import { clientSource } from "../../src/apiclient.fsh";
import { fishc, ran, removed, same, scratch, write } from "./support.fsh";

const UPLOAD_SPEC = `{
  "openapi": "3.1.0",
  "info": { "title": "Uploads", "version": "1.0.0" },
  "paths": {
    "/items/{id}/upload": {
      "parameters": [
        { "name": "id", "in": "path", "required": true, "schema": { "type": "integer" } }
      ],
      "post": {
        "operationId": "uploadItem",
        "parameters": [
          { "name": "notify", "in": "query", "schema": { "type": "boolean" } }
        ],
        "requestBody": {
          "required": true,
          "content": {
            "multipart/form-data": {
              "schema": {
                "type": "object",
                "required": ["file", "title", "count", "featured"],
                "properties": {
                  "file": { "type": "string", "format": "binary" },
                  "thumb": { "type": "string", "contentMediaType": "image/png" },
                  "attachments": {
                    "type": "array",
                    "items": { "type": "string", "format": "binary" }
                  },
                  "title": { "type": "string" },
                  "count": { "type": "integer" },
                  "featured": { "type": "boolean" },
                  "tags": { "type": "array", "items": { "type": "string" } },
                  "meta": {
                    "type": "object",
                    "required": ["source"],
                    "properties": { "source": { "type": "string" } }
                  }
                }
              }
            }
          }
        },
        "responses": {
          "200": {
            "description": "uploaded",
            "content": {
              "application/json": {
                "schema": {
                  "type": "object",
                  "required": ["summary"],
                  "properties": { "summary": { "type": "string" } }
                }
              }
            }
          }
        }
      }
    },
    "/login": {
      "post": {
        "operationId": "submitForm",
        "requestBody": {
          "required": true,
          "content": {
            "application/x-www-form-urlencoded": {
              "schema": {
                "type": "object",
                "required": ["username"],
                "properties": {
                  "username": { "type": "string" },
                  "remember": { "type": "boolean" },
                  "scopes": { "type": "array", "items": { "type": "string" } }
                }
              }
            }
          }
        },
        "responses": {
          "200": {
            "description": "ok",
            "content": {
              "application/json": {
                "schema": {
                  "type": "object",
                  "required": ["contentType", "raw"],
                  "properties": {
                    "contentType": { "type": "string" },
                    "raw": { "type": "string" }
                  }
                }
              }
            }
          }
        }
      }
    },
    "/blobs/{key}": {
      "parameters": [
        { "name": "key", "in": "path", "required": true, "schema": { "type": "string" } }
      ],
      "put": {
        "operationId": "uploadRaw",
        "requestBody": {
          "required": true,
          "content": {
            "application/octet-stream": {
              "schema": { "type": "string", "format": "binary" }
            }
          }
        },
        "responses": {
          "200": {
            "description": "stored",
            "content": {
              "application/json": {
                "schema": {
                  "type": "object",
                  "required": ["contentType", "size", "text"],
                  "properties": {
                    "contentType": { "type": "string" },
                    "size": { "type": "integer" },
                    "text": { "type": "string" }
                  }
                }
              }
            }
          }
        }
      }
    },
    "/images/{key}": {
      "parameters": [
        { "name": "key", "in": "path", "required": true, "schema": { "type": "string" } }
      ],
      "put": {
        "operationId": "uploadImage",
        "requestBody": {
          "required": true,
          "content": {
            "image/*": {}
          }
        },
        "responses": {
          "200": {
            "description": "stored",
            "content": {
              "application/json": {
                "schema": {
                  "type": "object",
                  "required": ["contentType", "size"],
                  "properties": {
                    "contentType": { "type": "string" },
                    "size": { "type": "integer" }
                  }
                }
              }
            }
          }
        }
      }
    },
    "/xml": {
      "post": {
        "operationId": "submitXml",
        "requestBody": {
          "required": true,
          "content": {
            "application/xml": {
              "schema": { "type": "string" }
            }
          }
        },
        "responses": { "204": { "description": "accepted" } }
      }
    }
  }
}`;

function parseDoc(raw: string): Json {
  try {
    return JSON.parse(raw);
  } catch (e) {
    assert(false, `invalid JSON: ${e.message}`);
    return null;
  }
}

test("multipart, form-urlencoded, and raw binary operations generate typed methods and name skipped operations", () => {
  const made = clientSource(parseDoc(UPLOAD_SPEC));
  assert("source" in made, "clientSource should succeed");
  if (!("source" in made)) return;
  const src = made.source;

  assert(
    src.includes(
      "async uploadItem(id: i64, body: { file: Blob | File; thumb?: Blob | File; attachments?: (Blob | File)[]; title: string; count: i64; featured: boolean; tags?: string[]; meta?: { source: string } }, query: { notify?: boolean } = {})",
    ),
    `uploadItem signature:\n${src}`,
  );
  assert(
    src.includes('await fsh_send_body(this.base, "POST",'),
    `multipart uses fsh_send_body:\n${src}`,
  );
  assert(
    src.includes("fsh_form, null)"),
    `multipart leaves content-type unset for fetch boundary:\n${src}`,
  );
  assert(
    src.includes(
      "async submitForm(body: { username: string; remember?: boolean; scopes?: string[] })",
    ),
    `submitForm signature:\n${src}`,
  );
  assert(
    src.includes('fsh_params, "application/x-www-form-urlencoded")'),
    `form-urlencoded sets content-type:\n${src}`,
  );
  assert(
    src.includes(
      "async uploadRaw(key: string, body: Uint8Array | Blob | File)",
    ),
    `uploadRaw signature:\n${src}`,
  );
  assert(
    src.includes('"application/octet-stream")'),
    `uploadRaw sends application/octet-stream:\n${src}`,
  );
  assert(
    src.includes(
      "async uploadImage(key: string, body: Uint8Array | Blob | File)",
    ),
    `uploadImage signature:\n${src}`,
  );
  assert(
    src.includes('fsh_raw_type(body, "application/octet-stream")'),
    `wildcard binary falls back from Blob/File type:\n${src}`,
  );

  assert(
    made.skipped.length === 1,
    `expected 1 skipped operation, got ${made.skipped.length}`,
  );
  same(made.skipped[0]!.method, "POST", "skipped method");
  same(made.skipped[0]!.path, "/xml", "skipped path");
  same(made.skipped[0]!.operationId, "submitXml", "skipped operationId");
  same(
    made.skipped[0]!.reason,
    "unsupported request body media type (application/xml)",
    "skipped reason",
  );
  assert(
    src.includes(
      "// left out: POST /xml (submitXml): unsupported request body media type (application/xml)",
    ),
    `skipped operation comment in output:\n${src}`,
  );
});

test("skipped operations cover unsupported media types, non-object form schemas, and unresolved refs", () => {
  const doc = parseDoc(`{
    "openapi": "3.0.3",
    "info": { "title": "Edge", "version": "1.0.0" },
    "paths": {
      "/csv": {
        "post": {
          "requestBody": {
            "content": { "text/csv": { "schema": { "type": "string" } } }
          },
          "responses": { "204": { "description": "ok" } }
        }
      },
      "/bad-multipart": {
        "post": {
          "operationId": "badMultipart",
          "requestBody": {
            "content": { "multipart/form-data": { "schema": { "type": "string" } } }
          },
          "responses": { "204": { "description": "ok" } }
        }
      },
      "/bad-form": {
        "post": {
          "operationId": "badForm",
          "requestBody": {
            "content": { "application/x-www-form-urlencoded": { "schema": { "type": "integer" } } }
          },
          "responses": { "204": { "description": "ok" } }
        }
      },
      "/missing-ref": {
        "put": {
          "operationId": "missingRef",
          "requestBody": { "$ref": "#/components/requestBodies/DoesNotExist" },
          "responses": { "204": { "description": "ok" } }
        }
      },
      "/raw-form": {
        "post": {
          "operationId": "rawForm",
          "requestBody": {
            "content": { "multipart/form-data": {} }
          },
          "responses": { "204": { "description": "ok" } }
        }
      },
      "/raw-urlencoded": {
        "post": {
          "operationId": "rawUrlencoded",
          "requestBody": {
            "content": { "application/x-www-form-urlencoded": {} }
          },
          "responses": { "204": { "description": "ok" } }
        }
      },
      "/doc.pdf": {
        "put": {
          "operationId": "uploadPdf",
          "requestBody": {
            "content": { "application/pdf": {} }
          },
          "responses": { "204": { "description": "ok" } }
        }
      }
    }
  }`);
  const made = clientSource(doc);
  assert("source" in made, "clientSource should succeed");
  if (!("source" in made)) return;
  assert(
    made.skipped.length === 4,
    `expected 4 skipped operations, got ${made.skipped.length}`,
  );
  same(
    made.source.includes(
      "// left out: POST /csv: unsupported request body media type (text/csv)",
    )
      ? "yes"
      : "no",
    "yes",
    "anonymous skipped operation comment",
  );
  same(
    made.source.includes(
      "// left out: POST /bad-multipart (badMultipart): multipart/form-data request body schema must be an object",
    )
      ? "yes"
      : "no",
    "yes",
    "bad multipart schema comment",
  );
  same(
    made.source.includes(
      "// left out: POST /bad-form (badForm): application/x-www-form-urlencoded request body schema must be an object",
    )
      ? "yes"
      : "no",
    "yes",
    "bad form schema comment",
  );
  same(
    made.source.includes(
      "// left out: PUT /missing-ref (missingRef): unresolved requestBody $ref",
    )
      ? "yes"
      : "no",
    "yes",
    "unresolved requestBody $ref comment",
  );
  assert(
    made.source.includes("async rawForm(body: FormData)"),
    `schema-less multipart takes FormData:\n${made.source}`,
  );
  assert(
    made.source.includes("async rawUrlencoded(body: URLSearchParams)"),
    `schema-less form-urlencoded takes URLSearchParams:\n${made.source}`,
  );
  assert(
    made.source.includes("async uploadPdf(body: Uint8Array | Blob | File)"),
    `application/pdf takes raw binary:\n${made.source}`,
  );
});

test(
  "generated upload client typechecks and runs against a live Router server",
  () => {
    const made = clientSource(parseDoc(UPLOAD_SPEC));
    assert("source" in made, "clientSource should succeed");
    if (!("source" in made)) return;

    const dir = scratch("fish-apiclient-uploads-");
    // Provide fsh_segment for standalone compilation of the generated client module.
    const clientModule =
      `function fsh_segment(v: string): string { try { return encodeURIComponent(v); } catch (_e) { return v; } }\n` +
      made.source;
    write(join(dir, "client.fsh"), clientModule);

    const driver = `import Client from "./client.fsh";

async function main(): Promise<void> {
  let app = new Router();
  app.post("/items/:id/upload", async (req) => {
    const ct = req.headers.get("content-type") ?? "";
    const hasBoundary = ct.startsWith("multipart/form-data; boundary=");
    const form = await req.formData();
    let parts: string[] = [
      "id=" + req.param("id"),
      "q=" + new URL(req.url).search,
      "boundary=" + String(hasBoundary),
    ];
    for (const [name, value] of form.entries()) {
      if (typeof value === "string") {
        parts.push(name + "=" + value);
      } else {
        const text = await value.text();
        parts.push(name + "=" + value.name + ":" + value.type + ":" + text);
      }
    }
    return Response.json({ summary: parts.join("|") });
  });
  app.post("/login", async (req) => {
    const ct = req.headers.get("content-type") ?? "";
    const raw = await req.text();
    return Response.json({ contentType: ct, raw });
  });
  app.put("/blobs/:key", async (req) => {
    const ct = req.headers.get("content-type") ?? "";
    const bytes = await req.bytes();
    return Response.json({
      contentType: ct,
      size: bytes.length as i64,
      text: new TextDecoder().decode(bytes),
    });
  });
  app.put("/images/:key", async (req) => {
    const ct = req.headers.get("content-type") ?? "";
    const bytes = await req.bytes();
    if (req.param("key") === "fail") return new Response("bad image", { status: 415 });
    return Response.json({ contentType: ct, size: bytes.length as i64 });
  });

  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(
    serve(
      {
        port: 0,
        hostname: "127.0.0.1",
        onListen: (info: ServeInfo) => {
          seen.port.store(info.port);
        },
      },
      app.handler(),
    ),
  );
  while (found.port.load() === 0) await sleep(1);

  const api = new Client("http://127.0.0.1:" + String(found.port.load()));
  try {
    const up = await api.uploadItem(
      42,
      {
        file: new File(["hello file"], "hello.txt", { type: "text/plain" }),
        thumb: new Blob(["PNGDATA"], { type: "image/png" }),
        attachments: [
          new File(["a1"], "a.txt", { type: "text/plain" }),
          new Blob(["b2"], { type: "application/octet-stream" }),
        ],
        title: "Report",
        count: 3,
        featured: true,
        tags: ["one", "two"],
        meta: { source: "cli" },
      },
      { notify: true },
    );
    console.log("multipart:", up.summary);

    const form = await api.submitForm({
      username: "ada lovelace",
      remember: true,
      scopes: ["read", "write"],
    });
    console.log("form:", form.contentType, form.raw);

    const rawBytes = await api.uploadRaw("k1", new TextEncoder().encode("raw-bytes"));
    console.log("raw-u8:", rawBytes.contentType, rawBytes.size, rawBytes.text);

    const rawBlob = await api.uploadRaw("k2", new Blob(["blob-bytes"], { type: "application/octet-stream" }));
    console.log("raw-blob:", rawBlob.contentType, rawBlob.size, rawBlob.text);

    const imgBlob = await api.uploadImage("pic", new Blob(["WEBP"], { type: "image/webp" }));
    console.log("img-blob:", imgBlob.contentType, imgBlob.size);

    const imgU8 = await api.uploadImage("raw", new TextEncoder().encode("12345"));
    console.log("img-u8:", imgU8.contentType, imgU8.size);

    await api.uploadImage("fail", new TextEncoder().encode("x"));
  } catch (e) {
    console.log("err:", e.status, e.body);
  }
}
`;
    write(join(dir, "main.fsh"), driver);

    const checked = fishc(dir, ["check", "main.fsh"]);
    assert(
      checked.code === 0 && !checked.err.includes("error"),
      `generated client typechecks:\ncode ${checked.code}\nstderr:\n${checked.err}`,
    );

    const wantOut =
      `multipart: id=42|q=?notify=true|boundary=true|file=hello.txt:text/plain:hello file|thumb=blob:image/png:PNGDATA|attachments=a.txt:text/plain:a1|attachments=blob:application/octet-stream:b2|title=Report|count=3|featured=true|tags=one|tags=two|meta={"source":"cli"}\n` +
      `form: application/x-www-form-urlencoded username=ada+lovelace&remember=true&scopes=read&scopes=write\n` +
      `raw-u8: application/octet-stream 9 raw-bytes\n` +
      `raw-blob: application/octet-stream 10 blob-bytes\n` +
      `img-blob: image/webp 4\n` +
      `img-u8: application/octet-stream 5\n` +
      `err: 415 bad image\n`;

    ran(
      fishc(dir, ["run", "main.fsh"]),
      0,
      wantOut,
      "",
      "generated upload client runs end-to-end",
    );
    removed(dir);
  },
  { timeout: 180_000 },
);
