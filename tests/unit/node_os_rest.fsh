// Unit tests for the remaining node:os APIs: machine, version, userInfo({ encoding }),
// networkInterfaces, getPriority, setPriority, and os.constants.priority.
import { spawnSync } from "std:child_process";
import {
  constants,
  getPriority,
  machine,
  networkInterfaces,
  setPriority,
  userInfo,
  version,
  type NetworkInterfaceInfo,
  type UserInfo,
  type UserInfoBuffer,
} from "../../src/std/modules/os.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { STD_MODULES, stdModule } from "../../src/std.fsh";
import { findingsIn } from "../../src/survey.fsh";
import { same, text } from "./support.fsh";

function said(command: string, args: string[]): string {
  return text(spawnSync(command, args).stdout).trim();
}

test("node:os exports new members, requires no capability, and clears survey", () => {
  const src = STD_MODULES["os"] ?? "";
  assert(src !== "", "STD_MODULES entry for os");
  same(stdModule("node:os") ?? "", "os", "node:os");
  same(stdModule("std:os") ?? "", "os", "std:os");
  same(stdModule("os") ?? "", "os", "bare os");

  for (const name of [
    "machine",
    "version",
    "userInfo",
    "networkInterfaces",
    "getPriority",
    "setPriority",
  ]) {
    assert(src.includes("export function " + name), "os exports " + name);
    const needs = moduleNeeds("os", name);
    assert(
      needs !== undefined && needs.length === 0,
      "os." + name + " needs no capability",
    );
  }

  try {
    const hits = findingsIn(
      "sample.ts",
      'import { machine, version, userInfo, networkInterfaces, getPriority, setPriority } from "node:os";\n' +
        "export function f() { return [machine(), version(), userInfo(), networkInterfaces(), getPriority(), setPriority(0)]; }\n",
    );
    const builtinHits = hits.filter((h) => h.rule === "nodeBuiltins");
    same(
      String(builtinHits.length),
      "0",
      "no nodeBuiltins findings for node:os",
    );
  } catch (_e) {
    panic("findingsIn threw unexpectedly");
  }
});

test("machine() and version() match uname -m and uname -v", () => {
  const m = machine();
  assert(m.length > 0, "machine() is non-empty");
  same(m, said("uname", ["-m"]), "machine() matches uname -m");

  const v = version();
  assert(v.length > 0, "version() is non-empty");
  same(v, said("uname", ["-v"]), "version() matches uname -v");
});

test("userInfo() supports default, utf8, and buffer encodings", () => {
  const plain: UserInfo = userInfo();
  assert(plain.uid >= 0, "uid >= 0");
  assert(plain.gid >= 0, "gid >= 0");
  assert(plain.username.length > 0, "username is non-empty");
  assert(plain.homedir.length > 0, "homedir is non-empty");

  const utf8: UserInfo = userInfo({ encoding: "utf8" });
  same(String(utf8.uid), String(plain.uid), "utf8 uid");
  same(String(utf8.gid), String(plain.gid), "utf8 gid");
  same(utf8.username, plain.username, "utf8 username");
  same(utf8.homedir, plain.homedir, "utf8 homedir");
  same(utf8.shell, plain.shell, "utf8 shell");

  const utf8Hyphen: UserInfo = userInfo({ encoding: "utf-8" });
  same(utf8Hyphen.username, plain.username, "utf-8 username");

  const buf: UserInfoBuffer = userInfo({ encoding: "buffer" });
  same(String(buf.uid), String(plain.uid), "buffer uid");
  same(String(buf.gid), String(plain.gid), "buffer gid");
  const dec = new TextDecoder();
  same(dec.decode(buf.username), plain.username, "buffer username decodes");
  same(dec.decode(buf.homedir), plain.homedir, "buffer homedir decodes");
  same(dec.decode(buf.shell), plain.shell, "buffer shell decodes");
});

test("networkInterfaces() reports loopback IPv4 and valid interface metadata", () => {
  const ifaces = networkInterfaces();
  const names = Object.keys(ifaces);
  assert(names.length > 0, "at least one network interface exists");

  let sawLoopbackV4 = false;
  for (const name of names) {
    const entries = ifaces[name]!;
    assert(entries.length > 0, "interface " + name + " has entries");
    for (const info of entries) {
      assert(info.address.length > 0, name + " address non-empty");
      assert(
        info.family === "IPv4" || info.family === "IPv6",
        name + " family is IPv4 or IPv6",
      );
      assert(
        /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/.test(info.mac),
        name + " mac format: " + info.mac,
      );
      if (info.cidr !== null) {
        assert(
          info.cidr!.startsWith(info.address + "/"),
          name + " cidr starts with address/",
        );
      }
      if (info.family === "IPv6") {
        assert(
          info.scopeid !== undefined && info.scopeid! >= 0,
          name + " IPv6 has non-negative scopeid",
        );
        assert(
          !info.address.startsWith("fe80:") ||
            info.address.startsWith("fe80::"),
          name + " link-local IPv6 has no embedded KAME scope id: " + info.address,
        );
      }
      if (info.address === "127.0.0.1") {
        sawLoopbackV4 = true;
        same(info.family, "IPv4", "loopback family");
        assert(info.internal, "loopback is internal");
        same(info.netmask, "255.0.0.0", "loopback netmask");
        same(info.cidr ?? "", "127.0.0.1/8", "loopback cidr");
      }
    }
  }
  assert(sawLoopbackV4, "found loopback 127.0.0.1");

  // Repeat call to ensure freeifaddrs cleanup has no issues across invocations.
  const again = networkInterfaces();
  assert(Object.keys(again).length > 0, "second networkInterfaces() succeeds");
});

test("getPriority() and setPriority() read, validate, and map errors", () => {
  const c = constants();
  same(String(c.priority["PRIORITY_LOW"]!), "19", "PRIORITY_LOW");
  same(String(c.priority["PRIORITY_BELOW_NORMAL"]!), "10", "PRIORITY_BELOW_NORMAL");
  same(String(c.priority["PRIORITY_NORMAL"]!), "0", "PRIORITY_NORMAL");
  same(String(c.priority["PRIORITY_ABOVE_NORMAL"]!), "-7", "PRIORITY_ABOVE_NORMAL");
  same(String(c.priority["PRIORITY_HIGH"]!), "-14", "PRIORITY_HIGH");
  same(String(c.priority["PRIORITY_HIGHEST"]!), "-20", "PRIORITY_HIGHEST");

  try {
    const p0 = getPriority();
    assert(p0 >= -20 && p0 <= 19, "getPriority() in -20..19");
    same(
      String(getPriority(0)),
      String(p0),
      "getPriority(0) matches getPriority()",
    );
    same(
      String(getPriority(process.pid)),
      String(p0),
      "getPriority(process.pid) matches getPriority()",
    );

    // Setting current process to its existing priority succeeds.
    setPriority(p0);
    setPriority(0, p0);
    same(
      String(getPriority()),
      String(p0),
      "priority unchanged after setPriority(p0)",
    );
  } catch (e) {
    panic("unexpected priority error: " + e.message);
  }

  // Out-of-range priority throws RangeError.
  let rangeLow = false;
  try {
    setPriority(-21);
  } catch (e) {
    if (e instanceof RangeError) rangeLow = true;
  }
  assert(rangeLow, "setPriority(-21) throws RangeError");

  let rangeHigh = false;
  try {
    setPriority(20);
  } catch (e) {
    if (e instanceof RangeError) rangeHigh = true;
  }
  assert(rangeHigh, "setPriority(20) throws RangeError");

  let rangeTwoArg = false;
  try {
    setPriority(0, 25);
  } catch (e) {
    if (e instanceof RangeError) rangeTwoArg = true;
  }
  assert(rangeTwoArg, "setPriority(0, 25) throws RangeError");

  // Out-of-range PIDs must throw RangeError rather than truncating to u32.
  let getPidHigh = false;
  try {
    const _bad = getPriority(4294967296);
  } catch (e) {
    if (e instanceof RangeError) getPidHigh = true;
  }
  assert(getPidHigh, "getPriority(4294967296) throws RangeError");

  let getPidLow = false;
  try {
    const _bad = getPriority(-2147483649);
  } catch (e) {
    if (e instanceof RangeError) getPidLow = true;
  }
  assert(getPidLow, "getPriority(-2147483649) throws RangeError");

  let setPidHigh = false;
  try {
    setPriority(4294967296, 0);
  } catch (e) {
    if (e instanceof RangeError) setPidHigh = true;
  }
  assert(setPidHigh, "setPriority(4294967296, 0) throws RangeError");

  let setPidLow = false;
  try {
    setPriority(-2147483649, 0);
  } catch (e) {
    if (e instanceof RangeError) setPidLow = true;
  }
  assert(setPidLow, "setPriority(-2147483649, 0) throws RangeError");

  // Non-existent PID throws IoError with ESRCH.
  let getCode = "";
  try {
    const _bad = getPriority(99999999);
  } catch (e) {
    if (e instanceof IoError) getCode = e.code;
  }
  same(getCode, "ESRCH", "getPriority(99999999) throws ESRCH");

  let setCode = "";
  try {
    setPriority(99999999, 0);
  } catch (e) {
    if (e instanceof IoError) setCode = e.code;
  }
  same(setCode, "ESRCH", "setPriority(99999999, 0) throws ESRCH");
});
