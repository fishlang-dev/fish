// The URL Pattern Standard's URLPattern, for the pathname and hostname components. Fish has no
// regex at run time, so a pattern's parts are matched by backtracking, trying them in the order the
// standard's generated regular expression would.

type URLPatternInit = { pathname?: string; hostname?: string };
type URLPatternComponentResult = {
  input: string;
  groups: Record<string, string>;
};
type URLPatternResult = {
  pathname: URLPatternComponentResult;
  hostname: URLPatternComponentResult;
};

// kind is "fixed" text, a "segment" wildcard, which never crosses the component's delimiter, or a
// "full" wildcard; modifier is "", "?", "*" or "+".
type __urlPatternPart = {
  kind: string;
  value: string;
  name: string;
  prefix: string;
  suffix: string;
  modifier: string;
};
type __urlPatternToken = { kind: string; value: string };

function __urlPatternNameChar(c: string, first: boolean): boolean {
  if (
    (c >= "a" && c <= "z") ||
    (c >= "A" && c <= "Z") ||
    c === "_" ||
    c === "$"
  )
    return true;
  if (c >= "0" && c <= "9") return !first;
  return c.charCodeAt(0) >= 128;
}

function __urlPatternTokens(
  pattern: string,
): __urlPatternToken[] throws TypeError {
  let tokens: __urlPatternToken[] = [];
  let i = 0;
  while (i < (pattern.length as i64)) {
    const c = pattern.charAt(i);
    if (c === "*") tokens.push({ kind: "asterisk", value: c });
    else if (c === "?" || c === "+")
      tokens.push({ kind: "modifier", value: c });
    else if (c === "{") tokens.push({ kind: "open", value: c });
    else if (c === "}") tokens.push({ kind: "close", value: c });
    else if (c === "\\") {
      if (i + 1 >= (pattern.length as i64))
        throw new TypeError(
          `Invalid URLPattern '${pattern}': a '\\' ends the pattern`,
        );
      i++;
      tokens.push({ kind: "escaped", value: pattern.charAt(i) });
    } else if (c === ":") {
      let j = i + 1;
      while (
        j < (pattern.length as i64) &&
        __urlPatternNameChar(pattern.charAt(j), j === i + 1)
      )
        j++;
      if (j === i + 1)
        throw new TypeError(
          `Invalid URLPattern '${pattern}': ':' at ${i} has no name`,
        );
      tokens.push({ kind: "name", value: pattern.slice(i + 1, j) });
      i = j;
      continue;
    } else if (c === "(") {
      throw new TypeError(
        `Invalid URLPattern '${pattern}': regular expression groups are not supported, since Fish has no regex at run time`,
      );
    } else tokens.push({ kind: "char", value: c });
    i++;
  }
  tokens.push({ kind: "end", value: "" });
  return tokens;
}

function __urlPatternModifier(t: Ref<__urlPatternToken>): string {
  return t.kind === "modifier" || t.kind === "asterisk" ? t.value.clone() : "";
}

// Adds a part as the standard's parser does, giving the fixed text still pending after it.
function __urlPatternAdd(
  parts: Mut<__urlPatternPart[]>,
  pattern: string,
  pending: string,
  prefix: string,
  name: string,
  wild: boolean,
  suffix: string,
  modifier: string,
): string throws TypeError {
  if (name.length === 0 && !wild && modifier.length === 0)
    return pending + prefix;
  if (pending.length > 0)
    parts.push({
      kind: "fixed",
      value: pending,
      name: "",
      prefix: "",
      suffix: "",
      modifier: "",
    });
  if (name.length === 0 && !wild) {
    if (prefix.length > 0)
      parts.push({
        kind: "fixed",
        value: prefix,
        name: "",
        prefix: "",
        suffix: "",
        modifier,
      });
    return "";
  }
  // An unnamed wildcard is named by its place among the unnamed ones, which no written name can be.
  let given = name;
  if (given.length === 0) {
    let n = 0;
    for (const p of parts)
      if (
        p.kind !== "fixed" &&
        p.name.charAt(0) >= "0" &&
        p.name.charAt(0) <= "9"
      )
        n++;
    given = String(n);
  }
  for (const p of parts)
    if (p.kind !== "fixed" && p.name === given)
      throw new TypeError(
        `Invalid URLPattern '${pattern}': the name '${given}' is used twice`,
      );
  parts.push({
    kind: wild ? "full" : "segment",
    value: "",
    name: given,
    prefix,
    suffix,
    modifier,
  });
  return "";
}

// A component's pattern as parts. A prefix of `prefixChar` before a name or wildcard joins it, so a
// modifier applies to both: in a pathname, '/:id?' matches '' as well as '/7'.
function __urlPatternParse(
  pattern: string,
  prefixChar: string,
): __urlPatternPart[] throws TypeError {
  const tokens = __urlPatternTokens(pattern);
  let parts: __urlPatternPart[] = [];
  let pending = "";
  let i: usize = 0;
  while (true) {
    const kind = tokens[i].kind.clone();
    let j = i;
    let prefix = "";
    if (kind === "char") {
      prefix = tokens[j].value.clone();
      j++;
    }
    const name = tokens[j].kind === "name" ? tokens[j].value.clone() : "";
    if (name.length > 0) j++;
    const wild = name.length === 0 && tokens[j].kind === "asterisk";
    if (wild) j++;
    if (name.length > 0 || wild) {
      if (prefix !== prefixChar) {
        pending += prefix;
        prefix = "";
      }
      const modifier = __urlPatternModifier(tokens[j]);
      if (modifier.length > 0) j++;
      pending = __urlPatternAdd(
        parts,
        pattern,
        pending,
        prefix,
        name,
        wild,
        "",
        modifier,
      );
      i = j;
    } else if (kind === "char" || kind === "escaped") {
      pending += tokens[i].value;
      i++;
    } else if (kind === "open") {
      j = i + 1;
      let groupPrefix = "";
      while (tokens[j].kind === "char" || tokens[j].kind === "escaped") {
        groupPrefix += tokens[j].value;
        j++;
      }
      const groupName =
        tokens[j].kind === "name" ? tokens[j].value.clone() : "";
      if (groupName.length > 0) j++;
      const groupWild = groupName.length === 0 && tokens[j].kind === "asterisk";
      if (groupWild) j++;
      let suffix = "";
      while (tokens[j].kind === "char" || tokens[j].kind === "escaped") {
        suffix += tokens[j].value;
        j++;
      }
      if (tokens[j].kind !== "close")
        throw new TypeError(
          `Invalid URLPattern '${pattern}': a '{' has no matching '}'`,
        );
      j++;
      const modifier = __urlPatternModifier(tokens[j]);
      if (modifier.length > 0) j++;
      pending = __urlPatternAdd(
        parts,
        pattern,
        pending,
        groupPrefix,
        groupName,
        groupWild,
        suffix,
        modifier,
      );
      i = j;
    } else {
      if (kind !== "end")
        throw new TypeError(
          `Invalid URLPattern '${pattern}': unexpected '${tokens[i].value}'`,
        );
      if (pending.length > 0)
        parts.push({
          kind: "fixed",
          value: pending,
          name: "",
          prefix: "",
          suffix: "",
          modifier: "",
        });
      return parts;
    }
  }
}

function __urlPatternAt(s: Ref<string>, at: i64, text: Ref<string>): boolean {
  const end = at + (text.length as i64);
  return end <= (s.length as i64) && s.slice(at, end) === text;
}

// Where a part's value can end from `at`, in the order its expression tries them: a segment
// lazily, a full wildcard greedily.
function __urlPatternEnds(
  part: Ref<__urlPatternPart>,
  s: Ref<string>,
  at: i64,
  delimiter: string,
): i64[] {
  let out: i64[] = [];
  if (part.kind === "fixed") {
    if (__urlPatternAt(s, at, part.value))
      out.push(at + (part.value.length as i64));
  } else if (part.kind === "full") {
    let e = s.length as i64;
    while (e >= at) {
      out.push(e);
      e--;
    }
  } else {
    let e = at;
    while (e < (s.length as i64) && s.charAt(e) !== delimiter) {
      e++;
      out.push(e);
    }
  }
  return out;
}

// Whether parts[k..] match `s` from `pos` to its end, capturing each part's value in `caps`.
function __urlPatternMatch(
  parts: Ref<__urlPatternPart[]>,
  k: usize,
  s: Ref<string>,
  pos: i64,
  delimiter: string,
  caps: Mut<(string | null)[]>,
  failed: Mut<Set<i64>>,
): boolean {
  if (k === parts.length) return pos === (s.length as i64);
  const key = (k as i64) * ((s.length as i64) + 1) + pos;
  if (failed.has(key)) return false;
  const modifier = parts[k].modifier.clone();
  if (modifier === "?" || modifier === "*") {
    if (
      __urlPatternOnce(
        parts,
        k,
        s,
        pos,
        delimiter,
        caps,
        modifier === "*",
        failed,
      )
    )
      return true;
    caps[k] = null;
    if (__urlPatternMatch(parts, k + 1, s, pos, delimiter, caps, failed))
      return true;
    failed.add(key);
    return false;
  }
  if (
    __urlPatternOnce(
      parts,
      k,
      s,
      pos,
      delimiter,
      caps,
      modifier === "+",
      failed,
    )
  )
    return true;
  failed.add(key);
  return false;
}

function __urlPatternOnce(
  parts: Ref<__urlPatternPart[]>,
  k: usize,
  s: Ref<string>,
  pos: i64,
  delimiter: string,
  caps: Mut<(string | null)[]>,
  repeat: boolean,
  failed: Mut<Set<i64>>,
): boolean {
  if (!__urlPatternAt(s, pos, parts[k].prefix)) return false;
  const start = pos + (parts[k].prefix.length as i64);
  return __urlPatternValues(
    parts,
    k,
    s,
    start,
    start,
    delimiter,
    caps,
    repeat,
    failed,
  );
}

// One value of a repeated part: where it starts and can end, which end is being tried, and whether
// another value after that end has been.
type __urlPatternValue = {
  at: i64;
  ends: i64[];
  next: usize;
  followed: boolean;
};

// A repeated part's values are joined by its prefix and captured together, as '/:p+' captures
// 'a/b' from '/a/b'; another value is tried before the suffix, as a greedy repeat would.
function __urlPatternValues(
  parts: Ref<__urlPatternPart[]>,
  k: usize,
  s: Ref<string>,
  start: i64,
  at: i64,
  delimiter: string,
  caps: Mut<(string | null)[]>,
  repeat: boolean,
  failed: Mut<Set<i64>>,
): boolean {
  const prefix = parts[k].prefix.clone();
  const suffix = parts[k].suffix.clone();
  // The values tried so far, each following the one before it, kept here rather than in a call
  // each: an input can hold more of them than the stack.
  let visited = new Set<i64>();
  visited.add(at);
  let open: __urlPatternValue[] = [
    {
      at,
      ends: __urlPatternEnds(parts[k], s, at, delimiter),
      next: 0,
      followed: false,
    },
  ];
  while (open.length > 0) {
    const last = open.length - 1;
    if (open[last].next === open[last].ends.length) {
      open.pop();
      continue;
    }
    const end = open[last].ends[open[last].next];
    if (!open[last].followed) {
      open[last].followed = true;
      if (repeat && end > open[last].at && __urlPatternAt(s, end, prefix)) {
        const from = end + (prefix.length as i64);
        if (!visited.has(from)) {
          visited.add(from);
          open.push({
            at: from,
            ends: __urlPatternEnds(parts[k], s, from, delimiter),
            next: 0,
            followed: false,
          });
          continue;
        }
      }
    }
    open[last].followed = false;
    open[last].next++;
    if (__urlPatternAt(s, end, suffix)) {
      caps[k] = s.slice(start, end);
      if (
        __urlPatternMatch(
          parts,
          k + 1,
          s,
          end + (suffix.length as i64),
          delimiter,
          caps,
          failed,
        )
      )
        return true;
    }
  }
  return false;
}

function __urlPatternExec(
  parts: Ref<__urlPatternPart[]>,
  input: string,
  delimiter: string,
): URLPatternComponentResult | null {
  let caps: (string | null)[] = [];
  for (let k: usize = 0; k < parts.length; k++) caps.push(null);
  let failed = new Set<i64>();
  if (!__urlPatternMatch(parts, 0, input, 0, delimiter, caps, failed))
    return null;
  let groups: Record<string, string> = {};
  for (let k: usize = 0; k < parts.length; k++) {
    const value = caps[k];
    if (parts[k].kind !== "fixed" && value !== null)
      groups[parts[k].name] = value;
  }
  return { input, groups };
}

// A URL pattern over a URL's pathname and hostname; a component the init leaves out is '*'.
// Its other components, its constructor string form and regular expression groups are not
// supported yet.
class URLPattern {
  readonly pathname: string;
  readonly hostname: string;
  private pathnameParts: __urlPatternPart[];
  private hostnameParts: __urlPatternPart[];

  constructor(init: URLPatternInit) throws TypeError {
    const pathname = init.pathname ?? "*";
    const hostname = init.hostname ?? "*";
    const pathnameParts = __urlPatternParse(pathname, "/");
    const hostnameParts = __urlPatternParse(hostname, "");
    this.pathnameParts = pathnameParts;
    this.hostnameParts = hostnameParts;
    this.pathname = pathname;
    this.hostname = hostname;
  }

  test(input: string | URL | URLPatternInit, baseURL?: string): boolean {
    return this.exec(input, baseURL) !== null;
  }

  // A string is parsed as a URL, against baseURL, and one that isn't a URL matches nothing; an
  // init's missing components are ''.
  exec(
    input: string | URL | URLPatternInit,
    baseURL?: string,
  ): URLPatternResult | null {
    let pathname = "";
    let hostname = "";
    if (typeof input === "string") {
      const url =
        baseURL === null ? URL.parse(input) : URL.parse(input, baseURL);
      if (url === null) return null;
      pathname = url.pathname;
      hostname = url.hostname;
    } else if (input instanceof URL) {
      pathname = input.pathname;
      hostname = input.hostname;
    } else {
      pathname = input.pathname ?? "";
      hostname = input.hostname ?? "";
    }
    const p = __urlPatternExec(this.pathnameParts, pathname, "/");
    if (p === null) return null;
    const h = __urlPatternExec(this.hostnameParts, hostname, ".");
    if (h === null) return null;
    return { pathname: p, hostname: h };
  }
}
