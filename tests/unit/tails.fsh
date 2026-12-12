// Which calls `tailCalls` makes `musttail`, on IR lines as codegen writes them.
import { scalarTypes, tailCalls } from "../../src/tails.fsh";

const UNLINK = [
  "  %fsh.link1 = getelementptr { ptr, ptr, ptr }, ptr %fsh.site, i32 0, i32 2",
  "  %fsh.prev1 = load ptr, ptr %fsh.link1",
  "  store ptr %fsh.prev1, ptr @fsh_rt_frames",
];

function same(got: Ref<string[]>, want: Ref<string[]>, what: string): void {
  assert(
    got.join("\n") === want.join("\n"),
    `${what}:\nwant\n${want.join("\n")}\ngot\n${got.join("\n")}`,
  );
}

test("tail calls: a returned call of the caller's own prototype becomes musttail, its frame unlinked first", () => {
  const params = ['i64 %"n.arg"', 'i64 %"acc.arg"'];
  const call = '  %t12 = call i64 @"fsh.sum"(i64 %t5, i64 %t10)';
  same(
    tailCalls([call, ...UNLINK, "  ret i64 %t12"], params, "i64"),
    [
      ...UNLINK,
      '  %t12 = musttail call i64 @"fsh.sum"(i64 %t5, i64 %t10)',
      "  ret i64 %t12",
    ],
    "with a frame",
  );
  same(
    tailCalls([call, "  ret i64 %t12"], params, "i64"),
    [
      '  %t12 = musttail call i64 @"fsh.sum"(i64 %t5, i64 %t10)',
      "  ret i64 %t12",
    ],
    "without one",
  );
  same(
    tailCalls(
      ['  call void @"fsh.loop"(double %t1)', "  ret void"],
      ['double %"x.arg"'],
      "void",
    ),
    ['  musttail call void @"fsh.loop"(double %t1)', "  ret void"],
    "giving nothing",
  );
});

test("tail calls: any other call stays ordinary", () => {
  const params = ['i64 %"n.arg"'];
  const cases: [string[], string[], string, string][] = [
    [
      ['  %t1 = call i64 @"fsh.f"(i64 %t0, i64 1)', "  ret i64 %t1"],
      params.clone(),
      "i64",
      "another parameter list",
    ],
    [
      ['  %t1 = call i32 @"fsh.f"(i64 %t0)', "  ret i32 %t1"],
      params.clone(),
      "i64",
      "another result",
    ],
    [
      [
        '  %t1 = call i64 @"fsh.f"(i64 %t0)',
        "  call void @fsh_rt_str_release(ptr %t2)",
        "  ret i64 %t1",
      ],
      params.clone(),
      "i64",
      "a drop after it",
    ],
    [
      ['  %t1 = call i64 @"fsh.f"(i64 %t0)', "  ret i64 %t0"],
      params.clone(),
      "i64",
      "another value returned",
    ],
    [
      ["  %t1 = call i64 @fsh_rt_f(i64 %t0)", "  ret i64 %t1"],
      params.clone(),
      "i64",
      "a runtime function",
    ],
    [
      ['  %t1 = call ptr @"fsh.f"(ptr %t0)', "  ret ptr %t1"],
      ['ptr %"s.arg"'],
      "ptr",
      "a pointer",
    ],
  ];
  for (const [lines, own, result, what] of cases)
    same(tailCalls([...lines], own, result), lines, what);
});

test("tail calls: scalarTypes reads a typed list and refuses pointers and aggregates", () => {
  const none: string[] = [];
  const read = scalarTypes("i64 %a, double 2.0, i1 true") ?? none;
  assert(read.join(",") === "i64,double,i1", "scalars");
  const empty = scalarTypes("");
  assert(empty !== undefined && empty.length === 0, "empty");
  assert(scalarTypes("ptr %s") === undefined, "pointer");
  assert(scalarTypes("{ ptr, i64, i64 } %a") === undefined, "aggregate");
});
