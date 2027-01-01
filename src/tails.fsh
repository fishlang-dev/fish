// Guaranteed tail calls: a Fish call whose result a function returns at once, made `musttail`, so
// it runs in the caller's frame and a recursion through it never grows the stack.

const CALL =
  /^  (?:%[\w.]+ = )?call ([\w.]+) @"fsh\.[^"]*"\(([^()]*)\)(?:, !dbg !\d+)?$/;
const CALL_ANY =
  /^  (?:%[\w.]+ = )?call ([\w.]+) (?:@"fsh\.[^"]*"|%[\w.]+)\(([^()]*)\)(?:, !dbg !\d+)?$/;
const SCALAR = /^(i\d+|float|double)$/;
const TAIL_SCALAR = /^(i\d+|float|double|ptr)$/;
const ALLOCA_DEF = /^  (%[\w."]+) = alloca /;
const DERIVED_PTR =
  /^  (%[\w."]+) = (?:getelementptr |bitcast |phi |select |inttoptr )/;
const LOAD_PTR = /^  (%[\w."]+) = load (?:volatile |atomic )?ptr, ptr (%[\w."]+)/;
const STORE_PTR = /^  store (?:volatile |atomic )?ptr (%[\w."]+), ptr (%[\w."]+)/;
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

function isRegChar(c: i64): boolean {
  return (
    (c >= 97 && c <= 122) ||
    (c >= 65 && c <= 90) ||
    (c >= 48 && c <= 57) ||
    c === 95 ||
    c === 46 ||
    c === 34
  );
}

function extractRegisters(text: string): string[] {
  let out: string[] = [];
  let i: usize = 0;
  while (i < text.length) {
    if (text.charCodeAt(i) === 37) {
      let j: usize = i + 1;
      while (j < text.length && isRegChar(text.charCodeAt(j) as i64)) j++;
      if (j > i + 1) out.push(text.slice(i as i64, j as i64));
      i = j;
    } else {
      i++;
    }
  }
  return out;
}

function stackDerivedPtrs(
  allocas: Ref<string[]>,
  lines: Ref<string[]>,
): Set<string> {
  let stack = new Set<string>();
  let allocaSlots = new Set<string>();
  let taintedSlots = new Set<string>();
  for (const l of allocas) {
    const m = ALLOCA_DEF.exec(l);
    if (m !== null) {
      stack.add(m[1]!);
      allocaSlots.add(m[1]!);
    }
  }
  for (const l of lines) {
    const m = ALLOCA_DEF.exec(l);
    if (m !== null) {
      stack.add(m[1]!);
      allocaSlots.add(m[1]!);
    }
  }
  // Iterate to a fixed point so phi/select/load/store chains across blocks are all tracked.
  let changed = true;
  while (changed) {
    changed = false;
    for (const l of lines) {
      const st = STORE_PTR.exec(l);
      if (st !== null) {
        const val = st[1]!;
        const dst = st[2]!;
        if (stack.has(val) && !taintedSlots.has(dst)) {
          taintedSlots.add(dst);
          changed = true;
        }
        continue;
      }
      const ld = LOAD_PTR.exec(l);
      if (ld !== null) {
        const res = ld[1]!;
        const src = ld[2]!;
        if (taintedSlots.has(src) && !stack.has(res)) {
          stack.add(res);
          changed = true;
        }
        continue;
      }
      const d = DERIVED_PTR.exec(l);
      if (d !== null) {
        const res = d[1]!;
        const eq = l.indexOf(" = ");
        const rhs = eq >= 0 ? l.slice(eq + 3) : l;
        const regs = extractRegisters(rhs);
        let derived = false;
        for (const r of regs) {
          if (stack.has(r)) {
            derived = true;
            if (allocaSlots.has(r) && !taintedSlots.has(r)) {
              taintedSlots.add(r);
              changed = true;
            }
          }
        }
        if (derived && !stack.has(res)) {
          stack.add(res);
          changed = true;
        }
        continue;
      }
      // If a non-load/store instruction (such as a call) takes an alloca slot as an operand,
      // conservatively taint that slot in case the callee writes a stack address into it.
      if (l.includes("call ")) {
        const regs = extractRegisters(l);
        for (const r of regs) {
          if (allocaSlots.has(r) && !taintedSlots.has(r)) {
            taintedSlots.add(r);
            changed = true;
          }
        }
      }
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

// Rewrites a direct-forwarding thunk body (no allocas, all `ptr` args are direct thunk params)
// to `musttail call` when prototypes match.
export function thunkTailCalls(
  lines: string[],
  params: Ref<string[]>,
  result: string,
): string[] {
  let paramNames = new Set<string>();
  for (const p of params) {
    const parts = p.trim().split(" ");
    if (parts.length >= 2) paramNames.add(parts[parts.length - 1]!);
  }
  const own = tailTypes(params.join(", "), true);
  const resultOk = result === "void" || TAIL_SCALAR.test(result);
  if (own === undefined || !resultOk) return lines;
  let out: string[] = [];
  let i: usize = 0;
  while (i < lines.length) {
    const line = lines[i]!;
    const m = CALL_ANY.exec(line);
    if (m === null) {
      out.push(line);
      i++;
      continue;
    }
    const at = i + 1;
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
    const taken = tailTypes(argList, true);
    let directParamsOnly = true;
    if (argList.trim() !== "") {
      for (const part of argList.split(", ")) {
        const tokens = part.trim().split(" ");
        if (
          tokens.length >= 2 &&
          tokens[0]! === "ptr" &&
          tokens[1]! !== "null" &&
          !paramNames.has(tokens[1]!)
        ) {
          directParamsOnly = false;
          break;
        }
      }
    }
    if (
      !returns ||
      gives !== result ||
      taken === undefined ||
      taken.join(",") !== own.join(",") ||
      !directParamsOnly
    ) {
      out.push(line);
      i++;
      continue;
    }
    out.push(line.replace(" call ", " musttail call "));
    out.push(lines[at]!);
    i = at + 1;
  }
  return out;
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
