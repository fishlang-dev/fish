import { catalogued, type CompileError } from "./diag.fsh";
import type { Expr, Span, Stmt, TypeNode } from "./parser.fsh";

// The forms that parse but have no meaning yet, and the errors that reject them.

// The message rejecting each expression form, by its key.
export const EXPRESSION_FORMS: Record<
  Exclude<
    Expr["kind"],
    | "int"
    | "bigint"
    | "satisfies"
    | "matches"
    | "matchesPattern"
    | "bool"
    | "string"
    | "ident"
    | "member"
    | "call"
    | "unary"
    | "binary"
    | "assign"
    | "update"
    | "conditional"
    | "object"
    | "this"
    | "new"
    | "arrow"
    | "float"
    | "as"
    | "null"
    | "nonNull"
    | "throw"
    | "template"
    | "array"
    | "match"
    | "pipe"
    | "yield"
    | "unsafe"
    | "regex"
    | "destructure"
    | "assertion"
  >,
  string
> = {
  super: "unsupported.superExpressions",
  spread: "unsupported.spreadElements",
  function: "unsupported.functionExpressions",
  class: "unsupported.classExpressions",
  privateName: "unsupported.privateNames",
  index: "unsupported.indexedAccessExpressions",
  instantiation: "unsupported.instantiationExpressions",
  meta: "unsupported.metaProperties",
  import: "unsupported.dynamicImports",
  topic: "unsupported.topicReferences",
  comptime: "unsupported.comptimeExpressions",
  sequence: "unsupported.commaExpressionsUsedAsValues",
  tagged: "unsupported.taggedTemplates",
};

// The message rejecting each type form, by its key.
export function typeForm(kind: string): string | undefined {
  if (kind === "tuple") return "unsupported.tupleTypes";
  if (kind === "intersection") return "unsupported.intersectionTypes";
  if (kind === "predicate") return "unsupported.typePredicates";
  if (kind === "import") return "unsupported.importTypes";
  return undefined;
}

// The members of `import.meta` fixed while compiling, each file's own.
export const IMPORT_META_MEMBERS = [
  "path",
  "file",
  "dir",
  "url",
  "main",
  "dirname",
  "filename",
];

// Declarations that parse but have no meaning yet, wherever they appear.
export function unsupportedDeclaration(s: Ref<Stmt>): CompileError | undefined {
  switch (s.kind) {
    case "typeAlias":
      return unsupported("unsupported.localTypeAliases", s);
    case "interface":
      return unsupported("unsupported.localInterfaces", s);
    case "class":
      return unsupported(
        s.decorators.length > 0
          ? "unsupported.decorators"
          : "unsupported.localClasses",
        s,
      );
    case "enum":
      return unsupported("unsupported.localEnums", s);
    case "namespace":
      return unsupported("unsupported.namespaces", s);
    case "declare":
      return unsupported("unsupported.ambientDeclarations", s);
    case "import":
    case "importEquals":
      return unsupported("unsupported.imports", s);
    case "export":
    case "exportDefault":
    case "exportNamed":
    case "exportAll":
    case "exportAssign":
    case "exportAsNamespace":
      return unsupported("unsupported.exports", s);
  }
  return undefined;
}

// The E0801 refusal of a form with no meaning yet: the catalog's `key`, `<what> are not supported
// yet` as a whole message, with `args`.
export function unsupported<S extends Span>(
  key: string,
  at: Ref<S>,
  args: string[] = [],
): CompileError {
  return catalogued("E0801", key, args, at.start, at.end);
}
