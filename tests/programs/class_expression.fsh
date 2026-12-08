// case: class_expression_const
const Point = class {
  constructor(public x: i64, public y: i64) {}
  sum(): i64 {
    return this.x + this.y;
  }
};

function main() {
  const p = new Point(3, 4);
  console.log(p.sum());
  const q: Point = new Point(1, 2);
  console.log(q.x);
}
// expect: 7
// expect: 1
// case: class_expression_same_name
const Counter = class Counter {
  n: i64 = 0;
  static start(): Counter {
    return new Counter();
  }
};

function main() {
  let c = Counter.start();
  c.n += 2;
  console.log(c.n);
}
// expect: 2
// case: class_expression_exported
export const Greeter = class {
  constructor(public name: string) {}
  greet(): string {
    return `hi ${this.name}`;
  }
};

function main() {
  console.log(new Greeter("fish").greet());
}
// expect: hi fish
// case: class_expression_local
function area(w: i64, h: i64): i64 {
  const Rect = class {
    constructor(public w: i64, public h: i64) {}
    area(): i64 {
      return this.w * this.h;
    }
  };
  return new Rect(w, h).area();
}

function main() {
  console.log(area(3, 5));
}
// expect: 15
// case: class_expression_extends
class Animal {
  constructor(public name: string) {}
}

const Dog = class extends Animal {
  speak(): string {
    return `${this.name} barks`;
  }
};

function main() {
  console.log(new Dog("Rex").speak());
}
// expect: Rex barks
// case: class_expression_own_name
const A = class B {};

function main() {}
// error: class expressions with a name of their own are not supported yet
// case: class_expression_let
function main() {
  let C = class {};
}
// error: class expressions are not supported yet
