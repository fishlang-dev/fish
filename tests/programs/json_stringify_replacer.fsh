// case: json_stringify_replacer_top_down_and_omit
// expect: visit "" {"a":1,"b":[2,{"c":3}],"d":null}
// expect: visit "a" 1
// expect: visit "b" [2,{"c":3}]
// expect: visit "0" 2
// expect: visit "1" {"c":3}
// expect: visit "c" 3
// expect: visit "d" null
// expect: {"a":1,"b":[2,{"c":3}],"d":null}
// expect: {"a":1,"c":null}
// expect: {"a":null}
// expect: [1,null,3]
function main() {
  const input = { a: 1, b: [2, { c: 3 }], d: null as i64 | null };
  const ordered = JSON.stringify(input, (k, v) => {
    console.log(`visit ${JSON.stringify(k)} ${JSON.stringify(v)}`);
    return v;
  });
  console.log(ordered);

  const omitted = JSON.stringify(
    { a: 1, b: 2, c: null as i64 | null },
    (k, v) => (k === "b" ? undefined : v),
  );
  console.log(omitted);

  const nullVsUndef = JSON.stringify({ a: 1, b: 2 }, (k, v) => {
    if (k === "a") return null;
    if (k === "b") return undefined;
    return v;
  });
  console.log(nullVsUndef);

  const arr = JSON.stringify([1, 2, 3], (k, v) =>
    k === "1" ? undefined : v,
  );
  console.log(arr);
}

// case: json_stringify_replacer_transform_and_replace
// expect: {"user":"ann","token":"[redacted]","score":20}
// expect: {"a":42}
// expect: seen ["","a","x"]
// expect: {"a":{"x":99}}
// expect: "" "null"
function main() {
  const redacted = JSON.stringify(
    { user: "ann", token: "s3cr3t", score: 10 },
    (k, v) => {
      if (k === "token") return "[redacted]";
      if (typeof v === "number") return v * 2;
      return v;
    },
  );
  console.log(redacted);

  // Replacing an object with a primitive skips its children.
  const collapsed = JSON.stringify({ a: { b: 1 } }, (k, v) => {
    if (k === "b") return 999;
    if (k === "a") return 42;
    return v;
  });
  console.log(collapsed);

  // Replacing a primitive with an object traverses the new object's children.
  let seen: string[] = [];
  const expanded = JSON.stringify({ a: 1 }, (k, v) => {
    seen.push(k);
    if (k === "a") return new Map<string, Json>([["x", 2]]);
    if (k === "x") return 99;
    return v;
  });
  console.log("seen", JSON.stringify(seen));
  console.log(expanded);

  // Root returning undefined vs null.
  const rootUndef = JSON.stringify({ a: 1 }, (k, v) =>
    k === "" ? undefined : v,
  );
  const rootNull = JSON.stringify({ a: 1 }, (k, v) => (k === "" ? null : v));
  console.log(JSON.stringify(rootUndef), JSON.stringify(rootNull));
}

// case: json_stringify_replacer_indent_and_named
// expect: {
// expect:   "a": 1,
// expect:   "c": {
// expect:     "e": 4
// expect:   }
// expect: }
// expect: {
// expect: --"a": 2
// expect: }
// expect: {}
// expect: {"id":7,"name":"ANN"}
@derive(Json)
class Account {
  constructor(
    public id: i64,
    public name: string,
  ) {}
}
function doubleNums(_key: string, value: Json): Json {
  return typeof value === "number" ? value * 2 : value;
}
function main() {
  const indented = JSON.stringify(
    { a: 1, b: 2, c: { d: 3, e: 4 } },
    (k, v) => (k === "b" || k === "d" ? undefined : v),
    2,
  );
  console.log(indented);

  console.log(JSON.stringify({ a: 1 }, doubleNums, "--"));

  const allOmitted = JSON.stringify(
    { a: 1, b: 2 },
    (k, v) => (k === "" ? v : undefined),
    2,
  );
  console.log(allOmitted);

  const acc = new Account(7, "ann");
  console.log(
    JSON.stringify(acc, (k, v) =>
      k === "name" && typeof v === "string" ? v.toUpperCase() : v,
    ),
  );
}

// case: json_stringify_replacer_bad_indent
// error: 'JSON.stringify' indents by a number of spaces or a string, not 'boolean'
function main() {
  console.log(JSON.stringify({ a: 1 }, (_k, v) => v, true));
}
