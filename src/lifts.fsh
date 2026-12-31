// What lifts each E0801 refusal, by its message's catalog key: the feature that will give the form
// a meaning, and what to write in its place until then. A feature is a stable title baked in here,
// so a refusal names it with nothing read from outside the compiler; a form Fish means to refuse,
// which no feature will lift, names none. `tests/unit/lifts.fsh` checks every refusal has a lift.

export type Lift = { feature?: string; today: string; keys: string[] };

export const LIFTS: Lift[] = [
  {
    today: "split the expression or function so it nests less deeply",
    keys: ["checker.stack"],
  },
  {
    feature: "Intersection types",
    today:
      "write the combined type out as one object type, or intersect only object types and interfaces",
    keys: [
      "unsupported.intersectionTypes",
      "unsupported.intersectionsClassWithOtherThanInterfaces",
      "unsupported.intersectionsInterfacesWithUnions",
      "unsupported.intersectionsWithArrays",
      "unsupported.intersectionsWithBrands",
      "unsupported.intersectionsWithClasses",
      "unsupported.intersectionsWithDynValues",
      "unsupported.intersectionsWithEnumMembers",
      "unsupported.intersectionsWithFixedArrays",
      "unsupported.intersectionsWithFunctionTypes",
      "unsupported.intersectionsWithFunctions",
      "unsupported.intersectionsWithGenerators",
      "unsupported.intersectionsWithInteriors",
      "unsupported.intersectionsWithJoinHandles",
      "unsupported.intersectionsWithMapsAndSets",
      "unsupported.intersectionsWithOtherUnions",
      "unsupported.intersectionsWithPrimitives",
      "unsupported.intersectionsWithPromises",
      "unsupported.intersectionsWithRawPointers",
      "unsupported.intersectionsWithRecursiveTypes",
      "unsupported.intersectionsWithReferences",
      "unsupported.intersectionsWithRegexes",
      "unsupported.intersectionsWithSemaphoresAndChannels",
      "unsupported.intersectionsWithSharedValues",
      "unsupported.intersectionsWithTemplateLiteralTypes",
      "unsupported.intersectionsWithTypeParameters",
      "unsupported.intersectionsWithUnions",
      "unsupported.intersectionsWithUnknown",
    ],
  },
  {
    feature: "Bounds on type parameters in full",
    today:
      "bound the type parameter by one interface that declares everything the body uses, or take the concrete type",
    keys: [
      "unsupported.boundsIntersectingClassWithMoreThan",
      "unsupported.brandTagsHoldingTypeParameters",
      "unsupported.callsOnTypeParameterValues",
      "places.heldAsSeveral",
      "unsupported.closureParametersInterfaceTypes",
    ],
  },
  {
    feature: "infer in every type position",
    today:
      "match 'infer' against an object type's properties or a function's parameters and result, or name the type directly",
    keys: [
      "unsupported.importTypesHoldingInfer",
      "unsupported.intersectionTypesHoldingInfer",
      "unsupported.tupleTypesHoldingInfer",
      "unsupported.typePredicatesHoldingInfer",
      "unsupported.unionsHoldingInfer",
      "unsupported.theseTypesHoldingInfer",
      "unsupported.templateLiteralHolesHoldingInferInside",
      "unsupported.inferPatternsMatchedAgainstTemplateLiteral",
      "unsupported.membersOtherThanPropertiesInInfer",
      "unsupported.restParametersOtherThanArgsAny",
    ],
  },
  {
    feature: "Template literal pattern types everywhere",
    today:
      "hold the value as a string there, and check its shape where it is made",
    keys: [
      "unsupported.templateLiteralPatternTypesInAsyncResults",
      "unsupported.templateLiteralPatternTypesInChannels",
      "unsupported.templateLiteralPatternTypesInClass",
      "unsupported.templateLiteralPatternTypesInClosure",
      "unsupported.templateLiteralPatternTypesInClosureResults",
      "unsupported.templateLiteralPatternTypesInEnum",
      "unsupported.templateLiteralPatternTypesInFunction",
      "unsupported.templateLiteralPatternTypesInInterface",
      "unsupported.templateLiteralPatternTypesInInterfaceFields",
      "unsupported.templateLiteralPatternTypesInJson",
      "unsupported.templateLiteralPatternTypesInNamedValues",
      "unsupported.templateLiteralPatternTypesInPromises",
    ],
  },
  {
    feature: "Optional chains through every call and read",
    today:
      "check the value against undefined first, as in 'if (x !== undefined)', then call or read it on the narrowed value",
    keys: [
      "expr.optionalChainCall",
      "unsupported.optionalCalls",
      "unsupported.optionalCallsFunctionsGivingPromise",
      "unsupported.optionalCallsInOptionalChain",
      "unsupported.optionalCallsMethodsGivingPromise",
      "unsupported.optionalCallsMethodsTakingObjectOver",
      "unsupported.optionalChainsCallingAbort",
      "unsupported.optionalChainsCallingAbortSignalMethods",
      "unsupported.optionalChainsCallingArrayMethods",
      "unsupported.optionalChainsCallingArrayMethodsThroughRef",
      "unsupported.optionalChainsCallingAsyncGeneratorNext",
      "unsupported.optionalChainsCallingAsyncMethodsThroughDyn",
      "unsupported.optionalChainsCallingAtomicMethods",
      "unsupported.optionalChainsCallingBufferMethods",
      "unsupported.optionalChainsCallingCellMethods",
      "unsupported.optionalChainsCallingCellUpdate",
      "unsupported.optionalChainsCallingGeneratorMethods",
      "unsupported.optionalChainsCallingGeneratorMethodsThroughRef",
      "unsupported.optionalChainsCallingJoin",
      "unsupported.optionalChainsCallingMethodsTakingDynOver",
      "unsupported.optionalChainsCallingMethodsThroughDyn",
      "unsupported.optionalChainsCallingMethodsThroughDynReference",
      "unsupported.optionalChainsCallingMethodsThroughRc",
      "unsupported.optionalChainsCallingNamed",
      "unsupported.optionalChainsCallingNamedMethods",
      "unsupported.optionalChainsCallingNamedMethodsThroughRef",
      "unsupported.optionalChainsCallingNamedOnArrays",
      "unsupported.optionalChainsCallingNamedOnTypedArrays",
      "unsupported.optionalChainsCallingRawPointerMethods",
      "unsupported.optionalChainsCallingSetMethods",
      "unsupported.optionalChainsCallingShutdown",
      "unsupported.optionalChainsCallingTaskGroupMethods",
      "unsupported.optionalChainsCallingTcpStreamMethods",
      "unsupported.optionalChainsCallingUdpSocketMethods",
      "unsupported.optionalChainsCallingWeakMethods",
      "unsupported.optionalChainsIndexingThroughReference",
      "unsupported.optionalChainsReadingDictionary",
      "unsupported.optionalChainsReadingIsFinished",
      "unsupported.optionalChainsReadingTypedArrayProperties",
      "unsupported.optionalChainsThroughDyn",
      "unsupported.optionalChainsThroughNamedValues",
      "unsupported.optionalChainsThroughSharedValues",
      "unsupported.optionalChainsReadingDefiniteField",
      "unsupported.optionalIndexExpressions",
      "unsupported.optionalIndexExpressionsOnFixedArrays",
    ],
  },
  {
    feature: "Moves through every place",
    today:
      "check for undefined first, then move or '.clone()' the part from the narrowed value, or move the fields you need one by one",
    keys: [
      "moves.optionalChain",
      "moves.optionalChainElement",
      "moves.leftBehind",
      "transfers.assignedConverted",
      "transfers.movedFromFewerFields",
      "transfers.movedFromUnion",
      "transfers.partOfNeverCopied",
      "unsupported.pipesOverFieldGetterProvides",
      "expr.pipeReference",
      "moves.keepInCapture",
      "moves.keepThroughReference",
    ],
  },
  {
    feature: "Functions as values in every form",
    today:
      "pass an arrow that calls the function by its name, as in '(x) => f(x)'",
    keys: [
      "unsupported.functionsTakingFunctionsUsedValues",
      "unsupported.functionsWithComptimeParametersAsValues",
      "unsupported.functionsWithDefaultsAsValues",
      "unsupported.functionsWithRestParametersAsValues",
      "unsupported.classesTakingFunctionsUsedValues",
      "unsupported.classesThrowUsedValues",
      "unsupported.classesWithComptimeParametersAsValues",
      "unsupported.classesWithDefaultsAsValues",
      "unsupported.classesWithRestParametersAsValues",
      "expr.overloadedValue",
      "expr.localFunctionByName",
      "unsupported.callbacksByName",
      "expr.constFunctionValue",
    ],
  },
  {
    feature: "Method values on any receiver",
    today:
      "put the object in a const first, as in 'const o = ...', then take the method from 'o'",
    keys: ["expr.methodValuePlace", "expr.bindPlace"],
  },
  {
    today:
      "take the value's own type, with the same '| null' if it has one, or keep an object holding the 'Cell' behind an 'Rc', or one holding the 'Lock' or 'Atomic' behind a 'shared'",
    keys: ["places.partLentAsCopy"],
  },
  {
    feature: "References given by match",
    today:
      "give a copy with '.clone()' or a field of it, or match on a value just made to move its parts out",
    keys: ["expr.matchReference", "expr.matchReferenceHandle"],
  },
  {
    feature: "Arguments bound with .bind",
    today: "write an arrow, as in '(x) => f.call(o, 1, x)'",
    keys: ["unsupported.bindArguments"],
  },
  {
    feature: "Functions held in fields, arrays, maps and unions",
    today:
      "give the place a function type with no defaults, as in 'f: (x: i64) => i64', or hold a class instance whose method does the work",
    keys: [
      "unsupported.functionsStoredInFields",
      "unsupported.functionsStoredInObjects",
      "unsupported.arraysFunctions",
      "unsupported.unionsHoldingFunctions",
      "unsupported.referencesToFunctions",
      "unsupported.functionsReturnedWithoutFunctionReturnType",
      "unsupported.closuresHoldingDisposableAsValues",
      "expr.storedDefaults",
    ],
  },
  {
    feature: "Generic function values",
    today:
      "call the generic function by its name, or pass an arrow that calls it with its type arguments written out, as in '(x: i64) => f<i64>(x)'",
    keys: [
      "unsupported.callsGenericFunctionValueIsntName",
      "unsupported.callsGenericFunctionValueReadThrough",
      "unsupported.genericFunctionTypesThrow",
      "unsupported.genericFunctionTypesTypeArguments",
      "unsupported.mapsGenericFunctions",
      "unsupported.genericFunctionsWithComptimeParametersAsValues",
      "unsupported.genericFunctionsWithDefaultsAsValues",
      "unsupported.genericFunctionsWithRestParametersAsValues",
      "unsupported.genericMethodsUsedValues",
      "unsupported.bindingGenericFunctions",
      "unsupported.instantiationExpressions",
      "unsupported.instantiationExpressionsAnythingButGenericFunction",
      "unsupported.genericConstructorTypes",
    ],
  },
  {
    feature: "Types of generic declarations",
    today:
      "write the instance's type out, as in '(x: i64) => i64', or wrap the generic in a function for one type and take that one's type",
    keys: [
      "check.typeofGeneric",
      "check.typeofGenericClass",
      "check.constructorParametersGeneric",
    ],
  },
  {
    feature: "Nested functions in full",
    today:
      "declare the function at the top level of the file and pass it what it uses from the function around it",
    keys: [
      "unsupported.genericNestedFunctions",
      "unsupported.nestedGeneratorFunctions",
      "unsupported.nestedFunctionsWithoutBody",
      "unsupported.nestedMacros",
      "unsupported.asyncNestedFunctionsCallThemselves",
      "unsupported.instantiationExpressionsOfNestedFunctions",
    ],
  },
  {
    feature: "Abstract classes held as values",
    today:
      "hold a concrete class there, or an interface every class implements",
    keys: ["resolve.holdsAbstract"],
  },
  {
    feature: "Static members of generic classes",
    today:
      "keep the shared state in a top-level const beside the class, and a top-level function for a static accessor",
    keys: ["unsupported.staticBlocksInGenericClasses"],
  },
  {
    feature: "Generics across packages and foreign code",
    today:
      "call a non-generic wrapper for the types you use, written in the package's own language and exported from it",
    keys: [
      "unsupported.genericClassesPackage",
      "unsupported.genericMethodsPackageTypes",
      "unsupported.genericCFunctions",
    ],
  },
  {
    feature: "C and Rust functions in full",
    today:
      "wrap the foreign function in a Fish function taking the parameters you need, and use the wrapper",
    keys: [
      "unsupported.cFunctionsAsValues",
      "unsupported.rustFunctionsAsValues",
      "unsupported.restOptionalAndDefaultParametersOn",
      "unsupported.restOptionalDefaultAndComptimeParameters",
      "unsupported.rawReadsAndWrites",
      "unsupported.restParametersOnCFunctions",
      "unsupported.optionalAndDefaultParametersOnRustMethods",
      "unsupported.restAndComptimeParametersOnRustFunctions",
    ],
  },
  {
    feature: "Calling JsValues",
    today:
      "read the property into a const, change it and assign it back, pass rest arguments as one array, or call a function the package exports that uses the value",
    keys: [
      "unsupported.compoundAssignmentsToPackageProperties",
      "unsupported.restParametersOnPackageFunctions",
      "expr.jsReadFunction",
      "expr.jsReadPromise",
      "modules.reexportAllPackage",
    ],
  },
  {
    feature: "Dyn in full",
    today:
      "take a type parameter bounded by the interface instead of a Dyn, or box the value it was made from",
    keys: [
      "unsupported.dynMethodsGivingPromiseIsntAsync",
      "unsupported.asyncMethodsTakingObjectOverThrough",
      "unsupported.disposablesInDyn",
      "expr.dynFromDyn",
    ],
  },
  {
    feature: "References held in any value",
    today:
      "hold an owned value or a '.clone()' there, or keep the index or the key and read through the value that owns it",
    keys: [
      "unsupported.arraysFilledWithReferences",
      "unsupported.enumMembersHoldingReferences",
      "unsupported.errorsHoldingReferences",
      "unsupported.fixedArraysMutableReferences",
      "unsupported.mapsReferences",
      "unsupported.optionsHoldingReferences",
      "unsupported.referencesToReferences",
      "unsupported.topLevelConstsHoldingReferences",
      "resolve.holdsReference",
      "resolve.unionBareReferences",
      "unsupported.spreadsValuesHoldingReferences",
      "unsupported.spreadsOwnedValuesIntoArraysReferences",
      "unsupported.spreadsArraysMutableReferences",
      "expr.referenceParameter",
    ],
  },
  {
    feature: "Arrays of mutable references in full",
    today:
      "loop over 'xs.values()' or 'xs.entries()', or over the indexes with a counting 'for' reading 'xs[i]'",
    keys: [
      "unsupported.callsOnArraysOfMutableReferences",
      "unsupported.forLoopsOverArraysMutableReferences",
    ],
  },
  {
    feature: "Closures and async functions giving references",
    today:
      "give back an owned value or a '.clone()', or the index of what you would have pointed to",
    keys: [
      "unsupported.closuresReturningReferences",
      "unsupported.closuresPointCapturedReferencesElsewhere",
      "unsupported.asyncFunctionsGivingReferences",
      "unsupported.referencesConvertValueInsideAsyncFunctions",
    ],
  },
  {
    feature: "Generators yielding references",
    today:
      "yield owned values or clones, or the indexes into a collection the caller holds",
    keys: [
      "unsupported.generatorsYieldingReferences",
      "unsupported.generatorsReturningReferences",
      "unsupported.referencesPassedIntoGenerators",
      "unsupported.referencesSentIntoGenerators",
    ],
  },
  {
    feature: "await and yield anywhere in an expression",
    today:
      "give the awaited or yielded value a name of its own first, as in 'const x = await f();', then use 'x'",
    keys: [
      "expr.awaitHere",
      "expr.yieldHere",
      "expr.pauseMayChange",
      "control.awaitAssign",
      "control.yieldAssign",
      "control.pausingMatch",
      "unsupported.awaitInsideMatchArms",
      "unsupported.yieldInsideMatchArms",
      "unsupported.forAwaitLoopsInsideMatchArms",
    ],
  },
  {
    today:
      "read what this statement needs into a 'const' before it, or assign the variable after the wait",
    keys: [
      "expr.pauseReassigns",
      "expr.pauseReassignsCallee",
      "expr.pauseReassignsReference",
    ],
  },
  {
    feature: "await and yield in try with finally",
    today:
      "do the awaiting in a 'try' with only a 'catch' and run the cleanup after it, or give a class an async '[Symbol.asyncDispose]()' and hold it with 'await using'",
    keys: [
      "unsupported.awaitStatementsInTryWithFinally",
      "unsupported.awaitStatementsInFinally",
      "unsupported.forAwaitLoopsInTryWith",
      "unsupported.yieldStatementsInFinally",
    ],
  },
  {
    feature: "Async generators in full",
    today:
      "yield the final value as the last item, and send values to the generator through a Channel",
    keys: [
      "unsupported.asyncGeneratorReturnValues",
      "unsupported.valuesSentThroughDynAsyncGeneratorNext",
    ],
  },
  {
    feature: "yield*",
    today: "loop over the inner generator with 'for...of' and yield each value",
    keys: ["unsupported.yieldStar"],
  },
  {
    feature: "Promises passed to callbacks and parameters",
    today:
      "await each value in a 'for...of' loop, or 'await Promise.all(...)' over the calls, and pass the awaited values on",
    keys: [
      "expr.arrayCallbackPromise",
      "expr.callbackPromise",
      "unsupported.awaitsPromiseTParameters",
      "unsupported.combinersOverThrowingPromiseArrays",
    ],
  },
  {
    feature: "Unions holding generators and promises",
    today:
      "run the generator or await the promise first, and hold what it gives in the union",
    keys: [
      "unsupported.unionsHoldingGenerators",
      "unsupported.unionsHoldingPromises",
    ],
  },
  {
    feature: "Throwing functions and accessors in every position",
    today:
      "catch the error inside and give a union of the value and the error, or make it a method that throws",
    keys: [
      "unsupported.interfaceMethodsGivingPromiseThrow",
      "unsupported.accessorsThrow",
      "expr.throwingInitializer",
    ],
  },
  {
    feature: "Overloads of every function kind",
    today:
      "give each signature a function of its own name, or take a union parameter and narrow it in the body",
    keys: ["unsupported.staticMethodOverloadsInUnnamedClasses"],
  },
  {
    feature: "Call and construct signatures",
    today:
      "use a function type, as in '(x: i64) => T', or a function that calls 'new' for you",
    keys: [
      "unsupported.callSignatures",
      "unsupported.constructSignatures",
      "unsupported.constructorTypes",
      "unsupported.abstractConstructorTypes",
    ],
  },
  {
    feature: "Interfaces in full",
    today:
      "declare the methods in an interface the class implements, and give an optional part as a field holding an Option",
    keys: [
      "unsupported.methodsInObjectTypes",
      "unsupported.accessorsInObjectTypes",
      "unsupported.settersInInterfaces",
      "unsupported.optionalMethods",
      "unsupported.methodsAndAccessorsInDictionary",
      "unsupported.optionalStaticMembersInInterfaces",
      "unsupported.genericStaticMembersInInterfaces",
    ],
  },
  {
    feature: "Rest parameters everywhere",
    today:
      "take the values as one array parameter, as in 'xs: i64[]', and pass an array literal",
    keys: [
      "unsupported.restParametersInFunctionTypes",
      "unsupported.restParametersInInterfaceMethods",
      "unsupported.restParametersOnArrowFunctions",
      "unsupported.restParametersInGenericFunctionTypes",
      "unsupported.restParametersInGenericInterfaceMethods",
      "check.abstractRest",
    ],
  },
  {
    feature: "Default parameter values in full",
    today:
      "make the parameter optional with '?' and give the default in the body, as in 'const n = x ?? 1'",
    keys: [
      "unsupported.defaultParameterValues",
      "resolve.defaultParamType",
      "resolve.nullableDefault",
      "defaults.propertyDefault",
      "defaults.comptimeDefault",
    ],
  },
  {
    feature: "Comptime in full",
    today:
      "take the value as an ordinary parameter, or as comptime on a plain top-level function the closure or async function calls",
    keys: [
      "unsupported.comptimeParametersOnAsyncFunctionsAnd",
      "unsupported.comptimeParametersOnClosures",
      "unsupported.comptimeExpressions",
    ],
  },
  {
    feature: "Destructuring in full",
    today:
      "name the value, then read each part into a const of its own, as in 'const a = v.a;'",
    keys: [
      "unsupported.destructuringPatterns",
      "unsupported.destructuringPatternsHere",
      "unsupported.nestedDestructuringPatterns",
      "unsupported.defaultsInDestructuringPatterns",
      "unsupported.defaultsInArrayPatternsOverBorrowed",
      "unsupported.computedKeysInPatterns",
      "unsupported.holesInArrayPatterns",
      "unsupported.restPatterns",
      "unsupported.restPatternsAfterMovedRestElements",
      "unsupported.restPatternsOffTupleRest",
      "unsupported.restPatternsOtherThanName",
      "unsupported.restPatternsOverInterfaceFields",
      "unsupported.restPatternsOverParamFields",
      "destructuring.restOverUnion",
      "unsupported.objectPatternsReadingFieldGetterProvides",
      "unsupported.patternsOfKind",
      "unsupported.patternsPastTupleRest",
      "destructuring.onlyTuples",
      "defaults.destructuredDefault",
      "expr.matchTuplePattern",
      "unsupported.alternativesBindingNames",
    ],
  },
  {
    feature: "for...in",
    today:
      "declare the loop variable in the head, as in 'for (const k in o)', and assign it to the outer variable inside the loop",
    keys: ["unsupported.forInLoopsOverVariableDeclared"],
  },
  {
    feature: "Loop heads in full",
    today:
      "declare the loop variable in the head, as in 'for (const x of xs)', and assign it to the outer variable inside the loop",
    keys: [
      "unsupported.loopsWhoseLeftSideIsntDeclaration",
      "unsupported.forLoopsOverVariableDeclaredOutside",
      "control.forOfHead",
    ],
  },
  {
    feature: "Tuple types in full",
    today:
      "use an object type with named fields, or an array of one element type, and read the parts by name or index",
    keys: [
      "unsupported.tupleTypes",
      "unsupported.tupleTypesWithBothOptionalAnd",
      "unsupported.tuplesWithElementsAfterRestInJsonParse",
      "unsupported.spreadElementsInTupleLiterals",
      "unsupported.spreadInTupleLiterals",
      "unsupported.spreadElementsInFixedArrayLiterals",
      "unsupported.forLoopsOverTupleWhoseElements",
      "unsupported.forOfOverTupleTail",
    ],
  },
  {
    feature: "Spread in full",
    today:
      "pass the array itself to a rest parameter, or build the result with 'push' in a loop",
    keys: ["unsupported.spreadElements", "expr.concatSpread"],
  },
  {
    feature: "Object literals in full",
    today:
      "list each field by name, and declare a class for an object with methods or accessors",
    keys: [
      "unsupported.accessorsBesideSpreadOrComputedKey",
      "unsupported.methodsBesideSpreadOrComputedKey",
      "unsupported.computedPropertyNames",
    ],
  },
  {
    feature: "Array holes",
    today:
      "write every element, with an Option element type for the missing ones",
    keys: ["unsupported.holesInArrayLiterals"],
  },
  {
    feature: "Abstract members",
    today: "declare the members in an interface each class implements",
    keys: [
      "unsupported.abstractMembers",
      "unsupported.optionalAbstractFields",
      "unsupported.accessorsWithoutBody",
    ],
  },
  {
    feature: "Class member forms in full",
    today:
      "declare the field in the class body and assign it in the constructor, use 'private' in place of a '#' name, and a top-level const for static setup",
    keys: [
      "unsupported.parameterProperties",
      "unsupported.definiteAssignmentAssertions",
      "unsupported.modifiers",
      "unsupported.staticBlocks",
      "unsupported.privateNames",
      "expr.definiteUpdate",
    ],
  },
  {
    feature: "super in every position",
    today:
      "call 'super.m()' directly in a method, and give a closure what it needs from the base through a const",
    keys: ["unsupported.superExpressions", "unsupported.superInClosures"],
  },
  {
    feature: "Receivers in full",
    today:
      "write 'this: Ref<this>', 'this: Mut<this>' or 'this: Own<this>', or take the value as an ordinary parameter",
    keys: [
      "unsupported.receiversOtherThanThisRefThis",
      "unsupported.thisParameters",
    ],
  },
  {
    feature: "Type predicates",
    today:
      "return a boolean, and narrow with 'typeof', 'instanceof' or a discriminant check where it is called",
    keys: [
      "unsupported.typePredicates",
      "unsupported.assertionSignatures",
      "unsupported.thisTypePredicates",
      "unsupported.assertsThisTypePredicates",
      "unsupported.predicateKeepsNonMembers",
    ],
  },
  {
    feature: "Class expressions",
    today: "declare the class at the top level of the file and use its name",
    keys: [
      "unsupported.baseClassExpressions",
      "unsupported.classExpressions",
      "unsupported.namedClassExpressions",
    ],
  },
  {
    feature: "Symbol members",
    today:
      "give the method an ordinary name, and clean up in a class's '[Symbol.dispose]()' method, which runs when an instance is dropped",
    keys: [
      "unsupported.symbolMembers",
      "unsupported.symbolDisposeMembersOtherThanClass",
      "unsupported.symbolAsyncDisposeMembersOtherThanClass",
    ],
  },
  {
    feature: "Local declarations in full",
    today: "move the declaration to the top level of the file",
    keys: [
      "unsupported.localClasses",
      "unsupported.localEnums",
      "unsupported.localInterfaces",
      "unsupported.localTypeAliases",
      "unsupported.ambientDeclarations",
      "unsupported.imports",
      "unsupported.exports",
    ],
  },
  {
    feature: "Namespaces",
    today:
      "reach the namespace's members by name, as in 'ns.name', and give it another name where it clashes",
    keys: ["unsupported.namespaces", "namespaces.sharedName"],
  },
  {
    feature: "Namespace imports",
    today: "import the names you use, as in 'import { a, b } from \"./file\"'",
    keys: [
      "modules.namespaceImport",
      "modules.importEquals",
      "unsupported.namespaceReExportsExportNameFrom",
      "unsupported.dynamicImports",
      "unsupported.importTypes",
    ],
  },
  {
    feature: "import.meta in full",
    today:
      "read 'import.meta' through the members it has, such as 'import.meta.path' or 'import.meta.dir'",
    keys: ["unsupported.metaProperties", "expr.importMeta"],
  },
  {
    feature: "Function expressions",
    today:
      "write an arrow function, or declare the function at the top level of the file",
    keys: [
      "unsupported.functionExpressions",
      "unsupported.generatorFunctionExpressions",
      "unsupported.namedFunctionExpressionsCallingThemselvesAnywhere",
      "unsupported.namedFunctionExpressionsWhoseBodyDeclares",
    ],
  },
  {
    feature: "Assignments as values",
    today:
      "write the assignment as a statement of its own, then read the variable",
    keys: ["expr.nullishAssignStatement", "control.nullishAssignTarget"],
  },
  {
    feature: "Comma expressions",
    today:
      "write each expression as a statement of its own, and use the last one as the value",
    keys: ["unsupported.commaExpressionsUsedAsValues"],
  },
  {
    feature: "debugger statements",
    today: "set a breakpoint under 'fishc debug' instead",
    keys: ["unsupported.debuggerStatements"],
  },
  {
    feature: "Indexing by a key known at run time",
    today:
      "declare the type as 'Record<string, T>', or keep the values in a Map",
    keys: [
      "unsupported.indexedAccessExpressions",
      "unsupported.indexSignatures",
      "unsupported.indexSignaturesBesideOtherMembers",
      "unsupported.readonlyIndexSignatures",
    ],
  },
  {
    feature: "Type operators and literal types in full",
    today:
      "name the type itself, or declare a type alias for it, as in 'type Id = string'",
    keys: [
      "unsupported.operatorTypes",
      "unsupported.literalTypesThisKind",
      "unsupported.typeofTypesOtherThanVariableTop",
      "check.typeofParam",
      "unsupported.arrayWithoutOneTypeArgument",
      "unsupported.undefinedForm",
    ],
  },
  {
    feature: "typeof of any expression",
    today: "store the value in a const and take 'typeof' of that",
    keys: ["expr.typeofValue"],
  },
  {
    feature: "Operators in full",
    today:
      "call the method or the function the operator stands for, or write it with the operators Fish has",
    keys: ["expr.operatorUnsupported"],
  },
  {
    feature: "The pipe's topic in every position",
    today:
      "use the topic only on the right side of '|>', or give the value a name with a const",
    keys: ["unsupported.topicReferences"],
  },
  {
    feature: "Tagged templates",
    today:
      "give a tag its strings as 'comptime strings: TemplateStringsArray', or call a function with the template's parts",
    keys: ["unsupported.taggedTemplates"],
  },
  {
    feature: "Decorators",
    today:
      "write a macro of the decorator's name, or call the wrapping function directly",
    keys: ["unsupported.decorators", "macros.memberParamDecorators"],
  },
  {
    feature: "Value equality for objects",
    today: "compare the fields you care about one by one",
    keys: ["unsupported.comparisonsObjects"],
  },
  {
    feature: "JSON.parse revivers and JSON.stringify replacers",
    today:
      "change the value before 'JSON.stringify' or after 'JSON.parse<T>', and indent the text yourself",
    keys: [
      "unsupported.jsonParseRevivers",
      "unsupported.jsonStringifyReplacerAndIndentArguments",
      "unsupported.jsonStringifyReplacerFunctions",
      "expr.formatJson",
    ],
  },
  {
    feature: "Options of std's calls in full",
    today:
      "call it with the value alone, and do the rest in code around the call",
    keys: [
      "unsupported.structuredCloneOptions",
      "expr.inspectOptions",
      "parseargs.strictFalse",
      "parseargs.tokens",
      "expr.inspectOptionsPlace",
      "expr.inspectOption",
      "expr.inspectOptionShape",
    ],
  },
  {
    feature: "The rest of std's built-ins",
    today:
      "use one of the members the message lists, or write the function in Fish over the ones it has",
    keys: [
      "expr.bufferMethodUnsupported",
      "expr.bufferStaticUnsupported",
      "expr.clockUnsupported",
      "expr.mathNoFunction",
      "modules.streamMember",
    ],
  },
  {
    feature: "Method calls on unions in full",
    today:
      "narrow the value to one member with 'instanceof' first, then call the method on the narrowed value",
    keys: [
      "unsupported.genericMethodsOnUnion",
      "unsupported.changingMethodsOnUnion",
    ],
  },
  {
    feature: "Built-in checks through references",
    today:
      "call it on the value itself where it is held, or on a '.clone()' of it",
    keys: [
      "unsupported.errorIsErrorThroughReferences",
      "unsupported.isRawJsonThroughReferences",
    ],
  },
  {
    feature: "Lane-wise integer division",
    today: "divide each lane in a loop over its elements",
    keys: ["unsupported.laneWiseIntegerDivision"],
  },
  {
    // Fish's own rules: the form means something else in Fish, or nothing, and no planned feature changes that.
    today: "write it the way the message shows",
    keys: [
      "resolve.countedReference",
      "resolve.constTypeParam",
      "unions.inLiteralKey",
      "namespaces.notValue",
      "namespaces.notValueOrType",
      "namespaces.onlyDeclarations",
      "expr.lazyTopLevel",
      "check.lazyInitializer",
      "startup.wait",
      "check.genericArrowConstType",
      "control.constFunctionArrow",
      "expr.onabortSet",
      "expr.onabortStatement",
      "expr.voidValue",
      "expr.dictionaryEntryUpdate",
      "expr.dictionaryWriteStatement",
      "expr.lengthWriteStatement",
      "modules.dynamicPath",
      "modules.dynamicUnbound",
      "modules.wholeModuleType",
      "modules.typeofWholeModule",
      "modules.workerPath",
      "modules.workerPoolPath",
      "modules.workerMain",
    ],
  },
];

const BY_KEY = byKey();

function byKey(): Map<string, usize> {
  let m = new Map<string, usize>();
  for (let i: usize = 0; i < LIFTS.length; i++)
    for (const k of LIFTS[i]!.keys) m.set(k, i);
  return m;
}

// The help line under an E0801 refusal raised with catalog key `key`: the feature that lifts it
// and what to write until then; undefined for a key with no lift recorded.
export function liftHelp(key: string): string | undefined {
  const i = BY_KEY.get(key);
  if (i === undefined) return undefined;
  const feature = LIFTS[i!]!.feature;
  const today = LIFTS[i!]!.today;
  return feature === undefined
    ? `help: no planned feature lifts this, since Fish means it this way; ${today}`
    : `help: '${feature!}' lifts this; until then, ${today}`;
}

// What 'fishc explain E0801' lists: each feature, what it lifts by count, and what to write today.
export function liftsExplained(): string {
  let lines: string[] = [
    "What lifts each form, and what to write until then:",
    "",
  ];
  for (const l of LIFTS) {
    if (l.feature === undefined) continue;
    lines.push(
      `- ${l.feature!} (${l.keys.length} ${l.keys.length === 1 ? "form" : "forms"}): ${l.today}`,
    );
  }
  return lines.join("\n");
}
