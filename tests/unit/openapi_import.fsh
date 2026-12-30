// `fishc openapi import`: YAML read as JSON, and an OpenAPI document made the server stubs of it.
import { join } from "std:path";
import { stubsSource } from "../../src/apistubs.fsh";
import { parseYaml } from "../../src/yaml.fsh";
import { fishc, ran, read, removed, same, scratch, write } from "./support.fsh";

const PETS = `openapi: 3.0.3
info:
  title: Pet Store
  version: 1.0.0
paths:
  /pets:
    get:
      operationId: listPets
      summary: List all pets
      parameters:
        - name: limit
          in: query
          required: false
          schema:
            type: integer
            format: int32
        - name: tags
          in: query
          schema: { type: array, items: { type: string } }
      responses:
        '200':
          description: A page of pets
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Pets'
    post:
      summary: >-
        Create a pet,
        named by its owner
      requestBody:
        required: true
        content:
          application/json:
            schema:
              $ref: "#/components/schemas/NewPet"
      responses:
        "201":
          description: Created
          content:
            application/json:
              schema: {$ref: '#/components/schemas/Pet'}
  /pets/{petId}:
    parameters:
    - name: petId
      in: path
      required: true
      schema:
        type: integer
    get:
      operationId: showPetById
      responses:
        '200':
          description: The pet
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Pet'
        default:
          description: unexpected error
          content:
            application/json:
              schema:
                $ref: '#/components/schemas/Error'
    delete:
      operationId: deletePet
      responses:
        '204':
          description: Gone
  /pets/{petId}/photo:
    put:
      operationId: uploadPhoto
      requestBody:
        content:
          image/png: {}
      responses:
        '200':
          description: The photo's page
          content:
            text/html: {}
  /files/{name}.json:
    get:
      responses:
        '200':
          description: a file
components:
  schemas:
    Pet:
      type: object
      required: [id, name]
      properties:
        id:
          type: integer
        name:
          type: string
        tag:
          type: string
          nullable: true
        kind:
          type: string
          enum: [dog, cat]
    NewPet:
      type: object
      required:
        - name
      properties:
        name: { type: string }
        kind: { type: string, enum: [dog, cat] }
    Pets:
      type: array
      items:
        $ref: '#/components/schemas/Pet'
    Error:
      description: |
        An error, as the server
        says it.
      type: object
      required: [code, message]
      properties:
        code: {type: integer}
        message: {type: string}
`;

const STUBS = `// The server for Pet Store, as \`fishc openapi import pets.yaml\` wrote it: a type per
// schema, and a std Router with a handler per operation, each todo() until it is written.

export type Pet = { id: i64; name: string; tag?: string | null; kind?: "dog" | "cat" };
export type NewPet = { name: string; kind?: "dog" | "cat" };
export type Pets = Pet[];
export type ErrorSchema = { code: i64; message: string };
export type ListPetsQuery = { limit?: i64; tags?: string[] };

function routes(): Router {
  let app = new Router();
  // listPets: GET /pets - List all pets
  // query: _req.query<ListPetsQuery>()
  app.get("/pets", async (_req): Promise<Pets> => {
    todo();
  });
  // POST /pets - Create a pet, named by its owner
  app.post("/pets", async (_req, _body: NewPet): Promise<Pet> => {
    todo();
  });
  // showPetById: GET /pets/{petId}
  // path: _req.params.petId (i64)
  app.get("/pets/:petId", async (_req): Promise<Pet> => {
    todo();
  });
  // deletePet: DELETE /pets/{petId}
  // path: _req.params.petId (i64)
  app.delete("/pets/:petId", async (_req): Promise<void> => {
    todo();
  });
  // uploadPhoto: PUT /pets/{petId}/photo
  // body: image/png, read from _req
  app.put("/pets/:petId/photo", async (_req): Promise<Response> => {
    todo();
  });
  // left out: GET /files/{name}.json: the router matches a path param only as a whole segment
  return app;
}

async function main(): Promise<void> throws IoError {
  const app = routes();
  await serve({ port: 3000 }, app.handler());
}
`;

// `text` read as YAML, as JSON, or the error it gives.
function yaml(text: string): string {
  try {
    return JSON.stringify(parseYaml(text));
  } catch (e) {
    return `error: ${e.message}`;
  }
}

test("YAML's scalars resolve by the core schema: null, booleans, numbers, and quoted text with its escapes", () => {
  same(
    yaml(
      "a: 1\nb: -2.5\nc: ~\nd: true\ne: 'it''s'\nf: \"tab\\there \\u00e9\"\ng: 1.2.3\nh: '200'\n",
    ),
    `{"a":1,"b":-2.5,"c":null,"d":true,"e":"it's","f":"tab\\there é","g":"1.2.3","h":"200"}`,
    "scalars",
  );
});

test("YAML's block sequences and mappings nest, compact entries and sequences at their key's indent included", () => {
  same(
    yaml("- a\n- - b\n  - c\n- k: v\n  j: w\n-\n  x: 1\n"),
    `["a",["b","c"],{"k":"v","j":"w"},{"x":1}]`,
    "a sequence of each kind of entry",
  );
  same(
    yaml('key:\n- one\n- two # comment\nother: [1, "two", {three: 3}]\n'),
    `{"key":["one","two"],"other":[1,"two",{"three":3}]}`,
    "a sequence at its key's indent, and flow collections",
  );
  same(
    yaml('---\n# doc\n"quoted key": {a: [1, 2], b: }\n...\n'),
    `{"quoted key":{"a":[1,2],"b":null}}`,
    "a quoted key, an empty flow value and the document markers",
  );
});

test("YAML's block scalars keep or fold their lines, chomped as their header says, and plain and quoted scalars fold", () => {
  same(
    yaml(
      "lit: |\n  line one\n    indented\n\n  last\nfold: >\n  a\n  b\n\n  c\nstrip: |-\n  x\n\nkeep: |+\n  y\n\nend: 1\n",
    ),
    `{"lit":"line one\\n  indented\\n\\nlast\\n","fold":"a b\\nc\\n","strip":"x","keep":"y\\n\\n","end":1}`,
    "block scalars",
  );
  same(
    yaml('plain: this is\n  folded text\n# a comment\nq: "two\n  lines"\n'),
    `{"plain":"this is folded text","q":"two lines"}`,
    "folded plain and quoted scalars",
  );
});

test("YAML that isn't read says why and where: anchors, more than one document, tabs and an unclosed sequence", () => {
  same(
    yaml("a: &x 1\n"),
    "error: line 1: anchors, aliases and tags aren't read; write the value out in full",
    "an anchor",
  );
  same(
    yaml("a: 1\n---\nb: 2\n"),
    "error: line 2: only one document is read; this file holds more",
    "two documents",
  );
  same(
    yaml("a:\n\tb: 1\n"),
    "error: line 2: YAML indents with spaces, not tabs",
    "a tab",
  );
  same(
    yaml("a: [1, 2\n"),
    "error: line 1: expected ',' or ']' in this sequence",
    "an unclosed sequence",
  );
});

test("an OpenAPI document's stubs: schema and query types, a typed handler per operation, and what the router can't match left out", () => {
  try {
    const made = stubsSource(parseYaml(PETS), "pets.yaml");
    same("source" in made ? made.source : made.problem, STUBS, "the stubs");
  } catch (e) {
    assert(false, `the document isn't read: ${e.message}`);
  }
});

test(
  "fishc openapi import writes stubs that check, prints them with no -o, and says why a file isn't a document",
  () => {
    const dir = scratch("fish-openapi-import-");
    write(join(dir, "pets.yaml"), PETS);
    write(join(dir, "old.json"), `{"swagger":"2.0","paths":{}}`);
    write(join(dir, "bad.yaml"), "a: [1\n");
    ran(
      fishc(dir, ["openapi", "import", "pets.yaml"]),
      0,
      STUBS,
      "",
      "the stubs on stdout",
    );
    ran(
      fishc(dir, ["openapi", "import", "pets.yaml", "-o", "server.fsh"]),
      0,
      "",
      "",
      "the stubs written to a file",
    );
    same(read(join(dir, "server.fsh")), STUBS, "the file -o wrote");
    const checked = fishc(dir, ["check", "server.fsh"]);
    assert(
      checked.code === 0 && !checked.err.includes("error"),
      `the stubs check:\ncode ${checked.code}\nstderr:\n${checked.err}`,
    );
    ran(
      fishc(dir, ["openapi", "import", "old.json"]),
      1,
      "",
      "fishc openapi import: 'old.json' is a Swagger 2.0 document; Fish reads OpenAPI 3.0 and 3.1, which converters such as swagger2openapi write\n",
      "a Swagger document",
    );
    ran(
      fishc(dir, ["openapi", "import", "bad.yaml"]),
      1,
      "",
      "fishc openapi import: 'bad.yaml' isn't YAML Fish reads: line 1: expected ',' or ']' in this sequence\n",
      "bad YAML",
    );
    ran(
      fishc(dir, ["openapi", "import", "pets.yaml", "--pretty"]),
      2,
      "",
      "usage: fishc openapi <file.fsh> [--pretty] [--title <title>] [--version <version>] [--strict] [-o <out>] [--diff <baseline.json>]\n       fishc openapi diff <old> <new> [--json]\n       fishc openapi import <api.yaml|api.json> [-o <out.fsh>]\n",
      "a flag it doesn't take",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);
