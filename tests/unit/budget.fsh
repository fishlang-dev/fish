// The self-build budget's reading of /usr/bin/time: macOS's -l report and GNU's -v report.
import {
  bsdTime,
  gnuTime,
  measuredBy,
  timeFlag,
} from "../../scripts/measure.fsh";

function same(got: string, want: string): void {
  assert(got === want, `got ${got}, want ${want}`);
}

const shown = (m: { wall: f64; cpu: f64; peak: i64; footprint: i64 }): string =>
  `${m.wall.toFixed(2)} ${m.cpu.toFixed(2)} ${m.peak} ${m.footprint}`;

test("macOS's report gives bytes and a footprint", () => {
  const err = [
    "      232.41 real       300.10 user        16.09 sys",
    "          3543711744  maximum resident set size",
    "          3719941960  peak memory footprint",
  ].join("\n");
  same(shown(bsdTime(err)), "232.41 316.19 3543711744 3719941960");
  same(timeFlag("darwin"), "-l");
});

test("GNU's report gives kilobytes, a clock time and no footprint", () => {
  const err = [
    '\tCommand being timed: "fishc build main.fsh"',
    "\tUser time (seconds): 300.10",
    "\tSystem time (seconds): 16.09",
    "\tElapsed (wall clock) time (h:mm:ss or m:ss): 3:52.41",
    "\tMaximum resident set size (kbytes): 3460656",
  ].join("\n");
  same(shown(gnuTime(err)), `232.41 316.19 ${3460656 * 1024} -1`);
  same(shown(measuredBy("linux", err)), shown(gnuTime(err)));
  same(timeFlag("linux"), "-v");
});

test("GNU's clock time past an hour has hours", () => {
  same(
    gnuTime(
      "\tElapsed (wall clock) time (h:mm:ss or m:ss): 1:02:03",
    ).wall.toFixed(0),
    "3723",
  );
});

test("a report missing a reading gives -1 for it", () => {
  same(shown(gnuTime("")), "-1.00 -2.00 -1 -1");
});
