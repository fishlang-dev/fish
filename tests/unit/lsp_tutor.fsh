// LSP ownership tutor tests: threshold gating, settings via initializationOptions and
// workspace/didChangeConfiguration, matching `fishc learn` exercises, and inline borrow diagrams.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { pathToFileURL } from "std:url";
import { Server, type Params } from "../../src/lsp.fsh";
import { removed, same, scratch } from "./support.fsh";

type Pos = { line: usize; character: usize };
type Range = { start: Pos; end: Pos };
type HoverResult = {
  contents: { kind: string; value: string };
};
type TutorOfferJson = {
  code: string;
  occurrences: i64;
  threshold: i64;
  exercise: string;
  file: string;
  title: string;
  command: string;
  why: string;
  hint: string;
  diagram: string;
};
type CodeActionJson = {
  title: string;
  kind?: string;
  command?: { title: string; command: string; arguments?: string[] };
  data?: { tutor?: TutorOfferJson };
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

function changeDoc(server: Mut<Server>, uri: string, text: string): void {
  const params: Params = {
    textDocument: { uri },
    contentChanges: [{ text }],
  };
  try {
    server.notified("textDocument/didChange", params);
  } catch (e) {
    assert(false, `didChange failed: ${e.message}`);
  }
}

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

function actionsAt(
  server: Mut<Server>,
  uri: string,
  pos: Ref<Pos>,
): CodeActionJson[] {
  const range: Range = {
    start: { line: pos.line, character: pos.character },
    end: { line: pos.line, character: pos.character },
  };
  const params: Params = {
    textDocument: { uri },
    range,
    context: { diagnostics: [] },
  };
  const reply = server.request("textDocument/codeAction", params);
  assert("result" in reply, "textDocument/codeAction request failed");
  if (!("result" in reply)) return [];
  try {
    return JSON.parse<CodeActionJson[]>(reply.result);
  } catch (e) {
    assert(false, `invalid codeAction JSON: ${e.message}`);
    return [];
  }
}

function hoverAt(server: Mut<Server>, uri: string, position: Ref<Pos>): string {
  const params: Params = {
    textDocument: { uri },
    position: { line: position.line, character: position.character },
  };
  const reply = server.request("textDocument/hover", params);
  assert("result" in reply, "textDocument/hover request failed");
  if (!("result" in reply)) return "";
  if (reply.result === "null") return "";
  try {
    return JSON.parse<HoverResult>(reply.result).contents.value;
  } catch (e) {
    assert(false, `invalid hover JSON: ${e.message}`);
    return "";
  }
}

function tutorRequest(
  server: Mut<Server>,
  method: string,
  uri: string,
): TutorOfferJson | undefined {
  const params: Params = { textDocument: { uri } };
  const reply = server.request(method, params);
  assert("result" in reply, `${method} request failed`);
  if (!("result" in reply) || reply.result === "null") return undefined;
  try {
    return JSON.parse<TutorOfferJson>(reply.result);
  } catch (e) {
    assert(false, `invalid ${method} JSON: ${e.message}`);
    return undefined;
  }
}

function tutorRequestAt(
  server: Mut<Server>,
  method: string,
  uri: string,
  position: Ref<Pos>,
): TutorOfferJson | undefined {
  const params: Params = {
    textDocument: { uri },
    position: { line: position.line, character: position.character },
  };
  const reply = server.request(method, params);
  assert("result" in reply, `${method} request failed`);
  if (!("result" in reply) || reply.result === "null") return undefined;
  try {
    return JSON.parse<TutorOfferJson>(reply.result);
  } catch (e) {
    assert(false, `invalid ${method} JSON: ${e.message}`);
    return undefined;
  }
}

function findLearnAction(
  actions: Ref<CodeActionJson[]>,
): CodeActionJson | undefined {
  for (const a of actions) {
    if (a.command !== undefined && a.command!.command === "fsh.learn")
      return a.clone();
  }
  return undefined;
}

test("default threshold 3 suppresses tutor on 1st and 2nd occurrence and triggers on 3rd with exercise and inline borrow diagram", () => {
  const dir = scratch("fishc-lsp-tutor-threshold-");
  const baseSrc = (tag: string): string =>
    [
      "export function total(xs: i64[]): i64 {",
      "  let t = 0;",
      "  for (const x of xs) t += x;",
      "  return t;",
      "}",
      "function main() {",
      `  const scores = [3, 4, 5]; // ${tag}`,
      "  console.log(total(scores));",
      "  console.log(scores.length);",
      "}",
      "",
    ].join("\n");

  const src1 = baseSrc("edit-1");
  const path = writeDoc(dir, "moves.fsh", src1);
  const uri = pathToFileURL(path).href;
  let server = new Server();

  // 1st occurrence: below threshold 3.
  openDoc(server, uri, src1);
  const errPos1 = spot(src1, "scores.length");
  assert(
    findLearnAction(actionsAt(server, uri, errPos1)) === undefined,
    "no tutor code action on 1st occurrence",
  );
  const hover1 = hoverAt(server, uri, errPos1);
  assert(
    !hover1.includes("Ownership tutor"),
    `hover must not include tutor on 1st occurrence:\n${hover1}`,
  );
  assert(
    tutorRequestAt(server, "fish/ownershipTutor", uri, errPos1) === undefined,
    "fish/ownershipTutor is null on 1st occurrence",
  );
  // Re-checking unchanged text must not double-count.
  same(
    String(server.tutor.countOf("E0201")),
    "1",
    "unchanged requests keep count at 1",
  );

  // 2nd occurrence: still below threshold 3.
  const src2 = baseSrc("edit-2");
  changeDoc(server, uri, src2);
  const errPos2 = spot(src2, "scores.length");
  assert(
    findLearnAction(actionsAt(server, uri, errPos2)) === undefined,
    "no tutor code action on 2nd occurrence",
  );
  same(
    String(server.tutor.countOf("E0201")),
    "2",
    "2nd edit increments count to 2",
  );

  // 3rd occurrence: reaches threshold 3 and triggers tutor.
  const src3 = baseSrc("edit-3");
  changeDoc(server, uri, src3);
  const errPos3 = spot(src3, "scores.length");
  const actions3 = actionsAt(server, uri, errPos3);
  const learn = findLearnAction(actions3);
  assert(learn !== undefined, "tutor code action offered on 3rd occurrence");
  same(
    learn!.title,
    "Practice moves: fishc learn 01_moves",
    "code action title names matching exercise",
  );
  assert(
    learn!.command !== undefined &&
      learn!.command!.arguments !== undefined &&
      learn!.command!.arguments![0] === "01_moves" &&
      learn!.command!.arguments![1] === "E0201",
    "code action command carries exercise id and error code",
  );
  assert(
    learn!.data !== undefined && learn!.data!.tutor !== undefined,
    "code action data carries tutor payload",
  );
  const diagram = learn!.data!.tutor!.diagram;
  assert(
    diagram.includes("total(scores)") &&
      diagram.includes("scores.length") &&
      diagram.includes("+-") &&
      diagram.includes("+>") &&
      diagram.includes("[E0201]"),
    `inline borrow diagram should show move and conflict lines:\n${diagram}`,
  );

  // Hover also includes the exercise and inline borrow diagram.
  const hover3 = hoverAt(server, uri, errPos3);
  assert(
    hover3.includes("**Ownership tutor** (seen 3 times)") &&
      hover3.includes("fishc learn 01_moves") &&
      hover3.includes("scores.length"),
    `hover should include tutor offer and diagram:\n${hover3}`,
  );

  // Custom LSP requests return the same offer and diagram.
  const report = tutorRequestAt(server, "fish/ownershipTutor", uri, errPos3);
  assert(report !== undefined, "fish/ownershipTutor returns offer at threshold");
  same(report!.exercise, "01_moves", "report exercise id");
  same(report!.command, "fishc learn 01_moves", "report command");
  same(String(report!.occurrences), "3", "report occurrences");
  const alias = tutorRequestAt(server, "fish/borrowDiagram", uri, errPos3);
  assert(alias !== undefined, "fish/borrowDiagram returns offer at threshold");
  same(alias!.diagram, diagram, "fish/borrowDiagram matches codeAction diagram");

  // Published diagnostic carries tutor relatedInformation.
  const pub = server.published.get(uri);
  assert(pub !== undefined && pub!.diagnostics.length > 0, "diagnostic published");
  let hasTutorRel = false;
  if (pub!.diagnostics[0]!.relatedInformation !== undefined) {
    for (const r of pub!.diagnostics[0]!.relatedInformation!) {
      if (
        r.message.includes("fishc learn 01_moves") &&
        r.message.includes("scores.length")
      )
        hasTutorRel = true;
    }
  }
  assert(
    hasTutorRel,
    "published diagnostic relatedInformation includes tutor note and diagram",
  );

  removed(dir);
});

test("custom threshold 1 triggers immediately and enabled false suppresses tutor completely", () => {
  const dir = scratch("fishc-lsp-tutor-settings-");
  const src = [
    "function main() {",
    "  const point = { x: 1, y: 2 };",
    "  point.x = 5;",
    "  console.log(point.x);",
    "}",
    "",
  ].join("\n");
  const path = writeDoc(dir, "const_err.fsh", src);
  const uri = pathToFileURL(path).href;
  const errPos = spot(src, "point.x = 5");

  // Enabled with threshold 1 via initializationOptions.
  let server = new Server();
  const initParams: Params = {
    initializationOptions: {
      ownershipTutor: { enabled: true, threshold: 1 },
    },
  };
  const initReply = server.request("initialize", initParams);
  assert("result" in initReply, "initialize succeeded");
  openDoc(server, uri, src);

  const action1 = findLearnAction(actionsAt(server, uri, errPos));
  assert(action1 !== undefined, "threshold 1 triggers on 1st occurrence");
  same(
    action1!.title,
    "Practice constants: fishc learn 05_constants",
    "E0207 maps to 05_constants",
  );
  const diag1 = action1!.data!.tutor!.diagram;
  assert(
    diag1.includes("const point = { x: 1, y: 2 };") &&
      diag1.includes("declared const here") &&
      diag1.includes("point.x = 5;") &&
      diag1.includes("[E0207]"),
    `E0207 diagram should connect const declaration to mutation:\n${diag1}`,
  );

  // Disable via workspace/didChangeConfiguration: all tutor surfaces become quiet.
  try {
    const offParams: Params = {
      settings: { fsh: { ownershipTutor: { enabled: false } } },
    };
    server.notified("workspace/didChangeConfiguration", offParams);
  } catch (e) {
    assert(false, `didChangeConfiguration failed: ${e.message}`);
  }
  assert(
    findLearnAction(actionsAt(server, uri, errPos)) === undefined,
    "enabled: false suppresses tutor code actions",
  );
  assert(
    !hoverAt(server, uri, errPos).includes("Ownership tutor"),
    "enabled: false suppresses tutor hover",
  );
  assert(
    tutorRequestAt(server, "fish/ownershipTutor", uri, errPos) === undefined,
    "enabled: false suppresses fish/ownershipTutor",
  );

  // Invalid threshold (<= 0) is ignored; re-enabling preserves threshold 1.
  try {
    const onParams: Params = {
      settings: { fsh: { ownershipTutor: { enabled: true, threshold: 0 } } },
    };
    server.notified("workspace/didChangeConfiguration", onParams);
  } catch (e) {
    assert(false, `didChangeConfiguration failed: ${e.message}`);
  }
  same(
    String(server.tutor.threshold),
    "1",
    "invalid threshold 0 preserves previous value",
  );
  assert(
    findLearnAction(actionsAt(server, uri, errPos)) !== undefined,
    "re-enabling restores tutor code action",
  );

  // Server initialized with enabled: false emits zero tutor offers even on fresh checks.
  let disabledServer = new Server();
  const disabledInitParams: Params = {
    initializationOptions: {
      ownershipTutor: { enabled: false, threshold: 1 },
    },
  };
  const initDisabled = disabledServer.request("initialize", disabledInitParams);
  assert("result" in initDisabled, "initialize disabled succeeded");
  openDoc(disabledServer, uri, src);
  assert(
    findLearnAction(actionsAt(disabledServer, uri, errPos)) === undefined,
    "initialized disabled server emits no tutor code actions",
  );
  const pubDisabled = disabledServer.published.get(uri);
  assert(pubDisabled !== undefined, "disabled server still publishes diagnostic");
  let hasDisabledTutorRel = false;
  if (pubDisabled!.diagnostics[0]!.relatedInformation !== undefined) {
    for (const r of pubDisabled!.diagnostics[0]!.relatedInformation!) {
      if (r.message.includes("Ownership tutor")) hasDisabledTutorRel = true;
    }
  }
  assert(
    !hasDisabledTutorRel,
    "disabled server emits no tutor relatedInformation",
  );

  removed(dir);
});

test("maps multiple ownership error codes to their matching fishc learn exercises and borrow diagrams", () => {
  const dir = scratch("fishc-lsp-tutor-codes-");
  let server = new Server();
  const initParams: Params = {
    initializationOptions: {
      ownershipTutor: { enabled: true, threshold: 1 },
    },
  };
  const initReply = server.request("initialize", initParams);
  assert("result" in initReply, "initialize succeeded");

  // E0203: conflicting borrows in a loop -> 04_borrows_in_loops
  const loopSrc = [
    "function main() {",
    "  let xs = [1, 2, 3];",
    "  for (const x of xs) {",
    "    if (x % 2 === 1) xs.push(x * 10);",
    "  }",
    "  console.log(xs.length);",
    "}",
    "",
  ].join("\n");
  const loopUri = pathToFileURL(writeDoc(dir, "loop.fsh", loopSrc)).href;
  openDoc(server, loopUri, loopSrc);
  const loopOffer = tutorRequest(server, "fish/ownershipTutor", loopUri);
  assert(loopOffer !== undefined, "E0203 triggers tutor offer");
  same(loopOffer!.code, "E0203", "loop error code");
  same(loopOffer!.exercise, "04_borrows_in_loops", "E0203 exercise");
  same(
    loopOffer!.command,
    "fishc learn 04_borrows_in_loops",
    "E0203 command",
  );
  assert(
    loopOffer!.diagram.includes("for (const x of xs)") &&
      loopOffer!.diagram.includes("xs.push(x * 10)") &&
      loopOffer!.diagram.includes("[E0203]"),
    `E0203 diagram:\n${loopOffer!.diagram}`,
  );

  // E0206: mutating through Ref<T> -> 03_mutable_borrows
  const mutBorrowSrc = [
    "function addGuest(list: Ref<string[]>, name: string) {",
    "  list.push(name);",
    "}",
    "function main() {",
    '  let guests = ["ana"];',
    '  addGuest(guests, "bo");',
    "}",
    "",
  ].join("\n");
  const mutUri = pathToFileURL(writeDoc(dir, "mut_borrow.fsh", mutBorrowSrc)).href;
  openDoc(server, mutUri, mutBorrowSrc);
  const mutOffer = tutorRequest(server, "fish/ownershipTutor", mutUri);
  assert(mutOffer !== undefined, "E0206 triggers tutor offer");
  same(mutOffer!.code, "E0206", "mut borrow error code");
  same(mutOffer!.exercise, "03_mutable_borrows", "E0206 exercise");
  same(
    mutOffer!.command,
    "fishc learn 03_mutable_borrows",
    "E0206 command",
  );
  assert(
    mutOffer!.diagram.includes("list: Ref<string[]>") &&
      mutOffer!.diagram.includes("list.push(name)") &&
      mutOffer!.diagram.includes("[E0206]"),
    `E0206 diagram:\n${mutOffer!.diagram}`,
  );

  // E0202: moving out of an array element -> 15_arrays_own_their_elements
  const moveOutSrc = [
    "type Point = { x: i64; y: i64 };",
    "function main() {",
    "  let points: Point[] = [{ x: 1, y: 2 }, { x: 3, y: 4 }];",
    "  const first = points[0];",
    "  console.log(first.x, points.length);",
    "}",
    "",
  ].join("\n");
  const moveOutUri = pathToFileURL(
    writeDoc(dir, "move_out.fsh", moveOutSrc),
  ).href;
  openDoc(server, moveOutUri, moveOutSrc);
  const moveOutOffer = tutorRequest(server, "fish/ownershipTutor", moveOutUri);
  assert(moveOutOffer !== undefined, "E0202 triggers tutor offer");
  same(moveOutOffer!.code, "E0202", "move out error code");
  same(
    moveOutOffer!.exercise,
    "15_arrays_own_their_elements",
    "E0202 exercise",
  );
  same(
    moveOutOffer!.command,
    "fishc learn 15_arrays_own_their_elements",
    "E0202 command",
  );
  assert(
    moveOutOffer!.diagram.includes("points[0]") &&
      moveOutOffer!.diagram.includes("[E0202]"),
    `E0202 diagram:\n${moveOutOffer!.diagram}`,
  );

  removed(dir);
});
