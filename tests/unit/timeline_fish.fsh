// Standalone unit tests for the Fish runtime timeline Trace Event writer and
// allocation profiler / leak report formatter (src/runtime/fish/timeline_core.fsh
// and src/runtime/fish/timeline.fsh).
import { mkdtempSync, readFileSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  fsh_rt_timeline_begin,
  fsh_rt_timeline_complete,
  fsh_rt_timeline_counter,
  fsh_rt_timeline_end,
  fsh_rt_timeline_event_count,
  fsh_rt_timeline_flush,
  fsh_rt_timeline_instant,
  fsh_rt_timeline_io,
  fsh_rt_timeline_poll,
  fsh_rt_timeline_reset,
  fsh_rt_timeline_set_thread_name,
  fsh_rt_timeline_spawn,
  fsh_rt_timeline_wake,
} from "../../src/runtime/fish/timeline.fsh";
import {
  aggregateByFunction,
  argBool,
  argFloat,
  argInt,
  argStr,
  formatBytes,
  formatCopyReport,
  formatLeakReport,
  formatSiteReport,
  jsonEscapeString,
  makeProfileSnapshot,
  topSites,
  TraceWriter,
  type AllocSite,
  type CopySite,
} from "../../src/runtime/fish/timeline_core.fsh";

type ParsedEvent = {
  ph: string;
  name: string;
  cat?: string;
  pid: i64;
  tid: i64;
  ts?: f64;
  dur?: f64;
  s?: string;
  id?: string;
};

type ParsedTrace = {
  traceEvents: ParsedEvent[];
  displayTimeUnit: string;
};

function toBytes(text: string): u8[] {
  return new TextEncoder().encode(text);
}

function parseJson<T>(text: string): T throws Error {
  try {
    return JSON.parse<T>(text);
  } catch (e) {
    throw new Error(`JSON.parse failed: ${e.message}`);
  }
}

test("jsonEscapeString escapes quotes, backslashes, and control bytes", () => {
  assert(jsonEscapeString("plain") === '"plain"', "plain string");
  assert(jsonEscapeString('a"b\\c') === '"a\\"b\\\\c"', "quotes and slash");
  assert(
    jsonEscapeString("line1\nline2\r\t") ===
      '"line1\\u000aline2\\u000d\\u0009"',
    "newline, cr, tab",
  );
  const ctrl = String.fromCharCode(0) + String.fromCharCode(31);
  assert(jsonEscapeString(ctrl) === '"\\u0000\\u001f"', "null and 0x1f");
  const parsed = parseJson<string>(jsonEscapeString('a"b\\c\n\t'));
  assert(parsed === 'a"b\\c\n\t', "round-trip via JSON.parse");
});

test("TraceWriter empty trace produces valid JSON in object and array framing", () => {
  const writer = new TraceWriter(42);
  assert(writer.count() === 0, "empty count");
  const objText = writer.toJson();
  const parsedObj = parseJson<ParsedTrace>(objText);
  assert(parsedObj.traceEvents.length === 0, "empty traceEvents");
  assert(parsedObj.displayTimeUnit === "ms", "displayTimeUnit ms");

  const arrText = writer.toArrayJson();
  assert(arrText === "[]\n", "empty array framing");
  const parsedArr = parseJson<ParsedEvent[]>(arrText);
  assert(parsedArr.length === 0, "parsed empty array");
});

test("TraceWriter emits B, E, X, i, C phases with escaped strings and multi-thread tids", () => {
  let w = new TraceWriter(100);
  w.registerThread(1, "main");
  w.registerThread(1, "duplicate-ignored");
  w.registerThread(2, 'worker "0"\\fast\n');

  assert(
    w.writeBegin('parse "file"', "compiler\\front", 1, 1000000, [
      argStr("path", 'src/a"b\nc.fsh'),
      argBool("cached", false),
    ]),
    "writeBegin",
  );
  assert(w.writeEnd('parse "file"', "compiler\\front", 1, 1002500), "writeEnd");
  assert(
    w.writeComplete("check", "compiler", 2, 1001000, 3500, [
      argInt("nodes", 128),
      argFloat("ratio", 1.5),
    ]),
    "writeComplete",
  );
  assert(w.writeInstant("gc-mark", "mem", 2, 1005000, "p"), "writeInstant");
  assert(
    w.writeCounter("heap", "mem", 1, 1006000, [argInt("live_bytes", 65536)]),
    "writeCounter",
  );

  assert(w.count() === 7, "7 events total");

  const parsed = parseJson<ParsedTrace>(w.toJson());
  assert(parsed.displayTimeUnit === "ms", "displayTimeUnit");
  assert(parsed.traceEvents.length === 7, "7 parsed events");

  const m0: Ref<ParsedEvent> = parsed.traceEvents[0]!;
  assert(m0.ph === "M", "m0 ph");
  assert(m0.name === "thread_name", "m0 name");
  assert(m0.tid === 1, "m0 tid");
  assert(m0.pid === 100, "m0 pid");

  const m1: Ref<ParsedEvent> = parsed.traceEvents[1]!;
  assert(m1.ph === "M", "m1 ph");
  assert(m1.tid === 2, "m1 tid");

  const evB: Ref<ParsedEvent> = parsed.traceEvents[2]!;
  assert(evB.ph === "B", "evB ph");
  assert(evB.name === 'parse "file"', "evB name unescaped");
  assert(evB.cat! === "compiler\\front", "evB cat unescaped");
  assert(evB.ts! === 0, "evB ts");
  assert(evB.tid === 1, "evB tid");

  const evE: Ref<ParsedEvent> = parsed.traceEvents[3]!;
  assert(evE.ph === "E", "evE ph");
  assert(evE.ts! === 2.5, "evE ts");

  const evX: Ref<ParsedEvent> = parsed.traceEvents[4]!;
  assert(evX.ph === "X", "evX ph");
  assert(evX.tid === 2, "evX tid");
  assert(evX.ts! === 1, "evX ts");
  assert(evX.dur! === 3.5, "evX dur");

  const evI: Ref<ParsedEvent> = parsed.traceEvents[5]!;
  assert(evI.ph === "i", "evI ph");
  assert(evI.s! === "p", "evI scope");
  assert(evI.ts! === 5, "evI ts");

  const evC: Ref<ParsedEvent> = parsed.traceEvents[6]!;
  assert(evC.ph === "C", "evC ph");
  assert(evC.name === "heap", "evC name");
  assert(evC.ts! === 6, "evC ts");

  const arr = parseJson<ParsedEvent[]>(w.toArrayJson());
  assert(arr.length === 7, "array framing parses 7 events");
});

test("TraceWriter scheduler spawn, poll, wake, and io events match timeline.c schema", () => {
  let w = new TraceWriter(77);
  w.writeSpawn(10, "http-handler", "server.fsh:42:5", false, 1, 5000000);
  w.writePoll(10, "http-handler", 1, 0, true, 2, 5001000, 5002000);
  w.writeWake(10, "http-handler", 1, 5003000);
  w.writeIo(10, 9, false, true, false, 2, 5003500);
  w.writeIo(10, 9, false, false, true, 2, 5004500);
  w.writePoll(10, "http-handler", 2, 1, false, 2, 5005000, 5007000);

  // spawn (2) + pending poll (1) + wake (1) + io start (1) + io end (1) + ready poll (2) = 8
  assert(w.count() === 8, "8 scheduler events");
  const parsed = parseJson<ParsedTrace>(w.toJson());
  assert(parsed.traceEvents.length === 8, "8 parsed scheduler events");
  assert(parsed.traceEvents[0]!.ph === "i", "spawn instant");
  assert(parsed.traceEvents[0]!.cat! === "spawn", "spawn cat");
  assert(parsed.traceEvents[1]!.ph === "b", "task begin");
  assert(parsed.traceEvents[1]!.cat! === "task", "task cat");
  assert(parsed.traceEvents[1]!.id! === "10", "task id");
  assert(parsed.traceEvents[2]!.ph === "X", "poll complete");
  assert(parsed.traceEvents[2]!.cat! === "poll", "poll cat");
  assert(parsed.traceEvents[3]!.ph === "i", "wake instant");
  assert(parsed.traceEvents[3]!.cat! === "wake", "wake cat");
  assert(parsed.traceEvents[4]!.ph === "b", "io begin");
  assert(parsed.traceEvents[4]!.name === "read fd 9", "io name");
  assert(parsed.traceEvents[4]!.id! === "io 10", "io id");
  assert(parsed.traceEvents[5]!.ph === "e", "io end");
  assert(parsed.traceEvents[6]!.ph === "X", "ready poll");
  assert(parsed.traceEvents[7]!.ph === "e", "task end");
  assert(parsed.traceEvents[7]!.cat! === "task", "task end cat");

  w.markWritten();
  assert(
    !w.writeInstant("after", "misc", 1, 5009000),
    "writes ignored after markWritten",
  );
  assert(w.count() === 8, "count unchanged after markWritten");
});

test("formatBytes formats B, KiB, MiB, GiB and negative counts", () => {
  assert(formatBytes(0) === "0 B", "0 B");
  assert(formatBytes(512) === "512 B", "512 B");
  assert(formatBytes(1023) === "1023 B", "1023 B");
  assert(formatBytes(1024) === "1.0 KiB", "1.0 KiB");
  assert(formatBytes(1536) === "1.5 KiB", "1.5 KiB");
  assert(formatBytes(1048576) === "1.0 MiB", "1.0 MiB");
  assert(formatBytes(1073741824) === "1.0 GiB", "1.0 GiB");
  assert(formatBytes(-2048) === "-2.0 KiB", "-2.0 KiB");
});

test("leak report and site aggregation handle zero leaks, coalescing, sorting, and top-N", () => {
  const empty = makeProfileSnapshot([]);
  assert(empty.totalCount === 0, "empty count");
  assert(empty.totalBytes === 0, "empty bytes");
  assert(
    formatLeakReport(empty) === "fish: leaked 0 allocations (0 bytes)\n",
    "zero leak report",
  );
  assert(
    formatSiteReport(empty) ===
      "live: 0 allocations, 0 bytes (0 B), at 0 sites\n",
    "zero site report",
  );

  const single = makeProfileSnapshot([
    {
      site: "app.fsh:10:3",
      name: "allocOne",
      liveCount: 1,
      liveBytes: 1,
      totalCount: 1,
      totalBytes: 1,
    },
  ]);
  assert(
    formatLeakReport(single) ===
      "fish: leaked 1 allocation (1 byte)\n  1 allocation, 1 byte, at app.fsh:10:3 in allocOne\n",
    "singular leak grammar",
  );

  const raw: AllocSite[] = [
    {
      site: "a.fsh:10:1",
      name: "parse",
      liveCount: 2,
      liveBytes: 400,
      totalCount: 5,
      totalBytes: 1000,
    },
    {
      site: "a.fsh:10:1",
      name: "parse",
      liveCount: 3,
      liveBytes: 600,
      totalCount: 3,
      totalBytes: 600,
    },
    {
      site: "b.fsh:20:4",
      name: "parse",
      liveCount: 1,
      liveBytes: 500,
      totalCount: 1,
      totalBytes: 500,
    },
    {
      site: "",
      name: "codegen",
      liveCount: 4,
      liveBytes: 2048,
      totalCount: 10,
      totalBytes: 4096,
    },
    {
      site: "",
      name: "",
      liveCount: 2,
      liveBytes: 256,
      totalCount: 2,
      totalBytes: 256,
    },
  ];
  const snap = makeProfileSnapshot(raw);
  assert(snap.totalCount === 12, "totalCount 12");
  assert(snap.totalBytes === 3804, "totalBytes 3804");
  assert(snap.sites.length === 4, "4 distinct sites");
  // Sorted descending by liveBytes: codegen (2048), parse@a.fsh:10:1 (1000), parse@b.fsh:20:4 (500), runtime (256)
  assert(snap.sites[0]!.name === "codegen", "top site codegen");
  assert(snap.sites[0]!.liveBytes === 2048, "top site 2048 bytes");
  assert(snap.sites[1]!.site === "a.fsh:10:1", "second site coalesced");
  assert(snap.sites[1]!.liveCount === 5, "coalesced count 5");
  assert(snap.sites[1]!.liveBytes === 1000, "coalesced bytes 1000");
  assert(snap.sites[2]!.site === "b.fsh:20:4", "third site b.fsh");
  assert(snap.sites[3]!.name === "", "fourth site runtime");

  const byFn = aggregateByFunction(snap.sites);
  assert(byFn.length === 3, "3 functions");
  assert(byFn[0]!.name === "codegen", "fn 0 codegen");
  assert(byFn[0]!.liveBytes === 2048, "fn 0 bytes");
  assert(byFn[1]!.name === "parse", "fn 1 parse");
  assert(byFn[1]!.liveBytes === 1500, "fn 1 bytes");
  assert(byFn[1]!.liveCount === 6, "fn 1 count");
  assert(byFn[2]!.name === "<runtime>", "fn 2 runtime");
  assert(byFn[2]!.liveBytes === 256, "fn 2 bytes");

  const top2 = topSites(snap.sites, 2);
  assert(top2.length === 2, "top2 length");
  assert(top2[0]!.liveBytes === 2048, "top2[0]");
  assert(top2[1]!.liveBytes === 1000, "top2[1]");

  const fullLeak = formatLeakReport(snap);
  assert(
    fullLeak.includes("fish: leaked 12 allocations (3804 bytes)\n"),
    "full leak header",
  );
  assert(
    fullLeak.includes("  4 allocations, 2048 bytes, in codegen\n"),
    "codegen line",
  );
  assert(
    fullLeak.includes("  5 allocations, 1000 bytes, at a.fsh:10:1 in parse\n"),
    "parse line",
  );
  assert(
    fullLeak.includes("  2 allocations, 256 bytes, at <runtime>\n"),
    "runtime line",
  );

  const truncLeak = formatLeakReport(snap, 2);
  assert(truncLeak.includes("  ... and 2 more sites\n"), "truncation footer");
  assert(!truncLeak.includes("at <runtime>"), "truncated site omitted");

  const siteRep = formatSiteReport(snap, 2);
  assert(
    siteRep.includes(
      "live: 12 allocations, 3804 bytes (3.7 KiB), at 4 sites\n",
    ),
    "site report summary",
  );
  assert(siteRep.includes("\nby function\n"), "by function section");
  assert(siteRep.includes("\nby site\n"), "by site section");
  assert(siteRep.includes("and 2 more\n"), "site report truncation");
});

test("formatCopyReport coalesces and sorts copy sites descending by bytes", () => {
  const copies: CopySite[] = [
    { site: "x.fsh:1:1", name: "cloneAst", count: 2, bytes: 128, cloned: 64 },
    { site: "x.fsh:1:1", name: "cloneAst", count: 3, bytes: 256, cloned: 128 },
    { site: "y.fsh:9:2", name: "emitIr", count: 1, bytes: 1024, cloned: 512 },
  ];
  const rep = formatCopyReport(copies);
  assert(
    rep ===
      "fish: copied 6 times (1408 bytes)\n" +
        "  1 copies, 1024 bytes, 512 cloned, at y.fsh:9:2 in emitIr\n" +
        "  5 copies, 384 bytes, 192 cloned, at x.fsh:1:1 in cloneAst\n",
    "copy report output",
  );
});

test("C-ABI timeline exports write a valid Chrome Trace Event file and handle null pointers", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-timeline-test-"));
    const outPath = join(dir, "trace.json");
    fsh_rt_timeline_reset(4242);
    assert(fsh_rt_timeline_event_count() === 0, "reset count is 0");

    const thMain = toBytes("main");
    const evName = toBytes('compile "unit"');
    const evCat = toBytes("build");
    const site = toBytes("main.fsh:12:1");
    const taskName = toBytes("worker-task");
    const metricKey = toBytes("allocs");
    const pathBytes = toBytes(outPath);

    unsafe {
      fsh_rt_timeline_set_thread_name(
        1,
        ptrOf(thMain[0]),
        thMain.length as i64,
      );
      assert(
        fsh_rt_timeline_begin(
          ptrOf(evName[0]),
          evName.length as i64,
          ptrOf(evCat[0]),
          evCat.length as i64,
          1,
          1000000,
        ) === 1,
        "begin",
      );
      assert(
        fsh_rt_timeline_complete(
          ptrOf(evName[0]),
          evName.length as i64,
          nullPtr<u8>(),
          0,
          1,
          1001000,
          500,
        ) === 1,
        "complete with null cat",
      );
      assert(
        fsh_rt_timeline_instant(
          ptrOf(evName[0]),
          evName.length as i64,
          ptrOf(evCat[0]),
          evCat.length as i64,
          1,
          1002000,
          0,
        ) === 1,
        "instant",
      );
      assert(
        fsh_rt_timeline_counter(
          ptrOf(evName[0]),
          evName.length as i64,
          ptrOf(evCat[0]),
          evCat.length as i64,
          1,
          1002500,
          ptrOf(metricKey[0]),
          metricKey.length as i64,
          99,
        ) === 1,
        "counter",
      );
      assert(
        fsh_rt_timeline_spawn(
          7,
          ptrOf(taskName[0]),
          taskName.length as i64,
          ptrOf(site[0]),
          site.length as i64,
          0,
          1,
          1003000,
        ) === 1,
        "spawn",
      );
      assert(
        fsh_rt_timeline_wake(
          7,
          ptrOf(taskName[0]),
          taskName.length as i64,
          1,
          1003500,
        ) === 1,
        "wake",
      );
      assert(fsh_rt_timeline_io(7, 5, 1, 1, 0, 1, 1004000) === 1, "io start");
      assert(fsh_rt_timeline_io(7, 5, 1, 0, 0, 1, 1004500) === 1, "io end");
      assert(
        fsh_rt_timeline_poll(
          7,
          ptrOf(taskName[0]),
          taskName.length as i64,
          1,
          1,
          0,
          1,
          1005000,
          1006000,
        ) === 1,
        "poll",
      );
      assert(
        fsh_rt_timeline_end(
          ptrOf(evName[0]),
          evName.length as i64,
          ptrOf(evCat[0]),
          evCat.length as i64,
          1,
          1007000,
        ) === 1,
        "end",
      );
    }

    // 1 metadata + 1 B + 1 X + 1 i + 1 C + 2 spawn + 1 wake + 2 io + 2 poll + 1 E = 13
    assert(fsh_rt_timeline_event_count() === 13, "13 buffered events");

    const flushed = unsafe {
      fsh_rt_timeline_flush(ptrOf(pathBytes[0]), pathBytes.length as i64)
    };
    assert(flushed === 1, "flush succeeded");

    // Subsequent events are rejected once flushed until reset.
    assert(
      unsafe {
        fsh_rt_timeline_instant(
          ptrOf(evName[0]),
          evName.length as i64,
          nullPtr<u8>(),
          0,
          1,
          1008000,
          0,
        )
      } === 0,
      "rejected after flush",
    );

    const rawJson = readFileSync(outPath, "utf8");
    const parsed = JSON.parse<ParsedTrace>(rawJson);
    assert(parsed.displayTimeUnit === "ms", "file displayTimeUnit");
    assert(parsed.traceEvents.length === 13, "file has 13 events");
    assert(parsed.traceEvents[0]!.ph === "M", "file event 0 M");
    assert(parsed.traceEvents[0]!.pid === 4242, "file event 0 pid");
    assert(parsed.traceEvents[1]!.ph === "B", "file event 1 B");
    assert(
      parsed.traceEvents[1]!.name === 'compile "unit"',
      "file event 1 unescaped name",
    );
    assert(parsed.traceEvents[12]!.ph === "E", "file event 12 E");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});
