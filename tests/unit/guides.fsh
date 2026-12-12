// The guides under docs/: each example marked `ts run` is built and run, and must print the
// `text` block after it; each marked `ts error` must fail to build with a message holding it.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  built,
  fishc,
  read,
  removed,
  root,
  same,
  scratch,
  text,
} from "./support.fsh";

type Example = { kind: string; line: i64; source: string; expected: string };

// The guide's checked examples, each with the text block that follows it.
function examplesOf(markdown: string): Example[] {
  let out: Example[] = [];
  const lines = markdown.split("\n");
  let i: usize = 0;
  let pending: Example | null = null;
  while (i < lines.length) {
    const fence = lines[i];
    if (!fence.startsWith("```")) {
      i++;
      continue;
    }
    const start = i;
    let body: string[] = [];
    i++;
    while (i < lines.length && lines[i] !== "```") {
      body.push(lines[i]);
      i++;
    }
    i++;
    const info = fence.slice(3).trim();
    if (info === "ts run" || info === "ts error") {
      if (pending !== null) out.push(pending);
      pending = {
        kind: info.slice(3),
        line: (start + 1) as i64,
        source: body.join("\n") + "\n",
        expected: "",
      };
    } else if (info === "text" && pending !== null) {
      let done = pending;
      done.expected = body.join("\n");
      out.push(done);
      pending = null;
    }
  }
  if (pending !== null) out.push(pending);
  return out;
}

test("examples are read with the text block after each", () => {
  const md =
    "# T\n\n```ts run\nfunction main() {}\n```\n\n```text\nhi\n```\n\n```ts\nnot checked\n```\n\n```ts error\nbad\n```\n\n```text\nmsg\n```\n";
  const got = examplesOf(md);
  same(
    got.map((e) => `${e.kind}@${e.line}:${e.source}=${e.expected}`).join("|"),
    "run@3:function main() {}\n=hi|error@15:bad\n=msg",
    "the examples",
  );
});

test(
  "docs/typescript.md's examples build and print what it says",
  () => {
    const examples = examplesOf(read(join(root(), "docs", "typescript.md")));
    assert(
      examples.length >= 6,
      `the guide has only ${examples.length} checked examples`,
    );
    const dir = scratch("fish-guide-");
    for (const e of examples) {
      const where = `the example at docs/typescript.md:${e.line}`;
      assert(e.expected !== "", `${where} has no text block after it`);
      const name = `example${e.line}`;
      if (e.kind === "run") {
        const run = spawnSync(built(dir, name, e.source), []);
        same(text(run.stdout), e.expected + "\n", where);
        same(text(run.stderr), "", `${where}'s stderr`);
      } else {
        const program = join(dir, `${name}.fsh`);
        try {
          writeFileSync(program, e.source);
        } catch (err) {
          assert(false, err.message);
        }
        const run = fishc(dir, ["build", program, "-o", join(dir, name)]);
        assert(
          run.code !== 0 && run.err.includes(e.expected),
          `${where} should fail to build with '${e.expected}', got exit ${run.code}:\n${run.err}`,
        );
      }
    }
    removed(dir);
  },
  { timeout: 600_000 },
);
