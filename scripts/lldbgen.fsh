// Generates `src/runtime/fish_lldb.py` from `src/debuginfo.fsh`'s `DEBUG_LAYOUTS`, checked against
// `src/emit.fsh`'s `debugType` member names and `src/runtime/prelude.c`'s `fsh_str` struct layout.
//   fishc run scripts/lldbgen.fsh
//   fishc run scripts/lldbgen.fsh -- --check
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";

type ParsedLayouts = {
  category: string;
  module: string;
  longest: usize;
  stringParts: string[];
  stringSmallTagMask: usize;
  stringSmallLengthShift: usize;
  stringSmallLengthMask: usize;
  stringLengthOffset: usize;
  stringBytesOffset: usize;
  arrayParts: string[];
  unionParts: string[];
};

function fieldLine(block: string, field: string): string throws Error {
  const prefix = `${field}:`;
  for (const raw of block.split("\n")) {
    const line = raw.trim();
    if (line.startsWith(prefix)) return line.slice(prefix.length as i64).trim();
  }
  throw new Error(`missing field '${field}' in DEBUG_LAYOUTS`);
}

function requireString(block: string, field: string): string throws Error {
  const value = fieldLine(block, field);
  const m = /^"([^"]+)"/.exec(value);
  if (m === null)
    throw new Error(`missing string field '${field}' in DEBUG_LAYOUTS`);
  return m[1]!;
}

function requireNumber(block: string, field: string): usize throws Error {
  const value = fieldLine(block, field);
  const m = /^(\d+)/.exec(value);
  if (m === null)
    throw new Error(`missing numeric field '${field}' in DEBUG_LAYOUTS`);
  return Number(m[1]!)! as usize;
}

function requireStringArray(
  block: string,
  field: string,
): string[] throws Error {
  const value = fieldLine(block, field);
  const m = /^\[([^\]]*)\]/.exec(value);
  if (m === null)
    throw new Error(`missing array field '${field}' in DEBUG_LAYOUTS`);
  let out: string[] = [];
  for (const item of m[1]!.matchAll(/"([^"]+)"/g)) out.push(item[1]!);
  if (out.length === 0)
    throw new Error(`empty array field '${field}' in DEBUG_LAYOUTS`);
  return out;
}

function parseDebugLayouts(
  debuginfoSource: string,
): ParsedLayouts throws Error {
  const m =
    /export const DEBUG_LAYOUTS:\s*DebugLayouts\s*=\s*\{([\s\S]*?)\};/.exec(
      debuginfoSource,
    );
  if (m === null)
    throw new Error("could not find DEBUG_LAYOUTS in src/debuginfo.fsh");
  const block = m[1]!;
  return {
    category: requireString(block, "category"),
    module: requireString(block, "module"),
    longest: requireNumber(block, "longest"),
    stringParts: requireStringArray(block, "stringParts"),
    stringSmallTagMask: requireNumber(block, "stringSmallTagMask"),
    stringSmallLengthShift: requireNumber(block, "stringSmallLengthShift"),
    stringSmallLengthMask: requireNumber(block, "stringSmallLengthMask"),
    stringLengthOffset: requireNumber(block, "stringLengthOffset"),
    stringBytesOffset: requireNumber(block, "stringBytesOffset"),
    arrayParts: requireStringArray(block, "arrayParts"),
    unionParts: requireStringArray(block, "unionParts"),
  };
}

// Extracts the synthetic DWARF member names emitted by `debugType` in `src/emit.fsh` and verifies
// they match `DEBUG_LAYOUTS`.
function verifyEmitLayouts(
  emitSource: string,
  layouts: Ref<ParsedLayouts>,
): void throws Error {
  const start = emitSource.indexOf("export function debugType(");
  if (start < 0) throw new Error("could not find debugType in src/emit.fsh");
  const end = emitSource.indexOf("\nfunction debugMember(", start);
  const body = end < 0 ? emitSource.slice(start) : emitSource.slice(start, end);
  let found: string[] = [];
  for (const m of body.matchAll(/debugMember\(\s*"(\([^"]+\))"/g))
    found.push(m[1]!);
  let expected: string[] = [];
  for (const p of layouts.stringParts) expected.push(p);
  for (const p of layouts.arrayParts) expected.push(p);
  for (const p of layouts.unionParts) expected.push(p);
  if (found.join(",") !== expected.join(","))
    throw new Error(
      `src/emit.fsh debugType parts [${found.join(", ")}] do not match src/debuginfo.fsh DEBUG_LAYOUTS [${expected.join(", ")}]`,
    );
}

// Verifies `fsh_str`'s `length` and `bytes` field byte offsets in `src/runtime/prelude.c` against
// `DEBUG_LAYOUTS`.
function verifyStringStruct(
  preludeSource: string,
  layouts: Ref<ParsedLayouts>,
): void throws Error {
  const m = /typedef struct fsh_str \{([\s\S]*?)\} fsh_str;/.exec(
    preludeSource,
  );
  if (m === null)
    throw new Error(
      "could not find typedef struct fsh_str in src/runtime/prelude.c",
    );
  let offset: usize = 0;
  let lengthOffset: i64 = -1;
  let bytesOffset: i64 = -1;
  for (const raw of m[1]!.split("\n")) {
    const line = raw.trim();
    if (line === "" || line.startsWith("//") || line.endsWith("[];")) continue;
    const field = /([A-Za-z_]\w*)\s*;$/.exec(line);
    if (field === null) continue;
    const name = field[1]!;
    if (name === "length") lengthOffset = offset as i64;
    if (name === "bytes") bytesOffset = offset as i64;
    offset += 8;
  }
  if (lengthOffset !== (layouts.stringLengthOffset as i64))
    throw new Error(
      `fsh_str.length offset is ${lengthOffset}, expected ${layouts.stringLengthOffset}`,
    );
  if (bytesOffset !== (layouts.stringBytesOffset as i64))
    throw new Error(
      `fsh_str.bytes offset is ${bytesOffset}, expected ${layouts.stringBytesOffset}`,
    );
}

function pyList(items: Ref<string[]>): string {
  return `[${items.map((s) => JSON.stringify(s)).join(", ")}]`;
}

export function lldbSource(root: string): string throws Error | IoError {
  const debuginfo = readFileSync(join(root, "src", "debuginfo.fsh"), "utf8");
  const emit = readFileSync(join(root, "src", "emit.fsh"), "utf8");
  const prelude = readFileSync(
    join(root, "src", "runtime", "prelude.c"),
    "utf8",
  );
  const layouts = parseDebugLayouts(debuginfo);
  verifyEmitLayouts(emit, layouts);
  verifyStringStruct(prelude, layouts);

  const strPart = layouts.stringParts[0]!;
  const arrBuf = layouts.arrayParts[0]!;
  const arrLen = layouts.arrayParts[1]!;
  const unionTag = layouts.unionParts[0]!;
  const unionPayload = layouts.unionParts[1]!;
  const cat = layouts.category;
  const mod = layouts.module;

  const lines = [
    "# Generated by scripts/lldbgen.fsh from src/debuginfo.fsh; do not edit.",
    "# lldb's display rules for Fish values, loaded by `fishc debug` with `command script import`.",
    "# fishc's DWARF names the parts of a string, an array and a union as no Fish field can be named,",
    `# \`${strPart}\`, \`${arrBuf}\` and \`${unionTag}\` among them, and these rules recognize a type by those parts`,
    "# rather than by its name, which an alias changes.",
    "",
    "import json",
    "",
    "import lldb",
    "",
    "# The most bytes of a string and elements of an array shown.",
    `LONGEST = ${layouts.longest}`,
    "",
    "",
    "def _parts(t):",
    "    return [t.GetFieldAtIndex(i).GetName() for i in range(t.GetNumberOfFields())]",
    "",
    "",
    "def is_string(t, _dict):",
    `    return _parts(t) == ${pyList(layouts.stringParts)}`,
    "",
    "",
    "def is_array(t, _dict):",
    `    return _parts(t) == ${pyList(layouts.arrayParts)}`,
    "",
    "",
    "def is_union(t, _dict):",
    `    return _parts(t) == ${pyList(layouts.unionParts)}`,
    "",
    "",
    "def _part(valobj, name):",
    "    return valobj.GetNonSyntheticValue().GetChildMemberWithName(name)",
    "",
    "",
    "# A string is one word: a small string's length in bits 1 to 3 and its bytes in the upper seven,",
    `# with the low bit set; otherwise a block holding its length at ${layouts.stringLengthOffset} and a pointer to its bytes at ${layouts.stringBytesOffset}.`,
    "def string_summary(valobj, _dict):",
    `    word = _part(valobj, ${JSON.stringify(strPart)}).GetValueAsUnsigned(0)`,
    "    if word == 0:",
    "        return None",
    `    if word & ${layouts.stringSmallTagMask}:`,
    `        data = bytes((word >> (8 * (i + 1))) & 0xFF for i in range((word >> ${layouts.stringSmallLengthShift}) & ${layouts.stringSmallLengthMask}))`,
    "        cut = False",
    "    else:",
    "        process = valobj.GetProcess()",
    "        error = lldb.SBError()",
    `        length = process.ReadUnsignedFromMemory(word + ${layouts.stringLengthOffset}, 8, error)`,
    "        if error.Fail():",
    "            return None",
    `        at = process.ReadPointerFromMemory(word + ${layouts.stringBytesOffset}, error)`,
    "        cut = length > LONGEST",
    '        data = process.ReadMemory(at, min(length, LONGEST), error) if length > 0 else b""',
    "        if error.Fail():",
    "            return None",
    '    return json.dumps(data.decode("utf-8", "replace"), ensure_ascii=False) + ("..." if cut else "")',
    "",
    "",
    "def _length(valobj):",
    `    return _part(valobj, ${JSON.stringify(arrLen)}).GetValueAsUnsigned(0)`,
    "",
    "",
    "def array_summary(valobj, _dict):",
    '    return "length=%d" % _length(valobj)',
    "",
    "",
    "class ArrayChildren:",
    "    def __init__(self, valobj, _dict):",
    "        self.valobj = valobj",
    "        self.update()",
    "",
    "    def update(self):",
    `        buffer = _part(self.valobj, ${JSON.stringify(arrBuf)})`,
    "        self.at = buffer.GetValueAsUnsigned(0)",
    "        self.element = buffer.GetType().GetPointeeType()",
    "        self.length = min(_length(self.valobj), LONGEST)",
    "        return False",
    "",
    "    def has_children(self):",
    "        return True",
    "",
    "    def num_children(self):",
    "        return self.length",
    "",
    "    def get_child_index(self, name):",
    "        try:",
    '            return int(name.strip("[]"))',
    "        except ValueError:",
    "            return -1",
    "",
    "    def get_child_at_index(self, i):",
    "        if i < 0 or i >= self.length:",
    "            return None",
    '        return self.valobj.CreateValueFromAddress("[%d]" % i, self.at + i * self.element.GetByteSize(), self.element)',
    "",
    "",
    "# The member a union holds: the payload's part its tag numbers, or what that points to, as a large",
    "# member of a recursive union is kept behind a pointer.",
    "def _held(valobj):",
    `    tag = _part(valobj, ${JSON.stringify(unionTag)}).GetValueAsUnsigned(0)`,
    `    held = _part(valobj, ${JSON.stringify(unionPayload)}).GetChildAtIndex(tag)`,
    "    return held.Dereference() if held.GetType().IsPointerType() else held",
    "",
    "",
    "# The held member's value or summary, or its type's name for one with neither, as `null` is.",
    "def union_summary(valobj, _dict):",
    "    held = _held(valobj)",
    "    if not held.IsValid():",
    "        return None",
    '    return held.GetSummary() or held.GetValue() or held.GetName().lstrip("*")',
    "",
    "",
    "class UnionChildren:",
    "    def __init__(self, valobj, _dict):",
    "        self.valobj = valobj",
    "        self.update()",
    "",
    "    def update(self):",
    "        self.held = _held(self.valobj)",
    "        return False",
    "",
    "    def has_children(self):",
    "        return self.num_children() > 0",
    "",
    "    # A string's one part is its word, which its summary already shows.",
    "    def num_children(self):",
    "        if not self.held.IsValid() or is_string(self.held.GetType(), None):",
    "            return 0",
    "        return self.held.GetNumChildren()",
    "",
    "    def get_child_index(self, name):",
    "        return self.held.GetIndexOfChildWithName(name)",
    "",
    "    def get_child_at_index(self, i):",
    "        return self.held.GetChildAtIndex(i)",
    "",
    "",
    "def __lldb_init_module(debugger, _dict):",
    "    for command in [",
    `        "type summary add -w ${cat} --recognizer-function -F ${mod}.string_summary ${mod}.is_string",`,
    `        "type summary add -w ${cat} -e --recognizer-function -F ${mod}.array_summary ${mod}.is_array",`,
    `        "type synthetic add -w ${cat} --recognizer-function -l ${mod}.ArrayChildren ${mod}.is_array",`,
    `        "type summary add -w ${cat} -e --recognizer-function -F ${mod}.union_summary ${mod}.is_union",`,
    `        "type synthetic add -w ${cat} --recognizer-function -l ${mod}.UnionChildren ${mod}.is_union",`,
    `        "type category enable ${cat}",`,
    "    ]:",
    "        debugger.HandleCommand(command)",
    "",
  ];
  return lines.join("\n");
}

function main(): void throws Error | IoError {
  const args = process.argv.slice(2);
  let check = false;
  for (const arg of args) {
    if (arg === "--check") check = true;
    else {
      console.error(`usage: fishc run scripts/lldbgen.fsh [-- --check]`);
      process.exit(1);
    }
  }
  const root = join(import.meta.dir, "..");
  const target = join(root, "src", "runtime", "fish_lldb.py");
  const generated = lldbSource(root);
  if (check) {
    const existing = readFileSync(target, "utf8");
    if (existing !== generated) {
      console.error(
        "src/runtime/fish_lldb.py is out of date; run 'fishc run scripts/lldbgen.fsh'",
      );
      process.exit(1);
    }
    return;
  }
  writeFileSync(target, generated);
}
