// Compiler-side regex entry point: re-exports the pure regex parser and bytecode compiler
// from src/regex_core.fsh alongside AST constant-folding helpers.
import type { Expr } from "./parser.fsh";
import { regexEscape } from "./regex_core.fsh";

export {
  compile,
  complement,
  decodeRanges,
  DIGITS,
  encodeRanges,
  foldRanges,
  foldTable,
  intersect,
  normalize,
  OP,
  parsePattern,
  regexEscape,
  RegexSyntaxError,
  shownSource,
  SPACE,
  WORD,
  type Capture,
  type Ranges,
  type RegexNode,
  type RegexPattern,
  type RegexTables,
} from "./regex_core.fsh";

// The text an expression gives that is known while compiling: a string literal, a template of
// known parts, or `RegExp.escape` of known text.
export function knownText(e: Ref<Expr>): string | undefined {
  if (e.kind === "string") return e.value;
  if (e.kind === "template") {
    let out = e.quasis[0]!;
    for (let i = 0; i < e.exprs.length; i++) {
      const part = knownText(e.exprs[i]!);
      if (part === undefined) return undefined;
      out += part + e.quasis[i + 1]!;
    }
    return out;
  }
  if (
    e.kind === "call" &&
    !e.optional &&
    e.typeArgs.length === 0 &&
    e.args.length === 1 &&
    isRegexEscape(e.callee)
  ) {
    const text = knownText(e.args[0]!);
    return text === undefined ? undefined : regexEscape(text);
  }
  return undefined;
}

// `RegExp.escape`, as written; the caller knows whether the program's own `RegExp` hides it.
export function isRegexEscape(e: Ref<Expr>): boolean {
  return (
    e.kind === "member" &&
    !e.optional &&
    e.name === "escape" &&
    e.object.kind === "ident" &&
    e.object.name === "RegExp"
  );
}
