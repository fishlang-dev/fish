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
