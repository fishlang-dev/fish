// Zod's schemas as Fish types, imported as "zod" or std:zod. A file importing `z` has each schema
// lowered while compiling to a `ZodType` of the type it describes (src/zod.fsh), so its checks are
// that type's, refinements included, and parsing is `JSON.parse` of that type.

export type ZodIssue = {
  code: string;
  path: (string | i64)[];
  message: string;
};

export type ZodFlattenedError = {
  formErrors: string[];
  fieldErrors: Record<string, string[]>;
};

export class ZodError extends Error {
  readonly issues: ZodIssue[];

  constructor(issues: ZodIssue[]) {
    super(JSON.stringify(issues));
    this.name = "ZodError";
    this.issues = issues;
  }

  flatten(): ZodFlattenedError {
    let formErrors: string[] = [];
    let fieldErrors: Record<string, string[]> = {};
    for (const issue of this.issues) {
      if (issue.path.length === 0) {
        formErrors.push(issue.message.clone());
      } else {
        const first: Ref<string | i64> = issue.path[0]!;
        const key = typeof first === "string" ? first.clone() : `${first}`;
        const prev = fieldErrors[key];
        if (prev !== undefined) {
          let next: string[] = [];
          for (const m of prev) next.push(m.clone());
          next.push(issue.message.clone());
          fieldErrors[key] = next;
        } else {
          fieldErrors[key] = [issue.message.clone()];
        }
      }
    }
    return { formErrors, fieldErrors };
  }
}

export type SafeParseSuccess<T> = {
  success: true;
  data: T;
};

export type SafeParseError = {
  success: false;
  error: ZodError;
};

export type SafeParseResult<T> = SafeParseSuccess<T> | SafeParseError;

export class ZodType<T> {
  parse(text: string): T throws JsonError {
    return JSON.parse<T>(text);
  }

  safeParse(value: Ref<Json>): SafeParseResult<T> {
    const text = JSON.stringify(value);
    try {
      return { success: true, data: JSON.parse<T>(text) };
    } catch (e) {
      return {
        success: false,
        error: new ZodError([zodIssueOf(e.message, value)]),
      };
    }
  }

  async safeParseAsync(value: Json): Promise<SafeParseResult<T>> {
    return this.safeParse(value);
  }
}

// `z.infer<typeof S>`: the type schema S reads.
export type ZodInfer<S> = S extends ZodType<infer T> ? T : never;

type JsonInfo = {
  kind: "string" | "number" | "array" | "other";
  strLen: i64;
  numVal: f64;
  arrLen: i64;
};

function zodIssueOf(raw: string, value: Ref<Json>): ZodIssue {
  if (raw.startsWith("missing field '")) {
    const sep = raw.lastIndexOf("' at $");
    if (sep >= 15) {
      const field = raw.slice(15, sep);
      const pathStr = raw.slice(sep + 5);
      let path = parseJsonPath(pathStr);
      path.push(field);
      return { code: "invalid_type", path, message: "Required" };
    }
  }
  if (raw.startsWith("expected ")) {
    const sep = raw.lastIndexOf(" at $");
    if (sep >= 9) {
      const what = raw.slice(9, sep);
      const pathStr = raw.slice(sep + 4);
      const path = parseJsonPath(pathStr);
      const info = inspectJsonAt(value, path, 0);
      const code = classifyExpected(what, info);
      const message = raw.slice(0, sep);
      return { code, path, message };
    }
  }
  if (raw.includes(" doesn't fit ")) {
    const sep = raw.lastIndexOf(" at $");
    if (sep > 0) {
      const pathStr = raw.slice(sep + 4);
      const path = parseJsonPath(pathStr);
      const message = raw.slice(0, sep);
      return { code: "invalid_type", path, message };
    }
  }
  return { code: "custom", path: [], message: raw };
}

function parseJsonPath(raw: string): (string | i64)[] {
  let out: (string | i64)[] = [];
  const s = raw.startsWith("$") ? raw.slice(1) : raw;
  let i: usize = 0;
  const n = s.length;
  while (i < n) {
    const ch = s.slice(i as i64, (i + 1) as i64);
    if (ch === ".") {
      i++;
      const start = i;
      while (i < n) {
        const c = s.slice(i as i64, (i + 1) as i64);
        if (c === "." || c === "[") break;
        i++;
      }
      if (i > start) out.push(s.slice(start as i64, i as i64));
    } else if (ch === "[") {
      i++;
      const start = i;
      while (i < n && s.slice(i as i64, (i + 1) as i64) !== "]") i++;
      const token = s.slice(start as i64, i as i64);
      if (i < n && s.slice(i as i64, (i + 1) as i64) === "]") i++;
      const idx = parseInt(token);
      if (idx !== null) out.push(idx);
      else out.push(token);
    } else {
      const start = i;
      while (i < n) {
        const c = s.slice(i as i64, (i + 1) as i64);
        if (c === "." || c === "[") break;
        i++;
      }
      if (i > start) out.push(s.slice(start as i64, i as i64));
    }
  }
  return out;
}

function inspectJsonAt(
  v: Ref<Json>,
  path: Ref<(string | i64)[]>,
  i: usize,
): JsonInfo {
  if (i === path.length) {
    if (typeof v === "string")
      return { kind: "string", strLen: v.length as i64, numVal: 0, arrLen: 0 };
    if (typeof v === "number") {
      const numVal: f64 = v;
      return { kind: "number", strLen: 0, numVal, arrLen: 0 };
    }
    if (Array.isArray(v))
      return { kind: "array", strLen: 0, numVal: 0, arrLen: v.length as i64 };
    return { kind: "other", strLen: 0, numVal: 0, arrLen: 0 };
  }
  const seg: Ref<string | i64> = path[i]!;
  if (typeof seg === "string") {
    if (v instanceof Map) {
      const child = v.get(seg);
      if (child !== undefined) return inspectJsonAt(child, path, i + 1);
    }
    return { kind: "other", strLen: 0, numVal: 0, arrLen: 0 };
  }
  if (Array.isArray(v) && seg >= 0 && (seg as usize) < v.length) {
    return inspectJsonAt(v[seg as usize]!, path, i + 1);
  }
  return { kind: "other", strLen: 0, numVal: 0, arrLen: 0 };
}

function classifyExpected(what: string, info: Ref<JsonInfo>): string {
  if (what.startsWith("a string of ")) {
    if (info.kind !== "string") return "invalid_type";
    if (what.startsWith("a string of at least ")) return "too_small";
    if (what.startsWith("a string of at most ")) return "too_big";
    const rest = what.slice(12);
    const toIdx = rest.indexOf(" to ");
    if (toIdx > 0) {
      const minVal = parseInt(rest.slice(0, toIdx));
      if (minVal !== null && info.strLen < minVal) return "too_small";
      return "too_big";
    }
    return "too_small";
  }
  if (what.startsWith("an integer from ") || what.startsWith("a number from ")) {
    if (info.kind !== "number") return "invalid_type";
    const prefixLen: i64 = what.startsWith("an integer from ") ? 16 : 14;
    const rest = what.slice(prefixLen);
    const toIdx = rest.indexOf(" to ");
    if (toIdx > 0) {
      const minVal = parseInt(rest.slice(0, toIdx));
      const maxVal = parseInt(rest.slice(toIdx + 4));
      if (minVal !== null && info.numVal < (minVal as f64)) return "too_small";
      if (maxVal !== null && info.numVal > (maxVal as f64)) return "too_big";
      return "invalid_type";
    }
    return "too_small";
  }
  if (what.startsWith("an array of ")) {
    if (info.kind !== "array") return "invalid_type";
    const size = parseInt(what.slice(12));
    if (size !== null && info.arrLen < size) return "too_small";
    return "too_big";
  }
  if (what.startsWith("one of ")) return "invalid_enum_value";
  if (what.includes(" | ")) {
    const parts = what.split(" | ");
    let nonNull: string[] = [];
    for (const p of parts) {
      const trimmed = p.trim();
      if (trimmed !== "null") nonNull.push(trimmed);
    }
    if (nonNull.length === 1) return classifyExpected(nonNull[0]!, info);
    let allStringLiterals = nonNull.length > 0;
    for (const p of nonNull) {
      if (!(p.startsWith("\"") && p.endsWith("\""))) {
        allStringLiterals = false;
        break;
      }
    }
    if (allStringLiterals) return "invalid_enum_value";
    return "invalid_union";
  }
  if (isLiteralExpectation(what)) return "invalid_literal";
  if (
    what === "string" ||
    what === "f64" ||
    what === "f32" ||
    what === "i64" ||
    what === "i32" ||
    what === "i16" ||
    what === "i8" ||
    what === "u64" ||
    what === "u32" ||
    what === "u16" ||
    what === "u8" ||
    what === "boolean" ||
    what === "null" ||
    what === "object" ||
    what === "array" ||
    what === "bigint"
  ) {
    return "invalid_type";
  }
  return "custom";
}

function isLiteralExpectation(what: string): boolean {
  if (what.length >= 2 && what.startsWith("\"") && what.endsWith("\""))
    return true;
  if (what === "true" || what === "false") return true;
  if (what.length > 0 && parseInt(what) !== null) return true;
  return false;
}
