// C-ABI Fish runtime unit for inspect, format, console.table, power-assert, and string
// well-formedness helpers. Exports only the exact C-ABI symbols matching src/runtime/format.c.
import {
  decodeWtf8Points,
  decodeWtf8ToString,
  formatConsoleTable,
  formatPowerAssert,
  formatUtil,
  FSH_FARG_BIGINT,
  FSH_FARG_DIGITS,
  FSH_FARG_PARTS,
  FSH_FARG_STRING,
  FSH_INSP_MAP,
  FSH_INSP_STRING,
  FSH_INSP_VARIANT,
  hasLoneSurrogateBytes,
  INSP_COLOR_NONE,
  inspectBuffer,
  inspectDone,
  inspectError,
  inspectNodeBuffer,
  inspectStartDepth,
  inspectWithArg,
  parseNormalizationForm,
  stringToUtf8Bytes,
  toWellFormedBytes,
  type FormatArg,
  type InspectNode,
} from "./format_core.fsh";

declare function fsh_rt_alloc(size: i64): MutPtr<u8>;
declare function fsh_rt_free(ptr: MutPtr<u8>): void;
declare function fsh_rt_panic(message: Ptr<u8>): void;
declare function fsh_rt_str_retain(s: MutPtr<u8>): void;
declare function fsh_rt_str_release(s: MutPtr<u8>): void;
declare function fsh_rt_str_from_points(
  points: Ptr<u32>,
  n: i64,
  where: Ptr<u8>,
): MutPtr<u8>;

// Struct byte sizes and field offsets matching src/runtime/process.c and src/runtime/format.c.
const FSH_INSP_BYTES: i64 = 88;
const FSH_SB_BYTES: i64 = 24;
const FSH_FARG_BYTES: i64 = 48;

function cstrLen(p: Ptr<u8>): i64 {
  if (unsafe { p.isNull() }) return 0;
  let n: i64 = 0;
  while (unsafe { p.offset(n).read() } !== 0) n++;
  return n;
}

function readBytesPtr(p: Ptr<u8>, n: i64): u8[] {
  let out: u8[] = [];
  if (n <= 0 || unsafe { p.isNull() }) return out;
  for (let i: i64 = 0; i < n; i++) {
    out.push(unsafe { p.offset(i).read() });
  }
  return out;
}

function readCString(p: Ptr<u8>): string {
  const n = cstrLen(p);
  if (n === 0) return "";
  const bytes = readBytesPtr(p, n);
  return decodeWtf8ToString(bytes);
}

// Reads raw UTF-8/WTF-8 bytes from an fsh_str* (handling both inline small strings and heap blocks).
function readFshStrBytes(s: MutPtr<u8>): u8[] {
  let out: u8[] = [];
  if (unsafe { s.isNull() }) return out;
  const word = unsafe { s as usize } as u64;
  if ((word & 1) !== 0) {
    const n = ((word >> 1) & 7) as i64;
    for (let i: i64 = 0; i < n; i++) {
      const shift = ((i + 1) * 8) as u64;
      out.push(((word >> shift) & 0xff) as u8);
    }
    return out;
  }
  const len = unsafe { (s.offset(8) as Ptr<i64>).read() };
  const bytesPtr = unsafe { (s.offset(16) as Ptr<Ptr<u8>>).read() };
  return readBytesPtr(bytesPtr, len);
}

function readFshStr(s: MutPtr<u8>): string {
  const bytes = readFshStrBytes(s);
  return decodeWtf8ToString(bytes);
}

function makeFshStrFromBytes(bytes: Ref<u8[]>): MutPtr<u8> {
  const pts = decodeWtf8Points(bytes);
  const n = pts.length as i64;
  let nul: u8 = 0;
  if (n === 0) {
    return unsafe {
      fsh_rt_str_from_points(nullPtr<u32>() as Ptr<u32>, 0, ptrOf(nul))
    };
  }
  const buf = unsafe { fsh_rt_alloc(n * 4) as MutPtr<u32> };
  for (let i: i64 = 0; i < n; i++) {
    unsafe {
      buf.offset(i).write(pts[i as usize]!);
    }
  }
  const made = unsafe {
    fsh_rt_str_from_points(buf as Ptr<u32>, n, ptrOf(nul))
  };
  unsafe {
    fsh_rt_free(buf as MutPtr<u8>);
  }
  return made;
}

function makeFshStr(s: string): MutPtr<u8> {
  const bytes = stringToUtf8Bytes(s);
  return makeFshStrFromBytes(bytes);
}

function allocCBytes(bytes: Ref<u8[]>): MutPtr<u8> {
  const n = bytes.length as i64;
  const p = unsafe { fsh_rt_alloc(n + 1) };
  for (let i: i64 = 0; i < n; i++) {
    unsafe {
      p.offset(i).write(bytes[i as usize]!);
    }
  }
  unsafe {
    p.offset(n).write(0);
  }
  return p;
}

function allocCString(s: string): MutPtr<u8> {
  const bytes = stringToUtf8Bytes(s);
  return allocCBytes(bytes);
}

function zeroMem(p: MutPtr<u8>, size: i64): void {
  for (let i: i64 = 0; i < size; i++) {
    unsafe {
      p.offset(i).write(0);
    }
  }
}

function inspNewRaw(kind: i32, bytes: Ref<u8[]>): MutPtr<u8> {
  const v = unsafe { fsh_rt_alloc(FSH_INSP_BYTES) };
  zeroMem(v, FSH_INSP_BYTES);
  const text = allocCBytes(bytes);
  unsafe {
    (v.offset(0) as MutPtr<i32>).write(kind);
    (v.offset(8) as MutPtr<MutPtr<u8>>).write(text);
    (v.offset(16) as MutPtr<i64>).write(bytes.length as i64);
  }
  return v;
}

function inspNewStr(kind: i32, text: string): MutPtr<u8> {
  const bytes = stringToUtf8Bytes(text);
  return inspNewRaw(kind, bytes);
}

function inspAddBytes(
  v: MutPtr<u8>,
  item: MutPtr<u8>,
  hasKey: boolean,
  keyBytes: Ref<u8[]>,
): void {
  const count = unsafe { (v.offset(48) as Ptr<i64>).read() };
  const room = unsafe { (v.offset(56) as Ptr<i64>).read() };
  if (count === room) {
    const newRoom: i64 = room > 0 ? room * 2 : 4;
    const newItems = unsafe { fsh_rt_alloc(newRoom * 8) as MutPtr<MutPtr<u8>> };
    const newKeys = unsafe { fsh_rt_alloc(newRoom * 8) as MutPtr<MutPtr<u8>> };
    const newLengths = unsafe { fsh_rt_alloc(newRoom * 8) as MutPtr<i64> };
    const oldItems = unsafe {
      (v.offset(40) as Ptr<MutPtr<MutPtr<u8>>>).read()
    };
    const oldKeys = unsafe { (v.offset(24) as Ptr<MutPtr<MutPtr<u8>>>).read() };
    const oldLengths = unsafe { (v.offset(32) as Ptr<MutPtr<i64>>).read() };
    for (let i: i64 = 0; i < count; i++) {
      unsafe {
        newItems.offset(i).write(oldItems.offset(i).read());
        newKeys.offset(i).write(oldKeys.offset(i).read());
        newLengths.offset(i).write(oldLengths.offset(i).read());
      }
    }
    unsafe {
      if (!oldItems.isNull()) fsh_rt_free(oldItems as MutPtr<u8>);
      if (!oldKeys.isNull()) fsh_rt_free(oldKeys as MutPtr<u8>);
      if (!oldLengths.isNull()) fsh_rt_free(oldLengths as MutPtr<u8>);
      (v.offset(40) as MutPtr<MutPtr<MutPtr<u8>>>).write(newItems);
      (v.offset(24) as MutPtr<MutPtr<MutPtr<u8>>>).write(newKeys);
      (v.offset(32) as MutPtr<MutPtr<i64>>).write(newLengths);
      (v.offset(56) as MutPtr<i64>).write(newRoom);
    }
  }
  const items = unsafe { (v.offset(40) as Ptr<MutPtr<MutPtr<u8>>>).read() };
  const keys = unsafe { (v.offset(24) as Ptr<MutPtr<MutPtr<u8>>>).read() };
  const lengths = unsafe { (v.offset(32) as Ptr<MutPtr<i64>>).read() };
  unsafe {
    items.offset(count).write(item);
    if (hasKey) {
      keys.offset(count).write(allocCBytes(keyBytes));
      lengths.offset(count).write(keyBytes.length as i64);
    } else {
      keys.offset(count).write(nullPtr<u8>());
      lengths.offset(count).write(0);
    }
    (v.offset(48) as MutPtr<i64>).write(count + 1);
  }
}

function inspFreeRaw(v: MutPtr<u8>): void {
  if (unsafe { v.isNull() }) return;
  const count = unsafe { (v.offset(48) as Ptr<i64>).read() };
  const items = unsafe { (v.offset(40) as Ptr<MutPtr<MutPtr<u8>>>).read() };
  const keys = unsafe { (v.offset(24) as Ptr<MutPtr<MutPtr<u8>>>).read() };
  const lengths = unsafe { (v.offset(32) as Ptr<MutPtr<i64>>).read() };
  const text = unsafe { (v.offset(8) as Ptr<MutPtr<u8>>).read() };
  const cut = unsafe { (v.offset(80) as Ptr<MutPtr<u8>>).read() };
  for (let i: i64 = 0; i < count; i++) {
    const child = unsafe { items.offset(i).read() };
    const key = unsafe { keys.offset(i).read() };
    inspFreeRaw(child);
    unsafe {
      if (!key.isNull()) fsh_rt_free(key);
    }
  }
  unsafe {
    if (!items.isNull()) fsh_rt_free(items as MutPtr<u8>);
    if (!keys.isNull()) fsh_rt_free(keys as MutPtr<u8>);
    if (!lengths.isNull()) fsh_rt_free(lengths as MutPtr<u8>);
    if (!text.isNull()) fsh_rt_free(text);
    if (!cut.isNull()) fsh_rt_free(cut);
    fsh_rt_free(v);
  }
}

function readInspectTree(v: MutPtr<u8>): InspectNode {
  const kind = unsafe { (v.offset(0) as Ptr<i32>).read() };
  const numeric = unsafe { (v.offset(4) as Ptr<i32>).read() } !== 0;
  const textPtr = unsafe { (v.offset(8) as Ptr<Ptr<u8>>).read() };
  const length = unsafe { (v.offset(16) as Ptr<i64>).read() };
  const keysPtr = unsafe { (v.offset(24) as Ptr<Ptr<Ptr<u8>>>).read() };
  const lengthsPtr = unsafe { (v.offset(32) as Ptr<Ptr<i64>>).read() };
  const itemsPtr = unsafe { (v.offset(40) as Ptr<Ptr<MutPtr<u8>>>).read() };
  const count = unsafe { (v.offset(48) as Ptr<i64>).read() };
  const size = unsafe { (v.offset(64) as Ptr<i64>).read() };
  const error = unsafe { (v.offset(72) as Ptr<i32>).read() } !== 0;
  const shown = unsafe { (v.offset(76) as Ptr<i32>).read() } !== 0;
  const cutPtr = unsafe { (v.offset(80) as Ptr<Ptr<u8>>).read() };

  const rawBytes = readBytesPtr(textPtr, length);
  const text = decodeWtf8ToString(rawBytes);
  const cut = readCString(cutPtr);

  let keys: string[] = [];
  let hasKey: boolean[] = [];
  let items: InspectNode[] = [];
  for (let i: i64 = 0; i < count; i++) {
    const childPtr = unsafe { itemsPtr.offset(i).read() };
    items.push(readInspectTree(childPtr));
    const keyPtr = unsafe { keysPtr.offset(i).read() };
    if (unsafe { keyPtr.isNull() }) {
      keys.push("");
      hasKey.push(false);
    } else {
      const klen = unsafe { lengthsPtr.offset(i).read() };
      const kbytes = readBytesPtr(keyPtr, klen);
      keys.push(decodeWtf8ToString(kbytes));
      hasKey.push(true);
    }
  }

  return {
    kind,
    numeric,
    text,
    rawBytes,
    hasRawBytes: kind === FSH_INSP_STRING,
    keys,
    hasKey,
    items,
    size,
    error,
    shown,
    cut,
    refId: 0,
    colorStyle: INSP_COLOR_NONE,
  };
}

function writeInspectTree(node: Ref<InspectNode>): MutPtr<u8> {
  const v = inspNewStr(node.kind, node.text);
  unsafe {
    (v.offset(4) as MutPtr<i32>).write(node.numeric ? 1 : 0);
    (v.offset(64) as MutPtr<i64>).write(node.size);
    (v.offset(72) as MutPtr<i32>).write(node.error ? 1 : 0);
    (v.offset(76) as MutPtr<i32>).write(node.shown ? 1 : 0);
    if (node.cut.length > 0) {
      (v.offset(80) as MutPtr<MutPtr<u8>>).write(allocCString(node.cut));
    }
  }
  for (let i: usize = 0; i < node.items.length; i++) {
    const child = writeInspectTree(node.items[i]!);
    const hasK = i < node.hasKey.length && node.hasKey[i]!;
    let kbytes: u8[] = [];
    if (hasK) kbytes = stringToUtf8Bytes(node.keys[i]!);
    inspAddBytes(v, child, hasK, kbytes);
  }
  return v;
}

function sbPutBytes(b: MutPtr<u8>, bytes: Ref<u8[]>): void {
  const n = bytes.length as i64;
  let curLen = unsafe { (b.offset(8) as Ptr<i64>).read() };
  let room = unsafe { (b.offset(16) as Ptr<i64>).read() };
  let p = unsafe { (b.offset(0) as Ptr<MutPtr<u8>>).read() };
  if (curLen + n + 1 > room) {
    let newRoom: i64 = room > 0 ? room * 2 : 64;
    while (newRoom < curLen + n + 1) newRoom *= 2;
    const grown = unsafe { fsh_rt_alloc(newRoom) };
    for (let i: i64 = 0; i < curLen; i++) {
      unsafe {
        grown.offset(i).write(p.offset(i).read());
      }
    }
    unsafe {
      if (!p.isNull()) fsh_rt_free(p);
      (b.offset(0) as MutPtr<MutPtr<u8>>).write(grown);
      (b.offset(16) as MutPtr<i64>).write(newRoom);
    }
    p = grown;
  }
  for (let i: i64 = 0; i < n; i++) {
    unsafe {
      p.offset(curLen + i).write(bytes[i as usize]!);
    }
  }
  curLen += n;
  unsafe {
    p.offset(curLen).write(0);
    (b.offset(8) as MutPtr<i64>).write(curLen);
  }
}

function sbPutStr(b: MutPtr<u8>, s: string): void {
  const bytes = stringToUtf8Bytes(s);
  sbPutBytes(b, bytes);
}

function readFargAt(base: MutPtr<u8>, index: i64): FormatArg {
  const ptr = unsafe { base.offset(index * FSH_FARG_BYTES) };
  const kind = unsafe { (ptr.offset(0) as Ptr<i32>).read() };
  const whole = unsafe { (ptr.offset(8) as Ptr<i64>).read() };
  const number = unsafe { (ptr.offset(16) as Ptr<f64>).read() };
  let text = "";
  let tree: InspectNode | undefined = undefined;
  let json: string | undefined = undefined;
  if (
    kind === FSH_FARG_STRING ||
    kind === FSH_FARG_DIGITS ||
    kind === FSH_FARG_BIGINT ||
    kind === FSH_FARG_PARTS
  ) {
    const textPtr = unsafe { (ptr.offset(24) as Ptr<MutPtr<u8>>).read() };
    if (unsafe { !textPtr.isNull() }) {
      text = readFshStr(textPtr);
    }
  }
  if (kind === FSH_FARG_PARTS) {
    const treePtr = unsafe { (ptr.offset(32) as Ptr<MutPtr<u8>>).read() };
    if (unsafe { !treePtr.isNull() }) {
      tree = readInspectTree(treePtr);
    }
    const jsonPtr = unsafe { (ptr.offset(40) as Ptr<MutPtr<u8>>).read() };
    if (unsafe { !jsonPtr.isNull() }) {
      json = readFshStr(jsonPtr);
    }
  }
  return { kind, whole, number, text, tree, json };
}

function freeFargsRaw(base: MutPtr<u8>, n: i64): void {
  for (let i: i64 = 0; i < n; i++) {
    const ptr = unsafe { base.offset(i * FSH_FARG_BYTES) };
    const kind = unsafe { (ptr.offset(0) as Ptr<i32>).read() };
    if (
      kind !== FSH_FARG_PARTS &&
      kind !== FSH_FARG_DIGITS &&
      kind !== FSH_FARG_BIGINT
    )
      continue;
    const textPtr = unsafe { (ptr.offset(24) as Ptr<MutPtr<u8>>).read() };
    if (unsafe { !textPtr.isNull() }) {
      unsafe {
        fsh_rt_str_release(textPtr);
      }
    }
    const treePtr = unsafe { (ptr.offset(32) as Ptr<MutPtr<u8>>).read() };
    if (unsafe { !treePtr.isNull() }) {
      inspFreeRaw(treePtr);
    }
    if (kind === FSH_FARG_PARTS) {
      const jsonPtr = unsafe { (ptr.offset(40) as Ptr<MutPtr<u8>>).read() };
      if (unsafe { !jsonPtr.isNull() }) {
        unsafe {
          fsh_rt_str_release(jsonPtr);
        }
      }
    }
  }
}

function panicWithAt(at: Ptr<u8>, msg: string): void {
  const prefix = readCString(at);
  const fullMsg = prefix.length > 0 ? `${prefix}${msg}` : msg;
  unsafe {
    fsh_rt_panic(cString(fullMsg));
  }
}

// --- Exported C-ABI functions matching src/runtime/format.c ---

export function fsh_rt_insp_entry(
  object: MutPtr<u8>,
  key: MutPtr<u8>,
  value: MutPtr<u8>,
): void {
  const keyBytes = readFshStrBytes(key);
  inspAddBytes(object, value, true, keyBytes);
}

export function fsh_rt_insp_list(kind: i32, size: i64): MutPtr<u8> {
  const v = inspNewStr(kind, "");
  unsafe {
    (v.offset(64) as MutPtr<i64>).write(size);
  }
  return v;
}

export function fsh_rt_insp_push(list: MutPtr<u8>, item: MutPtr<u8>): void {
  const kind = unsafe { (list.offset(0) as Ptr<i32>).read() };
  const count = unsafe { (list.offset(48) as Ptr<i64>).read() };
  const limit: i64 =
    kind === FSH_INSP_MAP
      ? 200
      : kind === FSH_INSP_VARIANT
        ? 9223372036854775807
        : 100;
  if (count >= limit) {
    inspFreeRaw(item);
  } else {
    let empty: u8[] = [];
    inspAddBytes(list, item, false, empty);
  }
}

export function fsh_rt_insp_append(list: MutPtr<u8>, more: MutPtr<u8>): void {
  const curSize = unsafe { (list.offset(64) as Ptr<i64>).read() };
  const moreSize = unsafe { (more.offset(64) as Ptr<i64>).read() };
  const moreCount = unsafe { (more.offset(48) as Ptr<i64>).read() };
  const moreItems = unsafe {
    (more.offset(40) as Ptr<MutPtr<MutPtr<u8>>>).read()
  };
  unsafe {
    (list.offset(64) as MutPtr<i64>).write(curSize + moreSize);
  }
  for (let i: i64 = 0; i < moreCount; i++) {
    const item = unsafe { moreItems.offset(i).read() };
    fsh_rt_insp_push(list, item);
  }
  unsafe {
    (more.offset(48) as MutPtr<i64>).write(0);
  }
  inspFreeRaw(more);
}

export function fsh_rt_insp_named(v: MutPtr<u8>, name: Ptr<u8>): void {
  const oldText = unsafe { (v.offset(8) as Ptr<MutPtr<u8>>).read() };
  unsafe {
    if (!oldText.isNull()) fsh_rt_free(oldText);
  }
  const len = cstrLen(name);
  const bytes = readBytesPtr(name, len);
  const copied = allocCBytes(bytes);
  unsafe {
    (v.offset(8) as MutPtr<MutPtr<u8>>).write(copied);
    (v.offset(16) as MutPtr<i64>).write(len);
  }
}

export function fsh_rt_insp_variant(name: Ptr<u8>): MutPtr<u8> {
  const len = cstrLen(name);
  const bytes = readBytesPtr(name, len);
  return inspNewRaw(FSH_INSP_VARIANT, bytes);
}

export function fsh_rt_insp_buffer(data: Ptr<u8>, length: i64): MutPtr<u8> {
  const shownLen: i64 = length > 100 ? 100 : length > 0 ? length : 0;
  const bytes = readBytesPtr(data, shownLen);
  const node = inspectBuffer(bytes, length);
  return writeInspectTree(node);
}

export function fsh_rt_insp_node_buffer(
  data: Ptr<u8>,
  length: i64,
): MutPtr<u8> {
  const shownLen: i64 = length > 50 ? 50 : length > 0 ? length : 0;
  const bytes = readBytesPtr(data, shownLen);
  const node = inspectNodeBuffer(bytes, length);
  return writeInspectTree(node);
}

export function fsh_rt_insp_error(
  cls: Ptr<u8>,
  name: MutPtr<u8>,
  message: MutPtr<u8>,
): MutPtr<u8> {
  const clsStr = readCString(cls);
  const nameStr = readFshStr(name);
  const msgStr = readFshStr(message);
  const node = inspectError(clsStr, nameStr, msgStr);
  return writeInspectTree(node);
}

export function fsh_rt_str_points(s: MutPtr<u8>, n: MutPtr<i64>): MutPtr<u32> {
  const bytes = readFshStrBytes(s);
  const pts = decodeWtf8Points(bytes);
  const count = pts.length as i64;
  const out = unsafe { fsh_rt_alloc((count + 1) * 4) as MutPtr<u32> };
  for (let i: i64 = 0; i < count; i++) {
    unsafe {
      out.offset(i).write(pts[i as usize]!);
    }
  }
  unsafe {
    n.write(count);
  }
  return out;
}

export function fsh_rt_str_form(form: MutPtr<u8>, at: Ptr<u8>): i32 {
  if (unsafe { form.isNull() }) return 0;
  const formStr = readFshStr(form);
  const parsed = parseNormalizationForm(formStr);
  if (parsed >= 0) return parsed;
  panicWithAt(
    at,
    "The normalization form should be one of NFC, NFD, NFKC, NFKD.\n",
  );
  return 0;
}

export function fsh_rt_str_well_formed(s: MutPtr<u8>): i32 {
  const bytes = readFshStrBytes(s);
  return hasLoneSurrogateBytes(bytes) ? 0 : 1;
}

export function fsh_rt_str_to_well_formed(s: MutPtr<u8>): MutPtr<u8> {
  const bytes = readFshStrBytes(s);
  if (!hasLoneSurrogateBytes(bytes)) {
    unsafe {
      fsh_rt_str_retain(s);
    }
    return s;
  }
  const fixed = toWellFormedBytes(bytes);
  return makeFshStrFromBytes(fixed);
}

export function fsh_rt_insp_done(v: MutPtr<u8>): MutPtr<u8> {
  const kind = unsafe { (v.offset(0) as Ptr<i32>).read() };
  if (kind === FSH_INSP_STRING) {
    const textPtr = unsafe { (v.offset(8) as Ptr<Ptr<u8>>).read() };
    const length = unsafe { (v.offset(16) as Ptr<i64>).read() };
    const bytes = readBytesPtr(textPtr, length);
    inspFreeRaw(v);
    return makeFshStrFromBytes(bytes);
  }
  const tree = readInspectTree(v);
  const out = inspectDone(tree);
  inspFreeRaw(v);
  return makeFshStr(out);
}

export function fsh_rt_panic_power(
  at: Ptr<u8>,
  header: Ptr<u8>,
  n: i64,
  columns: Ptr<i64>,
  trees: MutPtr<MutPtr<u8>>,
): void {
  const headerStr = readCString(header);
  let cols: i64[] = [];
  let nodes: (InspectNode | undefined)[] = [];
  for (let i: i64 = 0; i < n; i++) {
    cols.push(unsafe { columns.offset(i).read() });
    const t = unsafe { trees.offset(i).read() };
    if (unsafe { t.isNull() }) {
      nodes.push(undefined);
    } else {
      nodes.push(readInspectTree(t));
      inspFreeRaw(t);
    }
  }
  const text = formatPowerAssert(headerStr, cols, nodes);
  panicWithAt(at, `${text}\n`);
}

export function fsh_rt_console_table(v: MutPtr<u8>): MutPtr<u8> {
  const tree = readInspectTree(v);
  const text = formatConsoleTable(tree);
  inspFreeRaw(v);
  return makeFshStr(text);
}

export function fsh_rt_insp_start(depth: f64): i64 {
  return inspectStartDepth(depth);
}

export function fsh_rt_text_new(): MutPtr<u8> {
  const b = unsafe { fsh_rt_alloc(FSH_SB_BYTES) };
  zeroMem(b, FSH_SB_BYTES);
  return b;
}

export function fsh_rt_text_add(b: MutPtr<u8>, s: MutPtr<u8>): void {
  const bytes = readFshStrBytes(s);
  sbPutBytes(b, bytes);
}

export function fsh_rt_text_raw(b: MutPtr<u8>, s: Ptr<u8>): void {
  const len = cstrLen(s);
  const bytes = readBytesPtr(s, len);
  sbPutBytes(b, bytes);
}

export function fsh_rt_text_i128(b: MutPtr<u8>, x: i128): void {
  sbPutStr(b, `${x}`);
}

export function fsh_rt_text_u128(b: MutPtr<u8>, x: u128): void {
  sbPutStr(b, `${x}`);
}

export function fsh_rt_text_i64(b: MutPtr<u8>, x: i64): void {
  sbPutStr(b, `${x}`);
}

export function fsh_rt_text_u64(b: MutPtr<u8>, x: i64): void {
  sbPutStr(b, `${x as u64}`);
}

export function fsh_rt_text_f64(b: MutPtr<u8>, x: f64): void {
  sbPutStr(b, `${x}`);
}

export function fsh_rt_text_f32(b: MutPtr<u8>, x: f32): void {
  sbPutStr(b, `${x}`);
}

export function fsh_rt_text_done(b: MutPtr<u8>): MutPtr<u8> {
  const p = unsafe { (b.offset(0) as Ptr<MutPtr<u8>>).read() };
  const n = unsafe { (b.offset(8) as Ptr<i64>).read() };
  const bytes = readBytesPtr(unsafe { p as Ptr<u8> }, n);
  unsafe {
    if (!p.isNull()) fsh_rt_free(p);
    fsh_rt_free(b);
  }
  return makeFshStrFromBytes(bytes);
}

export function fsh_rt_inspect_with(
  a: MutPtr<u8>,
  start: i64,
  compact: f64,
  whole: i32,
  width: f64,
): MutPtr<u8> {
  const arg = readFargAt(a, 0);
  const out = inspectWithArg(arg, start, compact, whole !== 0, width);
  freeFargsRaw(a, 1);
  return makeFshStr(out);
}

export function fsh_rt_format(
  args: MutPtr<u8>,
  n: i64,
  where: Ptr<u8>,
): MutPtr<u8> {
  let list: FormatArg[] = [];
  for (let i: i64 = 0; i < n; i++) {
    list.push(readFargAt(args, i));
  }
  const res = formatUtil(list);
  freeFargsRaw(args, n);
  if (!res.ok) {
    panicWithAt(where, `${res.error}\n`);
  }
  return makeFshStr(res.output);
}
