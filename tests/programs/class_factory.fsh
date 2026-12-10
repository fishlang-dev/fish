// case: class_factory_mixin
type Constructor<T = {}> = new (...args: any[]) => T;

function Timestamped<TBase extends Constructor>(Base: TBase) {
  return class extends Base {
    timestamp: i64 = 42;
    stamp(): string {
      return `at ${this.timestamp}`;
    }
  };
}

class User {
  constructor(public name: string) {}
}

class Admin extends Timestamped(User) {
  greet(): string {
    return `${this.name} ${this.stamp()}`;
  }
}

function main() {
  const a = new Admin("ann");
  console.log(a.greet());
  console.log(a.timestamp);
}
// expect: ann at 42
// expect: 42
// case: class_factory_two_bases
function Counted(Base: typeof Object) {
  return class extends Base {
    count: i64 = 0;
    bump(this: Mut<this>): i64 {
      this.count += 1;
      return this.count;
    }
  };
}

class Cat {
  constructor(public name: string) {}
}

class Dog {
  constructor(public name: string) {}
}

class Tom extends Counted(Cat) {}
class Rex extends Counted(Dog) {}
class Felix extends Counted(Cat) {}

function main() {
  let t = new Tom("tom");
  t.bump();
  console.log(`${t.name} ${t.bump()}`);
  let r = new Rex("rex");
  console.log(`${r.name} ${r.bump()}`);
  let f = new Felix("felix");
  console.log(`${f.name} ${f.bump()}`);
}
// expect: tom 2
// expect: rex 1
// expect: felix 1
// case: class_factory_nested
type Constructor<T = {}> = new (...args: any[]) => T;

function Tagged<TBase extends Constructor>(Base: TBase) {
  return class extends Base {
    tag: string = "tagged";
  };
}

function Loud<TBase extends Constructor>(Base: TBase) {
  return class extends Base {
    shout(): string {
      return this.word.toUpperCase();
    }
  };
}

class Word {
  constructor(public word: string) {}
}

class Both extends Loud(Tagged(Word)) {
  show(): string {
    return `${this.shout()} ${this.tag}`;
  }
}

function main() {
  console.log(new Both("hey").show());
}
// expect: HEY tagged
// case: class_factory_super
type Constructor<T = {}> = new (...args: any[]) => T;

class Shape {
  describe(): string {
    return "shape";
  }
}

function Bordered<TBase extends Constructor<Shape>>(Base: TBase) {
  return class extends Base {
    describe(): string {
      return `bordered ${super.describe()}`;
    }
  };
}

class Box extends Bordered(Shape) {}

function main() {
  console.log(new Box().describe());
}
// expect: bordered shape
// case: class_factory_exported
type Constructor<T = {}> = new (...args: any[]) => T;

export function Named<TBase extends Constructor>(Base: TBase) {
  return class extends Base {
    label(): string {
      return "named";
    }
  };
}

class Thing {}

export class Item extends Named(Thing) {}

function main() {
  console.log(new Item().label());
}
// expect: named
// case: class_factory_value_argument
function Tagged(Base: typeof Object, tag: string) {
  return class extends Base {};
}

class Thing {}

class Item extends Tagged(Thing, "x") {}

function main() {}
// error: base class expressions are not supported yet
