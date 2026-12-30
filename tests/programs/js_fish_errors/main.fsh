// Fish errors thrown from callbacks given to JS escape JS as their original Fish types,
// while genuine JS errors remain JsError and swallowed errors drop cleanly without leaking.
// expect: app AppError 42 boom extra-info
// expect: plain PlainErr tag-7 7
// expect: swallowed:AppError:dropped-by-js
// expect: swallowed:raw-swallowed
// expect: rethrown 99 again still-here
// expect: js:replaced js:orig
// expect: js:genuine genuine js
// expect: chooseA 11 fromA a-detail
// expect: chooseB fromB 22
// expect: prim raw-text
// expect: nested 777 deep nested-detail
import {
  choose,
  invoke,
  replaceWithJs,
  rethrow,
  swallow,
  throwJs,
} from "bridge";

class AppError extends Error {
  code: i64;
  detail: string;

  constructor(code: i64, message: string, detail: string) {
    super(message);
    this.name = "AppError";
    this.code = code;
    this.detail = detail;
  }
}

class PlainErr {
  tag: string;
  n: i64;

  constructor(tag: string, n: i64) {
    this.tag = tag;
    this.n = n;
  }
}

function main() {
  // 1. Custom Fish Error subclass escaping JS with its original class and fields intact.
  try {
    invoke(() => {
      throw new AppError(42, "boom", "extra-info");
    });
  } catch (e) {
    if (e instanceof AppError)
      console.log("app", e.name, e.code, e.message, e.detail);
    else console.log("unexpected", e.message);
  }

  // 2. Non-Error Fish class escaping JS intact.
  try {
    invoke(() => {
      throw new PlainErr("tag-7", 7);
    });
  } catch (e) {
    if (e instanceof PlainErr) console.log("plain", "PlainErr", e.tag, e.n);
    else console.log("unexpected", e.message);
  }

  // 3. JS catching and swallowing both class and primitive Fish errors (no leak).
  try {
    console.log(
      swallow(() => {
        throw new AppError(1, "dropped-by-js", "owned-string-must-not-leak");
      }),
    );
    console.log(
      swallow(() => {
        throw "raw-swallowed";
      }),
    );
  } catch (e) {
    console.log("unexpected swallow", e);
  }

  // 4. JS catching and rethrowing the same Fish exception preserves its original Fish type.
  try {
    rethrow(() => {
      throw new AppError(99, "again", "still-here");
    });
  } catch (e) {
    if (e instanceof AppError) console.log("rethrown", e.code, e.message, e.detail);
    else console.log("unexpected", e.message);
  }

  // 5. JS catching the Fish error and throwing a new JS Error, or throwing a genuine JS Error.
  try {
    replaceWithJs(() => {
      throw new AppError(5, "orig", "dropped-when-replaced");
    });
  } catch (e) {
    if (e instanceof JsError) console.log("js:replaced", e.message);
    else console.log("unexpected", e.message);
  }

  try {
    throwJs(() => {
      throw new AppError(6, "never", "never");
    });
  } catch (e) {
    if (e instanceof JsError) console.log("js:genuine", e.message);
    else console.log("unexpected", e.message);
  }

  // 6. Multiple error types from multiple callbacks.
  try {
    choose(
      true,
      () => {
        throw new AppError(11, "fromA", "a-detail");
      },
      () => {
        throw new PlainErr("fromB", 22);
      },
    );
  } catch (e) {
    if (e instanceof AppError) console.log("chooseA", e.code, e.message, e.detail);
    else console.log("unexpected");
  }

  try {
    choose(
      false,
      () => {
        throw new AppError(11, "fromA", "a-detail");
      },
      () => {
        throw new PlainErr("fromB", 22);
      },
    );
  } catch (e) {
    if (e instanceof PlainErr) console.log("chooseB", e.tag, e.n);
    else console.log("unexpected");
  }

  // 7. Primitive Fish error escaping JS.
  try {
    invoke(() => {
      throw "raw-text";
    });
  } catch (e) {
    if (typeof e === "string") console.log("prim", e);
    else console.log("unexpected", e.message);
  }

  // 8. Nested Fish -> JS -> Fish -> JS -> Fish propagation.
  try {
    invoke(() =>
      invoke(() => {
        throw new AppError(777, "deep", "nested-detail");
      }),
    );
  } catch (e) {
    if (e instanceof AppError) console.log("nested", e.code, e.message, e.detail);
    else console.log("unexpected", e.message);
  }
}
