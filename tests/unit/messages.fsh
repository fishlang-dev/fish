import { catalogued, noted, noteSaid, said } from "../../src/diag.fsh";
import {
  CATALOGS,
  ENGLISH,
  filled,
  languages,
  message,
  translated,
  translatedFound,
} from "../../src/messages.fsh";
import { parse, parseWithComments, type Span } from "../../src/parser.fsh";
import { NAME_RULE, readManifest } from "../../src/manifest.fsh";
import { componentOf } from "../../src/component.fsh";
import { checkQuery, parseSchema } from "../../src/sql.fsh";
import { testOf } from "../../src/tests.fsh";
import { editionOf, migrations, type Hit } from "../../src/migrate.fsh";
import { unsupported } from "../../src/unsupported.fsh";
import { same } from "./support.fsh";

test("a message's arguments fill its numbered places, and other braces stay", () => {
  same(filled("{1} before {0}", ["a", "b"]), "b before a", "two arguments");
  same(
    filled("expected '{' or {x} or {2}", ["a"]),
    "expected '{' or {x} or {2}",
    "braces that aren't arguments",
  );
  same(
    message("lexer.unexpectedCharacter", ["#"]),
    "unexpected character '#'",
    "from the English catalog",
  );
});

test("FISH_LANG names a language as a locale does", () => {
  same(languages("de_DE.UTF-8").join(","), "de-de,de", "region and encoding");
  same(languages("pt-BR").join(","), "pt-br,pt", "a BCP 47 tag");
  same(languages("fr").join(","), "fr", "a language alone");
  same(languages("sr@latin").join(","), "sr", "a modifier");
  same(languages("C").join(","), "", "POSIX's C");
  same(languages("").join(","), "", "unset");
});

test("the chosen language's catalog gives a message, and English stands in for one it lacks", () => {
  const catalogs: Record<string, Record<string, string>> = {
    de: { "lexer.unexpectedCharacter": "unerwartetes Zeichen '{0}'" },
  };
  same(
    translated("lexer.unexpectedCharacter", ["#"], "de_AT.UTF-8", catalogs) ??
      "none",
    "unerwartetes Zeichen '#'",
    "the language of a region",
  );
  same(
    translated("lexer.unterminatedComment", [], "de", catalogs) ?? "none",
    "none",
    "a message the catalog lacks",
  );
  same(
    translated("lexer.unexpectedCharacter", ["#"], "fr", catalogs) ?? "none",
    "none",
    "a language with no catalog",
  );
});

test("an error from the catalog is raised in English and shown so without FISH_LANG", () => {
  const e = catalogued("E0002", "lexer.invalidEscape", ["q"], 3, 5);
  same(e.message, "invalid escape '\\q'", "its message");
  same(
    `${e.key} ${e.args.join(",")}`,
    "lexer.invalidEscape q",
    "its key and arguments",
  );
  if ((process.env.FISH_LANG ?? "") === "")
    same(said(e, e.names), e.message, "shown as raised");
});

test("a parse error carries its message and what was found as keys, and is raised in English", () => {
  same(
    parsed("function main() {\n  let x = ;\n}"),
    "parser.expression | parser.token ; | expected an expression, found ';'",
    "a token",
  );
  same(
    parsed('function main() {\n  const x = 1 "a";\n}'),
    "parser.expected ; | parser.stringLiteral | expected ';', found a string literal",
    "a string",
  );
  same(
    parsed("function main() {"),
    "parser.expected } | parser.endOfFile | expected '}', found end of file",
    "the end of the file",
  );
  same(
    parsed("function main() {\n  1 |> f(1);\n}"),
    "parser.pipeTopic |  | the right side of '|>' must use the topic '%'",
    "no token found",
  );
});

test("a parse error's parts each come from the chosen catalog, English standing in for any it lacks", () => {
  const catalogs: Record<string, Record<string, string>> = {
    de: {
      "parser.found": "{0}, gefunden: {1}",
      "parser.endOfFile": "Dateiende",
    },
  };
  same(
    translatedFound(
      "parser.expected",
      ["}"],
      "parser.endOfFile",
      [],
      "de",
      catalogs,
    ) ?? "none",
    "expected '}', gefunden: Dateiende",
    "frame and token translated",
  );
  same(
    translatedFound(
      "parser.expected",
      ["}"],
      "parser.token",
      [";"],
      "de",
      catalogs,
    ) ?? "none",
    "expected '}', gefunden: ';'",
    "the frame alone",
  );
  same(
    translatedFound(
      "parser.expected",
      ["}"],
      "parser.token",
      [";"],
      "fr",
      catalogs,
    ) ?? "none",
    "none",
    "a language with no catalog",
  );
});

test("the expression checker's counted messages keep one and many as keys of their own", () => {
  same(
    message("expr.expectedOneArg", ["1", "2"]),
    "expected 1 argument, but got 2",
    "one argument",
  );
  same(
    message("expr.expectedArgs", ["1-2", "0"]),
    "expected 1-2 arguments, but got 0",
    "a range of arguments",
  );
  same(
    message("expr.holdsOneValue", ["E.A", "1", "2"]),
    "'E.A' holds 1 value, but 2 were given",
    "one value held",
  );
  same(
    message("expr.holdsValuesOneGiven", ["E.A", "2", "1"]),
    "'E.A' holds 2 values, but 1 was given",
    "one value given",
  );
  same(
    message("expr.fixedHolds", ["FixedArray<i64, 3>", "3", "2"]),
    "type 'FixedArray<i64, 3>' holds 3 elements, but this literal has 2",
    "elements held",
  );
});

test("expectation, receiver and call messages choose between whole messages", () => {
  same(
    message("expr.expectedOneTypeArg", ["1", "2"]),
    "expected 1 type argument, but got 2",
    "one type argument",
  );
  same(
    message("expr.expectedTypeArgs", ["1-2", "0"]),
    "expected 1-2 type arguments, but got 0",
    "a range of type arguments",
  );
  same(
    message("expr.enumOneTypeArg", ["Box", "1"]),
    "enum 'Box' takes 1 type argument",
    "an enum's one type argument",
  );
  same(
    message("expr.variantPatternValues", ["E.A", "2"]),
    "'E.A' holds 2 values, so its pattern takes 2",
    "a variant's values",
  );
  same(
    message("expr.protectedMember", ["x", "A"]),
    "property 'x' is protected and only accessible within class 'A' and its subclasses",
    "a protected member",
  );
  same(
    message("expr.privateMember", ["x", "A"]),
    "property 'x' is private and only accessible within class 'A'",
    "a private member",
  );
  same(
    message("expr.rcAwaitRead", ["read"]),
    "an Rc's 'read' callback can't 'await': the value stays marked as read until the callback returns, and code running meanwhile would find it so; finish the read, then await",
    "an Rc's read",
  );
});

test("JS interop messages choose between whole messages", () => {
  same(
    message("expr.handlerUnresolved", ["i64", "NewUser"]),
    "a route's handler can't be given a 'i64': it isn't the request, the router's state, a field of the state by its type, or a class implementing FromRequest, and the body, read as JSON, is already the 'NewUser'",
    "a handler parameter nothing gives",
  );
  same(
    message("expr.socketHostConnectArgs", [
      "TcpStream.connect",
      "TcpStream",
      "connect",
    ]),
    "'TcpStream.connect' takes a host address and a port, like 'TcpStream.connect(\"127.0.0.1\", 8080)', and may take an AbortSignal",
    "a connect taking a signal",
  );
  same(
    message("expr.spawnFunctionShared", ["spawnBlocking", "Rc<i64>"]),
    "'spawnBlocking' runs this function on another thread, so it must own everything it uses; it holds a 'Rc<i64>', which counts its owners without atomics, so only one thread may use it; use a 'shared' value instead",
    "a function holding an Rc",
  );
  same(
    message("expr.jsReadPromise", ["done", "Job"]),
    "reading property 'done' of 'Job' isn't supported yet: it holds a Promise, which Fish can give JS but not read back",
    "a Promise property",
  );
  same(
    message("expr.jsTakes", ["send", "Socket", "Rc<i64>", "why"]),
    "'send' of 'Socket' takes a 'Rc<i64>', which can't cross between Fish and JS yet: why",
    "a parameter that can't cross",
  );
  same(
    message("expr.raceEmpty", ["race"]),
    "'Promise.race' needs a Promise to wait for; an empty race never settles",
    "an empty race",
  );
  same(
    message("expr.helperPassesAcc", ["reduce"]),
    "'reduce' passes its callback the accumulator, the value and its index",
    "a reduce's callback",
  );
  same(
    message("expr.jsonClass", ["User", "read from", "User"]),
    "values of type 'User' can't be read from JSON: a class is read from JSON when it has '@derive(Json)', which 'User' doesn't",
    "a class without Json",
  );
});

test("builtin messages choose between whole messages", () => {
  same(
    message("expr.staticAlwaysThere", ["Map", "groupBy"]),
    "'Map' is always there, so 'Map.groupBy' is called without '?.'",
    "a static called with '?.'",
  );
  same(
    message("expr.bigWrapInteger", ["asIntN", "i64"]),
    "'BigInt.asIntN' wraps a bigint, not 'i64'; make one with 'BigInt(x)'",
    "an integer to wrap",
  );
  same(
    message("expr.objectReadSet", ["keys"]),
    "'Object.keys' reads an object's fields, and a Set has none; use the Set's own 'keys()'",
    "a Set's keys",
  );
  same(
    message("expr.inPlaceOption", ["add", "Atomic"]),
    "'add' works on the 'Atomic' where it lives, so call it on a variable or a field; narrow the Option with a check like 'if (x !== null)' instead of '!'",
    "an Atomic through '!'",
  );
  same(
    message("expr.mapForEachPasses", ["forEach"]),
    "'forEach' passes its callback each value and its key; JavaScript's last argument, the collection, isn't passed, since it is already borrowed",
    "a Map's forEach",
  );
  same(
    message("expr.tcpStreamNoMethod", ["TcpStream", "close"]),
    "'TcpStream' has no method 'close'; it has 'read', 'write', 'shutdown', 'clone', 'localAddr', 'peerAddr', 'setNoDelay', 'setKeepAlive', 'setReadTimeout' and 'setWriteTimeout', and dropping it closes it",
    "a TcpStream's methods",
  );
  same(
    message("expr.noArgsOrSignal", ["receive"]),
    "'receive' takes no arguments, and may take an AbortSignal",
    "a wait without arguments",
  );
  same(
    message("expr.newMapFrom", ["i64"]),
    "'new Map' takes an array of key and value pairs, as in 'new Map([[\"a\", 1]])', not 'i64'",
    "a Map from a number",
  );
  same(
    message("expr.bufferAllocArgs", ["allocUnsafe"]),
    "'Buffer.allocUnsafe' takes a size and an optional number to fill it with",
    "a Buffer's alloc",
  );
});

test("coercion messages choose between whole messages", () => {
  same(
    message("expr.argumentNotAssignable", ["string", "i64"]),
    "argument of type 'string' is not assignable to parameter of type 'i64'",
    "an argument that doesn't fit",
  );
  same(
    message("expr.returnNotAssignableInherited", ["B", "A", "B"]),
    "type 'B' is not assignable to return type 'A': 'B' inherits this method, and its 'this' return type is the receiver's own class, so return 'this'",
    "an inherited 'this' return",
  );
  same(
    message("expr.spliceStatement", ["i64", "AstStmt", "AstStmt"]),
    "a splice where a statement goes takes an 'AstStmt', not 'i64'",
    "a statement splice",
  );
  same(
    message("expr.changeRc", ["assign to", "c.n", "c"]),
    "cannot assign to 'c.n' because 'c' is an 'Rc', whose value every clone of it reads; change it inside 'c.update(...)'",
    "a field below an Rc",
  );
  same(
    message("expr.crossesCounted", ["Dyn<Job>", "Rc<i64>"]),
    "a 'Dyn<Job>' may cross to another thread, so it can't hold a 'Rc<i64>', which counts its owners without atomics, so only one thread may use it; use a 'shared' value instead",
    "an Rc crossing threads",
  );
  same(
    message("expr.dynUndeclaredMut", [
      "Counter",
      "Dyn<Count>",
      "bump",
      "Count",
    ]),
    "'Counter' can't be a 'Dyn<Count>': its method 'bump' changes its object, which 'Count' doesn't declare; declare 'this: Mut<this>' on it in the interface",
    "a mutating method a Dyn calls",
  );
  same(
    message("expr.optionalFunctionCall", []),
    "'this function' may be missing, since its type is optional; call it as 'this function?.()', or check it first",
    "an optional function",
  );
  same(
    message("expr.changeBelowReadOnly", ["assign to", "p.at.x", "at"]),
    "cannot assign to 'p.at.x' because 'at' is a read-only property",
    "a field below a read-only one",
  );
});

test("std method messages choose between whole messages", () => {
  same(
    message("expr.takesArgsOr", ["slice", "1", "2"]),
    "'slice' takes 1 or 2 arguments",
    "a range of arguments",
  );
  same(
    message("expr.takesArg", ["repeat", "1", "1"]),
    "'repeat' takes 1 argument",
    "one argument",
  );
  same(
    message("expr.tupleRangeElements", ["[i64, string?]", "1", "2", "3"]),
    "type '[i64, string?]' has 1 to 2 elements, but this literal has 3",
    "a tuple with optional elements",
  );
  same(
    message("expr.tupleAtLeastElement", ["[i64, ...string[]]", "1", "1", "0"]),
    "type '[i64, ...string[]]' has at least 1 element, but this literal has 0",
    "a tuple with a rest",
  );
  same(
    message("expr.regexLastIndexTest", ["'test'", "test"]),
    "a Fish regex keeps no 'lastIndex', so 'test' on a regex with the 'g' flag would start at 0 every time;  drop the flag",
    "a global regex's test",
  );
  same(
    message("expr.regexLastIndexExecSticky", ["'exec'", "exec"]),
    "a Fish regex keeps no 'lastIndex', so 'exec' on a regex with the 'y' flag would start at 0 every time; use 'matchAll' to go through every match, or drop the flag, or call 'execAt' with the position to match at",
    "a sticky regex's exec",
  );
  same(
    message("expr.parseNumberString", ["'Number'", "i64"]),
    "'Number' parses a string, not 'i64'; to convert a number, write 'x as f64'",
    "a number to parse",
  );
  same(
    message("expr.simdMaskNoOp", ["m32x4", "load", "4"]),
    "'m32x4' has no 'load'; make one with 'm32x4(...)' with its 4 lanes, 'm32x4.splat(x)'",
    "a mask's statics",
  );
  same(
    message("expr.arrayCallbackPassesAcc", ["reduce"]),
    "'reduce' passes its callback the accumulator, the element and its index; JavaScript's last argument, the array, isn't passed, since the array is already borrowed",
    "an array's reduce",
  );
  same(
    message("expr.typedNoStaticMake", ["Uint8Array", "frob"]),
    "'Uint8Array' has no static 'frob'; make one with 'new Uint8Array(...)', 'Uint8Array.from(xs)' or 'Uint8Array.of(...)'",
    "a typed array's statics",
  );
});

test("declaration and body messages choose between whole messages", () => {
  same(
    message("check.constArrowExtraNamedOne", ["1", "b"]),
    "the const's type passes 1 argument, so this arrow can't take 'b'",
    "one argument and a named parameter",
  );
  same(
    message("check.constArrowExtra", ["2", ""]),
    "the const's type passes 2 arguments, so this arrow can't take this parameter",
    "many arguments and a pattern",
  );
  same(
    message("check.lifetimeUndeclared", ["a", ""]),
    "cannot find lifetime 'a'; declare it as '<a extends Lifetime>'",
    "an undeclared lifetime",
  );
  same(
    message("check.awaitUsingSyncDisposer", ["r", "Res"]),
    "'r' can't be declared with 'await using': its type 'Res' has no async disposer to await at the end of the scope; declare 'async [Symbol.asyncDispose]()' in its class, or declare it with 'using', which runs its '[Symbol.dispose]()'",
    "a sync disposer only",
  );
  same(
    message("check.mustDeclareThrows", ["'f'", "Error", "'g()'"]),
    "'f' must declare 'throws Error' after its return type since 'g()' can throw 'Error', or catch it with try/catch",
    "a call that throws",
  );
  same(
    message("check.throwWrongFrom", [
      "string",
      "AppError",
      "'f'",
      "",
      "AppError",
    ]),
    "this 'throw' throws 'string', which isn't the 'AppError' that 'f' throws; convert it, or have 'AppError' implement 'From<string>'",
    "a throw a class could wrap",
  );
  same(
    message("check.abstractMustTake", ["area", "Shape", "i64"]),
    "'area' must take (i64), as 'Shape' declares it abstract",
    "an abstract method's parameters",
  );
  same(
    message("check.abstractReachDyn", ["Shape", "area", "main"]),
    "a value of the abstract class 'Shape' can't reach 'area' through a 'Dyn' here yet; pass a subclass's value instead, or give 'main' to each subclass",
    "an abstract reach through a Dyn",
  );
  same(
    message("check.genericOuterName", ["the nested function 'f'", "x"]),
    "the nested function 'f' is generic, so it is made apart from the function around it and can't use 'x' from there; pass it as a parameter, or declare it at the top level",
    "a generic nested function",
  );
});

test("type annotation messages choose between whole messages", () => {
  same(
    message("resolve.interfaceOneTypeArg", ["Box", "1", "2"]),
    "interface 'Box' expects 1 type argument, but got 2",
    "one type argument",
  );
  same(
    message("resolve.aliasTypeArgs", ["Pair", "2", "1"]),
    "type 'Pair' expects 2 type arguments, but got 1",
    "many type arguments",
  );
  same(
    message("resolve.mapArgs", ["Map"]),
    "'Map' takes its key and value types, like 'Map<string, i64>'",
    "a map's type arguments",
  );
  same(
    message("resolve.lengthArgs", ["MinLength"]),
    "'MinLength' takes a length as an integer that isn't negative, like 'MinLength<64>'",
    "a length refinement",
  );
  same(
    message("resolve.indexSignatureIntegerKey", []),
    "an index signature is keyed by 'string' so far; for keys of another type use a 'Map', or an array for consecutive numbers",
    "an integer key",
  );
  same(
    message("resolve.sharedCounted", ["Rc<i64>"]),
    "a 'shared' value is used from many threads at once, so it can't hold a 'Rc<i64>', which counts its owners without atomics, so only one thread may use it; use a 'shared' value instead",
    "a counted value shared",
  );
  same(
    message("resolve.channelBorrow", ["Ref<i64>"]),
    "a 'Channel' carries values to other tasks, so it can't carry a 'Ref<i64>', which borrows from where it was made",
    "a borrow sent",
  );
  same(
    message("resolve.varianceIn", ["T"]),
    "type parameter 'T' is marked 'in', so it can only be used where values go in, such as a parameter's type, not in a field or a return type; drop 'in' or write 'in out'",
    "an 'in' parameter misplaced",
  );
  same(
    message("resolve.unionGenericFunction", []),
    "a union can't hold a generic function type: that would box it in a Dyn, whose table holds one function, and a generic function is a family made one per call; give it one type, as '(x: i64) => i64', or take it as a parameter",
    "a generic function in a union",
  );
  same(
    message("typefns.notFieldOfMember", ["x", "A", "A | B"]),
    "'x' isn't a field of 'A', a member of 'A | B'",
    "a field missing from a union's member",
  );
  same(
    message("typefns.setKeyCompound", ["Point"]),
    "a 'Set' holds strings or numbers, or unions of their literals, not 'Point'; a tuple, or a class or an enum with '@derive(Hash, Eq)', is a key when everything in it is, and a float never is",
    "a set of objects",
  );
  same(
    message("typefns.mapKey", ["f64"]),
    "a 'Map' is keyed by strings or numbers, or unions of their literals, not 'f64'",
    "a float key",
  );
});

test("statement, destructuring and class messages choose between whole messages", () => {
  same(
    message("control.lazyPromiseSpawn", []),
    "this Promise does nothing until it's awaited, since Fish's promises are lazy; add 'await', or wrap the call in 'spawn(...)' for fire-and-forget",
    "a promise that can be spawned",
  );
  same(
    message("control.awaitUsingLeavesHidden", ["break", "r"]),
    "this 'break' leaves the scope of 'await using r' where another 'r' hides it, so its disposer can't be awaited here; give the inner 'r' another name",
    "a hidden 'await using'",
  );
  same(
    message("control.awaitUsingAfterLabel", ["for", "r", "outer"]),
    "this 'for' is written straight after a label, where the disposer of 'await using r' can't be awaited before it; put it in a block, as in 'outer: { ... }'",
    "a labeled loop",
  );
  same(
    message("classes.duplicateGetter", ["x"]),
    "duplicate getter 'x'",
    "a getter twice",
  );
  same(
    message("classes.overrideNoStaticMember", ["make", "Base"]),
    "'make' can't be marked 'override': 'Base' has no static member 'make' for it to replace",
    "a static override",
  );
  same(
    message("classes.implementsProtected", ["area", "Shape"]),
    "'area' implements a protected abstract member of 'Shape', so it must be public or protected",
    "a protected abstract member",
  );
  same(
    message("classes.disposerReturnsPromise", [
      "[Symbol.asyncDispose]",
      "'async [Symbol.asyncDispose](this: Mut<this>): Promise<void> { ... }'",
    ]),
    "a '[Symbol.asyncDispose]' method returns 'Promise<void>'; write it as 'async [Symbol.asyncDispose](this: Mut<this>): Promise<void> { ... }'",
    "an async disposer's shape",
  );
  same(
    message("locals.enumOuterName", ["E", "n"]),
    "the local enum 'E' can't use 'n' from the function around it, which it may outlive; use a constant from the top level",
    "a local enum",
  );
  same(
    message("locals.classBeforeDeclaration", ["C"]),
    "class 'C' is used before its declaration",
    "a local class used early",
  );
  same(
    message("bodies.macroMemberTopLevel", []),
    "a macro on a member applies in a top-level class",
    "a macro on a nested member",
  );
  same(
    message("destructuring.objectPattern", ["i64"]),
    "'{ ... }' destructures an object or an instance, not 'i64'",
    "braces that aren't arguments stay",
  );
});

test("generic, registry, operator, union and comptime messages choose between whole messages", () => {
  same(
    message("registry.overrideOptionalParam", ["m", "A.m", "1", "y"]),
    "'m' overrides 'A.m', which takes 1 parameter, so its parameter 'y' must be optional",
    "one parameter overridden",
  );
  same(
    message("registry.overrideOptionalParams", ["m", "A.m", "2", "z"]),
    "'m' overrides 'A.m', which takes 2 parameters, so its parameter 'z' must be optional",
    "parameters overridden",
  );
  same(
    message("registry.fromNeeded", ["AppError", "DbError"]),
    "class 'AppError' implements 'From<DbError>', so it needs 'static from(e: DbError): AppError'",
    "a From's static",
  );
  same(
    message("generics.constraint", ["string", "Shape"]),
    "type 'string' does not satisfy the constraint 'Shape'",
    "a constraint with no reason",
  );
  same(
    message("generics.constraintBecause", [
      "string",
      "Shape",
      "property 'area' is missing",
    ]),
    "type 'string' does not satisfy the constraint 'Shape': property 'area' is missing",
    "a constraint with a reason",
  );
  same(
    message("generics.neverEndsComptime", ["f"]),
    "instantiating 'f' never ends: each instance needs another with a different comptime value",
    "comptime recursion",
  );
  same(
    message("generics.expectsTypeArg", ["Box", "1", "2"]),
    "type 'Box' expects 1 type argument, but got 2",
    "one type argument",
  );
  same(
    message("unions.inNoKeysAn", ["i64"]),
    "'in' tests an object or a class instance for a key, and an 'i64' has none to test; narrow the value to an object first",
    "'an' before a vowel",
  );
  same(
    message("unions.inNoKeys", ["string"]),
    "'in' tests an object or a class instance for a key, and a 'string' has none to test; narrow the value to an object first",
    "'a' before a consonant",
  );
  same(
    message("unions.throughUnion", ["mutably borrow", "x", "A | B", ""]),
    "can't mutably borrow 'x' through 'A | B'; narrow it to one member first",
    "an action through a union",
  );
  same(
    message("keys.ofType", ["string"]),
    "a computed key has to be known while compiling, and this is a 'string'; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
    "a computed key's reason",
  );
  same(
    message("interfaces.missingStaticNotClass", [
      "parse",
      "{ x: i64 }",
      "Parse",
    ]),
    "static method 'parse' is missing in type '{ x: i64 }' but required in type 'Parse'; only a class has static methods",
    "a static method an object lacks",
  );
  same(
    message("comptime.needsItself", ["A", ""]),
    "'A' needs its own value to compute its value",
    "a const reading itself",
  );
  same(
    message("expr.udpGroupAddress", ["i64", "string", "joinMulticast"]),
    "'joinMulticast' takes a multicast group's address and may take the interface to use, like 'joinMulticast(\"239.1.2.3\")', not 'i64'",
    "a UDP group's address",
  );
});

test("ownership messages and notes choose between whole messages", () => {
  same(
    message("moves.movedOwner", ["a", "b"]),
    "'a' moved here: 'b' owns it now; use 'a.clone()' to keep a copy",
    "a move with the advice to clone",
  );
  same(
    message("moves.movedOwnerBare", ["a", "b"]),
    "'a' moved here: 'b' owns it now",
    "a move a clone wouldn't copy",
  );
  same(
    message("moves.usedAfterMoveEarlier", ["xs"]),
    "'xs' was moved, so it can't be used here (in an earlier pass through this loop)",
    "a move on an earlier pass",
  );
  same(
    message("moves.conflictHoldersMutably", ["use", "x", "x", "'a' and 'b'"]),
    "cannot use 'x' while 'a' and 'b' borrow 'x' mutably and are used later",
    "two mutable holders",
  );
  same(
    message("moves.lentMutablyEarlierUntilCall", ["x"]),
    "'x' is lent mutably here on an earlier pass through this loop, so it can't be used until the call returns",
    "a mutable loan from an earlier pass",
  );
  same(
    message("moves.outOfArrayClone", ["xs[0]"]),
    "'xs[0]' can't be moved out of its array; use 'xs[0].clone()' to take a copy, or 'pop()' to take the last element out",
    "an element with the advice to clone",
  );
  same(
    message("moves.storedPointsIntoNothing", ["this.r"]),
    "the stored reference points into 'this.r', but it may only point into nothing it was given",
    "a stored reference with no parameters",
  );
  same(
    message("match.uncoveredType", ["i64"]),
    "this match doesn't cover every 'i64'; add 'case _ =>' for the rest",
    "a type no case names",
  );
});

test("a note raised by key keeps its key and arguments, and is shown in English without FISH_LANG", () => {
  const n = noted("expr.usedHere", ["f"], 3, 5);
  same(n.message, "'f' is used here", "its message");
  same(
    `${n.key!} ${n.args!.join(",")}`,
    "expr.usedHere f",
    "its key and arguments",
  );
  if ((process.env.FISH_LANG ?? "") === "")
    same(
      noteSaid(n, {
        local: new Set<string>(),
        madeUp: new Map<string, string>(),
      }),
      n.message,
      "shown as raised",
    );
});

test("loader and manifest messages choose between whole messages", () => {
  same(
    message("modules.textWhole", ["./a.txt"]),
    'a file imported as text has its text as its only export; import it whole, as \'import data from "./a.txt" with { type: "text" }\'',
    "a text import's only export",
  );
  same(
    message("modules.bytesWhole", ["./a.bin"]),
    'a file imported as bytes has its bytes as its only export; import it whole, as \'import data from "./a.bin" with { type: "bytes" }\'',
    "a bytes import's only export",
  );
  same(
    message("modules.encodingOptionLiteral", ["readFile"]),
    "'readFile' takes its encoding as a literal, like { encoding: \"utf8\" }, so its type is known while compiling",
    "an encoding given in options",
  );
  same(
    message("modules.libNoDefault", ["default", "util", "src/lib.fsh", ""]),
    "the package 'util' has no default export in its lib src/lib.fsh",
    "a lib without a default export",
  );
  same(
    message("modules.fishPrefixMoved", ["fish:tar", "tar"]),
    "'fish:tar' names no module: std's modules are named 'std:'; this one is 'std:tar'",
    "a std module's old name",
  );
  same(
    message("manifest.notCapability", ["disk", '"net"']),
    "'disk' isn't a capability; 'capabilities' is a list of \"net\", as in capabilities = [\"net\"]",
    "an unknown capability",
  );
  same(
    message("manifest.stringExample", ["entry"]),
    "'entry' is a string, as in entry = \"...\"",
    "a string with its example",
  );
  same(
    message("workspace.memberOutside", ["/x"]),
    "the member at '/x' is outside the workspace; a member is a directory inside the workspace, or a pattern ending in one '*', as in members = [\"app\", \"crates/*\"]",
    "a member outside the workspace",
  );
  same(
    message("dependencies.cycle", ["b", "a", "a -> b"]),
    "'b' depends back on 'a': a -> b -> b; packages can't depend on each other in a cycle",
    "a dependency cycle",
  );
});

test("a manifest's errors are raised by key", () => {
  let raised = "";
  try {
    readManifest('[package]\nname = "Bad"\nversion = "0.1.0"\n', ".");
  } catch (e) {
    raised = `${e.key} | ${e.message}`;
  }
  same(raised, `manifest.nameRule | ${NAME_RULE}`, "an invalid package name");
});

test("interop, target and package-tool messages choose between whole messages", () => {
  same(
    message("component.cantPassType", []),
    "a component can't pass this type; its functions take and give sized numbers, boolean, string, arrays, options, and the records, enums and variants their file declares",
    "a component passing an unnamed type",
  );
  same(
    message("component.sameWitWorld", ["Calc", "calc", "calc"]),
    "the interface 'Calc' is 'calc' in WIT, as is the world, named after the file 'calc'; rename one",
    "an interface named as the world",
  );
  same(
    message("addon.wideIntegerJs", ["i128"]),
    "an addon can't pass an 'i128' to JavaScript; pass it as a bigint",
    "an addon's wide integer",
  );
  same(
    message("addon.holdsItselfPython", ["Node"]),
    "a Python module can't pass 'Node' to Python; it holds itself, which a Python value can't",
    "a Python module's type holding itself",
  );
  same(
    message("mobile.cantPass", ["Map"]),
    "a mobile module can't pass 'Map'; a mobile module passes integers, f32, f64, boolean and string",
    "a mobile module's type",
  );
  same(
    message("packing.readonlyField", ["Binary", "n"]),
    "'derive(Binary)' sets each field as it decodes, so 'n' can't be readonly",
    "a readonly field decoded",
  );
  same(
    message("js.namespaceImport", ["ns", "pkg"]),
    "'ns' from 'pkg' is a namespace, which can't be imported from a package yet",
    "a namespace from a package",
  );
  same(
    message("jsgen.statementKind", ["unsafe"]),
    "'unsafe' statements here are not supported on the js target yet",
    "a statement on the js target",
  );
  same(
    message("css.unclosedComment", ["app.css", "3"]),
    "the stylesheet 'app.css' that fish.toml names under [jsx] has a comment on line 3 that isn't closed",
    "an unclosed comment",
  );
  same(
    message("capabilities.ungrantedImportNpmThrough", [
      "a",
      "ffi",
      "left-pad",
      '"ffi"',
      "b",
      "dependencies",
    ]),
    "this program doesn't grant the dependency 'a' ffi, which it uses here, through its dependency 'b', by importing 'left-pad', an npm package; grant it in fish.toml with capabilities = [\"ffi\"] under [dependencies.a], or depend on something that doesn't need it",
    "a capability a dependency's dependency uses",
  );
  same(
    message("parseargs.defaultType", ["v", "boolean"]),
    "the option 'v' gives a boolean, so its default is a boolean too",
    "an option's default",
  );
  same(
    message("parseargs.objectType", ["'parseToml<T>(text)'"]),
    "'parseToml<T>(text)' reads an object type, an alias of one or an interface, written as its type argument",
    "a typed reader's type argument",
  );
  same(
    message("durable.untyped", ["x"]),
    "write the type of 'x', as in 'const x: T = await ...': a @durable function records what an await gives as JSON, and reads it back as that type",
    "an untyped await in a durable function",
  );
});

test("a component's errors are raised by key", () => {
  let raised = "";
  try {
    componentOf("function main() {}\n", "./calc.fsh", "calc", "calc");
  } catch (e) {
    raised = `${e.key} | ${e.message}`;
  }
  same(
    raised,
    `component.noMain | ${message("component.noMain", [])}`,
    "main in a component",
  );
});

test("sql template messages name columns and values by whole messages", () => {
  same(
    message("sql.cantCompare", [
      message("sql.columnText", ["u.name"]),
      message("sql.typeInteger", []),
    ]),
    "u.name, text, can't be compared with an integer",
    "a column compared with a number",
  );
  same(
    message("sql.cantBeGiven", [
      message("sql.columnBlob", ["users.avatar"]),
      message("sql.typeCondition", []),
    ]),
    "users.avatar, a blob column, can't be given a condition",
    "a condition given to a column",
  );
  same(
    message("sql.coalesceOneType", [
      message("sql.typeReal", []),
      message("sql.typeNull", []),
    ]),
    "coalesce() takes values of one type, not a real and NULL",
    "coalesce of two types",
  );
  same(
    message("sql.expectedTableNameToken", ["("]),
    "expected a table's name before '('",
    "a name expected before a token",
  );
  same(
    message("sql.unexpectedValue", []),
    "unexpected a value; a sql template is one statement",
    "a value after the statement",
  );
  same(
    message("sql.columnTypeSchema", ["schema.sql", "3", "on_off", "BOOLEAN"]),
    "schema.sql:3: the column 'on_off' is BOOLEAN, which Postgres and SQLite don't give back the same way; a sql template checks INTEGER, REAL, TEXT and BLOB columns and their other names",
    "a schema's line first",
  );
});

test("sql template errors are raised by key, a schema's with its file and line", () => {
  const at: Span = { start: 0, end: 1 };
  let raised = "";
  try {
    parseSchema(
      "create table t (a text);\ncreate table t (b text)",
      "schema.sql",
      at,
    );
  } catch (e) {
    raised = `${[e.key, ...e.args].join(" ")} | ${e.message}`;
  }
  same(
    raised,
    "sql.tableTwiceSchema schema.sql 2 t | schema.sql:2: the table 't' is created twice",
    "a table created twice",
  );
  try {
    checkQuery([], ["delete users"], at, []);
  } catch (e) {
    raised = `${[e.key, ...e.args].join(" ")} | ${e.message}`;
  }
  same(
    raised,
    "sql.expectedWordToken FROM users | expected FROM before 'users'",
    "a word expected before a token",
  );
});

test("macro, quote and test messages choose between whole messages", () => {
  same(
    message("macros.argumentRangeOneIndex", ["m", "0"]),
    "the macro 'm' takes 0 to 1 argument after what it is applied to, but this gives 0; a macro taking an index applies to a member or a parameter",
    "a macro taking an index, applied to a declaration",
  );
  same(
    message("macros.arguments", ["m", "2", "3"]),
    "the macro 'm' takes 2 arguments after what it is applied to, but this gives 3",
    "a macro given too many arguments",
  );
  same(
    message("macros.deriveUnknownForm", []),
    "'derive' knows 'Eq', 'Ord', 'Hash', 'Json', 'Binary', 'MessagePack', 'Cbor', 'Copy' and 'Default' so far; 'this' isn't one it can derive yet",
    "a derive that isn't a name",
  );
  same(
    message("macros.argumentDependsOnExpansionVia", ["made", "helper"]),
    "this argument uses 'made' through 'helper', which a macro makes or changes; a macro can't depend on an expansion",
    "an argument using an expansion",
  );
  same(
    message("macros.defaultTypeField", []),
    "'derive(Default)' needs the type of this field written to know its default",
    "a computed field with no type",
  );
  same(
    message("macros.parameterGaveNone", ["m"]),
    "a macro on a parameter gives the function back, changed as it likes, but 'm' gave none",
    "a parameter macro giving no function",
  );
  same(
    message("quote.unparsed", ["expected an expression"]),
    "this quote's text doesn't parse: expected an expression",
    "a quote that doesn't parse",
  );
  same(
    message("tests.caseValue", ["2"]),
    "this case gives 1 value but the test takes 2; give each parameter a value, or a default",
    "a case with one value",
  );
  same(
    message("tests.propertyRecursive", ["Tree"]),
    "a property's parameter can't be the recursive type 'Tree' yet; properties take numbers, booleans, strings, arrays, tuples, object types, unions of those and of literals, and aliases naming them",
    "a recursive property parameter",
  );
  same(
    message("fuzz.sameName", ["f", "a.fsh"]),
    "there is already a fuzz target named 'f' in 'a.fsh'; give each fuzz target a name of its own",
    "two fuzz targets with one name",
  );
  same(
    message("benches.async", []),
    "a benchmark can't be async; its body runs synchronously, many times over",
    "an async benchmark",
  );
  same(
    message("matchers.takesLength", ["toHaveLength"]),
    "'toHaveLength' takes the length to have",
    "a matcher's arguments",
  );
});

test("a test's errors are raised by key", () => {
  let raised = "";
  try {
    testOf(parse("test(1, () => {});\n", { last: 0 })[0]!);
  } catch (e) {
    raised = `${e.key} | ${e.message}`;
  }
  same(
    raised,
    `tests.shape | ${message("tests.shape", [])}`,
    "a test whose name isn't a string literal",
  );
});

test("warning, route and analysis messages choose between whole messages", () => {
  same(
    message("warnings.unusedParameter", ["x"]),
    "unused parameter 'x'; if it's intentional, name it '_x'",
    "an unused parameter",
  );
  same(
    message("warnings.unreachableAfterJump", ["return"]),
    "unreachable code after 'return'",
    "code after a jump",
  );
  same(
    message("warnings.unreachableAfterLoop", []),
    "unreachable code after a loop nothing breaks out of",
    "code after an endless loop",
  );
  same(
    message("warnings.blockingThrough", [
      "load",
      "readFileSync",
      "load -> readFileSync",
    ]),
    "'load' blocks the thread this async function runs on, by calling 'readFileSync' (load -> readFileSync); call it inside 'spawnBlocking(() => ...)' to run it on the blocking pool",
    "a call blocking through another",
  );
  same(
    message("warnings.deprecatedNote", ["old", "use new"]),
    "'old' is deprecated: use new",
    "a deprecation with its note",
  );
  same(
    message("routeclient.neverRuns", ["GET /users/:id"]),
    "this route never runs: the route for 'GET /users/:id' is tried first and takes every request it would; add the more specific route first",
    "a route that never runs",
  );
  same(
    message("openapi.leftOutClientOperation", ["PURGE"]),
    "this route is left out of the client: OpenAPI has no operation for the method 'PURGE'",
    "a route left out of a client",
  );
  same(
    message("nopanic.overflowIncrement", ["f", "u8", "256"]),
    "'@noPanic' function 'f' may panic here: adding 1 may overflow u8: its result may be 256",
    "an increment of one value",
  );
  same(
    message("nopanic.overflowIncrementRange", ["f", "u8", "1", "256"]),
    "'@noPanic' function 'f' may panic here: adding 1 may overflow u8: its result may be from 1 to 256",
    "an increment of a range",
  );
  same(
    message("nopanic.indexAtLeast", ["f", "0", "-1"]),
    "'@noPanic' function 'f' may panic here: the index may be -1, outside a length of at least 0; check it against '.length' first",
    "an index into an array",
  );
  same(
    message("nopanic.shiftRange", ["f", "i64", "63", "0", "64"]),
    "'@noPanic' function 'f' may panic here: shifting i64 by from 0 to 64 may overflow: the amount must be from 0 to 63",
    "a shift by a range",
  );
  same(
    message("codegen.notComputableIn", ["Lock<i64>", "{ l: Lock<i64> }"]),
    "'Lock<i64>' (in '{ l: Lock<i64> }') can't be computed while compiling: comptime makes numbers, booleans, strings, and arrays, fixed arrays, Maps, Sets, objects, instances, unions and enums of them",
    "a part comptime can't make",
  );
});

test("an edition directive's error is raised by key", () => {
  let raised = "";
  try {
    editionOf("// @fish-edition loose\n", undefined);
  } catch (e) {
    raised = `${e.key} | ${e.message}`;
  }
  same(
    raised,
    `migrate.directive | ${message("migrate.directive", [])}`,
    "an unknown edition",
  );
});

test("each form not supported yet is a whole message of its own", () => {
  for (const [key, text] of Object.entries(ENGLISH)) {
    if (key.startsWith("unsupported."))
      same(
        text.endsWith(" are not supported yet") ? "ends" : text,
        "ends",
        `'${key}'`,
      );
    if (key.startsWith("comptime.unsupported"))
      same(
        text.endsWith(" isn't supported in comptime code yet") ? "ends" : text,
        "ends",
        `'${key}'`,
      );
  }
  same(
    message("unsupported.localEnums", []),
    "local enums are not supported yet",
    "a form without arguments",
  );
  same(
    message("unsupported.optionalChainsCallingNamedMethods", ["Map"]),
    "optional chains calling 'Map' methods are not supported yet",
    "a form naming a type",
  );
  same(
    message("unsupported.intersectionsWithInteriors", []),
    "intersections with atomics, locks and cells are not supported yet",
    "an intersection's side",
  );
  same(
    message("unsupported.tupleTypesHoldingInfer", []),
    "tuple types holding 'infer' are not supported yet",
    "a type form holding 'infer'",
  );
  same(
    message("comptime.unsupportedOperatorOn", ["**", "i8"]),
    "'**' on 'i8' isn't supported in comptime code yet",
    "an operator comptime can't run",
  );
  same(
    message("comptime.unsupportedSetMethod", ["union"]),
    "calling 'union' on a Set isn't supported in comptime code yet",
    "a Set method comptime can't run",
  );
});

test("clone refusals, lint texts and comptime's refusals choose between whole messages", () => {
  same(
    message("expr.cloneInteriorHoldingAn", ["Atomic"]),
    "can't clone a value holding an 'Atomic', which is changed in place wherever it is shared; make a new one from what it holds",
    "a value holding an Atomic",
  );
  same(
    message("expr.cloneRustElements", ["map", "Conn"]),
    "'map' gives clones of the array's elements, and can't clone a Rust 'Conn' unless its class declares 'clone(): Conn', which calls its Clone",
    "an array method's clone of a Rust value",
  );
  same(
    message("migrate.strictStrings", ["=="]),
    "'==' becomes '===', as both sides are strings",
    "a loose comparison of strings",
  );
  same(
    message("migrate.varScopedCapturedInLoop", []),
    "'var' belongs to the whole function, and here that matters: a closure in the loop captures it; rename or move it, then use 'let' or 'const'",
    "a var a loop's closure captures",
  );
  same(
    message("migrate.guideG11Names", ["a", "b"]).slice(0, 47),
    "'a' and 'b' hold one value, changed through one",
    "two names for one value",
  );
  same(
    message("comptime.refusedRust", ["open"]),
    "the Rust function 'open' can't run while compiling: comptime code only computes values",
    "a Rust call while compiling",
  );
  same(
    message("reads.notListed", ["a.txt"]),
    "'a.txt' isn't listed under [comptime] reads in fish.toml; add a glob that matches it, as in reads = [\"a.txt\"]",
    "a file the globs don't list",
  );
});

test("a lint hit carries its message's key and arguments", () => {
  const src = "var a = 1;\n";
  let hits: Hit[] = [];
  try {
    hits = migrations(parseWithComments(src, { last: 0 }), src);
  } catch (e) {
    assert(false, e.message);
  }
  const said = hits
    .filter((h) => h.rule === "A1")
    .map((h) => `${h.key ?? ""} | ${h.message ?? ""}`)
    .join("\n");
  same(
    said,
    `migrate.varBecomesConst | ${message("migrate.varBecomesConst", [])}`,
    "a var nothing assigns again",
  );
});

test("a form not supported yet is refused by key", () => {
  const at: Span = { start: 3, end: 11 };
  const e = unsupported("unsupported.modifiers", at, ["abstract"]);
  same(
    `${e.code} ${e.key} ${e.args.join(",")} ${e.start}-${e.end} | ${e.message}`,
    "E0801 unsupported.modifiers abstract 3-11 | 'abstract' modifiers are not supported yet",
    "a modifier",
  );
});

test("every catalog's messages are English's, with the same arguments", () => {
  for (const [lang, catalog] of Object.entries(CATALOGS)) {
    for (const [key, text] of Object.entries(catalog)) {
      const english = ENGLISH[key];
      same(
        english === undefined ? "missing" : "present",
        "present",
        `${lang}'s '${key}' in English`,
      );
      if (english !== undefined)
        same(
          placeholders(text),
          placeholders(english!),
          `${lang}'s '${key}' arguments`,
        );
    }
  }
});

function placeholders(text: string): string {
  const none: string[] = [];
  let found = text.match(/\{\d+\}/g) ?? none;
  found.sort();
  return found.join(",");
}

// The key and arguments of the error parsing `src` throws, what it found, and its message.
function parsed(src: string): string {
  try {
    parse(src, { last: 0 });
    return "parsed";
  } catch (e) {
    return `${[e.key, ...e.args].join(" ")} | ${[e.found, ...e.foundArgs].join(" ")} | ${e.message}`;
  }
}
