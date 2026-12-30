// Unit tests for node:util's practical helpers: debuglog, deprecate,
// getSystemErrorName/Message/Map, parseEnv, MIMEType, and MIMEParams.
import { constants as osConstants } from "std:os";
import {
  debuglog,
  DebugLogger,
  deprecate,
  deprecate1,
  deprecate2,
  deprecate3,
  deprecateVoid,
  getSystemErrorMap,
  getSystemErrorMessage,
  getSystemErrorName,
  MIMEParams,
  MIMEType,
  parseEnv,
} from "../../src/std/modules/util.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { same } from "./support.fsh";

test("node:util is registered, exposes new helpers, and keeps promisify/callbackify/inherits refused", () => {
  const src = STD_MODULES["util"] ?? "";
  assert(src !== "", "STD_MODULES entry for util");
  same(stdModule("node:util") ?? "", "util", "node:util");
  same(stdModule("std:util") ?? "", "util", "std:util");
  same(stdModule("util") ?? "", "util", "bare util");

  for (const name of [
    "debuglog",
    "DebugLogger",
    "deprecate",
    "getSystemErrorName",
    "getSystemErrorMessage",
    "getSystemErrorMap",
    "parseEnv",
    "MIMEType",
    "MIMEParams",
  ]) {
    assert(
      src.includes("export function " + name) ||
        src.includes("export class " + name),
      "util exports " + name,
    );
    const needs = moduleNeeds("util", name);
    assert(needs !== undefined && needs.length === 0, "util." + name + " needs no capability");
  }

  for (const refused of ["promisify", "callbackify", "inherits"]) {
    assert(
      !src.includes("export function " + refused) &&
        !src.includes("export const " + refused) &&
        !src.includes("export class " + refused),
      "util must not export " + refused,
    );
  }
});

test("debuglog reads NODE_DEBUG with case-insensitive exact and wildcard matching", () => {
  const prev = process.env["NODE_DEBUG"];
  try {
    delete process.env["NODE_DEBUG"];
    const off: DebugLogger = debuglog("http");
    same(off.section, "HTTP", "section is uppercased");
    assert(!off.enabled, "disabled when NODE_DEBUG is unset");
    off.log("should be a no-op");

    process.env["NODE_DEBUG"] = "";
    assert(!debuglog("http").enabled, "disabled when NODE_DEBUG is empty");

    process.env["NODE_DEBUG"] = "http, net*, *sql, a*b*c";
    assert(debuglog("http").enabled, "exact match lowercase");
    assert(debuglog("HTTP").enabled, "exact match uppercase");
    assert(debuglog("Http").enabled, "exact match mixed case");
    assert(!debuglog("https").enabled, "exact pattern does not match prefix");
    assert(debuglog("net").enabled, "prefix wildcard matches bare");
    assert(debuglog("net_socket").enabled, "prefix wildcard matches suffix");
    assert(debuglog("mysql").enabled, "suffix wildcard matches");
    assert(debuglog("sql").enabled, "suffix wildcard matches empty prefix");
    assert(debuglog("axxxbyyyc").enabled, "multi-star wildcard matches");
    assert(!debuglog("axxxbyyy").enabled, "multi-star wildcard rejects non-match");
    assert(!debuglog("fs").enabled, "unrelated section stays disabled");

    process.env["NODE_DEBUG"] = "*";
    assert(debuglog("anything").enabled, "star matches any section");

    // Calling log on an enabled logger formats without crashing.
    process.env["NODE_DEBUG"] = "test_util_debug";
    const on = debuglog("test_util_debug");
    assert(on.enabled, "enabled for test section");
    on.log("hello %s 100%%", "world", "extra");
  } finally {
    if (prev === null) delete process.env["NODE_DEBUG"];
    else process.env["NODE_DEBUG"] = prev;
  }
});

test("deprecate wraps functions of multiple arities and preserves return values and side effects", () => {
  const zeroCalls = shared({ n: new Atomic<i64>(0) });
  const zeroCallsRef = zeroCalls.clone();
  const raw0: () => i64 = (): i64 => {
    const next = zeroCallsRef.n.add(1) + 1;
    return next * 10;
  };
  const fn0 = deprecate<i64>(raw0, "fn0 is deprecated", "DEP_TEST_0001");
  assert(fn0() === 10, "deprecate first call");
  assert(fn0() === 20, "deprecate second call");
  assert(zeroCalls.n.load() === 2, "underlying fn0 ran twice");

  // Second wrapper sharing the same code still invokes its underlying function.
  const fn0SameCode = deprecate(
    (): string => "ok",
    "duplicate code warning",
    "DEP_TEST_0001",
  );
  same(fn0SameCode(), "ok", "shared deprecation code still runs fn");

  // Wrapper without a deprecation code.
  const voidCount = shared({ n: new Atomic<i64>(0) });
  const voidCountRef = voidCount.clone();
  const rawVoid: () => void = (): void => {
    voidCountRef.n.add(1);
  };
  const fnVoid = deprecateVoid(rawVoid, "fnVoid is deprecated");
  fnVoid();
  fnVoid();
  assert(voidCount.n.load() === 2, "deprecateVoid ran twice");

  const fn1 = deprecate1(
    (x: i64): i64 => x * 2,
    "fn1 is deprecated",
    "DEP_TEST_0002",
  );
  assert(fn1(21) === 42, "deprecate1 first call");
  assert(fn1(5) === 10, "deprecate1 second call");

  const fn2 = deprecate2(
    (a: i64, b: i64): i64 => a + b,
    "fn2 is deprecated",
    "DEP_TEST_0003",
  );
  assert(fn2(3, 4) === 7, "deprecate2");

  const fn3 = deprecate3(
    (a: string, b: string, c: string): string => a + "-" + b + "-" + c,
    "fn3 is deprecated",
  );
  same(fn3("x", "y", "z"), "x-y-z", "deprecate3");
});

test("getSystemErrorMap, getSystemErrorName, and getSystemErrorMessage match POSIX errnos", () => {
  const errMap = getSystemErrorMap();
  assert(errMap.size > 30, "error map has standard POSIX entries");

  const enoent = osConstants.errno["ENOENT"]!;
  const eacces = osConstants.errno["EACCES"]!;
  const einval = osConstants.errno["EINVAL"]!;
  const eexist = osConstants.errno["EEXIST"]!;
  const eperm = osConstants.errno["EPERM"]!;

  try {
    same(getSystemErrorName(-enoent), "ENOENT", "ENOENT name");
    same(
      getSystemErrorMessage(-enoent),
      "no such file or directory",
      "ENOENT message",
    );
    same(getSystemErrorName(-eacces), "EACCES", "EACCES name");
    same(getSystemErrorMessage(-eacces), "permission denied", "EACCES message");
    same(getSystemErrorName(-einval), "EINVAL", "EINVAL name");
    same(getSystemErrorMessage(-einval), "invalid argument", "EINVAL message");
    same(getSystemErrorName(-eexist), "EEXIST", "EEXIST name");
    same(getSystemErrorMessage(-eexist), "file already exists", "EEXIST message");
    same(getSystemErrorName(-eperm), "EPERM", "EPERM name");
    same(
      getSystemErrorMessage(-eperm),
      "operation not permitted",
      "EPERM message",
    );

    const entry = errMap.get(-enoent);
    assert(entry !== undefined, "ENOENT in error map");
    same(entry![0], "ENOENT", "map ENOENT name");
    same(entry![1], "no such file or directory", "map ENOENT message");

    same(
      getSystemErrorName(-999999),
      "Unknown system error -999999",
      "unknown negative errno name",
    );
    same(
      getSystemErrorMessage(-999999),
      "Unknown system error -999999",
      "unknown negative errno message",
    );
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }

  for (const bad of [0, 1, 2, 22]) {
    let nameThrew = false;
    try {
      getSystemErrorName(bad);
    } catch (e) {
      nameThrew = true;
      assert(e.message.includes("negative integer"), "RangeError message for name");
    }
    assert(nameThrew, "getSystemErrorName rejects " + String(bad));

    let msgThrew = false;
    try {
      getSystemErrorMessage(bad);
    } catch (e) {
      msgThrew = true;
      assert(e.message.includes("negative integer"), "RangeError message for message");
    }
    assert(msgThrew, "getSystemErrorMessage rejects " + String(bad));
  }
});

test("parseEnv parses KEY=VALUE, export, quotes, escapes, multiline, comments, and CRLF", () => {
  const input =
    "# leading comment\r\n" +
    "\r\n" +
    "BASIC=hello\r\n" +
    "  SPACED =  hello world  # inline comment\r\n" +
    "INLINE_NO_SPACE=val#comment\r\n" +
    "EMPTY=\r\n" +
    "WITH_EQ=https://example.com?a=1&b=2\r\n" +
    "export EXPORTED=yes\r\n" +
    "export\tTAB_EXPORT = 123\r\n" +
    "export=as_key\r\n" +
    'DOUBLE="line1\\nline2\\r\\t\\"quoted\\"\\\\end # not a comment"\r\n' +
    "SINGLE='literal\\n\\t#kept'\r\n" +
    "BACKTICK=`back\\ntick # kept`\r\n" +
    'MULTI_DQ="first\r\nsecond"\r\n' +
    "MULTI_SQ='one\r\ntwo'\r\n" +
    "MULTI_BT=`alpha\r\nbeta`\r\n" +
    "NO_EQUALS_LINE\r\n" +
    "DUP=first\r\n" +
    "DUP=second\r\n";

  const env = parseEnv(input);
  same(env["BASIC"] ?? "", "hello", "basic");
  same(env["SPACED"] ?? "", "hello world", "trimmed unquoted with inline comment");
  same(env["INLINE_NO_SPACE"] ?? "", "val", "inline comment without space");
  same(env["EMPTY"] ?? "missing", "", "empty value");
  same(env["WITH_EQ"] ?? "", "https://example.com?a=1&b=2", "equals in value");
  same(env["EXPORTED"] ?? "", "yes", "export prefix");
  same(env["TAB_EXPORT"] ?? "", "123", "export with tab");
  same(env["export"] ?? "", "as_key", "export as literal key");
  same(
    env["DOUBLE"] ?? "",
    'line1\nline2\r\t"quoted"\\end # not a comment',
    "double quote escapes and hash",
  );
  same(env["SINGLE"] ?? "", "literal\\n\\t#kept", "single quote literal");
  same(env["BACKTICK"] ?? "", "back\\ntick # kept", "backtick literal");
  same(env["MULTI_DQ"] ?? "", "first\nsecond", "multiline double quote");
  same(env["MULTI_SQ"] ?? "", "one\ntwo", "multiline single quote");
  same(env["MULTI_BT"] ?? "", "alpha\nbeta", "multiline backtick");
  assert(env["NO_EQUALS_LINE"] === null, "line without equals skipped");
  same(env["DUP"] ?? "", "second", "later key wins");
});

test("MIMEType and MIMEParams parse, mutate, serialize, and validate per WHATWG", () => {
  try {
    let mt = new MIMEType(
      '  TEXT/HTML ; CHARSET=utf-8 ; foo="bar \\"baz\\" \\\\q" trailing ; charset=latin1 ; empty= ; bare ',
    );
    same(mt.type, "text", "type lowercased");
    same(mt.subtype, "html", "subtype lowercased");
    same(mt.essence, "text/html", "essence");
    same(mt.params.get("charset") ?? "", "utf-8", "first duplicate param wins");
    assert(mt.params.get("CHARSET") === null, "params.get is case-sensitive");
    same(mt.params.get("foo") ?? "", 'bar "baz" \\q', "quoted param unescaped");
    assert(!mt.params.has("empty"), "empty unquoted param ignored");
    assert(!mt.params.has("bare"), "param without = ignored");
    same(
      mt.toString(),
      'text/html;charset=utf-8;foo="bar \\"baz\\" \\\\q"',
      "toString serializes and escapes",
    );
    same(mt.toJSON(), mt.toString(), "toJSON matches toString");

    // Mutating type, subtype, and params reflects in essence and toString.
    mt.type = "APPLICATION";
    mt.subtype = "VND.API+JSON";
    same(mt.essence, "application/vnd.api+json", "updated essence");

    mt.params.delete("foo");
    assert(!mt.params.has("foo"), "deleted param");
    mt.params.set("boundary", "a b");
    mt.params.set("Empty", "");
    same(mt.params.keys().join(","), "charset,boundary,Empty", "keys order");
    same(mt.params.values().join("|"), "utf-8|a b|", "values order");
    const entries = mt.params.entries();
    assert((entries.length as i64) === 3, "entries length");
    same(entries[0][0] + "=" + entries[0][1], "charset=utf-8", "entry 0");
    same(entries[1][0] + "=" + entries[1][1], "boundary=a b", "entry 1");
    same(entries[2][0] + "=" + entries[2][1], "Empty=", "entry 2");

    let iterated: string[] = [];
    for (const [k, v] of mt.params) iterated.push(k + ":" + v);
    same(
      iterated.join(","),
      "charset:utf-8,boundary:a b,Empty:",
      "Symbol.iterator on MIMEParams",
    );
    same(
      mt.toString(),
      'application/vnd.api+json;charset=utf-8;boundary="a b";Empty=""',
      "serialized after mutations",
    );

    const plain = new MIMEType("text/plain");
    same(plain.toString(), "text/plain", "no params serialization");
    const standalone = new MIMEParams();
    standalone.set("a", "1");
    same(standalone.toString(), "a=1", "standalone MIMEParams");
  } catch (e) {
    panic("unexpected TypeError: " + e.message);
  }

  // Invalid MIME types throw TypeError.
  for (const bad of [
    "",
    "text",
    "text/",
    "/html",
    "text/plain/extra",
    "te xt/html",
    "text/ht ml",
    "text/plain\u0000",
    "text/plain;charset=utf-8" + "\u0000",
  ]) {
    let threw = false;
    try {
      const _m = new MIMEType(bad);
    } catch (e) {
      threw = true;
    }
    if (bad === "text/plain;charset=utf-8\u0000") {
      // NUL in parameter value is skipped per WHATWG rather than failing the whole MIME type.
      assert(!threw, "invalid param value skipped on parse");
    } else {
      assert(threw, "expected TypeError for invalid MIME type: " + bad);
    }
  }

  // Invalid setters and MIMEParams.set throw TypeError.
  try {
    let m = new MIMEType("text/plain");
    let badType = false;
    try {
      m.type = "bad type";
    } catch (e) {
      badType = true;
    }
    assert(badType, "invalid type setter throws TypeError");

    let badSubtype = false;
    try {
      m.subtype = "";
    } catch (e) {
      badSubtype = true;
    }
    assert(badSubtype, "empty subtype setter throws TypeError");

    let badName = false;
    try {
      m.params.set("bad name", "ok");
    } catch (e) {
      badName = true;
    }
    assert(badName, "invalid param name throws TypeError");

    let badVal = false;
    try {
      m.params.set("ok", "line1\nline2");
    } catch (e) {
      badVal = true;
    }
    assert(badVal, "invalid param value with newline throws TypeError");
  } catch (e) {
    panic("unexpected setup error: " + e.message);
  }
});
