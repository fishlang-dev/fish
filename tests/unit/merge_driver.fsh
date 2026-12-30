// Tests for `fishc merge-driver`: semantic 3-way merging of `.fsh` files.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { helpOf } from "../../src/commands.fsh";
import {
  installMergeDriver,
  mergeDriverConfigSnippet,
  mergeFsh,
  mergeLines3Way,
  runMergeDriver,
} from "../../src/merge_driver.fsh";
import { read, removed, scratch, write } from "./support.fsh";

test("merges different imports added to the same module cleanly", () => {
  const base = `import { a } from "./m";

export function useA(): i64 {
  return a();
}
`;
  const ours = `import { a, b } from "./m";

export function useA(): i64 {
  return a() + b();
}
`;
  const theirs = `import { a, c } from "./m";

export function useA(): i64 {
  return a();
}

export function useC(): i64 {
  return c();
}
`;
  const res = mergeFsh(base, ours, theirs);
  assert(res.conflicts === 0, `expected 0 conflicts, got ${res.conflicts}`);
  assert(res.formatted, "expected clean merge to be formatted");
  assert(
    res.output.includes(`import { a, b, c } from "./m";`),
    `expected merged sorted imports, got:\n${res.output}`,
  );
  assert(
    res.output.includes("return a() + b();"),
    `expected ours edit to useA, got:\n${res.output}`,
  );
  assert(
    res.output.includes("export function useC(): i64"),
    `expected theirs addition useC, got:\n${res.output}`,
  );
});

test("merges distinct top-level functions added at EOF, formatted and typechecked", () => {
  const root = scratch("fish-merge-");
  const checkPath = join(root, "merged.fsh");
  const base = `export function baseFn(x: i64): i64 {
  return x + 1;
}
`;
  const ours = `export function baseFn(x: i64): i64 {
  return x + 1;
}

export function oursFn(x: i64): i64 {
  return x * 2;
}
`;
  const theirs = `export function baseFn(x: i64): i64 {
  return x + 1;
}

export function theirsFn(x: i64): i64 {
  return x - 3;
}
`;
  const res = mergeFsh(base, ours, theirs, { checkFile: checkPath });
  removed(root);
  assert(res.conflicts === 0, `expected 0 conflicts, got ${res.conflicts}`);
  assert(res.formatted, "expected formatted output");
  assert(
    res.checked && res.checkError === undefined,
    `expected merged output to typecheck, got error: ${res.checkError ?? "none"}\n${res.output}`,
  );
  assert(
    res.output.includes("export function baseFn(x: i64): i64"),
    "missing baseFn",
  );
  assert(
    res.output.includes("export function oursFn(x: i64): i64"),
    "missing oursFn",
  );
  assert(
    res.output.includes("export function theirsFn(x: i64): i64"),
    "missing theirsFn",
  );
});

test("merges non-conflicting edits and additions in the same top-level object literal", () => {
  const base = `export const CONFIG = {
  host: "localhost",
  port: 8080,
};
`;
  const ours = `export const CONFIG = {
  host: "0.0.0.0",
  port: 8080,
  retries: 3,
};
`;
  const theirs = `export const CONFIG = {
  host: "localhost",
  port: 9090,
  timeout: 5000,
};
`;
  const res = mergeFsh(base, ours, theirs);
  assert(res.conflicts === 0, `expected 0 conflicts, got ${res.conflicts}`);
  assert(res.formatted, "expected formatted output");
  assert(
    res.output.includes(`host: "0.0.0.0"`),
    `missing ours host edit:\n${res.output}`,
  );
  assert(
    res.output.includes("port: 9090"),
    `missing theirs port edit:\n${res.output}`,
  );
  assert(
    res.output.includes("retries: 3"),
    `missing ours retries addition:\n${res.output}`,
  );
  assert(
    res.output.includes("timeout: 5000"),
    `missing theirs timeout addition:\n${res.output}`,
  );
});

test("emits conflict markers only inside one conflicting function body while merging other declarations", () => {
  const base = `export function shared(x: i64): i64 {
  return x + 1;
}

export function clean(): i64 {
  return 10;
}
`;
  const ours = `export function shared(x: i64): i64 {
  return x + 2;
}

export function clean(): i64 {
  return 10;
}

export function addedOurs(): i64 {
  return 1;
}
`;
  const theirs = `export function shared(x: i64): i64 {
  return x * 3;
}

export function clean(): i64 {
  return 20;
}

export function addedTheirs(): i64 {
  return 2;
}
`;
  const res = mergeFsh(base, ours, theirs);
  assert(
    res.conflicts > 0,
    "expected conflict when both edit same function body",
  );
  assert(
    res.output.includes("<<<<<<< ours"),
    `missing <<<<<<< ours:\n${res.output}`,
  );
  assert(res.output.includes("======="), `missing =======:\n${res.output}`);
  assert(
    res.output.includes(">>>>>>> theirs"),
    `missing >>>>>>> theirs:\n${res.output}`,
  );
  // Signature of shared stays outside the conflict markers.
  assert(
    res.output.includes("export function shared(x: i64): i64 {\n<<<<<<< ours"),
    `expected conflict markers inside shared's body:\n${res.output}`,
  );
  // All other declarations merged cleanly.
  assert(
    res.output.includes("return 20;"),
    `expected clean() updated from theirs:\n${res.output}`,
  );
  assert(
    res.output.includes("export function addedOurs(): i64"),
    "missing addedOurs",
  );
  assert(
    res.output.includes("export function addedTheirs(): i64"),
    "missing addedTheirs",
  );
});

test("emits conflict markers when both branches edit the same object-literal key differently", () => {
  const base = `export const CONFIG = {
  host: "localhost",
  port: 8080,
};
`;
  const ours = `export const CONFIG = {
  host: "localhost",
  port: 3000,
};
`;
  const theirs = `export const CONFIG = {
  host: "localhost",
  port: 4000,
};
`;
  const res = mergeFsh(base, ours, theirs);
  assert(res.conflicts === 1, `expected 1 conflict, got ${res.conflicts}`);
  assert(
    res.output.includes(`host: "localhost"`),
    `missing unchanged key:\n${res.output}`,
  );
  assert(
    res.output.includes("<<<<<<< ours"),
    `missing conflict open:\n${res.output}`,
  );
  assert(
    res.output.includes("port: 3000,"),
    `missing ours value:\n${res.output}`,
  );
  assert(
    res.output.includes("port: 4000,"),
    `missing theirs value:\n${res.output}`,
  );
  assert(
    res.output.includes(">>>>>>> theirs"),
    `missing conflict close:\n${res.output}`,
  );
});

test("runMergeDriver writes merged output into oursFile in place and returns 0 or 1", () => {
  const root = scratch("fish-merge-cli-");
  const baseFile = join(root, "base.fsh");
  const oursFile = join(root, "ours.fsh");
  const theirsFile = join(root, "theirs.fsh");

  // Clean merge case -> exit 0
  write(baseFile, `export function a(): i64 { return 1; }\n`);
  write(
    oursFile,
    `export function a(): i64 { return 1; }\nexport function b(): i64 { return 2; }\n`,
  );
  write(
    theirsFile,
    `export function a(): i64 { return 1; }\nexport function c(): i64 { return 3; }\n`,
  );
  const cleanCode = runMergeDriver(baseFile, oursFile, theirsFile, {
    checkFile: oursFile,
  });
  assert(cleanCode === 0, `expected exit 0 for clean merge, got ${cleanCode}`);
  const mergedText = read(oursFile);
  assert(
    mergedText.includes("export function b(): i64"),
    "missing b in oursFile",
  );
  assert(
    mergedText.includes("export function c(): i64"),
    "missing c in oursFile",
  );

  // Conflict case -> exit 1
  write(baseFile, `export function a(): i64 {\n  return 1;\n}\n`);
  write(oursFile, `export function a(): i64 {\n  return 2;\n}\n`);
  write(theirsFile, `export function a(): i64 {\n  return 3;\n}\n`);
  const conflictCode = runMergeDriver(baseFile, oursFile, theirsFile, {
    labelOurs: "HEAD",
    labelTheirs: "branch",
  });
  assert(
    conflictCode === 1,
    `expected exit 1 for conflict, got ${conflictCode}`,
  );
  const conflictText = read(oursFile);
  assert(
    conflictText.includes("<<<<<<< HEAD"),
    `missing custom label HEAD:\n${conflictText}`,
  );
  assert(
    conflictText.includes(">>>>>>> branch"),
    `missing custom label branch:\n${conflictText}`,
  );
  removed(root);
});

test("helpOf('merge-driver') and config snippet document fishc merge-driver", () => {
  const help = helpOf("merge-driver");
  assert(help !== undefined, "expected helpOf('merge-driver') to be defined");
  assert(
    help!.includes("fishc merge-driver"),
    `expected usage in help:\n${help!}`,
  );
  const snippet = mergeDriverConfigSnippet();
  assert(snippet.includes("*.fsh merge=fish"), "missing .gitattributes rule");
  assert(
    snippet.includes("fishc merge-driver %O %A %B"),
    "missing git config driver command",
  );
});

test("mergeLines3Way preserves inserted lines adjacent to an edit", () => {
  const base = "line1\nline2\n";
  const ours = "line1_edited\nline2\n";
  const theirs = "line1\ninserted_line\nline2\n";
  const res = mergeLines3Way(base, ours, theirs);
  assert(res.conflicts === 0, `expected 0 conflicts, got ${res.conflicts}`);
  assert(
    res.output === "line1_edited\ninserted_line\nline2\n",
    `expected both edit and adjacent insert preserved, got:\n${res.output}`,
  );
});

test("conflicting additions at different anchor slots produce a conflict instead of dropping ours", () => {
  // Top-level declarations anchored at different slots: theirs adds `dup` after `a`, ours adds `dup` after `b`.
  const baseDecl = `export function a(): i64 {
  return 1;
}

export function b(): i64 {
  return 2;
}
`;
  const oursDecl = `export function a(): i64 {
  return 1;
}

export function b(): i64 {
  return 2;
}

export function dup(): i64 {
  return 100;
}
`;
  const theirsDecl = `export function a(): i64 {
  return 1;
}

export function dup(): i64 {
  return 200;
}

export function b(): i64 {
  return 2;
}
`;
  const declRes = mergeFsh(baseDecl, oursDecl, theirsDecl);
  assert(
    declRes.conflicts === 1,
    `expected 1 conflict for same-name decl added at different slots, got ${declRes.conflicts}\n${declRes.output}`,
  );
  assert(
    declRes.output.includes("return 100;"),
    `expected ours version preserved in conflict:\n${declRes.output}`,
  );
  assert(
    declRes.output.includes("return 200;"),
    `expected theirs version preserved in conflict:\n${declRes.output}`,
  );

  // Object literal keys anchored at different slots: theirs adds `k` after `a`, ours adds `k` after `b`.
  const baseObj = `export const MAP = {
  a: 1,
  b: 2,
};
`;
  const oursObj = `export const MAP = {
  a: 1,
  b: 2,
  k: 10,
};
`;
  const theirsObj = `export const MAP = {
  a: 1,
  k: 20,
  b: 2,
};
`;
  const objRes = mergeFsh(baseObj, oursObj, theirsObj);
  assert(
    objRes.conflicts === 1,
    `expected 1 conflict for same object key added at different slots, got ${objRes.conflicts}\n${objRes.output}`,
  );
  assert(
    objRes.output.includes("k: 10,"),
    `expected ours key preserved in conflict:\n${objRes.output}`,
  );
  assert(
    objRes.output.includes("k: 20,"),
    `expected theirs key preserved in conflict:\n${objRes.output}`,
  );
});

test("merges namespace + named imports and type default + named imports into valid Fish", () => {
  // Namespace + named import from same module must emit two separate valid statements.
  const baseNs = `import { a } from "./m";

export function f(): i64 {
  return a();
}
`;
  const oursNs = `import * as ns from "./m";
import { a } from "./m";

export function f(): i64 {
  return a() + ns.x();
}
`;
  const theirsNs = `import { a, b } from "./m";

export function f(): i64 {
  return a();
}

export function g(): i64 {
  return b();
}
`;
  const nsRes = mergeFsh(baseNs, oursNs, theirsNs);
  assert(nsRes.conflicts === 0, `expected 0 conflicts, got ${nsRes.conflicts}`);
  assert(nsRes.formatted, `expected valid formatted output:\n${nsRes.output}`);
  assert(
    !nsRes.output.includes("* as ns, {"),
    `must not emit invalid '* as ns, {' syntax:\n${nsRes.output}`,
  );
  assert(
    nsRes.output.includes(`import * as ns from "./m";`),
    `missing namespace import:\n${nsRes.output}`,
  );
  assert(
    nsRes.output.includes(`import { a, b } from "./m";`),
    `missing merged named imports:\n${nsRes.output}`,
  );

  // `import type Foo` + value named import must preserve `type` on Foo.
  const baseType = `import type Foo from "./m";
import { a } from "./m";

export function f(x: Foo): i64 {
  return a();
}
`;
  const oursType = `import type Foo from "./m";
import { a, b } from "./m";

export function f(x: Foo): i64 {
  return a() + b();
}
`;
  const theirsType = `import type Foo from "./m";
import { a, c } from "./m";

export function f(x: Foo): i64 {
  return a();
}

export function g(): i64 {
  return c();
}
`;
  const typeRes = mergeFsh(baseType, oursType, theirsType);
  assert(
    typeRes.conflicts === 0,
    `expected 0 conflicts, got ${typeRes.conflicts}`,
  );
  assert(
    typeRes.formatted,
    `expected valid formatted output:\n${typeRes.output}`,
  );
  assert(
    typeRes.output.includes(`import type Foo from "./m";`),
    `expected type-only default import preserved:\n${typeRes.output}`,
  );
  assert(
    typeRes.output.includes(`import { a, b, c } from "./m";`),
    `expected named value imports merged:\n${typeRes.output}`,
  );
});

test("preserves comments on imports and inside merged object literals", () => {
  const base = `// Keep this import comment
import { a } from "./m";

export const CONFIG = {
  // Host address
  host: "localhost", // default host
  port: 8080,
};
`;
  const ours = `// Keep this import comment
import { a, b } from "./m";

export const CONFIG = {
  // Host address
  host: "localhost", // default host
  port: 8080,
  // Retry count
  retries: 3,
};
`;
  const theirs = `// Keep this import comment
import { a, c } from "./m";

export const CONFIG = {
  // Host address
  host: "localhost", // default host
  port: 9090,
  timeout: 5000, // ms
};
`;
  const res = mergeFsh(base, ours, theirs);
  assert(res.conflicts === 0, `expected 0 conflicts, got ${res.conflicts}`);
  assert(res.formatted, `expected formatted output:\n${res.output}`);
  assert(
    res.output.includes("// Keep this import comment"),
    `missing import comment:\n${res.output}`,
  );
  assert(
    res.output.includes("// Host address"),
    `missing leading object property comment:\n${res.output}`,
  );
  assert(
    res.output.includes("// default host"),
    `missing inline object property comment:\n${res.output}`,
  );
  assert(
    res.output.includes("// Retry count"),
    `missing added property comment:\n${res.output}`,
  );
  assert(
    res.output.includes("// ms"),
    `missing theirs inline property comment:\n${res.output}`,
  );
});

test("conflicting edits to unnamed top-level statements produce conflicts instead of duplicating", () => {
  // Conflicting edits to the same `test(...)` call.
  const baseTest = `test("math", () => {
  assert(1 + 1 === 2, "ok");
});
`;
  const oursTest = `test("math", () => {
  assert(1 + 1 === 2, "ours");
});
`;
  const theirsTest = `test("math", () => {
  assert(1 + 1 === 2, "theirs");
});
`;
  const testRes = mergeFsh(baseTest, oursTest, theirsTest);
  assert(
    testRes.conflicts > 0,
    `expected conflict on same test(...) call, got 0:\n${testRes.output}`,
  );
  assert(
    testRes.output.includes("<<<<<<< ours"),
    `expected conflict markers:\n${testRes.output}`,
  );

  // Conflicting edits to the same destructuring const.
  const baseDestr = `const { a } = getOne();
`;
  const oursDestr = `const { a } = getTwo();
`;
  const theirsDestr = `const { a } = getThree();
`;
  const destrRes = mergeFsh(baseDestr, oursDestr, theirsDestr);
  assert(
    destrRes.conflicts > 0,
    `expected conflict on destructuring const, got 0:\n${destrRes.output}`,
  );
  assert(
    destrRes.output.includes("<<<<<<< ours"),
    `expected conflict markers:\n${destrRes.output}`,
  );
});

test("installMergeDriver updates .gitattributes and local git config without clobbering existing entries", () => {
  const root = scratch("fish-merge-install-");
  const init = spawnSync("git", ["init"], { cwd: root });
  assert(init.status === 0, "git init failed");
  const attrsPath = join(root, ".gitattributes");
  write(attrsPath, "*.txt text\n");

  const res = installMergeDriver(root);
  assert(res.ok, `expected installMergeDriver to succeed: ${res.message}`);

  const attrs = read(attrsPath);
  assert(
    attrs.includes("*.txt text"),
    `existing .gitattributes entry was clobbered:\n${attrs}`,
  );
  assert(
    attrs.includes("*.fsh merge=fish"),
    `missing *.fsh merge=fish in .gitattributes:\n${attrs}`,
  );

  const driverCfg = spawnSync("git", ["config", "--get", "merge.fish.driver"], {
    cwd: root,
  });
  assert(
    driverCfg.status === 0,
    "merge.fish.driver not set in local git config",
  );
  const driverVal = new TextDecoder().decode(driverCfg.stdout).trim();
  assert(
    driverVal.includes("fishc merge-driver %O %A %B"),
    `unexpected merge.fish.driver value: ${driverVal}`,
  );

  // Running installMergeDriver a second time must not duplicate the .gitattributes rule.
  const res2 = installMergeDriver(root);
  assert(res2.ok, `second installMergeDriver failed: ${res2.message}`);
  const attrs2 = read(attrsPath);
  const count = attrs2
    .split("\n")
    .filter((l) => l.trim() === "*.fsh merge=fish").length;
  assert(count === 1, `expected exactly 1 merge=fish rule, got ${count}`);
  removed(root);
});
