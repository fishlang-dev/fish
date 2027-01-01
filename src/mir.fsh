// In-memory MIR: `irread`'s type table, symbol table, function records and global records held in
// memory, printed as LLVM IR text for clang and handed directly to `arm64`/`macho` without
// re-parsing IR text during native builds.
import {
  B_ADD,
  B_AND,
  B_ASHR,
  B_FADD,
  B_FDIV,
  B_FMUL,
  B_FREM,
  B_FSUB,
  B_LSHR,
  B_MUL,
  B_OR,
  B_SDIV,
  B_SHL,
  B_SREM,
  B_SUB,
  B_UDIV,
  B_UREM,
  B_XOR,
  C_BITCAST,
  C_FPEXT,
  C_FPTOSI,
  C_FPTOUI,
  C_FPTRUNC,
  C_SEXT,
  C_SITOFP,
  C_TRUNC,
  C_UITOFP,
  C_ZEXT,
  Data,
  F_FALSE,
  F_OEQ,
  F_OGE,
  F_OGT,
  F_OLE,
  F_OLT,
  F_ONE,
  F_ORD,
  F_TRUE,
  F_UEQ,
  F_UGE,
  F_UGT,
  F_ULE,
  F_ULT,
  F_UNE,
  F_UNO,
  Func,
  type Global,
  I_ALLOCA,
  I_BINARY,
  I_BR,
  I_CALL,
  I_CAST,
  I_CMPXCHG,
  I_CONDBR,
  I_EXTRACT,
  I_FCMP,
  I_FENCE,
  I_FNEG,
  I_GEP,
  I_ICMP,
  I_INSERT,
  I_INVOKE,
  I_LANDINGPAD,
  I_LOAD,
  I_PHI,
  I_RESUME,
  I_RET,
  I_RMW,
  I_SELECT,
  I_STORE,
  I_SWITCH,
  I_UNREACHABLE,
  Ir,
  K_ARRAY,
  K_DOUBLE,
  K_FLOAT,
  K_INT,
  K_LABEL,
  K_PTR,
  K_STRUCT,
  K_VOID,
  O_BLOB,
  O_INT,
  O_LABEL,
  O_LOCAL,
  O_SYM,
  O_ZERO,
  P_EQ,
  P_NE,
  P_SGE,
  P_SGT,
  P_SLE,
  P_SLT,
  P_UGE,
  P_UGT,
  P_ULE,
  P_ULT,
  R_ADD,
  R_AND,
  R_MAX,
  R_MIN,
  R_NAND,
  R_OR,
  R_SUB,
  R_UMAX,
  R_UMIN,
  R_XCHG,
  R_XOR,
  T_I1,
  T_I128,
  T_LABEL,
  T_PTR,
  T_VOID,
  V_ALLOCA,
  V_PARAM,
  V_PLAIN,
} from "./irread.fsh";
import { objectOfMir, tryObjectOfMir } from "./macho.fsh";

// One compilation unit's in-memory MIR: `Ir` types and symbols, `Func` records for every defined
// function, `Global` records for every global, and the lossless LLVM IR text for clang and the
// object cache. When a unit contains a form the native backend does not lower (such as inline
// assembly or `byval`), `supported` is false and `refusal` says why, so the unit goes to clang.
export class MirUnit {
  ir: Ir;
  funcs: Func[];
  globals: Global[];
  text: string;
  supported: boolean;
  refusal: string;

  constructor(
    ir: Ir,
    funcs: Func[],
    globals: Global[],
    text: string,
    supported: boolean,
    refusal: string,
  ) {
    this.ir = ir;
    this.funcs = funcs;
    this.globals = globals;
    this.text = text;
    this.supported = supported;
    this.refusal = refusal;
  }
}

// Builds a `MirUnit` in memory from one unit's LLVM IR text. Once `ir`, `funcs` and `globals` are
// populated, `ir.src` is cleared so the raw byte copy is not retained alongside the records.
export function buildMirUnit(text: string): MirUnit {
  let ir = new Ir(new TextEncoder().encode(text));
  ir.softRefuse = true;
  const lines = ir.scan();
  let funcs: Func[] = [];
  let globals: Global[] = [];
  if (ir.refusal === "") {
    for (const d of lines.defines) {
      ir.func(d);
      if (ir.refusal !== "") break;
      funcs.push(ir.f);
      ir.f = new Func();
    }
  }
  if (ir.refusal === "") {
    for (const line of lines.globals) {
      const g = ir.global(line);
      if (ir.refusal !== "") break;
      globals.push(g);
    }
  }
  const refusal = ir.refusal;
  ir.src = [];
  return new MirUnit(ir, funcs, globals, text, refusal === "", refusal);
}

// Builds a `MirUnit` from a module's emitted IR pieces.
export function buildMirModule(pieces: Ref<string[]>): MirUnit {
  return buildMirUnit(pieces.join("\n"));
}

// Lowers a `MirUnit` directly to a Mach-O object without re-parsing IR text.
export function objectOfMirUnit(unit: MirUnit): u8[] {
  return objectOfMir(unit.ir, unit.funcs, unit.globals);
}

// Lowers a `MirUnit` directly to a Mach-O object, reporting any refusal without exiting.
export function tryObjectOfMirUnit(
  unit: MirUnit,
): { ok: boolean; bytes: u8[]; refusal: string } {
  if (!unit.supported)
    return { ok: false, bytes: [], refusal: unit.refusal };
  return tryObjectOfMir(unit.ir, unit.funcs, unit.globals);
}

// Prints a `MirUnit` as LLVM IR text for clang. Units built from codegen/split carry their exact
// lossless text projection; programmatically built units are printed from their `Ir` records.
export function printMir(unit: Ref<MirUnit>): string {
  if (unit.text !== "") return unit.text;
  return printMirIr(unit.ir, unit.funcs, unit.globals);
}

// Programmatic in-memory builder for `Ir`, `Func` and `Global` records.
export class MirBuilder {
  ir: Ir;
  funcs: Func[] = [];
  globals: Global[] = [];
  private activeBlock: i64 = -1;

  constructor() {
    this.ir = new Ir([]);
    this.ir.softRefuse = true;
  }

  structType(this: Mut<this>, members: Ref<i64[]>, packed: boolean): i64 {
    return this.ir.layout(members, packed);
  }

  arrayType(this: Mut<this>, count: i64, elem: i64): i64 {
    const t = this.ir.newType(
      K_ARRAY,
      count * this.ir.tsize[elem as usize]!,
      this.ir.talign[elem as usize]!,
    );
    this.ir.tbits[t as usize] = count;
    this.ir.telem[t as usize] = elem;
    return t;
  }

  symbol(
    this: Mut<this>,
    name: string,
    defined: boolean,
    local: boolean,
    priv: boolean,
    weak: boolean,
    tls: boolean,
  ): i64 {
    const id = this.ir.symbolNamed(name);
    if (defined) this.ir.symDefined[id as usize] = true;
    if (local || priv) this.ir.symLocal[id as usize] = true;
    if (priv) this.ir.symPrivate[id as usize] = true;
    if (weak) this.ir.symWeak[id as usize] = true;
    if (tls) this.ir.symTls[id as usize] = true;
    return id;
  }

  addGlobal(
    this: Mut<this>,
    sym: i64,
    constant: boolean,
    bytes: u8[],
    align: i64,
    ctors = false,
  ): void {
    let data = new Data();
    data.bytes = bytes;
    this.ir.symDefined[sym as usize] = true;
    this.globals.push({ sym, constant, data, ctors, skip: false, align });
  }

  addGlobalData(
    this: Mut<this>,
    sym: i64,
    constant: boolean,
    data: Data,
    align: i64,
    ctors = false,
  ): void {
    this.ir.symDefined[sym as usize] = true;
    this.globals.push({ sym, constant, data, ctors, skip: false, align });
  }

  beginFunc(
    this: Mut<this>,
    sym: i64,
    returns: i64,
    returnsSigned = false,
  ): void {
    this.ir.f = new Func();
    this.ir.f.symbol = sym;
    this.ir.f.returns = returns;
    this.ir.f.returnsSigned = returnsSigned;
    this.ir.symDefined[sym as usize] = true;
    this.activeBlock = -1;
  }

  addParam(this: Mut<this>, ty: i64): i64 {
    const v = this.ir.f.vty.length as i64;
    this.ir.f.vty.push(ty);
    this.ir.f.vkind.push(V_PARAM);
    this.ir.f.params.push(v);
    return v;
  }

  addBlock(this: Mut<this>): i64 {
    const b = this.ir.f.bfirst.length as i64;
    this.ir.f.bfirst.push(-1);
    this.ir.f.bcount.push(0);
    return b;
  }

  beginBlock(this: Mut<this>, b: i64): void {
    this.activeBlock = b;
    this.ir.f.bfirst[b as usize] = this.ir.f.iop.length as i64;
    this.ir.f.bcount[b as usize] = 0;
  }

  private pushOp(this: Mut<this>, kind: i64, ty: i64, v: i64, x: i64): i64 {
    this.ir.f.ok.push(kind);
    this.ir.f.ot.push(ty);
    this.ir.f.ov.push(v);
    this.ir.f.ox.push(x);
    return (this.ir.f.ok.length - 1) as i64;
  }

  private emit(
    this: Mut<this>,
    op: i64,
    ty: i64,
    hasResult: boolean,
    aux: i64,
    aux2: i64,
    first: i64,
  ): i64 {
    let res: i64 = -1;
    if (hasResult) {
      res = this.ir.f.vty.length as i64;
      this.ir.f.vty.push(ty);
      this.ir.f.vkind.push(op === I_ALLOCA ? V_ALLOCA : V_PLAIN);
    }
    this.ir.f.iop.push(op);
    this.ir.f.ity.push(ty);
    this.ir.f.ires.push(res);
    this.ir.f.iaux.push(aux);
    this.ir.f.iaux2.push(aux2);
    this.ir.f.ifirst.push(first);
    this.ir.f.icount.push((this.ir.f.ok.length as i64) - first);
    if (this.activeBlock >= 0)
      this.ir.f.bcount[this.activeBlock as usize] =
        (this.ir.f.iop.length as i64) -
        this.ir.f.bfirst[this.activeBlock as usize]!;
    return res;
  }

  alloca(this: Mut<this>, ty: i64): i64 {
    const first = this.ir.f.ok.length as i64;
    return this.emit(I_ALLOCA, T_PTR, true, 0, ty, first);
  }

  loadLocal(this: Mut<this>, ty: i64, ptrVal: i64, atomic = false): i64 {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_LOCAL, T_PTR, ptrVal, 0);
    return this.emit(I_LOAD, ty, true, atomic ? 1 : 0, 0, first);
  }

  storeLocal(
    this: Mut<this>,
    ty: i64,
    val: i64,
    ptrVal: i64,
    atomic = false,
  ): void {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_LOCAL, ty, val, 0);
    this.pushOp(O_LOCAL, T_PTR, ptrVal, 0);
    this.emit(I_STORE, ty, false, atomic ? 1 : 0, 0, first);
  }

  binaryLocal(
    this: Mut<this>,
    bop: i64,
    ty: i64,
    lhs: i64,
    rhs: i64,
  ): i64 {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_LOCAL, ty, lhs, 0);
    this.pushOp(O_LOCAL, ty, rhs, 0);
    return this.emit(I_BINARY, ty, true, bop, 0, first);
  }

  binaryLocalInt(
    this: Mut<this>,
    bop: i64,
    ty: i64,
    lhs: i64,
    imm: i64,
  ): i64 {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_LOCAL, ty, lhs, 0);
    this.pushOp(imm === 0 ? O_ZERO : O_INT, ty, imm, 0);
    return this.emit(I_BINARY, ty, true, bop, 0, first);
  }

  icmpLocalInt(
    this: Mut<this>,
    pred: i64,
    ty: i64,
    lhs: i64,
    imm: i64,
  ): i64 {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_LOCAL, ty, lhs, 0);
    this.pushOp(imm === 0 ? O_ZERO : O_INT, ty, imm, 0);
    return this.emit(I_ICMP, T_I1, true, pred, 0, first);
  }

  castLocal(this: Mut<this>, cop: i64, fromTy: i64, src: i64, toTy: i64): i64 {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_LOCAL, fromTy, src, 0);
    return this.emit(I_CAST, toTy, true, cop, 0, first);
  }

  callDirect(
    this: Mut<this>,
    retTy: i64,
    calleeSym: i64,
    argTys: Ref<i64[]>,
    argLocals: Ref<i64[]>,
  ): i64 {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_SYM, T_PTR, calleeSym, 0);
    for (let i: usize = 0; i < argTys.length; i++)
      this.pushOp(O_LOCAL, argTys[i]!, argLocals[i]!, 0);
    return this.emit(I_CALL, retTy, retTy !== T_VOID, 0, -1, first);
  }

  br(this: Mut<this>, target: i64): void {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_LABEL, T_LABEL, target, 0);
    this.emit(I_BR, T_VOID, false, 0, 0, first);
  }

  condBr(this: Mut<this>, cond: i64, thenBlock: i64, elseBlock: i64): void {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_LOCAL, T_I1, cond, 0);
    this.pushOp(O_LABEL, T_LABEL, thenBlock, 0);
    this.pushOp(O_LABEL, T_LABEL, elseBlock, 0);
    this.emit(I_CONDBR, T_VOID, false, 0, 0, first);
  }

  retLocal(this: Mut<this>, ty: i64, val: i64): void {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(O_LOCAL, ty, val, 0);
    this.emit(I_RET, ty, false, 0, 0, first);
  }

  retInt(this: Mut<this>, ty: i64, val: i64): void {
    const first = this.ir.f.ok.length as i64;
    this.pushOp(val === 0 ? O_ZERO : O_INT, ty, val, 0);
    this.emit(I_RET, ty, false, 0, 0, first);
  }

  retVoid(this: Mut<this>): void {
    const first = this.ir.f.ok.length as i64;
    this.emit(I_RET, T_VOID, false, 0, 0, first);
  }

  unreachable(this: Mut<this>): void {
    const first = this.ir.f.ok.length as i64;
    this.emit(I_UNREACHABLE, T_VOID, false, 0, 0, first);
  }

  endFunc(this: Mut<this>): void {
    this.funcs.push(this.ir.f.clone());
    this.ir.f = new Func();
    this.activeBlock = -1;
  }

  finish(this: Mut<this>): MirUnit {
    const text = printMirIr(this.ir, this.funcs, this.globals);
    return new MirUnit(
      this.ir.clone(),
      this.funcs.clone(),
      this.globals.clone(),
      text,
      true,
      "",
    );
  }
}

// Prints valid LLVM IR text directly from `Ir`, `Func[]`, and `Global[]` records.
export function printMirIr(
  ir: Ref<Ir>,
  funcs: Ref<Func[]>,
  globals: Ref<Global[]>,
): string {
  let lines: string[] = [];
  for (const g of globals) {
    if (g.skip) continue;
    lines.push(printGlobal(ir, g));
  }
  for (const fn of funcs) lines.push(printFunc(ir, fn));
  lines.push("");
  return lines.join("\n");
}

function symQuoted(ir: Ref<Ir>, sym: i64): string {
  const raw = ir.symbolText(sym);
  if (/^[A-Za-z_.$][A-Za-z0-9_.$-]*$/.test(raw)) return `@${raw}`;
  let escaped = "";
  for (const b of ir.symName[sym as usize]!) {
    if (b >= 32 && b < 127 && b !== 34 && b !== 92)
      escaped += String.fromCharCode(b as u16);
    else escaped += `\\${hexByte(b)}`;
  }
  return `@"${escaped}"`;
}

function hexByte(b: u8): string {
  const digits = "0123456789ABCDEF";
  return `${digits[(b >> 4) as usize]!}${digits[(b & 15) as usize]!}`;
}

function hexU64(v: u64): string {
  const digits = "0123456789ABCDEF";
  let out = "";
  for (let shift: u64 = 60; ; shift -= 4) {
    out += digits[((v >> shift) & 15) as usize]!;
    if (shift === 0) break;
  }
  return out;
}

export function printType(ir: Ref<Ir>, t: i64): string {
  const k = ir.tk[t as usize]!;
  if (k === K_VOID) return "void";
  if (k === K_INT) return `i${ir.tbits[t as usize]!}`;
  if (k === K_FLOAT) return "float";
  if (k === K_DOUBLE) return "double";
  if (k === K_PTR) return "ptr";
  if (k === K_LABEL) return "label";
  if (k === K_ARRAY)
    return `[${ir.tbits[t as usize]!} x ${printType(ir, ir.telem[t as usize]!)}]`;
  if (k === K_STRUCT) {
    const first = ir.tfirst[t as usize]!;
    const count = ir.tcount[t as usize]!;
    if (count === 0) return "{}";
    let fields: string[] = [];
    for (let i: i64 = 0; i < count; i++)
      fields.push(printType(ir, ir.tfields[(first + i) as usize]!));
    return `{ ${fields.join(", ")} }`;
  }
  return "void";
}

function printGlobal(ir: Ref<Ir>, g: Ref<Global>): string {
  const s = g.sym as usize;
  let link = "";
  if (ir.symPrivate[s]!) link += "private ";
  else if (ir.symLocal[s]!) link += "internal ";
  if (ir.symWeak[s]!) link += "weak ";
  if (ir.symTls[s]!) link += "thread_local ";
  const kind = g.constant ? "constant" : "global";
  const n = g.data.bytes.length;
  let body: string;
  if (g.data.relOff.length === 0) {
    let chars = "";
    for (const b of g.data.bytes) {
      if (b >= 32 && b < 127 && b !== 34 && b !== 92)
        chars += String.fromCharCode(b as u16);
      else chars += `\\${hexByte(b)}`;
    }
    body = `[${n} x i8] c"${chars}"`;
  } else {
    let elemTys: string[] = [];
    let elemVals: string[] = [];
    let off: i64 = 0;
    let r: usize = 0;
    while (off < (n as i64)) {
      if (r < g.data.relOff.length && g.data.relOff[r]! === off) {
        elemTys.push("ptr");
        const sym = symQuoted(ir, g.data.relSym[r]!);
        const add = g.data.relAdd[r]!;
        elemVals.push(
          add === 0
            ? `ptr ${sym}`
            : `ptr getelementptr (i8, ptr ${sym}, i64 ${add})`,
        );
        off += 8;
        r++;
      } else {
        const end =
          r < g.data.relOff.length ? g.data.relOff[r]! : (n as i64);
        let chars = "";
        for (let i = off; i < end; i++) {
          const b = g.data.bytes[i as usize]!;
          if (b >= 32 && b < 127 && b !== 34 && b !== 92)
            chars += String.fromCharCode(b as u16);
          else chars += `\\${hexByte(b)}`;
        }
        const chunk = `[${end - off} x i8]`;
        elemTys.push(chunk);
        elemVals.push(`${chunk} c"${chars}"`);
        off = end;
      }
    }
    body = `<{ ${elemTys.join(", ")} }> <{ ${elemVals.join(", ")} }>`;
  }
  const align = g.align > 1 ? `, align ${g.align}` : "";
  return `${symQuoted(ir, g.sym)} = ${link}${kind} ${body}${align}`;
}

function printFunc(ir: Ref<Ir>, fn: Ref<Func>): string {
  const s = fn.symbol as usize;
  let link = "";
  if (ir.symPrivate[s]!) link += "private ";
  else if (ir.symLocal[s]!) link += "internal ";
  if (ir.symWeak[s]!) link += "weak ";
  const retAttr = fn.returnsSigned ? "signext " : "";
  let params: string[] = [];
  for (const p of fn.params)
    params.push(`${printType(ir, fn.vty[p as usize]!)} %v${p}`);
  const personality = fn.hasLandingPads
    ? " personality ptr @__gcc_personality_v0"
    : "";
  let lines: string[] = [
    `define ${link}${retAttr}${printType(ir, fn.returns)} ${symQuoted(ir, fn.symbol)}(${params.join(", ")})${personality} {`,
  ];
  let order: i64[] = [];
  for (let b: usize = 0; b < fn.bfirst.length; b++)
    if (fn.bfirst[b]! >= 0) order.push(b as i64);
  order.sort((a, b) => fn.bfirst[a as usize]! - fn.bfirst[b as usize]!);
  for (const b of order) {
    lines.push(`bb${b}:`);
    const first = fn.bfirst[b as usize]!;
    const count = fn.bcount[b as usize]!;
    for (let k: i64 = 0; k < count; k++)
      lines.push(`  ${printInst(ir, fn, first + k)}`);
  }
  lines.push("}");
  return lines.join("\n");
}

function printOperand(ir: Ref<Ir>, fn: Ref<Func>, o: i64): string {
  const k = fn.ok[o as usize]!;
  const t = fn.ot[o as usize]!;
  const v = fn.ov[o as usize]!;
  const x = fn.ox[o as usize]!;
  if (k === O_LOCAL) return `%v${v}`;
  if (k === O_LABEL) return `label %bb${v}`;
  if (k === O_ZERO) {
    const tk = ir.tk[t as usize]!;
    if (tk === K_PTR) return "null";
    if (tk === K_STRUCT || tk === K_ARRAY) return "zeroinitializer";
    if (tk === K_FLOAT || tk === K_DOUBLE) return "0.0";
    return "0";
  }
  if (k === O_SYM) {
    const sym = symQuoted(ir, v);
    return x === 0 ? sym : `getelementptr (i8, ptr ${sym}, i64 ${x})`;
  }
  if (k === O_INT) {
    if (t === T_I128) return `${v}`;
    const tk = ir.tk[t as usize]!;
    if (tk === K_FLOAT || tk === K_DOUBLE) return `0x${hexU64(v as u64)}`;
    return `${v}`;
  }
  if (k === O_BLOB) return "zeroinitializer";
  return "0";
}

function printTypedOp(ir: Ref<Ir>, fn: Ref<Func>, o: i64): string {
  const t = fn.ot[o as usize]!;
  return `${printType(ir, t)} ${printOperand(ir, fn, o)}`;
}

function printInst(ir: Ref<Ir>, fn: Ref<Func>, i: i64): string {
  const op = fn.iop[i as usize]!;
  const ty = fn.ity[i as usize]!;
  const res = fn.ires[i as usize]!;
  const aux = fn.iaux[i as usize]!;
  const aux2 = fn.iaux2[i as usize]!;
  const o0 = fn.ifirst[i as usize]!;
  const cnt = fn.icount[i as usize]!;
  const lhs = res >= 0 ? `%v${res} = ` : "";
  if (op === I_ALLOCA) return `${lhs}alloca ${printType(ir, aux2)}`;
  if (op === I_LOAD) {
    const atom = aux === 1 ? "atomic " : "";
    const ord = aux === 1 ? " seq_cst" : "";
    return `${lhs}load ${atom}${printType(ir, ty)}, ${printTypedOp(ir, fn, o0)}${ord}`;
  }
  if (op === I_STORE) {
    const atom = aux === 1 ? "atomic " : "";
    const ord = aux === 1 ? " seq_cst" : "";
    return `store ${atom}${printTypedOp(ir, fn, o0)}, ${printTypedOp(ir, fn, o0 + 1)}${ord}`;
  }
  if (op === I_GEP) {
    let parts: string[] = [printType(ir, aux2)];
    for (let k: i64 = 0; k < cnt; k++) parts.push(printTypedOp(ir, fn, o0 + k));
    return `${lhs}getelementptr ${parts.join(", ")}`;
  }
  if (op === I_EXTRACT) {
    let parts: string[] = [printTypedOp(ir, fn, o0)];
    for (let k: i64 = 1; k < cnt; k++) parts.push(`${fn.ov[(o0 + k) as usize]!}`);
    return `${lhs}extractvalue ${parts.join(", ")}`;
  }
  if (op === I_INSERT) {
    let parts: string[] = [
      printTypedOp(ir, fn, o0),
      printTypedOp(ir, fn, o0 + 1),
    ];
    for (let k: i64 = 2; k < cnt; k++) parts.push(`${fn.ov[(o0 + k) as usize]!}`);
    return `${lhs}insertvalue ${parts.join(", ")}`;
  }
  if (op === I_BINARY)
    return `${lhs}${binaryName(aux)} ${printType(ir, ty)} ${printOperand(ir, fn, o0)}, ${printOperand(ir, fn, o0 + 1)}`;
  if (op === I_ICMP)
    return `${lhs}icmp ${icmpName(aux)} ${printType(ir, fn.ot[o0 as usize]!)} ${printOperand(ir, fn, o0)}, ${printOperand(ir, fn, o0 + 1)}`;
  if (op === I_FCMP)
    return `${lhs}fcmp ${fcmpName(aux)} ${printType(ir, fn.ot[o0 as usize]!)} ${printOperand(ir, fn, o0)}, ${printOperand(ir, fn, o0 + 1)}`;
  if (op === I_CAST)
    return `${lhs}${castName(aux, fn.ot[o0 as usize]!, ty, ir)} ${printTypedOp(ir, fn, o0)} to ${printType(ir, ty)}`;
  if (op === I_SELECT)
    return `${lhs}select ${printTypedOp(ir, fn, o0)}, ${printTypedOp(ir, fn, o0 + 1)}, ${printTypedOp(ir, fn, o0 + 2)}`;
  if (op === I_PHI) {
    let pairs: string[] = [];
    for (let k: i64 = 0; k < cnt; k += 2)
      pairs.push(
        `[ ${printOperand(ir, fn, o0 + k)}, %bb${fn.ov[(o0 + k + 1) as usize]!} ]`,
      );
    return `${lhs}phi ${printType(ir, ty)} ${pairs.join(", ")}`;
  }
  if (op === I_CALL || op === I_INVOKE) {
    const tail = op === I_CALL && aux === 1 ? "musttail " : "";
    const verb = op === I_INVOKE ? "invoke" : "call";
    const argEnd = op === I_INVOKE ? cnt - 2 : cnt;
    let args: string[] = [];
    for (let k: i64 = 1; k < argEnd; k++) {
      const idx = o0 + k;
      const sext = fn.signedArgs.includes(idx) ? "signext " : "";
      args.push(
        `${printType(ir, fn.ot[idx as usize]!)} ${sext}${printOperand(ir, fn, idx)}`,
      );
    }
    const callee = printOperand(ir, fn, o0);
    const unwind =
      op === I_INVOKE
        ? ` to ${printOperand(ir, fn, o0 + cnt - 2)} unwind ${printOperand(ir, fn, o0 + cnt - 1)}`
        : "";
    return `${lhs}${tail}${verb} ${printType(ir, ty)} ${callee}(${args.join(", ")})${unwind}`;
  }
  if (op === I_BR) return `br ${printOperand(ir, fn, o0)}`;
  if (op === I_CONDBR)
    return `br ${printTypedOp(ir, fn, o0)}, ${printOperand(ir, fn, o0 + 1)}, ${printOperand(ir, fn, o0 + 2)}`;
  if (op === I_SWITCH) {
    let cases: string[] = [];
    for (let k: i64 = 2; k < cnt; k += 2)
      cases.push(
        `${printTypedOp(ir, fn, o0 + k)}, ${printOperand(ir, fn, o0 + k + 1)}`,
      );
    return `switch ${printTypedOp(ir, fn, o0)}, ${printOperand(ir, fn, o0 + 1)} [ ${cases.join(" ")} ]`;
  }
  if (op === I_RET)
    return cnt === 0 ? "ret void" : `ret ${printTypedOp(ir, fn, o0)}`;
  if (op === I_UNREACHABLE) return "unreachable";
  if (op === I_LANDINGPAD)
    return `${lhs}landingpad ${printType(ir, ty)} cleanup`;
  if (op === I_RESUME) return `resume ${printTypedOp(ir, fn, o0)}`;
  if (op === I_RMW)
    return `${lhs}atomicrmw ${rmwName(aux)} ${printTypedOp(ir, fn, o0)}, ${printTypedOp(ir, fn, o0 + 1)} seq_cst`;
  if (op === I_CMPXCHG)
    return `${lhs}cmpxchg ${printTypedOp(ir, fn, o0)}, ${printTypedOp(ir, fn, o0 + 1)}, ${printTypedOp(ir, fn, o0 + 2)} seq_cst seq_cst`;
  if (op === I_FENCE) return "fence seq_cst";
  if (op === I_FNEG) return `${lhs}fneg ${printTypedOp(ir, fn, o0)}`;
  return "unreachable";
}

function binaryName(b: i64): string {
  if (b === B_ADD) return "add";
  if (b === B_SUB) return "sub";
  if (b === B_MUL) return "mul";
  if (b === B_SDIV) return "sdiv";
  if (b === B_UDIV) return "udiv";
  if (b === B_SREM) return "srem";
  if (b === B_UREM) return "urem";
  if (b === B_SHL) return "shl";
  if (b === B_LSHR) return "lshr";
  if (b === B_ASHR) return "ashr";
  if (b === B_AND) return "and";
  if (b === B_OR) return "or";
  if (b === B_XOR) return "xor";
  if (b === B_FADD) return "fadd";
  if (b === B_FSUB) return "fsub";
  if (b === B_FMUL) return "fmul";
  if (b === B_FDIV) return "fdiv";
  if (b === B_FREM) return "frem";
  return "add";
}

function icmpName(p: i64): string {
  if (p === P_EQ) return "eq";
  if (p === P_NE) return "ne";
  if (p === P_UGT) return "ugt";
  if (p === P_UGE) return "uge";
  if (p === P_ULT) return "ult";
  if (p === P_ULE) return "ule";
  if (p === P_SGT) return "sgt";
  if (p === P_SGE) return "sge";
  if (p === P_SLT) return "slt";
  if (p === P_SLE) return "sle";
  return "eq";
}

function fcmpName(p: i64): string {
  if (p === F_FALSE) return "false";
  if (p === F_OEQ) return "oeq";
  if (p === F_OGT) return "ogt";
  if (p === F_OGE) return "oge";
  if (p === F_OLT) return "olt";
  if (p === F_OLE) return "ole";
  if (p === F_ONE) return "one";
  if (p === F_ORD) return "ord";
  if (p === F_UEQ) return "ueq";
  if (p === F_UGT) return "ugt";
  if (p === F_UGE) return "uge";
  if (p === F_ULT) return "ult";
  if (p === F_ULE) return "ule";
  if (p === F_UNE) return "une";
  if (p === F_UNO) return "uno";
  if (p === F_TRUE) return "true";
  return "oeq";
}

function castName(c: i64, fromTy: i64, toTy: i64, ir: Ref<Ir>): string {
  if (c === C_TRUNC) return "trunc";
  if (c === C_ZEXT) return "zext";
  if (c === C_SEXT) return "sext";
  if (c === C_BITCAST) {
    const fk = ir.tk[fromTy as usize]!;
    const tk = ir.tk[toTy as usize]!;
    if (fk === K_PTR && tk === K_INT) return "ptrtoint";
    if (fk === K_INT && tk === K_PTR) return "inttoptr";
    return "bitcast";
  }
  if (c === C_FPTOSI) return "fptosi";
  if (c === C_FPTOUI) return "fptoui";
  if (c === C_SITOFP) return "sitofp";
  if (c === C_UITOFP) return "uitofp";
  if (c === C_FPEXT) return "fpext";
  if (c === C_FPTRUNC) return "fptrunc";
  return "bitcast";
}

function rmwName(r: i64): string {
  if (r === R_XCHG) return "xchg";
  if (r === R_ADD) return "add";
  if (r === R_SUB) return "sub";
  if (r === R_AND) return "and";
  if (r === R_OR) return "or";
  if (r === R_XOR) return "xor";
  if (r === R_NAND) return "nand";
  if (r === R_MAX) return "max";
  if (r === R_MIN) return "min";
  if (r === R_UMAX) return "umax";
  if (r === R_UMIN) return "umin";
  return "xchg";
}
