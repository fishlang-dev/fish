
function ident(name: string): AstExpr {
  return { kind: "ident", name, start: 0, end: 0 };
}

// What a `lint function` finds: a warning's message, and the node it points at.
type AstLint = { message: string; at: Ast };
