import { readFileSync, realpathSync } from "std:fs";
import { isAbsolute, join, relative } from "std:path";
import { fileURLToPath } from "std:url";
import { CompileError, lineStarts, locateIn } from "./diag.fsh";
import { boundImport } from "./dynimports.fsh";
import {
  countOf,
  dependencies,
  dependencyCounts,
  formatDependencies,
  GROUPS,
  groupNames,
  groupTitle,
  type Dependencies,
} from "./deps.fsh";
import { hoistLocals } from "./locals.fsh";
import { NODE_MODULES } from "./noderesolve.fsh";
import { surveyHits } from "./migrate.fsh";
import { forEachChild, reborrowNode, type AnyNode } from "./nodes.fsh";
import {
  parse,
  type ClassMember,
  type Expr,
  type ObjectProp,
  type Param,
  type Pattern,
  type PropertyName,
  type Specifier,
  type Stmt,
  type TupleElement,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";
import {
  roleOf,
  roles,
  ROLES,
  targeted,
  type Placed,
  type Role,
} from "./roles.fsh";
import { routeSites } from "./routes.fsh";
import { LINT_RULES, type Action } from "./rules.fsh";
import { TEST_RUNNERS } from "./suites.fsh";
import {
  BUFFER_REFUSED,
  BUFFER_STATICS,
  STD_MODULES,
  stdModule,
} from "./std.fsh";
import { sources } from "./sources.fsh";
import {
  compileShare,
  TRIAL_SAMPLE_LIMIT,
  type CompileShare,
} from "./trial.fsh";
import { knownText } from "./regex.fsh";
import { IMPORT_META_MEMBERS } from "./unsupported.fsh";

export { sources } from "./sources.fsh";
export type { CompileShare } from "./trial.fsh";

// `fishc survey`: how hard an existing TypeScript project is to port, read from its syntax alone.
// The grade counts the work a person does, the migration lint's rejected constructs and guided
// rewrites; constructs Fish doesn't support yet are listed apart, as what Fish itself still needs.

export type { Action } from "./rules.fsh";
// `feature` names the planned Fish feature that lifts a rule Fish doesn't support yet; `stays` says
// why the rule still holds once that feature's item is done, so `--check-rules` keeps it.
type Rule = {
  id: string;
  action: Action;
  title: string;
  feature?: string;
  stays?: string;
};
// `module` names the Node built-in an import of one brings in, or the member a `process` finding
// reads; `member` the member of a built-in std lacks, for those whose members are found one by one.
type Example = {
  file: string;
  line: usize;
  col: usize;
  note?: string;
  module?: string;
  member?: string;
};
export type RuleCount = {
  id: string;
  action: Action;
  title: string;
  feature?: string;
  count: usize;
  examples: Example[];
};
// Files and lines of one role, every file counted whether a port targets it or not.
export type RoleCount = { files: usize; lines: usize };
// Files a port doesn't target, by the role and the rule that placed them there.
export type Apart = { role: Role; rule: string; files: string[]; lines: usize };
// `version` is raised whenever the JSON report's shape changes; 2 added `roles` and `apart`, 3
// `ported`.
export const REPORT_VERSION: usize = 3;
export type Report = {
  version: usize;
  files: usize;
  lines: usize;
  unread: { files: usize; lines: usize };
  score: f64;
  // None when less than half the lines could be read, since the score wouldn't speak for them.
  grade: string | null;
  counts: Record<Action, usize>;
  rules: RuleCount[];
  waiting: RuleCount[];
  // What the project's package.json depends on, when it has one.
  dependencies?: Dependencies;
  // The Node built-ins the project imports, the most used first, when it imports any.
  builtins?: Builtin[];
  // Every file by role, and the files the grade leaves out because a port doesn't target them.
  roles: Record<Role, RoleCount>;
  apart: Apart[];
  // The `.fsh` files already beside the TypeScript, when a port has begun.
  ported?: RoleCount;
  // Trial compile share from checking each function, class, route handler and top-level
  // statement with Fish's checker (sampled on large projects).
  compile?: CompileShare;
};
// `files` counts the files where the module still waits, `used` every file using it: by import,
// `require`, or the `Buffer` and `process` globals; `functions` what those files use of it, the
// most used first, and whether Fish has each.
export type Builtin = {
  module: string;
  files: usize;
  used: usize;
  functions: BuiltinFunction[];
  equivalent?: { name: string; planned: boolean; rewrite: boolean };
};
export type BuiltinFunction = { name: string; files: usize; fish: boolean };
// One use of a Node built-in: a member of it, or the module itself when `name` is undefined.
export type BuiltinUse = {
  module: string;
  name: string | undefined;
  fish: boolean;
};

// The lint rules the survey counts come first, from the table the lint shares, then its own.
const RULES: Rule[] = withLintRules([
  {
    id: "structuredClone",
    action: "auto",
    title: "structuredClone(x): a deep x.clone()",
  },
  {
    id: "routes",
    action: "auto",
    title:
      "Hono, Express and Fastify route registrations: Router handlers taking a Request and giving a Response, written by fishc port --skeleton",
  },
  {
    id: "testSuites",
    action: "auto",
    title:
      "Jest, Vitest and bun:test suites: test() blocks with std:test's expect, written by fishc port --tests, mocks given as guided rewrites",
  },
  {
    id: "constMutation",
    action: "auto",
    title:
      "a const array, Map, Set or object changed later: let, since a Fish const is deeply immutable",
  },
  {
    id: "parse",
    action: "unsupported",
    title: "files Fish's parser can't read",
    feature: "parser gaps",
  },
  {
    id: "unreadable",
    action: "unsupported",
    title: "files that couldn't be opened",
  },
  {
    id: "jsx",
    action: "guided",
    title:
      "JSX: an element compiles as written and gives an Html; a component React renders becomes a function that gives one",
  },
  {
    id: "moduleForms",
    action: "unsupported",
    title:
      "dynamic import() with a computed path or not bound by a declaration, re-exports of a whole package, 'import x = A.B' aliases and 'export as namespace'",
    feature: "Dynamic imports and whole-package re-exports",
  },
  {
    id: "pathAliases",
    action: "guided",
    title:
      "imports through path aliases such as '@/lib' or '~/lib': list each under [paths] in fish.toml, as tsconfig's paths, as in \"@/*\" = \"src/*\"",
  },
  {
    id: "bunModules",
    action: "unsupported",
    title: "imports of Bun's own modules such as bun:test",
    feature: "Bun's own modules",
  },
  {
    id: "nodeBuiltins",
    action: "unsupported",
    title: "imports of Node built-in modules such as node:fs",
    feature: "Node built-ins",
  },
  {
    id: "destructuring",
    action: "guided",
    title:
      "destructuring Fish can't take as written: computed keys known only at run time; name the parts",
  },
  {
    id: "localCaptures",
    action: "guided",
    title:
      "a class or enum declared inside a function that uses the function's variables: pass them to its constructor",
  },
  {
    id: "destructuringAssignment",
    action: "guided",
    title:
      "a destructuring assignment used as a value or as a for update: write it as a statement of its own",
  },
  {
    id: "nullishAssignment",
    action: "guided",
    title:
      "a '??=' assignment used as a value: write it as a statement of its own",
  },
  {
    id: "defaults",
    action: "guided",
    title:
      "a default Fish can't take as written: before a required parameter, on a parameter that may be null, or neither typed nor a literal; move it last, use '?' and default in the body, or write the type",
  },
  {
    id: "tuples",
    action: "unsupported",
    title: "a rest element beside optional elements in a tuple type",
  },
  {
    id: "spread",
    action: "guided",
    title:
      "spread arguments: Fish spreads an array argument only into a rest parameter, push, unshift, Math.max, Math.min and console's prints, or a tuple held in a variable into any parameters",
  },
  {
    id: "dynamicRegex",
    action: "reject",
    title:
      "regexes built while the program runs: Fish compiles every regex while compiling",
  },
  {
    id: "regexStrings",
    action: "guided",
    title:
      "match, matchAll and search given a pattern built at run time, and next() on matchAll: Fish takes a regex or string literal there, and matchAll gives an array",
  },
  {
    id: "regexState",
    action: "guided",
    title:
      "exec or test on a g or y regex, and lastIndex: a Fish regex keeps no state; use matchAll, execAt or testAt with the position, or drop the flag",
  },
  {
    id: "forIn",
    action: "unsupported",
    title:
      "for...in loops assigning a variable declared outside them; declare it in the loop's head",
    feature: "for...in",
  },
  {
    id: "decorators",
    action: "guided",
    title:
      "decorators: Fish runs plain TC39 (value, context) => ... decorators and macro decorators at compile time; ones needing runtime reflection (context.access, context.metadata, addInitializer, Reflect.metadata) are refused",
  },
  {
    id: "namespaces",
    action: "unsupported",
    title: "module declarations and global augmentations",
    feature: "Namespaces",
  },
  {
    id: "genericFunctionsHeld",
    action: "unsupported",
    title:
      "generic function types held in class fields, arrays or unions, which would box a family of functions",
  },
  {
    id: "cluster",
    action: "guided",
    title:
      "the cluster module: Fish's runtime runs tasks on every core, so one process serves on all of them; drop the fork and run the server once",
  },
  {
    id: "promisify",
    action: "guided",
    title:
      "util.promisify: std's I/O is already awaitable, as in node:fs/promises; wrap a callback API by hand in new Promise((resolve, reject) => ...)",
  },
  {
    id: "v8Serialize",
    action: "guided",
    title:
      "v8.serialize and v8.deserialize: give the type @derive(Json) and use JSON.stringify and JSON.parse<T>, or structuredClone(x) for a copy",
  },
  {
    id: "createRequire",
    action: "guided",
    title:
      "module.createRequire: import the package, or a JSON file with 'with { type: \"json\" }', as Fish bundles both while compiling",
  },
  {
    id: "arrayCallbacks",
    action: "guided",
    title:
      "an array method's callback taking the array as its last parameter: Fish passes the element and its index, since the array is already borrowed; use the array by its name",
  },
  {
    id: "tagged",
    action: "guided",
    title:
      "tagged templates whose tag is a method or another value: a Fish tag is the name of a top-level function, so tag with one that does what the method does",
  },
  {
    id: "process",
    action: "unsupported",
    title:
      "process members besides argv, env, exit, nextTick, platform, arch, execPath, cwd, chdir, on, once, kill, pid, hrtime, stdout.write, stderr.write and their isTTY, and process.env changed other than by = or delete",
  },
  {
    id: "bunGlobals",
    action: "unsupported",
    title:
      "Bun members besides file, stdin, write, env, argv, sleep, sleepSync, which, spawn, spawnSync, serve, version, hash, randomUUIDv7, CryptoHasher and Glob",
  },
  {
    id: "importMeta",
    action: "unsupported",
    title:
      "import.meta besides its path, file, dir, url, main, dirname and filename members",
  },
  {
    id: "timerForms",
    action: "unsupported",
    title: "more than two arguments passed on to a timer's function",
  },
  {
    id: "console",
    action: "unsupported",
    title:
      "console methods besides log, error, warn, debug, info, time, timeEnd, count, group, groupEnd, assert, trace, table and dir",
  },
  {
    id: "zod",
    action: "unsupported",
    title: "zod constructors and methods std:zod doesn't have yet",
  },
  {
    id: "json",
    action: "unsupported",
    title: "JSON.stringify replacer functions",
  },
  {
    id: "nestedFunctions",
    action: "unsupported",
    title: "generic or generator function declarations inside a function",
  },
  {
    id: "generatorExpressions",
    action: "unsupported",
    title:
      "generator function expressions, as in 'function* () {}': declare the generator at the top level",
  },
]);

function withLintRules(own: Rule[]): Rule[] {
  let out: Rule[] = [];
  for (const r of LINT_RULES)
    if (r.lintOnly !== true)
      out.push({ id: r.id, action: r.action, title: r.title });
  for (const r of own) out.push(r.clone());
  return out;
}

// The console methods Fish has.
const CONSOLE_METHODS = new Set([
  "log",
  "error",
  "warn",
  "debug",
  "info",
  "time",
  "timeEnd",
  "count",
  "group",
  "groupEnd",
  "assert",
  "trace",
  "table",
  "dir",
]);

// The zod constructors and schema methods std:zod and src/zod.fsh support.
const ZOD_CONSTRUCTORS = new Set([
  "string",
  "number",
  "boolean",
  "bigint",
  "null",
  "literal",
  "enum",
  "array",
  "object",
  "union",
  "tuple",
  "record",
]);

const ZOD_METHODS = new Set([
  "optional",
  "nullable",
  "nullish",
  "array",
  "int",
  "min",
  "max",
  "gte",
  "lte",
  "length",
  "nonempty",
  "nonnegative",
  "gt",
  "lt",
  "positive",
  "negative",
  "parse",
  "safeParse",
  "safeParseAsync",
]);

function zodImportName(
  s: Ref<Extract<Stmt, { kind: "import" }>>,
): string | undefined {
  if (s.namespace !== undefined) return s.namespace;
  if (s.named !== undefined) {
    for (const sp of s.named!)
      if (sp.name === "z") return sp.alias !== undefined ? sp.alias : "z";
  }
  return s.default;
}

function isZodSchema(
  e: Ref<Expr>,
  z: string,
  schemas: Ref<Set<string>>,
): boolean {
  if (e.kind === "ident") return schemas.has(e.name);
  if (e.kind !== "call" || e.callee.kind !== "member") return false;
  const m = e.callee.name;
  if (m === "parse" || m === "safeParse" || m === "safeParseAsync")
    return false;
  const obj: Ref<Expr> = e.callee.object;
  if (obj.kind === "ident" && obj.name === z) return true;
  return isZodSchema(obj, z, schemas);
}

// A rejected construct has no Fish equivalent and needs a redesign; a guided one, a rewrite.
function weight(a: Action): usize {
  if (a === "reject") return 10;
  if (a === "guided") return 3;
  return 0;
}

function bump(counts: Mut<Record<Action, usize>>, a: Action, by: usize) {
  switch (a) {
    case "reject":
      counts.reject += by;
      break;
    case "unsupported":
      counts.unsupported += by;
      break;
    case "guided":
      counts.guided += by;
      break;
    case "auto":
      counts.auto += by;
      break;
  }
}

// Score per 1000 lines at the top of each grade, set so published TypeScript packages spread
// across them: a careful codebase scores near 5, a library leaning on `any` near 40, a DOM
// implementation patching prototypes near 90.
const GRADES: [string, f64][] = [
  ["A", 5],
  ["B", 15],
  ["C", 40],
  ["D", 100],
];

// One file as surveyed: its non-blank lines, whether it could be read, what it shows, in
// source order, and the npm packages it imports by value, by name.
// `role` and `rule` say what part of the project it is and why.
export type FileScan = {
  file: string;
  role: Role;
  rule: string;
  lines: usize;
  read: boolean;
  findings: [string, Example][];
  uses: BuiltinUse[];
  packages: string[];
  imports: string[];
};

export function scanFiles(
  dir: string,
  fish: boolean = false,
  exclude: string[] = [],
): FileScan[] {
  let paths = sources(dir, fish, exclude);
  paths.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  let scans: FileScan[] = [];
  let placing = roles(dir);
  for (const path of paths) {
    const file = relative(dir, path);
    scans.push(scanFile(path, file, roleOf(placing, file)));
  }
  return scans;
}

// The files a port targets, the rest left out.
export function targetedFiles(dir: string, exclude: string[] = []): FileScan[] {
  return scanFiles(dir, false, exclude).filter((f) => targeted(f.role));
}

// What a failed read or parse says, or `otherwise` for what isn't an Error, as Fish's IoError isn't.
function messageOf(e: Ref<unknown>, otherwise: string): string {
  return e instanceof Error ? e.message : otherwise;
}

function example(
  file: string,
  src: string,
  starts: Ref<usize[]>,
  offset: usize,
  module: string | undefined,
  member?: string,
): Example {
  const { line, col } = locateIn(src, starts, offset);
  let e: Example = { file, line, col };
  if (module !== undefined) e.module = module;
  if (member !== undefined) e.member = member;
  return e;
}

function scanFile(path: string, file: string, placed: Placed): FileScan {
  const role = placed.role;
  const rule = placed.rule;
  let src = "";
  try {
    src = readFileSync(path, "utf8").replace(/^﻿/, "");
  } catch (e) {
    return {
      file,
      role,
      rule,
      lines: 0,
      read: false,
      findings: [
        [
          "unreadable",
          { file, line: 1, col: 1, note: messageOf(e, "it can't be opened") },
        ],
      ],
      uses: [],
      packages: [],
      imports: [],
    };
  }
  const starts = lineStarts(src);
  let lines: usize = 0;
  for (const l of src.split("\n")) if (l.trim() !== "") lines++;
  let findings: [string, Example][] = [];
  let uses: BuiltinUse[] = [];
  let packages: string[] = [];
  let imports: string[] = [];
  try {
    let ids: { last: usize } = { last: 0 };
    let program = parse(src, ids);
    let found = scan(path, program, uses, packages, imports);
    while (found.length > 0) {
      const f = found.shift()!;
      findings.push([f.id, example(file, src, starts, f.at, f.module, f.member)]);
    }
    // The reject and guided rules, A1, A3 and A8 come from the migration lint's detector. Its A2, A4 and A9
    // find only what they can fix, so the survey counts those its own wider way.
    for (const hit of surveyHits(program))
      findings.push([hit.rule, example(file, src, starts, hit.start, undefined)]);
    for (const offset of routeSites(src, program))
      findings.push(["routes", example(file, src, starts, offset, undefined)]);
    for (const offset of captures(program, ids.last))
      findings.push([
        "localCaptures",
        example(file, src, starts, offset, undefined),
      ]);
  } catch (e) {
    // A file the parser can't read, or too deeply nested to walk, adds none of its findings or
    // lines, so it can't flatter the score.
    let line: usize = 1;
    let col: usize = 1;
    if (e instanceof CompileError) {
      const at = locateIn(src, starts, e.start);
      line = at.line;
      col = at.col;
    }
    const note =
      e instanceof Error && e.name === "RangeError"
        ? "too deeply nested to read"
        : messageOf(e, "it can't be read");
    return {
      file,
      role,
      rule,
      lines,
      read: false,
      findings: [["parse", { file, line, col, note }]],
      uses: [],
      packages: [],
      imports: [],
    };
  }
  findings.sort((a, b) => {
    const byLine = (a[1].line as i64) - (b[1].line as i64);
    return byLine !== 0 ? byLine : (a[1].col as i64) - (b[1].col as i64);
  });
  return { file, role, rule, lines, read: true, findings, uses, packages, imports };
}

// What the survey finds in one file's text that the migration lint's detector doesn't: each rule at
// its offset, with what to say of it there. Throws a CompileError when the text doesn't parse.
export type Finding = {
  rule: string;
  action: Action;
  at: usize;
  message: string;
};

/** @throws {CompileError} */
export function findingsIn(path: string, src: string): Finding[] {
  let ids: { last: usize } = { last: 0 };
  let program = parse(src, ids);
  let uses: BuiltinUse[] = [];
  let packages: string[] = [];
  let imports: string[] = [];
  let found: Finding[] = [];
  for (const h of scan(path, program, uses, packages, imports))
    found.push(findingOf(h.id, h.at, h.module));
  for (const at of captures(program, ids.last))
    found.push(findingOf("localCaptures", at, undefined));
  return found;
}

function findingOf(id: string, at: usize, module: string | undefined): Finding {
  let message = TITLES.get(id) ?? id;
  if (id === "nodeBuiltins" && module !== undefined)
    message = `what this uses of node:${module} isn't in Fish yet`;
  // "Node built-ins" names no feature of its own, so a built-in nothing plans waits on nothing named.
  const feature = featureOf(id, module);
  if (feature !== undefined && feature !== FEATURES.get("nodeBuiltins"))
    message += `; it waits on ${feature}`;
  return { rule: id, action: ACTIONS.get(id) ?? "unsupported", at, message };
}

// The planned Fish features a file waits on, by title; a file the parser can't read waits on
// the parser.
export function featuresOf(f: Ref<FileScan>): string[] {
  let features = new Set<string>();
  for (const [id, example] of f.findings) {
    const feature = featureOf(id, example.module, example.member);
    if (feature !== undefined) features.add(feature);
  }
  let sorted = [...features];
  sorted.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  return sorted;
}

// The feature a finding waits on: its rule's, or for a Node built-in, the planned feature that
// replaces that module, none when std already does, and "Node built-ins" when nothing will. An
// import of a Fish std module is found only for a member std lacks, which waits on the plan item
// providing that member when it is one whose members are found one by one, else on nothing planned.
export function featureOf(
  id: string,
  module?: string,
  member?: string,
): string | undefined {
  if (id === "process" && module !== undefined) return processFeature(module);
  if (id === "zod" && module !== undefined) return `zod.${module}`;
  if (id !== "nodeBuiltins" || module === undefined) return FEATURES.get(id);
  if (member !== undefined) return memberFeature(module, member);
  const equivalent = BUILTINS.get(module);
  if (equivalent === undefined) return FEATURES.get(id);
  if (!equivalent.planned && stdModule(module) !== undefined)
    return FEATURES.get(id);
  return equivalent.planned ? equivalent.name : undefined;
}

// The plan titles that provide process members Fish lacks. Any other member waits on itself,
// which no plan item names.
const PROCESS_PLANNED = new Map<string, string>([
  ["exitCode", "process.exitCode"],
  ["hrtime", "process.hrtime"],
]);

function processFeature(member: string): string {
  const planned = PROCESS_PLANNED.get(member);
  return planned !== undefined ? planned : `process.${member}`;
}

// The built-ins whose members std lacks are found one by one, each waiting on its own plan item,
// and whose std counterpart is described by what it exports.
const MEMBER_MODULES = ["fs", "fs/promises", "path", "util", "os"];

// The plan titles that provide members of those built-ins std lacks; any other member waits on
// itself, which no plan item names.
const MEMBERS_PLANNED = new Map<string, string>([
  ["path.posix", "path.posix, sep and delimiter"],
  ["util.promisify", "Survey guidance for modules Fish replaces by design"],
]);

function memberFeature(module: string, member: string): string {
  const planned = MEMBERS_PLANNED.get(`${module}.${member}`);
  return planned !== undefined ? planned : `${module}.${member}`;
}

// What replaces each Node built-in in Fish: std, only where std covers what the module is used
// for, a planned feature by its title, or a rewrite where Fish does the module's job another way.
// A subpath is looked up before its module, and a member filed on its own as `module.name`. Those
// in MEMBER_MODULES are named alone here; the report lists what they have from std's exports.
type Equivalent = { name: string; planned: boolean; rewrite: boolean };
const STD = (name: string): Equivalent => ({
  name,
  planned: false,
  rewrite: false,
});
const PLANNED = (title: string): Equivalent => ({
  name: title,
  planned: true,
  rewrite: false,
});
const REWRITE = (how: string): Equivalent => ({
  name: how,
  planned: false,
  rewrite: true,
});
// The built-ins Fish replaces by design, by the guided rule a use of each is counted under.
const REPLACED = new Map<string, string>([
  ["cluster", "cluster"],
  ["util.promisify", "promisify"],
  ["v8.serialize", "v8Serialize"],
  ["v8.deserialize", "v8Serialize"],
  ["module.createRequire", "createRequire"],
]);

// A rule naming a planned feature, as `--check-rules` checks it against a plan; a Node built-in's
// planned equivalent is its own entry, `nodeBuiltins (node:<module>)`.
export type RuleFeature = { rule: string; feature: string; stays?: string };

export function ruleFeatures(): RuleFeature[] {
  let out: RuleFeature[] = [];
  for (const r of RULES) {
    const feature = r.feature;
    if (feature === undefined) continue;
    let f: RuleFeature = { rule: r.id, feature };
    const stays = r.stays;
    if (stays !== undefined) f.stays = stays;
    out.push(f);
  }
  for (const [module, e] of BUILTINS)
    if (e.planned)
      out.push({ rule: `nodeBuiltins (node:${module})`, feature: e.name });
  return out;
}
const BUILTINS = new Map<string, Equivalent>([
  [
    "net",
    STD(
      "std:net, for createServer, Server, connect, createConnection, Socket, BlockList, isIP, isIPv4 and isIPv6, with IpAddr, SocketAddr and CidrRange, and listen; TcpListener, TcpStream with setNoDelay, setKeepAlive and read and write timeouts, UnixListener and UnixStream",
    ),
  ],
  [
    "worker_threads",
    STD(
      "std:worker_threads, for Worker, MessageChannel, MessagePort, parentPort, workerData, isMainThread and threadId; and spawn, spawnBlocking and parallel(items).map",
    ),
  ],
  [
    "string_decoder",
    STD("std:string_decoder, for StringDecoder"),
  ],
  [
    "timers/promises",
    STD(
      "std:timers/promises, for setTimeout and setInterval with a value and a signal",
    ),
  ],
  [
    "dns",
    STD(
      "std:dns, for lookup, resolve4, resolve6, resolveMx, resolveTxt, resolveSrv, resolveCname, getServers, setServers and Resolver",
    ),
  ],
  [
    "dns/promises",
    STD(
      "std:dns/promises, for lookup, resolve4, resolve6, resolveMx, resolveTxt, resolveSrv, resolveCname, getServers, setServers and Resolver",
    ),
  ],
  [
    "http",
    STD(
      "std:http, for createServer with writeHead, setHeader, write and end, and listen, close and address",
    ),
  ],
  ["console", PLANNED("The rest of console")],
  ["test", PLANNED("Jest-style test API")],
  ["sqlite", STD("std:sqlite's Database, each call awaited")],
  ["fs/promises", STD("std:fs/promises")],
  ["fs", STD("std:fs")],
  ["util", STD("std:util")],
  ["path", STD("std:path")],
  [
    "crypto",
    STD(
      "crypto, for createHash, createHmac, Hmac, randomBytes, randomInt, randomUUID, randomUUIDv7, getRandomValues, hash, timingSafeEqual, encrypt, decrypt, createCipheriv, createDecipheriv, generateKeyPair, generateKeyPairSync, createSecretKey, createPrivateKey, createPublicKey, sign, verify, createSign, createVerify, pbkdf2, pbkdf2Sync, hkdf, hkdfSync, subtle, SubtleCrypto, CryptoKey, CryptoKeyPair and webcrypto",
    ),
  ],
  [
    "https",
    STD(
      "std:https, for createServer, Server, Agent, globalAgent, request and get over tls.listen, serve and HTTPS fetch",
    ),
  ],
  ["tls", PLANNED("node:tls")],
  [
    "http2",
    STD(
      "std:http2, for connect, createServer, createSecureServer, ClientHttp2Session, ClientHttp2Stream, Http2Server, Http2ServerRequest, Http2ServerResponse and constants",
    ),
  ],
  [
    "child_process",
    STD(
      "std:child_process, for spawn, spawnSync, exec, execFile, execFileSync and execSync",
    ),
  ],
  [
    "events",
    STD(
      "std:events, for EventEmitter with on, once, emit, emitAsync, listenerCount and removeAllListeners",
    ),
  ],
  [
    "url",
    STD(
      "std:url, for URL, URLSearchParams, URLPattern, parse, parseWithQuery, format, resolve, Url, fileURLToPath, pathToFileURL, domainToASCII and domainToUnicode",
    ),
  ],
  [
    "punycode",
    STD("std:punycode, for encode, decode, toASCII, toUnicode and ucs2"),
  ],
  [
    "querystring",
    STD("std:querystring, for parse, stringify, escape and unescape"),
  ],
  ["os", STD("std:os")],
  [
    "zlib",
    STD(
      "std:zlib, for gzipSync, gunzipSync, deflateSync, inflateSync, deflateRawSync, inflateRawSync, unzipSync, brotliCompressSync, brotliDecompressSync, zstdCompressSync and zstdDecompressSync, their promise forms, streaming transforms (createGzip, createGunzip, createDeflate, createInflate, createDeflateRaw, createInflateRaw, createUnzip, createBrotliCompress, createBrotliDecompress, createZstdCompress, createZstdDecompress), and crc32",
    ),
  ],
  [
    "stream",
    STD(
      "ReadableStream and WritableStream, and CompressionStream, DecompressionStream, TextEncoderStream and TextDecoderStream through pipeThrough, as globals",
    ),
  ],
  [
    "buffer",
    STD(
      "Buffer, for from, alloc, allocUnsafe, concat, byteLength, compare, equals, toString, indexOf and includes of text, write, copy, swap16, swap32 and swap64, and the fixed-width read and write methods",
    ),
  ],
  [
    "assert",
    STD(
      "std:assert, for the default export, ok, equal, notEqual, strictEqual, deepStrictEqual, throws, doesNotThrow, rejects, doesNotReject, match, doesNotMatch and fail",
    ),
  ],
  ["timers", STD("the setTimeout and setInterval globals")],
  // `buffer` is the Buffer global; its methods std lacks, such as `readUIntBE`, are found by name.
  // `crypto` is more than std's random functions and one-shot hashes: an import of only those is portable.
  [
    "readline",
    STD("the readLine global and std:stdin, for lines, text and bytes"),
  ],
  ["dgram", STD("std:dgram, for createSocket and Socket over UdpSocket")],
  [
    "process",
    STD(
      "std:process, for argv, env, exit, nextTick, platform, arch, execPath, cwd, chdir, pid, hrtime, on, once, kill, signals, stdout and stderr write, isTTY, columns, rows, getColorDepth, hasColors, getWindowSize and cursor control",
    ),
  ],
  [
    "perf_hooks",
    STD(
      "std:perf_hooks, for performance, PerformanceObserver, createHistogram and monitorEventLoopDelay",
    ),
  ],
  [
    "async_hooks",
    STD(
      "std:async_hooks, for AsyncLocalStorage, AsyncResource, executionAsyncId and triggerAsyncId",
    ),
  ],
  [
    "diagnostics_channel",
    STD(
      "std:diagnostics_channel, for channel, subscribe, unsubscribe, hasSubscribers and TracingChannel",
    ),
  ],
  ["tty", STD("std:tty, for isatty, WriteStream and ReadStream")],
  ["cluster", REWRITE("one process, as the runtime uses every core")],
  ["util.promisify", REWRITE("awaitable std calls, or new Promise")],
  ["v8.serialize", REWRITE("@derive(Json) with JSON.stringify")],
  ["v8.deserialize", REWRITE("@derive(Json) with JSON.parse<T>")],
  ["module.createRequire", REWRITE('import, with { type: "json" } for JSON')],
]);
const FEATURES = features();
const ACTIONS = actions();
const TITLES = titles();

function actions(): Map<string, Action> {
  let m = new Map<string, Action>();
  for (const r of RULES) m.set(r.id, r.action);
  return m;
}

function titles(): Map<string, string> {
  let m = new Map<string, string>();
  for (const r of RULES) m.set(r.id, r.title);
  return m;
}

function features(): Map<string, string> {
  let m = new Map<string, string>();
  for (const r of RULES) if (r.feature !== undefined) m.set(r.id, r.feature);
  return m;
}

type Found = { count: usize; examples: Example[] };

export function survey(
  dir: string,
  exclude: string[] = [],
  withCompile: boolean = false,
): Report {
  return surveyWithScans(dir, exclude, withCompile).report;
}

export function surveyWithScans(
  dir: string,
  exclude: string[] = [],
  withCompile: boolean = false,
): { report: Report; scans: FileScan[] } {
  let scans: FileScan[] = [];
  let counted = noRoles();
  let apart = new Map<string, Apart>();
  let every = scanFiles(dir, false, exclude.clone());
  while (every.length > 0) {
    const f = every.shift()!;
    tallyRole(counted, f.role, f.lines);
    if (targeted(f.role)) {
      scans.push(f);
      continue;
    }
    const key = `${f.role} ${f.rule}`;
    const had = apart.get(key);
    let a: Apart =
      had !== undefined
        ? had
        : { role: f.role, rule: f.rule, files: [], lines: 0 };
    a.files.push(f.file);
    a.lines += f.lines;
    apart.set(key, a);
  }
  let found = new Map<string, Found>();
  let lines: usize = 0;
  let unread: { files: usize; lines: usize } = { files: 0, lines: 0 };
  for (const f of scans) {
    if (f.read) lines += f.lines;
    else {
      unread.files++;
      unread.lines += f.lines;
    }
    for (const [id, example] of f.findings) add(found, id, example);
  }
  let all: RuleCount[] = [];
  for (const r of RULES) {
    const had = found.get(r.id);
    const count = had !== undefined ? had.count : 0;
    const examples: Example[] = had !== undefined ? had.examples : [];
    const feature = r.feature;
    if (feature !== undefined)
      all.push({
        id: r.id,
        action: r.action,
        title: r.title,
        feature,
        count,
        examples,
      });
    else
      all.push({ id: r.id, action: r.action, title: r.title, count, examples });
  }
  const deps = dependencies(dir);
  const builtins = builtinsOf(scans);
  let result = report(scans.length, lines, unread, all);
  if (deps !== undefined) result.dependencies = deps;
  if (builtins.length > 0) result.builtins = builtins;
  result.roles = counted;
  const ported = portedOf(dir, exclude);
  if (ported.files > 0) result.ported = ported;
  if (withCompile && scans.length > 0) {
    let targetedPaths: string[] = [];
    for (const f of scans) targetedPaths.push(join(dir, f.file));
    result.compile = compileShare(dir, targetedPaths, TRIAL_SAMPLE_LIMIT);
  }
  for (const a of apart.values()) result.apart.push(a.clone());
  result.apart.sort((a, b) =>
    a.lines !== b.lines
      ? (b.lines as i64) - (a.lines as i64)
      : a.rule < b.rule
        ? -1
        : 1,
  );
  return { report: result, scans };
}

// The Fish files under `dir` and their non-blank lines, found as the TypeScript files are.
function portedOf(dir: string, exclude: string[]): RoleCount {
  let n: RoleCount = { files: 0, lines: 0 };
  for (const path of sources(dir, true, exclude)) {
    if (!path.endsWith(".fsh")) continue;
    n.files++;
    try {
      for (const l of readFileSync(path, "utf8").split("\n"))
        if (l.trim() !== "") n.lines++;
    } catch (_e) {}
  }
  return n;
}

// Ported files and lines, and the share of the project's lines they make, Fish and TypeScript.
function portedText(r: Ref<Report>, p: Ref<RoleCount>): string {
  const all = p.lines + r.lines + r.unread.lines;
  const share =
    all === 0 ? 0 : Math.round(((p.lines * 100) as f64) / (all as f64));
  return `${plural(p.files, "file")} (${plural(p.lines, "line")}) in Fish, ${share}% of the lines`;
}

function tallyRole(
  counted: Mut<Record<Role, RoleCount>>,
  role: Role,
  lines: usize,
) {
  switch (role) {
    case "backend":
      counted.backend.files++;
      counted.backend.lines += lines;
      break;
    case "frontend":
      counted.frontend.files++;
      counted.frontend.lines += lines;
      break;
    case "tests":
      counted.tests.files++;
      counted.tests.lines += lines;
      break;
    case "scripts":
      counted.scripts.files++;
      counted.scripts.lines += lines;
      break;
  }
}

// Each Node built-in used, with how many files use it, in how many it waits, what of it they use
// and what replaces it.
function builtinsOf(scans: Ref<FileScan[]>): Builtin[] {
  let files = new Map<string, Set<string>>();
  let used = new Map<string, Set<string>>();
  let functions = new Map<string, Map<string, BuiltinFunction>>();
  for (const f of scans) {
    for (const u of f.uses) {
      const had = used.get(u.module);
      let set = had !== undefined ? had : new Set<string>();
      set.add(f.file);
      used.set(u.module, set);
    }
    // Each name counts once per file.
    let seen = new Set<string>();
    for (const u of f.uses) {
      const name = u.name;
      if (name === undefined || seen.has(`${u.module} ${name}`)) continue;
      seen.add(`${u.module} ${name}`);
      const had = functions.get(u.module);
      let names = had !== undefined ? had : new Map<string, BuiltinFunction>();
      const before: usize = names.has(name) ? names.get(name)!.files : 0;
      names.set(name, { name, files: before + 1, fish: u.fish });
      functions.set(u.module, names);
    }
  }
  for (const f of scans) {
    for (const [id, example] of f.findings) {
      const module = example.module;
      if (id !== "nodeBuiltins" || module === undefined) continue;
      const had = files.get(module);
      let set = had !== undefined ? had : new Set<string>();
      set.add(f.file);
      files.set(module, set);
    }
  }
  for (const module of files.keys())
    if (!used.has(module)) used.set(module, new Set<string>());
  let out: Builtin[] = [];
  for (const [module, set] of used) {
    const waiting = files.get(module);
    const had = functions.get(module);
    let list: BuiltinFunction[] = [];
    if (had !== undefined)
      for (const fn of had.values())
        list.push({ name: fn.name, files: fn.files, fish: fn.fish });
    list.sort((a, b) =>
      a.files !== b.files
        ? (b.files as i64) - (a.files as i64)
        : a.name < b.name
          ? -1
          : 1,
    );
    const count = waiting !== undefined ? waiting.size : 0;
    let b: Builtin = {
      module,
      files: count,
      used: set.size > count ? set.size : count,
      functions: list,
    };
    const equivalent = BUILTINS.get(module);
    if (equivalent !== undefined)
      b.equivalent = MEMBER_MODULES.includes(module)
        ? STD(`${equivalent.name}, for ${andList(exportList(module))}`)
        : equivalent;
    out.push(b);
  }
  out.sort((a, b) =>
    a.files !== b.files
      ? (b.files as i64) - (a.files as i64)
      : a.used !== b.used
        ? (b.used as i64) - (a.used as i64)
        : a.module < b.module
          ? -1
          : 1,
  );
  return out;
}

// A file's readiness to port: the rewrites a person makes in it, and what it waits on in Fish, each
// with how often it is found there, the most found first.
export type Blocker = { name: string; count: usize };
export type Readiness = {
  file: string;
  lines: usize;
  read: boolean;
  rewrites: usize;
  blockers: Blocker[];
};

// Every file under `dir` a port targets, by where to start: those waiting on nothing first, fewest rewrites
// first, then those with fewest things to wait on, and of those the fewest found.
export function readiness(dir: string, exclude: string[] = []): Readiness[] {
  return readinessFromScans(targetedFiles(dir, exclude));
}

export function readinessFromScans(scans: Ref<FileScan[]>): Readiness[] {
  let out: Readiness[] = [];
  for (const f of scans) {
    let counts = new Map<string, usize>();
    let rewrites: usize = 0;
    for (const [id, example] of f.findings) {
      const action = ACTIONS.get(id);
      if (action === "reject" || action === "guided") rewrites++;
      if (action !== "unsupported") continue;
      const name = blockerOf(id, example.module, example.member);
      if (name === undefined) continue;
      const had = counts.get(name);
      counts.set(name, (had !== undefined ? had : 0) + 1);
    }
    let blockers: Blocker[] = [];
    for (const [name, count] of counts) blockers.push({ name, count });
    blockers.sort((a, b) =>
      a.count !== b.count
        ? (b.count as i64) - (a.count as i64)
        : a.name < b.name
          ? -1
          : 1,
    );
    out.push({
      file: f.file,
      lines: f.lines,
      read: f.read,
      rewrites,
      blockers,
    });
  }
  out.sort((a, b) => {
    if (a.blockers.length !== b.blockers.length)
      return (a.blockers.length as i64) - (b.blockers.length as i64);
    const found = (total(a.blockers) as i64) - (total(b.blockers) as i64);
    if (found !== 0) return found;
    if (a.rewrites !== b.rewrites)
      return (a.rewrites as i64) - (b.rewrites as i64);
    return a.file < b.file ? -1 : a.file > b.file ? 1 : 0;
  });
  return out;
}

function total(blockers: Ref<Blocker[]>): usize {
  let n: usize = 0;
  for (const b of blockers) n += b.count;
  return n;
}

// What an unsupported finding waits on: the planned feature that lifts it, the Node built-in by its
// name when nothing replaces it, or else its rule; none for a built-in std replaces.
function blockerOf(
  id: string,
  module: string | undefined,
  member?: string,
): string | undefined {
  if (id === "nodeBuiltins") {
    const feature = featureOf(id, module, member);
    if (feature === undefined) return undefined;
    return feature === FEATURES.get(id) && module !== undefined
      ? `node:${module}`
      : feature;
  }
  const feature = featureOf(id, module);
  return feature !== undefined ? feature : TITLES.get(id);
}

function readinessLine(r: Ref<Readiness>): string {
  const what = r.read
    ? `${plural(r.lines, "line")}, ${plural(r.rewrites, "rewrite")}`
    : "unread";
  const waits = r.blockers.map((b) => `${b.name} (${b.count})`).join(", ");
  return `  ${r.file}  (${what})${waits !== "" ? `: ${waits}` : ""}`;
}

// The files by readiness as text: those ready to port, then those waiting on Fish.
export function formatReadiness(all: Ref<Readiness[]>): string {
  const ready = all.filter((r) => r.blockers.length === 0);
  const waiting = all.filter((r) => r.blockers.length > 0);
  let lines = [
    `fishc survey --files: ${plural(all.length, "file")}, ${ready.length} waiting on nothing in Fish`,
  ];
  if (ready.length > 0) {
    lines.push("");
    lines.push("ready to port, fewest rewrites first");
    for (const r of ready) lines.push(readinessLine(r));
  }
  if (waiting.length > 0) {
    lines.push("");
    lines.push("waiting on Fish, fewest blockers first");
    for (const r of waiting) lines.push(readinessLine(r));
  }
  return lines.join("\n");
}

// A V8 CPU profile's fields as read back, as Node's and Bun's `--cpu-prof` write them: each node's
// frame, the node each sample landed in, and the span sampled in microseconds. A profile without
// `samples` carries its counts in each node's `hitCount`.
type ProfileFrame = { url?: string };
type ProfileNode = { id?: i64; callFrame?: ProfileFrame; hitCount?: i64 };
type CpuProfile = {
  nodes?: ProfileNode[];
  samples?: i64[];
  startTime?: f64;
  endTime?: f64;
};

// A file ranked by the time a profile spent in it: `share` of every sample, `ms` its estimated self
// time.
export type Profiled = {
  file: string;
  lines: usize;
  read: boolean;
  rewrites: usize;
  blockers: Blocker[];
  samples: usize;
  share: f64;
  ms: f64;
};
// `elsewhere` is the share sampled outside the project's files: dependencies, the runtime, idle.
export type ProfileRanking = {
  samples: usize;
  ms: f64;
  elsewhere: f64;
  unsampled: usize;
  files: Profiled[];
};

// The project's files a profile spent time in, by where porting pays most: those waiting on nothing
// in Fish first, then the rest, each by most samples per line. Self time only, since porting a file
// moves its own time, not its callees'.
/** @throws {Error} */
export function profileRanking(dir: string, text: string): ProfileRanking {
  const bad = "it isn't a V8 CPU profile (.cpuprofile, as --cpu-prof writes)";
  if (!text.trimStart().startsWith("{")) throw new Error(bad);
  let p: CpuProfile = {};
  try {
    p = JSON.parse<CpuProfile>(text);
  } catch (_e) {
    throw new Error(bad);
  }
  const nodes: Ref<ProfileNode[] | undefined> = p.nodes;
  if (nodes === undefined || !Array.isArray(nodes)) throw new Error(bad);
  let hits = new Map<i64, usize>();
  let urls = new Map<i64, string>();
  for (const n of nodes) {
    if (!isObject(n) || n.id === undefined) throw new Error(bad);
    urls.set(
      n.id!,
      n.callFrame !== undefined && n.callFrame!.url !== undefined
        ? n.callFrame!.url!
        : "",
    );
    if (p.samples === undefined && n.hitCount !== undefined && n.hitCount! > 0)
      hits.set(n.id!, n.hitCount! as usize);
  }
  if (p.samples !== undefined) {
    for (const id of p.samples!) {
      const had = hits.get(id);
      hits.set(id, (had !== undefined ? had : 0) + 1);
    }
  }
  let ready = new Map<string, Readiness>();
  for (const r of readiness(dir)) ready.set(r.file, r.clone());
  let roots = [dir];
  try {
    const real = realpathSync(dir);
    if (real !== dir) roots.push(real);
  } catch (_e) {}
  let perFile = new Map<string, usize>();
  let total: usize = 0;
  for (const [id, count] of hits) {
    total += count;
    const file = projectFile(urls.get(id) ?? "", roots, ready);
    if (file === undefined) continue;
    const had = perFile.get(file!);
    perFile.set(file!, (had !== undefined ? had : 0) + count);
  }
  const span =
    p.startTime !== undefined &&
    p.endTime !== undefined &&
    p.endTime! > p.startTime!
      ? (p.endTime! - p.startTime!) / 1000
      : 0;
  let files: Profiled[] = [];
  let inside: usize = 0;
  for (const [file, samples] of perFile) {
    inside += samples;
    const r = ready.get(file)!;
    const share = (samples as f64) / (total as f64);
    files.push({
      file,
      lines: r.lines,
      read: r.read,
      rewrites: r.rewrites,
      blockers: r.blockers.map((b) => ({ name: b.name, count: b.count })),
      samples,
      share,
      ms: share * span,
    });
  }
  files.sort((a, b) => {
    const waits =
      (a.blockers.length > 0 ? 1 : 0) - (b.blockers.length > 0 ? 1 : 0);
    if (waits !== 0) return waits;
    const dense = density(b) - density(a);
    if (dense !== 0) return dense > 0 ? 1 : -1;
    if (a.samples !== b.samples) return (b.samples as i64) - (a.samples as i64);
    return a.file < b.file ? -1 : a.file > b.file ? 1 : 0;
  });
  return {
    samples: total,
    ms: span,
    elsewhere: total > 0 ? ((total - inside) as f64) / (total as f64) : 0,
    unsampled: ready.size - files.length,
    files,
  };
}

// The project file a frame's URL names, by its path under the directory as given or its real path.
function projectFile(
  url: string,
  roots: Ref<string[]>,
  ready: Ref<Map<string, Readiness>>,
): string | undefined {
  let path = url;
  if (url.startsWith("file://")) {
    try {
      path = fileURLToPath(url);
    } catch (_e) {
      return undefined;
    }
  }
  if (!isAbsolute(path)) return undefined;
  for (const root of roots) {
    const rel = relative(root, path);
    if (ready.has(rel)) return rel;
  }
  return undefined;
}

function density(f: Ref<Profiled>): f64 {
  return (f.samples as f64) / ((f.lines > 0 ? f.lines : 1) as f64);
}

function percent(share: f64): string {
  return `${(share * 100).toFixed(1)}%`;
}

function profiledLine(f: Ref<Profiled>, timed: boolean): string {
  const time = timed
    ? `${percent(f.share)} (${Math.round(f.ms)} ms)`
    : percent(f.share);
  const waits = f.blockers.map((b) => `${b.name} (${b.count})`).join(", ");
  return `  ${f.file}  ${time}, ${plural(f.lines, "line")}, ${plural(f.rewrites, "rewrite")}${waits !== "" ? `: ${waits}` : ""}`;
}

// The ranking as text: the files ready to port, then those waiting on Fish, most time per line first.
export function formatProfile(r: Ref<ProfileRanking>): string {
  const timed = r.ms > 0;
  const span = timed ? ` over ${Math.round(r.ms)} ms` : "";
  let lines = [
    `fishc survey --profile: ${plural(r.samples, "sample")}${span}, ${percent(1 - r.elsewhere)} in ${plural(r.files.length, "file")} of the project, ${percent(r.elsewhere)} elsewhere`,
  ];
  if (r.unsampled > 0)
    lines.push(`${plural(r.unsampled, "file")} took no sampled time`);
  const ready = r.files.filter((f) => f.blockers.length === 0);
  const waiting = r.files.filter((f) => f.blockers.length > 0);
  if (ready.length > 0) {
    lines.push("");
    lines.push("ready to port, most time per line first");
    for (const f of ready) lines.push(profiledLine(f, timed));
  }
  if (waiting.length > 0) {
    lines.push("");
    lines.push("waiting on Fish, most time per line first");
    for (const f of waiting) lines.push(profiledLine(f, timed));
  }
  return lines.join("\n");
}

// A report from its rules' counts: the counts by action, the score and the grade, so a saved
// report read back is scored by the same rules as a fresh one.
function report(
  files: usize,
  lines: usize,
  unread: { files: usize; lines: usize },
  all: RuleCount[],
): Report {
  let counts: Record<Action, usize> = {
    reject: 0,
    unsupported: 0,
    guided: 0,
    auto: 0,
  };
  let weighted: usize = 0;
  for (const r of all) {
    bump(counts, r.action, r.count);
    weighted += weight(r.action) * r.count;
  }
  // Per 1000 lines, and never per fewer, so one finding in a small script doesn't swing the grade.
  const score =
    Math.round(
      (((weighted * 1000) as f64) / Math.max(lines as f64, 1000)) * 10,
    ) / 10;
  const graded = lines > 0 && lines >= unread.lines;
  let rules: RuleCount[] = [];
  let waiting: RuleCount[] = [];
  while (all.length > 0) {
    const r = all.shift()!;
    if (r.action === "unsupported") waiting.push(r);
    else rules.push(r);
  }
  rules.sort(byCount);
  waiting.sort(byCount);
  return {
    version: REPORT_VERSION,
    files,
    lines,
    unread,
    score,
    grade: graded ? grade(score) : null,
    counts,
    rules,
    waiting,
    roles: noRoles(),
    apart: [],
  };
}

function noRoles(): Record<Role, RoleCount> {
  return {
    backend: { files: 0, lines: 0 },
    frontend: { files: 0, lines: 0 },
    tests: { files: 0, lines: 0 },
    scripts: { files: 0, lines: 0 },
  };
}

function byCount(a: Ref<RuleCount>, b: Ref<RuleCount>): i64 {
  const byWeight = (weight(b.action) as i64) - (weight(a.action) as i64);
  return byWeight !== 0 ? byWeight : (b.count as i64) - (a.count as i64);
}

// Records a finding, keeping three examples.
function add(
  found: Mut<Map<string, Found>>,
  id: string,
  example: Ref<Example>,
) {
  const had = found.get(id);
  let entry: Found = had !== undefined ? had : { count: 0, examples: [] };
  entry.count++;
  if (entry.examples.length < 3) entry.examples.push(copied(example));
  found.set(id, entry);
}

function copied(e: Ref<Example>): Example {
  let c: Example = { file: e.file, line: e.line, col: e.col };
  if (e.note !== undefined) c.note = e.note;
  if (e.module !== undefined) c.module = e.module;
  if (e.member !== undefined) c.member = e.member;
  return c;
}

export function grade(score: f64): string {
  for (const [name, top] of GRADES) if (score <= top) return name;
  return "F";
}

// Where each local class or enum using its function's variables starts. Hoisting rewrites the
// tree it reads, so it runs after every other reading of it, numbering the nodes it makes after
// the parser's last id; a file it can't hoist adds none.
function captures(program: Mut<Stmt[]>, last: usize): usize[] {
  try {
    let env = {
      names: { local: new Set<string>(), madeUp: new Map<string, string>() },
      ids: { last },
    };
    return hoistLocals(env, program, true).captured;
  } catch (_e) {
    return [];
  }
}

// A rule a file shows, at an offset, with the Node built-in a `nodeBuiltins` finding brings in or
// the member a `process` finding reads, and the member of one std lacks, for MEMBER_MODULES.
type Hit = {
  id: string;
  at: usize;
  module: string | undefined;
  member?: string;
};

// A std module imported whole, by its local name, with what it exports: a member it doesn't
// have still waits, though the import is portable.
type Whole = { module: string; has: Set<string>; names: Map<string, string> };

// A spread argument, which fills only a rest parameter unless it spreads a name the file
// declares as a tuple, judged once its tuples are known.
type Spread = { at: usize; name: string | undefined };

// A walk over one file at `path`, whose packages its imports name. A node is judged before the
// nodes it holds, so the node ids a holder marks are all marked when those nodes are judged:
// `envKeys` holds the `process.env` nodes read by key or whole through Object.entries and
// Object.keys, which Fish takes (any other use of it, it doesn't), `statements` the destructuring
// and `??=` assignments written as statements of their own, `metaRead` the `import.meta` nodes whose
// member is read, `writes` the `process.stdout` and `process.stderr` nodes whose `write` or
// `isTTY` is read, and `imported` the dynamic imports a declaration binds.
type Scan = {
  path: string;
  hits: Hit[];
  ownBun: boolean;
  wholes: Map<string, Whole>;
  exports: Map<string, Set<string>>;
  envKeys: Set<usize>;
  statements: Set<usize>;
  metaRead: Set<usize>;
  writes: Set<usize>;
  imported: Set<usize>;
  spreads: Spread[];
  tuples: Set<string>;
  // Where each const holding an array, Map, Set or object is declared, by name, and the names changed.
  consts: Map<string, usize[]>;
  mutated: Set<string>;
  // Node built-ins used, and the local names bound to one whole, by import or `require`.
  uses: BuiltinUse[];
  bound: Map<string, string>;
  packages: string[];
  imports: string[];
  zod: string | undefined;
  zodSchemas: Set<string>;
};

function note(s: Mut<Scan>, id: string, at: usize) {
  s.hits.push({ id, at, module: undefined });
}

function noteProcess(s: Mut<Scan>, member: string, at: usize) {
  s.hits.push({ id: "process", at, module: member });
}

function noteZod(s: Mut<Scan>, member: string, at: usize) {
  s.hits.push({ id: "zod", at, module: member });
}

// The rules a file's tree shows, each at its offset, in the order the walk meets them.
function scan(
  path: string,
  program: Ref<Stmt[]>,
  uses: Mut<BuiltinUse[]>,
  packages: Mut<string[]>,
  imports: Mut<string[]>,
): Hit[] {
  let s: Scan = {
    path,
    hits: [],
    ownBun: false,
    wholes: new Map<string, Whole>(),
    exports: new Map<string, Set<string>>(),
    envKeys: new Set<usize>(),
    statements: new Set<usize>(),
    metaRead: new Set<usize>(),
    writes: new Set<usize>(),
    imported: new Set<usize>(),
    spreads: [],
    tuples: new Set<string>(),
    consts: new Map<string, usize[]>(),
    mutated: new Set<string>(),
    uses: [],
    bound: new Map<string, string>(),
    packages: [],
    imports: [],
    zod: undefined,
    zodSchemas: new Set<string>(),
  };
  for (const st of program) {
    if (st.kind === "let" && st.keyword === "let") note(s, "A4", st.start);
    else if (
      st.kind === "export" &&
      st.body.kind === "let" &&
      st.body.keyword === "let"
    )
      note(s, "A4", st.body.start);
  }
  for (const st of program) {
    if (st.kind !== "import") continue;
    if (st.module === "zod" || st.module === "std:zod") {
      const zName = zodImportName(st);
      if (zName !== undefined) s.zod = zName;
    }
    const name = stdModule(st.module);
    const whole = st.namespace !== undefined ? st.namespace : st.default;
    if (name === undefined || whole === undefined) continue;
    const has = stdExports(s, name);
    s.wholes.set(whole, {
      module: builtinModule(st.module),
      has,
      names: nameModules(name),
    });
  }
  for (const st of program) if (declaresBun(st)) s.ownBun = true;
  visit({ of: "stmts", node: program }, s, false);
  for (const st of program) importUses(s, st);
  let late: Hit[] = [];
  for (const a of s.spreads)
    if (a.name === undefined || !s.tuples.has(a.name))
      late.push({ id: "spread", at: a.at, module: undefined });
  for (const [name, at] of s.consts)
    if (s.mutated.has(name))
      for (const offset of at)
        late.push({ id: "constMutation", at: offset, module: undefined });
  while (late.length > 0) s.hits.push(late.shift()!);
  while (s.uses.length > 0) uses.push(s.uses.shift()!);
  while (s.packages.length > 0) packages.push(s.packages.shift()!);
  while (s.imports.length > 0) imports.push(s.imports.shift()!);
  return s.hits;
}

// Where each `const` declaration of the file at `path` the survey counts as changed later starts,
// its keyword there.
export function changedConsts(path: string, program: Ref<Stmt[]>): usize[] {
  let uses: BuiltinUse[] = [];
  let packages: string[] = [];
  let imports: string[] = [];
  let out: usize[] = [];
  for (const h of scan(path, program, uses, packages, imports))
    if (h.id === "constMutation") out.push(h.at);
  return out;
}

// Walks a tree, judging each node before those it holds. `ambient` marks declarations under
// `declare`.
function visit(n: AnyNode, s: Mut<Scan>, ambient: boolean): void {
  if (n.of !== "stmts") judge(reborrowNode(n), s, ambient);
  const under = ambient || (n.of === "stmt" && n.node.kind === "declare");
  forEachChild(n, (c) => visit(c, s, under));
}

function judge(n: AnyNode, s: Mut<Scan>, ambient: boolean) {
  switch (n.of) {
    case "expr":
      exprRules(n.node, s);
      break;
    case "stmt":
      stmtRules(n.node, s, ambient);
      break;
    case "func":
      decorators(s, n.node.decorators);
      params(s, n.node.params);
      break;
    case "typeNode":
      typeRules(n.node, s);
      break;
    case "typeMember":
      typeMemberRules(n.node, s);
      break;
    case "objectProp":
      objectPropRules(n.node, s);
      break;
    case "classMember":
      classMemberRules(n.node, s);
      break;
    case "param":
      decorators(s, n.node.decorators);
      break;
    case "pattern":
      if (n.node.kind === "expr" && n.node.expr.kind === "destructure")
        s.statements.add(n.node.expr.id);
      break;
    default:
      break;
  }
}

function decorators(s: Mut<Scan>, list: Ref<Expr[] | undefined>) {
  if (list !== undefined) for (const d of list) note(s, "decorators", d.start);
}

// Whether a node is the identifier `name`.
function named(e: Ref<Expr>, name: string): boolean {
  return e.kind === "ident" && e.name === name;
}

function identName(e: Ref<Expr>): string | undefined {
  return e.kind === "ident" ? e.name : undefined;
}

// `process.env.X` or `process.env[k]`, which Fish reads, sets with `=` and deletes.
function envEntry(e: Ref<Expr>): boolean {
  if (e.kind !== "member" && e.kind !== "index") return false;
  const o: Ref<Expr> = e.object;
  return o.kind === "member" && named(o.object, "process") && o.name === "env";
}

function processEnv(e: Ref<Expr>): boolean {
  return e.kind === "member" && named(e.object, "process") && e.name === "env";
}

const literalString = (e: Ref<Expr>): boolean => knownText(e) !== undefined;
// The members of Bun's global that std's Bun module has.
const BUN_MEMBERS = [
  "file",
  "stdin",
  "write",
  "env",
  "argv",
  "sleep",
  "sleepSync",
  "which",
  "spawn",
  "spawnSync",
  "serve",
  "version",
  "hash",
  "randomUUIDv7",
  "CryptoHasher",
  "Glob",
  "password",
];
const PROCESS_MEMBERS = [
  "argv",
  "env",
  "exit",
  "exitCode",
  "nextTick",
  "platform",
  "arch",
  "execPath",
  "cwd",
  "chdir",
  "on",
  "once",
  "kill",
  "pid",
  "ppid",
  "hrtime",
  "uptime",
  "memoryUsage",
  "resourceUsage",
  "getResourceLimit",
  "setResourceLimit",
  "setUser",
];
// The process members Fish takes only for their write and isTTY, as in `process.stdout.write(text)`.
const STREAMS = ["stdout", "stderr"];
// The array methods that give a new array, as in `for await (const r of urls.map(fetch))`.
const ARRAY_MAKERS = new Set([
  "map",
  "filter",
  "slice",
  "concat",
  "flat",
  "flatMap",
  "toSorted",
  "toReversed",
  "toSpliced",
  "with",
]);
// The methods that change an array, a Map or a Set in place.
const MUTATORS = new Set([
  "push",
  "pop",
  "shift",
  "unshift",
  "splice",
  "sort",
  "reverse",
  "fill",
  "copyWithin",
  "set",
  "add",
  "delete",
  "clear",
]);
// The array methods taking a callback, which JavaScript passes the array last and Fish doesn't.
const CALLBACK_METHODS = new Set([
  "map",
  "filter",
  "find",
  "some",
  "every",
  "forEach",
  "flatMap",
  "findIndex",
  "findLast",
  "findLastIndex",
]);

// The name a member or index chain starts from, as `xs` in `xs[0].name`.
function rootName(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "member" || e.kind === "index") return rootName(e.object);
  return undefined;
}

// A value a const holds that Fish's const would keep from changing: an array, an object or
// anything constructed.
function changeable(
  init: Ref<Expr | undefined>,
  type: Ref<TypeNode | undefined>,
): boolean {
  if (type !== undefined)
    return (
      arrayType(type) ||
      type.kind === "object" ||
      (type.kind === "ref" &&
        (type.name === "Map" || type.name === "Set" || type.name === "Record"))
    );
  return (
    init !== undefined &&
    (init.kind === "object" || init.kind === "new" || arrayMade(init))
  );
}

// Whether an expression is an array whatever names the file declares: a literal, an array
// method's result or `Array.from`. Read from syntax alone, so an array reached any other way is
// missed.
function arrayMade(e: Ref<Expr>): boolean {
  if (e.kind === "array") return true;
  if (e.kind !== "call" || e.callee.kind !== "member") return false;
  return (
    ARRAY_MAKERS.has(e.callee.name) ||
    (named(e.callee.object, "Array") && e.callee.name === "from")
  );
}

// The rules an expression shows by itself, each with where to point: a call's own method name
// rather than the start of a long chain.
function exprRules(e: Ref<Expr>, s: Mut<Scan>) {
  if (e.kind === "call") callRules(e, s);
  // The parser reads a JSX element as the call that builds its Html.
  if (
    e.kind === "call" &&
    e.callee.kind === "ident" &&
    e.callee.name === "__htmlOf"
  )
    note(s, "jsx", e.start);
  else if (e.kind === "new") {
    const args: Ref<Expr[] | undefined> = e.args;
    if (args !== undefined)
      for (const a of args)
        if (a.kind === "spread")
          s.spreads.push({ at: a.start, name: identName(a.value) });
    if (
      named(e.callee, "RegExp") &&
      args !== undefined &&
      !args.every(literalString)
    )
      note(s, "dynamicRegex", e.start);
  } else if (e.kind === "member") memberRules(e, s);
  else if (e.kind === "unary") {
    if (e.op === "delete") changed(s, e.operand);
  } else if (e.kind === "meta") {
    if (e.name === "import.meta" && !s.metaRead.has(e.id))
      note(s, "importMeta", e.start);
  } else if (e.kind === "object") {
    // `{ ...process.env, NAME: value }` copies the environment.
    for (const p of e.props)
      if (p.kind === "spread" && processEnv(p.value)) s.envKeys.add(p.value.id);
  } else if (e.kind === "assign") {
    changed(s, e.target);
    if (envEntry(e.target) && e.op !== "=") noteProcess(s, "env", e.start);
    if (e.op === "??=" && !s.statements.has(e.id))
      note(s, "nullishAssignment", e.start);
  } else if (e.kind === "update") {
    changed(s, e.operand);
    if (envEntry(e.operand)) noteProcess(s, "env", e.start);
  } else if (e.kind === "index") {
    const object: Ref<Expr> = e.object;
    if (envEntry(e) && !e.optional) s.envKeys.add(object.id);
    const index: Ref<Expr> = e.index;
    if (
      object.kind === "meta" &&
      index.kind === "string" &&
      IMPORT_META_MEMBERS.includes(index.value)
    )
      s.metaRead.add(object.id);
  } else if (e.kind === "function") {
    note(s, e.generator ? "generatorExpressions" : "A9", e.start);
    params(s, e.params);
  } else if (e.kind === "arrow") params(s, e.params);
  // A destructuring assignment ports as a statement of its own.
  else if (e.kind === "destructure") {
    if (!s.statements.has(e.id)) note(s, "destructuringAssignment", e.start);
  } else if (e.kind === "tagged") {
    // A top-level function's name, and `String.raw`, are tags Fish has.
    const tag: Ref<Expr> = e.tag;
    if (
      tag.kind !== "ident" &&
      !(
        tag.kind === "member" &&
        tag.name === "raw" &&
        named(tag.object, "String")
      )
    )
      note(s, "tagged", e.start);
  } else if (e.kind === "import") {
    // A dynamic `import("x")` names its module as its first argument, and one a declaration binds
    // is linked as a namespace import is.
    let specifier: string | undefined = undefined;
    if (e.args.length > 0) {
      const first: Ref<Expr> = e.args[0]!;
      if (first.kind === "string") specifier = first.value;
    }
    const namespaced = specifier !== undefined && s.imported.has(e.id);
    moduleRule(s, e.start, {
      specifier,
      form: true,
      namespaced,
      std: true,
      names: [],
      types: undefined,
    });
  } else if (e.kind === "class") decorators(s, e.decorators);
}

// A write through a member or index chain changes the const it starts from.
function changed(s: Mut<Scan>, target: Ref<Expr>) {
  if (target.kind !== "member" && target.kind !== "index") return;
  const name = rootName(target);
  if (name !== undefined) s.mutated.add(name);
}

// The built-in calls a spread argument ports into as written: `push`, `unshift`, `Math.max`,
// `Math.min` and console's prints.
function spreadsBuiltin(callee: Ref<Expr>): boolean {
  if (callee.kind !== "member") return false;
  if (callee.name === "push" || callee.name === "unshift") return true;
  if (named(callee.object, "Math"))
    return callee.name === "max" || callee.name === "min";
  return (
    named(callee.object, "console") &&
    ["log", "info", "debug", "error", "warn", "trace"].includes(callee.name)
  );
}

function callRules(e: Ref<Extract<Expr, { kind: "call" }>>, s: Mut<Scan>) {
  const callee: Ref<Expr> = e.callee;
  // An HTML element's attributes with a spread among them, which ports as written.
  if (named(callee, "__htmlAttrs")) return;
  if (!spreadsBuiltin(callee))
    for (const a of e.args)
      if (a.kind === "spread")
        s.spreads.push({ at: a.start, name: identName(a.value) });
  const at =
    callee.kind === "member"
      ? callee.end - (callee.name.length as usize)
      : e.start;
  if (named(callee, "structuredClone")) note(s, "structuredClone", at);
  if (
    (named(callee, "setTimeout") || named(callee, "setInterval")) &&
    e.args.length > 4
  )
    note(s, "timerForms", at);
  if (named(callee, "setImmediate") && e.args.length > 3)
    note(s, "timerForms", at);
  const required = requireOf(e);
  if (required !== undefined) {
    moduleRule(s, e.start, {
      specifier: required,
      form: true,
      namespaced: false,
      std: false,
      names: [],
      types: undefined,
    });
    if (isBuiltin(required)) use(s, builtinModule(required), undefined);
  }
  if (callee.kind !== "member") return;
  const name = callee.name;
  if (MUTATORS.has(name)) {
    const root = rootName(callee.object);
    if (root !== undefined) s.mutated.add(root);
  }
  if (
    e.args.length > 0 &&
    (CALLBACK_METHODS.has(name) || name === "reduce" || name === "reduceRight")
  ) {
    const f: Ref<Expr> = e.args[0]!;
    const passed: usize = CALLBACK_METHODS.has(name) ? 3 : 4;
    if (
      (f.kind === "arrow" || f.kind === "function") &&
      f.params.length >= passed
    )
      note(s, "arrayCallbacks", f.params[passed - 1]!.start);
  }
  if (named(callee.object, "console") && !CONSOLE_METHODS.has(name))
    note(s, "console", at);
  if (s.zod !== undefined) {
    const zName = s.zod!;
    if (callee.object.kind === "ident" && callee.object.name === zName) {
      if (!ZOD_CONSTRUCTORS.has(name)) noteZod(s, name, at);
    } else if (
      isZodSchema(callee.object, zName, s.zodSchemas) &&
      !ZOD_METHODS.has(name)
    ) {
      noteZod(s, name, at);
    }
  }
  // Object.entries(process.env) and Object.keys(process.env) read the whole environment.
  if (
    named(callee.object, "Object") &&
    (name === "entries" || name === "keys") &&
    e.args.length > 0 &&
    processEnv(e.args[0]!)
  )
    s.envKeys.add(e.args[0]!.id);
  // A regex literal or a string literal ports; a pattern built while the program runs can't.
  const pattern: Ref<Expr> | undefined =
    e.args.length > 0 ? e.args[0]! : undefined;
  if (
    pattern !== undefined &&
    pattern.kind === "template" &&
    pattern.exprs.length > 0 &&
    (name === "match" || name === "matchAll" || name === "search")
  )
    note(s, "regexStrings", at);
  const object: Ref<Expr> = callee.object;
  if (
    name === "next" &&
    object.kind === "call" &&
    object.callee.kind === "member" &&
    object.callee.name === "matchAll"
  )
    note(s, "regexStrings", at);
  if (
    (name === "exec" || name === "test") &&
    object.kind === "regex" &&
    /[gy]/.test(object.flags)
  )
    note(s, "regexState", at);
}

function memberRules(e: Ref<Extract<Expr, { kind: "member" }>>, s: Mut<Scan>) {
  const object: Ref<Expr> = e.object;
  if (
    (e.name === "write" ||
      e.name === "isTTY" ||
      e.name === "fd" ||
      e.name === "columns" ||
      e.name === "rows" ||
      e.name === "getColorDepth" ||
      e.name === "hasColors" ||
      e.name === "getWindowSize" ||
      e.name === "clearLine" ||
      e.name === "clearScreenDown" ||
      e.name === "cursorTo" ||
      e.name === "moveCursor") &&
    object.kind === "member" &&
    named(object.object, "process") &&
    STREAMS.includes(object.name)
  )
    s.writes.add(object.id);
  if (
    named(object, "process") &&
    !PROCESS_MEMBERS.includes(e.name) &&
    !(STREAMS.includes(e.name) && s.writes.has(e.id))
  )
    noteProcess(s, e.name, e.start);
  if (named(object, "process") && e.name === "env" && !s.envKeys.has(e.id))
    noteProcess(s, "env", e.start);
  if (!s.ownBun && named(object, "Bun") && !BUN_MEMBERS.includes(e.name))
    note(s, "bunGlobals", e.start);
  if (envEntry(e) && !e.optional) s.envKeys.add(object.id);
  if (object.kind === "meta" && IMPORT_META_MEMBERS.includes(e.name))
    s.metaRead.add(object.id);
  if (e.name === "lastIndex") note(s, "regexState", e.start);
  // A Buffer member std lacks: a static on the global, or a method only Buffer has.
  if (
    (BUFFER_REFUSED.has(e.name) && !s.writes.has(object.id)) ||
    (named(object, "Buffer") &&
      !BUFFER_STATICS.includes(e.name) &&
      e.name !== "BYTES_PER_ELEMENT")
  )
    s.hits.push({ id: "nodeBuiltins", at: e.start, module: "buffer" });
  if (object.kind !== "ident") return;
  const bound = s.bound.get(object.name);
  if (bound !== undefined) use(s, bound, e.name);
  else if (object.name === "Buffer" || object.name === "process")
    use(s, object.name === "Buffer" ? "buffer" : "process", e.name);
  const whole = s.wholes.get(object.name);
  if (whole === undefined || whole.has.has(e.name)) return;
  const m = filedUnder(whole.module, e.name, whole.names);
  if (m === whole.module && MEMBER_MODULES.includes(whole.module))
    s.hits.push({
      id: "nodeBuiltins",
      at: e.start,
      module: whole.module,
      member: e.name,
    });
  else waits(s, e.start, m);
}

function stmtRules(st: Ref<Stmt>, s: Mut<Scan>, ambient: boolean) {
  switch (st.kind) {
    case "let":
      for (const d of st.declarations) {
        const init: Ref<Expr | undefined> = d.init;
        // `const { file } = import.meta` reads its members.
        if (
          d.target.kind === "object" &&
          init !== undefined &&
          init.kind === "meta"
        )
          s.metaRead.add(init.id);
        if (init !== undefined && init.kind === "call")
          requireBinding(s, d.target, init);
        const dynamic = boundImport(st.keyword, d);
        if (dynamic !== undefined) s.imported.add(dynamic.id);
        const name = d.target.kind === "ident" ? d.target.name : undefined;
        if (name === undefined) continue;
        if (
          s.zod !== undefined &&
          init !== undefined &&
          isZodSchema(init, s.zod!, s.zodSchemas)
        )
          s.zodSchemas.add(name);
        const type: Ref<TypeNode | undefined> = d.type;
        if (type !== undefined && tupleType(type)) s.tuples.add(name);
        if (st.keyword === "const" && !ambient && changeable(init, type)) {
          const had = s.consts.get(name);
          let at: usize[] = had !== undefined ? had : [];
          at.push(st.start);
          s.consts.set(name, at);
        }
      }
      letRules(st, s);
      break;
    case "forIn":
      if (st.left.kind !== "let" || st.left.keyword === "var")
        note(s, "forIn", st.start);
      break;
    case "namespace":
      // A namespace with a block is a scope of its own; a module's or global augmentation isn't.
      if (st.quoted || st.global || st.body === undefined)
        note(s, "namespaces", st.start);
      break;
    case "expr":
      if (
        st.expr.kind === "destructure" ||
        (st.expr.kind === "assign" && st.expr.op === "??=")
      )
        s.statements.add(st.expr.id);
      break;
    case "function":
      decorators(s, st.decorators);
      params(s, st.params);
      break;
    case "class":
    case "enum":
    case "typeAlias":
    case "interface":
      decorators(s, st.decorators);
      break;
    case "import":
      moduleRule(s, st.start, {
        specifier: st.module,
        form: st.namespace !== undefined,
        namespaced: st.namespace !== undefined,
        std: true,
        names: specifierNames(st.named),
        types: typesOnly(
          st.typeOnly,
          st.default === undefined && st.namespace === undefined,
          st.named,
        ),
      });
      break;
    case "importEquals":
      // `import x = require("m")` reads as `import x from "m"`; `import x = A.B` is still refused.
      moduleRule(s, st.start, {
        specifier: st.require,
        form: st.require === undefined,
        namespaced: false,
        std: st.require !== undefined,
        names: [],
        types: st.typeOnly,
      });
      break;
    case "exportAll":
      moduleRule(s, st.start, {
        specifier: st.module,
        form: st.alias !== undefined && !st.module.startsWith("."),
        namespaced: false,
        std: st.alias === undefined,
        names: [],
        types: st.typeOnly,
      });
      break;
    case "exportAsNamespace":
      moduleRule(s, st.start, {
        specifier: undefined,
        form: true,
        namespaced: false,
        std: false,
        names: [],
        types: undefined,
      });
      break;
    case "exportNamed":
      moduleRule(s, st.start, {
        specifier: st.module,
        form: false,
        namespaced: false,
        std: true,
        names: specifierNames(st.specifiers),
        types: typesOnly(st.typeOnly, true, st.specifiers),
      });
      break;
    default:
      break;
  }
}

// Whether an import or re-export brings in only types: `import type`, or braces whose every name
// is marked `type`, beside no default or namespace binding.
function typesOnly(
  typeOnly: boolean,
  named: boolean,
  list: Ref<Specifier[] | undefined>,
): boolean {
  if (typeOnly) return true;
  return (
    named &&
    list !== undefined &&
    list.length > 0 &&
    list.every((sp) => sp.typeOnly)
  );
}

function specifierNames(list: Ref<Specifier[] | undefined>): string[] {
  let names: string[] = [];
  if (list !== undefined) for (const sp of list) names.push(sp.name);
  return names;
}

function typeRules(t: Ref<TypeNode>, s: Mut<Scan>) {
  switch (t.kind) {
    case "ref":
      if (t.name === "null" || t.name === "undefined") note(s, "A2", t.start);
      break;
    case "tuple":
      if (restMidway(t.elements)) note(s, "tuples", t.start);
      break;
    case "array":
      if (genericFunctionType(t.element))
        note(s, "genericFunctionsHeld", t.start);
      break;
    case "union":
      if (t.types.some(genericFunctionType))
        note(s, "genericFunctionsHeld", t.start);
      break;
    case "function":
      params(s, t.params);
      break;
    case "import":
      moduleRule(s, t.start, {
        specifier: t.module,
        form: false,
        namespaced: false,
        std: true,
        names: [],
        types: true,
      });
      break;
    default:
      break;
  }
}

function typeMemberRules(m: Ref<TypeMember>, s: Mut<Scan>) {
  if (m.kind === "property") {
    if (m.optional) note(s, "A2", m.start);
  } else if (m.kind === "method") {
    if (m.optional) note(s, "A2", m.start);
    params(s, m.params);
  } else params(s, m.params);
}

function objectPropRules(p: Ref<ObjectProp>, s: Mut<Scan>) {
  if (p.kind === "method" || p.kind === "get" || p.kind === "set")
    params(s, p.params);
}

function classMemberRules(m: Ref<ClassMember>, s: Mut<Scan>) {
  decorators(s, m.decorators);
  if (m.kind === "field") {
    if (m.optional) note(s, "A2", m.start);
    const type: Ref<TypeNode | undefined> = m.type;
    if (type !== undefined && genericFunctionType(type))
      note(s, "genericFunctionsHeld", m.start);
  } else if (m.kind === "method") {
    if (m.optional) note(s, "A2", m.start);
    params(s, m.params);
  } else if (m.kind !== "staticBlock") params(s, m.params);
}

// Whether a tuple's first rest element is before its end, or beside optional elements.
function restMidway(elements: Ref<TupleElement[]>): boolean {
  return elements.some((e) => e.rest) && elements.some((e) => e.optional);
}

// An array type, or a tuple one, which is an array too.
function arrayType(t: Ref<TypeNode>): boolean {
  return (
    t.kind === "array" ||
    t.kind === "tuple" ||
    (t.kind === "ref" && (t.name === "Array" || t.name === "ReadonlyArray"))
  );
}

// A tuple type, readonly or not.
function tupleType(t: Ref<TypeNode>): boolean {
  return (
    t.kind === "tuple" ||
    (t.kind === "operator" && t.op === "readonly" && t.type.kind === "tuple")
  );
}

// A generic function type, as `<T>(x: T) => T`.
function genericFunctionType(t: Ref<TypeNode>): boolean {
  return t.kind === "function" && t.typeParams.length > 0;
}

// Whether Fish takes a parameter's default as written: trailing, on a type without null, and
// typed or a literal that says its type.
function takesDefault(
  p: Ref<Param>,
  d: Ref<Expr>,
  list: Ref<Param[]>,
  after: usize,
): boolean {
  for (let i = after; i < list.length; i++)
    if (list[i]!.default === undefined && !list[i]!.optional && !list[i]!.rest)
      return false;
  const type: Ref<TypeNode | undefined> = p.type;
  if (type === undefined) return literalDefault(d);
  return (
    !nullable(type) ||
    d.kind === "null" ||
    (d.kind === "ident" && d.name === "undefined")
  );
}

// A literal that says its type.
function literalDefault(d: Ref<Expr>): boolean {
  if (
    d.kind === "int" ||
    d.kind === "float" ||
    d.kind === "string" ||
    d.kind === "bool"
  )
    return true;
  if (d.kind === "template") return d.exprs.length === 0;
  return (
    d.kind === "unary" &&
    d.op === "-" &&
    (d.operand.kind === "int" || d.operand.kind === "float")
  );
}

function nullable(t: Ref<TypeNode>): boolean {
  if (t.kind === "ref") return t.name === "null" || t.name === "undefined";
  return t.kind === "union" && t.types.some(nullable);
}

// The rules a parameter list shows, and the names it gives tuples.
function params(s: Mut<Scan>, list: Ref<Param[]>) {
  for (let i: usize = 0; i < list.length; i++) {
    const p: Ref<Param> = list[i]!;
    const name = p.pattern.kind === "ident" ? p.pattern.name : undefined;
    const type: Ref<TypeNode | undefined> = p.type;
    if (name !== undefined && type !== undefined && tupleType(type))
      s.tuples.add(name);
    const d: Ref<Expr | undefined> = p.default;
    if (d !== undefined && !takesDefault(p, d, list, i + 1))
      note(s, "defaults", d.start);
    if (p.pattern.kind !== "ident" && !fishPattern(p.pattern))
      note(s, "destructuring", p.pattern.start);
    if (p.optional) note(s, "A2", p.start);
  }
}

// A pattern's key Fish takes: a name, or a computed key that may be known while compiling, as a
// literal, a template, or a name or member holding one; a `Symbol` names no field.
function patternKey(k: Ref<PropertyName>): boolean {
  if (typeof k === "string") return true;
  if (k.kind === "member") return !named(k.object, "Symbol");
  return (
    k.kind === "string" ||
    k.kind === "int" ||
    k.kind === "float" ||
    k.kind === "template" ||
    k.kind === "ident"
  );
}

// A pattern Fish destructures in a declaration, a loop's head or a parameter: names, renames,
// defaults, holes, nesting and rest, with keys known while compiling.
function fishPattern(p: Ref<Pattern>): boolean {
  switch (p.kind) {
    case "ident":
      return true;
    case "default":
      return fishPattern(p.target);
    case "array": {
      for (const x of p.elements)
        if (x !== undefined && !fishPattern(x)) return false;
      const rest: Ref<Pattern | undefined> = p.rest;
      return rest === undefined || fishPattern(rest);
    }
    case "object": {
      for (const q of p.props)
        if (!patternKey(q.key) || !fishPattern(q.value)) return false;
      const rest: Ref<Pattern | undefined> = p.rest;
      return rest === undefined || fishPattern(rest);
    }
    default:
      return false;
  }
}

function letRules(st: Ref<Extract<Stmt, { kind: "let" }>>, s: Mut<Scan>) {
  if (
    st.declarations.some(
      (d) => d.target.kind !== "ident" && !fishPattern(d.target),
    )
  )
    note(s, "destructuring", st.start);
}

// Whether a top-level statement, seen through one `export` or `declare`, names something Bun, so
// the file's Bun isn't Bun's global. A local of that name inside a function isn't seen.
function declaresBun(st: Ref<Stmt>): boolean {
  if (st.kind === "export" || st.kind === "declare") return namesBun(st.body);
  return namesBun(st);
}

function namesBun(top: Ref<Stmt>): boolean {
  if (top.kind === "import") {
    const d = top.default;
    const ns = top.namespace;
    if ((d !== undefined && d === "Bun") || (ns !== undefined && ns === "Bun"))
      return true;
    const list: Ref<Specifier[] | undefined> = top.named;
    if (list !== undefined)
      for (const sp of list)
        if ((sp.alias !== undefined ? sp.alias : sp.name) === "Bun")
          return true;
    return false;
  }
  if (top.kind === "let")
    return top.declarations.some(
      (d) => d.target.kind === "ident" && d.target.name === "Bun",
    );
  if (
    top.kind === "function" ||
    top.kind === "class" ||
    top.kind === "enum" ||
    top.kind === "namespace" ||
    top.kind === "typeAlias" ||
    top.kind === "interface" ||
    top.kind === "importEquals" ||
    top.kind === "exportAsNamespace"
  ) {
    const name = top.name;
    return name !== undefined && name === "Bun";
  }
  return false;
}

// An import, export or re-export as the module rules read it: its specifier, whether it is in a
// form Fish refuses, whether it is a namespace import, whether Fish's std may answer
// it, the names it imports or re-exports, and whether it brings in only types.
type Use = {
  specifier: string | undefined;
  form: boolean;
  namespaced: boolean;
  std: boolean;
  names: string[];
  types?: boolean;
};

// What an import, export or re-export still needs, if anything: imports and exports between the
// program's files work, except in the forms Fish refuses; a path alias (`~/`, `@/` or `#`), a
// Node built-in, one of Bun's modules or an npm package is told apart by how its specifier is
// written. An npm package imported by name runs in the embedded JS engine, bundled while
// compiling, whole, by name, as through 'import x = require()', or re-exported with `export *`;
// one imported dynamically isn't.
function moduleRule(s: Mut<Scan>, at: usize, u: Ref<Use>) {
  const specifier = u.specifier;
  if (specifier === undefined) {
    if (u.form) note(s, "moduleForms", at);
    return;
  }
  if (/^[#~]|^@\//.test(specifier)) {
    note(s, "pathAliases", at);
    return;
  }
  if (specifier.startsWith(".")) {
    if (!s.imports.includes(specifier)) s.imports.push(specifier);
    if (u.form && !u.namespaced) note(s, "moduleForms", at);
    return;
  }
  if (TEST_RUNNERS.includes(specifier)) {
    note(s, "testSuites", at);
    return;
  }
  if (stdHas(s, u, specifier)) return;
  if (
    specifier.startsWith("node:") ||
    NODE_MODULES.has(specifier.split("/")[0]!)
  ) {
    waiting(s, u.names, specifier, at);
    return;
  }
  let rule: string | undefined = undefined;
  if (specifier === "bun" || specifier.startsWith("bun:")) rule = "bunModules";
  else if (u.form && !u.namespaced) rule = "moduleForms";
  if (rule !== undefined) note(s, rule, at);
  if (rule !== "bunModules" && !specifier.includes(":") && u.types !== true) {
    const parts = specifier.split("/");
    const name =
      specifier.startsWith("@") && parts.length > 1
        ? `${parts[0]!}/${parts[1]!}`
        : parts[0]!;
    if (!s.packages.includes(name)) s.packages.push(name);
  }
}

// Whether an import of a Node built-in is one Fish's std module answers: the module whole, or
// only names it has.
function stdHas(s: Mut<Scan>, u: Ref<Use>, specifier: string): boolean {
  const name = stdModule(specifier);
  if (name === undefined || !u.std) return false;
  const has = stdExports(s, name);
  return u.names.every((n) => has.has(n));
}

// Whether a specifier names one of Node's own modules.
function isBuiltin(specifier: string): boolean {
  return (
    specifier.startsWith("node:") || NODE_MODULES.has(specifier.split("/")[0]!)
  );
}

// The module a `require("m")` call names, when it names one by a string.
function requireOf(
  e: Ref<Extract<Expr, { kind: "call" }>>,
): string | undefined {
  if (!named(e.callee, "require") || e.args.length !== 1) return undefined;
  const arg: Ref<Expr> = e.args[0]!;
  return arg.kind === "string" ? arg.value : undefined;
}

// Records a use of a built-in, and whether Fish has the member used: Buffer's statics and the
// process members the survey takes, else what the module's std counterpart exports.
function use(s: Mut<Scan>, module: string, name: string | undefined) {
  // A member Fish replaces by design is listed as a built-in of its own.
  if (name !== undefined && REPLACED.has(`${module}.${name}`)) {
    s.uses.push({ module: `${module}.${name}`, name: undefined, fish: false });
    return;
  }
  let fish = false;
  if (name !== undefined) {
    if (module === "buffer")
      fish = BUFFER_STATICS.includes(name) || name === "Buffer";
    else if (module === "process")
      fish = PROCESS_MEMBERS.includes(name) || STREAMS.includes(name);
    else {
      const std = stdModule(module);
      fish = std !== undefined && stdExports(s, std).has(name);
    }
  }
  s.uses.push({ module, name, fish });
}

// The built-in uses an import or `import x = require()` makes: each name it imports, and a whole
// module bound to a local name, whose members are found as they are read.
function importUses(s: Mut<Scan>, st: Ref<Stmt>) {
  if (st.kind === "importEquals") {
    const required = st.require;
    if (required === undefined || !isBuiltin(required)) return;
    s.bound.set(st.name, builtinModule(required));
    use(s, builtinModule(required), undefined);
    return;
  }
  if (st.kind !== "import" || !isBuiltin(st.module)) return;
  const module = builtinModule(st.module);
  use(s, module, undefined);
  const list: Ref<Specifier[] | undefined> = st.named;
  if (list !== undefined) for (const sp of list) use(s, module, sp.name);
  const whole = st.namespace !== undefined ? st.namespace : st.default;
  if (whole !== undefined) s.bound.set(whole, module);
}

// `const fs = require("fs")` binds the module whole; `const { a } = require("fs")` uses `a`.
function requireBinding(
  s: Mut<Scan>,
  target: Ref<Pattern>,
  init: Ref<Extract<Expr, { kind: "call" }>>,
) {
  const required = requireOf(init);
  if (required === undefined || !isBuiltin(required)) return;
  const module = builtinModule(required);
  if (target.kind === "ident") s.bound.set(target.name, module);
  else if (target.kind === "object")
    for (const p of target.props)
      if (typeof p.key === "string") use(s, module, p.key);
}

// Names of a std module's Node counterpart that wait on something besides the module's own
// equivalent, by the built-in each is filed under. Node's tls.connect takes options and gives a
// socket with events, where std's is awaited and gives a TcpStream, so it waits on Node's tls.
function nameModules(name: string): Map<string, string> {
  let m = new Map<string, string>();
  if (name === "tls") m.set("connect", "tls");
  return m;
}

// What a std module exports that ports as written: its functions, classes and consts, less those
// filed elsewhere. Each module's are found once per file.
function stdExports(s: Mut<Scan>, name: string): Set<string> {
  const known = s.exports.get(name);
  if (known !== undefined) return known;
  s.exports.set(name, new Set(exportList(name)));
  return s.exports.get(name)!;
}

// A std module's exports that port as written, in the order it declares them, each once.
function exportList(name: string): string[] {
  const filed = nameModules(name);
  let has: string[] = [];
  let ids: { last: usize } = { last: 0 };
  let program: Stmt[] = [];
  // Std's modules always parse; one that didn't would export nothing.
  try {
    program = parse(STD_MODULES[name]!, ids);
  } catch (_e) {
    program = [];
  }
  for (const st of program) {
    let names: string[] = [];
    if (st.kind === "exportNamed")
      for (const sp of st.specifiers)
        names.push(sp.alias !== undefined ? sp.alias : sp.name);
    if (
      st.kind === "export" &&
      (st.body.kind === "function" ||
        st.body.kind === "typeAlias" ||
        st.body.kind === "interface" ||
        st.body.kind === "enum")
    )
      names.push(st.body.name);
    if (
      st.kind === "export" &&
      st.body.kind === "class" &&
      st.body.name !== undefined
    )
      names.push(st.body.name);
    if (st.kind === "export" && st.body.kind === "let")
      for (const d of st.body.declarations)
        if (d.target.kind === "ident") names.push(d.target.name);
    for (const n of names) if (!filed.has(n) && !has.includes(n)) has.push(n);
  }
  return has;
}

// Names as prose: "a", "a and b", "a, b and c".
function andList(names: Ref<string[]>): string {
  if (names.length < 2) return names.join("");
  return `${names.slice(0, (names.length - 1) as i64).join(", ")} and ${names[names.length - 1]!}`;
}

// What an import of a built-in waits on: one finding for each built-in a name std lacks is filed
// under, so a file importing names that wait on different features waits on all of them, and for
// MEMBER_MODULES one for each name std lacks.
function waiting(
  s: Mut<Scan>,
  names: Ref<string[]>,
  specifier: string,
  at: usize,
) {
  const name = stdModule(specifier);
  const module = builtinModule(specifier);
  const has = name !== undefined ? stdExports(s, name) : new Set<string>();
  const filed =
    name !== undefined ? nameModules(name) : new Map<string, string>();
  const byMember = MEMBER_MODULES.includes(module);
  let any = false;
  let modules: string[] = [];
  for (const n of names) {
    if (has.has(n)) continue;
    const m = filedUnder(module, n, filed);
    if (m === module && byMember) {
      s.hits.push({ id: "nodeBuiltins", at, module, member: n });
      any = true;
      continue;
    }
    if (!modules.includes(m)) modules.push(m);
  }
  for (const m of modules) waits(s, at, m);
  if (!any && modules.length === 0) waits(s, at, module);
}

// The built-in a name std lacks is filed under: itself when Fish replaces it by design, where
// `filed` puts it, or else its module.
function filedUnder(
  module: string,
  name: string,
  filed: Ref<Map<string, string>>,
): string {
  const own = `${module}.${name}`;
  if (REPLACED.has(own)) return own;
  const other = filed.get(name);
  return other !== undefined ? other : module;
}

// A use of a built-in that std lacks: a guided rewrite for one Fish replaces by design, else a
// built-in waiting on Fish.
function waits(s: Mut<Scan>, at: usize, module: string) {
  const rule = REPLACED.get(module);
  if (rule !== undefined) note(s, rule, at);
  else s.hits.push({ id: "nodeBuiltins", at, module });
}

// The built-in an import names: its subpath when that has its own equivalent, else its module.
function builtinModule(specifier: string): string {
  const path = specifier.replace(/^node:/, "").replace(/\/$/, "");
  return BUILTINS.has(path) ? path : path.split("/")[0]!;
}

function plural(n: usize, what: string): string {
  return `${n} ${what}${n === 1 ? "" : "s"}`;
}

function exampleText(e: Ref<Example>): string {
  const note = e.note;
  return `${e.file}:${e.line}:${e.col}${note !== undefined && note !== "" ? ` (${note})` : ""}`;
}

// The ten rules counting most, each with its first example.
function top(rules: Ref<RuleCount[]>): string[] {
  let lines: string[] = [];
  for (const x of rules) {
    if (x.count === 0) continue;
    if (lines.length === 10) break;
    lines.push(
      `  ${`${x.count}`.padStart(5)}  ${x.title}\n         e.g. ${exampleText(x.examples[0]!)}`,
    );
  }
  return lines;
}

// What Fish has in a built-in's place.
function inFish(e: Ref<Equivalent | undefined>): string {
  if (e === undefined) return "nothing planned";
  return `${e.planned ? "planned" : e.rewrite ? "rewrite" : "in std"}: ${e.name}`;
}

function builtinLine(b: Ref<Builtin>): string {
  const e: Ref<Equivalent | undefined> = b.equivalent;
  const by = inFish(e);
  return `  ${b.module.padEnd(16)}${`${b.used}`.padStart(5)} file${b.used === 1 ? " " : "s"}  ${by}${b.files >= b.used ? "" : b.files === 0 ? ", none waiting" : `, waiting in ${b.files}`}`;
}

// What of a built-in the project uses, each with its files, marked where Fish lacks it.
function functionsText(b: Ref<Builtin>): string {
  return b.functions
    .map((f) => `${f.name} ${f.files}${f.fish ? "" : " (not in Fish)"}`)
    .join(", ");
}

function compileText(c: Ref<CompileShare>): string {
  const tried = c.compiled + c.refused;
  let details: string[] = [];
  if (tried > 0) details.push(`${c.share}%`);
  if (c.untried > 0) details.push(`${c.untried} untried`);
  if (c.sampled) details.push(`sampled ${c.files} of ${c.totalFiles} files`);
  const suffix = details.length > 0 ? ` (${details.join(", ")})` : "";
  return `${c.compiled} of ${tried} tried compile${suffix}`;
}

// The report as text: what was read, the grade, the rewrites that cost most, then what Fish
// still needs before the project can be ported.
export function formatReport(r: Ref<Report>): string {
  const rewrites = top(r.rules.filter((x) => x.action !== "auto"));
  const waiting = top(r.waiting);
  const share =
    r.lines + r.unread.lines === 0
      ? 0
      : Math.round(
          ((r.lines * 100) as f64) / ((r.lines + r.unread.lines) as f64),
        );
  const grade = r.grade;
  const compile: Ref<CompileShare | undefined> = r.compile;
  const beside = compile !== undefined ? `; ${compileText(compile)}` : "";
  const verdict =
    grade !== null
      ? `grade ${grade} (score ${r.score} per 1000 lines${share < 100 ? `, from ${share}% of the lines` : ""})${beside}`
      : `no grade: only ${share}% of the lines could be read${beside}`;
  let lines = [
    `fishc survey: ${plural(r.files, "file")}, ${plural(r.lines, "line")} read`,
    verdict,
    `  rejected: ${r.counts.reject}`,
    `  guided:   ${r.counts.guided}`,
    `  auto-fix: ${r.counts.auto}`,
  ];
  if (r.unread.files > 0)
    lines.push(
      `  unread:   ${plural(r.unread.files, "file")} (${plural(r.unread.lines, "line")}), not in the score`,
    );
  const ported: Ref<RoleCount | undefined> = r.ported;
  if (ported !== undefined) lines.push(`  ported:   ${portedText(r, ported)}`);
  const byRole = rolesText(r);
  if (byRole !== "") lines.push(`  roles:    ${byRole}`);
  if (compile !== undefined && compile.refusals.length > 0) {
    lines.push("");
    lines.push("top compile refusals");
    for (const ref of compile.refusals) {
      lines.push(
        `  ${`${ref.functions}`.padStart(5)}  ${ref.refusal} (${plural(ref.lines, "line")})\n         e.g. ${ref.example.file}:${ref.example.line}: ${ref.example.message}`,
      );
    }
  }
  if (r.apart.length > 0) {
    lines.push("");
    lines.push("not graded, since a port doesn't target them");
    for (const a of r.apart)
      lines.push(`  ${a.role.padEnd(9)}${plural(a.files.length, "file").padStart(10)} (${plural(a.lines, "line")})  ${a.rule}
         e.g. ${a.files[0]!}`);
  }
  const deps: Ref<Dependencies | undefined> = r.dependencies;
  if (deps !== undefined)
    for (const l of formatDependencies(deps)) lines.push(l);
  const builtins: Ref<Builtin[] | undefined> = r.builtins;
  if (builtins !== undefined) {
    lines.push("");
    lines.push("Node built-ins");
    for (const b of builtins) {
      lines.push(builtinLine(b));
      if (b.functions.length > 0)
        lines.push(`${" ".repeat(25)}${functionsText(b)}`);
    }
  }
  if (rewrites.length > 0) {
    lines.push("");
    lines.push("top rewrites");
    for (const l of rewrites) lines.push(l);
  }
  if (waiting.length > 0) {
    lines.push("");
    lines.push("waiting on Fish");
    for (const l of waiting) lines.push(l);
  }
  return lines.join("\n");
}

// Each role holding files, as in "backend 12 files, tests 3 files".
function rolesText(r: Ref<Report>): string {
  let parts: string[] = [];
  for (const role of ROLES) {
    const n = roleCount(r, role);
    if (n.files > 0) parts.push(`${role} ${plural(n.files, "file")}`);
  }
  return parts.join(", ");
}

function roleCount(r: Ref<Report>, role: Role): RoleCount {
  if (role === "backend")
    return { files: r.roles.backend.files, lines: r.roles.backend.lines };
  if (role === "frontend")
    return { files: r.roles.frontend.files, lines: r.roles.frontend.lines };
  if (role === "tests")
    return { files: r.roles.tests.files, lines: r.roles.tests.lines };
  return { files: r.roles.scripts.files, lines: r.roles.scripts.lines };
}

// Text safe in a Markdown table cell: a pipe would end the cell, a line break the row, and `<`
// could open an HTML tag where a note quotes source.
function cell(text: string): string {
  return text
    .replace(/\\/g, "\\\\")
    .replace(/\|/g, "\\|")
    .replace(/</g, "&lt;")
    .replace(/\r?\n/g, " ");
}

function table(head: string, rows: Ref<string[][]>): string[] {
  let lines = [
    `| ${head
      .split("|")
      .map((h) => h.trim())
      .join(" | ")} |`,
    `|${head
      .split("|")
      .map((h) => (h.startsWith(" ") ? " ---: " : " --- "))
      .join("|")}|`,
  ];
  for (const r of rows) lines.push(`| ${r.join(" | ")} |`);
  return lines;
}

function section(lines: Mut<string[]>, title: string, body: Ref<string[]>) {
  lines.push("");
  lines.push(`#### ${title}`);
  lines.push("");
  for (const l of body) lines.push(l);
}

function ruleRows(rules: Ref<RuleCount[]>): string[][] {
  let rows: string[][] = [];
  for (const x of rules) {
    if (x.count === 0) continue;
    if (rows.length === 10) break;
    const e: Ref<Example> = x.examples[0]!;
    const note = e.note;
    rows.push([
      `${x.count}`,
      cell(x.title),
      `\`${cell(`${e.file}:${e.line}:${e.col}`)}\`${note !== undefined && note !== "" ? ` ${cell(note)}` : ""}`,
    ]);
  }
  return rows;
}

// The report as Markdown, to paste into an issue or a pull request: the same parts as the text,
// each list a table. A column whose heading starts with a space is a number, aligned right.
export function formatReportMarkdown(r: Ref<Report>): string {
  const share =
    r.lines + r.unread.lines === 0
      ? 0
      : Math.round(
          ((r.lines * 100) as f64) / ((r.lines + r.unread.lines) as f64),
        );
  const grade = r.grade;
  const compile: Ref<CompileShare | undefined> = r.compile;
  const beside = compile !== undefined ? `; ${compileText(compile)}` : "";
  const verdict =
    grade !== null
      ? `**Grade ${grade}** (score ${r.score} per 1000 lines${share < 100 ? `, from ${share}% of the lines` : ""})${beside}`
      : `**No grade**: only ${share}% of the lines could be read${beside}`;
  let counts = [
    ["rejected", `${r.counts.reject}`],
    ["guided", `${r.counts.guided}`],
    ["auto-fix", `${r.counts.auto}`],
  ];
  if (r.unread.files > 0)
    counts.push([
      "unread, not in the score",
      `${plural(r.unread.files, "file")} (${plural(r.unread.lines, "line")})`,
    ]);
  const ported: Ref<RoleCount | undefined> = r.ported;
  if (ported !== undefined) counts.push(["ported", portedText(r, ported)]);
  const byRole = rolesText(r);
  if (byRole !== "") counts.push(["files by role", byRole]);
  let lines = [
    `### fishc survey: ${plural(r.files, "file")}, ${plural(r.lines, "line")} read`,
    "",
    verdict,
    "",
  ];
  for (const l of table("construct| count", counts)) lines.push(l);
  if (compile !== undefined && compile.refusals.length > 0) {
    const rows = compile.refusals.map((ref) => [
      `${ref.functions}`,
      `${ref.lines}`,
      cell(ref.refusal),
      `\`${cell(`${ref.example.file}:${ref.example.line}`)}\` ${cell(ref.example.message)}`,
    ]);
    section(
      lines,
      "Top compile refusals",
      table(" units| lines|refusal|first seen", rows),
    );
  }
  if (r.apart.length > 0) {
    const rows = r.apart.map((a) => [
      `${a.role}`,
      `${a.files.length}`,
      `${a.lines}`,
      cell(a.rule),
      `\`${cell(a.files[0]!)}\``,
    ]);
    section(
      lines,
      "Not graded, since a port doesn't target them",
      table("role| files| lines|rule|e.g.", rows),
    );
  }
  const deps: Ref<Dependencies | undefined> = r.dependencies;
  if (deps !== undefined) {
    let body: string[] = [];
    const problem = deps.problem;
    if (problem !== undefined && problem !== "") body.push(cell(problem));
    let rows: string[][] = [];
    for (const g of GROUPS) {
      const count = countOf(deps.counts, g);
      if (count > 0)
        rows.push([groupTitle(g), `${count}`, cell(groupNames(deps, g))]);
    }
    if (rows.length > 0) {
      if (body.length > 0) body.push("");
      for (const l of table("group| count|packages", rows)) body.push(l);
    }
    section(lines, `Dependencies (${dependencyCounts(deps)})`, body);
  }
  const builtins: Ref<Builtin[] | undefined> = r.builtins;
  if (builtins !== undefined) {
    let rows: string[][] = [];
    for (const b of builtins) {
      const e: Ref<Equivalent | undefined> = b.equivalent;
      rows.push([
        `\`${b.module}\``,
        `${b.used}`,
        `${b.files}`,
        cell(inFish(e)),
        cell(functionsText(b)),
      ]);
    }
    section(
      lines,
      "Node built-ins",
      table("module| files| waiting|in Fish|used", rows),
    );
  }
  const rewrites = ruleRows(r.rules.filter((x) => x.action !== "auto"));
  if (rewrites.length > 0)
    section(
      lines,
      "Top rewrites",
      table(" count|rewrite|first seen", rewrites),
    );
  const waiting = ruleRows(r.waiting);
  if (waiting.length > 0)
    section(
      lines,
      "Waiting on Fish",
      table(" count|construct|first seen", waiting),
    );
  return lines.join("\n");
}

// A summary of one survey, as a comparison shows it then and now.
type Summary = {
  files: usize;
  lines: usize;
  unread: { files: usize; lines: usize };
  ported: RoleCount;
  score: f64;
  grade: string | null;
  counts: Record<Action, usize>;
};
// `seen` is where the current survey found the rule, its first examples.
type Moved = {
  id: string;
  action: Action;
  title: string;
  then: usize;
  now: usize;
  change: i64;
  seen: Example[];
};
export type Comparison = { then: Summary; now: Summary; rules: Moved[] };

// A saved report's fields as read back. Fish checks their types as it parses; TypeScript doesn't,
// so each is still checked where it is read.
type SavedRule = {
  id?: string;
  action?: string;
  title?: string;
  count?: usize;
};
type SavedReport = {
  files?: usize;
  lines?: usize;
  unread?: { files?: usize; lines?: usize };
  ported?: { files?: usize; lines?: usize };
  rules?: SavedRule[];
  waiting?: SavedRule[];
};

const isObject = (v: Ref<unknown>): boolean =>
  typeof v === "object" && v !== null && !Array.isArray(v);
const isNull = (v: Ref<unknown>): boolean => v === null;
const isCount = (n: Ref<unknown>): boolean =>
  typeof n === "number" && Number.isInteger(n) && n >= 0;

function actionOf(a: string): Action | undefined {
  if (a === "reject") return "reject";
  if (a === "unsupported") return "unsupported";
  if (a === "guided") return "guided";
  if (a === "auto") return "auto";
  return undefined;
}

// A saved `fishc survey --json` report, checked enough to compare with, and scored again by
// today's rules, so a change in how scores are made isn't mistaken for a change in the project.
// A report saved before `waiting` or `unread` existed lists every rule in `rules`, and had none
// unread; one saved before `ported` had no Fish files counted. Its rules keep only what a
// comparison reads.
/** @throws {Error} */
export function readReport(text: string): Report {
  try {
    JSON.parse(text);
  } catch (_e) {
    throw new Error("it isn't JSON");
  }
  const bad = "it isn't a 'fishc survey --json' report";
  if (!text.trimStart().startsWith("{")) throw new Error(bad);
  let o: SavedReport = {};
  try {
    o = JSON.parse<SavedReport>(text);
  } catch (_e) {
    throw new Error(bad);
  }
  const rules: Ref<SavedRule[] | undefined> = o.rules;
  const waiting: Ref<SavedRule[] | undefined> = o.waiting;
  if (
    rules === undefined ||
    !Array.isArray(rules) ||
    (waiting !== undefined && !Array.isArray(waiting))
  )
    throw new Error(bad);
  let all: RuleCount[] = [];
  let ids = new Set<string>();
  for (const x of rules) all.push(savedRule(x, ids, bad));
  if (waiting !== undefined)
    for (const x of waiting) all.push(savedRule(x, ids, bad));
  const u: Ref<{ files?: usize; lines?: usize } | undefined> = o.unread;
  let unread: { files: usize; lines: usize } = { files: 0, lines: 0 };
  if (u !== undefined && !isNull(u)) {
    if (!isObject(u) || !isCount(u.files) || !isCount(u.lines))
      throw new Error(bad);
    unread = { files: u.files!, lines: u.lines! };
  }
  const p: Ref<{ files?: usize; lines?: usize } | undefined> = o.ported;
  if (
    p !== undefined &&
    !isNull(p) &&
    (!isObject(p) || !isCount(p.files) || !isCount(p.lines))
  )
    throw new Error(bad);
  const files = o.files;
  const lines = o.lines;
  if (
    files === undefined ||
    lines === undefined ||
    !isCount(files) ||
    !isCount(lines)
  )
    throw new Error(bad);
  let r = report(files, lines, unread, all);
  if (p !== undefined && !isNull(p) && p.files! > 0)
    r.ported = { files: p.files!, lines: p.lines! };
  return r;
}

/** @throws {Error} */
function savedRule(
  x: Ref<SavedRule>,
  ids: Mut<Set<string>>,
  bad: string,
): RuleCount {
  if (!isObject(x)) throw new Error(bad);
  const id = x.id;
  const title = x.title;
  const count = x.count;
  const action = x.action;
  if (
    typeof (id as unknown) !== "string" ||
    typeof (title as unknown) !== "string" ||
    !isCount(count)
  )
    throw new Error(bad);
  const known =
    typeof (action as unknown) === "string" ? actionOf(action!) : undefined;
  if (known === undefined || ids.has(id!)) throw new Error(bad);
  ids.add(id!);
  return { id: id!, action: known, title: title!, count: count!, examples: [] };
}

function summaryOf(r: Ref<Report>): Summary {
  const p: Ref<RoleCount | undefined> = r.ported;
  const ported: RoleCount =
    p !== undefined
      ? { files: p.files, lines: p.lines }
      : { files: 0, lines: 0 };
  return {
    files: r.files,
    lines: r.lines,
    unread: { files: r.unread.files, lines: r.unread.lines },
    ported,
    score: r.score,
    grade: r.grade,
    counts: {
      reject: r.counts.reject,
      unsupported: r.counts.unsupported,
      guided: r.counts.guided,
      auto: r.counts.auto,
    },
  };
}

// Counts each of a report's rules into `moved`, then or now. The current report's action and
// title win, a rule's wording may have changed since.
function tally(
  moved: Mut<Map<string, Moved>>,
  list: Ref<RuleCount[]>,
  now: boolean,
) {
  for (const r of list) {
    const had = moved.get(r.id);
    let m: Moved =
      had !== undefined
        ? had
        : {
            id: r.id,
            action: r.action,
            title: r.title,
            then: 0,
            now: 0,
            change: 0,
            seen: [],
          };
    if (now) {
      m.action = r.action;
      m.title = r.title;
      m.now = r.count;
      m.seen = r.examples.map((e) => copied(e));
    } else m.then = r.count;
    moved.set(r.id, m);
  }
}

// What changed between two surveys: the summaries, and every rule whose count moved, the
// furthest first, a rule missing from either counting as none there.
export function compare(then: Ref<Report>, now: Ref<Report>): Comparison {
  let moved = new Map<string, Moved>();
  tally(moved, then.rules, false);
  tally(moved, then.waiting, false);
  tally(moved, now.rules, true);
  tally(moved, now.waiting, true);
  let rules: Moved[] = [];
  for (const m of moved.values()) {
    const change = (m.now as i64) - (m.then as i64);
    if (change !== 0)
      rules.push({
        id: m.id,
        action: m.action,
        title: m.title,
        then: m.then,
        now: m.now,
        change,
        seen: m.seen.map((e) => copied(e)),
      });
  }
  rules.sort((a, b) =>
    Math.abs(a.change) !== Math.abs(b.change)
      ? Math.abs(b.change) - Math.abs(a.change)
      : a.id < b.id
        ? -1
        : 1,
  );
  return { then: summaryOf(then), now: summaryOf(now), rules };
}

// Where a grade sits, best first; no grade is worst, since too little could be read to give one.
function gradeRank(g: string | null): usize {
  if (g === null) return GRADES.length + 1;
  for (let i: usize = 0; i < GRADES.length; i++)
    if (GRADES[i]![0] === g) return i;
  return GRADES.length;
}

// Why a comparison is worse than its baseline, for a CI gate: a lower grade, a higher score, or a
// rejected construct found more often. Empty when none of them is.
export function worse(c: Ref<Comparison>): string[] {
  let why: string[] = [];
  const then: Ref<Summary> = c.then;
  const now: Ref<Summary> = c.now;
  if (gradeRank(now.grade) > gradeRank(then.grade))
    why.push(
      `the grade fell from ${grades(then.grade, now.grade).replace(" -> ", " to ")}`,
    );
  if (now.score > then.score)
    why.push(
      `the score rose from ${then.score} to ${now.score} per 1000 lines`,
    );
  for (const m of c.rules)
    if (m.action === "reject" && m.change > 0)
      why.push(`${m.title}: ${m.then} -> ${m.now}`);
  return why;
}

function delta(a: f64, b: f64): string {
  const d = Math.round((b - a) * 10) / 10;
  return d === 0 ? "" : ` (${d > 0 ? "+" : ""}${d})`;
}

function pair(label: string, a: usize, b: usize): string {
  return `  ${label.padEnd(10)}${a} -> ${b}${delta(a as f64, b as f64)}`;
}

function movedLine(m: Ref<Moved>): string {
  return `  ${`${m.change > 0 ? "+" : ""}${m.change}`.padStart(6)}  ${m.title} (${m.then} -> ${m.now})`;
}

export function formatComparison(c: Ref<Comparison>): string {
  const then: Ref<Summary> = c.then;
  const now: Ref<Summary> = c.now;
  const porter = c.rules.filter((m) => m.action !== "unsupported");
  const waiting = c.rules.filter((m) => m.action === "unsupported");
  const thenGrade = then.grade;
  const nowGrade = now.grade;
  let lines = [
    `grade ${thenGrade !== null ? thenGrade : "none"} -> ${nowGrade !== null ? nowGrade : "none"}, score ${then.score} -> ${now.score}${delta(then.score, now.score)} per 1000 lines`,
    pair("files", then.files, now.files),
    pair("lines", then.lines, now.lines),
    pair("unread", then.unread.lines, now.unread.lines),
    pair("rejected", then.counts.reject, now.counts.reject),
    pair("guided", then.counts.guided, now.counts.guided),
    pair("auto-fix", then.counts.auto, now.counts.auto),
    pair("waiting", then.counts.unsupported, now.counts.unsupported),
  ];
  if (then.ported.files > 0 || now.ported.files > 0) {
    lines.push(pair("fsh files", then.ported.files, now.ported.files));
    lines.push(pair("fsh lines", then.ported.lines, now.ported.lines));
  }
  if (c.rules.length === 0) {
    lines.push("");
    lines.push("no rule's count changed");
  }
  if (porter.length > 0) {
    lines.push("");
    lines.push("rewrites that changed");
    for (const m of porter) lines.push(movedLine(m));
  }
  if (waiting.length > 0) {
    lines.push("");
    lines.push("waiting on Fish, changed");
    for (const m of waiting) lines.push(movedLine(m));
  }
  return lines.join("\n");
}

function movedRows(moved: Ref<Moved[]>): string[][] {
  return moved.map((m) => [
    `${m.change > 0 ? "+" : ""}${m.change}`,
    cell(m.title),
    `${m.then}`,
    `${m.now}`,
  ]);
}

function grades(then: string | null, now: string | null): string {
  return `${then !== null ? then : "none"} -> ${now !== null ? now : "none"}`;
}

// A comparison as Markdown: the grade and score then and now, then each rule whose count moved.
export function formatComparisonMarkdown(c: Ref<Comparison>): string {
  const then: Ref<Summary> = c.then;
  const now: Ref<Summary> = c.now;
  const row = (label: string, a: f64, b: f64): string[] => [
    label,
    `${a}`,
    `${b}`,
    delta(a, b).replace(/^ \((.*)\)$/, "$1"),
  ];
  let lines = [`### fishc survey: grade ${grades(then.grade, now.grade)}`, ""];
  let rows = [
    row("score per 1000 lines", then.score, now.score),
    row("files", then.files as f64, now.files as f64),
    row("lines", then.lines as f64, now.lines as f64),
    row("unread lines", then.unread.lines as f64, now.unread.lines as f64),
    row("rejected", then.counts.reject as f64, now.counts.reject as f64),
    row("guided", then.counts.guided as f64, now.counts.guided as f64),
    row("auto-fix", then.counts.auto as f64, now.counts.auto as f64),
    row(
      "waiting",
      then.counts.unsupported as f64,
      now.counts.unsupported as f64,
    ),
  ];
  if (then.ported.files > 0 || now.ported.files > 0) {
    rows.push(
      row("Fish files", then.ported.files as f64, now.ported.files as f64),
    );
    rows.push(
      row("Fish lines", then.ported.lines as f64, now.ported.lines as f64),
    );
  }
  for (const l of table("| then| now| change", rows)) lines.push(l);
  const porter = c.rules.filter((m) => m.action !== "unsupported");
  const waiting = c.rules.filter((m) => m.action === "unsupported");
  if (c.rules.length === 0) {
    lines.push("");
    lines.push("No rule's count changed.");
  }
  const blocked = c.rules.filter(
    (m) =>
      (m.action === "reject" || m.action === "unsupported") && m.change > 0,
  );
  if (blocked.length > 0) {
    let more: i64 = 0;
    for (const m of blocked) more += m.change;
    const rows = blocked.map((m) => [
      `+${m.change}`,
      cell(m.title),
      m.seen
        .map((e) => `\`${cell(`${e.file}:${e.line}:${e.col}`)}\``)
        .join(", "),
    ]);
    section(
      lines,
      `Newly blocked lines (${more})`,
      table(" more|construct|found at, e.g.", rows),
    );
  }
  if (porter.length > 0)
    section(
      lines,
      "Rewrites that changed",
      table(" change|rewrite| then| now", movedRows(porter)),
    );
  if (waiting.length > 0)
    section(
      lines,
      "Waiting on Fish, changed",
      table(" change|construct| then| now", movedRows(waiting)),
    );
  return lines.join("\n");
}
