// `fishc build --python`: the stub, entry and C half generated for a file's exports, in process,
// and a module built by the native fishc and imported by python3 when one with python3-config is
// on PATH.
import { existsSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawnSync, which } from "std:child_process";
import { pythonOf, type PythonModule } from "../../src/python.fsh";
import { fishc, removed, same, scratch } from "./support.fsh";

const SAMPLE = `export type Point = { x: f64; y: f64 };
interface Tagged { name: string; score?: i32; tags: string[] }
export function add(a: i64, b: i64): i64 {
  return a + b;
}
export function small(n: u8): u8 {
  return n;
}
export function mid(p: Point, q: Point): Point {
  return { x: (p.x + q.x) / 2, y: (p.y + q.y) / 2 };
}
export function first(xs: string[]): string | null {
  return xs.length > 0 ? xs[0] : null;
}
export function tagged(t: Tagged): Tagged {
  return t;
}
export function inPlace(o: { a: i64; b?: boolean }): { a: i64; b?: boolean } {
  return o;
}
export function echoBytes(b: u8[]): u8[] {
  return b;
}
export function big(n: bigint): bigint {
  return n * 2n;
}
export function fail(message: string): void throws Error {
  throw new Error(message);
}
@allow("dead-code") function hidden(): void {}
`;

function sampleModule(): PythonModule {
  try {
    return pythonOf(SAMPLE, "./sample.fsh", "sample");
  } catch (e) {
    assert(false, `the sample: ${e.message}`);
    return { fish: "", glue: "", pyi: "" };
  }
}

test("a Python module's stub declares each export as Python sees it", () => {
  const made = sampleModule();
  same(
    made.pyi,
    `from typing import NotRequired, TypedDict

Point = TypedDict("Point", {"x": float, "y": float})
Tagged = TypedDict("Tagged", {"name": str, "score": NotRequired[int], "tags": list[str]})
_Object3 = TypedDict("_Object3", {"a": int, "b": NotRequired[bool]})

def add(a: int, b: int) -> int: ...
def small(n: int) -> int: ...
def mid(p: Point, q: Point) -> Point: ...
def first(xs: list[str]) -> str | None: ...
def tagged(t: Tagged) -> Tagged: ...
def inPlace(o: _Object3) -> _Object3: ...
def echoBytes(b: bytes) -> bytes: ...
def big(n: int) -> int: ...
def fail(message: str) -> None: ...
`,
    "the stub",
  );
  assert(
    made.fish.startsWith(
      `import { add, small, mid, first, tagged, inPlace, echoBytes, big, fail } from "./sample.fsh";`,
    ),
    "the generated entry imports every export",
  );
  assert(
    made.glue.includes(
      `fishpy_set_method(methods.offset(2), cString("mid"), fishpy_call_mid, METH_VARARGS)`,
    ),
    "the Fish glue registers each export under its own name",
  );
  assert(
    made.glue.includes(`export function PyInit_sample(): Ptr<u8>`),
    "the module's init function is named for it",
  );
  assert(
    made.glue.includes(
      "add() takes 2 positional arguments but ${given} were given",
    ),
    "a call with the wrong number of arguments is a TypeError",
  );
});

function refusal(src: string): string {
  try {
    pythonOf(src, "./x.fsh", "x");
  } catch (e) {
    return e.message;
  }
  return "";
}

test("what can't cross to Python is refused, naming why", () => {
  same(
    refusal(`export function f(x: [i64, i64]): void {}`),
    "a Python module can't pass a tuple to Python; use an object type",
    "a tuple",
  );
  same(
    refusal(
      `type Tree = { kids: Tree[] };\nexport function f(t: Tree): void {}`,
    ),
    "a Python module can't pass 'Tree' to Python; it holds itself, which a Python value can't",
    "a type holding itself",
  );
  same(
    refusal(`export async function f(): Promise<i64> { return 1; }`),
    "a Python module can't export an async function yet; export one that isn't async",
    "an async export",
  );
  same(
    refusal(`export function f<T>(x: T): void {}`),
    "a Python module can't export a generic function, which Python calls with no types; export one for each type",
    "a generic",
  );
  same(
    refusal(`function f(): void {}`),
    "a Python module has nothing for Python to call; mark functions with 'export'",
    "no exports",
  );
});

test(
  "fishc build --python writes a module python3 imports, and its stub",
  () => {
    if (which("python3-config") === null || which("python3") === null) return;
    const root = scratch("fish-python-");
    try {
      builds(root);
    } catch (e) {
      assert(false, `the module: ${e.message}`);
    }
    removed(root);
  },
  { timeout: 120_000 },
);

const CALLS = `import sample
assert sample.add(2, 40) == 42
assert sample.mid({"x": 0.0, "y": 2.0}, {"x": 4, "y": 0.0}) == {"x": 2.0, "y": 1.0}
assert sample.first([]) is None and sample.first(["a", "b"]) == "a"
assert sample.tagged({"name": "n", "tags": ["t"]}) == {"name": "n", "tags": ["t"]}
assert sample.echoBytes(b"\\x00\\xff") == b"\\x00\\xff"
assert sample.big(2**100) == 2**101
for call, kind in [(lambda: sample.small(256), OverflowError), (lambda: sample.add("1", 2), TypeError), (lambda: sample.add(1), TypeError), (lambda: sample.fail("no"), RuntimeError)]:
    try:
        call()
        raise SystemExit("no error")
    except kind:
        pass
print("ok")
`;

/** @throws {IoError} */
function builds(root: string): void {
  writeFileSync(join(root, "sample.fsh"), SAMPLE);
  const built = fishc(root, ["build", "--python", "sample.fsh"]);
  same(`${built.code} ${built.err}`, "0 ", "the build");
  assert(existsSync(join(root, "sample.abi3.so")), "no sample.abi3.so");
  same(
    readFileSync(join(root, "sample.pyi"), "utf8"),
    sampleModule().pyi,
    "the stub beside it",
  );
  writeFileSync(join(root, "calls.py"), CALLS);
  const ran = spawnSync("python3", ["calls.py"], { cwd: root });
  same(
    `${ran.status ?? -1} ${new TextDecoder().decode(ran.stdout)}${new TextDecoder().decode(ran.stderr)}`,
    "0 ok\n",
    "python3 importing it",
  );
  const named = fishc(root, [
    "build",
    "--python",
    "sample.fsh",
    "-o",
    "not-a-name.abi3.so",
  ]);
  assert(
    named.code === 1 &&
      named.err.includes("a Python module's name is an identifier"),
    `a module name that isn't an identifier: ${named.err}`,
  );
}
