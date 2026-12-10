// The order files' start-up code runs in, and which top-level statements it holds.
import { parse, type Stmt } from "../../src/parser.fsh";
import { callsMain, evaluationOrder, runsAtStartUp } from "../../src/startup.fsh";
import { same } from "./support.fsh";

test("each file runs after the files it imports, in the order it imports them, a cycle cut where it closes", () => {
  same(evaluationOrder([[1, 2], [3], [], []]).join(","), "3,1,2,0", "a tree");
  same(evaluationOrder([[1], [2], [1]]).join(","), "2,1,0", "a cycle");
  same(evaluationOrder([[], [0]]).join(","), "0,1", "a file the entry doesn't reach");
});

test("statements that run are told from declarations, and a call of main() is found", () => {
  let program: Stmt[] = [];
  try {
    program = parse("setup();\nif (x) f();\nfunction g() {}\nconst c = 1;\nmain();\nawait main();\nmain(1);\n", { last: 0 });
  } catch (e) {
    assert(false, `doesn't parse: ${e.message}`);
  }
  same(program.map((s) => (runsAtStartUp(s) ? "runs" : "declares")).join(","), "runs,runs,declares,declares,runs,runs,runs", "kinds");
  same(program.map((s) => (callsMain(s) ? "main" : "-")).join(","), "-,-,-,-,main,main,-", "main calls");
});
