// Stable compiler API types for reading Fish programs: source spans, AST nodes,
// checked types, declared symbols, diagnostics, and full program views.

// A source range with both byte offsets and 1-based line/column coordinates.
export type Span = {
  file: string;
  start: usize;
  end: usize;
  line: usize;
  column: usize;
  endLine: usize;
  endColumn: usize;
};

// A stable projection of a parsed AST node (statement, declaration, or member).
// `kind` matches the parser's AST node kinds in the generated `Ast` declarations.
export type AstNode = {
  kind: string;
  name?: string;
  exported: boolean;
  span: Span;
  doc?: string;
  children: AstNode[];
};

// A parsed Fish module's AST, with top-level statements, declarations, and the
// generated `Ast` type schema string.
export type ProgramAst = {
  file: string;
  statements: AstNode[];
  declarations: AstNode[];
  schema: string;
};

// A field on an object, class, or interface type.
export type TypeField = {
  name: string;
  type: TypeInfo;
  optional: boolean;
  readonly: boolean;
};

// A named parameter in a function type.
export type TypeParamInfo = {
  name: string;
  type: TypeInfo;
};

// Stable tagged union describing any Fish type, projected from the compiler's type system.
// Every variant carries `display`, formatted by the compiler's type printer.
export type TypeInfo =
  | { kind: "primitive"; name: string; display: string }
  | { kind: "literal"; value: string; display: string }
  | {
      kind: "class";
      name: string;
      typeArgs: TypeInfo[];
      fields: TypeField[];
      display: string;
    }
  | {
      kind: "interface";
      name: string;
      typeArgs: TypeInfo[];
      fields: TypeField[];
      display: string;
    }
  | { kind: "object"; fields: TypeField[]; display: string }
  | { kind: "union"; members: TypeInfo[]; name?: string; display: string }
  | {
      kind: "function";
      params: TypeParamInfo[];
      returns: TypeInfo;
      throws?: TypeInfo;
      display: string;
    }
  | {
      kind: "generic";
      name: string;
      bound?: TypeInfo;
      concrete?: TypeInfo;
      display: string;
    }
  | { kind: "array"; element: TypeInfo; display: string }
  | { kind: "tuple"; elements: TypeInfo[]; display: string }
  | {
      kind: "map";
      key: TypeInfo;
      value: TypeInfo;
      isSet: boolean;
      display: string;
    }
  | { kind: "ref"; target: TypeInfo; mutable: boolean; display: string }
  | { kind: "promise"; value: TypeInfo; throws?: TypeInfo; display: string }
  | { kind: "enum"; name: string; member?: string; display: string }
  | { kind: "unknown"; name?: string; display: string };

export type Type = TypeInfo;

export type SymbolKind =
  | "function"
  | "class"
  | "interface"
  | "type"
  | "enum"
  | "variable"
  | "param"
  | "field"
  | "method";

// A declared symbol in a Fish program, with its resolved type and source span.
export type Symbol = {
  name: string;
  kind: SymbolKind;
  exported: boolean;
  type: TypeInfo;
  span: Span;
  doc?: string;
  parent?: string;
};

export type DiagnosticSeverity = "error" | "warning";

// A secondary location attached to a diagnostic.
export type DiagnosticNote = {
  message: string;
  span: Span;
};

// A compiler error or warning with its error code, severity, message, span, and notes.
export type Diagnostic = {
  code: string;
  severity: DiagnosticSeverity;
  message: string;
  span: Span;
  notes: DiagnosticNote[];
};

// Complete inspection view of a Fish source file or module.
export type ProgramView = {
  file: string;
  ast: ProgramAst;
  symbols: Symbol[];
  types: TypeInfo[];
  diagnostics: Diagnostic[];
  ok: boolean;
};
