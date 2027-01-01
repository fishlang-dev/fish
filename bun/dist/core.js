const $fsh = (() => {
  const G = globalThis;
  class Panic extends G.Error {}
  function own(o, k, v) {
    if (k === "__proto__") G.Object.defineProperty(o, k, { value: v, writable: true, enumerable: true, configurable: true });
    else o[k] = v;
  }
  const BLANK = {};
  function clone(v) {
    if (typeof v !== "object" || v === null) return v;
    if (G.Array.isArray(v)) return v.map(clone);
    const from = G.Object.getPrototypeOf(v);
    if (from === G.Object.prototype) {
      const o = { ...v };
      for (const k in o) if (typeof o[k] === "object") o[k] = clone(o[k]);
      return o;
    }
    if (v instanceof G.Map) return new v.constructor([...v].map(([k, x]) => [clone(k), clone(x)]));
    if (v instanceof G.Set) return new v.constructor([...v].map(clone));
    if (v instanceof Lazy) return v.again();
    if (v instanceof G.Promise) {
      const p = v.then(clone);
      p.catch(() => {});
      return p;
    }
    if (v instanceof G.RegExp || v[G.Symbol.toStringTag] !== undefined) return v;
    const o = v.$fsh_copy !== undefined ? new from.constructor(BLANK) : G.Object.create(from);
    for (const k of G.Object.keys(v)) own(o, k, clone(v[k]));
    if (v.$fsh_copy !== undefined) o.$fsh_copy(v, clone);
    return o;
  }
  const Lazy = class Promise extends G.Promise {
    static get [G.Symbol.species]() {
      return G.Promise;
    }
    #run;
    #made;
    constructor(run) {
      super(() => {});
      this.#run = run;
    }
    go() {
      return (this.#made ??= this.#run());
    }
    again() {
      return new Lazy(this.#run);
    }
    then(a, b) {
      return this.go().then(a, b);
    }
  };
  const go = (v) => (v instanceof Lazy ? v.go() : v);
  const failed = (e) => typeof e === "object" && e !== null && "stack" in e && "message" in e;
  const shown = (e) => (failed(e) ? "[" + e.name + ": " + e.message + "]" : typeof e === "object" && e !== null ? e.constructor.name : G.String(e));
  const ended = (e) => {
    if (e instanceof Panic) return;
    if (e instanceof G.Error) throw e;
    G.console.error("Error:", failed(e) ? shown(e) : e);
    if (G.process !== undefined) G.process.exitCode = 1;
  };
  const hold = (p, failed = ended) => {
    const alive = G.setInterval(() => {}, 1000000000);
    p.finally(() => G.clearInterval(alive)).catch(failed);
  };
  const start = (v) => (v instanceof G.Promise ? hold(go(v)) : v);
  return { Panic, clone, BLANK, own, go, start };
})();

function resolveFishc(optionFishc, envFishc) {
  if ((optionFishc !== "")) {
    return optionFishc;
  }
  if ((envFishc !== "")) {
    return envFishc;
  }
  return "fishc";
}
function buildAddonArgs(fishcPath, filePath, release) {
  let args = [fishcPath, "build", "--addon", filePath, "--cache"];
  if (release) {
    args.push("--release");
  }
  return args;
}
function compileAddon(host, filePath, optionFishc, release) {
  const fishc = resolveFishc(optionFishc, host.env("FISHC"));
  const found = host.which(fishc);
  if ((found === "")) {
    return ({ ok: false, addonPath: "", error: `importing ${filePath} needs fishc, and '${fishc}' isn't on PATH; install Fish, or set FISHC to the fishc to use` });
  }
  const args = buildAddonArgs(found, filePath, release);
  const built = host.spawnSync(args);
  if ((built.exitCode !== 0)) {
    return ({ ok: false, addonPath: "", error: built.stderr.trim() });
  }
  if ((built.stderr !== "")) {
    $fsh.start(host.writeStderr(built.stderr));
  }
  return ({ ok: true, addonPath: built.stdout.trim(), error: "" });
}
function compileAddon$2(...$v) {
  $v[0] = $fsh.clone($v[0]);
  return compileAddon(...$v);
}
export { resolveFishc as resolveFishc, buildAddonArgs as buildAddonArgs, compileAddon$2 as compileAddon };
