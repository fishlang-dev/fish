// case: interp_basic
// expect: 42
// expect: [720,11,16]
// expect: hello fast lang!
import { evalScript } from "std:interp";
function main() {
  try {
    console.log(evalScript("19 + 23").asInt());
    const r = evalScript(`
      function fact(n) { return n <= 1 ? 1 : n * fact(n - 1); }
      function counter(n) { return (k) => { n += k; return n; }; }
      const c = counter(10);
      return [fact(6), c(1), c(5)];
    `);
    console.log(r.toJson());
    console.log(evalScript('const s = "  Fish Lang "; `hello ${s.trim().toLowerCase().replace("fish", "fast")}!`').asString());
  } catch (e) {
    console.log("error", e.code, e.message);
  }
}

// case: interp_host_and_limits
// expect: ok:36
// expect: STEP_LIMIT
// expect: MEMORY_LIMIT
// expect: DEPTH_LIMIT
// expect: PARSE_ERROR
// expect: RUNTIME_ERROR
import { evalScript, Interpreter, InterpError, InterpValue } from "std:interp";
function main() {
  try {
    let interp = new Interpreter({ maxSteps: 50_000, maxMemoryBytes: 1024 * 1024 });
    interp.setGlobal("factor", InterpValue.int(3));
    interp.registerFunction("add", (args: Ref<InterpValue[]>): InterpValue throws InterpError => {
      return InterpValue.number(args[0]!.asNumber() + args[1]!.asNumber());
    });
    console.log(interp.eval('`ok:${add(7, 5) * factor}`').asString());
  } catch (e) {
    console.log("unexpected", e.code);
  }
  try { evalScript("while (true) {}", { maxSteps: 200 }); } catch (e) { console.log(e.code); }
  try { evalScript('let s = "abcd"; for (let i = 0; i < 30; i++) s = s + s;', { maxMemoryBytes: 32 * 1024 }); } catch (e) { console.log(e.code); }
  try { evalScript("function f() { return f(); } f();", { maxDepth: 24 }); } catch (e) { console.log(e.code); }
  try { evalScript("let = ;"); } catch (e) { console.log(e.code); }
  try { evalScript("missingVar + 1"); } catch (e) { console.log(e.code); }
}
