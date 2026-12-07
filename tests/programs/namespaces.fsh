// case: namespace_members
// expect: hello-world
// expect: 2
namespace Util {
  export function slug(s: string): string {
    return s.toLowerCase().replaceAll(" ", "-");
  }
  export const two = 2;
}
function main() {
  console.log(Util.slug("Hello World"));
  console.log(Util.two);
}
// case: namespace_private_helper
// expect: [a]
namespace Fmt {
  function wrap(s: string): string {
    return "[" + s + "]";
  }
  export function show(s: string): string {
    return wrap(s);
  }
}
function wrap(s: string): string {
  return s;
}
function main() {
  console.log(Fmt.show(wrap("a")));
}
// case: namespace_unexported
// error: error[E0902]: 'wrap' isn't exported from namespace 'Fmt'
namespace Fmt {
  function wrap(s: string): string {
    return "[" + s + "]";
  }
}
function main() {
  console.log(Fmt.wrap("a"));
}
// case: namespace_no_member
// error: error[E0902]: namespace 'Fmt' has no member 'nope'
namespace Fmt {
  export const a = 1;
}
function main() {
  console.log(Fmt.nope);
}
// case: namespace_nested
// expect: 5
// expect: 6
namespace Geo {
  export namespace Inner {
    export const five = 5;
  }
  export function six(): i64 {
    return Inner.five + 1;
  }
}
function main() {
  console.log(Geo.Inner.five);
  console.log(Geo.six());
}
// case: namespace_dotted
// expect: 3
namespace A.B {
  export const three = 3;
}
function main() {
  console.log(A.B.three);
}
// case: namespace_merged
// expect: 1 2
namespace Pair {
  export const one = 1;
}
namespace Pair {
  const two = 2;
  export function both(): string {
    return `${one} ${two}`;
  }
}
function main() {
  console.log(Pair.both());
}
// case: namespace_types
// expect: 4
// expect: red
namespace Shapes {
  export class Square {
    side: i64;
    constructor(side: i64) {
      this.side = side;
    }
    area(): i64 {
      return this.side * this.side;
    }
  }
  export enum Color { Red = "red", Blue = "blue" }
  export type Size = i64;
}
function main() {
  const s: Shapes.Square = new Shapes.Square(2);
  const n: Shapes.Size = s.area();
  console.log(n);
  const c: Shapes.Color = Shapes.Color.Red;
  console.log(c);
}
// case: namespace_not_a_value
// error: error[E0801]: namespace 'Util' isn't a value, so it can't be passed, stored or returned
namespace Util {
  export const a = 1;
}
function main() {
  const u = Util;
}
// case: namespace_nested_not_a_value
// error: namespace 'Geo.Inner' isn't a value or a type
namespace Geo {
  export namespace Inner {
    export const a = 1;
  }
}
function main() {
  const u = Geo.Inner;
}
// case: namespace_statement_refused
// error: error[E0801]: a namespace holds only declarations here
namespace Util {
  console.log("hi");
}
function main() {}
// case: namespace_shadowed
// expect: 9
namespace Util {
  export const a = 1;
}
function main() {
  const Util = { a: 9 };
  console.log(Util.a);
}
