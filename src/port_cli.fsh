import type { Edit } from "./migrate.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import type { Declarator, Expr, Param, Stmt } from "./parser.fsh";
import { cloneExpr } from "./rebuild.fsh";
import { applied, lineEnd, stmtEnd } from "./routes.fsh";

// Commander and yargs CLI programs ported to Fish's `parseArgs<T>()` from `std:util`:
// options and positional arguments become a typed `Args` (or discriminated `Command` union for
// subcommands), descriptions become doc comments with short flags kept, defaults are applied
// when reading fields, and `.action(...)` / command handlers become `main()`'s body. Methods or
// settings without a `parseArgs<T>()` equivalent are left as explicit `// TODO(port): ...`
// comments rather than commenting out the program.

export type CliMigration = {
  text: string;
  count: usize;
  guided: usize;
};

type CliOpt = {
  name: string;
  propName: string;
  short: string;
  desc: string;
  baseType: string;
  optional: boolean;
  many: boolean;
  negated: boolean;
  defaultText: string;
};

type CliPositional = {
  name: string;
  desc: string;
  required: boolean;
  variadic: boolean;
  defaultText: string;
  baseType: string;
};

type CliAction = {
  isAsync: boolean;
  params: string[];
  destructured: string[][];
  bodyText: string;
  isExprBody: boolean;
};

type CliCommand = {
  name: string;
  desc: string;
  options: CliOpt[];
  positionals: CliPositional[];
  action?: CliAction;
  todos: string[];
};

type CliProgram = {
  kind: "commander" | "yargs";
  root: CliCommand;
  subcommands: CliCommand[];
  importRanges: [usize, usize][];
  consumedStmts: Set<usize>;
  anchorStmt: i64;
  parseStmt: i64;
  optsVar: string;
  argsVar: string;
  afterParseStmts: usize[];
  todos: string[];
};

type CallStep = {
  method: string;
  args: Expr[];
  start: usize;
  end: usize;
};

function emptyCommand(name: string): CliCommand {
  return {
    name,
    desc: "",
    options: [],
    positionals: [],
    action: undefined,
    todos: [],
  };
}

// Rewrites a `commander` or `yargs` CLI program in `src` to `parseArgs<T>()`.
export function migrateCli(src: string, program: Ref<Stmt[]>): CliMigration {
  let cli = detectCommander(src, program);
  if (cli === undefined) cli = detectYargs(src, program);
  if (cli === undefined) return { text: src, count: 0, guided: 0 };

  const c = cli!;
  if (c.anchorStmt < 0) return { text: src, count: 0, guided: 0 };

  let hasMain = false;
  let hasParseArgsImport = false;
  for (const st of program) {
    if (
      st.kind === "import" &&
      (st.module === "std:util" || st.module === "node:util") &&
      st.named !== undefined &&
      st.named!.some((s) => (s.alias ?? s.name) === "parseArgs")
    )
      hasParseArgsImport = true;
    const decl: Ref<Stmt> = st.kind === "export" ? st.body : st;
    if (decl.kind === "function" && decl.name === "main") hasMain = true;
    if (
      decl.kind === "let" &&
      decl.declarations.some(
        (d) => d.target.kind === "ident" && d.target.name === "main",
      )
    )
      hasMain = true;
  }

  let edits: Edit[] = [];
  for (let i: usize = 0; i < c.importRanges.length; i++) {
    const r = c.importRanges[i]!;
    const replacement =
      i === 0 && !hasParseArgsImport
        ? `import { parseArgs } from "std:util";\n`
        : "";
    edits.push({ start: r[0], end: lineEnd(src, r[1]), text: replacement });
  }

  const emitted = emitCliProgram(src, program, c, !hasMain);
  const anchor: Ref<Stmt> = program[c.anchorStmt as usize]!;
  edits.push({
    start: anchor.start,
    end: stmtEnd(src, anchor.end),
    text: emitted.text,
  });

  for (const idx of c.consumedStmts) {
    if ((idx as i64) === c.anchorStmt) continue;
    const st: Ref<Stmt> = program[idx]!;
    edits.push({ start: st.start, end: lineEnd(src, st.end), text: "" });
  }
  for (const idx of c.afterParseStmts) {
    if ((idx as i64) === c.anchorStmt || c.consumedStmts.has(idx)) continue;
    const st: Ref<Stmt> = program[idx]!;
    edits.push({ start: st.start, end: lineEnd(src, st.end), text: "" });
  }

  return {
    text: applied(src, 0, src.length, edits),
    count: c.consumedStmts.size + c.importRanges.length,
    guided: emitted.todos,
  };
}

// --- Commander detection and extraction ---

function detectCommander(
  src: string,
  program: Ref<Stmt[]>,
): CliProgram | undefined {
  let commandCtors = new Set<string>();
  let programVars = new Set<string>();
  let nsNames = new Set<string>();
  let importRanges: [usize, usize][] = [];
  let todos: string[] = [];

  for (const st of program) {
    if (st.kind !== "import") continue;
    if (st.module !== "commander") continue;
    importRanges.push([st.start, st.end]);
    if (st.typeOnly) continue;
    if (st.default !== null) nsNames.add(st.default!);
    if (st.namespace !== null) nsNames.add(st.namespace!);
    if (st.named !== undefined && st.named !== null) {
      for (const spec of st.named!) {
        const local = spec.alias ?? spec.name;
        if (spec.name === "Command") commandCtors.add(local);
        else if (spec.name === "program") programVars.add(local);
        else
          todos.push(
            `commander import '${spec.name}' has no parseArgs<T>() equivalent`,
          );
      }
    }
  }
  if (importRanges.length === 0) return undefined;

  let cli: CliProgram = {
    kind: "commander",
    root: emptyCommand(""),
    subcommands: [],
    importRanges,
    consumedStmts: new Set<usize>(),
    anchorStmt: -1,
    parseStmt: -1,
    optsVar: "",
    argsVar: "",
    afterParseStmts: [],
    todos,
  };

  // Map from variable name to the CliCommand it configures (root or a subcommand).
  let varToCmd = new Map<string, i64>(); // -1 = root, >= 0 = index into cli.subcommands
  for (const v of programVars) varToCmd.set(v, -1);

  for (let i: usize = 0; i < program.length; i++) {
    const st: Ref<Stmt> = program[i]!;
    if (st.kind === "import") continue;

    // `const program = new Command(...)...` or `const sub = program.command(...)...` or `const opts = program.opts()`
    if (st.kind === "let" && st.declarations.length === 1) {
      const d: Ref<Declarator> = st.declarations[0]!;
      if (d.target.kind === "ident" && d.init !== null) {
        const init: Ref<Expr> = unwrapAwait(d.init!);
        const chain = unwindChain(init);
        // `const opts = program.opts()`
        if (
          chain.steps.length === 1 &&
          chain.steps[0]!.method === "opts" &&
          chain.base.kind === "ident" &&
          varToCmd.get(chain.base.name) === -1
        ) {
          cli.optsVar = d.target.name;
          cli.consumedStmts.add(i);
          continue;
        }
        // `const args = program.args`
        if (
          init.kind === "member" &&
          init.name === "args" &&
          init.object.kind === "ident" &&
          varToCmd.get(init.object.name) === -1
        ) {
          cli.argsVar = d.target.name;
          cli.consumedStmts.add(i);
          continue;
        }
        // `const p = new Command("name")...` or `const p = new commander.Command(...)...`
        if (isCommanderCtor(chain.base, commandCtors, nsNames)) {
          if (cli.anchorStmt < 0) cli.anchorStmt = i as i64;
          cli.consumedStmts.add(i);
          // Check if this is a standalone subcommand created with `new Command("sub")` when root already exists.
          const ctorName = commanderCtorName(chain.base);
          if (programVars.size === 0 && varToCmd.size === 0) {
            varToCmd.set(d.target.name, -1);
            applyCommanderSteps(src, cli, -1, chain.steps, i);
          } else if (ctorName !== "") {
            const subIdx = addSubcommand(cli, ctorName);
            varToCmd.set(d.target.name, subIdx);
            applyCommanderSteps(src, cli, subIdx, chain.steps, i);
          } else {
            varToCmd.set(d.target.name, -1);
            applyCommanderSteps(src, cli, -1, chain.steps, i);
          }
          continue;
        }
        // `const sub = program.command("build <entry>")...`
        if (
          chain.base.kind === "ident" &&
          varToCmd.has(chain.base.name) &&
          chain.steps.length > 0
        ) {
          if (cli.anchorStmt < 0) cli.anchorStmt = i as i64;
          cli.consumedStmts.add(i);
          const owner = varToCmd.get(chain.base.name)!;
          const targetIdx = applyCommanderSteps(
            src,
            cli,
            owner,
            chain.steps,
            i,
          );
          varToCmd.set(d.target.name, targetIdx);
          continue;
        }
        // `const p = commander.program...`
        if (isCommanderNsProgram(chain.base, nsNames)) {
          if (cli.anchorStmt < 0) cli.anchorStmt = i as i64;
          cli.consumedStmts.add(i);
          varToCmd.set(d.target.name, -1);
          applyCommanderSteps(src, cli, -1, chain.steps, i);
          continue;
        }
      }
    }

    // Expression statement: `program.option(...)...`, `new Command()...parse()`, `program.addCommand(sub)`
    if (st.kind === "expr") {
      const expr: Ref<Expr> = unwrapAwait(st.expr);
      const chain = unwindChain(expr);
      if (isCommanderCtor(chain.base, commandCtors, nsNames)) {
        if (cli.anchorStmt < 0) cli.anchorStmt = i as i64;
        cli.consumedStmts.add(i);
        applyCommanderSteps(src, cli, -1, chain.steps, i);
        continue;
      }
      if (isCommanderNsProgram(chain.base, nsNames)) {
        if (cli.anchorStmt < 0) cli.anchorStmt = i as i64;
        cli.consumedStmts.add(i);
        applyCommanderSteps(src, cli, -1, chain.steps, i);
        continue;
      }
      if (
        chain.base.kind === "ident" &&
        varToCmd.has(chain.base.name) &&
        chain.steps.length > 0
      ) {
        if (cli.anchorStmt < 0) cli.anchorStmt = i as i64;
        cli.consumedStmts.add(i);
        const owner = varToCmd.get(chain.base.name)!;
        applyCommanderSteps(src, cli, owner, chain.steps, i);
        continue;
      }
    }

    // If `.parse()` already ran and there is no `.action()` or subcommand handler, collect
    // subsequent top-level executable statements into `main()`.
    if (
      cli.parseStmt >= 0 &&
      cli.root.action === undefined &&
      cli.subcommands.length === 0 &&
      isExecutableTopStmt(st)
    ) {
      cli.afterParseStmts.push(i);
    }
  }

  if (cli.anchorStmt < 0) return undefined;
  return cli;
}

function isCommanderCtor(
  e: Ref<Expr>,
  ctors: Ref<Set<string>>,
  nsNames: Ref<Set<string>>,
): boolean {
  if (e.kind !== "new") return false;
  if (e.callee.kind === "ident" && ctors.has(e.callee.name)) return true;
  if (
    e.callee.kind === "member" &&
    e.callee.name === "Command" &&
    e.callee.object.kind === "ident" &&
    nsNames.has(e.callee.object.name)
  )
    return true;
  return false;
}

function commanderCtorName(e: Ref<Expr>): string {
  if (e.kind !== "new" || e.args === null || e.args!.length === 0) return "";
  return stringLit(e.args![0]!) ?? "";
}

function isCommanderNsProgram(
  e: Ref<Expr>,
  nsNames: Ref<Set<string>>,
): boolean {
  return (
    e.kind === "member" &&
    e.name === "program" &&
    e.object.kind === "ident" &&
    nsNames.has(e.object.name)
  );
}

function addSubcommand(cli: Mut<CliProgram>, spec: string): i64 {
  const parts = parseCommandSpec(spec);
  const subName = toKebabCase(parts.name);
  let cmd = emptyCommand(subName);
  for (const pos of parts.positionals) cmd.positionals.push(pos.clone());
  cli.subcommands.push(cmd);
  return (cli.subcommands.length - 1) as i64;
}

function applyCommanderSteps(
  src: string,
  cli: Mut<CliProgram>,
  startIdx: i64,
  steps: Ref<CallStep[]>,
  stmtIdx: usize,
): i64 {
  let cur = startIdx;
  for (const step of steps) {
    const m = step.method;
    if (m === "command") {
      const spec = step.args.length > 0 ? stringLit(step.args[0]!) : undefined;
      if (spec !== undefined && spec!.trim() !== "") {
        cur = addSubcommand(cli, spec!);
        if (step.args.length > 1) {
          const d = stringLit(step.args[1]!);
          if (d !== undefined) cli.subcommands[cur as usize]!.desc = d!;
        }
      } else {
        addTodo(
          cli,
          cur,
          `commander .command(...) with dynamic name has no parseArgs<T>() equivalent`,
        );
      }
      continue;
    }
    if (m === "addCommand") {
      // Subcommand was already registered when `new Command("sub")` was seen.
      continue;
    }
    if (m === "name") {
      // Executable name comes from the compiled binary in parseArgs<T>().
      continue;
    }
    if (m === "description") {
      const d = step.args.length > 0 ? stringLit(step.args[0]!) : undefined;
      if (d !== undefined) {
        if (cur < 0) cli.root.desc = d!;
        else cli.subcommands[cur as usize]!.desc = d!;
      }
      continue;
    }
    if (m === "version") {
      const v = step.args.length > 0 ? stringLit(step.args[0]!) : undefined;
      const label = v !== undefined ? JSON.stringify(v!) : "...";
      addTodo(
        cli,
        cur,
        `commander .version(${label}) has no parseArgs<T>() equivalent`,
      );
      continue;
    }
    if (m === "option" || m === "requiredOption") {
      const flags = step.args.length > 0 ? stringLit(step.args[0]!) : undefined;
      if (flags === undefined) {
        addTodo(
          cli,
          cur,
          `commander .${m}(...) with dynamic flags has no parseArgs<T>() equivalent`,
        );
        continue;
      }
      const desc = step.args.length > 1 ? (stringLit(step.args[1]!) ?? "") : "";
      const parsed = parseCommanderOption(
        src,
        flags!,
        desc,
        m === "requiredOption",
        step.args.length > 2 ? step.args[2] : undefined,
        step.args.length > 3 ? step.args[3] : undefined,
      );
      if (parsed.todo !== "") addTodo(cli, cur, parsed.todo);
      upsertCmdOption(cli, cur, parsed.opt);
      continue;
    }
    if (m === "argument") {
      const spec = step.args.length > 0 ? stringLit(step.args[0]!) : undefined;
      if (spec !== undefined) {
        let pos = parsePositionalToken(spec!);
        if (pos !== undefined) {
          const desc =
            step.args.length > 1 ? (stringLit(step.args[1]!) ?? "") : "";
          let p = pos!;
          p.desc = desc;
          if (step.args.length > 2) {
            const def = literalDefault(src, step.args[2]!);
            if (def !== undefined) {
              p.defaultText = def!.text;
              p.baseType = def!.baseType;
            }
          }
          if (cur < 0) cli.root.positionals.push(p);
          else cli.subcommands[cur as usize]!.positionals.push(p);
        }
      }
      continue;
    }
    if (m === "arguments") {
      const spec = step.args.length > 0 ? stringLit(step.args[0]!) : undefined;
      if (spec !== undefined) {
        for (const tok of spec!.trim().split(/\s+/)) {
          const pos = parsePositionalToken(tok);
          if (pos !== undefined) {
            if (cur < 0) cli.root.positionals.push(pos!);
            else cli.subcommands[cur as usize]!.positionals.push(pos!);
          }
        }
      }
      continue;
    }
    if (m === "action") {
      if (step.args.length > 0) {
        const act = extractAction(src, step.args[0]!);
        if (act !== undefined) {
          if (cur < 0) cli.root.action = act;
          else cli.subcommands[cur as usize]!.action = act;
        } else {
          addTodo(
            cli,
            cur,
            `commander .action(${src.slice(step.args[0]!.start as i64, step.args[0]!.end as i64).trim()}) could not be inlined into main()`,
          );
        }
      }
      continue;
    }
    if (m === "parse" || m === "parseAsync") {
      cli.parseStmt = stmtIdx as i64;
      continue;
    }
    // Unsupported Commander method: record explicit TODO comment naming it.
    addTodo(cli, cur, `commander .${m}() has no parseArgs<T>() equivalent`);
  }
  return cur;
}

// --- Yargs detection and extraction ---

function detectYargs(
  src: string,
  program: Ref<Stmt[]>,
): CliProgram | undefined {
  let yargsNames = new Set<string>();
  let importRanges: [usize, usize][] = [];

  for (const st of program) {
    if (st.kind !== "import") continue;
    if (st.module === "yargs" || st.module === "yargs/yargs") {
      importRanges.push([st.start, st.end]);
      if (st.typeOnly) continue;
      if (st.default !== null) yargsNames.add(st.default!);
      if (st.namespace !== null) yargsNames.add(st.namespace!);
      continue;
    }
    if (st.module === "yargs/helpers") {
      importRanges.push([st.start, st.end]);
    }
  }
  if (importRanges.length === 0 || yargsNames.size === 0) return undefined;

  let cli: CliProgram = {
    kind: "yargs",
    root: emptyCommand(""),
    subcommands: [],
    importRanges,
    consumedStmts: new Set<usize>(),
    anchorStmt: -1,
    parseStmt: -1,
    optsVar: "",
    argsVar: "",
    afterParseStmts: [],
    todos: [],
  };

  let cliVars = new Set<string>();

  for (let i: usize = 0; i < program.length; i++) {
    const st: Ref<Stmt> = program[i]!;
    if (st.kind === "import") continue;

    if (st.kind === "let" && st.declarations.length === 1) {
      const d: Ref<Declarator> = st.declarations[0]!;
      if (d.target.kind === "ident" && d.init !== null) {
        const init: Ref<Expr> = unwrapAwait(d.init!);
        const unwrapped = unwrapYargsArgv(init);
        const chain = unwindChain(unwrapped.expr);
        const isYargsRoot = isYargsCall(chain.base, yargsNames);
        const isYargsVar =
          chain.base.kind === "ident" && cliVars.has(chain.base.name);
        if (isYargsRoot || isYargsVar) {
          if (cli.anchorStmt < 0) cli.anchorStmt = i as i64;
          cli.consumedStmts.add(i);
          const didParse =
            applyYargsSteps(src, cli, -1, chain.steps, i) || unwrapped.wasArgv;
          if (didParse) {
            cli.parseStmt = i as i64;
            cli.optsVar = d.target.name;
          } else {
            cliVars.add(d.target.name);
          }
          continue;
        }
      }
    }

    if (st.kind === "expr") {
      const expr: Ref<Expr> = unwrapAwait(st.expr);
      const unwrapped = unwrapYargsArgv(expr);
      const chain = unwindChain(unwrapped.expr);
      const isYargsRoot = isYargsCall(chain.base, yargsNames);
      const isYargsVar =
        chain.base.kind === "ident" && cliVars.has(chain.base.name);
      if (isYargsRoot || isYargsVar) {
        if (cli.anchorStmt < 0) cli.anchorStmt = i as i64;
        cli.consumedStmts.add(i);
        const didParse =
          applyYargsSteps(src, cli, -1, chain.steps, i) || unwrapped.wasArgv;
        if (didParse) cli.parseStmt = i as i64;
        continue;
      }
    }

    if (
      cli.parseStmt >= 0 &&
      cli.root.action === undefined &&
      cli.subcommands.length === 0 &&
      isExecutableTopStmt(st)
    ) {
      cli.afterParseStmts.push(i);
    }
  }

  if (cli.anchorStmt < 0) return undefined;
  return cli;
}

function unwrapYargsArgv(e: Ref<Expr>): { expr: Ref<Expr>; wasArgv: boolean } {
  if (e.kind === "member" && e.name === "argv")
    return { expr: e.object, wasArgv: true };
  return { expr: e, wasArgv: false };
}

function isYargsCall(e: Ref<Expr>, yargsNames: Ref<Set<string>>): boolean {
  if (e.kind === "ident" && yargsNames.has(e.name)) return true;
  if (
    e.kind === "call" &&
    e.callee.kind === "ident" &&
    yargsNames.has(e.callee.name)
  )
    return true;
  return false;
}

function applyYargsSteps(
  src: string,
  cli: Mut<CliProgram>,
  cmdIdx: i64,
  steps: Ref<CallStep[]>,
  stmtIdx: usize,
): boolean {
  let parsed = false;
  for (const step of steps) {
    const m = step.method;
    if (m === "parse" || m === "parseSync" || m === "parseAsync") {
      cli.parseStmt = stmtIdx as i64;
      parsed = true;
      continue;
    }
    if (
      m === "help" ||
      m === "strict" ||
      m === "strictCommands" ||
      m === "strictOptions" ||
      m === "demandCommand" ||
      m === "scriptName"
    ) {
      continue;
    }
    if (m === "usage") {
      const u = step.args.length > 0 ? stringLit(step.args[0]!) : undefined;
      if (u !== undefined) {
        if (cmdIdx < 0 && cli.root.desc === "") cli.root.desc = u!;
        else if (cmdIdx >= 0 && cli.subcommands[cmdIdx as usize]!.desc === "")
          cli.subcommands[cmdIdx as usize]!.desc = u!;
      }
      continue;
    }
    if (m === "option" || m === "opt") {
      if (step.args.length === 1 && step.args[0]!.kind === "object") {
        applyYargsOptionsObject(src, cli, cmdIdx, step.args[0]!);
      } else if (step.args.length >= 2) {
        const key = stringLit(step.args[0]!);
        if (key !== undefined && step.args[1]!.kind === "object") {
          applyYargsOptionConfig(src, cli, cmdIdx, key!, step.args[1]!);
        }
      }
      continue;
    }
    if (m === "options" || m === "opts") {
      if (step.args.length > 0 && step.args[0]!.kind === "object") {
        applyYargsOptionsObject(src, cli, cmdIdx, step.args[0]!);
      }
      continue;
    }
    if (m === "positional") {
      const key = step.args.length > 0 ? stringLit(step.args[0]!) : undefined;
      if (
        key !== undefined &&
        step.args.length > 1 &&
        step.args[1]!.kind === "object"
      ) {
        applyYargsPositionalConfig(src, cli, cmdIdx, key!, step.args[1]!);
      }
      continue;
    }
    if (m === "alias") {
      if (step.args.length >= 2) {
        const a = stringLit(step.args[0]!);
        const b = stringLit(step.args[1]!);
        if (a !== undefined && b !== undefined) {
          if (a! === "h" && b! === "help") continue;
          if (b! === "h" && a! === "help") continue;
          const longName = a!.length === 1 ? b! : a!;
          const shortName = a!.length === 1 ? a! : b!.length === 1 ? b! : "";
          if (shortName !== "") {
            let opt = findOrCreateYargsOpt(cmdOptions(cli, cmdIdx), longName);
            opt.short = shortName;
            upsertCmdOption(cli, cmdIdx, opt);
          }
        }
      }
      continue;
    }
    if (m === "describe") {
      if (step.args.length >= 2) {
        const k = stringLit(step.args[0]!);
        const d = stringLit(step.args[1]!);
        if (k !== undefined && d !== undefined) {
          let opt = findOrCreateYargsOpt(cmdOptions(cli, cmdIdx), k!);
          opt.desc = d!;
          upsertCmdOption(cli, cmdIdx, opt);
        }
      }
      continue;
    }
    if (m === "default") {
      if (step.args.length >= 2) {
        const k = stringLit(step.args[0]!);
        const def = literalDefault(src, step.args[1]!);
        if (k !== undefined && def !== undefined) {
          let opt = findOrCreateYargsOpt(cmdOptions(cli, cmdIdx), k!);
          opt.defaultText = def!.text;
          opt.baseType = def!.baseType;
          opt.optional = opt.baseType !== "boolean" || def!.text === "true";
          upsertCmdOption(cli, cmdIdx, opt);
        }
      }
      continue;
    }
    if (
      m === "boolean" ||
      m === "string" ||
      m === "number" ||
      m === "array" ||
      m === "demandOption"
    ) {
      const names = stringOrStringArray(
        step.args.length > 0 ? step.args[0] : undefined,
      );
      for (const n of names) {
        let opt = findOrCreateYargsOpt(cmdOptions(cli, cmdIdx), n);
        if (m === "boolean") {
          opt.baseType = "boolean";
          opt.optional = false;
        } else if (m === "string") {
          opt.baseType = "string";
        } else if (m === "number") {
          if (opt.baseType !== "i64") opt.baseType = "f64";
        } else if (m === "array") {
          opt.many = true;
          opt.optional = false;
        } else if (m === "demandOption") {
          opt.optional = false;
        }
        upsertCmdOption(cli, cmdIdx, opt);
      }
      continue;
    }
    if (m === "command") {
      applyYargsCommand(src, cli, step.args, stmtIdx);
      continue;
    }
    addTodo(cli, cmdIdx, `yargs .${m}() has no parseArgs<T>() equivalent`);
  }
  return parsed;
}

function applyYargsCommand(
  src: string,
  cli: Mut<CliProgram>,
  args: Ref<Expr[]>,
  stmtIdx: usize,
): void {
  if (args.length === 0) return;
  // Object form: `.command({ command: "...", describe: "...", builder: ..., handler: ... })`
  if (args[0]!.kind === "object") {
    const obj: Ref<Expr> = args[0]!;
    const specExpr = objectProp(obj, "command");
    const spec = specExpr !== undefined ? stringLit(specExpr!) : undefined;
    if (spec === undefined) {
      cli.todos.push(
        `yargs .command({...}) without string command has no parseArgs<T>() equivalent`,
      );
      return;
    }
    const subIdx = addSubcommand(cli, spec!);
    const descExpr =
      objectProp(obj, "describe") ??
      objectProp(obj, "description") ??
      objectProp(obj, "desc");
    if (descExpr !== undefined) {
      const d = stringLit(descExpr!);
      if (d !== undefined) cli.subcommands[subIdx as usize]!.desc = d!;
    }
    const builder = objectProp(obj, "builder");
    if (builder !== undefined)
      applyYargsBuilder(src, cli, subIdx, builder!, stmtIdx);
    const handler = objectProp(obj, "handler");
    if (handler !== undefined) {
      const act = extractAction(src, handler!);
      if (act !== undefined) cli.subcommands[subIdx as usize]!.action = act;
    }
    return;
  }

  // Positional args form: `.command(cmd, desc, builder?, handler?)`
  const spec = stringLit(args[0]!);
  if (spec === undefined) {
    cli.todos.push(
      `yargs .command(...) with dynamic command has no parseArgs<T>() equivalent`,
    );
    return;
  }
  const subIdx = addSubcommand(cli, spec!);
  if (args.length > 1) {
    const d = stringLit(args[1]!);
    if (d !== undefined) cli.subcommands[subIdx as usize]!.desc = d!;
  }
  if (args.length === 3) {
    // Either `(cmd, desc, handler)` or `(cmd, desc, builderObj)`
    if (args[2]!.kind === "object") {
      applyYargsBuilder(src, cli, subIdx, args[2]!, stmtIdx);
    } else {
      const act = extractAction(src, args[2]!);
      if (act !== undefined) cli.subcommands[subIdx as usize]!.action = act;
    }
  } else if (args.length >= 4) {
    applyYargsBuilder(src, cli, subIdx, args[2]!, stmtIdx);
    const act = extractAction(src, args[3]!);
    if (act !== undefined) cli.subcommands[subIdx as usize]!.action = act;
  }
}

function applyYargsBuilder(
  src: string,
  cli: Mut<CliProgram>,
  subIdx: i64,
  builder: Ref<Expr>,
  stmtIdx: usize,
): void {
  if (builder.kind === "object") {
    applyYargsOptionsObject(src, cli, subIdx, builder);
    return;
  }
  if (builder.kind === "arrow") {
    if (!Array.isArray(builder.body)) {
      const chain = unwindChain(builder.body);
      applyYargsSteps(src, cli, subIdx, chain.steps, stmtIdx);
    } else {
      for (const st of builder.body) {
        if (st.kind === "expr") {
          const chain = unwindChain(st.expr);
          applyYargsSteps(src, cli, subIdx, chain.steps, stmtIdx);
        } else if (st.kind === "return" && st.value !== null) {
          const chain = unwindChain(st.value!);
          applyYargsSteps(src, cli, subIdx, chain.steps, stmtIdx);
        }
      }
    }
  } else if (builder.kind === "function") {
    for (const st of builder.body) {
      if (st.kind === "expr") {
        const chain = unwindChain(st.expr);
        applyYargsSteps(src, cli, subIdx, chain.steps, stmtIdx);
      } else if (st.kind === "return" && st.value !== null) {
        const chain = unwindChain(st.value!);
        applyYargsSteps(src, cli, subIdx, chain.steps, stmtIdx);
      }
    }
  }
}

function applyYargsOptionsObject(
  src: string,
  cli: Mut<CliProgram>,
  cmdIdx: i64,
  obj: Ref<Expr>,
): void {
  if (obj.kind !== "object") return;
  for (const p of obj.props) {
    if (p.kind !== "property" || typeof p.key !== "string") continue;
    if (p.value.kind === "object") {
      applyYargsOptionConfig(src, cli, cmdIdx, p.key, p.value);
    }
  }
}

function applyYargsOptionConfig(
  src: string,
  cli: Mut<CliProgram>,
  cmdIdx: i64,
  rawName: string,
  cfg: Ref<Expr>,
): void {
  let opt = findOrCreateYargsOpt(cmdOptions(cli, cmdIdx), rawName);

  const aliasExpr = objectProp(cfg, "alias");
  if (aliasExpr !== undefined) {
    const a = stringLit(aliasExpr!);
    if (a !== undefined && a!.length === 1) opt.short = a!;
  }
  const descExpr =
    objectProp(cfg, "describe") ??
    objectProp(cfg, "description") ??
    objectProp(cfg, "desc");
  if (descExpr !== undefined) {
    const d = stringLit(descExpr!);
    if (d !== undefined) opt.desc = d!;
  }
  const typeExpr = objectProp(cfg, "type");
  if (typeExpr !== undefined) {
    const t = stringLit(typeExpr!);
    if (t === "boolean") {
      opt.baseType = "boolean";
      opt.optional = false;
    } else if (t === "string") {
      opt.baseType = "string";
      opt.optional = true;
    } else if (t === "number") {
      opt.baseType = "f64";
      opt.optional = true;
    } else if (t === "array") {
      opt.many = true;
      opt.optional = false;
    } else if (t === "count") {
      opt.baseType = "boolean";
      opt.many = true;
      opt.optional = false;
      addTodo(
        cli,
        cmdIdx,
        `yargs count option '${rawName}' has no direct parseArgs<T>() equivalent`,
      );
    }
  }
  const arrayExpr = objectProp(cfg, "array");
  if (arrayExpr !== undefined) {
    const ae: Ref<Expr> = arrayExpr!;
    if (ae.kind === "bool" && ae.value) {
      opt.many = true;
      opt.optional = false;
    }
  }
  const defExpr = objectProp(cfg, "default");
  if (defExpr !== undefined) {
    const def = literalDefault(src, defExpr!);
    if (def !== undefined) {
      opt.defaultText = def!.text;
      if (opt.baseType === "f64" && def!.baseType === "i64")
        opt.baseType = "i64";
      else if (typeExpr === undefined) opt.baseType = def!.baseType;
      if (opt.baseType === "boolean" && def!.text === "true")
        opt.optional = true;
      else if (opt.baseType !== "boolean" && !opt.many) opt.optional = true;
    }
  }
  const demandExpr =
    objectProp(cfg, "demandOption") ??
    objectProp(cfg, "demand") ??
    objectProp(cfg, "require") ??
    objectProp(cfg, "required");
  if (demandExpr !== undefined) {
    const de: Ref<Expr> = demandExpr!;
    if (de.kind === "bool" && de.value) {
      opt.optional = false;
    }
  }
  if (objectProp(cfg, "choices") !== undefined) {
    addTodo(
      cli,
      cmdIdx,
      `yargs choices on option '${rawName}' has no parseArgs<T>() equivalent`,
    );
  }
  if (objectProp(cfg, "coerce") !== undefined) {
    addTodo(
      cli,
      cmdIdx,
      `yargs coerce on option '${rawName}' has no parseArgs<T>() equivalent`,
    );
  }
  upsertCmdOption(cli, cmdIdx, opt);
}

function applyYargsPositionalConfig(
  src: string,
  cli: Mut<CliProgram>,
  cmdIdx: i64,
  name: string,
  cfg: Ref<Expr>,
): void {
  const existing = findCmdPositional(cli, cmdIdx, name);
  let pos: CliPositional =
    existing !== undefined
      ? existing!
      : {
          name,
          desc: "",
          required: false,
          variadic: false,
          defaultText: "",
          baseType: "string",
        };
  const descExpr =
    objectProp(cfg, "describe") ??
    objectProp(cfg, "description") ??
    objectProp(cfg, "desc");
  if (descExpr !== undefined) {
    const d = stringLit(descExpr!);
    if (d !== undefined) pos.desc = d!;
  }
  const typeExpr = objectProp(cfg, "type");
  if (typeExpr !== undefined) {
    const t = stringLit(typeExpr!);
    if (t === "number") pos.baseType = "f64";
    else if (t === "string") pos.baseType = "string";
  }
  const defExpr = objectProp(cfg, "default");
  if (defExpr !== undefined) {
    const def = literalDefault(src, defExpr!);
    if (def !== undefined) {
      pos.defaultText = def!.text;
      if (pos.baseType === "f64" && def!.baseType === "i64")
        pos.baseType = "i64";
      else if (typeExpr === undefined) pos.baseType = def!.baseType;
    }
  }
  upsertCmdPositional(cli, cmdIdx, pos);
}

function findOrCreateYargsOpt(opts: Ref<CliOpt[]>, rawName: string): CliOpt {
  const camel = toCamelCase(rawName);
  for (const o of opts) {
    if (o.name === camel) return o.clone();
  }
  return {
    name: camel,
    propName: camel,
    short: "",
    desc: "",
    baseType: "string",
    optional: true,
    many: false,
    negated: false,
    defaultText: "",
  };
}

// --- Code emission ---

function cmdUsesName(cmd: Ref<CliCommand>, name: string): boolean {
  for (const p of cmd.positionals) {
    if (p.name === name) return true;
  }
  if (cmd.action !== undefined) {
    const act: Ref<CliAction> = cmd.action!;
    for (const p of act.params) {
      if (p === name) return true;
    }
    for (const keys of act.destructured) {
      for (const k of keys) {
        if (k === name) return true;
      }
    }
  }
  return false;
}

function parsedBindingName(cli: Ref<CliProgram>): string {
  if (cli.optsVar === "args" || cli.argsVar === "args") return "parsedArgs";
  if (cmdUsesName(cli.root, "args")) return "parsedArgs";
  for (const sub of cli.subcommands) {
    if (cmdUsesName(sub, "args")) return "parsedArgs";
  }
  return "args";
}

function cmdDestructuresUnderscore(cmd: Ref<CliCommand>): boolean {
  if (cmd.action === undefined) return false;
  const act: Ref<CliAction> = cmd.action!;
  for (const keys of act.destructured) {
    for (const k of keys) {
      if (k === "_") return true;
    }
  }
  return false;
}

function emitCliProgram(
  src: string,
  program: Ref<Stmt[]>,
  cli: Ref<CliProgram>,
  emitMain: boolean,
): { text: string; todos: usize } {
  let out: string[] = [];
  let todoCount: usize = 0;

  for (const t of cli.todos) {
    out.push(`// TODO(port): ${t}`);
    todoCount++;
  }
  for (const t of cli.root.todos) {
    out.push(`// TODO(port): ${t}`);
    todoCount++;
  }

  const argsBind = parsedBindingName(cli);
  const useUnion = cli.subcommands.length >= 2;
  const singleSub = cli.subcommands.length === 1;

  if (useUnion) {
    let typeNames: string[] = [];
    for (const sub of cli.subcommands) {
      for (const t of sub.todos) {
        out.push(`// TODO(port): ${t}`);
        todoCount++;
      }
      const typeName = `${toPascalCase(sub.name)}Args`;
      typeNames.push(typeName);
      const mergedOpts = mergeOptions(cli.root.options, sub.options);
      const forcePos = cli.kind === "yargs" && cmdDestructuresUnderscore(sub);
      out.push(
        emitCommandType(
          typeName,
          sub.name,
          sub.desc,
          mergedOpts,
          sub.positionals,
          forcePos,
        ),
      );
      out.push("");
    }
    if (cli.root.desc !== "") out.push(`/** ${cleanDoc(cli.root.desc)} */`);
    out.push(`type Command = ${typeNames.join(" | ")};`);
  } else if (singleSub) {
    const sub: Ref<CliCommand> = cli.subcommands[0]!;
    for (const t of sub.todos) {
      out.push(`// TODO(port): ${t}`);
      todoCount++;
    }
    const mergedOpts = mergeOptions(cli.root.options, sub.options);
    let posWithSub: CliPositional[] = [
      {
        name: "command",
        desc: `subcommand (${sub.name})`,
        required: true,
        variadic: false,
        defaultText: "",
        baseType: "string",
      },
      ...sub.positionals,
    ];
    out.push(
      emitCommandType(
        "Args",
        "",
        cli.root.desc !== "" ? cli.root.desc : sub.desc,
        mergedOpts,
        posWithSub,
        true,
      ),
    );
  } else {
    const forcePos =
      cli.argsVar !== "" ||
      (cli.kind === "yargs" && cmdDestructuresUnderscore(cli.root));
    out.push(
      emitCommandType(
        "Args",
        "",
        cli.root.desc,
        cli.root.options,
        cli.root.positionals,
        forcePos,
      ),
    );
  }

  if (emitMain) {
    out.push("");
    const anyAsync =
      (cli.root.action !== undefined && cli.root.action!.isAsync) ||
      cli.subcommands.some(
        (s) => s.action !== undefined && s.action!.isAsync,
      ) ||
      hasAwaitInStmts(program, cli.afterParseStmts);
    const sig = anyAsync
      ? "async function main(): Promise<void> {"
      : "function main(): void {";
    out.push(sig);
    if (useUnion) {
      out.push(`  const ${argsBind} = parseArgs<Command>();`);
      for (let i: usize = 0; i < cli.subcommands.length; i++) {
        const sub: Ref<CliCommand> = cli.subcommands[i]!;
        const prefix = i === 0 ? "  if" : "  } else if";
        out.push(
          `${prefix} (${argsBind}.command === ${JSON.stringify(sub.name)}) {`,
        );
        const mergedOpts = mergeOptions(cli.root.options, sub.options);
        const bodyLines = emitActionBody(
          cli.kind,
          mergedOpts,
          sub,
          argsBind,
          0,
          "    ",
        );
        for (const l of bodyLines) out.push(l);
      }
      out.push("  }");
    } else if (singleSub) {
      const sub: Ref<CliCommand> = cli.subcommands[0]!;
      const mergedOpts = mergeOptions(cli.root.options, sub.options);
      out.push(`  const ${argsBind} = parseArgs<Args>();`);
      out.push(
        `  if ((${argsBind}.positionals.at(0) ?? "") === ${JSON.stringify(sub.name)}) {`,
      );
      const bodyLines = emitActionBody(
        cli.kind,
        mergedOpts,
        sub,
        argsBind,
        1,
        "    ",
      );
      for (const l of bodyLines) out.push(l);
      out.push("  }");
    } else {
      out.push(`  const ${argsBind} = parseArgs<Args>();`);
      if (cli.root.action !== undefined) {
        const bodyLines = emitActionBody(
          cli.kind,
          cli.root.options,
          cli.root,
          argsBind,
          0,
          "  ",
        );
        for (const l of bodyLines) out.push(l);
      } else {
        if (cli.optsVar !== "") {
          const objLines = emitOptionsBinding(
            cli.optsVar,
            cli.root.options,
            cli.root.positionals,
            cli.kind === "yargs",
            argsBind,
            0,
            "  ",
          );
          for (const l of objLines) out.push(l);
        }
        if (cli.argsVar !== "") {
          out.push(`  const ${cli.argsVar} = ${argsBind}.positionals;`);
        }
        for (const idx of cli.afterParseStmts) {
          const st: Ref<Stmt> = program[idx]!;
          const raw = src
            .slice(st.start as i64, stmtEnd(src, st.end) as i64)
            .trim();
          for (const l of raw.split("\n")) out.push(`  ${l}`);
        }
      }
    }
    out.push("}");
  }

  return { text: out.join("\n"), todos: todoCount };
}

function emitCommandType(
  typeName: string,
  tag: string,
  desc: string,
  options: Ref<CliOpt[]>,
  positionals: Ref<CliPositional[]>,
  forcePositionals: boolean,
): string {
  let lines: string[] = [];
  if (desc !== "") lines.push(`/** ${cleanDoc(desc)} */`);
  lines.push(`type ${typeName} = {`);
  if (tag !== "") lines.push(`  command: ${JSON.stringify(tag)};`);
  for (const o of options) {
    const doc = formatOptionDoc(o.desc, o.short);
    if (doc !== "") lines.push(`  /** ${doc} */`);
    const optMark = o.optional && !o.many ? "?" : "";
    const arrMark = o.many ? "[]" : "";
    lines.push(`  ${o.name}${optMark}: ${o.baseType}${arrMark};`);
  }
  if (positionals.length > 0 || forcePositionals) {
    const posDoc = positionals
      .map((p) => (p.desc !== "" ? `${p.name}: ${cleanDoc(p.desc)}` : p.name))
      .join(", ");
    if (posDoc !== "") lines.push(`  /** ${posDoc} */`);
    lines.push("  positionals: string[];");
  }
  lines.push("};");
  return lines.join("\n");
}

function emitActionBody(
  kind: "commander" | "yargs",
  options: Ref<CliOpt[]>,
  cmd: Ref<CliCommand>,
  argsBind: string,
  posOffset: usize,
  indent: string,
): string[] {
  const positionals: Ref<CliPositional[]> = cmd.positionals;
  let lines: string[] = [];
  if (cmd.action === undefined) {
    lines.push(`${indent}// TODO(port): add handler for command`);
    return lines;
  }
  const act: Ref<CliAction> = cmd.action!;
  if (kind === "yargs") {
    // Yargs handler takes `(argv)` or `({ port, verbose })`.
    if (act.params.length > 0) {
      const p0 = act.params[0]!;
      if (p0 !== "") {
        for (const l of emitOptionsBinding(
          p0,
          options,
          positionals,
          true,
          argsBind,
          posOffset,
          indent,
        ))
          lines.push(l);
      } else if (
        act.destructured.length > 0 &&
        act.destructured[0]!.length > 0
      ) {
        for (const key of act.destructured[0]!) {
          const expr = resolveOptionOrPosExpr(
            key,
            options,
            positionals,
            argsBind,
            posOffset,
          );
          lines.push(`${indent}const ${key} = ${expr};`);
        }
      }
    }
  } else {
    // Commander action takes `(...positionals, opts, command)`.
    for (let i: usize = 0; i < positionals.length; i++) {
      const p: Ref<CliPositional> = positionals[i]!;
      const paramName =
        i < act.params.length && act.params[i]! !== ""
          ? act.params[i]!
          : p.name;
      lines.push(
        `${indent}const ${paramName} = ${positionalReadExpr(p, argsBind, i + posOffset)};`,
      );
    }
    const optsIdx = positionals.length;
    if (optsIdx < act.params.length) {
      const optsParam = act.params[optsIdx]!;
      if (optsParam !== "") {
        if (options.length > 0) {
          for (const l of emitOptionsBinding(
            optsParam,
            options,
            [],
            false,
            argsBind,
            posOffset,
            indent,
          ))
            lines.push(l);
        }
      } else if (
        optsIdx < act.destructured.length &&
        act.destructured[optsIdx]!.length > 0
      ) {
        for (const key of act.destructured[optsIdx]!) {
          const expr = resolveOptionOrPosExpr(
            key,
            options,
            [],
            argsBind,
            posOffset,
          );
          lines.push(`${indent}const ${key} = ${expr};`);
        }
      }
    }
    if (optsIdx + 1 < act.params.length && act.params[optsIdx + 1]! !== "") {
      lines.push(
        `${indent}// TODO(port): commander action command parameter '${act.params[optsIdx + 1]!}' has no parseArgs<T>() equivalent`,
      );
    }
  }

  const trimmed = act.bodyText.trim();
  if (trimmed !== "") {
    if (act.isExprBody) {
      lines.push(`${indent}${trimmed};`);
    } else {
      for (const l of dedentLines(trimmed)) {
        lines.push(l === "" ? "" : `${indent}${l}`);
      }
    }
  }
  return lines;
}

function emitOptionsBinding(
  varName: string,
  options: Ref<CliOpt[]>,
  positionals: Ref<CliPositional[]>,
  includeYargsExtras: boolean,
  argsBind: string,
  posOffset: usize,
  indent: string,
): string[] {
  let entries: string[] = [];
  for (let i: usize = 0; i < positionals.length; i++) {
    const p: Ref<CliPositional> = positionals[i]!;
    entries.push(
      `${p.name}: ${positionalReadExpr(p, argsBind, i + posOffset)}`,
    );
  }
  for (const o of options) {
    entries.push(`${o.propName}: ${optionReadExpr(o, argsBind)}`);
  }
  if (includeYargsExtras && positionals.length > 0) {
    entries.push(`_: ${argsBind}.positionals`);
  }
  if (entries.length === 0) return [];
  let lines: string[] = [];
  lines.push(`${indent}const ${varName} = {`);
  for (const e of entries) lines.push(`${indent}  ${e},`);
  lines.push(`${indent}};`);
  return lines;
}

function optionReadExpr(o: Ref<CliOpt>, argsBind: string): string {
  if (o.negated) return `!${argsBind}.${o.name}`;
  if (o.defaultText !== "" && o.optional)
    return `${argsBind}.${o.name} ?? ${o.defaultText}`;
  return `${argsBind}.${o.name}`;
}

function positionalReadExpr(
  p: Ref<CliPositional>,
  argsBind: string,
  idx: usize,
): string {
  if (p.variadic) {
    return idx === 0
      ? `${argsBind}.positionals`
      : `${argsBind}.positionals.slice(${idx})`;
  }
  const raw = `${argsBind}.positionals.at(${idx})`;
  if (p.baseType === "i64") {
    const fallback = p.defaultText !== "" ? p.defaultText : "0";
    return `${argsBind}.positionals.length > ${idx} ? (parseInt(${argsBind}.positionals[${idx}]!) ?? ${fallback}) : ${fallback}`;
  }
  if (p.baseType === "f64") {
    const fallback = p.defaultText !== "" ? p.defaultText : "0.0";
    return `${argsBind}.positionals.length > ${idx} ? (Number(${argsBind}.positionals[${idx}]!) ?? ${fallback}) : ${fallback}`;
  }
  if (p.defaultText !== "") return `${raw} ?? ${p.defaultText}`;
  if (p.required) return `${raw} ?? ""`;
  return raw;
}

function resolveOptionOrPosExpr(
  key: string,
  options: Ref<CliOpt[]>,
  positionals: Ref<CliPositional[]>,
  argsBind: string,
  posOffset: usize,
): string {
  for (let i: usize = 0; i < positionals.length; i++) {
    if (positionals[i]!.name === key)
      return positionalReadExpr(positionals[i]!, argsBind, i + posOffset);
  }
  for (const o of options) {
    if (o.propName === key || o.name === key)
      return optionReadExpr(o, argsBind);
  }
  if (key === "_") return `${argsBind}.positionals`;
  return `${argsBind}.${toCamelCase(key)}`;
}

// --- Parsing helpers ---

function parseCommanderOption(
  src: string,
  flags: string,
  desc: string,
  required: boolean,
  arg2: Ref<Expr> | undefined,
  arg3: Ref<Expr> | undefined,
): { opt: CliOpt; todo: string } {
  let short = "";
  let longRaw = "";
  let valueToken = "";

  const tokens = flags
    .replace(/,/g, " ")
    .replace(/\|/g, " ")
    .trim()
    .split(/\s+/);
  for (const tok of tokens) {
    if (tok.startsWith("--")) {
      longRaw = tok.slice(2);
    } else if (tok.startsWith("-") && tok.length === 2) {
      short = tok.slice(1);
    } else if (
      (tok.startsWith("<") && tok.endsWith(">")) ||
      (tok.startsWith("[") && tok.endsWith("]"))
    ) {
      valueToken = tok;
    }
  }

  let negated = false;
  let propRaw = longRaw !== "" ? longRaw : short !== "" ? short : "opt";
  if (longRaw.startsWith("no-") && valueToken === "") {
    negated = true;
    propRaw = longRaw.slice(3);
  }

  const fieldName = toCamelCase(longRaw !== "" ? longRaw : propRaw);
  const propName = toCamelCase(propRaw);
  const takesValue = valueToken !== "";
  const variadic = valueToken.includes("...");

  let baseType = takesValue ? "string" : "boolean";
  let defaultText = "";
  let todo = "";

  if (arg2 !== undefined) {
    const parserKind = coercerType(arg2!);
    if (parserKind !== "") {
      baseType = parserKind;
      if (arg3 !== undefined) {
        const def = literalDefault(src, arg3!);
        if (def !== undefined) defaultText = def!.text;
      }
    } else {
      const def = literalDefault(src, arg2!);
      if (def !== undefined) {
        defaultText = def!.text;
        if (takesValue || def!.baseType === "boolean") baseType = def!.baseType;
      } else if (
        arg2!.kind === "arrow" ||
        arg2!.kind === "function" ||
        arg2!.kind === "ident"
      ) {
        todo = `commander custom option parser for --${longRaw !== "" ? longRaw : fieldName} has no parseArgs<T>() equivalent`;
        if (arg3 !== undefined) {
          const def3 = literalDefault(src, arg3!);
          if (def3 !== undefined) {
            defaultText = def3!.text;
            if (takesValue) baseType = def3!.baseType;
          }
        }
      }
    }
  }

  const optional = variadic
    ? false
    : baseType === "boolean"
      ? !negated && defaultText === "true"
      : !required;

  return {
    opt: {
      name: fieldName,
      propName,
      short,
      desc,
      baseType,
      optional,
      many: variadic,
      negated,
      defaultText,
    },
    todo,
  };
}

function coercerType(e: Ref<Expr>): string {
  if (e.kind === "ident") {
    if (e.name === "parseInt") return "i64";
    if (e.name === "parseFloat" || e.name === "Number") return "f64";
  }
  return "";
}

function parseCommandSpec(spec: string): {
  name: string;
  positionals: CliPositional[];
} {
  const parts = spec.trim().split(/\s+/);
  const name = parts.length > 0 ? parts[0]! : "run";
  let positionals: CliPositional[] = [];
  for (let i: usize = 1; i < parts.length; i++) {
    const p = parsePositionalToken(parts[i]!);
    if (p !== undefined) positionals.push(p!);
  }
  return { name, positionals };
}

function parsePositionalToken(tok: string): CliPositional | undefined {
  const required = tok.startsWith("<") && tok.endsWith(">");
  const opt = tok.startsWith("[") && tok.endsWith("]");
  if (!required && !opt) return undefined;
  let inner = tok.slice(1, (tok.length - 1) as i64).trim();
  const variadic = inner.endsWith("...");
  if (variadic) inner = inner.slice(0, (inner.length - 3) as i64).trim();
  const name = toCamelCase(inner !== "" ? inner : "arg");
  return {
    name,
    desc: "",
    required,
    variadic,
    defaultText: "",
    baseType: "string",
  };
}

function extractAction(src: string, e: Ref<Expr>): CliAction | undefined {
  if (e.kind === "arrow") {
    const info = extractParams(e.params);
    if (!Array.isArray(e.body)) {
      return {
        isAsync: e.async,
        params: info.names,
        destructured: info.destructured,
        bodyText: src.slice(e.body.start as i64, e.body.end as i64),
        isExprBody: true,
      };
    }
    return {
      isAsync: e.async,
      params: info.names,
      destructured: info.destructured,
      bodyText: blockBodyText(src, e.start, e.end, e.body),
      isExprBody: false,
    };
  }
  if (e.kind === "function") {
    const info = extractParams(e.params);
    return {
      isAsync: e.async,
      params: info.names,
      destructured: info.destructured,
      bodyText: blockBodyText(src, e.start, e.end, e.body),
      isExprBody: false,
    };
  }
  return undefined;
}

function extractParams(params: Ref<Param[]>): {
  names: string[];
  destructured: string[][];
} {
  let names: string[] = [];
  let destructured: string[][] = [];
  for (const p of params) {
    if (p.pattern.kind === "ident") {
      names.push(p.pattern.name);
      destructured.push([]);
    } else if (p.pattern.kind === "object") {
      names.push("");
      let keys: string[] = [];
      for (const prop of p.pattern.props) {
        if (prop.value.kind === "ident") {
          keys.push(prop.value.name);
        }
      }
      destructured.push(keys);
    } else {
      names.push("");
      destructured.push([]);
    }
  }
  return { names, destructured };
}

function blockBodyText(
  src: string,
  fnStart: usize,
  fnEnd: usize,
  body: Ref<Stmt[]>,
): string {
  if (body.length === 0) return "";
  const first = body[0]!.start;
  const last = stmtEnd(src, body[body.length - 1]!.end);
  if (first >= fnStart && last <= fnEnd)
    return src.slice(first as i64, last as i64);
  return "";
}

// --- General AST and string utilities ---

function chainBase(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "call") {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind === "member") return chainBase(callee.object);
  }
  return e;
}

function collectChain(e: Ref<Expr>, steps: Mut<CallStep[]>): void {
  if (e.kind === "call") {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind === "member") {
      collectChain(callee.object, steps);
      steps.push({
        method: callee.name,
        args: e.args.map((a) => cloneExpr(a)),
        start: e.start,
        end: e.end,
      });
    }
  }
}

function unwindChain(e: Ref<Expr>): { base: Ref<Expr>; steps: CallStep[] } {
  let steps: CallStep[] = [];
  collectChain(e, steps);
  return { base: chainBase(e), steps };
}

function unwrapAwait(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "unary" && e.op === "await") return e.operand;
  return e;
}

function stringLit(e: Ref<Expr>): string | undefined {
  if (e.kind === "string") return e.value;
  return undefined;
}

function literalDefault(
  src: string,
  e: Ref<Expr>,
): { text: string; baseType: string } | undefined {
  if (e.kind === "string")
    return { text: JSON.stringify(e.value), baseType: "string" };
  if (e.kind === "int") return { text: String(e.value), baseType: "i64" };
  if (e.kind === "float") return { text: String(e.value), baseType: "f64" };
  if (e.kind === "bool")
    return { text: e.value ? "true" : "false", baseType: "boolean" };
  if (
    e.kind === "unary" &&
    e.op === "-" &&
    (e.operand.kind === "int" || e.operand.kind === "float")
  ) {
    return {
      text: src.slice(e.start as i64, e.end as i64),
      baseType: e.operand.kind === "int" ? "i64" : "f64",
    };
  }
  return undefined;
}

function objectProp(obj: Ref<Expr>, name: string): Ref<Expr> | undefined {
  if (obj.kind !== "object") return undefined;
  for (const p of obj.props) {
    if (p.kind === "property" && typeof p.key === "string" && p.key === name)
      return p.value;
  }
  return undefined;
}

function stringOrStringArray(e: Ref<Expr> | undefined): string[] {
  if (e === undefined) return [];
  const expr: Ref<Expr> = e!;
  if (expr.kind === "string") return [expr.value];
  if (expr.kind === "array") {
    let out: string[] = [];
    for (const el of expr.elements) {
      if (el !== null) {
        const item: Ref<Expr> = el!;
        if (item.kind === "string") out.push(item.value);
      }
    }
    return out;
  }
  return [];
}

function addTodo(cli: Mut<CliProgram>, cmdIdx: i64, msg: string): void {
  if (cmdIdx < 0) cli.root.todos.push(msg);
  else cli.subcommands[cmdIdx as usize]!.todos.push(msg);
}

function cmdOptions(cli: Ref<CliProgram>, cmdIdx: i64): Ref<CliOpt[]> {
  return cmdIdx < 0
    ? cli.root.options
    : cli.subcommands[cmdIdx as usize]!.options;
}

function upsertCmdOption(
  cli: Mut<CliProgram>,
  cmdIdx: i64,
  next: CliOpt,
): void {
  if (cmdIdx < 0) upsertOption(cli.root.options, next);
  else upsertOption(cli.subcommands[cmdIdx as usize]!.options, next);
}

function findCmdPositional(
  cli: Ref<CliProgram>,
  cmdIdx: i64,
  name: string,
): CliPositional | undefined {
  const list: Ref<CliPositional[]> =
    cmdIdx < 0
      ? cli.root.positionals
      : cli.subcommands[cmdIdx as usize]!.positionals;
  for (const p of list) {
    if (p.name === name) return p.clone();
  }
  return undefined;
}

function upsertCmdPositional(
  cli: Mut<CliProgram>,
  cmdIdx: i64,
  pos: CliPositional,
): void {
  if (cmdIdx < 0) upsertPositional(cli.root.positionals, pos);
  else upsertPositional(cli.subcommands[cmdIdx as usize]!.positionals, pos);
}

function upsertPositional(
  list: Mut<CliPositional[]>,
  pos: CliPositional,
): void {
  for (let i: usize = 0; i < list.length; i++) {
    if (list[i]!.name === pos.name) {
      list[i] = pos;
      return;
    }
  }
  list.push(pos);
}

function upsertOption(opts: Mut<CliOpt[]>, next: CliOpt): void {
  for (let i: usize = 0; i < opts.length; i++) {
    if (opts[i]!.name === next.name) {
      opts[i] = next;
      return;
    }
  }
  opts.push(next);
}

function mergeOptions(
  globalOpts: Ref<CliOpt[]>,
  subOpts: Ref<CliOpt[]>,
): CliOpt[] {
  let out: CliOpt[] = [];
  for (const o of globalOpts) out.push(o.clone());
  for (const o of subOpts) upsertOption(out, o.clone());
  return out;
}

function isExecutableTopStmt(st: Ref<Stmt>): boolean {
  return (
    st.kind === "expr" ||
    st.kind === "let" ||
    st.kind === "if" ||
    st.kind === "for" ||
    st.kind === "forOf" ||
    st.kind === "forIn" ||
    st.kind === "while" ||
    st.kind === "switch" ||
    st.kind === "try"
  );
}

function hasAwaitNode(n: AnyNode): boolean {
  if (n.of === "expr" && n.node.kind === "unary" && n.node.op === "await")
    return true;
  if (
    n.of === "expr" &&
    (n.node.kind === "arrow" || n.node.kind === "function")
  )
    return false;
  let found = false;
  forEachChild(n, (c) => {
    if (!found && hasAwaitNode(c)) found = true;
  });
  return found;
}

function hasAwaitInStmts(program: Ref<Stmt[]>, indices: Ref<usize[]>): boolean {
  for (const idx of indices) {
    if (hasAwaitNode({ of: "stmt", node: program[idx]! })) return true;
  }
  return false;
}

function toCamelCase(raw: string): string {
  const parts = raw
    .replace(/[^A-Za-z0-9]+/g, " ")
    .trim()
    .split(/\s+/)
    .filter((p) => p !== "");
  if (parts.length === 0) return "opt";
  let out = parts[0]!.charAt(0).toLowerCase() + parts[0]!.slice(1);
  for (let i: usize = 1; i < parts.length; i++) {
    const p = parts[i]!;
    out += p.charAt(0).toUpperCase() + p.slice(1);
  }
  if (!/^[a-z]/.test(out)) out = `opt${out}`;
  return out;
}

function toKebabCase(raw: string): string {
  let out = raw
    .replace(/([a-z0-9])([A-Z])/g, "$1-$2")
    .replace(/[^A-Za-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .toLowerCase();
  if (out === "") return "cmd";
  if (!/^[a-z]/.test(out)) out = `cmd-${out}`;
  return out;
}

function toPascalCase(raw: string): string {
  const parts = raw
    .replace(/[^A-Za-z0-9]+/g, " ")
    .trim()
    .split(/\s+/)
    .filter((p) => p !== "");
  if (parts.length === 0) return "Cmd";
  return parts.map((p) => p.charAt(0).toUpperCase() + p.slice(1)).join("");
}

function formatOptionDoc(desc: string, short: string): string {
  const cleaned = cleanDoc(desc);
  if (short !== "" && cleaned !== "") return `${cleaned} (-${short})`;
  if (short !== "") return `(-${short})`;
  return cleaned;
}

function cleanDoc(s: string): string {
  return s.replace(/\*\//g, "* /").replace(/\s+/g, " ").trim();
}

function dedentLines(text: string): string[] {
  const raw = text.split("\n");
  let minIndent: i64 = -1;
  for (const l of raw) {
    if (l.trim() === "") continue;
    const lead = /^[ \t]*/.exec(l)![0]!.length as i64;
    if (minIndent < 0 || lead < minIndent) minIndent = lead;
  }
  if (minIndent <= 0) return raw;
  return raw.map((l) => (l.trim() === "" ? "" : l.slice(minIndent)));
}
