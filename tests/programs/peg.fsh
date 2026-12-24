// case: peg_calculator
// expect: 41 0 16 2
// expect: -6
import { grammar, ParseError } from "std:peg";

@grammar(`
  Sum    = _ head:Term tail:Tail* _
  Tail   = _ op:$("+" / "-") _ term:Term
  Term   = num:Number / "(" _ inner:Sum ")"
  Number = [0-9]+
  _      = " "*
`)
class Calc {}

function sum(s: Ref<Sum>): i64 {
  let total = term(s.head);
  for (const t of s.tail) total = t.op === "+" ? total + term(t.term) : total - term(t.term);
  return total;
}

function term(t: Ref<Term>): i64 {
  if (t.num !== null) return parseInt(t.num) ?? 0;
  if (t.inner !== null) return sum(t.inner);
  return 0;
}

function main(): void throws ParseError {
  const s = Calc.parse("1 + (2 - 3) + 41");
  console.log(sum(s), s.start, s.end, s.tail.length);
  console.log(sum(Calc.parse("(1-(2+3))-2")));
}
// case: peg_labels
// expect: a 1 2
// expect: b x y hi
// expect: c z none
import { grammar, ParseError } from "std:peg";

@grammar(`
  // key = value pairs, comma separated, each with an optional note
  List   = first:Pair rest:Next* ","?
  Next   = "," _ pair:Pair
  Pair   = key:Key _ "=" _ value:Value _ note:Note?
  Note   = "#" text:$(!"," .)+
  Key    = [a-zA-Z_] [a-zA-Z_0-9]*
  Value  = quoted:Quoted / word:$[^,# ]+
  Quoted = '"' body:$[^"]* '"'
  _      = " "*
`)
export class Config {}

function main(): void throws ParseError {
  const l = Config.parse(`a = 1, b="x y" #hi, c=z`);
  console.log(l.first.key, l.first.value.word ?? "-", l.rest.length);
  for (const n of l.rest) {
    const v: Ref<Value> = n.pair.value;
    console.log(n.pair.key, v.quoted !== null ? v.quoted.body : v.word ?? "", n.pair.note !== null ? n.pair.note.text : "none");
  }
}
// case: peg_parse_error
// expect: expected " ", [a-zA-Z_] or end of input but found ',' at line 1, column 7
// expect: 6 1 7 3
// expect: expected "b" but found end of input at line 2, column 2
import { grammar, ParseError } from "std:peg";

@grammar(`
  List = Item ("," Item)* ","?
  Item = _ [a-zA-Z_]+ _ "=" _ [0-9]+ _
  _    = " "*
`)
class Pairs {}

@grammar(`
  Lines = "a\n" "a" "b"
`)
class LineParser {}

function main() {
  try {
    Pairs.parse("a = 1,, b = 2");
  } catch (e) {
    console.log(e.message);
    console.log(e.offset, e.line, e.column, e.expected.length);
  }
  try {
    LineParser.parse("a\na");
  } catch (e) {
    console.log(e.message);
  }
}
// case: peg_predicates
// expect: true false true
// expect: émoji 😀 2
import { grammar, ParseError } from "std:peg";

@grammar(`
  Word = !Keyword name:$[a-z]+ &(" " / !.)
  Keyword = ("if" / "else") !. 
`)
class WordParser {}

@grammar(`
  Chars = word:$[^ ]+ " " face:$. rest:$.*
`)
class CharParser {}

function ok(s: string): boolean {
  try {
    WordParser.parse(s);
    return true;
  } catch (e) {
    return false;
  }
}

function main(): void throws ParseError {
  console.log(ok("iffy"), ok("if"), ok("else2") === false);
  const c = CharParser.parse("émoji 😀ab");
  console.log(c.word, c.face, c.rest.length);
}
// case: peg_left_recursion
// error: the rule 'Sum' is left-recursive
import { grammar } from "std:peg";
@grammar(`
  Sum = Sum "+" Num / Num
  Num = [0-9]+
`)
class G {}
function main() {}
// case: peg_indirect_left_recursion
// error: the rule 'A' is left-recursive
import { grammar } from "std:peg";
@grammar(`
  A = B "x"
  B = C? A
  C = "c"
`)
class G {}
function main() {}
// case: peg_undefined_rule
// error: the grammar uses the rule 'Missing', which it doesn't define
import { grammar } from "std:peg";
@grammar(`A = "a" Missing`)
class G {}
function main() {}
// case: peg_label_conflict
// error: the label 'x' in the rule 'S' holds different things in different alternatives
import { grammar } from "std:peg";
@grammar(`
  S = x:A / x:"b"
  A = "a"
`)
class G {}
function main() {}
// case: peg_nested_label
// error: in the grammar at line 1: the label 'y' is inside parentheses
import { grammar } from "std:peg";
@grammar(`S = ("x" y:"a")`)
class G {}
function main() {}
// case: peg_syntax_error
// error: in the grammar at line 3: a literal isn't closed
import { grammar } from "std:peg";
@grammar(`
  S = "a"
  T = "b
`)
class G {}
function main() {}
// case: peg_rule_named_as_class
// error: the rule 'G' has the class's name
import { grammar } from "std:peg";
@grammar(`G = "a"`)
class G {}
function main() {}
// case: peg_not_a_class
// error: '@grammar' applies to a class
import { grammar } from "std:peg";
@grammar(`S = "a"`)
function f() {}
function main() {}
// case: peg_nesting_limit
// expect: the text nests too deep true
// expect: 1 0
// expect: the text nests too deep true
// expect: the text nests too deep true
// expect: the text nests too deep true
// expect: use '*' instead of recursion
// expect: 4000
// A text nesting past the limit is a ParseError, where the parser would otherwise run out of stack.
// Nothing in the grammar can match past it: not another alternative, an option or a predicate.
import { grammar, ParseError } from "std:peg";
@grammar(`
  Sum    = _ head:Term tail:Tail* _
  Tail   = _ op:$("+" / "-") _ term:Term
  Term   = num:Number / "(" _ inner:Sum ")"
  Number = [0-9]+
  _      = " "*
`)
class Calc {}
@grammar(`
  Any = "[" Any? "]"? / !"[" .* / .*
`)
class Lenient {}
@grammar(`
  File = "\n"? List
  List = "x" List / "x"
`)
class Right {}
function calc(s: string) {
  try {
    console.log(Calc.parse(s).end);
  } catch (e) {
    said(e);
    console.log(e.line, e.expected.length);
  }
}
// How many rules fit depends on their size, so only that a good many did is checked.
function said(e: Ref<ParseError>) { console.log(e.message.slice(0, 23), e.offset > 1000); }
async function main(): Promise<void> {
  calc("(".repeat(200000) + "1" + ")".repeat(200000));
  try { console.log(Calc.parse("(".repeat(200000)).end); } catch (e) { said(e); }
  try { console.log(Lenient.parse("[".repeat(200000)).length); } catch (e) { said(e); }
  try { console.log(Right.parse("\n" + "x".repeat(200000)).length); } catch (e) { said(e); }
  try { Right.parse("x".repeat(200000)); } catch (e) { const at = e.message.indexOf("use '*'"); console.log(e.message.slice(at, at + 28)); }
  try { console.log(Right.parse("x".repeat(4000)).length); } catch (e) { said(e); }
}
// case: peg_deep_values_move
// expect: 4001
// expect: 6
// timeout: 5
// Each rule's value is moved into the one holding it. Copied instead, a value is copied again at
// every level around it, and this nesting parsed 30 times takes minutes.
import { grammar, ParseError } from "std:peg";
@grammar(`
  Sum    = head:Term tail:Tail*
  Tail   = "+" term:Term
  Term   = num:Number / "(" inner:Sum ")"
  Number = [0-9]+
`)
class Calc {}
function main(): void throws ParseError {
  const text = "(".repeat(2000) + "1" + ")".repeat(2000);
  let end: i64 = 0;
  for (let i = 0; i < 30; i++) end = Calc.parse(text).end;
  console.log(end);
  const s = Calc.parse("1+(2+3)");
  let total: i64 = 0;
  if (s.head.num !== null) total += parseInt(s.head.num) ?? 0;
  for (const t of s.tail)
    if (t.term.inner !== null) for (const u of t.term.inner.tail) if (u.term.num !== null && t.term.inner.head.num !== null) total += (parseInt(u.term.num) ?? 0) + (parseInt(t.term.inner.head.num) ?? 0);
  console.log(total);
}
// case: peg_large_rules_main_stack
// expect: 1615
// expect: the text nests too deep
// A rule of many labels takes a large frame, and a sync main has an eighth of a worker's stack, so
// the text is refused once little of it is left.
import { grammar } from "std:peg";
@grammar(`
  Select  = "select" _ distinct:Word? cols:Cols "from" _ table:Table join:Join? where:Where? group:Group? having:Having? order:Order? limit:Limit? offset:Offset?
  Word    = text:$"distinct" _
  Cols    = first:Name rest:MoreCol*
  MoreCol = "," _ name:Name
  Table   = "(" _ sub:Select ")" _ as:Name? / name:Name alias:Alias?
  Alias   = "as" _ name:Name
  Join    = "join" _ table:Name "on" _ left:Name "=" _ right:Name
  Where   = "where" _ left:Name op:$[=<>] _ right:Name
  Group   = "group by" _ first:Name second:Alias?
  Having  = "having" _ left:Name op:$[=<>] _ right:Name
  Order   = "order by" _ by:Name desc:Desc?
  Desc    = text:$("desc" / "asc") _
  Limit   = "limit" _ n:Number
  Offset  = "offset" _ n:Number
  Number  = text:$[0-9]+ _
  Name    = !("from" / "join" / "where" / "group" / "order" / "having" / "limit" / "offset") text:$([a-z_] [a-z0-9_]*) _
  _       = [ \n\t]*
`)
class Sql {}
function nested(n: usize): string {
  try {
    return String(Sql.parse("select a from (".repeat(n) + "select a from t" + ")".repeat(n)).end);
  } catch (e) { return e.message.slice(0, 23); }
}
function main(): void {
  console.log(nested(100));
  console.log(nested(20000));
}
// case: peg_larger_rules_worker_stack
// expect: 403
// expect: the text nests too deep
// The same on a worker, with a rule larger still.
import { grammar } from "std:peg";
@grammar(`
  Stmt = "(" inner:Stmt ")" c0:C0? c1:C1? c2:C2? c3:C3? c4:C4? c5:C5? c6:C6? c7:C7? c8:C8? c9:C9? / "x" leaf:Name c0:C0? c1:C1? c2:C2? c3:C3? c4:C4? c5:C5? c6:C6? c7:C7? c8:C8? c9:C9?
  C0 = "k0" left:Name op:$[=<>] right:Name alias:Alias?
  C1 = "k1" left:Name op:$[=<>] right:Name alias:Alias?
  C2 = "k2" left:Name op:$[=<>] right:Name alias:Alias?
  C3 = "k3" left:Name op:$[=<>] right:Name alias:Alias?
  C4 = "k4" left:Name op:$[=<>] right:Name alias:Alias?
  C5 = "k5" left:Name op:$[=<>] right:Name alias:Alias?
  C6 = "k6" left:Name op:$[=<>] right:Name alias:Alias?
  C7 = "k7" left:Name op:$[=<>] right:Name alias:Alias?
  C8 = "k8" left:Name op:$[=<>] right:Name alias:Alias?
  C9 = "k9" left:Name op:$[=<>] right:Name alias:Alias?
  Alias = "as" name:Name
  Name = text:$([a-z]+)
`)
class Wide {}
function nested(n: usize): string {
  try {
    return String(Wide.parse("(".repeat(n) + "xab" + ")".repeat(n)).end);
  } catch (e) { return e.message.slice(0, 23); }
}
async function main(): Promise<void> {
  console.log(nested(200));
  console.log(nested(20000));
}
