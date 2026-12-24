// When a cron expression next runs, asked of the parser `schedule` uses, which is std's own: only a
// session that allows it compiles a program calling it, so this one is built in process.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

const PROGRAM = `function show(expression: string): void throws TypeError {
  // 2024-01-01T00:00:30Z, a Monday.
  let t: i64 = 1704067230000;
  let out = expression.replaceAll("\\t", " ") + ":";
  const cron = __cronParse(expression);
  for (let i = 0; i < 3; i++) {
    t = __cronNext(cron, t, false);
    out = out + " " + new Date(t).toISOString();
  }
  console.log(out);
}
function main(): void throws TypeError {
  for (const e of ["*/5 * * * *", "0 9 * * MON-FRI", "30 2 29 2 *", "0 0 1,15 * 0", "0 12 * JAN,mar 7", "15 10-12/2 * * *", "5/20 * * * *", "0 0 31 * *", "* * * * *", "0\\t0 * * sun"]) show(e);
  const now = Date.now();
  const next = __cronNext(__cronParse("0 * * * *"), now, true);
  console.log("local time:", next > now && next - now <= 3600000 && next % 60000 === 0);
}
`;

test(
  "a cron expression's next runs",
  () => {
    const dir = scratch("fish-schedule-");
    const file = join(dir, "cron.fsh");
    const out = join(dir, "cron");
    let session = cachedSession();
    session.engineHook = true;
    try {
      writeFileSync(file, PROGRAM);
      const _warnings = build(session, file, out);
    } catch (e) {
      assert(
        false,
        e instanceof CompileError
          ? formatError(e, file, PROGRAM)
          : (e as { message: string }).message,
      );
    }
    const run = spawnSync(out, []);
    same(text(run.stderr), "", "stderr");
    same(
      text(run.stdout),
      `*/5 * * * *: 2024-01-01T00:05:00.000Z 2024-01-01T00:10:00.000Z 2024-01-01T00:15:00.000Z
0 9 * * MON-FRI: 2024-01-01T09:00:00.000Z 2024-01-02T09:00:00.000Z 2024-01-03T09:00:00.000Z
30 2 29 2 *: 2024-02-29T02:30:00.000Z 2028-02-29T02:30:00.000Z 2032-02-29T02:30:00.000Z
0 0 1,15 * 0: 2024-01-07T00:00:00.000Z 2024-01-14T00:00:00.000Z 2024-01-15T00:00:00.000Z
0 12 * JAN,mar 7: 2024-01-07T12:00:00.000Z 2024-01-14T12:00:00.000Z 2024-01-21T12:00:00.000Z
15 10-12/2 * * *: 2024-01-01T10:15:00.000Z 2024-01-01T12:15:00.000Z 2024-01-02T10:15:00.000Z
5/20 * * * *: 2024-01-01T00:05:00.000Z 2024-01-01T00:25:00.000Z 2024-01-01T00:45:00.000Z
0 0 31 * *: 2024-01-31T00:00:00.000Z 2024-03-31T00:00:00.000Z 2024-05-31T00:00:00.000Z
* * * * *: 2024-01-01T00:01:00.000Z 2024-01-01T00:02:00.000Z 2024-01-01T00:03:00.000Z
0 0 * * sun: 2024-01-07T00:00:00.000Z 2024-01-14T00:00:00.000Z 2024-01-21T00:00:00.000Z
local time: true
`,
      "the next runs",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);
