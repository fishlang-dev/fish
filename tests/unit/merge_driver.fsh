// Tests for `fishc merge-driver`: semantic 3-way merging of `.fsh` files.
import { join } from "std:path";
import { helpOf } from "../../src/commands.fsh";
import {
  mergeDriverConfigSnippet,
  mergeFsh,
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
