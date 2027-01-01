// `fishc port --skeleton` porting `commander` and `yargs` CLI programs to `parseArgs<T>()`.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { formatPort, skeleton } from "../../src/port.fsh";
import { fishc, removed, root, scratch } from "./support.fsh";

const COMMANDER_BASIC = `import { Command } from "commander";

const program = new Command();
program
  .name("serve")
  .description("Start the HTTP server")
  .option("-p, --port <number>", "port to listen on", parseInt, 3000)
  .option("-h, --host <host>", "host to bind", "localhost")
  .option("-v, --verbose", "enable verbose logging")
  .option("--no-color", "disable color output")
  .requiredOption("-c, --config <path>", "config file path")
  .argument("<dir>", "root directory")
  .action((dir, opts) => {
    console.log(dir, opts.host, opts.port, opts.verbose, opts.color, opts.config);
  });

program.parse();
`;

const COMMANDER_SUBCOMMANDS = `import { Command } from "commander";

const program = new Command();
program
  .name("tool")
  .description("Project tool")
  .option("-v, --verbose", "verbose output");

program
  .command("build <entry>")
  .description("Build the project")
  .option("-o, --out <dir>", "output directory", "dist")
  .action((entry, opts) => {
    console.log("build", entry, opts.out, opts.verbose);
  });

program
  .command("serve")
  .description("Start dev server")
  .option("-p, --port <n>", "port number", parseInt, 8080)
  .action((opts) => {
    console.log("serve", opts.port, opts.verbose);
  });

program.parse();
`;

const COMMANDER_UNSUPPORTED = `import { program } from "commander";

function parseTag(v: string): string {
  return v.trim();
}

program
  .name("deploy")
  .description("Deploy a release")
  .version("2.1.0")
  .option("-t, --tag <name>", "release tag", parseTag, "latest")
  .hook("preAction", () => {
    console.log("before");
  })
  .addHelpText("after", "Example: deploy -t v1")
  .action((opts) => {
    console.log("deploying", opts.tag);
  });

program.parse();
`;

const COMMANDER_OPTS_STYLE = `import { Command } from "commander";

const program = new Command();
program
  .description("Greet a user")
  .option("-n, --name <name>", "who to greet", "world")
  .option("-u, --upper", "uppercase output")
  .parse();

const opts = program.opts();
console.log(opts.name, opts.upper);
`;

const YARGS_BASIC = `import yargs from "yargs";
import { hideBin } from "yargs/helpers";

const argv = yargs(hideBin(process.argv))
  .usage("Greet someone")
  .option("name", {
    alias: "n",
    type: "string",
    describe: "Who to greet",
    default: "world",
  })
  .option("times", {
    alias: "t",
    type: "number",
    describe: "How many times",
    default: 1,
  })
  .option("loud", {
    alias: "l",
    type: "boolean",
    describe: "Shout the greeting",
  })
  .help()
  .parse();

console.log(argv.name, argv.times, argv.loud);
`;

const YARGS_SUBCOMMANDS = `import yargs from "yargs";
import { hideBin } from "yargs/helpers";

yargs(hideBin(process.argv))
  .usage("Workspace CLI")
  .middleware(() => {})
  .command(
    "serve [port]",
    "Start the server",
    (y) =>
      y
        .positional("port", {
          type: "number",
          describe: "port to bind on",
          default: 5000,
        })
        .option("verbose", {
          alias: "v",
          type: "boolean",
          describe: "Run with verbose logging",
        }),
    (argv) => {
      console.log(argv.port, argv.verbose);
    },
  )
  .command(
    "clean",
    "Remove build artifacts",
    (y) =>
      y.option("force", {
        alias: "f",
        type: "boolean",
        describe: "Force removal",
      }),
    (argv) => {
      console.log("clean", argv.force);
    },
  )
  .demandCommand(1)
  .strict()
  .parse();
`;

test("commander options, short flags, defaults, arguments, and action port to parseArgs<Args>()", () => {
  const dir = scratch("port-cmd-basic-");
  try {
    writeFileSync(join(dir, "cli.ts"), COMMANDER_BASIC);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "cli.fsh"), "utf8");
    assert(!out.includes(`from "commander"`), out);
    assert(out.includes(`import { parseArgs } from "std:util";`), out);
    assert(out.includes(`/** Start the HTTP server */`), out);
    assert(out.includes(`/** port to listen on (-p) */`), out);
    assert(out.includes(`port?: i64;`), out);
    assert(out.includes(`/** host to bind (-h) */`), out);
    assert(out.includes(`host?: string;`), out);
    assert(out.includes(`/** enable verbose logging (-v) */`), out);
    assert(out.includes(`verbose: boolean;`), out);
    assert(out.includes(`noColor: boolean;`), out);
    assert(out.includes(`/** config file path (-c) */`), out);
    assert(out.includes(`config: string;`), out);
    assert(out.includes(`positionals: string[];`), out);
    assert(out.includes(`const args = parseArgs<Args>();`), out);
    assert(out.includes(`args.port ?? 3000`), out);
    assert(out.includes(`args.host ?? "localhost"`), out);
    assert(out.includes(`!args.noColor`), out);
    assert(
      out.includes(
        `console.log(dir, opts.host, opts.port, opts.verbose, opts.color, opts.config);`,
      ),
      out,
    );
    const checked = fishc(root(), ["check", join(dir, "cli.fsh")]);
    assert(checked.code === 0, checked.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("commander subcommands port to a discriminated Command union read by parseArgs<Command>()", () => {
  const dir = scratch("port-cmd-sub-");
  try {
    writeFileSync(join(dir, "tool.ts"), COMMANDER_SUBCOMMANDS);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "tool.fsh"), "utf8");
    assert(!out.includes(`from "commander"`), out);
    assert(out.includes(`type BuildArgs = {`), out);
    assert(out.includes(`command: "build";`), out);
    assert(out.includes(`type ServeArgs = {`), out);
    assert(out.includes(`command: "serve";`), out);
    assert(out.includes(`type Command = BuildArgs | ServeArgs;`), out);
    assert(out.includes(`const args = parseArgs<Command>();`), out);
    assert(out.includes(`if (args.command === "build")`), out);
    assert(out.includes(`else if (args.command === "serve")`), out);
    assert(out.includes(`args.out ?? "dist"`), out);
    assert(out.includes(`args.port ?? 8080`), out);
    const checked = fishc(root(), ["check", join(dir, "tool.fsh")]);
    assert(checked.code === 0, checked.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("commander unsupported methods become explicit TODO(port) comments without commenting out the program", () => {
  const dir = scratch("port-cmd-todo-");
  try {
    writeFileSync(join(dir, "deploy.ts"), COMMANDER_UNSUPPORTED);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "deploy.fsh"), "utf8");
    assert(out.includes(`// TODO(port): commander .version("2.1.0")`), out);
    assert(
      out.includes(`// TODO(port): commander custom option parser for --tag`),
      out,
    );
    assert(out.includes(`// TODO(port): commander .hook()`), out);
    assert(out.includes(`// TODO(port): commander .addHelpText()`), out);
    assert(out.includes(`const args = parseArgs<Args>();`), out);
    assert(out.includes(`console.log("deploying", opts.tag);`), out);
    const checked = fishc(root(), ["check", join(dir, "deploy.fsh")]);
    assert(checked.code === 0, checked.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("commander program.opts() style ports top-level statements into main()", () => {
  const dir = scratch("port-cmd-opts-");
  try {
    writeFileSync(join(dir, "greet.ts"), COMMANDER_OPTS_STYLE);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "greet.fsh"), "utf8");
    assert(out.includes(`const args = parseArgs<Args>();`), out);
    assert(out.includes(`args.name ?? "world"`), out);
    assert(out.includes(`console.log(opts.name, opts.upper);`), out);
    const checked = fishc(root(), ["check", join(dir, "greet.fsh")]);
    assert(checked.code === 0, checked.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("yargs options and subcommands port to parseArgs<T>() with TODO comments for unsupported features", () => {
  const dir = scratch("port-yargs-");
  try {
    writeFileSync(join(dir, "basic.ts"), YARGS_BASIC);
    writeFileSync(join(dir, "sub.ts"), YARGS_SUBCOMMANDS);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    for (const s of p.skeletons)
      assert(
        s.unchecked === undefined && s.stubbed.length === 0,
        `${s.file}: ${report}`,
      );

    const basic = readFileSync(join(dir, "basic.fsh"), "utf8");
    assert(!basic.includes(`from "yargs"`), basic);
    assert(!basic.includes(`from "yargs/helpers"`), basic);
    assert(basic.includes(`import { parseArgs } from "std:util";`), basic);
    assert(basic.includes(`/** Who to greet (-n) */`), basic);
    assert(basic.includes(`name?: string;`), basic);
    assert(basic.includes(`/** How many times (-t) */`), basic);
    assert(basic.includes(`times?: i64;`), basic);
    assert(basic.includes(`/** Shout the greeting (-l) */`), basic);
    assert(basic.includes(`loud: boolean;`), basic);
    assert(basic.includes(`const args = parseArgs<Args>();`), basic);
    assert(
      basic.includes(`console.log(argv.name, argv.times, argv.loud);`),
      basic,
    );
    const checkBasic = fishc(root(), ["check", join(dir, "basic.fsh")]);
    assert(checkBasic.code === 0, checkBasic.err);

    const sub = readFileSync(join(dir, "sub.fsh"), "utf8");
    assert(!sub.includes(`from "yargs"`), sub);
    assert(sub.includes(`// TODO(port): yargs .middleware()`), sub);
    assert(sub.includes(`type ServeArgs = {`), sub);
    assert(sub.includes(`command: "serve";`), sub);
    assert(sub.includes(`type CleanArgs = {`), sub);
    assert(sub.includes(`command: "clean";`), sub);
    assert(sub.includes(`type Command = ServeArgs | CleanArgs;`), sub);
    assert(sub.includes(`const args = parseArgs<Command>();`), sub);
    assert(sub.includes(`if (args.command === "serve")`), sub);
    assert(sub.includes(`else if (args.command === "clean")`), sub);
    const checkSub = fishc(root(), ["check", join(dir, "sub.fsh")]);
    assert(checkSub.code === 0, checkSub.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

const COMMANDER_ARGS_COLLISION = `import { Command } from "commander";

const program = new Command();
program
  .description("List files")
  .option("-v, --verbose", "verbose output")
  .parse();

const args = program.args;
console.log(args.length);
`;

const YARGS_ARGS_COLLISION = `import yargs from "yargs";
import { hideBin } from "yargs/helpers";

const args = yargs(hideBin(process.argv))
  .option("rate", {
    type: "number",
    describe: "Sample rate",
    default: 0.5,
  })
  .parse();

console.log(args.rate);
`;

test("const args binding collision and program.args without .argument() emit parsedArgs and positionals", () => {
  const dir = scratch("port-cli-collision-");
  try {
    writeFileSync(join(dir, "cmd_args.ts"), COMMANDER_ARGS_COLLISION);
    writeFileSync(join(dir, "yargs_args.ts"), YARGS_ARGS_COLLISION);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    for (const s of p.skeletons)
      assert(
        s.unchecked === undefined && s.stubbed.length === 0,
        `${s.file}: ${report}`,
      );

    const cmdOut = readFileSync(join(dir, "cmd_args.fsh"), "utf8");
    assert(cmdOut.includes("positionals: string[];"), cmdOut);
    assert(cmdOut.includes("const parsedArgs = parseArgs<Args>();"), cmdOut);
    assert(cmdOut.includes("const args = parsedArgs.positionals;"), cmdOut);
    const checkCmd = fishc(root(), ["check", join(dir, "cmd_args.fsh")]);
    assert(checkCmd.code === 0, checkCmd.err);

    const yargsOut = readFileSync(join(dir, "yargs_args.fsh"), "utf8");
    assert(
      yargsOut.includes("const parsedArgs = parseArgs<Args>();"),
      yargsOut,
    );
    assert(yargsOut.includes("const args = {"), yargsOut);
    assert(yargsOut.includes("parsedArgs.rate ?? 0.5"), yargsOut);
    const checkYargs = fishc(root(), ["check", join(dir, "yargs_args.fsh")]);
    assert(checkYargs.code === 0, checkYargs.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});
