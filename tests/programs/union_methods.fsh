// case: union_methods_agree
class Fish {
  name: string;
  constructor(name: string) { this.name = name; }
  isFish(): boolean { return true; }
  greet(greeting: string, times: i64): string { return `${greeting} ${this.name} x${times}`; }
}
class Bird {
  name: string;
  constructor(name: string) { this.name = name; }
  isFish(): boolean { return false; }
  greet(greeting: string, times: i64): string { return `${greeting}, bird ${this.name} x${times}`; }
}
function main(): void {
  const pets: (Fish | Bird)[] = [new Fish("Nemo"), new Bird("Tweety")];
  for (const pet of pets) console.log(pet.isFish(), pet.greet("hi", 2));
  const pet: Fish | Bird = new Bird("Polly");
  if (!pet.isFish()) console.log("not a fish");
  console.log(pet.name);
}
// expect: true hi Nemo x2
// expect: false hi, bird Tweety x2
// expect: not a fish
// expect: Polly
// case: union_methods_inherited
class Animal {
  legs: i64;
  constructor(legs: i64) { this.legs = legs; }
  describe(): string { return `${this.legs} legs`; }
}
class Dog extends Animal {
  constructor() { super(4); }
}
class Snake {
  describe(): string { return "no legs"; }
}
function main(): void {
  const a: Dog | Snake = new Dog();
  const b: Dog | Snake = new Snake();
  console.log(a.describe(), b.describe());
}
// expect: 4 legs no legs
// case: union_methods_returns_differ
class Count {
  value(): i64 { return 3; }
}
class Label {
  value(): string { return "three"; }
}
function show(x: Count | Label): void {
  const v = x.value();
  console.log(typeof v === "string" ? `text ${v}` : `number ${v}`);
}
function main(): void {
  show(new Count());
  show(new Label());
}
// expect: number 3
// expect: text three
// case: union_methods_void
class On {
  report(): void { console.log("on"); }
}
class Off {
  report(): void { console.log("off"); }
}
function main(): void {
  const lights: (On | Off)[] = [new On(), new Off()];
  for (const l of lights) l.report();
}
// expect: on
// expect: off
// case: union_methods_temporary_and_field
class Fish {
  isFish(): boolean { return true; }
}
class Bird {
  isFish(): boolean { return false; }
}
class Owner {
  pet: Fish | Bird;
  constructor(pet: Fish | Bird) { this.pet = pet; }
}
function pick(fish: boolean): Fish | Bird {
  return fish ? new Fish() : new Bird();
}
function main(): void {
  console.log(pick(true).isFish(), pick(false).isFish());
  const owner = new Owner(new Bird());
  console.log(owner.pet.isFish());
}
// expect: true false
// expect: false
// case: union_methods_missing
class Fish {
  swim(): string { return "swims"; }
}
class Bird {
  fly(): string { return "flies"; }
}
function main(): void {
  const pet: Fish | Bird = new Fish();
  console.log(pet.swim());
}
// error: 'Bird | Fish' has no method 'swim': 'Bird' doesn't declare it, and every member must
// case: union_methods_params_differ
class Fish {
  move(speed: i64): string { return `swims ${speed}`; }
}
class Bird {
  move(where: string): string { return `flies ${where}`; }
}
function main(): void {
  const pet: Fish | Bird = new Fish();
  console.log(pet.move(3));
}
// error: takes different parameters in
// case: union_methods_mutating
class Fish {
  meals: i64 = 0;
  feed(this: Mut<this>): void { this.meals += 1; }
}
class Bird {
  meals: i64 = 0;
  feed(this: Mut<this>): void { this.meals += 1; }
}
function main(): void {
  let pet: Fish | Bird = new Fish();
  pet.feed();
}
// error: methods changing or taking over 'this' called on a union, as
