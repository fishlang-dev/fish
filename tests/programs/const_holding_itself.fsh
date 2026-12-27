// case: const_class_holding_itself_in_an_array
// expect: a 0
class Node {
  name: string;
  kids: Node[] = [];
  constructor(name: string) {
    this.name = name;
  }
}
const root = new Node("a");
function main(): void {
  console.log(root.name, root.kids.length);
}

// case: const_tree_of_a_class
// expect: 6 11 6 3
class Node {
  n: i64;
  kids: Node[] = [];
  constructor(n: i64) {
    this.n = n;
  }
}
function tree(depth: i64): Node {
  let node = new Node(depth);
  if (depth > 0) {
    node.kids.push(tree(depth - 1));
    node.kids.push(tree(0));
  }
  return node;
}
function sum(node: Ref<Node>): i64 {
  let total = node.n;
  for (const kid of node.kids) total += sum(kid);
  return total;
}
const root: Node = tree(3);
function main(): void {
  let copy = root.clone();
  copy.kids.push(new Node(5));
  console.log(sum(root), sum(copy), sum(root), copy.kids.length);
}

// case: const_class_holding_itself_in_a_map
// expect: 1 2 0
class Node {
  n: i64;
  kids: Map<string, Node> = new Map<string, Node>();
  constructor(n: i64) {
    this.n = n;
  }
}
function parent(): Node {
  let node = new Node(1);
  node.kids.set("a", new Node(2));
  return node;
}
const root: Node = parent();
function main(): void {
  const kid = root.kids.get("a")!;
  console.log(root.n, kid.n, kid.kids.size);
}

// case: const_class_holding_itself_in_a_union
// expect: 1 one leaf
class Leaf {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}
class Node {
  n: i64;
  side: Leaf | Node[];
  constructor(n: i64, side: Leaf | Node[]) {
    this.n = n;
    this.side = side;
  }
}
const root: Node = new Node(1, [new Node(2, new Leaf("one leaf"))]);
function leaves(node: Ref<Node>): string {
  if (node.side instanceof Leaf) return node.side.name;
  let names = "";
  for (const kid of node.side) names += leaves(kid);
  return names;
}
function main(): void {
  console.log(root.n, leaves(root));
}

// case: const_generic_class_holding_itself
// expect: 1 2 a b
class Node<T> {
  value: T;
  kids: Node<T>[];
  constructor(value: T, kids: Node<T>[]) {
    this.value = value;
    this.kids = kids;
  }
}
const numbers: Node<i64> = new Node<i64>(1, [new Node<i64>(2, [])]);
const names: Node<string> = new Node<string>("a", [new Node<string>("b", [])]);
function main(): void {
  console.log(
    numbers.value,
    numbers.kids[0].value,
    names.value,
    names.kids[0].value,
  );
}

// case: const_classes_holding_each_other
// expect: 1 2 3
class Folder {
  n: i64;
  files: File[];
  constructor(n: i64, files: File[]) {
    this.n = n;
    this.files = files;
  }
}
class File {
  n: i64;
  archives: Folder[];
  constructor(n: i64, archives: Folder[]) {
    this.n = n;
    this.archives = archives;
  }
}
const root: Folder = new Folder(1, [new File(2, [new Folder(3, [])])]);
function main(): void {
  console.log(root.n, root.files[0].n, root.files[0].archives[0].n);
}

// case: const_class_whose_base_holds_it
// expect: 1 2 0
class Shape {
  n: i64 = 1;
  parts: Square[] = [];
}
class Square extends Shape {
  side: i64 = 2;
}
const square: Square = new Square();
function main(): void {
  console.log(square.n, square.side, square.parts.length);
}

// case: const_class_holding_itself_in_a_lock
// expect: 5 0
class Node {
  n: i64 = 5;
  kids: Lock<Node[]> = new Lock<Node[]>([]);
}
const root: Node = new Node();
function main(): void {
  root.kids.update((kids) => {
    console.log(root.n, kids.length);
  });
}

// case: const_static_field_of_a_class_holding_itself
// expect: 1 2
class Node {
  n: i64;
  kids: Node[];
  constructor(n: i64, kids: Node[]) {
    this.n = n;
    this.kids = kids;
  }
  static readonly root: Node = new Node(1, [new Node(2, [])]);
}
function main(): void {
  console.log(Node.root.n, Node.root.kids[0].n);
}

// case: const_comptime_value_of_a_class_holding_itself
// expect: 1 2
class Node {
  n: i64;
  kids: Node[];
  constructor(n: i64, kids: Node[]) {
    this.n = n;
    this.kids = kids;
  }
}
function made(): Node {
  return new Node(1, [new Node(2, [])]);
}
function main(): void {
  const node = comptime made();
  console.log(node.n, node.kids[0].n);
}

// case: const_lazy_and_default_of_a_class_holding_itself
// expect: 2 3
class Node {
  n: i64;
  kids: Node[];
  constructor(n: i64, kids: Node[]) {
    this.n = n;
    this.kids = kids;
  }
}
const later: Lazy<Node> = lazy(() => new Node(1, [new Node(2, [])]));
function first(node: Node = new Node(1, [new Node(3, [])])): i64 {
  return node.kids[0].n;
}
function main(): void {
  console.log(later.kids[0].n, first());
}

// case: const_ring_of_shared_nodes
// expect: 1 2 1
class Node {
  n: i64;
  next: Rc<Node>[] = [];
  back: Weak<Node>[] = [];
  constructor(n: i64) {
    this.n = n;
  }
}
function ring(): Rc<Node> {
  const first = new Rc<Node>(new Node(1));
  const second = new Rc<Node>(new Node(2));
  const back = first.downgrade();
  second.update((node) => {
    node.back.push(back);
  });
  first.update((node) => {
    node.next.push(second);
  });
  return first;
}
const start: Rc<Node> = ring();
function main(): void {
  const again = start.next[0].back[0].upgrade()!;
  console.log(start.n, start.next[0].n, again.n);
}

// case: const_class_holding_itself_and_a_function
// error: '(n: i64) => i64' (in 'Node') can't be computed while compiling
class Node {
  kids: Node[] = [];
  run: ((n: i64) => i64)[] = [];
}
const root: Node = new Node();
function main(): void {
  console.log(root.kids.length);
}
