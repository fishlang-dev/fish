// `fishc bloat --why`: links each emitted specialization of a generic or closure-taking function
// back to the type arguments or closures that distinguished it and the call sites that asked for it.
import { bodyOf, type Arenas, type InstanceId } from "./arenas.fsh";
import {
  bloatWhy,
  groupOf,
  type BloatWhy,
  type Sized,
  type WhyGroup,
  type WhyInstance,
} from "./bloat.fsh";
import { type Checked } from "./check.fsh";
import { isApart } from "./classes.fsh";
import {
  lineStarts,
  locateIn,
  sourceOf,
  startOf,
  type Source,
} from "./diag.fsh";
import { pointerSymbol, symbolIn, symbolNames } from "./emit.fsh";
import { paramName } from "./resolve.fsh";
import { type ClosureType, type Type, type Typing } from "./typing.fsh";

// `file:line:col` for a source span, caching line-start tables per file.
function placeAt(
  src: string,
  file: string,
  sources: Ref<Source[]>,
  startsCache: Mut<Map<string, usize[]>>,
  start: usize,
  end: usize,
): string {
  const at = startOf(sources, start, end);
  const place = sourceOf(src, file, at, sources);
  let starts = startsCache.get(place.file);
  if (starts === undefined) {
    const computed = lineStarts(place.src);
    startsCache.set(place.file, computed);
    starts = startsCache.get(place.file);
  }
  const pos = locateIn(place.src, starts!, place.offset);
  return `${place.file}:${pos.line}:${pos.col}`;
}

// How a binding's type is shown in `--why`: closures include their signature and definition site
// so two distinct closures with the same signature are told apart.
function describeType(
  typing: Ref<Typing>,
  arenas: Ref<Arenas>,
  closures: Ref<Map<ClosureType, InstanceId>>,
  src: string,
  file: string,
  sources: Ref<Source[]>,
  startsCache: Mut<Map<string, usize[]>>,
  t: Type,
): string {
  const r = typing.recOf(t);
  if (r !== undefined && r.kind === "closure") {
    const sig = typing.show(t);
    const cid = closures.get(t as ClosureType);
    if (cid !== undefined) {
      const cBody = bodyOf(arenas, arenas.instanceOf(cid));
      const where = placeAt(
        src,
        file,
        sources,
        startsCache,
        cBody.start,
        cBody.end,
      );
      const self = cBody.closure?.self;
      if (self !== undefined) return `closure ${self} ${sig} at ${where}`;
      if (cBody.closure !== undefined) return `closure ${sig} at ${where}`;
      return `${cBody.name} ${sig} at ${where}`;
    }
    if (r.generic !== undefined) return `${r.generic} ${sig}`;
    return `closure ${sig}`;
  }
  return typing.show(t);
}

// Builds a `BloatWhy` report from a checked program, its sized IR functions and its source files.
export function bloatWhyOf(
  checked: Ref<Checked>,
  sized: Ref<Sized[]>,
  src: string,
  file: string,
  sources: Ref<Source[]>,
): BloatWhy {
  return bloatWhyIn(
    checked.tables.arenas,
    checked.tables.typing,
    checked.instances,
    sized,
    src,
    file,
    sources,
  );
}

function bloatWhyIn(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  instances: Ref<InstanceId[]>,
  sized: Ref<Sized[]>,
  src: string,
  file: string,
  sources: Ref<Source[]>,
): BloatWhy {
  const names = symbolNames(arenas, typing);
  let startsCache = new Map<string, usize[]>();

  // Map IR symbol -> bytes.
  let bytesBySymbol = new Map<string, i64>();
  for (const s of sized)
    bytesBySymbol.set(s.name, (bytesBySymbol.get(s.name) ?? 0) + s.bytes);

  // Map each ClosureType to its closure instance so we can locate where each closure was written.
  let closures = new Map<ClosureType, InstanceId>();
  for (let id: usize = 1; id <= arenas.instanceCount(); id++) {
    const inst = arenas.instanceOf(id as InstanceId);
    if (inst.retired === true) continue;
    if (inst.closure !== undefined && !closures.has(inst.closure!))
      closures.set(inst.closure!, inst.id);
  }

  // Collect call sites (`file:line:col`) for every target instance from all live concrete instances.
  let sitesByInstance = new Map<InstanceId, Set<string>>();
  const recordSite = (target: InstanceId, start: usize, end: usize) => {
    const where = placeAt(src, file, sources, startsCache, start, end);
    sitesByInstance.getOrInsert(target, new Set<string>()).add(where);
  };

  for (const callerId of instances) {
    const caller = arenas.instanceOf(callerId);
    if (caller.retired === true || !caller.concrete) continue;
    for (const nodeId of caller.calls.ids()) {
      const target = caller.calls.getById(nodeId);
      if (target === undefined) continue;
      const span = caller.calls.spanById(nodeId);
      if (span === undefined) continue;
      recordSite(target, span.start, span.end);
    }
    for (const [expr, target] of caller.setters.entries())
      recordSite(target, expr.start, expr.end);
    if (caller.envs !== undefined) {
      for (const [expr, info] of caller.envs.entries())
        recordSite(info.of, expr.start, expr.end);
    }
  }

  // Group emitted generic and closure-taking specializations by their base function group name.
  let grouped = new Map<string, WhyInstance[]>();
  for (const id of instances) {
    const inst = arenas.instanceOf(id);
    if (inst.retired === true || !inst.concrete) continue;
    const body = bodyOf(arenas, inst);
    if (body.closure !== undefined) continue;
    if (inst.bindings.size === 0) continue;

    const baseAt = symbolIn(arenas, inst, names);
    const irSym = baseAt.slice(1);
    const ptrSym = pointerSymbol(baseAt).slice(1);
    const bytes =
      (bytesBySymbol.get(irSym) ?? 0) + (bytesBySymbol.get(ptrSym) ?? 0);
    if (bytes === 0) continue;

    // Collect visible bindings (type parameters, implicit closure parameters, comptime parameters).
    let args: string[] = [];
    for (const [k, t] of inst.bindings) {
      if (isApart(k)) continue;
      let label = k.startsWith("comptime ") ? k.slice(9) : k;
      for (let i: usize = 0; i < body.params.length; i++) {
        if (k === `#${i}`) {
          try {
            label = paramName(body.params[i]!);
          } catch {
            label = k;
          }
        }
      }
      const shown = describeType(
        typing,
        arenas,
        closures,
        src,
        file,
        sources,
        startsCache,
        t,
      );
      args.push(`${label} = ${shown}`);
    }
    if (args.length === 0) continue;

    const sym = bytesBySymbol.has(irSym) ? irSym : ptrSym;
    const group = groupOf(irSym);
    const siteSet = sitesByInstance.get(id);
    const sites: string[] = siteSet === undefined ? [] : [...siteSet];
    const spec: WhyInstance = { symbol: sym, bytes, args, sites };
    grouped.getOrInsert(group, []).push(spec);
  }

  let rawGroups: WhyGroup[] = [];
  for (const [name, specializations] of grouped) {
    let copied: WhyInstance[] = [];
    for (const s of specializations) {
      copied.push({
        symbol: s.symbol,
        bytes: s.bytes,
        args: [...s.args],
        sites: [...s.sites],
      });
    }
    rawGroups.push({
      name,
      instances: copied.length as i64,
      bytes: 0,
      specializations: copied,
    });
  }
  return bloatWhy("IR text", sized, rawGroups);
}
