// JavaScript's other standard Error classes, each an Error by its name.
// A number or offset outside what a call takes; Node's own carry its `code`.
class RangeError extends Error {
  code?: string;
  constructor(message?: string, options?: ErrorOptions) {
    super(message, options);
    this.name = "RangeError";
  }
}
// Text that doesn't parse as what it should be.
class SyntaxError extends Error {
  constructor(message?: string, options?: ErrorOptions) {
    super(message, options);
    this.name = "SyntaxError";
  }
}
class ReferenceError extends Error {
  constructor(message?: string, options?: ErrorOptions) {
    super(message, options);
    this.name = "ReferenceError";
  }
}
// What the URI functions throw for a lone surrogate to encode or a malformed escape to decode.
class URIError extends Error {
  constructor(message?: string, options?: ErrorOptions) {
    super(message, options);
    this.name = "URIError";
  }
}
class EvalError extends Error {
  constructor(message?: string, options?: ErrorOptions) {
    super(message, options);
    this.name = "EvalError";
  }
}
