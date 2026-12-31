// case: xlsx_roundtrip_multi_sheet
// Round-trip write and read of a multi-sheet workbook with strings, numbers, booleans,
// null/undefined empty cells, and dates in the 1900 date system (including pre-March-1900
// Lotus leap-year boundary dates and a custom dateFormat).
// expect: false 2 Sales Meta
// expect: str:Name|str:Count|str:Price|str:Active|str:When|null
// expect: str:<A & "B" 'C'>|num:42|num:3.14|bool:true|date:2025-06-15T12:30:00.000Z|str:[  padded  ]
// expect: str:café|num:-7|null|bool:false|date:1970-01-01T00:00:00.000Z|str:ok!
// expect: date:1900-01-01T00:00:00.000Z|date:1900-02-28T00:00:00.000Z|date:1900-03-01T00:00:00.000Z
// expect: sheet2:3
import { parseXlsx, readSheet, writeXlsx, type XlsxValue } from "std:xlsx";

function fmt(v: Ref<XlsxValue>): string {
  if (v === null) return "null";
  if (typeof v === "string") {
    return v.startsWith(" ") || v.endsWith(" ")
      ? "str:[" + v + "]"
      : "str:" + v;
  }
  if (typeof v === "boolean") return "bool:" + (v ? "true" : "false");
  if (typeof v === "number") return "num:" + String(v);
  return "date:" + v.toISOString();
}

function fmtRow(row: Ref<XlsxValue[]>): string {
  let parts: string[] = [];
  for (const v of row) parts.push(fmt(v));
  return parts.join("|");
}

async function main() {
  try {
    const bytes = writeXlsx([
      {
        name: "Sales",
        rows: [
          ["Name", "Count", "Price", "Active", "When", null],
          [
            "<A & \"B\" 'C'>",
            42,
            3.14,
            true,
            new Date(Date.UTC(2025, 5, 15, 12, 30, 0)),
            "  padded  ",
          ],
          [
            "café",
            -7,
            undefined,
            false,
            new Date(Date.UTC(1970, 0, 1, 0, 0, 0)),
            "ok\u0000!",
          ],
        ],
      },
      {
        name: "Meta",
        dateFormat: "yyyy-mm-dd hh:mm",
        rows: [
          [
            new Date(Date.UTC(1900, 0, 1)),
            new Date(Date.UTC(1900, 1, 28)),
            new Date(Date.UTC(1900, 2, 1)),
          ],
        ],
      },
    ]);

    const wb = await parseXlsx(bytes.clone());
    console.log(
      wb.date1904,
      wb.sheets.length,
      wb.sheets[0]!.name,
      wb.sheets[1]!.name,
    );
    for (const row of wb.sheets[0]!.rows) console.log(fmtRow(row));
    console.log(fmtRow(wb.sheets[1]!.rows[0]!));
    const metaRows = await readSheet(bytes, "Meta");
    console.log("sheet2:" + String(metaRows[0]!.length));
  } catch (e) {
    console.log("ERR", e.message);
  }
}

// case: xlsx_date1904_system
// Round-trip dates using the 1904 date system (workbookPr date1904="1").
// expect: true Sheet1
// expect: 1904-01-01T00:00:00.000Z|1970-01-01T00:00:00.000Z|2025-06-15T06:00:00.000Z
import { readXlsx, toXlsx, type XlsxValue } from "std:xlsx";

function fmtDates(row: Ref<XlsxValue[]>): string {
  let parts: string[] = [];
  for (const v of row) {
    if (v instanceof Date) parts.push(v.toISOString());
    else parts.push("not-date");
  }
  return parts.join("|");
}

async function main() {
  try {
    const bytes = toXlsx(
      [
        [
          new Date(Date.UTC(1904, 0, 1)),
          new Date(Date.UTC(1970, 0, 1)),
          new Date(Date.UTC(2025, 5, 15, 6, 0, 0)),
        ],
      ],
      { date1904: true },
    );
    const wb = await readXlsx(bytes);
    console.log(wb.date1904, wb.sheets[0]!.name);
    console.log(fmtDates(wb.sheets[0]!.rows[0]!));
  } catch (e) {
    console.log("ERR", e.message);
  }
}

// case: xlsx_widths_and_header_style
// Column widths (explicit and autoWidth) and header styles (boolean and custom) are written
// into the worksheet cols and styles.xml parts.
// expect: true true true true true true true true
import { readEntry } from "std:zip";
import { writeXlsx } from "std:xlsx";

async function main() {
  try {
    const bytes = writeXlsx([
      {
        name: "DefaultHeader",
        widths: [20, 12],
        autoWidth: true,
        headerStyle: true,
        rows: [
          ["Item", "Qty", "Long Description Column"],
          ["Widget", 5, "A much longer description value"],
        ],
      },
      {
        name: "CustomHeader",
        headerStyle: {
          bold: true,
          italic: true,
          fontSize: 13,
          fontColor: "#FFFFFF",
          fillColor: "1F4E78",
        },
        rows: [
          ["Col1", "Col2"],
          [1, 2],
        ],
      },
    ]);

    const dec = new TextDecoder();
    const s1Raw = await readEntry(bytes.clone(), "xl/worksheets/sheet1.xml");
    const stRaw = await readEntry(bytes, "xl/styles.xml");
    const s1 = dec.decode(s1Raw!);
    const st = dec.decode(stRaw!);
    console.log(
      s1.includes("<cols>"),
      s1.includes('width="20"'),
      s1.includes('customWidth="1"'),
      st.includes("<b/>"),
      st.includes("<i/>"),
      st.includes('val="13"'),
      st.includes('rgb="FFFFFFFF"'),
      st.includes('rgb="FF1F4E78"'),
    );
  } catch (e) {
    console.log("ERR", e.message);
  }
}

// case: xlsx_formula_injection_safety
// Text values starting with '=', '+', '-', '@' are always stored as shared strings, never as
// formula <f> elements, and round-trip verbatim as strings.
// expect: false true
// expect: =SUM(A1:A10)|+1+2|-cmd|@SUM(1,2)
import { readEntry } from "std:zip";
import { readXlsx, toXlsx, type XlsxValue } from "std:xlsx";

function fmtStrings(row: Ref<XlsxValue[]>): string {
  let parts: string[] = [];
  for (const v of row) parts.push(typeof v === "string" ? v : "NON_STRING");
  return parts.join("|");
}

async function main() {
  try {
    const bytes = toXlsx([["=SUM(A1:A10)", "+1+2", "-cmd", "@SUM(1,2)"]]);
    const sheetRaw = await readEntry(bytes.clone(), "xl/worksheets/sheet1.xml");
    const sheetXml = new TextDecoder().decode(sheetRaw!);
    console.log(sheetXml.includes("<f>"), sheetXml.includes('t="s"'));

    const wb = await readXlsx(bytes);
    console.log(fmtStrings(wb.sheets[0]!.rows[0]!));
  } catch (e) {
    console.log("ERR", e.message);
  }
}

// case: xlsx_read_ooxml_features
// Reads inline strings (including rich text while ignoring phonetic rPh runs), cached formula
// values (numeric, string, boolean, uncached null), built-in and custom date formats, and
// non-date custom currency formats.
// expect: str:inline hello|str:rich text|num:42.5|str:hi!|bool:true|null
// expect: date:2025-01-01T00:00:00.000Z|date:2025-01-01T00:00:00.000Z|num:1234.5|date:1900-01-01T00:00:00.000Z|date:1900-02-28T00:00:00.000Z|date:1900-03-01T00:00:00.000Z
import { packEntries } from "std:zip";
import { readXlsx, type XlsxValue } from "std:xlsx";

function fmt(v: Ref<XlsxValue>): string {
  if (v === null) return "null";
  if (typeof v === "string") {
    return v.startsWith(" ") || v.endsWith(" ")
      ? "str:[" + v + "]"
      : "str:" + v;
  }
  if (typeof v === "boolean") return "bool:" + (v ? "true" : "false");
  if (typeof v === "number") return "num:" + String(v);
  return "date:" + v.toISOString();
}

function fmtRow(row: Ref<XlsxValue[]>): string {
  let parts: string[] = [];
  for (const v of row) parts.push(fmt(v));
  return parts.join("|");
}

async function main() {
  try {
    const enc = new TextEncoder();
    const workbookXml = `<?xml version="1.0" encoding="UTF-8"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets><sheet name="Data" sheetId="1" r:id="rId1"/></sheets>
</workbook>`;
    const relsXml = `<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>`;
    const stylesXml = `<?xml version="1.0" encoding="UTF-8"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <numFmts count="2">
    <numFmt numFmtId="164" formatCode="[$-409]yyyy/mm/dd"/>
    <numFmt numFmtId="165" formatCode="#,##0.00 &quot;USD&quot;"/>
  </numFmts>
  <cellXfs count="4">
    <xf numFmtId="0"/>
    <xf numFmtId="14"/>
    <xf numFmtId="164"/>
    <xf numFmtId="165"/>
  </cellXfs>
</styleSheet>`;
    const sheetXml = `<?xml version="1.0" encoding="UTF-8"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1">
      <c r="A1" t="inlineStr"><is><t>inline hello</t></is></c>
      <c r="B1" t="inlineStr"><is><r><t>rich </t></r><r><t>text</t></r><rPh sb="0" eb="1"><t>IGNORED</t></rPh></is></c>
      <c r="C1"><f>10+32.5</f><v>42.5</v></c>
      <c r="D1" t="str"><f>"hi"&amp;"!"</f><v>hi!</v></c>
      <c r="E1" t="b"><f>1=1</f><v>1</v></c>
      <c r="F1"><f>1+1</f></c>
    </row>
    <row r="2">
      <c r="A2" s="1"><v>45658</v></c>
      <c r="B2" s="2"><v>45658</v></c>
      <c r="C2" s="3"><v>1234.5</v></c>
      <c r="D2" s="1"><v>1</v></c>
      <c r="E2" s="1"><v>59</v></c>
      <c r="F2" s="1"><v>61</v></c>
    </row>
  </sheetData>
</worksheet>`;

    const bytes = packEntries([
      { path: "xl/workbook.xml", data: enc.encode(workbookXml) },
      { path: "xl/_rels/workbook.xml.rels", data: enc.encode(relsXml) },
      { path: "xl/styles.xml", data: enc.encode(stylesXml) },
      { path: "xl/worksheets/sheet1.xml", data: enc.encode(sheetXml) },
    ]);

    const wb = await readXlsx(bytes);
    console.log(fmtRow(wb.sheets[0]!.rows[0]!));
    console.log(fmtRow(wb.sheets[0]!.rows[1]!));
  } catch (e) {
    console.log("ERR", e.message);
  }
}

// case: xlsx_limits_and_errors
// Refuses invalid sheet names, XML DTDs, excessive XML nesting depth, cell count caps, and zip
// entry limits.
// expect: empty:true
// expect: dup:true
// expect: dtd:true
// expect: depth:true
// expect: cells:true
// expect: entries:true
import { packEntries } from "std:zip";
import { readXlsx, toXlsx, writeXlsx } from "std:xlsx";

async function main() {
  try {
    let emptyErr = false;
    try {
      const _b = writeXlsx([{ name: "", rows: [["a"]] }]);
    } catch (_e) {
      emptyErr = true;
    }
    console.log("empty:" + String(emptyErr));

    let dupErr = false;
    try {
      const _b = writeXlsx([
        { name: "Sheet1", rows: [["a"]] },
        { name: "sheet1", rows: [["b"]] },
      ]);
    } catch (_e) {
      dupErr = true;
    }
    console.log("dup:" + String(dupErr));

    const enc = new TextEncoder();
    const dtdZip = packEntries([
      {
        path: "xl/workbook.xml",
        data: enc.encode(
          '<!DOCTYPE workbook [<!ENTITY x "boom">]><workbook><sheets/></workbook>',
        ),
      },
    ]);
    let dtdErr = false;
    try {
      const _wb = await readXlsx(dtdZip);
    } catch (_e) {
      dtdErr = true;
    }
    console.log("dtd:" + String(dtdErr));

    const valid = toXlsx([
      ["a", "b", "c"],
      [1, 2, 3],
    ]);

    let depthErr = false;
    try {
      const _wb = await readXlsx(valid.clone(), { maxDepth: 2 });
    } catch (_e) {
      depthErr = true;
    }
    console.log("depth:" + String(depthErr));

    let cellsErr = false;
    try {
      const _wb = await readXlsx(valid.clone(), { maxCells: 3 });
    } catch (_e) {
      cellsErr = true;
    }
    console.log("cells:" + String(cellsErr));

    let entriesErr = false;
    try {
      const _wb = await readXlsx(valid, { limits: { maxEntries: 2 } });
    } catch (_e) {
      entriesErr = true;
    }
    console.log("entries:" + String(entriesErr));
  } catch (e) {
    console.log("ERR", e.message);
  }
}
