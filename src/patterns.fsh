import { catalogued, type CompileError } from "./diag.fsh";
import { expression, primary } from "./expressions.fsh";
import { isToken } from "./lexer.fsh";
import {
  isReserved,
  NEST_OTHER,
  type Cursor,
  type Expr,
  type Pattern,
  type PatternProp,
} from "./parser.fsh";
import { propertyName, type } from "./types.fsh";
import { nextId } from "./ids.fsh";

// Destructuring patterns: binding patterns in declarations and parameters, and assignment
// patterns, which arrive as object or array literals and are converted once an `=` follows.

/** @throws {CompileError} */
export function bindingPattern(c: Mut<Cursor>): Pattern {
  if (c.at("{") || c.at("[")) {
    c.enter(NEST_OTHER);
    const p = c.at("{") ? objectPattern(c) : arrayPattern(c);
    c.depth -= NEST_OTHER;
    return p;
  }
  const name = c.ident();
  return {
    id: nextId(c.ids),
    kind: "ident",
    name: name.text,
    start: name.start,
    end: name.end,
  };
}

// A pattern inside another, which may carry a default.
/** @throws {CompileError} */
function nested(c: Mut<Cursor>): Pattern {
  const target = bindingPattern(c);
  if (!c.eat("=")) return target;
  const value = expression(c);
  return withDefault(c, target, value);
}

/** @throws {CompileError} */
function withDefault(c: Mut<Cursor>, target: Pattern, value: Expr): Pattern {
  const targetStart: usize = target.start;
  const valueEnd: usize = value.end;
  return {
    id: nextId(c.ids),
    kind: "default",
    target,
    value,
    start: targetStart,
    end: valueEnd,
  };
}

/** @throws {CompileError} */
function objectPattern(c: Mut<Cursor>): Pattern {
  const start = c.expect("{").start;
  let props: PatternProp[] = [];
  let rest: Pattern | undefined = undefined;
  while (!c.eat("}")) {
    if (c.eat("...")) {
      rest = bindingPattern(c);
    } else {
      const keyStart = c.token();
      const key = propertyName(c);
      let value: Pattern;
      if (c.eat(":")) {
        value = nested(c);
      } else {
        if (
          typeof key !== "string" ||
          keyStart.kind !== "ident" ||
          isReserved(key)
        )
          throw c.error("parser.expected", [":"]);
        const name: Pattern = {
          id: nextId(c.ids),
          kind: "ident",
          name: key,
          start: keyStart.start,
          end: keyStart.end,
        };
        if (c.eat("=")) {
          const fallback = expression(c);
          value = withDefault(c, name, fallback);
        } else {
          value = name;
        }
      }
      props.push({
        id: nextId(c.ids),
        key,
        value,
        start: keyStart.start,
        end: c.end(),
      });
    }
    if (!c.at("}")) c.expect(",");
  }
  return {
    id: nextId(c.ids),
    kind: "object",
    props,
    rest,
    start,
    end: c.end(),
  };
}

/** @throws {CompileError} */
function arrayPattern(c: Mut<Cursor>): Pattern {
  const start = c.expect("[").start;
  let elements: Extract<Pattern, { kind: "array" }>["elements"] = [];
  let rest: Pattern | undefined = undefined;
  while (!c.eat("]")) {
    if (c.eat(",")) {
      elements.push(undefined);
      continue;
    }
    if (c.eat("...")) rest = bindingPattern(c);
    else elements.push(nested(c));
    if (!c.at("]")) c.expect(",");
  }
  return {
    id: nextId(c.ids),
    kind: "array",
    elements,
    rest,
    start,
    end: c.end(),
  };
}

// The left side of `[a, b] = [b, a]` parses as an array literal; this reads it as the pattern
// it was. Member expressions are valid targets here, though not in a binding pattern.
/** @throws {CompileError} */
export function toPattern(c: Mut<Cursor>, e: Expr): Pattern {
  const span = { start: e.start, end: e.end };
  switch (e.kind) {
    case "ident":
      return { id: nextId(c.ids), kind: "ident", name: e.name, ...span };
    case "member":
    case "index":
      return { id: nextId(c.ids), kind: "expr", expr: e, ...span };
    case "assign":
      if (e.op === "=") {
        const target = toPattern(c, e.target);
        return withDefault(c, target, e.value);
      }
      break;
    case "array": {
      // Taken apart from the end, the literal being consumed: a spread last is the rest.
      let items = e.elements;
      let rest: Pattern | undefined = undefined;
      if (items.length > 0) {
        // A hole pops as undefined, the array being known not to be empty.
        const last = items.pop();
        if (last === undefined) items.push(undefined);
        else {
          const x = last;
          if (x.kind === "spread") rest = toPattern(c, x.value);
          else items.push(x);
        }
      }
      let elements: Extract<Pattern, { kind: "array" }>["elements"] = [];
      items.reverse();
      while (items.length > 0) {
        const x = items.pop();
        if (x === undefined) elements.push(undefined);
        else elements.push(toPattern(c, x!));
      }
      return { id: nextId(c.ids), kind: "array", elements, rest, ...span };
    }
    case "object": {
      let props: PatternProp[] = [];
      let rest: Pattern | undefined = undefined;
      let written = e.props;
      written.reverse();
      while (written.length > 0) {
        const p = written.pop()!;
        const at = { start: p.start, end: p.end };
        if (p.kind === "spread") rest = toPattern(c, p.value);
        else if (p.kind === "property") {
          const id = nextId(c.ids);
          const value = toPattern(c, p.value);
          props.push({ id, key: p.key, value, ...at });
        } else if (p.kind === "shorthand") {
          const name: Pattern = {
            id: nextId(c.ids),
            kind: "ident",
            name: p.name,
            start: p.start,
            end: p.start + p.name.length,
          };
          const id = nextId(c.ids);
          const value =
            p.default === undefined ? name : withDefault(c, name, p.default!);
          props.push({ id, key: p.name, value, ...at });
        } else
          throw catalogued("E0003", "parser.methodTarget", [], p.start, p.end);
      }
      return { id: nextId(c.ids), kind: "object", props, rest, ...span };
    }
  }
  throw catalogued(
    "E0003",
    "parser.destructuringTarget",
    [],
    span.start,
    span.end,
  );
}

// A pattern after `case` in a `match`: alternatives separated by `|`.
/** @throws {CompileError} */
export function matchPattern(c: Mut<Cursor>): Pattern {
  c.enter(NEST_OTHER);
  const p = matchPatternAt(c);
  c.depth -= NEST_OTHER;
  return p;
}

/** @throws {CompileError} */
function matchPatternAt(c: Mut<Cursor>): Pattern {
  const first = singlePattern(c);
  if (!c.at("|")) return first;
  const start = first.start;
  let patterns = [first];
  while (c.eat("|")) patterns.push(singlePattern(c));
  return { id: nextId(c.ids), kind: "or", patterns, start, end: c.end() };
}

// Object and array patterns here hold match patterns, so `{ status: 200 }` tests a field.
/** @throws {CompileError} */
function singlePattern(c: Mut<Cursor>): Pattern {
  const t = c.token();
  if (c.eat("(")) {
    const inner = matchPattern(c);
    c.expect(")");
    return inner;
  }
  if (c.at("{")) return matchObject(c);
  if (t.kind === "template" || t.kind === "templateHead")
    return templatePattern(c);
  if (c.at("/") || c.at("/=")) return regexPattern(c);
  if (c.at("[")) return matchArray(c);
  // The absent value, as `null` is, rather than a name to bind.
  if (c.at("undefined")) {
    const { start, end } = c.next();
    return {
      id: nextId(c.ids),
      kind: "literal",
      value: {
        id: nextId(c.ids),
        kind: "ident",
        name: "undefined",
        start,
        end,
      },
      start,
      end,
    };
  }
  const literal = literalValue(c);
  if (literal !== undefined) {
    const value = literal!;
    const valueStart: usize = value.start;
    const valueEnd: usize = value.end;
    if (!atRange(c))
      return {
        id: nextId(c.ids),
        kind: "literal",
        value,
        start: valueStart,
        end: valueEnd,
      };
    c.pos += 3;
    const high = literalValue(c);
    if (high === undefined) throw c.error("parser.rangeLiteral", []);
    const top: Expr = high!;
    return {
      id: nextId(c.ids),
      kind: "range",
      low: value,
      high: top,
      start: valueStart,
      end: c.end(),
    };
  }
  if (c.at("_") && !isToken(c.peek(1), ".") && !isToken(c.peek(1), "(")) {
    const wild: Pattern = {
      id: nextId(c.ids),
      kind: "wildcard",
      start: t.start,
      end: c.next().end,
    };
    return typed(c, wild);
  }
  let name = c.ident().text;
  let dotted = false;
  // Later segments may be reserved words, as in `Status.default`.
  while (c.eat(".")) {
    const segment = c.next();
    if (segment.kind !== "ident") throw c.error("parser.name", [], segment);
    name += "." + segment.text;
    dotted = true;
  }
  const args = c.eat("(") ? c.list((c) => matchPattern(c), ")") : undefined;
  if (args === undefined && !dotted) {
    const named: Pattern = {
      id: nextId(c.ids),
      kind: "ident",
      name,
      start: t.start,
      end: c.end(),
    };
    if (!c.eat("@")) return typed(c, named);
    const tested = singlePattern(c);
    const testedEnd: usize = tested.end;
    return {
      id: nextId(c.ids),
      kind: "at",
      target: named,
      pattern: tested,
      start: t.start,
      end: testedEnd,
    };
  }
  return {
    id: nextId(c.ids),
    kind: "variant",
    name,
    args,
    start: t.start,
    end: c.end(),
  };
}

// A name or `_` followed by `: T` tests for that type.
/** @throws {CompileError} */
function typed(c: Mut<Cursor>, target: Pattern): Pattern {
  if (!c.eat(":")) return target;
  const start: usize = target.start;
  const written = type(c);
  return {
    id: nextId(c.ids),
    kind: "typed",
    target,
    type: written,
    start,
    end: c.end(),
  };
}

// A template's holes are names or `_`, which are read here as the patterns they are.
/** @throws {CompileError} */
function templatePattern(c: Mut<Cursor>): Pattern {
  const e = primary(c);
  if (e.kind !== "template") throw c.error("parser.template", []);
  let holes: Pattern[] = [];
  for (const x of e.exprs) {
    if (x.kind !== "ident" || x.name === "undefined")
      throw catalogued("E0003", "parser.templateHoles", [], x.start, x.end);
    if (x.name === "_")
      holes.push({
        id: nextId(c.ids),
        kind: "wildcard",
        start: x.start,
        end: x.end,
      });
    else
      holes.push({
        id: nextId(c.ids),
        kind: "ident",
        name: x.name,
        start: x.start,
        end: x.end,
      });
  }
  return {
    id: nextId(c.ids),
    kind: "template",
    quasis: e.quasis.slice(),
    holes,
    start: e.start,
    end: e.end,
  };
}

// A regex literal, each named group a name the arm binds, spanning the name in the literal.
/** @throws {CompileError} */
function regexPattern(c: Mut<Cursor>): Pattern {
  const e = primary(c);
  if (e.kind !== "regex") throw c.error("parser.regex", []);
  let holes: Pattern[] = [];
  for (const [name, at] of groupNames(e.pattern)) {
    const start = e.start + 1 + (at as usize);
    holes.push({
      id: nextId(c.ids),
      kind: "ident",
      name,
      start,
      end: start + name.length,
    });
  }
  const start: usize = e.start;
  const end: usize = e.end;
  return { id: nextId(c.ids), kind: "regex", value: e, holes, start, end };
}

// Each name a `(?<name>` group gives in a regex's source, once, with where it starts. Escapes and
// character classes are stepped over, so `\(?<a>` and `[(?<a>]` name nothing.
export function groupNames(source: string): [string, i64][] {
  let out: [string, i64][] = [];
  let inClass = false;
  let i: usize = 0;
  while (i < source.length) {
    const ch = source[i]!;
    if (ch === "\\") i += 2;
    else if (inClass) {
      if (ch === "]") inClass = false;
      i++;
    } else if (ch === "[") {
      inClass = true;
      i++;
    } else if (
      source.startsWith("(?<", i as i64) &&
      source[i + 3] !== "=" &&
      source[i + 3] !== "!"
    ) {
      const from = (i + 3) as i64;
      const close = source.indexOf(">", from);
      if (close < 0) break;
      const name = source.slice(from, close);
      if (!out.some(([n]) => n === name)) out.push([name, from]);
      i = (close + 1) as usize;
    } else i++;
  }
  return out;
}

// A literal a pattern can test against: a string, number, bigint, boolean or null, or a negated
// number.
/** @throws {CompileError} */
function literalValue(c: Mut<Cursor>): Expr | undefined {
  const t = c.token();
  const numeric = (kind: string) => ["int", "float", "bigint"].includes(kind);
  if (
    t.kind === "string" ||
    numeric(t.kind) ||
    c.at("true") ||
    c.at("false") ||
    c.at("null")
  )
    return primary(c);
  if (!c.at("-") || !numeric(c.peek(1).kind)) return undefined;
  // Read as a prefix and an atom, never a postfix chain, so a range's `..=` stays its own.
  const minus = c.next();
  const operand = primary(c);
  const operandEnd: usize = operand.end;
  return {
    id: nextId(c.ids),
    kind: "unary",
    op: "-",
    operand,
    start: minus.start,
    end: operandEnd,
  };
}

// `..=`, which the lexer gives as `.`, `.` and `=` with nothing between them.
/** @throws {CompileError} */
function atRange(c: Mut<Cursor>): boolean {
  const a = c.token();
  const b = c.token(1);
  const e = c.token(2);
  return (
    isToken(a, ".") &&
    isToken(b, ".") &&
    isToken(e, "=") &&
    a.end === b.start &&
    b.end === e.start
  );
}

/** @throws {CompileError} */
function matchObject(c: Mut<Cursor>): Pattern {
  const start = c.expect("{").start;
  let props: PatternProp[] = [];
  let rest: Pattern | undefined = undefined;
  while (!c.eat("}")) {
    if (c.eat("...")) {
      rest = singlePattern(c);
    } else {
      const keyStart = c.token();
      const key = propertyName(c);
      let value: Pattern;
      if (c.eat(":")) {
        value = matchPattern(c);
      } else {
        if (
          typeof key !== "string" ||
          keyStart.kind !== "ident" ||
          isReserved(key) ||
          key === "undefined"
        )
          throw c.error("parser.expected", [":"]);
        value = {
          id: nextId(c.ids),
          kind: "ident",
          name: key,
          start: keyStart.start,
          end: keyStart.end,
        };
      }
      props.push({
        id: nextId(c.ids),
        key,
        value,
        start: keyStart.start,
        end: c.end(),
      });
    }
    if (!c.at("}")) c.expect(",");
  }
  return {
    id: nextId(c.ids),
    kind: "object",
    props,
    rest,
    start,
    end: c.end(),
  };
}

/** @throws {CompileError} */
function matchArray(c: Mut<Cursor>): Pattern {
  const start = c.expect("[").start;
  let elements: Extract<Pattern, { kind: "array" }>["elements"] = [];
  let rest: Pattern | undefined = undefined;
  while (!c.eat("]")) {
    if (c.eat(",")) {
      elements.push(undefined);
      continue;
    }
    if (c.eat("...")) rest = singlePattern(c);
    else elements.push(matchPattern(c));
    if (!c.at("]")) c.expect(",");
  }
  return {
    id: nextId(c.ids),
    kind: "array",
    elements,
    rest,
    start,
    end: c.end(),
  };
}
