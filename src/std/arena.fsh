// An arena: a value moved in with alloc stays where it is until the arena drops, when every value
// is dropped, so alloc lends it back for as long as the arena is borrowed. A chunk is filled to the
// room reserved for it and never grows, which keeps a value in place while later ones are added.
// The count is a Cell so an arena, changed through a shared reference, stays on one thread.
class Arena<T> {
  private chunks: T[][] = [];
  private count: Cell<usize> = new Cell<usize>(0);
  // The chunk alloc fills. Those after it are empty, kept by reset for alloc to fill again.
  private filling: usize = 0;
  get length(): usize {
    return this.count.get();
  }
  alloc(this: Cell<this>, value: T): Mut<T> {
    if (
      this.chunks.length > 0 &&
      this.chunks[this.filling].length === this.chunks[this.filling].capacity
    )
      this.filling += 1;
    if (this.filling === this.chunks.length) {
      let chunk: T[] = [];
      chunk.reserve(
        this.chunks.length < 9 ? 8 << (this.chunks.length as i64) : 4096,
      );
      this.chunks.push(chunk);
    }
    this.count.set(this.count.get() + 1);
    this.chunks[this.filling].push(value);
    return this.chunks[this.filling][this.chunks[this.filling].length - 1];
  }
  // Drops every value, newest first as the arena's own drop does, and keeps the chunks' room for
  // what is allocated next. Taking the arena mutably is what proves no reference alloc gave is
  // still in use.
  reset(this: Mut<this>): void {
    let i = this.chunks.length;
    while (i > 0) {
      i -= 1;
      while (this.chunks[i].length > 0) this.chunks[i].pop();
    }
    this.count.set(0);
    this.filling = 0;
  }
  // Newest first, as a function's variables are dropped. A value holds references only to values
  // added before it, since none can be stored through the reference alloc gave, so whatever a
  // value's own disposer reads is still there.
  [Symbol.dispose](this: Mut<this>) {
    while (this.chunks.length > 0) {
      while (this.chunks[this.chunks.length - 1].length > 0)
        this.chunks[this.chunks.length - 1].pop();
      this.chunks.pop();
    }
  }
}
