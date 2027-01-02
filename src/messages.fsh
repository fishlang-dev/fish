// The compiler's messages by key, and the language `FISH_LANG` picks them in. A message is raised
// with its English text, so everything that reads an error's message reads English; only where a
// message is shown does the chosen language's catalog give its text instead.

// Each message in English, the catalog every other language falls back to. `{0}`, `{1}` stand
// for the arguments a message is raised with, in order.
export const ENGLISH: Record<string, string> = {
  "lexer.leadingZero":
    "a number can't start with an extra '0'; for an octal number write '0o'",
  "lexer.octalEscape": "octal escapes are not allowed; use '\\x' or '\\u'",
  "lexer.invalidEscape": "invalid escape '\\{0}'",
  "lexer.unicodeEscapeRange": "unicode escape is out of range",
  "lexer.unterminatedTemplate": "unterminated template literal",
  "lexer.consecutiveSeparators":
    "multiple consecutive numeric separators are not permitted",
  "lexer.separatorHere": "numeric separators are not allowed here",
  "lexer.hexDigit": "hexadecimal digit expected",
  "lexer.hexFloatExponent": "hexadecimal float literal requires a 'p' exponent",
  "lexer.hexFloatCompat":
    "hexadecimal float literals are a Fish extension and aren't allowed in the TS-compat edition",
  "lexer.octalDigit": "octal digit expected",
  "lexer.binaryDigit": "binary digit expected",
  "lexer.digit": "digit expected",
  "lexer.unterminatedRegex": "unterminated regular expression",
  "lexer.unclosedElement": "this element is never closed",
  "lexer.unterminatedString": "unterminated string literal",
  "lexer.unterminatedComment": "unterminated comment",
  "lexer.unexpectedCharacter": "unexpected character '{0}'",
  "parser.found": "{0}, found {1}",
  "diag.followsFrom": "reported because this error came first: {0}",
  "diag.foldedOne":
    "1 more error follows from the errors above; pass '--all-errors' to show it",
  "diag.folded":
    "{0} more errors follow from the errors above; pass '--all-errors' to show them",
  "parser.endOfFile": "end of file",
  "parser.stringLiteral": "a string literal",
  "parser.templateLiteral": "a template literal",
  "parser.token": "'{0}'",
  "parser.expected": "expected '{0}'",
  "parser.identifier": "expected an identifier",
  "parser.name": "expected a name",
  "parser.expressionEnd": "expected the end of the expression",
  "parser.typeEnd": "expected the end of the type",
  "parser.afterDecorators":
    "expected a class, function, type, interface or enum after decorators",
  "parser.classAfterDecorators": "expected a class after decorators",
  "parser.caseOrDefault": "expected 'case' or 'default'",
  "parser.catchOrFinally": "expected 'catch' or 'finally'",
  "parser.moduleName": "expected a module name",
  "parser.interfaceStatic":
    "an interface's static member is a method, as in 'static parse(s: string): this'",
  "parser.propertyName": "expected a property name",
  "parser.memberName": "expected a member name",
  "parser.type": "expected a type",
  "parser.expression": "expected an expression",
  "parser.parenthesisePower": "parenthesise the left side of '**'",
  "parser.rangeLiteral": "expected a literal after '..='",
  "parser.template": "expected a template",
  "parser.regex": "expected a regex",
  "parser.jsxName": "expected a tag's or an attribute's name",
  "parser.jsxValue": "expected an attribute's value, a string or '{...}'",
  "parser.jsxClose": "expected '</{0}>' to close '<{0}>', found '</{1}>'",
  "parser.jsxEmpty": "'<{0}>' has no content, so it is written '<{0} />'",
  "parser.nested":
    "this is nested too deeply to compile; split it into smaller parts",
  "parser.throwsDoc":
    "the JSDoc says '@throws {{0}}' but the function says 'throws {1}'; make them the same type, or keep one",
  "parser.blocking": "'@blocking' marks a function",
  "parser.noPanic":
    "'@noPanic' marks a function with a body, which the checker proves can't panic",
  "parser.throwLineBreak":
    "a line break is not allowed after 'throw'; put the value thrown on the same line",
  "parser.pipeTopic": "the right side of '|>' must use the topic '%'",
  "parser.topicOutside": "'%' is only valid on the right of '|>'",
  "parser.methodTarget": "a method can't be a destructuring target",
  "parser.destructuringTarget": "invalid destructuring target",
  "parser.templateHoles":
    "a template pattern's holes are names or '_', as in `get ${path}`",
  "parser.inlineCold": "a function takes one '@inline' and one '@cold'",
  "parser.probe":
    "'@probe' marks a 'declare function', the tracepoint its calls fire, as in '@probe declare function requestDone(path: string, status: i64): void;'",
  "parser.weak": "'@weak' marks a top-level function or a 'declare function'",
  "parser.weakArg": "'@weak' takes no arguments",
  "parser.weakProbe": "'@weak' and '@probe' can't mark the same declaration",
  "parser.init": "'@init' marks a top-level function with a body",
  "parser.initArg": "'@init' takes no arguments",
  "parser.threadLocal": "'@threadLocal' marks a top-level 'let' declaration",
  "parser.threadLocalArg": "'@threadLocal' takes no arguments",
  "parser.musttail": "'@musttail' marks a 'return' call in tail position",
  "parser.musttailArg": "'@musttail' takes no arguments",
  "parser.tailcall": "'@tailcall' marks a function with a body",
  "parser.tailcallArg": "'@tailcall' takes no arguments",
  "parser.jumpTable": "'@jumpTable' marks a 'switch' statement",
  "parser.jumpTableArg": "'@jumpTable' takes no arguments",
  "control.musttailNotCall": "'@musttail' requires a direct or handler-table call in tail position",
  "control.musttailContext": "'@musttail' cannot be used inside an async function, generator, match arm, or try-finally block",
  "control.musttailThrows": "'@musttail' cannot be used in or call a function that throws",
  "control.musttailAbi": "'@musttail' caller and callee have incompatible calling conventions ({0})",
  "control.musttailSignature": "'@musttail' call signature '{0}' does not match caller signature '{1}'",
  "control.musttailScalar": "'@musttail' parameters and return type must be scalar or reference types, not '{0}'",
  "control.musttailDrop": "'@musttail' call cannot run while local '{0}' still needs to be dropped before returning",
  "control.musttailBorrow": "'@musttail' call cannot pass a reference to local '{0}' in the current frame",
  "control.jumpTableDiscriminant": "'@jumpTable' switch requires an integer discriminant, not '{0}'",
  "control.jumpTableCase": "'@jumpTable' switch requires compile-time integer literal cases",
  "control.jumpTableSparse": "'@jumpTable' switch cases are too sparse or few for a jump table (need at least 2 cases in a dense range up to 4096)",
  "parser.markFunction": "'@{0}' marks a function, a method or a class",
  "parser.hintsBody": "'@inline' and '@cold' mark a function with a body",
  "parser.mustUseNote":
    "'@mustUse' takes at most a note, as in '@mustUse(\"why\")'",
  "parser.budgetArg":
    "'@budget' takes '{ bytes: <non-negative integer> }', as in '@budget({ bytes: 4096 })'",
  "parser.budgetFunction": "'@budget' marks a function or method with a body",
  "parser.constantTime": "'@constantTime' marks a function or method with a body",
  "parser.constantTimeArg": "'@constantTime' takes no arguments",
  "parser.signalSafe": "'@signalSafe' marks a function, method, or 'declare function'",
  "parser.signalSafeArg": "'@signalSafe' takes no arguments",
  "parser.kernel": "'@kernel' marks a top-level non-async function with a body",
  "parser.kernelArg": "'@kernel' takes no arguments",
  "parser.noalloc": "'@noalloc' marks a function or method with a body",
  "parser.noallocArg": "'@noalloc' takes no arguments",
  "parser.contractArg": "'@{0}' takes one boolean expression, as in '@{0}(x > 0)'",
  "parser.contractTarget": "'@{0}' marks a function, method, or constructor with a body",
  "parser.contractAsync": "'@{0}' cannot mark an 'async' function or method",
  "parser.invariantTarget": "'@invariant' marks a class",
  "parser.markNames":
    "'@{0}' takes the names of warnings as strings, as in '@{0}(\"unused\")'",
  "parser.inlineArg":
    '\'@inline\' takes "always" or "never", or nothing for a hint the optimizer may pass over',
  "parser.noinlineArg": "'@noinline' takes no arguments",
  "parser.alignArg":
    "'@align' takes a positive power-of-two integer literal up to 536870912, as in '@align(16)'",
  "parser.alignDuplicate": "a declaration takes at most one '@align'",
  "parser.alignTarget":
    "'@align' marks a class, a '@c union', or an instance field",
  "parser.soaArg": "'@soa' takes no arguments",
  "parser.soaDuplicate": "a class takes at most one '@soa'",
  "parser.soaTarget": "'@soa' marks a class",
  "classes.soaC": "a '@c' struct or union cannot be '@soa'",
  "classes.soaExtends": "a '@soa' class cannot extend another class",
  "classes.soaAbstract": "an abstract class cannot be '@soa'",
  "classes.soaEmpty": "a '@soa' class must declare at least one instance field",
  "classes.soaDispose": "a '@soa' class cannot declare '[Symbol.dispose]'",
  "expr.soaBorrowElement":
    "cannot borrow an element of '@soa' array '{0}' as a reference; fields live in separate column arrays (borrow a field like 'arr[i].field' or copy the element instead)",
  "expr.soaMutForOf":
    "cannot mutably iterate over '@soa' array '{0}'; fields live in separate column arrays (index elements by position and mutate fields like 'arr[i].field = ...' instead)",
  "expr.soaDataPtr":
    "'{0}' does not support '@soa' array '{1}' because its fields live in separate column arrays (use a field column like 'arr.field' instead)",
  "expr.soaColArg":
    "'col' takes one string literal naming a field of '{0}', as in 'arr.col(\"x\")'",
  "expr.soaMethodUnsupported":
    "array method '{0}' is not supported on '@soa' array '{1}'",
  "expr.soaSpreadUnsupported":
    "spread syntax is not supported on '@soa' array '{0}'; iterate and push elements instead",
  "expr.soaPatternUnsupported":
    "array pattern matching is not supported on '@soa' array '{0}'; index elements by position instead",
  "parser.cUnionRequiresC": "a 'union' declaration requires '@c'",
  "parser.cUnionImplements": "a '@c union' can't implement interfaces",
  "expr.abortAnySignals":
    "'AbortSignal.any' takes a list of 'AbortSignal's, not '{0}'",
  "expr.abortControllerNoMethod":
    "'{0}' has no method '{1}'; it has 'abort' and 'signal'",
  "expr.abortListenerArgs":
    "'addEventListener' takes \"abort\" and the function to run, as in 'signal.addEventListener(\"abort\", () => cleanup())'",
  "expr.abortListenerEvent":
    'an AbortSignal only sends "abort"; \'addEventListener\' takes "abort" and the function to run, as in \'signal.addEventListener("abort", () => cleanup())\'',
  "expr.abortListenerSent":
    "'{0}' runs its function on whichever thread aborts the signal, so it must own everything it uses; it holds a '{1}', which may not cross to another thread; pass an owned value, or a clone",
  "expr.abortListenerType":
    "{2} takes a function of no arguments that gives nothing, not '{0}'",
  "expr.abortReason": "{2} takes its reason as a 'string', not '{0}'",
  "expr.abortReasonArgs":
    "'abort' takes at most a reason, as in 'controller.abort(\"timed out\")'",
  "expr.abortSignalAbortArgs":
    "'AbortSignal.abort' takes at most a reason, as in 'AbortSignal.abort(\"cancelled\")'",
  "expr.abortSignalNoMethod":
    "'{0}' has no method '{1}'; it has 'throwIfAborted', 'addEventListener', 'aborted', 'reason' and 'onabort'",
  "expr.abortSignalNoStatic":
    "'AbortSignal' has no static method '{0}'; it has 'timeout', 'any' and 'abort'",
  "expr.abortSignalTimeoutArgs":
    "'AbortSignal.timeout' takes how many milliseconds until it aborts, like 'AbortSignal.timeout(5000)'",
  "expr.abortSignalTimeoutAsync":
    "'AbortSignal.timeout' needs the async runtime's timer, which runs when 'main' is an async function",
  "expr.abortTimeoutMillis":
    "'AbortSignal.timeout' takes milliseconds as an 'i64', not '{0}'",
  "expr.abstractInstance":
    "cannot create an instance of the abstract class '{0}'",
  "expr.abstractValue":
    "this would make a value of the abstract class '{0}', which only exists embedded in its subclasses; give this method to each subclass, or clone the subclass's value there",
  "expr.accessorTypes":
    "the getter and setter of '{0}' must have the same type",
  "expr.alwaysThere": "'{0}' is always there, so it is called without '?.'",
  "expr.alwaysThereCall":
    "'{0}' is always there, so {1} is called without '?.'",
  "expr.alwaysThereIn":
    "'{0}' is always there in '{1}', so it is called without '?.'",
  "expr.argumentNotAssignable":
    "argument of type '{0}' is not assignable to parameter of type '{1}'",
  "expr.argumentNotHeld":
    "argument of type '{0}' is not assignable to '{2}', which holds '{1}'",
  "expr.armMismatch": "this arm's '{0}' doesn't fit the match's '{1}'",
  "expr.arrayBufferUsage": "'new ArrayBuffer(n)' takes its length in bytes",
  "expr.arrayCallbackPasses":
    "'{0}' passes its callback the element and its index; JavaScript's last argument, the array, isn't passed, since the array is already borrowed",
  "expr.arrayCallbackPassesAcc":
    "'{0}' passes its callback the accumulator, the element and its index; JavaScript's last argument, the array, isn't passed, since the array is already borrowed",
  "expr.arrayCallbackPromise":
    "'{0}' with a callback giving a Promise isn't supported yet; await each value in a 'for...of' loop instead",
  "expr.arrayChangeDynCopy":
    "'{0}' changes its array, and this one is read through a Dyn, which gives a copy; change it through a method",
  "expr.arrayChangePlace":
    "'{0}' changes its array, so call it on a variable or a field",
  "expr.arrayFillArgs": "'{0}' takes a value and an optional start and end",
  "expr.arrayFlatMapCallback":
    "'flatMap''s callback gives an array for each element, whose elements make up the result; this one gives '{0}'",
  "expr.arrayFromAsyncArgs":
    "'Array.fromAsync' takes what to collect; map the array it gives, as in '(await Array.fromAsync(g)).map(f)'",
  "expr.arrayFromAsyncAwaited":
    "'Array.fromAsync' over Promises is awaited where it is called, as in 'await Array.fromAsync([a(), b()])'",
  "expr.arrayFromAsyncSource":
    "'Array.fromAsync' collects an async generator or an array of Promises, not '{0}'; use 'Array.from' for the values already there",
  "expr.arrayFromArgs":
    "'Array.from' takes what to make the array from, and an optional function mapping each value",
  "expr.arrayFromLength":
    "'Array.from({ length: n })' alone would hold n undefined values, which Fish has no way to make; give it a function, as in 'Array.from({ length: n }, (_, i) => i)'",
  "expr.arrayFromSource":
    "'Array.from' makes an array from an array, a string, a generator, an iterable class or '{ length: n }', not '{0}'",
  "expr.arrayFromTypeArgs":
    "'Array.from' takes no type argument; its element type is what the source holds, or what the map function gives",
  "expr.arrayIndexUsize": "an array's index is a 'usize', not '{0}'",
  "expr.arrayIsArrayArgs": "'Array.isArray' takes the value to test",
  "expr.arrayLength": "an array's length is an 'i64' or a 'usize', not '{0}'",
  "expr.arrayMethodCalled":
    "array methods can only be called, like 'a.{0}(...)'",
  "expr.arrayNoMethod": "arrays have no method '{0}' yet{1}",
  "expr.arrayNoStatic":
    "'Array' has no '{0}'; arrays are made with 'Array.of', 'Array.from' or 'new Array(n).fill(x)'",
  "expr.arrayOfTypeArgs":
    "'Array.of' takes one type argument, its element type",
  "expr.asBigint": "'{0}' converts to a bigint with 'BigInt(x)', not 'as'",
  "expr.asBorrowed":
    "'as' can't take the value out of '{0}', which only borrows it; use '.clone()' for a copy",
  "expr.asCantConvert": "'{0}' can't be converted to '{1}' with 'as'",
  "expr.asNarrow":
    "'as' can't narrow '{0}' to '{1}', since nothing would check it while the program runs; narrow it with a check, like 'typeof', 'instanceof' or '!== null'",
  "expr.asNeither":
    "'{0}' can't be converted to '{1}' with 'as', since neither fits the other",
  "expr.asNumberIn":
    "'{1}' may hold a '{0}', which 'as' can't make one of '{2}'; cast to one number type",
  "expr.asOneRefinement":
    "'as' can't narrow '{0}' to '{1}', since nothing would tell what it refines while the program runs; check for its other members first, then cast to one refinement, which is checked, as in '{2}'",
  "expr.assertArgs":
    "'assert' takes a condition and an optional message, as in 'assert(n > 0, \"n is positive\")'",
  "expr.assertMessage": "an assertion's message is a string, not '{0}'",
  "expr.assignTarget": "can only assign to a variable or a field",
  "expr.assignMayBeNull":
    "can't assign through '!' to what may be null here; check that it isn't null first, as in 'if (x !== null)', and leave out the '!'",
  "expr.assignThroughUnion":
    "can't assign to '{0}' through '{1}'; narrow it to one member first{2}",
  "expr.assignUsing":
    "cannot assign to '{0}': it is declared with 'using', which keeps its value until its scope ends; declare another 'using' for another value",
  "expr.assumeInitializedNeedsArray":
    "'assumeInitialized' needs an array, not '{0}'",
  "expr.assumeInitializedNeedsMut":
    "'assumeInitialized' needs a 'Mut' array reference or a mutable array",
  "expr.assumeInitializedTypeArgs":
    "'assumeInitialized' takes at most one type argument",
  "expr.asyncCapturesPinned":
    "this async function captures '{0}', which holds an Atomic, a Lock, a Semaphore or a JoinHandle; each call works on its own copy of what it captures, which would split that state, so capture a shared value holding it instead, like 'shared({ count: new Atomic(0) })'",
  "expr.asyncDisposeByHand":
    "a '[Symbol.asyncDispose]' method is awaited where an 'await using' declaration's scope ends, so it can't be called by hand, which would dispose the value twice; declare the value with 'await using'",
  "expr.asyncIteratorGives":
    "'[Symbol.asyncIterator]' of '{0}' has to give an async generator, not '{1}'; write it as one, as in 'async *[Symbol.asyncIterator](): AsyncGenerator<string> { yield \"a\"; }'",
  "expr.asyncLocalRun":
    "this callback gives a Promise, which runs only once awaited, after 'run' has ended; write it as an async arrow, as in 'als.run(store, async () => await work())', so the store is kept across its awaits",
  "expr.asyncNextAwaited":
    "an async generator's 'next()' is awaited where it is called, as in 'await g.next()'",
  "expr.asyncStoreCopies":
    "an AsyncLocalStorage's store must be a type that copies or a 'shared<T>', since 'getStore' gives a copy, and a '{0}' doesn't copy; hold it as 'AsyncLocalStorage<shared<{0}>>'",
  "expr.atArgs": "'at' takes a position, like 'at(-1)' for the last element",
  "expr.asmClobberInvalid":
    "'asm' clobber '{0}' is invalid; use a register or barrier name like 'memory', 'cc' or 'x0'",
  "expr.asmClobbersArray":
    "'asm' option 'clobbers' must be an array of string literals",
  "expr.asmConstraintInvalid": "'asm' {0} constraint '{1}' is invalid: {2}",
  "expr.asmConstraintLiteral": "'asm' {0} constraint must be a string literal",
  "expr.asmDirectNeedsOut":
    "'asm<T>' with a return type requires an 'out' constraint string like 'out: \"=r\"'",
  "expr.asmDirectOutString":
    "'asm<T>' with a return type takes a single 'out' constraint string, not an array",
  "expr.asmInArray":
    "'asm' option 'in' must be an array of '[constraint, value]' pairs",
  "expr.asmOptionDuplicate": "'asm' option '{0}' was specified more than once",
  "expr.asmOptionInvalid":
    "'asm' option must be a literal property, not a spread, shorthand or computed key",
  "expr.asmOptionUnknown":
    "'asm' has no option '{0}'; valid options are 'in', 'out', 'clobbers' and 'volatile'",
  "expr.asmOptionsObject":
    "'asm' options must be an object literal like '{ in: [...], out: [...], clobbers: [...], volatile: true }'",
  "expr.asmOutArray":
    "'asm' option 'out' must be an array of '[constraint, target]' pairs (or pass a type argument 'asm<T>' for a direct output string)",
  "expr.asmPair":
    "'asm' {0} entry must be a 2-element '[constraint, {1}]' array literal",
  "expr.asmScalarType":
    "'asm' {0} must be a numeric, boolean or raw pointer type, not '{1}'",
  "expr.asmTemplateEmpty":
    "'asm' template cannot be empty without operands or clobbers",
  "expr.asmTemplateLiteral": "'asm' template must be a string literal",
  "expr.asmTemplateOperand":
    "'asm' template references operand '${0}', but only {1} operand(s) were provided",
  "expr.asmTypeArgs":
    "'asm' takes at most one type argument (the return type for a direct output)",
  "expr.asmVolatileBoolean":
    "'asm' option 'volatile' must be a boolean literal ('true' or 'false')",
  "expr.atBindingNotCopy":
    "'{0}' isn't Copy, so it can't be bound by '@' and by names inside the pattern both; match a reference to it, or bind only one",
  "expr.atLeastArgs": "expected at least {0} arguments, but got {1}",
  "expr.atLeastOneArg": "expected at least {0} argument, but got {1}",
  "expr.atomicFenceTypeArgs": "'atomicFence' takes no type arguments",
  "expr.atomicInteger": "'{0}' needs an integer 'Atomic', not '{1}'",
  "expr.atomicIntegerOrBoolean":
    "'{0}' needs an integer or boolean 'Atomic', not '{1}'",
  "expr.atomicNoMethod":
    "'Atomic' has no method '{0}'; it has 'load', 'store', 'add', 'sub', 'max', 'min', 'and', 'or', 'xor', 'exchange' and 'compareExchange'",
  "expr.atomicOrderFailure":
    "'{0}' cannot use '{1}' as its failure ordering; failure orderings allow 'relaxed', 'acquire' or 'seq_cst'",
  "expr.atomicOrderFailureStronger":
    "'{0}' failure ordering '{1}' cannot be stronger than success ordering '{2}'",
  "expr.atomicOrderFence":
    "'{0}' cannot use '{1}' ordering; fences allow 'acquire', 'release', 'acq_rel' or 'seq_cst'",
  "expr.atomicOrderLiteral":
    "'{0}' needs a string literal memory ordering ('relaxed', 'acquire', 'release', 'acq_rel' or 'seq_cst')",
  "expr.atomicOrderLoad":
    "'{0}' cannot use '{1}' ordering; atomic loads allow 'relaxed', 'acquire' or 'seq_cst'",
  "expr.atomicOrderStore":
    "'{0}' cannot use '{1}' ordering; atomic stores allow 'relaxed', 'release' or 'seq_cst'",
  "expr.atomicOrderUnknown":
    "unknown memory ordering '{0}'; expected 'relaxed', 'acquire', 'release', 'acq_rel' or 'seq_cst'",
  "expr.atomicRawInteger": "'{0}' needs an integer pointer target, not '{1}'",
  "expr.atomicRawIntegerOrBoolean":
    "'{0}' needs an integer or boolean pointer target, not '{1}'",
  "expr.atomicRawKind":
    "'{0}' needs an integer, boolean or pointer target, not '{1}'",
  "expr.atomicRawNeedsPtr": "'{0}' takes a raw pointer, not '{1}'",
  "expr.atomicRawWide": "'{0}' does not support 128-bit integer '{1}'",
  "expr.awaitHere":
    "'await' isn't supported here yet: past a '&&', '||', '??', '?:' or '?.', in a loop's condition or a match, or after a call or an assignment in the same statement; give its value a name first, as in 'const x = await ...;'",
  "expr.awaitNothing":
    "this Promise gives nothing once awaited, so its value can't be used",
  "expr.awaitOutsideAsync":
    "'await' can only be used inside an 'async' function",
  "expr.awaitPromise":
    "'await' needs a Promise, like an async function's call, not '{0}'",
  "expr.because": "{0}: {1}",
  "expr.bigIntArgs": "'BigInt' takes 1 argument",
  "expr.bigIntFloat":
    "'BigInt' takes an integer, not '{0}'; convert the float with 'as i64' first",
  "expr.bigIntInteger": "'BigInt' takes an integer, not '{0}'",
  "expr.bigWrapArgs": "'BigInt.{0}' takes a bit count and a bigint",
  "expr.bigWrapInteger":
    "'BigInt.{0}' wraps a bigint, not '{1}'; make one with 'BigInt(x)'",
  "expr.bigWrapValue": "'BigInt.{0}' wraps a bigint, not '{1}'",
  "expr.bigintNoMethod": "'bigint' has no method '{0}'",
  "expr.bigintToStringArgs": "'toString' takes at most a radix",
  "expr.symbolArgs": "'Symbol' takes at most 1 argument",
  "expr.symbolDesc":
    "'Symbol' description must be a string, number, or undefined, not '{0}'",
  "expr.symbolForArgs": "'Symbol.for' takes 1 argument",
  "expr.symbolForKey": "'Symbol.for' takes a string key, not '{0}'",
  "expr.symbolKeyForArgs": "'Symbol.keyFor' takes 1 argument",
  "expr.symbolKeyForSym": "'Symbol.keyFor' takes a symbol, not '{0}'",
  "expr.symbolNoMethod": "'symbol' has no method '{0}'",
  "expr.symbolMethodArgs": "'symbol.{0}' takes no arguments",
  "expr.symbolMethodCalled": "'symbol.{0}' is a method; call it with '()'",
  "expr.symbolNotConstructor":
    "'Symbol' is not a constructor; call 'Symbol()' without 'new'",
  "expr.symbolDescriptionReadOnly": "'symbol.description' is read-only",
  "expr.binarySearchArgs":
    "'binarySearch' takes the value to find and an optional comparator like '(a, b) => a - b'",
  "expr.binarySearchNeedsComparator":
    "'binarySearch(x)' without a comparator compares numbers and strings, not '{0}'; give a comparator like '(a, b) => a.n - b.n'",
  "expr.bitCount": "a bit count is an 'i64', not '{0}'",
  "expr.bufferAllocArgs":
    "'Buffer.{0}' takes a size and an optional number to fill it with",
  "expr.bufferByteLengthArgs":
    "'Buffer.byteLength' takes a string, and an optional encoding",
  "expr.bufferByteLengthEncoding":
    "'Buffer.byteLength' counts UTF-8 here; leave the encoding out, or take the length of 'Buffer.from(s, encoding)'",
  "expr.bufferCompareArgs": "'Buffer.compare' takes the two Buffers to compare",
  "expr.bufferCompareWith": "'{0}' takes the Buffer to compare with",
  "expr.bufferConcatArgs":
    "'Buffer.concat' takes an array of Buffers and an optional total length",
  "expr.bufferCopyArgs":
    "'copy' takes the Buffer to copy into, and an optional target start, source start and source end",
  "expr.bufferFromArgs":
    "'Buffer.from' takes a string and an optional encoding, or the bytes to copy",
  "expr.bufferFromEncoding":
    "'Buffer.from' takes an encoding only with a string; bytes are copied as they are",
  "expr.bufferMethodUnsupported":
    "'buf.{0}' isn't supported yet; a Buffer has toString, equals, compare, write, copy, the swaps and the read and write methods, and the methods of a Uint8Array",
  "expr.bufferNoEncoding": "Buffer has no encoding '{0}' here; use one of {1}",
  "expr.bufferSearchArgs":
    "'{0}' takes the text to find and an optional offset",
  "expr.bufferStaticUnsupported": "{0} isn't supported yet; Buffer has {1}",
  "expr.bufferToStringArgs":
    "'toString' takes an optional encoding, start and end",
  "expr.bufferWriteArgs":
    "'write' takes a string, then an optional offset, length and encoding",
  "expr.bufferWriteValueArgs":
    "'{0}' takes the value to write and an optional offset",
  "expr.bytesEncode": "'{0}' encodes bytes, a 'u8[]', not '{1}'",
  "expr.bytesU8": "the bytes are a 'u8[]', not '{0}'",
  "expr.cCallbackDefaults":
    "'{0}' can't be called from C, which passes every argument and has no defaults",
  "expr.cCallbackKind":
    "'{0}' can't be called from C: a C function pointer names a plain top-level Fish function, not a generic, async, throwing, overloaded or C function, or a generator",
  "expr.cCallbackType":
    "'{0}' doesn't match the C function pointer type '{1}': its parameters and result must be those types exactly",
  "expr.cFunctionPointer":
    "C takes a function pointer here, which is the name of a top-level function of type '{0}'; an arrow or a local function has no C function to point at",
  "expr.cGlobalConst":
    "'{0}' is a C global declared with 'declare const', which Fish only reads; declare it with 'declare let' to write it",
  "expr.cGlobalType":
    "the C global '{0}' can't be a '{1}'; a C global is a number, a boolean or a raw pointer like 'Ptr<u8>'",
  "expr.cStringArg": "'cString' takes a string, not '{0}'",
  "expr.cStringArgs": "'cString' takes 1 argument",
  "expr.cStringPauses":
    "in an async function or a generator, 'cString' is given straight to a C function, as in 'unsafe { strlen(cString(s)) }': its buffer is freed as that statement ends, before any 'await' or 'yield', so its pointer can't be kept",
  "expr.cVariadicArg":
    "a C function's variadic argument can't be a '{0}'; C takes numbers, booleans and raw pointers like 'Ptr<u8>' there",
  "expr.callIntegerType":
    "{0} takes an integer, not '{1}'; a float converts with 'as', which rounds toward zero and saturates",
  "expr.callNoArg": "{0} takes no argument",
  "expr.callNoTypeArg": "{0} takes no type argument",
  "expr.callNoTypeArgs": "{0} takes no type arguments",
  "expr.callNumbers": "{0} takes one or more numbers",
  "expr.callNumbersOneType":
    "{0} takes numbers of one type, but got '{1}' and '{2}'; convert one with 'as'",
  "expr.callOneInteger": "{0} takes one integer",
  "expr.callOneNumber": "{0} takes one number",
  "expr.callOneString": "{0} takes one string",
  "expr.callSharedReference":
    "cannot call '{0}' on '{1}' because it is a shared reference ('Ref'), which only reads",
  "expr.callTakesNumber": "{0} takes a number, not '{1}'",
  "expr.callTakesNumbers": "{0} takes numbers, not '{1}'",
  "expr.callThreeNumbers": "{0} takes three numbers",
  "expr.callTwoNumbers": "{0} takes two numbers",
  "expr.callbackArgRequired":
    "'{0}' always passes its callback this argument, so the parameter can't be optional or have a default",
  "expr.callbackLendsNamed":
    "'{0}' lends its callback {1}, and '{2}' takes its own '{3}'; write '{4}', or have '{2}' take a '{5}'",
  "expr.callbackPassesType": "'{0}' passes its callback {1} here, not {2}",
  "expr.callbackPromise":
    "'{0}' with a callback giving a Promise isn't supported yet",
  "expr.callbackRunsOnce":
    "'{0}' calls {1}, but this closure moves '{2}' out, so it can run only once; clone it inside instead",
  "expr.calledHere": "'{0}' is called here",
  "expr.cannotFindName": "cannot find name '{0}'{1}",
  "expr.cantMatch": "'{0}' can't match a '{1}'",
  "expr.cantThrowHere": "type '{0}' can't be thrown here: {2} throws '{1}'",
  "expr.capacitySet":
    "an array's 'capacity' can't be set; use 'reserve(n)' to make room, or 'shrinkToFit()' to give it back",
  "expr.cellGetCopy":
    "'get' copies what a Cell holds, which a '{0}' can't be; use 'replace' to take it out and put another in",
  "expr.cellNoMethod":
    "'Cell' has no method '{0}'; it has 'get', 'set', 'replace', 'update' and 'swap'",
  "expr.cellUpdateCopy":
    "'update' passes its callback a copy of what the Cell holds, which a '{0}' can't be; use 'replace' to take it out and put another in",
  "expr.changeBelowReadOnly":
    "cannot {0} '{1}' because '{2}' is a read-only property",
  "expr.changeDynCopy":
    "cannot {0} this: it is part of a value read through a Dyn, which gives a copy, so the change would be lost; change it through a method",
  "expr.changeInUpdateBorrowed":
    "cannot {0} '{1}' inside 'update': '{2}' is borrowed where it lives, outside 'update', so it changes only through its own methods",
  "expr.changeInUpdateUnlocked":
    "cannot {0} '{1}' inside 'update': other tasks borrow '{2}' without the lock, so it changes only through its own methods",
  "expr.changeRc":
    "cannot {0} '{1}' because '{2}' is an 'Rc', whose value every clone of it reads; change it inside '{2}.update(...)'",
  "expr.changeReadOnly": "cannot {0} '{1}' because it is a read-only property",
  "expr.changeReadOnlyValue": "cannot {0} '{1}' because '{2}' is read-only",
  "expr.changeShared":
    "cannot {0} '{1}' because '{2}' is shared between threads; change it inside '{2}.update(...)'",
  "expr.changeHeldAs":
    "cannot {0} '{1}' here: this call's argument holds '{2}' there, and what is written as '{3}' may not be one; give the parameter's field the type '{2}'",
  "expr.changeLeftOut":
    "cannot {0} '{1}' here: in this call '{2}' is a '{3}', which has no '{4}' to change; pass a value whose type has '{4}'",
  "expr.changeInUnknown":
    "can't change '{0}' in place here, since an 'unknown' may hold a number as another kind than the one it is read as; assign it a new value instead, as in '{0} = {0} + 1'",
  "expr.changeThroughRef":
    "cannot {0} '{1}' because '{2}' is a shared reference ('Ref'), which only reads",
  "expr.changeWholeBorrowed":
    "cannot {0} '{1}' as a whole inside 'update': its interior-mutable fields are borrowed where they live, outside 'update'; change its other fields one by one",
  "expr.changesPauseCopy":
    "cannot {0} '{1}' here, because what this statement waits for may give it another value first and the change would be to a copy; give the awaited or yielded value a name in a statement of its own first, as in 'const x = await ...;'",
  "expr.changeWholeUnlocked":
    "cannot {0} '{1}' as a whole inside 'update': other tasks borrow its interior-mutable fields without the lock; change its other fields one by one",
  "expr.changeWrapped":
    "cannot {0} this through an 'as', a 'satisfies' or an 'unsafe', which may give a copy of it; take the wrapper off",
  "expr.channelArgs":
    "'Channel' takes how many values it holds before 'send' waits, as in 'new Channel<string>(8)', or nothing for no limit",
  "expr.channelNoMethod":
    "'{0}' has no method '{1}'; it has 'send', 'receive', 'trySend', 'tryReceive', 'close' and 'clone'",
  "expr.channelType":
    "'Channel' needs the type it carries, as in 'new Channel<string>(8)'",
  "expr.classPatternShape":
    "a class pattern takes the fields it tests as one object pattern, as in '{0}({ x })'",
  "expr.classValue":
    "generic classes can't be used as values yet; construct one with 'new'",
  "expr.clockAlwaysThere":
    "'{0}' is always there, so '{1}()' is called without '?.'",
  "expr.clockUnsupported": "'{0}.{1}' isn't supported yet; '{0}.now()' is",
  "expr.cloneArgs": "'clone' takes no arguments",
  "expr.cloneGenerator":
    "a generator can't be cloned: it runs once, and a copy would share its place in the run",
  "expr.cloneDisposable":
    "can't clone a '{0}': it has a '[Symbol.dispose]' method, which would then run for the copy too; declare 'clone(): {0}' on the class to say what a copy is",
  "expr.cloneDisposableEach":
    "can't clone a value holding a '{0}' as a whole, since a '{0}' has a '[Symbol.dispose]' method and is copied only by its own 'clone()'; clone each '{0}' with its 'clone()'",
  "expr.cloneDisposableEachElements":
    "'{0}' gives clones of the array's elements, and can't clone a value holding a '{1}' as a whole, since a '{1}' has a '[Symbol.dispose]' method and is copied only by its own 'clone()'; clone each '{1}' with its 'clone()'",
  "expr.cloneDisposableElements":
    "'{0}' gives clones of the array's elements, and can't clone a '{1}': it has a '[Symbol.dispose]' method, which would then run for the copy too; declare 'clone(): {1}' on the class to say what a copy is",
  "expr.cloneDisposableHolding":
    "can't clone a '{0}', or a value holding one: it has a '[Symbol.dispose]' method, which would then run for the copy too; declare 'clone(): {0}' on the class to say what a copy is",
  "expr.cloneDisposableHoldingElements":
    "'{0}' gives clones of the array's elements, and can't clone a '{1}', or a value holding one: it has a '[Symbol.dispose]' method, which would then run for the copy too; declare 'clone(): {1}' on the class to say what a copy is",
  "expr.cloneDyn":
    "can't clone a value holding a Dyn, whose clone may fail at run time; clone its Dyns one by one",
  "expr.cloneDynElements":
    "'{0}' gives clones of the array's elements, and can't clone a value holding a Dyn, whose clone may fail at run time; clone its Dyns one by one",
  "expr.cloneHandle":
    "can't clone a JoinHandle, or a value holding one: only one place can await a task's result, so pass the handle itself",
  "expr.cloneHandleElements":
    "'{0}' gives clones of the array's elements, and can't clone a JoinHandle, or a value holding one: only one place can await a task's result, so pass the handle itself",
  "expr.cloneInterior":
    "can't clone a '{0}', which is changed in place wherever it is shared; make a new one from what it holds",
  "expr.cloneInteriorAn":
    "can't clone an '{0}', which is changed in place wherever it is shared; make a new one from what it holds",
  "expr.cloneInteriorAnElements":
    "'{0}' gives clones of the array's elements, and can't clone an '{1}', which is changed in place wherever it is shared; make a new one from what it holds",
  "expr.cloneInteriorElements":
    "'{0}' gives clones of the array's elements, and can't clone a '{1}', which is changed in place wherever it is shared; make a new one from what it holds",
  "expr.cloneInteriorHolding":
    "can't clone a value holding a '{0}', which is changed in place wherever it is shared; make a new one from what it holds",
  "expr.cloneInteriorHoldingAn":
    "can't clone a value holding an '{0}', which is changed in place wherever it is shared; make a new one from what it holds",
  "expr.cloneInteriorHoldingAnElements":
    "'{0}' gives clones of the array's elements, and can't clone a value holding an '{1}', which is changed in place wherever it is shared; make a new one from what it holds",
  "expr.cloneInteriorHoldingElements":
    "'{0}' gives clones of the array's elements, and can't clone a value holding a '{1}', which is changed in place wherever it is shared; make a new one from what it holds",
  "expr.cloneMut":
    "can't clone a value holding a mutable reference ('Mut'), since the copy would change the same thing",
  "expr.cloneMutElements":
    "'{0}' gives clones of the array's elements, and can't clone a value holding a mutable reference ('Mut'), since the copy would change the same thing",
  "expr.clonePromise":
    "can't clone a Promise made with 'new Promise', or a value holding one: its value is given once, to one await; await it once and share the value",
  "expr.clonePromiseElements":
    "'{0}' gives clones of the array's elements, and can't clone a Promise made with 'new Promise', or a value holding one: its value is given once, to one await; await it once and share the value",
  "expr.cloneRust":
    "can't clone a Rust '{0}' unless its class declares 'clone(): {0}', which calls its Clone",
  "expr.cloneRustEach":
    "can't clone a value holding a Rust '{0}' as a whole; clone each '{0}' with its 'clone()'",
  "expr.cloneRustEachElements":
    "'{0}' gives clones of the array's elements, and can't clone a value holding a Rust '{1}' as a whole; clone each '{1}' with its 'clone()'",
  "expr.cloneRustElements":
    "'{0}' gives clones of the array's elements, and can't clone a Rust '{1}' unless its class declares 'clone(): {1}', which calls its Clone",
  "expr.cloneRustHolding":
    "can't clone a Rust '{0}', or a value holding one, unless its class declares 'clone(): {0}', which calls its Clone",
  "expr.cloneRustHoldingElements":
    "'{0}' gives clones of the array's elements, and can't clone a Rust '{1}', or a value holding one, unless its class declares 'clone(): {1}', which calls its Clone",
  "expr.cloneSemaphore":
    "can't clone a 'Semaphore' or a 'Permit', or a value holding one: a semaphore's slots are counted, so share it inside a shared value or a class instead",
  "expr.cloneSemaphoreElements":
    "'{0}' gives clones of the array's elements, and can't clone a 'Semaphore' or a 'Permit', or a value holding one: a semaphore's slots are counted, so share it inside a shared value or a class instead",
  "expr.collectionCallback":
    "'{0}' takes an arrow function written in place, or a function by name",
  "expr.collectionDynCopy":
    "'{0}' changes its {1}, and this one is read through a Dyn, which gives a copy; change it through a method",
  "expr.collectionInPlace":
    "'{0}' changes its {1}, so call it on a variable or a field",
  "expr.collectionMethodCalled":
    "'{0}' methods can only be called, like 'm.{1}(...)'",
  "expr.collectionNoMethod": "'{0}' has no method '{1}' yet{2}",
  "expr.combinerArray":
    "'Promise.{0}' takes an array of Promises, as in 'Promise.{0}([a(), b()])'",
  "expr.combinerArrayType":
    "'Promise.{0}' takes an array of Promises, as in 'Promise.{0}([a(), b()])' or a 'Promise<T>[]', not '{1}'",
  "expr.combinerAwaited":
    "'Promise.{0}' is awaited where it is called, as in 'await Promise.{0}([a(), b()])'",
  "expr.combinerEmpty": "'Promise.{0}' needs a Promise to wait for",
  "expr.combinerNested":
    "'Promise.{0}' can't be in another Promise's list; give it an async function of its own, as in 'async function both() { return await Promise.all([...]); }', and put its call in the list",
  "expr.combinerPromises":
    "'Promise.{0}' takes Promises, like an async function's call, not '{1}'",
  "expr.combinerWritten":
    "'Promise.{0}' takes each Promise written in the list",
  "expr.comparatorGives":
    "a comparator gives a number: negative when 'a' comes first, positive when 'b' does, zero to keep their order; this one gives '{0}'",
  "expr.comparatorKind":
    "'{0}' takes a comparator written in place, like '(a, b) => a - b', or a function by name",
  "expr.comparatorKindOnly": "'{0}' takes a comparator like '(a, b) => a - b'",
  "expr.comparatorOptional":
    "'{0}' takes an optional comparator like '(a, b) => a - b'",
  "expr.comparatorPasses": "'{0}' passes its comparator two elements",
  "expr.comparatorSigned":
    "a comparator's number has to be able to be negative, and '{0}' can't; convert with 'as i64', or compare: 'a < b ? -1 : a > b ? 1 : 0'",
  "expr.compareNeedsEq":
    "'{0}' compares elements by value, which objects and instances can't do until they derive 'Eq'; use 'some' with a callback comparing a field",
  "expr.concatElement":
    "'concat' takes arrays and single values of the element type, '{0}', not '{1}'",
  "expr.concatLosesFields":
    "'concat' would make this '{0}' a '{1}', which would drop some of it; declare the result as '{1}[]', or this array's elements as '({0} | {1})[]'",
  "expr.concatSpread":
    "a spread into 'concat' isn't supported yet; join the array instead, as in 's + parts.join(\"\")'",
  "expr.concatTakesStrings":
    "'concat' takes strings, and this is '{0}'; convert it with 'String(x)'",
  "expr.conditionBoolean":
    "condition must be a boolean, not '{0}'; compare explicitly, e.g. 'n !== 0'",
  "expr.conditionOption":
    "condition must be a boolean, not the Option '{0}'; check it with '!== null'",
  "expr.consoleTableArgs":
    "'console.table' takes the one value it prints; choosing its columns is not supported yet",
  "expr.consoleAssertArgs":
    "'console.assert' takes a condition, then what to print when it fails",
  "expr.consoleGroupEndArgs": "'console.groupEnd' takes no arguments",
  "expr.consoleGroupEndPlain":
    "'console.{0}' is called plainly, as in 'console.{0}()'",
  "expr.consoleLabelArgs": "'console.{0}' takes at most a label",
  "expr.consoleLabelPlain":
    "'console.{0}' is called plainly, as in 'console.{0}(\"label\")'",
  "expr.consoleLabelString":
    "'console.{2}' takes its label as a 'string', not '{0}'",
  "expr.constAssertion":
    "a 'const' assertion can only be applied to an enum member, or a string, number, boolean, array or object literal",
  "expr.constFunctionValue":
    "'{0}' is a top-level const, and calling a function value one holds isn't supported yet; write its value as an arrow, as in 'const {0} = (x: i64) => ...', or declare it with 'function'",
  "expr.constant": "cannot {0} {1} is a constant",
  "expr.constraint":
    "type '{0}' does not satisfy the constraint '{1}' of '{2}' in {3}: {4}",
  "expr.consumeThis":
    "can't call '{0}' on 'this' here: it takes its object over, and this method only borrows 'this'; declare 'this: Own<this>' to give it away",
  "expr.consumeThroughReference":
    "can't call '{0}' through the reference '{1}': it takes its object over, and a reference only borrows it; call it on the value itself",
  "expr.convertWithAs": "{0}; convert it with 'as {1}'",
  "expr.copyWithinArgs":
    "'{0}' takes a position to copy to, a start and an optional end",
  "expr.countUsize":
    "'{2}' takes its count of elements as a 'usize', not '{0}'",
  "expr.crossesBorrow":
    "a '{0}' may cross to another thread, so it can't hold a '{1}', which borrows from where it was made",
  "expr.crossesCounted":
    "a '{0}' may cross to another thread, so it can't hold a '{1}', which counts its owners without atomics, so only one thread may use it; use a 'shared' value instead",
  "expr.crossesPointer":
    "a '{0}' may cross to another thread, so it can't hold a '{1}', which is a raw pointer no thread can vouch for",
  "expr.crossesUnlocked":
    "a '{0}' may cross to another thread, so it can't hold a '{1}', which changes without a lock",
  "expr.cssSheetUnread":
    "the stylesheet '{0}' that fish.toml names under [jsx] can't be read",
  "expr.cssUnknownClass":
    "'{0}' isn't a class the stylesheet '{1}' that fish.toml names under [jsx] defines",
  "expr.cssUnknownClassNear":
    "'{0}' isn't a class the stylesheet '{1}' that fish.toml names under [jsx] defines; did you mean '{2}'?",
  "expr.dataPtrFloat16":
    "'{0}' does not support 'Float16Array' because its elements are stored as 16-bit half floats",
  "expr.dataPtrNeedsArray": "'{0}' needs an array, not '{1}'",
  "expr.dataPtrNeedsMut":
    "'mutDataPtr' needs a 'Mut' array reference or a mutable array",
  "expr.dataPtrPlace": "'{0}' needs an array reference or an array variable",
  "expr.dbgArgs": "'dbg' takes the one value to show, as in 'dbg(x + 1)'",
  "expr.defaultArgs": "'default()' takes no arguments and is always there",
  "expr.defaultNotAssignable":
    "a default of type '{0}' is not assignable to parameter of type '{1}'",
  "expr.defaultOutsidePattern":
    "'=' in an object literal is only valid in a destructuring pattern",
  "expr.defaultedNull":
    "this parameter has a default, so it takes a value, not null or an Option; leave the argument out to use the default",
  "expr.delayMillis": "a delay is milliseconds as an 'i64', not '{0}'",
  "expr.deleteRequired":
    "cannot delete required field '{0}'; only optional fields (written with '?') can be deleted",
  "expr.deleteTarget":
    "only an optional field or a dictionary entry can be deleted",
  "expr.destructuringStatement":
    "a destructuring assignment can only be a statement of its own, as in '[a, b] = [b, a];', since its value can't be used here",
  "expr.dictionaryEntryUpdate":
    "a dictionary's entry is read as an Option, so it isn't updated in place; read it, then write it back, as in '{0} = ({0} ?? 0) + 1'",
  "expr.definiteUpdate":
    "updating a field declared with '!' in place is not supported yet; read it and assign the new value with '=' instead",
  "expr.dictionaryKey": "a dictionary's keys are strings, not '{0}'",
  "expr.dictionaryLoop":
    "a dictionary can't be looped over or spread, as a plain object can't; use 'Object.keys', 'Object.values' or 'Object.entries'",
  "expr.dictionaryNoMethods":
    "a dictionary has no methods, as a plain object has none; its keys are read as properties, like '{0}[k]'",
  "expr.dictionarySpread":
    "only a dictionary spreads into a dictionary, not '{0}'",
  "expr.dictionaryWriteStatement":
    "writing a dictionary's entry gives no value to use, so write it as a statement of its own",
  "expr.lengthWriteStatement":
    "setting an array's 'length' gives no value to use, so write it as a statement of its own",
  "expr.disposeByHand":
    "a '[Symbol.dispose]' method runs when its value is dropped, so it can't be called by hand, which would dispose the value twice; let the value go out of scope, or move it to where it should end",
  "expr.duplicateProperty": "duplicate property '{0}'",
  "expr.dynCallField":
    "property '{0}' does not exist on type '{1}'; it is a field, read without calling",
  "expr.dynCallGeneric":
    "'{0}' is generic, a family of methods made one per call, and a Dyn's table holds one function per method, so it can't be called through a Dyn; take a type parameter bounded by '{1}' instead",
  "expr.dynCallInterface":
    "'{0}' returns the interface type '{1}', which each type implementing '{2}' gives its own way, so a Dyn can't call it; have it return 'Dyn<{1}>'",
  "expr.dynCallOwned":
    "'{0}' takes its object over and frees it, so the reference it gives would point at nothing",
  "expr.dynComptimeMethod":
    "'{0}' can't be a '{1}': its method '{2}' takes a comptime parameter, so it has a version per value and no one method a Dyn could call",
  "expr.dynFieldCopy":
    "'{0}' can't be read through a Dyn, which gives a copy of it, and a copy of a '{1}' would change apart from the one the Dyn holds; read it through a method",
  "expr.dynFieldMethod":
    "property '{0}' does not exist on type '{1}'; it is a method, so call it",
  "expr.dynFromDyn":
    "a '{0}' can't become a '{1}' yet; box the value it was made from",
  "expr.dynGeneric":
    "'{0}' can't be called through a Dyn, being generic, so a Dyn can't tell whether it is there; take a type parameter bounded by '{1}' instead",
  "expr.dynGenericMethod":
    "'{0}' can't be a '{1}': its method '{2}' is generic, a family of methods made one per call, and a Dyn's table holds one function per method",
  "expr.dynImplicitMethod":
    "'{0}' can't be a '{1}': its method '{2}' takes an interface or a function, so it has a version per argument type and no one to call through a Dyn",
  "expr.dynInterface":
    "'{0}' can't be called through a Dyn, returning an interface type, so a Dyn can't tell whether it is there; take a type parameter bounded by '{1}' instead",
  "expr.dynPromiseThrows":
    "'{0}' can throw '{1}', and a Promise given through a Dyn or a stored function can't throw yet",
  "expr.dynRustThrows":
    "'{0}' can't be a '{1}' yet: its Rust method '{2}' throws, which a Dyn can't call through yet; call it on the value itself",
  "expr.dynUndeclaredMut":
    "'{0}' can't be a '{1}': its method '{2}' changes its object, which '{3}' doesn't declare; declare 'this: Mut<this>' on it in the interface",
  "expr.dynUndeclaredOwn":
    "'{0}' can't be a '{1}': its method '{2}' takes its object over, which '{3}' doesn't declare; declare 'this: Own<this>' on it in the interface",
  "expr.embeddedBase":
    "'{0}' extends '{1}' by embedding one, so it can't be used as '{1}'; extract an interface both classes implement",
  "expr.embeddedBaseCollection":
    "'{0}' extends '{1}' by embedding one, so it can't be used as '{1}'; take '{0}' itself, or hold the collection in a field and pass that",
  "expr.enumOneTypeArg": "enum '{0}' takes {1} type argument",
  "expr.enumReverseData":
    "enum '{0}' holds data, so it has no reverse mapping; match on its value to name its member",
  "expr.enumReverseStrings":
    "enum '{0}' has only string members, so it has no reverse mapping",
  "expr.enumTypeArgs": "enum '{0}' takes {1} type arguments",
  "expr.enumValue": "an enum can't be used as a value; name one of its members",
  "expr.equalsShape":
    "'{0}.equals' is what '===' compares instances with, so it takes 'other: Ref<this>' and returns a boolean",
  "expr.errorCaptureStackArgs":
    "'Error.captureStackTrace' takes an Error and an optional function or class to omit above",
  "expr.errorCaptureStackFn":
    "the second argument to 'Error.captureStackTrace' must be a function, method, or class",
  "expr.errorCaptureStackTarget":
    "'Error.captureStackTrace' takes an Error, not '{0}'",
  "expr.errorIsErrorArgs": "'Error.isError' takes the value to test",
  "expr.errorIsErrorUnknown":
    "a '{0}' keeps no record of its value's class, so 'Error.isError' can't test it",
  "expr.jsonRawArgs": "'JSON.rawJSON' takes the JSON text to hold",
  "expr.jsonIsRawArgs": "'JSON.isRawJSON' takes the value to test",
  "expr.jsonIsRawUnknown":
    "a '{0}' keeps no record of its value's class, so 'JSON.isRawJSON' can't test it",
  "expr.eventTargetAsyncListener":
    "EventTarget's 'addEventListener' can't take an async listener, since 'dispatchEvent' runs synchronously and does not await it; use EventEmitter's 'emitAsync' for async listeners",
  "expr.eventTargetThrowingListener":
    "EventTarget's 'addEventListener' can't take a listener that throws '{0}', since 'dispatchEvent' does not catch or propagate listener errors; handle the error inside the listener with try/catch",
  "expr.eventEmitterThrowingListener":
    "EventEmitter's '{0}' can't take a listener that throws '{1}', since 'emit' and 'emitAsync' do not catch or propagate listener errors; handle the error inside the listener with try/catch",
  "expr.executorAsync":
    "an executor runs at once, so it can't be async; call an async function that awaits and then calls 'resolve' instead",
  "expr.expectedArgs": "expected {0} arguments, but got {1}",
  "expr.expectedOneArg": "expected {0} argument, but got {1}",
  "expr.expectedOneTypeArg": "expected {0} type argument, but got {1}",
  "expr.expectedTypeArgs": "expected {0} type arguments, but got {1}",
  "expr.fillArgs":
    "'new Array(n).fill(x)' makes n copies of x; it takes one length and one value",
  "expr.fillGenerator":
    "'new Array(n).fill(x)' puts a clone of x in every slot, and a generator can't be cloned: it runs once",
  "expr.fillNoTypeArg":
    "'fill' takes no type argument; write the element type on the array, as in 'new Array<u8>(n).fill(0)'",
  "expr.fillValue": "'new Array(n).fill(x)' can't be made from this value: {0}",
  "expr.fixedArrayFillArgs":
    "'FixedArray.filled' takes the value to fill it with",
  "expr.fixedArrayFillWhich":
    "say which fixed array to fill, as in 'FixedArray.filled<i64, 4>(0)'",
  "expr.fixedArrayNoMethod":
    "a FixedArray has no method '{0}'; loop over it with 'for...of', read 'length', or make an array with 'Array.from'",
  "expr.fixedArrayStatic":
    "'FixedArray' has no '{0}'; make one with 'FixedArray.filled<T, N>(value)', 'FixedArray.from<T, N>(array)' or a literal",
  "expr.fixedHolds": "type '{0}' holds {1} elements, but this literal has {2}",
  "expr.fixedHoldsOne":
    "type '{0}' holds {1} element, but this literal has {2}",
  "expr.fixedIndexUsize": "a fixed array's index is a 'usize', not '{0}'",
  "expr.fixedSpreadLength":
    "a fixed array literal's length is known while compiling, so it spreads only a fixed array or a tuple of fixed length, not '{0}'",
  "expr.fixedSpreadVariable":
    "a fixed array or tuple spreads into a fixed array from a variable, since each element reads it again; name it first, as in 'const t = pair(); [...t]'",
  "expr.flatArrays": "'flat' flattens an array of arrays, not '{0}'",
  "expr.flatDepth":
    "'flat' takes one depth, written as a whole number or 'Infinity', since the depth decides the result's type",
  "expr.flatMapCallback":
    "'flatMap''s callback gives a generator or an array for each value, whose values make up the result; this one gives '{0}'",
  "expr.forOfMutPlace":
    "'for...of mut' changes the array where it lives, so loop over a variable or a field; give the value a name first, as in 'let xs = ...;'",
  "expr.formatJson":
    "'%j' in a format isn't supported yet; pass 'JSON.stringify(x)' to '%s' instead",
  "expr.fromBase64Args":
    "'u8.fromBase64' takes a string and an optional options object, as in '{ alphabet: \"base64url\" }'",
  "expr.fromCStringArg": "'fromCString' takes a 'Ptr<u8>', not '{0}'",
  "expr.fromCStringArgs": "'fromCString' takes 1 argument",
  "expr.fromHexArgs": "'u8.fromHex' takes one string of hex digits",
  "expr.functionNoTypeArgs": "this function takes no type arguments",
  "expr.functionValue": "functions can't be used as values yet",
  "expr.generatorNoMethod": "generators have no method '{0}' yet{1}",
  "expr.generatorReturnArg":
    "'return' takes 1 argument, the value the generator returns, a '{0}'",
  "expr.generatorReturnNoValue":
    "'return' here takes no argument: this generator returns no value",
  "expr.generatorReturnPlace":
    "'return' ends its generator, so call it on a variable or a field",
  "expr.generatorTakesNothing":
    "this generator takes nothing through 'next'; to send it values, declare what it takes, as in 'Generator<{0}, void, string>'",
  "expr.generatorThrowArg":
    "'throw' takes 1 argument, the error the generator throws, a '{0}'",
  "expr.generatorThrowPlace":
    "'throw' resumes its generator, so call it on a variable or a field",
  "expr.generatorThrowsNone":
    "'throw' raises an error inside the generator, and this one declares none; declare what it throws, as in 'function* g(): Generator<i64> throws string'",
  "expr.generatorYieldsVoid":
    "type '{0}' is not assignable to the generator's '{2}<void>'",
  "expr.generatorYields":
    "type '{0}' is not assignable to the generator's '{2}<{1}>'",
  "expr.groupByArgs":
    "'{0}.groupBy' takes an array and a function giving each element's key",
  "expr.groupByArray":
    "'{0}.groupBy' groups an array's elements, not '{1}'; make an array first, as with 'Array.from'",
  "expr.groupByKey": "'{0}.groupBy' can't group by this key: {1}",
  "expr.groupSpawnArgs":
    "'spawn' takes the Promise to run, like 'group.spawn(save(user))'",
  "expr.groupSpawnThrows":
    "this task can throw '{0}', which only the group's own closure can pass to its 'await taskGroup'; spawn it in that closure's body, or catch the error inside the task with try/catch",
  "expr.handleNoMethod":
    "'{0}' has no method '{1}'; it has 'join', 'abort' and 'isFinished', and awaiting it gives what the task gave",
  "expr.handlerBodyType":
    "a route's handler's parameter after the request is its body, read as JSON, so it needs the body's type written, as in 'body: NewUser'",
  "expr.handlerGetBody":
    "a GET request carries no body, so its handler can't take one after the request; take the request alone, or add the route with 'post', 'put' or 'patch'",
  "expr.handlerStateBodyType":
    "a route's handler's parameter after the request, the router's state is its body, read as JSON, so it needs the body's type written, as in 'body: NewUser'",
  "expr.handlerStateFields":
    "a route's handler's parameter of type '{0}' could be the router state's field '{1}' or '{2}'; give the one it means a type of its own",
  "expr.handlerStateGetBody":
    "a GET request carries no body, so its handler can't take one after the request, the router's state; take the request, the router's state alone, or add the route with 'post', 'put' or 'patch'",
  "expr.handlerUnresolved":
    "a route's handler can't be given a '{0}': it isn't the request, the router's state, a field of the state by its type, or a class implementing FromRequest, and the body, read as JSON, is already the '{1}'",
  "expr.helperAccumulator":
    "'{0}''s callback gives the next accumulator, a '{1}', but this one gives '{2}'",
  "expr.helperBorrowed":
    "'{0}' takes its generator over, and this one is borrowed; call it on a generator this code owns",
  "expr.helperCallback": "'{0}' takes 1 argument, a callback like 'x => ...'",
  "expr.helperCallbackKind": "'{0}' takes a callback like 'x => ...'",
  "expr.helperCount": "'{0}' takes 1 argument, a count",
  "expr.helperPasses": "'{0}' passes its callback the value and its index",
  "expr.helperPassesAcc":
    "'{0}' passes its callback the accumulator, the value and its index",
  "expr.helperPredicate":
    "'{0}''s callback has to give a 'boolean', since Fish has no truthiness; this one gives '{1}'",
  "expr.holdsOneValue": "'{0}' holds {1} value, but {2} were given",
  "expr.holdsValues": "'{0}' holds {1} values, but {2} were given",
  "expr.holdsValuesOneGiven": "'{0}' holds {1} values, but {2} was given",
  "expr.hostString": "the host is a 'string' like \"127.0.0.1\", not '{0}'",
  "expr.implicitParameterAssign":
    "'{0}' takes any value with the members of '{1}', which may have more, so it can't be given a '{2}'; declare 'let {0}2: {1} = {0}' to hold just those",
  "expr.importMeta":
    "meta properties are not supported yet; 'import.meta' is read through its members {0}, or destructured into them",
  "expr.inPlaceOption":
    "'{0}' works on the '{1}' where it lives, so call it on a variable or a field; narrow the Option with a check like 'if (x !== null)' instead of '!'",
  "expr.inPlaceUnion":
    "'{0}' works on the '{1}' where it lives, so call it on a variable or a field; narrow a union to one member first",
  "expr.brandCheckOutside":
    "'{0} in' checks whether a value is an instance of the class declaring '{0}', so it can only be written inside the class that declares '{0}'",
  "expr.inferTypeArg":
    "can't infer a type for '{0}' in this call of {1}; pass it, as in '{2}<i64>(...)'",
  "expr.inferVariantTypeArg":
    "can't tell what '{0}' is for '{1}.{2}'; give it a declared type, like 'const x: {1}<{3}> = ...' with real types",
  "expr.inspectOptions":
    "'inspect' takes the value alone; its options aren't supported yet",
  "expr.inspectOptionsPlace":
    "{0} takes its options written in place, as in '{ depth: 4 }'; options held elsewhere aren't supported yet",
  "expr.inspectOption":
    "the inspect option '{0}' isn't supported yet; {1} takes 'depth', 'compact' and 'breakLength'",
  "expr.inspectOptionShape":
    "{0} takes its options as 'name: value', of 'depth', 'compact' and 'breakLength'",
  "expr.integerOpArg": "{0} takes one '{1}'",
  "expr.integerOpType":
    "{0} on '{1}' takes a '{2}', not '{3}'; convert it with 'as', as in 'n as {2}'",
  "expr.integerPowerFloat":
    "the exponent of '**' on an integer is a 'u32', which can't hold this; write the power as a float, like '2.0 ** -1'",
  "expr.integerPowerU32":
    "the exponent of '**' on an integer is a 'u32', as in Rust's 'pow', not '{0}'; convert it with 'as u32'",
  "expr.interfaceNoAlignment":
    "'{0}' is an interface, which describes values rather than being laid out, so it has no alignment",
  "expr.interfaceNoSize":
    "'{0}' is an interface, which describes values rather than being laid out, so it has no size",
  "expr.interiorNewArgs":
    "'{0}' takes the value it starts with, as in 'new {0}(0)'",
  "expr.isDeepStrictEqualArgs": "'isDeepStrictEqual' takes 2 arguments",
  "expr.iteratorFromArgs": "'Iterator.from' takes the iterable to read",
  "expr.iteratorFromSource":
    "'Iterator.from' reads an array, a string, a Set, a Map, a generator or an iterable class, not '{0}'",
  "expr.iteratorGives":
    "'[Symbol.iterator]' of '{0}' has to give a generator, not '{1}'; write it as one, as in '*[Symbol.iterator](): Generator<string> { yield \"a\"; }'",
  "expr.joinArgs": "'{0}' takes an optional separator",
  "expr.joinBorrowed":
    "'join' takes the handle over, so it needs the handle itself, not a borrow of it",
  "expr.joinElement":
    "'join' writes each element as 'String(x)' does, which works for numbers, booleans and strings, not '{0}'",
  "expr.joinedJoin": "this is already the task's 'join()'; await it",
  "expr.joinedNoMethod": "'{0}' has no method '{1}'; await it",
  "expr.jsCallbackOwn":
    "a callback given to JS must own everything it uses, as JS may keep it and call it from another task; it holds a '{0}'",
  "expr.jsCallbackStatement":
    "a callback or a Promise written to property '{0}' goes to JS, so the assignment has no value to use; write it as a statement of its own",
  "expr.jsConstructorTakes":
    "'{0}''s constructor takes a '{1}', which can't cross between Fish and JS yet: {2}",
  "expr.jsElementWrite":
    "a 'JsValue' could be anything, as an 'unknown' could, so its elements are written with 'setAt': '{0}.setAt(i, value)'",
  "expr.jsEvaluateSource": "a module's source is a 'string'",
  "expr.jsFieldIs":
    "property '{0}' is a '{1}', which can't cross between Fish and JS yet: {2}",
  "expr.jsFunctionValue":
    "'{0}' from '{1}' holds a function, and functions crossing between Fish and JS aren't supported yet",
  "expr.jsGiven":
    "'{0}' of '{1}' is given a '{2}', which can't cross between Fish and JS yet: {3}",
  "expr.jsGives":
    "'{0}' of '{1}' gives a '{2}', which can't cross between Fish and JS yet: {3}",
  "expr.jsKeptOwned":
    "JS keeps a callback or a Promise given to it, so it is given owned, not borrowed; give it a clone, or take it owned",
  "expr.jsMethodValue": "'{0}' is a method of '{1}'; call it, as in '{2}(...)'",
  "expr.jsNoForm": "a '{0}' has no JS form yet, so it can't be given to JS",
  "expr.jsNoSignature": "no signature of '{0}' takes ({1}); it takes {2}",
  "expr.jsNoSignatureOf":
    "no signature of '{0}' of '{1}' takes ({2}); it takes {3}",
  "expr.jsPromiseAsync":
    "a Promise given to JS starts running as a task when it is given, so it is given only inside an 'async' function",
  "expr.jsPromiseOwn":
    "a Promise given to JS runs as a task of its own, so it must own everything it uses; it holds a '{0}'",
  "expr.jsPropertyIs":
    "property '{0}' of '{1}' is a '{2}', which can't cross between Fish and JS yet: {3}",
  "expr.jsPropertyNotMethod": "'{0}' is a property of '{1}', not a method",
  "expr.jsReadFunction":
    "reading property '{0}' of '{1}' isn't supported yet: it holds a function, which Fish can give JS but not read back",
  "expr.jsReadPromise":
    "reading property '{0}' of '{1}' isn't supported yet: it holds a Promise, which Fish can give JS but not read back",
  "expr.jsSpread":
    "spreading arguments into a package's functions isn't supported yet",
  "expr.jsStaticGives":
    "'{0}' gives a '{1}', which can't cross between Fish and JS yet: {2}",
  "expr.jsStaticIs":
    "'{0}' is a '{1}', which can't cross between Fish and JS yet: {2}",
  "expr.jsStaticTakes":
    "'{0}' takes a '{1}', which can't cross between Fish and JS yet: {2}",
  "expr.jsTakes":
    "'{0}' of '{1}' takes a '{2}', which can't cross between Fish and JS yet: {3}",
  "expr.jsValueFromArgs":
    "'JsValue.from' takes the one value to turn into a JS value",
  "expr.jsValueIndex":
    "a 'JsValue' could be anything, as an 'unknown' could, so its elements are read with 'at': '{0}.at(i)'",
  "expr.jsValueIndexArg": "'{0}' takes an index, as an 'i64'",
  "expr.jsValueIndexType": "'{2}' takes an index, as an 'i64', not '{0}'",
  "expr.jsValueKeyArg": "'{0}' takes a key, as a 'string'",
  "expr.jsValueKeyType": "'{2}' takes a key, as a 'string', not '{0}'",
  "expr.jsValueMethod":
    "'{0}' is a method of a 'JsValue'; call it, as in '{1}(...)'",
  "expr.jsValueNoMethod":
    "a 'JsValue' has no method '{0}': its own are 'get', 'at', 'has', 'set', 'setAt', 'call' and 'invoke', and it is narrowed with 'typeof' to read it",
  "expr.jsValueNoStatic":
    "'JsValue' has no static '{0}': 'JsValue.from(value)' turns a Fish value into one",
  "expr.jsValueProperty":
    "a 'JsValue' could be anything, as an 'unknown' could, so it has no property '{0}' to use; read one with '{1}.get(\"{0}\")'",
  "expr.jsValueSetArgs":
    "'set' takes a key, as a 'string', then the value to write, as in 'v.set(\"name\", value)'",
  "expr.jsValueSetAtArgs":
    "'setAt' takes an index, as an 'i64', then the value to write, as in 'v.setAt(0, value)'",
  "expr.jsValueWrite":
    "a 'JsValue' could be anything, as an 'unknown' could, so its properties are written with 'set': '{1}.set(\"{0}\", value)'",
  "expr.jsonAlwaysThere":
    "'JSON' is always there, so its functions are called without '?.'",
  "expr.jsonClass":
    "values of type '{0}' can't be {1} JSON: a class is {1} JSON when it has '@derive(Json)', which '{2}' doesn't",
  "expr.jsonEnum":
    "values of type '{0}' can't be {1} JSON: an enum holding values is {1} JSON when it has '@derive(Json)', which '{2}' doesn't",
  "expr.jsonMapKeys":
    "values of type '{0}' can't be {1} JSON: only a Map with string keys has a JSON form, an object",
  "expr.jsonNoForm":
    "values of type '{0}' can't be {1} JSON: it has no JSON form",
  "expr.jsonParseArgs": "'JSON.parse' takes the text to read",
  "expr.jsonParseDisposable":
    "a class with a '[Symbol.dispose]' method can't be read from JSON, which would make one without running its constructor; read its fields and make it with 'new'",
  "expr.jsonParsePrivate":
    "a class with '#private' fields can't be read from JSON, since JSON doesn't hold them",
  "expr.jsonParseRaw":
    "a 'RawJSON' can't be read from JSON, which would make one without checking its text; make it with 'JSON.rawJSON'",
  "expr.jsonParseRefs":
    "'JSON.parse' makes owned values, so '{0}' can't hold references",
  "expr.jsonParseString": "'JSON.parse' reads a string, not '{0}'",
  "expr.jsonParseTypeArgs":
    "'JSON.parse' takes one type argument, the type to read",
  "expr.jsonParseUnknown":
    "'JSON.parse' can't read into an 'unknown', which holds only what the program puts in one; read into 'Json' to take any JSON",
  "expr.jsonSet":
    "values of type '{0}' can't be {1} JSON: a Set has no JSON form; use an array of its members",
  "expr.jsonStringifyArgs": "'JSON.stringify' takes the value to write",
  "expr.jsonStringifyTypeArgs":
    "'JSON.stringify' takes no type argument; the value's type decides how it is written",
  "expr.lazyConstAssign":
    "'{0}' is a lazy top-level const, made once on its first use, so it never changes after; a global that changes is a const holding an Atomic or a Lock",
  "expr.lazyPromise":
    "this Promise does nothing until it's awaited, since Fish's promises are lazy; add 'await'",
  "expr.lazyTopLevel":
    "'lazy' makes a top-level const initialised on its first use, as in 'const config = lazy(() => load())'",
  "expr.lendDynCopy":
    "this is part of a value read through a Dyn, which gives a copy, so lending it mutably would change only the copy; change it through a method",
  "expr.lendExactPlace":
    "{0}: only a place holding exactly '{1}' can be lent mutably",
  "expr.lendHeldApart":
    "an 'unknown' holds each of '{0}' in its own way, so it can't be lent mutably as '{0}'; check which one it holds and lend that, or assign it a new value here",
  "expr.lendReadOnly":
    "'{0}' is read-only here, so it can't be lent mutably as '{1}', which could change it",
  "expr.lendShorthand": "{0}: write '{1}: {1}' to lend '{1}' here",
  "expr.lendThroughSetter":
    "cannot mutably borrow the result of assigning to a setter, since a setter has no field in memory to change; store it in a 'let' variable first",
  "expr.lendThroughAccessor":
    "can't lend this mutably through the getter '{0}', which gives a value of its own, so a change to it would be lost; read it into a 'let', lend that, then assign it back to '{0}'",
  "expr.lendThroughChoice":
    "can't lend this mutably through a '{0}', which would lend a copy; lend it in each branch",
  "expr.lendThroughGetter":
    "can't lend this mutably through the getter '{0}', which gives a value of its own, so a change to it would be lost; read it into a 'let' and lend that",
  "expr.lendThroughKey":
    "can't lend this mutably through '[key]', which gives a copy, so a change to that copy would be lost; put it in a 'let', lend that, then store it back, as in 'r[key] = changed'",
  "expr.lendThroughLookup":
    "can't lend this mutably through '{0}', which gives a copy, so a change to that copy would be lost; change it where it is held, as 'xs[i]' or a Map's 'update' does, or put the copy in a 'let' first",
  "expr.lendUnnamed":
    "can't lend this mutably where it stands, as a change to it could be lost; give it a name with 'let' first, and lend that",
  "expr.lendUnnamedChoice":
    "can't lend this mutably where it stands, as a change to it could be lost; give it a name with 'let' first, and lend that, or call in each branch",
  "expr.lendThroughOption":
    "can't lend this mutably through '{0}', which would lend a copy; check '!== null' first and lend the variable",
  "expr.lengthSet":
    "an array's 'length' is only set with '=', as in 'xs.length = n', which drops the elements past n; use 'push' to add them",
  "expr.limitI64": "a limit is an 'i64', not '{0}'",
  "expr.literalBuildsHidden":
    "an object literal can't build '{0}' because '{1}' is {2}; use 'new'",
  "expr.literalOverflowI64": "integer literal does not fit in i64",
  "expr.literalRange": "'{0}' doesn't fit in '{1}', which holds {2} to {3}",
  "expr.loadEnvTypeArg":
    "'{0}' takes the type to read as its type argument, as in {0}<Config>()",
  "expr.thisFunctionCalled":
    "'{0}' has a 'this' parameter, which a plain call gives nothing; call it as '{0}.call(o, ...)', or bind its 'this' with '{0}.bind(o)'",
  "expr.noThisToGive":
    "'{0}' has no 'this' parameter to receive what '.{1}' gives it; pass 'undefined', or call '{0}' directly",
  "expr.receiverFirst":
    "'.{0}' takes the 'this' to give the function first, as in 'f.{0}(o, ...)'",
  "expr.applyArgs":
    "'.apply' takes the 'this' and one tuple or array of the arguments; put the rest in it, as in 'f.apply(o, [a, b])'",
  "expr.bindPlace":
    "a bound function borrows its 'this', so '{0}.bind' needs one in a variable; write 'const o = ...' first, then '{0}.bind(o)'",
  "expr.callOtherMethod":
    "'.{0}' gives '{1}' a 'this' whose own '{1}' would run instead of the one named; give it a '{2}', or call '{1}' on it directly",
  "expr.localFunctionByName":
    "a local function passed by name isn't supported yet; write an arrow calling it, as in '(x) => {0}(x)'",
  "expr.lockAwait":
    "'{0}' holds its lock while the callback runs, so the callback can't 'await': every task needing the lock would wait too; finish the {0}, then await",
  "expr.lockCallbackArgs": "'{0}' takes 1 argument, a callback like 'v => ...'",
  "expr.lockCallbackPasses": "'{0}' passes its callback a '{1}'",
  "expr.lockNoMethod":
    "'{0}' has no method '{1}'; 'update' runs a callback with what it holds, and 'tryLock' does unless it would wait",
  "expr.looseEquality": "'{0}' is not supported; use '{0}='",
  "expr.macroCalled":
    "'{0}' is a macro, applied to a declaration as '@{0}'; it isn't called as a function",
  "expr.makeWithAs": "{0}; make one with 'as {1}'",
  "expr.mapCallbackValue":
    "'map''s callback has to give a value to keep, not '{0}'",
  "expr.mapForEachPasses":
    "'{0}' passes its callback each value and its key; JavaScript's last argument, the collection, isn't passed, since it is already borrowed",
  "expr.mapOfFunctions":
    "a 'Map' of functions needs its types written, as in 'new Map<{0}, {1}>(...)'",
  "expr.mapTypeArgs":
    "'Map' takes its key and value types, like 'new Map<string, i64>()'",
  "expr.mapUpdatePasses": "'{0}' passes its callback the value to change",
  "expr.matchNoValue":
    "no arm of this match gives a value; 'return' one from an arm",
  "expr.matchNumberUnion":
    "a number can't be matched against '{0}', which holds several number types; convert the value with 'as' first",
  "expr.matchRangeUnion":
    "a range can't be matched against '{0}', which holds several number types; convert the value with 'as' first",
  "expr.matchReference":
    "a match can't give a reference it binds yet; give a copy with '.clone()', or a field of it",
  "expr.matchReferenceHandle":
    "a match can't give a reference it binds yet; match on a value just made to move its parts out",
  "expr.matchTuplePattern":
    "array patterns over tuples in 'match' are not supported yet; take the tuple apart first, as in 'const [a, b] = t'",
  "expr.matchesBindIf":
    "a 'matches' pattern can bind names only as the whole condition of an 'if', whose consequent has them; write '_' for the parts here",
  "expr.matchesBindPlace":
    "a 'matches' pattern binding names tests a variable or a field of one; put this value in a 'const' first",
  "expr.matchesPattern":
    "'matches' and 'parsePattern' test a string against a template literal type like `${number}px` or string literals, not '{0}'",
  "expr.mathAlwaysThere":
    "'Math' is always there, so its functions are called without '?.'",
  "expr.mathConstant":
    "'Math.{0}' is a function, or not in Fish yet; the constants are {1}",
  "expr.mathNoFunction": "'Math' has no '{0}' in Fish yet",
  "expr.mathTakesF64":
    "{0} takes a '{1}', an f64, not '{2}'; convert it with 'as', as in 'n as f64'",
  "expr.mathIntDivision":
    "{0} over integer division is already whole, because '{1}' division has already dropped the decimals; convert before dividing, as in '{2}((a as f64) / (b as f64))'",
  "expr.floatBitsType": "{0} takes a '{1}', not '{2}'",
  "expr.maxConcurrentI64": "'maxConcurrent' is an 'i64', not '{0}'",
  "expr.measureArgs":
    "'{0}' takes the type it measures and no arguments, like '{0}<i64>()'",
  "expr.expectTypeArgs":
    "'expectType' takes one type argument and no arguments, like 'expectType<Equal<A, B>>()'",
  "expr.expectTypeUnequal":
    "the type assertion fails: '{0}' and '{1}' are different types",
  "expr.expectTypeNotTrue":
    "the type assertion fails: 'expectType' takes 'true', like 'expectType<Equal<A, B>>()', but its type argument is '{0}'",
  "expr.memberOfSeveral": "'{0}' is a member of {1}; name which, as '{2}.{0}'",
  "expr.methodNotProperty": "'{0}' is a method of '{1}'; call it",
  "expr.methodValuePlace":
    "a method used as a value needs its object in a variable; write 'const o = ...' first, then use 'o.{0}'",
  "expr.missingProperty":
    "property '{0}' is missing in type '{1}' but required in type '{2}'",
  "expr.moveOutOfReference":
    "can't move a value out of a reference to it, which only borrows it; use '.clone()' to hand over a copy",
  "expr.moveOutOfReferenceBare":
    "can't move a value out of a reference to it, which only borrows it",
  "expr.moveRefIntoDyn":
    "can't move a value out of a reference to it into a Dyn, since the reference only borrows it; use '.clone()' to hand over a copy",
  "expr.mutPtrOfMut":
    "'mutPtrOf' needs a 'Mut' reference, or a place that may change",
  "expr.mutateChainedElement":
    "can't call '{0}' on an element read through '?.', which would change a copy; check the array with '!== undefined' first, then call it on the element",
  "expr.mutateConditional":
    "can't call '{0}' on a '{1}', which would change a copy; call it in each branch",
  "expr.mutateThroughAccessor":
    "'{0}' can change its object, and the getter '{1}' gives a value of its own, so a change to it would be lost; read it into a 'let', call '{0}' on that, then assign it back to '{1}'",
  "expr.mutateThroughDyn":
    "'{0}' changes its object, and this one is read through a Dyn, which gives a copy; change it through a method",
  "expr.mutateThroughGetter":
    "'{0}' can change its object, and the getter '{1}' gives a value of its own, so a change to it would be lost; read it into a 'let' and call '{0}' on that",
  "expr.mutateThroughKey":
    "'{0}' can change its object, and '[key]' gives a copy, so a change to that copy would be lost; put it in a 'let', call '{0}' on that, then store it back, as in 'r[key] = changed'",
  "expr.mutateThroughLookup":
    "'{0}' can change its object, and '{1}' gives a copy, so a change to that copy would be lost; change it where it is held, as 'xs[i]' or a Map's 'update' does, or put the copy in a 'let' first",
  "expr.mutateThroughOption":
    "can't call '{0}' through '{1}', which would change a copy; check '!== null' first, or call it with '?.'",
  "expr.narrowingEnded":
    "this may give '{0}' another member, so the check that narrowed it no longer holds where it is used; put this in a 'const' first, then check '{0}' again",
  "expr.needsUnsafe":
    "{0} can only happen inside 'unsafe { }': {1}, so you vouch for it there",
  "expr.negateUnsigned":
    "'{0}' is unsigned, so it can't be negated; convert it to a signed type with 'as' first",
  "expr.neverFound":
    "'{0}' can never find a '{1}' among elements of type '{2}'",
  "expr.neverRebuilt":
    "a '{0}' becomes a '{1}' only by being copied, and it holds a value that is never copied; declare both with one type",
  "expr.newArrayEmpty":
    "'new Array()' is an empty array; write '[]', with its type where it can't be inferred, as in 'const xs: string[] = []'",
  "expr.newArrayLength":
    "'new Array(n)' would hold n empty slots, which Fish has no way to make; fill it, as in 'new Array(n).fill(0)', or use 'Array.from({ length: n }, (_, i) => ...)'",
  "expr.newArrayMany":
    "'new Array(a, b)' makes an array of its arguments; write 'Array.of(a, b)' or '[a, b]'",
  "expr.newArrayOne":
    "'new Array(x)' of one value that isn't a length makes '[x]'; write 'Array.of(x)' or '[x]'",
  "expr.newMapArgs":
    "'new Map' takes an array of key and value pairs, as in 'new Map([[\"a\", 1]])', or nothing",
  "expr.newMapFrom":
    "'new Map' takes an array of key and value pairs, as in 'new Map([[\"a\", 1]])', not '{0}'",
  "expr.newMapType":
    "'new Map()' needs its key and value types, as in 'new Map<string, i64>()'",
  "expr.newNotClass": "only a class can be constructed with 'new'{0}",
  "expr.newTargetNotClass": "'new.target' can only be compared with a class",
  "expr.newTargetOutside":
    "'new.target' can only be used inside a class constructor",
  "expr.newTargetUse":
    "'new.target' can only be compared with a class or read for its 'name'",
  "expr.newSetArgs":
    "'new Set' takes an array of members, as in 'new Set([\"a\", \"b\"])', or nothing",
  "expr.newSetFrom":
    "'new Set' takes an array of members, as in 'new Set([\"a\", \"b\"])', not '{0}'",
  "expr.newSetType":
    "'new Set()' needs the type of its members, as in 'new Set<string>()'",
  "expr.nextArgs":
    "'next' takes at most 1 argument, the value the generator's 'yield' gives",
  "expr.nextPlace":
    "'next' changes its generator, so call it on a variable or a field",
  "expr.noArgs": "'{0}' takes no arguments",
  "expr.noArgsOrSignal":
    "'{0}' takes no arguments, and may take an AbortSignal",
  "expr.noDefault":
    "'{0}' has no default value; derive one with '@derive(Default)' on its class, or give the class a 'static default()'",
  "expr.noEnumMember": "property '{0}' does not exist on enum '{1}'{2}",
  "expr.noField": "'{0}' has no field '{1}'{2}",
  "expr.noMethod": "'{0}' has no method '{1}'{2}",
  "expr.noMethodHas": "'{0}' has no method '{1}'{2}; it has {3}",
  "expr.noOverlap":
    "this comparison appears to be unintentional because the types '{0}' and '{1}' have no overlap",
  "expr.noOverload": "no overload of '{0}' takes ({1}); its overloads are {2}",
  "expr.noProperty": "property '{0}' does not exist on type '{1}'{2}",
  "expr.noReturnValue": "{0} does not return a value",
  "expr.noStatic": "property '{0}' does not exist on '{1}'",
  "expr.noStaticOn": "property '{0}' does not exist on type 'typeof {1}'{2}",
  "expr.noStaticOnParameter":
    "property '{0}' does not exist on type parameter '{1}': it has only the static methods its bound's interface declares, as 'static {0}(...)' in an interface '{1}' extends",
  "expr.noStaticProperty": "'{0}' has no static property '{1}'",
  "expr.noStringProperty": "property '{0}' does not exist on type 'string'{1}",
  "expr.noTypeArgs": "'{0}' takes no type arguments",
  "expr.noTypeArgsExpected": "expected 0 type arguments",
  "expr.notCallable":
    "this expression is not callable: type '{0}' has no call signatures",
  "expr.nullPtrArgs":
    "'nullPtr' takes the type it points to, like 'nullPtr<u8>()'",
  "expr.nullishAssignStatement":
    "a '??=' assignment gives no value to use yet, so write it as a statement of its own",
  "expr.nullishNever":
    "the left side of '??' is a '{0}', which is never empty; '??' gives a default for an Option",
  "expr.numberAlwaysThere":
    "'Number' is always there, so its functions are called without '?.'",
  "expr.numberConstant":
    "'Number.{0}' is a function, or not in Fish yet; the constants are {1}",
  "expr.objectAssignAdds":
    "'{1}' has no field '{0}', and 'Object.assign' doesn't add fields to an object; build a new one with a spread instead, as in '{ ...target, {0}: value }'{2}",
  "expr.objectAssignArgs":
    "'Object.assign' takes the object to write into and the objects to copy from",
  "expr.objectAssignFields":
    "'Object.assign' writes the fields of an object or a class instance, not '{0}'",
  "expr.objectAssignLiteral":
    "'Object.assign' copies a literal's named properties; write this one as 'name: value'",
  "expr.objectAssignTarget":
    "'Object.assign' writes into a variable or a field; store this value in a 'let' first",
  "expr.objectAssignValue":
    "'Object.assign' writes into its target as a statement of its own and gives no value; to build a new object, use a spread, as in '{ ...a, ...b }'",
  "expr.objectAssignWidens":
    "'Object.assign' would write a '{1}' into the field '{0}', which holds '{2}'; a field's type doesn't widen, so build a new object with a spread instead",
  "expr.objectFixedShape":
    "'Object.{0}' isn't supported; Fish objects already have a fixed shape while compiling, and 'Object.freeze' makes a value deeply read-only",
  "expr.objectHasOwnArgs":
    "'Object.hasOwn' takes the object and the key to look for",
  "expr.objectIsIdentity":
    "'Object.is' compares by identity, which Fish's values don't have; compare '{0}' by value with '==='",
  "expr.objectNoStatic":
    "'Object' has no '{0}' yet; it has 'keys', 'values', 'entries', 'fromEntries', 'assign', 'is', 'hasOwn', 'groupBy', 'freeze' and 'isFrozen'",
  "expr.objectReadArgs": "'Object.{0}' takes the object to read",
  "expr.objectReadEmpty":
    "'{0}' has no fields, so 'Object.{1}' would give an array of nothing",
  "expr.objectReadFields":
    "'Object.{0}' reads the fields of an object or a class instance, not '{1}'{2}",
  "expr.objectReadMap":
    "'Object.{0}' reads an object's fields, and a Map has none; use the Map's own '{0}()'",
  "expr.objectReadPlace":
    "'Object.{0}' reads a variable or a field; store this value in a 'const' first",
  "expr.objectReadSet":
    "'Object.{0}' reads an object's fields, and a Set has none; use the Set's own '{0}()'",
  "expr.onabortSet":
    "'onabort' can only be set, as in 'signal.onabort = () => cleanup()'",
  "expr.onabortStatement":
    "setting 'onabort' gives no value to use, so write it as a statement of its own",
  "expr.oneArg": "'{0}' takes 1 argument",
  "expr.oneArgOrSignal": "'{0}' takes 1 argument, and may take an AbortSignal",
  "expr.operatorOperand": "operator '{0}' cannot be applied to type '{1}'",
  "expr.operatorUnsupported": "operator '{0}' is not supported yet",
  "expr.optionHoldsNotAssignable":
    "type '{0}' is not assignable to type '{1}', what '{2}' holds",
  "expr.optionalChainCall":
    "{0} can't be called through an optional chain yet; check for null first",
  "expr.optionalFunctionCall":
    "'this function' may be missing, since its type is optional; call it as 'this function?.()', or check it first",
  "expr.optionalMethod":
    "'{0}' may be missing, since '{1}' declares it optional; call it as '{2}?.()', or check '{2} !== undefined' first",
  "expr.optionalMethodCall":
    "'{0}' may be missing, since its type is optional; call it as '{1}?.()', or check it first",
  "expr.optionalNeverEmpty":
    "'?.' reads through an Option, and this is a '{0}', which is never empty; use '.'",
  "expr.optionalOffset": "'{0}' takes an optional offset",
  "expr.overloadIncompatible":
    "this overload signature is not compatible with its implementation, which returns '{0}', never a '{1}'",
  "expr.overloadNarrower":
    "it returns '{0}', narrower than the implementation's '{1}', which isn't a union whose members it could be narrowed to; give the implementation a union return type, as in '{0} | ...'",
  "expr.overloadedValue":
    "'{0}' is overloaded, so it can't be used as a value yet; pass an arrow that calls it, as in '(x) => {0}(x)'",
  "expr.panicArgs": "'{0}' takes an optional message, as in '{0}(\"why\")'",
  "expr.panicMessage": "a panic's message is a string, not '{0}'",
  "expr.parseCsvTypeArg":
    "'parseCsv' takes the row type as its type argument, as in parseCsv<Row>(text)",
  "expr.parseIntArgs": "'parseInt' takes a string and an optional radix",
  "expr.parseNumberString":
    "{0} parses a string, not '{1}'; to convert a number, write 'x as f64'",
  "expr.parsePatternArgs":
    "'parsePattern' takes the type to parse as and the string, as in 'parsePattern<`${number}px`>(s)'",
  "expr.parseString": "{0} parses a string, not '{1}'",
  "expr.parseTomlArgs": "'parseToml<T>(text)' takes the TOML text to read",
  "expr.parseTomlTypeArg":
    "'parseToml' takes the type to read as its type argument, as in parseToml<Config>(text)",
  "expr.toTomlArgs": "'toToml(value)' takes one value to write",
  "expr.partitionPointArgs":
    "'partitionPoint' takes a function telling whether an element comes before the point, like '(x) => x < 10'",
  "expr.pathString": "a path is a 'string', not '{0}'",
  "expr.classPatternDyn":
    "a '{0}' keeps no record of its value's class, so a pattern naming a class can't test it; add a method to the interface that says",
  "expr.objectPatternDyn":
    "a '{0}' has the fields this pattern names, but a pattern can't read them through a Dyn; name the class the pattern is for, as in 'Circle({ radius })'",
  "expr.objectPatternDynHeld":
    "a '{0}' keeps no record of the fields its value adds beyond the interface, so an object pattern can't test it; add a method to the interface that says",
  "expr.patternNeverMatches": "this pattern can never match a '{0}'",
  "expr.pauseMayChange":
    "what this statement reads before this '{0}' may change while it waits, and can't be copied; give this value a name in a statement of its own first, as in 'const x = {0} ...;'",
  "expr.pauseReassigns":
    "this statement reads '{0}' before this '{1}', which may give '{0}' another value while it waits, and what '{0}' holds can't be copied; read what you need from it into a 'const' in a statement before this one, or have the wait set another variable and assign '{0}' after it",
  "expr.pauseReassignsCallee":
    "this statement calls '{0}' once this '{1}' is over, which may give '{0}' another function while it waits; to call the one it holds now, put '{0}.clone()' in a 'const' in a statement before this one and call that, or assign '{0}' after the wait",
  "expr.pauseReassignsReference":
    "this statement reads '{0}' before this '{1}', which may give '{0}' another value while it waits; to use it as it was, put '{0}.clone()' in a 'const' in a statement before this one, and use that here",
  "expr.pauseReplacesAndChanges":
    "this statement reads '{0}' before this '{1}', which may both change what '{0}' holds and give it another value while it waits; to use '{0}' as it is afterwards, give this value a name in a statement of its own first, as in 'const x = {1} ...;', or to use it as it was, put '{0}.clone()' in a 'const' first",
  "expr.permitNoMethod":
    "'{0}' has no method '{1}'; dropping it gives its slot back",
  "expr.pipeReference":
    "a pipe over a value can't give a reference yet, since the value is dropped once the pipe ends; give a copy with '.clone()'",
  "expr.pipeTopicAssign":
    "'%' can't be assigned; it stands for the pipe's value, so assign to what you piped instead",
  "expr.pipeTopicHidden":
    "this '{0}' hides the '{0}' the pipe reads for '%'; rename it",
  "expr.pointAtOuter":
    "'{0}' can only be pointed at a variable, or a field of one, declared in its own scope or an enclosing one, so that it lives as long as '{0}'",
  "expr.pointerAs":
    "a raw pointer converts only to another raw pointer or a 'usize', not '{0}'",
  "expr.pointerNeedsMut":
    "'{0}' needs a 'MutPtr'; a 'Ptr' only reads what it points at",
  "expr.pointerNoMethod":
    "raw pointers have no method '{0}'; they have 'read', 'write', 'readVolatile', 'writeVolatile', 'offset' and 'isNull'",
  "expr.pointerPlace":
    "'{0}' needs a variable or a field to point at; a temporary is gone once its statement ends",
  "expr.portI64": "the port is an 'i64', not '{0}'",
  "expr.positionI64": "a position is an 'i64', not '{0}'",
  "expr.powerOperands":
    "operator '**' cannot be applied to types '{0}' and '{1}'",
  "expr.printFunction": "printing a function isn't supported yet",
  "expr.formatFunction":
    "a function formatted with '%{0}' isn't printed as JavaScript prints it; use '%O', or pass it on its own",
  "expr.printRust":
    "printing a '{0}' isn't supported, since it holds a Rust value; print what its methods give",
  "expr.printType": "printing a '{0}' isn't supported yet",
  "expr.privateConstructor":
    "the constructor of class '{0}' is private, so only code inside '{0}' can call it",
  "expr.protectedConstructor":
    "the constructor of class '{0}' is protected, so only code inside '{0}' or a class extending it can call it",
  "expr.privateFieldName":
    "'{0}' names no field: a private field is read as '{1}.{0}'",
  "expr.privateMember":
    "property '{0}' is private and only accessible within class '{1}'",
  "expr.sortThroughKey":
    "'{0}' can change its object, and '[key]' gives a copy, so a change to that copy would be lost; put it in a 'let', call '{0}' on that, then store it back, as in 'r[key] = changed', or write '{2}()' for a changed copy",
  "expr.sortThroughLookup":
    "'{0}' can change its object, and '{1}' gives a copy, so a change to that copy would be lost; change it where it is held, as in 'xs[i].{0}()' or a Map's 'update', or write '{2}()' for a changed copy",
  "expr.sortThroughOption":
    "can't call '{0}' through '{1}', which would change a copy; call it on the variable or field itself, or write '{2}()' for a changed copy",
  "expr.stdMember":
    "property '{0}' is internal to std's class '{1}'; only std's own code may use it",
  "expr.privateName":
    "property '{0}' is not accessible outside class '{1}' because it has a private identifier",
  "expr.promiseExecutorType":
    "'new Promise' takes an executor, a function given 'resolve' and 'reject', as in 'new Promise<i64>((resolve, reject) => resolve(1))'; not '{0}'",
  "expr.promiseGivesUnknown":
    "can't tell what this Promise gives; write it, as in 'new Promise<i64>((resolve, reject) => resolve(1))'",
  "expr.promiseNewExecutor":
    "'new Promise' takes one executor, as in 'new Promise<i64>((resolve, reject) => resolve(1))'",
  "expr.promiseRejectArgs": "'Promise.reject' takes the error it throws",
  "expr.promiseResolveArgs": "'Promise.resolve' takes the value it gives",
  "expr.promiseSettledTypeArg":
    "'Promise.{0}' takes one type argument, what it gives",
  "expr.promiseStoredReject":
    "a Promise stored as a '{0}' can't throw yet, so its executor can't take 'reject'; await it where it is made, or resolve it with a value saying it failed",
  "expr.promiseTypeArg": "'Promise' takes one type argument, what it gives",
  "expr.propertyNotMethod": "'{0}' is a property of '{1}', not a method",
  "expr.protectedMember":
    "property '{0}' is protected and only accessible within class '{1}' and its subclasses",
  "expr.ptrEqAlwaysThere":
    "'Rc' is always there, so 'Rc.ptrEq' is called without '?.'",
  "expr.ptrEqArgs":
    "'Rc.ptrEq' takes the two Rcs to compare, as in 'Rc.ptrEq(a, b)'",
  "expr.ptrEqRc": "'Rc.ptrEq' compares two Rcs, not '{0}'",
  "expr.ptrEqTypes":
    "'Rc.ptrEq' compares two Rcs of one type, not '{0}' and '{1}'",
  "expr.quoteTypeArgs": "a quote takes no type arguments",
  "expr.raceEmpty":
    "'Promise.{0}' needs a Promise to wait for; an empty race never settles",
  "expr.radixI64": "a radix is an 'i64' from 2 to 36",
  "expr.radixNotI64": "a radix is an 'i64', not '{0}'",
  "expr.rangeEmpty":
    "this range matches nothing, since its start is above its end",
  "expr.rangeEndCharacter":
    "each end of this range must be a string of one character, as in 'a'..='z'",
  "expr.rangeEndInteger":
    "each end of this range must be an integer, as in 0..=9",
  "expr.rangePast": "this range reaches past what a '{0}' holds, {1}..={2}",
  "expr.rcAwaitChanged":
    "an Rc's '{0}' callback can't 'await': the value stays marked as changed until the callback returns, and code running meanwhile would find it so; finish the {0}, then await",
  "expr.rcAwaitRead":
    "an Rc's '{0}' callback can't 'await': the value stays marked as read until the callback returns, and code running meanwhile would find it so; finish the {0}, then await",
  "expr.rcChangesObject":
    "'{0}' changes its object, so on an Rc it runs inside 'update', as in '{1}.update((v) => v.{0}(...))'",
  "expr.rcNewArgs": "'Rc' takes the value it starts with, as in 'new Rc(node)'",
  "expr.rcNoMethod":
    "'{0}' has no method '{1}'; read its fields, change it with 'update', read it in place with 'read', share it again with 'clone', or reach it weakly with 'downgrade'",
  "expr.rcNoStatic":
    "'Rc' has no '{0}'; it has 'ptrEq', which tells whether two Rcs share one value",
  "expr.rcUpdateFields":
    "inside an Rc's 'update', use '{0}' only through its fields: its interior-mutable parts are borrowed where they live, and another name for it could replace them",
  "expr.readOnlyDeclaration": "'{0}' is read-only in its declaration",
  "expr.methodAssigned":
    "'{0}' is a method, which can't be assigned; keep what changes in a field of a function type",
  "expr.readOnlyProperty":
    "cannot assign to '{0}' because it is a read-only property",
  "expr.readTakesCount":
    "'read' takes the most bytes to read as an 'i64', not '{0}'",
  "expr.reduceArgs": "'{0}' takes a callback and an optional initial value",
  "expr.referenceParameter":
    "{0} a parameter holding a reference is not supported yet; copy it into a 'let'",
  "expr.refinementLiteral": "{0} is not {1}, which '{2}' holds",
  "expr.regExpArgs": "'new RegExp' takes a pattern and optional flags",
  "expr.regExpLiterals":
    "a regex is compiled while compiling, so 'new RegExp' takes its pattern and flags as string literals; for a pattern known only when the program runs, Fish has no regex",
  "expr.regExpNoMethod":
    "'RegExp' has no method '{0}' in Fish; it has 'test', 'exec', 'testAt' and 'execAt', and strings take regexes in 'replace', 'split', 'match' and 'matchAll'",
  "expr.regexAlwaysThere":
    "a regex is always there, so {0} is called without '?.'",
  "expr.regexAtArgs":
    "{0} takes the string to match and the position to match from",
  "expr.regexAtGlobal":
    "{0} matches once from the position it is given, so it takes a regex without the 'g' flag; use 'matchAll' to go through every match",
  "expr.regexCallOptional": "{0} with a regex is called without '?.'",
  "expr.regexFromString":
    "'{0}' takes a regex, like '{0}(/x/{1})', or a string literal read as one; a regex is compiled while compiling, so Fish doesn't turn a string known only at run time into one",
  "expr.regexLastIndexExec":
    "a Fish regex keeps no 'lastIndex', so {0} on a regex with the 'g' flag would start at 0 every time; use 'matchAll' to go through every match, or drop the flag",
  "expr.regexLastIndexExecSticky":
    "a Fish regex keeps no 'lastIndex', so {0} on a regex with the 'y' flag would start at 0 every time; use 'matchAll' to go through every match, or drop the flag, or call '{1}At' with the position to match at",
  "expr.regexLastIndexTest":
    "a Fish regex keeps no 'lastIndex', so {0} on a regex with the 'g' flag would start at 0 every time;  drop the flag",
  "expr.regexLastIndexTestSticky":
    "a Fish regex keeps no 'lastIndex', so {0} on a regex with the 'y' flag would start at 0 every time;  drop the flag, or call '{1}At' with the position to match at",
  "expr.regexMatchArgs": "{0} takes the string to match",
  "expr.regexMatchUnknown":
    "{0} types its match from the regex's pattern, which isn't known for a 'RegExp' kept here; call it where the regex is written, or pass the regex as a parameter",
  "expr.regexMatchesString": "{0} matches a string, not '{1}'",
  "expr.regexNeedsGlobal":
    "{0} needs a regex with the 'g' flag, as JavaScript requires",
  "expr.regexNoGroup": "the regex has no group named '{0}' for '{1}'{2}",
  "expr.regexNoLastIndex":
    "a Fish regex keeps no state, so it has no 'lastIndex'; use 'matchAll' to go through every match",
  "expr.regexOneArg": "{0} takes one regex",
  "expr.regexPropertyUnknown":
    "'{0}' is known from a regex's pattern, which isn't known for a 'RegExp' kept here; read it where the regex is written, or pass the regex as a parameter",
  "expr.regexReplaceArgs":
    "{0} takes a regex and what replaces each match: a string, or an arrow function",
  "expr.regexSplitArgs": "'split' takes a regex and an optional limit",
  "expr.regexUnknown":
    "{0} types its matches from the regex's pattern, which isn't known for a 'RegExp' kept here; call it where the regex is written, or pass the regex as a parameter",
  "expr.rejectArgs":
    "'Promise.reject' takes the error it throws, as in 'Promise.reject(new Error(\"failed\"))'",
  "expr.rejectType":
    "'reject' takes the error it fails with, as in 'reject: (reason: Error) => void', not '{0}'",
  "expr.replacementKind":
    "what replaces each match is a string or an arrow function, not '{0}'",
  "expr.replacementKindOnly":
    "what replaces each match is a string or an arrow function",
  "expr.replacerGiven": "the replacing function is given {0}",
  "expr.replacerGives":
    "the replacing function gives the string each match becomes, not '{0}'",
  "expr.repointReference":
    "cannot point the reference parameter '{0}' elsewhere; it borrows what the caller passed, so declare a 'let' for another reference",
  "expr.requestCookies":
    "a request's cookies can't be changed, so 'RequestCookies' has no method '{0}'; {0} the cookie on the response instead, as 'res.cookies.{0}(...)'",
  "expr.reserveArgs": "'{0}' takes a count of elements to make room for",
  "expr.resolvePromise":
    "'Promise.resolve' of a Promise would hold one Promise inside another, which Fish doesn't flatten; await it first, or use the Promise itself",
  "expr.resolveValue":
    "'Promise.resolve' takes the value it gives, of type '{0}'",
  "expr.resolveVoid":
    "a 'Promise<void>' gives nothing, so 'Promise.resolve' takes no value for it",
  "expr.returnNotAssignable":
    "type '{0}' is not assignable to return type '{1}'",
  "expr.returnNotAssignableInherited":
    "type '{0}' is not assignable to return type '{1}': '{2}' inherits this method, and its 'this' return type is the receiver's own class, so return 'this'",
  "expr.routePatternMethod":
    "a route parameter's pattern is taken by 'get', 'post', 'put', 'patch', 'delete' and 'all'; add this route with one of them",
  "expr.routePatternSlash":
    "the pattern of ':{0}' matches within one segment of the path, so it can't hold '/'",
  "expr.runtimeKeeps": "'{0}' is read-only: the runtime keeps it",
  "expr.rustNoConstructor":
    "the Rust type '{0}' declares no constructor; declare one, as in 'constructor(x: i64);', or make it with a static function",
  "expr.rwLockNoMethod":
    "'{0}' has no method '{1}'; 'read' runs a callback with a read-only view of what it holds, 'update' with a mutable one, and 'tryLock' as 'update' does unless it would wait",
  "expr.satisfies": "type '{0}' does not satisfy the expected type '{1}'",
  "expr.saturatingNegUnsigned":
    "'{0}' has no method {1}: an unsigned number is never negated past its range; use 'checkedNeg' or 'wrappingNeg'",
  "expr.searchArgs":
    "'{0}' takes a value to look for and an optional position to start from",
  "expr.semaphoreArgs":
    "'Semaphore' takes the number of slots it hands out, as in 'new Semaphore(4)'",
  "expr.semaphoreNoMethod":
    "'{0}' has no method '{1}'; it has 'acquire', 'acquireMany', 'tryAcquire', 'addPermits' and 'available'",
  "expr.semaphoreSlots": "'{2}' takes a number of slots as an 'i64', not '{0}'",
  "expr.sendTakesBytes":
    "{2} takes the bytes to send as a 'u8[]', like 'new TextEncoder().encode(text)', not '{0}'",
  "expr.setForEachPasses":
    "'{0}' passes its callback each member; JavaScript's last argument, the collection, isn't passed, since it is already borrowed",
  "expr.setFromBase64Args":
    "'setFromBase64' takes a string and an optional options object, as in '{ alphabet: \"base64url\" }'",
  "expr.setFromHexArgs": "'setFromHex' takes one string of hex digits",
  "expr.setOperationArgs":
    "'{0}' takes 1 argument, another Set of the same members",
  "expr.setTypeArgs":
    "'Set' takes the type of its members, like 'new Set<string>()'",
  "expr.setterHidesGetter":
    "'{0}' declares only a setter for '{1}', which hides the getter of its base; declare a getter in '{0}' too",
  "expr.setterNoGetter": "property '{0}' has a setter but no getter",
  "expr.sharedArgs":
    "'shared' takes the value it starts with, as in 'shared({ hits: 0 })'",
  "expr.sharedCapacity":
    "a shared value's array is read as a copy, so read its capacity inside '{0}.update(...)'",
  "expr.sharedDispose":
    "'{0}' holds a value with a '[Symbol.dispose]' method, which reading it out of a shared value would copy; use it inside 'update', as in 's.update((v) => v.{0}...)'",
  "expr.sharedNoMethod":
    "'{0}' has no method '{1}'; read its fields, change it with 'update', or share it again with 'clone'",
  "expr.sharedReference":
    "cannot {0} '{1}{2}' because '{1}' is a shared reference ('Ref'), which only reads",
  "expr.sharedRust":
    "'{0}' holds a Rust '{1}', which a shared value gives only inside 'update', as in 's.update((v) => v.{0}...)'",
  "expr.sharedUpdateFields":
    "inside a shared value's 'update', use '{0}' only through its fields: other tasks borrow its interior-mutable parts without the lock, and another name for it could replace them",
  "expr.shorthandFromJs":
    "'{0}' is read out of JS as a '{1}' here; write '{0}: {0}'",
  "expr.shutdownArgs":
    '\'shutdown\' takes which half to close, "read", "write" or "both", or nothing for "write"',
  "expr.shutdownHalf":
    '\'shutdown\' closes "read", "write" or "both", not "{0}"',
  "expr.shutdownHow":
    '\'shutdown\' takes "read", "write" or "both", not \'{0}\'',
  "expr.signalAnyArgs":
    "'AbortSignal.any' takes one list of signals, like 'AbortSignal.any([a, b])'",
  "expr.signalAnyListed":
    "'AbortSignal.any' takes its signals listed one by one, like 'AbortSignal.any([a, b])'",
  "expr.signalArgument":
    "{2} takes an 'AbortSignal' to stop waiting early, not '{0}'",
  "expr.simdCompareArgs": "{0} takes the '{1}' to compare with",
  "expr.simdCompareType": "{0} compares with another '{1}', not '{2}'",
  "expr.simdLaneType":
    "{0} takes a '{1}' here, not '{2}'; convert it with 'as', as in 'x as {1}'",
  "expr.simdMakeArgs": "'{0}' takes its {1} lanes, each a '{2}'",
  "expr.simdMaskNoOp":
    "'{0}' has no '{1}'; make one with '{0}(...)' with its {2} lanes, '{0}.splat(x)'",
  "expr.simdNoOp":
    "'{0}' has no '{1}'; make one with '{0}(...)' with its {2} lanes, '{0}.splat(x)' or '{0}.load(array, index)'",
  "expr.simdSelectArgs":
    "{0} takes the vector whose lanes it takes where the mask is true, then the one for where it is false",
  "expr.simdSelectTypes":
    "{0} takes two vectors of one type with {1} lanes, not '{2}' and '{3}'",
  "expr.simdSplatArgs": "'{0}.splat' takes the '{2}' every lane holds",
  "expr.sizeSet":
    "a Map's or a Set's 'size' can't be set; use 'delete' or 'clear' to remove entries",
  "expr.sleepArgs":
    "'sleep' takes how many milliseconds to wait, like 'sleep(250)', and may take an AbortSignal",
  "expr.sleepMillis": "'sleep' takes milliseconds as an 'i64', not '{0}'",
  "expr.sliceArgs": "'{0}' takes an optional start and end",
  "expr.socketHostArgs":
    "'{0}' takes a host address and a port, like '{1}.{2}(\"127.0.0.1\", 8080)'",
  "expr.socketHostConnectArgs":
    "'{0}' takes a host address and a port, like '{1}.{2}(\"127.0.0.1\", 8080)', and may take an AbortSignal",
  "expr.socketPathArgs":
    "'{0}' takes a socket path, like '{1}.{2}(\"/tmp/app.sock\")'",
  "expr.socketPathConnectArgs":
    "'{0}' takes a socket path, like '{1}.{2}(\"/tmp/app.sock\")', and may take an AbortSignal",
  "expr.socketPathString":
    "the socket path is a 'string' like \"/tmp/app.sock\", not '{0}'",
  "expr.socketRuntime":
    "'{0}' works only when 'main' is an async function, whose runtime waits on sockets",
  "expr.socketStaticMethod": "'{0}' has no static method '{1}'; it has '{2}'",
  "expr.sortNeedsComparator":
    "'{0}()' without a comparator orders numbers, strings, tuples and instances with '@derive(Ord)', not '{1}'; give a comparator like '(a, b) => a.n - b.n'",
  "expr.sortPlace":
    "'sort' sorts its array in place, so call it on a variable or a field",
  "expr.spawnArgs":
    "'spawn' takes the Promise to run, like 'spawn(save(user))'",
  "expr.spawnAsync":
    "'spawn' can only be used inside an 'async' function, where the runtime is running",
  "expr.spawnBlockingArgs":
    "'spawnBlocking' takes the function to run, like 'spawnBlocking(() => hash(data))'",
  "expr.spawnBlockingAsync":
    "'spawnBlocking' can only be used inside an 'async' function, where the runtime is running",
  "expr.spawnBlockingFunction":
    "'spawnBlocking' needs a function taking no arguments, like 'spawnBlocking(() => work())', not '{0}'",
  "expr.spawnBlockingParams":
    "'spawnBlocking' calls its function with no arguments, so it can't take parameters; capture what it needs instead",
  "expr.spawnBlockingSync":
    "'spawnBlocking' runs a synchronous function on a thread of its own; run async work with 'spawn' instead",
  "expr.spawnBlockingTakes":
    "'spawnBlocking' calls its function with no arguments, but this one takes {0}; wrap it, as in 'spawnBlocking(() => f(x))'",
  "expr.spawnFunctionBorrowed":
    "'{0}' runs this function on another thread, so it must own everything it uses; it holds a '{1}', which borrows from this function; pass an owned value, or a clone",
  "expr.spawnFunctionInterior":
    "'{0}' runs this function on another thread, so it must own everything it uses; it holds a '{1}', which changes without a lock, so only one thread may use it; use an 'Atomic' or a 'Lock' instead",
  "expr.spawnFunctionPointer":
    "'{0}' runs this function on another thread, so it must own everything it uses; it holds a '{1}', which is a raw pointer no thread can vouch for; pass an owned value, or a clone",
  "expr.spawnFunctionShared":
    "'{0}' runs this function on another thread, so it must own everything it uses; it holds a '{1}', which counts its owners without atomics, so only one thread may use it; use a 'shared' value instead",
  "expr.spawnPromise":
    "'spawn' needs a Promise from an async function's call, not '{0}'",
  "expr.spawnPromiseBorrowed":
    "'{0}' runs this Promise on another thread, so it must own everything it uses; it holds a '{1}', which borrows from this function; pass an owned value, or a clone",
  "expr.spawnPromiseInterior":
    "'{0}' runs this Promise on another thread, so it must own everything it uses; it holds a '{1}', which changes without a lock, so only one thread may use it; use an 'Atomic' or a 'Lock' instead",
  "expr.spawnPromisePointer":
    "'{0}' runs this Promise on another thread, so it must own everything it uses; it holds a '{1}', which is a raw pointer no thread can vouch for; pass an owned value, or a clone",
  "expr.spawnPromiseShared":
    "'{0}' runs this Promise on another thread, so it must own everything it uses; it holds a '{1}', which counts its owners without atomics, so only one thread may use it; use a 'shared' value instead",
  "expr.spliceArgs":
    "'{0}' takes a start, an optional count to remove and the values to put in their place",
  "expr.spliceExpression":
    "a splice where an expression goes takes an '{2}', not '{0}'",
  "expr.spliceStatement":
    "a splice where a statement goes takes an '{2}', not '{0}'",
  "expr.spliceStatements":
    "a splice of an 'AstStmt[]' goes where a list of statements does, as in a block's or a function's body",
  "expr.spliceType": "a splice where a type goes takes an '{2}', not '{0}'",
  "expr.spreadAttributeType":
    "the field '{0}' of '{1}' is a '{2}', which an HTML attribute can't be; an attribute is a string, a number, a boolean or null",
  "expr.spreadAttributesFields":
    "a spread on an HTML element writes the fields of an object or a class instance as attributes, not '{0}'",
  "expr.spreadAttributesPlace":
    "a spread on an HTML element reads a variable or a field; store this value in a 'const' first",
  "expr.spreadElementNotAssignable":
    "type '{0}' is not assignable to type '{1}', the type of the spread's elements",
  "expr.spreadElements":
    "this spread gives '{0}' elements, which an array of '{1}' can't hold",
  "expr.spreadHere":
    "'...' spreads into an array literal, or as an argument into a rest parameter, as in 'function f(...xs: T[])'; it can't be used here yet",
  "expr.spreadMovedDisposable":
    "this spread would take apart the '{0}' this choice moves, but '{0}' has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; put it in a variable and spread that, which copies its fields",
  "expr.spreadNewDisposable":
    "this spread would take apart a new '{0}', but '{0}' has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; put it in a variable and spread that, which copies its fields",
  "expr.spreadNotObject":
    "'...' in an object literal spreads an object or an instance, not '{0}'",
  "expr.spreadUnion":
    "'...' in an object literal can't spread '{0}', which holds either type; check which member it holds first{1}",
  "expr.spreadRestOnly":
    "a spread argument fills only a rest parameter, as in 'function f(...xs: T[])', since an array's length isn't known while compiling; a tuple spreads into parameters from a variable, as in 'const t = pair(); f(...t)'",
  "expr.spreadRust":
    "a Rust '{0}' has no fields Fish can read, so it can't be spread; call its methods for what it holds",
  "expr.spreadSource":
    "'...' spreads an array, a string, a generator, a Map, a Set or an iterable class, not '{0}'",
  "expr.spreadTupleVariable":
    "a tuple spreads into parameters from a variable, since each element reads it again; name it first, as in 'const t = pair(); f(...t)'",
  "expr.sqlColumnType":
    "the column '{0}' is a '{1}', which the row type's field '{0}: {2}' can't hold; type it '{1}'",
  "expr.sqlNoColumn":
    "the row type's field '{0}' isn't a column the query gives; it gives {1}",
  "expr.sqlNoRows":
    "the row type's field '{0}' isn't a column the query gives; it gives no rows: add RETURNING",
  "expr.sqlNoSchema":
    'a sql template is checked against the tables in the file fish.toml names under [sql], and this package names none; add [sql] schema = "schema.sql"',
  "expr.sqlRowType":
    "a sql template's row type is an object type with a field per column, not '{0}'",
  "expr.sqlSchemaUnread":
    "the schema '{0}' that fish.toml names under [sql] can't be read",
  "expr.sqlTagged":
    "std:query's 'sql' is written as a tagged template, as in sql`select ...`, so its text is checked while compiling",
  "expr.sqlValue":
    "this value is a '{0}', and the query takes a '{1}' here, {2}",
  "expr.staticAccessorNotMethod":
    "'{0}' is a static accessor of '{1}', not a method; read it as '{2}.{0}'",
  "expr.staticAlwaysThere":
    "'{0}' is always there, so '{0}.{1}' is called without '?.'",
  "expr.staticFieldNotMethod":
    "'{0}' is a static field of '{1}', not a method; read it as '{2}.{0}'",
  "expr.staticSetterStatement":
    "a static setter gives no value, so an assignment to it can only be a statement of its own",
  "expr.storeAsyncCall": "{0}; store the async function's call instead",
  "expr.storedBorrows":
    "this closure borrows '{0}', but a stored callable owns what it captures; write the closure where it is stored, so it captures by move, or as 'move (...) => ...'",
  "expr.storedCallDirect":
    "a stored function is called directly, as '{0}(...)'",
  "expr.storedChanges":
    "this closure changes '{0}', which it captures, but a stored callable can't change what it captures; keep that state in an 'Atomic' or a 'Lock'",
  "expr.storedDefaults":
    "a closure with default parameter values can't be stored as a value yet, since calls through it pass every argument; give the parameters no defaults",
  "expr.storedFunctionTypeArgs": "a stored function takes no type arguments",
  "expr.startedHolds":
    "an async function given as '{0}' runs as a task of its own, on any thread, so it can't hold a '{1}'",
  "expr.startedRuntime":
    "an async function given as '{0}' needs the runtime running; make 'main' an 'async' function",
  "expr.startedThrows":
    "this async function can throw '{0}', but nothing awaits it when it is given as '{1}'; catch the error inside it with try/catch",
  "expr.storedFutureHolds":
    "a stored '{0}' may be awaited on any thread, so its future can't hold a '{1}'",
  "expr.storedFutureThrows":
    "a stored '{0}' can't throw yet, and this one can throw '{1}'; await it where it is made, or catch inside the async function",
  "expr.storedKeepsBorrow":
    "this closure borrows '{0}', but a stored callable owns what it captures; clone what it needs from '{0}' into a const first, and use the const in a 'move' closure",
  "expr.storedReturnsGenerator":
    "a stored function can't return '{0}', since each function returns a type of its own for it; call it where its values are read and pass those on, or leave out a variable's type so it keeps this closure's own",
  "expr.storedReturnsInterface":
    "a stored function can't return the interface '{0}', since each function returns a type of its own for it; have it and the closure return 'Dyn<{0}>', as in '(): Dyn<{0}> => ...'",
  "expr.storedMovesOut":
    "this closure moves '{0}' out of what it captures, so it can run only once, but a stored callable may run any number of times; clone '{0}' inside it instead",
  "expr.stringArgs": "'String' takes 1 argument",
  "expr.stringFromU16": "'String.{2}' takes u16 values, and these are '{0}'",
  "expr.stringFromU32": "'String.{2}' takes u32 values, and these are '{0}'",
  "expr.stringIndexUsize": "a string's index is a 'usize', not '{0}'",
  "expr.stringMemberSet":
    "a string's '{0}' can't be changed; strings can't be changed, so build a new one instead",
  "expr.stringMethodCalled":
    "string methods can only be called, like 's.{0}(...)'",
  "expr.stringNoMethod": "strings have no method '{0}' yet{1}",
  "expr.stringRawCalled":
    "'String.raw' called as a function takes '{ raw: [...] }' holding an array of string literals first, so its text is known while compiling",
  "expr.stringRawSpread":
    "'String.raw' takes its values one by one, not spread",
  "expr.stringRawTypeArgs": "'String.raw' takes no type arguments",
  "expr.stringRawValues":
    "'String.raw' has {0} string(s) here, so it takes at most {1} value(s) after them",
  "expr.stringStaticNoMember":
    "'String' has no '{0}' yet; it has 'fromCharCode', 'fromCodePoint' and 'raw'",
  "expr.stringsImmutable":
    "strings can't be changed; build a new one instead, joining parts with '+'",
  "expr.subarrayCopies":
    "subarray copies in Fish, so writes would not reach {0}; use 'slice()' for a copy you'll change, or write through {0} at an offset",
  "expr.sumPreciseArgs":
    "'Math.sumPrecise' takes one iterable of numbers, such as an array of them",
  "expr.superAbstract":
    "'{0}' is abstract in '{1}', so 'super.{0}()' has nothing to run",
  "expr.superBeforeFields":
    "'super' can't be used until every field is assigned",
  "expr.superCallFirst":
    "'super(...)' can only be the first statement of a derived class's constructor",
  "expr.superReadOnly":
    "cannot call '{0}' on 'super' because 'this' is read-only here; declare 'this: Mut<this>'",
  "expr.superWithoutBase":
    "'super' can only be used in a class that extends another",
  "expr.swapOther":
    "'swap' takes another '{1}' to exchange values with, not '{0}'",
  "expr.switchCaseDeclaration":
    "'{0}' is declared in another case of this switch, which jumping straight here skips; declare it before the switch",
  "expr.tagFunction":
    "a tag has to be the name of a top-level function; methods, closures and other values as tags aren't supported yet",
  "expr.tagShape":
    "'{0}' can't be a tag: a tag takes 'strings: TemplateStringsArray, ...values: T[]'",
  "expr.tagStrings":
    "'{0}' can't be a tag: its first parameter has to be the template's strings, 'strings: TemplateStringsArray', or 'comptime strings: TemplateStringsArray' to read them while compiling",
  "expr.tagTemplate": "a tag is followed by a template literal",
  "expr.takeArgs": "'take' takes the place to empty",
  "expr.takeNoEmpty":
    "'take' leaves the empty value of its type in the place, and '{0}' has no empty value; use 'replace(place, value)' to put another value there",
  "expr.takesArg": "'{0}' takes {1} argument",
  "expr.takesArgOr": "'{0}' takes {1} or {2} argument",
  "expr.takesArgs": "'{0}' takes {1} arguments",
  "expr.takesArgsOr": "'{0}' takes {1} or {2} arguments",
  "expr.takesRange": "'{0}' takes {1} to {2} arguments",
  "expr.takesPath": "'{0}' takes a path",
  "expr.takesPathAndBytes": "'{0}' takes a path and the bytes",
  "expr.takesStrings": "'{2}' takes strings, not '{0}'",
  "expr.taskGroupArgs":
    "'taskGroup' takes one async arrow function, after '{ maxConcurrent: n }' when its tasks are limited, as in 'await taskGroup(async (group) => { group.spawn(work()); })'",
  "expr.taskGroupArrow":
    "'taskGroup' takes an async arrow function written in place, which takes the group, as in 'await taskGroup(async (group) => { group.spawn(work()); })'",
  "expr.taskGroupAsync":
    "'taskGroup' can only be used inside an 'async' function, where the runtime is running",
  "expr.taskGroupAwaited":
    "'taskGroup' is awaited where it is called, as in 'await taskGroup(async (group) => { group.spawn(work()); })'",
  "expr.taskGroupClosure":
    "cannot {0} '{1}': a task group's closure keeps the group it was called with; declare a 'let' for another group",
  "expr.taskGroupNoMethod":
    "'{0}' has no method '{1}'; it has 'spawn' and 'signal'",
  "expr.taskGroupOptions":
    "'taskGroup' takes its options as '{ maxConcurrent: n }' written in place, as in 'await taskGroup({ maxConcurrent: 4 }, async (group) => { ... })'",
  "expr.tcpKeepAlive":
    "'{2}' takes whether to send keepalive probes and may take the milliseconds before the first, like 'setKeepAlive(true, 60000)', not '{0}'",
  "expr.tcpKeepAliveArgs":
    "'{0}' takes whether to send keepalive probes and may take the milliseconds before the first, like 'setKeepAlive(true, 60000)'",
  "expr.tcpListenerNoMethod":
    "'{0}' has no method '{1}'; it has 'accept', 'localAddr' and 'port'",
  "expr.tcpNoDelay":
    "'{2}' takes whether to send small writes at once, like 'setNoDelay(true)', or nothing for true, not '{0}'",
  "expr.tcpNoDelayArgs":
    "'{0}' takes whether to send small writes at once, like 'setNoDelay(true)', or nothing for true",
  "expr.tcpStreamNoMethod":
    "'{0}' has no method '{1}'; it has 'read', 'write', 'shutdown', 'clone', 'localAddr', 'peerAddr', 'setNoDelay', 'setKeepAlive', 'setReadTimeout' and 'setWriteTimeout', and dropping it closes it",
  "expr.tcpTimeout":
    "'{2}' takes the milliseconds a wait may take as an 'i64', or 0 for no limit, not '{0}'",
  "expr.tcpTimeoutArgs":
    "'{0}' takes the milliseconds a wait may take as an 'i64', or 0 for no limit",
  "expr.regexPatternGroups":
    "a regex pattern's group names are written plainly, as in `(?<user>\\w+)`, so each binds that name",
  "expr.templatePatternHoles":
    "two holes in a template pattern need text between them, to know where one ends",
  "expr.thisBeforeFields": "'this' can't be used until every field is assigned",
  "expr.thisOutsideClass": "'this' can only be used inside a class",
  "expr.thisReadOnly":
    "cannot {0} 'this{1}' because 'this' is read-only here; declare 'this: Mut<this>'",
  "expr.throwingInitializer":
    "'{0}' is made by an initializer that can throw, which a read can't; catch the error inside the initializer",
  "expr.timerArgs":
    "'{0}' takes the function to run, then the milliseconds to wait",
  "expr.timerAsync":
    "'{0}' can only be used inside an 'async' function here, where the runtime is running",
  "expr.timerCallback":
    "'{0}' takes a function written here or named, as in '{0}(() => tick(), ms)'; give this one a name first",
  "expr.timerClearArgs": "'{0}' takes the timer to clear",
  "expr.timerId": "a timer's id is an 'i64'",
  "expr.timerPassedCount":
    "'{0}' passes at most two arguments on to its function so far; pass the rest through an arrow, as in '{0}(() => f(a, b, c), ms)'",
  "expr.timerPassedPlain":
    "'{0}' passes on a name or a literal; give this value a name first, as in 'const v = ...; {0}(f, ms, v)'",
  "expr.timerRepeats": "whether it repeats is a 'boolean'",
  "expr.timerRunsAsync": "a timer runs an async function",
  "expr.timerSpread": "'{0}' takes its arguments written out, not spread",
  "expr.toBase64Args":
    "'toBase64' takes an optional options object, as in '{ alphabet: \"base64url\", omitPadding: true }'",
  "expr.toCsvArgs": "'toCsv' takes the rows to write",
  "expr.toCsvArray": "'toCsv' writes an array of rows, not '{0}'",
  "expr.toCsvFields":
    "'toCsv' writes fields that are strings, booleans or numbers, or their Options; '{0}' is '{1}'",
  "expr.toCsvNoColumns":
    "'{0}' has no public fields, so 'toCsv' would write no columns",
  "expr.toCsvRows":
    "'toCsv' writes rows that are objects, class instances or string arrays, not '{0}'",
  "expr.toFixedArgs":
    "'toFixed' takes how many digits to print after the point, 0 when not given",
  "expr.toFixedDigits": "'toFixed' takes its digits as an 'i64', not '{0}'",
  "expr.toSplicedArgs":
    "'{0}' takes an optional start, an optional count to remove and the values to put in their place",
  "expr.topConstAssign":
    "'{0}' is a top-level const, computed while compiling, so it never changes; a global that changes is a const holding an Atomic or a Lock",
  "expr.tryLockNull":
    "'tryLock' gives null when the lock is held, so its callback can't give '{0}', which a null from it would look the same as; wrap it, as in '{ value: ... }'",
  "expr.tupleAtLeastElement":
    "type '{0}' has at least {1} element, but this literal has {3}",
  "expr.tupleAtLeastElements":
    "type '{0}' has at least {1} elements, but this literal has {3}",
  "expr.tupleComputedIndex":
    "a tuple's element is named by a number written in place, like '[0]'; '{0}' has no element for a computed index",
  "expr.tupleElement": "type '{0}' has {1} element, but this literal has {3}",
  "expr.tupleElements": "type '{0}' has {1} elements, but this literal has {3}",
  "expr.tupleElementsReadOnly":
    "cannot {0} '{1}' because '{2}' is a '{3}', whose elements are read-only",
  "expr.tupleIndex":
    "tuple type '{0}' of length {1} has no element at index {2}",
  "expr.tupleRangeElement":
    "type '{0}' has {1} to {2} element, but this literal has {3}",
  "expr.tupleRangeElements":
    "type '{0}' has {1} to {2} elements, but this literal has {3}",
  "expr.typeNotAssignable": "type '{0}' is not assignable to type '{1}'",
  "expr.typedArrayCopyElements":
    "'new {0}' copies elements of type '{1}', not '{2}'; convert them first, as in 'xs.map((x) => x as {1})'{3}",
  "expr.typedArrayFromElements":
    "'{0}.from' holds elements of type '{1}', and this function gives '{2}'; convert what it gives, as in '(x) => (...) as {1}'{3}",
  "expr.typedArrayMemberSet": "a typed array's '{0}' can't be set",
  "expr.typedArrayUsage":
    "'new {0}' takes a length, an array to copy, or an ArrayBuffer with an optional byte offset and length",
  "expr.typedFromArgs":
    "'{0}.from' takes the array to copy, and an optional function mapping each value",
  "expr.typedNoStatic": "'{0}' has no static '{1}'",
  "expr.typedNoStaticMake":
    "'{0}' has no static '{1}'; make one with 'new {0}(...)', '{0}.from(xs)' or '{0}.of(...)'",
  "expr.typedSetArgs":
    "'set' takes the array to copy in, and an optional offset",
  "expr.u8AlwaysThere":
    "'u8.{0}' is always there, so it is called without '?.'",
  "expr.u8NoStatic":
    "'u8' has no static '{0}'; decode text into a 'u8[]' with 'u8.fromBase64' or 'u8.fromHex'",
  "expr.u8NoTypeArgs": "'u8.{0}' takes no type arguments",
  "expr.udpConnectArgs":
    "'{0}' takes a host address and a port, like 'connect(\"127.0.0.1\", 8080)'",
  "expr.udpFlag": "'{2}' takes a 'boolean', not '{0}'",
  "expr.udpFlagArgs": "'{0}' takes a 'boolean'",
  "expr.udpGroupAddress":
    "'{2}' takes a multicast group's address and may take the interface to use, like '{2}(\"239.1.2.3\")', not '{0}'",
  "expr.udpGroupArgs":
    "'{0}' takes a multicast group's address and may take the interface to use, like '{0}(\"239.1.2.3\")'",
  "expr.udpNoMethod":
    "'UdpSocket' has no method '{0}'; it has 'sendTo', 'receiveFrom', 'connect', 'send', 'receive', 'setBroadcast', 'setMulticastTtl', 'setMulticastLoop', 'joinMulticast', 'leaveMulticast', 'clone', 'localAddr', 'peerAddr' and 'port', and dropping it closes it",
  "expr.udpSendArgs":
    "'{0}' takes the bytes to send, and may take an AbortSignal",
  "expr.udpSendToArgs":
    "'{0}' takes the bytes, a host address and a port, like 'sendTo(bytes, \"127.0.0.1\", 8080)', and may take an AbortSignal",
  "expr.udpTtl": "'{2}' takes a TTL from 0 to 255 as an 'i64', not '{0}'",
  "expr.udpTtlArgs": "'{0}' takes a TTL from 0 to 255 as an 'i64'",
  "expr.uint8FromBase64Args":
    "'Uint8Array.fromBase64' takes a string and an optional options object, as in '{ alphabet: \"base64url\" }'",
  "expr.uint8FromHexArgs":
    "'Uint8Array.fromHex' takes one string of hex digits",
  "expr.unaryOperand": "operator '{0}' cannot be applied to '{1}'",
  "expr.uncomparable": "values of type '{0}' can't be compared with '{1}': {2}",
  "expr.uninitializedArgs":
    "'uninitialized' takes one type argument and no arguments, like 'uninitialized<u8>()'",
  "expr.uninitializedArrayArgs":
    "'uninitializedArray' takes one type argument and a capacity, like 'uninitializedArray<u8>(64)'",
  "expr.uninitializedNotPod":
    "'{0}' only allows plain data types (numbers, booleans, raw pointers, FixedArray of plain data, or '@c' classes of plain data), not '{1}'",
  "expr.unionMemberChoice":
    "can't choose which member of '{0}' this object goes into: a member holding references is chosen by its literal fields, like 'of: \"a\"', so give each member one and write its value here as a literal",
  "expr.unixListenerNoMethod":
    "'{0}' has no method '{1}'; it has 'accept', and dropping it stops listening but leaves its socket file",
  "expr.unixStreamNoMethod":
    "'{0}' has no method '{1}'; it has 'read', 'write', 'shutdown', 'clone', and dropping it closes it",
  "expr.unknownFunction": "unknown function '{0}'{1}",
  "expr.unknownFunctionExpression": "unknown function this expression",
  "expr.unknownLiteralProperty":
    "object literal may only specify known properties, and '{0}' does not exist in type '{1}'",
  "expr.unknownLiteralPropertyDidYouMean":
    "object literal may only specify known properties, and '{0}' does not exist in type '{1}'; did you mean '{2}'?",
  "expr.unknownProperty":
    "an 'unknown' could hold anything, so it has no property '{0}' until it is narrowed; check what it holds first, with 'typeof', 'instanceof' or a type predicate",
  "expr.unshiftArgs": "'{0}' takes the values to put at the front",
  "expr.unsignedNegative":
    "'{0}' is unsigned, so it can't be negative; use a signed type like 'i64'",
  "expr.unwrapNull":
    "'!' takes the value out of an Option, and this is a 'null', which is always empty",
  "expr.updateBrand":
    "operator '{0}' gives a '{1}', which a '{2}' is made from only with 'as'; write it as an assignment, like '{3} as {2}'",
  "expr.usedHere": "'{0}' is used here",
  "expr.versionChanged":
    "the route for '{0}' answers a '{3}', which doesn't fit the '{4}' the version '{1}' answers: {2}; pass a converter, a function like '(n: {3}): {4} => ...', in an array as the third argument",
  "expr.versionConverter":
    "an API version's converter is a top-level function taking one parameter, the newer response's type, and giving the older one's, both written, like 'function userV1(u: UserV2): UserV1'",
  "expr.versionConverters":
    "an API version's converters are written as an array of functions, like '[userV1, orderV1]'",
  "expr.versionUnchecked":
    "an API version with converters is checked against the version before it, so the router and the version's router are both held in local variables",
  "expr.variantHoldsValue": "'{0}' holds a value; build it with '{0}(...)'",
  "expr.variantHoldsValues": "'{0}' holds values; build it with '{0}(...)'",
  "expr.variantNotCalled":
    "'{0}' holds nothing, so it isn't called; write '{0}'",
  "expr.variantPatternOneValue":
    "'{0}' holds {1} value, so its pattern takes {1}",
  "expr.variantPatternValues":
    "'{0}' holds {1} values, so its pattern takes {1}",
  "expr.viewArgs":
    "'{0}' takes a pointer and a count of elements, like '{0}(p, n)'",
  "expr.viewElement":
    "'{0}' reads elements as C lays them out: numbers, booleans, raw pointers and '@c' structs, not '{1}'",
  "expr.viewFromPlace":
    "'viewFrom' borrows the variable holding its pointer, for as long as the view is used; put the pointer in a variable first",
  "expr.viewPointer":
    "'{0}' takes a raw pointer like 'Ptr<u8>' first, not '{1}'",
  "expr.volatileNeedsPtr":
    "'{0}' needs a raw pointer ('Ptr<T>' or 'MutPtr<T>'), not '{1}'",
  "expr.volatileTypeArgs": "'{0}' takes at most 1 type argument",
  "expr.volatileTypeMismatch":
    "'{0}<{1}>' expects a pointer to '{1}', not '{2}'",
  "expr.weakNewArgs":
    "'new Weak<T>()' takes no value and reaches none; make a Weak that reaches one with 'rc.downgrade()'",
  "expr.weakNoMethod":
    "'Weak' has no method '{0}'; reach its value with 'upgrade', which gives an 'Rc' or null, or copy it with 'clone'",
  "expr.weakRead":
    "a 'Weak' reaches its value only through 'upgrade()', which gives an 'Rc' while one is left, as in 'const p = {0}.upgrade()'",
  "expr.wholeThroughReference":
    "can't assign a whole value through '{0}', which may point to a wider value; assign its fields instead",
  "expr.withArgs":
    "'{0}' takes a position, like 'with(-1, x)' for the last element, and the value to put there",
  "expr.withResolversGives":
    "can't tell what this Promise gives; write it, as in 'Promise.withResolvers<i64>()'",
  "expr.withResolversTypeArg":
    "'Promise.withResolvers' takes one type argument, what its Promise gives",
  "expr.worksWith":
    "{0} works with strings, numbers and booleans, not '{1}'{2}",
  "expr.writeDynCopy":
    "this is part of a value read through a Dyn, which gives a copy, so writing it would change only the copy; change it through a method",
  "expr.writeTakesBytes":
    "'write' takes the bytes to send as a 'u8[]', like 'new TextEncoder().encode(text)', not '{0}'",
  "expr.writeThroughDyn":
    "writing a field through a Dyn isn't supported yet; change it through a method",
  "expr.yieldHere":
    "'yield' isn't supported here yet: past a '&&', '||', '??', '?:' or '?.', in a loop's condition or a match, or after a call or an assignment in the same statement; give its value a name first, as in 'const x = yield ...;'",
  "expr.yieldNowArgs": "'yieldNow' takes no arguments",
  "expr.yieldOutsideGenerator": "'yield' can only be used inside a 'function*'",
  "expr.jsonSecret":
    "values of type '{0}' can't be {1} JSON: a Secret never is; write its '.expose()' value where it is meant to go",
  "expr.jsonStringifyArgsMany":
    "'JSON.stringify' takes the value, a list of keys and an indent",
  "expr.objectEnumRead":
    "'Object.{0}' doesn't read an enum; 'Object.keys' gives its members' names and 'Object.values' its members",
  "expr.bitRotateArgs":
    "'{0}' takes an integer and the bits to rotate it by, a 'u32'",
  "expr.bitArgs": "'{0}' takes one integer",
  "expr.bitInteger": "'{0}' takes an integer, not '{1}'",
  "expr.bitRotateBy":
    "'{0}' takes the bits to rotate by as a 'u32', not '{1}'; convert it with 'as', as in 'n as u32'",
  "expr.bitTypeArgs": "'{0}' takes no type argument",
  "expr.hintArgs": "'{0}' takes one boolean",
  "expr.hintBoolean": "'{0}' takes a 'boolean', not '{1}'",
  "expr.tupleNoElementAt": "'{0}' has no element known to be at {1}",
  "expr.tuplePastRest":
    "an element of '{0}' past its first {1} is read from the end, as '.at(-1)' reads the last",
  "expr.numberMaybeNull":
    "expected a number, but this can be '{0}'; narrow it first, as with '!== null'",
  "expr.numberMaybeOther":
    "expected a number, but this can be '{0}'; narrow it first, as with 'typeof'",
  "expr.globalNoMember": "'{0}' has no member '{1}'",
  "expr.consoleNoMember": "'console' has no member '{0}'; it has {1}",
  "expr.alternativeLacks":
    "this alternative doesn't bind '{0}', which the first does; every alternative of a pattern binds the same names",
  "expr.alternativeTwice":
    "this alternative binds a name more than once; every alternative of a pattern binds the same names, once each",
  "expr.restCopied":
    "'...{0}' would copy the {1} this value holds into a new object, and a change made there would be lost; name the fields to use instead, as in '{ first, second }'",
  "expr.restOneShape":
    "'...' takes the other fields of one shape, and this pattern can match several; add a literal field that picks one, as in '{ kind: \"a\", ...rest }'",
  "expr.tupleAtLeast":
    "type '{0}' has at least {1} elements, but this literal has {2}",
  "expr.fixedArrayFromWhich":
    "say which fixed array to make, as in 'FixedArray.from<i64, 4>(xs)'",
  "expr.fixedArrayFromArgs": "'FixedArray.from' takes the array to copy",
  "expr.fixedArrayInPlace":
    "a FixedArray keeps its length and order; use 'toSorted', 'toReversed' or 'with' for a changed copy, or 'Array.from' for an array to change",
  "expr.toPrecisionArgs":
    "'toPrecision' takes how many significant digits to print, or none to print as String(x) does",
  "expr.toExponentialArgs":
    "'toExponential' takes how many digits to print after the point, or none for as many as the number needs",
  "expr.toLocaleStringArgs":
    "'toLocaleString' takes an optional locale (English, 'en' or 'en-US', defaulting to 'en-US' when omitted) and an optional Intl.NumberFormatOptions object",
  "expr.digitsI64": "'{0}' takes its digits as an 'i64', not '{1}'",
  "expr.jsonStringifyIndent":
    "'JSON.stringify' indents by a number of spaces or a string, not '{0}'",
  "expr.structuredCloneTypeArgs":
    "'structuredClone' takes no type argument; the copy has the value's type",
  "expr.structuredCloneArgs": "'structuredClone' takes the value to copy",
  "expr.structuredCloneSpread":
    "'structuredClone' takes one value, not a spread",
  "expr.structuredCloneAsClone":
    "'structuredClone' copies as 'clone()' does: {0}",
  "expr.structuredCloneFunction":
    "'structuredClone' can't copy a function, as JavaScript's can't, and it is one; copy the data beside it instead",
  "expr.structuredCloneHoldsFunction":
    "'structuredClone' can't copy a function, as JavaScript's can't, and it holds one, '{0}'; copy the data beside it instead",
  "expr.typeofValue":
    "'typeof' as a value reads a name, 'this', a field or a literal; store this value in a variable and take 'typeof' of that",
  "expr.voidValue":
    "'void' here would drop a value that does something; run it as a statement of its own, as in 'void f();', or 'return void f();' to return nothing",
  "expr.jsonStringifyKeys":
    "'JSON.stringify' takes a list of keys, so '{0}' is not assignable to '{1}'",
  "expr.crossesLocal":
    "a '{0}' may cross to another thread, so it can't hold a '{1}', which is a '@rust.local' Rust type, kept on the thread that made it; make it inside the task that uses it",
  "expr.mapComputedPasses": "'{0}' passes its callback the missing key",
  "expr.computedGives":
    "'getOrInsertComputed''s callback gives the value to insert, a '{0}', not '{1}'",
  "expr.timerKind": "a timer's kind is an 'i64'",
  "expr.spawnFunctionLocal":
    "'{0}' runs this function on another thread, so it must own everything it uses; it holds a '{1}', which is a '@rust.local' Rust type, kept on the thread that made it; make it inside the task that uses it",
  "expr.spawnPromiseLocal":
    "'{0}' runs this Promise on another thread, so it must own everything it uses; it holds a '{1}', which is a '@rust.local' Rust type, kept on the thread that made it; make it inside the task that uses it",
  "check.abstractCanOnlyThrow":
    "'{0}' can only throw '{2}', as '{1}' declares it abstract",
  "check.abstractCantBeAsync":
    "'{0}' can't be async, as '{1}' declares it abstract",
  "check.abstractCantBeGenerator":
    "'{0}' can't be a generator, as '{1}' declares it abstract",
  "check.abstractCantChangeThis":
    "'{0}' can't change 'this'; it borrows 'this' read-only, as '{1}' declares it abstract",
  "check.abstractCantOwnThis":
    "'{0}' can't take 'this: Own<this>', as '{1}' declares it abstract",
  "check.abstractCantThrow": "'{0}' can't throw, as '{1}' declares it abstract",
  "check.abstractFieldType":
    "'{0}' must be a '{1}', not a '{2}', as '{3}' declares it abstract",
  "check.abstractMustBeAsync":
    "'{0}' must be async, as '{1}' declares it abstract",
  "check.abstractMustBeGenerator":
    "'{0}' must be a generator, as '{1}' declares it abstract",
  "check.abstractMustOwnThis":
    "'{0}' must take 'this: Own<this>', as '{1}' declares it abstract",
  "check.abstractMustReturn":
    "'{0}' must return '{2}', not '{3}', as '{1}' declares it abstract",
  "check.abstractMustTake":
    "'{0}' must take ({2}), as '{1}' declares it abstract",
  "check.abstractTypeParams":
    "'{0}' must take {2} type parameter(s), as '{1}' declares it abstract",
  "check.abstractReach":
    "a value of the abstract class '{0}' can't reach '{1}' here yet; pass a subclass's value instead, or give '{2}' to each subclass",
  "check.abstractReachCompare":
    "a value of the abstract class '{0}' can't reach '{1}' to compare them here yet; pass a subclass's value instead, or give '{2}' to each subclass",
  "check.abstractReachDyn":
    "a value of the abstract class '{0}' can't reach '{1}' through a 'Dyn' here yet; pass a subclass's value instead, or give '{2}' to each subclass",
  "check.abstractRest":
    "'{0}' can't gather its arguments into a rest parameter yet where '{1}' declares it abstract with separate ones",
  "check.accessorComptimeParam":
    "an accessor can't take a comptime parameter, since a read or an assignment gives it no value while compiling",
  "check.alreadyDefined": "'{0}' is already defined",
  "check.armJump":
    "'{0}' can't leave a match arm, which is a body of its own like an arrow's; 'return' a value and act on it after the match",
  "check.armReachesEnd":
    "this arm can reach its end without giving a value; give one with 'return', as in an arrow's block",
  "check.asyncArrowCapturedChange":
    "this async arrow changes '{0}', which it captured, but each call's future works on its own copy, so the change would be lost; keep that state in an 'Atomic' or a 'Lock'",
  "check.asyncClosureThrows":
    "this async closure throws '{0}', but it is given as '{1}', whose Promise throws nothing; catch it inside the closure with try/catch",
  "check.asyncClosureThrowsOther":
    "this async closure throws '{0}', but it is given as '{1}', whose Promise throws '{2}'; catch it inside the closure with try/catch",
  "check.asyncGeneratorReturnType":
    "an async generator function's return type is '{0}<T>', the type of what it yields",
  "check.asyncNestedCopy":
    "the async nested function '{0}' takes its own copy of '{1}' when it is made, so a change to it wouldn't reach the function; pass '{1}' as a parameter, or leave it unchanged",
  "check.asyncNestedLaterCopy":
    "the async nested function '{0}' takes its own copy of '{1}' when it is made, so a later change to it wouldn't reach the function; pass '{1}' as a parameter, or make it a 'const'",
  "check.asyncNestedMovesIn":
    "the async nested function '{0}' holds '{1}', which only moves, so its future would need the one '{1}' on every call; write it as an async arrow, which then runs once, or take '{1}' as a parameter",
  "check.asyncRecursion":
    "an async function can't await another of itself, since its state would have to hold itself; loop inside one instead",
  "check.asyncReturnType":
    "an async function's return type is 'Promise<T>', the type of what it gives once awaited",
  "check.awaitUsingArm":
    "'await using' can't be declared inside a match arm, where nothing can be awaited yet; declare it before the 'match'",
  "check.awaitUsingAsync":
    "'await using' can only be used inside an 'async' function",
  "check.awaitUsingFinally":
    "'await using' can't be declared in a 'try' with a 'finally', where nothing can be awaited yet; declare it before the 'try'",
  "check.awaitUsingGenerator":
    "'await using' can't be declared in a generator, which may be dropped at a 'yield' before the scope ends; declare it in the async function that reads the generator",
  "check.awaitUsingNoDisposer":
    "'{0}' can't be declared with 'await using': its type '{1}' has no async disposer to await at the end of the scope; declare 'async [Symbol.asyncDispose]()' in its class",
  "check.awaitUsingSyncDisposer":
    "'{0}' can't be declared with 'await using': its type '{1}' has no async disposer to await at the end of the scope; declare 'async [Symbol.asyncDispose]()' in its class, or declare it with 'using', which runs its '[Symbol.dispose]()'",
  "check.breakOutside": "'break' can only be used inside a loop or 'switch'",
  "check.cAsync":
    "a C function can't be async; C calls return when they finish",
  "check.cComptimeParam":
    "a C function can't take a comptime parameter: C takes every argument at run time",
  "check.cFunctionPointer":
    "a C function pointer takes and gives numbers, booleans and raw pointers, and doesn't throw, unlike '{0}'",
  "check.cGenerator": "a C function can't be a generator; drop the '*'",
  "check.cGlobalName":
    "a C global is declared by its name, as in 'declare let counter: i64;'",
  "check.cGlobalType": "the C global '{0}' needs its type written",
  "check.cGlobalValue":
    "the C global '{0}' has the value C gives it; drop the '='",
  "check.cMain": "'main' can't be a C function; it is where the program starts",
  "check.cParam":
    "a C function's parameter can't be a '{0}'; C takes numbers, booleans, raw pointers like 'Ptr<u8>' and '@c' structs",
  "check.cReturn":
    "a C function can't return a '{0}'; C gives numbers, booleans, raw pointers and '@c' structs",
  "check.cReturnType":
    "a C function needs its return type written, 'void' if it returns nothing",
  "check.cThrows": "a C function can't throw; C reports failures in its result",
  "check.cVarArgsLast":
    "a C function's variadic arguments are written last, as '...args: CVarArgs'",
  "check.cVariadicStruct":
    "a variadic C function can't take or give a '@c' struct; pass a pointer to it",
  "check.callThrowsContextual":
    "{2} can throw '{0}', but the closure is given as '{1}', which throws nothing; catch it inside the closure with try/catch",
  "check.cloneMethod":
    "a 'clone' method must take no parameters and return '{0}', since it replaces the compiler's copy",
  "check.closureConstant":
    "cannot {0} '{1}{2}' in this closure because '{1}' is a constant; declare it with 'let'",
  "check.closureReplaces":
    "this closure may give '{0}' another member here, and a call after that would read it, so a check made outside the closure doesn't hold in it; check '{0}' again inside the closure",
  "check.closureExtraParam":
    "'{0}' passes {1} arguments, so this closure can't take '{2}'",
  "check.closureExtraParamOne":
    "'{0}' passes {1} argument, so this closure can't take '{2}'",
  "check.closureThrowsContextual":
    "this closure throws '{0}', but the closure is given as '{1}', which throws nothing; catch it inside the closure with try/catch",
  "check.closureThrowsGiven":
    "this closure throws '{0}', but it is given as '{1}', which throws '{2}'; catch it inside the closure with try/catch",
  "check.closureThrowsGivenNothing":
    "this closure throws '{0}', but it is given as '{1}', which throws nothing; catch it inside the closure with try/catch",
  "check.comptimeArgument":
    "a comptime parameter takes an integer, a boolean, a string, an enum member or a string array",
  "check.comptimeRest":
    "a function with comptime parameters can't take a rest parameter yet, unless it is a tag, whose values follow its strings, as in 'comptime strings: TemplateStringsArray, ...values: T[]'",
  "check.constArrowExtra":
    "the const's type passes {0} arguments, so this arrow can't take this parameter",
  "check.constArrowExtraNamed":
    "the const's type passes {0} arguments, so this arrow can't take '{1}'",
  "check.constArrowExtraNamedOne":
    "the const's type passes {0} argument, so this arrow can't take '{1}'",
  "check.constArrowExtraOne":
    "the const's type passes {0} argument, so this arrow can't take this parameter",
  "check.constCrosses":
    "this can run beside another task, so it can't read '{0}', whose '{1}' only one thread may use; make one in each task",
  "check.constCrossesCounted":
    "this can run beside another task, so it can't read '{0}', whose '{1}' counts its owners without atomics; use a 'shared' value instead, or make one in each task",
  "check.constCrossesHere":
    "this can run on another thread, beside the rest of the program",
  "check.constCrossesOwn":
    "this can run beside another task, so it can't read '{0}', whose type '{1}' only one thread may use; make one in each task",
  "check.constCrossesThrough":
    "this can run on another thread, beside the rest of the program, and reads it through '{0}'",
  "check.constCrossesUnlocked":
    "this can run beside another task, so it can't read '{0}', whose '{1}' changes without a lock; use an 'Atomic' or a 'Lock' instead, or make one in each task",
  "check.constNameTaken":
    "'{0}' already names something every program has; call the const something else",
  "check.constThrowsUndeclared":
    "'{0}' can throw '{1}', which its type '{2}' doesn't declare; add 'throws {1}' to the const's type",
  "check.constructorParametersGeneric":
    "'ConstructorParameters' of the generic class '{0}' isn't supported yet: its parameters' types depend on type arguments, and none are chosen here",
  "check.constructorThrowsLate":
    "a constructor can only throw before it assigns its first field, so a failed 'new' leaves nothing half built; field initializers count as assigned first, so check and throw before assigning, then assign the fields",
  "check.continueLabel": "'continue' can only jump to a label on a loop",
  "check.continueOutside": "'continue' can only be used inside a loop",
  "check.dynFieldNarrower":
    "cannot assign to '{0}' through a '{1}', which may hold a '{2}': its '{0}' takes only '{3}', and this may be any '{4}'; {5}, or change it through a method",
  "check.dynFieldDeclare":
    "its type there comes from the value it starts as, so declare it as '{0}'",
  "check.dynFieldSame": "give '{0}' the same type in both",
  "check.dynHeldHere": "a '{0}' goes in a '{1}' here",
  "check.exportComptimeParam":
    "an exported function can't take a comptime parameter, since its caller gives it run-time values",
  "check.exportDefault":
    "an exported function's parameter can't have a default in a library, since C callers pass every argument",
  "check.exportGenerator":
    "a library can't export a generator to C, which has no generators",
  "check.exportGeneric":
    "a library can't export a generic function to C, which has no generics; export one for each type",
  "check.exportName":
    "a library can't export '{0}' to C, which needs a name of ASCII letters, digits and underscores that isn't a C or C++ keyword",
  "check.exportNameTaken":
    "a library can't export '{0}' to C, since C's library or the Fish runtime already uses that name",
  "check.exportParam":
    "an exported function's parameter can't be a '{0}' in a library; C takes numbers, booleans, raw pointers like 'Ptr<u8>', '@c' classes and enums of integers",
  "check.exportReturn":
    "an exported function can't return a '{0}' in a library; C gives numbers, booleans, raw pointers, '@c' classes and enums of integers",
  "check.exportThrows":
    "a library can't export a function that throws to C, which has no exceptions; return a status instead",
  "check.fieldUnassigned":
    "property '{0}' has no initializer and is not definitely assigned in the constructor",
  "check.generatorNeverYields":
    "this generator never yields, so what it gives can't be told; declare it as '{0}<T>'",
  "check.generatorNeverYieldsOne":
    "'{0}' describes values of many types, and this generator never yields one to tell which it gives; yield a value, or declare that it yields a type of its own, like 'i64'",
  "check.generatorRecursion":
    "a generator can't make another of itself, since its state would have to hold itself; loop inside one generator instead",
  "check.generatorReturnType":
    "a generator function's return type is '{0}<T>', the type of what it yields",
  "check.genericArrowConstType":
    "a const holding a generic arrow takes its type from the arrow; drop the const's written type",
  "check.genericOuterName":
    "{0} is generic, so it is made apart from the function around it and can't use '{1}' from there; pass it as a parameter, or declare it at the top level",
  "check.genericOuterTypes":
    "{0} is generic, so it is made apart from the function around it and can't use its types; declare it at the top level",
  "check.genericThis":
    "{0} is generic, so it is made anew for each call and can't use 'this'; pass what it needs as a parameter",
  "check.jsCallValue":
    "this call gives a package's function a value with no JS form yet",
  "check.jsConstRead":
    "reading this package's const isn't supported yet, as its value has no JS form",
  "check.jsCrossing":
    "a Fish value becomes a JS value only where a call or a write gives it to JS, or through 'JsValue.from(value)'; a package's object comes only from JS",
  "check.jsGivesUncrossable":
    "{0} gives a '{1}', which can't cross between Fish and JS yet: {2}",
  "check.jsTakesUncrossable":
    "{0} takes a '{1}', which can't cross between Fish and JS yet: {2}",
  "check.keepsLent":
    "'{0}' keeps what it is lent in 'this', but a call of it made while it was still being checked was taken not to; store an owned value instead, or don't lend it a value of the caller's own",
  "check.labelNotFound": "cannot find label '{0}'{1}",
  "check.lazyInitializer":
    "a lazy value's initializer takes no parameters, no type parameters and isn't async, as in 'lazy(() => load())'",
  "check.lazyType":
    "a lazy const's type is 'Lazy<T>', as in 'const config: Lazy<Config> = lazy(() => load())'",
  "check.letGenericFunction":
    "'{0}' needs its value where it is declared, since a generic function type describes the generic function it holds",
  "check.letInterface":
    "'{0}' needs its value where it is declared, since an interface describes a value of some concrete type",
  "check.letNeverAssigned":
    "'{0}' is never assigned, so nothing gives it a type; declare it with one, like 'let {0}: string'",
  "check.letVoid": "'{0}' can't be of type 'void', which no value has",
  "check.libraryNoExports":
    "a library has nothing for C to call; mark functions with 'export'",
  "check.lifetimeNotFound": "cannot find lifetime '{0}'{1}",
  "check.lifetimeUnborrowed":
    "no parameter is borrowed for lifetime '{0}'; write 'Ref<T, {0}>' on the parameter the result points into",
  "check.lifetimeUndeclared":
    "cannot find lifetime '{0}'; declare it as '<{0} extends Lifetime>'",
  "check.loopNarrowedField":
    "can't {0} '{1}' here: earlier in this loop a field it reaches was read as narrowed by what was known before the loop, and the next time round it may hold another member; check it inside the loop",
  "check.loopNarrowedLend":
    "can't lend '{0}' mutably here: earlier in this loop it was read as narrowed by what was known before the loop, and the next time round it may hold another member; check or assign it inside the loop",
  "check.lostNarrowing":
    "'{0}' may change from here on; check it again after this, or read it into a const before",
  "check.macroParamType":
    "a macro's parameter takes the declaration it is applied to, so its type is 'Ast' or 'AstStmt'",
  "check.macroParams":
    "a macro takes the declaration it is applied to, then any arguments, as in 'macro function {0}(input: Ast): Ast'",
  "check.macroReturns":
    "a macro gives the declarations it makes, so it says so, as in 'macro function {0}(input: Ast): Ast'",
  "check.macroTypeParams":
    "a macro takes no type parameters, as in 'macro function {0}(input: Ast): Ast'",
  "check.mainParams": "main() takes no parameters",
  "check.initParams": "'@init' function takes no parameters",
  "check.initGeneric": "'@init' function can't be generic",
  "check.initAsync": "'@init' function can't be async",
  "check.initGenerator": "'@init' function can't be a generator",
  "check.initThrows": "'@init' function can't throw",
  "check.initReturns": "'@init' function must return 'void'",
  "check.initMain": "'@init' can't mark 'main'",
  "check.threadLocalName":
    "a '@threadLocal' variable is declared by its name, as in '@threadLocal let x: i64 = 0;'",
  "check.threadLocalValue":
    "the '@threadLocal' variable '{0}' needs a compile-time constant initializer",
  "check.threadLocalConst":
    "the '@threadLocal' variable '{0}' needs a compile-time constant initializer of primitives, null pointers, fixed arrays, or plain structs",
  "check.linkNoRoute":
    "the link to '{0}' reaches no route the program adds; link to a path one of its routes serves",
  "check.linkMethod":
    "no route serves {1} '{0}': the routes for this path answer {2}; follow the link with one of those methods",
  "check.linkField":
    "the form posting to '{1}' submits a field '{0}', but its handler reads a '{2}', whose fields are '{3}'; name one of those fields",
  "check.linkMissing":
    "the form posting to '{0}' submits no field '{1}', which its handler's '{2}' requires; add an input named '{1}'",
  "check.mainReturns":
    "main() returns nothing or an i32 exit code; annotate it `main(): i32`",
  "check.mustDeclareThrow":
    "{0} must declare 'throws {1}' after its return type to throw here, or catch it with try/catch",
  "check.mustDeclareThrows":
    "{0} must declare 'throws {1}' after its return type since {2} can throw '{1}', or catch it with try/catch",
  "check.nestedMoves":
    "the nested function '{0}' moves '{1}' out of the variables it uses, which a second call couldn't do again; take it as a parameter instead",
  "check.nestedThis":
    "'this' inside the nested function '{0}' isn't the enclosing method's; pass what it needs as a parameter",
  "check.noImplementation":
    "'{0}' has no implementation; follow its overload signatures with a 'function {0}' that has a body",
  "check.noMain": "no main() function; execution starts there",
  "check.notAllPathsReturn": "not all code paths return a value",
  "check.overloadIncompatible":
    "this overload signature is not compatible with its implementation: {0}",
  "check.overloadedOuterName":
    "{0} is overloaded, so it is made apart from the function around it and can't use '{1}' from there; pass it as a parameter, or declare it at the top level",
  "check.overloadedOuterTypes":
    "{0} is overloaded, so it is made apart from the function around it and can't use its types; declare it at the top level",
  "check.overloadedThis":
    "{0} is overloaded, so it is made apart from the function around it and can't use 'this'; pass what it needs as a parameter",
  "check.raiseWrappedTwice":
    "{2} can throw '{0}', which {1} both wrap; throw one of them yourself",
  "check.raiseWrong":
    "{3} can throw '{0}', which isn't the '{1}' that {2} throws; convert it to '{1}'",
  "check.raiseWrongFrom":
    "{3} can throw '{0}', which isn't the '{1}' that {2} throws; convert it, or have '{4}' implement 'From<{0}>'",
  "check.rcUpdateCapture":
    "a closure inside an Rc's 'update' can't capture '{0}': its interior-mutable parts are borrowed where they live, outside 'update'",
  "check.recursiveReturnType":
    "'{0}' needs a return type annotation because it calls itself",
  "check.redeclare": "cannot redeclare '{0}' in the same scope",
  "check.refBorrowsNothing":
    "this function returns a reference but borrows nothing it could point into; return an owned value instead",
  "check.refSeveral":
    "this function returns a reference and takes several, so say which it points into: declare '<A extends Lifetime>' and write 'Ref<T, A>' on that parameter and the return type",
  "check.requiredAfterOptional":
    "a required parameter can't follow an optional one; move it before them, or make it optional too",
  "check.rustAsync":
    "the Rust function '{0}' can't be async; it returns when the Rust function does",
  "check.rustCantGive": "the Rust function '{0}' can't give a '{1}': {2}",
  "check.rustCantTake": "a Rust function can't take a '{0}': {1}",
  "check.rustDeclaredElsewhere":
    "'{0}::{1}' is declared elsewhere as {2}; declare it with the same types",
  "check.rustGenerator":
    "the Rust function '{0}' can't be a generator; it returns when the Rust function does",
  "check.rustReturnType":
    "the Rust function '{0}' needs its return type written, 'void' if it returns nothing",
  "check.rustTypeArgument":
    "the Rust function '{0}' can't take '{1}' as a type argument: {2}",
  "check.rustThrows":
    "the Rust function '{0}' throws a Rust 'Err' as Fish's 'Error', made from its Display text, or as a Rust type declared in a 'rust:' block, not as a '{1}'",
  "check.selfCallReturnType":
    "'{0}' calls itself, so its return type has to be written, as TypeScript requires, as in 'function {0}(...): T'",
  "check.sharedUpdateCapture":
    "a closure inside a shared value's 'update' can't capture '{0}': other tasks borrow its interior-mutable parts without the lock",
  "check.tagStrings":
    "'{0}' can't be a tag: its first parameter has to be 'comptime strings: TemplateStringsArray', so the template's text is known while compiling",
  "check.taskThrows":
    "this task can throw '{0}', but the group's closure declares it throws '{1}'; declare the task's error too, or leave the 'throws' clause out so it is inferred",
  "check.taskThrowsNothing":
    "this task can throw '{0}', but the group's closure declares it throws nothing; declare the task's error too, or leave the 'throws' clause out so it is inferred",
  "check.throwWrappedTwice":
    "this 'throw' throws '{0}', which {1} both wrap; throw one of them yourself",
  "check.throwWrong":
    "this 'throw' throws '{0}', which isn't the '{1}' that {2} throws; convert it to '{1}'",
  "check.throwWrongFrom":
    "this 'throw' throws '{0}', which isn't the '{1}' that {2} throws; convert it, or have '{4}' implement 'From<{0}>'",
  "check.throwsVoid": "a function can't throw 'void'; throw a value",
  "check.timerCapturedChange":
    "a timer's function owns what it captures, so changing '{0}' would change only its own copy; keep that state in a shared value, like 'shared({ count: new Atomic(0) })'",
  "check.topConstValue": "a top-level 'const' needs its value",
  "check.topLet":
    "a top-level 'let' would be a global that changes; use 'const', whose value is computed while compiling, or a const holding an Atomic or a Lock",
  "check.topLevelDeclarations":
    "only declarations are allowed at the top level; move this into main()",
  "check.topUsing":
    "a top-level '{0}' has no scope to end, so its value would never be disposed; declare it in the function that uses it",
  "check.typeofClass":
    "'typeof' of the class '{0}' isn't supported yet, since classes aren't values in Fish; name the class itself as the type",
  "check.typeofDepends":
    "'typeof {0}' can't name its result, which depends on the type of the argument given for '{1}'; write the return type",
  "check.typeofGeneric":
    "'typeof' of the generic function '{0}' isn't supported yet: it has a type per instance, and none is chosen here",
  "check.typeofGenericClass":
    "'typeof' of the generic class '{0}' isn't supported yet: what it constructs depends on type arguments, and none are chosen here",
  "check.typeofMidClass":
    "'typeof {0}' needs {0}'s result, worked out from its body, while the field types of '{1}' are being worked out; write {0}'s return type",
  "check.typeofMissing":
    "'typeof' in a type names a top-level function or const, and there is none named '{0}'",
  "check.typeofParam":
    "'typeof' of the parameter '{0}' isn't supported yet; name the parameter's type itself",
  "check.typeofSelf":
    "'typeof {0}' is used in working out {0}'s own type, so that type would depend on itself; write it out",
  "check.unknownJson":
    "this 'unknown' can't be written as JSON, since the program puts a '{0}' in one, which has no JSON form",
  "check.updatePromiseCounted":
    "'{0}' lends what it holds only while its callback runs, so the callback can't give a Promise that uses it: the Promise would run after the value is released; copy what the work needs out in '{0}' and await outside it, then call 'update' again to write the result back",
  "check.updatePromiseLocked":
    "'{0}' lends what it holds only while its callback runs, so the callback can't give a Promise that uses it: the Promise would run after the lock is released; copy what the work needs out in '{0}' and await outside it, then call 'update' again to write the result back",
  "check.usingCapturedClosure":
    "'{0}' can't be held by this closure: it is declared with 'using', so its value belongs to its scope, which disposes it; call a closure that borrows it where it is made, or lend '{0}' to a function as a 'Ref<{1}>' or a 'Mut<{1}>'",
  "check.usingCapturedNested":
    "'{0}' can't be held by the nested function '{2}': it is declared with 'using', so its value belongs to its scope, which disposes it; call a closure that borrows it where it is made, or lend '{0}' to a function as a 'Ref<{1}>' or a 'Mut<{1}>'",
  "check.usingNeedsValue":
    "'{0} {1}' needs its value where it is declared, as TypeScript requires",
  "check.usingNoDisposer":
    "'{0}' can't be declared with 'using': its type '{1}' has no disposer to run at the end of the scope; declare '[Symbol.dispose]()' in its class, or use 'const'",
  "check.usingOneName":
    "a '{0}' declaration binds one name, since its whole value is disposed at the end of the scope; name the value, and read its parts from that name",
  "check.usingOption":
    "'{0}' can't be declared with '{1}': its value is a '{2}', which may be null; handle the null first, then declare the '{1}' with the value that is there",
  "check.generatorThis":
    "{0} is a generator, so it is made apart from the function around it and can't use 'this'; pass what it needs as a parameter",
  "check.generatorOuterName":
    "{0} is a generator, so it is made apart from the function around it and can't use '{1}' from there; pass it as a parameter, or declare it at the top level",
  "check.generatorOuterTypes":
    "{0} is a generator, so it is made apart from the function around it and can't use its types; declare it at the top level",
  "check.mutualThis":
    "{0} is mutually recursive, so it is made apart from the function around it and can't use 'this'; pass what it needs as a parameter",
  "check.mutualOuterName":
    "{0} is mutually recursive, so it is made apart from the function around it and can't use '{1}' from there; pass it as a parameter, or declare it at the top level",
  "check.mutualOuterTypes":
    "{0} is mutually recursive, so it is made apart from the function around it and can't use its types; declare it at the top level",
  "check.probeName":
    "a probe's name is what tracers attach to, so it is letters, digits and '_', unlike '{0}'",
  "check.probePlain":
    "a probe is a plain declaration: not generic, async, a generator or throwing",
  "check.probeArity":
    "a probe takes at most 10 arguments, as DTrace's arg0 to arg9, not {0}",
  "check.probeParams":
    "a probe's parameters are plain: no rest, optional or default ones",
  "check.probeArgument":
    "a probe's argument is an integer of up to 64 bits, a boolean or a string, which tracers read, not a '{0}'",
  "check.probeReturns":
    "a probe gives nothing back, so its return type is 'void'",
  "check.alternativeUnbound":
    "'{0}' isn't bound by the first alternative; every alternative of a pattern binds the same names",
  "check.alternativeType":
    "'{0}' is a '{1}' here but a '{2}' in the first alternative; every alternative binds a name with one type",
  "resolve.abstractClassType":
    "'{0}' is an abstract class, which only exists embedded in its subclasses, so it can't be a value's type; describe what they share with an interface instead",
  "resolve.aliasCircular":
    "type '{0}' circularly references itself; a type can hold itself only inside an object, a tuple or an array",
  "resolve.aliasFieldsPending":
    "type '{0}' reads a class's fields while that class's own field types are being worked out from it, so it can't be computed yet",
  "resolve.aliasOneTypeArg":
    "type '{0}' expects {1} type argument, but got {2}",
  "resolve.aliasTooDeep":
    "type '{0}' is nested more than 64 alias instances deep while being computed; a type that uses itself must reach a branch that stops sooner",
  "resolve.aliasTooMany":
    "computing type '{0}' needed more than 20000 alias instances; a type that branches as it recurses grows exponentially",
  "resolve.aliasTypeArgs": "type '{0}' expects {1} type arguments, but got {2}",
  "resolve.arrayGenericFunction":
    "an array can't hold a generic function type: that would box it in a Dyn, whose table holds one function, and a generic function is a family made one per call; give it one type, as '(x: i64) => i64', or take it as a parameter",
  "resolve.arrayInterface":
    "an array can't hold the interface type '{0}' directly, since its values may each be a different type; use 'Dyn<{0}>[]' to hold any of them",
  "resolve.atomicKind":
    "'Atomic' holds an integer or a boolean, not '{0}'; use a 'Lock' for other values",
  "resolve.atomicWide":
    "'Atomic' holds integers of up to 64 bits, not '{0}', which not every processor changes in one step; use a 'Lock'",
  "resolve.borrowVoid": "there is no 'void' value to borrow",
  "resolve.boundKind":
    "a type parameter's bound must be an interface, an object type, or a union, primitive, literal or brand type, not '{0}'",
  "resolve.brandArgs":
    "'Brand' takes the type it brands and a tag naming it, like 'Brand<usize, \"UserId\">'",
  "resolve.brandBase":
    "a brand's base is a number, boolean, string or bigint type, not '{0}'",
  "resolve.builtInTypeName": "'{0}' is a built-in type",
  "resolve.cannotFindType": "cannot find type '{0}'{1}",
  "resolve.channelArgs":
    "'Channel' takes the type it carries, like 'Channel<string>'",
  "resolve.channelBorrow":
    "a 'Channel' carries values to other tasks, so it can't carry a '{0}', which borrows from where it was made",
  "resolve.channelCounted":
    "a 'Channel' carries values to other tasks, so it can't carry a '{0}', which counts its owners without atomics, so only one thread may use it; use a 'shared' value instead",
  "resolve.channelInterior":
    "a 'Channel' carries values to other tasks, so it can't carry a '{0}', which changes without a lock",
  "resolve.channelNull":
    "a 'Channel' can't carry '{0}': 'receive' gives null once the channel is closed, so a null sent through it would look the same; wrap it, as in 'Channel<{ value: {0} }>'",
  "resolve.channelPointer":
    "a 'Channel' carries values to other tasks, so it can't carry a '{0}', which is a raw pointer no thread can vouch for",
  "resolve.comptimeParamType":
    "a comptime parameter takes an integer, a boolean, a string, an enum member or a string array, not '{0}'",
  "resolve.constTypeParam":
    "'const' type parameters of classes, interfaces and type aliases aren't supported; write 'const' on a function's or a method's type parameter",
  "resolve.countedJoinHandle":
    "an '{0}' can't hold a JoinHandle: every clone could await it, and a task's result can be awaited in one place only",
  "resolve.countedReference":
    "an '{0}' can't hold a reference ('{1}'), which borrows from one place that every clone would outlive",
  "resolve.defaultParamType":
    "defaults on parameters of type '{0}' are not supported yet",
  "resolve.duplicateMember": "duplicate member '{0}'",
  "resolve.duplicateTypeName": "duplicate type name '{0}'",
  "resolve.dynArgs":
    "'Dyn' takes the interface its values implement, like 'Dyn<Handler>'",
  "resolve.enumHoldsItself":
    "enum '{0}' holds itself with other type arguments, which would make it infinitely large",
  "resolve.fieldGenericFunction":
    "a field can't hold a generic function type: that would box it in a Dyn, whose table holds one function, and a generic function is a family made one per call; give it one type, as '(x: i64) => i64', or take it as a parameter",
  "resolve.fieldInterface":
    "a field can't have the interface type '{0}'; use a type parameter instead",
  "resolve.fixedArrayArgs":
    "'FixedArray' takes an element type and a length, like 'FixedArray<i64, 4>'",
  "resolve.fixedArrayInterface":
    "a FixedArray can't hold the interface type '{0}' directly; use 'Dyn<{0}>'",
  "resolve.fixedArrayLength":
    "a FixedArray's length is a number written in place, like 'FixedArray<i64, 4>'",
  "resolve.fixedArrayNegative": "a FixedArray's length can't be negative",
  "resolve.fixedArrayTooLarge":
    "a FixedArray holds at most 64 KiB inline, whatever its elements hold inline counted; use an array, 'T[]', for more",
  "resolve.generatorArgs":
    "'{0}' takes the type it yields, like '{0}<i64>', then optionally the type it returns and the type 'next' sends",
  "resolve.generatorSendsGenerator":
    "a value sent into a generator has one type, and '{0}' describes many; pass it to the generator function as a parameter instead",
  "resolve.generatorSendsInterface":
    "a value sent into a generator has one type, and the interface '{0}' describes many; use 'Dyn<{0}>', or pass it to the generator function as a parameter",
  "resolve.getterImplicitAny":
    "getter '{0}' implicitly returns 'any'; add a return type",
  "resolve.givesArgs": "'{0}' takes the type it gives, like '{0}<i64>'",
  "resolve.holdsAbstract": "{0} can't hold a '{1}' yet: name a concrete type",
  "resolve.holdsArgs": "'{0}' takes the type it holds, like '{0}<i64>'",
  "resolve.holdsNodeArgs": "'{0}' takes the type it holds, like '{0}<Node>'",
  "resolve.holdsReference": "'{0}' can't hold a reference yet ('{1}')",
  "resolve.indexSignatureIntegerKey":
    "an index signature is keyed by 'string' so far; for keys of another type use a 'Map', or an array for consecutive numbers",
  "resolve.indexSignatureKey":
    "an index signature is keyed by 'string' so far; for keys of another type use a 'Map'",
  "resolve.inferMissingOptional":
    "'infer {0}' matched nothing in '{1}', since the optional field holding it is missing; TypeScript would give 'unknown' for it",
  "resolve.inferOutside":
    "'infer {0}' declares a type only inside a conditional type's 'extends' clause, like 'T extends (infer U)[] ? U : never'",
  "resolve.interfaceDuplicateMember":
    "duplicate member '{0}' in interface '{1}'",
  "resolve.interfaceDuplicateStatic":
    "duplicate static member '{0}' in interface '{1}'",
  "resolve.interfaceExtends": "an interface can only extend interfaces",
  "resolve.interfaceMergeMemberConflict":
    "member '{0}' in merged interface '{1}' is declared with conflicting types: '{2}' and '{3}'",
  "resolve.interfaceMergeStaticConflict":
    "static member '{0}' in merged interface '{1}' is declared with conflicting types: '{2}' and '{3}'",
  "resolve.interfaceMergeTypeParamConstraint":
    "merged declarations of interface '{0}' have different constraints on type parameter '{1}': '{2}' and '{3}'",
  "resolve.interfaceMergeTypeParamCount":
    "merged declarations of interface '{0}' have different type parameter counts: {1} and {2}",
  "resolve.interfaceMergeTypeParamDefault":
    "merged declarations of interface '{0}' have different defaults on type parameter '{1}': '{2}' and '{3}'",
  "resolve.interfaceMergeTypeParamModifier":
    "merged declarations of interface '{0}' have different modifiers on type parameter '{1}'",
  "resolve.interfaceMergeTypeParamName":
    "merged declarations of interface '{0}' have different type parameter names: '{1}' and '{2}'",
  "resolve.interfaceNeverEnds":
    "instantiating interface '{0}' never ends: each instance needs another with larger type arguments",
  "resolve.interfaceOneTypeArg":
    "interface '{0}' expects {1} type argument, but got {2}",
  "resolve.interfaceOverloads":
    "'{0}' is declared twice in interface '{1}'; declare all of a method's overloads in one interface declaration",
  "resolve.interfaceTypeArgs":
    "interface '{0}' expects {1} type arguments, but got {2}",
  "resolve.intersectionClasses":
    "an intersection holds at most one class, which gives its values' layout, not both '{0}' and '{1}'",
  "resolve.intersectionMethodTypes":
    "method '{0}' has different types on each side of '&'",
  "resolve.intersectionPropertyTypes":
    "property '{0}' has type '{1}' on one side of '&' and '{2}' on the other",
  "resolve.intersectionUnsatisfied":
    "'{0}' doesn't satisfy '{1}', so the intersection has no values",
  "resolve.joinHandleArgs":
    "'JoinHandle' takes the type its task gives, like 'JoinHandle<i64>'",
  "resolve.lengthArgs":
    "'{0}' takes a length as an integer that isn't negative, like '{0}<64>'",
  "resolve.lengthRefinesString":
    "'MinLength' and 'MaxLength' refine 'string', not '{0}'",
  "resolve.lifetimeName":
    "a lifetime is a name declared as '<A extends Lifetime>'",
  "resolve.mapArgs":
    "'{0}' takes its key and value types, like '{0}<string, i64>'",
  "resolve.mappedNeedsType":
    "a mapped type needs the type of its fields, like '{ [{0} in keyof T]: i64 }'",
  "resolve.mappedRenamedTwice":
    "two keys of this mapped type are both renamed '{0}', and an object type has each field once",
  "resolve.methodImplicitAny":
    "method '{0}' implicitly returns 'any'; add a return type",
  "resolve.minLengthOverMax":
    "'MinLength' is greater than 'MaxLength', so no string holds to both",
  "resolve.notGeneric": "type '{0}' is not generic",
  "resolve.nullableDefault":
    "a parameter that may be null can have only 'null' as its default so far, since a passed null and a missing argument would look the same; write '{0}?: ...' and give the default in the body",
  "resolve.optionArgs":
    "'Option' takes the type it may hold, like 'Option<i64>'",
  "resolve.paramImplicitAny":
    "parameter '{0}' implicitly has an 'any' type; add a type annotation",
  "resolve.pointerArgs": "'{0}' takes the type it points to, like '{0}<u8>'",
  "resolve.promiseArgs":
    "'Promise' takes the type it gives once awaited, like 'Promise<i64>'",
  "resolve.propertyImplicitAny":
    "property '{0}' implicitly has an 'any' type; add a type annotation",
  "resolve.rangeArgs":
    "'Range' takes its least and greatest values as integers, the least first, like 'Range<1, 100>'",
  "resolve.rangeRefinesNumber": "'Range' refines a number type, not '{0}'",
  "resolve.readonlyArrayArgs":
    "'ReadonlyArray' takes the type of its elements, like 'ReadonlyArray<i64>'",
  "resolve.referenceArgs":
    "type '{0}' takes the type it borrows, and optionally a lifetime",
  "resolve.refinementIntersected":
    "'{0}' refines the type it is intersected with, like '{1}'",
  "resolve.refinementNeedsType":
    "a refinement refines a type, like 'i64 & Range<1, 100>'",
  "resolve.refinementOneType":
    "a refinement refines one type, like 'i64 & Range<1, 100>'",
  "resolve.refinementRangeAndLengths":
    "'Range' refines a number type and 'MinLength' and 'MaxLength' a string, so they can't refine one type together",
  "resolve.refinementTwice": "this refinement is written twice",
  "resolve.requiredTypeParamAfterDefault":
    "required type parameter '{0}' can't follow one with a default; move it before those, or give it a default too",
  "resolve.restParamArray":
    "a rest parameter takes an array of the values, as in '...{0}: {1}[]'",
  "resolve.setArgs": "'{0}' takes the type of its members, like '{0}<string>'",
  "resolve.sharedArgs":
    "'shared' takes the type it holds, like 'shared<State>'",
  "resolve.sharedBorrow":
    "a 'shared' value is used from many threads at once, so it can't hold a '{0}', which borrows from one place, which other threads can't keep alive",
  "resolve.sharedCounted":
    "a 'shared' value is used from many threads at once, so it can't hold a '{0}', which counts its owners without atomics, so only one thread may use it; use a 'shared' value instead",
  "resolve.sharedInterior":
    "a 'shared' value is used from many threads at once, so it can't hold a '{0}', which changes without a lock; use an 'Atomic' or a 'Lock' instead",
  "resolve.sharedJoinHandle":
    "a 'shared' value can't hold a JoinHandle: every clone could await it, and a task's result can be awaited in one place only",
  "resolve.sharedPointer":
    "a 'shared' value is used from many threads at once, so it can't hold a '{0}', which is a raw pointer no thread can vouch for",
  "resolve.staticImplicitAny":
    "static method '{0}' implicitly returns 'any'; add a return type",
  "resolve.staticNoThis": "a static method has no 'this'",
  "resolve.staticOutsideInterface":
    "only an interface declaration can declare static members; declare 'interface' with the static method and use it as a bound",
  "resolve.stdClassName": "'{0}' is a std class; give yours another name",
  "resolve.thisType":
    "'this' as a type is supported only in a class's instance methods: in the return type, where it is the receiver's own class, and in parameter types, where it is the class that declares the method",
  "resolve.tupleRequiredAfterOptional":
    "a required element can't follow an optional one; move it before the optional elements",
  "resolve.tupleRestArray":
    "a tuple's rest element is an array type, like '...{0}[]'",
  "resolve.unionBareReferences":
    "unions of bare references are not supported yet; hold each in an object member with a tag, like '{ kind: \"a\"; node: Ref<A> }'",
  "resolve.unionGenericFunction":
    "a union can't hold a generic function type: that would box it in a Dyn, whose table holds one function, and a generic function is a family made one per call; give it one type, as '(x: i64) => i64', or take it as a parameter",
  "resolve.unionInterface":
    "an interface can't be a union member; '{0}' describes values without being one",
  "resolve.unionVoid": "'void' can't be a union member",
  "resolve.unitArgs":
    "'Unit' takes a number type and its unit, like 'Unit<f64, \"m/s\">', the unit names with powers over at most one '/'",
  "resolve.unitCancels":
    "the unit '{0}' cancels to none, so this is a plain '{1}'; write that instead",
  "resolve.utilityOneArg": "'{0}' takes one type argument, like '{1}'",
  "resolve.utilityTwoArgs": "'{0}' takes two type arguments, like '{1}'",
  "resolve.varianceIn":
    "type parameter '{0}' is marked 'in', so it can only be used where values go in, such as a parameter's type, not in a field or a return type; drop 'in' or write 'in out'",
  "resolve.varianceMisplaced":
    "'{0}' can only be written on a type parameter of a class, an interface or a type alias",
  "resolve.varianceOut":
    "type parameter '{0}' is marked 'out', so it can only be used where values come out, such as a field or a return type, not in a parameter's type; drop 'out' or write 'in out'",
  "resolve.tupleTwoRests": "a tuple type has at most one rest element",
  "resolve.tupleOptionalAfterRest":
    "an element after a rest element can't be optional; move it before the rest element",
  "resolve.sharedLocal":
    "a 'shared' value is used from many threads at once, so it can't hold a '{0}', which is a '@rust.local' Rust type, kept on the thread that made it; make it inside the task that uses it",
  "resolve.channelLocal":
    "a 'Channel' carries values to other tasks, so it can't carry a '{0}', which is a '@rust.local' Rust type, kept on the thread that made it; make it inside the task that uses it",
  "typefns.arrayIndex":
    "an array type is indexed by 'number', which gives its element type, here '{0}'",
  "typefns.closureOwnType":
    "'{0}' is a closure's own type here, which a type argument can't hold; write '{0}' where it is called, as in '<{1}>', or name it in a type argument of the signature, as in 'Box<{0}>'",
  "typefns.constructorParametersClass":
    "'ConstructorParameters' takes a class named with 'typeof', like 'ConstructorParameters<typeof Point>', not '{0}'",
  "typefns.dictionaryIndex":
    "a dictionary type is indexed by 'string' or string literals, which give its value type, here '{0}'",
  "typefns.fieldsPending":
    "{0} of '{1}' is needed while the field types of '{1}' are being worked out, so it can't be computed yet",
  "typefns.fixedArrayIndex":
    "a 'FixedArray' type is indexed by 'number', which gives its element type, here '{0}'",
  "typefns.instanceTypeConstructor":
    "'InstanceType' takes a constructor type or a class named with 'typeof', like 'InstanceType<typeof Point>', not '{0}'",
  "typefns.interfaceNotObject":
    "{0} takes an object type or a class, not the interface '{1}', whose methods aren't values in Fish; any type with a method is an interface, so move its fields into a 'type' with no methods and use that",
  "typefns.keyofNoFields":
    "'{0}' has no public fields, so 'keyof' of it has no keys",
  "typefns.keysNotLiterals":
    "{0} takes keys written as string literals, like '\"a\" | \"b\"', not '{1}'",
  "typefns.mapInterface":
    "a 'Map' can't hold the interface type '{0}' directly, since its values may each be a different type; use 'Dyn<{0}>'",
  "typefns.mapKey":
    "a 'Map' is keyed by strings or numbers, or unions of their literals, not '{0}'",
  "typefns.mapKeyCompound":
    "a 'Map' is keyed by strings or numbers, or unions of their literals, not '{0}'; a tuple, or a class or an enum with '@derive(Hash, Eq)', is a key when everything in it is, and a float never is",
  "typefns.notField": "'{0}' isn't a field of '{1}'",
  "typefns.notFieldOfMember": "'{0}' isn't a field of '{1}', a member of '{2}'",
  "typefns.notObject": "{0} takes an object type or a class, not '{1}'",
  "typefns.parametersBorrow":
    "'{0}' of a function taking '{1}' would make a tuple holding a borrow, which isn't supported yet",
  "typefns.parametersFunction":
    "'Parameters' takes a function type, like 'Parameters<(a: i64) => void>' or 'Parameters<typeof f>', not '{0}'",
  "typefns.partialTupleRest":
    "'Partial' of '{0}' would make a tuple with both optional and rest elements, which aren't supported yet",
  "typefns.pickNotField":
    "'{0}' isn't a field of '{1}', so 'Pick' can't keep it",
  "typefns.returnTypeFunction":
    "'ReturnType' takes a function type, like 'ReturnType<() => i64>' or 'ReturnType<typeof f>', not '{0}'",
  "typefns.setKey":
    "a 'Set' holds strings or numbers, or unions of their literals, not '{0}'",
  "typefns.setKeyCompound":
    "a 'Set' holds strings or numbers, or unions of their literals, not '{0}'; a tuple, or a class or an enum with '@derive(Hash, Eq)', is a key when everything in it is, and a float never is",
  "typefns.stringLiterals":
    "'{0}' takes string literals, like '{0}<\"a\" | \"b\">', not '{1}'",
  "typefns.templateHole":
    "a template literal type's hole takes a string, a number type, or string, number or boolean literals, not '{0}'",
  "typefns.templateTooLong":
    "this template literal type spells a string longer than 100000 characters",
  "typefns.templateTooMany":
    "this template literal type spells more than 10000 strings, too many for one union",
  "typefns.typeParamNotYet":
    "{0} of the type parameter '{1}' isn't supported yet: it is computed while compiling, from a type known then",
  "typefns.unionIndexMember":
    "an indexed access type of a union takes object types or classes, but '{0}' has the member '{1}'",
  "control.awaitAssign":
    "'await' can only be assigned with '=' to a variable or a field for now; await into a 'const' first, then use it",
  "control.awaitUsingAfterLabel":
    "this '{0}' is written straight after a label, where the disposer of 'await using {1}' can't be awaited before it; put it in a block, as in '{2}: { ... }'",
  "control.awaitUsingInCase":
    "'await using' can't be declared straight in a 'switch' case, whose scope is the whole 'switch' and not the case, as in TypeScript; put the case's statements in a block",
  "control.awaitUsingLeavesFinally":
    "this '{0}' leaves the scope of 'await using {1}' from inside a 'try' with a 'finally', where its disposer can't be awaited yet; leave the scope after the 'try', as by setting a variable in it and testing that after it",
  "control.awaitUsingLeavesHidden":
    "this '{0}' leaves the scope of 'await using {1}' where another '{1}' hides it, so its disposer can't be awaited here; give the inner '{1}' another name",
  "control.caseNotComparable": "type '{0}' is not comparable to type '{1}'",
  "control.catchAnnotation":
    "a catch parameter's type annotation must be 'unknown' or 'any' if specified: its type is what the 'try' can throw",
  "control.catchNeverRuns":
    "nothing in this 'try' can throw, so its 'catch' never runs; remove the try/catch",
  "control.constFunctionArrow":
    "a top-level const holding a function is supported when its value is an arrow written in place, as in 'const f = (x: i64) => ...'; declare the function with 'function', or call it by its own name",
  "control.forOfHead": "this 'for...of' head is not supported yet",
  "control.constNeedsValue":
    "a 'const' needs its value where it is declared, as TypeScript requires; use 'let' to assign it later",
  "control.constructorEarlyReturn":
    "a constructor can't return before every field is assigned",
  "control.constructorReturnValue":
    "a constructor can't return a value; write 'return' alone",
  "control.duplicateLabel": "duplicate label '{0}'",
  "control.emptyArrayType":
    "an empty array needs a type to say what it will hold, like 'let {0}: string[] = []'",
  "control.forAwaitGeneratorRef":
    "a 'for await' loop advances its generator, so it needs a 'Mut' reference to it, not a 'Ref'",
  "control.forAwaitIn": "'for await' loops over values with 'of', not 'in'",
  "control.forAwaitIterable":
    "'for await' loops over an async generator, a class with a '[Symbol.asyncIterator]' method, a Channel or a ReadableStream, not '{0}'",
  "control.forAwaitOutsideAsync":
    "'for await' can only be used inside an 'async' function",
  "control.forInAnnotation":
    "a 'for...in' variable can't have a type annotation; it holds each key, a string",
  "control.forInPattern":
    "a 'for...in' variable can't be a destructuring pattern; it holds each key, a string",
  "control.forOfAnnotation":
    "a 'for...of' variable can't have a type annotation; its type comes from what it loops over",
  "control.forOfAsyncGenerator":
    "an async generator's values are awaited, so loop over it with 'for await'",
  "control.forOfGeneratorRef":
    "a 'for...of' loop advances its generator, so it needs a 'Mut' reference to it, not a 'Ref'",
  "control.forOfIterable":
    "'for...of' needs an array, a Map, a Set, a string, a generator or an iterable class, not '{0}'{1}",
  "control.forOfMutArray":
    "'for...of mut' lends the elements of an array, not of '{0}'",
  "control.generatorReturnNeedsValue":
    "this generator returns '{0}', so its 'return' needs a value",
  "control.generatorReturnType":
    "to return a value from a generator, declare what it returns, as in 'Generator<{0}, string>'",
  "control.genericFunctionNotAssignable":
    "type '{0}' is not assignable to type '{1}': it takes a generic function, one that works for every type",
  "control.genericFunctionReturn":
    "type '{0}' is not assignable to return type '{1}': it takes a generic function, one that works for every type",
  "control.jumpOutOfComptime":
    "'{0}' can't leave a comptime block, which runs while compiling, before the program does",
  "control.lazyPromiseSpawn":
    "this Promise does nothing until it's awaited, since Fish's promises are lazy; add 'await', or wrap the call in 'spawn(...)' for fire-and-forget",
  "control.loopTemporary":
    "this loop would read from a value made just for it, which is gone before the loop's first pass; give the value a name first, as in 'const xs = ...;'",
  "control.matchReturnNeedsValue":
    "this match gives a value, so a 'return' in its arm needs one",
  "control.matchReturnUnused":
    "this match's value isn't used, so a 'return' in its arm can't give one, and it never leaves the function; return after the match instead",
  "control.nullishAssignTarget":
    "'??=' can only assign to a variable, or a field or element reached through variables, for now; read the rest into a 'const' first",
  "control.returnInterfaceReason":
    "type '{0}' is not assignable to return type '{1}': {2}",
  "control.returnOutOfComptime":
    "'return' can't leave a comptime block, which runs while compiling; give a value with a 'comptime' expression instead",
  "control.switchDefaults": "a 'switch' can have only one 'default'",
  "control.yieldLosesFields":
    "this yields a '{0}', and an earlier 'yield' made what the generator gives '{1}', which would drop some of it; write the function's return type, as in 'Generator<A | B>'",
  "control.returnLosesFields":
    "this returns a '{0}', and an earlier 'return' made the return type '{1}', which would drop some of it; write the function's return type",
  "control.thisAsBase":
    "'{0}' extends '{1}' by embedding one, so its 'this' can't be returned as '{1}'; write the return type as 'this', the class of the object the method is called on",
  "control.var": "'var' is not supported; use 'let' or 'const'",
  "control.yieldAssign":
    "'yield' can only be assigned with '=' to a variable or a field for now; yield into a 'const' first, then use it",
  "control.generatorGivesReason":
    "type '{0}' is not assignable to the '{1}' this generator {2}: {3}",
  "control.oneAsyncGenerator":
    "each async generator function's result is a type of its own, and this generator already {0} another function's; give it the results of one function, which can loop over the others with 'for await' and yield their values",
  "control.oneGenerator":
    "each generator function's result is a type of its own, and this generator already {0} another function's; give it the results of one function, which can 'yield*' the others",
  "control.oneIterable":
    "'{0}' describes values of many types, and a generator {1} one of them; this one already {1} '{2}', not '{3}'",
  "control.oneOfInterface":
    "'{0}' describes values of many types, and a generator {1} one of them; this one already {1} '{2}', not '{3}', so write 'Dyn<{0}>' in its return type for both",
  "control.yieldClosures":
    "this generator already yields another function; write its return type, like '{0}<{1}>', to yield both",
  "control.yieldClosuresApart":
    "this generator already yields '{0}', and this function is '{1}'; give both the same types, or write a return type naming a function type they both fit",
  "control.yieldNeedsValue":
    "a generator's 'yield' gives a value, like 'yield x;'",
  "control.yieldStarSends":
    "'yield*' passes on what 'next(x)' sends, a '{0}', and this generator takes a '{1}'; declare both to take the same type",
  "control.yieldSentType":
    "this 'yield' gives what 'next(x)' sends, so declare what that is, as in 'Generator<{0}, void, string>'",
  "control.pausingMatch":
    "'{0}' in a match arm needs the match to be a statement of its own, or all of a declaration's initializer or a return's value, matching a value it makes or a variable or a field of one; give the match's value a name first",
  "destructuring.arrayPattern":
    "'[ ... ]' destructures a tuple, like '[i64, string]', or an array, not '{0}'{1}",
  "destructuring.arrayPatternMove":
    "an array pattern reads each element as 'xs[i]', and a '{0}' would be moved out of the array, leaving a hole; index it and clone, or loop over it",
  "destructuring.emptyTupleLoop":
    "this tuple is empty, so a 'for...of' over it would never run its body",
  "destructuring.narrowedInClosure":
    "can't give '{0}' another member inside a closure while a check outside it narrows it; assign its fields instead",
  "destructuring.narrowedInExpression":
    "can't give '{0}' another member inside a larger expression while a check narrows it; assign it as a statement of its own",
  "destructuring.narrowedInLoop":
    "can't give '{0}' another member inside a loop here: a check outside the loop narrowed it; assign its fields instead, or check it inside the loop",
  "destructuring.needsValue":
    "a destructuring declaration needs its value where it is declared, as TypeScript requires",
  "destructuring.noElement":
    "the array on the right has no element at index {0} for this target",
  "destructuring.noProperty":
    "the object on the right has no property '{0}' for this target{1}",
  "destructuring.notTarget":
    "this can't be a destructuring target; assign to a variable, a field or an element",
  "destructuring.objectPattern":
    "'{ ... }' destructures an object or an instance, not '{0}'",
  "destructuring.objectPatternMethod":
    "'{ ... }' can't take method '{0}' out of '{1}'; call it on the value, as in 'x.{0}()'",
  "destructuring.onlyTuples":
    "only tuples, like '[i64, string]', can be destructured so far, not '{0}'",
  "destructuring.restOverUnion":
    "rest patterns over a union of objects are not supported yet{0}",
  "destructuring.tupleLoopAssigned":
    "cannot give '{0}' a new tuple inside a 'for...of' over it, which reads it on each pass; change its elements, or loop over a copy, as in 'const each = {0};'",
  "destructuring.tupleLoopUnnamed":
    "a 'for...of' over a tuple reads it once per element, so it needs a name; give the value one first, as in 'const t = ...;'",
  "destructuring.tupleRestDefault":
    "a default past a tuple's fixed elements would take a '{0}' out of the tuple's rest when it is there, leaving a hole; destructure without the default, or index it and clone",
  "classes.abstractBody":
    "'{0}' can't have a body because it is marked abstract",
  "classes.abstractFieldType":
    "'{0}' needs its type written, since it is abstract and has no initializer to infer it from",
  "classes.abstractInitializer":
    "'{0}' can't have an initializer because it is marked abstract",
  "classes.abstractOutsideAbstractClass":
    "abstract members can only appear in an abstract class",
  "classes.abstractPrivate":
    "an abstract member can't be private, since subclasses must implement it",
  "classes.abstractReachedInConstructor":
    "'{0}' can't reach its abstract member '{1}' while it is being constructed, since the subclass that implements it isn't built yet",
  "classes.abstractReturnType":
    "'{0}' needs its return type written, since it is abstract and has no body to infer it from",
  "classes.abstractThisInConstructor":
    "'{0}' is abstract, so its constructor can't hand 'this' on as a value: the subclass being built isn't finished yet",
  "classes.accessibilityPrivateName":
    "an accessibility modifier can't be used with a private identifier; a '#' name is private already",
  "classes.accessorConstructor":
    "'constructor' can't be the name of an accessor",
  "classes.accessorsBothAbstract":
    "a getter and a setter for '{0}' must both be abstract or neither",
  "classes.alreadyField": "'{0}' is already a field of '{1}'",
  "classes.arrowFieldThis":
    "this arrow uses 'this', so storing it in a field would leave the object holding a borrow of itself; make it a method, or keep the shared state in an 'Rc' the arrow captures",
  "classes.cStructDispose":
    "a '@c' struct can't have a '[Symbol.dispose]' method: C copies its values, so one would be disposed of twice",
  "classes.cUnionMember": "a '@c union' can only declare instance fields",
  "classes.cUnionInit": "a '@c union' field can't have an initializer",
  "classes.cUnionOptional":
    "a '@c union' field can't be optional or definite-assigned",
  "classes.copyDispose":
    "a class deriving 'Copy' can't have a '[Symbol.dispose]' method: each copy would be disposed of",
  "classes.disposeOverTemplate":
    "'{0}' can't declare a '[Symbol.dispose]' method: the one '{1}' declares reaches an abstract member, so each subclass runs its own copy of it, which this would replace; dispose in the abstract member it calls instead",
  "classes.disposerAsync":
    "a '{0}' method can't be async, since a drop doesn't wait; write it as {1}",
  "classes.disposerGenerator":
    "a '{0}' method can't be a generator; write it as {1}",
  "classes.disposerNotAsync":
    "a '{0}' method is async, since 'await using' awaits it; write it as {1}",
  "classes.disposerOwns":
    "a '{0}' method borrows the instance being dropped, so it can't take 'this: Own<this>'; write it as {1}",
  "classes.disposerOwnsHeld":
    "a '{0}' method borrows the instance, which its scope still holds, so it can't take 'this: Own<this>'; write it as {1}",
  "classes.disposerParams":
    "a '{0}' method takes no parameters, since nothing calls it with any; write it as {1}",
  "classes.disposerReturnsNothing":
    "a '{0}' method returns nothing; write it as {1}",
  "classes.disposerReturnsPromise":
    "a '{0}' method returns 'Promise<void>'; write it as {1}",
  "classes.disposerRust":
    "a '{0}' method can't be a Rust method; write it as {1}",
  "classes.disposerRustDrop":
    "a '{0}' method can't be a Rust method, since Rust's own Drop runs for a Rust type; write it as {1}",
  "classes.disposerStatic":
    "a '{0}' method can't be static, since it disposes one instance; write it as {1}",
  "classes.disposerThrows":
    "a '{0}' method can't throw, since a drop has nowhere to send an error; handle it inside; write it as {1}",
  "classes.disposerTypeParams":
    "a '{0}' method takes no type parameters, since nothing calls it with any; write it as {1}",
  "classes.duplicateGetter": "duplicate getter '{0}'",
  "classes.duplicateMethod": "duplicate method '{0}'",
  "classes.duplicateSetter": "duplicate setter '{0}'",
  "classes.fieldInBase":
    "'{0}' is already a field of '{1}'; with 'extends' as embedding it would be a second, separate field, so set it in the constructor after 'super(...)' instead, as in 'this.{0} = ...'",
  "classes.implementsProtected":
    "'{0}' implements a protected abstract member of '{1}', so it must be public or protected",
  "classes.handedOnHere": "'this' is handed on here",
  "classes.implementsPublic":
    "'{0}' implements a public abstract member of '{1}', so it must be public",
  "classes.methodConstructor": "'constructor' can't be the name of a method",
  "classes.missingAbstract": "class '{0}' must implement the abstract {1}",
  "classes.noImplementation":
    "'{0}' has no implementation; follow its overload signatures with a '{0}' method that has a body",
  "classes.oneAccessibility":
    "a member can have only one accessibility modifier",
  "classes.oneConstructor": "a class can have only one constructor",
  "classes.otherKind":
    "'{0}' is already a {1} of '{2}', which a {3} can't replace: '{2}.{0}' would still be used in places; declare '{0}' as a {1} here too, or give the {3} another name",
  "classes.otherKindReached":
    "'{0}' is already a {1} of '{2}', which a {3} can't replace: '{2}' reaches '{2}.{0}' through 'this'; give the {3} another name",
  "classes.overrideHandedOn":
    "overriding '{0}' is an error here: '{1}' hands on its 'this', and with 'extends' as embedding what gets it would still run '{2}.{0}'; extract an interface instead",
  "classes.overrideNoBase":
    "'{0}' can't be marked 'override': class '{1}' doesn't extend another class",
  "classes.overrideNoMember":
    "'{0}' can't be marked 'override': '{1}' has no member '{0}' for it to replace",
  "classes.overrideNoStaticMember":
    "'{0}' can't be marked 'override': '{1}' has no static member '{0}' for it to replace",
  "classes.overrideThroughMember":
    "overriding '{0}' is an error here: '{1}' calls 'this.{2}', which reaches '{0}', and with 'extends' as embedding the copy of '{2}' in '{1}' would still run '{1}.{0}'; extract an interface instead",
  "classes.overrideThroughThis":
    "overriding '{0}' is an error here: '{1}' reaches it through 'this', and with 'extends' as embedding that would still run '{1}.{0}'; extract an interface instead",
  "classes.setterOneParam": "a setter takes exactly one parameter",
  "classes.setterReturnType":
    "a setter can't have a return type annotation; leave it off",
  "classes.staticAbstract": "'static' can't be used with 'abstract'",
  "classes.staticAccessorThis": "a static accessor has no 'this'",
  "classes.staticFieldReadonly":
    "a static field that isn't 'readonly' would be a global that changes; declare it 'static readonly {0}', whose value is computed while compiling, or hold an Atomic or a Lock in one",
  "classes.staticMemberTypeParam":
    "a static member can't use the class's type parameter '{0}': every instance of the class shares 'static {1}'",
  "classes.staticMethodTypeParam":
    "a static method can't use the class's type parameter '{0}'; give the method its own, as in 'static {1}<{0}>(...)'",
  "classes.staticReadonlyNeedsValue":
    "a 'static readonly' field needs its value where it is declared, as in 'static readonly {0} = ...'",
  "classes.superFirst":
    "a derived class's constructor must start with 'super(...)'",
  "classes.staticBlockFieldType":
    "a 'static readonly' field a static block assigns needs its type written, as in 'static readonly {0}: T;'",
  "classes.staticReadonlyUnassigned":
    "a 'static readonly' field needs its value where it is declared, as in 'static readonly {0} = ...', or assigned in a static block",
  "enums.duplicateMember": "duplicate enum member '{0}'",
  "enums.memberFloat":
    "enum member '{0}' is {1}, a float; a numeric enum holds i64 values, so give it an integer",
  "enums.memberIntegerOrString":
    "enum member '{0}' must be an integer or a string",
  "enums.memberNeedsInitializer":
    "enum member '{0}' must have an initializer; give it a value with '='",
  "enums.memberNotComputed":
    "enum member '{0}' uses '{1}.{2}', which isn't computed yet; an initializer can only use members declared before it, and no value can depend on itself",
  "enums.memberOverflow": "enum member '{0}' is {1}, which does not fit in i64",
  "enums.mixedMembers":
    "enum '{0}' mixes members with values and members holding data; split it into two enums",
  "enums.usedWhileComputed":
    "enum '{0}' is used while its members are being computed; give its members values that don't depend on the enum itself",
  "namespaces.noMember": "namespace '{0}' has no member '{1}'",
  "namespaces.notExported":
    "'{0}' isn't exported from namespace '{1}'; write 'export' before its declaration to reach it from outside",
  "namespaces.notValue":
    "namespace '{0}' isn't a value, so it can't be passed, stored or returned; reach one of its members, as in '{0}.name'",
  "namespaces.notValueOrType":
    "namespace '{0}' isn't a value or a type; reach one of its members, as in '{0}.name'",
  "namespaces.onlyDeclarations":
    "a namespace holds only declarations here: functions, classes, enums, types, interfaces, constants and namespaces; move this into a function",
  "namespaces.sharedName":
    "namespace '{0}' can only merge with a function, class, or enum; give one of them another name",
  "namespaces.classMemberCollision":
    "namespace '{0}' can't export '{1}' because class '{0}' already has a static member '{1}'",
  "namespaces.enumMemberCollision":
    "namespace '{0}' can't export '{1}' because enum '{0}' already has a member '{1}'",
  "namespaces.expandoBeforeFunction":
    "property '{1}' can only be assigned to function '{0}' after its declaration",
  "namespaces.expandoDuplicate":
    "property '{1}' is already assigned to function '{0}'",
  "namespaces.expandoNamespaceCollision":
    "property '{1}' on function '{0}' conflicts with a member of namespace '{0}'",
  "locals.classBeforeDeclaration": "class '{0}' is used before its declaration",
  "locals.classOuterName":
    "the local class '{0}' can't use '{1}' from the function around it, which it may outlive; pass it to its constructor",
  "locals.enumBeforeDeclaration": "enum '{0}' is used before its declaration",
  "locals.enumOuterName":
    "the local enum '{0}' can't use '{1}' from the function around it, which it may outlive; use a constant from the top level",
  "locals.genericOverOuter":
    "'{0}' is generic over the function's type parameters as well as its own, so write its type arguments here",
  "locals.objectMethodOuterName":
    "a method in an object literal can't use '{0}' from the function around it yet; give the object a property holding it, and read it as 'this.{0}'",
  "bodies.functionExpressionThis":
    "a function expression has a 'this' of its own, which Fish doesn't give it; use an arrow to read the 'this' around it, or pass what it needs as a parameter",
  "bodies.macroMemberTopLevel":
    "a macro on a member applies in a top-level class",
  "bodies.macroTopLevel": "a macro applies to a top-level declaration",
  "bodies.usingInForHead":
    "'{0}' can't be declared in a 'for' head; declare it in the loop's body, where it is disposed at the end of each pass",
  "fit.arrayElements":
    "its elements are '{0}', where '{1}' holds '{2}': an array's elements are matched exactly, as a value written through one type is read through the other",
  "fit.element": "its element {0} is '{1}', where '{2}' wants '{3}'",
  "fit.field": "its field '{0}' is '{1}', where '{2}' wants '{3}'",
  "fit.fieldMissing": "'{0}' has no field '{1}', which '{2}' requires",
  "fit.fieldPrivate": "its field '{0}' is {1}, and '{2}' reads it as public",
  "fit.fieldMethod":
    "'{0}' is a method of '{1}', and '{2}' holds it as a field; give the field an arrow, as in '{0}: () => ...', which has no 'this' of its own",
  "fit.fieldAccessor":
    "'{0}' is a getter or setter of '{1}', and '{2}' holds it as a field; pass an object made of its values, as in '{ {0}: value.{0} }'",
  "fit.mapKeys":
    "its keys are '{0}', where '{1}' has '{2}': a collection's keys and values are matched exactly",
  "fit.mapValues":
    "its values are '{0}', where '{1}' has '{2}': a collection's keys and values are matched exactly",
  "fit.member": "its member '{0}' isn't assignable to '{1}'",
  "fit.param": "its parameter {0} is '{1}', where '{2}' passes '{3}'",
  "fit.paramCount": "it takes {0} parameters, where '{1}' passes {2}",
  "fit.returns": "it returns '{0}', where '{1}' returns '{2}'",
  "fit.throws": "it throws '{0}', where '{1}' throws '{2}'",
  "fit.throwsNothing": "it throws '{0}', and '{1}' throws nothing",
  "fit.tupleLength": "'{0}' has {1} elements, where '{2}' has {3}",
  "fit.typeArgument":
    "its type argument {0} is '{1}', where '{2}' has '{3}': a generic class's instances are told apart by their type arguments",
  "fit.recursiveContainer":
    "one holds '{0}' behind a recursive pointer and '{1}' holds it inline; declare a type alias for the whole container before the recursive type, or construct it directly as '{1}'",
  "fit.unionClosest":
    "of the members of '{0}', only '{2}' is the same kind of type as '{1}'",
  "fit.unionNone": "no member of '{0}' takes '{1}'",
  "generics.argument": "{0} = {1}",
  "generics.argumentWas": "{0} = {1}, where the one before had {2}",
  "generics.argumentBecause":
    "argument of type '{0}' is not assignable to parameter of type '{1}': {2}",
  "generics.argumentGenericFunction":
    "argument of type '{0}' is not assignable to parameter of type '{1}': it takes a generic function, one that works for every type, as '<T>(x: T) => T'",
  "generics.argumentReferenceMissing":
    "argument of type '{0}' is not assignable to parameter of type '{1}': it has no '{2}', which a reference can't fill in; pass one that has it",
  "generics.argumentUnionLent":
    "argument of type '{0}' is not assignable to parameter of type '{1}': a reference lends a value as it is, and this one is a union; check which member it holds first{3}",
  "generics.calledOnce":
    "'{0}' may call '{1}' more than once, but this closure moves '{2}' out, so it can run only once",
  "generics.cantInfer":
    "can't infer a type for '{0}'; pass the type arguments explicitly",
  "generics.conflictingArgument":
    "the type argument for '{0}' can't be both '{1}' and '{2}'",
  "generics.constraint": "type '{0}' does not satisfy the constraint '{1}'",
  "generics.constraintBecause":
    "type '{0}' does not satisfy the constraint '{1}': {2}",
  "generics.expectsTypeArg":
    "type '{0}' expects {1} type argument, but got {2}",
  "generics.expectsTypeArgs":
    "type '{0}' expects {1} type arguments, but got {2}",
  "generics.instance": "the instance of '{0}' with {1}, asked for here",
  "generics.instanceAfter":
    "the instance of '{0}' with {1}, asked for here, with {2} instances between this one and the one above left out",
  "generics.interfaceArgument":
    "an interface can't be a type argument, since it describes values without being one",
  "generics.iterableGeneratorRef":
    "an 'Iterable' parameter is looped over, which advances a generator, so a generator passed by reference needs a 'Mut' parameter, not a 'Ref'",
  "generics.mmapPlainData":
    "a memory-mapped view reads a file's bytes as its elements, so they must be plain data: a number, a '@c' struct or a fixed array of those, not '{0}'",
  "generics.neverEnds":
    "instantiating '{0}' never ends: each instance needs another with larger type arguments",
  "generics.neverEndsComptime":
    "instantiating '{0}' never ends: each instance needs another with a different comptime value",
  "generics.neverEndsComptimeOrLarger":
    "instantiating '{0}' never ends: each instance needs another with a different comptime value or larger type arguments",
  "generics.noArguments": "no type arguments",
  "generics.predicateParam":
    "a type predicate names one of the function's parameters, and '{0}' isn't one",
  "generics.predicateType":
    "a type predicate's type must be assignable to its parameter's type, and '{0}' isn't a '{1}'",
  "generics.readOnlyLent":
    "'{0}' is read-only here, but '{1}' takes it mutably as '{2}', which could change it",
  "generics.setterInterface":
    "a setter's parameter can't have the interface type '{0}'",
  "generics.weakKey":
    "'{0}' finds its entries by their key's identity and lets each go with its key, so its key is an Rc: write 'Rc<{1}>' in place of '{1}'",
  "generics.weakRefTarget":
    "'WeakRef' tracks an Rc so it can observe when its last strong handle drops: write 'Rc<{0}>' in place of '{0}'",
  "generics.weakRefArg":
    "'WeakRef' tracks an Rc<T> so it can observe when its last strong handle drops, but got '{0}': wrap it in 'new Rc(...)' first",
  "generics.finalizationTarget":
    "'FinalizationRegistry.register' tracks an Rc<T> target so its callback runs when the last strong handle drops, but got '{0}': wrap it in 'new Rc(...)' first",
  "generics.finalizationToken":
    "'FinalizationRegistry' unregister tokens must be an Rc<T>, but got '{0}': wrap it in 'new Rc(...)' first",
  "registry.cStructField":
    "a '@c' struct's field can't be a '{0}'; C structs hold numbers, booleans, raw pointers, fixed-size arrays of those and other '@c' structs",
  "registry.cannotFindClass": "cannot find class '{0}'{1}",
  "registry.copyBase":
    "'derive(Copy)' needs the base class to copy, and '{0}' doesn't; derive 'Copy' on it too",
  "registry.copyField":
    "'derive(Copy)' can't copy field '{0}' of type '{1}', which moves; give it a type that copies, or use '.clone()' where a copy is wanted",
  "registry.copyMutField":
    "'derive(Copy)' can't copy field '{0}': it holds a mutable reference, and a copy would be a second one",
  "registry.doesntFit": "type '{0}' doesn't fit '{1}'",
  "registry.embedsItself": "class '{0}' embeds itself through 'extends'",
  "registry.extendsPrivate":
    "can't extend '{0}': its constructor is private, so only code inside '{0}' may; make the constructor protected, or hold a '{0}' in a field instead",
  "registry.extendsRust":
    "a class can't extend the Rust type '{0}'; hold one in a field instead",
  "registry.fromArgs": "'From' takes the type it wraps, like 'From<DbError>'",
  "registry.fromComptime":
    "'{0}.from' wraps errors as they are raised at run time, so it can't take a comptime parameter",
  "registry.fromNeeded":
    "class '{0}' implements 'From<{1}>', so it needs 'static from(e: {1}): {0}'",
  "registry.fromThrows":
    "'{0}.from' wraps an error, so it can't throw one itself",
  "registry.incorrectlyImplements":
    "class '{0}' incorrectly implements '{1}': {2}",
  "registry.overrideOptionalParam":
    "'{0}' overrides '{1}', which takes {2} parameter, so its parameter '{3}' must be optional",
  "registry.overrideOptionalParams":
    "'{0}' overrides '{1}', which takes {2} parameters, so its parameter '{3}' must be optional",
  "registry.overrideParamType":
    "'{0}' overrides '{1}', so its parameter '{2}' takes '{3}' as that one does, not '{4}'",
  "registry.overrideReturnType":
    "'{0}' overrides '{1}', so it gives '{2}' as that one does, not '{3}'",
  "operators.bigintMix":
    "operator '{0}' can't mix 'bigint' and '{1}'; convert the number with 'BigInt(x)', or the bigint with 'as {1}'",
  "operators.bigintUnsignedShift":
    "operator '>>>' cannot be applied to type 'bigint'; a bigint has no unsigned right shift, so use '>>'",
  "operators.booleans":
    "operator '{0}' can't be applied to booleans; use '{1}'",
  "operators.brandMix":
    "operator '{0}' can't mix '{1}' and '{2}'; convert one side with 'as'",
  "operators.integersOnly":
    "operator '{0}' works on integers, and '{1}' is a float; convert it with 'as i64' first",
  "operators.mask":
    "operator '{0}' cannot be applied to the mask '{1}'; masks take '&', '|' and '^'",
  "operators.numberMix":
    "operator '{0}' can't mix '{1}' and '{2}'; convert one side with 'as', like 'x as {1}'",
  "operators.operands":
    "operator '{0}' cannot be applied to types '{1}' and '{2}'",
  "operators.option":
    "operator '{0}' can't use the Option '{1}' until it is checked; check it with '!== null' first, or give a default with '??'",
  "operators.unitBitwise": "operator '{0}' can't be applied to '{1}', a unit",
  "operators.unitMix":
    "operator '{0}' can't mix '{1}' and '{2}'; a unit meets only the same unit, except that '*' and '/' combine them",
  "operators.vector": "operator '{0}' cannot be applied to the vector '{1}'",
  "operators.vectorCompare":
    "operator '{0}' doesn't compare vectors; compare their lanes with 'lt', 'le', 'gt' or 'ge', which give a mask",
  "operators.vectorMix":
    "operator '{0}' takes two '{1}' vectors; '{2}' isn't one",
  "unions.conditionalSides":
    "both sides of '?:' must have the same type, not '{0}' and '{1}'",
  "unions.fitsSeveral": "type '{0}' fits more than one member of '{1}': {2}",
  "unions.inDyn":
    "a '{0}' keeps no record of its value's class, so 'in' can't test it; add a method to the interface that says",
  "unions.inLiteralKey":
    "'in' tests a key written as a string literal, as in '\"name\" in v'; for a key known only at run time, keep the keys in a Set or the values in a Map",
  "unions.inNoKeys":
    "'in' tests an object or a class instance for a key, and a '{0}' has none to test; narrow the value to an object first",
  "unions.inNoKeysAn":
    "'in' tests an object or a class instance for a key, and an '{0}' has none to test; narrow the value to an object first",
  "unions.instanceofDyn":
    "a '{0}' keeps no record of its value's class, so 'instanceof' can't test it; add a method to the interface that says",
  "unions.instanceofGeneric":
    "'{0}' is generic, and this value may be more than one instance of it, which 'instanceof' can't tell apart; test a field that says which",
  "unions.instanceofNever":
    "'instanceof' tests an object, and a '{0}' is never a {1}",
  "unions.instanceofRight":
    "the right side of 'instanceof' must be a class, or a generic class this value may be an instance of",
  "unions.throughUnion":
    "can't {0} '{1}' through '{2}'; narrow it to one member first{3}",
  "unions.throughNullable":
    "can't {0} '{1}' through '{2}', which may be null; check that it isn't null first",
  "unions.typeofJsValue":
    "'typeof' can't tell what a 'JsValue' in a union holds yet; test the 'JsValue' on its own",
  "unions.typeofNames": "'typeof' can only be compared with {0} here",
  "defaults.afterRequired":
    "a parameter with a default has to come after the required ones, since Fish calls leave out only trailing arguments",
  "defaults.comptimeDefault": "comptime parameters can't have defaults yet",
  "defaults.destructuredDefault":
    "a destructured parameter can't have a default yet; give the default to the parts, as in '{ a = 1 }: T'",
  "defaults.needsType":
    "parameter '{0}' needs a type: its default isn't a literal that says one, so write it, as in '{0}: T = ...'",
  "defaults.optionalDefault":
    "a parameter can't be both optional and have a default; the default already lets callers leave it out",
  "defaults.propertyDefault":
    "defaults on parameter properties are not supported yet",
  "defaults.propertyDestructured":
    "a parameter property can't be destructured; it names one field",
  "defaults.restDefault":
    "a rest parameter can't have a default; it is an empty array when nothing is passed",
  "defaults.restLast":
    "a rest parameter has to be the last one, since it takes every argument after those before it",
  "defaults.setterDefault":
    "a setter's parameter can't have a default; an assignment always gives it a value",
  "comptime.called": "in '{0}', called here",
  "comptime.calledAfter":
    "in '{0}', called here, with {1} calls between this one and the one above left out",
  "comptime.declarationName": "'declarationOf' takes the name as a string",
  "comptime.declarationOutsideMacro":
    "'declarationOf' runs only in a macro, where it reads the file of the declaration the macro is applied to",
  "comptime.depth":
    "this comptime code nests calls more than {0} deep; is there a recursion that never ends? if it ends, raise the limit with --comptime-depth <n>",
  "comptime.disposable":
    "a class with a '[Symbol.dispose]' method can't be made while compiling yet, since comptime code runs no drops; make it at run time",
  "comptime.fieldsOfObject":
    "'fieldsOf' takes an object or class type, and '{0}' has no fields",
  "comptime.here": "here",
  "comptime.keptGenerator":
    "a generator run while compiling can't be kept for the program; keep what it yields instead, as in [...gen()]",
  "comptime.longString":
    "this comptime code made a string longer than {0} characters",
  "comptime.needsItself": "'{0}' needs its own value to compute its value{1}",
  "comptime.panicked": "this comptime code panicked: {0}",
  "comptime.panickedHere": "it panicked here",
  "comptime.queryObject":
    "'query<T>()' reads the query string into an object or class type's fields, and '{0}' has none",
  "comptime.randomCrypto":
    "'crypto.{0}' can't run while compiling; its value would be fixed into the program",
  "comptime.randomMath":
    "'Math.random' can't run while compiling; its value would be fixed into the program",
  "comptime.readPath": "'{0}' takes the file's path as a string",
  "comptime.readsNone":
    "'{0}' reads only files fish.toml lists, and this package lists none; add them under [comptime], as in reads = [\"{1}\"]",
  "comptime.reflectConcrete":
    "'{0}' needs a concrete type, which a generic function's type parameter isn't until it is instantiated",
  "comptime.refusedAddress":
    "the address {0} came from no pointer, so what it points at can't be checked while interpreting unsafe code",
  "comptime.refusedAsync":
    "an async function can't run while compiling: comptime code only computes values",
  "comptime.refusedAwait":
    "'await' can't run while compiling: comptime code only computes values",
  "comptime.refusedC":
    "the C function '{0}' can't run while compiling: comptime code only computes values",
  "comptime.refusedNamed":
    "'{0}' can't run while compiling: comptime code only computes values",
  "comptime.refusedNew":
    "'new {0}' can't run while compiling: comptime code only computes values",
  "comptime.refusedPackage":
    "'{0}' from the package '{1}' can't run while compiling: comptime code only computes values",
  "comptime.refusedPrint":
    "'console.{0}' in a top-level const prints as the program starts, so the const's value isn't known while compiling",
  "comptime.refusedPointerCast":
    "reading memory as '{0}' through a cast pointer can't be checked while interpreting unsafe code",
  "comptime.refusedRust":
    "the Rust function '{0}' can't run while compiling: comptime code only computes values",
  "comptime.refusedThisCall":
    "'this call' can't run while compiling: comptime code only computes values",
  "comptime.refusedUnsafe":
    "'unsafe' code can't run while compiling: comptime code only computes values",
  "comptime.runtimeTarget":
    "'{0}' is only known when the program runs, so comptime code can't use it here",
  "comptime.runtimeValue":
    "'{0}' is only known when the program runs, so comptime code can't read it",
  "comptime.spliceName":
    "a splice where a name goes takes an identifier, as 'ident(\"name\")' makes",
  "checker.stack":
    "this code nests deeper than the compiler's stack holds; split it into smaller expressions or functions",
  "comptime.stack":
    "this comptime code nests deeper than the compiler's stack holds, {0} calls deep; is there a recursion that never ends? if it ends, write it as a loop or nest less in each call",
  "comptime.steps":
    "this comptime code took more than {0} steps; is there a loop that never ends? if it ends, raise the limit with --comptime-steps <n>",
  "comptime.stillChecking":
    "this comptime code calls '{0}', which is still being checked, so it can't run yet; compute the value without it",
  "comptime.threw": "this comptime code threw an error it didn't catch: {0}",
  "comptime.tooLarge":
    "this comptime code made a value too large to hold while compiling",
  "comptime.unreadable": "'{0}' can't be read",
  "comptime.unsupportedCalling":
    "calling '{0}' here isn't supported in comptime code yet",
  "comptime.unsupportedChangingStringCharacter":
    "changing a string's character isn't supported in comptime code yet",
  "comptime.unsupportedChangingThis":
    "changing this isn't supported in comptime code yet",
  "comptime.unsupportedConvertingWithAs":
    "converting this with 'as' isn't supported in comptime code yet",
  "comptime.unsupportedDestructuring":
    "destructuring isn't supported in comptime code yet",
  "comptime.unsupportedExpression":
    "a '{0}' expression isn't supported in comptime code yet",
  "comptime.unsupportedHoleInArray":
    "a hole in an array isn't supported in comptime code yet",
  "comptime.unsupportedIndexingThis":
    "indexing this isn't supported in comptime code yet",
  "comptime.unsupportedLoopingOverThis":
    "looping over this isn't supported in comptime code yet",
  "comptime.unsupportedKeptGenerator":
    "keeping a generator that throws or changes what it was lent, rather than calling it where it is looped over, isn't supported in comptime code yet",
  "comptime.unsupportedMapMethod":
    "calling '{0}' on a Map isn't supported in comptime code yet",
  "comptime.unsupportedOperator": "'{0}' isn't supported in comptime code yet",
  "comptime.unsupportedOperatorOn":
    "'{0}' on '{1}' isn't supported in comptime code yet",
  "comptime.unsupportedOperatorOnBigint":
    "'{0}' on 'bigint' isn't supported in comptime code yet",
  "comptime.unsupportedOperatorOnFloats":
    "'{0}' on floats isn't supported in comptime code yet",
  "comptime.unsupportedPipe": "'|>' isn't supported in comptime code yet",
  "comptime.unsupportedPointerTarget":
    "a raw pointer to this isn't supported in comptime code yet",
  "comptime.unsupportedReading":
    "reading '{0}' here isn't supported in comptime code yet",
  "comptime.unsupportedSetMethod":
    "calling '{0}' on a Set isn't supported in comptime code yet",
  "comptime.unsupportedStatement":
    "a '{0}' statement isn't supported in comptime code yet",
  "comptime.unsupportedStringMethod":
    "the string method '{0}' isn't supported in comptime code yet",
  "comptime.unsupportedThis": "'this' isn't supported in comptime code yet",
  "comptime.unsupportedThisMatch":
    "this match isn't supported in comptime code yet",
  "comptime.unsupportedThisProperty":
    "this property isn't supported in comptime code yet",
  "comptime.unsupportedThisTaggedTemplate":
    "this tagged template isn't supported in comptime code yet",
  "comptime.unsupportedYieldHere":
    "'yield' here isn't supported in comptime code yet",
  "comptime.variantsOfEnum": "'variantsOf' takes an enum, and '{0}' isn't one",
  "comptime.whileRunning": "while running this comptime code",
  "comptime.regexPattern":
    "regex patterns in a match aren't supported in comptime code yet",
  "comptime.unsupportedWithRegex":
    "'{0}' with a regex isn't supported in comptime code yet",
  "keys.computedMember":
    "a computed key has to be known while compiling, and '{0}.{1}' is computed, so its value isn't known before the class or type is laid out; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
  "keys.dataEnum":
    "a computed key has to be known while compiling, and '{0}' is an enum whose members hold values, not names; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
  "keys.fixedName":
    "a computed key has to be known while compiling, and '{0}' would name a '{0}' method, which is only written as '{0}'; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
  "keys.noLiteral":
    "a computed key has to be known while compiling, and '{0}' doesn't hold a literal; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
  "keys.ofType":
    "a computed key has to be known while compiling, and this is a '{0}'; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
  "keys.dynamicSymbol":
    "a symbol-keyed field needs a symbol key known while compiling (a 'const' initialized with 'Symbol(...)' or 'Symbol.for(\"...\")'); use a 'Map<symbol, ...>' for dynamic symbol keys",
  "keys.symbolTemplate":
    "a symbol key cannot be used inside a template literal property name",
  "keys.outerVariable":
    "a computed key has to be known while compiling, and '{0}' is a variable of the function around it; a class's or a type's member name can only read a top-level const or enum; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
  "keys.privateName":
    "a computed key has to be known while compiling, and '{0}' would name a private field, which is only written as '{0}'; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
  "keys.quotedName":
    "'{0}' as a quoted name would name a '{0}' method, which is only written as '{0}'",
  "keys.selfDefined":
    "a computed key has to be known while compiling, and '{0}' is defined in terms of itself; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
  "keys.static":
    "a Router's 'static' can't be named by a computed key; write it by name, as in router.static(\"/assets\", \"./public\")",
  "keys.topLevelOnly":
    "a computed key has to be known while compiling, and a class's or a type's member name can only read a top-level const or enum; use a literal, a const holding one, an enum member or a template of those, or a Map for keys known only at run time",
  "overloads.needsReturnType":
    "an overload signature needs its return type, as in 'function f(x: string): string;'",
  "overloads.constructorAfter":
    "a constructor overload signature comes before the implementation, not after it",
  "overloads.constructorMissing":
    "constructor overload signatures need an implementation after them, as in 'constructor(x: string); constructor(x: string | i64) { ... }'",
  "overloads.constructorProperty":
    "a parameter property belongs in the constructor's implementation, not an overload signature",
  "overloads.noDefault":
    "an overload signature can't give a parameter a default; give it in the implementation",
  "overloads.staticMismatch":
    "the overload signatures of '{0}' have to be static or not as its implementation is",
  "i18n.noSource":
    'std:i18n\'s messages are read from the file fish.toml names under [i18n], and this package names none; add [i18n] source = "locales/en.json"',
  "i18n.unread":
    "the messages '{0}' that fish.toml names under [i18n] can't be read",
  "i18n.localeName":
    "'{0}' isn't named for a locale; name each file of messages for its locale, as 'fr.json' or 'pt-BR.json'",
  "i18n.notFlat": "'{0}' isn't one JSON object of message strings by key: {1}",
  "i18n.methodName":
    "the key '{0}' gives no method name; a key's words become one, 'cart.items' as 'cartItems', and 'for', 'locale' and 'constructor' are taken",
  "i18n.sameMethod":
    "the keys '{0}' and '{1}' are both called as '{2}'; rename one",
  "i18n.message": "'{0}', message '{1}': {2}",
  "i18n.extraArg":
    "the argument '{0}' isn't in the message in '{1}', which gives the method's arguments",
  "i18n.otherKind": "the argument '{0}' is a {1} in '{2}' and a {3} here",
  "i18n.twoKinds": "the argument '{0}' is used as a number and as a string",
  "i18n.unopened":
    "a '}' closes nothing; to show one, write it between apostrophes, as \"'}'\"",
  "i18n.unclosed": "a '{' is never closed",
  "i18n.argName":
    "'{0}' isn't an argument name; name it with letters, digits and '_'",
  "i18n.numberStyle":
    "a number's style isn't supported yet; write '{{0}, number}', which prints its plain digits",
  "i18n.dateTime": "'{0}' arguments aren't supported yet",
  "i18n.argType":
    "'{0}' isn't an argument type; use number, plural, selectordinal or select",
  "i18n.noArms":
    "a {0} argument needs its arms, as '{n, {0}, ... other {...}}'",
  "i18n.offset": "an offset is a whole number, as 'offset:1', not '{0}'",
  "i18n.pluralKey":
    "'{0}' isn't a plural category; use zero, one, two, few, many, other or an exact '=2'",
  "i18n.sameArm": "the arm '{0}' is written twice",
  "i18n.armBody": "the arm '{0}' needs its message in braces",
  "i18n.noOther": "a {0} argument needs an 'other' arm",
  "i18n.missingKey": "'{0}' has no message '{1}', so the one in '{2}' is shown",
  "i18n.extraKey":
    "'{0}' has a message '{1}' that '{2}' doesn't, so nothing shows it",
  "interfaces.missingMethod":
    "method '{0}' is missing in type '{1}' but required in type '{2}'",
  "interfaces.missingOverload":
    "overload {3} of method '{0}' is missing in type '{1}' but required in type '{2}'; a class satisfies an interface's overloads with overload signatures of the same types, in the same order",
  "interfaces.missingMethodObject":
    "method '{0}' is missing in type '{1}' but required in type '{2}'; an object can't supply a method yet, so use a class",
  "interfaces.missingStaticMethod":
    "static method '{0}' is missing in type '{1}' but required in type '{2}'",
  "interfaces.missingStaticNotClass":
    "static method '{0}' is missing in type '{1}' but required in type '{2}'; only a class has static methods",
  "moves.assignAfterMove": "can't assign to '{0}' because '{1}' was moved",
  "moves.assignedIntoPointee":
    "this assignment's value can't be used: it was moved into what '{0}' points to, which only borrows it",
  "moves.borrowedHere": "'{0}' is borrowed here",
  "moves.borrowedMutablyAndShared":
    "'{0}' is borrowed mutably and shared in one value, which would let one change what the other reads",
  "moves.borrowedMutablyTwice":
    "'{0}' is borrowed mutably twice in one value, which would let one change what the other reads",
  "moves.cancelledAt":
    "a task cancelled at this 'await' leaves from here: what it holds is dropped, and each 'finally' around it runs",
  "moves.closureCopy":
    "this closure holds its own copy of '{0}', which a nested function it calls changes, so it wouldn't see the change; pass '{0}' as a parameter instead",
  "moves.conflictCall":
    "cannot {0} '{1}' while '{2}' is lent to {3} for this call",
  "moves.conflictCallMutably":
    "cannot {0} '{1}' while '{2}' is lent mutably to {3} for this call",
  "moves.conflictComparison":
    "cannot {0} '{1}' while a comparison is reading '{2}'",
  "moves.conflictGuard":
    "cannot {0} '{1}' while a match guard is reading '{2}', and later arms still test it",
  "moves.conflictHolder":
    "cannot {0} '{1}' while {3} borrows '{2}' and is used later",
  "moves.conflictHolderMutably":
    "cannot {0} '{1}' while {3} borrows '{2}' mutably and is used later",
  "moves.conflictHolders":
    "cannot {0} '{1}' while {3} borrow '{2}' and are used later",
  "moves.conflictHoldersMutably":
    "cannot {0} '{1}' while {3} borrow '{2}' mutably and are used later",
  "moves.conflictIndex":
    "cannot {0} '{1}' while '{2}' is lent to {3} for this call; take the index into a 'const' first, which runs it before '{2}' is read",
  "moves.conflictLoopChanging":
    "cannot {0} '{1}' while a 'for...of' loop is changing '{2}'",
  "moves.conflictLoopReading":
    "cannot {0} '{1}' while a 'for...of' loop is reading '{2}'",
  "moves.conflictNewArray":
    "cannot {0} '{1}' while the new array being built borrows '{2}'",
  "moves.conflictNewArrayMutably":
    "cannot {0} '{1}' while the new array being built borrows '{2}' mutably",
  "moves.conflictNewObject":
    "cannot {0} '{1}' while the new object being built borrows '{2}'",
  "moves.conflictNewObjectMutably":
    "cannot {0} '{1}' while the new object being built borrows '{2}' mutably",
  "moves.conflictSwitch":
    "cannot {0} '{1}' while the 'switch' is reading '{2}'",
  "moves.convertedAfterSuspend":
    "a reference to the copy this converts to the type borrowed is used after the '{0}' below, which doesn't keep the copy; borrow it as the type it is stored as, or keep an owned copy",
  "moves.convertedKeptAcrossRuns":
    "'{0}' would keep a reference to the copy this converts to the type borrowed while an earlier run's is still used, and the copy is made anew in one place each run; borrow it as the type it is stored as, or keep an owned copy",
  "moves.copyAfterSuspend":
    "a reference to the copy this reads out of an Option or a union is used after the '{0}' below, which doesn't keep the copy; check it with '!== undefined' and borrow the narrowed place, or keep an owned copy",
  "moves.copyKeptAcrossRuns":
    "'{0}' would keep a reference to the copy this reads out of an Option or a union while an earlier run's is still used, and the copy is made anew in one place each run; check it with '!== undefined' and borrow the narrowed place, or keep an owned copy",
  "moves.declaredWithoutValue": "'{0}' is declared here without a value",
  "moves.droppedAt":
    "a generator ended at this 'yield' leaves from here: what it holds is dropped, and each 'finally' around it runs",
  "moves.droppedAtBlockEnd":
    "'{0}' is dropped here, at the end of its block; declare it outside the block, or give {1} an owned value",
  "moves.interiorCopied":
    "'{0}' can't be copied, since '{1}' changes in place and a change to a copy would be lost; use '{0}' where it is, or lend it to a 'Ref<{2}>' parameter",
  "moves.mutCopied":
    "'{0}' can't be copied out of a shared reference, since the 'Mut' it holds could then change what is only lent to be read; use '{0}' where it is, or lend it to a 'Ref<{1}>' parameter",
  "moves.keepInCapture":
    "keeping references in '{0}', which this closure captures, is not supported yet; keep them in a variable of the closure's own",
  "moves.keepThroughReference":
    "keeping references through the reference '{0}' is not supported yet; do it on what '{0}' points to, directly",
  "moves.leftBehind":
    "moving '{0}', a '{1}' in a call of '{2}', as a '{3}' is not supported yet, since nothing would drop its '{4}'; move the fields that are needed out of it instead",
  "moves.lentEarlierUntilBuilt":
    "'{0}' is lent here on an earlier pass through this loop, so it can't change or move until the value is built",
  "moves.lentEarlierUntilCall":
    "'{0}' is lent here on an earlier pass through this loop, so it can't change or move until the call returns",
  "moves.lentEarlierUntilComparison":
    "'{0}' is lent here on an earlier pass through this loop, so it can't change or move until the comparison finishes",
  "moves.lentEarlierUntilGuard":
    "'{0}' is lent here on an earlier pass through this loop, so it can't change or move until the guard ends",
  "moves.lentEarlierUntilLastUse":
    "'{0}' is lent here on an earlier pass through this loop, so it can't change or move until the borrow's last use",
  "moves.lentEarlierUntilLoop":
    "'{0}' is lent here on an earlier pass through this loop, so it can't change or move until the loop ends",
  "moves.lentEarlierUntilSwitch":
    "'{0}' is lent here on an earlier pass through this loop, so it can't change or move until the 'switch' tests finish",
  "moves.lentIntoNextIteration":
    "this '{0}' loop comes round again while '{1}' is still lent, so the borrow lasts into its next iteration",
  "moves.lentMutablyEarlierUntilBuilt":
    "'{0}' is lent mutably here on an earlier pass through this loop, so it can't be used until the value is built",
  "moves.lentMutablyEarlierUntilCall":
    "'{0}' is lent mutably here on an earlier pass through this loop, so it can't be used until the call returns",
  "moves.lentMutablyEarlierUntilComparison":
    "'{0}' is lent mutably here on an earlier pass through this loop, so it can't be used until the comparison finishes",
  "moves.lentMutablyEarlierUntilGuard":
    "'{0}' is lent mutably here on an earlier pass through this loop, so it can't be used until the guard ends",
  "moves.lentMutablyEarlierUntilLastUse":
    "'{0}' is lent mutably here on an earlier pass through this loop, so it can't be used until the borrow's last use",
  "moves.lentMutablyEarlierUntilLoop":
    "'{0}' is lent mutably here on an earlier pass through this loop, so it can't be used until the loop ends",
  "moves.lentMutablyEarlierUntilSwitch":
    "'{0}' is lent mutably here on an earlier pass through this loop, so it can't be used until the 'switch' tests finish",
  "moves.lentMutablyUntilBuilt":
    "'{0}' is lent mutably here, so it can't be used until the value is built",
  "moves.lentMutablyUntilCall":
    "'{0}' is lent mutably here, so it can't be used until the call returns",
  "moves.lentMutablyUntilComparison":
    "'{0}' is lent mutably here, so it can't be used until the comparison finishes",
  "moves.lentMutablyUntilGuard":
    "'{0}' is lent mutably here, so it can't be used until the guard ends",
  "moves.lentMutablyUntilLastUse":
    "'{0}' is lent mutably here, so it can't be used until the borrow's last use",
  "moves.lentMutablyUntilLoop":
    "'{0}' is lent mutably here, so it can't be used until the loop ends",
  "moves.lentMutablyUntilSwitch":
    "'{0}' is lent mutably here, so it can't be used until the 'switch' tests finish",
  "moves.lentUntilBuilt":
    "'{0}' is lent here, so it can't change or move until the value is built",
  "moves.lentUntilCall":
    "'{0}' is lent here, so it can't change or move until the call returns",
  "moves.lentUntilComparison":
    "'{0}' is lent here, so it can't change or move until the comparison finishes",
  "moves.lentUntilGuard":
    "'{0}' is lent here, so it can't change or move until the guard ends",
  "moves.lentUntilLastUse":
    "'{0}' is lent here, so it can't change or move until the borrow's last use",
  "moves.lentUntilLoop":
    "'{0}' is lent here, so it can't change or move until the loop ends",
  "moves.lentUntilSwitch":
    "'{0}' is lent here, so it can't change or move until the 'switch' tests finish",
  "moves.matchedDropped":
    "the matched value is dropped here, at the end of the '{0}'; bind it in a variable before the '{0}' instead",
  "moves.matchedHeld":
    "matched value doesn't live long enough: {0} still borrows it after the '{1}' ends",
  "moves.matchedHeldPlural":
    "matched value doesn't live long enough: {0} still borrow it after the '{1}' ends",
  "moves.matchedReturned":
    "matched value doesn't live long enough: this arm returns a reference into the matched temporary",
  "moves.movedAwait":
    "'{0}' moved here: awaiting a Promise runs it to completion, after which it is gone",
  "moves.movedCalledOnce":
    "'{0}' moved here: calling it runs it once, since it moves out what it captured",
  "moves.movedDisposable":
    "'{0}' moved here: {1} hands over the value it holds, which has a '[Symbol.dispose]' method and is never copied",
  "moves.movedDyn": "'{0}' moved here: {1} hands over its 'Dyn' value",
  "moves.movedForOf":
    "'{0}' moved here: the 'for...of' loop takes the generator over, as JavaScript closes it when the loop ends; call 'next()' instead to keep it",
  "moves.movedGenerator": "'{0}' moved here: {1} takes its generator over",
  "moves.movedInto":
    "'{0}' moved here into '{1}'; use '{0}.clone()' to keep a copy",
  "moves.movedIntoBare": "'{0}' moved here into '{1}'",
  "moves.movedIntoClosure":
    "'{0}' moved here into a closure, which holds it now",
  "moves.movedIntoPointee":
    "'{0}' moved here into what '{1}' points to; use '{0}.clone()' to keep a copy",
  "moves.movedIntoPointeeBare": "'{0}' moved here into what '{1}' points to",
  "moves.movedJoin":
    "'{0}' moved here: 'join' takes the handle over, as awaiting it would",
  "moves.movedJsKeeps":
    "'{0}' moved here: JS keeps a callback or a Promise given to it, as it may use it later; pass '{0}.clone()' to keep a copy",
  "moves.movedJsKeepsBare":
    "'{0}' moved here: JS keeps a callback or a Promise given to it, as it may use it later",
  "moves.movedNewArray":
    "'{0}' moved here into the new array; use '{0}.clone()' to keep a copy",
  "moves.movedNewArrayBare": "'{0}' moved here into the new array",
  "moves.movedNewObject":
    "'{0}' moved here into the new object; use '{0}.clone()' to keep a copy",
  "moves.movedNewObjectBare": "'{0}' moved here into the new object",
  "moves.movedOwner":
    "'{0}' moved here: '{1}' owns it now; use '{0}.clone()' to keep a copy",
  "moves.movedOwnerBare": "'{0}' moved here: '{1}' owns it now",
  "moves.movedPassed":
    "'{0}' moved here: passing it to {1} hands it over, as if {1} kept it; pass '{0}.clone()' to keep a copy",
  "moves.movedPassedBare":
    "'{0}' moved here: passing it to {1} hands it over, as if {1} kept it",
  "moves.movedPipe":
    "'{0}' moved here into the pipe's '%'; use '{0}.clone()' to keep a copy",
  "moves.movedPipeBare": "'{0}' moved here into the pipe's '%'",
  "moves.movedQuote":
    "'{0}' moved here into the quote; use '{0}.clone()' to keep a copy",
  "moves.movedQuoteBare": "'{0}' moved here into the quote",
  "moves.movedReceiver":
    "'{0}' moved here: {1} takes its object over; call it on '{0}.clone()' to keep a copy",
  "moves.movedReceiverBare": "'{0}' moved here: {1} takes its object over",
  "moves.movedReturn":
    "'{0}' moved here: returning it hands it to the caller; return '{0}.clone()' to keep a copy",
  "moves.movedReturnBare":
    "'{0}' moved here: returning it hands it to the caller",
  "moves.movedRust": "'{0}' moved here: {1} hands over the Rust value it holds",
  "moves.movedThrow": "'{0}' moved here: throwing it hands it on",
  "moves.movedUnknown":
    "'{0}' moved here: {1} hands over its 'unknown' value, which moves because what it holds isn't known",
  "moves.movedYield":
    "'{0}' moved here: yielding it hands it on; use '{0}.clone()' to keep a copy",
  "moves.movedYieldBare": "'{0}' moved here: yielding it hands it on",
  "moves.optionalChain":
    "moving '{0}' out through '?.' is not supported yet, since what it holds is never copied; check for 'undefined' first, then move the field",
  "moves.optionalChainElement":
    "moving '{0}' out through '?.' is not supported yet, since an element is moved out of an array only as a clone; check for null first, then clone the element",
  "moves.outOfArray":
    "'{0}' can't be moved out of its array; use 'pop()' to take the last element out",
  "moves.outOfArrayClone":
    "'{0}' can't be moved out of its array; use '{0}.clone()' to take a copy, or 'pop()' to take the last element out",
  "moves.outOfBorrow":
    "'{0}' can't be moved out of '{1}', which only borrows it; use '{0}.clone()'",
  "moves.outOfBorrowBare":
    "'{0}' can't be moved out of '{1}', which only borrows it",
  "moves.outOfConst":
    "'{0}' can't be moved out of '{1}', a top-level const, which keeps its value until the program ends; read it in place or pass it as a 'Ref', or use '{0}.clone()'",
  "moves.outOfConstBare":
    "'{0}' can't be moved out of '{1}', a top-level const, which keeps its value until the program ends; read it in place or pass it as a 'Ref'",
  "moves.outOfDisposable":
    "'{0}' can't be moved out of '{1}': '{2}' has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; use '{0}.clone()', or have a method of '{2}' give it",
  "moves.outOfDisposableParam":
    "'{0}' can't be moved out of '{1}': '{2}', which '{3}' stands for in a call of '{4}', has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; use '{0}.clone()', or have a method of '{2}' give it",
  "moves.outOfDisposablePlace":
    "'{0}' can't be moved out of '{1}': '{2}', which '{3}' is in a call of '{4}', has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; use '{0}.clone()', or have a method of '{2}' give it",
  "moves.outOfFixedArray":
    "'{0}' can't be moved out of its fixed array, which keeps every element",
  "moves.outOfFixedArrayClone":
    "'{0}' can't be moved out of its fixed array, which keeps every element; use '{0}.clone()' to take a copy",
  "moves.outOfShared":
    "'{0}' can't be moved out of '{1}', which every clone of it shares; use it where it is",
  "moves.outOfThis":
    "'{0}' can't be moved out of 'this', since it is only borrowed here; use '{0}.clone()'",
  "moves.outOfThisBare":
    "'{0}' can't be moved out of 'this', since it is only borrowed here",
  "moves.outlivedJs":
    "'{0}' would keep borrowing what '{1}' gives here, which is read out of JS anew at each use and gone once its statement ends; keep it in a 'const' first and borrow that",
  "moves.outlivedJsAwaited":
    "the awaited Promise would keep borrowing what '{0}' gives here, which is read out of JS anew at each use and gone once its statement ends; keep it in a 'const' first and borrow that",
  "moves.outlivedTemporary":
    "'{0}' would keep borrowing this temporary, which is gone once its statement ends; give it a name first, as in 'const xs = ...;'",
  "moves.outlivedTemporaryAwaited":
    "the awaited Promise would keep borrowing this temporary, which is gone once its statement ends; give it a name first, as in 'const xs = ...;'",
  "moves.outlivesBlock":
    "'{0}' doesn't live long enough: {1} still borrows it after its block ends",
  "moves.outlivesBlockPlural":
    "'{0}' doesn't live long enough: {1} still borrow it after its block ends",
  "moves.readByAwaitedDisposer":
    "'{0}' is disposed after that, and its '[Symbol.asyncDispose]' may still read it; declare '{0}' after what it reads",
  "moves.awaitedDisposerReads":
    "'{0}' is disposed at the end of its block, and its '[Symbol.asyncDispose]' may still read '{1}'; make the change after that",
  "moves.disposerReads":
    "'{0}' is dropped at the end of its block, and its '[Symbol.dispose]' may still read '{1}'; make the change after that",
  "moves.finallyThrows":
    "this is where the generator's 'finally' can throw, or jump to code that can, as the loop is left",
  "moves.finallyReads":
    "'{0}' is dropped at the end of its block, and a 'finally' in a generator it holds may still read '{1}'; make the change after that",
  "moves.temporaryDisposerReads":
    "this value is dropped at the end of the statement it is made in, and its '[Symbol.dispose]' may still read '{0}'; read what you need from it into a 'const' before this statement, or make the change after it",
  "moves.temporaryFinallyReads":
    "this value is dropped at the end of the statement it is made in, and a 'finally' in a generator it holds may still read '{0}'; read what you need from it into a 'const' before this statement, or make the change after it",
  "moves.changedByDrop":
    "'{0}' can't stay borrowed by {1}, since a value dropped before that borrow ends may change it",
  "moves.changedByDropGiven":
    "can't give away a borrow of '{0}' here, since a value dropped after this may change it",
  "moves.awaitedDisposerChanges":
    "'{1}' is disposed at the end of its block, and its '[Symbol.asyncDispose]' may change '{0}'; clone what you need, borrow it after that, or give it only the part it changes",
  "moves.disposerChanges":
    "'{1}' is dropped at the end of its block, and its '[Symbol.dispose]' may change '{0}'; clone what you need, borrow it after that, or give it only the part it changes",
  "moves.finallyChanges":
    "'{1}' is dropped at the end of its block, and a 'finally' in a generator it holds may change '{0}'; clone what you need, borrow it after that, or give it only the part it changes",
  "moves.loopChanges":
    "the generator this loop goes over is dropped as the loop ends, and what it runs then may change '{0}'; clone what you need, borrow it after that, or give it only the part it changes",
  "moves.temporaryDisposerChanges":
    "this value is dropped at the end of the statement it is made in, and its '[Symbol.dispose]' may change '{0}'; keep it to the end of the block with 'using', as in 'using t = ...;', clone what you need, borrow it after that, or give it only the part it changes",
  "moves.temporaryFinallyChanges":
    "this value is dropped at the end of the statement it is made in, and a 'finally' in a generator it holds may change '{0}'; clone what you need, borrow it after that, or give it only the part it changes",
  "moves.readByDisposer":
    "'{0}' is dropped after that, and its '[Symbol.dispose]' may still read it; declare '{0}' after what it reads",
  "moves.readByFinally":
    "'{0}' is dropped after that, and a 'finally' in a generator it holds may still read it; declare '{0}' after what it reads",
  "moves.changesYielded":
    "cannot change '{0}' once a 'yield' has given out a reference into '{1}', which the caller may keep; yield an owned value, as '.clone()' gives, or make every change before the first 'yield'",
  "moves.resumes":
    "cannot resume '{0}' while {1} is still used, because the generator may give out the same mutable reference again; finish with {1} first, or take the references one at a time in a 'for...of' loop",
  "moves.loopResumes":
    "cannot keep a mutable reference this 'for...of' loop is given in {1} past its pass, because the generator may give out the same one again; use it within the pass, or keep its index and borrow the element after the loop",
  "moves.collectsMut":
    "cannot collect the mutable references a generator gives, because it may give the same one again; use each in a 'for...of' loop, or collect indexes and borrow the elements by them",
  "moves.yieldedFromMut":
    "cannot yield a reference into what another generator gave as a mutable reference, because the caller may keep it while that generator gives the same one again; yield an owned value, as '.clone()' gives, or the mutable reference itself",
  "moves.resumedGave": "what '{0}' gave out here may be a mutable reference",
  "moves.yieldedHere": "a reference into '{0}' is given out here",
  "moves.referenceAtYield":
    "a reference into '{0}' is still in use at this 'yield'; a generator's variables move with it between 'next()' calls, so let the reference end before the yield",
  "moves.referenceAtYieldStar":
    "the generator this 'yield*' runs holds a reference into '{0}' while it yields; a generator's variables move with it between 'next()' calls, so move '{0}' into that generator, or give it a copy",
  "moves.closureAtYieldStar":
    "a closure given to the generator this 'yield*' runs captures '{0}', which moves with this generator between 'next()' calls; pass '{0}' to that generator as an argument instead of capturing it",
  "moves.returnLocal":
    "can't return a reference to '{0}', which belongs to this function and is gone once it returns; return an owned value instead",
  "moves.readBeforePause":
    "'{0}' is read before this pause, as JavaScript reads it, so it can't change or move until then; to read '{0}' afterwards, put what is waited for in a 'const' before this statement, or to use it as it was, put '{0}.clone()' in one",
  "moves.returnTemporary":
    "can't return a reference to a temporary or a copy, which is gone once the function returns; return an owned value instead",
  "moves.returnedPointsInto":
    "the returned reference points into '{0}', but its lifetime ties it to {1}; give '{0}' that lifetime, or return an owned value",
  "moves.returnedPointsIntoNothing":
    "the returned reference points into '{0}', but its lifetime ties it to nothing it was given; give '{0}' that lifetime, or return an owned value",
  "moves.valueFirst":
    "changed before the assignment has its value; take the value into a 'const' first, then assign it",
  "moves.yieldLocal":
    "can't yield a reference to '{0}', which lives in the generator's own frame and moves with it between 'next()' calls; yield a reference into a parameter or 'this', or an owned value",
  "moves.yieldTemporary":
    "can't yield a reference to a temporary or a copy, which is gone once the generator moves on; yield an owned value instead",
  "moves.yieldedPointsInto":
    "the yielded reference points into '{0}', but its lifetime ties it to {1}; give '{0}' that lifetime, or yield an owned value",
  "moves.yieldedPointsIntoNothing":
    "the yielded reference points into '{0}', but its lifetime ties it to nothing it was given; give '{0}' that lifetime, or yield an owned value",
  "moves.setBeforeAssigned":
    "'{0}' is used before being assigned, so '{1}' can't be set; assign all of '{0}' first",
  "moves.setterKeeps":
    "'{0}' is a setter, which keeps the value assigned to it, so this assignment can't also be used as a value; assign a clone",
  "moves.stillUsedHere":
    "'{0}' is still used here, so the borrow of '{1}' is live until then",
  "moves.copyReferenceHint":
    "'{0}' keeps a reference here; to take an independent copy instead, write its type (as in 'const {0}: {1} = ...') or use '.clone()'",
  "moves.storeLocal":
    "can't store in 'this' a reference to '{0}', which belongs to this function and is gone once it returns; store an owned value instead",
  "moves.storeTemporary":
    "can't store in 'this' a reference to a temporary or a copy, which is gone once the function returns; store an owned value instead",
  "moves.storedPointsInto":
    "the stored reference points into '{0}', but it may only point into {1}",
  "moves.storedPointsIntoNothing":
    "the stored reference points into '{0}', but it may only point into nothing it was given",
  "moves.takenApart":
    "'{0}' can't become a '{1}', which would take a '{2}' apart: '{2}' has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; have a method of '{2}' give what is needed",
  "moves.takenApartIn":
    "'{0}', a '{3}' in a call of '{4}', can't become a '{1}', which would take a '{2}' apart: '{2}' has a '[Symbol.dispose]' method, which runs on the whole value when it is dropped; have a method of '{2}' give what is needed",
  "moves.thisBorrowed":
    "'this' can't be moved, since it is only borrowed here; use 'this.clone()' to hand over a copy",
  "moves.thisBorrowedBare":
    "'this' can't be moved, since it is only borrowed here",
  "moves.usedAfterLate":
    "'{0}' can't be used here: '{1}' was moved, and the generator's 'finally' can throw as the loop is left, which leads here; clone '{1}' where it is moved, or read what you need from it before that",
  "moves.usedAfterMove": "'{0}' was moved, so it can't be used here",
  "moves.usedAfterMoveEarlier":
    "'{0}' was moved, so it can't be used here (in an earlier pass through this loop)",
  "moves.usedAfterPartMove": "'{0}' can't be used here because '{1}' was moved",
  "moves.usedAfterPartMoveEarlier":
    "'{0}' can't be used here because '{1}' was moved (in an earlier pass through this loop)",
  "moves.usedBeforeAssigned":
    "'{0}' is used before being assigned; give it a value on every path that reaches here, as TypeScript requires",
  "moves.usesCaptured": "{0} uses '{1}', and {2}",
  "moves.usingMoved":
    "'{0}' can't be moved: it is declared with 'using', so its value belongs to its scope, which disposes it; lend it instead, as a 'Ref<{1}>' or a 'Mut<{1}>'",
  "moves.wholeAfterPartMove":
    "'{0}' can't be used as a whole here because '{1}' was moved out of it",
  "moves.wholeAfterPartMoveEarlier":
    "'{0}' can't be used as a whole here because '{1}' was moved out of it (in an earlier pass through this loop)",
  "match.uncovered":
    "this match doesn't cover {0}; add 'case {0} =>', or 'case _ =>' for the rest",
  "match.uncoveredType":
    "this match doesn't cover every '{0}'; add 'case _ =>' for the rest",
  "modules.alreadyImported": "'{0}' is already imported in this file",
  "modules.bufferGlobal":
    "Buffer is a global, so import it under its own name, as in 'import { Buffer } from \"std:buffer\"'",
  "modules.bunTestForm":
    "'{0}' is a form of Fish's test runner, so import it under its own name, as in 'import { {0} } from \"bun:test\"'",
  "modules.bunSubset":
    "'Bun.{0}' isn't in Fish's subset of Bun yet; it has {1}",
  "modules.bytesWhole":
    'a file imported as bytes has its bytes as its only export; import it whole, as \'import data from "{0}" with { type: "bytes" }\'',
  "modules.cFunctionTypes":
    "the C function '{0}' is declared in '{1}' with other types; declare it in one file and import it from there",
  "modules.cOnly":
    "a library's C functions are its entry file's exported functions, each under its own name; write 'export function' on the function itself",
  "modules.cantFind": "can't find the file '{0}' imports from",
  "modules.cantFindLooked":
    "can't find the file '{0}' imports from; looked for {1}",
  "modules.clientTooLarge":
    "the client '{0}' describes is larger than the 16 MiB a source file may be",
  "modules.declaredTwice":
    "'{0}' declares '{1}' in two places Fish would bring together; import from its own file instead",
  "modules.dynamicPath":
    "a dynamic import's path must be a string literal, as in 'await import(\"./m\")', since Fish loads every module while compiling",
  "modules.wholeModuleType":
    "a module isn't a type; name one of its exports, as in 'import(\"{0}\").Name'",
  "modules.typeofWholeModule":
    "a module isn't a value in Fish, so 'typeof' reads one of its exports, as in 'typeof import(\"{0}\").name'",
  "modules.workerPath":
    "'spawnWorker' takes its module's path as a string literal, as in 'spawnWorker<Send, Receive>(\"./worker.fsh\")', since the module is compiled into the program",
  "modules.workerPoolPath":
    "'workerPool' takes its module's path as a string literal, as in 'workerPool<Send, Receive>(\"./worker.fsh\", { size: 4 })', since the module is compiled into the program",
  "modules.workerMain":
    "a program that spawns workers runs them from its 'main', so 'main' must be async; write 'async function main()'",
  "modules.dynamicUnbound":
    "a dynamic import is awaited and bound by a declaration, as in 'const m = await import(\"{0}\")' or 'const { name } = await import(\"{0}\")'",
  "modules.encodingLiteral":
    '\'{0}\' takes its encoding as a literal, like "utf8" or { encoding: "utf8" }, so its type is known while compiling',
  "modules.encodingOptionLiteral":
    "'{0}' takes its encoding as a literal, like { encoding: \"utf8\" }, so its type is known while compiling",
  "modules.encodingUnknown":
    '\'{0}\' knows the "utf8" encoding so far, not "{1}"',
  "modules.engineHook":
    "'std:engine' is the compiler's own test hook, which a program can't import; JS runs only as a package's code",
  "modules.fatalLiteral":
    "'TextDecoder' takes fatal as a literal, true or false, so whether decode throws is known while compiling",
  "modules.fileOfPackage":
    "'{0}' is a file inside the package '{1}'; import it by name, as '{1}'",
  "modules.fileTooLarge":
    "'{0}' is larger than the 16 MiB a source file may be",
  "modules.fileTypesLiteral":
    "'readdir' takes withFileTypes as a literal, true or false, so whether it gives names or Dirents is known while compiling",
  "modules.fishPrefix": "'{0}' names no module: std's modules are named 'std:'",
  "modules.fishPrefixMoved":
    "'{0}' names no module: std's modules are named 'std:'; this one is 'std:{1}'",
  "modules.importEquals":
    "'import {0} = ...' isn't supported yet; import what you use with 'import { a, b } from \"./file\"'",
  "modules.importTooLarge":
    "'{0}' is larger than the 1 MiB an imported file may be; read it while running instead, with 'readFileSync'",
  "modules.importType":
    "an import's type '{0}' isn't supported; Fish takes 'json', 'text', 'bytes' and 'openapi'",
  "modules.importedAndDeclared":
    "'{0}' is both imported and declared in this file; rename the import, as in 'import { {1} as other{2} }'",
  "modules.invalidJson": "'{0}' isn't valid JSON: {1}",
  "modules.invalidUtf8":
    "'{0}' isn't valid UTF-8 text; import its bytes instead, with { type: \"bytes\" }",
  "modules.jsonWhole":
    "a JSON file's value is its only export; import it whole, as 'import data from \"{0}\"', and read its fields from that",
  "modules.leadsOutside":
    "'{0}' leads outside the package '{1}'; a package imports its own files by path, and other packages by name",
  "modules.libNoDefault":
    "the package '{1}' has no default export in its lib {2}{3}",
  "modules.libNoExport":
    "the package '{1}' has no export named '{0}' in its lib {2}{3}",
  "modules.mainOutsideEntry":
    "only the entry file's main() runs, so '{0}' can't declare one; rename it, or build '{0}' as a program of its own",
  "modules.memberReadByKey":
    "'{0}.{1}' is read by key, as in '{0}.{1}.HOME' or '{0}.{1}[name]', or copied, as in '{ ...{0}.{1} }'",
  "modules.namespaceImport":
    "namespace imports aren't supported yet; import the names you use, as in 'import { a, b } from \"{0}\"'",
  "modules.noDefaultExport":
    "'{0}' has no default export; add 'export default' before what it should give{1}",
  "modules.noExport": "'{0}' has no export '{1}'",
  "modules.noExportListed": "'{0}' has no export named '{1}'; it has {2}",
  "modules.noNamedExport": "'{0}' has no export named '{1}'{2}",
  "modules.stdNameOnly":
    "'{0}' has no export named '{1}', which is Fish's own; import it from '{2}'",
  "modules.stdInternal":
    "'{0}' is internal to {1}, and only std's own code may use it; use what {1} gives under a name without '__'",
  "modules.stdName":
    "'{0}' is internal to std, and only std's own code may use it; use std's public API, or declare a '{0}' of your own",
  "modules.noStdModule": "std has no module named '{0}'; it has {1}",
  "modules.nodeModuleMissing":
    "'{0}' is a Node module Fish's std doesn't have yet",
  "modules.nodeTestDefault":
    "'test' is a form of Fish's test runner, so import it under its own name, as in 'import test from \"node:test\"'",
  "modules.nodeTestForm":
    "'{0}' is a form of Fish's test runner, so import it under its own name, as in 'import { {0} } from \"node:test\"'",
  "modules.notAPath":
    "'{0}' isn't a path to a file; imports of packages aren't supported yet, so import another file with a relative path like './{0}'",
  "modules.notExported":
    "; it declares '{0}' without exporting it, so add 'export' before that declaration",
  "modules.oneFile":
    "'{0}' can't be imported here: this program is one file, which may import std's modules, as 'std:fs'",
  "modules.openapiProblem": "'{0}' {1}",
  "modules.openapiYaml":
    "an OpenAPI document is read as JSON; convert '{0}' to JSON to import it",
  "modules.packageNoDefault":
    "'{0}' has no export a default export; its declarations in '{2}' export {3}{4}",
  "modules.packageNoExport":
    "'{0}' has no export '{1}'; its declarations in '{2}' export {3}{4}",
  "modules.privateToPackage":
    "'{0}' is private to the package '{1}'; only what its lib {2} exports is public",
  "modules.readByKey": "'{0}' is read by key, as in '{0}.HOME' or '{0}[name]'",
  "modules.reexportAllPackage":
    "re-exporting all of a package isn't supported yet; re-export the names it has by name",
  "modules.rustDeclaredTwice":
    "'rust:{0}' is declared twice in this package; declare its functions in one place",
  "modules.rustExtends": "a Rust type's class can't extend another",
  "modules.rustFunctionBody":
    "a Rust function is declared without a body; the crate has its body",
  "modules.rustFunctionDecorator":
    "a Rust function takes only '@rust(\"path::to::item\")'",
  "modules.rustFunctionName":
    "'{0}' can't name a Rust function; use letters, digits and '_'",
  "modules.rustGeneric": "generic Rust types can't cross to Fish yet",
  "modules.rustMemberBody":
    "a Rust type's members are declared without bodies; the crate has them",
  "modules.rustMemberDecorator": "a Rust member takes only '@rust(\"name\")'",
  "modules.rustMemberPath":
    'a member\'s Rust name is one name, as in "with_value"',
  "modules.rustMembers":
    "a Rust type's class declares a constructor, static functions and methods, without bodies; Rust fields aren't read from Fish",
  "modules.rustModifiers":
    "a Rust type's members take no modifiers but 'static'",
  "modules.rustModuleForm":
    "a Rust module declares the crate's functions and types, as in 'export function f(x: i64): i64;' or 'export class Counter { ... }'",
  "modules.rustNotDependency":
    "'{0}' isn't a Rust dependency of this package; list it under [rust-dependencies] in {1}, as in {0} = \"1.0\"",
  "modules.rustNotSend":
    "Rust types that aren't Send aren't supported yet: Fish moves values between threads, so a Rust type must be Send",
  "modules.rustPath":
    "this isn't a Rust path; write one from the crate's root, as in \"util::mul\"",
  "modules.rustPathArg":
    '@rust takes the item\'s path in the crate as a string literal, as in @rust("util::mul")',
  "modules.rustTypeDecorator":
    "a Rust type takes only '@rust(\"path::to::Type\")' and '@rust.local'",
  "modules.rustTypeName":
    "a Rust type is a named class, its name letters, digits and '_'",
  "modules.rustUndeclared":
    "no file of this package declares the functions of '{0}'; declare them in one, as in 'declare module \"rust:{0}\" { export function f(x: i64): i64; }'",
  "modules.setTable":
    "setting '{0}' isn't supported yet; set it through the module, as in 'process.env.NAME = value'",
  "modules.streamMember":
    "'{0}.{1}.{2}' isn't supported yet; Fish's streams have 'write(chunk)', 'isTTY', 'fd', 'columns', 'rows', 'getColorDepth', 'hasColors', 'getWindowSize', 'clearLine', 'clearScreenDown', 'cursorTo' and 'moveCursor'",
  "modules.tableOperator":
    "'{0}' on '{1}.{2}' isn't supported yet; set it with '='",
  "modules.textWhole":
    'a file imported as text has its text as its only export; import it whole, as \'import data from "{0}" with { type: "text" }\'',
  "manifest.aliasForm":
    'an alias names a path inside the package, or a list of them tried in order, as in "@/*" = "src/*"',
  "manifest.aliasOutside":
    "'{0}' isn't inside the package; name an alias's path relative to the directory holding fish.toml, with no '..'",
  "manifest.aliasPathNoStar": "'{0}' has no '*', so its path has none either",
  "manifest.aliasPathStars":
    "a path has at most one '*', taking the text the alias's '*' stands for",
  "manifest.aliasReserved":
    "'{0}' can't be an alias: relative paths and 'node:', 'std:' and 'rust:' names always mean what they say",
  "manifest.aliasStars":
    'an alias has at most one \'*\', standing for the rest of the specifier, as in "@/*" = "src/*"',
  "manifest.boolean": "'{0}' is true or false, as in {0} = true",
  "manifest.capabilityForm":
    "'capabilities' is a list of {0}, as in capabilities = [\"net\"]",
  "manifest.crateName":
    "'{0}' isn't a crate name; a crate's name is letters, digits, '_' and '-', starting with a letter or '_'",
  "manifest.defaultFeatures": "'default-features' is true or false",
  "manifest.dependencyForm":
    'a dependency is a version range, as in "^1.2.0", or a table naming where it comes from, as in { path = "../util" } or { git = "https://...", rev = "<commit>" }',
  "manifest.dependencyNoKey":
    "a dependency has no key '{0}'; it has version, path, or git and rev, workspace, and capabilities",
  "manifest.dependencyTableTwice":
    "a dependency is one table; write [{0}] once",
  "manifest.edition":
    '\'{0}\' isn\'t an edition; it is "native", the default, "rc" for reference-counted objects, or "ts-compat" for TypeScript not yet migrated',
  "manifest.entryInPackage":
    "the entry '{0}' is a file inside the package '{1}'; a package's entry is one of its own files",
  "manifest.featuresForm":
    "'features' is a list of strings, as in features = [\"derive\"]",
  "manifest.fieldFsh": 'the {0} is a .fsh file, as in {0} = "{1}"',
  "manifest.fieldInside":
    'the {0} is a file inside the package, as in {0} = "{1}"',
  "manifest.gitDash": "a git URL can't start with '-'",
  "manifest.gitPinned":
    'a git dependency is pinned to a commit, as in rev = "3f2a9c1"; branches and tags move',
  "manifest.globForm":
    '\'{0}\' is a list of globs relative to the package, as in {0} = ["assets/*.txt", "schemas/**/*.json"]',
  "manifest.globOutside":
    "'{0}' reaches outside the package; a glob is relative to the directory holding fish.toml, with no '..'",
  "manifest.keyOutsideTable": "'{0}' belongs in a table, such as [package]",
  "manifest.listedTwice": "'{0}' is listed twice",
  "manifest.nameRule":
    "a package name is lowercase letters, digits and '-', starting with a letter, at most 64 characters",
  "manifest.needsField": "[package] needs a '{0}'",
  "manifest.needsPackage":
    "{0} needs a [package] table with the package's name and version",
  "manifest.frontendAtRoot":
    "the frontend entry '{0}' is in the package's own directory, whose every file would be served beside it; move it into a directory of its own, as in entry = \"web/{0}\"",
  "manifest.noKey": "[{0}] has no key '{1}'; it has {2}",
  "manifest.lintRule":
    "'{0}' isn't a lint rule; [lint] gives levels to the rules {1}",
  "manifest.lintLevel":
    'a lint rule\'s level is "off", "warn" or "error"; write it as in \'{0} = "warn"\'',
  "manifest.noTable":
    "a manifest has no table [{0}]; it has [package], [dependencies], [dev-dependencies], [rust-dependencies], [registry], [comptime], [sql], [fmt], [lint], [jsx], [i18n], [frontend], [paths], [profile.dev], [profile.release], [workspace], [workspace.dependencies], [dist] and [scripts]",
  "manifest.notCapability":
    "'{0}' isn't a capability; 'capabilities' is a list of {1}, as in capabilities = [\"net\"]",
  "manifest.notPackageName":
    "'{0}' isn't a package name: a package name is lowercase letters, digits and '-', starting with a letter, at most 64 characters",
  "manifest.onePlace":
    "a dependency comes from one place: the registry by version, a path, or git",
  "manifest.profileBoolean": "'{0}' is true or false, as in {0} = true",
  "manifest.profileOpt":
    '\'opt\' is an optimization level: 0, 1, 2 or 3, or "s" or "z" for size, as in opt = 3',
  "manifest.profilePanic":
    "'{0}' isn't a panic strategy; 'panic' is \"unwind\" or \"abort\"",
  "manifest.profileTables":
    "'{0}' belongs in a profile's own table, as in [profile.release] with opt = 3 under it; the profiles are [profile.dev] and [profile.release]",
  "manifest.pathOutside":
    "'{0}' isn't a file inside the package; name the {1} relative to the directory holding fish.toml, with no '..'",
  "manifest.registryUrl":
    'the registry\'s url is a string naming its index, as in url = "https://..."',
  "manifest.revHash":
    "rev is a commit's hash, 7 to 40 lowercase hex digits; branches and tags move",
  "manifest.revRegistry":
    "rev pins a git dependency; a registry one is chosen by its version range",
  "manifest.rustForm":
    'a Rust dependency is a version, as in "1.2", or a table as Cargo takes it, as in { version = "1.2", features = ["derive"] }, { path = "../crate" } or { git = "https://...", rev = "<commit>" }',
  "manifest.rustNoKey": "a Rust dependency has no key '{0}'; it has {1}",
  "manifest.rustPathAndGit":
    "a Rust dependency comes from a path or from git, not both",
  "manifest.rustPinNotGit":
    "rev, tag and branch choose a git dependency's commit; this one isn't from git",
  "manifest.rustPins": "a git dependency takes one of rev, tag and branch",
  "manifest.sameCrate":
    "'{0}' and '{1}' are the same crate in Rust, which reads '-' as '_'; list it once",
  "manifest.string": "'{0}' is a string",
  "manifest.stringExample": "'{0}' is a string, as in {0} = \"...\"",
  "manifest.toolchainForm":
    "'{0}' isn't a fishc version; pin one exact release, as in toolchain = \"0.1.5\"",
  "manifest.versionForm":
    'a version is MAJOR.MINOR.PATCH, as in "0.1.0", with an optional pre-release such as "1.0.0-beta.1"',
  "manifest.versionRange":
    '\'{0}\' isn\'t a version range; write one as package.json does, as in "^1.2.0" or ">=1.0.0 <2.0.0"',
  "manifest.versionTooLarge":
    "a version's major, minor and patch are each at most 9007199254740991, as npm reads them",
  "manifest.workspaceOnly":
    "a dependency from the workspace takes where it comes from there; '{0}' doesn't go with workspace = true",
  "manifest.workspaceTrue":
    "'workspace' is true, taking the dependency from the workspace's [workspace.dependencies]",
  "manifest.linksForm":
    "'links' is a list of the C libraries the package links, each a name as '--link' takes it, as in links = [\"sqlite3\"]",
  "manifest.distForm":
    '\'targets\' is a list of the targets fishc dist builds, as in targets = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl"]',
  "manifest.distGlibc":
    "'{0}' links glibc when it runs, and fishc dist builds static binaries; list '{1}' instead",
  "manifest.distTarget":
    "fishc dist doesn't build for '{0}'; it builds for {1}",
  "manifest.distTwice": "'{0}' is listed twice",
  "manifest.scriptForm":
    "a script is the shell command 'fishc run <name>' runs, as in test = \"fishc test\"",
  "manifest.unstableForm":
    "'unstable' is a list of the features the package uses unstable APIs of, as in unstable = [\"fast-io\"]",
  "workspace.fieldMissing":
    "the {0} '{1}' doesn't exist; create it, or name another with {0} = \"...\"",
  "workspace.fieldOutside":
    "the {0} '{1}' leads outside the package; it is a file inside it",
  "workspace.memberForm":
    'a member is a directory inside the workspace, or a pattern ending in one \'*\', as in members = ["app", "crates/*"]',
  "workspace.memberMissing":
    "the member '{0}' doesn't exist; make a package there with 'fishc new', or leave it out",
  "workspace.memberNoManifest":
    "the member '{0}' has no {1} or package.json; make a Fish package there with 'fishc init', or leave it out",
  "workspace.memberOutside":
    "the member at '{0}' is outside the workspace; a member is a directory inside the workspace, or a pattern ending in one '*', as in members = [\"app\", \"crates/*\"]",
  "workspace.membersParentMissing":
    "the members '{0}' look in '{1}', which doesn't exist",
  "workspace.needsMembers":
    '[workspace] needs members, the directories of its packages, as in members = ["app", "crates/*"]',
  "workspace.nested":
    "this package is a member of a workspace, so it can't be a workspace itself; list its members in the outer one",
  "workspace.noDependency":
    "the workspace's [workspace.dependencies] has no '{0}'; declare it there",
  "workspace.noKey":
    "[workspace] has no key '{0}'; it has members, and [workspace.dependencies] beside it",
  "workspace.noTable": "{0} has no [workspace] table",
  "workspace.notMember":
    "'{0}' comes from the workspace, but this package isn't a member of one; say where it comes from instead",
  "workspace.ownDeclaration":
    "'{0}' is the workspace's own declaration, so it says where it comes from rather than workspace = true",
  "workspace.packageTable":
    "[{0}] belongs to a package, and this workspace's root has no [package]; it has [workspace], [workspace.dependencies] and [registry]",
  "workspace.sameName":
    "two members are named '{0}', at '{1}' and '{2}'; a name is one package in a workspace",
  "workspace.tsImportMember":
    "{0}'s package.json imports '{1}' in fish.imports, which isn't a Fish member of this workspace; it has {2}",
  "workspace.tsImportOut":
    '\'{0}\' in {1}\'s fish.imports leads outside its package; name a directory inside it, as in "api": "src/api"',
  "workspace.tsName":
    '{0} has no name; a TypeScript member needs one, as in "name": "web"',
  "workspace.tsPackage":
    "{0} doesn't read as a package.json, so the TypeScript member has no name or imports: {1}",
  "dependencies.alsoRegistry":
    "'{0}' already comes from '{1}' in this program, so it can't also come from the registry",
  "dependencies.checksum":
    "the files of '{0}' at {1} no longer match its checksum in {2}; delete that directory to fetch it again",
  "dependencies.cycle":
    "'{0}' depends back on '{1}': {2} -> {0}; packages can't depend on each other in a cycle",
  "dependencies.gitNoManifest":
    "'{0}' has no {1} at its top, so it isn't a Fish package",
  "dependencies.gitPath":
    "'{0}' comes from git, so its dependencies must too; a path dependency would bring in files its commit doesn't pin",
  "dependencies.libInPackage":
    "the lib '{0}' is a file inside the package '{1}'; a package's lib is one of its own files",
  "dependencies.lockVersion":
    "this {0} isn't one this fishc writes, version 1; a newer fishc may have written it",
  "dependencies.locked":
    "{0} is out of date with {1}, and --locked keeps it as it is; build without --locked to update it, then commit it",
  "dependencies.memberName":
    "the member '{0}' has the name of a package this program already has from '{1}'",
  "dependencies.namedOtherwise":
    "the package at '{0}' is named '{1}' in its {2}, not '{3}'; depend on it by that name",
  "dependencies.noDirectory": "can't find the directory '{0}' for '{1}'",
  "dependencies.pathNoManifest": "'{0}' has no {1}, so it isn't a Fish package",
  "dependencies.privateFile":
    "'{0}' is a file inside the package '{1}', and a package's files are private to it; import from '{1}', which gives what its lib {2} exports",
  "dependencies.rustCrates":
    "the dependency '{0}' lists Rust crates under [rust-dependencies]; only the package being built may list them for now",
  "dependencies.twoPlaces":
    "'{0}' already comes from '{1}' in this program, so it can't also come from '{2}'",
  "component.cantPass":
    "a component can't pass '{0}'; its functions take and give sized numbers, boolean, string, arrays, options, and the records, enums and variants their file declares",
  "component.cantPassType":
    "a component can't pass this type; its functions take and give sized numbers, boolean, string, arrays, options, and the records, enums and variants their file declares",
  "component.caseHoldsOne":
    "a component's variant case holds one value; hold '{0}''s in a record",
  "component.declaredTypes":
    "a component passes records, enums and variants this file declares",
  "component.exportConstructor":
    "'@component.export' makes '{0}' with 'new {0}()' for each call, so its constructor takes no parameters",
  "component.exportGeneric":
    "'@component.export' makes '{0}' for each call, so it can't be generic or abstract",
  "component.exportShared":
    "'{0}' crosses the component's boundary, and the code exporting '{1}' imports it from this file; export it",
  "component.exportedTwice":
    "'{0}' is exported by another class already; a component exports an interface once",
  "component.generic":
    "'{0}' is generic, which a WIT type can't be; declare it for the types it holds",
  "component.holdsItself": "'{0}' holds itself, which a WIT type can't",
  "component.implementsNone":
    "'@component.export' exports the interfaces '{0}' implements, and it implements none this file declares; declare one here, as in 'class {0} implements Calc'",
  "component.importInterface":
    "'@component.import' marks an interface, as in '@component.import declare interface Host { ... }'",
  "component.importPackage":
    "'@component.import' takes the WIT package its interface belongs to, as in '@component.import(\"wasi:http\")', or nothing for this file's own",
  "component.interfaceGeneric":
    "a component's interface can't be generic or extend another; write '{0}''s functions out",
  "component.methodForm":
    "a component interface's members are methods with their types written, like 'add(a: i32, b: i32): i32'",
  "component.noCases": "'{0}' has no cases, and a WIT enum needs one",
  "component.noExports":
    "a wasm32-wasip2 build is a component exporting the interfaces its '@component.export' classes implement, and this file has none; mark one, as in '@component.export class CalcImpl implements Calc', or build for wasm32-wasip1 to run main",
  "component.noFields": "'{0}' has no fields, and a WIT record needs one",
  "component.noMain":
    "a component's host calls its exports, and nothing runs main; leave main out of a wasm32-wasip2 build, or build for wasm32-wasip1 to run it",
  "component.noWitName":
    "'{0}' has no WIT spelling: WIT names are words of letters and digits, each starting with a letter; rename it",
  "component.recordExtends":
    "a component's record can't extend another; write '{0}''s fields out",
  "component.recordFields":
    "a component's record has fields with their types written, like 'x: i32', and an optional one is written 'x: T | undefined'; '{0}' can't cross as one",
  "component.sameWitInterface":
    "the interface '{0}' is '{1}' in WIT, as is another interface; rename one",
  "component.sameWitWorld":
    "the interface '{0}' is '{1}' in WIT, as is the world, named after the file '{2}'; rename one",
  "addon.asyncJson":
    "an async export's result crosses back to JavaScript as JSON, which has no bigint or bytes; give it as a string",
  "addon.asyncPython":
    "a Python module can't export an async function yet; export one that isn't async",
  "addon.asyncReturn":
    "'{0}' is async, so its return type is written 'Promise<T>'",
  "addon.cantPassJs":
    "an addon can't pass '{0}' to JavaScript; an addon passes numbers, bigint, boolean, string, u8[], arrays, object types and their Options",
  "addon.cantPassPython":
    "a Python module can't pass '{0}' to Python; a Python module passes numbers, bigint, boolean, string, u8[], arrays, object types and their Options",
  "addon.cantPassTypeJs":
    "an addon can't pass this type to JavaScript; an addon passes numbers, bigint, boolean, string, u8[], arrays, object types and their Options",
  "addon.cantPassTypePython":
    "a Python module can't pass this type to Python; a Python module passes numbers, bigint, boolean, string, u8[], arrays, object types and their Options",
  "addon.extendsJs":
    "an addon can't pass '{0}' to JavaScript; it extends another interface; write its fields out",
  "addon.extendsPython":
    "a Python module can't pass '{0}' to Python; it extends another interface; write its fields out",
  "addon.fieldFormJs":
    "an addon's object types hold only fields named and typed as written, like 'x: f64'",
  "addon.fieldFormPython":
    "a Python module's object types hold only fields named and typed as written, like 'x: f64'",
  "addon.functionJs":
    "an addon can't pass a function to JavaScript; an addon passes numbers, bigint, boolean, string, u8[], arrays, object types and their Options",
  "addon.functionPython":
    "a Python module can't pass a function to Python; a Python module passes numbers, bigint, boolean, string, u8[], arrays, object types and their Options",
  "addon.generatorJs": "an addon can't export a generator",
  "addon.generatorPython": "a Python module can't export a generator",
  "addon.genericJs":
    "an addon can't export a generic function, which JavaScript calls with no types; export one for each type",
  "addon.genericPython":
    "a Python module can't export a generic function, which Python calls with no types; export one for each type",
  "addon.holdsItselfJs":
    "an addon can't pass '{0}' to JavaScript; it holds itself, which a JavaScript value can't",
  "addon.holdsItselfPython":
    "a Python module can't pass '{0}' to Python; it holds itself, which a Python value can't",
  "addon.literalJs":
    "an addon can't pass a literal type to JavaScript; use its base type",
  "addon.literalPython":
    "a Python module can't pass a literal type to Python; use its base type",
  "addon.nothingJs":
    "an addon has nothing for JavaScript to call; mark functions with 'export'",
  "addon.nothingPython":
    "a Python module has nothing for Python to call; mark functions with 'export'",
  "addon.paramFormJs":
    "an addon's exported function takes plain named parameters with their types written, like 'x: f64'",
  "addon.paramFormPython":
    "a Python module's exported function takes plain named parameters with their types written, like 'x: f64'",
  "addon.returnTypeJs":
    "'{0}' needs its return type written to be exported to JavaScript, 'void' if it returns nothing",
  "addon.returnTypePython":
    "'{0}' needs its return type written to be exported to Python, 'void' if it returns nothing",
  "addon.tupleJs":
    "an addon can't pass a tuple to JavaScript; use an object type",
  "addon.tuplePython":
    "a Python module can't pass a tuple to Python; use an object type",
  "addon.undeclaredJs":
    "an addon can't pass '{0}' to JavaScript; it isn't a type this file declares; declare it here with 'type {0} = ...'",
  "addon.undeclaredPython":
    "a Python module can't pass '{0}' to Python; it isn't a type this file declares; declare it here with 'type {0} = ...'",
  "addon.unionJs":
    "an addon can't pass this union to JavaScript; only 'T | null' and 'T | undefined' cross",
  "addon.unionPython":
    "a Python module can't pass this union to Python; only 'T | null' and 'T | undefined' cross",
  "addon.voidParamJs":
    "an addon can't pass 'void' as a parameter to JavaScript; leave the parameter out",
  "addon.voidParamPython":
    "a Python module can't pass 'void' as a parameter to Python; leave the parameter out",
  "addon.wideIntegerJs":
    "an addon can't pass an '{0}' to JavaScript; pass it as a bigint",
  "addon.wideIntegerPython":
    "a Python module can't pass an '{0}' to Python; pass it as a bigint",
  "mobile.cantPass":
    "a mobile module can't pass '{0}'; a mobile module passes integers, f32, f64, boolean and string",
  "mobile.cantPassType":
    "a mobile module can't pass this type; a mobile module passes integers, f32, f64, boolean and string",
  "mobile.generic":
    "a mobile module can't export a generic function; export one for each type",
  "mobile.nothing":
    "a mobile module has nothing to call; mark functions with 'export'",
  "mobile.paramForm":
    "a mobile module's exported function takes plain named parameters with their types written, like 'x: f64'",
  "mobile.returnType":
    "'{0}' needs its return type written to be exported, 'void' if it returns nothing",
  "mobile.synchronous":
    "a mobile module's exports are called synchronously; export a function that isn't async or a generator",
  "mobile.throws":
    "'{0}' throws, which Swift and Kotlin can't catch from Fish; catch the error in Fish and return a value saying what failed",
  "mobile.voidParam": "'void' can't be a parameter; leave the parameter out",
  "binary.fieldType":
    "'derive(Binary)' writes numbers, booleans, strings, 'u8[]', arrays of those, fixed arrays of numbers or booleans, and classes deriving Binary; give this field one of those types",
  "binary.options":
    '\'@binary\' knows \'endian\', "little" or "big", and \'length\', "u8", "u16" or "u32", each written as a string literal',
  "binary.optionsObject":
    "'@binary' takes its options as an object, as in '@binary({ endian: \"little\", length: \"u16\" })'",
  "binary.untypedField":
    "'derive(Binary)' needs the type of '{0}' written, such as 'u32', to know its bytes",
  "bundle.noJs": "'{0}' has no JS Fish could bundle: {1}",
  "bundle.nodeModule":
    "'{0}' needs {1} '{2}' module{3}, which a package's JS can't use in Fish yet",
  "erase.unsupported":
    "{0} aren't supported in a .ts file run in the JS engine yet",
  "islands.args": "'@client' takes no arguments",
  "islands.async":
    "'@client' component '{0}' can't be async or a generator",
  "islands.generic":
    "'@client' component '{0}' can't have type parameters",
  "islands.mutProps":
    "'@client' component '{0}' props can't be Mut; props cross from server to browser as immutable JSON",
  "islands.none": "no '@client' island components found in '{0}'",
  "islands.nonSerializable":
    "'@client' component '{0}' prop '{1}' has non-serializable type '{2}'; only JSON-serializable primitives, strings, booleans, arrays, and plain objects can cross from server to browser",
  "islands.params":
    "'@client' component '{0}' can take at most one props parameter",
  "islands.target":
    "'@client' can only decorate a top-level JSX component function",
  "islands.untypedProps":
    "'@client' component '{0}' needs a type annotation on its props parameter so its props can be checked for JSON serialization",
  "js.declarationImport":
    "'{0}' from '{1}' is a declaration, which can't be imported from a package yet",
  "js.namespaceImport":
    "'{0}' from '{1}' is a namespace, which can't be imported from a package yet",
  "jsgen.awaitedConsts":
    "a const that awaits is not supported in a js library, which has no start-up to wait in; await it in an exported function",
  "jsgen.borrowAssignments":
    "assignments through a borrow are not supported on the js target yet",
  "jsgen.cFunctions": "C functions are not supported on the js target yet",
  "jsgen.castOfNumbers":
    "'as' can't convert this value on the js target, where nothing tells its '{0}' from its '{1}', which a '{2}' is made from differently; cast it to 'f64' or 'i64' first",
  "jsgen.cells":
    "cells, shared values and runtime handles are not supported on the js target yet",
  "jsgen.classExpressions":
    "class expressions are not supported on the js target yet",
  "jsgen.compoundComparisons":
    "comparisons of objects, arrays and instances are not supported on the js target yet",
  "jsgen.comptime":
    "comptime expressions are not supported on the js target yet",
  "jsgen.comptimeParams":
    "comptime parameters are not supported on the js target yet",
  "jsgen.dataVariants":
    "data-carrying enum variants are not supported on the js target yet",
  "jsgen.dbg": "'dbg' calls are not supported on the js target yet",
  "jsgen.disposers":
    "'{0}' instances are not supported on the js target: JavaScript wouldn't run their '[Symbol.dispose]' when one goes out of scope; leave '[Symbol.dispose]' out, and call a method that cleans up",
  "jsgen.droppedGenerators":
    "generators with a 'finally' that are stepped with 'next()' and may be left unfinished are not supported on the js target: JavaScript wouldn't run the 'finally' when one goes out of scope; loop over it with 'for...of', or step it in a 'try' whose 'finally' calls its 'return()'",
  "jsgen.exportAbstract":
    "an abstract class can't be exported on the js target yet; export a class extending it",
  "jsgen.exportAwaited":
    "start-up waits before it makes this const, and a module's consts are given as it loads; export a function that gives it",
  "jsgen.exportGeneric":
    "a generic function can't be exported on the js target, since each type it is called with has an instance of its own; export one for each type",
  "jsgen.exportGenericClass":
    "a generic class can't be exported on the js target, since each type it is made with has a class of its own; export a class extending one, as in 'class Names extends Box<string> {}'",
  "jsgen.exportInterface":
    "an exported function can't take a '{0}' on the js target, since each type satisfying it has an instance of its own; name an object type or a class instead",
  "jsgen.exportLazy":
    "a lazy const can't be exported on the js target, since a module's consts are made as it loads; export a function giving it",
  "jsgen.exportNothing":
    "a library has nothing for JavaScript to import; mark what it gives with 'export'",
  "jsgen.exportPromise":
    "an exported function can't take a '{0}' on the js target yet; take what it gives, awaited before the call",
  "jsgen.exportRegex":
    "an exported function can't take a '{0}' on the js target, since each regex has an instance of its own; name the regex in the function instead",
  "jsgen.exportValue":
    "'{0}' can't be exported on the js target yet; export a function, const, class or enum that isn't made anew for each use",
  "jsgen.leftOut": "'{0}' isn't exported to JavaScript: {1}",
  "jsgen.expressionKind":
    "'{0}' expressions are not supported on the js target yet",
  "jsgen.files": "file reads and writes are not supported on the js target yet",
  "jsgen.functionForm":
    "functions of this form are not supported on the js target yet",
  "jsgen.generatorExpressions":
    "generator function expressions are not supported on the js target yet",
  "jsgen.inStd": "{0}: std's '{1}', which this reaches, uses them",
  "jsgen.inspect": "'inspect' calls are not supported on the js target yet",
  "jsgen.integerConversions":
    "the integer conversions by range, as 'u8.from(x)' are not supported on the js target yet",
  "jsgen.floatBits":
    "float bit reinterpretations, as 'f64.toBits(x)' are not supported on the js target yet",
  "jsgen.integerMethods":
    "the integer methods named for how they overflow are not supported on the js target yet",
  "jsgen.mapSetClasses":
    "classes extending Map or Set are not supported on the js target yet",
  "jsgen.match": "'match' expressions are not supported on the js target yet",
  "jsgen.matchPatterns":
    "match patterns are not supported on the js target yet",
  "jsgen.methodCalls":
    "methods called this way are not supported on the js target yet",
  "jsgen.mutableScalarBorrows":
    "mutable borrows of numbers, strings and booleans are not supported on the js target yet",
  "jsgen.native":
    "uses of '{0}', which JavaScript has no match for, are not supported on the js target yet",
  "jsgen.npmPackages": "npm packages are not supported on the js target yet",
  "jsgen.objectMethods":
    "object literal methods and accessors are not supported on the js target yet",
  "jsgen.paramForm":
    "parameters of this form are not supported on the js target yet",
  "jsgen.patternLoops":
    "loops assigning to a pattern are not supported on the js target yet",
  "jsgen.rustFunctions":
    "Rust functions are not supported on the js target yet",
  "jsgen.rustTypes": "Rust types are not supported on the js target yet",
  "jsgen.sameValue":
    "'isDeepStrictEqual', 'Object.is' and node:assert's strict comparisons are not supported on the js target yet",
  "jsgen.simd": "SIMD lanes are not supported on the js target yet",
  "jsgen.statementKind":
    "'{0}' statements here are not supported on the js target yet",
  "jsgen.taggedTemplates":
    "tagged templates are not supported on the js target yet",
  "jsgen.threads":
    "threads and task groups are not supported on the js target yet",
  "jsgen.twoErrors":
    "changes of a property whose getter and setter throw different errors are not supported on the js target yet; read it into a 'const' first, then assign it",
  "jsgen.unsafeBlocks":
    "'unsafe' blocks are not supported on the js target yet",
  "jsgen.unsafeExpressions":
    "'unsafe' expressions are not supported on the js target yet",
  "jsgen.using": "'using' declarations are not supported on the js target yet",
  "jsgen.wideIntegers":
    "integers beyond 2^53 - 1 held as numbers are not supported on the js target yet",
  "jsgen.capacity":
    "an array's 'capacity' is not supported on the js target, where JavaScript doesn't say it; read its 'length', or leave this out",
  "jsgen.bigTypeof":
    "'typeof' of a value that may be a 'bigint' or an integer such as a 'u64' is not supported on the js target, where both are a BigInt; store the integer as a 'number' or a 'bigint' first, as in 'x as number'",
  "jsgen.recordPrints":
    "printing this value is not supported on the js target yet: it holds a 'Record', which is a Map there; print the 'Record' itself, or 'JSON.stringify' of the value",
  "jsgen.typedPrints":
    "printing this value is not supported on the js target yet: it holds a typed array, which is an ordinary array there; print that array's elements on their own, as in 'console.log([...bytes])'",
  "jsgen.printNumbers":
    "printing a value that may hold both '{0}' and '{1}' is not supported on the js target, where JavaScript holds them alike; narrow the value before printing it",
  "jsgen.jsonNumbers":
    "'JSON.stringify' of a value that may hold both '{0}' and '{1}' is not supported on the js target, where JavaScript holds them alike; narrow the value before writing it as JSON",
  "jsgen.chainedHelpers":
    "'await' and 'yield' in the arguments of '{0}' after '?.' are not supported on the js target yet; give the value a name first",
  "jsgen.bits":
    "std:math's bit operations are not supported on the js target yet",
  "css.closesUnopened":
    "the stylesheet '{0}' that fish.toml names under [jsx] closes a block it never opened, on line {1}",
  "css.unclosedBlock":
    "the stylesheet '{0}' that fish.toml names under [jsx] has a block on line {1} that isn't closed",
  "css.unclosedComment":
    "the stylesheet '{0}' that fish.toml names under [jsx] has a comment on line {1} that isn't closed",
  "capabilities.macroClass":
    "the macro '{0}' gives '{1}' back with more changed than code around its methods' bodies, or with 'this' used in that code, and '{1}' uses {2}",
  "capabilities.macroNames":
    "the macro '{0}' writes code that uses what '{1}' works with, or hides a name it uses, so it could change what '{1}' does, which uses {2}",
  "capabilities.macroRuns":
    "the macro '{0}' decides whether or how often '{1}' runs, or changes its body, parameters or decorators, and '{1}' uses {2}",
  "capabilities.unclassified":
    "the package '{0}' uses '{1}' here, a part of std that fishc doesn't know to be safe for a dependency, so no capabilities list allows it; use what std documents instead",
  "capabilities.undeclaredCFunction":
    "the package '{0}' uses {1} here, by a C function's declaration, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredCFunctionThrough":
    "the package '{0}' uses {1} here, through its dependency '{4}', by a C function's declaration, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredCStruct":
    "the package '{0}' uses {1} here, by a @c struct, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredCStructThrough":
    "the package '{0}' uses {1} here, through its dependency '{4}', by a @c struct, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredImport":
    "the package '{0}' uses {1} here, by importing '{2}', which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredImportCrate":
    "the package '{0}' uses {1} here, by importing '{2}', a Rust crate, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredImportCrateThrough":
    "the package '{0}' uses {1} here, through its dependency '{4}', by importing '{2}', a Rust crate, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredImportNpm":
    "the package '{0}' uses {1} here, by importing '{2}', an npm package, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredImportNpmThrough":
    "the package '{0}' uses {1} here, through its dependency '{4}', by importing '{2}', an npm package, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredImportThrough":
    "the package '{0}' uses {1} here, through its dependency '{4}', by importing '{2}', which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredName":
    "the package '{0}' uses {1} here, by '{2}', which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredNameThrough":
    "the package '{0}' uses {1} here, through its dependency '{4}', by '{2}', which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredUnsafeBlock":
    "the package '{0}' uses {1} here, by an unsafe block, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredUnsafeBlockThrough":
    "the package '{0}' uses {1} here, through its dependency '{4}', by an unsafe block, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredUnsafeExpression":
    "the package '{0}' uses {1} here, by an unsafe expression, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.undeclaredUnsafeExpressionThrough":
    "the package '{0}' uses {1} here, through its dependency '{4}', by an unsafe expression, which its fish.toml doesn't state; a package lists what it uses under [package], as in capabilities = [{3}]",
  "capabilities.ungrantedCFunction":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, by a C function's declaration; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedCFunctionThrough":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, through its dependency '{4}', by a C function's declaration; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedCStruct":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, by a @c struct; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedCStructThrough":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, through its dependency '{4}', by a @c struct; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedImport":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, by importing '{2}'; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedImportCrate":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, by importing '{2}', a Rust crate; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedImportCrateThrough":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, through its dependency '{4}', by importing '{2}', a Rust crate; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedImportNpm":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, by importing '{2}', an npm package; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedImportNpmThrough":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, through its dependency '{4}', by importing '{2}', an npm package; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedImportThrough":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, through its dependency '{4}', by importing '{2}'; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedName":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, by '{2}'; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedNameThrough":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, through its dependency '{4}', by '{2}'; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedUnsafeBlock":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, by an unsafe block; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedUnsafeBlockThrough":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, through its dependency '{4}', by an unsafe block; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedUnsafeExpression":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, by an unsafe expression; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.ungrantedUnsafeExpressionThrough":
    "this program doesn't grant the dependency '{0}' {1}, which it uses here, through its dependency '{4}', by an unsafe expression; grant it in fish.toml with capabilities = [{3}] under [{5}.{0}], or depend on something that doesn't need it",
  "capabilities.unlisted":
    "the package '{0}' uses {1} here, by {2}, and its fish.toml states no capabilities list; add one under [package] naming what it uses, as in capabilities = [{3}]",
  "capabilities.unlistedThrough":
    "the package '{0}' uses {1} here, through its dependency '{4}', by {2}, and its fish.toml states no capabilities list; add one under [package] naming what it uses, as in capabilities = [{3}]",
  "isolation.unsafeBlock":
    "isolated code may not use an unsafe block (capability 'unsafe' is denied in sandbox mode)",
  "isolation.unsafeExpr":
    "isolated code may not use an unsafe expression (capability 'unsafe' is denied in sandbox mode)",
  "isolation.rawPointer":
    "isolated code may not use raw pointer '{0}' (capability 'unsafe' is denied in sandbox mode)",
  "isolation.cFunction":
    "isolated code may not declare foreign function '{0}' (capability 'ffi' is denied in sandbox mode)",
  "isolation.cDeclare":
    "isolated code may not use ambient declare declaration '{0}' (capability 'ffi' is denied in sandbox mode)",
  "isolation.cStruct":
    "isolated code may not declare @c struct '{0}' (capability 'ffi' is denied in sandbox mode)",
  "isolation.initHook":
    "isolated code may not use '@init' startup hook '{0}' (capability 'process-control' is denied in sandbox mode)",
  "isolation.weakSymbol":
    "isolated code may not use '@weak' symbol override '{0}' (capability 'ffi' is denied in sandbox mode)",
  "isolation.buildScript":
    "isolated code may not import 'build:' build scripts (arbitrary host build execution is denied in sandbox mode)",
  "isolation.embedFile":
    "isolated code may not embed host file '{0}' via import attributes (requires capability 'fs', which is not granted)",
  "isolation.importCrate":
    "isolated code may not import Rust crate '{0}' (capability 'ffi' is denied in sandbox mode)",
  "isolation.importNpm":
    "isolated code may not import npm package '{0}' (capability 'ffi' is denied in sandbox mode)",
  "isolation.import":
    "isolated code may not import '{0}' (requires capability '{1}', which is not granted; pass authority as a typed parameter or grant it explicitly)",
  "isolation.name":
    "isolated code may not use '{0}' (requires capability '{1}', which is not granted; pass authority as a typed parameter or grant it explicitly)",
  "isolation.unclassified":
    "isolated code may not use '{0}', which is not classified as pure for sandboxed execution",
  "parseargs.camelCase":
    "'parseArgs<T>()' reads fields named in camelCase, which it gives as --kebab-case options; '{0}' isn't",
  "parseargs.defaultArray":
    "the option '{0}' gives a {1} array, so its default is a {1}[] too",
  "parseargs.defaultType":
    "the option '{0}' gives a {1}, so its default is a {1} too",
  "parseargs.fieldForm":
    "{0} reads fields with their types written, like 'port: u16'",
  "parseargs.fieldTypes":
    "'parseArgs<T>()' reads fields that are booleans, strings or numbers, their Options, and arrays of them",
  "parseargs.flagLiteral":
    "'parseArgs' takes '{0}' as true or false written in the call, so its result's type is known while compiling",
  "parseargs.keysConfig":
    "'parseArgs' takes its config with its keys written as names",
  "parseargs.keysOption":
    "'parseArgs' takes the option '{0}' with its keys written as names",
  "parseargs.keysOptions":
    "'parseArgs' takes 'options' with its keys written as names",
  "parseargs.literalConfig":
    "'parseArgs' takes its config as an object literal written in the call, so its result's type is known while compiling",
  "parseargs.literalOption":
    "'parseArgs' takes the option '{0}' as an object literal written in the call, so its result's type is known while compiling",
  "parseargs.literalOptions":
    "'parseArgs' takes 'options' as an object literal written in the call, so its result's type is known while compiling",
  "parseargs.notOptionSetting": "'{0}' isn't an option setting; they are {1}",
  "parseargs.notSetting": "'{0}' isn't a parseArgs setting; they are {1}",
  "parseargs.objectType":
    "{0} reads an object type, an alias of one or an interface, written as its type argument",
  "parseargs.oneConfig": "'parseArgs' takes one config object",
  "parseargs.optionMultiple":
    "the option '{0}' takes 'multiple' as true or false written in the call",
  "parseargs.optionShort":
    "the option '{0}' takes 'short' as one character written in the call, like short: \"v\"",
  "parseargs.optionTwice": "the option '{0}' is given twice",
  "parseargs.optionType":
    "the option '{0}' needs 'type: \"string\"' or 'type: \"boolean\"'",
  "parseargs.positionals":
    "'parseArgs<T>()' reads 'positionals' as a 'string[]', the arguments that aren't options",
  "parseargs.strictFalse":
    "'strict: false' in parseArgs isn't supported yet; its values would have no type",
  "parseargs.tokens": "'tokens: true' in parseArgs isn't supported yet",
  "parseargs.typedNoArgs":
    "'parseArgs<T>()' takes no arguments; it reads the program's own",
  "parseargs.commandTwoTags":
    "'parseArgs<T>()' over a union reads one field naming each command; '{0}' and '{1}' both do",
  "parseargs.commandUntagged":
    "'parseArgs<T>()' over a union reads object types that each name their command with a string literal field, like 'command: \"add\"'",
  "parseargs.commandOtherTag":
    "'parseArgs<T>()' over a union reads commands all named by the same field; this one uses '{0}', not '{1}'",
  "parseargs.commandName":
    "'parseArgs<T>()' over a union reads commands named in lowercase kebab-case, like \"add-file\"; '{0}' isn't",
  "parseargs.commandTwice":
    "'parseArgs<T>()' over a union reads each command once; '{0}' is given twice",
  "tomlread.cantRead": "'{0}' can't be read",
  "tomlread.fieldTypes":
    "'parseToml<T>(text)' reads fields that are strings, booleans, numbers, arrays, Maps keyed by string, or object types, or their Options",
  "tomlread.holdsItself":
    "'parseToml<T>(text)' reads no type that holds itself",
  "tomlread.mapKeys":
    "'parseToml<T>(text)' reads Maps keyed by string, as a table's keys are",
  "tomlread.neverMissing":
    "'parseToml<T>(text)' reads arrays and Maps of values that are never missing, as TOML has no null",
  "tomlread.noReads":
    "'readText' reads only files fish.toml lists, and this package lists none; add them under [comptime], as in reads = [\"{0}\"]",
  "tomlwrite.holdsItself": "'toToml(value)' writes no type that holds itself",
  "tomlwrite.mapKeys":
    "'toToml(value)' writes Maps keyed by string, as a table's keys are",
  "tomlwrite.unsupported": "'toToml(value)' cannot write a value of type '{0}'",
  "loadenv.fieldForm":
    "{0} reads fields with their types written, like 'PORT: u16'",
  "loadenv.fieldTypes":
    "{0} reads fields that are strings, booleans or numbers, or their Options",
  "loadenv.noArgs":
    "{0} takes no arguments; it reads the process's environment and .env",
  "packing.computedField":
    "'derive({0})' needs each field named as written, not computed",
  "packing.fieldType":
    "'derive({0})' writes numbers, booleans, strings, 'u8[]', arrays of those, and classes deriving {0}; give this field one of those types",
  "packing.parameterProperty":
    "'derive({0})' reads the fields a class declares; declare this parameter property as a field",
  "packing.readonlyField":
    "'derive({0})' sets each field as it decodes, so '{1}' can't be readonly",
  "packing.untypedField":
    "'derive({0})' needs the type of '{1}' written, such as 'u32', to know its encoding",
  "durable.assignAwait":
    "in a @durable function, an await assigned is assigned to a variable with '=', as in 'x = await f();'",
  "durable.async":
    "'@durable' marks an async function, whose awaits it records",
  "durable.awaitStatement":
    "in a @durable function, an await is a statement of its own, recorded as a step: 'await f();', 'const x: T = await f();', 'x = await f();' or 'return await f();'",
  "durable.body": "'@durable' marks a function with a body",
  "durable.destructured":
    "in a @durable function, what an await gives is held in a variable, not taken apart, as in 'const x: T = await f();'",
  "durable.forAwait":
    "'for await' isn't supported in a @durable function yet; await each value as a statement of its own",
  "durable.oneVariable":
    "in a @durable function, a declaration holding an await declares one variable",
  "durable.plainArgs":
    "a @durable function's arguments after its run are plain names, as in 'amount: i64': they are recorded as its first step",
  "durable.returnType":
    "write what '{0}' gives, as in 'Promise<string>': a @durable function records what it awaits as JSON, and reads it back as that type",
  "durable.runFirst":
    "'{0}' takes its run first, a 'Durable' from std:durable, as in 'run: Durable': the run records each await",
  "durable.untyped":
    "write the type of '{0}', as in 'const {0}: T = await ...': a @durable function records what an await gives as JSON, and reads it back as that type",
  "durable.usingAwait":
    "'{0}' can't hold what an await gives in a @durable function: what an await gives is recorded as JSON",
  "csv.oneText": "'parseCsv<Row>(text)' takes the CSV text to read",
  "sql.absNumber": "abs() takes a number, not {0}",
  "sql.afterNotEnd": "expected LIKE, IN or BETWEEN after NOT at the end",
  "sql.afterNotToken": "expected LIKE, IN or BETWEEN after NOT before '{0}'",
  "sql.afterNotValue": "expected LIKE, IN or BETWEEN after NOT before a value",
  "sql.aliasTwice": "the query names '{0}' twice; give one an alias",
  "sql.alwaysNull": "the column '{0}' is always NULL, so it has no type",
  "sql.ambiguousColumn": "'{0}' is a column of {1}; write which, as in {2}.{0}",
  "sql.booleanValue":
    "this value would be true or false, which Postgres and SQLite store differently; compare it with a column instead",
  "sql.bothValues": "both sides of '{0}' are values, so neither says its type",
  "sql.cantBeGiven": "{0} column, can't be given {1}",
  "sql.cantCompare": "{0}, can't be compared with {1}",
  "sql.coalesceColumn":
    "coalesce() needs a column among its values, to say their type",
  "sql.coalesceOneType": "coalesce() takes values of one type, not {0} and {1}",
  "sql.coalesceTwo": "coalesce() takes two values or more",
  "sql.columnBlob": "{0}, a blob",
  "sql.columnCondition": "{0}, a condition",
  "sql.columnInteger": "{0}, an integer",
  "sql.columnNull": "{0}, NULL",
  "sql.columnReal": "{0}, a real",
  "sql.columnText": "{0}, text",
  "sql.columnTwice": "the column '{0}' is in '{1}' twice",
  "sql.columnTwiceSchema": "{0}:{1}: the column '{2}' is in '{3}' twice",
  "sql.columnType":
    "the column '{0}' is {1}, which Postgres and SQLite don't give back the same way; a sql template checks INTEGER, REAL, TEXT and BLOB columns and their other names",
  "sql.columnTypeSchema":
    "{0}:{1}: the column '{2}' is {3}, which Postgres and SQLite don't give back the same way; a sql template checks INTEGER, REAL, TEXT and BLOB columns and their other names",
  "sql.conditionColumn":
    "the column '{0}' is a condition, which Postgres gives back as true or false and SQLite as 1 or 0",
  "sql.countValue": "count() of a value doesn't say its type; count a column",
  "sql.expectedColumnEnd": "expected a column at the end",
  "sql.expectedColumnNameEnd": "expected a column's name at the end",
  "sql.expectedColumnNameEndSchema":
    "{0}:{1}: expected a column's name at the end",
  "sql.expectedColumnNameToken": "expected a column's name before '{0}'",
  "sql.expectedColumnNameTokenSchema":
    "{0}:{1}: expected a column's name before '{2}'",
  "sql.expectedColumnNameValue": "expected a column's name before a value",
  "sql.expectedColumnNameValueSchema":
    "{0}:{1}: expected a column's name before a value",
  "sql.expectedColumnToken": "expected a column before '{0}'",
  "sql.expectedColumnValue": "expected a column before a value",
  "sql.expectedConstraintNameEnd": "expected the constraint's name at the end",
  "sql.expectedConstraintNameEndSchema":
    "{0}:{1}: expected the constraint's name at the end",
  "sql.expectedConstraintNameToken":
    "expected the constraint's name before '{0}'",
  "sql.expectedConstraintNameTokenSchema":
    "{0}:{1}: expected the constraint's name before '{2}'",
  "sql.expectedConstraintNameValue":
    "expected the constraint's name before a value",
  "sql.expectedConstraintNameValueSchema":
    "{0}:{1}: expected the constraint's name before a value",
  "sql.expectedNameAfterAsEnd": "expected a name after AS at the end",
  "sql.expectedNameAfterAsToken": "expected a name after AS before '{0}'",
  "sql.expectedNameAfterAsValue": "expected a name after AS before a value",
  "sql.expectedNameEnd": "expected a name at the end",
  "sql.expectedNameToken": "expected a name before '{0}'",
  "sql.expectedNameValue": "expected a name before a value",
  "sql.expectedPunctEnd": "expected '{0}' at the end",
  "sql.expectedPunctEndSchema": "{0}:{1}: expected '{2}' at the end",
  "sql.expectedPunctToken": "expected '{0}' before '{1}'",
  "sql.expectedPunctTokenSchema": "{0}:{1}: expected '{2}' before '{3}'",
  "sql.expectedPunctValue": "expected '{0}' before a value",
  "sql.expectedPunctValueSchema": "{0}:{1}: expected '{2}' before a value",
  "sql.expectedTableNameEnd": "expected a table's name at the end",
  "sql.expectedTableNameEndSchema":
    "{0}:{1}: expected a table's name at the end",
  "sql.expectedTableNameToken": "expected a table's name before '{0}'",
  "sql.expectedTableNameTokenSchema":
    "{0}:{1}: expected a table's name before '{2}'",
  "sql.expectedTableNameValue": "expected a table's name before a value",
  "sql.expectedTableNameValueSchema":
    "{0}:{1}: expected a table's name before a value",
  "sql.expectedValueEnd": "expected a value at the end",
  "sql.expectedValueToken": "expected a value before '{0}'",
  "sql.expectedValueValue": "expected a value before a value",
  "sql.expectedWordEnd": "expected {0} at the end",
  "sql.expectedWordEndSchema": "{0}:{1}: expected {2} at the end",
  "sql.expectedWordToken": "expected {0} before '{1}'",
  "sql.expectedWordTokenSchema": "{0}:{1}: expected {2} before '{3}'",
  "sql.expectedWordValue": "expected {0} before a value",
  "sql.expectedWordValueSchema": "{0}:{1}: expected {2} before a value",
  "sql.fromSubquery": "a subquery in FROM isn't checked in a sql template yet",
  "sql.functionValue":
    "{0}() of a value doesn't say its type; give it a column",
  "sql.inSubquery": "a subquery in IN isn't checked in a sql template yet",
  "sql.insertFewer": "the insert names {0} columns and gives {1} values",
  "sql.insertLeavesOut":
    "the insert leaves out {0}.{1}, which is NOT NULL with no default",
  "sql.insertMore": "the insert names {0} columns and gives more values",
  "sql.insertTwice": "the insert names the column '{0}' twice",
  "sql.isNullValue":
    "IS NULL on a value is known before the query runs; test the value in Fish",
  "sql.joinUsing":
    "JOIN ... USING isn't checked in a sql template yet; write ON",
  "sql.nameColumn":
    "name this column with AS, as in 'count(*) AS total': Postgres and SQLite name it differently",
  "sql.negateNumber": "'-' takes a number, not {0}",
  "sql.negateValue":
    "negate the value in Fish; '-' on a value doesn't say its type",
  "sql.noColumnIn": "the table '{0}' has no column '{1}'; it has {2}",
  "sql.noColumnInTables": "there's no column '{0}' in {1}",
  "sql.noColumnNoTable": "there's no column '{0}': the query reads no table",
  "sql.noColumns": "the table '{0}' has no columns",
  "sql.noColumnsSchema": "{0}:{1}: the table '{2}' has no columns",
  "sql.noTable": "there's no table '{0}' in the schema; it has {1}",
  "sql.noTableCalled": "the query reads no table called '{0}'",
  "sql.noTableNone": "there's no table '{0}' in the schema; it has none",
  "sql.notNullGivenNull": "{0} is NOT NULL, so it can't be given NULL",
  "sql.notSql": "'{0}' isn't SQL a sql template checks",
  "sql.notSqlSchema": "{0}:{1}: '{2}' isn't SQL a sql template checks",
  "sql.nullCompare":
    "{0} with NULL is never true; write IS NULL or IS NOT NULL",
  "sql.oneStatementEnd":
    "a sql template is one SELECT, INSERT, UPDATE or DELETE statement at the end",
  "sql.oneStatementToken":
    "a sql template is one SELECT, INSERT, UPDATE or DELETE statement before '{0}'",
  "sql.oneStatementValue":
    "a sql template is one SELECT, INSERT, UPDATE or DELETE statement before a value",
  "sql.oneValue": "{0}() takes one value",
  "sql.paramMarker":
    "'{0}' marks a parameter, and a sql template's values are its parameters: write the value as ${...}",
  "sql.paramMarkerSchema":
    "{0}:{1}: '{2}' marks a parameter, and a sql template's values are its parameters: write the value as ${...}",
  "sql.rightJoin":
    "{0} JOIN isn't checked in a sql template yet; write it as a LEFT JOIN",
  "sql.selectedValue":
    "a value selected back has no column type; select a column or give the value to one",
  "sql.starNoTables":
    "'*' selects the columns of the tables FROM reads, and this query reads none",
  "sql.subquery": "a subquery isn't checked in a sql template yet",
  "sql.tableTwice": "the table '{0}' is created twice",
  "sql.tableTwiceSchema": "{0}:{1}: the table '{2}' is created twice",
  "sql.takesColumnValue": "{0}() takes a column's value, not {1}",
  "sql.takesCondition": "{0} takes a condition, not {1}",
  "sql.takesInteger": "{0} takes an integer, not {1}",
  "sql.takesNumbers": "'{0}' takes numbers, not {1}",
  "sql.takesText": "{0} takes text, not {1}",
  "sql.twoValues":
    "this value is compared with another value with {0}, so neither says its type; compare one with a column",
  "sql.typeBlob": "a blob",
  "sql.typeCondition": "a condition",
  "sql.typeInteger": "an integer",
  "sql.typeNull": "NULL",
  "sql.typeReal": "a real",
  "sql.typeText": "text",
  "sql.unchecked": "{0} isn't checked in a sql template yet",
  "sql.unclosedComment": "this comment isn't closed",
  "sql.unclosedCommentSchema": "{0}:{1}: this comment isn't closed",
  "sql.unclosedName": "this quoted name isn't closed",
  "sql.unclosedNameSchema": "{0}:{1}: this quoted name isn't closed",
  "sql.unclosedString":
    "this string isn't closed before the template's next value; a value goes in as ${...}, not inside quotes",
  "sql.unclosedStringSchema":
    "{0}:{1}: this string isn't closed before the template's next value; a value goes in as ${...}, not inside quotes",
  "sql.unexpectedEnd": "unexpected end; a sql template is one statement",
  "sql.unexpectedToken": "unexpected '{0}'; a sql template is one statement",
  "sql.unexpectedValue": "unexpected a value; a sql template is one statement",
  "sql.unknownFunction":
    "{0}() isn't a function a sql template checks; it knows count, min, max, lower, upper, length, abs and coalesce",
  "sql.untypedColumn":
    "the column '{0}' has no type; give it INTEGER, REAL, TEXT or BLOB",
  "sql.untypedColumnSchema":
    "{0}:{1}: the column '{2}' has no type; give it INTEGER, REAL, TEXT or BLOB",
  "sql.untypedValue":
    "the query doesn't say what this value's type is; compare it with a column, or insert or set it into one",
  "sql.whyCoalesce": "in coalesce() with {0}",
  "sql.whyComparedWith": "compared with {0}",
  "sql.whyCount": "the {0} count",
  "sql.whyFor": "for {0}",
  "sql.whyWith": "with '{0}'",
  "sql.unplanned":
    "Postgres couldn't plan this query against the database: {0}",
  "sql.fullScan":
    "this query reads every row of '{0}'; add a WHERE or a LIMIT if it shouldn't",
  "sql.filterScan":
    "this query reads every row of '{0}' to filter on {1}, and no index starts with the filtered columns",
  "sql.filterScanIndex":
    "this query reads every row of '{0}' to filter on {1}, and no index starts with {2}; an index such as CREATE INDEX ON {0} ({3}) would let Postgres find the rows instead",
  "macros.actorBorrow":
    "an '@actor' method takes its arguments owned, not as a '{0}': they go with the call to the actor's task, which a borrow can't reach",
  "macros.actorMember":
    "an '@actor' class holds fields, a constructor and methods it runs on its task; static members, accessors, and generic, generator, throwing or overloaded methods aren't supported in one yet",
  "macros.actorParam":
    "an '@actor' method's parameters are plain names, as in 'amount: i64': each call's arguments are sent to the actor's task",
  "macros.actorReturnType":
    "write what '{0}' gives, as in '{0}(): i64': its callers await it as a 'Promise' of that type",
  "macros.actorShape":
    "an '@actor' class is a named class without type parameters, a base class or interfaces yet: callers reach it only through its handle, whose methods give promises",
  "macros.actorTarget":
    "'@actor' takes no arguments and applies to a class, whose calls it runs one at a time on a task of its own",
  "macros.argumentDependsOnExpansion":
    "this argument uses '{0}', which a macro makes or changes; a macro can't depend on an expansion",
  "macros.argumentDependsOnExpansionVia":
    "this argument uses '{0}' through '{1}', which a macro makes or changes; a macro can't depend on an expansion",
  "macros.argumentMisfit":
    "this argument is a '{0}', but the macro takes a '{1}' here",
  "macros.argumentOne":
    "the macro '{0}' takes 1 argument after what it is applied to, but this gives {1}",
  "macros.argumentOneIndex":
    "the macro '{0}' takes 1 argument after what it is applied to, but this gives {1}; a macro taking an index applies to a member or a parameter",
  "macros.argumentRange":
    "the macro '{0}' takes {1} to {2} arguments after what it is applied to, but this gives {3}",
  "macros.argumentRangeIndex":
    "the macro '{0}' takes {1} to {2} arguments after what it is applied to, but this gives {3}; a macro taking an index applies to a member or a parameter",
  "macros.argumentRangeOne":
    "the macro '{0}' takes 0 to 1 argument after what it is applied to, but this gives {1}",
  "macros.argumentRangeOneIndex":
    "the macro '{0}' takes 0 to 1 argument after what it is applied to, but this gives {1}; a macro taking an index applies to a member or a parameter",
  "macros.arguments":
    "the macro '{0}' takes {1} arguments after what it is applied to, but this gives {2}",
  "macros.argumentsIndex":
    "the macro '{0}' takes {1} arguments after what it is applied to, but this gives {2}; a macro taking an index applies to a member or a parameter",
  "macros.binaryMisplaced":
    "'@binary' sets a field's byte order and length prefixes in a class with '@derive(Binary)'",
  "macros.cAbstract":
    "a '@c' struct can't be abstract: C makes and reads its values",
  "macros.cExtends":
    "a '@c' struct can't extend a class: C structs have no bases; hold the other struct in a field",
  "macros.cGeneric":
    "a '@c' struct can't be generic: C structs have no type parameters; declare one for each type",
  "macros.cTarget": "'@c' applies to a class, which it lays out as a C struct",
  "macros.codecGeneric":
    "'derive({0})' can't write a generic class's codec yet; derive it on a class for each type",
  "macros.codecUnnamed":
    "'derive({0})' needs a named class, which its decoders make",
  "macros.componentExportArgs":
    "'@component.export' takes no arguments: the component's own package exports the interfaces its class implements",
  "macros.componentExportTarget":
    "'@component.export' marks a class implementing the interfaces a component exports",
  "macros.componentImportTarget":
    "'@component.import' marks an interface, as in '@component.import declare interface Host { ... }'",
  "macros.decoratorName":
    "a decorator names a macro, as in '@name' or '@name(args)'",
  "macros.defaultAbstract":
    "'derive(Default)' makes the class, and an abstract class is never made",
  "macros.defaultGeneric":
    "'derive(Default)' can't make a generic class's default yet, since its statics can't name its type parameters; write 'static default()' on a class for each type",
  "macros.defaultNotProperty":
    "'derive(Default)' gives each parameter property its type's default, and '{0}' isn't one; write 'static default()' yourself",
  "macros.defaultNotPropertyParameter":
    "'derive(Default)' gives each parameter property its type's default, and this parameter isn't one; write 'static default()' yourself",
  "macros.defaultType":
    "'derive(Default)' needs the type of '{0}' written to know its default",
  "macros.defaultTypeField":
    "'derive(Default)' needs the type of this field written to know its default",
  "macros.defaultTypeParameter":
    "'derive(Default)' needs the type of this parameter written to know its default",
  "macros.defaultUnnamed":
    "'derive(Default)' needs a named class, which its 'default()' makes",
  "macros.dependsOnExpansion":
    "the macro '{0}' uses '{1}', which a macro makes or changes; a macro can't depend on an expansion",
  "macros.dependsOnExpansionVia":
    "the macro '{0}' uses '{1}' through '{2}', which a macro makes or changes; a macro can't depend on an expansion",
  "macros.deriveCodecEnum":
    "'derive({0})' applies to a class; an enum has no wire form yet",
  "macros.deriveCopyEnum":
    "'derive(Copy)' applies to a class; an enum holding values moves for now",
  "macros.deriveDefaultEnum":
    "'derive(Default)' applies to a class; an enum has no default member yet",
  "macros.deriveNames": "'derive' names what to derive, as in '@derive(Eq)'",
  "macros.deriveTarget": "'derive' applies to a class or an enum",
  "macros.deriveUnknown":
    "'derive' knows 'Eq', 'Ord', 'Hash', 'Json', 'Binary', 'MessagePack', 'Cbor', 'Copy' and 'Default' so far; '{0}' isn't one it can derive yet",
  "macros.deriveUnknownForm":
    "'derive' knows 'Eq', 'Ord', 'Hash', 'Json', 'Binary', 'MessagePack', 'Cbor', 'Copy' and 'Default' so far; 'this' isn't one it can derive yet",
  "macros.durableTarget":
    "'@durable' marks an async function, whose awaits it records",
  "macros.eqCollection":
    "'derive(Eq)' can't compare a class extending '{0}': a {0} isn't compared by value; write the class's 'equals', comparing its entries",
  "macros.forgedHints":
    "the macro '{0}' gave a function the hint '{1}', which no decorator asks for; leave 'hints' as it was given",
  "macros.forgedJs":
    "the macro '{0}' gave a declaration with '{1}', which only an npm package's own declarations have; import the package's function and call it",
  "macros.forgedName":
    "the macro '{0}' gave the name '{1}', which no program can write; 'ident' makes a name as written in the program",
  "macros.gaveNoClass":
    "a macro gave no '{0}' back, so the decorators still to apply to its members have nowhere to go",
  "macros.gaveNoFunction":
    "a macro gave no '{0}' back, so the decorators still to apply to its parameters have nowhere to go",
  "macros.generatedHere": "this code was generated by '{0}', applied here",
  "macros.genericParams":
    "a macro's parameters can't be object types or interfaces yet, which make it generic; use a class",
  "macros.givesKind":
    "the macro '{0}' gave a '{1}', but a macro gives declarations that can stand at the top level",
  "macros.givesNothing":
    "the macro '{0}' gave nothing, but a macro gives declarations that can stand at the top level",
  "macros.givesType":
    "a macro gives the declarations it makes, as an 'Ast' or an 'Ast[]', not '{0}'",
  "macros.hashWithoutEq":
    "'derive(Hash)' needs 'Eq' beside it, as in '@derive(Hash, Eq)', so values hashed alike compare alike",
  "macros.memberGaveNone":
    "a macro on a member gives the class back, changed as it likes, but '{0}' gave none",
  "macros.memberParamDecorators":
    "decorators on method and constructor parameters aren't supported yet; decorate the method, or a top-level function's parameter",
  "macros.memberParams":
    "a macro on a member takes the class and the member's index, as in 'macro function log(input: Ast, member: i64): Ast'",
  "macros.notMacro":
    "'{0}' isn't a macro; a decorator applies a 'macro function {0}(input: Ast): Ast'",
  "macros.notMacroHint": "'{0}' isn't a macro{1}",
  "macros.parameterGaveNone":
    "a macro on a parameter gives the function back, changed as it likes, but '{0}' gave none",
  "macros.parameterParams":
    "a macro on a parameter takes the function and the parameter's index, as in 'macro function check(input: Ast, param: i64): Ast'",
  "macros.parameterType":
    "a macro's parameter takes the declaration it is applied to, so its type is 'Ast' or 'AstStmt'",
  "macros.tooDeep":
    "macros gave declarations using macros {0} rounds deep; does a macro give back what it was applied to, with its decorator?",
  "macros.tookAway":
    "a macro took away what these decorators were waiting to apply to",
  "macros.methodParamGaveNone":
    "a macro on a method's parameter gives the class back, changed as it likes, but '{0}' gave none",
  "decorators.notCallable":
    "'{0}' isn't a callable decorator function; a TC39 decorator is a plain '(value, context) => ...' function or a factory returning one",
  "decorators.dynamic":
    "a decorator expression must resolve to a compile-time function or macro; dynamic runtime decorator expressions aren't supported",
  "decorators.target":
    "'{0}' is a TC39 decorator function, which applies to classes, methods, getters, setters, and fields; use a 'macro function' to decorate other declarations",
  "decorators.memberTarget":
    "TC39 decorator '{0}' can't decorate a class '{1}'; apply it to a method, getter, setter, or field",
  "decorators.noBody":
    "TC39 decorator '{0}' needs a method body to wrap; abstract or overload signatures can't be decorated",
  "decorators.factoryArgs":
    "decorator factory '{0}' expects at least {1} argument(s), got {2}",
  "decorators.factoryReturn":
    "decorator factory '{0}' must return a decorator function '(value, context) => ...'",
  "decorators.signature":
    "TC39 decorator '{0}' requires {1} parameters, but a standard decorator receives at most 2: '(value, context)'",
  "decorators.reflection":
    "TC39 decorator uses '{0}', which requires runtime reflection; Fish runs decorators at compile time without runtime reflection",
  "decorators.methodReturn":
    "method decorator '{0}' must return a wrapper function, the original value, or undefined",
  "decorators.fieldReturn":
    "field decorator '{0}' must return an initializer function '(initialValue) => ...' or undefined",
  "decorators.classReturn":
    "class decorator '{0}' must return a class extending the decorated class, the original class, or undefined",
  "quote.count":
    "a quote holds one expression, statement or declaration, not {0}",
  "quote.fieldHolds": "internal error: an Ast field of type '{0}' holds a {1}",
  "quote.fieldType": "internal error: an Ast field of type '{0}'",
  "quote.importMeta":
    "'import.meta' in a quote isn't supported yet: whether it names the macro's file or the file using the macro isn't decided",
  "quote.integerRange":
    "an Ast holds an integer as an 'i64', which can't hold {0}",
  "quote.noMember":
    "internal error: a quoted node fits no member of its Ast type",
  "quote.spliceName":
    "a splice in a quote stands for an expression, a statement or a type; splicing a name isn't supported yet",
  "quote.spliceReserved":
    "'{0}' is the name a quote's splices are parsed under, so a quote can't use it",
  "quote.template": "a quote is followed by a template literal",
  "quote.unparsed": "this quote's text doesn't parse: {0}",
  "tests.caseHoles":
    "each case of a parameterized test is written out in its table, with no holes",
  "tests.caseSpread":
    "each case of a parameterized test is written out in its table, not spread into it",
  "tests.caseValue":
    "this case gives 1 value but the test takes {0}; give each parameter a value, or a default",
  "tests.caseValues":
    "this case gives {0} values but the test takes {1}; give each parameter a value, or a default",
  "tests.caseValuesWritten":
    "a case's values are written out, with no holes or spreads",
  "tests.eachShape":
    "a parameterized test is written as 'test.each([...cases])(\"name\", (a, b) => { ... })' at the top level of a file, its cases an array literal and its name a string literal, with '{ timeout: <ms> }' after the body for a limit of its own",
  "tests.groupHolds":
    "a group holds only tests, hooks and other groups; set up what its tests share in a 'beforeEach' hook",
  "tests.groupNameLine":
    "a group's name is one line, so it can't hold a line break",
  "tests.groupShape":
    "a group is written as 'describe(\"name\", () => { ... })' at the top level of a test file or inside another group, its name a string literal and its body a block that isn't async",
  "tests.hookShape":
    "a hook is written as 'beforeEach(() => { ... })' at the top level of a test file, its one argument an arrow or a function taking nothing; 'beforeAll', 'afterEach' and 'afterAll' are written the same way",
  "tests.literalNames":
    "a parameterized test's name can show only literal values, such as numbers, strings, and arrays and objects of them; '%#' shows the case's index",
  "tests.nameLine": "a test's name is one line, so it can't hold a line break",
  "tests.options":
    "a test's options are '{ timeout: <ms>, leaks: false, release: true }', any combination: its limit in milliseconds as a whole number above 0, whether its end is checked for leaks, and whether it must build in release mode",
  "tests.propertyNested":
    "a property's parameter can't be a type nested this deeply yet; properties take numbers, booleans, strings, arrays, tuples, object types, unions of those and of literals, and aliases naming them",
  "tests.propertyObject":
    "a property's parameter can't be an object type with methods, optional or computed members yet; properties take numbers, booleans, strings, arrays, tuples, object types, unions of those and of literals, and aliases naming them",
  "tests.propertyRecursive":
    "a property's parameter can't be the recursive type '{0}' yet; properties take numbers, booleans, strings, arrays, tuples, object types, unions of those and of literals, and aliases naming them",
  "tests.propertyShape":
    "a property is written as 'property(\"name\", (x: T, ...) => { ... })' at the top level of a file, its name a string literal and each parameter a name with its type written, with '{ timeout: <ms> }' after the body for a limit of its own",
  "tests.propertyTuple":
    "a property's parameter can't be a tuple with optional or rest elements yet; properties take numbers, booleans, strings, arrays, tuples, object types, unions of those and of literals, and aliases naming them",
  "tests.propertyType":
    "a property's parameter can't be a '{0}' yet; properties take numbers, booleans, strings, arrays, tuples, object types, unions of those and of literals, and aliases naming them",
  "tests.restParameter":
    "a parameterized test's parameter can't be a rest parameter; name each value its cases give",
  "tests.sameCaseName":
    "two cases of this test are both named '{0}'; put a placeholder such as '%s' or '%#' in the name so each case has a name of its own",
  "tests.sameName":
    "there is already a test named '{0}' in '{1}'; give each test a name of its own",
  "tests.expectErrorCode":
    "a '// fish-expect-error' comment names the code of the error the line after it expects, like '// fish-expect-error E0101', not '{0}'",
  "tests.expectErrorGone":
    "the error {0} this '// fish-expect-error' comment expects on the line after it doesn't happen; remove the comment, or the line, if the error was fixed",
  "tests.expectErrorOther":
    "the line after this '// fish-expect-error' comment expects {0}, but the program's first error is {1}: {2}",
  "tests.shape":
    "a test is written as 'test(\"name\", () => { ... })' at the top level of a file, its name a string literal, with '{ timeout: <ms> }' after the body for a limit of its own",
  "fuzz.async":
    "a fuzz target can't be async; libFuzzer runs each input synchronously",
  "fuzz.nameLine":
    "a fuzz target's name is one line, so it can't hold a line break",
  "fuzz.parameter":
    "a fuzz target's parameter must be 'u8[]', 'Uint8Array', or a 'Ref' to one",
  "fuzz.sameName":
    "there is already a fuzz target named '{0}' in '{1}'; give each fuzz target a name of its own",
  "fuzz.shape":
    "a fuzz target is written as 'fuzz(\"name\", (data) => { ... })' at the top level of a file, its name a string literal and its body taking one 'u8[]' parameter",
  "benches.async":
    "a benchmark can't be async; its body runs synchronously, many times over",
  "benches.nameLine":
    "a benchmark's name is one line, so it can't hold a line break",
  "benches.sameName":
    "there is already a benchmark named '{0}' in '{1}'; give each benchmark a name of its own",
  "benches.shape":
    "a benchmark is written as 'bench(\"name\", () => { ... })' at the top level of a file, its name a string literal and its body taking no parameters",
  "matchers.closeToDigits":
    "'toBeCloseTo' takes its digits as a whole number literal from 0 to 15",
  "matchers.inlineSnapshotNot":
    "'toMatchInlineSnapshot' can't follow '.not': a snapshot is the value as it is",
  "matchers.snapshotNot":
    "'toMatchSnapshot' can't follow '.not': a snapshot is the value as it is",
  "matchers.spread": "'{0}' takes its arguments written out, not spread",
  "matchers.takesCloseTo":
    "'{0}' takes the number to be close to and, optionally, how many digits after the point must match",
  "matchers.takesCount": "'{0}' takes the number of calls to expect",
  "matchers.takesElement": "'{0}' takes the element or the text to find",
  "matchers.takesInlineSnapshot":
    "'{0}' takes nothing, or an expected snapshot string",
  "matchers.takesLength": "'{0}' takes the length to have",
  "matchers.takesNothing": "'{0}' takes nothing",
  "matchers.takesPattern": "'{0}' takes a regex literal or the text to find",
  "matchers.takesThrow":
    "'{0}' takes nothing, or a string or regex literal the error's message must match",
  "matchers.takesValue": "'{0}' takes the value to compare with",
  "matchers.throwArgument":
    "'toThrow' takes a string or regex literal the error's message must match",
  "warnings.blocking":
    "'{0}' blocks the thread this async function runs on; call it inside 'spawnBlocking(() => ...)' to run it on the blocking pool",
  "warnings.blockingThrough":
    "'{0}' blocks the thread this async function runs on, by calling '{1}' ({2}); call it inside 'spawnBlocking(() => ...)' to run it on the blocking pool",
  "warnings.deprecated": "'{0}' is deprecated",
  "warnings.deprecatedHere": "'{0}' is marked deprecated here",
  "warnings.deprecatedNote": "'{0}' is deprecated: {1}",
  "warnings.loopOverQuery": "the loop goes over the results of this query",
  "warnings.queryInLoop":
    "a database query inside a loop over query results runs once per row, an N+1 query; fetch the rows together with a join or one query with 'IN (...)', or batch the lookups with a DataLoader",
  "warnings.unreachableAfterCall":
    "unreachable code after a call that never returns",
  "warnings.unreachableAfterIf":
    "unreachable code after an 'if' whose branches all leave",
  "warnings.unreachableAfterJump": "unreachable code after '{0}'",
  "warnings.unreachableAfterLoop":
    "unreachable code after a loop nothing breaks out of",
  "warnings.unreachableAfterSwitch":
    "unreachable code after a 'switch' whose cases all leave",
  "warnings.unreachableAfterTry":
    "unreachable code after a 'try' every path of which leaves",
  "warnings.unreachableArm":
    "unreachable match arm; earlier arms already cover every value it matches",
  "warnings.unstopped":
    "once '{0}' stops waiting for a function it was given, JavaScript lets that function run to its end, where a native build stops it at its next 'await'; if what it does later mustn't happen, have it check a flag after each 'await', or await them one at a time",
  "warnings.unusedParameter":
    "unused parameter '{0}'; if it's intentional, name it '_{0}'",
  "warnings.unusedVariable":
    "unused variable '{0}'; if it's intentional, name it '_{0}'",
  "warnings.regexNested":
    "this regex nests a repeat inside a repeat that can match the same text, as '(a+)+' does, so a failing match can backtrack exponentially; match each character one way",
  "warnings.regexOverlap":
    "this regex has quantifiers whose characters overlap, as '(\\w|\\d)+' or '\\d+\\d+' do, so a failing match can backtrack through every way of splitting the text; match each character one way",
  "warnings.deadStore":
    "the value assigned to '{0}' here is overwritten before anything reads it; remove the assignment",
  "warnings.deepCopy":
    "'{0}' deep-copies '{1}' read through a reference; bind it as 'Ref<{1}>' to borrow, or write '.clone()' if a copy is intended",
  "warnings.intDivision":
    "integer division drops the fractional part before {0}; convert to 'f64' before dividing, as in '(a as f64) / (b as f64)'",
  "warnings.sequentialPromise":
    "promise '{0}' is awaited only after other async work, so it runs sequentially in Fish; wrap them in 'Promise.all([...])' or start it with 'spawn(...)'",
  "warnings.lostCopy":
    "'{0}' is a copy of the value in the Map, and its changes are lost; change the value in place, as 'm.get(key)!.field = value' does, or put it back with 'set'",
  "warnings.staleCopy":
    "a closure that runs after this change reads the copy of '{0}' it took when it was made; keep '{0}' in a 'shared' value both use, as 'shared({ {0}: new {1}({0}) })', or write 'move' before the closure if it is to keep the value it had",
  "warnings.staleCopyTaken": "the closure takes its copy of '{0}' here",
  "warnings.couldBeConst":
    "'{0}' is never reassigned or changed; declare it with 'const'",
  "warnings.unusedDeclaration":
    "{0} '{1}' is never used; remove it, export it, or name it '_{1}'",
  "warnings.unusedPrivateField": "private field '{0}' is never read; remove it",
  "warnings.unusedPrivateMethod":
    "private method '{0}' is never used; remove it",
  "warnings.cancelHazard":
    "cancelling at this await leaves '{0}' with what was written to it before and not what is written after; make both changes on one side of the await, or undo the first with a 'using' guard",
  "warnings.shadows":
    "'{0}' shadows a binding of the same name from an outer scope; rename one of them",
  "warnings.shadowedHere": "the outer '{0}' is declared here",
  "warnings.suppressesNothing":
    "this suppression names nothing to turn off; name a warning, as in 'unused'",
  "warnings.suppressionUnused":
    "nothing here gives '{0}', so this doesn't need to turn it off; remove it",
  "warnings.suppressionUnknown":
    "'{0}' names no warning or lint rule; the warnings are {1}",
  "warnings.unstable":
    "'{0}' is unstable; to use it, enable its feature in fish.toml with unstable = [\"{1}\"] under [package]",
  "warnings.unstableNote":
    "'{0}' is unstable: {1}; to use it, enable its feature in fish.toml with unstable = [\"{2}\"] under [package]",
  "warnings.unstableHere": "'{0}' is marked unstable here",
  "warnings.throwsUnused":
    "'{0}' declares that it throws, but nothing in it can throw; remove the 'throws' clause",
  "warnings.throwsUnusedDoc":
    "'{0}' declares that it throws, but nothing in it can throw; remove the '@throws' tag",
  "warnings.throwsUnusedClosure":
    "this closure declares that it throws, but nothing in it can throw; remove the 'throws' clause",
  "warnings.throwsUnusedClosureDoc":
    "this closure declares that it throws, but nothing in it can throw; remove the '@throws' tag",
  "warnings.mustUseResult":
    "the result of '{0}' is dropped, but '@mustUse' says to use it; use it, or write 'void' before the call to drop it on purpose",
  "warnings.mustUseResultNote":
    "the result of '{0}' is dropped, but '@mustUse' says to use it: {1}; use it, or write 'void' before the call to drop it on purpose",
  "warnings.mustUseNew":
    "this new '{0}' is dropped, but '@mustUse' says to use it; use it, or write 'void' before the call to drop it on purpose",
  "warnings.mustUseNewNote":
    "this new '{0}' is dropped, but '@mustUse' says to use it: {1}; use it, or write 'void' before the call to drop it on purpose",
  "warnings.mustUseGiven":
    "the '{0}' '{1}' gives is dropped, but '@mustUse' says to use it; use it, or write 'void' before the call to drop it on purpose",
  "warnings.mustUseGivenNote":
    "the '{0}' '{1}' gives is dropped, but '@mustUse' says to use it: {2}; use it, or write 'void' before the call to drop it on purpose",
  "warnings.rustBorrow":
    "'&{0}' is an intersection of one type, so this parameter takes '{0}' owned; to borrow it, write 'Ref<{0}>', or 'Mut<{0}>' for Rust's '&mut'",
  "warnings.externalDate":
    "new Date() panics on invalid text from outside the program; parse it with Date.parse() and check for null",
  "warnings.externalDateFrom": "the text came from outside here",
  "topology.both":
    "service '{0}' is linked into this binary or reached at its 'url', not both; remove one of the two",
  "topology.key": "a service's table takes 'url' or 'linked', not '{0}'",
  "topology.linkedForm": "'linked' is true or false",
  "topology.neither":
    "service '{0}' says neither where it is reached nor that it is linked; give 'url = \"http://...\"' or 'linked = true'",
  "topology.table":
    "'[{0}]' isn't a table a topology file has; name each service as '[services.<name>]', with 'url = \"http://...\"' or 'linked = true'",
  "topology.unreadable":
    "the topology file FISH_TOPOLOGY names, '{0}', isn't one that can be read; give the path of a topology file, or unset it to use topology.toml",
  "topology.urlForm":
    "'url' is the base URL the service is reached at, a string such as \"http://users:8080\"",
  "routeclient.baseUrl":
    "'client<typeof {0}>' takes the base URL its requests go to, as in 'client<typeof {0}>(\"http://localhost:3000\")'",
  "routeclient.notService":
    "'client<typeof {0}>()' makes a client of a service, a top-level function taking nothing that declares a router as 'new Router()' and returns it; '{0}' isn't one, so give it one, or pass a base URL to make a client of a router declared in this function",
  "routeclient.serviceArgs":
    "'client<typeof {0}>()' takes no arguments: the topology file says whether '{0}' is linked into this binary or reached at a URL",
  "routeclient.neverRuns":
    "this route never runs: the route for '{0}' is tried first and takes every request it would; add the more specific route first",
  "routeclient.notRouter":
    "'client<typeof {0}>' makes a client of a router declared in this function, as 'new Router()', from the routes added to it before; '{0}' isn't one",
  "routeclient.orderDecides":
    "this route and the route for '{0}' tried before it both take some requests, and neither takes every request of the other, so only their order decides which runs; change a path so one takes all of the other's requests and add that one last, or so they share none",
  "routeclient.takingItsRequests": "the route taking its requests",
  "routeclient.triedFirst": "the route tried first",
  "taint.html":
    "request data reaches 'Html.raw' unescaped, where it can add markup and scripts to the page; escape it with std:xml's 'escapeXml' or write it in JSX, which escapes it, or wrap a value the program has checked in 'trusted(value, reason)'",
  "taint.shell":
    "request data reaches a shell command, where it can run commands of its own; pass it as an argument of 'execFileSync(file, args)', which runs no shell, or wrap a value the program has checked in 'trusted(value, reason)'",
  "taint.source": "the request data comes from here",
  "taint.sql":
    "request data reaches the text of an SQL query, where it can change what the query does; pass it as a bound parameter instead, '?' or '$1' with the value in the parameters, or wrap a value the program has checked in 'trusted(value, reason)'",
  "ct.branch":
    "'@constantTime' function '{0}' cannot branch on a secret value; use 'ctSelect' or bitwise masking instead",
  "ct.ternary":
    "'@constantTime' function '{0}' cannot choose with '?:' on a secret condition; use 'ctSelect' instead",
  "ct.loop":
    "'@constantTime' function '{0}' cannot loop on a secret condition; bound the loop by a public length or 'declassify' a public bound",
  "ct.switch":
    "'@constantTime' function '{0}' cannot switch on a secret value; use 'ctSelect' or bitwise masking instead",
  "ct.match":
    "'@constantTime' function '{0}' cannot match on a secret value; use 'ctSelect' or bitwise masking instead",
  "ct.shortCircuit":
    "'@constantTime' function '{0}' cannot short-circuit with '{1}' on a secret value; use bitwise '&' or '|' instead",
  "ct.index":
    "'@constantTime' function '{0}' cannot index memory with a secret offset; scan with a public index and 'ctSelect' instead",
  "ct.division":
    "'@constantTime' function '{0}' cannot perform variable-time '{1}' on a secret value",
  "ct.call":
    "'@constantTime' function '{0}' cannot pass a secret value to '{1}', which is not marked '@constantTime'",
  "ct.closure":
    "'@constantTime' function '{0}' cannot capture a secret value in a closure that is not marked '@constantTime'",
  "ct.selectType":
    "'@constantTime' function '{0}' cannot use 'ctSelect' with a secret condition on '{1}', which has no branchless lowering; use scalar integers, booleans, or integer SIMD vectors",
  "ss.async":
    "'@signalSafe' function '{0}' cannot be async or a generator, or use '{1}'",
  "ss.budget":
    "'@signalSafe' function '{0}' cannot also use '@budget' (allocation budgets touch non-reentrant thread-local state)",
  "ss.alloc":
    "'@signalSafe' function '{0}' cannot allocate on the heap here ({1}); use stack-allocated primitives or 'FixedArray' instead",
  "ss.drop":
    "'@signalSafe' function '{0}' cannot own or drop '{1}' (type '{2}'), whose drop frees heap memory or acquires a lock",
  "ss.dropValue":
    "'@signalSafe' function '{0}' cannot drop a temporary value of type '{1}', whose drop frees heap memory or acquires a lock",
  "ss.lock":
    "'@signalSafe' function '{0}' cannot use '{1}' (locks, channels, and task spawning are not async-signal-safe)",
  "ss.exception":
    "'@signalSafe' function '{0}' cannot use '{1}' (exception handling unwinds and allocates)",
  "ss.closure":
    "'@signalSafe' function '{0}' cannot create or call a closure or dynamic function value",
  "ss.callee":
    "'@signalSafe' function '{0}' cannot call '{1}', which is not marked '@signalSafe' (call chain: {2})",
  "ss.foreign":
    "'@signalSafe' function '{0}' cannot call foreign function '{1}', which is not on the POSIX async-signal-safe allowlist or marked '@signalSafe declare function' (call chain: {2})",
  "ss.builtin":
    "'@signalSafe' function '{0}' cannot call '{1}', which is not async-signal-safe",
  "ss.panic":
    "'@signalSafe' function '{0}' may panic here ({1}); panics allocate, lock stderr, and unwind",
  "ss.lazy":
    "'@signalSafe' function '{0}' cannot read lazy or runtime-initialized const '{1}'",
  "gpu.noKernels": "no '@kernel' functions found to compile for GPU",
  "gpu.async":
    "'@kernel' function '{0}' cannot be async or a generator, or use '{1}'",
  "gpu.exception":
    "'@kernel' function '{0}' cannot throw or catch exceptions ('{1}')",
  "gpu.topLevel":
    "'@kernel' function '{0}' must be a top-level function, not a method or closure",
  "gpu.generic":
    "'@kernel' function '{0}' cannot have generic type parameters",
  "gpu.main": "'@kernel' cannot mark 'main'",
  "gpu.returnType":
    "'@kernel' function '{0}' must return 'void', not '{1}'",
  "gpu.paramType":
    "'@kernel' function '{0}' parameter '{1}' has unsupported GPU type '{2}'; use a scalar number/boolean or 'GpuBuffer<Scalar>'",
  "gpu.string":
    "'@kernel' function '{0}' cannot use strings or template literals on the GPU",
  "gpu.heapAlloc":
    "'@kernel' function '{0}' cannot allocate on the heap ({1})",
  "gpu.heapType":
    "'@kernel' function '{0}' local '{1}' has unsupported GPU type '{2}'; use scalar numbers/booleans or 'GpuBuffer<Scalar>'",
  "gpu.closure":
    "'@kernel' function '{0}' cannot create or call closures or dynamic function values",
  "gpu.syscall":
    "'@kernel' function '{0}' cannot perform syscalls or host I/O ('{1}')",
  "gpu.hostCall":
    "'@kernel' function '{0}' cannot call host function '{1}'",
  "gpu.recursion":
    "'@kernel' function '{0}' cannot use recursion (cycle through '{1}')",
  "gpu.global":
    "'@kernel' function '{0}' cannot access module-level or global variable '{1}'",
  "gpu.kernelCall":
    "'@kernel' function '{0}' cannot call another '@kernel' function '{1}'",
  "gpu.unsupported":
    "'@kernel' function '{0}' uses '{1}', which is not supported in GPU kernels",
  "effects.noallocDirect":
    "'@noalloc' function '{0}' allocates on the heap here ({1})",
  "effects.noallocTransitive":
    "'@noalloc' function '{0}' calls '{1}', which allocates on the heap ({2}; call chain: {3})",
  "effects.noallocIndirect":
    "'@noalloc' function '{0}' makes an indirect call through a dynamic function value that may allocate on the heap",
  "effects.noallocIndirectTransitive":
    "'@noalloc' function '{0}' calls '{1}', which makes an indirect call through a dynamic function value that may allocate on the heap (call chain: {2})",
  "check.contractBoolean":
    "'@{0}' condition must be a boolean, not '{1}'",
  "expr.invariantArgs":
    "'invariant' takes one boolean expression, as in 'invariant(i >= 0)'",
  "expr.invariantBoolean":
    "'invariant' condition must be a boolean, not '{0}'",
  "expr.oldArgs":
    "'old' takes one expression, as in 'old(x)'",
  "expr.oldOutsideEnsures":
    "'old(...)' can only be used inside '@ensures(...)'",
  "expr.oldNonCopy":
    "'old(...)' requires a Copy type (such as an integer or boolean), not '{0}'",
  "contract.refuted":
    "contract '{0}' on '{1}' does not hold",
  "contract.refutedWithModel":
    "contract '{0}' on '{1}' does not hold (counterexample: {2})",
  "contract.overflowRefuted":
    "arithmetic '{0}' in '{1}' may overflow its integer range",
  "contract.overflowRefutedWithModel":
    "arithmetic '{0}' in '{1}' may overflow its integer range (counterexample: {2})",
  "contract.divZeroRefuted":
    "division or remainder in '{0}' may divide by zero or overflow",
  "contract.divZeroRefutedWithModel":
    "division or remainder in '{0}' may divide by zero or overflow (counterexample: {1})",
  "contract.boundsRefuted":
    "array index in '{0}' may be out of bounds",
  "contract.boundsRefutedWithModel":
    "array index in '{0}' may be out of bounds (counterexample: {1})",
  "contract.solverMissing":
    "SMT solver 'z3' was not found on PATH; contracts on '{0}' will be checked at runtime",
  "contract.unproved":
    "SMT solver could not prove contract '{0}' on '{1}' ({2}); falling back to runtime check",
  "contract.unsupported":
    "contract verification on '{0}' encountered an unsupported construct ({1}); falling back to runtime check",
  "nopanic.assertion":
    "'@noPanic' function '{0}' may panic here: this assertion can't be proven to hold",
  "nopanic.await":
    "'@noPanic' function '{0}' may panic here: awaiting this runs code that may panic; only a call of a '@noPanic' async function, or the promise one gave, may be awaited",
  "nopanic.bigintPower":
    "'@noPanic' function '{0}' may panic here: this power may pass a bigint's largest size; check that its base is between two bounds first",
  "nopanic.bigintShift":
    "'@noPanic' function '{0}' may panic here: this shift may pass a bigint's largest size; check that the value and the amount are each between two bounds first",
  "nopanic.byMinusOneDividing":
    "'@noPanic' function '{0}' may panic here: dividing may overflow {1}: its least value by -1; check that the divisor isn't -1 first",
  "nopanic.byMinusOneRemainder":
    "'@noPanic' function '{0}' may panic here: the remainder may overflow {1}: its least value by -1; check that the divisor isn't -1 first",
  "nopanic.byZeroDividing":
    "'@noPanic' function '{0}' may panic here: dividing may be by zero: the divisor may be {1}; check that it isn't 0 first",
  "nopanic.byZeroDividingRange":
    "'@noPanic' function '{0}' may panic here: dividing may be by zero: the divisor may be from {1} to {2}; check that it isn't 0 first",
  "nopanic.byZeroRemainder":
    "'@noPanic' function '{0}' may panic here: the remainder may be by zero: the divisor may be {1}; check that it isn't 0 first",
  "nopanic.byZeroRemainderRange":
    "'@noPanic' function '{0}' may panic here: the remainder may be by zero: the divisor may be from {1} to {2}; check that it isn't 0 first",
  "nopanic.callStd":
    "'@noPanic' function '{0}' may panic here: only '@noPanic' functions and std's integer 'wrapping', 'checked' and 'saturating' methods, 'Math.min' and 'Math.max' may be called in a '@noPanic' function",
  "nopanic.callUnknown":
    "'@noPanic' function '{0}' may panic here: only '@noPanic' functions and std operations that can't panic may be called in a '@noPanic' function",
  "nopanic.callee":
    "'@noPanic' function '{0}' may panic here: '{1}' isn't '@noPanic', so it may panic; mark it '@noPanic' to have it proven too",
  "nopanic.calleeArrow":
    "'@noPanic' function '{0}' may panic here: an arrow function can't be proven; write it as a function marked '@noPanic', as in '@noPanic function name() { ... }'",
  "nopanic.drop":
    "'@noPanic' function '{0}' may panic here: '{1}' may still hold a value here whose drop may panic, as a '[Symbol.dispose]' that can't be proven does; return it, hand it to a place that outlives the call, or take a parameter as a 'Ref' to it",
  "nopanic.dropCaught":
    "'@noPanic' function '{0}' may panic here: an error caught here is dropped, and its '[Symbol.dispose]' may panic; let the error pass, or catch one with nothing to dispose of",
  "nopanic.dropOld":
    "'@noPanic' function '{0}' may panic here: assigning here drops the old value, whose '[Symbol.dispose]' may panic; move the old value out first, or return the new one",
  "nopanic.dropValue":
    "'@noPanic' function '{0}' may panic here: this value is dropped here, and its '[Symbol.dispose]' may panic; keep it in a variable and return it, or lend a value the caller keeps",
  "nopanic.dynField":
    "'@noPanic' function '{0}' may panic here: '{1}' may be an accessor of the class this Dyn holds, whose code can't be proven",
  "nopanic.equals":
    "'@noPanic' function '{0}' may panic here: comparing these runs an 'equals' that can't be proven; compare their fields instead",
  "nopanic.exponent":
    "'@noPanic' function '{0}' may panic here: this power can't be proven in range: its exponent may be {1}",
  "nopanic.exponentRange":
    "'@noPanic' function '{0}' may panic here: this power can't be proven in range: its exponent may be from {1} to {2}",
  "nopanic.forOf":
    "'@noPanic' function '{0}' may panic here: a 'for...of' over this runs its iterator's code, which a '@noPanic' function can't prove",
  "nopanic.from":
    "'@noPanic' function '{0}' may panic here: raising this error wraps it with a 'from' that can't be proven; declare the error it raises in 'throws' instead",
  "nopanic.indexAtLeast":
    "'@noPanic' function '{0}' may panic here: the index may be {2}, outside a length of at least {1}; check it against '.length' first",
  "nopanic.indexAtLeastRange":
    "'@noPanic' function '{0}' may panic here: the index may be from {2} to {3}, outside a length of at least {1}; check it against '.length' first",
  "nopanic.indexFixed":
    "'@noPanic' function '{0}' may panic here: the index may be {2}, outside a length of {1}; check it against '.length' first",
  "nopanic.indexFixedRange":
    "'@noPanic' function '{0}' may panic here: the index may be from {2} to {3}, outside a length of {1}; check it against '.length' first",
  "nopanic.indexUnknown":
    "'@noPanic' function '{0}' may panic here: this index can't be proven inside what it reads",
  "nopanic.lazy":
    "'@noPanic' function '{0}' may panic here: reading '{1}' for the first time makes its value, which can't be proven; pass the value in as a parameter",
  "nopanic.startUp":
    "'@noPanic' function '{0}' may panic here: reading '{1}' before the start-up code makes it, or after the program's end drops it, panics; pass the value in as a parameter",
  "nopanic.dropped":
    "'@noPanic' function '{0}' may panic here: a disposer that runs as the program ends may read '{1}' once it is gone, which panics; pass the value in as a parameter",
  "nopanic.loop":
    "'@noPanic' function '{0}' may panic here: this loop's ranges didn't settle, so it can't be proven",
  "nopanic.methodByZero":
    "'@noPanic' function '{0}' may panic here: '{1}' panics on a divisor of zero, which the divisor may be; use 'checked{2}' or check it first",
  "nopanic.nonNull":
    "'@noPanic' function '{0}' may panic here: '!' panics when the value is undefined; check it with 'if (x !== undefined)' instead",
  "nopanic.overflowAdding":
    "'@noPanic' function '{0}' may panic here: adding may overflow {1}: its result may be {2}",
  "nopanic.overflowAddingRange":
    "'@noPanic' function '{0}' may panic here: adding may overflow {1}: its result may be from {2} to {3}",
  "nopanic.overflowDecrement":
    "'@noPanic' function '{0}' may panic here: subtracting 1 may overflow {1}: its result may be {2}",
  "nopanic.overflowDecrementRange":
    "'@noPanic' function '{0}' may panic here: subtracting 1 may overflow {1}: its result may be from {2} to {3}",
  "nopanic.overflowIncrement":
    "'@noPanic' function '{0}' may panic here: adding 1 may overflow {1}: its result may be {2}",
  "nopanic.overflowIncrementRange":
    "'@noPanic' function '{0}' may panic here: adding 1 may overflow {1}: its result may be from {2} to {3}",
  "nopanic.overflowMultiplying":
    "'@noPanic' function '{0}' may panic here: multiplying may overflow {1}: its result may be {2}",
  "nopanic.overflowMultiplyingRange":
    "'@noPanic' function '{0}' may panic here: multiplying may overflow {1}: its result may be from {2} to {3}",
  "nopanic.overflowNegating":
    "'@noPanic' function '{0}' may panic here: negating may overflow {1}: its result may be {2}",
  "nopanic.overflowNegatingRange":
    "'@noPanic' function '{0}' may panic here: negating may overflow {1}: its result may be from {2} to {3}",
  "nopanic.overflowPower":
    "'@noPanic' function '{0}' may panic here: this power may overflow {1}: its result may be {2}",
  "nopanic.overflowPowerRange":
    "'@noPanic' function '{0}' may panic here: this power may overflow {1}: its result may be from {2} to {3}",
  "nopanic.overflowSubtracting":
    "'@noPanic' function '{0}' may panic here: subtracting may overflow {1}: its result may be {2}",
  "nopanic.overflowSubtractingRange":
    "'@noPanic' function '{0}' may panic here: subtracting may overflow {1}: its result may be from {2} to {3}",
  "nopanic.predicate":
    "'@noPanic' function '{0}' may panic here: a type predicate's answer is checked against the value, and this one's can't be proven right; have it return only 'typeof', 'instanceof', null and literal tests that hold for just the type it names and give it a value of the type it takes, or test the value here instead",
  "nopanic.refinement":
    "'@noPanic' function '{0}' may panic here: this 'as' panics when the value is outside its refinement, and it may be {1}",
  "nopanic.refinementAny":
    "'@noPanic' function '{0}' may panic here: this 'as' panics when the value is outside its refinement, and it may be any value",
  "nopanic.refinementOfNumbers":
    "'@noPanic' function '{0}' may panic here: this 'as' panics when the union holds a number of another type; convert it with 'as {1}' first, then check its range",
  "nopanic.refinementRange":
    "'@noPanic' function '{0}' may panic here: this 'as' panics when the value is outside its refinement, and it may be from {1} to {2}",
  "nopanic.setter":
    "'@noPanic' function '{0}' may panic here: assigning to an accessor calls its setter, which a '@noPanic' function can't",
  "nopanic.shift":
    "'@noPanic' function '{0}' may panic here: shifting {1} by {3} may overflow: the amount must be from 0 to {2}",
  "nopanic.shiftRange":
    "'@noPanic' function '{0}' may panic here: shifting {1} by from {3} to {4} may overflow: the amount must be from 0 to {2}",
  "nopanic.tagged":
    "'@noPanic' function '{0}' may panic here: a tagged template calls its tag, which a '@noPanic' function can't",
  "nopanic.unionAs":
    "'@noPanic' function '{0}' may panic here: this 'as' panics when the union holds another member; narrow it with a check instead",
  "nopanic.using":
    "'@noPanic' function '{0}' may panic here: 'using' disposes of its value by calling a method, which a '@noPanic' function can't",
  "openapi.leftOutClientMethod":
    "this route is left out of the client: its method isn't written as a string",
  "openapi.leftOutClientOperation":
    "this route is left out of the client: OpenAPI has no operation for the method '{0}'",
  "openapi.leftOutClientPath":
    "this route is left out of the client: its path isn't written as a string",
  "openapi.leftOutClientPrefix":
    "this route is left out of the client: its router is mounted under a prefix that isn't written as a string, or in a router that isn't held in a local variable",
  "openapi.leftOutClientRouter":
    "this route is left out of the client: its router isn't held in a local variable",
  "openapi.leftOutDocumentMethod":
    "this route is left out of the document: its method isn't written as a string",
  "openapi.leftOutDocumentOperation":
    "this route is left out of the document: OpenAPI has no operation for the method '{0}'",
  "openapi.leftOutDocumentPath":
    "this route is left out of the document: its path isn't written as a string",
  "openapi.leftOutDocumentPrefix":
    "this route is left out of the document: its router is mounted under a prefix that isn't written as a string, or in a router that isn't held in a local variable",
  "openapi.leftOutDocumentRouter":
    "this route is left out of the document: its router isn't held in a local variable",
  "openapi.opaqueMiddleware":
    "'{0} {1}' sits behind a middleware the compiler can't inspect for auth; mark its security with router.use(mw, { security: ... }) or { security: \"none\" }",
  "refcounted.cycle":
    "'{0}.{1}' can lead back to a '{0}', and reference-counted objects that hold each other in a cycle are never freed; make one link of the cycle a 'Weak'",
  "migrate.arrowFunction":
    "the function expression becomes an arrow function, as it doesn't use its own 'this'",
  "migrate.becomesOption": "'{0}' becomes '{1}'",
  "migrate.borrowedMut":
    "'{0}' is changed here, so it is borrowed as 'Mut<{1}>'; the marker asks you to confirm it",
  "migrate.borrowedRef":
    "'{0}' is only read here, so it is borrowed as 'Ref<{1}>'; the marker asks you to confirm it",
  "migrate.commentInTheWay":
    "a comment sits where this change would go, so it can't be made automatically; make it by hand: {0}",
  "migrate.compat":
    "this file is in the TS-compat edition, which Fish doesn't compile; run 'fishc lint' to find what to change, then mark it '// @fish-edition native'",
  "portable.file":
    "this file isn't a '.ts' file, the only TypeScript Bun loads; rename it to end in '.ts' and mark it '// @fish-edition native'",
  "portable.edition":
    "fishc runs a '.ts' file in the TS-compat edition as JavaScript rather than compiling it; mark it '// @fish-edition native' as its first line",
  "portable.match":
    "'match' is Fish's own syntax, which Bun doesn't parse; write a 'switch' or an 'if' chain instead",
  "portable.pipe":
    "'|>' is Fish's own syntax, which Bun doesn't parse; call the functions directly instead",
  "portable.comptime":
    "'comptime' is Fish's own syntax, which Bun doesn't parse; compute the value at run time or write it out instead",
  "portable.unsafe":
    "'unsafe' is Fish's own syntax, which Bun doesn't parse; keep raw memory work out of a package that runs under Bun",
  "portable.matches":
    "'matches' is Fish's own syntax, which Bun doesn't parse; test the value with 'typeof', '===' or a regular expression instead",
  "portable.move":
    "'move' on an arrow function is Fish's own syntax, which Bun doesn't parse; take it off and clone what the closure needs instead",
  "portable.throws":
    "a 'throws' clause is Fish's own syntax, which Bun doesn't parse; write it as a JSDoc '@throws {E}' comment instead, which Fish reads the same way",
  "portable.mutOf":
    "'of mut' is Fish's own syntax, which Bun doesn't parse; loop over the indexes and write through 'xs[i]' instead",
  "portable.macro":
    "a '{0} function' is Fish's own syntax, which Bun doesn't parse; write out the code it would generate instead",
  "portable.payload":
    "an enum member holding a payload is Fish's own syntax, which Bun doesn't parse; use a union of object types told apart by a 'kind' field instead",
  "portable.decoratorPlace":
    "a decorator here is Fish's own syntax, which Bun doesn't parse, as TypeScript takes decorators only on classes and their members; take it off",
  "portable.decorator":
    "'@{0}' is Fish's decorator, which Bun has no definition of; take it off and write out what it would generate, or declare '{0}' in this file",
  "portable.global":
    "'{0}' is one of Fish's built-in names, which Bun has no global of; import what does the same from a 'node:' module or a '.ts' file, or write it out",
  "portable.module":
    "'{0}' is a module only Fish has, which Bun can't load, as it loads 'node:' and 'bun:' modules, npm packages and files; import from one of those instead",
  "portable.fishFile":
    "'{0}' is a '.fsh' file, which Bun doesn't load; rename it to end in '.ts', mark it '// @fish-edition native', and import it by that name",
  "portable.fishPackage":
    "'{0}' is a Fish package this package depends on, which Bun can't load, as it isn't in node_modules; depend on an npm package instead, or copy the code into a '.ts' file",
  "portable.hexFloat":
    "a hexadecimal float literal is Fish's own syntax, which Bun doesn't parse; write it as a decimal float instead",
  "migrate.counterAtomic":
    "the top-level counter becomes 'const {0} = new Atomic({1})', updated with 'add' and 'sub' and read with 'load()'",
  "migrate.dataInterface":
    "'interface {0}' holds only fields, so it becomes 'type {0} = ...'",
  "migrate.dateParse":
    "new Date() panics in Fish on invalid text where JavaScript gives an Invalid Date; parse with Date.parse() and check for null",
  "migrate.dateParseGuided":
    "new Date() panics in Fish on invalid text where JavaScript gives an Invalid Date; use Date.parse() and check for null before constructing Date",
  "migrate.toInt32":
    "'{0}' truncates to a signed 32-bit integer in JavaScript, whereas Fish runs bitwise operators at 64 bits; use 'toInt32(...)' from 'std:math'",
  "migrate.toUint32":
    "'{0}' truncates to an unsigned 32-bit integer in JavaScript, whereas Fish runs bitwise operators at 64 bits; use 'toUint32(...)' from 'std:math'",
  "migrate.shl32":
    "JavaScript '<<' wraps at 32 bits, whereas Fish shifts at 64 bits; use 'shl32(x, n)' from 'std:math' when 32-bit wrapping is intended",
  "migrate.truthiness":
    "Fish has no truthiness; rewrite as an explicit comparison '{0}'",
  "migrate.directive":
    "an edition directive is written '// @fish-edition native', '// @fish-edition rc' or '// @fish-edition ts-compat'",
  "migrate.fileRenamed":
    "the file becomes '{0}.fsh', its Fish name; 'fishc lint --fix' renames it",
  "migrate.guideG1":
    "'any' turns type checking off, which Fish doesn't do; choose a concrete type, a union, 'unknown' narrowed with 'typeof' or 'instanceof' before use, or the dynamic 'Json' value",
  "migrate.guideG10":
    "'forEach' doesn't wait for an async callback; use 'for...of' with 'await', or spawn a task for each",
  "migrate.guideG11Names":
    "'{0}' and '{1}' hold one value, changed through one while the other is still used, which Fish's ownership refuses; share it as 'shared<T>', give one its own '.clone()', or restructure so one name is used at a time",
  "migrate.guideG12":
    "Fish disposes through a class's own methods alone: '[Symbol.dispose]()', which it runs when an instance is dropped, and 'async [Symbol.asyncDispose]()', which an 'await using' declaration awaits; 'DisposableStack', a call of either by hand, and either member on an object literal or an interface aren't in Fish yet, so give a class the method and let its instance go out of scope",
  "migrate.guideG15":
    "whole-number division in Fish drops the fractional part before this decimal use; convert to 'f64' before dividing, as in '(a as f64) / (b as f64)'",
  "migrate.guideC2":
    "this promise is kept and awaited only after other async work; Fish futures are lazy and will run sequentially here, so wrap them in 'Promise.all([...])' or start it with 'spawn(...)'",
  "migrate.guideG2":
    "the promise this call gives is dropped, and a Fish future runs only when it is awaited; add 'await', or wrap the call in 'spawn()' to run it on its own",
  "migrate.guideG3":
    "this 'number' counts or indexes, and a Fish 'number' is a float; make it 'i64', or 'usize' for an index",
  "migrate.guideG4":
    "this class extends one that is also used as a type, so a subclass stands in for its base, which Fish's embedded bases don't allow; extract an interface for what they share, and hold the base as a field",
  "migrate.guideG5":
    "'instanceof' tests a class that others extend, and Fish has no subclass checks at run time; 'match' on an interface or an enum instead",
  "migrate.guideG6":
    "indexing with a string key, or testing one with 'in' that isn't written as a literal, reads the object as a dictionary, which a Fish object isn't; declare it as one, '{ [k: string]: T }' or 'Record<string, T>', or use a 'Map<string, T>'",
  "migrate.guideG8":
    "parsing gives an 'Option' in Fish rather than NaN; 'match' on the parsed 'Option' instead of checking 'isNaN'",
  "migrate.importAmbiguous":
    "both '{0}' and '{1}' are there, so which this imports is yours to choose",
  "migrate.importRenamed": "'{0}' becomes '{1}', the file's Fish name",
  "migrate.jsonParseAs":
    "'JSON.parse(s) as T' becomes 'JSON.parse<T>(s)', which checks the value as it parses it",
  "migrate.looseEquality":
    "'{0}' converts between types, which Fish doesn't; compare with '{0}=' once both sides have the same type",
  "migrate.marker":
    "an ownership type the lint inserted: check it, then remove the marker",
  "migrate.mutThis":
    "the method changes its object's fields, so it takes 'this: Mut<this>'; the marker asks you to confirm it",
  "migrate.mutThisReturned":
    "the method changes its object's fields, so it takes 'this: Mut<this>' and returns 'Mut<this>'; the marker asks you to confirm it",
  "migrate.objectEquality":
    "'{0}' asks whether two names hold one object in TypeScript, and whether their contents match in Fish; if you need identity, wrap the value in 'Rc<T>' and check 'Rc.ptrEq(a, b)'",
  "migrate.optionalBecomesOption":
    "the optional '?: {0}' becomes ': Option<{0}>'",
  "migrate.optionalWrapped":
    "the '?' goes, as the type's Option says it may be absent",
  "migrate.rejectR1":
    "eval and new Function run code made while the program runs, and a native binary has no compiler for it; write the code itself, or choose among functions with a Map or a switch",
  "migrate.rejectR2":
    "prototype edits and Object.defineProperty change a type after it is declared, and Fish types have fixed layouts; declare the field or method on the class, or wrap the value",
  "migrate.rejectR3":
    "delete removes a field, and Fish objects have fixed layouts; make the field an Option and set it to null, or keep the entries in a dictionary, '{ [k: string]: T }', or a Map",
  "migrate.rejectR5":
    "the arguments object isn't in Fish; take the arguments as a rest parameter, as in '...args: T[]'",
  "migrate.rejectR6":
    "Symbol is runtime reflection, which Fish doesn't have beyond '[Symbol.iterator]' and '[Symbol.asyncIterator]' methods and a class's '[Symbol.dispose]' and '[Symbol.asyncDispose]' methods; use a string or an enum for a key, and an interface for a protocol",
  "migrate.rejectR7":
    "declaration merging and module augmentation reopen a type after it is declared, and Fish types are closed; give everything in one declaration, or a new name",
  "migrate.strictBooleans": "'{0}' becomes '{0}=', as both sides are booleans",
  "migrate.strictNumbers": "'{0}' becomes '{0}=', as both sides are numbers",
  "migrate.strictStrings": "'{0}' becomes '{0}=', as both sides are strings",
  "migrate.tsconfigImplicitAny":
    "this parameter has no type, and with 'noImplicitAny' off in '{0}' TypeScript gives it 'any'; Fish has no 'any', so give it the type it takes",
  "migrate.tsconfigIndexed":
    "'{0}' becomes '{0}!': with 'noUncheckedIndexedAccess' off in '{1}', TypeScript takes the entry as there, and Fish reads it as an Option; '!' panics when it is missing",
  "migrate.tsconfigPath":
    "'{0}' becomes '{1}', the path it names through '{2}', which Fish doesn't read",
  "migrate.varBecomesConst":
    "'var' becomes 'const', as nothing assigns it again",
  "migrate.varBecomesLet":
    "'var' becomes 'let', as it is assigned after its declaration",
  "migrate.varScopedCalledBefore":
    "'var' belongs to the whole function, and here that matters: a function using it is called before its declaration; rename or move it, then use 'let' or 'const'",
  "migrate.varScopedCapturedInLoop":
    "'var' belongs to the whole function, and here that matters: a closure in the loop captures it; rename or move it, then use 'let' or 'const'",
  "migrate.varScopedCarriedAcrossTurns":
    "'var' belongs to the whole function, and here that matters: its value carries from one turn of the loop to the next; rename or move it, then use 'let' or 'const'",
  "migrate.varScopedDeclaredAgain":
    "'var' belongs to the whole function, and here that matters: it is declared again in the same function; rename or move it, then use 'let' or 'const'",
  "migrate.varScopedUsedBefore":
    "'var' belongs to the whole function, and here that matters: it is used before its declaration; rename or move it, then use 'let' or 'const'",
  "migrate.varScopedUsedOutside":
    "'var' belongs to the whole function, and here that matters: it is used outside the block it is declared in; rename or move it, then use 'let' or 'const'",
  "places.choiceCopied":
    "this choice may give a value that is changed in place wherever it is shared, and here it could only be read as a copy; give each value it chooses from a name first, as in 'const xs = ...;'",
  "places.heldAsSeveral":
    "reaching the field '{0}' through a type parameter, in a value held as one of several types, is not supported yet; use it where the value has its own type, not a type parameter's",
  "places.partLentAsCopy":
    "lending this '{0}' as a '{1}' would lend a copy of the {2} it holds, and a change made through the copy would be lost; take a '{0}' where it is lent to, or keep the {2} behind a pointer, as {3} does",
  "transfers.assignedConverted":
    "handing over what an assignment stored as a '{0}' is not supported yet, since it is never copied; assign first, then hand over the variable",
  "transfers.movedFromFewerFields":
    "moving '{0}' out of a value read as a type with fewer fields than it was made with is not supported yet, since '{0}' is never copied; move it out where the value has its own type, not one given by 'as' or a type parameter's bound",
  "transfers.movedFromUnion":
    "moving '{0}' out of a value that may be any of several union members is not supported yet, since '{0}' is never copied; check which member it holds first, then move '{0}' out of that",
  "transfers.partOfNeverCopied":
    "converting a '{0}' to a '{1}', which keeps only some fields of a value that is never copied, is not supported yet; check which member it holds first, then convert that",
  "eval.noDefault":
    "'{0}' has no default export for 'fishc eval' to print; end it with 'export default <value>'",
  "eval.notValue":
    "'fishc eval' prints a value, and this default export is a function, class or type; export a value, as in 'export default { port: 8080 }'",
  "eval.notFinite":
    "{0} has no JSON, YAML or TOML spelling; give a finite number",
  "eval.mapKey":
    "a Map written as a table needs string keys; convert its keys with String() first",
  "eval.unwritable":
    "this value holds an enum member with data, a cell or a lock, which a configuration file has no spelling for; give plain objects, arrays, strings, numbers and booleans",
  "eval.tomlRoot":
    "a TOML document is a table, so the default export needs to be an object for '--format toml'; wrap it, as in 'export default { items }'",
  "eval.tomlNull":
    "TOML has no null, so a null inside an array has no spelling; leave it out, or use '--format json' or '--format yaml'",
  "codegen.comptimeConst":
    "a top-level const is already computed while compiling; read it without 'comptime'",
  "codegen.notComputable":
    "'{0}' can't be computed while compiling: comptime makes numbers, booleans, strings, and arrays, fixed arrays, Maps, Sets, objects, instances, unions and enums of them",
  "codegen.notComputableIn":
    "'{0}' (in '{1}') can't be computed while compiling: comptime makes numbers, booleans, strings, and arrays, fixed arrays, Maps, Sets, objects, instances, unions and enums of them",
  "unsupported.abstractMembers": "abstract members are not supported yet",
  "unsupported.abstractConstructorTypes":
    "abstract constructor types are not supported yet",
  "unsupported.accessorsBesideSpreadOrComputedKey":
    "accessors in object literals beside a spread or a computed key are not supported yet",
  "unsupported.accessorsInObjectTypes":
    "accessors in object types are not supported yet",
  "unsupported.accessorsThrow": "accessors that throw are not supported yet",
  "unsupported.accessorsWithoutBody":
    "accessors without a body are not supported yet",
  "unsupported.alternativesBindingNames":
    "alternatives binding names are not supported yet",
  "unsupported.ambientDeclarations":
    "ambient declarations are not supported yet",
  "unsupported.arrayWithoutOneTypeArgument":
    "'Array' without one type argument are not supported yet",
  "unsupported.arraysFilledWithReferences":
    "arrays filled with references are not supported yet",
  "unsupported.arraysFunctions": "arrays of functions are not supported yet",
  "unsupported.assertionSignatures":
    "assertion signatures are not supported yet",
  "unsupported.asyncFunctionsGivingReferences":
    "async functions giving references are not supported yet",
  "unsupported.asyncGeneratorReturnValues":
    "async generator return values are not supported yet",
  "unsupported.asyncMethodsTakingObjectOverThrough":
    "async methods taking their object over through a Dyn are not supported yet",
  "unsupported.asyncNestedFunctionsCallThemselves":
    "async nested functions that call themselves are not supported yet",
  "unsupported.awaitInsideMatchArms":
    "'await' inside match arms are not supported yet",
  "unsupported.awaitStatementsInTryWithFinally":
    "'await' statements in a 'try' with a 'finally' are not supported yet",
  "unsupported.awaitStatementsInFinally":
    "'await' statements in a 'finally' are not supported yet",
  "unsupported.awaitsPromiseTParameters":
    "awaits of 'Promise<T>' parameters are not supported yet",
  "unsupported.baseClassExpressions":
    "base class expressions are not supported yet",
  "unsupported.boundsIntersectingClassWithMoreThan":
    "bounds intersecting a class with more than one interface or object type are not supported yet",
  "unsupported.brandTagsHoldingTypeParameters":
    "brand tags holding type parameters are not supported yet",
  "unsupported.cFunctionsAsValues":
    "C functions used as values are not supported yet",
  "unsupported.callSignatures": "call signatures are not supported yet",
  "unsupported.callbacksByName":
    "callbacks passed to '{0}' by name; write the arrow function in place are not supported yet",
  "unsupported.callsGenericFunctionValueIsntName":
    "calls of a generic function value that isn't a name or a field are not supported yet",
  "unsupported.callsGenericFunctionValueReadThrough":
    "calls of a generic function value read through a getter are not supported yet",
  "unsupported.callsOnArraysOfMutableReferences":
    "calls to '{0}' on arrays of mutable references are not supported yet",
  "unsupported.callsOnTypeParameterValues":
    "'{0}' calls on values whose type is a type parameter are not supported yet",
  "unsupported.classExpressions": "class expressions are not supported yet",
  "unsupported.classesTakingFunctionsUsedValues":
    "classes with constructors taking functions used as values are not supported yet",
  "unsupported.classesThrowUsedValues":
    "classes with constructors that throw used as values are not supported yet",
  "unsupported.classesWithComptimeParametersAsValues":
    "classes with constructors with comptime parameters used as values are not supported yet",
  "unsupported.classesWithDefaultsAsValues":
    "classes with constructors with defaulted parameters used as values are not supported yet",
  "unsupported.classesWithRestParametersAsValues":
    "classes with constructors with rest parameters used as values are not supported yet",
  "unsupported.closureParametersInterfaceTypes":
    "closure parameters of interface types are not supported yet",
  "unsupported.closuresHoldingDisposableAsValues":
    "closures holding a value with a '[Symbol.dispose]' method, when stored or passed on as function values, are not supported yet",
  "unsupported.closuresPointCapturedReferencesElsewhere":
    "closures that point captured references elsewhere are not supported yet",
  "unsupported.closuresReturningReferences":
    "closures returning references are not supported yet",
  "unsupported.combinersOverThrowingPromiseArrays":
    "calls of 'Promise.{0}' over an array of Promises that throw, other than one written as an array literal, are not supported yet",
  "unsupported.commaExpressionsUsedAsValues":
    "comma expressions used as values are not supported yet",
  "unsupported.comparisonsObjects":
    "comparisons of objects are not supported yet",
  "unsupported.compoundAssignmentsToPackageProperties":
    "compound assignments to a package's properties are not supported yet",
  "unsupported.comptimeExpressions":
    "comptime expressions are not supported yet",
  "unsupported.comptimeParametersOnAsyncFunctionsAnd":
    "comptime parameters on async functions and generators are not supported yet",
  "unsupported.comptimeParametersOnClosures":
    "comptime parameters on closures are not supported yet",
  "unsupported.computedKeysInPatterns":
    "computed keys in patterns are not supported yet",
  "unsupported.computedPropertyNames":
    "computed property names are not supported yet",
  "unsupported.constructSignatures":
    "construct signatures are not supported yet",
  "unsupported.constructorTypes": "constructor types are not supported yet",
  "unsupported.debuggerStatements":
    "'debugger' statements are not supported yet",
  "unsupported.decorators": "decorators are not supported yet",
  "unsupported.defaultParameterValues":
    "default parameter values are not supported yet",
  "unsupported.defaultsInDestructuringPatterns":
    "defaults in destructuring patterns are not supported yet",
  "unsupported.defaultsInArrayPatternsOverBorrowed":
    "defaults in array patterns over borrowed elements that don't copy are not supported yet",
  "unsupported.definiteAssignmentAssertions":
    "definite assignment assertions are not supported yet",
  "unsupported.destructuringPatterns":
    "destructuring patterns are not supported yet",
  "unsupported.destructuringPatternsHere":
    "destructuring patterns here are not supported yet",
  "unsupported.disposablesInDyn":
    "values with a '[Symbol.dispose]' method held in a Dyn are not supported yet",
  "unsupported.dynMethodsGivingPromiseIsntAsync":
    "Dyn methods giving a Promise that isn't an async function's future are not supported yet",
  "unsupported.dynamicImports": "dynamic imports are not supported yet",
  "unsupported.enumMembersHoldingReferences":
    "enum members holding references are not supported yet",
  "unsupported.errorsHoldingReferences":
    "errors holding references are not supported yet",
  "unsupported.exports": "exports are not supported yet",
  "unsupported.fixedArraysMutableReferences":
    "fixed arrays of mutable references are not supported yet",
  "unsupported.forAwaitLoopsInTryWith":
    "'for await' loops in a 'try' with a 'finally' are not supported yet",
  "unsupported.forAwaitLoopsInsideMatchArms":
    "'for await' loops inside match arms are not supported yet",
  "unsupported.forInLoopsOverVariableDeclared":
    "'for...in' loops over a variable declared outside them are not supported yet",
  "unsupported.forLoopsOverArraysMutableReferences":
    "'for...of' loops over arrays of mutable references are not supported yet",
  "unsupported.forLoopsOverTupleWhoseElements":
    "'for...of' loops over a tuple whose elements differ in type and don't all copy are not supported yet",
  "unsupported.forLoopsOverVariableDeclaredOutside":
    "'for...of' loops over a variable declared outside them are not supported yet",
  "unsupported.functionExpressions":
    "function expressions are not supported yet",
  "unsupported.functionsReturnedWithoutFunctionReturnType":
    "functions returned without a function return type are not supported yet",
  "unsupported.functionsStoredInFields":
    "functions stored in fields are not supported yet",
  "unsupported.functionsStoredInObjects":
    "functions stored in objects are not supported yet",
  "unsupported.functionsTakingFunctionsUsedValues":
    "functions taking functions used as values are not supported yet",
  "unsupported.functionsWithComptimeParametersAsValues":
    "functions with comptime parameters used as values are not supported yet",
  "unsupported.functionsWithDefaultsAsValues":
    "functions with defaulted parameters used as values are not supported yet",
  "unsupported.functionsWithRestParametersAsValues":
    "functions with rest parameters used as values are not supported yet",
  "unsupported.generatorFunctionExpressions":
    "generator function expressions are not supported yet",
  "unsupported.generatorsReturningReferences":
    "generators returning references are not supported yet",
  "unsupported.generatorsYieldingReferences":
    "generators yielding references are not supported yet",
  "unsupported.genericCFunctions": "generic C functions are not supported yet",
  "unsupported.genericClassesPackage":
    "generic classes of a package are not supported yet",
  "unsupported.genericConstructorTypes":
    "generic constructor types are not supported yet",
  "unsupported.genericFunctionTypesThrow":
    "generic function types that throw are not supported yet",
  "unsupported.genericFunctionTypesTypeArguments":
    "generic function types as type arguments are not supported yet",
  "unsupported.genericFunctionsWithComptimeParametersAsValues":
    "generic functions with comptime parameters used as values are not supported yet",
  "unsupported.genericFunctionsWithDefaultsAsValues":
    "generic functions with defaulted parameters used as values are not supported yet",
  "unsupported.genericFunctionsWithRestParametersAsValues":
    "generic functions with rest parameters used as values are not supported yet",
  "unsupported.genericMethodsPackageTypes":
    "generic methods of a package's types are not supported yet",
  "unsupported.bindArguments":
    "arguments bound after the 'this' with '.bind' are not supported yet",
  "unsupported.bindingGenericFunctions":
    "generic functions bound with '.bind' are not supported yet",
  "unsupported.genericMethodsUsedValues":
    "generic methods used as values are not supported yet",
  "unsupported.genericNestedFunctions":
    "generic nested functions are not supported yet",
  "unsupported.genericStaticMembersInInterfaces":
    "generic static members in interfaces are not supported yet",
  "unsupported.holesInArrayLiterals":
    "holes in array literals are not supported yet",
  "unsupported.holesInArrayPatterns":
    "holes in array patterns are not supported yet",
  "unsupported.importTypes": "import types are not supported yet",
  "unsupported.importTypesHoldingInfer":
    "import types holding 'infer' are not supported yet",
  "unsupported.imports": "imports are not supported yet",
  "unsupported.indexSignatures": "index signatures are not supported yet",
  "unsupported.indexSignaturesBesideOtherMembers":
    "index signatures beside other members are not supported yet",
  "unsupported.indexedAccessExpressions":
    "indexed access expressions are not supported yet",
  "unsupported.inferPatternsMatchedAgainstTemplateLiteral":
    "'infer' patterns matched against template literal pattern types are not supported yet",
  "unsupported.instantiationExpressions":
    "instantiation expressions are not supported yet",
  "unsupported.instantiationExpressionsAnythingButGenericFunction":
    "instantiation expressions of anything but a generic function's name are not supported yet",
  "unsupported.interfaceMethodsGivingPromiseThrow":
    "interface methods giving a Promise that throw are not supported yet",
  "unsupported.intersectionTypes": "intersection types are not supported yet",
  "unsupported.intersectionTypesHoldingInfer":
    "intersection types holding 'infer' are not supported yet",
  "unsupported.intersectionsClassWithOtherThanInterfaces":
    "intersections of a class with other than interfaces and object types are not supported yet",
  "unsupported.intersectionsInterfacesWithUnions":
    "intersections of interfaces with unions are not supported yet",
  "unsupported.intersectionsWithArrays":
    "intersections with arrays are not supported yet",
  "unsupported.intersectionsWithBrands":
    "intersections with brands are not supported yet",
  "unsupported.intersectionsWithClasses":
    "intersections with classes are not supported yet",
  "unsupported.intersectionsWithDynValues":
    "intersections with Dyn values are not supported yet",
  "unsupported.intersectionsWithEnumMembers":
    "intersections with enum members are not supported yet",
  "unsupported.intersectionsWithFixedArrays":
    "intersections with fixed arrays are not supported yet",
  "unsupported.intersectionsWithFunctionTypes":
    "intersections with function types are not supported yet",
  "unsupported.intersectionsWithFunctions":
    "intersections with functions are not supported yet",
  "unsupported.intersectionsWithGenerators":
    "intersections with generators are not supported yet",
  "unsupported.intersectionsWithInteriors":
    "intersections with atomics, locks and cells are not supported yet",
  "unsupported.intersectionsWithJoinHandles":
    "intersections with join handles are not supported yet",
  "unsupported.intersectionsWithMapsAndSets":
    "intersections with maps and sets are not supported yet",
  "unsupported.intersectionsWithOtherUnions":
    "intersections with unions of other than object types are not supported yet",
  "unsupported.intersectionsWithPrimitives":
    "intersections with primitive types are not supported yet",
  "unsupported.intersectionsWithPromises":
    "intersections with promises are not supported yet",
  "unsupported.intersectionsWithRawPointers":
    "intersections with raw pointers are not supported yet",
  "unsupported.intersectionsWithRecursiveTypes":
    "intersections with types that hold themselves are not supported yet",
  "unsupported.intersectionsWithReferences":
    "intersections with references are not supported yet",
  "unsupported.intersectionsWithRegexes":
    "intersections with regexes are not supported yet",
  "unsupported.intersectionsWithSemaphoresAndChannels":
    "intersections with semaphores and channels are not supported yet",
  "unsupported.intersectionsWithSharedValues":
    "intersections with shared values are not supported yet",
  "unsupported.intersectionsWithTemplateLiteralTypes":
    "intersections with template literal types are not supported yet",
  "unsupported.intersectionsWithTypeParameters":
    "intersections with type parameters are not supported yet",
  "unsupported.intersectionsWithUnions":
    "intersections with unions are not supported yet",
  "unsupported.intersectionsWithUnknown":
    "intersections with unknown are not supported yet",
  "unsupported.jsonParseRevivers":
    "'JSON.parse' revivers are not supported yet",
  "unsupported.jsonStringifyReplacerAndIndentArguments":
    "'JSON.stringify' replacer and indent arguments are not supported yet",
  "unsupported.laneWiseIntegerDivision":
    "lane-wise integer division are not supported yet",
  "unsupported.literalTypesThisKind":
    "literal types of this kind are not supported yet",
  "unsupported.localClasses": "local classes are not supported yet",
  "unsupported.localEnums": "local enums are not supported yet",
  "unsupported.localInterfaces": "local interfaces are not supported yet",
  "unsupported.localTypeAliases": "local type aliases are not supported yet",
  "unsupported.loopsWhoseLeftSideIsntDeclaration":
    "loops whose left side isn't a declaration here are not supported yet",
  "unsupported.mapsGenericFunctions":
    "maps of generic functions are not supported yet",
  "unsupported.mapsReferences": "maps of references are not supported yet",
  "unsupported.membersOtherThanPropertiesInInfer":
    "members other than properties in an 'infer' pattern are not supported yet",
  "unsupported.metaProperties": "meta properties are not supported yet",
  "unsupported.methodsAndAccessorsInDictionary":
    "methods and accessors in a dictionary are not supported yet",
  "unsupported.methodsBesideSpreadOrComputedKey":
    "methods in object literals beside a spread or a computed key are not supported yet",
  "unsupported.methodsInObjectTypes":
    "methods in object types are not supported yet",
  "unsupported.modifiers": "'{0}' modifiers are not supported yet",
  "unsupported.namedFunctionExpressionsCallingThemselvesAnywhere":
    "named function expressions calling themselves anywhere but a const's value are not supported yet",
  "unsupported.namedFunctionExpressionsWhoseBodyDeclares":
    "named function expressions whose body declares their own or their const's name are not supported yet",
  "unsupported.namespaceReExportsExportNameFrom":
    "namespace re-exports ('export * as name from') are not supported yet",
  "unsupported.namespaces": "namespaces are not supported yet",
  "unsupported.nestedDestructuringPatterns":
    "nested destructuring patterns are not supported yet",
  "unsupported.nestedFunctionsWithoutBody":
    "nested functions without a body are not supported yet",
  "unsupported.nestedGeneratorFunctions":
    "nested generator functions are not supported yet",
  "unsupported.nestedMacros": "nested macros are not supported yet",
  "unsupported.objectPatternsReadingFieldGetterProvides":
    "object patterns reading a field a getter provides are not supported yet",
  "unsupported.operatorTypes": "'{0}' types are not supported yet",
  "unsupported.optionalCalls": "optional calls are not supported yet",
  "unsupported.optionalCallsFunctionsGivingPromise":
    "optional calls of functions giving a Promise are not supported yet",
  "unsupported.optionalCallsMethodsGivingPromise":
    "optional calls of methods giving a Promise are not supported yet",
  "unsupported.optionalCallsMethodsTakingObjectOver":
    "optional calls of methods taking their object over are not supported yet",
  "unsupported.optionalChainsCallingAbort":
    "optional chains calling 'abort' are not supported yet",
  "unsupported.optionalChainsCallingAbortSignalMethods":
    "optional chains calling 'AbortSignal' methods are not supported yet",
  "unsupported.optionalChainsCallingArrayMethods":
    "optional chains calling array methods are not supported yet",
  "unsupported.optionalChainsCallingArrayMethodsThroughRef":
    "optional chains calling array methods through a reference are not supported yet",
  "unsupported.optionalChainsCallingAsyncGeneratorNext":
    "optional chains calling an async generator's 'next' are not supported yet",
  "unsupported.optionalChainsCallingAsyncMethodsThroughDyn":
    "optional chains calling async methods through a Dyn are not supported yet",
  "unsupported.optionalChainsCallingAtomicMethods":
    "optional chains calling 'Atomic' methods are not supported yet",
  "unsupported.optionalChainsCallingBufferMethods":
    "optional chains calling Buffer methods are not supported yet",
  "unsupported.optionalChainsCallingCellMethods":
    "optional chains calling 'Cell' methods are not supported yet",
  "unsupported.optionalChainsCallingCellUpdate":
    "optional chains calling a Cell's 'update' are not supported yet",
  "unsupported.optionalChainsCallingGeneratorMethods":
    "optional chains calling generator methods are not supported yet",
  "unsupported.optionalChainsCallingGeneratorMethodsThroughRef":
    "optional chains calling generator methods through a reference are not supported yet",
  "unsupported.optionalChainsCallingJoin":
    "optional chains calling 'join' are not supported yet",
  "unsupported.optionalChainsCallingMethodsTakingDynOver":
    "optional chains calling methods that take a Dyn over are not supported yet",
  "unsupported.optionalChainsCallingMethodsThroughDyn":
    "optional chains calling methods through a Dyn are not supported yet",
  "unsupported.optionalChainsCallingMethodsThroughDynReference":
    "optional chains calling methods through a reference to a Dyn are not supported yet",
  "unsupported.optionalChainsCallingMethodsThroughRc":
    "optional chains calling methods through an Rc are not supported yet",
  "unsupported.optionalChainsCallingNamed":
    "optional chains calling '{0}' are not supported yet",
  "unsupported.optionalChainsCallingNamedMethods":
    "optional chains calling '{0}' methods are not supported yet",
  "unsupported.optionalChainsCallingNamedMethodsThroughRef":
    "optional chains calling '{0}' methods through a reference are not supported yet",
  "unsupported.optionalChainsCallingNamedOnArrays":
    "optional chains calling '{0}' on arrays are not supported yet",
  "unsupported.optionalChainsCallingNamedOnTypedArrays":
    "optional chains calling '{0}' on typed arrays are not supported yet",
  "unsupported.optionalChainsCallingRawPointerMethods":
    "optional chains calling raw pointer methods are not supported yet",
  "unsupported.optionalChainsCallingSetMethods":
    "optional chains calling 'Set' methods are not supported yet",
  "unsupported.optionalChainsCallingShutdown":
    "optional chains calling 'shutdown' are not supported yet",
  "unsupported.optionalChainsCallingTaskGroupMethods":
    "optional chains calling 'TaskGroup' methods are not supported yet",
  "unsupported.optionalChainsCallingTcpStreamMethods":
    "optional chains calling 'TcpStream' methods are not supported yet",
  "unsupported.optionalChainsCallingUdpSocketMethods":
    "optional chains calling 'UdpSocket' methods are not supported yet",
  "unsupported.optionalChainsCallingWeakMethods":
    "optional chains calling 'Weak' methods are not supported yet",
  "unsupported.optionalChainsIndexingThroughReference":
    "optional chains indexing through a reference are not supported yet",
  "unsupported.optionalChainsReadingDictionary":
    "optional chains reading a dictionary are not supported yet",
  "unsupported.optionalChainsReadingIsFinished":
    "optional chains reading 'isFinished' are not supported yet",
  "unsupported.errorIsErrorThroughReferences":
    "'Error.isError' calls on a reference to a union, rather than on the value, are not supported yet",
  "unsupported.isRawJsonThroughReferences":
    "'JSON.isRawJSON' calls on a reference to a union, rather than on the value, are not supported yet",
  "unsupported.optionalChainsReadingTypedArrayProperties":
    "optional chains reading a typed array's properties are not supported yet",
  "unsupported.optionalChainsThroughDyn":
    "optional chains through a Dyn are not supported yet",
  "unsupported.optionalChainsThroughNamedValues":
    "optional chains through '{0}' values are not supported yet",
  "unsupported.optionalChainsThroughSharedValues":
    "optional chains through shared values are not supported yet",
  "unsupported.optionalIndexExpressions":
    "optional index expressions are not supported yet",
  "unsupported.optionalAbstractFields":
    "optional abstract fields are not supported yet",
  "unsupported.optionalIndexExpressionsOnFixedArrays":
    "optional index expressions on fixed arrays are not supported yet",
  "unsupported.optionalMethods": "optional methods are not supported yet",
  "unsupported.optionalStaticMembersInInterfaces":
    "optional static members in interfaces are not supported yet",
  "unsupported.optionsHoldingReferences":
    "Options holding references are not supported yet",
  "unsupported.parameterProperties":
    "parameter properties are not supported yet",
  "unsupported.patternsOfKind": "{0} patterns are not supported yet",
  "unsupported.pipesOverFieldGetterProvides":
    "pipes over a field a getter provides are not supported yet",
  "unsupported.privateNames": "private names are not supported yet",
  "unsupported.rawReadsAndWrites":
    "raw reads and writes of '{0}' are not supported yet",
  "unsupported.readonlyIndexSignatures":
    "readonly index signatures are not supported yet",
  "unsupported.receiversOtherThanThisRefThis":
    "receivers other than 'this: Ref<this>', 'this: Mut<this>' and 'this: Own<this>' are not supported yet",
  "unsupported.referencesConvertValueInsideAsyncFunctions":
    "references that convert their value inside async functions are not supported yet; move the expression (such as JSX markup) into a synchronous helper function",
  "unsupported.referencesPassedIntoGenerators":
    "references passed into generators are not supported yet",
  "unsupported.referencesSentIntoGenerators":
    "references sent into generators are not supported yet",
  "unsupported.referencesToFunctions":
    "references to functions are not supported yet",
  "unsupported.referencesToReferences":
    "references to references are not supported yet",
  "unsupported.restOptionalAndDefaultParametersOn":
    "rest, optional and default parameters on C functions are not supported yet",
  "unsupported.restOptionalDefaultAndComptimeParameters":
    "rest, optional, default and comptime parameters on Rust functions are not supported yet",
  "unsupported.restParametersInFunctionTypes":
    "rest parameters in function types are not supported yet",
  "unsupported.restParametersInGenericFunctionTypes":
    "rest parameters in generic function types are not supported yet",
  "unsupported.restParametersInInterfaceMethods":
    "rest parameters in interface methods are not supported yet",
  "unsupported.restParametersInGenericInterfaceMethods":
    "rest parameters in generic interface methods are not supported yet",
  "unsupported.restParametersOnArrowFunctions":
    "rest parameters on arrow functions are not supported yet",
  "unsupported.restParametersOnPackageFunctions":
    "rest parameters on a package's functions, as {0} takes, are not supported yet",
  "unsupported.restParametersOtherThanArgsAny":
    "rest parameters other than '...args: any[]' in an 'infer' pattern, which need tuple types, are not supported yet",
  "unsupported.restPatterns": "rest patterns are not supported yet",
  "unsupported.restPatternsAfterMovedRestElements":
    "rest patterns after names taken from rest elements whose type doesn't copy are not supported yet",
  "unsupported.restPatternsOffTupleRest":
    "rest patterns that don't start where a tuple's rest elements do are not supported yet",
  "unsupported.restPatternsOverInterfaceFields":
    "rest patterns over an interface's fields are not supported yet",
  "unsupported.rustFunctionsAsValues":
    "Rust functions used as values are not supported yet",
  "unsupported.settersInInterfaces":
    "setters in interfaces are not supported yet",
  "unsupported.spreadElements": "spread elements are not supported yet",
  "unsupported.spreadElementsInFixedArrayLiterals":
    "spread elements in fixed array literals are not supported yet",
  "unsupported.spreadElementsInTupleLiterals":
    "spread elements in tuple literals are not supported yet",
  "unsupported.spreadsArraysMutableReferences":
    "spreads of arrays of mutable references are not supported yet",
  "unsupported.spreadsOwnedValuesIntoArraysReferences":
    "spreads of owned values into arrays of references are not supported yet",
  "unsupported.spreadsValuesHoldingReferences":
    "spreads of values holding references are not supported yet",
  "unsupported.staticBlocks": "static blocks are not supported yet",
  "unsupported.staticMethodOverloadsInUnnamedClasses":
    "static method overloads in unnamed classes are not supported yet",
  "unsupported.superExpressions": "'super' expressions are not supported yet",
  "unsupported.superInClosures": "'super' in closures are not supported yet",
  "unsupported.symbolAsyncDisposeMembersOtherThanClass":
    "'[Symbol.asyncDispose]' members other than a class's method, which an 'await using' declaration awaits, are not supported yet",
  "unsupported.symbolDisposeMembersOtherThanClass":
    "'[Symbol.dispose]' members other than a class's method, which runs when an instance is dropped, are not supported yet",
  "unsupported.symbolMembers": "'[Symbol.{0}]' members are not supported yet",
  "unsupported.taggedTemplates": "tagged templates are not supported yet",
  "unsupported.templateLiteralHolesHoldingInferInside":
    "template literal holes holding 'infer' inside other types are not supported yet",
  "unsupported.templateLiteralPatternTypesInAsyncResults":
    "template literal pattern types in async results are not supported yet",
  "unsupported.templateLiteralPatternTypesInChannels":
    "template literal pattern types in channels are not supported yet",
  "unsupported.templateLiteralPatternTypesInClass":
    "template literal pattern types in class fields are not supported yet",
  "unsupported.templateLiteralPatternTypesInClosure":
    "template literal pattern types in closure parameters are not supported yet",
  "unsupported.templateLiteralPatternTypesInClosureResults":
    "template literal pattern types in closure results are not supported yet",
  "unsupported.templateLiteralPatternTypesInEnum":
    "template literal pattern types in enum members are not supported yet",
  "unsupported.templateLiteralPatternTypesInFunction":
    "template literal pattern types in function types are not supported yet",
  "unsupported.templateLiteralPatternTypesInInterface":
    "template literal pattern types in interface methods are not supported yet",
  "unsupported.templateLiteralPatternTypesInInterfaceFields":
    "template literal pattern types in interface fields are not supported yet",
  "unsupported.templateLiteralPatternTypesInJson":
    "template literal pattern types in 'JSON.parse' are not supported yet",
  "unsupported.templateLiteralPatternTypesInNamedValues":
    "template literal pattern types in '{0}' values are not supported yet",
  "unsupported.templateLiteralPatternTypesInPromises":
    "template literal pattern types in promises are not supported yet",
  "unsupported.theseTypesHoldingInfer":
    "these types holding 'infer' are not supported yet",
  "unsupported.thisParameters": "'this' parameters are not supported yet",
  "unsupported.thisTypePredicates":
    "'this' type predicates are not supported yet",
  "unsupported.topLevelConstsHoldingReferences":
    "top-level consts holding references are not supported yet",
  "unsupported.topicReferences": "topic references are not supported yet",
  "unsupported.tupleTypes": "tuple types are not supported yet",
  "unsupported.tupleTypesHoldingInfer":
    "tuple types holding 'infer' are not supported yet",
  "unsupported.tupleTypesWithBothOptionalAnd":
    "tuple types with both optional and rest elements are not supported yet",
  "unsupported.typePredicates": "type predicates are not supported yet",
  "unsupported.typePredicatesHoldingInfer":
    "type predicates holding 'infer' are not supported yet",
  "unsupported.typeofTypesOtherThanVariableTop":
    "'typeof' types other than of a variable, a top-level function or const are not supported yet",
  "unsupported.undefinedForm": "undefined are not supported yet",
  "unsupported.unionsHoldingFunctions":
    "unions holding functions are not supported yet",
  "unsupported.unionsHoldingGenerators":
    "unions holding generators are not supported yet",
  "unsupported.unionsHoldingInfer":
    "unions holding 'infer' are not supported yet",
  "unsupported.unionsHoldingPromises":
    "unions holding promises are not supported yet",
  "unsupported.valuesSentThroughDynAsyncGeneratorNext":
    "values sent through a 'Dyn' async generator's 'next' are not supported yet",
  "unsupported.yieldInsideMatchArms":
    "'yield' inside match arms are not supported yet",
  "unsupported.yieldStar": "'yield*' are not supported yet",
  "unsupported.yieldStatementsInFinally":
    "'yield' statements in a 'finally' are not supported yet",
  "unsupported.instantiationExpressionsOfNestedFunctions":
    "instantiation expressions of a nested function using locals of the function around it are not supported yet",
  "unsupported.tuplesWithElementsAfterRestInJsonParse":
    "tuples with elements after a rest element in 'JSON.parse' are not supported yet",
  "unsupported.staticBlocksInGenericClasses":
    "static blocks in generic classes are not supported yet",
  "unsupported.patternsPastTupleRest":
    "patterns reaching past the elements before a tuple's rest when more follow it; read the last with '.at(-1)' are not supported yet",
  "unsupported.forOfOverTupleTail":
    "'for...of' loops over a tuple with elements after its rest are not supported yet",
  "unsupported.restPatternsOtherThanName":
    "rest patterns other than a name are not supported yet",
  "unsupported.restPatternsOverParamFields":
    "rest patterns over a type parameter's or a recursive type's fields are not supported yet",
  "unsupported.spreadInTupleLiterals":
    "spread elements in tuple literals are not supported yet",
  "unsupported.jsonStringifyReplacerFunctions":
    "'JSON.stringify' replacer functions are not supported yet",
  "unsupported.structuredCloneOptions":
    "'structuredClone' options are not supported yet",
  "unsupported.namedClassExpressions":
    "class expressions with a name of their own are not supported yet",
  "unsupported.assertsThisTypePredicates":
    "'asserts this' type predicates are not supported yet",
  "unsupported.restParametersOnCFunctions":
    "rest parameters on C functions are not supported yet",
  "unsupported.optionalAndDefaultParametersOnRustMethods":
    "optional and default parameters on Rust methods are not supported yet",
  "unsupported.restAndComptimeParametersOnRustFunctions":
    "rest and comptime parameters on Rust functions are not supported yet",
  "unsupported.predicateKeepsNonMembers":
    "type predicates on a callback keeping elements other than some of the members of their union, as '{0}' is of '{1}', are not supported yet",
  "unsupported.optionalChainsReadingDefiniteField":
    "optional chains reading a field declared with '!' are not supported yet",
  "unsupported.genericMethodsOnUnion":
    "generic methods called on a union, as '{0}', are not supported yet",
  "unsupported.changingMethodsOnUnion":
    "methods changing or taking over 'this' called on a union, as '{0}', are not supported yet",
  "needless.clone":
    "'{0}' isn't needed after this, or the copy is only read, so the clone is needless; use '{0}' itself, as 'fishc lint --fix' does",
  "needless.loopClone":
    "the loop only reads '{0}', so it needn't loop over a clone; loop over '{0}' itself, as 'fishc lint --fix' does",
  "needless.concurrentAwaits":
    "these {0} awaits don't depend on one another, so they could run together, as in '{1}'; if they need to run in order, put '// fish-ignore-next-line C1' above the first",
  "needless.shellExec":
    "'exec' runs a command string through a shell; prefer 'execFile(file, args)', which runs the executable directly without a shell, or put '// fish-ignore-next-line G14' above this line when a shell is intended",
  "needless.shellExecDynamic":
    "'exec' runs a dynamic command string through a shell, which can inject shell syntax; use 'execFile(file, args)' so each argument is passed without a shell, or put '// fish-ignore-next-line G14' above this line when a shell is intended",
  "needless.mutParameter":
    "nothing changes through this parameter, so it needn't be a mutable borrow; take it as a 'Ref', as 'fishc lint --fix' does",
  "memo.target":
    "'@memo' marks a top-level function with a body, whose results it caches by its arguments",
  "memo.options":
    "'@memo' takes nothing, or its cache's size as a whole number above 0 written in place, as in '@memo({ max: 100 })'",
  "memo.generic":
    "a '@memo' function takes no type parameters, since one cache holds its results for every call; write it for the types it is called with",
  "memo.async":
    "'@memo' caches what a plain function gives, and an async function or a generator gives a new value each call; cache the plain function its result comes from",
  "memo.params":
    "a '@memo' function's parameters are plain names with written types and no defaults, as in 'n: i64', since its cache is keyed by them",
  "memo.mutParam":
    "a '@memo' function takes nothing as 'Mut<T>', since a call answered from its cache would skip the change; take it as 'Ref<T>' or owned",
  "memo.returns":
    "a '@memo' function writes the type it gives, an owned value its cache can hold, rather than 'void' or a reference",
  "memo.impure":
    "'{0}' is '@memo', so what it gives has to depend on its arguments alone, but here it {1}; drop '@memo' or move that out of it",
  "memo.impureThrough":
    "'{0}' is '@memo', so what it gives has to depend on its arguments alone, but the call of '{1}' here {2}; drop '@memo' or move that out of it",
  "memo.doesIo": "does I/O",
  "memo.readsClock": "reads the clock",
  "memo.readsRandom": "reads randomness",
  "memo.shares":
    "uses a value of type '{0}', which other code can share and change",
  "memo.outside": "calls '{0}', written outside Fish, which may do I/O",
  "memo.javascript": "calls into JavaScript, which may do I/O",
  "states.target":
    "'@states' marks a type alias of a union of classes, the states a value moves between, as in '@states type Door = Open | Closed'",
  "states.arguments":
    "'@states' takes no arguments, since each state's methods are its transitions; write it as '@states' above the type alias",
  "states.generic":
    "a '@states' union takes no type parameters, since its members are the classes this file declares; name those classes in it",
  "states.member":
    "each member of '{0}' is a class this file declares, since its methods returning a state are the transitions; declare this class here, or leave it out of the union",
  "startup.readBeforeMade":
    "'{0}' is read here before the start-up code makes it, since its value comes from running its initializer where it is declared; move this read after that declaration, or into main()",
  "startup.disposedBeforeMade":
    "this value's '[Symbol.dispose]' reads '{0}' as the scope ends, before the start-up code makes it, since its value comes from running its initializer where it is declared; move this scope after that declaration, or into main()",
  "startup.madeHere": "it is made here",
  "startup.wait":
    "a top-level const that awaits is made as a program starts, and a library has no start-up code; await it inside an exported async function instead",
  "embeds.flag":
    "'embed' is written in place as true or false, since the directory is read while compiling",
  "embeds.fingerprintFlag":
    "'fingerprint' is written in place as true or false, since fingerprinted files are hashed while compiling",
  "embeds.fingerprintNeedsEmbed":
    "'fingerprint: true' requires 'embed: true', since fingerprinted files are read and hashed while compiling",
  "embeds.prefixLiteral":
    'a fingerprinted static route is resolved while compiling, so name its prefix with a string written in place, as in router.static("/", "public", { embed: true, fingerprint: true })',
  "embeds.assetLiteral":
    'asset() is resolved while compiling, so name the file with a string written in place, as in asset("/app.js")',
  "embeds.assetNoMount":
    "unknown asset '{0}': no static directory is embedded with '{ embed: true, fingerprint: true }'",
  "embeds.assetMissing":
    "unknown asset '{0}': no fingerprinted static file matches this path",
  "embeds.assetAmbiguous":
    "ambiguous asset '{0}': multiple fingerprinted static directories contain this path; include the route prefix",
  "embeds.literal":
    'a directory embedded with \'{ embed: true }\' is read while compiling, so name it with a string written in place, as in router.static("/", "public", { embed: true })',
  "embeds.noFiles":
    "no file under '{0}' is listed under [comptime] reads in fish.toml; add a glob that matches them, as in reads = [\"{0}/**\"]",
  "embeds.noReads":
    "'{0}' is embedded from the files fish.toml lists under [comptime] reads, and this package lists none; add reads = [\"{0}/**\"] under [comptime]",
  "embeds.notDirectory":
    "'{0}' isn't a directory; name one relative to the directory holding fish.toml",
  "embeds.optionKind":
    "the options of an embedded directory are written as plain properties",
  "embeds.tooLarge":
    "the files under '{0}' are larger than the {1} MiB a binary may embed of one directory; serve it from disk, without 'embed'",
  "frontend.builtin":
    "'{0}' imports '{1}', one of Node's own modules, which a browser doesn't have; use a package written for the browser, or move that code to the server",
  "frontend.missing":
    "the frontend entry '{0}' that fish.toml names under [frontend] can't be read; name a .js or .ts file relative to the directory holding fish.toml",
  "frontend.tooLarge":
    "the frontend '{0}' and the files beside it are larger than the {1} MiB a binary may embed; serve the larger files from disk with router.static",
  "reads.cantRead": "'{0}' can't be read",
  "reads.linksOutside":
    "'{0}' links outside the package; comptime reads only the package's own files",
  "reads.missing": "'{0}' doesn't exist",
  "reads.notListed":
    "'{0}' isn't listed under [comptime] reads in fish.toml; add a glob that matches it, as in reads = [\"{0}\"]",
  "reads.notRelative":
    "'{0}' isn't a path inside the package; name it relative to the directory holding fish.toml",
  "reads.outside":
    "'{0}' is outside the package; comptime reads only the package's own files",
  "stuck.explain":
    "this error has held up {0} edits on this machine; 'fishc explain {1}' explains it",
  "stuck.explainAndFix":
    "this error has held up {0} edits on this machine; 'fishc explain {1}' explains it, and 'fishc fix' can apply a fix",
  "stuck.fix":
    "this error has held up {0} edits on this machine; 'fishc fix' can apply a fix",
};

// The other languages' catalogs, by lowercase language tag (`de`, `pt-br`). A catalog need not
// hold every message: one it lacks is shown in English.
export const CATALOGS: Record<string, Record<string, string>> = {};

// `template` with each `{n}` replaced by the n-th of `args`; a brace not around an argument's
// number is left as written.
export function filled(template: string, args: Ref<string[]>): string {
  return template.replace(/\{(\d+)\}/g, (m, n: string) => {
    const i = parseInt(n);
    return i !== undefined && i! < (args.length as i64)
      ? args[i! as usize]!
      : m;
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
  const tag = lang
    .split(".")[0]!
    .split("@")[0]!
    .replaceAll("_", "-")
    .toLowerCase();
  if (tag === "" || tag === "c" || tag === "posix") return [];
  const base = tag.split("-")[0]!;
  return base === tag ? [tag] : [tag, base];
}

// The message `key` with `args` in the language `lang` names, from `catalogs`, or undefined when
// no catalog for it holds the message.
export function translated(
  key: string,
  args: Ref<string[]>,
  lang: string,
  catalogs: Ref<Record<string, Record<string, string>>>,
): string | undefined {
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
export function translatedFound(
  key: string,
  args: Ref<string[]>,
  found: string,
  foundArgs: Ref<string[]>,
  lang: string,
  catalogs: Ref<Record<string, Record<string, string>>>,
): string | undefined {
  const head = translated(key, args, lang, catalogs);
  const tail = translated(found, foundArgs, lang, catalogs);
  const parts = [head ?? message(key, args), tail ?? message(found, foundArgs)];
  const whole = translated("parser.found", parts, lang, catalogs);
  if (head === undefined && tail === undefined && whole === undefined)
    return undefined;
  return whole ?? message("parser.found", parts);
}
