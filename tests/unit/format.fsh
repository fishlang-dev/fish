// The formatter, table by table: each table reports every snippet that went wrong with what was
// expected and what came. Trees are compared through programShape, which leaves out spans and ids.
import { CompileError } from "../../src/diag.fsh";
import { parse, parseWithComments } from "../../src/parser.fsh";
import { assertSameProgram, format, programShape } from "../../src/printer.fsh";
import { formatRange } from "../../src/fmt.fsh";
import { linear, same } from "./support.fsh";

function check(failed: Ref<string[]>): void {
  assert(failed.length === 0, failed.join("\n\n"));
}

function wrong(
  failed: Mut<string[]>,
  code: string,
  what: string,
  want: string,
  got: string,
): void {
  failed.push(
    `${JSON.stringify(code)} ${what}:\n--- expected\n${want}\n--- got\n${got}`,
  );
}

// `code` formatted, or the error formatting it threw, which no expected text holds.
function formatted(code: string): string {
  try {
    return format(code);
  } catch (e) {
    return `<format threw: ${e.message}>`;
  }
}

// The tree of `code` without its spans and ids, or the parse error, to compare a program with its
// formatted text.
function shape(code: string): string {
  try {
    return programShape(parse(code, { last: 0 }));
  } catch (e) {
    return `<parse threw: ${e.message}>`;
  }
}

// The comments of `code` as written, trimmed, in order, or the parse error.
function texts(code: string): string[] {
  try {
    let out: string[] = [];
    const parsed = parseWithComments(code, { last: 0 });
    for (const c of parsed.comments) out.push(c.text.trim());
    return out;
  } catch (e) {
    return [`<parse threw: ${e.message}>`];
  }
}

// Each snippet, valid TypeScript, formats to text that parses back to the same tree and formats
// again unchanged.
function agree(cases: string[], _parser: string = "typescript"): void {
  roundTrip(cases);
}

// Where Fish prints a form its own way: each row gives the code, our text and the reason.
function differ(
  cases: [string, string, string][],
  _parser: string = "typescript",
): void {
  let failed: string[] = [];
  for (let i: usize = 0; i < cases.length; i++) {
    const code = cases[i]![0];
    const ours = cases[i]![1];
    const got = formatted(code);
    if (got !== ours) wrong(failed, code, "formats wrongly", ours, got);
  }
  check(failed);
}

// Each snippet formats to text that parses back to the same tree, and formats again unchanged.
function roundTrip(cases: string[]): void {
  let failed: string[] = [];
  for (const code of cases) {
    const out = formatted(code);
    if (shape(out) !== shape(code))
      wrong(
        failed,
        code,
        "parses back to another tree",
        shape(code),
        shape(out),
      );
    const again = formatted(out);
    if (again !== out)
      wrong(failed, code, "formats differently again", out, again);
  }
  check(failed);
}

// Each snippet formats keeping its comments, in order and with the same text, to a program that
// parses back to the same tree and formats again unchanged.
function keepsComments(cases: string[]): void {
  let failed: string[] = [];
  for (const code of cases) {
    const out = formatted(code);
    if (texts(out) !== texts(code))
      wrong(
        failed,
        code,
        "loses or reorders its comments",
        texts(code).join("\n"),
        texts(out).join("\n"),
      );
    if (shape(out) !== shape(code))
      wrong(
        failed,
        code,
        "parses back to another tree",
        shape(code),
        shape(out),
      );
    const again = formatted(out);
    if (again !== out)
      wrong(failed, code, "formats differently again", out, again);
  }
  check(failed);
}

// The comments of `code` as written, sorted, one per line, or the parse error.
function sortedTexts(code: string): string {
  try {
    let out: string[] = [];
    const parsed = parseWithComments(code, { last: 0 });
    for (const c of parsed.comments) out.push(c.text);
    out.sort();
    return out.join("\n");
  } catch (e) {
    return `<parse threw: ${e.message}>`;
  }
}

// Each case gives the exact text expected, which must also format to itself.
function golden(cases: [string, string][]): void {
  let failed: string[] = [];
  for (const c of cases) {
    const got = formatted(c[0]);
    if (got !== c[1]) wrong(failed, c[0], "formats wrongly", c[1], got);
    const again = formatted(c[1]);
    if (again !== c[1])
      wrong(failed, c[1], "doesn't format to itself", c[1], again);
  }
  check(failed);
}

test("identifiers, literals, declarations, returns, blocks and functions format to text that parses back the same and formats again unchanged", () => {
  agree([
    "x",
    "a;b;c",
    "const a=1",
    "let a",
    "var a=true,b=false",
    "let a,b,c",
    "let a=1,b",
    "const s='plain'",
    "const s='a\"b'",
    `const s="it's"`,
    `const s='both " and \\' here'`,
    `const s="\\'"`,
    `const s='\\a\\n\\u0041'`,
    String.raw`const s='it\'s'`,
    String.raw`const s='a\"b'`,
    String.raw`const s="a\"b"`,
    String.raw`const s="\"\"'"`,
    String.raw`const s='\d'`,
    String.raw`const s='a"b\'c'`,
    "const n=0XAB",
    "const n=1.50",
    "const n=1E5",
    "const n=1.0e+05",
    "const n=.5",
    "const n=1_000_000",
    "const n=0B1010",
    "const n=0XABn",
    "const n=null",
    "function f(){}",
    "function f(a,b){return a}",
    "async function* g(){return}",
    "function f(){{const a=1}}",
    `function ${"long".repeat(10)}(${"parameter".repeat(3)}, ${"another".repeat(4)}){}`,
    "",
  ]);
});

test("unary, update, binary and logical operators format to text that parses back the same and formats again unchanged", () => {
  agree([
    "-x;+y;!z;~w",
    "typeof x === 'string'",
    "void 0",
    "delete o[k]",
    "i++;--i;i--;++i",
    "- -x; + +x; -(-x); +(-x); - --x; + ++x",
    "-(x!)",
    "(++x)!",
    "typeof (a + b)",
    "(typeof a) + b",
    "(-a) in b",
    "!a instanceof B",
    "-(a + b)",
    "!(a && b)",
    "a+b*c",
    "(a+b)*c",
    "a%b*c",
    "a*b%c",
    "a*b/c",
    "a + b - c",
    "a - (b - c)",
    "a + (b - c)",
    "(-x)**2",
    "a**b**c",
    "(a**b)**c",
    "a == b == c",
    "a << b << c",
    "a | b | c",
    "a & b | c",
    "x = a < b == c < d",
    "x = a instanceof B && c in d",
    "a && b || c",
    "a || b && c",
    "a ?? (b || c)",
    "(a ?? b) || c",
    "f(a ?? b)",
    "#x in o",
    "const result = someCondition && anotherCondition || yetAnotherCondition && theLastConditionInTheChain",
    "const total = firstValue + secondValue + thirdValue + fourthValue + fifthValue + sixthValue + seventh",
    "someFunctionName(firstArgument + secondArgument + thirdArgument + fourthArgument + fifth)",
    'const isValid = typeof someValue === "string" && someValue.length > 0 && someValue.length < 100;',
    "const isValid = (typeof someValue === 'string' && someValue.length > 0) || someValue.length < 100 || other;",
    "const x = someVeryLongIdentifierNameNumberOne ?? someVeryLongIdentifierNameNumberTwo ?? fallback;",
    "const x = (someVeryLongIdentifierNameNumberOne ?? someVeryLongIdentifierNameNumberTwo) || other;",
    "typeof someVeryLongIdentifierNameNumberOne === 'undefined' || someVeryLongIdentifierName === null;",
    "const percentage = (someVeryLongNumeratorValue / someVeryLongDenominatorValue) * 100 + offset;",
    "const value = (someVeryLongNumeratorValue % someVeryLongDenominatorValue) * multiplier + off;",
    "const value = someVeryLongNumeratorValue % someVeryLongDenominatorValue + someOtherValueHere1;",
    "const flags = someFlagValueNumberOne | someFlagValueNumberTwo | someFlagValueNumberThree | four;",
    "const mask = (someFlagValueNumberOne & someFlagValueNumberTwo) | (someFlagValueThree << four);",
    "function f() { return someVeryLongConditionExpression && anotherVeryLongConditionExpression && third; }",
    "function f() { throw someVeryLongConditionExpression + anotherVeryLongConditionExpression + third; }",
    "Boolean(someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && someCondition)",
    "someFunction(someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && someCond)",
    "!(someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && someConditionThree);",
    "(someVeryLongConditionNumberOne || someVeryLongConditionNumberTwo || someConditionThree)();",
    "(someVeryLongConditionNumberOne || someVeryLongConditionNumberTwo || someConditionThree).x;",
    "(someVeryLongConditionNumberOne || someVeryLongConditionNumberTwo || someConditionThree)[x];",
  ]);
});

test("assignments, await, yield, sequences, as, satisfies and non-null format to text that parses back the same and formats again unchanged", () => {
  agree([
    "x = b = c",
    "a = b = c = d",
    "x += 1; y -= 2; z **= 3; w ??= 4; v ||= 5; u &&= 6; t >>>= 7",
    "(a = b).c",
    "f(a = b)",
    "const x = (a = b)",
    "a = (b, c)",
    "(x as any) = 1",
    "const someVariableName = firstOperandValue + secondOperandValue + thirdOperandValue",
    "someObject.someProperty = firstOperandValue + secondOperandValue * thirdOperandValue",
    "const veryLongVariableNameForTesting = anotherVeryLongFunctionName(someArgument) || defaultValue",
    "x = y = z = someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentThree);",
    "const x = y = someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentThree);",
    "a.b = c.d = someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentThree);",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaa = bbbbbbbbbbbbbbbbbbbbbbbbbbb.ccccccccccccccccccccccccc.ddddd;",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaa = bbbbbbbbbbbbbbbbbbbbbbbbbbb.ccccccccccccccccccccccccc.ddddd();",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaa = bbbbbbbbbbbbbbbbbbbbbbbbbbb.ccccccccccccccccccccccc(dddddddd);",
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaa.bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb = ccccccccccccccccccccccccccc.ddddd;",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaa = 'a string that is long enough to need breaking after eq';",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = 1234567890123456789012345678;",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = someFunctionCall(withArgument, andAnother);",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = !someVeryLongIdentifierNameHereToo;",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = await someVeryLongIdentifierNameHer;",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = this.someProperty.another;",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = someObject.someProperty[key];",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = bbbbbbbbbbbbbbbbbbbbb.cccccc('dddddddddddddd');",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = bbbbbbbbbbbbbbbbbbbbb.cccccc<D, Eeeeeeeeeeeeee>();",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = bbbbbbbbbbbbbbbbbbbbbbbbbbb.cccccccccccc!;",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = -bbbbbbbbbbbbbbbbbbbbbbbbbbb.ccccc();",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = new Bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb();",
    "const aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = true;",
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa += 1;",
    "const aaaaaaaaaaaaaaaa: Map<string, Array<number>> = someVeryLongFunctionNameHere(argument1);",
    "let aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa = someFunctionCall(aaaaaaaaaaaaaaaaaaa), b = 2, c;",
    "let a, bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb, cccccccccccccccccccccccccc;",
    "async function f(){await a}",
    "(await a).b",
    "(await a)()",
    "await (await a).b",
    "!(await a)",
    "const result = await someAsyncFunctionWithAVeryLongName(argumentOne, argumentTwo, three);",
    "await (someVeryLongConditionNumberOne || someVeryLongConditionNumberTwo || someCondition3);",
    "(await someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentNumberThr)).x;",
    "(await someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentNumberThr))();",
    "function* g() { yield; yield a; yield* b; }",
    "function* g() { (yield a).b; (yield a)(); yield a + b; (yield a) + b; }",
    "async function* f() { await (yield); yield await a; }",
    "function* g() { const x = yield someVeryLongGeneratorFunctionName(argumentNumberOne, two); }",
    "a, b",
    "x = (a, b)",
    "x = (a, b), c",
    "function f() { return a, b }",
    "someVeryLongArgumentNumberOne, someVeryLongArgumentNumberTwo, someVeryLongArgumentNumberThree;",
    "x = (someVeryLongArgumentNumberOne, someVeryLongArgumentNumberTwo, someVeryLongArgument3);",
    "function f() { return someVeryLongArgumentNumberOne, someVeryLongArgumentNumberTwo, someVeryL; }",
    "x as unknown as T",
    "x satisfies T",
    "const v = x as const",
    "(x as T).y",
    "(x as T)()",
    "(x satisfies T)!",
    "(a + b) as T",
    "<T>x",
    "f(<T>x)",
    "const x = someValue as unknown as SomeVeryLongTypeName<WithTypeArgumentOne, AndTwo, AndThree>;",
    "const config = someConfigurationObjectExpression satisfies SomeVeryLongConfigurationTypeName;",
    "(someVeryLongExpressionNumberOne as SomeVeryLongTypeName<WithArguments, AndMore>).property;",
    "x!",
    "x!.y!.z",
    "a?.b!.c",
  ]);
});

test("conditionals format to text that parses back the same and formats again unchanged", () => {
  agree([
    "a ? b : c",
    "a ? b : c ? d : e",
    "a ? b ? c : d : e",
    "(a ? b : c) ? d : e",
    "(a, b) ? c : d",
    "(a ?? b) ? c : d",
    "a ? (b as T) : c",
    "a ? b : (c, d)",
    "a = b ? (c, d) : e",
    "a + (b ? c : d)",
    "(a ? b : c).d",
    "(a ? b : c)()",
    "const message = isError ? 'An error occurred while processing' : isWarning ? 'A warning was raised' : 'Everything is fine';",
    "const animal = isBird ? 'bird' : isCat ? 'cat' : isDog ? 'dog' : isFish ? 'fish' : 'something else entirely';",
    "const x = a ? b : c ? d : e ? f : g ? h : i ? j : k ? l : m ? n : o ? p : q ? r : s ? t : u ? v : w;",
    "const x = aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ? bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ? ccccccccccccccc : dddddddddddddddd : eeeeeeeeee;",
    "const x = (aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ? bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb : cccccccc) ? dddddddddddddddddd : eeeeeeeeeeeeeeeeeeeeee;",
    "const value = someVeryLongConditionExpression ? someVeryLongConsequentExpression : someAlternateValue;",
    "const value = someVeryLongConditionExpression && anotherCondition ? someVeryLongConsequent : someAlternateValue;",
    "someVeryLongFunctionName(someVeryLongConditionExpression ? someConsequentExpression : someAlternate);",
    "f(isBird ? 'bird' : isCat ? 'cat' : isDog ? 'dog' : isFish ? 'fish' : isCow ? 'cow' : 'something');",
    "function f() { return someVeryLongConditionExpression ? someVeryLongConsequentExpression : someAlternate; }",
    "const x = (aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ? bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb : cccccccccccccccc).prop;",
    "const x = (aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ? bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb : cccccccccccccccc).method().other();",
    "function f() { return (someVeryLongConditionValue ? someVeryLongConsequentValue : someAlternate).prop; }",
    "const x = await (someVeryLongConditionValue ? someVeryLongConsequentValue : someAlternateValueX);",
    "new (someVeryLongConditionValue ? someVeryLongConsequentValue : someAlternateValueXYZWVUT)();",
  ]);
});

test("calls, new, members, optional chains and member chains format to text that parses back the same and formats again unchanged", () => {
  agree([
    "f<T>()",
    "f<string, number>(a, b)",
    "f<Array<string>>()",
    "const g = f<string>",
    "new Foo",
    "new Foo()",
    "new Foo<T>(a)",
    "new (foo())()",
    "new (a.b())()",
    "new a.b()",
    "new (a.b().c)",
    "a?.b?.[c]?.()",
    "a?.b.c",
    "a.b?.(c).d?.(e).f?.(g)",
    "a[b][c]",
    "a[0][1].b()",
    "(a + b).c",
    "(a + b)[c]",
    "(1).toString()",
    "1.5.toFixed()",
    "this.#x",
    "import.meta.url",
    "function F(){new.target}",
    "const m = import('./m')",
    "import(x, y)",
    "f(...args)",
    "f(a, ...rest, b)",
    "f(...(a || b))",
    "f(...(a ? b : c), ...(await d))",
    "foo(bar, baz, qux)",
    "someFunctionWithALongName(argumentNumberOne, argumentNumberTwo, argumentNumberThree)",
    "f(a)(b)(c)",
    "a.b(c)(d)",
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa(bbbbbbbbbbbbbbbbbbbbbbbbbbbbb)(ccccccccccccccccccccccccccccccc)",
    "someFunction(argumentNumberOne, argumentNumberTwo)(argumentNumberThree, argumentFour, five)",
    "someFunction(argumentNumberOne)(argumentNumberTwo, argumentNumberThree, argumentFour, five)",
    "!someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentNumberThreeeeeee);",
    "const x = new SomeVeryLongConstructorName(argumentNumberOne, argumentNumberTwo, argumentThr);",
    "new SomeVeryLongConstructorName<WithTypeArgument, AndAnotherTypeArgument>(argumentNumberOne);",
    "someFunction<WithTypeArgumentNumberOne, AndAnotherTypeArgumentNumberTwo, AndAThirdOne>(arg);",
    "f(...someVeryLongArrayExpressionNameNumberOne, ...someVeryLongArrayExpressionNameNumberTwo);",
    "someObject[someVeryLongComputedPropertyExpression + anotherVeryLongComputedPropertyName + x];",
    "someObject[someVeryLongComputedPropertyExpression][anotherVeryLongComputedPropertyName][xyz];",
    "x = a.b.c.d.e.f.g.h",
    "someObject.someProperty.someOtherProperty.yetAnotherProperty.finalProperty.reallyFinal.end;",
    "const shortName = someObject.someProperty.someOtherProperty.yetAnotherProperty.finalProperty.x;",
    "promise.then(a).then(b).catch(c)",
    "promise.then(resultHandlerFunction).then(anotherHandlerFunction).catch(errorHandlerFunction)",
    "foo.bar().baz().qux()",
    "foo.bar(a + b).baz(c).qux(d)",
    "a.b().c",
    "a.b().c.d().e",
    "a().b().c().d()",
    "(a || b).c().d().e()",
    "(await x).a().b().c()",
    "object.foo.bar.baz.qux()",
    "a.b.c.d.e.f()",
    "this.a.b.c()",
    "z.object().optional()",
    "const schema = z.object(shape).strict().optional();",
    "_.chain(collection).map(transform).filter(predicate).value();",
    "something.a().b().c()",
    "something.a(1).b(2).c(3)",
    "something.a(x + 1).b(2).c(3)",
    "something.a(f()).b(g()).c(h())",
    "something.a(f(g(h))).b(2).c(3)",
    "something.a(o.p.q).b(2).c(3)",
    "something.a(-1).b(!x).c(i++)",
    "something.a(x as T).b(2).c(3)",
    "something.a(x!).b(2).c(3)",
    "something.a(new X()).b(2).c(3)",
    "something.a(import(x)).b(2).c(3)",
    "something.a(this.x).b(super.y).c(3)",
    "something.a(x[0]).b(x[y]).c(3)",
    "this.server.listen(port).on('error', onError).on('listening', onListening).unref()",
    "const value = someObject.someMethod(argumentOne).anotherMethod(argumentTwo).thirdMethod();",
    "wrapper.find('SomeSelector').prop('children')(defaultValue).toString().trim()",
    "cy.get('.selector').click().should('have.class', 'active').and('be.visible').then(done);",
    "array.filter(isValid).map(transform).reduce(combine, initialValue).toString().padStart(10);",
    "const longVariableName = someFunction(argumentOne, argumentTwo)[someIndex].property.method();",
    "item.value.nested[0].deeply[1].call(a)",
    "object.property.another.yetAnother.andAnother.andYetAnother.andMore.andEvenMore.done();",
    "someObject.someMethod(firstArgumentValue, secondArgumentValue).then(resultValue).catch(e);",
    "const result = await someObject.someMethodWithLongName(firstArgument).anotherMethodName(secondArgument);",
    "expect(screen.getByRole('button', someOptions)).toBeInTheDocument().andSomethingElse(foo);",
    "someObject!.someMethod()!.anotherMethod()!.yetAnotherMethod()!.finalMethod(withArgument)!;",
    "foo.bar.baz?.qux?.().quux?.[0]?.corge(someArgumentValueThatIsLong, anotherArgumentValueHere);",
    "const el = document.getElementById('someElementIdentifier').querySelector('.child').textContent;",
    "Object.keys(someObject).filter(isRelevantKey).map(toUpperCase).forEach(printEachKeyInTurn);",
    "$(selector).addClass('active').removeClass('inactive').fadeIn(200).delay(1000).fadeOut();",
    "z.string().min(1).max(100).optional().nullable().default('some default value here').x();",
    "x.a().b().c().d().e().f().g().h().i().j().k().l().m().n().o().p().q().r().s().t().u();",
    "veryLongVariableNameForTheObject.veryLongMethodName().anotherVeryLongMethodName().x();",
    "const aaaaaaaaaaaaaaa = veryLongVariableNameForTheObject.veryLongMethodName().anotherOne();",
    "aaaaaaaaaaaaaaaaaaa.bbbbbbbbbbbbbbbbbbb.cccccccccccccccccccccc.dddddddddddddddddddd.eeeeee.f();",
    "aaaaaaaaaaaaaaaaaaaaaaa.bbbbbbbbbbbbbbbbbbbbbb(xxxxxxxxxxxxxxxxxxxxxxx, yyyyyyyyyyyyyyyyyyyyyy);",
    "const result = aaaaaaaaaaaaaa.bbbbbbbbbbbbbbbb(xxxxxxxxxxxxxxxxxxxxx).cccccccccccccccc(yyyyyyy);",
    "someVeryLongFunctionName(argumentNumberOne).then(resultHandler).finally(cleanupHandler);",
    "const x = someVeryLongFunctionName(argumentNumberOne).then(resultHandlerOne).finally(cleanup);",
    "x = someVeryLongFunctionName(argument).someMethodName(anotherArgument).someOtherMethod().final();",
    "someVeryLongVariableName.someProperty = someVeryLongFunctionName(argumentNumberOne).then(x);",
    "someVeryLongVariableName.someProperty.someMethod(argumentOne).anotherProperty = someValue;",
  ]);
});

test("arrows and function expressions format to text that parses back the same and formats again unchanged", () => {
  agree([
    "const f = (a) => (b) => a + b",
    "const f = a => b => c => d",
    "const f = a => b => c => someVeryLongFunctionNameThatIsReallyLong(a, b, c, anotherArgumentHere)",
    "const selectorByInstance = (selector) => (state) => (props) => selector(state, props, someOtherArgument1);",
    "x = (a) => (b) => (c) => someVeryLongFunctionNameThatIsLong(a, b, c, dddddddddddddddddddddddddddd);",
    "a = b = (x) => (y) => someVeryLongFunctionNameHere(x, y, someOtherArgumentNumberOne, anotherArg);",
    "foo((a) => (b) => a + b)",
    "foo((someVeryLongParameterA) => (someVeryLongParameterB) => someVeryLongParameterA + someVeryLongParameterB)",
    "((a) => (b) => a)(1)",
    "const o = { handler: (a) => (b) => someVeryLongFunctionName(a, b, someOtherArgumentNumberOne, xx) };",
    "const f = () => ({})",
    "const f = () => ({ a: 1 })",
    "const f = () => ({}).x",
    "const f = () => (a, b)",
    "const f = () => a ? b : c",
    "const f = (x) => x ? someVeryLongConsequentExpressionValue : { someProperty: someValueThatIsLong };",
    "const f = async (x: number): Promise<void> => { await x }",
    "const f = (...args) => args",
    "const f = (a = 1, b?: string) => a",
    "const f = ({ a, b }) => a + b",
    "const f = ([a, b]) => a + b",
    "const f = (someVeryLongParameterNumberOne, someVeryLongParameterNumberTwo, three) => one + two;",
    "const f = (someVeryLongParameterNumberOne, someVeryLongParameterNumberTwo, three) => { return 1; };",
    "const f = () => someVeryLongConditionExpression ? someVeryLongConsequentExpression : someAlternateValue;",
    "const f = () => someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentNumberThree);",
    "const f = () => someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && someConditionThree;",
    "const f = async () => await someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentNumberThree);",
    "const f = function () { return 1 }",
    "const f = function* gen() { yield 1 }",
    "const f = async function () {}",
    "x = async function* () {}",
    "const fn = function () {}.bind(this)",
    "function f({ a, b }) {}",
    "function f({ someVeryLongPropertyNameNumberOne, someVeryLongPropertyNameNumberTwo, three }) {}",
    "function f(someVeryLongParameterNumberOne, someVeryLongParameterNumberTwo, three, ...rest) {}",
    "(function () {})()",
    "(function f() {})",
    "(function () {}).call(this)",
    "!function () {}()",
    "(() => {})()",
    "(() => {})()",
    "(() => {}).length",
    "a || (() => {})",
    "(a, () => {})",
    "x = typeof (() => {})",
    "(() => {}) ? a : b",
  ]);
});

test("object, array, template and regex literals format to text that parses back the same and formats again unchanged", () => {
  agree([
    "const o = {\n  a: 1, b: 2 };",
    "const o = { a: 1,\n  b: 2 };",
    "const o = {a:1,b:2}",
    "const x = {\n};",
    "({}).toString()",
    "({ a: 1 }).a",
    "x = { a: 1 }.a",
    "const o = { someVeryLongPropertyName: someValue, anotherVeryLongPropertyName: anotherValue, third: 3 };",
    "const o = { a, b, ...c, [d]: e, f() { return 1 }, get g() { return 2 }, set h(v) {}, async i() {}, *j() {}, async *k() {} };",
    "const o = { method() { return this.someVeryLongPropertyName + this.anotherVeryLongPropertyName; } };",
    "const o = { [someComputedKey]: someValue, [`template${key}`]: 1, ['literal']: 2, [1]: 3 };",
    "const x = { ...a, ...b }",
    "const x = { a: { b: { c: {} } } };",
    "const config = { server: { port: 8080, host: 'localhost' }, database: { url: process.env.DATABASE_URL, pool: 10 } };",
    "const value = condition ? { someProperty: someValue, anotherProperty: anotherValue } : { other: 1 };",
    "const o = { someVeryLongPropertyName: someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo) };",
    "const o = { a: someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && someConditionThree3 };",
    "const o = { someLongKey: someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && someCondit };",
    "const o = { a: 'some very long string value that goes past the end of the line for sure, really' };",
    "const o = { someLongKeyName: 'some very long string value that goes past the end of the line for sure' };",
    "export1 = { a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z, aa, bb };",
    'x = { "a": 1, b: 2 }',
    'x = { "a-b": 1, c: 2 }',
    `x = {"a": 1, "1": 2, 1e3: 3, 0X10: 4, "b-c": 5, 'd': 6, "constructor": 7, 1.50: 8, 10n: 9}`,
    String.raw`x = { "a": 1 }`,
    `x = { 'a"b': 1 }`,
    "const numbers = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27];",
    "const numbers = [-1, +2, 3.5, 1e3]",
    "const x = [\n  1, 2, 3];",
    "const a = [1, , 3]",
    "const a = [1, 2, ,]",
    "const a = [, ]",
    "const a = [...b, ...c]",
    "const a = [[1, 2], [3, 4]]",
    "const a = [{ a: 1, b: 2 }, { a: 3, b: 4 }]",
    "const a = [[1], [2]]",
    "const a = [{ a: 1 }, { b: 2 }]",
    "const a = [{ a: 1, b: 2 }, [1, 2]]",
    "const strings = ['someLongStringValueNumberOne', 'someLongStringValueNumberTwo', 'someLongStringThree'];",
    "const t = `hello ${name} and ${a + b}!`",
    "const t = `line one\nline two ${x}\n  indented ${y}`",
    "const t = `${someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentNumberThree)} tail`;",
    "const t = `${\n  a + b\n} tail`;",
    "const t = `start\n    ${foo(\n      a,\n      b,\n    )}\n  end`;",
    "const t = `x ${() => { return 1; }} y`;",
    "const msg = `Hello ${user.firstName} ${user.lastName}, you have ${count} new messages in your inbox today`;",
    "foo(`\n  multi\n`)",
    "foo(\n  `\n  multi\n`)",
    "tag`x${y}`",
    "String.raw`a\\nb${c}`",
    "const r = /b/gi",
    "const r = /ab+c/yimsgu",
    "x = /a/.test(s)",
  ]);
});

test("calls hugging a first or last function or object argument format stably", () => {
  agree([
    "arr.map((x) => { return x * 2; })",
    "arr.map(x => x * 2)",
    "arr.map((someLongParameterName) => someLongParameterName.someProperty.someOtherProperty * 2)",
    "setTimeout(() => { done(); }, 100)",
    "setTimeout(function () { done(); }, 100)",
    "useEffect(() => { doSomething(); }, [a, b])",
    "useEffect(() => { doSomething(); }, [someVeryLongDependencyName, anotherVeryLongDependencyName, third])",
    "const fn = useCallback(async (someArgument) => { await doSomething(someArgument); }, [dep]);",
    "foo(a, b, { c: 1 })",
    "foo(someVeryLongArgumentName, anotherVeryLongArgumentName, { someProperty: someValue, other: 1 })",
    "foo({ someProperty: someValue, other: 1, andAnotherProperty: andAnotherValue, final: true })",
    "foo(function () { return 1 })",
    "foo(() => {}, () => {})",
    "foo(bar(() => {}), 1)",
    "foo({ a: 1 }, { b: 2 })",
    "foo(a, (b) => b)",
    "foo((b) => b, a)",
    "foo(function () {}, a)",
    "foo(() => {}, someVeryLongArgumentName.someProperty.someOtherProperty.yetAnotherOne.finalOne)",
    "foo(() => { bar(); }, someVeryLongArgumentName)",
    "foo([1, 2, 3], [4, 5, 6])",
    "foo(a, [someVeryLongElementNumberOne, someVeryLongElementNumberTwo, someVeryLongElementNumberThree])",
    "foo(a, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25])",
    "foo((x) => x, [someVeryLongElementNumberOne, someVeryLongElementNumberTwo, someVeryLongElement3])",
    "foo(someArgument, (someVeryLongParameterNameNumberOne, someVeryLongParameterNameNumberTwo) => {});",
    "foo(someArgument, (someVeryLongParameterNameNumberOne, someVeryLongParameterNameNumberTwo) => { x(); });",
    "foo(someArgument, ({ someVeryLongParameterNameNumberOne, someVeryLongParameterNameNumberTwo }) => { x(); });",
    "foo((someVeryLongParameterNameNumberOne, someVeryLongParameterNameNumberTwo, three) => { x(); });",
    "foo(function (someVeryLongParameterNameNumberOne, someVeryLongParameterNameNumberTwo, xyz) { x(); });",
    "foo(a, function (someVeryLongParameterNameNumberOne, someVeryLongParameterNameNumberTwo) { x(); });",
    "foo(...args, () => {})",
    "foo(a)(() => { b(); })",
    "const x = foo(a)(() => { b(); })",
    "promise.then((result) => { console.log(result); return result; })",
    "promise.then(result => result).catch(error => { console.error(error); })",
    "fetchSomething(url).then(response => response).then(parseJsonBody).catch(handleErrors)",
    "this.fetch('/foo').then(response => response.json());",
    "items.filter((item) => item.isActive && item.isVisible).map((item) => item.someProperty.value).join(', ');",
    "const result = items.map((item) => ({ id: item.id, name: item.name, value: item.someVeryLongPropertyName }));",
    "const result = await Promise.all(items.map(async (item) => { const value = await load(item); return value; }));",
    "expect(() => { throw new Error('x'); }).toThrow();",
    "wrapper.setState({ someStateProperty: someValue, anotherStateProperty: anotherValue }, () => done());",
    "const longVariableName = await someAsyncFunction({ optionOne: valueOne, optionTwo: valueTwo });",
    "window.FooClient.setVars({ locale: getFooLocale({ page }), authorizationToken: data.token });",
    "app.get('/some/route/path', async (request, response) => { response.send(await getStuff(request)); });",
    "server.on('request', function handleRequest(request, response) { response.end('ok'); });",
    "new Promise((resolve, reject) => { setTimeout(resolve, 1000); });",
    "new Promise((resolve) => setTimeout(resolve, someVeryLongTimeoutValueName * anotherMultiplier + 1));",
    "describe('some test suite name that is really long and goes past the line width', () => { it('works', () => {}); })",
    "it('does something really interesting with a very long description here', () => { await x; })",
  ]);
});

test("destructuring assignments format to text that parses back the same and formats again unchanged", () => {
  agree([
    "const { a, b } = c",
    "const { a, b: c, d = 1 } = e",
    "const { a: { b } } = c",
    "const [a, b] = c",
    "[a, b] = [b, a]",
    "({ a, b } = c)",
    "const { data } = await axios.get(url);",
    "const { someVeryLongPropertyNameNumberOne, someVeryLongPropertyNameNumberTwo, three } = someObject;",
    "const { a, b: { c, d }, e = someDefault } = someObjectWithAVeryLongNameThatGoesOnAndOn.property;",
  ]);
});

test("types, type parameters and type aliases format to text that parses back the same and formats again unchanged", () => {
  agree([
    "type A = string;",
    "type A = Foo.Bar.Baz<string, number>;",
    'type A = -1 | 2 | "x" | true | 10n;',
    "type A = (string | number)[];",
    "type A = (() => void)[];",
    "type A = (keyof T)[];",
    "type A = (typeof x)[];",
    "type A = readonly string[];",
    "type A = [string, number?, ...boolean[]];",
    "type A = [name: string, age?: number, ...rest: boolean[]];",
    "type A = [(string | number)?];",
    "type A = [...(A | B)];",
    "type A = [];",
    "type A = { a: string; readonly b?: number; c(): void; d?<T>(x: T): T; (x: number): string; new (x: number): A; [key: string]: any; get e(): number; set e(v: number) };",
    "type A = {\n  a: string };",
    "type A = { a: string, b: number };",
    "type A = {};",
    'type A = { "a": 1; "b-c": 2 };',
    "type A = (a: string, b: number) => void;",
    "type A = new (a: string) => A;",
    "type A = abstract new () => object;",
    "type A = <T>(x: T) => T;",
    "type A = (someVeryLongParameterName: string, anotherVeryLongParameterName: number) => Promise<void>;",
    'type A = "aaaaaaaaaaaaaaa" | "bbbbbbbbbbbbbbbbbb" | "cccccccccccccccccc" | "dddddddddddddddddd" | "e";',
    "type A = string | number;",
    "type A = Foo | null;",
    "type A = { a: 1 } | null;",
    "type A = (A | B) & C;",
    "type A = A | (B & C);",
    "type A = A & B & C;",
    "type A = { a: 1 } & { b: 2 };",
    "type A = SomeVeryLongTypeNameNumberOne & SomeVeryLongTypeNameNumberTwo & SomeVeryLongTypeName3;",
    "type A = { someVeryLongPropertyName: string } & { anotherVeryLongPropertyName: number } & Other;",
    "type A = keyof T;",
    "type A = unique symbol;",
    "type A = keyof (A | B);",
    "type A = keyof typeof x;",
    "type A = T[K];",
    'type A = T["a"]["b"];',
    "type A = (A | B)[K];",
    "type A = typeof x;",
    "type A = typeof x.y.z;",
    "type A = typeof f<string>;",
    'type A = import("./module");',
    "type A = import('./module').Foo.Bar<string>;",
    'type A = typeof import("./x");',
    'type A = T extends string ? "s" : "n";',
    'type A = T extends string ? "string" : T extends number ? "number" : T extends boolean ? "boolean" : "object";',
    "type A = T extends (infer U)[] ? U : never;",
    "type A = T extends [infer U extends string] ? U : never;",
    "type A = (T extends string ? 1 : 2) extends 1 ? 3 : 4;",
    "type ReturnTypeOf<T> = T extends (...args: any[]) => infer R ? R : never;",
    "type Unwrap<T> = T extends Promise<infer U> ? Unwrap<U> : T extends Array<infer V> ? V : T;",
    "type A = `prefix-${string}`;",
    "type A = `${A}-${B}`;",
    "type A = { [K in keyof T]: T[K] };",
    "type A = { readonly [K in keyof T]?: T[K] };",
    "type A = { -readonly [K in keyof T]-?: T[K] };",
    "type A = { +readonly [K in keyof T]+?: T[K] };",
    "type A = { [K in keyof T as `get${K}`]: () => T[K] };",
    "type A = {\n  [K in keyof T]: T[K] };",
    "type A<T> = T;",
    "type A<const T extends readonly unknown[], in out U = string> = [T, U];",
    "type SomeVeryLongTypeName<TypeParameterNumberOne, TypeParameterNumberTwo, TypeParameterThree> = TypeParameterNumberOne;",
    "type A<T extends string, U = number> = T | U;",
    "function isString(x: unknown): x is string { return true; }",
    "function assert(x: unknown): asserts x { }",
    "function assertString(x: unknown): asserts x is string { }",
    "function f<T>(x: T): T { return x; }",
    "function f<SomeVeryLongTypeParameter, AnotherVeryLongTypeParameter, YetAnotherOneHere>(a: T) {}",
    "const f = <T,>(x: T) => x;",
    "const f = <T extends object>(x: T) => x;",
    "const f = <T, U>(x: T, y: U) => x;",
    "const x: string | number = 1;",
    "const x: Array<string> = [];",
    "const x: SomeVeryLongTypeName | AnotherVeryLongTypeName | YetAnotherVeryLongTypeName = value;",
    "function f(a: SomeVeryLongTypeName | AnotherVeryLongTypeName | YetAnotherVeryLongTypeName) {}",
    "function f(): { a: string; b: number } { return x; }",
    "function f(options: { a: string; b: number }) {}",
    "x = <any>y;",
    "x = y as A | B;",
    "x = y as unknown as Record<string, SomeVeryLongTypeName | AnotherVeryLongTypeName | Third>;",
    "let f: (a: string) => void;",
    "let f: Map<string, (a: string) => void>;",
    "type F = () => () => void;",
    "const f = (): (() => void) => () => {};",
    "type A = Partial<{ a: string; b: number }>;",
    "type A = Foo<string | number>;",
    "type A = [A | B, C];",
    "type A = { isFoo(): this is Foo; check(x: unknown): asserts x is string };",
    "type A = Map<SomeVeryLongTypeNameNumberOne | AnotherVeryLongTypeNameNumberTwo, SomeOtherTypeName>;",
    "type A = Foo<SomeVeryLongTypeNameNumberOne | AnotherVeryLongTypeNameNumberTwo | SomeOtherTypeName>;",
    "type A = [SomeVeryLongTypeNameNumberOne | AnotherVeryLongTypeNameNumberTwo, SomeOtherTypeName3];",
    "type A = [SomeVeryLongTypeNameNumberOne, AnotherVeryLongTypeNameNumberTwo, SomeOtherTypeName3, X];",
    "type A = { someVeryLongPropertyName: string; anotherVeryLongPropertyName: number; third: boolean };",
    "type A = { someMethodName(someVeryLongParameterName: string, anotherVeryLongParameterName: number): void };",
    "type A = (someVeryLongParameterName: string) => SomeVeryLongReturnTypeName | AnotherReturnTypeName;",
    "type A = T extends SomeVeryLongTypeNameNumberOne<infer U> ? SomeVeryLongResultTypeName<U> : never;",
    "type A = SomeVeryLongTypeNameNumberOne extends AnotherVeryLongTypeNameNumberTwo ? SomeResult : Other;",
    "type A = { [SomeVeryLongKeyName in keyof SomeVeryLongTypeName as `prefix${SomeVeryLongKeyName}`]: T };",
    "type A = SomeVeryLongTypeNameNumberOne & { someVeryLongPropertyName: string; another: number };",
    "type A = { a: string } & SomeVeryLongTypeNameNumberOne & { someVeryLongPropertyName: string; b: 1 };",
    "function someFunctionName<TypeParameterNumberOne extends string, TypeParameterNumberTwo = number>() {}",
    "const f = async <T,>(x: T): Promise<SomeVeryLongReturnTypeName | AnotherVeryLongReturnTypeName> => x;",
    "function f(someParameter: string): SomeVeryLongReturnTypeName | AnotherVeryLongReturnTypeName | X {}",
    "type A<T> = { [K in keyof T]: T[K] extends Function ? K : never }[keyof T];",
    "type LongAlias<TypeParameterNumberOne extends string, TypeParameterNumberTwo extends number> = Foo;",
    "type A = typeof someVeryLongVariableName[number] | typeof anotherVeryLongVariableName[number] | X;",
    "type A = Array<{ someVeryLongPropertyName: string; anotherVeryLongPropertyName: number; third: 1 }>;",
    "let x: { a: string; b: number } | undefined;",
    "function f(cb: (error: Error | null, result?: SomeVeryLongResultTypeName) => void): void {}",
    "type A = (string)[];",
    "type A = ((a: string) => void) | null;",
    "type A = `a${B extends C ? D : E}`;",
    "type A = [infer U extends string];",
    "type A<T> = T extends [infer H, ...infer R] ? [H, ...R] : [];",
    "const fn = function <T>(x: T) { return x; };",
    "const o = { m<T>(x: T) { return x; } };",
    "foo<string>((x) => x);",
    "type A = { a: (x: number) => string; b?: () => void };",
    "type A = { [someVeryLongKeyName: string]: SomeVeryLongTypeNameNumberOne | AnotherVeryLongTypeName };",
    "type A = { readonly [key: string]: number };",
    "type A = { someVeryLongPropertyName: SomeVeryLongTypeNameNumberOne | AnotherVeryLongTypeNameXY };",
  ]);
});

test("patterns and parameters format to text that parses back the same and formats again unchanged", () => {
  agree([
    "const { a, ...rest } = b;",
    "[a = 1, ...b] = c;",
    "({ a: { b }, ...c } = d);",
    "const f = ({ a = 1, b }: Props = {}) => a;",
    "function f(a?: string, ...b: number[]) {}",
    "const { someVeryLongPropertyNameNumberOne: { nestedPropertyName }, anotherProperty } = someObject;",
    "function f([first, second]: [string, number], { a, b }: { a: string; b: number }) {}",
    "const [, second, , fourth] = arr;",
    "function f(someVeryLongParameterName = someVeryLongDefaultValueExpression, anotherParameter = 2) {}",
    "function f(this: Window, a: string) {}",
    "function f({ a, b }: { a: string; b: number }) {}",
    "const { a = 1, b: { c = 2 } = {}, ...rest } = obj;",
    "const [a = 1, [b, c] = [], ...rest] = arr;",
    "function f({ a = 1, b: { c } }, [d, e] = [], ...rest) {}",
    "const { someVeryLongPropertyNameNumberOne: renamedOne, anotherVeryLongPropertyName: two } = obj;",
  ]);
});

test("statements format to text that parses back the same and formats again unchanged", () => {
  agree([
    "{}",
    "{ a }",
    "if (a) {} else {}",
    "while (a) {}",
    "try {} catch {} finally {}",
    "try {} catch (e) {}",
    "label: {}",
    "switch (a) {}",
    "a: ;",
    ";",
    "for (;;);",
    "if (a); else;",
    'function f() { "use strict"; }',
    '"use strict"; a',
    "'use strict'",
    '"it\'"; "a\\"b"; \'"\'; \'plain\'',
    "do ; while (a)",
    "if (a) b; else if (c) d; else e;",
    "for (const x in y) {}",
    "for (var i = 0;;) {}",
    "if (a) b;",
    "if (a) { b; }",
    "if (a) b; else c;",
    "if (a) { b } else { c }",
    "if (a) b; else { c }",
    "if (a) { b } else c;",
    "if (a) {} else if (b) {} else {}",
    "if (a) { b } else if (c) { d } else { e }",
    "if (someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && someConditionThree) { x(); }",
    "if (!(someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && someConditionThree)) { x(); }",
    "if (someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentNumberThree, four)) {}",
    "while (someVeryLongConditionNumberOne || someVeryLongConditionNumberTwo || someConditionThree3) { x(); }",
    "while (a) b();",
    "while (a);",
    "do { x(); } while (a);",
    "do x(); while (a);",
    "for (let i = 0; i < n; i++) {}",
    "for (let i = 0, j = 10; i < j; i++, j--) { x(); }",
    "for (i = 0; i < n; i++) x();",
    "for (;;) {}",
    "for (; i < n;) {}",
    'for (let i = ("a" in b); i;) {}',
    "for (let i = 0; someVeryLongConditionExpression < anotherVeryLongBoundaryValue; i += someStep) {}",
    "for (const someVeryLongVariableName of someVeryLongIterableExpressionName.someProperty.items) {}",
    "for (const [key, value] of Object.entries(obj)) { x(); }",
    "for (const { a, b } of list) x;",
    "for (x of y) {}",
    "for (x.y in z) {}",
    "for await (const chunk of stream) { process(chunk); }",
    "async function f() { for await (const x of y) {} }",
    "for (var k in o) if (k) x();",
    "switch (a) { case 1: case 2: x(); break; case 3: { y(); break; } default: z(); }",
    "switch (a) { default: }",
    "switch (someVeryLongDiscriminantExpressionName.someProperty.anotherProperty.finalProperty) { case 1: break; }",
    "try { a(); } catch (e) { b(); } finally { c(); }",
    "try { a(); } catch { b(); }",
    "try { a(); } catch (e: unknown) { b(); }",
    "try { a(); } catch ({ message }) { b(message); }",
    "try { a(); } finally { c(); }",
    "outer: for (const x of y) { for (const z of w) { if (z) continue outer; if (x) break outer; } }",
    "a: b: c();",
    "function f() { debugger; }",
    'function f() { throw new Error("x"); }',
    "function f() { return; }",
    '"a"; "b"; c(); "d";',
    "function g() { 'use strict'; 'other'; x(); }",
    'const f = () => { "use strict"; };',
    '{ "x"; }',
    'if (a) "x";',
    "for (const x in (a, b)) {}",
    "for (const x of (a, b)) {}",
    "for (let i = 0, someVeryLongVariableName = anotherVeryLongInitialValue; i < someVeryLongLimit; i++) {}",
  ]);
});

test("classes, interfaces and decorators format to text that parses back the same and formats again unchanged", () => {
  agree([
    "@dec class A {}",
    "@dec() @other class A {}",
    "@dec export class A {}",
    "export @dec class A {}",
    "const A = @dec class {};",
    "class A { @dec foo() {} @a @b bar = 1; @dec\n baz() {} }",
    "class A { @dec() @other() someVeryLongPropertyName: SomeVeryLongTypeName = someVeryLongInitialValue; }",
    "export default (function () {})();",
    "export default function () {}",
    "export default class {}",
    "export default (class {}).name;",
    "export default (a, b);",
    "export default {};",
    "export default a = b;",
    "export default async function f() {}",
    "class A { constructor(@Inject() private readonly foo: Foo) {} }",
    "class A { @(foo.bar[0]) m() {} @(a ? b : c) n() {} }",
    'class A { "a" = 1; "b"() {} \'c\': string; }',
    "class A {}",
    "class A extends B {}",
    "class A extends B.C {}",
    "class A extends B<T> implements C {}",
    "class A implements SomeVeryLongInterfaceName, AnotherVeryLongInterfaceName, YetAnotherInterface {}",
    "class A extends SomeVeryLongBaseClassName implements SomeVeryLongInterfaceName, AnotherInterface { x = 1; }",
    "class A extends B implements C { x = 1; }",
    "class A extends B.C { x = 1; }",
    "x = class extends B {};",
    "interface A {}",
    "interface A { a: string; b(): void }",
    "interface A extends B, C { a: string }",
    "interface SomeVeryLongInterfaceName extends SomeVeryLongBaseInterfaceName, AnotherVeryLongBaseInterface { a: 1 }",
    "class A { method(@Inject() a: string, @Other()\n b: number) {} }",
    "class A { private someVeryLongMethodName(someVeryLongParameterName: string, another: number): Promise<void> {} }",
    "class A { static someVeryLongPropertyName: SomeVeryLongTypeName<WithArguments> = createIt(); }",
    "class A { a = 1; b; c?: string; }",
    "class A<T extends object = {}> extends B<T> {}",
    "class A extends (foo || bar) {}",
    "class A extends mixin(B, C) {}",
    "const A = class B extends C { m() {} };",
    "new (class {})();",
    "(class {}).name;",
    "class A { set x(value: number) { this._x = value; } get x(): number { return this._x; } }",
    'class A { 1 = 1; 2.50() {} [Symbol.iterator]() {} "with-dash" = 2; }',
    "interface A { (x: number): string; new (x: number): A; readonly [k: string]: any; m?(): void; get g(): number; set g(v: number); p?: string }",
    "interface A<T> extends B<T> {}",
    "interface A extends B.C {}",
    "interface A extends B.C { x: 1 }",
    "class A implements B.C { x = 1 }",
    "class A implements B.C {}",
    "interface SomeVeryLongInterfaceName<TypeParameter> extends SomeBaseInterface<TypeParameter> { a: 1 }",
    "class SomeVeryLongClassName extends SomeVeryLongBaseClassName<WithTypeArguments, AndMore> { x = 1; }",
    "class SomeVeryLongClassName<TypeParameterOne, TypeParameterTwo> implements SomeInterface<TypeParameterOne> {}",
    'enum Color { Red = "RED", Green = "GREEN", Blue = "BLUE" }',
    "export default function f() {}",
    "export const { a, b } = c;",
    "@a.b.c() @d class A {}",
    "abstract class A { private static readonly x?: number = 1; protected abstract y: string; declare z: number; public override w!: string; static accessor q = 1; #p = 2; [k]: string; [key: string]: any; static [s: string]: any; static {} static { init(); } constructor(public a: string, private readonly b = 1) { super(); } constructor(); m(): void; m(x?: number): void {} abstract n(): void; static async *gen() {} get v() { return 1; } set v(x) {} static get s() { return 1; } protected async p() {} override q() {} #priv() {} [computed]() {} }",
    "class A { constructor(private a: string) {} }",
    "class A { constructor(private someVeryLongParameterName: string, protected anotherVeryLongName: number) {} }",
    "class A { someVeryLongPropertyName = someVeryLongFunctionName(argumentNumberOne, argumentTwo); }",
    "class A { handler = () => { x(); }; }",
    "class A { #x = 1; m(o) { return #x in o } }",
    "const C = class {}",
    "export const thing = (a) => (b) => (c) => (d) => someVeryLongFunctionName(a, b, c, d, eeeeeeeeeeee);",
  ]);
});

test("enums, namespaces, declare forms, overloads, imports and exports format to text that parses back the same and formats again unchanged", () => {
  agree([
    "enum A {}",
    'enum A { B, C = 1, D = "d", "E-F" = 2, "G" = 3 }',
    "const enum A { B = 1 << 0, C = B | 2 }",
    "declare enum A { B }",
    "namespace A {}",
    "namespace A.B.C { export const x = 1; }",
    "module A { }",
    'declare module "m" { export function f(): void; }',
    "declare module 'm';",
    "declare global { interface Window { x: number } }",
    "declare const x: number;",
    "declare let y: string;",
    "declare function f(a: string): void;",
    "declare class A { m(): void; }",
    "declare namespace N { const x: number; }",
    "function f(a: string): void;",
    "function f(a: string): void; function f(a: any) {}",
    'import a from "m";',
    'import * as ns from "m";',
    'import a, { b, c as d } from "m";',
    'import a, * as ns from "m";',
    "import { a } from 'm';",
    'import { type A, b } from "m";',
    'import type { A } from "m";',
    'import type A from "m";',
    'import "m";',
    'import {} from "m";',
    'import data from "./data.json" with { type: "json" };',
    'import x = require("m");',
    "import x = A.B;",
    'import type x = require("m");',
    'import { someVeryLongImportName, anotherVeryLongImportName, yetAnotherImportName } from "some-module";',
    'import { "a-b" as ab } from "m";',
    'import defer * as ns from "m";',
    "export const a = 1;",
    "export function f() {}",
    "export class A {}",
    "export interface I {}",
    "export type T = string;",
    "export enum E {}",
    "export namespace N {}",
    "export declare const x: number;",
    "export default 1;",
    "export default interface I {}",
    "export { a as b, c };",
    "export { a };",
    "export {};",
    'export { a } from "m";',
    'export * from "m";',
    'export * as ns from "m";',
    'export type { A } from "m";',
    'export type * from "m";',
    "export { type A, b };",
    "export = x;",
    "export as namespace X;",
    'export { someVeryLongExportName, anotherVeryLongExportName, yetAnotherExportName } from "some-module";',
    "export abstract class A {}",
    "export default abstract class A {}",
    "export async function f() {}",
  ]);
});

test("hack-style pipelines format stably", () => {
  agree(
    [
      "let result = input |> parse(%) |> validate(%, rules) |> % ?? fallback;",
      "let squared = 5 |> % * %;",
      "let chained = value |> f(%) |> g(%) |> h(%);",
      "let r = someVeryLongInputValueName |> someVeryLongFunctionName(%) |> anotherVeryLongFunction(%, x);",
      "let nested = list |> map(%, (x) => x |> double(%));",
      "f(a |> g(%));",
      "x = (a |> b(%)) + 1;",
      "let r = someVeryLongInputValueName |> someVeryLongFunctionName(%) |> % ?? someVeryLongFallbackValue;",
      "f(someVeryLongInputValueName |> someVeryLongFunctionName(%) |> anotherVeryLongFunction(%, x));",
      "let r = a |> someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, %, argumentNumberThree);",
      "someVeryLongInputValueName |> someVeryLongFunctionName(%) |> anotherVeryLongFunction(%, xyz);",
      "const f = (x) => x |> g(%);",
      "let r = (a |> b(%)) |> c(%);",
      "let r = a |> (b(%) |> c(%));",
    ],
    "babel",
  );
});

test("Fish's own syntax prints in the layout of its nearest TypeScript form", () => {
  golden([
    [
      "let n = match (value) { case Some(v) => v, case None => 0 };",
      "let n = match (value) {\n  case Some(v) => v,\n  case None => 0,\n};\n",
    ],
    [
      'let size = match (n) { case 0 => "none", case 1 | 2 => "few", case x if x > 100 => "many", case -1 => "negative", case _ => "some" };',
      'let size = match (n) {\n  case 0 => "none",\n  case 1 | 2 => "few",\n  case x if x > 100 => "many",\n  case -1 => "negative",\n  case _ => "some",\n};\n',
    ],
    [
      'function f() { return match (response) { case Ok(user) => user.name, case Err(ApiError.NotFound) => "missing", case Err(e) => { log(e); return "error"; } }; }',
      'function f() {\n  return match (response) {\n    case Ok(user) => user.name,\n    case Err(ApiError.NotFound) => "missing",\n    case Err(e) => {\n      log(e);\n      return "error";\n    },\n  };\n}\n',
    ],
    [
      'let shape = match (input) { case { kind: "circle", radius } => radius * radius, case { kind: "rect", size: [w, h] } | { kind: "square", size: [w, h] } => w * h, case [first, , ...rest] => first, case Point({ x: 0, y }) => y, case _ => 0 };',
      'let shape = match (input) {\n  case { kind: "circle", radius } => radius * radius,\n  case { kind: "rect", size: [w, h] } | { kind: "square", size: [w, h] } =>\n    w * h,\n  case [first, , ...rest] => first,\n  case Point({ x: 0, y }) => y,\n  case _ => 0,\n};\n',
    ],
    [
      "let r = match (someVeryLongSubjectExpressionName.someProperty.anotherPropertyName.finalOne) { case _ => 0 };",
      "let r = match (\n  someVeryLongSubjectExpressionName.someProperty.anotherPropertyName.finalOne\n) {\n  case _ => 0,\n};\n",
    ],
    [
      "let r = match (x) { case Some(v) => someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, v), case None => ({ a: 1 }), case Other => [1, 2], case A.B(x, y) => x ? someVeryLongConsequentExpressionName : someAlternateValueName };",
      "let r = match (x) {\n  case Some(v) =>\n    someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, v),\n  case None => ({ a: 1 }),\n  case Other => [1, 2],\n  case A.B(x, y) =>\n    x ? someVeryLongConsequentExpressionName : someAlternateValueName,\n};\n",
    ],
    [
      "let r = match (x) { case SomeVeryLongVariantName(someVeryLongBindingName, anotherVeryLongBindingName, third) => 1 };",
      "let r = match (x) {\n  case SomeVeryLongVariantName(\n    someVeryLongBindingName,\n    anotherVeryLongBindingName,\n    third,\n  ) => 1,\n};\n",
    ],
    [
      "let r = match (x) { case Some(v) => someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && v };",
      "let r = match (x) {\n  case Some(v) =>\n    someVeryLongConditionNumberOne && someVeryLongConditionNumberTwo && v,\n};\n",
    ],
    [
      "let r = match (x) { case 1 => {}, case 2 => (a, b) };",
      "let r = match (x) {\n  case 1 => {},\n  case 2 => (a, b),\n};\n",
    ],
    [
      "match (i) { case 1 => { console.log(i); }, case _ => console.log(i) }",
      "match (i) {\n  case 1 => {\n    console.log(i);\n  },\n  case _ => console.log(i),\n};\n",
    ],
    [
      'let r = "got " + match (n) { case 0 => "zero", case _ => "none" };',
      'let r =\n  "got " +\n  match (n) {\n    case 0 => "zero",\n    case _ => "none",\n  };\n',
    ],
    ["const x = comptime fib(10);", "const x = comptime fib(10);\n"],
    ["const y = (comptime f()).x;", "const y = (comptime f()).x;\n"],
    ["comptime { const a = 1; }", "comptime {\n  const a = 1;\n}\n"],
    ["comptime {}", "comptime {\n}\n"],
    ["function f(comptime n: i64) {}", "function f(comptime n: i64) {}\n"],
    ["const p = unsafe { deref(ptr) };", "const p = unsafe { deref(ptr) };\n"],
    [
      "const p = unsafe { someVeryLongFunctionName(argumentNumberOne, argumentNumberTwo, argumentNumber3) };",
      "const p = unsafe {\n  someVeryLongFunctionName(\n    argumentNumberOne,\n    argumentNumberTwo,\n    argumentNumber3,\n  )\n};\n",
    ],
    ["unsafe { free(p); }", "unsafe {\n  free(p);\n}\n"],
    [
      "macro function m(a: Ast): Ast { return a; }",
      "macro function m(a: Ast): Ast {\n  return a;\n}\n",
    ],
    [
      "lint function l(a: AstStmt): AstLint[] { return []; }",
      "lint function l(a: AstStmt): AstLint[] {\n  return [];\n}\n",
    ],
    [
      "@derive(Json) type Point = { x: i64; y: i64 };",
      "@derive(Json) type Point = { x: i64; y: i64 };\n",
    ],
    [
      "@derive(Json)\ntype Point = { x: i64; y: i64 };",
      "@derive(Json)\ntype Point = { x: i64; y: i64 };\n",
    ],
    ["@memo function f() {}", "@memo function f() {}\n"],
    ["@a @b\ninterface I { x: i64 }", "@a\n@b\ninterface I {\n  x: i64;\n}\n"],
    ["@derive(Eq) enum E { A, B }", "@derive(Eq)\nenum E {\n  A,\n  B,\n}\n"],
    [
      "enum Shape { Circle(f64), Rect(f64, f64), Empty }",
      "enum Shape {\n  Circle(f64),\n  Rect(f64, f64),\n  Empty,\n}\n",
    ],
    [
      "enum Result<T, E> { Ok(T), Err(E) }",
      "enum Result<T, E> {\n  Ok(T),\n  Err(E),\n}\n",
    ],
    [
      "enum E { A(SomeVeryLongTypeNameNumberOne, AnotherVeryLongTypeNameNumberTwo, ThirdTypeName) }",
      "enum E {\n  A(\n    SomeVeryLongTypeNameNumberOne,\n    AnotherVeryLongTypeNameNumberTwo,\n    ThirdTypeName,\n  ),\n}\n",
    ],
    [
      "function f(): i64 throws ParseError { return 1; }",
      "function f(): i64 throws ParseError {\n  return 1;\n}\n",
    ],
    [
      "function someVeryLongFunctionName(argumentNumberOne: string): SomeVeryLongReturnType throws SomeError {}",
      "function someVeryLongFunctionName(\n  argumentNumberOne: string,\n): SomeVeryLongReturnType throws SomeError {}\n",
    ],
    [
      "class A { m(): void throws E {} }",
      "class A {\n  m(): void throws E {}\n}\n",
    ],
    [
      "const f = (s: string): i64 throws E => 1;",
      "const f = (s: string): i64 throws E => 1;\n",
    ],
    [
      "let g: (x: string) => i64 throws E | F;",
      "let g: (x: string) => i64 throws E | F;\n",
    ],
    [
      "function a(): (() => i64) throws A { return f; }",
      "function a(): (() => i64) throws A {\n  return f;\n}\n",
    ],
    [
      "type H = () => (() => i64) throws A;",
      "type H = () => (() => i64) throws A;\n",
    ],
    [
      "type K = () => (() => i64 throws A);",
      "type K = () => () => i64 throws A;\n",
    ],
    ["const f = move (x) => x + 1;", "const f = move (x) => x + 1;\n"],
    [
      "const f = move () => { await g(); };",
      "const f = move () => {\n  await g();\n};\n",
    ],
    [
      'const x = a ?? throw new Error("missing");',
      'const x = a ?? (throw new Error("missing"));\n',
    ],
    ['import defer * as ns from "m";', 'import defer * as ns from "m";\n'],
    [
      'let r = match (x) { case { kind: "rect", size: [someVeryLongWidthName, someVeryLongHeightName] } | { kind: "square" } => 1 };',
      'let r = match (x) {\n  case { kind: "rect", size: [someVeryLongWidthName, someVeryLongHeightName] }\n    | { kind: "square" } => 1,\n};\n',
    ],
    [
      "let r = match (x) { case Some(A | B) => 1, case [{ a }, [b]] => 2 };",
      "let r = match (x) {\n  case Some(A | B) => 1,\n  case [{ a }, [b]] => 2,\n};\n",
    ],
    ["const x = comptime new Foo();", "const x = comptime new Foo();\n"],
    ["let r = a |> f(%);", "let r = a |> f(%);\n"],
  ]);
});

test("Fish prints these differently from Prettier, on purpose", () => {
  differ([
    [
      "const n=5.",
      "const n = 5.0;\n",
      "Fish's floats and integers are different types, and `5` is an integer",
    ],
    [
      "x = 5. / 2;",
      "x = 5.0 / 2;\n",
      "Fish's floats and integers are different types, and `5` is an integer",
    ],
    [
      "x = 1e0;",
      "x = 1.0;\n",
      "Fish's floats and integers are different types, and `1` is an integer",
    ],
    [
      "for (let i = (a in b) instanceof c; ;) {}",
      "for (let i = (a in b) instanceof c; ;) {}\n",
      "Prettier drops the parentheses, and the `in` then ends the head",
    ],
  ]);
  differ(
    [
      [
        "x = (n |> isValid(%)) ? 1 : 2;",
        "x = (n |> isValid(%)) ? 1 : 2;\n",
        "without them `?:` would bind inside the pipeline's last step",
      ],
      [
        "x = a ? (n |> f(%)) : (m |> g(%));",
        "x = a ? (n |> f(%)) : (m |> g(%));\n",
        "without them the branches would swallow the rest of the pipeline",
      ],
    ],
    "babel",
  );
});

test("forms whose parentheses or quotes were once lost print back to the same tree", () => {
  roundTrip([
    "x = a ?? throw (b + c);",
    "x = a ?? throw b;",
    "x = throw (yield a);",
    "f(throw (a, b));",
    "x = 5. / 2;",
    "x = 1e0;",
    "let r = match (x) { case 5. => 1, case _ => 2 };",
    "type T = 5.;",
    "x = (n |> isValid(%)) ? 1 : 2;",
    "x = a ? (n |> f(%)) : (m |> g(%));",
    "x = ((y) => y) |> f(%);",
    "x = a |> ((y) => %);",
    "let r = match (x) { case y if (a ? b : c) => 1, case z if (q |> f(%)) => 2, case w if ((v) => v) => 3, case u if (u = 1) => 4, case _ => 0 };",
    "(unsafe { x })[0];",
    "y = (unsafe { p }).len;",
    "y = (unsafe { p })!;",
    "(unsafe { f })();",
    "(unsafe { x }) + 1;",
    'import { "from" as x } from "m";',
    'export { a as "a-b" };',
    'export * as "a-b" from "m";',
    'export { "a-b" as "c-d" } from "m";',
    "new (a?.m)(b);",
    "new (a?.b.c)();",
    "x = new (a?.m`t`)(b);",
    "for (let i = (a in b) instanceof c; ;) {}",
    "class C extends (x as T) {}",
    "class C extends (x satisfies T) {}",
    "class C extends (comptime x) {}",
    "class C extends (unsafe { x }) {}",
  ]);
  agree([
    "new (a?.m)(b);",
    "class C extends (x as T) {}",
    "class C extends (x satisfies T) {}",
    'import { "from" as x } from "m";',
    'export { a as "a-b" };',
    'export * as "a-b" from "m";',
    'export { "a-b" as "c-d" } from "m";',
  ]);
  agree(["x = ((y) => y) |> f(%);", "x = a |> ((y) => %);"], "babel");
});

test("output the parser can't read back is the formatter's error, not the user's", () => {
  // The parser can't read a regex after `({ ... }) :` where an arrow could start, which the
  // formatter's output here has once the arrow loses its parentheses.
  const src = "x ? (() => ({ a: b })) : { a: c, [/re/g]: d };";
  let caught = "nothing";
  try {
    format(src);
  } catch (e) {
    if (e instanceof CompileError) caught = `a CompileError: ${e.message}`;
    else if (
      e.message.startsWith("the formatter produced output that doesn't parse")
    )
      caught = "the formatter's error";
    else caught = `another error: ${e.message}`;
  }
  assert(caught === "the formatter's error", `format threw ${caught}`);
});

test("bare bodies are found in time linear in the file", () => {
  linear(5000, (n) => {
    const src = "if (a) b;\n".repeat(n);
    assert(formatted(src) === src, "the bare bodies formatted otherwise");
  });
});

test("comments before, after and between statements, members and declarations format to text that parses back the same and formats again unchanged", () => {
  agree([
    "#!/usr/bin/env node\na;",
    "#!/usr/bin/env node\n\n\n// x\na;",
    "// only",
    "a; // end\nb;",
    "a; /* mid */ b;",
    "/* lead */ a;",
    "function f() {\n  // only in block\n}",
    "function f() { // eol after brace\n  a;\n}",
    "function f() {\n  a;\n  // after last\n}",
    "class A {\n    /**\n       * Doc.\n         * more\n     */\n  m() {}\n  // last\n}",
    "if (a) {\n  // c\n}",
    "/* a */ /* b */ x;",
    '"use strict";\na();',
    "a; /* one */ /* two */\nb; // x\n// y\nc;",
    "const x = 1; /* trailing block */",
    "if (a) {\n  b; // end\n} // after if",
    "x = {\n  a: 1, // one\n  b: 2,\n};",
    "/* only block */",
    "let a = 1;\n// last comment",
    "function f() {\n  return; // done\n}",
    "for (const x of y) {\n  // nothing\n}",
    "while (x) {\n  // waiting\n}",
    "try {\n  // trying\n} catch {\n  // caught\n} finally {\n  // done\n}",
    "label: {\n  // in label\n}",
    "class D {\n  // only comment\n}",
    'declare module "m" {\n  // inside\n}',
    "namespace N {\n  // inside\n  export const a = 1;\n}",
  ]);
});

test("blank lines collapse to one where Prettier keeps them, and CRLF sources read the same", () => {
  agree([
    "// one\n\n\n/* two */\n// three",
    "a;\n\n\n\nb;",
    "// leading\nconst a = 1; // trailing\n/* block */\nfunction f() {}\n\n/** Doc for g. */\nexport function g() {}",
    "class A {\n  // before field\n  x = 1; // after field\n\n  /**\n   * Method doc.\n   */\n  m() {}\n\n\n  /* block before */ n() {}\n}",
    '/**\n * File doc.\n */\n\nimport a from "a"; // why\n\n// section\nexport const b = 1;',
    "interface I {\n  // first\n  a: string; // a's type\n\n\n  b: number;\n}",
    "enum E {\n  A, // the first\n\n\n  B,\n  // trailing in enum\n}",
    "const o = {\n  a: 1,\n\n\n  b: 2,\n  // last\n};",
    "switch (x) {\n  // before case\n  case 1:\n    a();\n\n\n  case 2: // on case\n    b();\n  default:\n    // in default\n}",
    '"use strict";\n\n\na();',
    "a;\n\n\n// lonely\n\n\nb;",
    "function f() {\n\n\n  a;\n\n\n  b;\n\n\n}",
    "type T = {\n  a: string;\n\n  b: number;\n};",
    "class B {}\n\n\nclass C {}",
    "a;\r\n\r\n\r\nb; // c\r\n/* x\r\n   y */\r\nc;\r\n",
    "class A {\r\n  x = 1;\r\n\r\n  /**\r\n   * Doc.\r\n   */\r\n  m() {}\r\n}\r\n",
    "const t = `a\r\nb`;\r\n",
    "#!/usr/bin/env node\r\n\r\na;\r\n",
    "a;\rb;\r\r\rc;",
  ]);
});

test("comments inside expressions, types, parameters and arguments format to text that parses back the same and formats again unchanged", () => {
  agree([
    "foo(a, // first\n  b);",
    "foo(/* nothing */);",
    "foo(\n  // nothing\n);",
    "const o = { /* empty */ };",
    "const o = {\n  // empty\n};",
    "const a = [ /* none */ ];",
    "const a = [\n  // none\n];",
    "function f(/* no params */) {}",
    "function f(\n  a, // the a\n  b,\n) {}",
    "function f(a /* last */) {}",
    "const g = (a) => // after arrow\n  a + 1;",
    "const g = (a) /* before arrow */ => a;",
    "const g = () => {\n  // empty body\n};",
    "const x = cond // why\n  ? yes\n  : no;",
    "const x = cond\n  // explain yes\n  ? yes\n  // explain no\n  : no;",
    "type U =\n  // first\n  | A\n  // second\n  | B;",
    "type U = A | /* b */ B;",
    "type T = {\n  // empty type\n};",
    "type T = { /* empty */ };",
    "promise\n  // load\n  .then(a)\n  // parse\n  .then(b);",
    "promise.then(a) // after then\n  .catch(b);",
    "const v = a + // plus\n  b;",
    "const v = // value\n  { a: 1 };",
    "const v = /* value */ 1;",
    "let v = {\n  a: 1, // one\n  // before b\n  b: 2,\n};",
    'import {\n  a, // the a\n  b,\n} from "m";',
    "export {\n  // first\n  a,\n};",
    "function g(): void /* returns */ {}",
    "call(a, b /* last */);",
    "x = [\n  1, // one\n  2,\n];",
    "foo(a,\n\n  b);",
    "x = [1,\n\n  2, 3];",
    "x = [a,\n\n  b];",
    "if (a) {\n  b;\n} // before else\nelse {\n  c;\n}",
    "if (a) b;\n// before else\nelse c;",
    "try {\n  a;\n} // before catch\ncatch (e) {\n  b;\n}",
    "const fn = function (/* none */) {};",
    "type M = {\n  // mapped\n  [K in keyof T]: T[K];\n};",
    "x = a as /* cast */ T;",
    "const { a, /* b */ b } = c;",
    "f(() => {\n  // empty callback\n});",
    "const v = cond ? /* yes */ a : /* no */ b;",
    "x = a && b // reason\n  && c;",
    "function f<\n  // the type\n  T,\n>(x: T) {}",
    "type M = {\n  readonly [K in keyof T]: T[K]; // each\n};",
    "const o = {\n  // leading key\n  a: 1,\n  b: /* inline */ 2,\n  c: 3, // trailing\n};",
    'import a, // default\n{ b } from "m";',
    "export const x = 1; // exported",
    "foo(a, b, c); // done",
    "foo(veryLongArgumentNumberOne, veryLongArgumentNumberTwo, // why\n  three);",
    "const sum = values.reduce((a, b) => a + b, 0); // total",
    "const f = () => {\n  await x; // wait\n};",
    "type T = {\n  a: string; // first\n  /** the b */\n  b: number;\n};",
    "interface I {\n  /**\n   * Method.\n   */\n  m(): void; // trailing\n}",
    "x = cond\n  ? a // when yes\n  : b; // when no",
    "const v = [\n  // first\n  a,\n  b, // second\n];",
    "foo(\n  // leading arg\n  a,\n);",
    "const x = {\n  a, // short\n  b,\n};",
    "class A {\n  constructor(\n    private a: string, // first\n    private b: number,\n  ) {}\n}",
    "switch (a) {\n  case 1: // one\n    break;\n  // before default\n  default:\n}",
    "function g(\n  a: string,\n  // b next\n  b: number,\n): void {}",
    "type U = A | B; // union",
    "type F = (a: string /* the a */) => void;",
    "@dec // why\nclass A {}",
    "const value = someFunction(/* inline */ argument);",
    "a = b /* after b */;",
    "return; // never",
    'let x: /* type */ string = "a";',
    "for (const a of b) /* body */ c();",
    "const fn = (/* nothing */) => 1;",
    "label: // why\nfor (;;) {}",
  ]);
});

test("comments around pipeline stages format stably", () => {
  agree(
    [
      "let r = input\n  // parse it\n  |> parse(%)\n  |> validate(%); // checked",
      "let r = input |> parse(%) /* parsed */ |> validate(%);",
      "let r = input // raw\n  |> parse(%);",
      "let r = input |> f(%); // done",
    ],
    "babel",
  );
});

test("comments in Fish's own syntax print in the place of their nearest TypeScript form", () => {
  golden([
    [
      "let n = match (value) {\n  // the present case\n  case Some(v) => v, // just v\n  /* absent */\n  case None => 0,\n};",
      "let n = match (value) {\n  // the present case\n  case Some(v) => v, // just v\n  /* absent */\n  case None => 0,\n};\n",
    ],
    [
      "let n = match (value) {\n  case Some(v) => {\n    // inside the arm\n    return v;\n  },\n  case _ => 0,\n};",
      "let n = match (value) {\n  case Some(v) => {\n    // inside the arm\n    return v;\n  },\n  case _ => 0,\n};\n",
    ],
    [
      'let n = match (value) {\n  case 1 | // one\n    2 => "few",\n  case _ => "some",\n};',
      'let n = match (value) {\n  case 1 // one\n    | 2 => "few",\n  case _ => "some",\n};\n',
    ],
    [
      'let n = match (value) {\n  case { kind: "a", // the kind\n    x } => x,\n  case _ => 0,\n};',
      'let n = match (value) {\n  case {\n    kind: "a", // the kind\n    x,\n  } => x,\n  case _ => 0,\n};\n',
    ],
    [
      "let n = match (value) {\n  case x if x > 0 => // positive\n    x,\n  case _ => 0,\n};",
      "let n = match (value) {\n  case x if x > 0 =>\n    // positive\n    x,\n  case _ => 0,\n};\n",
    ],
    [
      "let n = match (value) {\n  // nothing yet\n};",
      "let n = match (value) {\n  // nothing yet\n};\n",
    ],
    [
      "comptime {\n  // at compile time\n  const a = 1; // one\n}",
      "comptime {\n  // at compile time\n  const a = 1; // one\n}\n",
    ],
    ["comptime {\n  // empty\n}", "comptime {\n  // empty\n}\n"],
    ["unsafe {\n  free(p); // freed\n}", "unsafe {\n  free(p); // freed\n}\n"],
    [
      "const p = unsafe { /* raw */ deref(ptr) };",
      "const p = unsafe { /* raw */ deref(ptr) };\n",
    ],
    [
      "const x = comptime /* now */ fib(10);",
      "const x = comptime /* now */ fib(10);\n",
    ],
    [
      "// the macro\n@derive(Json) // derived\ntype Point = { x: i64 };",
      "// the macro\n@derive(Json) // derived\ntype Point = { x: i64 };\n",
    ],
    [
      "/** Macro doc. */\nmacro function m(a: Ast): Ast {\n  return a; // as is\n}",
      "/** Macro doc. */\nmacro function m(a: Ast): Ast {\n  return a; // as is\n}\n",
    ],
    [
      "enum Shape {\n  // round\n  Circle(f64), // radius\n  Rect(f64, f64),\n}",
      "enum Shape {\n  // round\n  Circle(f64), // radius\n  Rect(f64, f64),\n}\n",
    ],
    [
      "function f(): i64 throws E /* may fail */ {\n  return 1;\n}",
      "function f(): i64 throws E /* may fail */ {\n  return 1;\n}\n",
    ],
    [
      "const f = move (x) => x; // moved",
      "const f = move (x) => x; // moved\n",
    ],
  ]);
});

test("spreads in object literals and blank lines after parenthesized endings format to text that parses back the same and formats again unchanged", () => {
  agree([
    "x = { ...(a && { b }), ...(c ? d : e), ...(await f), ...g };",
    'export type A = Span & (\n  | { kind: "a" }\n  | { kind: "b" }\n);\n\nexport type B = string;',
    "type A = (string);\n\ntype B = number;",
  ]);
});

test("comments next to return values, substitutions, type annotations and indexes format to text that parses back the same and formats again unchanged", () => {
  agree([
    "function f() { return (// c\n a); }",
    "function f() { return a\n// c\n.b }",
    "function f() { return (/* a\n b */ x) }",
    "function f() { return o.\n/*c*/\nn }",
    "function f() { throw (// c\n a); }",
    "x = `${a}${// c\nb}`;",
    "let i: // c2\n usize = 0// c3\n;",
    "x = xs// c2\n[ // c3\n0];",
    "for/*c1*/ (let i = 0; i < 1; i++) {}",
    "for (let i = // c1\n0; i < 50; i++) {}",
    "const t: [/* c */] = [];",
    "const [/* c */] = a;",
    "const f = (a) => // c\n(b) => 1;",
    "function g</* c */ const U>() {}",
    "x = `a\\r\\nb`;",
  ]);
});

test("a comment spanning lines before a token that can't follow a line break waits for the line's end", () => {
  keepsComments([
    "type R = (A /* c\nd */)[];",
    "let x: (A /* c\nd */)[] = y;",
    "type R = (A | B /* c\nd */)[];",
    'type R = (A /* c\nd */)["k"];',
    "f = (a: T): (U /* c\nd */)[] => 1;",
    "x = (a /* c\nd */)!;",
    "x = (a.b() /* c\nd */)!.c.d.e();",
    "x = (a /* c\nd */)++;",
    "(a /* c\nd */)--;",
    "x = (a /* c\nd */) as T;",
    "x = (a /* c\nd */) satisfies T;",
    "type R = (A /* c\nd */) extends B ? C : D;",
    "class A extends B /* c\nd */ implements C {}",
    "class A extends (B /* c\nd */) {}",
    "class A implements C /* c\nd */, D {}",
    "interface I extends J /* c\nd */, K {}",
    "function f<T extends U /* c\nd */>() {}",
  ]);
});

test("a one-line comment before such a token stays in place without flushing a pending line comment", () => {
  agree([
    "type R = A /* c */[];",
    "x = a /* c */!;",
    "x = a /* c */++;",
    "x = a /* c */ as T;",
    "type R = A /* c */ extends B ? C : D;",
  ]);
  // Prettier flushes the line comment here, putting a line break before `[]` and splitting the
  // declaration; the tree is kept at the cost of the comments' order.
  let failed: string[] = [];
  const codes = [
    "type R = A[ // c2\n] /* c3 */ [];",
    "const os: (string | null // c1\n)/** c2 */[] = [null];",
  ];
  for (const code of codes) {
    const out = formatted(code);
    if (shape(out) !== shape(code))
      wrong(
        failed,
        code,
        "parses back to another tree",
        shape(code),
        shape(out),
      );
    if (sortedTexts(out) !== sortedTexts(code))
      wrong(
        failed,
        code,
        "loses a comment",
        sortedTexts(code),
        sortedTexts(out),
      );
    const again = formatted(out);
    if (again !== out)
      wrong(failed, code, "formats differently again", out, again);
  }
  check(failed);
});

// What `assertSameProgram` makes of `after` against the tree of `before`: "same", or what it threw.
function meaningOf(before: string, after: string): string {
  try {
    assertSameProgram(
      programShape(parse(before, { last: 0 })),
      parse(after, { last: 0 }),
    );
    return "same";
  } catch (e) {
    return e.message;
  }
}

test("output whose tree differs from the source's is refused as a change of meaning", () => {
  const changed = meaningOf("x = a - (b - c);", "x = a - b - c;");
  assert(
    changed.includes("the formatter changed the program's meaning"),
    `a changed meaning gave: ${changed}`,
  );
  const kept = meaningOf("x = a - (b - c);", "x = (a - (b - c));");
  assert(kept === "same", `redundant parentheses gave: ${kept}`);
  const regrouped = meaningOf("x = a && (b && c);", "x = a && b && c;");
  assert(regrouped === "same", `regrouping && gave: ${regrouped}`);
});

test("comments that fall back to an enclosing node are moved in time linear in their number", () => {
  linear(1600, (n) => {
    let lines: string[] = [];
    for (let i: usize = 0; i < n; i++)
      lines.push(`import /* c${i} */ * as m${i} from "m${i}";`);
    const out = formatted(lines.join("\n"));
    assert(!out.startsWith("<format threw"), out);
  });
});

test("comments anywhere are kept, in order, with the tree the same and formatting stable", () => {
  keepsComments([
    "print(w!.c /* c2 */ !.next());",
    "@named( /* c1 */ 1) function f(\n// c2\n\n/* c3 */\n) {}",
    'type Clash = \n// c1\n{ [K in "a" | "b" as\n// c2\n "same"]: // c3\n i64 };',
    "function f() { return (// c\n a); }",
    "function f() { return a\n// c\n.b }",
    "function f() { return (/* a\n b */ x) }",
    "function f() { return o.\n/*c*/\nn }",
    "function f() { throw (// c\n a); }",
    "x = `${a}${// c\nb}`;",
    "let i: // c2\n usize = 0// c3\n;",
    "x = xs// c2\n[ // c3\n0];",
    "for/*c1*/ (let i = 0; i < 1; i++) {}",
    "for (const x of// c1\n xs) {}",
    "for (let i = // c1\n0; i < 50; i++) {}",
    'import /*c1*/* as fs from "node:fs";',
    'import m = require("./other") /* c1 */ ;',
    'export * from // c2\n  /* c3 */ "./doubling";',
    "export { add, times3 as /*c3*/triple };",
    "class // c1\nDog extends Animal {}",
    "class Dog\n// c1\n extends Animal {}",
    "class Point  /* c1 */ {}",
    "interface /* c1 */  Empty {}",
    "enum /* c */ E { A }",
    "type U2 = (infer // c1\nU)[];",
    "const t: [/* c */] = [];",
    "const [/* c */] = a;",
    "const f = (a) => // c\n(b) => 1;",
    "function g</* c */ const U>() {}",
    "x = Mode./*c*/Off;",
    "outer: for (;;) { break /*c*/ outer; }",
    "x = import /*c*/ .meta;",
    "function* g() { yield (// c\n a); }",
    "x = a ?? throw (// c\n b);",
    "x = `a\\r\\nb`;",
    "function main() {\n  const ch \n/* c1 */\n=// c2\n new Channel<i64>(n);\n}",
    "const f = (n: i64) => n + (name.length as \n// c2\ni64)/** c3 */;",
    "function bad(u // c2\n: Ref<A /* c3 */  | B>): Ref<i64> {}",
    "declare function  // c1\nmain\n// c2\n(): void;",
    "declare class // c\nA {}",
    "const ch = new Channel<// c1\n // c2\nstring>(2);",
    "function /* c1 */  main(/** c2 */) {}",
    "function main // c2\n(// c3\n) {}",
    "let n = match (x) {\n  case/*c1*/ _ => /* c2 */ {},\n};",
    "infer_: { type U2<T> = T extends (infer // c1\nU)[] ? U : never; }",
    "let n = match (x) { case Seq\n// c2\n.Nil => 0, case _ => 1 };",
    "const [/* c */] = a;",
    "x = a ?? throw (// c\n b);",
    "function* g() { yield (// c\n a); }",
    "function f(t: [/* c */]) {}",
    "x = `${a /* c */}`;",
    't[0]  // c1\n= "x";// c2\nconsole.log(t[ // c3\n1]);',
    "function deep<T>(x // c1\n:// c2\n T, n: i64) {}",
    'import React/** c1 */, { useState } from "react";\nconst lazy = await import// c2\n("./lazy.ts");',
  ]);
});

test("a template's CR and CRLF line endings read as LF, as JavaScript reads them", () => {
  // The two programs differ only in the template, so comparing their trees compares the templates.
  const cr = shape("x = `a\rb\r\nc`;");
  const lf = shape("x = `a\nb\nc`;");
  assert(
    cr === lf,
    `the template's tree:\n--- expected\n${lf}\n--- got\n${cr}`,
  );
  const out = formatted("x = `a\r\nb${c}\rd`;\r\n");
  assert(out === "x = `a\nb${c}\nd`;\n", `formatted as ${JSON.stringify(out)}`);
});

test("a long array of numbers fills its lines in time linear in its length", () => {
  linear(16000, (n) => {
    let numbers: string[] = [];
    for (let i: usize = 0; i < n; i++) numbers.push(`${i}`);
    const out = formatted(`x = [${numbers.join(", ")}];`);
    assert(!out.startsWith("<format threw"), out);
  });
});

test("@blocking prints on its own line before a function, an exported one and a declare function", () => {
  differ([
    [
      "@blocking function f() {}",
      "@blocking\nfunction f() {}\n",
      "Fish's mark for a function that blocks its thread",
    ],
    [
      "@blocking export function f() {}",
      "@blocking\nexport function f() {}\n",
      "Fish's mark for a function that blocks its thread",
    ],
    [
      "export @blocking function f() {}",
      "@blocking\nexport function f() {}\n",
      "Fish's mark for a function that blocks its thread",
    ],
    [
      "@blocking declare function f(): void;",
      "@blocking\ndeclare function f(): void;\n",
      "Fish's mark for a function that blocks its thread",
    ],
  ]);
});

test("@inline and @cold print on their own lines before a function and an exported one", () => {
  differ([
    [
      "@inline function f() {}",
      "@inline\nfunction f() {}\n",
      "Fish's inlining hint",
    ],
    [
      '@inline("always") @cold function f() {}',
      '@inline("always")\n@cold\nfunction f() {}\n',
      "Fish's inlining and cold hints",
    ],
    [
      '@blocking @inline("never") export function f() {}',
      '@blocking\n@inline("never")\nexport function f() {}\n',
      "Fish's marks on an exported function",
    ],
  ]);
});

test("a declared C function's macros print before declare, its parameters' in place", () => {
  differ([
    [
      "@owns declare function f(): MutPtr<T>;",
      "@owns declare function f(): MutPtr<T>;\n",
      "std:ffi's annotations on a C declaration",
    ],
    [
      "@borrows declare function g(@owns p: MutPtr<T>): i32;",
      "@borrows declare function g(@owns p: MutPtr<T>): i32;\n",
      "std:ffi's annotations on a C declaration",
    ],
  ]);
});

// A file mixing formatted and unformatted lines, for range formatting: line 4 is inside `f`.
function ranged(): string {
  return "const   a=1\nfunction f(){\nlet x=1\n  let   y=2\nreturn x+y\n}\nconst b=2\n";
}

// `src` formatted over lines `first` to `last`, or what formatting threw.
function inRange(src: string, first: i64, last: i64): string {
  try {
    return formatRange(src, first, last);
  } catch (e) {
    return `<formatRange threw: ${e.message}>`;
  }
}

test("a range formats the statements its lines touch and leaves every other line as written", () => {
  same(
    inRange(ranged(), 1, 1),
    "const a = 1;\nfunction f(){\nlet x=1\n  let   y=2\nreturn x+y\n}\nconst b=2\n",
    "line 1",
  );
  same(
    inRange(ranged(), 2, 6),
    "const   a=1\nfunction f() {\n  let x = 1;\n  let y = 2;\n  return x + y;\n}\nconst b=2\n",
    "the whole function",
  );
  same(
    inRange(ranged(), 5, 7),
    "const   a=1\nfunction f() {\n  let x = 1;\n  let y = 2;\n  return x + y;\n}\nconst b = 2;\n",
    "the function's end and the next statement",
  );
});

test("a range inside a function formats just the statements it touches there, indented as the whole file would be", () => {
  same(
    inRange(ranged(), 4, 4),
    "const   a=1\nfunction f(){\nlet x=1\n  let y = 2;\nreturn x+y\n}\nconst b=2\n",
    "line 4",
  );
  same(
    inRange(ranged(), 3, 4),
    "const   a=1\nfunction f(){\n  let x = 1;\n  let y = 2;\nreturn x+y\n}\nconst b=2\n",
    "lines 3 and 4",
  );
});

test("a range touching no statement leaves the file as it is, and a broken file is still an error", () => {
  same(inRange(ranged(), 40, 50), ranged(), "lines past the end");
  same(
    inRange("let a=1\n\n\nlet b=2\n", 2, 3),
    "let a=1\n\n\nlet b=2\n",
    "blank lines",
  );
  let threw = false;
  try {
    formatRange("const = 1\n", 1, 1);
  } catch (e) {
    threw = e instanceof CompileError;
  }
  assert(threw, "a file that doesn't parse throws its CompileError");
});

test("a range keeps a file's CRLF line endings, on the lines it formats too", () => {
  same(
    inRange("let a=1\r\nlet b=[1,\r\n2]\r\n", 2, 3),
    "let a=1\r\nlet b = [1, 2];\r\n",
    "CRLF",
  );
});

test("a node a prettier-ignore comment leads prints as written", () => {
  golden([
    [
      "// prettier-ignore\nconst  x = [1,2,   3];\nconst y  = 1;",
      "// prettier-ignore\nconst  x = [1,2,   3];\nconst y = 1;\n",
    ],
    [
      "function f() {\n    // prettier-ignore\n    const  x  = 1;\n    const  y  = 2;\n}",
      "function f() {\n  // prettier-ignore\n  const  x  = 1;\n  const y = 2;\n}\n",
    ],
    [
      "// prettier-ignore\nconst m = [\n  1, 0, // first row\n  0, 1,\n];\n",
      "// prettier-ignore\nconst m = [\n  1, 0, // first row\n  0, 1,\n];\n",
    ],
    [
      "class A {\n  // prettier-ignore\n  m = [\n      1,0,\n      0,1 ];\n  n   = 2;\n}",
      "class A {\n  // prettier-ignore\n  m = [\n      1,0,\n      0,1 ];\n  n = 2;\n}\n",
    ],
    [
      "const o = {\n  // prettier-ignore\n  a:   1,\n  b:   2,\n};",
      "const o = {\n  // prettier-ignore\n  a:   1,\n  b: 2,\n};\n",
    ],
    [
      "f(/* prettier-ignore */ a  +  b, c  +  d);",
      "f(/* prettier-ignore */ a  +  b, c + d);\n",
    ],
    [
      "x = a * (/* prettier-ignore */ b  +  c);",
      "x = a * /* prettier-ignore */ (b  +  c);\n",
    ],
    [
      "let x: /* prettier-ignore */ Map<string,   i64> = m;",
      "let x: /* prettier-ignore */ Map<string,   i64> = m;\n",
    ],
    ["const  a = 1; // prettier-ignore", "const a = 1; // prettier-ignore\n"],
  ]);
});
