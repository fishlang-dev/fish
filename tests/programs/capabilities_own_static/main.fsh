// expect: theirs a b true
// A static method on a type of the program's own is its own, whatever its name, and its own code may
// read a field named 'static' by a key. So may a dependency when no value of the field can be called.
import { bare, go } from "files";

class Page {
  at: string;

  constructor(at: string) {
    this.at = at;
  }

  static open(path: string): Page {
    return new Page(path);
  }
}

interface Site {
  static: string;
}

function dir(s: Ref<Site>): string {
  return s["static"];
}

function part<T extends { static: string }>(s: Ref<T>): string {
  return s["static"];
}

function main(): void {
  console.log(
    go(new Page("own")).at,
    dir({ static: "a" }),
    part({ static: "b" }),
    bare({ static: null }),
  );
}
