// Guaranteed tail calls: a Fish call whose result a function returns at once, made `musttail`, so
// it runs in the caller's frame and a recursion through it never grows the stack.

const CALL =
  /^  (?:%[\w.]+ = )?call ([\w.]+) @"fsh\.[^"]*"\(([^()]*)\)(?:, !dbg !\d+)?$/;
const CALL_ANY =
  /^  (?:%[\w.]+ = )?call ([\w.]+) (?:@"fsh\.[^"]*"|%[\w.]+)\(([^()]*)\)(?:, !dbg !\d+)?$/;
const SCALAR = /^(i\d+|float|double)$/;
const TAIL_SCALAR = /^(i\d+|float|double|ptr)$/;
const ALLOCA_DEF = /^  (%[\w."]+) = alloca /;
const DERIVED_PTR = /^  (%[\w."]+) = (?:getelementptr |bitcast )/;
// The lines that unlink the function's frame from the runtime's list before it returns: three in
// an ordinary build, and four in a profiled build.
const UNLINK = [
  /^  %fsh\.link\d* = getelementptr \{ ptr, ptr, ptr \}, ptr %fsh\.site, i32 0, i32 2$/,
  /^  %fsh\.prev\d* = load ptr, ptr %fsh\.link\d*$/,
  /^  store ptr %fsh\.prev\d*, ptr @fsh_rt_frames$/,
];
const UNLINK_PROFILED = [
  /^  %fsh\.link\d* = getelementptr \{ ptr, ptr, ptr \}, ptr %fsh\.site, i32 0, i32 2$/,
  /^  %fsh\.prev\d* = load volatile ptr, ptr %fsh\.link\d*$/,
  /^  fence syncscope\("singlethread"\) seq_cst$/,
  /^  store atomic ptr %fsh\.prev\d*, ptr @fsh_rt_frames syncscope\("singlethread"\) monotonic, align 8$/,
];

// The types of a list of typed values, as `i64 %a, double 2.0`, or undefined when one isn't a
// scalar: a pointer may reach the caller's frame, which a tail call gives up.
export function scalarTypes(list: string): string[] | undefined {
  let types: string[] = [];
  if (list.trim() === "") return types;
  for (const part of list.split(", ")) {
    const type = part.split(" ")[0]!;
    if (!SCALAR.test(type)) return undefined;
    types.push(type);
  }
  return types;
}

function tailTypes(list: string, allowPtr: boolean): string[] | undefined {
  if (!allowPtr) return scalarTypes(list);
  let types: string[] = [];
  if (list.trim() === "") return types;
  for (const part of list.split(", ")) {
    const type = part.split(" ")[0]!;
    if (!TAIL_SCALAR.test(type)) return undefined;
    types.push(type);
  }
  return types;
}

function stackDerivedPtrs(
  allocas: Ref<string[]>,
  lines: Ref<string[]>,
): Set<string> {
  let stack = new Set<string>();
  for (const l of allocas) {
    const m = ALLOCA_DEF.exec(l);
    if (m !== null) stack.add(m[1]!);
  }
  for (const l of lines) {
    const m = ALLOCA_DEF.exec(l);
    if (m !== null) {
      stack.add(m[1]!);
      continue;
    }
    const d = DERIVED_PTR.exec(l);
    if (d !== null) {
      let derived = false;
      for (const s of stack) {
        if (l.includes(`ptr ${s}`)) {
          derived = true;
          break;
        }
      }
      if (derived) stack.add(d[1]!);
    }
  }
  return stack;
}

function passesStackPtr(list: string, stack: Ref<Set<string>>): boolean {
  if (stack.size === 0 || list.trim() === "") return false;
  for (const part of list.split(", ")) {
    const tokens = part.split(" ");
    if (tokens.length >= 2 && tokens[0]! === "ptr" && stack.has(tokens[1]!))
      return true;
  }
  return false;
}

function unlinks(lines: Ref<string[]>, at: usize): usize {
  if (
    at + 4 <= lines.length &&
    UNLINK_PROFILED[0]!.test(lines[at]!) &&
    UNLINK_PROFILED[1]!.test(lines[at + 1]!) &&
    UNLINK_PROFILED[2]!.test(lines[at + 2]!) &&
    UNLINK_PROFILED[3]!.test(lines[at + 3]!)
  )
    return 4;
  if (
    at + 3 <= lines.length &&
    UNLINK[0]!.test(lines[at]!) &&
    UNLINK[1]!.test(lines[at + 1]!) &&
    UNLINK[2]!.test(lines[at + 2]!)
  )
    return 3;
  return 0;
}

// `lines`, the body of a function taking `params` and giving `result`, with each Fish call whose
// result it returns at once made `musttail`. LLVM requires the callee's prototype to be the
// caller's, so only a call taking and giving matching scalar types qualifies; a call followed by
// anything but the frame's unlinking and the `ret`, such as a drop, stays an ordinary call.
export function tailCalls(
  lines: string[],
  params: Ref<string[]>,
  result: string,
): string[] {
  const empty: string[] = [];
  return rewriteTailCalls(lines, params, result, false, empty);
}

// Like `tailCalls`, also allowing indirect calls and non-stack pointer arguments for guaranteed
// `@musttail` dispatch and closure thunks.
export function threadedTailCalls(
  lines: string[],
  params: Ref<string[]>,
  result: string,
  allocas: Ref<string[]>,
): string[] {
  return rewriteTailCalls(lines, params, result, true, allocas);
}

function rewriteTailCalls(
  lines: string[],
  params: Ref<string[]>,
  result: string,
  allowPtr: boolean,
  allocas: Ref<string[]>,
): string[] {
  const own = tailTypes(params.join(", "), allowPtr);
  const resultOk =
    result === "void" ||
    (allowPtr ? TAIL_SCALAR.test(result) : SCALAR.test(result));
  if (own === undefined || !resultOk) return lines;
  const stack = allowPtr
    ? stackDerivedPtrs(allocas, lines)
    : new Set<string>();
  let out: string[] = [];
  let i: usize = 0;
  while (i < lines.length) {
    const line = lines[i]!;
    const m = allowPtr ? CALL_ANY.exec(line) : CALL.exec(line);
    if (m === null) {
      out.push(line);
      i++;
      continue;
    }
    const popped = unlinks(lines, i + 1);
    const at = i + 1 + popped;
    const returned =
      at < lines.length ? lines[at]!.replace(/, !dbg !\d+$/, "") : "";
    const value = line.startsWith("  call ")
      ? ""
      : line.slice(2, line.indexOf(" = "));
    const gives = m[1]!;
    const argList = m[2]!;
    const returns =
      value === ""
        ? gives === "void" && returned === "  ret void"
        : returned === `  ret ${gives} ${value}`;
    const taken = tailTypes(argList, allowPtr);
    if (
      !returns ||
      gives !== result ||
      taken === undefined ||
      taken.join(",") !== own.join(",") ||
      (allowPtr && passesStackPtr(argList, stack))
    ) {
      out.push(line);
      i++;
      continue;
    }
    if (popped > 0) for (let k: usize = i + 1; k < at; k++) out.push(lines[k]!);
    out.push(line.replace(" call ", " musttail call "));
    out.push(lines[at]!);
    i = at + 1;
  }
  return out;
}
