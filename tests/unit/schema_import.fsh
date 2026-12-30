// `fishc schema import`: JSON Schema Draft 7 / 2020-12 turned into Fish types, checked with fishc,
// with `oneOf`, `patternProperties`, and unrepresentable `$ref` cycles refused with a reason.
import { join } from "std:path";
import { commandNamed, usageOf } from "../../src/commands.fsh";
import { schemaImportSource } from "../../src/schemaimport.fsh";
import { fishc, removed, same, scratch, write } from "./support.fsh";

function imported(
  json: string,
  from: string = "schema.json",
  name?: string,
): { source: string } | { problem: string } {
  try {
    return schemaImportSource(JSON.parse(json), from, name);
  } catch (e) {
    assert(false, `test JSON failed to parse: ${e.message}`);
    return { problem: "" };
  }
}

function expectSource(
  json: string,
  from: string = "schema.json",
  name?: string,
): string {
  const made = imported(json, from, name);
  assert(
    "source" in made,
    `expected Fish source, got problem: ${"problem" in made ? made.problem : ""}`,
  );
  return "source" in made ? made.source : "";
}

function expectProblem(
  json: string,
  from: string = "schema.json",
  name?: string,
): string {
  const made = imported(json, from, name);
  assert(
    "problem" in made,
    `expected refusal, got source:\n${"source" in made ? made.source : ""}`,
  );
  return "problem" in made ? made.problem : "";
}

function assertChecks(source: string, label: string): void {
  const dir = scratch("fish-schema-import-");
  const file = join(dir, "types.fsh");
  write(file, `${source}\nfunction main() {}\n`);
  const checked = fishc(dir, ["check", "types.fsh"]);
  removed(dir);
  assert(
    checked.code === 0 && !checked.err.includes("error"),
    `${label} failed fishc check:\ncode ${checked.code}\nstderr:\n${checked.err}\nsource:\n${source}`,
  );
}

test("objects, nested objects, arrays, tuples, maps, required/optional fields, and description doc comments", () => {
  const schema = `{
    "title": "User Profile",
    "description": "A user record.\\nStored in JSON.",
    "type": "object",
    "required": ["id", "name", "scores", "pair", "meta"],
    "properties": {
      "id": { "type": "integer", "description": "Primary key." },
      "name": { "type": "string" },
      "active": { "type": "boolean" },
      "rating": { "type": "number" },
      "scores": { "type": "array", "items": { "type": "integer" } },
      "pair": { "type": "array", "prefixItems": [{ "type": "string" }, { "type": "integer" }] },
      "legacyPair": { "type": "array", "items": [{ "type": "boolean" }, { "type": "number" }] },
      "meta": { "type": "object", "additionalProperties": { "type": "string" } },
      "address": {
        "type": "object",
        "description": "Home address (note: */ safe).",
        "required": ["city"],
        "properties": {
          "city": { "type": "string", "description": "City name." },
          "zip": { "type": ["string", "null"] }
        }
      }
    }
  }`;
  const src = expectSource(schema, "user.schema.json");
  same(
    src,
    `// Types from user.schema.json, as \`fishc schema import user.schema.json\` wrote them.

/**
 * A user record.
 * Stored in JSON.
 */
export type UserProfile = {
  /** Primary key. */
  id: i64;
  name: string;
  active?: boolean;
  rating?: f64;
  scores: i64[];
  pair: [string, i64];
  legacyPair?: [boolean, f64];
  meta: Map<string, string>;
  /** Home address (note: * / safe). */
  address?: {
    /** City name. */
    city: string;
    zip?: string | null;
  };
};
`,
    "user profile types",
  );
  assertChecks(src, "user profile");
});

test("$defs (2020-12) and definitions (Draft 7) with local $ref, enums, const, anyOf, allOf, and nullable types", () => {
  const schema = `{
    "$defs": {
      "Base": {
        "type": "object",
        "required": ["id"],
        "properties": {
          "id": { "type": "string" }
        }
      },
      "Role": {
        "description": "Access level.",
        "enum": ["admin", "member", "guest"]
      },
      "Version": {
        "const": 2
      },
      "Pi": {
        "const": 3.14
      }
    },
    "definitions": {
      "Tag": {
        "type": "object",
        "required": ["label"],
        "properties": {
          "label": { "type": "string" },
          "note": { "type": "string", "nullable": true }
        }
      }
    },
    "allOf": [
      { "$ref": "#/$defs/Base" },
      {
        "type": "object",
        "required": ["role", "version"],
        "properties": {
          "role": { "$ref": "#/$defs/Role" },
          "version": { "$ref": "#/$defs/Version" },
          "pi": { "$ref": "#/$defs/Pi" },
          "tags": { "type": "array", "items": { "$ref": "#/definitions/Tag" } },
          "contact": {
            "anyOf": [
              { "type": "string" },
              { "type": "null" }
            ]
          }
        }
      }
    ]
  }`;
  const src = expectSource(schema, "account.json", "Account");
  same(
    src,
    `// Types from account.json, as \`fishc schema import account.json\` wrote them.

export type Base = { id: string };

/** Access level. */
export type Role = "admin" | "member" | "guest";

export type Version = 2;

export type Pi = f64;

export type Tag = { label: string; note?: string | null };

export type Account = { id: string; role: Role; version: Version; pi?: Pi; tags?: Tag[]; contact?: string | null };
`,
    "defs, definitions, allOf, anyOf, enum, const",
  );
  assertChecks(src, "defs + allOf + anyOf");
});

test("allOf with sibling properties, filename-derived root name, pure-$ref root, and $defs-only library", () => {
  const combined = `{
    "$defs": {
      "Timestamped": {
        "type": "object",
        "required": ["createdAt"],
        "properties": { "createdAt": { "type": "string" } }
      }
    },
    "allOf": [{ "$ref": "#/$defs/Timestamped" }],
    "required": ["title"],
    "properties": { "title": { "type": "string" } }
  }`;
  const src1 = expectSource(combined, "blog-post.schema.json");
  assert(
    src1.includes("export type BlogPost = { createdAt: string; title: string };"),
    `expected BlogPost merged type, got:\n${src1}`,
  );
  assertChecks(src1, "allOf with sibling properties");

  const pureRef = `{
    "$defs": {
      "Order": {
        "type": "object",
        "required": ["id"],
        "properties": { "id": { "type": "integer" } }
      }
    },
    "$ref": "#/$defs/Order"
  }`;
  const src2 = expectSource(pureRef, "order.json");
  same(
    src2,
    `// Types from order.json, as \`fishc schema import order.json\` wrote them.

export type Order = { id: i64 };
`,
    "pure $ref matching filename skips redundant alias",
  );
  assertChecks(src2, "pure $ref");

  const libOnly = `{
    "$defs": {
      "Point": {
        "type": "object",
        "required": ["x", "y"],
        "properties": { "x": { "type": "number" }, "y": { "type": "number" } }
      }
    }
  }`;
  const src3 = expectSource(libOnly, "geom.json");
  same(
    src3,
    `// Types from geom.json, as \`fishc schema import geom.json\` wrote them.

export type Point = { x: f64; y: f64 };
`,
    "$defs-only schema emits definitions without dummy root",
  );
  assertChecks(src3, "$defs-only");
});

test("valid recursive object, array, mutual, and root self-$ref schemas typecheck cleanly", () => {
  const recursive = `{
    "title": "Tree",
    "type": "object",
    "required": ["value", "children"],
    "properties": {
      "value": { "type": "string" },
      "children": { "type": "array", "items": { "$ref": "#" } },
      "node": { "$ref": "#/$defs/Node" }
    },
    "$defs": {
      "Node": {
        "type": "object",
        "required": ["name"],
        "properties": {
          "name": { "type": "string" },
          "next": { "$ref": "#/$defs/Node" },
          "parent": { "$ref": "#/$defs/Group" }
        }
      },
      "Group": {
        "type": "object",
        "properties": {
          "head": { "$ref": "#/$defs/Node" }
        }
      }
    }
  }`;
  const src = expectSource(recursive, "tree.json");
  assert(
    src.includes("export type Tree = { value: string; children: Tree[]; node?: Node };"),
    `expected recursive Tree type, got:\n${src}`,
  );
  assert(
    src.includes("export type Node = { name: string; next?: Node; parent?: Group };"),
    `expected recursive Node type, got:\n${src}`,
  );
  assertChecks(src, "recursive types");
});

test("refuses oneOf with JSON pointer path and reason", () => {
  const atRoot = expectProblem(`{"oneOf":[{"type":"string"},{"type":"integer"}]}`);
  assert(
    atRoot.includes("at #:") && atRoot.includes("'oneOf'"),
    `expected root oneOf refusal, got: ${atRoot}`,
  );

  const nested = expectProblem(`{
    "type": "object",
    "properties": {
      "payment": {
        "oneOf": [
          { "type": "object", "properties": { "card": { "type": "string" } } },
          { "type": "object", "properties": { "bank": { "type": "string" } } }
        ]
      }
    }
  }`);
  assert(
    nested.includes("at #/properties/payment:") && nested.includes("'oneOf'"),
    `expected nested oneOf refusal, got: ${nested}`,
  );

  const inDef = expectProblem(`{
    "$defs": {
      "Choice": { "oneOf": [{ "type": "string" }, { "type": "boolean" }] }
    }
  }`);
  assert(
    inDef.includes("at #/$defs/Choice:") && inDef.includes("'oneOf'"),
    `expected $defs oneOf refusal, got: ${inDef}`,
  );
});

test("refuses patternProperties with JSON pointer path and reason", () => {
  const atRoot = expectProblem(`{
    "type": "object",
    "patternProperties": { "^S_": { "type": "string" } }
  }`);
  assert(
    atRoot.includes("at #:") && atRoot.includes("'patternProperties'"),
    `expected root patternProperties refusal, got: ${atRoot}`,
  );

  const nested = expectProblem(`{
    "type": "object",
    "properties": {
      "headers": {
        "type": "object",
        "patternProperties": { "^X-": { "type": "string" } }
      }
    }
  }`);
  assert(
    nested.includes("at #/properties/headers:") &&
      nested.includes("'patternProperties'"),
    `expected nested patternProperties refusal, got: ${nested}`,
  );
});

test("refuses unrepresentable $ref cycles with exact cycle path", () => {
  // Direct self-cycle: A -> A
  const self = expectProblem(`{
    "$defs": {
      "A": { "$ref": "#/$defs/A" }
    }
  }`);
  assert(
    self.includes("#/$defs/A -> #/$defs/A"),
    `expected direct self cycle path, got: ${self}`,
  );

  // Mutual alias cycle: A -> B -> A
  const mutual = expectProblem(`{
    "$defs": {
      "A": { "$ref": "#/$defs/B" },
      "B": { "$ref": "#/$defs/A" }
    }
  }`);
  assert(
    mutual.includes("#/$defs/A -> #/$defs/B -> #/$defs/A"),
    `expected mutual alias cycle path, got: ${mutual}`,
  );

  // Union (anyOf) cycle: A -> B -> A
  const unionCycle = expectProblem(`{
    "$defs": {
      "A": { "anyOf": [{ "$ref": "#/$defs/B" }, { "type": "string" }] },
      "B": { "$ref": "#/$defs/A" }
    }
  }`);
  assert(
    unionCycle.includes("#/$defs/A -> #/$defs/B -> #/$defs/A"),
    `expected anyOf cycle path, got: ${unionCycle}`,
  );

  // allOf cycle: A -> B -> A
  const allOfCycle = expectProblem(`{
    "$defs": {
      "A": { "allOf": [{ "$ref": "#/$defs/B" }, { "type": "object", "properties": { "x": { "type": "string" } } }] },
      "B": { "allOf": [{ "$ref": "#/$defs/A" }] }
    }
  }`);
  assert(
    allOfCycle.includes("#/$defs/A -> #/$defs/B -> #/$defs/A"),
    `expected allOf cycle path, got: ${allOfCycle}`,
  );

  // Root direct self-cycle: # -> #
  const rootSelf = expectProblem(`{ "$ref": "#" }`);
  assert(
    rootSelf.includes("# -> #"),
    `expected root self cycle path, got: ${rootSelf}`,
  );

  // Unnamed pointer cycle: #/properties/a -> #/properties/a
  const unnamed = expectProblem(`{
    "type": "object",
    "properties": {
      "a": {
        "type": "object",
        "properties": {
          "b": { "$ref": "#/properties/a" }
        }
      }
    }
  }`);
  assert(
    unnamed.includes("#/properties/a -> #/properties/a"),
    `expected unnamed cycle path, got: ${unnamed}`,
  );
});

test("refuses external $ref, broken local $ref, non-object root, and invalid --name", () => {
  const ext = expectProblem(`{ "$ref": "https://example.com/user.json" }`);
  assert(
    ext.includes("at #:") && ext.includes("external '$ref'"),
    `expected external $ref refusal, got: ${ext}`,
  );

  const missing = expectProblem(`{ "$ref": "#/$defs/Missing" }`);
  assert(
    missing.includes("at #:") && missing.includes("does not resolve"),
    `expected missing $ref refusal, got: ${missing}`,
  );

  const nonObj = expectProblem(`[1, 2, 3]`);
  assert(
    nonObj.includes("isn't a JSON object"),
    `expected non-object refusal, got: ${nonObj}`,
  );

  const badName = expectProblem(`{"type": "string"}`, "s.json", "123bad");
  assert(
    badName.includes("'--name'"),
    `expected bad --name refusal, got: ${badName}`,
  );
});

test("commands.fsh advertises fishc schema import usage", () => {
  const cmd = commandNamed("schema");
  assert(cmd !== undefined, "schema command exists");
  const usage = usageOf("schema");
  assert(
    usage.includes("fishc schema import <file.json> [-o <out.fsh>] [--name <TypeName>]"),
    `expected schema import usage, got:\n${usage}`,
  );
});
