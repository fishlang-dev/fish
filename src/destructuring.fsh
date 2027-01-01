import { catalogued, CompileError } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import type {
  Declarator,
  Expr,
  ObjectProp,
  Pattern,
  PatternProp,
  Span,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import {
  forEachChild,
  nextId,
  renumberExpr,
  someNode,
  walk,
  walkWhile,
  type AnyNode,
  type Rewrites,
} from "./nodes.fsh";
import {
  copyEarly,
  lowerBranch,
  lowerPausingLoop,
  pausesBefore,
  pipeOf,
  type EarlyRead,
  type ReadUse,
} from "./awaits.fsh";
import {
  cloneDeclarator,
  cloneExpr,
  cloneObjectProp,
  clonePattern,
  clonePatternProp,
  cloneStmt,
  cloneTypeNode,
  rebuiltExpr,
  withIdExpr,
} from "./rebuild.fsh";
import { assignsOwn } from "./flow.fsh";
import { bindingKey, covers, isPath, type Facts } from "./narrow.fsh";
import {
  type ObjectType,
  type ClassType,
  type ClosureType,
  type Type,
  type Typing,
} from "./typing.fsh";
import { declareAs } from "./unions.fsh";
import { innerOf, partOf } from "./places.fsh";
import { unsupported } from "./unsupported.fsh";
import { Expressions } from "./values.fsh";
import {
  changesIn,
  type Arenas,
  type BodyId,
  type LocalId,
} from "./arenas.fsh";
import { accessorId, inheritedId } from "./classes.fsh";
import {
  assignedWith,
  isRefType,
  kindOf,
  MAP_CHANGES,
  paramBound,
  PART,
  recOf,
  SUBARRAY_WRITES,
} from "./context.fsh";
import {
  type BodyHost,
  type CheckerHost,
  Destructured,
  arrayExprOf,
  arrayPatternOf,
  defaultTarget,
  factIn,
  addTold,
  keyId,
  keyText,
  letOf,
  loopLet,
  loopOwns,
  lowered,
  namesOnly,
  objectPattern,
  pathRoot,
  patternText,
  readsPlace,
  severalInit,
  standIn,
  unlabeled,
  unwrapped,
  withoutInit,
} from "./bodies.fsh";

// A top-level const stays whole, so its pattern's rest takes a copy of a `part`, which can't be one
// changed in place.
/** @throws {CompileError} */
function restCopies(typing: Mut<Typing>, part: Type, rest: Ref<Pattern>): void {
  const inner = typing.holdsInterior(part);
  if (inner === undefined) return;
  const name = rest.kind === "ident" ? `${rest.name}` : "";
  throw catalogued(
    "E0212",
    "expr.restCopied",
    [name, typing.rec(inner).which],
    rest.start,
    rest.end,
  );
}

// A pattern and the literal it takes apart, rewritten so that each array literal is a tuple: the
// ids of those, those of the empty arrays a rest takes, and how they nest, which rows taken apart
// by one pattern have to share.
type TakenApart = {
  target: Pattern;
  value: Expr;
  pairs: usize[];
  emptyRests: usize[];
  literals: { id: usize; value: Expr }[];
  shape: string;
};

function partsJoined(out: Mut<TakenApart>, inner: Ref<TakenApart>): void {
  out.pairs.push(...inner.pairs);
  out.emptyRests.push(...inner.emptyRests);
  for (const l of inner.literals)
    out.literals.push({ id: l.id, value: cloneExpr(l.value) });
  out.shape += inner.shape;
}

function clonedRest(
  p: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
): Pattern | undefined {
  return p.rest === undefined ? undefined : clonePattern(p.rest!);
}

// Destructuring: a `let`, an assignment or a loop's binding taken apart into the parts it reads
// and writes, tuples looped over, and what an assignment settles.
export class Destructuring<X extends CheckerHost, H extends BodyHost<X>> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  // The expression checker, made over the body checker where it is used.
  exprs(this: Mut<this>): Expressions<H> {
    return new Expressions<H>(this.host);
  }

  // `[a, b] = [b, a]`, in JavaScript's order: the right side is evaluated whole, into fresh
  // variables, then each target is assigned its part in turn, a default taken at its own
  // target, after the targets before it. An array or object literal on the right is taken
  // part by part, each part typed as its target is, so a swap of values that move needs no
  // array and a literal meets its target's type.
  /** @throws {CompileError} */
  destructuring(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "destructure" }>>,
  ): Stmt[] {
    // Every part is read first, then every target written, so a target can't change what a
    // later part reads, as in '({ a: o.b, b: o.a } = o)'.
    let out: Destructured = { reads: [], writes: [], until: e.end };
    this.destructureFrom(out, e.pattern, cloneExpr(e.value));
    return [...out.reads, ...out.writes];
  }

  private freshPart(this: Mut<this>): string {
    return `${PART}${this.host.state.parts++}`;
  }

  partIdent(this: Mut<this>, name: string, at: Ref<Span>): Expr {
    return {
      id: nextId(this.host.cx.tables.ids),
      kind: "ident",
      name,
      start: at.start,
      end: at.end,
    };
  }

  // A read of a part's fresh variable, in use until the assignment ends.
  private partRead(
    this: Mut<this>,
    out: Ref<Destructured>,
    name: string,
    at: Ref<Span>,
  ): Expr {
    const read = this.host.partIdent(name, at);
    this.host.cx.tables.heldUntil.set(cloneExpr(read), out.until);
    return read;
  }

  private partDeclared(
    this: Mut<this>,
    target: Pattern,
    init: Expr,
    at: Ref<Span>,
    typedAs: Expr | undefined,
  ): Stmt {
    const s: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "let",
      keyword: "const",
      declarations: [
        {
          id: nextId(this.host.cx.tables.ids),
          target,
          type: undefined,
          init,
          start: at.start,
          end: at.end,
        },
      ],
      start: at.start,
      end: at.end,
    };
    if (typedAs !== undefined)
      this.host.cx.tables.destructuredParts.set(cloneStmt(s), typedAs);
    return s;
  }

  private partTarget(this: Mut<this>, p: Ref<Pattern>): Expr | undefined {
    if (p.kind === "ident") return this.host.partIdent(p.name, p);
    if (p.kind === "expr") return cloneExpr(p.expr);
    if (p.kind === "default") return this.partTarget(p.target);
    return undefined;
  }

  // Writes what `part` reads to a target, its default taken when the part is an empty Option.
  /** @throws {CompileError} */
  private destructureWrite(
    this: Mut<this>,
    out: Mut<Destructured>,
    p: Ref<Pattern>,
    part: Expr,
  ): void {
    if (p.kind === "default") {
      const or: Expr = {
        id: nextId(this.host.cx.tables.ids),
        kind: "binary",
        op: "??",
        left: part,
        right: cloneExpr(p.value),
        start: p.start,
        end: p.end,
      };
      this.host.cx.tables.unusedDefaults.add(cloneExpr(or));
      this.destructureWrite(out, p.target, or);
      return;
    }
    if (p.kind === "ident" || p.kind === "expr") {
      const target = this.partTarget(p)!;
      // What the target is reached through is in use until it is written, after every read.
      walk({ of: "expr", node: target }, (n) => {
        if (n.of === "expr" && n.node.kind === "ident")
          this.host.cx.tables.heldUntil.set(cloneExpr(n.node), out.until);
      });
      out.writes.push({
        id: nextId(this.host.cx.tables.ids),
        kind: "expr",
        expr: {
          id: nextId(this.host.cx.tables.ids),
          kind: "assign",
          op: "=",
          target,
          value: part,
          start: p.start,
          end: p.end,
        },
        start: p.start,
        end: p.end,
      });
      return;
    }
    // A nested pattern takes apart what the part holds, from its fresh variable.
    this.destructureFrom(out, p, part);
  }

  // A place is read where it is, piece by piece, so only the pieces named move out of it,
  // as a declaration's destructuring does; anything else is held in a fresh variable first.
  // A chain reading a getter isn't one: its getter runs once, into a fresh variable.
  private partPlace(v: Ref<Expr>): boolean {
    return (
      v.kind === "ident" ||
      v.kind === "this" ||
      (v.kind === "member" &&
        !v.optional &&
        !this.host.cx.tables.getterNames.has(v.name) &&
        this.partPlace(v.object))
    );
  }

  /** @throws {CompileError} */
  private destructureFrom(
    this: Mut<this>,
    out: Mut<Destructured>,
    p: Ref<Pattern>,
    value: Expr,
  ): void {
    if (p.kind !== "array" && p.kind !== "object")
      throw catalogued("E0003", "destructuring.notTarget", [], p.start, p.end);
    // A literal is taken part by part, each part typed as its target.
    if (
      p.kind === "array" &&
      value.kind === "array" &&
      !value.elements.some((x) => x === undefined || x.kind === "spread")
    ) {
      let parts: { writes: Stmt[] | undefined; read: Expr | undefined }[] = [];
      for (let i: usize = 0; i < value.elements.length; i++) {
        const x: Ref<Expr> = value.elements[i]!;
        const q: Ref<Pattern> | undefined =
          i < p.elements.length && p.elements[i] !== undefined
            ? p.elements[i]!
            : undefined;
        const inner = q === undefined ? undefined : defaultTarget(q);
        // A nested literal for a nested pattern is taken apart in its place, its parts read
        // before the later ones, its targets written in this element's turn.
        if (
          inner !== undefined &&
          (inner.kind === "array" || inner.kind === "object") &&
          (x.kind === "array" || x.kind === "object") &&
          q!.kind !== "default"
        ) {
          let nested: Destructured = {
            reads: [],
            writes: [],
            until: out.until,
          };
          this.destructureFrom(nested, q!, cloneExpr(x));
          for (const r of nested.reads) out.reads.push(cloneStmt(r));
          parts.push({ writes: nested.writes, read: undefined });
          continue;
        }
        const name = this.freshPart();
        let typedAs: Expr | undefined =
          q !== undefined ? this.partTarget(q) : undefined;
        if (q === undefined && i >= p.elements.length && p.rest !== undefined) {
          const restTarget = this.partTarget(p.rest!);
          if (restTarget !== undefined)
            typedAs = {
              id: nextId(this.host.cx.tables.ids),
              kind: "spread",
              value: restTarget,
              start: p.rest!.start,
              end: p.rest!.end,
            };
        }
        const partId = nextId(this.host.cx.tables.ids);
        out.reads.push(
          this.partDeclared(
            { id: partId, kind: "ident", name, start: x.start, end: x.end },
            cloneExpr(x),
            { start: x.start, end: x.end },
            typedAs,
          ),
        );
        parts.push({
          writes: undefined,
          read: this.partRead(out, name, { start: x.start, end: x.end }),
        });
      }
      for (let i: usize = 0; i < p.elements.length; i++) {
        if (p.elements[i] === undefined) continue;
        const q: Ref<Pattern> = p.elements[i]!;
        const read =
          i < parts.length && parts[i]!.read !== undefined
            ? cloneExpr(parts[i]!.read!)
            : undefined;
        if (i < parts.length && parts[i]!.writes !== undefined)
          for (const w of parts[i]!.writes!) out.writes.push(cloneStmt(w));
        else if (read !== undefined) this.destructureWrite(out, q, read);
        else if (q.kind !== "default")
          throw catalogued(
            "E0003",
            "destructuring.noElement",
            [`${i}`],
            q.start,
            q.end,
          );
        else this.destructureWrite(out, q.target, cloneExpr(q.value));
      }
      if (p.rest !== undefined) {
        let rest = arrayExprOf(nextId(this.host.cx.tables.ids), {
          start: value.start,
          end: value.end,
        });
        for (let i = p.elements.length; i < parts.length; i++)
          rest.elements.push(cloneExpr(parts[i]!.read!));
        this.destructureWrite(out, p.rest!, rest);
      }
      return;
    }
    if (
      p.kind === "object" &&
      p.rest === undefined &&
      value.kind === "object" &&
      value.props.every(
        (x) => x.kind === "property" && typeof x.key === "string",
      ) &&
      p.props.every((x) => typeof x.key === "string")
    ) {
      let parts = new Map<
        string,
        { writes: Stmt[] | undefined; read: Expr | undefined }
      >();
      for (const x of value.props) {
        if (x.kind !== "property") continue;
        const key = typeof x.key === "string" ? x.key : "";
        const q = p.props.find((y) => y.key === key);
        const inner = q === undefined ? undefined : defaultTarget(q.value);
        if (
          inner !== undefined &&
          (inner.kind === "array" || inner.kind === "object") &&
          (x.value.kind === "array" || x.value.kind === "object") &&
          q!.value.kind !== "default"
        ) {
          let nested: Destructured = {
            reads: [],
            writes: [],
            until: out.until,
          };
          this.destructureFrom(nested, q!.value, cloneExpr(x.value));
          for (const r of nested.reads) out.reads.push(cloneStmt(r));
          parts.set(key, { writes: nested.writes, read: undefined });
          continue;
        }
        const name = this.freshPart();
        const typedAs = q !== undefined ? this.partTarget(q.value) : undefined;
        const partId = nextId(this.host.cx.tables.ids);
        out.reads.push(
          this.partDeclared(
            { id: partId, kind: "ident", name, start: x.start, end: x.end },
            cloneExpr(x.value),
            { start: x.start, end: x.end },
            typedAs,
          ),
        );
        parts.set(key, {
          writes: undefined,
          read: this.partRead(out, name, x),
        });
      }
      for (const prop of p.props) {
        const part = parts.get(typeof prop.key === "string" ? prop.key : "");
        if (part !== undefined && part.writes !== undefined)
          for (const w of part.writes!) out.writes.push(cloneStmt(w));
        else if (part !== undefined && part.read !== undefined)
          this.destructureWrite(out, prop.value, cloneExpr(part.read!));
        else if (prop.value.kind === "default")
          this.destructureWrite(
            out,
            prop.value.target,
            cloneExpr(prop.value.value),
          );
        else
          throw catalogued(
            "E0003",
            "destructuring.noProperty",
            [
              keyText(prop.key),
              typeof prop.key === "string"
                ? didYouMean(prop.key, [...parts.keys()])
                : "",
            ],
            prop.start,
            prop.end,
          );
      }
      return;
    }
    let whole: Expr;
    if (!this.partPlace(value)) {
      const name = this.freshPart();
      const at = { start: value.start, end: value.end };
      const partId = nextId(this.host.cx.tables.ids);
      out.reads.push(
        this.partDeclared(
          { id: partId, kind: "ident", name, start: at.start, end: at.end },
          value,
          at,
          undefined,
        ),
      );
      whole = this.partRead(out, name, at);
    } else whole = value;
    // Each top-level piece is read by a declaration naming only it, nested patterns down to
    // their leaves, so only the leaves move out of a place. A slot with a default reads
    // nothing past the end; the default itself is taken at the target.
    const span = { start: p.start, end: p.end };
    let leaves: [Pattern, string][] = [];
    if (p.kind === "array") {
      for (let i: usize = 0; i < p.elements.length; i++) {
        if (p.elements[i] === undefined) continue;
        const q: Ref<Pattern> = p.elements[i]!;
        let shaped = arrayPatternOf(nextId(this.host.cx.tables.ids), span);
        for (let j: usize = 0; j < i; j++) shaped.elements.push(undefined);
        shaped.elements.push(this.partShape(leaves, q));
        out.reads.push(
          this.partDeclared(
            shaped,
            cloneExpr(whole),
            { start: q.start, end: q.end },
            undefined,
          ),
        );
      }
      if (p.rest !== undefined) {
        let shaped = arrayPatternOf(nextId(this.host.cx.tables.ids), span);
        for (let j: usize = 0; j < p.elements.length; j++)
          shaped.elements.push(undefined);
        shaped.rest = this.partShape(leaves, p.rest!);
        out.reads.push(
          this.partDeclared(
            shaped,
            cloneExpr(whole),
            { start: p.rest!.start, end: p.rest!.end },
            undefined,
          ),
        );
      }
    } else if (p.rest !== undefined) {
      // An object's rest is read with every property it leaves out, in one declaration.
      const shape = this.partShape(leaves, p);
      out.reads.push(
        this.partDeclared(
          shape,
          cloneExpr(whole),
          { start: p.start, end: p.end },
          undefined,
        ),
      );
    } else {
      for (const prop of p.props) {
        const shaped = this.partShape(leaves, prop.value);
        const objectId = nextId(this.host.cx.tables.ids);
        const propId = nextId(this.host.cx.tables.ids);
        out.reads.push(
          this.partDeclared(
            {
              id: objectId,
              kind: "object",
              props: [{ ...clonePatternProp(prop), id: propId, value: shaped }],
              rest: undefined,
              ...span,
            },
            cloneExpr(whole),
            { start: prop.value.start, end: prop.value.end },
            undefined,
          ),
        );
      }
    }
    for (const [q, name] of leaves) {
      const read = this.partRead(out, name, { start: q.start, end: q.end });
      this.destructureWrite(out, q, read);
    }
  }

  /** @throws {CompileError} */
  private partShape(
    this: Mut<this>,
    leaves: Mut<[Pattern, string][]>,
    q: Ref<Pattern>,
  ): Pattern {
    const at = { start: q.start, end: q.end };
    if (
      q.kind === "default" &&
      (q.target.kind === "ident" || q.target.kind === "expr")
    ) {
      const name = this.freshPart();
      leaves.push([clonePattern(q), name]);
      return {
        id: nextId(this.host.cx.tables.ids),
        kind: "default",
        target: {
          id: nextId(this.host.cx.tables.ids),
          kind: "ident",
          name,
          ...at,
        },
        value: { id: nextId(this.host.cx.tables.ids), kind: "null", ...at },
        ...at,
      };
    }
    if (q.kind === "ident" || q.kind === "expr") {
      const name = this.freshPart();
      leaves.push([clonePattern(q), name]);
      return {
        id: nextId(this.host.cx.tables.ids),
        kind: "ident",
        name,
        ...at,
      };
    }
    if (q.kind === "array") {
      let shaped = arrayPatternOf(nextId(this.host.cx.tables.ids), {
        start: q.start,
        end: q.end,
      });
      for (const x of q.elements)
        shaped.elements.push(
          x === undefined ? undefined : this.partShape(leaves, x),
        );
      if (q.rest !== undefined) shaped.rest = this.partShape(leaves, q.rest!);
      return shaped;
    }
    if (q.kind === "object") {
      let props: PatternProp[] = [];
      for (const x of q.props) {
        const value = this.partShape(leaves, x.value);
        props.push({
          ...clonePatternProp(x),
          id: nextId(this.host.cx.tables.ids),
          value,
        });
      }
      const rest =
        q.rest !== undefined ? this.partShape(leaves, q.rest!) : undefined;
      return objectPattern(nextId(this.host.cx.tables.ids), props, rest, q);
    }
    throw catalogued("E0003", "destructuring.notTarget", [], q.start, q.end);
  }

  // The type a destructured part's fresh variable takes: its target's, as declared.
  /** @throws {CompileError} */
  partType(this: Mut<this>, s: Ref<Stmt>): Type | undefined {
    const raw = this.host.cx.tables.destructuredParts.get(s);
    if (raw === undefined) return undefined;
    const isRest = raw.kind === "spread";
    const t =
      raw.kind === "spread"
        ? this.partTargetType(raw.value)
        : this.partTargetType(raw);
    if (t === undefined || !isRest) return t;
    const r = recOf(this.host.cx.tables.typing, t);
    return r?.kind === "array" || r?.kind === "fixed" ? r.element : undefined;
  }

  /** @throws {CompileError} */
  private partTargetType(this: Mut<this>, target: Ref<Expr>): Type | undefined {
    if (target.kind === "ident") {
      const found = this.host.lookup(target.name, undefined);
      return found === undefined
        ? undefined
        : this.host.cx.tables.arenas.localOf(found).type;
    }
    // A field of 'this' has its declared type, which a constructor may not read yet.
    if (
      target.kind === "member" &&
      target.object.kind === "this" &&
      this.host.f().self !== undefined
    ) {
      const selfType = this.host.f().self!.type as ClassType;
      const field = this.host.cx.tables.typing
        .allFields(selfType)
        .find((x) => x.name === target.name)?.type;
      if (field !== undefined) return field;
    }
    try {
      const written = renumberExpr(cloneExpr(target), () =>
        nextId(this.host.cx.tables.ids),
      );
      const taken = this.exprs().coercion().setterType(written);
      if (taken !== undefined) return taken;
      const read = renumberExpr(cloneExpr(target), () =>
        nextId(this.host.cx.tables.ids),
      );
      this.host.exprsState.asDeclared.add(read.id);
      const t = this.exprs().value(read);
      return kindOf(this.host.cx.tables.typing, t) === "ref" ? undefined : t;
    } catch (err) {
      if (err instanceof CompileError) return undefined;
      throw err;
    }
  }

  // In an async function or a generator, an await or yield inside a statement's expression that can
  // run first runs as a statement of its own just before it, into a constant the expression then
  // reads, which the frame keeps across the pause as it keeps any variable. `topics` is what
  // `pausesBefore` takes.
  pausesApart(this: Mut<this>, list: Mut<Stmt[]>, topics: Ref<Expr[]>): void {
    const awaits = this.host.f().async === true;
    const yields = this.host.f().generator === true;
    if (!awaits && !yields) return;
    for (let k = list.length; k > 0; k--) {
      const i = k - 1;
      const peeked = this.host.cx.tables.rewrites.getStmt(list[i]!.id);
      const s = cloneStmt(peeked !== undefined ? peeked : list[i]!);
      const loweredLoop = lowerPausingLoop(s, awaits, yields, () =>
        nextId(this.host.cx.tables.ids),
      );
      if (loweredLoop !== undefined) {
        for (const name of loweredLoop.assigned) {
          this.host.state.assigned.add(name);
          this.host.cx.tables.names.madeUp.set(name, "this loop");
        }
        list.splice(i as i64, 1, loweredLoop.stmt);
        continue;
      }
      let parts: Stmt[] = [];
      let pausedBy = new Map<usize, usize>();
      let stopping = new Set<usize>();
      let mutated = new Set<usize>();
      walk({ of: "stmt", node: s }, (n) => {
        if (n.of !== "expr") return;
        if (n.node.kind === "call" && n.node.callee.kind === "member")
          mutated.add(rootExprId(n.node.callee.object));
        else if (n.node.kind === "assign")
          mutated.add(rootExprId(n.node.target));
        if (n.node.kind !== "as") return;
        try {
          const target = this.host.resolveType(n.node.type);
          const members = this.host.cx.tables.typing.heldParts(target);
          for (const m of members) {
            const r = this.host.cx.tables.typing.recOf(m);
            if (r?.kind === "brand" && r.refine !== undefined) {
              stopping.add(n.node.id);
              break;
            }
          }
        } catch (_err) {
          // Ignore unresolvable types before statement checking runs.
        }
      });
      const found = pausesBefore(s, awaits, yields, topics, stopping);
      // A statement checked before has its pauses in the list already, and what they need kept with
      // them, but for one in a closure, whose list is copied again from the arrow as written.
      const again = found.some(
        (x) =>
          (x.kind === "pause" &&
            list.some((o) => declares(o, this.pausedName(x.e)))) ||
          (x.kind === "branch" &&
            list.some((o) => declares(o, `choice ${x.e.id}`))) ||
          (x.kind === "effect" &&
            !x.discard &&
            list.some((o) => declares(o, `effect ${x.e.id}`))),
      );
      if (again) continue;
      let discardStmt = false;
      for (const x of found) {
        const a: Ref<Expr> = x.e;
        const at = { start: a.start, end: a.end };
        if (x.kind === "read") {
          const read = renumberExpr(cloneExpr(a), () =>
            nextId(this.host.cx.tables.ids),
          );
          const kept = this.keptConst(`early ${a.id}`, read, at);
          this.host.cx.tables.earlyReads.set(kept.id, copyEarly(x));
          parts.push(kept);
          continue;
        }
        if (x.kind === "effect") {
          const rebuilt = rebuiltExpr(
            cloneExpr(a),
            this.host.cx.tables.rewrites,
          );
          const init = withIdExpr(rebuilt, nextId(this.host.cx.tables.ids), 0);
          if (x.discard) {
            parts.push({
              id: nextId(this.host.cx.tables.ids),
              kind: "expr",
              expr: init,
              ...at,
            });
            this.host.cx.tables.rewrites.replaceAt(a.id, {
              id: a.id,
              kind: "ident",
              name: "undefined",
              ...at,
            });
          } else {
            const name = `effect ${a.id}`;
            this.host.cx.tables.names.madeUp.set(name, "this expression");
            parts.push(
              this.keptBinding(
                mutated.has(a.id) ? "let" : "const",
                name,
                init,
                at,
              ),
            );
            this.host.cx.tables.rewrites.replaceAt(a.id, {
              id: a.id,
              kind: "ident",
              name,
              ...at,
            });
          }
          continue;
        }
        if (x.kind === "branch") {
          const rebuilt = rebuiltExpr(
            cloneExpr(a),
            this.host.cx.tables.rewrites,
          );
          const lowered = lowerBranch(rebuilt, x.discard, () =>
            nextId(this.host.cx.tables.ids),
          );
          for (const name of lowered.assigned)
            this.host.state.assigned.add(name);
          for (const pair of lowered.madeUp)
            this.host.cx.tables.names.madeUp.set(pair[0], pair[1]);
          let branchStmts = lowered.stmts;
          const emptyTopics: Expr[] = [];
          this.pausesApart(branchStmts, emptyTopics);
          while (branchStmts.length > 0) parts.push(branchStmts.shift()!);
          if (parts.length > 0) pausedBy.set(a.id, parts[parts.length - 1]!.id);
          if (x.discard) {
            if (s.kind === "expr" && a.id === s.expr.id) {
              discardStmt = true;
            } else {
              this.host.cx.tables.rewrites.replaceAt(a.id, {
                id: a.id,
                kind: "ident",
                name: "undefined",
                ...at,
              });
            }
          } else if (lowered.result !== undefined) {
            this.host.cx.tables.rewrites.replaceAt(a.id, {
              id: a.id,
              kind: "ident",
              name: lowered.result,
              ...at,
            });
          }
          continue;
        }
        const name = this.pausedName(a);
        const rebuilt = rebuiltExpr(cloneExpr(a), this.host.cx.tables.rewrites);
        const init = withIdExpr(rebuilt, nextId(this.host.cx.tables.ids), 0);
        this.host.cx.tables.names.madeUp.set(
          name,
          name.startsWith("yielded ") ? "what was yielded" : "what was awaited",
        );
        parts.push(
          this.keptBinding(mutated.has(a.id) ? "let" : "const", name, init, at),
        );
        pausedBy.set(a.id, parts[parts.length - 1]!.id);
        this.host.cx.tables.rewrites.replaceAt(a.id, {
          id: a.id,
          kind: "ident",
          name,
          ...at,
        });
      }
      for (const p of parts) {
        const early = this.host.cx.tables.earlyReads.get(p.id);
        if (early === undefined) continue;
        const last = pausedBy.get(early.last) ?? 0;
        this.host.cx.tables.earlyReads.set(p.id, { ...copyEarly(early), last });
      }
      if (discardStmt) list.splice(i as i64, 1);
      let at = i;
      while (parts.length > 0) list.splice(at++ as i64, 0, parts.shift()!);
    }
  }

  // Writes a pipe whose right side pauses, all of what `list[i]` runs, declares or returns, as that
  // right side, with what the pipe holds in a constant before it: whether there was one. It waits
  // for the check to reach it, since how a value is held depends on its type.
  /** @throws {CompileError} */
  pipeApart(this: Mut<this>, list: Mut<Stmt[]>, i: usize): boolean {
    if (this.host.f().async !== true && this.host.f().generator !== true)
      return false;
    const peeked = this.host.cx.tables.rewrites.getStmt(list[i]!.id);
    const s = cloneStmt(peeked !== undefined ? peeked : list[i]!);
    const pipe = pipeOf(s);
    if (pipe === undefined) return false;
    const { name, body, topics } = this.exprs().expecting().pipeParts(pipe);
    let parts: Stmt[] = [];
    if (name !== undefined) {
      this.host.cx.tables.names.madeUp.set(name, "'%'");
      const at = { start: pipe.value.start, end: pipe.value.end };
      parts.push(this.keptConst(name, cloneExpr(pipe.value), at));
    }
    const id = nextId(this.host.cx.tables.ids);
    if (s.kind === "expr") parts.push({ ...s, id, expr: body });
    else if (s.kind === "return") parts.push({ ...s, id, value: body });
    else if (s.kind === "let") {
      const d = { ...cloneDeclarator(s.declarations[0]!), init: body };
      parts.push(letOf(id, s.keyword, d, { start: s.start, end: s.end }));
    }
    this.pausesApart(parts, topics);
    list.splice(i as i64, 1);
    // Nothing after a statement can name what it held, so that is dropped as the statement ends.
    if (name !== undefined && s.kind === "expr") {
      const id = nextId(this.host.cx.tables.ids);
      const { start, end } = s;
      const body = parts.splice(0);
      parts.push({ id, kind: "block", body, start, end });
    }
    let at = i;
    while (parts.length > 0) list.splice(at++ as i64, 0, parts.shift()!);
    return true;
  }

  private pausedName(e: Ref<Expr>): string {
    const yields =
      e.kind === "yield" ||
      (e.kind === "pipe" &&
        someNode(
          { of: "expr", node: e },
          (n) => n.of === "expr" && n.node.kind === "yield",
        ));
    return `${yields ? "yielded" : "awaited"} ${e.id}`;
  }

  private keptConst(
    this: Mut<this>,
    name: string,
    init: Expr,
    at: Ref<Span>,
  ): Stmt {
    return this.keptBinding("const", name, init, at);
  }

  private keptBinding(
    this: Mut<this>,
    keyword: "const" | "let",
    name: string,
    init: Expr,
    at: Ref<Span>,
  ): Stmt {
    const target: Pattern = {
      id: nextId(this.host.cx.tables.ids),
      kind: "ident",
      name,
      start: at.start,
      end: at.end,
    };
    return letOf(
      nextId(this.host.cx.tables.ids),
      keyword,
      {
        id: nextId(this.host.cx.tables.ids),
        target,
        type: undefined,
        init,
        start: at.start,
        end: at.end,
      },
      at,
    );
  }

  // Settles the read before a pause that `list[i]` keeps, once what it reads is declared: whether
  // it was taken out of the list, being one the pause can't change. A value that is cheap to copy
  // is read from the constant after the pause, and so is one a call makes. An object is a reference
  // to JavaScript, so it is read where it is, and lent until the pause is over so that no other
  // takes its place.
  /** @throws {CompileError} */
  earlySettled(this: Mut<this>, list: Mut<Stmt[]>, i: usize): boolean {
    const s: Ref<Stmt> = list[i]!;
    const id = s.id;
    const found = this.host.cx.tables.earlyReads.get(id);
    if (found === undefined || s.kind !== "let") return false;
    let early = copyEarly(found);
    let init = cloneExpr(s.declarations[0]!.init!);
    const reached = this.indexesKept(early.e);
    if (reached !== undefined) {
      init = reached;
      const d = {
        ...cloneDeclarator(s.declarations[0]!),
        init: cloneExpr(init),
      };
      const at = { start: s.start, end: s.end };
      list.splice(i as i64, 1, letOf(id, "const", d, at));
    }
    const yields = list.some(
      (x) => x.id === early.last && nameOf(x).startsWith("yielded "),
    );
    // An earlier check of the closure it is in may read the constant already.
    const again = this.readsEarly(early);
    const read = early.e.kind === "ident" ? early.e.name : "";
    const assigned = read !== "" && this.assignedAcross(read, copyEarly(early));
    if (early.use === "topic") {
      // No pause changes which value a variable or `this` holds but by assigning its name.
      if (!assigned && (read !== "" || early.e.kind === "this")) {
        list.splice(i as i64, 1);
        return true;
      }
      early.use = "value";
    }
    if (early.use === "callee") {
      if (early.e.kind === "member") {
        const root = rootOf(early.e);
        const rootName =
          root.kind === "ident"
            ? root.name
            : root.kind === "this"
              ? "this"
              : "";
        if (
          rootName !== "" &&
          this.fieldAssignedAcross(rootName, early.e.name, copyEarly(early))
        ) {
          const shown =
            early.e.object.kind === "ident"
              ? `${early.e.object.name}.${early.e.name}`
              : early.e.object.kind === "this"
                ? `this.${early.e.name}`
                : early.e.name;
          throw catalogued(
            "E0801",
            "expr.pauseReassignsCallee",
            [shown, yields ? "yield" : "await"],
            early.pause.start,
            early.pause.end,
          );
        }
      } else if (assigned)
        throw catalogued(
          "E0801",
          "expr.pauseReassignsCallee",
          [read, yields ? "yield" : "await"],
          early.pause.start,
          early.pause.end,
        );
      list.splice(i as i64, 1);
      return true;
    }
    const settled = again
      ? undefined
      : this.lentAcross(copyEarly(early), cloneExpr(init), yields, assigned);
    const before = this.copyName(early);
    // Lending what others may change keeps no one from changing it.
    const shared = settled !== undefined && settled.copied;
    const lends = settled?.lends;
    // A choice kept as it is would move out of what it picks from.
    const copies =
      lends === undefined
        ? !again && choice(rootOf(init)) && !this.ownsAll(init)
        : shared || lends.length > 0;
    const plain =
      early.use === "value" || early.use === "object" || early.use === "update";
    const use =
      plain && (shared || before !== undefined) ? "picked" : early.use;
    const copy =
      before !== undefined || copies
        ? this.copyBefore(use, cloneExpr(init))
        : undefined;
    const why = settled?.uncopied;
    if (shared && copy === undefined)
      throw catalogued(
        "E0801",
        why === undefined
          ? "expr.pauseMayChange"
          : why === "reference"
            ? "expr.pauseReassignsReference"
            : "expr.pauseReassigns",
        why === undefined
          ? [yields ? "yield" : "await"]
          : [read, yields ? "yield" : "await"],
        early.pause.start,
        early.pause.end,
      );
    if (lends !== undefined && copy === undefined) {
      list.splice(i as i64, 1);
      if (lends.length === 0) return true;
      let after = list.findIndex((x) => x.id === early.last);
      const end = after < 0 ? early.e.end : list[after as usize]!.end;
      if (after < 0) after = i as i64;
      for (const x of lends) {
        const name = `lent ${x.id}`;
        const at = { start: x.start, end: x.end };
        this.host.cx.tables.names.madeUp.set(
          name,
          "the expression this pause is in",
        );
        list.splice(i as i64, 0, this.keptConst(name, cloneExpr(x), at));
        after++;
        list.splice(after + 1, 0, {
          id: nextId(this.host.cx.tables.ids),
          kind: "expr",
          expr: {
            id: nextId(this.host.cx.tables.ids),
            kind: "unary",
            op: "void",
            operand: this.partIdent(name, { start: end - 1, end }),
            start: end - 1,
            end,
          },
          start: end - 1,
          end,
        });
      }
      return true;
    }
    const at = { start: early.e.start, end: early.e.end };
    this.host.cx.tables.earlyReads.delete(id);
    let name = `${copy === undefined ? "early" : "copied"} ${early.e.id}`;
    const shown =
      copy !== undefined && read !== ""
        ? `'${read}'`
        : "the expression the next pause is in";
    this.host.cx.tables.names.madeUp.set(name, shown);
    if (copy !== undefined) {
      list.splice(i as i64, 1, this.keptConst(name, copy, at));
      if (assigned && use === "picked")
        this.keepsCopied(read, yields, early.e.end, early.pause.end);
      // A statement without a pause only borrows one of several places, so its copy is lent too. A
      // choice that may give what a call makes can be taken, and so can a variable, and no reference
      // outlives a yield.
      if (
        use === "picked" &&
        read === "" &&
        this.host.f().generator !== true &&
        (lends !== undefined || before === `lent ${early.e.id}`)
      ) {
        const lent = this.partIdent(name, at);
        name = `lent ${early.e.id}`;
        this.host.cx.tables.names.madeUp.set(name, shown);
        list.splice((i + 1) as i64, 0, this.keptConst(name, lent, at));
      }
    }
    const kept = this.partIdent(name, at);
    if (early.within === undefined) {
      this.host.cx.tables.rewrites.replaceAt(early.e.id, kept);
      return false;
    }
    const within = cloneExpr(
      this.host.cx.tables.rewrites.rewritten(early.within) ?? early.within,
    );
    if (within.kind === "object") {
      const props = within.props.map((p): ObjectProp =>
        p.id === early.e.id && p.kind === "shorthand"
          ? {
              id: nextId(this.host.cx.tables.ids),
              kind: "property",
              key: p.name,
              value: cloneExpr(kept),
              start: p.start,
              end: p.end,
            }
          : cloneObjectProp(p),
      );
      this.host.cx.tables.rewrites.replaceAt(within.id, { ...within, props });
    } else if (within.kind === "assign") {
      const op = assignedWith(within.op);
      const made =
        op === undefined || op === "="
          ? cloneExpr(within)
          : this.host.cx.tables.rewrites.replaceAt(within.id, {
              ...within,
              op: "=",
              value: {
                id: nextId(this.host.cx.tables.ids),
                kind: "binary",
                op,
                left: kept,
                right: cloneExpr(within.value),
                start: within.start,
                end: within.end,
              },
            });
      for (let k: usize = i; k < list.length; k++) {
        const x: Ref<Stmt> = list[k]!;
        if (x.kind === "expr" && x.expr.id === made.id)
          list[k] = {
            id: x.id,
            kind: "expr",
            expr: cloneExpr(made),
            start: x.start,
            end: x.end,
          };
      }
    }
    return false;
  }

  // A path read before a pause, reaching each element by the constant its index is kept in, or
  // nothing for one with no index kept.
  private indexesKept(this: Mut<this>, e: Ref<Expr>): Expr | undefined {
    if (choice(rootOf(e))) return undefined;
    const rewrites: Ref<Rewrites> = this.host.cx.tables.rewrites;
    let kept = false;
    walk({ of: "expr", node: e }, (n) => {
      if (n.of !== "expr" || n.node.id === e.id) return;
      const now = rewrites.rewritten(n.node);
      if (now?.kind === "ident" && now.name === `early ${n.node.id}`)
        kept = true;
    });
    if (!kept) return undefined;
    const read = rebuiltExpr(cloneExpr(e), this.host.cx.tables.rewrites);
    return renumberExpr(read, () => nextId(this.host.cx.tables.ids));
  }

  // Whether what `early` was is already read from its constant.
  private readsEarly(early: Ref<EarlyRead>): boolean {
    const now = this.host.cx.tables.rewrites.rewritten(early.within ?? early.e);
    if (now === undefined) return false;
    if (now.kind === "assign") return now.op === "=";
    if (now.kind === "object")
      return !now.props.some((p) => p.id === early.e.id);
    return (
      (now.kind === "ident" && now.name === `early ${early.e.id}`) ||
      this.copyName(early) !== undefined
    );
  }

  // The constant holding a copy of what `early` was, where that is already read from one.
  private copyName(early: Ref<EarlyRead>): string | undefined {
    const now = this.host.cx.tables.rewrites.rewritten(early.e);
    if (now === undefined || now.kind !== "ident") return undefined;
    const id = early.e.id;
    return now.name === `copied ${id}` || now.name === `lent ${id}`
      ? now.name
      : undefined;
  }

  // The copy of `read` a statement without a pause makes itself, made before the pause instead, so
  // the pause may change what was read: what a spread copies, the text a template makes, or the value
  // a choice lends. Undefined where there is no such copy, or it is cheap enough to keep as it is.
  private copyBefore(
    this: Mut<this>,
    use: ReadUse,
    read: Expr,
  ): Expr | undefined {
    if (use === "value" || use === "object" || use === "update")
      return undefined;
    const at = { start: read.start, end: read.end };
    const id = nextId(this.host.cx.tables.ids);
    const partId = nextId(this.host.cx.tables.ids);
    try {
      const type = this.exprs().value(cloneExpr(read));
      const held = this.host.cx.tables.typing.lower(this.referred(type));
      if (cheap(this.host.cx.tables.typing, held)) return undefined;
      let made: Expr;
      if (use === "picked") {
        // A Dyn's own clone may fail, and a class's may make anything.
        if (
          this.host.cx.tables.typing.holdsRef(type) ||
          kindOf(this.host.cx.tables.typing, held) === "dyn" ||
          this.classMethod(held, "clone") !== undefined
        )
          return undefined;
        const callee: Expr = {
          id: partId,
          kind: "member",
          object: read,
          name: "clone",
          optional: false,
          ...at,
        };
        made = {
          id,
          kind: "call",
          callee,
          args: [],
          typeArgs: [],
          optional: false,
          ...at,
        };
      } else if (use === "whole") {
        made = {
          id,
          kind: "template",
          quasis: ["", ""],
          raw: ["", ""],
          exprs: [read],
          ...at,
        };
      } else if (use === "fields") {
        const spread: ObjectProp = {
          id: partId,
          kind: "spread",
          value: read,
          ...at,
        };
        made = { id, kind: "object", props: [spread], ...at };
      } else {
        const spread: Expr = {
          id: partId,
          kind: "spread",
          value: read,
          ...at,
        };
        made = { id, kind: "array", elements: [spread], ...at };
      }
      const tried = renumberExpr(cloneExpr(made), () =>
        nextId(this.host.cx.tables.ids),
      );
      this.exprs().value(tried);
      return made;
    } catch {
      // It stays lent, and an error of its own is reported where it is checked.
      return undefined;
    }
  }

  // Whether what runs before the statement goes on could change what `e` reads, by a variable they
  // both name or through a value that reaches others.
  private disturbed(
    this: Mut<this>,
    e: Ref<Expr>,
    names: Ref<Set<string>>,
  ): boolean {
    return (
      placesIn(e).some((p) => {
        const root = rootOf(p);
        return names.has(root.kind === "ident" ? root.name : "this");
      }) || [...names].some((n) => this.changesOthers(n))
    );
  }

  // What is lent while a pause runs so that a read before it, `read` as its constant holds it, finds
  // the same afterwards: nothing for one the pause can't change or that names no place. Undefined
  // for one whose value the constant keeps instead. `copied` is set for one that isn't known to stay
  // the same however it is lent.
  /** @throws {CompileError} */
  private lentAcross(
    this: Mut<this>,
    early: EarlyRead,
    read: Expr,
    yields: boolean,
    assigned: boolean,
  ): Settled | undefined {
    const use = early.use;
    const none = (): Settled => ({ lends: [], copied: false });
    const changes = assigned || this.disturbed(read, early.names);
    const root = rootOf(read);
    if (choice(root))
      return this.choiceLent(
        copyEarly(early),
        cloneExpr(read),
        changes,
        yields,
      );
    if (root.kind !== "ident" && root.kind !== "this") return none();
    // A function, a class or a global such as `console` holds nothing a pause can change.
    if (
      read.kind === "ident" &&
      this.host.lookup(read.name, undefined) === undefined &&
      !this.host.cx.byName.has(`const ${read.name}`) &&
      !this.host.cx.byName.has(`lazy ${read.name}`)
    )
      return none();
    const through = this.byReference(root);
    try {
      if (
        read.kind === "member" &&
        this.methodOf(cloneExpr(read.object), read.name)
      )
        return none();
      const type = this.exprs().value(read);
      const held = this.host.cx.tables.typing.lower(this.referred(type));
      const reach = this.reachOf(read);
      const shared = reach === "shared";
      const whole = use === "whole" || use === "fields" || use === "elements";
      const inside = whole && this.changesInside(held, use === "whole");
      // A top-level const never changes but in what it shares, and an enum or a module isn't a value.
      if (
        root.kind === "ident" &&
        !inside &&
        !shared &&
        this.host.lookup(root.name, undefined) === undefined
      )
        return none();
      const made = this.host.calls().has(read);
      // A getter may do more than read, so it runs where it is written.
      if (
        made &&
        (use === "value" ||
          whole ||
          (use === "object" &&
            (early.method === undefined ||
              !this.changedBy(held, early.method))))
      )
        return yields && this.host.cx.tables.typing.holdsRef(type)
          ? { lends: [read], copied: true }
          : undefined;
      if (!changes && !inside && !through && reach === "none") return none();
      if (!inside && !through && this.neverWritten(read)) return none();
      if (cheap(this.host.cx.tables.typing, held))
        return use === "update" &&
          kindOf(this.host.cx.tables.typing, held) === "union"
          ? none()
          : undefined;
      const written =
        use === "update" ||
        (use === "object" &&
          early.method !== undefined &&
          this.changedBy(held, early.method));
      // A variable given another value is read before it is.
      if (
        assigned &&
        !whole &&
        !written &&
        (use !== "object" || early.method !== undefined)
      ) {
        const typing: Ref<Typing> = this.host.cx.tables.typing;
        if (isRefType(typing, type) && !typing.rec(type).mutable && !yields)
          return undefined;
        const uncopied: Uncopied = isRefType(typing, type)
          ? "reference"
          : "value";
        return { lends: [read], copied: true, uncopied };
      }
      // Reading out of a shared value copies already, so the copy is only made sooner.
      if (shared && !written) {
        // A reference a getter gives is kept as it is, but for one no yield may keep.
        const kept = made
          ? !yields || !this.host.cx.tables.typing.holdsRef(type)
          : this.givesOwn(read);
        return kept && use !== "whole"
          ? undefined
          : { lends: [read], copied: true };
      }
      // What a call changes is reached once its arguments are known, as what is assigned to is.
      if (
        made ||
        use === "update" ||
        (use === "object" &&
          (early.method === undefined || this.changedBy(held, early.method)))
      )
        return none();
      return (changes || inside) && (whole || read.kind !== "ident")
        ? { lends: [read], copied: false }
        : none();
    } catch {
      // Where the expression itself is checked, its error is reported.
      return none();
    }
  }

  // Whether the pauses after `early`, a read of the variable `name`, may assign it by name: in code
  // written in them, or in the closures and nested functions they name.
  private assignedAcross(
    this: Mut<this>,
    name: string,
    early: EarlyRead,
  ): boolean {
    if (early.assigned.has(name)) return true;
    const read = this.host.peek(name);
    if (read === undefined) return false;
    const of = this.host.originOf(read);
    let lifted: BodyId[] = [];
    for (const n of early.names) {
      const local = this.host.peek(n);
      if (local === undefined) continue;
      const { type, generic } = this.host.cx.tables.arenas.localOf(local);
      if (generic !== undefined) lifted.push(generic);
      const held = this.host.cx.tables.typing.lower(this.referred(type));
      if (kindOf(this.host.cx.tables.typing, held) !== "closure") continue;
      const run = this.host.cx.closureBodies.get(held as ClosureType);
      if (run === undefined) continue;
      const arenas: Ref<Arenas> = this.host.cx.tables.arenas;
      let from: LocalId[] = [];
      for (const [alias, outer] of arenas.instanceOf(run).captures!)
        if (outer !== "this" && changesIn(arenas, run, alias).includes(true))
          from.push(outer);
      if (from.some((l) => this.host.originOf(l) === of)) return true;
    }
    // A lifted function takes the variable by the same name, and lends it to those it calls.
    for (let k: usize = 0; k < lifted.length; k++) {
      const body = this.host.cx.tables.arenas.bodyOf(lifted[k]!);
      if (body.env?.includes(name) !== true) continue;
      const code: Ref<Stmt[]> = this.host.cx.tables.arenas.treeOf(body.tree);
      if (assignsOwn(code, name)) return true;
      const byName: Ref<Map<string, BodyId>> = this.host.cx.byName;
      walk({ of: "stmts", node: code }, (n) => {
        if (n.of !== "expr" || n.node.kind !== "ident") return;
        const called = byName.get(n.node.name);
        if (called !== undefined && !lifted.includes(called))
          lifted.push(called);
      });
    }
    return false;
  }

  // Whether the pauses after `early`, a callable field read such as `h.cb`, may assign that field
  // in code written in the pauses or in closures and nested functions they name.
  private fieldAssignedAcross(
    this: Mut<this>,
    rootName: string,
    field: string,
    early: EarlyRead,
  ): boolean {
    if (early.assignedFields.has(`${rootName}.${field}`)) return true;
    const read = rootName === "this" ? undefined : this.host.peek(rootName);
    if (rootName !== "this" && read === undefined) return false;
    const of = read !== undefined ? this.host.originOf(read) : undefined;
    let lifted: BodyId[] = [];
    for (const n of early.names) {
      const local = this.host.peek(n);
      if (local === undefined) continue;
      const { type, generic } = this.host.cx.tables.arenas.localOf(local);
      if (generic !== undefined) lifted.push(generic);
      const held = this.host.cx.tables.typing.lower(this.referred(type));
      if (kindOf(this.host.cx.tables.typing, held) !== "closure") continue;
      const run = this.host.cx.closureBodies.get(held as ClosureType);
      if (run === undefined) continue;
      const arenas: Ref<Arenas> = this.host.cx.tables.arenas;
      let from: LocalId[] = [];
      let touchesThis = false;
      for (const [alias, outer] of arenas.instanceOf(run).captures!) {
        if (!changesIn(arenas, run, alias).includes(false)) continue;
        if (outer === "this") touchesThis = true;
        else from.push(outer);
      }
      const touches =
        rootName === "this"
          ? touchesThis
          : from.some((l) => this.host.originOf(l) === of);
      if (touches) {
        const body = this.host.cx.tables.arenas.bodyOf(
          this.host.cx.tables.arenas.instanceOf(run).body,
        );
        const code: Ref<Stmt[]> = this.host.cx.tables.arenas.treeOf(body.tree);
        if (assignsField(code, rootName, field)) return true;
      }
    }
    for (let k: usize = 0; k < lifted.length; k++) {
      const body = this.host.cx.tables.arenas.bodyOf(lifted[k]!);
      if (rootName !== "this" && body.env?.includes(rootName) !== true)
        continue;
      const code: Ref<Stmt[]> = this.host.cx.tables.arenas.treeOf(body.tree);
      if (assignsField(code, rootName, field)) return true;
      const byName: Ref<Map<string, BodyId>> = this.host.cx.byName;
      walk({ of: "stmts", node: code }, (n) => {
        if (n.of !== "expr" || n.node.kind !== "ident") return;
        const called = byName.get(n.node.name);
        if (called !== undefined && !lifted.includes(called))
          lifted.push(called);
      });
    }
    return false;
  }

  // Refuses a change to what the variable `name` holds between a copy of it and the end of the pause
  // the copy was made for, but in an Rc, whose copies share it.
  private keepsCopied(
    this: Mut<this>,
    name: string,
    yields: boolean,
    start: usize,
    end: usize,
  ): void {
    const local = this.host.peek(name)!;
    const { type } = this.host.cx.tables.arenas.localOf(local);
    const held = this.host.cx.tables.typing.lower(this.referred(type));
    if (kindOf(this.host.cx.tables.typing, held) === "shared") return;
    const of = this.host.originOf(local);
    const pause = yields ? "yield" : "await";
    this.host.state.copiedEarly.push({ of, name, pause, start, end });
  }

  // The same for a choice or a test: a value cheap to copy is kept, and so is one a call in it
  // makes, as the call runs before the pause. Any other takes its type from where it is used, so
  // the choice is made there, each place it reads lent until then.
  /** @throws {CompileError} */
  private choiceLent(
    this: Mut<this>,
    early: EarlyRead,
    read: Expr,
    changes: boolean,
    yields: boolean,
  ): Settled | undefined {
    const none = (): Settled => ({ lends: [], copied: false });
    let runs = false;
    let closures = false;
    walk({ of: "expr", node: read }, (n) => {
      if (n.of !== "expr") return;
      const k = n.node.kind;
      if (k === "arrow" || k === "function" || k === "class") closures = true;
      if (
        k === "call" ||
        k === "new" ||
        k === "tagged" ||
        k === "assign" ||
        k === "destructure" ||
        k === "update"
      )
        runs = true;
    });
    const places = placesIn(read);
    // What is read through a reference may change under a name the pause doesn't write.
    const still =
      !runs && !changes && !places.some((p) => this.byReference(rootOf(p)));
    const reached = this.readsShared(read);
    let shared = reached;
    if (still && closures && !shared) return none();
    // A closure is checked once, where it is.
    if (!closures) {
      try {
        const type = this.exprs().value(cloneExpr(read));
        const held = this.host.cx.tables.typing.lower(this.referred(type));
        const test = cheap(this.host.cx.tables.typing, held);
        const inside = test || early.use !== "value";
        shared ||= places.some((p) => {
          const t = this.host.types().get(p);
          return inside && t !== undefined && this.changesInside(t, test);
        });
        if (still && !shared) return none();
        if (test) return undefined;
        if (shared && !runs && early.use !== "whole" && this.ownsAll(read))
          return this.holdsEmpty(held)
            ? { lends: places, copied: reached }
            : undefined;
        if (
          runs &&
          !this.host.cx.tables.typing.holdsRef(type) &&
          !this.holdsEmpty(held)
        )
          return shared && !this.ownsAll(read)
            ? { lends: [], copied: true }
            : undefined;
      } catch {
        // It may have a type only where it is used.
      }
    }
    if (runs) {
      throw catalogued(
        "E0801",
        yields ? "expr.yieldHere" : "expr.awaitHere",
        [],
        early.pause.start,
        early.pause.end,
      );
    }
    let out: Expr[] = [];
    for (const p of places) {
      if (
        !this.disturbed(p, early.names) &&
        (!shared || !this.host.types().has(p))
      )
        continue;
      const found = this.placeOf(cloneExpr(p));
      if (found !== undefined) out.push(found);
    }
    // What only its own function reaches is lent when it can't be copied, whatever it holds.
    return { lends: out, copied: reached };
  }

  // Whether a choice gives an empty array, whose elements' type is known only where it is used.
  private holdsEmpty(held: Type): boolean {
    if (typeof held === "string") return false;
    const r = this.host.cx.tables.typing.recRef(held);
    if (r.kind === "union") return r.members.some((m) => this.holdsEmpty(m));
    return r.kind === "array" && r.element === "never";
  }

  // The longest part of a path that names a place wherever it is read: one of a choice's branches
  // may be there only once the choice is made.
  private placeOf(this: Mut<this>, path: Expr): Expr | undefined {
    const root = rootOf(path);
    if (
      root.kind === "ident" &&
      this.host.lookup(root.name, undefined) === undefined
    )
      return undefined;
    let at = cloneExpr(path);
    while (at.id !== root.id) {
      if (at.kind === "member" && !at.optional) {
        try {
          if (!this.methodOf(cloneExpr(at.object), at.name)) {
            this.exprs().value(cloneExpr(at));
            if (!this.host.calls().has(at)) return at;
          }
        } catch {
          // Its object is lent instead.
        }
      }
      at = cloneExpr(belowOf(at));
    }
    return at;
  }

  // Whether an expression is a variable nothing assigns to once it is made.
  private neverWritten(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "ident") return false;
    const local = this.host.lookup(e.name, undefined);
    return (
      local !== undefined && !this.host.cx.tables.arenas.localOf(local).mutable
    );
  }

  // Whether a path's root is a variable holding a reference.
  private byReference(this: Mut<this>, root: Ref<Expr>): boolean {
    if (root.kind !== "ident") return false;
    const local = this.host.lookup(root.name, undefined);
    return (
      local !== undefined &&
      isRefType(
        this.host.cx.tables.typing,
        this.host.cx.tables.arenas.localOf(local).type,
      )
    );
  }

  // Whether something else may change what a value of type `t` holds while this one stays where it
  // is: a Cell or a lock in it, or, where all it leads to is read, a value it shares.
  private changesInside(this: Mut<this>, t: Type, deep: boolean): boolean {
    const typing: Ref<Typing> = this.host.cx.tables.typing;
    return typing.holdsPart(t, (u) => {
      const kind = kindOf(typing, u);
      return kind === "interior" || (deep && kind === "shared");
    });
  }

  // What may change what an expression reads while a pause runs, but for what the pause names. Only
  // fields and elements of values nothing else holds are known to stay; through a reference, what
  // it is lent from may be written once it is given back.
  private reachOf(this: Mut<this>, e: Ref<Expr>): Reach {
    let reach: Reach = "none";
    for (const p of pathsIn(e)) {
      const step = this.stepReach(p);
      if (step === "shared") return step;
      if (step === "borrowed") reach = step;
    }
    return reach;
  }

  // The same for the last step of a path alone.
  private stepReach(this: Mut<this>, e: Ref<Expr>): Reach {
    // A getter gives what it likes each time it runs.
    if (this.host.calls().has(e)) return "shared";
    const holder = this.host.types().get(partOf(e));
    const read = this.host.types().get(e);
    // A static field, an enum's member or a module's name never changes.
    if (holder === undefined) return "none";
    const held = this.referred(holder);
    const typing: Ref<Typing> = this.host.cx.tables.typing;
    switch (kindOf(typing, typing.unfold(held))) {
      case "shared":
        // What holds a Cell, a lock or the like is borrowed where it lives, and no `update` may put
        // another in its place.
        return read !== undefined && typing.interiorMutable(read)
          ? "none"
          : "shared";
      case undefined:
      case "object":
      case "class":
      case "union":
      case "variant":
      case "array":
      case "fixed":
      case "map":
      case "literal":
      case "pattern":
      case "brand":
      // A type parameter may stand for a class with a getter, or for an Rc. Each instance settles
      // its own reads, once the type it stands for is known.
      case "param":
      case "interface":
        return isRefType(typing, holder) ? "borrowed" : "none";
      default:
        return "shared";
    }
  }

  // Whether an expression reads what others may change, checking each path in it that hasn't been,
  // as in a choice whose type is known only where it is used.
  private readsShared(this: Mut<this>, e: Ref<Expr>): boolean {
    for (const p of pathsIn(e))
      if (!this.host.types().has(p)) {
        try {
          this.exprs().value(p);
        } catch {
          // Its error is reported where it is checked.
        }
      }
    return this.reachOf(e) === "shared";
  }

  // Whether a checked path gives a value of its own: a field copied as it is read out of a value
  // others share, or what a getter makes.
  private givesOwn(this: Mut<this>, e: Ref<Expr>): boolean {
    const below = belowOf(e);
    if (below.id === e.id) return false;
    const read = this.host.types().get(e);
    if (read === undefined) return false;
    if (this.host.calls().has(e))
      return !this.host.cx.tables.typing.holdsRef(read);
    const holder = this.host.types().get(below);
    if (e.kind === "member" && holder !== undefined) {
      const held = this.referred(holder);
      const typing: Ref<Typing> = this.host.cx.tables.typing;
      if (kindOf(typing, typing.unfold(held)) === "shared")
        return !typing.interiorMutable(read);
    }
    return e.kind !== "index" && this.givesOwn(below);
  }

  // Whether a checked choice gives a value of its own, whichever it picks.
  private ownsAll(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "conditional")
      return this.ownsAll(e.then) && this.ownsAll(e.else);
    if (e.kind === "binary" && e.op === "??")
      return this.ownsAll(e.left) && this.ownsAll(e.right);
    if (e.kind === "match") {
      for (const a of e.arms)
        if (a.body.kind === "block" || !this.ownsAll(cloneExpr(a.body)))
          return false;
      return true;
    }
    if (this.givesOwn(e)) return true;
    const below = belowOf(e);
    if (below.id !== e.id && e.kind !== "member" && e.kind !== "index")
      return this.ownsAll(below);
    const type = this.host.types().get(e);
    if (type === undefined) return false;
    const held = this.host.cx.tables.typing.lower(this.referred(type));
    return cheap(this.host.cx.tables.typing, held) || MAKES.has(e.kind);
  }

  // What a tuple's elements are read as from `place`, or from a value of type `held`.
  private partsRead(
    this: Mut<this>,
    place: Ref<Expr> | undefined,
    held: Type,
    parts: Type[],
  ): Type[] {
    const shared =
      place !== undefined
        ? this.exprs().expecting().sharedPlace(place)
        : isRefType(this.host.cx.tables.typing, held) &&
          !this.host.cx.tables.typing.rec(held).mutable;
    return shared
      ? parts.map((t) => this.host.cx.tables.typing.readShared(t))
      : parts;
  }

  // The type a reference refers to, or the type itself.
  private referred(t: Type): Type {
    return isRefType(this.host.cx.tables.typing, t)
      ? this.host.cx.tables.typing.rec(t).to
      : t;
  }

  // Whether using the variable `name` may change another one: a closure, which may change what it
  // captured, or a value holding a mutable reference.
  private changesOthers(this: Mut<this>, name: string): boolean {
    const local = this.host.lookup(name, undefined);
    if (local === undefined) return false;
    const type = this.host.cx.tables.arenas.localOf(local).type;
    return (
      kindOf(this.host.cx.tables.typing, type) === "closure" ||
      this.host.cx.tables.typing.holdsMut(type)
    );
  }

  // Whether a member read names a method, which makes a closure of it.
  /** @throws {CompileError} */
  private methodOf(this: Mut<this>, object: Expr, name: string): boolean {
    const t = this.exprs().value(object);
    const held = this.host.cx.tables.typing.lower(this.referred(t));
    return this.classMethod(held, name) !== undefined;
  }

  /** @throws {CompileError} */
  private classMethod(
    this: Mut<this>,
    held: Type,
    name: string,
  ): BodyId | undefined {
    if (kindOf(this.host.cx.tables.typing, held) !== "class") return undefined;
    const classId = this.host.classOf(held as ClassType);
    return inheritedId(
      this.host.cx.tables.arenas,
      this.host.cx.tables.arenas.classOf(classId),
      "methods",
      name,
    );
  }

  // Whether a method changes or takes the value it is called on.
  /** @throws {CompileError} */
  private changedBy(this: Mut<this>, held: Type, method: string): boolean {
    const found = this.classMethod(held, method);
    if (found !== undefined) {
      const self = this.host.cx.tables.arenas.bodyOf(found).self === undefined ? undefined : this.host.cx.tables.arenas.bodyOf(found).self.clone();
      return self?.mutable === true || self?.owned === true;
    }
    const typing: Ref<Typing> = this.host.cx.tables.typing;
    if (typeof held === "string") return false;
    const r = typing.recRef(held);
    if (r.kind === "generator") return true;
    if (r.kind === "param" || r.kind === "dyn" || r.kind === "interface") {
      const of: Type | undefined =
        r.kind === "param" ? r.bound : r.kind === "dyn" ? r.of : held;
      if (of === undefined || typeof of === "string") return false;
      const b = typing.recRef(of);
      return (
        b.kind === "interface" &&
        b.methods.some(
          (m) => m.name === method && (m.mutable === true || m.owned === true),
        )
      );
    }
    return SUBARRAY_WRITES.has(method) || MAP_CHANGES.has(method);
  }

  // A declaration of several names as one for each, in order.
  private perName(this: Mut<this>, s: Ref<Stmt>): Stmt[] {
    let split: Stmt[] = [];
    if (s.kind !== "let") return split;
    for (let n: usize = 0; n < s.declarations.length; n++) {
      const d: Ref<Declarator> = s.declarations[n]!;
      split.push({
        id: nextId(this.host.cx.tables.ids),
        kind: "let",
        keyword: s.keyword,
        declarations: [cloneDeclarator(d)],
        start: n === 0 ? s.start : d.start,
        end: d.end,
      });
    }
    return split;
  }

  // `let a = 1, b = a` is a declaration per name, in order, each seeing those before it. A
  // `for` head's go in a block around the loop, which scopes them as the head does.
  /** @throws {CompileError} */
  separate(this: Mut<this>, list: Mut<Stmt[]>): void {
    for (let k = list.length; k > 0; k--) {
      const i = k - 1;
      const peeked = this.host.cx.tables.rewrites.getStmt(list[i]!.id);
      // What replaces the statement is worked out first, and the list changed once that is done.
      const s: Ref<Stmt> = peeked !== undefined ? peeked : list[i]!;
      let parts: Stmt[] | undefined = undefined;
      let block: Stmt | undefined = undefined;
      if (s.kind === "expr" && s.expr.kind === "destructure")
        parts = this.destructuring(s.expr);
      else if (s.kind === "let" && s.declarations.length > 1) {
        parts = this.perName(s);
      } else {
        // Only a labeled loop is copied out from under its labels.
        const several =
          s.kind === "labeled"
            ? severalInit(unlabeled(this.host.cx.tables.rewrites, s))
            : severalInit(s);
        if (several !== undefined) {
          const made: Stmt = {
            id: nextId(this.host.cx.tables.ids),
            kind: "block",
            body: [...this.perName(several), cloneStmt(s)],
            start: s.start,
            end: s.end,
          };
          const unwrapped =
            s.kind === "labeled"
              ? withoutInit(unlabeled(this.host.cx.tables.rewrites, s))
              : withoutInit(s);
          this.host.cx.tables.wrappedIn.set(standIn(s), cloneStmt(made));
          this.host.cx.tables.rewrites.replaceStmt(
            unwrapped,
            cloneStmt(unwrapped),
          );
          block = made;
        }
      }
      if (parts !== undefined) {
        list.splice(i as i64, 1);
        let at = i;
        while (parts.length > 0) list.splice(at++ as i64, 0, parts.shift()!);
        continue;
      }
      if (block !== undefined) {
        list[i] = block;
        continue;
      }
      // Inside the block it was moved into, the loop is already where it belongs.
      const wrapped = this.host.cx.tables.wrappedIn.get(list[i]!);
      if (
        wrapped !== undefined &&
        wrapped.kind === "block" &&
        !list
          .slice(0, i as i64)
          .some((before) => before.id === wrapped.body[0]!.id)
      )
        list[i] = cloneStmt(wrapped);
    }
  }

  // A declaration's type: as written, or as a later use demanded, or as the target its
  // destructured part goes to.
  /** @throws {CompileError} */
  declaredType(
    this: Mut<this>,
    s: Ref<Stmt>,
    d: Ref<Declarator>,
  ): Type | undefined {
    if (d.type !== undefined) {
      const resolved = this.host.resolveType(d.type);
      return this.host.cx.tables.typing.stored(resolved);
    }
    // A value held for a `return` while disposers are awaited is the function's result.
    if (d.target.kind === "ident" && d.target.name.startsWith("returned "))
      return this.host.state.declared;
    // A read kept across a pause holds the value itself, or lends the place it is in.
    if (d.target.kind === "ident" && d.init !== undefined) {
      const lends = d.target.name.startsWith("lent ");
      if (lends || d.target.name.startsWith("early ")) {
        const read = this.exprs().value(d.init!);
        const held = this.referred(read);
        if (lends) return this.host.cx.tables.typing.refType(held, false);
        // A reference a getter gave is kept as one.
        return cheap(this.host.cx.tables.typing, held) ? held : read;
      }
    }
    const demanded = this.host.cx.demands.get(d);
    return demanded !== undefined ? demanded : this.partType(s);
  }

  // The result of the getter a class or a base it embeds gives as `key`, if any.
  /** @throws {CompileError} */
  private getterResult(
    this: Mut<this>,
    t: Type,
    key: string,
    at: Ref<Span>,
  ): Type | undefined {
    if (kindOf(this.host.cx.tables.typing, t) !== "class") return undefined;
    const classId = this.host.classOf(t as ClassType);
    const getter = accessorId(
      this.host.cx.tables.arenas,
      this.host.cx.tables.arenas.classOf(classId),
      "getters",
      key,
    );
    if (getter === undefined) return undefined;
    const instance = this.host.instanceOf(getter, undefined);
    return this.host.returnOf(instance, at);
  }

  // Whether a path reads a getter on the way, which runs each time the path is read.
  private computedRead(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "member" && this.host.calls().has(e)) return true;
    return (
      (e.kind === "member" || e.kind === "index") && this.computedRead(e.object)
    );
  }

  // `const { a, b: c = 1, ...rest } = v` and `const [x, , y = 0] = v`: the value goes to a
  // variable named for the pattern, and each name becomes a declaration of its part after it,
  // in the list being checked, so the names own the parts as Rust's `let` does. A nested
  // pattern is a declaration of its own, destructured in turn. A default is taken when its
  // part is null.
  /** @throws {CompileError} */
  destructured(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    d: Ref<Declarator>,
    pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
  ): undefined {
    if (d.init !== undefined && d.type === undefined) {
      const apart = this.takenApart(pattern, d.init!);
      for (const l of apart.literals)
        this.host.cx.tables.partLiterals.set(l.id, cloneExpr(l.value));
      if (apart.pairs.length > 0) {
        this.pairsMarked(apart);
        const { target, value } = apart;
        const made: Declarator = { ...cloneDeclarator(d), init: value };
        if (target.kind === "array" || target.kind === "object")
          return this.destructuredFrom(s, made, target);
      }
    }
    return this.destructuredFrom(s, d, pattern);
  }

  // An array literal under an array pattern is a tuple, as TypeScript reads one there, so each
  // name takes its own element's type. What the pattern's rest takes, or its names after a
  // spread, is an array of its own, last in the tuple: `[a, ...r] = [x, y, z]` is read as
  // `[a, r] = [x, [y, z]]`. Only how the two are written decides it, which every instance of a
  // generic function shares.
  private takenApart(
    this: Mut<this>,
    p: Ref<Pattern>,
    e: Ref<Expr>,
  ): TakenApart {
    let out: TakenApart = {
      target: clonePattern(p),
      value: cloneExpr(e),
      pairs: [],
      emptyRests: [],
      literals: [],
      shape: "",
    };
    // An integer literal reads nothing, so its name is declared with it, and takes the type a later
    // use needs as any `let n = 0` does. A default is what a written `undefined` gives.
    const name: Ref<Pattern> = p.kind === "default" ? p.target : p;
    if (name.kind === "ident") {
      if (this.host.literalOnly(e, false))
        out.literals.push({
          id: name.id,
          value: renumberExpr(cloneExpr(e), () =>
            nextId(this.host.cx.tables.ids),
          ),
        });
      else if (
        p.kind === "default" &&
        e.kind === "ident" &&
        e.name === "undefined"
      )
        out.literals.push({ id: name.id, value: cloneExpr(p.value) });
      return out;
    }
    if (p.kind === "object" && e.kind === "object") {
      let props: PatternProp[] = [];
      let values: ObjectProp[] = [];
      for (const x of e.props) values.push(cloneObjectProp(x));
      for (const q of p.props) {
        const at = values.findIndex(
          (x) => x.kind === "property" && x.key === q.key,
        );
        const plain =
          typeof q.key === "string" &&
          at >= 0 &&
          e.props.filter((x) => x.kind !== "property" || x.key === q.key)
            .length === 1;
        const x = plain ? cloneObjectProp(values[at as usize]!) : undefined;
        if (x === undefined || x.kind !== "property") {
          props.push(clonePatternProp(q));
          continue;
        }
        const inner = this.takenApart(q.value, x.value);
        partsJoined(out, inner);
        props.push({ ...clonePatternProp(q), value: inner.target });
        values[at as usize] = { ...x, value: inner.value };
      }
      if (out.pairs.length === 0) return out;
      out.target = { ...p, props, rest: clonedRest(p) };
      out.value = { ...e, props: values };
      return out;
    }
    if (p.kind !== "array" || e.kind !== "array") return out;
    if (e.elements.some((x) => x === undefined)) return out;
    const spread = e.elements.findIndex((x) => x!.kind === "spread");
    const fixed = spread < 0 ? e.elements.length : (spread as usize);
    const named = p.elements.length;
    const head = fixed < named ? fixed : named;
    if (named === 0 || spread === 0) return out;
    // An element the literal doesn't have panics as an array's does, unless a default stands in.
    if (
      spread < 0 &&
      fixed < named &&
      (p.rest !== undefined ||
        p.elements
          .slice(fixed as i64)
          .some((q) => q !== undefined && q.kind !== "default"))
    )
      return out;
    const at = { start: p.start, end: p.end };
    let target = arrayPatternOf(p.id, at);
    let value = arrayExprOf(e.id, { start: e.start, end: e.end });
    for (let i: usize = 0; i < head; i++) {
      const x: Ref<Expr> = e.elements[i]!;
      if (p.elements[i] === undefined) {
        target.elements.push(undefined);
        value.elements.push(cloneExpr(x));
        out.shape += ",";
        continue;
      }
      const inner = this.takenApart(p.elements[i]!, x);
      partsJoined(out, inner);
      target.elements.push(inner.target);
      value.elements.push(inner.value);
      out.shape += ",";
    }
    if (p.rest === undefined && spread < 0) {
      for (let i = head; i < named; i++)
        target.elements.push(
          p.elements[i] === undefined
            ? undefined
            : clonePattern(p.elements[i]!),
        );
      for (let i = head; i < fixed; i++) {
        value.elements.push(cloneExpr(e.elements[i]!));
        out.shape += ",";
      }
    } else {
      let tail = arrayExprOf(nextId(this.host.cx.tables.ids), {
        start: e.start,
        end: e.end,
      });
      for (let i = head; i < e.elements.length; i++)
        tail.elements.push(cloneExpr(e.elements[i]!));
      if (tail.elements.length === 0) out.emptyRests.push(tail.id);
      let rest: Pattern | undefined = clonedRest(p);
      if (head < named) {
        let names = arrayPatternOf(nextId(this.host.cx.tables.ids), at);
        for (let i = head; i < named; i++)
          names.elements.push(
            p.elements[i] === undefined
              ? undefined
              : clonePattern(p.elements[i]!),
          );
        names.rest = rest;
        this.host.cx.tables.restStarts.setId(names.id, head);
        rest = names;
      }
      if (rest === undefined) {
        value.elements.push(tail);
      } else {
        const inner = this.takenApart(rest, tail);
        partsJoined(out, inner);
        target.elements.push(inner.target);
        value.elements.push(inner.value);
      }
      out.shape += "...";
    }
    out.shape = `[${out.shape}]`;
    // The pattern is marked too, since a default may stand in for an element the tuple lacks.
    out.pairs.push(value.id);
    out.pairs.push(target.id);
    out.target = target;
    out.value = value;
    return out;
  }

  private pairsMarked(this: Mut<this>, apart: Ref<TakenApart>): void {
    for (const id of apart.pairs) this.host.cx.tables.pairs.addId(id);
    for (const id of apart.emptyRests) this.host.cx.tables.emptyRests.addId(id);
  }

  // Whether a pattern's part reads a value held only for the pattern, through nothing but tuples,
  // so an array in it may be taken apart as a temporary is.
  private heldPart(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "index") return false;
    const object: Ref<Expr> = e.object;
    const t = this.host.types().get(object);
    if (t === undefined || !this.host.cx.tables.typing.isTuple(t)) return false;
    return object.kind === "ident"
      ? object.name.startsWith("[")
      : this.heldPart(object);
  }

  /** @throws {CompileError} */
  private destructuredFrom(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    d: Ref<Declarator>,
    pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
  ): undefined {
    if (this.host.state.walking !== s.id)
      throw unsupported("unsupported.destructuringPatternsHere", pattern);
    // A place is read part by part where it is, so only the parts named move out of it, as in
    // Rust; any other value goes to a variable named for the pattern, as messages show it.
    if (d.init === undefined)
      throw catalogued("E0406", "destructuring.needsValue", [], d.start, d.end);
    const init: Ref<Expr> = d.init!;
    let type =
      readsPlace(init) && d.type === undefined
        ? this.exprs().value(init)
        : undefined;
    // A getter along the path runs each time the path is read, so its result is kept once.
    const inPlace = type !== undefined && !this.computedRead(init);
    // An index that isn't a number written in place runs once, into a variable of its own, in
    // the order the path reads them.
    let hoisted: Stmt[] = [];
    let indexes = new Map<usize, string>();
    const held = patternText(pattern);
    if (inPlace) {
      this.hoistIndexes(init, indexes, hoisted);
      this.host.cx.tables.rewrites.replaceStmt(s, {
        id: 0,
        kind: "empty",
        start: s.start,
        end: s.end,
      });
    } else {
      this.host.cx.tables.rewrites.replaceDeclarator(d, {
        ...d,
        target: {
          id: nextId(this.host.cx.tables.ids),
          kind: "ident",
          name: held,
          start: pattern.start,
          end: pattern.end,
        },
      });
      this.host.statement(s);
      const declaredId = this.host.locals().get(s)!;
      type = this.host.cx.tables.arenas.localOf(declaredId).type;
    }
    const destructuring: Type = type!;
    // A top-level const is read where it lives rather than lent.
    const root = pathRoot(init);
    const global =
      inPlace && root.kind === "ident" && !this.host.locals().has(root);
    const borrowed =
      isRefType(this.host.cx.tables.typing, destructuring) && !global;
    const lowered = this.host.cx.tables.typing.lower(
      isRefType(this.host.cx.tables.typing, destructuring)
        ? this.host.cx.tables.typing.rec(destructuring).to
        : destructuring,
    );
    const l = recOf(this.host.cx.tables.typing, lowered);
    // An object-typed or interface-typed parameter stands for any type with its fields, which its
    // bound names.
    const bound = l?.kind === "param" ? l.bound : undefined;
    const whole =
      bound !== undefined &&
      ["object", "interface"].includes(this.host.cx.tables.typing.kindOf(bound))
        ? bound
        : lowered;
    const w = recOf(this.host.cx.tables.typing, whole);
    let parts: [Pattern, Expr, Type][] = [];
    // Parts a getter makes, which are values of their own rather than parts of the whole.
    let computed = new Set<usize>();
    const source: Ref<Expr> | undefined = inPlace ? init : undefined;
    if (pattern.kind === "object") {
      // A union of objects, as `as const` rows give, is read field by field, each field the union
      // of its members', as a member read of it is.
      const typing: Ref<Typing> = this.host.cx.tables.typing;
      const members =
        w?.kind === "union"
          ? w.members.map((m) => {
              const b = paramBound(typing, m);
              return kindOf(typing, b) === "object" ? b! : m;
            })
          : [whole];
      if (
        !members.every(
          (m) =>
            kindOf(this.host.cx.tables.typing, m) === "object" ||
            kindOf(this.host.cx.tables.typing, m) === "class" ||
            (m === whole &&
              kindOf(this.host.cx.tables.typing, m) === "interface"),
        )
      ) {
        throw catalogued(
          "E0003",
          "destructuring.objectPattern",
          [this.host.cx.tables.typing.show(destructuring)],
          pattern.start,
          pattern.end,
        );
      }
      let taken = new Set<string>();
      for (const p of pattern.props) {
        const key =
          typeof p.key === "string" ? p.key : this.exprs().knownKey(p.key);
        const found = members.map((m) =>
          this.host.cx.tables.typing.field(m as ClassType | ObjectType, key),
        );
        const method =
          w?.kind === "interface" && w.methods.some((m) => m.name === key);
        if (method)
          throw catalogued(
            "E0003",
            "destructuring.objectPatternMethod",
            [key, this.host.cx.tables.typing.show(whole)],
            p.start,
            p.end,
          );
        const gets =
          members.length === 1 && found[0] === undefined
            ? this.getterResult(whole, key, p)
            : undefined;
        if (gets === undefined && found.some((f) => f === undefined))
          throw catalogued(
            "E0502",
            "expr.noProperty",
            [
              key,
              this.host.cx.tables.typing.show(whole),
              didYouMean(
                key,
                sharedFields(this.host.cx.tables.typing, members),
              ),
            ],
            p.start,
            p.end,
          );
        taken.add(key);
        if (this.host.exprsState.unsafeDepth === 0) {
          for (const m of members) {
            if (typeof m === "string") continue;
            const mr = this.host.cx.tables.typing.recRef(m);
            if (mr.kind === "class" && mr.cUnion === true) {
              throw catalogued(
                "E1001",
                "expr.needsUnsafe",
                [
                  `reading field '${key}' of @c union '${mr.name}'`,
                  "the compiler can't know which field of a C union was last written",
                ],
                p.start,
                p.end,
              );
            }
          }
        }
        const object = this.partFrom(source, indexes, held, {
          start: p.start,
          end: p.end,
        });
        const fieldType =
          gets ??
          this.host.cx.tables.typing.unionType(found.map((f) => f!.type));
        const partId = nextId(this.host.cx.tables.ids);
        if (gets !== undefined) computed.add(partId);
        this.addPart(
          parts,
          p.value,
          {
            id: partId,
            kind: "member",
            object,
            name: key,
            optional: false,
            start: p.start,
            end: p.end,
          },
          fieldType,
        );
      }
      if (pattern.rest !== undefined && w?.kind === "union")
        throw unsupported("destructuring.restOverUnion", pattern.rest!, [
          declareAs(this.host.cx.tables.typing, whole, undefined),
        ]);
      if (pattern.rest !== undefined && w?.kind === "interface")
        throw unsupported(
          "unsupported.restPatternsOverInterfaceFields",
          pattern.rest!,
        );
      // The rest is an object of the fields the pattern didn't name, taken over.
      if (
        pattern.rest !== undefined &&
        (w?.kind === "object" || w?.kind === "class")
      ) {
        const rest: Ref<Pattern> = pattern.rest!;
        if (
          w.kind === "class" &&
          w.cUnion === true &&
          this.host.exprsState.unsafeDepth === 0
        ) {
          throw catalogued(
            "E1001",
            "expr.needsUnsafe",
            [
              `reading fields of @c union '${w.name}'`,
              "the compiler can't know which field of a C union was last written",
            ],
            rest.start,
            rest.end,
          );
        }
        const fields =
          w.kind === "class"
            ? this.host.cx.tables.typing.allFields(whole as ClassType)
            : w.fields.slice();
        let props: ObjectProp[] = [];
        for (const f of fields) {
          if (taken.has(f.name) || (f.access ?? "public") !== "public")
            continue;
          if (global) restCopies(this.host.cx.tables.typing, f.type, rest);
          const object = this.partFrom(source, indexes, held, {
            start: rest.start,
            end: rest.end,
          });
          const readId = nextId(this.host.cx.tables.ids);
          if (
            this.host.cx.tables.typing.optionalMark(destructuring, f.name) !==
            undefined
          )
            this.host.cx.tables.restOptional.addId(readId);
          props.push({
            id: nextId(this.host.cx.tables.ids),
            kind: "property",
            key: f.name,
            value: {
              id: readId,
              kind: "member",
              object,
              name: f.name,
              optional: false,
              start: rest.start,
              end: rest.end,
            },
            start: rest.start,
            end: rest.end,
          });
        }
        parts.push([
          clonePattern(rest),
          {
            id: nextId(this.host.cx.tables.ids),
            kind: "object",
            props,
            start: rest.start,
            end: rest.end,
          },
          whole,
        ]);
      }
    } else if (this.host.cx.tables.typing.isTuple(whole)) {
      const elements = this.host.cx.tables.typing.elementsOf(
        whole as ObjectType,
      );
      const many = this.host.cx.tables.typing.rec(whole as ObjectType).rest;
      // Elements after the rest sit at no fixed index from the start, so only those before it are named.
      const tailed =
        this.host.cx.tables.typing.tailOf(whole as ObjectType).length > 0;
      if (
        tailed &&
        (pattern.elements.length > elements.length ||
          pattern.rest !== undefined)
      )
        throw unsupported("unsupported.patternsPastTupleRest", pattern);
      const paired = this.host.cx.tables.pairs.hasId(pattern.id);
      if (
        pattern.elements.length > elements.length &&
        many === undefined &&
        !paired
      )
        throw catalogued(
          "E0117",
          "expr.tupleIndex",
          [
            this.host.cx.tables.typing.show(whole),
            `${elements.length}`,
            `${elements.length}`,
          ],
          pattern.start,
          pattern.end,
        );
      // A rest tuple's `...rest` takes its array where its fixed elements end, or a copy of the
      // part after the names taken from it, as an array pattern's rest is, when they copy.
      const later = (pattern.elements.length as i64) - (elements.length as i64);
      if (
        pattern.rest !== undefined &&
        many !== undefined &&
        (later < 0 || (later > 0 && !this.host.cx.tables.typing.isCopy(many)))
      )
        throw unsupported(
          later < 0
            ? "unsupported.restPatternsOffTupleRest"
            : "unsupported.restPatternsAfterMovedRestElements",
          pattern.rest!,
        );
      for (let i: usize = 0; i < pattern.elements.length; i++) {
        if (pattern.elements[i] === undefined) continue;
        const p: Ref<Pattern> = pattern.elements[i]!;
        const at = { start: p.start, end: p.end };
        if (i >= elements.length && paired) {
          if (p.kind === "default")
            parts.push([clonePattern(p.target), cloneExpr(p.value), "null"]);
          continue;
        }
        // With a default, an element past the fixed ones may be missing, so it is read as
        // `.at(i)` on the rest, which an array pattern's default reads too.
        if (i >= elements.length && p.kind === "default") {
          // Read with `.at(i)`, a value that doesn't copy would be copied where `t[i]` moves it.
          if (!this.host.cx.tables.typing.isCopy(many!))
            throw catalogued(
              "E0117",
              "destructuring.tupleRestDefault",
              [this.host.cx.tables.typing.show(many!)],
              p.start,
              p.end,
            );
          const array: Expr = {
            id: nextId(this.host.cx.tables.ids),
            kind: "member",
            object: this.partFrom(source, indexes, held, at),
            name: "...",
            optional: false,
            ...at,
          };
          this.host.cx.tables.restStarts.set(cloneExpr(array), elements.length);
          const read: Expr = {
            id: nextId(this.host.cx.tables.ids),
            kind: "call",
            callee: {
              id: nextId(this.host.cx.tables.ids),
              kind: "member",
              object: array,
              name: "at",
              optional: false,
              ...at,
            },
            args: [
              {
                id: nextId(this.host.cx.tables.ids),
                kind: "int",
                value: BigInt(i - elements.length),
                ...at,
              },
            ],
            typeArgs: [],
            optional: false,
            ...at,
          };
          const optional = this.host.cx.tables.typing.unionType([
            many!,
            "null",
          ]);
          this.addPart(parts, p, read, optional);
          continue;
        }
        const object = this.partFrom(source, indexes, held, at);
        const indexId = nextId(this.host.cx.tables.ids);
        const intId = nextId(this.host.cx.tables.ids);
        this.addPart(
          parts,
          p,
          {
            id: indexId,
            kind: "index",
            object,
            index: { id: intId, kind: "int", value: BigInt(i), ...at },
            optional: false,
            ...at,
          },
          i < elements.length ? elements[i]! : many!,
        );
      }
      // A fixed-length tuple's rest is a tuple of the elements after the names, as an object's
      // rest is an object of the fields not named.
      if (pattern.rest !== undefined && many === undefined) {
        const rest: Ref<Pattern> = pattern.rest!;
        const at = { start: rest.start, end: rest.end };
        let left = arrayExprOf(nextId(this.host.cx.tables.ids), at);
        for (let i = pattern.elements.length; i < elements.length; i++) {
          if (global)
            restCopies(this.host.cx.tables.typing, elements[i]!, rest);
          left.elements.push({
            id: nextId(this.host.cx.tables.ids),
            kind: "index",
            object: this.partFrom(source, indexes, held, at),
            index: {
              id: nextId(this.host.cx.tables.ids),
              kind: "int",
              value: BigInt(i),
              ...at,
            },
            optional: false,
            ...at,
          });
        }
        const read = this.partsRead(
          inPlace ? init : undefined,
          destructuring,
          elements.slice(pattern.elements.length as i64),
        );
        parts.push([
          clonePattern(rest),
          left,
          this.host.cx.tables.typing.tupleType(read),
        ]);
      } else if (pattern.rest !== undefined) {
        const rest: Ref<Pattern> = pattern.rest!;
        const at = { start: rest.start, end: rest.end };
        const array: Expr = {
          id: nextId(this.host.cx.tables.ids),
          kind: "member",
          object: this.partFrom(source, indexes, held, at),
          name: "...",
          optional: false,
          ...at,
        };
        this.host.cx.tables.restStarts.set(cloneExpr(array), elements.length);
        const taken: Expr =
          later === 0
            ? array
            : {
                id: nextId(this.host.cx.tables.ids),
                kind: "call",
                callee: {
                  id: nextId(this.host.cx.tables.ids),
                  kind: "member",
                  object: array,
                  name: "slice",
                  optional: false,
                  ...at,
                },
                args: [
                  {
                    id: nextId(this.host.cx.tables.ids),
                    kind: "int",
                    value: BigInt(later),
                    ...at,
                  },
                ],
                typeArgs: [],
                optional: false,
                ...at,
              };
        const restType = this.host.cx.tables.typing.arrayType(many!);
        this.addPart(parts, rest, taken, restType);
      }
    } else if (
      w?.kind === "array" &&
      (!inPlace || this.heldPart(init)) &&
      !borrowed &&
      !this.host.cx.tables.typing.isCopy(w.element)
    ) {
      const from = this.partFrom(source, indexes, held, {
        start: pattern.start,
        end: pattern.end,
      });
      let taken = this.takenParts(s.keyword, pattern, held, from);
      while (taken.length > 0) hoisted.push(taken.shift()!);
    } else if (w?.kind === "array") {
      const element = w.element;
      const copies = this.host.cx.tables.typing.isCopy(element);
      // An array's elements are read as `xs[i]`, which a value that moves would leave a hole in;
      // a borrowed array lends them instead.
      if (!copies && !borrowed)
        throw catalogued(
          "E0202",
          "destructuring.arrayPatternMove",
          [this.host.cx.tables.typing.show(element)],
          pattern.start,
          pattern.end,
        );
      for (let i: usize = 0; i < pattern.elements.length; i++) {
        if (pattern.elements[i] === undefined) continue;
        const p: Ref<Pattern> = pattern.elements[i]!;
        const at = { start: p.start, end: p.end };
        const index: Expr = {
          id: nextId(this.host.cx.tables.ids),
          kind: "int",
          value: BigInt(i),
          ...at,
        };
        const object = this.partFrom(source, indexes, held, at);
        // With a default, a missing element is the default rather than a panic.
        if (p.kind === "default" && !copies)
          throw unsupported(
            "unsupported.defaultsInArrayPatternsOverBorrowed",
            p,
          );
        if (p.kind === "default") {
          const read: Expr = {
            id: nextId(this.host.cx.tables.ids),
            kind: "binary",
            op: "??",
            left: {
              id: nextId(this.host.cx.tables.ids),
              kind: "call",
              callee: {
                id: nextId(this.host.cx.tables.ids),
                kind: "member",
                object,
                name: "at",
                optional: false,
                ...at,
              },
              args: [index],
              typeArgs: [],
              optional: false,
              ...at,
            },
            right: cloneExpr(p.value),
            ...at,
          };
          parts.push([clonePattern(p.target), read, element]);
        } else
          parts.push([
            clonePattern(p),
            {
              id: nextId(this.host.cx.tables.ids),
              kind: "index",
              object,
              index,
              optional: false,
              ...at,
            },
            element,
          ]);
      }
      if (pattern.rest !== undefined) {
        const rest: Ref<Pattern> = pattern.rest!;
        const at = { start: rest.start, end: rest.end };
        const slice: Expr = {
          id: nextId(this.host.cx.tables.ids),
          kind: "call",
          callee: {
            id: nextId(this.host.cx.tables.ids),
            kind: "member",
            object: this.partFrom(source, indexes, held, at),
            name: "slice",
            optional: false,
            ...at,
          },
          args: [
            {
              id: nextId(this.host.cx.tables.ids),
              kind: "int",
              value: BigInt(pattern.elements.length),
              ...at,
            },
          ],
          typeArgs: [],
          optional: false,
          ...at,
        };
        parts.push([clonePattern(rest), slice, whole]);
      }
    } else
      throw catalogued(
        "E0003",
        "destructuring.arrayPattern",
        [
          this.host.cx.tables.typing.show(destructuring),
          declareAs(this.host.cx.tables.typing, destructuring, undefined),
        ],
        pattern.start,
        pattern.end,
      );
    let lets: Stmt[] = [];
    while (parts.length > 0) {
      const [target, read, partType] = parts.shift()!;
      const literal = this.host.cx.tables.partLiterals.get(target.id);
      const partInit = literal !== undefined ? cloneExpr(literal) : read;
      const at = { start: target.start, end: target.end };
      // A part of a borrowed value is borrowed too, as a loop's pattern's parts are; an array's
      // parts copy. So is a const's part that changes in place, since a copy would take the change.
      const lent =
        (borrowed ||
          (global &&
            this.host.cx.tables.typing.holdsInterior(partType) !==
              undefined)) &&
        ((partInit.kind === "member" && !computed.has(partInit.id)) ||
          (partInit.kind === "index" &&
            (this.host.cx.tables.typing.isTuple(whole) ||
              (w?.kind === "array" &&
                !this.host.cx.tables.typing.isCopy(w.element)))));
      // A tuple's rest, made as an array literal, is kept a tuple by its type.
      const annotated =
        partInit.kind === "array" &&
        this.host.cx.tables.typing.isTuple(partType)
          ? this.tuplePreset(partType, at)
          : undefined;
      const named = target.kind === "ident";
      const nested = target.kind === "array" || target.kind === "object";
      // A pattern inside one reads its part through a reference to it, so its names are lent too.
      const through =
        lent && nested && !this.host.cx.tables.typing.isCopy(partType)
          ? patternText(target)
          : undefined;
      if (through !== undefined) {
        const whole: Declarator = {
          id: nextId(this.host.cx.tables.ids),
          target: this.partName(through, at),
          type: undefined,
          init: cloneExpr(partInit),
          ...at,
        };
        this.host.cx.tables.loopParts.add({ ...whole });
        lets.push(letOf(nextId(this.host.cx.tables.ids), "const", whole, at));
      }
      const declarator: Declarator = {
        id: nextId(this.host.cx.tables.ids),
        target,
        type: annotated,
        init:
          through !== undefined ? this.host.partIdent(through, at) : partInit,
        ...at,
      };
      if (lent && named) this.host.cx.tables.loopParts.add({ ...declarator });
      lets.push(
        letOf(nextId(this.host.cx.tables.ids), s.keyword, declarator, at),
      );
    }
    // A parameter's parts come before a derived constructor's `super(...)`, as its whole did.
    let made: Stmt[] = [];
    while (hoisted.length > 0) made.push(hoisted.shift()!);
    while (lets.length > 0) made.push(lets.shift()!);
    if (this.host.cx.tables.prologues.has(s))
      for (const x of made) this.host.cx.tables.prologues.add(cloneStmt(x));
    this.host.cx.tables.insertedAfter.set(
      { ...s },
      made.map((x) => cloneStmt(x)),
    );
    while (made.length > 0) this.host.state.after.push(made.shift()!);
    return undefined;
  }

  // `const [a, , b = d, ...r] = [xs, ys]`: a temporary array whose elements don't copy has them
  // taken out in turn, as `.shift()`, so each name owns its element and none is left behind in
  // the array to drop twice. The rest is what is left.
  private takenParts(
    this: Mut<this>,
    keyword: "let" | "const" | "var" | "using" | "await using",
    pattern: Ref<Extract<Pattern, { kind: "array" }>>,
    held: string,
    from: Expr,
  ): Stmt[] {
    let out: Stmt[] = [];
    const first = this.host.cx.tables.restStarts.getById(pattern.id) ?? 0;
    const taken = `${held} taken`;
    const whole = { start: pattern.start, end: pattern.end };
    out.push(
      letOf(
        nextId(this.host.cx.tables.ids),
        "let",
        {
          id: nextId(this.host.cx.tables.ids),
          target: {
            id: nextId(this.host.cx.tables.ids),
            kind: "ident",
            name: taken,
            ...whole,
          },
          type: undefined,
          init: from,
          ...whole,
        },
        whole,
      ),
    );
    for (let i: usize = 0; i < pattern.elements.length; i++) {
      if (pattern.elements[i] === undefined) {
        out.push({
          id: nextId(this.host.cx.tables.ids),
          kind: "expr",
          expr: this.shiftOf(taken, whole),
          ...whole,
        });
        continue;
      }
      const p: Ref<Pattern> = pattern.elements[i]!;
      const at = { start: p.start, end: p.end };
      const shift = this.shiftOf(taken, at);
      const read: Expr =
        p.kind === "default"
          ? {
              id: nextId(this.host.cx.tables.ids),
              kind: "binary",
              op: "??",
              left: shift,
              right: cloneExpr(p.value),
              ...at,
            }
          : {
              id: nextId(this.host.cx.tables.ids),
              kind: "nonNull",
              expr: shift,
              redundant: false,
              reason: `index out of bounds: the array has no element at index ${first + i}`,
              ...at,
            };
      const target =
        p.kind === "default" ? clonePattern(p.target) : clonePattern(p);
      out.push(
        letOf(
          nextId(this.host.cx.tables.ids),
          keyword,
          {
            id: nextId(this.host.cx.tables.ids),
            target,
            type: undefined,
            init: read,
            ...at,
          },
          at,
        ),
      );
    }
    if (pattern.rest !== undefined) {
      const rest: Ref<Pattern> = pattern.rest!;
      const at = { start: rest.start, end: rest.end };
      out.push(
        letOf(
          nextId(this.host.cx.tables.ids),
          keyword,
          {
            id: nextId(this.host.cx.tables.ids),
            target: clonePattern(rest),
            type: undefined,
            init: this.host.partIdent(taken, at),
            ...at,
          },
          at,
        ),
      );
    }
    return out;
  }

  private partName(this: Mut<this>, name: string, at: Ref<Span>): Pattern {
    return {
      id: nextId(this.host.cx.tables.ids),
      kind: "ident",
      name,
      start: at.start,
      end: at.end,
    };
  }

  private shiftOf(this: Mut<this>, taken: string, at: Ref<Span>): Expr {
    return {
      id: nextId(this.host.cx.tables.ids),
      kind: "call",
      callee: {
        id: nextId(this.host.cx.tables.ids),
        kind: "member",
        object: this.host.partIdent(taken, at),
        name: "shift",
        optional: false,
        start: at.start,
        end: at.end,
      },
      args: [],
      typeArgs: [],
      optional: false,
      start: at.start,
      end: at.end,
    };
  }

  // The indexes along a path that aren't numbers written in place, each run once into a variable
  // of its own, in the order the path reads them.
  private hoistIndexes(
    this: Mut<this>,
    e: Ref<Expr>,
    indexes: Mut<Map<usize, string>>,
    hoisted: Mut<Stmt[]>,
  ): void {
    if (e.kind === "index" && e.index.kind !== "int") {
      const name = `index ${e.index.start}`;
      indexes.set(e.id, name);
      const at = { start: e.index.start, end: e.index.end };
      // An index into an array or a string is a `usize`, which gives a literal sum its type.
      const usize: TypeNode = {
        id: nextId(this.host.cx.tables.ids),
        kind: "ref",
        name: "usize",
        args: [],
        ...at,
      };
      hoisted.unshift({
        id: nextId(this.host.cx.tables.ids),
        kind: "let",
        keyword: "const",
        declarations: [
          {
            id: nextId(this.host.cx.tables.ids),
            target: {
              id: nextId(this.host.cx.tables.ids),
              kind: "ident",
              name,
              ...at,
            },
            type: usize,
            init: cloneExpr(e.index),
            ...at,
          },
        ],
        ...at,
      });
    }
    if (e.kind === "member" || e.kind === "index")
      this.hoistIndexes(e.object, indexes, hoisted);
  }

  // A part of a destructured value: its target, with a default taken when the part is null.
  private addPart(
    this: Mut<this>,
    parts: Mut<[Pattern, Expr, Type][]>,
    target: Ref<Pattern>,
    read: Expr,
    t: Type,
  ): void {
    if (target.kind !== "default") {
      parts.push([clonePattern(target), read, t]);
      return;
    }
    const u = recOf(this.host.cx.tables.typing, t);
    const empty =
      t === "null" || (u?.kind === "union" && u.members.includes("null"));
    if (!empty) {
      this.host.cx.tables.droppedDefaults.add(target.id);
      parts.push([clonePattern(target.target), read, t]);
      return;
    }
    this.host.cx.tables.droppedDefaults.delete(target.id);
    const or: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "binary",
      op: "??",
      left: read,
      right: cloneExpr(target.value),
      start: target.start,
      end: target.end,
    };
    // The null a part of an assignment is read with isn't one the program wrote.
    if (target.target.kind === "ident" && target.target.name.startsWith(PART))
      this.host.cx.tables.unusedDefaults.add(cloneExpr(or));
    parts.push([clonePattern(target.target), or, t]);
  }

  // Where a destructured part is read from: the place itself, read again at `at`, or the
  // variable named for the pattern.
  private partFrom(
    this: Mut<this>,
    init: Ref<Expr> | undefined,
    indexes: Ref<Map<usize, string>>,
    held: string,
    at: Ref<Span>,
  ): Expr {
    if (init === undefined)
      return {
        id: nextId(this.host.cx.tables.ids),
        kind: "ident",
        name: held,
        start: at.start,
        end: at.end,
      };
    return this.placeCopy(init, indexes, at);
  }

  private placeCopy(
    this: Mut<this>,
    e: Ref<Expr>,
    indexes: Ref<Map<usize, string>>,
    at: Ref<Span>,
  ): Expr {
    if (e.kind === "member") {
      const object = this.placeCopy(e.object, indexes, at);
      return {
        ...e,
        id: nextId(this.host.cx.tables.ids),
        object,
        start: at.start,
        end: at.end,
      };
    }
    if (e.kind === "index") {
      const object = this.placeCopy(e.object, indexes, at);
      const name = indexes.get(e.id);
      const index: Expr =
        name !== undefined
          ? {
              id: nextId(this.host.cx.tables.ids),
              kind: "ident",
              name,
              start: e.index.start,
              end: e.index.end,
            }
          : withIdExpr(cloneExpr(e.index), nextId(this.host.cx.tables.ids), 0);
      return {
        ...e,
        id: nextId(this.host.cx.tables.ids),
        object,
        index,
        start: at.start,
        end: at.end,
      };
    }
    return withIdExpr(cloneExpr(e), nextId(this.host.cx.tables.ids), 0, [
      at.start,
      at.end,
    ]);
  }

  // `for (const [k, v] of pairs)` and `for (const { x, y } of points)`: the element goes to a
  // variable named for the pattern, and each name becomes a `const` of its part at the top of
  // the body. A part of a borrowed element is borrowed, or copied when it copies.
  // `for (const x of t)` over a tuple reads each position in turn, as a counted loop over its
  // length choosing `t[0]`, `t[1]` and so on: each element is a copy when they all copy, typed
  // as their union, or lent when they share one type that doesn't. A union of references to
  // different types can't be held, so those are refused.
  /** @throws {CompileError} */
  tupleLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    tuple: ObjectType,
  ): Stmt {
    const rest = this.host.cx.tables.typing.rec(tuple).rest;
    const fixed = this.host.cx.tables.typing.elementsOf(tuple);
    let whole: Type[] = [...fixed];
    if (rest !== undefined) whole.push(rest);
    const parts = this.partsRead(s.right, tuple, whole);
    if (this.host.cx.tables.typing.tailOf(tuple).length > 0)
      throw unsupported("unsupported.forOfOverTupleTail", s.right);
    if (parts.length === 0)
      throw catalogued(
        "E0119",
        "destructuring.emptyTupleLoop",
        [],
        s.right.start,
        s.right.end,
      );
    const element = parts.every((p) => this.host.cx.tables.typing.isCopy(p))
      ? this.host.cx.tables.typing.unionType(parts)
      : parts.every((p) => p === parts[0])
        ? this.host.cx.tables.typing.refType(parts[0]!, false)
        : undefined;
    if (element === undefined)
      throw unsupported("unsupported.forLoopsOverTupleWhoseElements", s.right);
    const at = { start: s.right.start, end: s.right.end };
    // JavaScript's loop keeps the tuple it started with, and this one reads the variable on each
    // pass, so a body giving the variable a new tuple is refused rather than read differently.
    const peeked = this.host.cx.tables.rewrites.getExpr(s.right.id);
    const root: Ref<Expr> = peeked !== undefined ? peeked : s.right;
    if (root.kind === "ident" && assignsOwn(s.body, root.name))
      throw catalogued(
        "E0203",
        "destructuring.tupleLoopAssigned",
        [root.name],
        at.start,
        at.end,
      );
    // Each element reads the tuple again, so it has to be a place, not a value made for the loop.
    if (this.tuplePlace(s.right) === undefined)
      throw catalogued(
        "E0212",
        "destructuring.tupleLoopUnnamed",
        [],
        at.start,
        at.end,
      );
    // Snapshot the tuple once before the loop when it is an owned temporary (e.g. a call result
    // or literal), so it is evaluated once instead of on every iteration.
    const instId = this.host.held().id;
    const snapshot = loopOwns(this.host.cx.tables, instId, s.right);
    const snapName = snapshot ? this.freshPart() : "";
    const snapType = snapshot ? this.tuplePreset(tuple, at) : undefined;
    const source: Expr = snapshot
      ? {
          id: nextId(this.host.cx.tables.ids),
          kind: "ident",
          name: snapName,
          ...at,
        }
      : cloneExpr(s.right);
    let chosen: Expr =
      rest === undefined
        ? this.tupleMember(source, String(fixed.length - 1), at)
        : {
            id: nextId(this.host.cx.tables.ids),
            kind: "index",
            object: this.tupleMember(source, "...", at),
            index: {
              id: nextId(this.host.cx.tables.ids),
              kind: "binary",
              op: "-",
              left: this.tupleCounter(at),
              right: this.tupleInt(fixed.length, at),
              ...at,
            },
            optional: false,
            ...at,
          };
    for (
      let i =
        rest === undefined
          ? (fixed.length as i64) - 2
          : (fixed.length as i64) - 1;
      i >= 0;
      i--
    ) {
      const n = i as usize;
      const cond: Expr = {
        id: nextId(this.host.cx.tables.ids),
        kind: "binary",
        op: "===",
        left: this.tupleCounter(at),
        right: this.tupleInt(n, at),
        ...at,
      };
      const then = this.tupleMember(source, String(n), at);
      chosen = {
        id: nextId(this.host.cx.tables.ids),
        kind: "conditional",
        cond,
        then,
        else: chosen,
        ...at,
      };
    }
    const left = loopLet(s.left);
    const d: Ref<Declarator> = left.declarations[0]!;
    const elementType = this.tuplePreset(element, at);
    const each: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "let",
      keyword: left.keyword,
      declarations: [
        {
          ...d,
          id: nextId(this.host.cx.tables.ids),
          type: elementType,
          init: chosen,
        },
      ],
      start: left.start,
      end: left.end,
    };
    const position = this.tuplePreset("usize", at);
    const init: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "let",
      keyword: "let",
      declarations: [
        {
          id: nextId(this.host.cx.tables.ids),
          target: {
            id: nextId(this.host.cx.tables.ids),
            kind: "ident",
            name: "tuple position",
            ...at,
          },
          type: position,
          init: this.tupleInt(0, at),
          ...at,
        },
      ],
      ...at,
    };
    const test: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "binary",
      op: "<",
      left: this.tupleCounter(at),
      right: this.tupleMember(source, "length", at),
      ...at,
    };
    const update: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "update",
      op: "++",
      prefix: false,
      operand: this.tupleCounter(at),
      ...at,
    };
    const body: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "block",
      body: s.body.slice(),
      start: s.body.length > 0 ? s.body[0]!.start : s.end,
      end: s.end,
    };
    if (!snapshot)
      return this.host.cx.tables.rewrites.replaceStmt(s, {
        id: 0,
        kind: "for",
        init,
        test,
        update,
        body: [each, body],
        start: s.start,
        end: s.end,
      });
    const loopStmt: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "for",
      init,
      test,
      update,
      body: [each, body],
      start: s.start,
      end: s.end,
    };
    for (let i: usize = 0; i < this.host.state.targets.length; i++) {
      if (this.host.state.targets[i]!.loop?.id === s.id)
        this.host.state.targets[i]!.loop = standIn(loopStmt);
    }
    const snapDecl: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "let",
      keyword: "const",
      declarations: [
        {
          id: nextId(this.host.cx.tables.ids),
          target: {
            id: nextId(this.host.cx.tables.ids),
            kind: "ident",
            name: snapName,
            ...at,
          },
          type: snapType,
          init: cloneExpr(s.right),
          ...at,
        },
      ],
      ...at,
    };
    return this.host.cx.tables.rewrites.replaceStmt(s, {
      id: 0,
      kind: "block",
      body: [snapDecl, loopStmt],
      start: s.start,
      end: s.end,
    });
  }

  // A fresh path to the place a tuple loop reads, or nothing when it isn't one.
  private tuplePlace(this: Mut<this>, given: Ref<Expr>): Expr | undefined {
    const peeked = this.host.cx.tables.rewrites.getExpr(given.id);
    const x: Ref<Expr> = peeked !== undefined ? peeked : given;
    if (x.kind === "ident")
      return {
        id: nextId(this.host.cx.tables.ids),
        kind: "ident",
        name: x.name,
        start: x.start,
        end: x.end,
      };
    if (x.kind === "this")
      return {
        id: nextId(this.host.cx.tables.ids),
        kind: "this",
        start: x.start,
        end: x.end,
      };
    if (x.kind !== "member" || x.optional || this.host.calls().has(x))
      return undefined;
    const object = this.tuplePlace(x.object);
    if (object === undefined) return undefined;
    return {
      id: nextId(this.host.cx.tables.ids),
      kind: "member",
      object,
      name: x.name,
      optional: false,
      start: x.start,
      end: x.end,
    };
  }

  private tupleMember(
    this: Mut<this>,
    right: Ref<Expr>,
    name: string,
    at: Ref<Span>,
  ): Expr {
    const object = this.tuplePlace(right)!;
    return {
      id: nextId(this.host.cx.tables.ids),
      kind: "member",
      object,
      name,
      optional: false,
      start: at.start,
      end: at.end,
    };
  }

  private tupleCounter(this: Mut<this>, at: Ref<Span>): Expr {
    return {
      id: nextId(this.host.cx.tables.ids),
      kind: "ident",
      name: "tuple position",
      start: at.start,
      end: at.end,
    };
  }

  private tupleInt(this: Mut<this>, n: usize, at: Ref<Span>): Expr {
    return {
      id: nextId(this.host.cx.tables.ids),
      kind: "int",
      value: BigInt(n),
      start: at.start,
      end: at.end,
    };
  }

  private tuplePreset(this: Mut<this>, t: Type, at: Ref<Span>): TypeNode {
    const name = this.host.cx.tables.typing.show(t);
    const made: TypeNode = {
      id: nextId(this.host.cx.tables.ids),
      kind: "ref",
      name,
      args: [],
      start: at.start,
      end: at.end,
    };
    this.host.cx.tables.presetTypes.set(cloneTypeNode(made), t);
    return made;
  }

  /** @throws {CompileError} */
  loopPattern(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    d: Ref<Declarator>,
    pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
  ): Stmt {
    const rows = this.rowsApart(s, pattern);
    if (rows !== undefined) {
      const { target, right } = rows;
      if (target.kind === "array" || target.kind === "object")
        return this.loopParts({ ...s, right }, d, target);
    }
    return this.loopParts(s, d, pattern);
  }

  // `for (const [a, b] of [[x, y], [z, w]])`: the literals written in place are tuples of one
  // type, when the pattern takes them all apart alike.
  private rowsApart(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    pattern: Ref<Pattern>,
  ): { target: Pattern; right: Expr } | undefined {
    if (s.kind !== "forOf" || s.right.kind !== "array") return undefined;
    let right = arrayExprOf(s.right.id, {
      start: s.right.start,
      end: s.right.end,
    });
    let made: TakenApart[] = [];
    for (const x of s.right.elements) {
      if (x === undefined || x.kind !== "array") return undefined;
      const apart = this.takenApart(pattern, x);
      if (
        apart.shape === "" ||
        (made.length > 0 && made[0]!.shape !== apart.shape)
      )
        return undefined;
      right.elements.push(cloneExpr(apart.value));
      made.push(apart);
    }
    if (made.length === 0) return undefined;
    for (const apart of made) this.pairsMarked(apart);
    this.host.cx.tables.pairLists.addId(right.id);
    return { target: made.shift()!.target, right };
  }

  /** @throws {CompileError} */
  private loopParts(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    d: Ref<Declarator>,
    pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
  ): Stmt {
    if (!namesOnly(pattern)) return this.loopDestructure(s, d, pattern);
    // Each name the pattern binds, and how its part is read from the element: by position, or
    // by key.
    let parts: {
      id: usize;
      name: string;
      at: Span;
      index: usize | undefined;
      key: string;
      read: Span;
    }[] = [];
    if (pattern.kind === "array") {
      let i: usize = 0;
      for (const p of pattern.elements) {
        const at = i;
        i++;
        if (p === undefined) continue;
        if (p.kind !== "ident")
          throw unsupported(
            p.kind === "default"
              ? "unsupported.defaultsInDestructuringPatterns"
              : "unsupported.nestedDestructuringPatterns",
            p,
          );
        parts.push({
          id: p.id,
          name: p.name,
          at: { start: p.start, end: p.end },
          index: at,
          key: "",
          read: { start: p.start, end: p.end },
        });
      }
    } else {
      for (const p of pattern.props) {
        const key =
          typeof p.key === "string" ? p.key : this.exprs().knownKey(p.key);
        const v: Ref<Pattern> = p.value;
        if (v.kind !== "ident")
          throw unsupported(
            v.kind === "default"
              ? "unsupported.defaultsInDestructuringPatterns"
              : "unsupported.nestedDestructuringPatterns",
            v,
          );
        parts.push({
          id: v.id,
          name: v.name,
          at: { start: v.start, end: v.end },
          index: undefined,
          key,
          read: { start: p.start, end: p.end },
        });
      }
    }
    let shown: string[] = [];
    if (pattern.kind === "array")
      for (const p of pattern.elements)
        shown.push(p !== undefined && p.kind === "ident" ? p.name : "");
    else for (const p of parts) shown.push(p.name);
    const held =
      pattern.kind === "array"
        ? `[${shown.join(", ")}]`
        : `{ ${shown.join(", ")} }`;
    const left = loopLet(s.left);
    let lets: Stmt[] = [];
    for (const p of parts) {
      const at = { start: p.at.start, end: p.at.end };
      const whole: Expr = {
        id: nextId(this.host.cx.tables.ids),
        kind: "ident",
        name: held,
        ...at,
      };
      const init: Expr =
        p.index !== undefined
          ? {
              id: nextId(this.host.cx.tables.ids),
              kind: "index",
              object: whole,
              index: {
                id: nextId(this.host.cx.tables.ids),
                kind: "int",
                value: BigInt(p.index),
                ...at,
              },
              optional: false,
              ...at,
            }
          : {
              id: nextId(this.host.cx.tables.ids),
              kind: "member",
              object: whole,
              name: p.key,
              optional: false,
              start: p.read.start,
              end: p.read.end,
            };
      const declarator: Declarator = {
        id: nextId(this.host.cx.tables.ids),
        target: { id: p.id, kind: "ident", name: p.name, ...at },
        type: undefined,
        init,
        ...at,
      };
      this.host.cx.tables.loopParts.add({ ...declarator });
      lets.push(
        letOf(nextId(this.host.cx.tables.ids), left.keyword, declarator, at),
      );
    }
    const target: Declarator = this.host.cx.tables.rewrites.replaceDeclarator(
      d,
      {
        ...d,
        target: {
          id: nextId(this.host.cx.tables.ids),
          kind: "ident",
          name: held,
          start: pattern.start,
          end: pattern.end,
        },
      },
    );
    // The loop's own body is a block inside the parts' scope, so it may declare their names.
    const body: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "block",
      body: s.body.slice(),
      start: s.body.length > 0 ? s.body[0]!.start : s.end,
      end: s.end,
    };
    lets.push(body);
    const declared = this.host.cx.tables.rewrites.replaceStmt(left, {
      ...left,
      declarations: [target],
    }) as Extract<Stmt, { kind: "let" }>;
    return this.host.cx.tables.rewrites.replaceStmt(s, {
      ...s,
      left: declared,
      body: lets,
    });
  }

  // A loop pattern with a rest, a default or a nested pattern: the element goes to a variable
  // named for the pattern, destructured at the top of the body as a declaration of it is.
  /** @throws {CompileError} */
  private loopDestructure(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    d: Ref<Declarator>,
    pattern: Ref<Extract<Pattern, { kind: "array" | "object" }>>,
  ): Stmt {
    const held = patternText(pattern);
    const at = { start: pattern.start, end: pattern.end };
    const left = loopLet(s.left);
    const whole: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "ident",
      name: held,
      ...at,
    };
    const parts: Declarator = {
      id: nextId(this.host.cx.tables.ids),
      target: clonePattern(pattern),
      type: undefined,
      init: whole,
      ...at,
    };
    const target: Declarator = this.host.cx.tables.rewrites.replaceDeclarator(
      d,
      {
        ...d,
        target: {
          id: nextId(this.host.cx.tables.ids),
          kind: "ident",
          name: held,
          ...at,
        },
      },
    );
    // The loop's own body is a block inside the parts' scope, so it may declare their names.
    const body: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "block",
      body: s.body.slice(),
      start: s.body.length > 0 ? s.body[0]!.start : s.end,
      end: s.end,
    };
    const declared = this.host.cx.tables.rewrites.replaceStmt(left, {
      ...left,
      declarations: [target],
    }) as Extract<Stmt, { kind: "let" }>;
    return this.host.cx.tables.rewrites.replaceStmt(s, {
      ...s,
      left: declared,
      body: [
        letOf(nextId(this.host.cx.tables.ids), left.keyword, parts, at),
        body,
      ],
    });
  }

  // A name a loop's pattern binds: its part of the element, borrowed when the element is.
  /** @throws {CompileError} */
  loopPart(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "let" }>>,
    d: Ref<Declarator>,
  ): undefined {
    const init: Ref<Expr> = d.init!;
    const object: Ref<Expr> =
      init.kind === "index" || init.kind === "member" ? init.object : init;
    const whole = this.exprs().value(object);
    const element = isRefType(this.host.cx.tables.typing, whole)
      ? this.host.cx.tables.typing.rec(whole).to
      : whole;
    // An array's elements copy out of it, or are lent when it is borrowed; one it owns would be
    // left with a hole.
    const array = recOf(this.host.cx.tables.typing, element);
    if (
      init.kind === "index" &&
      array?.kind === "array" &&
      !isRefType(this.host.cx.tables.typing, whole) &&
      !this.host.cx.tables.typing.isCopy(array.element)
    )
      throw new CompileError(
        "E0202",
        `a loop's array pattern reads each element as 'row[i]', and a '${this.host.cx.tables.typing.show(array.element)}' would be moved out of an array the loop owns, leaving a hole; loop over a variable holding the arrays, which lends each one`,
        d.start,
        d.end,
      );
    if (
      init.kind === "index" &&
      !this.host.cx.tables.typing.isTuple(element) &&
      array?.kind !== "array"
    )
      throw catalogued(
        "E0801",
        "destructuring.onlyTuples",
        [this.host.cx.tables.typing.show(element)],
        d.start,
        d.end,
      );
    const type = this.exprs().value(init);
    const name = (d.target as Extract<Pattern, { kind: "ident" }>).name;
    // A `let` part may change, or be pointed elsewhere when it is borrowed, as a `let` loop
    // variable may.
    if (
      isRefType(this.host.cx.tables.typing, whole) &&
      !this.host.cx.tables.typing.isCopy(type)
    ) {
      const lent = this.host.cx.tables.typing.refType(type, false);
      this.exprs().coerce(init, type, lent, "");
      this.host.declare(
        name,
        lent,
        s.keyword === "let",
        false,
        { ...s },
        undefined,
        undefined,
      );
    } else
      this.host.declare(
        name,
        type,
        s.keyword === "let",
        false,
        { ...s },
        undefined,
        undefined,
      );
    return undefined;
  }

  // A whole value written through a narrowed `Mut` may be another member, so from here to the
  // end of each narrowing scope it is read as declared. A loop inside such a scope could come
  // back to reads already checked as narrowed.
  /** @throws {CompileError} */
  rewritten(this: Mut<this>, lId: LocalId, at: Ref<Expr>): void {
    const outside = this.host.outsideOf(lId);
    const l = { ...this.host.cx.tables.arenas.localOf(lId) };
    if (
      outside !== undefined &&
      outside !== "this" &&
      this.host.state.outer !== undefined &&
      this.host.outerNarrowed(outside) !== undefined
    ) {
      throw catalogued(
        "E0109",
        "destructuring.narrowedInClosure",
        [l.name],
        at.start,
        at.end,
      );
    }
    const from = this.host.state.facts.findIndex((f) =>
      f.has(bindingKey(l.localId)),
    );
    if (from < 0) return;
    // Inside a larger expression, a condition could still prove the member it had.
    if (at.id !== this.host.state.whole) {
      throw catalogued(
        "E0109",
        "destructuring.narrowedInExpression",
        [l.name],
        at.start,
        at.end,
      );
    }
    this.host.state.changed.push(l.localId);
    if (
      this.host.state.targets.some(
        (t) => t.kind === "loop" && (t.facts! as i64) > from,
      )
    ) {
      throw catalogued(
        "E0109",
        "destructuring.narrowedInLoop",
        [l.name],
        at.start,
        at.end,
      );
    }
    for (let i = from as usize; i < this.host.state.facts.length; i++) {
      // Facts maps may be shared, so a change makes a new one.
      let copy: Facts = new Map();
      for (const [k, t] of this.host.state.facts[i]!) copy.set(k, t);
      copy.set(bindingKey(l.localId), l.type);
      this.host.state.facts[i] = copy;
    }
  }

  // What holds after branches for the bindings they write: each one's types at the ends of the
  // branches that reach their end, joined. A binding a branch leaves alone has there what the
  // branch's condition proved, or what held before.
  joined(
    this: Mut<this>,
    after: Facts | undefined,
    entry: Ref<Facts[]>,
    branches: Ref<[boolean, Facts, Facts][]>,
  ): Facts | undefined {
    const wrote = new Set(
      branches
        .filter(([leaves]) => !leaves)
        .flatMap(([, ends]) => [...ends.keys()]),
    );
    if (wrote.size === 0) return after;
    let out: Facts = new Map();
    if (after !== undefined)
      for (const [l, t] of after)
        if (![...wrote].some((w) => covers(w, l))) out.set(l, t);
    for (const id of wrote) {
      if (isPath(id)) continue;
      const declared = this.host.cx.tables.arenas.localOf(keyId(id)).type;
      const types = branches
        .filter(([leaves]) => !leaves)
        .map(
          ([, ends, proved]) =>
            ends.get(id) ?? proved.get(id) ?? factIn(entry, id) ?? declared,
        );
      if (types.length === 0) continue;
      const t = this.host.cx.tables.typing.unionType(types);
      if (t === declared) continue;
      out.set(id, t);
      // Each end's type stays with the calls that told of it.
      for (const [leaves, ends, proved] of branches) {
        if (leaves) continue;
        if (ends.has(id)) addTold(out, id, ends);
        else {
          for (const f of entry) addTold(out, id, f);
          addTold(out, id, proved);
        }
      }
    }
    return out;
  }

  // A variable given a whole value holds one of its declared members the value can be.
  settles(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): Facts | undefined {
    const now = this.host.cx.tables.rewrites.rewritten(e.target);
    const target: Ref<Expr> = now !== undefined ? now : e.target;
    const id =
      target.kind === "ident" ? this.host.locals().get(target) : undefined;
    const given = this.host.types().get(e.value);
    if (id === undefined || given === undefined) return undefined;
    const lType = this.host.cx.tables.arenas.localOf(id).type;
    const declared = recOf(this.host.cx.tables.typing, lType);
    if (
      declared?.kind !== "union" ||
      this.host.cx.tables.typing.holdsRef(lType) ||
      !this.host.narrowableId(id)
    )
      return undefined;
    const l = { localId: id, type: lType };
    const r = recOf(this.host.cx.tables.typing, given);
    const parts = r?.kind === "union" ? r.members : [given];
    if (e.op === "??=") {
      if (parts.some((p) => p === "null")) return undefined;
      const kept = declared.members.filter((m) => m !== "null");
      if (kept.length === 0 || kept.length === declared.members.length)
        return undefined;
      const t = this.host.cx.tables.typing.unionType(kept);
      if (t === l.type) return undefined;
      let out: Facts = new Map();
      out.set(bindingKey(l.localId), t);
      return out;
    }
    const kept = declared.members.filter((m) =>
      parts.some((p) => this.host.cx.tables.typing.fits(p, m)),
    );
    if (
      parts.some(
        (p) => !kept.some((m) => this.host.cx.tables.typing.fits(p, m)),
      )
    )
      return undefined;
    const t = this.host.cx.tables.typing.unionType(kept);
    if (t === l.type) return undefined;
    let out: Facts = new Map();
    out.set(bindingKey(l.localId), t);
    return out;
  }
}

// The fields every one of these object, class or interface types has, which a destructuring
// typo may have meant.
function sharedFields(typing: Ref<Typing>, members: Ref<Type[]>): string[] {
  let out: string[] = [];
  if (members.length === 0) return out;
  const first = members[0]!;
  if (typeof first === "string") return out;
  for (const f of typing.fieldsOf(first)) {
    if (
      members.every(
        (m) =>
          typeof m !== "string" &&
          typing.field(m as ClassType | ObjectType, f.name) !== undefined,
      )
    )
      out.push(f.name);
  }
  return out;
}

// Each step of each path in an expression, but for those in a function or a class it makes.
function pathsIn(e: Ref<Expr>): Expr[] {
  let out: Expr[] = [];
  walkWhile({ of: "expr", node: e }, (n) => {
    if (n.of !== "expr") return true;
    const kind = n.node.kind;
    if (kind === "member" || kind === "index") out.push(cloneExpr(n.node));
    return kind !== "arrow" && kind !== "function" && kind !== "class";
  });
  return out;
}

// The expressions that make the value they give.
const MAKES = new Set<string>(["array", "object", "template", "call", "new"]);

// What a read before a pause needs done to it, as `lentAcross` says. `uncopied` is given for a
// variable the pause assigns, naming what it holds should that have no copy.
type Uncopied = "reference" | "value";
type Settled = { lends: Expr[]; copied: boolean; uncopied?: Uncopied };

// How far what an expression reads is from being its function's alone: `shared` with others that may
// change it at any time, or `borrowed`.
type Reach = "none" | "borrowed" | "shared";

// What a path of fields, elements, `!`s and wrappers reads from, or the expression itself.
function belowOf(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "nonNull") return e.expr;
  return e.kind === "as" || e.kind === "satisfies" ? innerOf(e) : partOf(e);
}

function choice(e: Ref<Expr>): boolean {
  return (
    e.kind === "conditional" ||
    e.kind === "binary" ||
    e.kind === "unary" ||
    e.kind === "match"
  );
}

// Each variable, and path from one, an expression reads.
function placesIn(e: Ref<Expr>): Expr[] {
  let out: Expr[] = [];
  placesOf({ of: "expr", node: e }, out);
  return out;
}

function placesOf(n: AnyNode, out: Mut<Expr[]>): void {
  if (n.of === "objectProp" && n.node.kind === "shorthand") {
    const p = n.node;
    out.push({
      id: p.id,
      kind: "ident",
      name: p.name,
      start: p.start,
      end: p.end,
    });
    return;
  }
  if (n.of === "expr") {
    const root = rootOf(n.node);
    if (root.kind === "ident" || root.kind === "this") {
      out.push(cloneExpr(n.node));
      indexesOf(n.node, out);
      return;
    }
  }
  forEachChild(n, (c) => placesOf(c, out));
}

function indexesOf(path: Ref<Expr>, out: Mut<Expr[]>): void {
  if (path.kind === "index") placesOf({ of: "expr", node: path.index }, out);
  const below = belowOf(path);
  if (below.id !== path.id) indexesOf(below, out);
}

function rootOf(e: Ref<Expr>): Ref<Expr> {
  const below = belowOf(e);
  return below.id === e.id ? e : rootOf(below);
}

// Whether a value is a number, a string or the like, which copying costs next to nothing.
function cheap(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return t !== "void";
  const r = typing.recRef(t);
  if (r.kind === "union") return r.members.every((m) => cheap(typing, m));
  return r.kind === "literal" || r.kind === "pattern";
}

function declares(s: Ref<Stmt>, name: string): boolean {
  return nameOf(s) === name;
}

// The variable a statement declares, or nothing.
function nameOf(s: Ref<Stmt>): string {
  if (s.kind !== "let") return "";
  const target: Ref<Pattern> = s.declarations[0]!.target;
  return target.kind === "ident" ? target.name : "";
}

function rootExprId(e: Ref<Expr>): usize {
  if (e.kind === "member") return rootExprId(e.object);
  if (e.kind === "index") return rootExprId(e.object);
  if (e.kind === "nonNull") return rootExprId(e.expr);
  if (e.kind === "as") return rootExprId(e.expr);
  if (e.kind === "satisfies") return rootExprId(e.expr);
  return e.id;
}

// Whether any statement in `code` assigns the field `field` on a target rooted at `rootName`.
function assignsField(
  code: Ref<Stmt[]>,
  rootName: string,
  field: string,
): boolean {
  let found = false;
  walk({ of: "stmts", node: code }, (n) => {
    if (found || n.of !== "expr" || n.node.kind !== "assign") return;
    if (n.node.target.kind !== "member" || n.node.target.name !== field) return;
    const root = rootOf(n.node.target);
    const name =
      root.kind === "ident" ? root.name : root.kind === "this" ? "this" : "";
    if (name === rootName) found = true;
  });
  return found;
}
