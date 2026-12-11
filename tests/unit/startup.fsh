// The order files' start-up code runs in, and which top-level statements it holds.
import type { Ids } from "../../src/ids.fsh";
import { parse, type Stmt } from "../../src/parser.fsh";
import {
  callsMain,
  evaluationOrder,
  madeConst,
  makesAny,
  makings,
  runsAtStartUp,
} from "../../src/startup.fsh";
import { same } from "./support.fsh";

test("each file runs after the files it imports, in the order it imports them, a cycle cut where it closes", () => {
  same(evaluationOrder([[1, 2], [3], [], []]).join(","), "3,1,2,0", "a tree");
  same(evaluationOrder([[1], [2], [1]]).join(","), "2,1,0", "a cycle");
  same(
    evaluationOrder([[], [0]]).join(","),
    "0,1",
    "a file the entry doesn't reach",
  );
});

test("statements that run are told from declarations, and a call of main() is found", () => {
  let program: Stmt[] = [];
  try {
    program = parse(
      "setup();\nif (x) f();\nfunction g() {}\nconst c = 1;\nmain();\nawait main();\nmain(1);\n",
      { last: 0 },
    );
  } catch (e) {
    assert(false, `doesn't parse: ${e.message}`);
  }
  same(
    program.map((s) => (runsAtStartUp(s) ? "runs" : "declares")).join(","),
    "runs,runs,declares,declares,runs,runs,runs",
    "kinds",
  );
  same(
    program.map((s) => (callsMain(s) ? "main" : "-")).join(","),
    "-,-,-,-,main,main,-",
    "main calls",
  );
});

test("a top-level const gets a making at start-up when comptime may refuse it, in its own place", () => {
  let ids: Ids = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(
      "const a = 1 + 2;\nconst b = f();\nexport const c = await g();\nconst d = () => 1;\nconst e = lazy(() => 1);\nconst h = [a, 2];\n",
      ids,
    );
  } catch (e) {
    assert(false, `doesn't parse: ${e.message}`);
  }
  let made: string[] = [];
  for (const s of program) {
    const m = makings(ids, s);
    made.push(m.length === 0 ? "-" : (madeConst(m[0]!) ?? "?"));
  }
  same(made.join(","), "-,const b,const c,-,-,const h", "makings");
  same(
    program.map((s) => (makesAny(s) ? "y" : "n")).join(","),
    "n,y,y,n,n,y",
    "makes any",
  );
});
