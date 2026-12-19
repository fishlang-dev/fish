// case: generic_class_sorts_a_narrowed_field
// expect: 3,2,1
// expect: 1,2,3
// Two instances of one class can show the same type, so a comparator is named after the one it is in.
class Box<T extends { w: i64[] | undefined }> {
  v: T;
  constructor(v: T) { this.v = v; }
  down(this: Mut<this>): string {
    if (this.v.w === undefined) return "";
    this.v.w.sort((a, b) => b - a);
    return this.v.w.join(",");
  }
  up(this: Mut<this>): string {
    if (this.v.w === undefined) return "";
    this.v.w.sort((a, b) => a - b);
    return this.v.w.join(",");
  }
}
function main() {
  let b = new Box<{ w: i64[] | undefined }>({ w: [1, 3, 2] });
  console.log(b.down());
  console.log(b.up());
}
