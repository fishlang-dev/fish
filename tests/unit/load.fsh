// `fishc load`: a scenario's exports read in process, the driver written for them, and the command
// run as the native fishc on a scenario whose setup serves in the same program.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { loadProgram, scenarioOf, unrunnable } from "../../src/load.fsh";
import { fishc, removed, same, scratch } from "./support.fsh";

function shape(src: string): string {
  try {
    const s = scenarioOf(src);
    const fn = (
      c: { async: boolean; params: usize; throws: boolean } | undefined,
    ): string =>
      c === undefined
        ? "-"
        : `${c.async ? "async" : "sync"} ${c.params}${c.throws ? " throws" : ""}`;
    return `options ${s.options} setup ${fn(s.setup)} default ${fn(s.iteration)}`;
  } catch (e) {
    return `error ${e.message}`;
  }
}

test("a scenario's options, setup and default function are read from its exports", () => {
  same(
    shape(
      `export const options = { vus: 2 };\nexport async function setup(): Promise<string> { return "x"; }\nexport default async function (base: string): Promise<void> throws IoError {}\n`,
    ),
    "options true setup async 0 default async 1 throws",
    "all three",
  );
  same(
    shape(`export default function () {}\n`),
    "options false setup - default sync 0",
    "a default alone",
  );
  same(
    shape(`const options = {};\nfunction setup() {}\n`),
    "options false setup - default -",
    "nothing exported",
  );
});

test("a scenario the driver can't call is refused with why", () => {
  const why = (src: string): string => {
    try {
      return unrunnable(scenarioOf(src)) ?? "runs";
    } catch (e) {
      return e.message;
    }
  };
  same(
    why(`export default async function (): Promise<void> {}\n`),
    "runs",
    "a default with no parameter",
  );
  assert(
    why(`export const options = {};\n`).startsWith(
      "it has no default export function",
    ),
    "no default",
  );
  assert(
    why(
      `export default async function (base: string): Promise<void> {}\n`,
    ).startsWith(
      "its default function takes a parameter, but nothing gives it one",
    ),
    "data without setup",
  );
  assert(
    why(
      `export function setup(n: i64): i64 { return n; }\nexport default function (n: i64) {}\n`,
    ).startsWith("its 'setup' takes parameters"),
    "setup with parameters",
  );
});

test("the driver passes setup's value to each iteration and counts what one throws", () => {
  const program = loadProgram("./s.fsh", {
    options: true,
    setup: { async: true, params: 0, throws: false },
    iteration: { async: true, params: 1, throws: true },
  });
  assert(
    program.includes(`import scenario, { options, setup } from "./s.fsh";`),
    program,
  );
  assert(program.includes("const data = await setup();"), program);
  assert(program.includes("await run(options.clone(), async () => {"), program);
  assert(
    program.includes(
      "        await scenario(data);\n      } catch (e) {\n        countError(e.message);",
    ),
    program,
  );
  const plain = loadProgram("./s.fsh", {
    options: false,
    setup: undefined,
    iteration: { async: false, params: 0, throws: false },
  });
  assert(
    plain.includes(`import scenario from "./s.fsh";`) &&
      plain.includes("await run({}, async () => {\n      scenario();\n    });"),
    plain,
  );
});

const SCENARIO = `import { check, type Options } from "std:load";

export const options: Options = { stages: [{ duration: "300ms", target: 3 }, { duration: "200ms", target: 0 }] };

export async function setup(): Promise<string> {
  const found = shared({ port: new Atomic(0) });
  const seen = found.clone();
  spawn(serve({ port: 0, hostname: "127.0.0.1", onListen: (info: ServeInfo) => { seen.port.store(info.port); } }, async (req: Request) => new Response("ok", { status: req.path === "/" ? 200 : 404 })));
  while (found.port.load() === 0) await sleep(1);
  return "http://127.0.0.1:" + String(found.port.load());
}

export default async function (base: string): Promise<void> throws IoError | AbortError {
  const res = await fetch(base + "/");
  check(res, { "status is 200": (r) => r.status === 200 });
}
`;

test(
  "fishc load runs a scenario against its own server and prints the summary",
  () => {
    const dir = scratch("fish-load-");
    try {
      writeFileSync(join(dir, "scenario.fsh"), SCENARIO);
      writeFileSync(join(dir, "empty.fsh"), "export const options = {};\n");
    } catch (e) {
      assert(false, `can't write the scenarios: ${e.message}`);
    }
    const got = fishc(dir, ["load", "scenario.fsh"]);
    assert(got.code === 0, `exit ${got.code}\n${got.out}\n${got.err}`);
    assert(/checks\.+: 100\.00% \d+ passed, 0 failed/.test(got.out), got.out);
    assert(
      got.out.includes("ok status is 200: ") &&
        got.out.includes("iteration_duration") &&
        got.out.includes("p(95)=") &&
        got.out.includes("vus_max"),
      got.out,
    );
    const refused = fishc(dir, ["load", "empty.fsh"]);
    same(
      `${refused.code} ${refused.err}`,
      "2 fishc load: 'empty.fsh' isn't a scenario: it has no default export function; a scenario exports 'default async function (): Promise<void>', which each virtual user calls once per iteration\n",
      "a file with no default",
    );
    removed(dir);
  },
  { timeout: 300_000 },
);
