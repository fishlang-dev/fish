// LSP Type Hierarchy (LSP 3.17) unit tests: `textDocument/prepareTypeHierarchy`,
// `typeHierarchy/supertypes`, and `typeHierarchy/subtypes` across class inheritance chains,
// interface inheritance, explicit `implements`, structural interface satisfaction, and modules.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { Server, type Params } from "../../src/lsp.fsh";
import { removed, same, scratch } from "./support.fsh";

type Pos = { line: usize; character: usize };
type Range = { start: Pos; end: Pos };
type TypeHierarchyItem = {
  name: string;
  kind: usize;
  uri: string;
  range: Range;
  selectionRange: Range;
  data: { uri: string; start: usize };
};

function writeDoc(dir: string, name: string, src: string): string {
  const path = join(dir, name);
  try {
    writeFileSync(path, src);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
  return path;
}

function openDoc(server: Mut<Server>, uri: string, text: string): void {
  const params: Params = { textDocument: { uri, text } };
  try {
    server.notified("textDocument/didOpen", params);
  } catch (e) {
    assert(false, `didOpen failed: ${e.message}`);
  }
}

// The 0-based { line, character } position of `needle` (plus `shift`) in `src`.
function spot(src: string, needle: string, shift: usize = 0): Pos {
  const at = src.indexOf(needle);
  assert(at >= 0, `needle not found: ${needle}`);
  const target = (at as usize) + shift;
  let line: usize = 0;
  let col: usize = 0;
  for (let i: usize = 0; i < target; i++) {
    if (src.charCodeAt(i) === 10) {
      line += 1;
      col = 0;
    } else {
      col += 1;
    }
  }
  return { line, character: col };
}

function prepareAt(
  server: Mut<Server>,
  uri: string,
  pos: Pos,
): TypeHierarchyItem[] | null {
  const params: Params = {
    textDocument: { uri },
    position: pos,
  };
  const reply = server.request("textDocument/prepareTypeHierarchy", params);
  assert("result" in reply, "prepareTypeHierarchy request failed");
  if (!("result" in reply)) return null;
  if (reply.result === "null") return null;
  try {
    return JSON.parse<TypeHierarchyItem[]>(reply.result);
  } catch (e) {
    assert(false, `invalid prepareTypeHierarchy JSON: ${e.message}`);
    return null;
  }
}

function supertypesOf(
  server: Mut<Server>,
  item: Ref<TypeHierarchyItem>,
): TypeHierarchyItem[] {
  const params: Params = {
    item: { data: { uri: item.data.uri, start: item.data.start } },
  };
  const reply = server.request("typeHierarchy/supertypes", params);
  assert("result" in reply, "supertypes request failed");
  if (!("result" in reply)) return [];
  try {
    return JSON.parse<TypeHierarchyItem[]>(reply.result);
  } catch (e) {
    assert(false, `invalid supertypes JSON: ${e.message}`);
    return [];
  }
}

function subtypesOf(
  server: Mut<Server>,
  item: Ref<TypeHierarchyItem>,
): TypeHierarchyItem[] {
  const params: Params = {
    item: { data: { uri: item.data.uri, start: item.data.start } },
  };
  const reply = server.request("typeHierarchy/subtypes", params);
  assert("result" in reply, "subtypes request failed");
  if (!("result" in reply)) return [];
  try {
    return JSON.parse<TypeHierarchyItem[]>(reply.result);
  } catch (e) {
    assert(false, `invalid subtypes JSON: ${e.message}`);
    return [];
  }
}

function namesOf(items: Ref<TypeHierarchyItem[]>): string {
  let out: string[] = [];
  for (const it of items) out.push(`${it.name}:${it.kind}`);
  out.sort();
  return out.join(",");
}

test("initialize advertises typeHierarchyProvider capability", () => {
  let server = new Server();
  const params: Params = {};
  const reply = server.request("initialize", params);
  assert("result" in reply, "initialize failed");
  if ("result" in reply) {
    assert(
      reply.result.includes('"typeHierarchyProvider":true'),
      `expected typeHierarchyProvider in capabilities: ${reply.result}`,
    );
  }
});

test(
  "type hierarchy prepares on class declarations and references and walks extends chains",
  () => {
    const dir = scratch("fishc-lsp-th-chain-");
    const src = [
      "class Animal {",
      "  kind: string = \"animal\";",
      "}",
      "class Dog extends Animal {",
      "  breed: string = \"mutt\";",
      "}",
      "class Poodle extends Dog {",
      "  curly: boolean = true;",
      "}",
      "class Cat extends Animal {",
      "  indoor: boolean = true;",
      "}",
      "function adopt(a: Animal): Dog {",
      "  const _c = new Cat();",
      "  const _p = new Poodle();",
      "  return new Dog();",
      "}",
      "function main() {",
      "  const d = adopt(new Animal());",
      "  print(d.breed);",
      "}",
      "",
    ].join("\n");
    const path = writeDoc(dir, "chain.fsh", src);
    const uri = pathToFileURL(path).href;
    let server = new Server();
    server.notifications = [];
    openDoc(server, uri, src);

    // Prepare on class declaration.
    const animalItems = prepareAt(server, uri, spot(src, "Animal {", 2));
    assert(
      animalItems !== null && animalItems!.length === 1,
      "expected Animal item",
    );
    const animal = animalItems![0]!.clone();
    same(animal.name, "Animal", "Animal name");
    same(`${animal.kind}`, "5", "Animal kind is Class (5)");
    same(animal.uri, uri, "Animal uri");
    same(
      `${animal.selectionRange.start.line}:${animal.selectionRange.start.character}`,
      "0:6",
      "Animal selectionRange start",
    );
    same(
      `${animal.range.start.line}:${animal.range.end.line}`,
      "0:2",
      "Animal full range lines",
    );

    // Prepare on class references (extends clause, parameter type, new expression).
    const fromExtends = prepareAt(server, uri, spot(src, "extends Animal", 9));
    assert(
      fromExtends !== null && fromExtends!.length === 1,
      "expected item from extends reference",
    );
    same(fromExtends![0]!.name, "Animal", "extends reference resolves to Animal");

    const fromParam = prepareAt(server, uri, spot(src, "a: Animal", 4));
    assert(
      fromParam !== null && fromParam!.length === 1,
      "expected item from type annotation reference",
    );
    same(fromParam![0]!.name, "Animal", "param type resolves to Animal");

    const fromNew = prepareAt(server, uri, spot(src, "new Poodle()", 5));
    assert(
      fromNew !== null && fromNew!.length === 1,
      "expected item from new expression",
    );
    same(fromNew![0]!.name, "Poodle", "new expression resolves to Poodle");

    // Non-type position returns null.
    const onFn = prepareAt(server, uri, spot(src, "function adopt", 10));
    assert(onFn === null, "expected null on function name");

    // Inheritance chain: Animal -> Dog -> Poodle, Animal -> Cat.
    const dog = prepareAt(server, uri, spot(src, "Dog extends", 1))![0]!.clone();
    const poodle = fromNew![0]!.clone();

    same(namesOf(supertypesOf(server, animal)), "", "Animal has no supertypes");
    same(
      namesOf(subtypesOf(server, animal)),
      "Cat:5,Dog:5",
      "Animal direct subtypes are Dog and Cat (not Poodle)",
    );

    same(
      namesOf(supertypesOf(server, dog)),
      "Animal:5",
      "Dog supertype is Animal",
    );
    same(
      namesOf(subtypesOf(server, dog)),
      "Poodle:5",
      "Dog direct subtype is Poodle",
    );

    same(
      namesOf(supertypesOf(server, poodle)),
      "Dog:5",
      "Poodle supertype is Dog",
    );
    same(namesOf(subtypesOf(server, poodle)), "", "Poodle has no subtypes");

    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "type hierarchy resolves interface subtypes for explicit implements, structural shape, and sub-interfaces",
  () => {
    const dir = scratch("fishc-lsp-th-iface-");
    const src = [
      "interface Speaker {",
      "  name: string;",
      "  speak(): string;",
      "}",
      "interface LoudSpeaker extends Speaker {",
      "  volume: i64;",
      "}",
      "class Parrot implements Speaker {",
      "  name: string = \"Polly\";",
      "  speak(): string {",
      "    return \"squawk\";",
      "  }",
      "}",
      "class Robot {",
      "  name: string = \"R2\";",
      "  speak(): string {",
      "    return \"beep\";",
      "  }",
      "}",
      "class Megaphone {",
      "  name: string = \"Mega\";",
      "  volume: i64 = 10;",
      "  speak(): string {",
      "    return \"HELLO\";",
      "  }",
      "}",
      "class QuietBot {",
      "  name: string = \"Wall-E\";",
      "}",
      "class WrongFieldType {",
      "  name: i64 = 42;",
      "  speak(): string {",
      "    return \"nope\";",
      "  }",
      "}",
      "class WrongReturnType {",
      "  name: string = \"bad\";",
      "  speak(): i64 {",
      "    return 1;",
      "  }",
      "}",
      "class PrivateMember {",
      "  private name: string = \"hidden\";",
      "  speak(): string {",
      "    return \"shh\";",
      "  }",
      "}",
      "function greet(s: Speaker): string {",
      "  return s.speak();",
      "}",
      "function main() {",
      "  print(greet(new Parrot()));",
      "  print(new Robot().speak());",
      "  print(new Megaphone().volume);",
      "  print(new QuietBot().name);",
      "  print(new WrongFieldType().name);",
      "  print(new WrongReturnType().speak());",
      "  print(new PrivateMember().speak());",
      "}",
      "",
    ].join("\n");
    const path = writeDoc(dir, "shapes.fsh", src);
    const uri = pathToFileURL(path).href;
    let server = new Server();
    server.notifications = [];
    openDoc(server, uri, src);

    // Prepare on interface declaration and reference.
    const speakerItems = prepareAt(server, uri, spot(src, "Speaker {", 2));
    assert(
      speakerItems !== null && speakerItems!.length === 1,
      "expected Speaker item",
    );
    const speaker = speakerItems![0]!.clone();
    same(speaker.name, "Speaker", "Speaker name");
    same(`${speaker.kind}`, "11", "Speaker kind is Interface (11)");

    const fromRef = prepareAt(server, uri, spot(src, "s: Speaker", 4));
    assert(
      fromRef !== null && fromRef!.length === 1,
      "expected Speaker from param reference",
    );
    same(fromRef![0]!.name, "Speaker", "interface reference resolves to Speaker");

    const loud = prepareAt(server, uri, spot(src, "LoudSpeaker extends", 2))![0]!.clone();
    const parrot = prepareAt(server, uri, spot(src, "Parrot implements", 2))![0]!.clone();
    const robot = prepareAt(server, uri, spot(src, "Robot {", 2))![0]!.clone();
    const quiet = prepareAt(server, uri, spot(src, "QuietBot {", 2))![0]!.clone();

    // Speaker subtypes: explicit Parrot, structural Robot & Megaphone, sub-interface LoudSpeaker.
    // Excludes QuietBot (missing speak), WrongFieldType (name: i64), WrongReturnType (speak(): i64), PrivateMember.
    same(
      namesOf(subtypesOf(server, speaker)),
      "LoudSpeaker:11,Megaphone:5,Parrot:5,Robot:5",
      "Speaker subtypes include explicit, structural, and sub-interface, excluding mismatches",
    );

    // LoudSpeaker supertypes and subtypes.
    same(
      namesOf(supertypesOf(server, loud)),
      "Speaker:11",
      "LoudSpeaker supertype is Speaker",
    );
    same(
      namesOf(subtypesOf(server, loud)),
      "Megaphone:5",
      "LoudSpeaker subtype is Megaphone",
    );

    // Class supertypes include interfaces satisfied explicitly or structurally.
    same(
      namesOf(supertypesOf(server, parrot)),
      "Speaker:11",
      "Parrot supertype is Speaker",
    );
    same(
      namesOf(supertypesOf(server, robot)),
      "Speaker:11",
      "Robot structurally satisfies Speaker",
    );
    same(
      namesOf(supertypesOf(server, quiet)),
      "",
      "QuietBot satisfies no interfaces",
    );

    removed(dir);
  },
  { timeout: 120_000 },
);

test(
  "type hierarchy resolves base class and interface across imported modules",
  () => {
    const dir = scratch("fishc-lsp-th-mod-");
    const baseSrc = [
      "export interface Named {",
      "  name: string;",
      "}",
      "export class Animal {",
      "  name: string = \"animal\";",
      "}",
      "",
    ].join("\n");
    const appSrc = [
      'import { Animal, type Named } from "./base.fsh";',
      "class Lion extends Animal {",
      "  mane: boolean = true;",
      "}",
      "function label(n: Named): string {",
      "  return n.name;",
      "}",
      "function main() {",
      "  print(label(new Lion()));",
      "}",
      "",
    ].join("\n");
    const basePath = writeDoc(dir, "base.fsh", baseSrc);
    const appPath = writeDoc(dir, "app.fsh", appSrc);
    const baseUri = pathToFileURL(basePath).href;
    const appUri = pathToFileURL(appPath).href;

    let server = new Server();
    server.notifications = [];
    openDoc(server, appUri, appSrc);

    const lion = prepareAt(server, appUri, spot(appSrc, "Lion extends", 1))![0]!.clone();
    const supers = supertypesOf(server, lion);
    same(
      namesOf(supers),
      "Animal:5,Named:11",
      "Lion supertypes include imported base class Animal and inherited structural Named",
    );
    for (const s of supers)
      same(s.uri, baseUri, `${s.name} points to base.fsh`);

    const animal = supers.find((s) => s.name === "Animal")!.clone();
    same(
      namesOf(subtypesOf(server, animal)),
      "Lion:5",
      "Animal subtype across modules is Lion",
    );

    removed(dir);
  },
  { timeout: 120_000 },
);
