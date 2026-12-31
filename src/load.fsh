// `fishc load`: a k6-style scenario run by a driver fishc writes under its cache, which imports the
// scenario and std:load, is built as a script and kept until a source changes.
import {
  existsSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  writeFileSync,
} from "std:fs";
import { join, relative } from "std:path";
import type { CompileError } from "./diag.fsh";
import { parse, type Func, type Stmt } from "./parser.fsh";
import { sha256 } from "./scripts.fsh";
import { cacheDir } from "./target.fsh";

// A function the driver calls: whether it is async, how many parameters it takes and whether it
// declares what it throws.
export type Called = { async: boolean; params: usize; throws: boolean };
// What a scenario exports that the driver reads: `options`, `setup` and its default function.
export type Scenario = {
  options: boolean;
  setup: Called | undefined;
  iteration: Called | undefined;
};

function called(f: Ref<Func>): Called {
  return {
    async: f.async,
    params: f.params.length,
    throws: f.throws !== undefined,
  };
}

// The function `s` declares, when it declares one named `name`, or any name when `name` is empty.
function declared(s: Ref<Stmt>, name: string): Called | undefined {
  return s.kind === "function" && (name === "" || s.name === name)
    ? called(s)
    : undefined;
}

function declaresOptions(s: Ref<Stmt>): boolean {
  if (s.kind !== "let") return false;
  for (const d of s.declarations)
    if (d.target.kind === "ident" && d.target.name === "options") return true;
  return false;
}

// The scenario's exports, read from its declarations: `export const options`, `export function
// setup` and `export default function`.
/** @throws {CompileError} */
export function scenarioOf(src: string): Scenario {
  let found: Scenario = {
    options: false,
    setup: undefined,
    iteration: undefined,
  };
  for (const s of parse(src, { last: 0 })) {
    if (s.kind === "exportDefault" && s.declaration !== undefined)
      found.iteration = declared(s.declaration!, "");
    if (s.kind !== "export") continue;
    if (declaresOptions(s.body)) found.options = true;
    const setup = declared(s.body, "setup");
    if (setup !== undefined) found.setup = setup;
  }
  return found;
}

// What keeps the scenario from running, or undefined when the driver can call it.
export function unrunnable(s: Ref<Scenario>): string | undefined {
  if (s.iteration === undefined)
    return "it has no default export function; a scenario exports 'default async function (): Promise<void>', which each virtual user calls once per iteration";
  if (s.iteration!.params > 1)
    return "its default function takes more than one parameter; it takes none, or the value 'setup' gives";
  if (s.iteration!.params === 1 && s.setup === undefined)
    return "its default function takes a parameter, but nothing gives it one; export 'setup()' to make the value it takes";
  if (s.setup !== undefined && s.setup!.params > 0)
    return "its 'setup' takes parameters; it takes none";
  return undefined;
}

function awaited(f: Ref<Called>, call: string): string {
  return f.async ? `await ${call}` : call;
}

// The driver for the scenario at `path`, relative to the driver: setup's value, when there is a
// setup, goes to every iteration, and what a throwing iteration throws is counted as an error.
export function loadProgram(path: string, s: Ref<Scenario>): string {
  let names: string[] = [];
  if (s.options) names.push("options");
  if (s.setup !== undefined) names.push("setup");
  const imports = names.length === 0 ? "" : `, { ${names.join(", ")} }`;
  const data = s.iteration!.params === 1 ? "data" : "";
  const call = `${awaited(s.iteration!, `scenario(${data})`)};`;
  const body = s.iteration!.throws
    ? `      try {\n        ${call}\n      } catch (e) {\n        countError(e.message);\n      }`
    : `      ${call}`;
  const setup =
    s.setup === undefined
      ? ""
      : `    const ${data === "" ? "_data" : "data"} = ${awaited(s.setup!, "setup()")};\n`;
  return `import { mkdirSync, writeFileSync } from "std:fs";
import { countError, report, run, summaryJson, thresholdsPassed } from "std:load";
import { dirname } from "std:path";
import scenario${imports} from ${JSON.stringify(path)};

async function main(): Promise<void> {
  try {
${setup}    const summary = await run(${s.options ? "options.clone()" : "{}"}, async () => {
${body}
    });
    console.log(report(summary));
    const jsonArgs = process.argv.slice(2);
    if (jsonArgs.length > 0 && jsonArgs[0]!.length > 0) {
      const outPath = jsonArgs[0]!;
      const dir = dirname(outPath);
      if (dir.length > 0 && dir !== ".") mkdirSync(dir, { recursive: true });
      writeFileSync(outPath, summaryJson(summary) + "\\n");
    }
    if (!thresholdsPassed(summary)) process.exit(1);
  } catch (e) {
    console.error("fishc load: " + e.message);
    process.exit(1);
  }
}
`;
}

// Writes the driver for the scenario at `file` under the cache, if it isn't written already,
// giving its path.
/** @throws {IoError} */
export function writeLoadProgram(file: string, s: Ref<Scenario>): string {
  const real = realpathSync(file);
  const dir = join(cacheDir(), "load", sha256(real).slice(0, 16));
  mkdirSync(dir, { recursive: true });
  let path = relative(dir, real);
  if (!path.startsWith(".")) path = `./${path}`;
  const script = join(dir, "load.fsh");
  const text = loadProgram(path, s);
  if (!existsSync(script) || readFileSync(script, "utf8") !== text)
    writeFileSync(script, text);
  return script;
}
