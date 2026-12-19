// error: since 'Box<{ alpha: string; bravo: string; charlie: string; delta: string; echo: string; foxtrot: string; golf: string; hotel: string; india: string; juliet: string }>.fail' can throw
// A method is kept under a short name for its class, which a message shows whole.
type Wide = {
  alpha: string;
  bravo: string;
  charlie: string;
  delta: string;
  echo: string;
  foxtrot: string;
  golf: string;
  hotel: string;
  india: string;
  juliet: string;
};
class Box<T> {
  held: T;
  constructor(held: T) {
    this.held = held;
  }
  fail(): void throws Error {
    throw new Error("no");
  }
}
function wide(): Wide {
  return {
    alpha: "a",
    bravo: "b",
    charlie: "c",
    delta: "d",
    echo: "e",
    foxtrot: "f",
    golf: "g",
    hotel: "h",
    india: "i",
    juliet: "j",
  };
}
function main() {
  let b = new Box<Wide>(wide());
  b.fail();
}
