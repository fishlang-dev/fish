// JSX links checked against the routes a program adds to std's routers: an `<a>`'s href and a
// form's action, written from the site's root, must reach a route, or a path a router serves, for
// the method each is followed with, and a form posting to a handler that types its body submits
// that type's fields. Nothing is checked unless every route's router, path, method and prefix is
// known while compiling, as a link then has nowhere else to go.
import type { LocalId } from "./arenas.fsh";
import type { Link, Route, Tables } from "./compilation.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import { classFields, operationsOf, prefixesOf } from "./openapi.fsh";
import { templated } from "./routeclient.fsh";
import type { ClassType, Field, Type } from "./typing.fsh";

// Where a link can go: the path's segments, a param as `{name}` and the rest of a path as a last
// `*`, whether it serves every path under it, its method in lower case, and the body its handler
// reads.
type Target = {
  path: string;
  segments: string[];
  prefix: boolean;
  method: string;
  body?: Type;
};

function segmentsOf(path: string): string[] {
  return path.split("/").filter((s) => s !== "");
}

// Whether a router is one only a function's parameter names, whose routes the table can't place.
function unplaced(tables: Ref<Tables>, router: LocalId | undefined): boolean {
  return router === undefined || tables.arenas.localOf(router!).param;
}

// Every place a link can go, or nothing when some route can't be placed: added to a router held in
// a parameter, mounted from something other than a variable, or reached in a way the table doesn't
// follow, which leaves more than one router at the top.
function targetsOf(tables: Ref<Tables>): Target[] | undefined {
  const found = operationsOf(tables);
  if (found.left.length > 0) return undefined;
  let mounts: Route[] = [];
  let routers: LocalId[] = [];
  for (const [_node, r] of [...tables.routes]) {
    if (unplaced(tables, r.router)) return undefined;
    if (r.mount && (r.child === undefined || unplaced(tables, r.child)))
      return undefined;
    if (r.mount) mounts.push({ ...r });
    if (!routers.includes(r.router!)) routers.push(r.router!);
  }
  let out: Target[] = [];
  for (const o of found.operations)
    out.push({
      path: o.path,
      segments: segmentsOf(o.path),
      prefix: false,
      method: o.method,
      body: o.route.body,
    });
  for (const s of tables.served.values()) {
    if (s.path === undefined || unplaced(tables, s.router)) return undefined;
    if (!routers.includes(s.router!)) routers.push(s.router!);
    const prefixes = prefixesOf(s.router!, mounts, 0);
    if (prefixes === undefined) return undefined;
    for (const p of prefixes) {
      const at = templated(`${p}/${s.path!}`).path;
      out.push({
        path: at,
        segments: segmentsOf(at),
        prefix: s.prefix,
        method: "get",
      });
    }
  }
  let top = 0;
  for (const r of routers) if (!mounts.some((m) => m.child === r)) top++;
  if (top !== 1 || out.length === 0) return undefined;
  return out;
}

// Whether a link's path segments, "\0" standing for a value computed, can reach a target's.
function reaches(t: Ref<Target>, have: Ref<string[]>): boolean {
  const rest =
    t.segments.length > 0 && t.segments[t.segments.length - 1] === "*";
  const fixed = rest ? t.segments.length - 1 : t.segments.length;
  if (t.prefix || rest ? have.length < fixed : have.length !== fixed)
    return false;
  for (let i: usize = 0; i < fixed; i++) {
    const want = t.segments[i]!;
    const seg = have[i]!;
    if (want.startsWith("{") || seg.includes("\0")) continue;
    if (want.toLowerCase() !== seg.toLowerCase()) return false;
  }
  return true;
}

// The fields a typed body is read with, or nothing for a body that isn't an object or a class.
function bodyFields(tables: Ref<Tables>, body: Type): Field[] | undefined {
  if (typeof body === "string" || tables.typing.isTuple(body)) return undefined;
  const kind = tables.typing.kindOf(body);
  if (kind === "class") return classFields(tables.typing, body as ClassType);
  if (kind === "object") return tables.typing.fieldsOf(body);
  return undefined;
}

// What is wrong with one link, given where links can go.
function linkErrorsOf(
  tables: Ref<Tables>,
  link: Ref<Link>,
  targets: Ref<Target[]>,
  out: Mut<CompileError[]>,
): void {
  let path = link.path;
  for (const cut of ["?", "#"]) {
    const at = path.indexOf(cut);
    if (at >= 0) path = path.slice(0, at);
  }
  const have = segmentsOf(path);
  const shown = link.path.replaceAll("\0", "${...}");
  let methods: string[] = [];
  let target: Target | undefined = undefined;
  for (const t of targets) {
    if (!reaches(t, have)) continue;
    const method = t.method.toUpperCase();
    if (!methods.includes(method)) methods.push(method);
    if (target === undefined && (link.method === "" || method === link.method))
      target = { ...t };
  }
  if (methods.length === 0) {
    out.push(
      catalogued("E0517", "check.linkNoRoute", [shown], link.start, link.end),
    );
    return;
  }
  if (target === undefined) {
    out.push(
      catalogued(
        "E0517",
        "check.linkMethod",
        [shown, link.method, methods.join(", ")],
        link.start,
        link.end,
      ),
    );
    return;
  }
  if (link.method !== "POST" || target!.body === undefined) return;
  const fields = bodyFields(tables, target!.body!);
  if (fields === undefined) return;
  const type = tables.typing.show(target!.body!);
  let names: string[] = [];
  for (const f of fields!) names.push(f.name);
  for (const n of link.names) {
    if (!names.includes(n.name))
      out.push(
        catalogued(
          "E0517",
          "check.linkField",
          [n.name, shown, type, names.join("', '")],
          n.start,
          n.end,
        ),
      );
  }
  if (!link.complete) return;
  for (const f of fields!) {
    if (
      f.optional !== undefined ||
      link.names.some((n) => n.name === f.name) ||
      link.hidden.some((n) => n.name === f.name)
    )
      continue;
    out.push(
      catalogued(
        "E0517",
        "check.linkMissing",
        [shown, f.name, type],
        link.start,
        link.end,
      ),
    );
  }
}

// The errors in the program's JSX links, in the order they are written.
export function linkErrors(tables: Ref<Tables>): CompileError[] {
  let out: CompileError[] = [];
  if (tables.links.size === 0) return out;
  const targets = targetsOf(tables);
  if (targets === undefined) return out;
  let links: Link[] = [];
  for (const l of tables.links.values()) links.push({ ...l });
  links.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  for (const l of links) linkErrorsOf(tables, l, targets!, out);
  return out;
}
