
function ident(name: string): AstExpr {
  return { kind: "ident", name, start: 0, end: 0 };
}
