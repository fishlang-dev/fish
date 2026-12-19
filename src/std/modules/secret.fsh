// A value kept out of logs and output: printed, put in a string or inspected it shows
// "[redacted]", JSON refuses it while compiling, and only expose() reads it.
export class Secret<T> {
  #value: T;

  constructor(value: T) {
    this.#value = value;
  }

  // The value, lent for as long as the secret is.
  expose(): Ref<T> {
    return this.#value;
  }

  toString(): string {
    return this.__inspect();
  }

  // What console.log and util.inspect print, at any depth.
  __inspect(): string {
    return "[redacted]";
  }
}
