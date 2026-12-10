// Project lints: a `lint function` runs over each top-level declaration while compiling, and what
// it gives is reported as warnings at the nodes it names, under the lint's name.
// case: lint_function_whole_declaration
// expect: 3
// warning: lint_function_whole_declaration.fsh:7:1: warning[noTodoNames]: 'todoLater' is named as unfinished work; finish it or rename it
lint function noTodoNames(input: AstStmt): AstLint[] {
  if (input.kind === "function" && input.name.startsWith("todo")) return [{ message: `'${input.name}' is named as unfinished work; finish it or rename it`, at: input.clone() }];
  return [];
}
function todoLater(): i64 { return 3; }
function main() {
  console.log(todoLater());
}
// case: lint_function_at_a_node
// expect: 6
// warning: lint_function_at_a_node.fsh:15:16: warning[shortParams]: name the parameter 'n' for what it holds
lint function shortParams(input: AstStmt): AstLint[] {
  let found: AstLint[] = [];
  if (input.kind !== "function") return found;
  for (const p of input.params) {
    const pattern = p.pattern.clone();
    if (pattern.kind === "ident" && pattern.name.length < 2) {
      const message = `name the parameter '${pattern.name}' for what it holds`;
      found.push({ message, at: pattern });
    }
  }
  return found;
}
function twice(n: i64): i64 { return n * 2; }
function main() {
  console.log(twice(3));
}
// case: lint_function_extra_parameter
// error: a lint takes the declaration it reads and nothing else
lint function bad(input: AstStmt, limit: i64): AstLint[] {
  return [];
}
function main() {}
// case: lint_function_not_a_decorator
// error: 'checked' isn't a macro
lint function checked(input: AstStmt): AstLint[] {
  return [];
}
@checked function f() {}
function main() {}
