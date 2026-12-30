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
export function doesNotThrow<E>(
  _fn: () => void throws E,
  _message?: string,
): void {}
export async function rejects<E>(
  _fn: () => Promise<void> throws E,
  _expected?: RegExp,
  _message?: string,
): Promise<void> {}
export async function doesNotReject<E>(
  _fn: () => Promise<void> throws E,
  _message?: string,
): Promise<void> {}
export function match(
  _str: string,
  _pattern: RegExp,
  _message?: string,
): void {}
export function doesNotMatch(
  _str: string,
  _pattern: RegExp,
  _message?: string,
): void {}
export function fail(_message?: string): never {
  panic(_message ?? "Failed");
}

function __threw<E>(fn: () => void throws E): boolean {
  try {
    fn();
  } catch {
    return true;
  }
  return false;
}

function __checkErr<E>(err: E, pred: (e: E) => boolean): boolean {
  return pred(err);
}

function __errText<E>(_err: E): string {
  return "";
}
