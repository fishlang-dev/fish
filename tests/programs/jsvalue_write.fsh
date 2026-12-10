// case: jsvalue_write_from
// expect: fish
// expect: 2.5
// expect: 2
// expect: true
function main() {
  const o = JsValue.from({ x: 1, y: 2.5 });
  o.set("name", "fish");
  const name = o.get("name");
  if (typeof name === "string") console.log(name);
  const y = o.get("y");
  if (typeof y === "number") console.log(y);
  const list = JsValue.from([1, 2, 3]);
  list.setAt(0, "first");
  const two = list.at(1);
  if (typeof two === "number") console.log(two);
  console.log(list.at(0) !== undefined);
}
// case: jsvalue_write_property
// error: a 'JsValue' could be anything, as an 'unknown' could, so its properties are written with 'set': 'v.set("x", value)'
function main() {
  const v = JsValue.from(1);
  v.x = 1;
}
// case: jsvalue_write_element
// error: a 'JsValue' could be anything, as an 'unknown' could, so its elements are written with 'setAt': 'v.setAt(i, value)'
function main() {
  const v = JsValue.from(1);
  v[0] = 1;
}
// case: jsvalue_write_implicit
// error: a Fish value becomes a JS value only where a call or a write gives it to JS, or through 'JsValue.from(value)'
function main() {
  const xs: (JsValue | string)[] = [JsValue.from(1), "s"];
  const ys: JsValue[] = xs;
}
// case: jsvalue_write_set_args
// error: 'set' takes a key, as a 'string', then the value to write
function main() {
  const v = JsValue.from(1);
  v.set("x");
}
