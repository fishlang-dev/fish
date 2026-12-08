// The compiler's messages by key, and the language `FISH_LANG` picks them in. A message is raised
// with its English text, so everything that reads an error's message reads English; only where a
// message is shown does the chosen language's catalog give its text instead.

// Each message in English, the catalog every other language falls back to. `{0}`, `{1}` stand
// for the arguments a message is raised with, in order.
export const ENGLISH: Record<string, string> = {
  "lexer.octalEscape": "octal escapes are not allowed; use '\\x' or '\\u'",
  "lexer.invalidEscape": "invalid escape '\\{0}'",
  "lexer.unicodeEscapeRange": "unicode escape is out of range",
  "lexer.unterminatedTemplate": "unterminated template literal",
  "lexer.consecutiveSeparators": "multiple consecutive numeric separators are not permitted",
  "lexer.separatorHere": "numeric separators are not allowed here",
  "lexer.hexDigit": "hexadecimal digit expected",
  "lexer.octalDigit": "octal digit expected",
  "lexer.binaryDigit": "binary digit expected",
  "lexer.digit": "digit expected",
  "lexer.unterminatedRegex": "unterminated regular expression",
  "lexer.unclosedElement": "this element is never closed",
  "lexer.unterminatedString": "unterminated string literal",
  "lexer.unterminatedComment": "unterminated comment",
  "lexer.unexpectedCharacter": "unexpected character '{0}'",
  "parser.found": "{0}, found {1}",
  "parser.endOfFile": "end of file",
  "parser.stringLiteral": "a string literal",
  "parser.templateLiteral": "a template literal",
  "parser.token": "'{0}'",
  "parser.expected": "expected '{0}'",
  "parser.identifier": "expected an identifier",
  "parser.name": "expected a name",
  "parser.expressionEnd": "expected the end of the expression",
  "parser.typeEnd": "expected the end of the type",
  "parser.afterDecorators": "expected a class, function, type, interface or enum after decorators",
  "parser.classAfterDecorators": "expected a class after decorators",
  "parser.caseOrDefault": "expected 'case' or 'default'",
  "parser.catchOrFinally": "expected 'catch' or 'finally'",
  "parser.moduleName": "expected a module name",
  "parser.interfaceStatic": "an interface's static member is a method, as in 'static parse(s: string): this'",
  "parser.propertyName": "expected a property name",
  "parser.memberName": "expected a member name",
  "parser.type": "expected a type",
  "parser.expression": "expected an expression",
  "parser.parenthesisePower": "parenthesise the left side of '**'",
  "parser.rangeLiteral": "expected a literal after '..='",
  "parser.template": "expected a template",
  "parser.jsxName": "expected a tag's or an attribute's name",
  "parser.jsxValue": "expected an attribute's value, a string or '{...}'",
  "parser.jsxClose": "expected '</{0}>' to close '<{0}>', found '</{1}>'",
  "parser.jsxEmpty": "'<{0}>' has no content, so it is written '<{0} />'",
  "parser.nested": "this is nested too deeply to compile; split it into smaller parts",
  "parser.throwsDoc": "the JSDoc says '@throws {{0}}' but the function says 'throws {1}'; make them the same type, or keep one",
  "parser.blocking": "'@blocking' marks a function",
  "parser.throwLineBreak": "a line break is not allowed after 'throw'",
  "parser.pipeTopic": "the right side of '|>' must use the topic '%'",
  "parser.topicOutside": "'%' is only valid on the right of '|>'",
  "parser.methodTarget": "a method can't be a destructuring target",
  "parser.destructuringTarget": "invalid destructuring target",
  "parser.templateHoles": "a template pattern's holes are names or '_', as in `get ${path}`",
  "expr.abstractValue": "this would make a value of the abstract class '{0}', which only exists embedded in its subclasses; give this method to each subclass, or clone the subclass's value there",
  "expr.alwaysThere": "'{0}' is always there, so it is called without '?.'",
  "expr.arrayLength": "an array's length is an 'i64' or a 'usize', not '{0}'",
  "expr.arrayMethodCalled": "array methods can only be called, like 'a.{0}(...)'",
  "expr.assignUsing": "cannot assign to '{0}': it is declared with 'using', which keeps its value until its scope ends; declare another 'using' for another value",
  "expr.asyncDisposeByHand": "a '[Symbol.asyncDispose]' method is awaited where an 'await using' declaration's scope ends, so it can't be called by hand, which would dispose the value twice; declare the value with 'await using'",
  "expr.atLeastArgs": "expected at least {0} arguments, but got {1}",
  "expr.atLeastOneArg": "expected at least {0} argument, but got {1}",
  "expr.awaitNothing": "this Promise gives nothing once awaited, so its value can't be used",
  "expr.because": "{0}: {1}",
  "expr.bigIntArgs": "'BigInt' takes 1 argument",
  "expr.bigIntFloat": "'BigInt' takes an integer, not '{0}'; convert the float with 'as i64' first",
  "expr.bigIntInteger": "'BigInt' takes an integer, not '{0}'",
  "expr.bigintNoMethod": "'bigint' has no method '{0}'",
  "expr.bigintToStringArgs": "'toString' takes at most a radix",
  "expr.cGlobalConst": "'{0}' is a C global declared with 'declare const', which Fish only reads; declare it with 'declare let' to write it",
  "expr.cGlobalType": "the C global '{0}' can't be a '{1}'; a C global is a number, a boolean or a raw pointer like 'Ptr<u8>'",
  "expr.cStringArgs": "'cString' takes 1 argument",
  "expr.clockAlwaysThere": "'{0}' is always there, so '{1}()' is called without '?.'",
  "expr.clonesElements": "'{0}' gives clones of the array's elements, and {1}",
  "expr.collectionMethodCalled": "'{0}' methods can only be called, like 'm.{1}(...)'",
  "expr.conditionBoolean": "condition must be a boolean, not '{0}'; compare explicitly, e.g. 'n !== 0'",
  "expr.conditionOption": "condition must be a boolean, not the Option '{0}'; check it with '!== null'",
  "expr.consoleAssertArgs": "'console.assert' takes a condition, then what to print when it fails",
  "expr.consoleGroupEndArgs": "'console.groupEnd' takes no arguments",
  "expr.consoleGroupEndPlain": "'console.{0}' is called plainly, as in 'console.{0}()'",
  "expr.consoleLabelArgs": "'console.{0}' takes at most a label",
  "expr.consoleLabelPlain": "'console.{0}' is called plainly, as in 'console.{0}(\"label\")'",
  "expr.constant": "cannot {0} {1} is a constant",
  "expr.convertWithAs": "{0}; convert it with 'as {1}'",
  "expr.destructuringStatement": "a destructuring assignment can only be a statement of its own, as in '[a, b] = [b, a];', since its value can't be used here",
  "expr.dictionaryLoop": "a dictionary can't be looped over or spread, as a plain object can't; use 'Object.keys', 'Object.values' or 'Object.entries'",
  "expr.dictionaryNoMethods": "a dictionary has no methods, as a plain object has none; its keys are read as properties, like '{0}[k]'",
  "expr.dictionaryWriteStatement": "writing a dictionary's entry gives no value to use, so write it as a statement of its own",
  "expr.disposeByHand": "a '[Symbol.dispose]' method runs when its value is dropped, so it can't be called by hand, which would dispose the value twice; let the value go out of scope, or move it to where it should end",
  "expr.embeddedBase": "'{0}' extends '{1}' by embedding one, so it can't be used as '{1}'; extract an interface both classes implement",
  "expr.embeddedBaseCollection": "'{0}' extends '{1}' by embedding one, so it can't be used as '{1}'; take '{0}' itself, or hold the collection in a field and pass that",
  "expr.equalsShape": "'{0}.equals' is what '===' compares instances with, so it takes 'other: Ref<this>' and returns a boolean",
  "expr.expectedArgs": "expected {0} arguments, but got {1}",
  "expr.expectedOneArg": "expected {0} argument, but got {1}",
  "expr.fillArgs": "'new Array(n).fill(x)' makes n copies of x; it takes one length and one value",
  "expr.fillGenerator": "'new Array(n).fill(x)' puts a clone of x in every slot, and a generator can't be cloned: it runs once",
  "expr.fillNoTypeArg": "'fill' takes no type argument; write the element type on the array, as in 'new Array<u8>(n).fill(0)'",
  "expr.fillValue": "'new Array(n).fill(x)' can't be made from this value: {0}",
  "expr.fixedArrayNoMethod": "a FixedArray has no method '{0}' yet; loop over it with 'for...of', or read 'length'",
  "expr.fixedHolds": "type '{0}' holds {1} elements, but this literal has {2}",
  "expr.fixedHoldsOne": "type '{0}' holds {1} element, but this literal has {2}",
  "expr.forOfMutPlace": "'for...of mut' changes the array where it lives, so loop over a variable or a field; give the value a name first, as in 'let xs = ...;'",
  "expr.formatJson": "'%j' in a format isn't supported yet; pass 'JSON.stringify(x)' to '%s' instead",
  "expr.fromBase64Args": "'u8.fromBase64' takes a string and an optional options object, as in '{ alphabet: \"base64url\" }'",
  "expr.fromCStringArgs": "'fromCString' takes 1 argument",
  "expr.fromHexArgs": "'u8.fromHex' takes one string of hex digits",
  "expr.holdsOneValue": "'{0}' holds {1} value, but {2} were given",
  "expr.holdsValues": "'{0}' holds {1} values, but {2} were given",
  "expr.holdsValuesOneGiven": "'{0}' holds {1} values, but {2} was given",
  "expr.implicitParameterAssign": "'{0}' takes any value with the members of '{1}', which may have more, so it can't be given a '{2}'; declare 'let {0}2: {1} = {0}' to hold just those",
  "expr.importMeta": "meta properties are not supported yet; 'import.meta' is read through its members {0}, or destructured into them",
  "expr.inReflection": "'{0} in' can't be used: Fish has no run-time reflection, and a value's class is known while compiling",
  "expr.integerPowerFloat": "the exponent of '**' on an integer is a 'u32', which can't hold this; write the power as a float, like '2.0 ** -1'",
  "expr.integerPowerU32": "the exponent of '**' on an integer is a 'u32', as in Rust's 'pow', not '{0}'; convert it with 'as u32'",
  "expr.interfaceNoAlignment": "'{0}' is an interface, which describes values rather than being laid out, so it has no alignment",
  "expr.interfaceNoSize": "'{0}' is an interface, which describes values rather than being laid out, so it has no size",
  "expr.jsCallbackStatement": "a callback or a Promise written to property '{0}' goes to JS, so the assignment has no value to use; write it as a statement of its own",
  "expr.jsValueIndex": "a 'JsValue' could be anything, as an 'unknown' could, so its elements are read with 'at': '{0}.at(i)'",
  "expr.jsonAlwaysThere": "'JSON' is always there, so its functions are called without '?.'",
  "expr.lazyTopLevel": "'lazy' makes a top-level const initialised on its first use, as in 'const config = lazy(() => load())'",
  "expr.literalOverflowI64": "integer literal does not fit in i64",
  "expr.looseEquality": "'{0}' is not supported; use '{0}='",
  "expr.makeWithAs": "{0}; make one with 'as {1}'",
  "expr.matchesBindIf": "a 'matches' pattern can bind names only as the whole condition of an 'if', whose consequent has them; write '_' for the parts here",
  "expr.matchesBindPlace": "a 'matches' pattern binding names tests a variable or a field of one; put this value in a 'const' first",
  "expr.mathAlwaysThere": "'Math' is always there, so its functions are called without '?.'",
  "expr.mathConstant": "'Math.{0}' is a function, or not in Fish yet; the constants are {1}",
  "expr.measureArgs": "'{0}' takes the type it measures and no arguments, like '{0}<i64>()'",
  "expr.methodNotProperty": "'{0}' is a method of '{1}'; call it",
  "expr.methodValuePlace": "a method used as a value needs its object in a variable; write 'const o = ...' first, then use 'o.{0}'",
  "expr.moveOutOfReference": "can't move a value out of a reference to it, which only borrows it; use '.clone()' to hand over a copy",
  "expr.mutPtrOfMut": "'mutPtrOf' needs a 'Mut' reference, or a place that may change",
  "expr.negateUnsigned": "'{0}' is unsigned, so it can't be negated; convert it to a signed type with 'as' first",
  "expr.noArgs": "'{0}' takes no arguments",
  "expr.noEnumMember": "property '{0}' does not exist on enum '{1}'{2}",
  "expr.noOverlap": "this comparison appears to be unintentional because the types '{0}' and '{1}' have no overlap",
  "expr.noProperty": "property '{0}' does not exist on type '{1}'{2}",
  "expr.noReturnValue": "{0} does not return a value",
  "expr.noStaticProperty": "'{0}' has no static property '{1}'",
  "expr.noStringProperty": "property '{0}' does not exist on type 'string'{1}",
  "expr.noTypeArgs": "'{0}' takes no type arguments",
  "expr.nullPtrArgs": "'nullPtr' takes the type it points to, like 'nullPtr<u8>()'",
  "expr.nullishAssignStatement": "a '??=' assignment gives no value to use yet, so write it as a statement of its own",
  "expr.nullishNever": "the left side of '??' is a '{0}', which is never empty; '??' gives a default for an Option",
  "expr.numberConstant": "'Number.{0}' is a function, or not in Fish yet; the constants are {1}",
  "expr.onabortStatement": "setting 'onabort' gives no value to use, so write it as a statement of its own",
  "expr.oneArg": "'{0}' takes 1 argument",
  "expr.operatorOperand": "operator '{0}' cannot be applied to type '{1}'",
  "expr.operatorUnsupported": "operator '{0}' is not supported yet",
  "expr.overloadedValue": "'{0}' is overloaded, so it can't be used as a value yet; pass an arrow that calls it, as in '(x) => {0}(x)'",
  "expr.pointerPlace": "'{0}' needs a variable or a field to point at; a temporary is gone once its statement ends",
  "expr.powerOperands": "operator '**' cannot be applied to types '{0}' and '{1}'",
  "expr.propertyNotMethod": "'{0}' is a property of '{1}', not a method",
  "expr.rcUpdateFields": "inside an Rc's 'update', use '{0}' only through its fields: its interior-mutable parts are borrowed where they live, and another name for it could replace them",
  "expr.referenceParameter": "{0} a parameter holding a reference is not supported yet; copy it into a 'let'",
  "expr.regexUnknown": "{0} types its matches from the regex's pattern, which isn't known for a 'RegExp' kept here; call it where the regex is written, or pass the regex as a parameter",
  "expr.repointReference": "cannot point the reference parameter '{0}' elsewhere; it borrows what the caller passed, so declare a 'let' for another reference",
  "expr.satisfies": "type '{0}' does not satisfy the expected type '{1}'",
  "expr.setterNoGetter": "property '{0}' has a setter but no getter",
  "expr.sharedCapacity": "a shared value's array is read as a copy, so read its capacity inside '{0}.update(...)'",
  "expr.sharedReference": "cannot {0} '{1}{2}' because '{1}' is a shared reference ('Ref'), which only reads",
  "expr.sharedUpdateFields": "inside a shared value's 'update', use '{0}' only through its fields: other tasks borrow its interior-mutable parts without the lock, and another name for it could replace them",
  "expr.sleepArgs": "'sleep' takes how many milliseconds to wait, like 'sleep(250)', and may take an AbortSignal",
  "expr.spawnArgs": "'spawn' takes the Promise to run, like 'spawn(save(user))'",
  "expr.spawnAsync": "'spawn' can only be used inside an 'async' function, where the runtime is running",
  "expr.spawnBlockingArgs": "'spawnBlocking' takes the function to run, like 'spawnBlocking(() => hash(data))'",
  "expr.spawnBlockingAsync": "'spawnBlocking' can only be used inside an 'async' function, where the runtime is running",
  "expr.spawnBlockingParams": "'spawnBlocking' calls its function with no arguments, so it can't take parameters; capture what it needs instead",
  "expr.spawnBlockingSync": "'spawnBlocking' runs a synchronous function on a thread of its own; run async work with 'spawn' instead",
  "expr.spreadElements": "this spread gives '{0}' elements, which an array of '{1}' can't hold",
  "expr.spreadHere": "'...' spreads into an array literal, or as an argument into a rest parameter, as in 'function f(...xs: T[])'; it can't be used here yet",
  "expr.staticSetterStatement": "a static setter gives no value, so an assignment to it can only be a statement of its own",
  "expr.stringArgs": "'String' takes 1 argument",
  "expr.stringMethodCalled": "string methods can only be called, like 's.{0}(...)'",
  "expr.subarrayCopies": "subarray copies in Fish, so writes would not reach {0}; use 'slice()' for a copy you'll change, or write through {0} at an offset",
  "expr.superCallFirst": "'super(...)' can only be the first statement of a derived class's constructor",
  "expr.switchCaseDeclaration": "'{0}' is declared in another case of this switch, which jumping straight here skips; declare it before the switch",
  "expr.takesArgs": "'{0}' takes {1} arguments",
  "expr.takesPath": "'{0}' takes a path",
  "expr.takesPathAndBytes": "'{0}' takes a path and the bytes",
  "expr.taskGroupClosure": "cannot {0} '{1}': a task group's closure keeps the group it was called with; declare a 'let' for another group",
  "expr.thisBeforeFields": "'this' can't be used until every field is assigned",
  "expr.thisOutsideClass": "'this' can only be used inside a class",
  "expr.thisReadOnly": "cannot {0} 'this{1}' because 'this' is read-only here; declare 'this: Mut<this>'",
  "expr.throwingInitializer": "'{0}' is made by an initializer that can throw, which a read can't; catch the error inside the initializer",
  "expr.u8AlwaysThere": "'u8.{0}' is always there, so it is called without '?.'",
  "expr.u8NoStatic": "'u8' has no static '{0}'; decode text into a 'u8[]' with 'u8.fromBase64' or 'u8.fromHex'",
  "expr.u8NoTypeArgs": "'u8.{0}' takes no type arguments",
  "expr.unaryOperand": "operator '{0}' cannot be applied to '{1}'",
  "expr.uncomparable": "values of type '{0}' can't be compared with '{1}': {2}",
  "expr.unionMemberChoice": "can't choose which member of '{0}' this object goes into: a member holding references is chosen by its literal fields, like 'of: \"a\"', so give each member one and write its value here as a literal",
  "expr.unknownProperty": "an 'unknown' could hold anything, so it has no property '{0}' until it is narrowed; check what it holds first, with 'typeof', 'instanceof' or a type predicate",
  "expr.updateBrand": "operator '{0}' gives a '{1}', which a '{2}' is made from only with 'as'; write it as an assignment, like 'x = (x {3} 1) as {2}'",
  "expr.viewArgs": "'{0}' takes a pointer and a count of elements, like '{0}(p, n)'",
  "expr.viewElement": "'{0}' reads elements as C lays them out: numbers, booleans, raw pointers and '@c' structs, not '{1}'",
  "expr.viewFromPlace": "'viewFrom' borrows the variable holding its pointer, for as long as the view is used; put the pointer in a variable first",
  "expr.viewPointer": "'{0}' takes a raw pointer like 'Ptr<u8>' first, not '{1}'",
  "expr.worksWith": "{0} works with strings, numbers and booleans, not '{1}'{2}",
  "expr.yieldNowArgs": "'yieldNow' takes no arguments",
  "expr.yieldOutsideGenerator": "'yield' can only be used inside a 'function*'",
};

// The other languages' catalogs, by lowercase language tag (`de`, `pt-br`). A catalog need not
// hold every message: one it lacks is shown in English.
export const CATALOGS: Record<string, Record<string, string>> = {};

// `template` with each `{n}` replaced by the n-th of `args`; a brace not around an argument's
// number is left as written.
export function filled(template: string, args: Ref<string[]>): string {
  return template.replace(/\{(\d+)\}/g, (m, n: string) => {
    const i = parseInt(n);
    return i !== undefined && i! < (args.length as i64) ? args[i! as usize]! : m;
  });
}

// The English text of the message `key` with `args`; a key the catalog lacks is a compiler bug,
// and panics.
export function message(key: string, args: Ref<string[]>): string {
  return filled(ENGLISH[key]!, args);
}

// The language tags to look a `FISH_LANG` value up by, most specific first: `de_DE.UTF-8` gives
// `de-de` then `de`. POSIX's `C` and an empty value give none.
export function languages(lang: string): string[] {
  const tag = lang.split(".")[0]!.split("@")[0]!.replaceAll("_", "-").toLowerCase();
  if (tag === "" || tag === "c" || tag === "posix") return [];
  const base = tag.split("-")[0]!;
  return base === tag ? [tag] : [tag, base];
}

// The message `key` with `args` in the language `lang` names, from `catalogs`, or undefined when
// no catalog for it holds the message.
export function translated(key: string, args: Ref<string[]>, lang: string, catalogs: Ref<Record<string, Record<string, string>>>): string | undefined {
  for (const tag of languages(lang)) {
    const catalog = catalogs[tag];
    if (catalog === undefined) continue;
    const template = catalog![key];
    if (template !== undefined) return filled(template!, args);
  }
  return undefined;
}

// The message `key` with `args`, followed by `, found` and what was found instead, the message
// `found` with `foundArgs`, in the language `lang` names: undefined when no catalog for it holds
// any of the three, and English for each part one lacks.
export function translatedFound(key: string, args: Ref<string[]>, found: string, foundArgs: Ref<string[]>, lang: string, catalogs: Ref<Record<string, Record<string, string>>>): string | undefined {
  const head = translated(key, args, lang, catalogs);
  const tail = translated(found, foundArgs, lang, catalogs);
  const parts = [head ?? message(key, args), tail ?? message(found, foundArgs)];
  const whole = translated("parser.found", parts, lang, catalogs);
  if (head === undefined && tail === undefined && whole === undefined) return undefined;
  return whole ?? message("parser.found", parts);
}
