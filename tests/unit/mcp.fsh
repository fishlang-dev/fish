// `fishc mcp` run as the native fishc: messages written to its stdin one per line, and its answers
// read back one per line, in the order asked.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { fishc, removed, scratch } from "./support.fsh";

const SRC = `export function total(xs: i64[]): i64 {
  let sum = 0;
  for (const x of xs) sum += x;
  return sum;
}

function main() {
  const nums = [10, 20, 30];
  const s = total(nums);
  console.log(s, nums.length);
}
`;

const CLEAN = `function main() {
  const nums = [10, 20, 30];
  console.log(nums.length);
}
`;

// Fails the test when the answer at `at` doesn't hold `want`.
function has(lines: Ref<string[]>, at: usize, want: string): void {
  assert(
    lines[at]!.includes(want),
    `answer ${at + 1} lacks ${want}:\n${lines[at]!}`,
  );
}

function call(id: i64, name: string, args: string): string {
  return `{"jsonrpc":"2.0","id":${id},"method":"tools/call","params":{"name":"${name}","arguments":${args}}}`;
}

test(
  "the server negotiates a version, lists its tools and answers each, refusing what it doesn't know",
  () => {
    const dir = scratch("fishc-mcp-");
    try {
      writeFileSync(join(dir, "app.fsh"), SRC);
      writeFileSync(join(dir, "clean.fsh"), CLEAN);
      const input = [
        `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}`,
        `{"jsonrpc":"2.0","method":"notifications/initialized"}`,
        `{"jsonrpc":"2.0","id":2,"method":"tools/list"}`,
        call(3, "check", `{"file":"app.fsh"}`),
        call(4, "type", `{"file":"clean.fsh","line":3,"column":15}`),
        call(5, "explain_borrows", `{"file":"app.fsh","function":"main"}`),
        call(6, "fix", `{"file":"app.fsh"}`),
        call(7, "check", `{"file":"missing.fsh"}`),
        call(8, "nothing", `{}`),
        `{"jsonrpc":"2.0","id":9,"method":"resources/list"}`,
        `{not json`,
        `{"jsonrpc":"2.0","id":"last","method":"ping"}`,
      ].join("\n");
      const r = fishc(dir, ["mcp"], input + "\n");
      assert(r.code === 0, `fishc mcp exited ${r.code}: ${r.err}`);
      const lines = r.out.trimEnd().split("\n");
      assert(lines.length === 11, `expected 11 answers, got:\n${r.out}`);
      has(
        lines,
        0,
        `"id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"fishc"`,
      );
      for (const name of ["check", "type", "explain_borrows", "survey", "fix"])
        has(lines, 1, `"name":"${name}"`);
      has(lines, 2, `"isError":false`);
      has(lines, 2, `\\"code\\":\\"E0201\\"`);
      has(lines, 3, "nums");
      has(lines, 3, `"isError":false`);
      has(lines, 4, `"isError":false`);
      has(lines, 4, "nums");
      has(lines, 5, "would fix [borrow]");
      has(lines, 6, `"isError":true`);
      has(lines, 6, "'missing.fsh' isn't a file");
      has(lines, 7, `"id":8,"error":{"code":-32602`);
      has(lines, 8, `"id":9,"error":{"code":-32601`);
      has(lines, 9, `"id":null,"error":{"code":-32700`);
      has(lines, 10, `"id":"last","result":{}`);
      assert(
        readFileSync(join(dir, "app.fsh"), "utf8") === SRC,
        "fix without write changed the file",
      );

      const written = fishc(
        dir,
        ["mcp"],
        call(1, "fix", `{"file":"app.fsh","write":true}`) +
          "\n" +
          call(2, "check", `{"file":"app.fsh"}`) +
          "\n",
      );
      const after = written.out.trimEnd().split("\n");
      assert(
        after.length === 2 && after[0]!.includes("fixed [borrow]"),
        `fix with write:\n${written.out}`,
      );
      assert(
        after[1]!.includes(`\\"diagnostics\\":[]`),
        `the fixed file still has diagnostics:\n${after[1]!}`,
      );
      assert(
        readFileSync(join(dir, "app.fsh"), "utf8").includes("xs: Ref<i64[]>"),
        "fix with write left the file as it was",
      );
    } catch (e) {
      assert(false, e.message);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);
