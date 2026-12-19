// Object.assign(target, ...sources) as a statement: each source's fields written into the target's
// fields of the same names, refused when it would add a field or widen a field's type.
// case: object_assign
// expect: 3 4 red
// expect: 10 20 blue
// expect: 7 8
function main() {
  let p = { x: 1, y: 2, color: "green" };
  Object.assign(p, { x: 3, y: 4 }, { color: "red" });
  console.log(p.x, p.y, p.color);
  const color = "blue";
  const moved = { x: 10, y: 20 };
  Object.assign(p, moved, { color });
  console.log(p.x, p.y, p.color);
  const q: { x: i32; y: i32 } = { x: 0, y: 0 };
  let r = { ...q };
  Object.assign(r, { x: 7, y: 8 });
  console.log(r.x, r.y);
}
// case: object_assign_constructor
// expect: localhost 8080
// expect: example.com 8080
class Config {
  host: string;
  port: i64;
  constructor(port: i64) {
    Object.assign(this, { host: "localhost", port });
  }
  update(this: Mut<this>, host: string) {
    Object.assign(this, { host });
  }
}
function main() {
  let c = new Config(8080);
  console.log(c.host, c.port);
  c.update("example.com");
  console.log(c.host, c.port);
}
// case: object_assign_order
// expect: 2 1
function main() {
  let o = { a: 1, b: 2 };
  Object.assign(o, { a: o.b, b: o.a });
  console.log(o.a, o.b);
}
// case: object_assign_adds
// error: has no field 'z', and 'Object.assign' doesn't add fields to an object; build a new one with a spread instead
function main() {
  let p = { x: 1, y: 2 };
  Object.assign(p, { z: 3 });
  console.log(p.x);
}
// case: object_assign_widens
// error: into the field 'name', which holds 'string'; a field's type doesn't widen
function main() {
  let user = { name: "ann" };
  const patch: { name: string | null } = { name: null };
  Object.assign(user, patch);
  console.log(user.name);
}
// case: object_assign_value
// error: 'Object.assign' writes into its target as a statement of its own and gives no value
function main() {
  const a = { x: 1 };
  const b = Object.assign({ x: 0 }, a);
  console.log(b.x);
}
// case: object_assign_const
// error: cannot assign to 'p.x' because 'p' is a constant
function main() {
  const p = { x: 1 };
  Object.assign(p, { x: 2 });
  console.log(p.x);
}
// case: object_assign_args
// error: 'Object.assign' takes the object to write into and the objects to copy from
function main() {
  let p = { x: 1 };
  Object.assign(p);
  console.log(p.x);
}
