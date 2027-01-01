// Runs the playground's compiler, fishc built with `--target browser` into fishc.wasm and its
// loader fishc.js, once per request: the request goes in on stdin and the answer comes out on
// stdout. Each run is a fresh instance, so no run sees another's memory.
import { run } from "./fishc.js";
import {
  checkCompilerOutput,
  encodeRequest,
  formatFailure,
  isStackOverflow,
  stackOverflowAnswer,
} from "./worker.core.js";

self.onmessage = async (event) => {
  const out = [];
  const err = [];
  try {
    const stdin = new TextEncoder().encode(encodeRequest(event.data.source));
    const code = await run({ stdin, stdout: (line) => out.push(line), stderr: (line) => err.push(line) });
    const checked = checkCompilerOutput(code, out, err);
    if (!checked.ok) throw new Error(checked.error);
    self.postMessage({ answer: JSON.parse(checked.text) });
  } catch (e) {
    const msg = e?.message ?? "";
    const name = e?.name ?? "";
    if (isStackOverflow(name, msg, e instanceof RangeError, e instanceof WebAssembly.RuntimeError)) {
      self.postMessage({ answer: stackOverflowAnswer() });
      return;
    }
    self.postMessage({ failure: formatFailure(String(e?.message ?? e), err) });
  }
};
