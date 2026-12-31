// Excel workbooks (.xlsx) over std:zip and std:xml, imported as std:xlsx.
// Writes multi-sheet or single-sheet workbooks with typed cells (string, number, Date, boolean,
// null/undefined), column widths and optional header styling. Text values are always stored as
// shared strings and never turned into formulas. Reads shared strings, inline strings, string
// results, booleans, numbers, dates (1900 with Lotus leap-year bug and 1904 systems) and cached
// formula values while respecting zip and XML safety limits. Macros and charts are not handled.

import {
  entries,
  packEntries,
  ZipError,
  type ZipLimits,
  type ZipPackEntry,
} from "std:zip";
import { parseXml, XmlBuilder, XmlError, type XmlEvent } from "std:xml";

export class XlsxError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "XlsxError";
  }
}

// A cell value accepted when writing a workbook.
export type XlsxCell = string | f64 | i64 | boolean | Date | null | undefined;

// A cell value produced when reading a workbook.
export type XlsxValue = string | f64 | boolean | Date | null;

// Optional styling for the first row (header row) of a sheet.
export type XlsxHeaderStyle = {
  bold?: boolean;
  italic?: boolean;
  fontSize?: f64;
  fontColor?: string;
  fillColor?: string;
};

// A sheet definition for writing a workbook.
export type XlsxSheetInput = {
  name: string;
  rows: XlsxCell[][];
  widths?: f64[];
  autoWidth?: boolean;
  headerStyle?: boolean | XlsxHeaderStyle;
  dateFormat?: string;
};

// Options for writing a workbook.
export type XlsxWriteOptions = {
  sheetName?: string;
  widths?: f64[];
  autoWidth?: boolean;
  headerStyle?: boolean | XlsxHeaderStyle;
  dateFormat?: string;
  date1904?: boolean;
};

// Options for reading a workbook.
export type XlsxReadOptions = {
  limits?: ZipLimits;
  maxDepth?: i64;
  maxCells?: i64;
};

// A parsed worksheet.
export type XlsxSheet = {
  name: string;
  rows: XlsxValue[][];
};

// A parsed workbook.
export type XlsxWorkbook = {
  sheets: XlsxSheet[];
  date1904: boolean;
};

const __DEFAULT_MAX_ENTRIES: i64 = 1000;
const __DEFAULT_MAX_BYTES: i64 = 67108864;
const __DEFAULT_MAX_RATIO: i64 = 100;
const __DEFAULT_MAX_DEPTH: i64 = 64;
const __DEFAULT_MAX_CELLS: i64 = 1000000;

const __MS_PER_DAY: f64 = 86400000.0;
// 1970-01-01 in Excel 1900 serial days (including the Lotus 1900-02-29 leap-year bug).
const __EPOCH_1900_DAYS: f64 = 25569.0;
// 1900-03-01 in Unix days (days since 1970-01-01).
const __MARCH_1_1900_UNIX_DAYS: f64 = -25508.0;
// 1970-01-01 in Excel 1904 serial days (1904-01-01 = 0).
const __EPOCH_1904_DAYS: f64 = 24107.0;

const __NS_MAIN = "http://schemas.openxmlformats.org/spreadsheetml/2006/main";
const __NS_REL =
  "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
const __NS_PKG_REL =
  "http://schemas.openxmlformats.org/package/2006/relationships";
const __NS_CONTENT_TYPES =
  "http://schemas.openxmlformats.org/package/2006/content-types";
const __REL_OFFICE_DOC =
  "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument";
const __REL_WORKSHEET =
  "http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet";
const __REL_STYLES =
  "http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles";
const __REL_SHARED_STRINGS =
  "http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings";

// Strip XML 1.0 forbidden control characters while preserving tab, LF and CR.
function __cleanXmlText(text: string): string {
  let needsClean = false;
  const n = text.length as i64;
  for (let i: i64 = 0; i < n; i++) {
    const c = text.charCodeAt(i as usize) as i64;
    if (
      (c < 0x20 && c !== 0x09 && c !== 0x0a && c !== 0x0d) ||
      c === 0xfffe ||
      c === 0xffff
    ) {
      needsClean = true;
      break;
    }
  }
  if (!needsClean) return text;
  let out = "";
  for (let i: i64 = 0; i < n; i++) {
    const c = text.charCodeAt(i as usize) as i64;
    if (
      (c < 0x20 && c !== 0x09 && c !== 0x0a && c !== 0x0d) ||
      c === 0xfffe ||
      c === 0xffff
    ) {
      continue;
    }
    out += text.charAt(i);
  }
  return out;
}

// Convert a 0-based column index (0 -> "A", 25 -> "Z", 26 -> "AA") to Excel column letters.
function __colToLetters(col: i64): string {
  let n = col + 1;
  let out = "";
  while (n > 0) {
    const rem = (n - 1) % 26;
    out = String.fromCharCode((65 + rem) as u16) + out;
    n = (n - 1) / 26;
  }
  return out;
}

// Parse an A1-style cell reference ("B3" -> [2, 1] as [row0, col0]), or [-1, -1] if invalid.
function __parseCellRef(ref: string): [i64, i64] {
  const n = ref.length as i64;
  let i: i64 = 0;
  let col: i64 = 0;
  while (i < n) {
    const c = ref.charCodeAt(i as usize) as i64;
    if (c >= 65 && c <= 90) {
      if (col > 100000000) return [-1, -1];
      col = col * 26 + (c - 64);
      i += 1;
    } else if (c >= 97 && c <= 122) {
      if (col > 100000000) return [-1, -1];
      col = col * 26 + (c - 96);
      i += 1;
    } else {
      break;
    }
  }
  if (i === 0 || i >= n) return [-1, -1];
  let row: i64 = 0;
  while (i < n) {
    const c = ref.charCodeAt(i as usize) as i64;
    if (c < 48 || c > 57) return [-1, -1];
    if (row > 100000000) return [-1, -1];
    row = row * 10 + (c - 48);
    i += 1;
  }
  if (row <= 0 || col <= 0) return [-1, -1];
  return [row - 1, col - 1];
}

// Convert a Date to an Excel serial day number in the 1900 or 1904 date system.
function __dateToSerial(d: Ref<Date>, date1904: boolean): f64 {
  const days = (d.getTime() as f64) / __MS_PER_DAY;
  if (date1904) return days + __EPOCH_1904_DAYS;
  if (days < __MARCH_1_1900_UNIX_DAYS) return days + (__EPOCH_1900_DAYS - 1.0);
  return days + __EPOCH_1900_DAYS;
}

// Convert an Excel serial day number to a UTC Date in the 1900 or 1904 date system.
function __serialToDate(serial: f64, date1904: boolean): Date {
  let unixDays: f64 = 0.0;
  if (date1904) {
    unixDays = serial - __EPOCH_1904_DAYS;
  } else if (serial < 60.0) {
    unixDays = serial - (__EPOCH_1900_DAYS - 1.0);
  } else {
    unixDays = serial - __EPOCH_1900_DAYS;
  }
  const ms = Math.round(unixDays * __MS_PER_DAY) as i64;
  return new Date(ms);
}

// Validate a worksheet name per Excel rules.
function __validateSheetName(
  name: string,
  seen: Mut<Set<string>>,
): void throws XlsxError {
  if (name.length === 0) throw new XlsxError("sheet name must not be empty");
  if ((name.length as i64) > 31)
    throw new XlsxError(
      `sheet name ${JSON.stringify(name)} exceeds 31 characters`,
    );
  if (name.startsWith("'") || name.endsWith("'"))
    throw new XlsxError(
      `sheet name ${JSON.stringify(name)} must not start or end with "'"`,
    );
  const bad = [":", "\\", "/", "?", "*", "[", "]"];
  for (const ch of bad) {
    if (name.includes(ch))
      throw new XlsxError(
        `sheet name ${JSON.stringify(name)} contains forbidden character ${JSON.stringify(ch)}`,
      );
  }
  const lower = name.toLowerCase();
  if (seen.has(lower))
    throw new XlsxError(`duplicate sheet name ${JSON.stringify(name)}`);
  seen.add(lower);
}

// Normalize a 6-digit or 8-digit hex color (with optional leading '#') to ARGB ("FFRRGGBB").
function __normalizeColor(color: string): string throws XlsxError {
  let s = color.startsWith("#") ? color.slice(1) : color;
  s = s.toUpperCase();
  if (s.length === 6 && /^[0-9A-F]{6}$/.test(s)) return "FF" + s;
  if (s.length === 8 && /^[0-9A-F]{8}$/.test(s)) return s;
  throw new XlsxError(
    `invalid color ${JSON.stringify(color)}; expected 6-digit RGB or 8-digit ARGB hex`,
  );
}

type __FontSpec = {
  bold: boolean;
  italic: boolean;
  size: f64;
  color: string;
};

type __XfSpec = {
  numFmtId: i64;
  fontId: i64;
  fillId: i64;
  applyNumberFormat: boolean;
  applyFont: boolean;
  applyFill: boolean;
};

type __StyleRegistry = {
  numFmts: [i64, string][];
  numFmtMap: Map<string, i64>;
  fonts: __FontSpec[];
  fills: string[];
  xfs: __XfSpec[];
  nextNumFmtId: i64;
};

function __createStyleRegistry(): __StyleRegistry {
  let reg: __StyleRegistry = {
    numFmts: [],
    numFmtMap: new Map<string, i64>(),
    fonts: [{ bold: false, italic: false, size: 11.0, color: "" }],
    fills: [],
    xfs: [
      // Style 0: default general style.
      {
        numFmtId: 0,
        fontId: 0,
        fillId: 0,
        applyNumberFormat: false,
        applyFont: false,
        applyFill: false,
      },
      // Style 1: default date style using built-in numFmtId 14 (short date).
      {
        numFmtId: 14,
        fontId: 0,
        fillId: 0,
        applyNumberFormat: true,
        applyFont: false,
        applyFill: false,
      },
    ],
    nextNumFmtId: 164,
  };
  return reg;
}

function __registerNumFmt(reg: Mut<__StyleRegistry>, code: string): i64 {
  const existing = reg.numFmtMap.get(code);
  if (existing !== undefined) return existing;
  const id = reg.nextNumFmtId;
  reg.nextNumFmtId += 1;
  reg.numFmts.push([id, code.clone()]);
  reg.numFmtMap.set(code, id);
  return id;
}

function __registerFont(
  reg: Mut<__StyleRegistry>,
  bold: boolean,
  italic: boolean,
  size: f64,
  color: string,
): i64 {
  for (let i: i64 = 0; i < (reg.fonts.length as i64); i++) {
    const f = reg.fonts[i as usize]!.clone();
    if (
      f.bold === bold &&
      f.italic === italic &&
      f.size === size &&
      f.color === color
    ) {
      return i;
    }
  }
  const id = reg.fonts.length as i64;
  reg.fonts.push({ bold, italic, size, color });
  return id;
}

// Fill 0 is none, Fill 1 is gray125 (required by Excel); custom solid fills start at index 2.
function __registerFill(reg: Mut<__StyleRegistry>, argb: string): i64 {
  if (argb === "") return 0;
  for (let i: i64 = 0; i < (reg.fills.length as i64); i++) {
    if (reg.fills[i as usize]! === argb) return i + 2;
  }
  const id = (reg.fills.length as i64) + 2;
  reg.fills.push(argb);
  return id;
}

function __registerXf(
  reg: Mut<__StyleRegistry>,
  numFmtId: i64,
  fontId: i64,
  fillId: i64,
): i64 {
  const applyNumberFormat = numFmtId !== 0;
  const applyFont = fontId !== 0;
  const applyFill = fillId !== 0;
  for (let i: i64 = 0; i < (reg.xfs.length as i64); i++) {
    const x = reg.xfs[i as usize]!.clone();
    if (x.numFmtId === numFmtId && x.fontId === fontId && x.fillId === fillId) {
      return i;
    }
  }
  const id = reg.xfs.length as i64;
  reg.xfs.push({
    numFmtId,
    fontId,
    fillId,
    applyNumberFormat,
    applyFont,
    applyFill,
  });
  return id;
}

function __xmlOpen(
  xb: Mut<XmlBuilder>,
  name: string,
  attrs: Record<string, string>,
): void throws XmlError {
  xb.open(name, attrs);
}

function __xmlEmpty(
  xb: Mut<XmlBuilder>,
  name: string,
  attrs: Record<string, string>,
): void throws XmlError {
  xb.empty(name, attrs);
}

function __buildStylesXml(reg: Ref<__StyleRegistry>): string throws XlsxError {
  try {
    let xb = new XmlBuilder();
    xb.declaration();
    __xmlOpen(xb, "styleSheet", { xmlns: __NS_MAIN });
    if (reg.numFmts.length > 0) {
      __xmlOpen(xb, "numFmts", { count: String(reg.numFmts.length) });
      for (const nf of reg.numFmts) {
        __xmlEmpty(xb, "numFmt", {
          numFmtId: String(nf[0]),
          formatCode: __cleanXmlText(nf[1]),
        });
      }
      xb.close();
    }
    __xmlOpen(xb, "fonts", { count: String(reg.fonts.length) });
    for (const f of reg.fonts) {
      xb.open("font");
      if (f.bold) xb.empty("b");
      if (f.italic) xb.empty("i");
      __xmlEmpty(xb, "sz", { val: String(f.size) });
      if (f.color !== "") __xmlEmpty(xb, "color", { rgb: f.color });
      __xmlEmpty(xb, "name", { val: "Calibri" });
      xb.close();
    }
    xb.close();
    const fillCount = (reg.fills.length as i64) + 2;
    __xmlOpen(xb, "fills", { count: String(fillCount) });
    xb.open("fill");
    __xmlEmpty(xb, "patternFill", { patternType: "none" });
    xb.close();
    xb.open("fill");
    __xmlEmpty(xb, "patternFill", { patternType: "gray125" });
    xb.close();
    for (const argb of reg.fills) {
      xb.open("fill");
      __xmlOpen(xb, "patternFill", { patternType: "solid" });
      __xmlEmpty(xb, "fgColor", { rgb: argb });
      __xmlEmpty(xb, "bgColor", { indexed: "64" });
      xb.close();
      xb.close();
    }
    xb.close();
    __xmlOpen(xb, "borders", { count: "1" });
    xb.open("border");
    xb.empty("left");
    xb.empty("right");
    xb.empty("top");
    xb.empty("bottom");
    xb.empty("diagonal");
    xb.close();
    xb.close();
    __xmlOpen(xb, "cellStyleXfs", { count: "1" });
    __xmlEmpty(xb, "xf", {
      numFmtId: "0",
      fontId: "0",
      fillId: "0",
      borderId: "0",
    });
    xb.close();
    __xmlOpen(xb, "cellXfs", { count: String(reg.xfs.length) });
    for (const x of reg.xfs) {
      let attrs: Record<string, string> = {
        numFmtId: String(x.numFmtId),
        fontId: String(x.fontId),
        fillId: String(x.fillId),
        borderId: "0",
        xfId: "0",
      };
      if (x.applyNumberFormat) attrs["applyNumberFormat"] = "1";
      if (x.applyFont) attrs["applyFont"] = "1";
      if (x.applyFill) attrs["applyFill"] = "1";
      __xmlEmpty(xb, "xf", attrs);
    }
    xb.close();
    xb.close();
    return xb.build();
  } catch (e) {
    throw new XlsxError("failed to build styles.xml: " + e.message);
  }
}

type __SharedStrings = {
  list: string[];
  index: Map<string, i64>;
  total: i64;
};

function __internString(ss: Mut<__SharedStrings>, raw: string): i64 {
  const clean = __cleanXmlText(raw);
  ss.total += 1;
  const existing = ss.index.get(clean);
  if (existing !== undefined) return existing;
  const id = ss.list.length as i64;
  ss.list.push(clean.clone());
  ss.index.set(clean, id);
  return id;
}

function __buildSharedStringsXml(
  ss: Ref<__SharedStrings>,
): string throws XlsxError {
  try {
    let xb = new XmlBuilder();
    xb.declaration();
    __xmlOpen(xb, "sst", {
      xmlns: __NS_MAIN,
      count: String(ss.total),
      uniqueCount: String(ss.list.length),
    });
    for (const s of ss.list) {
      xb.open("si");
      xb.element("t", { "xml:space": "preserve" }, s);
      xb.close();
    }
    xb.close();
    return xb.build();
  } catch (e) {
    throw new XlsxError("failed to build sharedStrings.xml: " + e.message);
  }
}

function __buildContentTypesXml(sheetCount: i64): string throws XlsxError {
  try {
    let xb = new XmlBuilder();
    xb.declaration();
    __xmlOpen(xb, "Types", { xmlns: __NS_CONTENT_TYPES });
    __xmlEmpty(xb, "Default", {
      Extension: "rels",
      ContentType: "application/vnd.openxmlformats-package.relationships+xml",
    });
    __xmlEmpty(xb, "Default", {
      Extension: "xml",
      ContentType: "application/xml",
    });
    __xmlEmpty(xb, "Override", {
      PartName: "/xl/workbook.xml",
      ContentType:
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml",
    });
    __xmlEmpty(xb, "Override", {
      PartName: "/xl/styles.xml",
      ContentType:
        "application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml",
    });
    __xmlEmpty(xb, "Override", {
      PartName: "/xl/sharedStrings.xml",
      ContentType:
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml",
    });
    for (let i: i64 = 1; i <= sheetCount; i++) {
      __xmlEmpty(xb, "Override", {
        PartName: `/xl/worksheets/sheet${i}.xml`,
        ContentType:
          "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml",
      });
    }
    xb.close();
    return xb.build();
  } catch (e) {
    throw new XlsxError("failed to build [Content_Types].xml: " + e.message);
  }
}

function __buildRootRelsXml(): string throws XlsxError {
  try {
    let xb = new XmlBuilder();
    xb.declaration();
    __xmlOpen(xb, "Relationships", { xmlns: __NS_PKG_REL });
    __xmlEmpty(xb, "Relationship", {
      Id: "rId1",
      Type: __REL_OFFICE_DOC,
      Target: "xl/workbook.xml",
    });
    xb.close();
    return xb.build();
  } catch (e) {
    throw new XlsxError("failed to build _rels/.rels: " + e.message);
  }
}

function __buildWorkbookXml(
  names: Ref<string[]>,
  date1904: boolean,
): string throws XlsxError {
  try {
    let xb = new XmlBuilder();
    xb.declaration();
    __xmlOpen(xb, "workbook", { xmlns: __NS_MAIN, "xmlns:r": __NS_REL });
    if (date1904) {
      __xmlEmpty(xb, "workbookPr", { date1904: "1" });
    }
    xb.open("sheets");
    for (let i: i64 = 0; i < (names.length as i64); i++) {
      __xmlEmpty(xb, "sheet", {
        name: __cleanXmlText(names[i as usize]!),
        sheetId: String(i + 1),
        "r:id": `rId${i + 1}`,
      });
    }
    xb.close();
    xb.close();
    return xb.build();
  } catch (e) {
    throw new XlsxError("failed to build workbook.xml: " + e.message);
  }
}

function __buildWorkbookRelsXml(sheetCount: i64): string throws XlsxError {
  try {
    let xb = new XmlBuilder();
    xb.declaration();
    __xmlOpen(xb, "Relationships", { xmlns: __NS_PKG_REL });
    for (let i: i64 = 1; i <= sheetCount; i++) {
      __xmlEmpty(xb, "Relationship", {
        Id: `rId${i}`,
        Type: __REL_WORKSHEET,
        Target: `worksheets/sheet${i}.xml`,
      });
    }
    __xmlEmpty(xb, "Relationship", {
      Id: `rId${sheetCount + 1}`,
      Type: __REL_STYLES,
      Target: "styles.xml",
    });
    __xmlEmpty(xb, "Relationship", {
      Id: `rId${sheetCount + 2}`,
      Type: __REL_SHARED_STRINGS,
      Target: "sharedStrings.xml",
    });
    xb.close();
    return xb.build();
  } catch (e) {
    throw new XlsxError("failed to build workbook.xml.rels: " + e.message);
  }
}

function __cellDisplayWidth(cell: Ref<XlsxCell>): i64 {
  if (cell === null || cell === undefined) return 0;
  if (typeof cell === "string") {
    let best: i64 = 0;
    for (const line of cell.split("\n")) {
      const len = line.length as i64;
      if (len > best) best = len;
    }
    return best;
  }
  if (typeof cell === "boolean") return 5;
  if (typeof cell === "number") return String(cell).length as i64;
  return 10;
}

function __computeWidths(
  rows: Ref<XlsxCell[][]>,
  explicit: Ref<f64[]>,
  autoWidth: boolean,
): f64[] {
  let maxCols: i64 = explicit.length as i64;
  for (const row of rows) {
    if ((row.length as i64) > maxCols) maxCols = row.length as i64;
  }
  if (maxCols === 0) return [];
  let widths: f64[] = [];
  for (let c: i64 = 0; c < maxCols; c++) {
    if (c < (explicit.length as i64)) {
      const w = explicit[c as usize]!;
      if (Number.isFinite(w) && w > 0.0) {
        widths.push(w);
        continue;
      }
    }
    if (autoWidth) {
      let best: i64 = 0;
      for (const row of rows) {
        if (c < (row.length as i64)) {
          const w = __cellDisplayWidth(row[c as usize]);
          if (w > best) best = w;
        }
      }
      let calc = (best + 2) as f64;
      if (calc < 8.0) calc = 8.0;
      if (calc > 60.0) calc = 60.0;
      widths.push(calc);
    } else {
      widths.push(0.0);
    }
  }
  return widths;
}

function __buildSheetXml(
  sheet: Ref<XlsxSheetInput>,
  styles: Mut<__StyleRegistry>,
  ss: Mut<__SharedStrings>,
  date1904: boolean,
  defaultDateFormat: string | undefined,
): string throws XlsxError {
  const dateFmt = sheet.dateFormat ?? defaultDateFormat;
  const dateNumFmtId =
    dateFmt !== undefined && dateFmt !== ""
      ? __registerNumFmt(styles, dateFmt)
      : 14;
  const dateStyleId = __registerXf(styles, dateNumFmtId, 0, 0);

  let headerStyleId: i64 = -1;
  let headerDateStyleId: i64 = -1;
  const hs = sheet.headerStyle.clone();
  if (hs !== undefined && hs !== false) {
    let bold = true;
    let italic = false;
    let size: f64 = 11.0;
    let fontColor = "";
    let fillColor = "";
    if (typeof hs !== "boolean") {
      bold = hs.bold ?? true;
      italic = hs.italic ?? false;
      size = hs.fontSize ?? 11.0;
      if (!Number.isFinite(size) || size <= 0.0)
        throw new XlsxError("headerStyle.fontSize must be a positive number");
      if (hs.fontColor !== undefined && hs.fontColor !== "") {
        fontColor = __normalizeColor(hs.fontColor);
      }
      if (hs.fillColor !== undefined && hs.fillColor !== "") {
        fillColor = __normalizeColor(hs.fillColor);
      }
    }
    const fontId = __registerFont(styles, bold, italic, size, fontColor);
    const fillId = __registerFill(styles, fillColor);
    headerStyleId = __registerXf(styles, 0, fontId, fillId);
    headerDateStyleId = __registerXf(styles, dateNumFmtId, fontId, fillId);
  }

  const emptyWidths: f64[] = [];
  const widths = __computeWidths(
    sheet.rows,
    sheet.widths ?? emptyWidths,
    sheet.autoWidth === true,
  );
  let hasCols = false;
  for (const w of widths) {
    if (w > 0.0) {
      hasCols = true;
      break;
    }
  }

  try {
    let xb = new XmlBuilder();
    xb.declaration();
    const wsAttrs: Record<string, string> = { xmlns: __NS_MAIN };
    xb.open("worksheet", wsAttrs);
    if (hasCols) {
      xb.open("cols");
      for (let c: i64 = 0; c < (widths.length as i64); c++) {
        const w = widths[c as usize]!;
        if (w > 0.0) {
          const colAttrs: Record<string, string> = {
            min: String(c + 1),
            max: String(c + 1),
            width: String(w),
            customWidth: "1",
          };
          xb.empty("col", colAttrs);
        }
      }
      xb.close();
    }
    xb.open("sheetData");
    let r: i64 = 0;
    for (const row of sheet.rows) {
      const isHeader = r === 0 && headerStyleId >= 0;
      const rowAttrs: Record<string, string> = { r: String(r + 1) };
      xb.open("row", rowAttrs);
      let c: i64 = 0;
      for (const cell of row) {
        if (cell === null || cell === undefined) {
          c += 1;
          continue;
        }
        const ref = __colToLetters(c) + String(r + 1);
        if (typeof cell === "string") {
          // Always store strings in the shared string table, never as formulas.
          const idx = __internString(ss, cell);
          let attrs: Record<string, string> = { r: ref, t: "s" };
          if (isHeader) attrs["s"] = String(headerStyleId);
          xb.open("c", attrs);
          xb.element("v", {}, String(idx));
          xb.close();
        } else if (typeof cell === "boolean") {
          let attrs: Record<string, string> = { r: ref, t: "b" };
          if (isHeader) attrs["s"] = String(headerStyleId);
          xb.open("c", attrs);
          xb.element("v", {}, cell ? "1" : "0");
          xb.close();
        } else if (typeof cell === "number") {
          const num = cell as f64;
          if (!Number.isFinite(num)) {
            c += 1;
            continue;
          }
          let attrs: Record<string, string> = { r: ref };
          if (isHeader) attrs["s"] = String(headerStyleId);
          xb.open("c", attrs);
          xb.element("v", {}, String(num));
          xb.close();
        } else {
          // Date
          const serial = __dateToSerial(cell, date1904);
          if (!Number.isFinite(serial)) {
            throw new XlsxError("invalid Date cell value");
          }
          const sId = isHeader ? headerDateStyleId : dateStyleId;
          const dateAttrs: Record<string, string> = {
            r: ref,
            s: String(sId),
          };
          xb.open("c", dateAttrs);
          xb.element("v", {}, String(serial));
          xb.close();
        }
        c += 1;
      }
      xb.close();
      r += 1;
    }
    xb.close();
    xb.close();
    return xb.build();
  } catch (e) {
    if (e instanceof XlsxError) throw e;
    throw new XlsxError("failed to build worksheet XML: " + e.message);
  }
}

// Write one or more sheets to .xlsx bytes (Uint8Array / u8[]).
export function writeXlsx(
  sheets: Ref<XlsxSheetInput[]>,
  options: XlsxWriteOptions = {},
): u8[] throws XlsxError {
  if (sheets.length === 0)
    throw new XlsxError("workbook must contain at least one sheet");
  const date1904 = options.date1904 === true;
  let seen = new Set<string>();
  let names: string[] = [];
  for (const s of sheets) {
    __validateSheetName(s.name, seen);
    names.push(s.name.clone());
  }

  let styles = __createStyleRegistry();
  let ss: __SharedStrings = {
    list: [],
    index: new Map<string, i64>(),
    total: 0,
  };

  const enc = new TextEncoder();
  let zipItems: ZipPackEntry[] = [];

  // Build worksheet XMLs first so styles and shared strings are fully populated.
  let sheetXmls: string[] = [];
  for (const s of sheets) {
    sheetXmls.push(
      __buildSheetXml(s, styles, ss, date1904, options.dateFormat),
    );
  }

  const sheetCount = sheets.length as i64;
  zipItems.push({
    path: "[Content_Types].xml",
    data: enc.encode(__buildContentTypesXml(sheetCount)),
  });
  zipItems.push({
    path: "_rels/.rels",
    data: enc.encode(__buildRootRelsXml()),
  });
  zipItems.push({
    path: "xl/workbook.xml",
    data: enc.encode(__buildWorkbookXml(names, date1904)),
  });
  zipItems.push({
    path: "xl/_rels/workbook.xml.rels",
    data: enc.encode(__buildWorkbookRelsXml(sheetCount)),
  });
  zipItems.push({
    path: "xl/styles.xml",
    data: enc.encode(__buildStylesXml(styles)),
  });
  zipItems.push({
    path: "xl/sharedStrings.xml",
    data: enc.encode(__buildSharedStringsXml(ss)),
  });
  for (let i: i64 = 0; i < sheetCount; i++) {
    zipItems.push({
      path: `xl/worksheets/sheet${i + 1}.xml`,
      data: enc.encode(sheetXmls[i as usize]!),
    });
  }

  try {
    return packEntries(zipItems);
  } catch (e) {
    throw new XlsxError("failed to pack xlsx archive: " + e.message);
  }
}

// Write a single sheet of rows to .xlsx bytes (Uint8Array / u8[]).
export function toXlsx(
  rows: Ref<XlsxCell[][]>,
  options: XlsxWriteOptions = {},
): u8[] throws XlsxError {
  const sheet: XlsxSheetInput = {
    name: options.sheetName ?? "Sheet1",
    rows: rows.clone(),
    widths: options.widths !== undefined ? options.widths.clone() : undefined,
    autoWidth: options.autoWidth,
    headerStyle: options.headerStyle,
    dateFormat: options.dateFormat,
  };
  return writeXlsx([sheet], { date1904: options.date1904 });
}

// ---------------------------------------------------------------------------
// Reading .xlsx workbooks
// ---------------------------------------------------------------------------

function __localName(name: string): string {
  const colon = name.indexOf(":");
  return colon < 0 ? name : name.slice(colon + 1);
}

function __attr(ev: Ref<XmlEvent>, local: string): string | null {
  for (const a of ev.attributes) {
    if (a.name === local || __localName(a.name) === local) return a.value;
  }
  return null;
}

function __normalizeZipPath(path: string): string {
  let p = path.replaceAll("\\", "/");
  while (p.startsWith("/")) p = p.slice(1);
  let parts: string[] = [];
  for (const seg of p.split("/")) {
    if (seg === "" || seg === ".") continue;
    if (seg === "..") {
      if (parts.length > 0) parts.pop();
    } else {
      parts.push(seg);
    }
  }
  return parts.join("/");
}

function __resolveRelTarget(baseDir: string, target: string): string {
  if (target.startsWith("/")) return __normalizeZipPath(target);
  if (baseDir === "") return __normalizeZipPath(target);
  return __normalizeZipPath(baseDir + "/" + target);
}

function __dirOf(path: string): string {
  const slash = path.lastIndexOf("/");
  return slash < 0 ? "" : path.slice(0, slash);
}

function __baseOf(path: string): string {
  const slash = path.lastIndexOf("/");
  return slash < 0 ? path : path.slice(slash + 1);
}

function __parseXmlSafe(
  bytes: Ref<u8[]>,
  maxDepth: i64,
  partName: string,
): XmlEvent[] throws XlsxError {
  const text = new TextDecoder().decode(bytes);
  let events: XmlEvent[] = [];
  try {
    events = parseXml(text);
  } catch (e) {
    throw new XlsxError(`invalid XML in ${partName}: ${e.message}`);
  }
  let depth: i64 = 0;
  for (const ev of events) {
    if (ev.kind === "open") {
      depth += 1;
      if (depth > maxDepth) {
        throw new XlsxError(
          `${partName} exceeds maximum XML nesting depth (${maxDepth})`,
        );
      }
    } else if (ev.kind === "close") {
      depth -= 1;
    }
  }
  return events;
}

function __parseRels(
  bytes: Ref<u8[]>,
  maxDepth: i64,
  partName: string,
): [Map<string, string>, Map<string, string>] throws XlsxError {
  const events = __parseXmlSafe(bytes, maxDepth, partName);
  let byId = new Map<string, string>();
  let byType = new Map<string, string>();
  for (const ev of events) {
    if (ev.kind === "open" && __localName(ev.name) === "Relationship") {
      const id = __attr(ev, "Id");
      const target = __attr(ev, "Target");
      const typ = __attr(ev, "Type");
      if (id !== null && target !== null) byId.set(id, target.clone());
      if (typ !== null && target !== null && !byType.has(typ)) {
        byType.set(typ, target);
      }
    }
  }
  return [byId, byType];
}

// Check whether a built-in Excel numFmtId is a date/time format.
function __isBuiltinDateFmt(id: i64): boolean {
  return (id >= 14 && id <= 22) || (id >= 45 && id <= 47);
}

// Inspect a custom Excel number format string to decide whether it formats dates/times.
function __isCustomDateFmt(code: string): boolean {
  const n = code.length as i64;
  let i: i64 = 0;
  let inQuote = false;
  let inBracket = false;
  let bracketBuf = "";
  let cleaned = "";
  while (i < n) {
    const ch = code.charAt(i);
    if (inQuote) {
      if (ch === '"') inQuote = false;
      i += 1;
      continue;
    }
    if (inBracket) {
      if (ch === "]") {
        inBracket = false;
        const low = bracketBuf.toLowerCase();
        // Elapsed time brackets like [h], [hh], [m], [mm], [s], [ss] are time formats.
        if (
          low === "h" ||
          low === "hh" ||
          low === "m" ||
          low === "mm" ||
          low === "s" ||
          low === "ss"
        ) {
          return true;
        }
        bracketBuf = "";
      } else {
        bracketBuf += ch;
      }
      i += 1;
      continue;
    }
    if (ch === "\\") {
      i += 2;
      continue;
    }
    if (ch === "_" || ch === "*") {
      i += 2;
      continue;
    }
    if (ch === '"') {
      inQuote = true;
      i += 1;
      continue;
    }
    if (ch === "[") {
      inBracket = true;
      bracketBuf = "";
      i += 1;
      continue;
    }
    cleaned += ch;
    i += 1;
  }
  const low = cleaned.toLowerCase();
  if (low === "general" || low === "@") return false;
  // Look for date/time token letters y, m, d, h, s.
  for (let j: i64 = 0; j < (low.length as i64); j++) {
    const c = low.charAt(j);
    if (c === "y" || c === "m" || c === "d" || c === "h" || c === "s") {
      return true;
    }
  }
  return false;
}

// Parse xl/styles.xml and return a boolean[] indexed by cell style index `s`
// indicating whether that style represents a date/time format.
function __parseStyles(
  bytes: Ref<u8[]>,
  maxDepth: i64,
  partName: string,
): boolean[] throws XlsxError {
  const events = __parseXmlSafe(bytes, maxDepth, partName);
  let customFmts = new Map<i64, string>();
  let xfNumFmts: i64[] = [];
  let inCellXfs = false;

  for (const ev of events) {
    const lname = __localName(ev.name);
    if (ev.kind === "open") {
      if (lname === "numFmt") {
        const idStr = __attr(ev, "numFmtId");
        const code = __attr(ev, "formatCode");
        if (idStr !== null && code !== null) {
          const id = parseInt(idStr, 10);
          if (id !== null) customFmts.set(id, code);
        }
      } else if (lname === "cellXfs") {
        inCellXfs = true;
      } else if (lname === "xf" && inCellXfs) {
        const nfStr = __attr(ev, "numFmtId");
        const nfId = nfStr !== null ? (parseInt(nfStr, 10) ?? 0) : 0;
        xfNumFmts.push(nfId);
      }
    } else if (ev.kind === "close") {
      if (lname === "cellXfs") inCellXfs = false;
    }
  }

  let isDate: boolean[] = [];
  for (const nfId of xfNumFmts) {
    if (__isBuiltinDateFmt(nfId)) {
      isDate.push(true);
    } else {
      const custom = customFmts.get(nfId);
      isDate.push(custom !== undefined && __isCustomDateFmt(custom));
    }
  }
  return isDate;
}

function __parseSharedStrings(
  bytes: Ref<u8[]>,
  maxDepth: i64,
  partName: string,
): string[] throws XlsxError {
  const events = __parseXmlSafe(bytes, maxDepth, partName);
  let out: string[] = [];
  let inSi = false;
  let inT = false;
  let phoneticDepth: i64 = 0;
  let buf = "";

  for (const ev of events) {
    const lname = __localName(ev.name);
    if (ev.kind === "open") {
      if (lname === "si") {
        inSi = true;
        buf = "";
      } else if (inSi && lname === "rPh") {
        phoneticDepth += 1;
      } else if (inSi && phoneticDepth === 0 && lname === "t") {
        inT = true;
      }
    } else if (ev.kind === "close") {
      if (lname === "si" && inSi) {
        out.push(buf);
        buf = "";
        inSi = false;
      } else if (lname === "rPh" && phoneticDepth > 0) {
        phoneticDepth -= 1;
      } else if (lname === "t") {
        inT = false;
      }
    } else if (
      (ev.kind === "text" || ev.kind === "cdata") &&
      inT &&
      phoneticDepth === 0
    ) {
      buf += ev.text;
    }
  }
  return out;
}

type __SheetMeta = {
  name: string;
  relId: string;
};

function __parseWorkbook(
  bytes: Ref<u8[]>,
  maxDepth: i64,
  partName: string,
): [boolean, __SheetMeta[]] throws XlsxError {
  const events = __parseXmlSafe(bytes, maxDepth, partName);
  let date1904 = false;
  let sheets: __SheetMeta[] = [];

  for (const ev of events) {
    if (ev.kind === "open") {
      const lname = __localName(ev.name);
      if (lname === "workbookPr") {
        const d1904 = __attr(ev, "date1904");
        if (d1904 === "1" || d1904 === "true") date1904 = true;
      } else if (lname === "sheet") {
        const name = __attr(ev, "name");
        const relId = __attr(ev, "id");
        if (name !== null && relId !== null) {
          sheets.push({ name, relId });
        }
      }
    }
  }
  return [date1904, sheets];
}

function __parseWorksheet(
  bytes: Ref<u8[]>,
  sharedStrings: Ref<string[]>,
  dateStyles: Ref<boolean[]>,
  date1904: boolean,
  maxDepth: i64,
  maxCells: i64,
  partName: string,
): XlsxValue[][] throws XlsxError {
  const events = __parseXmlSafe(bytes, maxDepth, partName);
  let cellRows: i64[] = [];
  let cellCols: i64[] = [];
  let cellVals: XlsxValue[] = [];
  let maxRow: i64 = -1;
  let maxCol: i64 = -1;
  let cellCount: i64 = 0;

  let curRow: i64 = -1;
  let curCol: i64 = -1;
  let inCell = false;
  let cellRow: i64 = -1;
  let cellCol: i64 = -1;
  let cellType = "";
  let cellStyle: i64 = -1;

  let inV = false;
  let hasV = false;
  let vBuf = "";
  let inIs = false;
  let inIsT = false;
  let isPhoneticDepth: i64 = 0;
  let isBuf = "";

  for (const ev of events) {
    const lname = __localName(ev.name);
    if (ev.kind === "open") {
      if (lname === "row") {
        const rAttr = __attr(ev, "r");
        if (rAttr !== null) {
          const parsed = parseInt(rAttr, 10);
          curRow = parsed !== null && parsed > 0 ? parsed - 1 : curRow + 1;
        } else {
          curRow += 1;
        }
        curCol = -1;
      } else if (lname === "c") {
        inCell = true;
        cellType = __attr(ev, "t") ?? "";
        const sAttr = __attr(ev, "s");
        cellStyle = sAttr !== null ? (parseInt(sAttr, 10) ?? -1) : -1;
        const refAttr = __attr(ev, "r");
        if (refAttr !== null) {
          const rc = __parseCellRef(refAttr);
          if (rc[0] >= 0 && rc[1] >= 0) {
            cellRow = rc[0];
            cellCol = rc[1];
          } else {
            cellRow = curRow >= 0 ? curRow : 0;
            cellCol = curCol + 1;
          }
        } else {
          cellRow = curRow >= 0 ? curRow : 0;
          cellCol = curCol + 1;
        }
        curCol = cellCol;
        inV = false;
        hasV = false;
        vBuf = "";
        inIs = false;
        inIsT = false;
        isPhoneticDepth = 0;
        isBuf = "";
      } else if (inCell && lname === "v") {
        inV = true;
        hasV = true;
        vBuf = "";
      } else if (inCell && lname === "is") {
        inIs = true;
        isBuf = "";
      } else if (inIs && lname === "rPh") {
        isPhoneticDepth += 1;
      } else if (inIs && isPhoneticDepth === 0 && lname === "t") {
        inIsT = true;
      }
    } else if (ev.kind === "close") {
      if (lname === "v") {
        inV = false;
      } else if (lname === "is") {
        inIs = false;
        inIsT = false;
        isPhoneticDepth = 0;
      } else if (lname === "rPh" && isPhoneticDepth > 0) {
        isPhoneticDepth -= 1;
      } else if (lname === "t" && inIsT) {
        inIsT = false;
      } else if (lname === "c" && inCell) {
        inCell = false;
        let val: XlsxValue = null;
        if (cellType === "s") {
          if (hasV) {
            const idx = parseInt(vBuf.trim(), 10);
            if (
              idx === null ||
              idx < 0 ||
              idx >= (sharedStrings.length as i64)
            ) {
              throw new XlsxError(
                `${partName}: shared string index ${JSON.stringify(vBuf)} out of range`,
              );
            }
            val = sharedStrings[idx as usize]!.clone();
          }
        } else if (cellType === "inlineStr") {
          val = isBuf;
        } else if (cellType === "str") {
          val = hasV ? vBuf : "";
        } else if (cellType === "b") {
          if (hasV) {
            const trimmed = vBuf.trim().toLowerCase();
            val = trimmed === "1" || trimmed === "true";
          }
        } else if (cellType === "e") {
          val = hasV && vBuf !== "" ? vBuf : null;
        } else if (cellType === "d") {
          if (hasV && vBuf.trim() !== "") {
            const parsedMs = Date.parse(vBuf.trim());
            val = parsedMs !== undefined ? new Date(parsedMs) : vBuf.trim();
          }
        } else {
          // Default numeric (t="" or t="n"), including cached numeric formula results.
          if (hasV && vBuf.trim() !== "") {
            const num = parseFloat(vBuf.trim());
            if (num !== null && Number.isFinite(num)) {
              const isDate =
                cellStyle >= 0 &&
                cellStyle < (dateStyles.length as i64) &&
                dateStyles[cellStyle as usize]!;
              val = isDate ? __serialToDate(num, date1904) : num;
            }
          }
        }

        if (val !== null) {
          cellCount += 1;
          if (cellCount > maxCells) {
            throw new XlsxError(
              `${partName} exceeds maximum cell count (${maxCells})`,
            );
          }
          if (cellRow > maxRow) maxRow = cellRow;
          if (cellCol > maxCol) maxCol = cellCol;
          // Guard against sparse coordinates causing huge dense allocation.
          if (
            maxRow + 1 > maxCells ||
            maxCol + 1 > maxCells ||
            (maxRow + 1) * (maxCol + 1) > maxCells
          ) {
            throw new XlsxError(
              `${partName} grid dimensions (${maxRow + 1}x${maxCol + 1}) exceed maximum cell count (${maxCells})`,
            );
          }
          cellRows.push(cellRow);
          cellCols.push(cellCol);
          cellVals.push(val);
        }
      }
    } else if (ev.kind === "text" || ev.kind === "cdata") {
      if (inV) vBuf += ev.text;
      else if (inIsT && isPhoneticDepth === 0) isBuf += ev.text;
    }
  }

  if (maxRow < 0 || maxCol < 0) return [];
  let rows: XlsxValue[][] = [];
  for (let r: i64 = 0; r <= maxRow; r++) {
    let row: XlsxValue[] = [];
    for (let c: i64 = 0; c <= maxCol; c++) {
      row.push(null);
    }
    rows.push(row);
  }
  for (let i: i64 = 0; i < (cellVals.length as i64); i++) {
    const r = cellRows[i as usize]!;
    const c = cellCols[i as usize]!;
    rows[r as usize]![c as usize] = cellVals[i as usize]!.clone();
  }
  return rows;
}

// Read an .xlsx workbook from bytes (Uint8Array / u8[]).
export async function readXlsx(
  data: u8[],
  options: XlsxReadOptions = {},
): Promise<XlsxWorkbook> throws XlsxError {
  const maxDepth = options.maxDepth ?? __DEFAULT_MAX_DEPTH;
  const maxCells = options.maxCells ?? __DEFAULT_MAX_CELLS;
  const limits: ZipLimits = {
    maxEntries: options.limits?.maxEntries ?? __DEFAULT_MAX_ENTRIES,
    maxBytes: options.limits?.maxBytes ?? __DEFAULT_MAX_BYTES,
    maxRatio: options.limits?.maxRatio ?? __DEFAULT_MAX_RATIO,
  };

  let files = new Map<string, u8[]>();
  try {
    for await (const entry of entries(data, limits)) {
      if (entry.type === "file") {
        files.set(__normalizeZipPath(entry.path), entry.data);
      }
    }
  } catch (e) {
    throw new XlsxError("invalid xlsx zip archive: " + e.message);
  }

  // Locate workbook.xml via _rels/.rels if present, falling back to xl/workbook.xml.
  let workbookPath = "xl/workbook.xml";
  const rootRels = files.get("_rels/.rels");
  if (rootRels !== undefined) {
    const rels = __parseRels(rootRels, maxDepth, "_rels/.rels");
    const target = rels[1].get(__REL_OFFICE_DOC);
    if (target !== undefined) {
      workbookPath = __resolveRelTarget("", target);
    }
  }

  const workbookBytes = files.get(workbookPath);
  if (workbookBytes === undefined) {
    throw new XlsxError(`missing workbook part: ${workbookPath}`);
  }

  const wbDir = __dirOf(workbookPath);
  const wbFile = __baseOf(workbookPath);
  const wbRelsPath =
    wbDir === "" ? `_rels/${wbFile}.rels` : `${wbDir}/_rels/${wbFile}.rels`;
  let wbRelsById = new Map<string, string>();
  let wbRelsByType = new Map<string, string>();
  const wbRelsBytes = files.get(wbRelsPath);
  if (wbRelsBytes !== undefined) {
    const parsedRels = __parseRels(wbRelsBytes, maxDepth, wbRelsPath);
    wbRelsById = parsedRels[0];
    wbRelsByType = parsedRels[1];
  }

  // Shared strings (optional).
  let sharedStrings: string[] = [];
  const ssTarget = wbRelsByType.get(__REL_SHARED_STRINGS);
  const ssPath =
    ssTarget !== undefined
      ? __resolveRelTarget(wbDir, ssTarget)
      : wbDir === ""
        ? "sharedStrings.xml"
        : `${wbDir}/sharedStrings.xml`;
  const ssBytes = files.get(ssPath);
  if (ssBytes !== undefined) {
    sharedStrings = __parseSharedStrings(ssBytes, maxDepth, ssPath);
  }

  // Styles (optional).
  let dateStyles: boolean[] = [];
  const stylesTarget = wbRelsByType.get(__REL_STYLES);
  const stylesPath =
    stylesTarget !== undefined
      ? __resolveRelTarget(wbDir, stylesTarget)
      : wbDir === ""
        ? "styles.xml"
        : `${wbDir}/styles.xml`;
  const stylesBytes = files.get(stylesPath);
  if (stylesBytes !== undefined) {
    dateStyles = __parseStyles(stylesBytes, maxDepth, stylesPath);
  }

  const wbParsed = __parseWorkbook(workbookBytes, maxDepth, workbookPath);
  const date1904 = wbParsed[0];
  const sheetMetas = wbParsed[1];

  let sheets: XlsxSheet[] = [];
  for (let i: i64 = 0; i < (sheetMetas.length as i64); i++) {
    const meta = sheetMetas[i as usize]!.clone();
    const relTarget = wbRelsById.get(meta.relId);
    const sheetPath =
      relTarget !== undefined
        ? __resolveRelTarget(wbDir, relTarget)
        : wbDir === ""
          ? `worksheets/sheet${i + 1}.xml`
          : `${wbDir}/worksheets/sheet${i + 1}.xml`;
    const sheetBytes = files.get(sheetPath);
    if (sheetBytes === undefined) {
      throw new XlsxError(
        `missing worksheet part ${sheetPath} for sheet ${JSON.stringify(meta.name)}`,
      );
    }
    const rows = __parseWorksheet(
      sheetBytes,
      sharedStrings,
      dateStyles,
      date1904,
      maxDepth,
      maxCells,
      sheetPath,
    );
    sheets.push({ name: meta.name.clone(), rows });
  }

  return { sheets, date1904 };
}

// Alias for readXlsx matching std:csv / std:xml naming conventions.
export async function parseXlsx(
  data: u8[],
  options: XlsxReadOptions = {},
): Promise<XlsxWorkbook> throws XlsxError {
  return await readXlsx(data, options);
}

// Read a single sheet's rows by name (or the first sheet if sheetName is omitted).
export async function readSheet(
  data: u8[],
  sheetName?: string,
  options: XlsxReadOptions = {},
): Promise<XlsxValue[][]> throws XlsxError {
  const wb = await readXlsx(data, options);
  if (wb.sheets.length === 0)
    throw new XlsxError("workbook contains no sheets");
  if (sheetName === undefined) return wb.sheets[0]!.rows.clone();
  for (const s of wb.sheets) {
    if (s.name === sheetName) return s.rows.clone();
  }
  throw new XlsxError(`sheet ${JSON.stringify(sheetName)} not found`);
}
