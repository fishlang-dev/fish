// What /usr/bin/time reports about one command, as the self-build budget reads it: macOS's `-l`
// gives the peak resident set and the peak footprint in bytes, GNU's `-v` on Linux the peak
// resident set in kilobytes and no footprint, and its wall time as h:mm:ss or m:ss.
export type Measured = { wall: f64; cpu: f64; peak: i64; footprint: i64 };

// The flag that makes this OS's /usr/bin/time report its peak.
export const timeFlag = (platform: string): string =>
  platform === "linux" ? "-v" : "-l";

// The first number in what `pattern` matches, or -1.
function number(text: string, pattern: RegExp): f64 {
  const m = pattern.exec(text);
  if (m === null) return -1;
  const n = /[\d.]+/.exec(m![0]!);
  return n === null ? -1 : (parseFloat(n![0]!) ?? -1);
}

// macOS's `/usr/bin/time -l`.
export function bsdTime(err: string): Measured {
  const cpu = number(err, /([\d.]+) user/) + number(err, /([\d.]+) sys/);
  return {
    wall: number(err, /([\d.]+) real/),
    cpu,
    peak: number(err, /(\d+) +maximum resident set size/) as i64,
    footprint: number(err, /(\d+) +peak memory footprint/) as i64,
  };
}

// GNU `/usr/bin/time -v`. Its wall time is `m:ss.cc`, or `h:mm:ss` from an hour on.
export function gnuTime(err: string): Measured {
  const m = /Elapsed \(wall clock\) time(?: \([^)]*\))?: ([\d:.]+)/.exec(err);
  let wall: f64 = -1;
  if (m !== null) {
    wall = 0;
    for (const part of m![1]!.split(":"))
      wall = wall * 60 + (parseFloat(part) ?? 0);
  }
  const cpu =
    number(err, /User time \(seconds\): ([\d.]+)/) +
    number(err, /System time \(seconds\): ([\d.]+)/);
  const kb = number(err, /Maximum resident set size \(kbytes\): (\d+)/);
  return { wall, cpu, peak: kb < 0 ? -1 : ((kb * 1024) as i64), footprint: -1 };
}

export const measuredBy = (platform: string, err: string): Measured =>
  platform === "linux" ? gnuTime(err) : bsdTime(err);
