// Versions and npm's ranges, in process through the compiler's semver
// module, which imports nothing else.
import {
  compare,
  formatVersion,
  maxSatisfying,
  parseRange,
  parseVersion,
  satisfies,
  type Range,
  type Version,
} from "../../src/semver.fsh";

function v(text: string): Version {
  const got = parseVersion(text);
  assert(got !== undefined, `'${text}' doesn't parse as a version`);
  return got!;
}

function range(text: string): Range {
  const got = parseRange(text);
  assert(got !== undefined, `'${text}' doesn't parse as a range`);
  return got!;
}

// Whether `version` is in `range`, as npm's semver answers it.
function inRange(version: string, text: string): boolean {
  return satisfies(v(version), range(text));
}

function holds(
  version: string,
  text: string,
  want: boolean,
  failures: Mut<string[]>,
): void {
  const got = inRange(version, text);
  if (got !== want)
    failures.push(`${version} in '${text}': expected ${want}, got ${got}`);
}

test("versions parse and order as semver 2.0 has them", () => {
  const shown = formatVersion(v("1.2.3-beta.1+build.5"));
  assert(shown === "1.2.3-beta.1", `formatted as ${shown}`);
  for (const bad of ["1.2", "01.2.3", "1.2.3-", "1.2.3-01", "a.b.c", ""])
    assert(parseVersion(bad) === undefined, `'${bad}' parsed as a version`);
  const order = [
    "1.0.0-alpha",
    "1.0.0-alpha.1",
    "1.0.0-alpha.beta",
    "1.0.0-beta",
    "1.0.0-beta.2",
    "1.0.0-beta.11",
    "1.0.0-rc.1",
    "1.0.0",
    "1.0.1",
    "1.1.0",
    "2.0.0",
  ];
  let reversed = order.clone();
  reversed.reverse();
  let versions = reversed.map((t) => v(t));
  versions.sort(compare);
  const sorted = versions.map((x) => formatVersion(x));
  assert(sorted === order, `sorted as ${sorted.join(", ")}`);
});

test("caret, tilde, x-ranges and hyphen ranges mean what npm says", () => {
  const cases: [string, string[], string[]][] = [
    ["^1.2.3", ["1.2.3", "1.9.9"], ["1.2.2", "2.0.0", "2.0.0-beta"]],
    ["^0.2.3", ["0.2.3", "0.2.9"], ["0.3.0", "0.2.2"]],
    ["^0.0.3", ["0.0.3"], ["0.0.4", "0.0.2"]],
    ["^1.2.x", ["1.2.0", "1.9.0"], ["2.0.0"]],
    ["^0.0.x", ["0.0.0", "0.0.9"], ["0.1.0"]],
    ["^0.0", ["0.0.5"], ["0.1.0"]],
    ["^1.x", ["1.0.0", "1.9.9"], ["2.0.0"]],
    ["~1.2.3", ["1.2.3", "1.2.9"], ["1.3.0"]],
    ["~1.2", ["1.2.0", "1.2.9"], ["1.3.0"]],
    ["~1", ["1.0.0", "1.9.9"], ["2.0.0"]],
    ["~0.2.3", ["0.2.3", "0.2.9"], ["0.3.0"]],
    ["1.x", ["1.0.0", "1.5.0"], ["2.0.0"]],
    ["1.2.*", ["1.2.0", "1.2.7"], ["1.3.0"]],
    ["*", ["0.0.1", "9.9.9"], ["1.0.0-beta"]],
    ["", ["3.0.0"], []],
    ["1.2.3 - 2.3.4", ["1.2.3", "2.3.4"], ["2.3.5", "1.2.2"]],
    ["1.2 - 2.3.4", ["1.2.0", "2.3.4"], ["1.1.9"]],
    ["1.2.3 - 2.3", ["2.3.9"], ["2.4.0"]],
    ["1.2.3 - 2", ["2.9.9"], ["3.0.0"]],
    [">=1.2.7 <1.3.0", ["1.2.7", "1.2.99"], ["1.2.6", "1.3.0"]],
    [
      "1.2.7 || >=1.2.9 <2.0.0",
      ["1.2.7", "1.2.9", "1.4.6"],
      ["1.2.8", "2.0.0"],
    ],
    [">1", ["2.0.0"], ["1.9.9"]],
    ["<1.2", ["1.1.9"], ["1.2.0"]],
    ["<=1.2", ["1.2.9"], ["1.3.0"]],
    [">1.2", ["1.3.0"], ["1.2.9"]],
    ["= 1.2.3", ["1.2.3"], ["1.2.4"]],
    [">= 1.2.3", ["1.2.3"], ["1.2.2"]],
  ];
  let failures: string[] = [];
  for (const [text, yes, no] of cases) {
    for (const version of yes) holds(version, text, true, failures);
    for (const version of no) holds(version, text, false, failures);
  }
  assert(failures.length === 0, failures.join("\n"));
});

test("pre-releases match only a range naming one of the same version", () => {
  let failures: string[] = [];
  holds("1.2.3-alpha.7", ">1.2.3-alpha.3", true, failures);
  holds("3.4.5-alpha.9", ">1.2.3-alpha.3", false, failures);
  holds("1.2.3-beta.2", "^1.2.3-beta.2", true, failures);
  holds("1.2.4-beta.2", "^1.2.3-beta.2", false, failures);
  holds("1.3.0-rc.1", "^1.2.0", false, failures);
  assert(failures.length === 0, failures.join("\n"));
});

test("the highest satisfying version is chosen, and malformed ranges are refused", () => {
  const versions = ["1.0.0", "1.2.0", "1.9.3", "2.0.0", "2.1.0-beta"].map((t) =>
    v(t),
  );
  const one = maxSatisfying(versions, range("^1.0.0"));
  assert(
    one !== undefined && formatVersion(one!) === "1.9.3",
    "^1.0.0 didn't choose 1.9.3",
  );
  const any = maxSatisfying(versions, range(">=1.0.0"));
  assert(
    any !== undefined && formatVersion(any!) === "2.0.0",
    ">=1.0.0 didn't choose 2.0.0",
  );
  assert(
    maxSatisfying(versions, range("^3")) === undefined,
    "^3 chose a version",
  );
  for (const bad of [
    "^",
    "~x.1",
    "1.x.3",
    ">=a",
    "1.2.3 -",
    "1.2.3-",
    "latest",
  ])
    assert(parseRange(bad) === undefined, `'${bad}' parsed as a range`);
});

test("a range that names a -0 pre-release opts into that version's pre-releases, as npm's does", () => {
  let failures: string[] = [];
  holds("1.0.0-rc.1", ">=1.0.0-0", true, failures);
  holds("1.0.0-alpha", "^1.0.0-0", true, failures);
  holds("1.2.3-beta", ">=1.2.3-0 <2", true, failures);
  holds("1.5.0-beta", "^1.0.0-0", false, failures);
  assert(failures.length === 0, failures.join("\n"));
});

function is(got: string, want: string, what: string): void {
  assert(got === want, `${what}: expected ${want}, got ${got}`);
}

// Each case as npm's semver answers it.
test("parts past Number.MAX_SAFE_INTEGER, and ranges whose bound passes it, are refused as npm refuses them", () => {
  const max = "9007199254740991";
  for (const text of [`${max}.0.0`, `1.${max}.0`, `1.2.${max}`, `1.2.3-${max}`])
    is(formatVersion(v(text)), text, text);
  for (const text of [
    `>=1.2.${max}`,
    `>1.2.${max}`,
    `<${max}`,
    `1.x - ${max}.0.0`,
    `~${max}.0.0`,
    `^1.2.${max}`,
  ])
    assert(parseRange(text) !== undefined, `'${text}' didn't parse as a range`);
  for (const text of [
    `^${max}`,
    `^0.0.${max}`,
    `~1.${max}`,
    `${max}.x`,
    `<=${max}`,
    `>${max}`,
    `1.2.3 - ${max}`,
  ])
    assert(parseRange(text) === undefined, `'${text}' parsed as a range`);
  for (const big of [
    "9007199254740992",
    "9223372036854775807",
    "9223372036854775808",
    "18446744073709551616",
  ]) {
    for (const text of [`${big}.0.0`, `1.${big}.0`, `1.2.${big}`])
      assert(parseVersion(text) === undefined, `'${text}' parsed as a version`);
    is(
      formatVersion(v(`1.2.3-${big}`)),
      `1.2.3-${big}`,
      `a pre-release of ${big}`,
    );
    for (const text of [
      `^${big}`,
      `~1.${big}`,
      `>=1.2.${big}`,
      `1.x - ${big}.0.0`,
      `${big}.x`,
      `<=${big}`,
      `1.2.3 - ${big}`,
    ])
      assert(parseRange(text) === undefined, `'${text}' parsed as a range`);
  }
  // A number from the bound up is kept as text but still orders as a number, by its value as an f64.
  is(
    String(compare(v("1.2.3-9007199254740992"), v("1.2.3-5"))),
    "1",
    "past the bound against a number",
  );
  is(
    String(compare(v("1.2.3-9007199254740992"), v("1.2.3-alpha"))),
    "-1",
    "past the bound against a word",
  );
  is(
    String(compare(v("1.2.3-9007199254740992"), v("1.2.3-10000000000000000"))),
    "-1",
    "past the bound against a longer number",
  );
  is(
    String(compare(v(`1.2.3-${max}`), v("1.2.3-1abc"))),
    "-1",
    "the bound against a word starting with a digit",
  );
  is(
    String(compare(v(`1.2.3-${max}`), v("1.2.3--x"))),
    "-1",
    "the bound against a word starting with a hyphen",
  );
  is(
    String(
      compare(v("1.2.3-9007199254740992.b"), v("1.2.3-9007199254740993.a")),
    ),
    "0",
    "numbers equal as an f64",
  );
  let sorted = [
    "1.2.3-1abc",
    "1.2.3-9007199254740992",
    "1.2.3--x",
    "1.2.3-10000000000000000",
    "1.2.3-9007199254740991",
    "1.2.3-9007199254740990",
  ].map((t) => v(t));
  sorted.sort(compare);
  is(
    sorted.map((x) => formatVersion(x)).join(" "),
    "1.2.3-9007199254740990 1.2.3-9007199254740991 1.2.3-9007199254740992 1.2.3-10000000000000000 1.2.3--x 1.2.3-1abc",
    "a sorted list",
  );
  is(
    String(compare(v(`1.2.3-${max}`), v("1.2.3-9007199254740990"))),
    "1",
    "the bound against the number below it",
  );
  assert(
    inRange("1.2.3-9007199254740992", "1.2.3-9007199254740992"),
    "1.2.3-9007199254740992 isn't in its own range",
  );
});

test("a leading zero is refused only on a pre-release identifier of digits alone, as npm refuses it", () => {
  for (const text of ["1.0.0-00a", "1.0.0-01a", "1.0.0-0a.00b", "1.0.0-0"])
    is(formatVersion(v(text)), text, text);
  for (const text of ["1.0.0-01", "1.0.0-a.00"])
    assert(parseVersion(text) === undefined, `'${text}' parsed as a version`);
});

test("build metadata has equal precedence, v-prefixed versions parse, and >*/<* match nothing", () => {
  is(
    String(compare(v("1.0.0+a"), v("1.0.0+b"))),
    "0",
    "build metadata equality",
  );
  is(
    String(compare(v("1.0.0+20130313144700"), v("1.0.0"))),
    "0",
    "build metadata against bare version",
  );
  is(formatVersion(v("v1.2.3")), "1.2.3", "v-prefixed version");
  is(
    formatVersion(v("v1.2.3-alpha.1+exp.sha")),
    "1.2.3-alpha.1",
    "v-prefixed pre-release with build metadata",
  );
  assert(inRange("v1.2.3", "^v1.0.0"), "v1.2.3 in ^v1.0.0");
  assert(parseRange(">*") !== undefined, ">* parses");
  assert(parseRange("<*") !== undefined, "<* parses");
  let failures: string[] = [];
  for (const ver of ["0.0.0", "1.0.0", "9.9.9"]) {
    holds(ver, ">*", false, failures);
    holds(ver, "<*", false, failures);
  }
  assert(failures.length === 0, failures.join("\n"));
});
