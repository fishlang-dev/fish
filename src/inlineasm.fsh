// Validation and LLVM IR string escaping helpers for inline assembly (`asm(...)`).

// Validates an LLVM inline assembly constraint string.
// - `mode === "retOut"`: direct return output (`asm<T>(tpl, { out: "=r" })`), must start with `=`.
// - `mode === "out"`: target output (`out: [["=r", x]]` or `[["+r", x]]`), must start with `=` or `+`.
// - `mode === "in"`: input (`in: [["r", v]]`), must not start with `=`, `+` or `~`.
// Returns an error reason string if invalid, or `undefined` if valid.
export function validateAsmConstraint(
  raw: string,
  mode: string,
): string | undefined {
  if (raw.length === 0) return "constraint cannot be empty";
  let depth: i64 = 0;
  let braceLen: usize = 0;
  for (let i: usize = 0; i < raw.length; i++) {
    const ch = raw.charCodeAt(i);
    if (ch <= 32 || ch >= 127)
      return "constraint cannot contain whitespace or non-ASCII characters";
    if (ch === 44) return "constraint cannot contain ','";
    if (ch === 34 || ch === 92)
      return "constraint cannot contain quotes or backslashes";
    if (ch === 126) return "use the 'clobbers' option instead of '~' clobber syntax";
    if (ch === 123) {
      if (depth > 0) return "nested '{' in register constraint";
      depth = 1;
      braceLen = 0;
    } else if (ch === 125) {
      if (depth === 0) return "unmatched '}' in constraint";
      if (braceLen === 0) return "empty '{}' register constraint";
      depth = 0;
    } else if (depth > 0) {
      braceLen++;
    }
  }
  if (depth !== 0) return "unclosed '{' in register constraint";
  const first = raw.charCodeAt(0);
  if (mode === "retOut") {
    if (first !== 61)
      return "direct output constraint must start with '=' (for example '=r')";
    if (raw.length < 2) return "output constraint needs a register or memory class after '='";
    if (raw.charCodeAt(1) === 43) return "direct output cannot use '+'";
  } else if (mode === "out") {
    if (first !== 61 && first !== 43)
      return "output constraint must start with '=' or '+' (for example '=r' or '+r')";
    if (raw.length < 2)
      return "output constraint needs a register or memory class after '=' or '+'";
  } else {
    if (first === 61 || first === 43)
      return "input constraint cannot start with '=' or '+'";
  }
  return undefined;
}

// Validates a clobber name such as `"memory"`, `"cc"`, `"x0"`, `"rax"`.
export function validateAsmClobber(raw: string): boolean {
  if (raw.length === 0) return false;
  for (let i: usize = 0; i < raw.length; i++) {
    const ch = raw.charCodeAt(i);
    if (ch <= 32 || ch >= 127) return false;
    if (
      ch === 123 ||
      ch === 125 ||
      ch === 44 ||
      ch === 126 ||
      ch === 34 ||
      ch === 92
    )
      return false;
  }
  return true;
}

// Checks every `$N` and `${N...}` operand reference in an LLVM inline assembly template
// against `operandCount` (number of outputs plus explicit inputs). `$$` is an escaped `$`.
// Returns the first out-of-range operand index as a string, or `undefined` if all are valid.
export function validateAsmTemplate(
  template: string,
  operandCount: usize,
): string | undefined {
  let i: usize = 0;
  const len = template.length;
  while (i < len) {
    if (template.charCodeAt(i) !== 36) {
      i++;
      continue;
    }
    if (i + 1 >= len) break;
    const next = template.charCodeAt(i + 1);
    if (next === 36) {
      i += 2;
      continue;
    }
    let j: usize = i + 1;
    if (next === 123) {
      j = i + 2;
    }
    if (j < len) {
      const d0 = template.charCodeAt(j);
      if (d0 >= 48 && d0 <= 57) {
        let num: usize = 0;
        let k: usize = j;
        while (k < len) {
          const d = template.charCodeAt(k);
          if (d < 48 || d > 57) break;
          num = num * 10 + ((d - 48) as usize);
          k++;
          if (num >= operandCount) {
            while (
              k < len &&
              template.charCodeAt(k) >= 48 &&
              template.charCodeAt(k) <= 57
            )
              k++;
            return template.slice(j as i64, k as i64);
          }
        }
        i = k;
        continue;
      }
    }
    i++;
  }
  return undefined;
}

// Escapes a string for an LLVM IR double-quoted literal (used for asm template and constraints).
export function escapeLlvmAsmString(raw: string): string {
  const HEX = "0123456789ABCDEF";
  let out = "";
  for (let i: usize = 0; i < raw.length; i++) {
    const ch = raw.charCodeAt(i);
    if (ch === 92) out += "\\5C";
    else if (ch === 34) out += "\\22";
    else if (ch === 10) out += "\\0A";
    else if (ch === 13) out += "\\0D";
    else if (ch === 9) out += "\\09";
    else if (ch < 32 || ch >= 127) {
      const b = ch & 255;
      out += `\\${HEX.charAt(((b >> 4) & 15) as i64)}${HEX.charAt((b & 15) as i64)}`;
    } else {
      out += raw.charAt(i as i64);
    }
  }
  return out;
}
