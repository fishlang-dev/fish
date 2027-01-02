import {
  catalogued,
  CompileError,
  compileErrors,
  foundInstead,
} from "./diag.fsh";
import { expression, sequence } from "./expressions.fsh";
import {
  docText,
  isToken,
  lexer,
  type Comment,
  type Lexer,
  type Token,
} from "./lexer.fsh";
import {
  atClass,
  atDeclarationKeyword,
  atUnion,
  classDeclaration,
  decoratorList,
  exportDeclaration,
  unionDeclaration,
} from "./declarations.fsh";
import { bindingPattern, toPattern } from "./patterns.fsh";
import {
  annotation,
  parameters,
  returnAnnotation,
  throwsClause,
  type,
  typeMembers,
  typeParameters,
  typeReference,
} from "./types.fsh";
import { nextId, type Id, type Ids } from "./ids.fsh";

export type Span = { start: usize; end: usize };

// `id` is not part of `Span`, so spreading a span never copies one.
export type { Id };

export type Expr = Span &
  Id &
  // Every integer form, in any base.
  (
    | { kind: "int"; value: bigint }
    // Has a fraction or an exponent.
    | { kind: "float"; value: f64 }
    | { kind: "bigint"; value: bigint }
    | { kind: "null" }
    | { kind: "this" }
    | { kind: "super" }
    | { kind: "regex"; pattern: string; flags: string }
    // Decoded text; `quasis` has one more entry than `exprs`, and `raw` holds each as written.
    | { kind: "template"; quasis: string[]; raw: string[]; exprs: Expr[] }
    | { kind: "tagged"; tag: Expr; typeArgs: TypeNode[]; template: Expr }
    | { kind: "bool"; value: boolean }
    | { kind: "string"; value: string }
    | { kind: "ident"; name: string }
    // Only as an array element, an argument, or inside an object literal.
    | { kind: "spread"; value: Expr }
    // A hole, as in `[a, , b]`, is undefined.
    | { kind: "array"; elements: (Expr | undefined)[] }
    | { kind: "object"; props: ObjectProp[] }
    | {
        kind: "function";
        name: string | undefined;
        async: boolean;
        generator: boolean;
        typeParams: TypeParam[];
        params: Param[];
        returnType: TypeNode | undefined;
        body: Stmt[];
      }
    // `body` is an expression, or the statements of a braced block.
    | {
        kind: "arrow";
        move: boolean;
        async: boolean;
        typeParams: TypeParam[];
        params: Param[];
        returnType: TypeNode | undefined;
        throws?: TypeNode;
        body: Expr | Stmt[];
      }
    // `optional` marks the link written `?.`; later links in the same chain short-circuit with it.
    | { kind: "member"; object: Expr; name: string; optional: boolean }
    | { kind: "index"; object: Expr; index: Expr; optional: boolean }
    | {
        kind: "call";
        callee: Expr;
        typeArgs: TypeNode[];
        args: Expr[];
        optional: boolean;
        implementation?: true;
        shown?: string;
      }
    // `args` is undefined for `new C` without parentheses.
    | {
        kind: "new";
        callee: Expr;
        typeArgs: TypeNode[];
        args: Expr[] | undefined;
      }
    // `f<T>` without a call.
    | { kind: "instantiation"; expr: Expr; typeArgs: TypeNode[] }
    | { kind: "meta"; name: "import.meta" | "new.target" }
    // `import(specifier, options?)`
    | { kind: "import"; args: Expr[] }
    // `narrows`, in an overload signature's body, is the signature's return type, which the
    // implementation's value is narrowed to.
    | {
        kind: "nonNull";
        expr: Expr;
        narrows?: TypeNode;
        reason?: string;
        redundant?: boolean;
      }
    // `throw` as an expression, which never gives a value.
    | { kind: "throw"; value: Expr }
    | (ClassNode & { kind: "class" })
    // `#x` on its own, which is only valid as the left side of `in`.
    | { kind: "privateName"; name: string }
    | { kind: "unary"; op: UnaryOp; operand: Expr }
    | { kind: "update"; op: "++" | "--"; prefix: boolean; operand: Expr }
    | { kind: "binary"; op: BinaryOp; left: Expr; right: Expr }
    | { kind: "conditional"; cond: Expr; then: Expr; else: Expr }
    | { kind: "assign"; op: AssignOp; target: Expr; value: Expr }
    // `value |> body`, where `body` refers to `value` as `%`.
    | { kind: "pipe"; value: Expr; body: Expr }
    | { kind: "topic" }
    | { kind: "match"; subject: Expr; arms: MatchArm[] }
    // `comptime expr`: evaluated while compiling.
    | { kind: "comptime"; expr: Expr }
    | { kind: "unsafe"; expr: Expr }
    // `[a, b] = [b, a]`: an assignment whose left side is a pattern.
    | { kind: "destructure"; pattern: Pattern; value: Expr }
    // `a, b`; only where a full expression is allowed, never as an argument or element.
    | { kind: "sequence"; exprs: Expr[] }
    | { kind: "yield"; value: Expr | undefined; delegate: boolean }
    // `as const` is an `as` whose type is a ref named "const".
    | { kind: "as" | "satisfies"; expr: Expr; type: TypeNode }
    // `s matches T`: whether the string is one of a template literal type's, narrowing it to T.
    | { kind: "matches"; expr: Expr; type: TypeNode }
    // `s matches { tag: "a", x }`: whether a match pattern matches, its names bound in the
    // consequent of the `if` it is the condition of.
    | { kind: "matchesPattern"; expr: Expr; pattern: Pattern }
    // `<T>x`
    | { kind: "assertion"; type: TypeNode; expr: Expr }
  );

export type TypeNode = Span &
  Id &
  // Keyword types are refs too; `name` is dotted for qualified names, e.g. "A.B".
  (
    | { kind: "ref"; name: string; args: TypeNode[] }
    // A string, number, bigint or bool literal, or `-` applied to a number or bigint.
    | { kind: "literal"; value: Expr }
    | { kind: "array"; element: TypeNode }
    | { kind: "tuple"; elements: TupleElement[] }
    | { kind: "object"; members: TypeMember[] }
    | {
        kind: "function";
        typeParams: TypeParam[];
        params: Param[];
        returns: TypeNode;
        throws?: TypeNode;
        construct: boolean;
        abstract: boolean;
      }
    | { kind: "union" | "intersection"; types: TypeNode[] }
    | { kind: "operator"; op: "keyof" | "readonly" | "unique"; type: TypeNode }
    | { kind: "indexed"; object: TypeNode; index: TypeNode }
    // `typeof x.y<T>`; target is a ref or import naming a value.
    | { kind: "query"; target: TypeNode }
    | {
        kind: "import";
        module: string;
        name: string | undefined;
        args: TypeNode[];
      }
    | {
        kind: "conditional";
        check: TypeNode;
        extends: TypeNode;
        then: TypeNode;
        else: TypeNode;
      }
    | { kind: "infer"; name: string; constraint: TypeNode | undefined }
    | { kind: "template"; quasis: string[]; types: TypeNode[] }
    | {
        kind: "mapped";
        name: string;
        constraint: TypeNode;
        as: TypeNode | undefined;
        type: TypeNode | undefined;
        readonly: "+" | "-" | undefined;
        optional: "+" | "-" | undefined;
      }
    // Only in return positions; name may be "this".
    | {
        kind: "predicate";
        asserts: boolean;
        name: string;
        type: TypeNode | undefined;
      }
  );

// `doc`, on a declaration or member, is the text of the last `/** ... */` comment written just
// before it, its markers and each line's leading `*` taken off, as TypeScript attaches JSDoc.
export type Stmt =
  | (Span &
      Id &
      (
        | { kind: "expr"; expr: Expr }
        | {
            kind: "let";
            keyword: "let" | "const" | "var" | "using" | "await using";
            declarations: Declarator[];
            threadLocal?: true;
            doc?: string;
          }
        | { kind: "return"; value: Expr | undefined; musttail?: true }
        | { kind: "if"; cond: Expr; then: Stmt[]; else: Stmt[] | undefined }
        | { kind: "while"; cond: Expr; body: Stmt[] }
        | { kind: "doWhile"; body: Stmt[]; cond: Expr }
        | {
            kind: "switch";
            discriminant: Expr;
            cases: SwitchCase[];
            jumpTable?: true;
          }
        | { kind: "labeled"; label: string; body: Stmt }
        | { kind: "break" | "continue"; label: string | undefined }
        | { kind: "throw"; value: Expr }
        // At least one of `handler` and `finalizer` is present; `catch {}` has no `param`.
        | {
            kind: "try";
            block: Stmt[];
            param: Pattern | undefined;
            paramType: TypeNode | undefined;
            handler: Stmt[] | undefined;
            finalizer: Stmt[] | undefined;
          }
        // `init` is a declaration or an expression.
        | {
            kind: "for";
            init: Stmt | undefined;
            test: Expr | undefined;
            update: Expr | undefined;
            body: Stmt[];
          }
        // `left` is a declaration without an initializer, or an assignment target.
        // `mutable`: `for (const x of mut xs)`, each element lent as a `Mut`.
        | {
            kind: "forIn" | "forOf";
            await: boolean;
            mutable?: true;
            left: Stmt | Pattern;
            right: Expr;
            body: Stmt[];
          }
        | { kind: "block"; body: Stmt[] }
        | { kind: "empty" }
        | { kind: "debugger" }
        // `derives`: what `@derive` gave it, which `===` and `JSON` read.
        | {
            kind: "enum";
            name: string;
            const: boolean;
            typeParams: TypeParam[];
            members: EnumMember[];
            decorators?: Expr[];
            derives?: string[];
            doc?: string;
          }
        // `name` is dotted (`A.B`), or the module string in `declare module "m"`, where `quoted` is
        // set; `global` marks `declare global`. `body` is undefined for `declare module "m";`.
        | {
            kind: "namespace";
            name: string;
            quoted: boolean;
            global: boolean;
            body: Stmt[] | undefined;
          }
        | { kind: "declare"; body: Stmt }
        | { kind: "comptime"; body: Stmt[] }
        | { kind: "unsafe"; body: Stmt[] }
        // `named` is undefined without braces; `attributes` is the object after `with`.
        | {
            kind: "import";
            typeOnly: boolean;
            defer: boolean;
            default: string | undefined;
            namespace: string | undefined;
            named: Specifier[] | undefined;
            module: string;
            attributes: Expr | undefined;
          }
        // `import x = require("m")` sets `require`; `import x = A.B` sets `entity`.
        | {
            kind: "importEquals";
            typeOnly: boolean;
            name: string;
            require: string | undefined;
            entity: string | undefined;
          }
        // `export` before a declaration.
        | { kind: "export"; body: Stmt }
        // Exactly one is set: a function, class or interface declaration, or an expression. They
        // are kept apart because a function or class could otherwise be either.
        | {
            kind: "exportDefault";
            declaration: Stmt | undefined;
            value: Expr | undefined;
          }
        | {
            kind: "exportNamed";
            typeOnly: boolean;
            specifiers: Specifier[];
            module: string | undefined;
          }
        | {
            kind: "exportAll";
            typeOnly: boolean;
            alias: string | undefined;
            module: string;
          }
        // `export = value`
        | { kind: "exportAssign"; value: Expr }
        | { kind: "exportAsNamespace"; name: string }
      ))
  | TypeAlias
  | Interface
  | Func
  | (ClassNode & { kind: "class" });

export type TupleElement = Span &
  Id & {
    name: string | undefined;
    optional: boolean;
    rest: boolean;
    type: TypeNode;
  };

// A string name covers identifier, string and number keys; an Expr is a computed `[key]`.
export type PropertyName = string | Expr;

export type TypeMember = Span &
  Id &
  (
    | {
        kind: "property";
        name: PropertyName;
        optional: boolean;
        readonly: boolean;
        type: TypeNode | undefined;
        doc?: string;
      }
    | {
        kind: "method";
        name: PropertyName;
        optional: boolean;
        typeParams: TypeParam[];
        params: Param[];
        returns: TypeNode | undefined;
        throws?: TypeNode;
        doc?: string;
        static?: true;
      }
    | {
        kind: "call" | "construct";
        typeParams: TypeParam[];
        params: Param[];
        returns: TypeNode | undefined;
      }
    | { kind: "index"; readonly: boolean; params: Param[]; type: TypeNode }
    | {
        kind: "get" | "set";
        name: PropertyName;
        params: Param[];
        returns: TypeNode | undefined;
      }
  );

export type ObjectProp = Span &
  Id &
  (
    | { kind: "property"; key: PropertyName; value: Expr }
    // A default, as in `{ a = 1 }`, is only valid once the literal turns out to be a pattern.
    | { kind: "shorthand"; name: string; default: Expr | undefined }
    | { kind: "spread"; value: Expr }
    | {
        kind: "method";
        key: PropertyName;
        async: boolean;
        generator: boolean;
        typeParams: TypeParam[];
        params: Param[];
        returnType: TypeNode | undefined;
        body: Stmt[];
      }
    | {
        kind: "get" | "set";
        key: PropertyName;
        params: Param[];
        returnType: TypeNode | undefined;
        body: Stmt[];
      }
  );

export type Modifier =
  | "public"
  | "private"
  | "protected"
  | "static"
  | "readonly"
  | "abstract"
  | "override"
  | "declare"
  | "accessor"
  | "async";

// How deep `Cursor.enter` lets nesting go, and what each kind of level costs. The costs follow the
// stack each level takes through every stage of a release fishc, whose compile runs on a 64 MiB
// worker stack: the deepest form of each construct allowed uses about half of it at most
// (parentheses and literals 206 deep, blocks and types 343, function bodies 128, callbacks 68).
// The checker and the tree walks step through an `else if` or a `?:` with small frames, so a chain
// costs less: 1050 `else if` branches and 2100 `?:` arms are allowed, where a release fishc
// overflows near 1470 and 2690. A dev-built fishc's frames are about three times larger, so it
// can still overflow below these.
const NESTING: usize = 2100;
export const NEST_EXPRESSION: usize = 4;
export const NEST_BINARY: usize = 2;
export const NEST_UNARY: usize = 4;
export const NEST_STATEMENT: usize = 6;
export const NEST_TYPE: usize = 6;
export const NEST_BODY: usize = 10;
export const NEST_OTHER: usize = 2;
export const NEST_ELSE_IF: usize = 2;
export const NEST_ARM: usize = 1;

const MODIFIERS: Modifier[] = [
  "public",
  "private",
  "protected",
  "static",
  "readonly",
  "abstract",
  "override",
  "declare",
  "accessor",
  "async",
];

export function isModifier(text: string): boolean {
  return MODIFIERS.some((m) => m === text);
}

// The modifier `text` is, which the caller has seen is one.
export function modifierOf(text: string): Modifier {
  return MODIFIERS.find((m) => m === text)!;
}

// `get` or `set`, from a token the caller has seen is one.
export function accessorOf(text: string): "get" | "set" {
  return text === "get" ? "get" : "set";
}

export type ClassNode = Span &
  Id & {
    // Undefined for an anonymous class expression or `export default class`.
    name: string | undefined;
    abstract: boolean;
    decorators: Expr[];
    typeParams: TypeParam[];
    // An instantiation expression when written with type arguments, as in `extends Base<T>`.
    extends: Expr | undefined;
    implements: TypeNode[];
    members: ClassMember[];
    // What `@derive` gave it, which `JSON` reads, and `C` from `@c`, which lays it out as a C struct.
    derives?: string[];
    doc?: string;
    // The marks the checker reads, as `marks` on a function says.
    marks?: Expr[];
  };

// A private name is a string starting with "#". A missing body is an overload signature.
export type ClassMember = Span &
  Id & {
    modifiers: Modifier[];
    decorators: Expr[];
    doc?: string;
    marks?: Expr[];
  } & (
    | {
        kind: "field";
        name: PropertyName;
        optional: boolean;
        definite: boolean;
        type: TypeNode | undefined;
        init: Expr | undefined;
      }
    | {
        kind: "method";
        name: PropertyName;
        optional: boolean;
        generator: boolean;
        typeParams: TypeParam[];
        params: Param[];
        returnType: TypeNode | undefined;
        throws?: TypeNode;
        body: Stmt[] | undefined;
        overloadNames?: string[];
        signature?: true;
      }
    | {
        kind: "constructor";
        params: Param[];
        throws?: TypeNode;
        body: Stmt[] | undefined;
      }
    | {
        kind: "get" | "set";
        name: PropertyName;
        params: Param[];
        returnType: TypeNode | undefined;
        throws?: TypeNode;
        body: Stmt[] | undefined;
      }
    | { kind: "index"; params: Param[]; type: TypeNode }
    | { kind: "staticBlock"; body: Stmt[] }
  );

// `this` is an identifier pattern named "this".
// `modifiers` make a constructor parameter a parameter property, as in `private readonly x`.
export type Param = Span &
  Id & {
    pattern: Pattern;
    type: TypeNode | undefined;
    optional: boolean;
    rest: boolean;
    default: Expr | undefined;
    modifiers: Modifier[];
    decorators: Expr[];
    comptime: boolean;
  };

export type Pattern = Span &
  Id &
  (
    | { kind: "ident"; name: string }
    | { kind: "object"; props: PatternProp[]; rest: Pattern | undefined }
    // A hole, as in `[, b]`, is undefined.
    | {
        kind: "array";
        elements: (Pattern | undefined)[];
        rest: Pattern | undefined;
      }
    // `target = value`: a default inside a pattern.
    | { kind: "default"; target: Pattern; value: Expr }
    // Only in assignment patterns: a target such as `obj.prop` or `list[0]`.
    | { kind: "expr"; expr: Expr }
    // The rest appear only in `match` patterns.
    | { kind: "wildcard" }
    // A string, number, bigint, boolean or null literal, or a negated number.
    | { kind: "literal"; value: Expr }
    // `low..=high`: an integer, or a one-character string, between two literals, both included.
    | { kind: "range"; low: Expr; high: Expr }
    // `` `get ${path}` ``: a string with these pieces around its holes, each hole a name binding
    // the text there, or `_`.
    | { kind: "template"; quasis: string[]; holes: Pattern[] }
    // `/^(?<user>\w+)@/`: a string the regex finds a match in, `holes` binding each named group by
    // its name, in the order the names first appear.
    | { kind: "regex"; value: Expr; holes: Pattern[] }
    // `n: i64` or `_: string`: the members of a union that are the written type, `target` binding
    // the value as that type.
    | { kind: "typed"; target: Pattern; type: TypeNode }
    // `code @ 400..=499`: `target`, a name, binds the whole value `pattern` tests.
    | { kind: "at"; target: Pattern; pattern: Pattern }
    // `Some(v)`, or a dotted name such as `ApiError.NotFound`; `args` is undefined without
    // parentheses. A bare name such as `None` stays an `ident`: binding or variant is the
    // checker's call.
    | { kind: "variant"; name: string; args: Pattern[] | undefined }
    // `P | Q`: either matches.
    | { kind: "or"; patterns: Pattern[] }
  );

// `body` reads like an arrow function's: an expression, or a block's statements.
export type MatchArm = Span &
  Id & {
    pattern: Pattern;
    guard: Expr | undefined;
    body: Expr | Extract<Stmt, { kind: "block" }>;
  };

// In `{ a }` the value is the identifier pattern `a`.
export type PatternProp = Span & Id & { key: PropertyName; value: Pattern };

// `name` may be a string, as in `import { "a-b" as ab }`.
export type Specifier = Span &
  Id & { name: string; alias: string | undefined; typeOnly: boolean };

export type EnumMember = Span &
  Id & {
    name: string;
    init: Expr | undefined;
    payload: TypeNode[] | undefined;
    doc?: string;
  };

// `default:` has no test.
export type SwitchCase = Span & Id & { test: Expr | undefined; body: Stmt[] };

export type Declarator = Span &
  Id & { target: Pattern; type: TypeNode | undefined; init: Expr | undefined };

export type TypeParam = Span &
  Id & {
    name: string;
    constraint: TypeNode | undefined;
    default: TypeNode | undefined;
    modifiers: ("const" | "in" | "out")[];
  };

// `decorators`, on these and on functions, are the macros applied to them.
// A package's type, declared in its `.d.ts`, sets `js`: an object type alias is then a JS handle.
export type TypeAlias = Span &
  Id & {
    kind: "typeAlias";
    name: string;
    typeParams: TypeParam[];
    type: TypeNode;
    decorators?: Expr[];
    js?: JsName;
    shown?: string;
    doc?: string;
  };

// A package's interface or class, from its `.d.ts`, sets `js`, its values JS handles; a class
// also has `jsClass`, its constructors' parameters and its statics.
export type Interface = Span &
  Id & {
    kind: "interface";
    name: string;
    typeParams: TypeParam[];
    extends: TypeNode[];
    members: TypeMember[];
    decorators?: Expr[];
    js?: JsName;
    jsClass?: { constructors: Param[][]; statics: TypeMember[] };
    // The declaration a package's interface was copied from, which every copy of it is typed by.
    jsSource?: Stmt;
    doc?: string;
  };

// What a package's declaration names: the package and the name it exports it by. A const is
// read as a value.
// `package` is the specifier's index among the program's, naming it in the bundle.
export type JsName = {
  module: string;
  package: usize;
  name: string;
  const?: true;
  // A function declared with several signatures: its other signatures, in the order declared.
  overloads?: Func[];
  // Where the declaration is, as `file:line:col`, which a debug build names when the JS doesn't
  // match it.
  declared?: string;
};

export type Func = Span &
  Id & {
    // `macro` marks `macro function`, a comptime function over syntax trees, and `lint function`
    // too, which `lint` marks as a rule run over every declaration rather than applied as a decorator.
    kind: "function";
    name: string;
    async: boolean;
    generator: boolean;
    macro: boolean;
    lint?: true;
    // Undefined for an overload signature or a `declare function`. `throws` is the error type.
    typeParams: TypeParam[];
    params: Param[];
    returnType: TypeNode | undefined;
    throws?: TypeNode;
    body: Stmt[] | undefined;
    decorators?: Expr[];
    // A package's function, or a const read as one, declared in its `.d.ts`.
    js?: JsName;
    overloadNames?: string[];
    signature?: true;
    // `@blocking`: a call holds its thread until it returns, which an async function shouldn't do.
    blocking?: true;
    // `@noPanic`: the checker proves its body can't panic.
    noPanic?: true;
    // The LLVM attributes `@inline`, `@inline("always")`, `@inline("never")` and `@cold` ask for:
    // `inlinehint`, `alwaysinline`, `noinline` and `cold`.
    hints?: string[];
    // `@probe` on a `declare function`: a call fires the USDT tracepoint of its name.
    probe?: true;
    // `@weak` on a `declare function` or top-level `function`: weak symbol linkage.
    weak?: true;
    // `@init` on a top-level `function`: runs before `main` in import-graph then source order.
    init?: true;
    // `@tailcall` on a `function`: uses the uniform tail-dispatch calling convention.
    tailcall?: true;
    doc?: string;
    // Decorators the checker reads rather than run as macros, as `@mustUse`, taken off `decorators`
    // when compiling; formatting keeps them where they are written.
    marks?: Expr[];
  };

export type BinaryOp =
  | "??"
  | "||"
  | "&&"
  | "|"
  | "^"
  | "&"
  | "==="
  | "!=="
  | "=="
  | "!="
  | "<"
  | "<="
  | ">"
  | ">="
  | "instanceof"
  | "in"
  | "<<"
  | ">>"
  | ">>>"
  | "+"
  | "-"
  | "*"
  | "/"
  | "%"
  | "**";

export type UnaryOp =
  "-" | "+" | "!" | "~" | "typeof" | "void" | "delete" | "await";

export type ArithmeticOp = "+" | "-" | "*" | "/" | "%";

export type AssignOp =
  | "="
  | "+="
  | "-="
  | "*="
  | "/="
  | "%="
  | "**="
  | "<<="
  | ">>="
  | ">>>="
  | "&="
  | "|="
  | "^="
  | "&&="
  | "||="
  | "??=";

// Whether `name` is reserved in strict-mode JavaScript, so never usable as a name. A switch, as a
// `Set` built at the top level can't be in Fish.
export function isReserved(name: string): boolean {
  switch (name) {
    case "break":
    case "case":
    case "catch":
    case "class":
    case "const":
    case "continue":
    case "debugger":
    case "default":
    case "delete":
    case "do":
    case "else":
    case "enum":
    case "export":
    case "extends":
    case "false":
    case "finally":
    case "for":
    case "function":
    case "if":
    case "import":
    case "in":
    case "instanceof":
    case "let":
    case "new":
    case "null":
    case "return":
    case "static":
    case "super":
    case "switch":
    case "this":
    case "throw":
    case "true":
    case "try":
    case "typeof":
    case "var":
    case "void":
    case "while":
    case "with":
    case "yield":
      return true;
  }
  return false;
}

// A grammar function, as the cursor's helpers take one.
/** @throws {CompileError} */
export type Parse<T> = (c: Mut<Cursor>) => T;

// How a token is named in an error.
// The catalog's message for `t`, as a parse error says it was found.
function described(t: Ref<Token>): string {
  if (t.kind === "eof") return "parser.endOfFile";
  if (t.kind === "string") return "parser.stringLiteral";
  return t.kind.startsWith("template")
    ? "parser.templateLiteral"
    : "parser.token";
}

// The parser's position in the token stream, shared by the grammar modules.
export class Cursor {
  lex: Lexer;
  // Every token lexed so far, in source order: once a whole program is parsed, all its tokens,
  // each `/` read as the parser decided. Lookahead and backtracking move `pos` within it.
  tokens: Token[];
  pos: usize;
  // False only directly inside a conditional type's `extends` clause, as in TypeScript.
  conditionalAllowed: boolean;
  // False only directly inside a `for` initializer, so `for (x in y)` isn't read as an
  // expression; any bracket, list or block allows `in` again, as in TypeScript.
  inAllowed: boolean;
  // Set while parsing the right side of `|>`, with whether it used the topic `%` so far.
  inPipe: boolean;
  topicUsed: boolean;
  src: string;
  // Whether JSDoc `@throws` tags declare what a function throws: when compiling, not when
  // formatting or linting, which keep the comment as written.
  docs: boolean;
  // Where each node's id comes from: a copy of the caller's counter, given back when parsing ends.
  ids: Ids;
  // How many expressions, types, patterns and statements enclose the cursor, bounded by `NESTING`.
  depth: usize;
  // Whether a statement that doesn't parse is kept in `errors` and skipped, so parsing goes on at
  // the next one. Off inside `attempt`, whose failures must throw to be tried another way.
  recovering: boolean;
  errors: CompileError[];
  // Set once nothing past the last error can be read as statements: the lexer can't read on, the
  // nesting bound was passed, or skipping a statement reached the end of the text. Recovery ends
  // there, and what follows would only be errors caused by the last.
  stuck: boolean;
  // Byte offsets where `arrowHead` already failed, avoiding exponential backtracking on nested
  // parenthesized expressions.
  notArrow: Set<usize>;

  constructor(
    src: string,
    ids: Ids,
    from: usize,
    docs: boolean,
    tsCompat: boolean = false,
  ) {
    this.lex = lexer(src, from, tsCompat);
    this.tokens = [];
    this.pos = 0;
    this.conditionalAllowed = true;
    this.inAllowed = true;
    this.inPipe = false;
    this.topicUsed = false;
    this.src = src;
    this.docs = docs;
    this.ids = ids;
    this.depth = 0;
    this.recovering = false;
    this.errors = [];
    this.stuck = false;
    this.notArrow = new Set();
  }

  // One level deeper, refused past `NESTING` so that a deeply nested file is a compile error rather
  // than a stack overflow. The caller steps back out by taking `cost` off `depth`.
  /** @throws {CompileError} */
  enter(this: Mut<this>, cost: usize): void {
    if (this.depth + cost > NESTING) {
      const t = this.peek();
      throw catalogued("E0001", "parser.nested", [], t.start, t.end);
    }
    this.depth += cost;
  }

  // The token `offset` places ahead of the current one. Never look past a `/` where an
  // expression starts: it may begin a regex, and lexing its body as tokens can fail.
  /** @throws {CompileError} */
  peek(this: Mut<this>, offset: usize = 0): Ref<Token> {
    while (
      this.tokens.length <= this.pos + offset &&
      (this.tokens.length === 0 ||
        this.tokens[this.tokens.length - 1]!.kind !== "eof")
    )
      this.tokens.push(this.lex.next());
    return this.tokens[Math.min(this.pos + offset, this.tokens.length - 1)]!;
  }

  // The text of the last `/** ... */` comment between the token before the current one and it:
  // the doc comment of a declaration or member starting here.
  /** @throws {CompileError} */
  doc(this: Mut<this>): string | undefined {
    const to = this.peek().start;
    const from = this.pos > 0 ? this.tokens[this.pos - 1]!.end : 0;
    for (
      let k = this.lex.comments.length;
      k > 0 && this.lex.comments[k - 1]!.end > from;
      k--
    ) {
      const m: Ref<Comment> = this.lex.comments[k - 1]!;
      if (m.end <= to && /^\/\*\*[^/]/.test(m.text)) return docText(m.text);
    }
    return undefined;
  }

  // A copy of the token `offset` places ahead, to keep while the cursor moves on.
  /** @throws {CompileError} */
  token(this: Mut<this>, offset: usize = 0): Token {
    return { ...this.peek(offset) };
  }

  /** @throws {CompileError} */
  next(this: Mut<this>): Token {
    const t = this.token();
    this.pos++;
    return t;
  }

  /** @throws {CompileError} */
  at(this: Mut<this>, text: string): boolean {
    return isToken(this.peek(), text);
  }

  // Whether the token is any of `texts`.
  /** @throws {CompileError} */
  atAny(this: Mut<this>, texts: string[]): boolean {
    const t = this.peek();
    return texts.some((text) => isToken(t, text));
  }

  // Consumes the token when it is `text`.
  /** @throws {CompileError} */
  eat(this: Mut<this>, text: string): boolean {
    if (!this.at(text)) return false;
    this.next();
    return true;
  }

  /** @throws {CompileError} */
  expect(this: Mut<this>, text: string): Token {
    if (!this.at(text)) throw this.error("parser.expected", [text]);
    return this.next();
  }

  // A name that isn't a reserved word.
  /** @throws {CompileError} */
  ident(this: Mut<this>): Token {
    if (this.peek().kind !== "ident") throw this.error("parser.identifier", []);
    if (isReserved(this.peek().text)) throw this.error("parser.name", []);
    return this.next();
  }

  /** @throws {CompileError} */
  error(
    this: Mut<this>,
    key: string,
    args: string[],
    t: Token | undefined = undefined,
  ): CompileError {
    const at = t === undefined ? this.token() : t!;
    // A template with an invalid escape is wrong first for that, wherever it was written.
    if (at.invalid !== undefined) return at.invalid;
    const found = described(at);
    return foundInstead(
      key,
      args,
      found,
      found === "parser.token" ? [at.text] : [],
      at.start,
      at.end,
    );
  }

  // Items up to and including `close`, separated by commas, with an optional trailing comma.
  /** @throws {CompileError} */
  list<T>(this: Mut<this>, item: Parse<T>, close: string): T[] {
    return allowingIn(this, true, (c) => {
      let items: T[] = [];
      while (!c.at(close)) {
        items.push(item(c));
        if (!c.at(close)) c.expect(",");
      }
      c.next();
      return items;
    });
  }

  // Where the last consumed token ended.
  end(): usize {
    return this.tokens[this.pos - 1]!.end;
  }

  // Runs `parse`; if it throws a CompileError, puts the cursor back and returns undefined.
  /** @throws {CompileError} */
  attempt<T>(this: Mut<this>, parse: Parse<T>): T | undefined {
    const pos = this.pos;
    const conditionalAllowed = this.conditionalAllowed;
    const inAllowed = this.inAllowed;
    const inPipe = this.inPipe;
    const topicUsed = this.topicUsed;
    const depth = this.depth;
    const recovering = this.recovering;
    this.recovering = false;
    try {
      const parsed = parse(this);
      this.recovering = recovering;
      return parsed;
    } catch (e) {
      this.recovering = recovering;
      if (!(e instanceof CompileError)) throw e;
      this.pos = pos;
      this.conditionalAllowed = conditionalAllowed;
      this.inAllowed = inAllowed;
      this.inPipe = inPipe;
      this.topicUsed = topicUsed;
      this.depth = depth;
      return undefined;
    }
  }

  // Takes the `/` or `/=` at the cursor as the start of a regular expression instead.
  /** @throws {CompileError} */
  regex(this: Mut<this>): Token {
    const slash = this.token();
    while (this.tokens.length > this.pos) this.tokens.pop();
    this.tokens.push(this.lex.regex(slash));
    return this.next();
  }

  // Takes what follows the last token, a tag's `>` or an expression's `}`, as a JSX element's
  // text, in place of whatever was scanned past it as tokens.
  /** @throws {CompileError} */
  jsxText(this: Mut<this>): Token {
    while (this.tokens.length > this.pos) this.tokens.pop();
    const after: Token = { ...this.tokens[this.pos - 1]! };
    this.tokens.push(this.lex.jsxText(after));
    return this.next();
  }

  // Takes what follows the last token, an attribute's `=`, as a JSX attribute's string when it is
  // one, in place of whatever was scanned past it as tokens.
  /** @throws {CompileError} */
  jsxAttribute(this: Mut<this>): Token | undefined {
    while (this.tokens.length > this.pos) this.tokens.pop();
    const after: Token = { ...this.tokens[this.pos - 1]! };
    const value = this.lex.jsxAttribute(after);
    if (value === undefined) return undefined;
    this.tokens.push(value);
    return this.next();
  }

  // Forgets what was scanned past the punctuator at the cursor, which a failed attempt at a JSX
  // element may have read as text, so it is scanned again as tokens.
  /** @throws {CompileError} */
  rescan(this: Mut<this>): void {
    const at = this.token();
    while (this.tokens.length > this.pos + 1) this.tokens.pop();
    this.lex.resume(at);
  }
}

function cursor(
  src: string,
  ids: Ref<Ids>,
  from: usize = 0,
  docs = false,
  tsCompat = false,
): Cursor {
  return new Cursor(src, { last: ids.last }, from, docs, tsCompat);
}

// Parses with the `in` operator allowed or not, restoring the outer setting after.
/** @throws {CompileError} */
export function allowingIn<T>(
  c: Mut<Cursor>,
  allowed: boolean,
  parse: Parse<T>,
): T {
  const outer = c.inAllowed;
  c.inAllowed = allowed;
  const result = parse(c);
  c.inAllowed = outer;
  return result;
}

// A program is a list of statements; which of them may appear at the top level is the
// checker's call. Its nodes' ids come from `ids`.
/** @throws {CompileError} */
export function parse(src: string, ids: Mut<Ids>, tsCompat = false): Stmt[] {
  return parseWithComments(src, ids, true, tsCompat).program;
}

// The statements written from `start` to `end` of `src`, their spans offsets into the whole text.
/** @throws {CompileError} */
export function parseRange(
  src: string,
  ids: Mut<Ids>,
  start: usize,
  end: usize,
): Stmt[] {
  let c = cursor(src.slice(0, end as i64), ids, start, true);
  try {
    let parsed = statements(c);
    throwErrors(c);
    return parsed;
  } finally {
    ids.last = c.ids.last;
  }
}

// The program, and the comments the lexer kept, for the formatter, and its tokens.
/** @throws {CompileError} */
export function parseWithComments(
  src: string,
  ids: Mut<Ids>,
  docs = false,
  tsCompat = false,
): { program: Stmt[]; comments: Comment[]; tokens: Token[] } {
  let c = cursor(src, ids, 0, docs, tsCompat);
  try {
    let program = statements(c);
    throwErrors(c);
    return { program, comments: c.lex.comments, tokens: c.tokens };
  } finally {
    ids.last = c.ids.last;
  }
}

// The statements that parse, and an error for each that doesn't, in source order: parsing goes
// on at the next statement after one that fails, so an editor sees every syntax error at once
// and the declarations around them still check.
/** @throws {CompileError} */
export function parseRecovering(
  src: string,
  ids: Mut<Ids>,
): { program: Stmt[]; errors: CompileError[] } {
  let c = cursor(src, ids, 0, true);
  let program = statements(c);
  ids.last = c.ids.last;
  let errors: CompileError[] = [];
  while (c.errors.length > 0) errors.push(c.errors.shift()!);
  return { program, errors };
}

// Every statement to the end of the text, recovering from those that don't parse.
/** @throws {CompileError} */
function statements(c: Mut<Cursor>): Stmt[] {
  c.recovering = true;
  let out: Stmt[] = [];
  while (!ended(c, undefined)) {
    const s = recovered(c);
    if (s !== undefined) out.push(s!);
  }
  return out;
}

// The errors recovery kept, thrown together; nothing when there are none.
/** @throws {CompileError} */
function throwErrors(c: Mut<Cursor>): void {
  if (c.errors.length === 1) throw c.errors.shift()!;
  if (c.errors.length > 1) throw compileErrors(c.errors.map((e) => e.clone()));
}

// Whether the statements before `close`, or before the end of the text, are all read. A token the
// lexer can't read ends them, since nothing after it can be found.
/** @throws {CompileError} */
function ended(c: Mut<Cursor>, close: string | undefined): boolean {
  if (c.stuck) return true;
  try {
    const t = c.peek();
    return t.kind === "eof" || (close !== undefined && isToken(t, close!));
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    keep(c, e);
    c.stuck = true;
    return true;
  }
}

// Keeps `e` among the cursor's errors, once: a lexer error is met again on each way past it.
function keep(c: Mut<Cursor>, e: CompileError): void {
  for (const x of c.errors)
    if (x.start === e.start && x.end === e.end && x.message === e.message)
      return;
  c.errors.push(e);
}

// The statement at the cursor, or none when it doesn't parse: its error is kept, and the cursor
// put where the next statement starts.
/** @throws {CompileError} */
function recovered(c: Mut<Cursor>): Stmt | undefined {
  const pos = c.pos;
  const conditionalAllowed = c.conditionalAllowed;
  const inAllowed = c.inAllowed;
  const inPipe = c.inPipe;
  const topicUsed = c.topicUsed;
  const depth = c.depth;
  try {
    return statement(c);
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    c.pos = pos;
    c.conditionalAllowed = conditionalAllowed;
    c.inAllowed = inAllowed;
    c.inPipe = inPipe;
    c.topicUsed = topicUsed;
    c.depth = depth;
    const at = e.start;
    // A lexer error leaves no token after it to resynchronize on, and past the nesting bound every
    // way on is as deep.
    const fatal = e.code === "E0002" || e.key === "parser.nested";
    keep(c, e);
    if (fatal) c.stuck = true;
    else skipStatement(c, at);
    return undefined;
  }
}

// The token at the cursor, or none once the lexer can't read on. What a skipped statement holds
// may not lex as tokens, as a regex's or JSX text's body, so its error isn't kept.
/** @throws {CompileError} */
function peeked(c: Mut<Cursor>): Token | undefined {
  if (c.stuck) return undefined;
  try {
    return c.token();
  } catch (e) {
    if (!(e instanceof CompileError)) throw e;
    c.stuck = true;
    return undefined;
  }
}

// Moves past a statement that failed with an error at `at`, to where the next one starts: past the
// error, the first token on a new line or after a `;`, outside any brackets the statement opened,
// or the `}` closing the block it is in. A `}` closes what the statement opened back to its `{`, so
// an unclosed `(` doesn't carry the skip out of the block. It always moves at least one token.
/** @throws {CompileError} */
function skipStatement(c: Mut<Cursor>, at: usize): void {
  let open: string[] = [];
  let first = true;
  while (true) {
    const t = peeked(c);
    if (t === undefined) return;
    if (t!.kind === "eof") {
      c.stuck = true;
      return;
    }
    const past = t!.start >= at;
    const closing = isToken(t!, "}");
    if (
      !first &&
      ((closing && !open.includes("{")) ||
        (open.length === 0 && past && t!.newlineBefore))
    )
      return;
    first = false;
    c.next();
    if (isToken(t!, "(") || isToken(t!, "[") || isToken(t!, "{"))
      open.push(t!.text);
    else if (closing) {
      while (open.length > 0 && open.pop()! !== "{") {}
    } else if (isToken(t!, ")") || isToken(t!, "]")) {
      if (
        open.length > 0 &&
        open[open.length - 1]! === (isToken(t!, ")") ? "(" : "[")
      )
        open.pop();
    } else if (isToken(t!, ";") && open.length === 0 && past) return;
  }
}

// One expression filling the whole text, as a quote's is.
/** @throws {CompileError} */
export function parseExpression(src: string, ids: Mut<Ids>): Expr {
  let c = cursor(src, ids);
  try {
    const e = expression(c);
    if (c.peek().kind !== "eof") throw c.error("parser.expressionEnd", []);
    return e;
  } finally {
    ids.last = c.ids.last;
  }
}

// One type filling the whole text.
/** @throws {CompileError} */
export function parseType(src: string, ids: Mut<Ids>): TypeNode {
  let c = cursor(src, ids);
  try {
    const t = type(c);
    if (c.peek().kind !== "eof") throw c.error("parser.typeEnd", []);
    return t;
  } finally {
    ids.last = c.ids.last;
  }
}

// Words a declaration may start with before its keyword, all of which its JSDoc comes before.
const LEADING = ["export", "default", "declare", "macro", "lint"];

// Whether the token at `i` is a word starting the declaration after it, rather than a property
// name as in `a.default`.
function leading(c: Mut<Cursor>, i: usize): boolean {
  const t: Ref<Token> = c.tokens[i]!;
  const member =
    i > 0 &&
    (isToken(c.tokens[i - 1]!, ".") || isToken(c.tokens[i - 1]!, "?."));
  return t.kind === "ident" && LEADING.includes(t.text) && !member;
}

// Adds the members of a union, nested ones included, to `into`, as a written `A | B | C` has them.
function addMembers(t: TypeNode, into: Mut<TypeNode[]>): void {
  if (t.kind !== "union") {
    into.push(t);
    return;
  }
  let types = t.types;
  types.reverse();
  while (types.length > 0) addMembers(types.pop()!, into);
}

// The `throws` type a declaration's JSDoc gives it: the types its `@throws {E}` tags name, as a
// union when there are several, when it has no `throws` clause written; the written clause
// stands otherwise, and must agree. `at` is where the declaration starts, and its JSDoc is the
// `/** ... */` comments between it and the token before.
/** @throws {CompileError} */
export function documentedThrows(
  c: Mut<Cursor>,
  at: usize,
  written: Ref<TypeNode | undefined>,
): TypeNode | undefined {
  if (!c.docs) return undefined;
  let i = c.pos - 1;
  while (i > 0 && c.tokens[i]!.start > at) i--;
  while (i > 0 && leading(c, i - 1)) i--;
  const from = i > 0 ? c.tokens[i - 1]!.end : 0;
  const to = c.tokens[i]!.start;
  const src = c.src;
  let jsdoc: Comment[] = [];
  for (
    let k = c.lex.comments.length;
    k > 0 && c.lex.comments[k - 1]!.end > from;
    k--
  ) {
    const m: Ref<Comment> = c.lex.comments[k - 1]!;
    if (m.end <= to && /^\/\*\*[^/]/.test(m.text)) jsdoc.unshift({ ...m });
  }
  let types: TypeNode[] = [];
  for (const m of jsdoc) thrownTypes(src, c.ids, m, types);
  if (types.length === 0) return undefined;
  let shown = "";
  for (const t of types)
    shown +=
      (shown === "" ? "" : " | ") + src.slice(t.start as i64, t.end as i64);
  const [start, end] = [types[0]!.start, types[types.length - 1]!.end];
  let doc: TypeNode;
  if (types.length === 1) doc = types.pop()!;
  else {
    let flat: TypeNode[] = [];
    types.reverse();
    while (types.length > 0) addMembers(types.pop()!, flat);
    doc = { id: nextId(c.ids), kind: "union", types: flat, start, end };
  }
  if (written === undefined) return doc;
  if (shape(src, doc) !== shape(src, written!)) {
    throw catalogued(
      "E0602",
      "parser.throwsDoc",
      [shown, src.slice(written!.start as i64, written!.end as i64)],
      doc.start,
      doc.end,
    );
  }
  return undefined;
}

// `e`, an arrow given the `throws` type its declaration's JSDoc names, as `documentedThrows`
// reads it; any other expression as it is.
/** @throws {CompileError} */
export function documentedArrow(c: Mut<Cursor>, at: usize, e: Expr): Expr {
  let arrow = e;
  if (arrow.kind === "arrow") {
    const doc = documentedThrows(c, at, arrow.throws);
    if (doc !== undefined) arrow.throws = doc;
  }
  return arrow;
}

// What a type says, as text, its ids and spans left out, so two types read the same exactly when
// they are the same type. A union is its members as a set, so neither their order nor a repeat
// makes a difference. Expressions and patterns inside a type are their tokens as written.
/** @throws {CompileError} */
function shape(src: string, t: Ref<TypeNode>): string {
  switch (t.kind) {
    case "ref":
      return `ref ${t.name}<${shapes(src, t.args)}>`;
    case "literal":
      return `literal ${exprShape(src, t.value)}`;
    case "array":
      return `array ${shape(src, t.element)}`;
    case "tuple": {
      let out = "tuple [";
      for (const e of t.elements)
        out += `${orEmpty(e.name)} ${e.optional} ${e.rest} ${shape(src, e.type)}, `;
      return out + "]";
    }
    case "object": {
      let out = "object {";
      for (const m of t.members) out += memberShape(src, m) + "; ";
      return out + "}";
    }
    case "function":
      return `function ${t.construct} ${t.abstract} <${typeParamShapes(src, t.typeParams)}>(${paramShapes(src, t.params)}) ${shape(src, t.returns)} throws ${optionalShape(src, t.throws)}`;
    case "union": {
      let flat: string[] = [];
      unionShapes(src, t, flat);
      let unique = [...new Set(flat)];
      unique.sort();
      return `union ${unique.join(" | ")}`;
    }
    case "intersection":
      return `intersection ${shapes(src, t.types)}`;
    case "operator":
      return `operator ${t.op} ${shape(src, t.type)}`;
    case "indexed":
      return `indexed ${shape(src, t.object)}[${shape(src, t.index)}]`;
    case "query":
      return `query ${shape(src, t.target)}`;
    case "import":
      return `import ${JSON.stringify(t.module)} ${orEmpty(t.name)}<${shapes(src, t.args)}>`;
    case "conditional":
      return `conditional ${shape(src, t.check)} extends ${shape(src, t.extends)} ? ${shape(src, t.then)} : ${shape(src, t.else)}`;
    case "infer":
      return `infer ${t.name} ${optionalShape(src, t.constraint)}`;
    case "template":
      return `template ${JSON.stringify(t.quasis)} ${shapes(src, t.types)}`;
    case "mapped":
      return `mapped ${t.name} ${shape(src, t.constraint)} ${optionalShape(src, t.as)} ${optionalShape(src, t.type)} ${orEmpty(t.readonly)} ${orEmpty(t.optional)}`;
    case "predicate":
      return `predicate ${t.asserts} ${t.name} ${optionalShape(src, t.type)}`;
  }
}

function orEmpty(s: string | undefined): string {
  return s === undefined ? "" : s;
}

// The shapes of a union's members, nested unions' included, added to `into`.
/** @throws {CompileError} */
function unionShapes(src: string, t: Ref<TypeNode>, into: Mut<string[]>): void {
  if (t.kind !== "union") {
    into.push(shape(src, t));
    return;
  }
  for (const m of t.types) unionShapes(src, m, into);
}

/** @throws {CompileError} */
function shapes(src: string, types: Ref<TypeNode[]>): string {
  let out = "";
  for (const t of types) out += shape(src, t) + ", ";
  return out;
}

/** @throws {CompileError} */
function optionalShape(src: string, t: Ref<TypeNode | undefined>): string {
  return t === undefined ? "" : shape(src, t!);
}

/** @throws {CompileError} */
function typeParamShapes(src: string, params: Ref<TypeParam[]>): string {
  let out = "";
  for (const p of params)
    out += `${p.modifiers.join(" ")} ${p.name} ${optionalShape(src, p.constraint)} ${optionalShape(src, p.default)}, `;
  return out;
}

/** @throws {CompileError} */
function paramShapes(src: string, params: Ref<Param[]>): string {
  let out = "";
  for (const p of params) {
    let decorators = "";
    for (const d of p.decorators) decorators += exprShape(src, d) + " ";
    const fallback = p.default === undefined ? "" : exprShape(src, p.default!);
    out += `${decorators}${p.modifiers.join(" ")} ${p.comptime} ${p.rest} ${tokenShape(src, p.pattern.start, p.pattern.end)} ${p.optional} ${optionalShape(src, p.type)} ${fallback}, `;
  }
  return out;
}

/** @throws {CompileError} */
function nameShape(src: string, name: Ref<PropertyName>): string {
  return typeof name === "string"
    ? JSON.stringify(name)
    : `[${exprShape(src, name)}]`;
}

/** @throws {CompileError} */
function memberShape(src: string, m: Ref<TypeMember>): string {
  switch (m.kind) {
    case "property":
      return `property ${nameShape(src, m.name)} ${m.optional} ${m.readonly} ${optionalShape(src, m.type)}`;
    case "method":
      return `${m.static === true ? "static " : ""}method ${nameShape(src, m.name)} ${m.optional} <${typeParamShapes(src, m.typeParams)}>(${paramShapes(src, m.params)}) ${optionalShape(src, m.returns)} throws ${optionalShape(src, m.throws)}`;
    case "call":
    case "construct":
      return `${m.kind} <${typeParamShapes(src, m.typeParams)}>(${paramShapes(src, m.params)}) ${optionalShape(src, m.returns)}`;
    case "index":
      return `index ${m.readonly} (${paramShapes(src, m.params)}) ${shape(src, m.type)}`;
    case "get":
    case "set":
      return `${m.kind} ${nameShape(src, m.name)} (${paramShapes(src, m.params)}) ${optionalShape(src, m.returns)}`;
  }
}

// A literal's value, or else an expression's tokens.
/** @throws {CompileError} */
function exprShape(src: string, e: Ref<Expr>): string {
  switch (e.kind) {
    case "int":
      return `int ${e.value}`;
    case "bigint":
      return `bigint ${e.value}`;
    case "float":
      return `float ${e.value}`;
    case "string":
      return `string ${JSON.stringify(e.value)}`;
    case "bool":
      return `bool ${e.value}`;
    case "unary":
      return `unary ${e.op} ${exprShape(src, e.operand)}`;
  }
  return tokenShape(src, e.start, e.end);
}

// The tokens from `start` to `end` of `src`, whitespace and comments left out.
/** @throws {CompileError} */
function tokenShape(src: string, start: usize, end: usize): string {
  let lex = lexer(src, start);
  let out = "";
  for (let t = lex.next(); t.kind !== "eof" && t.start < end; t = lex.next())
    out += `${t.kind} ${JSON.stringify(t.text)} `;
  return out;
}

// The types of a JSDoc comment's `@throws` tags. As in TypeScript, only `@throws {E} why` names a
// type: `@throws INVALID_PARAM` only describes, and so does a tag whose type doesn't parse, such
// as `{@link E}` or `{?E}`, so any TypeScript file still parses. They're added to `types`.
/** @throws {CompileError} */
function thrownTypes(
  src: string,
  ids: Mut<Ids>,
  m: Ref<Comment>,
  types: Mut<TypeNode[]>,
): void {
  const close = m.end - 2;
  for (const tag of m.text.matchAll(
    /(?<![^\s*])@throws(?![\p{ID_Continue}$])[ \t]*/gu,
  )) {
    const start = m.start + (tag.index as usize) + tag[0]!.length;
    if (src.charAt(start as i64) === "{") {
      let end = start;
      for (let depth = 0; end < close; end++) {
        const ch = src.charAt(end as i64);
        if (ch === "{") depth++;
        else if (ch === "}") {
          depth--;
          if (depth === 0) break;
        }
      }
      const t = end < close ? typeAt(src, ids, start + 1, end) : undefined;
      if (t !== undefined) types.push(t!);
    }
  }
}

// The type written from `start` to `end` of `src`, its spans offsets into the whole text, or
// undefined when that text isn't one type.
/** @throws {CompileError} */
function typeAt(
  src: string,
  ids: Mut<Ids>,
  start: usize,
  end: usize,
): TypeNode | undefined {
  let c = cursor(src.slice(0, end as i64), ids, start);
  const t = c.attempt((c) => {
    const t = type(c);
    if (c.peek().kind !== "eof") throw c.error("parser.typeEnd", []);
    return t;
  });
  ids.last = c.ids.last;
  return t;
}

export function isMark(d: Ref<Expr>, name: string): boolean {
  return d.kind === "ident" && d.name === name;
}

// The decorators the checker reads: `@mustUse`, or `@mustUse("note")`, `@allow("name", ...)`,
// `@warn("name", ...)`, `@budget({ bytes: N })`, `@align(N)`, `@constantTime`, `@signalSafe`,
// `@noalloc`, `@requires(cond)`, `@ensures(cond)` and `@invariant(cond)`.
const MARKS = new Set([
  "mustUse",
  "allow",
  "warn",
  "budget",
  "align",
  "soa",
  "constantTime",
  "signalSafe",
  "kernel",
  "noalloc",
  "noAlloc",
  "requires",
  "ensures",
  "invariant",
]);

function markName(d: Ref<Expr>): string | undefined {
  const callee: Ref<Expr> = d.kind === "call" ? d.callee : d;
  return callee.kind === "ident" && MARKS.has(callee.name)
    ? callee.name
    : undefined;
}

const MAX_I64: bigint = 9_223_372_036_854_775_807n;
const MAX_ALIGN: bigint = 536_870_912n;

// Extracts the byte alignment from `@align(N)`, requiring a positive power of two up to 2^29.
/** @throws {CompileError} */
function parseAlignMark(d: Ref<Expr>): usize {
  if (d.kind !== "call" || d.args.length !== 1)
    throw catalogued("E1104", "parser.alignArg", [], d.start, d.end);
  const arg: Ref<Expr> = d.args[0]!;
  if (
    arg.kind !== "int" ||
    arg.value < 1n ||
    arg.value > MAX_ALIGN ||
    (arg.value & (arg.value - 1n)) !== 0n
  )
    throw catalogued("E1104", "parser.alignArg", [], d.start, d.end);
  return (Number(`${arg.value}`)! as i64) as usize;
}

// The alignment an `@align` mark gives, or undefined when no `@align` mark is present.
export function alignMark(marks: Ref<Expr[] | undefined>): usize | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) {
    if (markName(d) !== "align") continue;
    if (d.kind !== "call" || d.args.length !== 1) return undefined;
    const arg: Ref<Expr> = d.args[0]!;
    return arg.kind === "int"
      ? ((Number(`${arg.value}`)! as i64) as usize)
      : undefined;
  }
  return undefined;
}

// The first `@align` mark in `marks`, for error spans.
export function alignExpr(
  marks: Ref<Expr[] | undefined>,
): Ref<Expr> | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) if (markName(d) === "align") return d;
  return undefined;
}

// Whether `@soa` is among `marks`.
export function hasSoaMark(marks: Ref<Expr[] | undefined>): boolean {
  if (marks === undefined) return false;
  for (const d of marks) if (markName(d) === "soa") return true;
  return false;
}

// The first `@soa` mark in `marks`, for error spans.
export function soaExpr(
  marks: Ref<Expr[] | undefined>,
): Ref<Expr> | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) if (markName(d) === "soa") return d;
  return undefined;
}

// Extracts the byte limit from `@budget({ bytes: N })`, refusing anything else.
/** @throws {CompileError} */
function parseBudgetMark(d: Ref<Expr>): bigint {
  if (d.kind !== "call" || d.args.length !== 1)
    throw catalogued("E1104", "parser.budgetArg", [], d.start, d.end);
  const arg: Ref<Expr> = d.args[0]!;
  if (arg.kind !== "object" || arg.props.length !== 1)
    throw catalogued("E1104", "parser.budgetArg", [], d.start, d.end);
  const prop: Ref<ObjectProp> = arg.props[0]!;
  if (prop.kind !== "property" || prop.key !== "bytes")
    throw catalogued("E1104", "parser.budgetArg", [], d.start, d.end);
  const value: Ref<Expr> = prop.value;
  if (value.kind !== "int" || value.value < 0n || value.value > MAX_I64)
    throw catalogued("E1104", "parser.budgetArg", [], d.start, d.end);
  return value.value;
}

// The byte limit a `@budget` mark gives, or undefined when no `@budget` mark is present.
export function budgetMark(marks: Ref<Expr[] | undefined>): bigint | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) {
    if (markName(d) !== "budget") continue;
    if (d.kind !== "call" || d.args.length !== 1) return undefined;
    const arg: Ref<Expr> = d.args[0]!;
    if (arg.kind !== "object" || arg.props.length !== 1) return undefined;
    const prop: Ref<ObjectProp> = arg.props[0]!;
    if (prop.kind !== "property" || prop.key !== "bytes") return undefined;
    const value: Ref<Expr> = prop.value;
    return value.kind === "int" ? value.value : undefined;
  }
  return undefined;
}

// The first `@budget` mark in `marks`, for error spans.
export function budgetExpr(
  marks: Ref<Expr[] | undefined>,
): Ref<Expr> | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) if (markName(d) === "budget") return d;
  return undefined;
}

// Whether `@constantTime` is among `marks`.
export function hasConstantTimeMark(marks: Ref<Expr[] | undefined>): boolean {
  if (marks === undefined) return false;
  for (const d of marks) if (markName(d) === "constantTime") return true;
  return false;
}

// The first `@constantTime` mark in `marks`, for error spans.
export function constantTimeExpr(
  marks: Ref<Expr[] | undefined>,
): Ref<Expr> | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) if (markName(d) === "constantTime") return d;
  return undefined;
}

// Whether `@signalSafe` is among `marks`.
export function hasSignalSafeMark(marks: Ref<Expr[] | undefined>): boolean {
  if (marks === undefined) return false;
  for (const d of marks) if (markName(d) === "signalSafe") return true;
  return false;
}

// The first `@signalSafe` mark in `marks`, for error spans.
export function signalSafeExpr(
  marks: Ref<Expr[] | undefined>,
): Ref<Expr> | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) if (markName(d) === "signalSafe") return d;
  return undefined;
}

// Whether `@kernel` is among `marks`.
export function hasKernelMark(marks: Ref<Expr[] | undefined>): boolean {
  if (marks === undefined) return false;
  for (const d of marks) if (markName(d) === "kernel") return true;
  return false;
}

// The first `@kernel` mark in `marks`, for error spans.
export function kernelExpr(
  marks: Ref<Expr[] | undefined>,
): Ref<Expr> | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) if (markName(d) === "kernel") return d;
  return undefined;
}

// Whether `@noalloc` (or `@noAlloc`) is among `marks`.
export function hasNoAllocMark(marks: Ref<Expr[] | undefined>): boolean {
  if (marks === undefined) return false;
  for (const d of marks) {
    const n = markName(d);
    if (n === "noalloc" || n === "noAlloc") return true;
  }
  return false;
}

// The first `@noalloc` (or `@noAlloc`) mark in `marks`, for error spans.
export function noAllocExpr(
  marks: Ref<Expr[] | undefined>,
): Ref<Expr> | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) {
    const n = markName(d);
    if (n === "noalloc" || n === "noAlloc") return d;
  }
  return undefined;
}

// The first `@requires` or `@ensures` mark in `marks`, for error spans.
export function contractExpr(
  marks: Ref<Expr[] | undefined>,
): Ref<Expr> | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) {
    const n = markName(d);
    if (n === "requires" || n === "ensures") return d;
  }
  return undefined;
}

// The first `@invariant` mark in `marks`, for error spans.
export function invariantExpr(
  marks: Ref<Expr[] | undefined>,
): Ref<Expr> | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) if (markName(d) === "invariant") return d;
  return undefined;
}

// The mark name ("requires", "ensures", or "invariant") of a contract decorator, if any.
export function contractMarkKind(
  d: Ref<Expr>,
): "requires" | "ensures" | "invariant" | undefined {
  const n = markName(d);
  if (n === "requires") return "requires";
  if (n === "ensures") return "ensures";
  if (n === "invariant") return "invariant";
  return undefined;
}

// `decorators` split into the macros to run and the marks the checker reads, which are kept as
// decorators when not compiling, so formatting prints them as written.
/** @throws {CompileError} */
export function splitMarks(
  c: Ref<Cursor>,
  decorators: Expr[],
): { macros: Expr[]; marks: Expr[] | undefined } {
  if (!c.docs || !decorators.some((d) => markName(d) !== undefined))
    return { macros: decorators, marks: undefined };
  let macros: Expr[] = [];
  let marks: Expr[] = [];
  let sawBudget = false;
  let sawAlign = false;
  let sawSoa = false;
  let rest = decorators;
  rest.reverse();
  while (rest.length > 0) {
    const d = rest.pop()!;
    if (markName(d) === undefined) {
      macros.push(d);
      continue;
    }
    const name = markName(d)!;
    if (name === "budget") {
      if (sawBudget)
        throw catalogued("E1104", "parser.budgetArg", [], d.start, d.end);
      parseBudgetMark(d);
      sawBudget = true;
      marks.push(d);
      continue;
    }
    if (name === "align") {
      if (sawAlign)
        throw catalogued("E1104", "parser.alignDuplicate", [], d.start, d.end);
      parseAlignMark(d);
      sawAlign = true;
      marks.push(d);
      continue;
    }
    if (name === "soa") {
      if (sawSoa)
        throw catalogued("E1104", "parser.soaDuplicate", [], d.start, d.end);
      if (d.kind === "call")
        throw catalogued("E1104", "parser.soaArg", [], d.start, d.end);
      sawSoa = true;
      marks.push(d);
      continue;
    }
    if (name === "constantTime") {
      if (d.kind === "call")
        throw catalogued("E1104", "parser.constantTimeArg", [], d.start, d.end);
      marks.push(d);
      continue;
    }
    if (name === "signalSafe") {
      if (d.kind === "call")
        throw catalogued("E1104", "parser.signalSafeArg", [], d.start, d.end);
      marks.push(d);
      continue;
    }
    if (name === "kernel") {
      if (d.kind === "call")
        throw catalogued("E1104", "parser.kernelArg", [], d.start, d.end);
      marks.push(d);
      continue;
    }
    if (name === "noalloc" || name === "noAlloc") {
      if (d.kind === "call")
        throw catalogued("E1104", "parser.noallocArg", [], d.start, d.end);
      marks.push(d);
      continue;
    }
    if (name === "requires" || name === "ensures" || name === "invariant") {
      if (d.kind !== "call" || d.args.length !== 1 || d.args[0]!.kind === "spread")
        throw catalogued("E1104", "parser.contractArg", [name], d.start, d.end);
      marks.push(d);
      continue;
    }
    const strings =
      d.kind !== "call" || d.args.every((a) => a.kind === "string");
    if (
      name === "mustUse" &&
      (!strings || (d.kind === "call" && d.args.length > 1))
    )
      throw catalogued("E1104", "parser.mustUseNote", [], d.start, d.end);
    if (
      name !== "mustUse" &&
      (!strings || d.kind !== "call" || d.args.length === 0)
    )
      throw catalogued("E1104", "parser.markNames", [name], d.start, d.end);
    marks.push(d);
  }
  return { macros, marks };
}

// The note a mark gives, "" for none, or undefined when no mark of that name is among `marks`.
export function markNote(
  marks: Ref<Expr[] | undefined>,
  name: string,
): string | undefined {
  if (marks === undefined) return undefined;
  for (const d of marks) {
    if (markName(d) !== name) continue;
    if (d.kind !== "call" || d.args.length !== 1) return "";
    const note: Ref<Expr> = d.args[0]!;
    return note.kind === "string" ? note.value : "";
  }
  return undefined;
}

export function isHintMark(d: Ref<Expr>): boolean {
  if (d.kind === "ident")
    return d.name === "inline" || d.name === "noinline" || d.name === "cold";
  return (
    d.kind === "call" &&
    d.callee.kind === "ident" &&
    (d.callee.name === "inline" || d.callee.name === "noinline")
  );
}

export function isWeakMark(d: Ref<Expr>): boolean {
  if (d.kind === "ident") return d.name === "weak";
  return (
    d.kind === "call" && d.callee.kind === "ident" && d.callee.name === "weak"
  );
}

export function isInitMark(d: Ref<Expr>): boolean {
  if (d.kind === "ident") return d.name === "init";
  return (
    d.kind === "call" && d.callee.kind === "ident" && d.callee.name === "init"
  );
}

export function isThreadLocalMark(d: Ref<Expr>): boolean {
  if (d.kind === "ident") return d.name === "threadLocal";
  return (
    d.kind === "call" &&
    d.callee.kind === "ident" &&
    d.callee.name === "threadLocal"
  );
}

function isNamedMark(d: Ref<Expr>, name: string): boolean {
  if (d.kind === "ident") return d.name === name;
  return (
    d.kind === "call" && d.callee.kind === "ident" && d.callee.name === name
  );
}

// The LLVM attribute a decorator asks for when it is `@inline`, `@inline("always")`,
// `@inline("never")`, `@noinline` or `@cold`, which the compiler reads as `@blocking` is read, not as macros.
/** @throws {CompileError} */
export function hintOf(d: Ref<Expr>): string | undefined {
  if (d.kind === "ident")
    return d.name === "inline"
      ? "inlinehint"
      : d.name === "noinline"
        ? "noinline"
        : d.name === "cold"
          ? "cold"
          : undefined;
  if (d.kind !== "call" || d.callee.kind !== "ident") return undefined;
  if (d.callee.name === "noinline")
    throw catalogued("E1104", "parser.noinlineArg", [], d.start, d.end);
  if (d.callee.name !== "inline") return undefined;
  const arg: Ref<Expr> | undefined =
    d.args.length === 1 ? d.args[0] : undefined;
  const how = arg !== undefined && arg.kind === "string" ? arg.value : "";
  if (how === "always") return "alwaysinline";
  if (how === "never") return "noinline";
  throw catalogued("E1104", "parser.inlineArg", [], d.start, d.end);
}

// Extracts validated LLVM hint attribute names from a member's marks, or undefined if none.
export function hintsFromMarks(
  marks: Ref<Expr[] | undefined>,
): string[] | undefined {
  if (marks === undefined) return undefined;
  let hints: string[] = [];
  for (const d of marks) {
    if (!isHintMark(d)) continue;
    if (d.kind === "ident") {
      if (d.name === "inline") hints.push("inlinehint");
      else if (d.name === "noinline") hints.push("noinline");
      else if (d.name === "cold") hints.push("cold");
    } else if (
      d.kind === "call" &&
      d.callee.kind === "ident" &&
      d.callee.name === "inline" &&
      d.args.length === 1
    ) {
      const arg: Ref<Expr> = d.args[0]!;
      if (arg.kind === "string") {
        if (arg.value === "always") hints.push("alwaysinline");
        else if (arg.value === "never") hints.push("noinline");
      }
    }
  }
  return hints.length > 0 ? hints : undefined;
}

// A function, type alias, interface or enum after decorators, which Fish applies as macros
// where TypeScript allows only classes.
/** @throws {CompileError} */
export function decorated(c: Mut<Cursor>, start: usize, given: Expr[]): Stmt {
  const next = c.token(1);
  // `@blocking`, `@noPanic`, `@probe`, `@weak`, `@init` and `@threadLocal` are no macros:
  // the compiler reads them, so they cost no macro round.
  const blocking = given.some((d) => isMark(d, "blocking"));
  const noPanic = given.some((d) => isMark(d, "noPanic"));
  const probe = given.some((d) => isMark(d, "probe"));
  let weak = false;
  for (const d of given) {
    if (!isWeakMark(d)) continue;
    if (d.kind === "call")
      throw catalogued("E1104", "parser.weakArg", [], d.start, d.end);
    weak = true;
  }
  let init = false;
  for (const d of given) {
    if (!isInitMark(d)) continue;
    if (d.kind === "call")
      throw catalogued("E1104", "parser.initArg", [], d.start, d.end);
    init = true;
  }
  let threadLocal = false;
  for (const d of given) {
    if (!isThreadLocalMark(d)) continue;
    if (d.kind === "call")
      throw catalogued("E1104", "parser.threadLocalArg", [], d.start, d.end);
    threadLocal = true;
  }
  let musttail = false;
  for (const d of given) {
    if (!isNamedMark(d, "musttail")) continue;
    if (d.kind === "call")
      throw catalogued("E1104", "parser.musttailArg", [], d.start, d.end);
    musttail = true;
  }
  let tailcall = false;
  for (const d of given) {
    if (!isNamedMark(d, "tailcall")) continue;
    if (d.kind === "call")
      throw catalogued("E1104", "parser.tailcallArg", [], d.start, d.end);
    tailcall = true;
  }
  let jumpTable = false;
  for (const d of given) {
    if (!isNamedMark(d, "jumpTable")) continue;
    if (d.kind === "call")
      throw catalogued("E1104", "parser.jumpTableArg", [], d.start, d.end);
    jumpTable = true;
  }
  let hints: string[] = [];
  for (const d of given) {
    const hint = hintOf(d);
    if (hint === undefined) continue;
    if (
      hints.includes(hint) ||
      (hint !== "cold" && hints.some((h) => h !== "cold"))
    )
      throw catalogued("E1104", "parser.inlineCold", [], d.start, d.end);
    hints.push(hint);
  }
  const { macros: decorators, marks } = splitMarks(
    c,
    given.filter(
      (d) =>
        !isMark(d, "blocking") &&
        !isMark(d, "noPanic") &&
        !isMark(d, "probe") &&
        !isWeakMark(d) &&
        !isInitMark(d) &&
        !isThreadLocalMark(d) &&
        !isNamedMark(d, "musttail") &&
        !isNamedMark(d, "tailcall") &&
        !isNamedMark(d, "jumpTable") &&
        !isHintMark(d),
    ),
  );
  const badAlign = alignExpr(marks);
  if (badAlign !== undefined)
    throw catalogued(
      "E1104",
      "parser.alignTarget",
      [],
      badAlign.start,
      badAlign.end,
    );
  const badSoa = soaExpr(marks);
  if (badSoa !== undefined)
    throw catalogued(
      "E1104",
      "parser.soaTarget",
      [],
      badSoa.start,
      badSoa.end,
    );
  const foreign = c.at("declare") && isToken(next, "function");
  const ambient =
    c.at("declare") && isToken(next, "interface") && !next.newlineBefore;
  const at =
    c.at("function") ||
    (c.at("async") && isToken(next, "function") && !next.newlineBefore) ||
    (c.at("type") && next.kind === "ident") ||
    c.at("interface") ||
    c.at("enum") ||
    (c.at("const") && isToken(next, "enum")) ||
    (threadLocal && c.at("let")) ||
    (musttail && c.at("return")) ||
    (jumpTable && c.at("switch")) ||
    foreign ||
    ambient;
  if (!at) {
    if (weak) throw catalogued("E1104", "parser.weak", [], start, c.peek().end);
    if (init) throw catalogued("E1104", "parser.init", [], start, c.peek().end);
    if (threadLocal)
      throw catalogued("E1104", "parser.threadLocal", [], start, c.peek().end);
    if (musttail)
      throw catalogued("E1104", "parser.musttail", [], start, c.peek().end);
    if (tailcall)
      throw catalogued("E1104", "parser.tailcall", [], start, c.peek().end);
    if (jumpTable)
      throw catalogued("E1104", "parser.jumpTable", [], start, c.peek().end);
    throw c.error("parser.afterDecorators", []);
  }
  let s = statement(c);
  if (musttail) {
    if (
      s.kind !== "return" ||
      decorators.length > 0 ||
      marks !== undefined ||
      blocking ||
      noPanic ||
      probe ||
      weak ||
      init ||
      threadLocal ||
      tailcall ||
      jumpTable ||
      hints.length > 0
    )
      throw catalogued("E1104", "parser.musttail", [], start, s.end);
    s.start = start;
    s.musttail = true;
    return s;
  }
  if (jumpTable) {
    if (
      s.kind !== "switch" ||
      decorators.length > 0 ||
      marks !== undefined ||
      blocking ||
      noPanic ||
      probe ||
      weak ||
      init ||
      threadLocal ||
      tailcall ||
      hints.length > 0
    )
      throw catalogued("E1104", "parser.jumpTable", [], start, s.end);
    s.start = start;
    s.jumpTable = true;
    return s;
  }
  // `@component.import declare interface`: the decorators are the interface's.
  if (s.kind === "declare" && s.body.kind === "interface") {
    if (weak) throw catalogued("E1104", "parser.weak", [], start, s.end);
    if (init) throw catalogued("E1104", "parser.init", [], start, s.end);
    if (threadLocal)
      throw catalogued("E1104", "parser.threadLocal", [], start, s.end);
    s.start = start;
    s.body.decorators = decorators;
    return s;
  }
  if (s.kind === "declare" && s.body.kind === "function") {
    if (init) throw catalogued("E1104", "parser.init", [], start, s.end);
    if (threadLocal)
      throw catalogued("E1104", "parser.threadLocal", [], start, s.end);
    if (noPanic) throw catalogued("E1104", "parser.noPanic", [], start, s.end);
    if (weak && probe)
      throw catalogued("E1104", "parser.weakProbe", [], start, s.end);
    if (hints.length > 0)
      throw catalogued("E1104", "parser.hintsBody", [], start, s.end);
    const badBudget = budgetExpr(marks);
    if (badBudget !== undefined)
      throw catalogued(
        "E1104",
        "parser.budgetFunction",
        [],
        badBudget.start,
        badBudget.end,
      );
    const badCt = constantTimeExpr(marks);
    if (badCt !== undefined)
      throw catalogued(
        "E1104",
        "parser.constantTime",
        [],
        badCt.start,
        badCt.end,
      );
    const badKernelDecl = kernelExpr(marks);
    if (badKernelDecl !== undefined)
      throw catalogued(
        "E1104",
        "parser.kernel",
        [],
        badKernelDecl.start,
        badKernelDecl.end,
      );
    const badContract = contractExpr(marks);
    if (badContract !== undefined)
      throw catalogued(
        "E1104",
        "parser.contractTarget",
        [markName(badContract)!],
        badContract.start,
        badContract.end,
      );
    const badInv = invariantExpr(marks);
    if (badInv !== undefined)
      throw catalogued(
        "E1104",
        "parser.invariantTarget",
        [],
        badInv.start,
        badInv.end,
      );
    s.start = start;
    if (marks !== undefined) s.body.marks = marks;
    if (blocking) s.body.blocking = true;
    if (probe) s.body.probe = true;
    if (weak) s.body.weak = true;
    // A C declaration's decorators are macros on it, as on a function: std:ffi's ownership ones.
    if (decorators.length > 0) s.body.decorators = decorators;
    return s;
  }
  if (probe) throw catalogued("E1104", "parser.probe", [], start, s.end);
  if (weak && (s.kind !== "function" || s.body === undefined))
    throw catalogued("E1104", "parser.weak", [], start, s.end);
  if (init && (s.kind !== "function" || s.body === undefined || s.macro))
    throw catalogued("E1104", "parser.init", [], start, s.end);
  if (tailcall && (s.kind !== "function" || s.body === undefined || s.macro))
    throw catalogued("E1104", "parser.tailcall", [], start, s.end);
  if (threadLocal && (s.kind !== "let" || s.keyword !== "let"))
    throw catalogued("E1104", "parser.threadLocal", [], start, s.end);
  if (blocking && s.kind !== "function")
    throw catalogued("E1104", "parser.blocking", [], start, s.end);
  if (noPanic && s.kind !== "function")
    throw catalogued("E1104", "parser.noPanic", [], start, s.end);
  const badBudget2 = budgetExpr(marks);
  if (
    badBudget2 !== undefined &&
    (s.kind !== "function" || s.body === undefined || s.generator)
  )
    throw catalogued(
      "E1104",
      "parser.budgetFunction",
      [],
      badBudget2.start,
      badBudget2.end,
    );
  const badCt2 = constantTimeExpr(marks);
  if (
    badCt2 !== undefined &&
    (s.kind !== "function" || s.body === undefined || s.generator || s.macro)
  )
    throw catalogued(
      "E1104",
      "parser.constantTime",
      [],
      badCt2.start,
      badCt2.end,
    );
  const badSs = signalSafeExpr(marks);
  if (
    badSs !== undefined &&
    (s.kind !== "function" || s.body === undefined || s.generator || s.macro)
  )
    throw catalogued(
      "E1104",
      "parser.signalSafe",
      [],
      badSs.start,
      badSs.end,
    );
  const badKernel = kernelExpr(marks);
  if (
    badKernel !== undefined &&
    (s.kind !== "function" ||
      s.body === undefined ||
      s.async ||
      s.generator ||
      s.macro)
  )
    throw catalogued(
      "E1104",
      "parser.kernel",
      [],
      badKernel.start,
      badKernel.end,
    );
  const badNoAlloc = noAllocExpr(marks);
  if (
    badNoAlloc !== undefined &&
    (s.kind !== "function" || s.body === undefined || s.generator || s.macro)
  )
    throw catalogued(
      "E1104",
      "parser.noalloc",
      [],
      badNoAlloc.start,
      badNoAlloc.end,
    );
  const badContract2 = contractExpr(marks);
  if (
    badContract2 !== undefined &&
    (s.kind !== "function" || s.body === undefined || s.generator || s.macro)
  )
    throw catalogued(
      "E1104",
      "parser.contractTarget",
      [markName(badContract2)!],
      badContract2.start,
      badContract2.end,
    );
  if (badContract2 !== undefined && s.kind === "function" && s.async)
    throw catalogued(
      "E1104",
      "parser.contractAsync",
      [markName(badContract2)!],
      badContract2.start,
      badContract2.end,
    );
  const badInv2 = invariantExpr(marks);
  if (badInv2 !== undefined)
    throw catalogued(
      "E1104",
      "parser.invariantTarget",
      [],
      badInv2.start,
      badInv2.end,
    );
  if (marks !== undefined && s.kind !== "function")
    throw catalogued(
      "E1104",
      "parser.markFunction",
      [markName(marks[0]!)!],
      marks[0]!.start,
      marks[0]!.end,
    );
  if (hints.length > 0 && (s.kind !== "function" || s.body === undefined))
    throw catalogued("E1104", "parser.hintsBody", [], start, s.end);
  const id = nextId(c.ids);
  // Each kind is written to on its own, which Fish needs to write a field of a union.
  if (s.kind === "let") {
    if (decorators.length > 0)
      throw catalogued(
        "E1104",
        "parser.afterDecorators",
        [],
        decorators[0]!.start,
        decorators[0]!.end,
      );
    s.id = id;
    s.start = start;
    if (threadLocal) s.threadLocal = true;
  } else if (s.kind === "function") {
    s.id = id;
    s.start = start;
    if (blocking) s.blocking = true;
    if (noPanic) s.noPanic = true;
    if (weak) s.weak = true;
    if (init) s.init = true;
    if (tailcall) s.tailcall = true;
    if (hints.length > 0) s.hints = hints;
    s.decorators = decorators.length > 0 ? decorators : undefined;
    if (marks !== undefined) s.marks = marks;
  } else if (s.kind === "typeAlias") {
    s.id = id;
    s.start = start;
    s.decorators = decorators;
  } else if (s.kind === "interface") {
    s.id = id;
    s.start = start;
    s.decorators = decorators;
  } else if (s.kind === "enum") {
    s.id = id;
    s.start = start;
    s.decorators = decorators;
  }
  return s;
}

// Only `export default function` may leave out the name, so `name` is "" there.
/** @throws {CompileError} */
export function func(c: Mut<Cursor>, anonymous = false): Func {
  const start = c.peek().start;
  const async = c.eat("async");
  c.expect("function");
  const generator = c.eat("*");
  const name = anonymous && (c.at("(") || c.at("<")) ? "" : c.ident().text;
  const typeParams = typeParameters(c);
  const params = parameters(c);
  const returnType = returnAnnotation(c);
  const written = throwsClause(c);
  const doc = documentedThrows(c, start, written);
  const throws = written ?? doc;
  // An overload signature or a `declare function` ends where its body would start.
  let body: Stmt[] | undefined = undefined;
  if (c.at("{")) {
    c.enter(NEST_BODY);
    body = block(c);
    c.depth -= NEST_BODY;
  } else endStatement(c);
  let f: Func = {
    id: nextId(c.ids),
    kind: "function",
    name,
    async,
    generator,
    macro: false,
    typeParams,
    params,
    returnType,
    body,
    start,
    end: c.end(),
  };
  if (throws !== undefined) f.throws = throws;
  return f;
}

/** @throws {CompileError} */
export function block(c: Mut<Cursor>): Stmt[] {
  c.expect("{");
  return allowingIn(c, true, (c) => {
    let stmts: Stmt[] = [];
    if (c.recovering) {
      while (!ended(c, "}")) {
        const s = recovered(c);
        if (s !== undefined) stmts.push(s!);
      }
      // Thrown again to end the enclosing statements, it is kept only once.
      if (c.stuck) throw c.errors[c.errors.length - 1]!.clone();
      if (c.peek().kind === "eof") throw c.error("parser.expected", ["}"]);
      c.next();
      return stmts;
    }
    while (!c.eat("}")) {
      if (c.peek().kind === "eof") throw c.error("parser.expected", ["}"]);
      stmts.push(statement(c));
    }
    return stmts;
  });
}

// A braced block, or a single statement as in `if (x) return 1`.
/** @throws {CompileError} */
function body(c: Mut<Cursor>): Stmt[] {
  return c.at("{") ? block(c) : [statement(c)];
}

// Statements that end in a block need nothing after them; the rest end as in JavaScript.
/** @throws {CompileError} */
export function statement(c: Mut<Cursor>): Stmt {
  c.enter(NEST_STATEMENT);
  const doc = c.doc();
  const s = statementAt(c);
  c.depth -= NEST_STATEMENT;
  return doc !== undefined ? withDoc(s, doc!) : s;
}

// A declaration, or the one an `export` or `declare` wraps, given its doc comment.
function withDoc(s: Stmt, doc: string): Stmt {
  let d = s;
  if (d.kind === "export")
    return {
      id: d.id,
      kind: "export",
      body: withDoc(d.body, doc),
      start: d.start,
      end: d.end,
    };
  if (d.kind === "declare")
    return {
      id: d.id,
      kind: "declare",
      body: withDoc(d.body, doc),
      start: d.start,
      end: d.end,
    };
  if (d.kind === "exportDefault" && d.declaration !== undefined) {
    return {
      id: d.id,
      kind: "exportDefault",
      declaration: withDoc(d.declaration!, doc),
      value: undefined,
      start: d.start,
      end: d.end,
    };
  }
  if (d.kind === "function") d.doc = doc;
  else if (d.kind === "class") d.doc = doc;
  else if (d.kind === "interface") d.doc = doc;
  else if (d.kind === "typeAlias") d.doc = doc;
  else if (d.kind === "enum") d.doc = doc;
  else if (d.kind === "let") d.doc = doc;
  return d;
}

/** @throws {CompileError} */
function statementAt(c: Mut<Cursor>): Stmt {
  const start = c.peek().start;
  if (
    c.at("function") ||
    (c.at("async") &&
      isToken(c.peek(1), "function") &&
      !c.peek(1).newlineBefore)
  )
    return func(c);
  if (c.at("{"))
    return {
      id: nextId(c.ids),
      kind: "block",
      body: block(c),
      start,
      end: c.end(),
    };
  // All are contextual: in TypeScript `comptime {`, `macro function` and `lint function` are syntax errors.
  if (c.at("comptime") && isToken(c.peek(1), "{") && !c.peek(1).newlineBefore) {
    c.next();
    return {
      id: nextId(c.ids),
      kind: "comptime",
      body: block(c),
      start,
      end: c.end(),
    };
  }
  if (c.at("unsafe") && isToken(c.peek(1), "{") && !c.peek(1).newlineBefore) {
    c.next();
    return {
      id: nextId(c.ids),
      kind: "unsafe",
      body: block(c),
      start,
      end: c.end(),
    };
  }
  if (
    c.at("macro") &&
    isToken(c.peek(1), "function") &&
    !c.peek(1).newlineBefore
  ) {
    c.next();
    return { ...func(c), id: nextId(c.ids), macro: true, start };
  }
  if (
    c.at("lint") &&
    isToken(c.peek(1), "function") &&
    !c.peek(1).newlineBefore
  ) {
    c.next();
    return {
      ...func(c),
      id: nextId(c.ids),
      macro: true,
      lint: true as const,
      start,
    };
  }
  const decorators = decoratorList(c);
  if (atClass(c)) return classDeclaration(c, start, decorators);
  if (atUnion(c)) return unionDeclaration(c, start, decorators);
  if (c.at("export")) return exportDeclaration(c, start, decorators);
  if (decorators.length > 0) return decorated(c, start, decorators);
  const declaration = atDeclarationKeyword(c);
  if (declaration !== undefined) return declaration!;
  if (c.at(";"))
    return { id: nextId(c.ids), kind: "empty", start, end: c.next().end };
  if (c.at("if")) return ifStatement(c);
  if (c.at("while")) return whileStatement(c);
  if (c.at("for")) return forStatement(c);
  if (c.at("switch")) return switchStatement(c);
  if (c.at("try")) return tryStatement(c);
  if (
    c.peek().kind === "ident" &&
    !isReserved(c.peek().text) &&
    isToken(c.peek(1), ":")
  ) {
    const label = c.next().text;
    c.next();
    const labeled = statement(c);
    const labeledEnd: usize = labeled.end;
    return {
      id: nextId(c.ids),
      kind: "labeled",
      label,
      body: labeled,
      start,
      end: labeledEnd,
    };
  }
  if (c.at("do")) return doWhileStatement(c);
  if (c.at("interface")) return interfaceDeclaration(c);
  let s: Stmt;
  if (c.at("debugger"))
    s = { id: nextId(c.ids), kind: "debugger", start, end: c.next().end };
  else if (atTypeAlias(c)) s = typeAlias(c);
  else s = simpleStatement(c);
  endStatement(c);
  return s;
}

/** @throws {CompileError} */
function ifStatement(c: Mut<Cursor>): Stmt {
  // An `else if` chain is read in a loop, so a long one doesn't recurse per branch. Later stages
  // still walk it as nested, so each branch costs `NEST_ELSE_IF`; each `else if` is an `if` alone in
  // its parent's `else`.
  let starts: usize[] = [];
  let conds: Expr[] = [];
  let thens: Stmt[][] = [];
  let otherwise: Stmt[] | undefined = undefined;
  for (;;) {
    starts.push(c.next().start);
    c.expect("(");
    conds.push(sequence(c));
    c.expect(")");
    thens.push(body(c));
    if (!c.eat("else")) break;
    if (!c.at("if")) {
      otherwise = body(c);
      break;
    }
    c.enter(NEST_ELSE_IF);
  }
  c.depth -= NEST_ELSE_IF * (starts.length - 1);
  const end = c.end();
  let s: Stmt = {
    id: nextId(c.ids),
    kind: "if",
    cond: conds.pop()!,
    then: thens.pop()!,
    else: otherwise,
    start: starts.pop()!,
    end,
  };
  while (conds.length > 0)
    s = {
      id: nextId(c.ids),
      kind: "if",
      cond: conds.pop()!,
      then: thens.pop()!,
      else: [s],
      start: starts.pop()!,
      end,
    };
  return s;
}

/** @throws {CompileError} */
function whileStatement(c: Mut<Cursor>): Stmt {
  const start = c.next().start;
  c.expect("(");
  const cond = sequence(c);
  c.expect(")");
  const loop = body(c);
  return {
    id: nextId(c.ids),
    kind: "while",
    cond,
    body: loop,
    start,
    end: c.end(),
  };
}

// Whether the token after `mut` in a `for...of` head starts the array it lends: a name, not an
// operator or a keyword that would make `mut` itself the name.
function lendsEach(after: Ref<Token>): boolean {
  return (
    after.kind === "ident" &&
    !["in", "instanceof", "as", "satisfies"].includes(after.text) &&
    !after.newlineBefore
  );
}

// `for (init; test; update)`, `for (left in right)`, `for (left of right)` and `for await`.
/** @throws {CompileError} */
function forStatement(c: Mut<Cursor>): Stmt {
  const start = c.expect("for").start;
  const isAwait = c.eat("await");
  c.expect("(");
  const declared = atDeclaration(c)
    ? allowingIn(c, false, (c) => declaration(c))
    : undefined;
  const expr =
    declared !== undefined || c.at(";")
      ? undefined
      : allowingIn(c, false, (c) => sequence(c));
  if (
    (declared !== undefined || expr !== undefined) &&
    (c.at("in") || c.at("of"))
  ) {
    const kind: "forIn" | "forOf" = c.next().text === "in" ? "forIn" : "forOf";
    let left: Stmt | Pattern;
    if (declared !== undefined) left = declared!;
    else left = toPattern(c, expr!);
    // `of mut xs` lends each element mutably; `mut` alone, or before an operator, is a name.
    const mutable = kind === "forOf" && c.at("mut") && lendsEach(c.peek(1));
    if (mutable) c.next();
    // `for...in` takes any expression; `for...of` one without a top-level comma.
    const right = kind === "forIn" ? sequence(c) : expression(c);
    c.expect(")");
    if (mutable)
      return {
        id: nextId(c.ids),
        kind,
        await: isAwait,
        mutable: true,
        left,
        right,
        body: body(c),
        start,
        end: c.end(),
      };
    return {
      id: nextId(c.ids),
      kind,
      await: isAwait,
      left,
      right,
      body: body(c),
      start,
      end: c.end(),
    };
  }
  c.expect(";");
  const test = c.at(";") ? undefined : sequence(c);
  c.expect(";");
  const update = c.at(")") ? undefined : sequence(c);
  c.expect(")");
  let initStmt: Stmt | undefined = declared;
  if (expr !== undefined) {
    const [exprStart, exprEnd] = [expr!.start, expr!.end];
    initStmt = {
      id: nextId(c.ids),
      kind: "expr",
      expr: expr!,
      start: exprStart,
      end: exprEnd,
    };
  }
  return {
    id: nextId(c.ids),
    kind: "for",
    init: initStmt,
    test,
    update,
    body: body(c),
    start,
    end: c.end(),
  };
}

/** @throws {CompileError} */
function switchStatement(c: Mut<Cursor>): Stmt {
  const start = c.expect("switch").start;
  c.expect("(");
  const discriminant = sequence(c);
  c.expect(")");
  c.expect("{");
  let cases: SwitchCase[] = [];
  while (!c.eat("}")) {
    const caseStart = c.peek().start;
    let test: Expr | undefined = undefined;
    if (c.eat("case")) test = sequence(c);
    else if (!c.eat("default")) throw c.error("parser.caseOrDefault", []);
    c.expect(":");
    let body: Stmt[] = [];
    while (!c.at("case") && !c.at("default") && !c.at("}")) {
      if (c.peek().kind === "eof") throw c.error("parser.expected", ["}"]);
      body.push(statement(c));
    }
    cases.push({
      id: nextId(c.ids),
      test,
      body,
      start: caseStart,
      end: c.end(),
    });
  }
  return {
    id: nextId(c.ids),
    kind: "switch",
    discriminant,
    cases,
    start,
    end: c.end(),
  };
}

/** @throws {CompileError} */
function tryStatement(c: Mut<Cursor>): Stmt {
  const start = c.expect("try").start;
  const tried = block(c);
  let param: Pattern | undefined = undefined;
  let paramType: TypeNode | undefined = undefined;
  let handler: Stmt[] | undefined = undefined;
  if (c.eat("catch")) {
    // The binding is optional: `catch {}` ignores the error.
    if (c.eat("(")) {
      param = bindingPattern(c);
      paramType = c.at(":") ? annotation(c) : undefined;
      c.expect(")");
    }
    handler = block(c);
  }
  const finalizer = c.eat("finally") ? block(c) : undefined;
  if (handler === undefined && finalizer === undefined)
    throw c.error("parser.catchOrFinally", []);
  return {
    id: nextId(c.ids),
    kind: "try",
    block: tried,
    param,
    paramType,
    handler,
    finalizer,
    start,
    end: c.end(),
  };
}

// The `;` after `do...while (x)` is optional even on the same line, unlike other statements.
/** @throws {CompileError} */
function doWhileStatement(c: Mut<Cursor>): Stmt {
  const start = c.expect("do").start;
  const loop = body(c);
  c.expect("while");
  c.expect("(");
  const cond = sequence(c);
  c.expect(")");
  c.eat(";");
  return {
    id: nextId(c.ids),
    kind: "doWhile",
    body: loop,
    cond,
    start,
    end: c.end(),
  };
}

// `using` is contextual: it declares only before a name on its line, so `using(x)`, `using = 1`
// and `using.y` keep their TypeScript meaning, as does `using` before an operator spelled as a word.
// `using {` on one line starts no expression, so it declares too, and the checker says what a
// pattern there needs; `using [` indexes, as in TypeScript. `await using` declares where `using`
// alone would; anywhere else it awaits a value named `using`.
/** @throws {CompileError} */
function atDeclaration(c: Mut<Cursor>): boolean {
  if (c.at("let") || c.at("const") || c.at("var")) return true;
  const awaited: usize =
    c.at("await") && isToken(c.peek(1), "using") && !c.peek(1).newlineBefore
      ? 1
      : 0;
  if (awaited === 0 && !c.at("using")) return false;
  const next = c.peek(awaited + 1);
  if (next.newlineBefore) return false;
  return (
    isToken(next, "{") ||
    (next.kind === "ident" &&
      !["in", "instanceof", "as", "satisfies", "of"].includes(next.text))
  );
}

/** @throws {CompileError} */
function declaration(c: Mut<Cursor>): Stmt {
  const start = c.peek().start;
  const word = c.next().text;
  if (word === "await") c.next();
  const keyword: "let" | "const" | "var" | "using" | "await using" =
    word === "let"
      ? "let"
      : word === "const"
        ? "const"
        : word === "using"
          ? "using"
          : word === "await"
            ? "await using"
            : "var";
  let declarations: Declarator[] = [];
  do declarations.push(declarator(c));
  while (c.eat(","));
  // As in TypeScript, a statement's JSDoc belongs to its only declarator, here an arrow's.
  if (declarations.length === 1) {
    let only = declarations.pop()!;
    if (only.init !== undefined)
      only.init = documentedArrow(c, start, only.init!);
    declarations.push(only);
  }
  return {
    id: nextId(c.ids),
    kind: "let",
    keyword,
    declarations,
    start,
    end: c.end(),
  };
}

/** @throws {CompileError} */
function simpleStatement(c: Mut<Cursor>): Stmt {
  const start = c.peek().start;
  if (atDeclaration(c)) return declaration(c);
  if (c.at("break") || c.at("continue")) {
    const kind: "break" | "continue" =
      c.next().text === "break" ? "break" : "continue";
    // A label must be on the same line, as with `return`'s value.
    const label =
      c.peek().kind === "ident" &&
      !c.peek().newlineBefore &&
      !isReserved(c.peek().text)
        ? c.next().text
        : undefined;
    return { id: nextId(c.ids), kind, label, start, end: c.end() };
  }
  if (c.at("throw")) {
    c.next();
    if (c.peek().newlineBefore)
      throw catalogued(
        "E0004",
        "parser.throwLineBreak",
        [],
        start,
        c.peek().start,
      );
    const value = sequence(c);
    const valueEnd: usize = value.end;
    return { id: nextId(c.ids), kind: "throw", value, start, end: valueEnd };
  }
  if (c.at("return")) {
    const end = c.next().end;
    // A newline after `return` ends the statement, as in JavaScript.
    if (
      c.at(";") ||
      c.at("}") ||
      c.peek().newlineBefore ||
      c.peek().kind === "eof"
    )
      return {
        id: nextId(c.ids),
        kind: "return",
        value: undefined,
        start,
        end,
      };
    let musttail: true | undefined = undefined;
    if (
      c.at("@") &&
      c.peek(1).kind === "ident" &&
      c.peek(1).text === "musttail"
    ) {
      const markStart = c.next().start;
      const markEnd = c.next().end;
      if (c.at("("))
        throw catalogued("E1104", "parser.musttailArg", [], markStart, markEnd);
      musttail = true;
    }
    const value = sequence(c);
    const valueEnd: usize = value.end;
    return {
      id: nextId(c.ids),
      kind: "return",
      value,
      musttail,
      start,
      end: valueEnd,
    };
  }
  const expr = sequence(c);
  const exprEnd: usize = expr.end;
  return { id: nextId(c.ids), kind: "expr", expr, start, end: exprEnd };
}

/** @throws {CompileError} */
function declarator(c: Mut<Cursor>): Declarator {
  const start = c.peek().start;
  const target = bindingPattern(c);
  const type = c.at(":") ? annotation(c) : undefined;
  const init = c.eat("=") ? expression(c) : undefined;
  return { id: nextId(c.ids), target, type, init, start, end: c.end() };
}

// `type` is contextual: only a name following on the same line makes it a declaration.
/** @throws {CompileError} */
function atTypeAlias(c: Mut<Cursor>) {
  const after = c.token(1);
  return c.at("type") && after.kind === "ident" && !after.newlineBefore;
}

/** @throws {CompileError} */
function typeAlias(c: Mut<Cursor>): TypeAlias {
  const start = c.next().start;
  const name = c.ident().text;
  const typeParams = typeParameters(c);
  c.expect("=");
  let t = type(c);
  // A function type's alias takes its JSDoc `@throws` tags as that type's clause, in the place a
  // written clause has; any other alias has no clause for them to give.
  if (t.kind === "function") {
    const doc = documentedThrows(c, start, t.throws);
    if (doc !== undefined) t.throws = doc;
  }
  const tEnd: usize = t.end;
  return {
    id: nextId(c.ids),
    kind: "typeAlias",
    name,
    typeParams,
    type: t,
    start,
    end: tEnd,
  };
}

/** @throws {CompileError} */
function interfaceDeclaration(c: Mut<Cursor>): Interface {
  const start = c.next().start;
  const name = c.ident().text;
  const typeParams = typeParameters(c);
  let bases: TypeNode[] = [];
  if (c.eat("extends")) {
    do bases.push(typeReference(c));
    while (c.eat(","));
  }
  c.expect("{");
  const members = typeMembers(c);
  return {
    id: nextId(c.ids),
    kind: "interface",
    name,
    typeParams,
    extends: bases,
    members,
    start,
    end: c.end(),
  };
}

// Automatic semicolon insertion: a `;`, a newline or a closing brace ends a statement.
/** @throws {CompileError} */
export function endStatement(c: Mut<Cursor>) {
  if (c.eat(";")) return;
  if (!c.at("}") && !c.peek().newlineBefore && c.peek().kind !== "eof")
    throw c.error("parser.expected", [";"]);
}
