export function ok(_value: boolean, _message?: string): void {}
export function equal<T>(_actual: T, _expected: T, _message?: string): void {}
export function notEqual<T>(
  _actual: T,
  _expected: T,
  _message?: string,
): void {}
export function strictEqual<T>(
  _actual: T,
  _expected: T,
  _message?: string,
): void {}
export function deepStrictEqual<T>(
  _actual: T,
  _expected: T,
  _message?: string,
): void {}
export function throws<E>(_fn: () => void throws E, _message?: string): void {}

function __threw<E>(fn: () => void throws E): boolean {
  try {
    fn();
  } catch {
    return true;
  }
  return false;
}
