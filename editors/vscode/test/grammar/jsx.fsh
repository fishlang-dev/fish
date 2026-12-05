// SYNTAX TEST "source.fsh" "server-side JSX beside Fish's forms"

const page = <div class="card" hidden>if match (x) case {n |> f(%)}</div>;
//           ^ punctuation.definition.tag.begin.fsh
//            ^^^ entity.name.tag.fsh
//                ^^^^^ entity.other.attribute-name.fsh
//                      ^^^^^^ string.quoted.double.fsh
//                             ^^^^^^ entity.other.attribute-name.fsh
//                                   ^ punctuation.definition.tag.end.fsh
//                                    ^^ meta.jsx.children.fsh
//                                    ^^ - keyword.control.conditional.ts
//                                       ^^^^^ - keyword.control.match.fsh
//                                                 ^^^^ - keyword.control.switch.ts
//                                                      ^ punctuation.section.embedded.begin.fsh
//                                                         ^^ keyword.operator.pipe.fsh
//                                                              ^ variable.language.topic.fsh
//                                                                 ^^ punctuation.definition.tag.begin.fsh
//                                                                   ^^^ entity.name.tag.fsh

const list = <><Card title={t} />{items}&amp;</>;
//           ^ punctuation.definition.tag.begin.fsh
//            ^ punctuation.definition.tag.end.fsh
//              ^^^^ support.class.component.fsh
//                   ^^^^^ entity.other.attribute-name.fsh
//                             ^^ punctuation.definition.tag.end.fsh
//                                      ^^^^^ constant.character.entity.fsh
//                                           ^^ punctuation.definition.tag.begin.fsh

const n = <i64>x;
//        ^ - punctuation.definition.tag.begin.fsh
//         ^^^ support.type.primitive.fsh

const id = <T>(x: T): T => x;
//         ^ - punctuation.definition.tag.begin.fsh
//          ^ - support.class.component.fsh

const less = a <b && c > d;
//             ^^ - meta.tag.jsx.fsh

const s = match (k) {
//        ^^^^^ keyword.control.match.fsh
  case 1 => <b>one</b>,
//          ^ punctuation.definition.tag.begin.fsh
//           ^ entity.name.tag.fsh
//             ^^^ meta.jsx.children.fsh
  case _ => <br />,
//           ^^ entity.name.tag.fsh
//              ^^ punctuation.definition.tag.end.fsh
};
//<- - meta.tag.jsx.fsh

function Page(): Html {
  return (
    <main>
//  ^ punctuation.definition.tag.begin.fsh
//   ^^^^ entity.name.tag.fsh
      <p>while {x}</p>
//    ^ punctuation.definition.tag.begin.fsh
//       ^^^^^ - keyword.control.loop.ts
    </main>
//  ^^ punctuation.definition.tag.begin.fsh
  );
}
//<- - meta.tag.jsx.fsh
