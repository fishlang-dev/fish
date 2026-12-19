// Node ids: what the parser gives every node, apart from the tables in `./nodes.fsh` that key on
// them; and the ids naming a compilation's instances, bodies, locals and classes in its arenas.

// Every node's own number, unique in its compilation, which the compiler's per-node tables key on.
export type Id = { id: usize };

// The counter ids come from, the last one given. Each compilation holds its own, which serves
// every tree it parses or makes, at any time, so none share an id; a tree parsed on its own, as
// the formatter's, has a counter of its own.
export type Ids = { last: usize };

// A fresh id from `ids`.
export function nextId(ids: Mut<Ids>): usize {
  return ++ids.last;
}

// What names one of a compilation's instances, bodies, locals or classes: its place in that
// compilation's arena, from 1, so no id is falsy. Each kind of id is branded so one can't pass for
// another.
export type InstanceId = Brand<usize, "instance">;
export type BodyId = Brand<usize, "body">;
export type LocalId = Brand<usize, "local">;
export type ClassId = Brand<usize, "class">;
// And a body's statements, which bodies may share.
export type TreeId = Brand<usize, "tree">;
