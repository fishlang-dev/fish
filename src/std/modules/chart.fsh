import { Image, ImageError } from "std:image";

export type ChartKind = "line" | "bar" | "area" | "scatter";
export type ChartTheme = "light" | "dark" | "auto";

export type ChartPoint = {
  x: f64;
  y: f64;
  label?: string;
};

export type ChartSeries = {
  name: string;
  values?: f64[];
  points?: ChartPoint[];
  color?: string;
};

export type ChartSpec = {
  kind: ChartKind;
  series: ChartSeries[];
  labels?: string[];
  title?: string;
  subtitle?: string;
  xLabel?: string;
  yLabel?: string;
  description?: string;
  width?: i64;
  height?: i64;
  theme?: ChartTheme;
  showLegend?: boolean;
  showGrid?: boolean;
  showPoints?: boolean;
  yMin?: f64;
  yMax?: f64;
  xMin?: f64;
  xMax?: f64;
  id?: string;
};

// Thrown when chart data, dimensions, colors, or options are invalid.
export class ChartError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ChartError";
  }
}

// Colorblind-safe Okabe-Ito inspired palettes with strong contrast in light and dark modes.
const __LIGHT_PALETTE: string[] = [
  "#0072B2",
  "#D55E00",
  "#009E73",
  "#CC79A7",
  "#E69F00",
  "#56B4E9",
  "#332288",
  "#882255",
];

const __DARK_PALETTE: string[] = [
  "#56B4E9",
  "#F59E0B",
  "#34D399",
  "#F472B6",
  "#FB923C",
  "#A78BFA",
  "#38BDF8",
  "#FACC15",
];

type __ThemeColors = {
  bg: string;
  plotBg: string;
  fg: string;
  muted: string;
  grid: string;
  axis: string;
};

function __themeColors(dark: boolean): __ThemeColors {
  if (dark) {
    return {
      bg: "#0f172a",
      plotBg: "#1e293b",
      fg: "#f8fafc",
      muted: "#cbd5e1",
      grid: "#334155",
      axis: "#64748b",
    };
  }
  return {
    bg: "#ffffff",
    plotBg: "#f8fafc",
    fg: "#0f172a",
    muted: "#475569",
    grid: "#e2e8f0",
    axis: "#94a3b8",
  };
}

// Escape XML/HTML special characters and strip disallowed XML 1.0 control bytes.
function __escapeXml(text: string): string {
  let out = "";
  for (let i: i64 = 0; i < (text.length as i64); i++) {
    const ch = text.slice(i, i + 1);
    const code = text.charCodeAt(i as usize) as i64;
    if (code < 0x20 && code !== 0x09 && code !== 0x0a && code !== 0x0d) {
      continue;
    }
    if (ch === "&") out += "&amp;";
    else if (ch === "<") out += "&lt;";
    else if (ch === ">") out += "&gt;";
    else if (ch === '"') out += "&quot;";
    else if (ch === "'") out += "&#39;";
    else out += ch;
  }
  return out;
}

function __isHexDigit(code: i64): boolean {
  return (
    (code >= 48 && code <= 57) ||
    (code >= 65 && code <= 70) ||
    (code >= 97 && code <= 102)
  );
}

function __hexVal(code: i64): i64 {
  if (code >= 48 && code <= 57) return code - 48;
  if (code >= 65 && code <= 70) return code - 55;
  return code - 87;
}

function __namedColorHex(lower: string): string | null {
  if (lower === "black") return "#000000";
  if (lower === "white") return "#ffffff";
  if (lower === "red") return "#ef4444";
  if (lower === "green") return "#16a34a";
  if (lower === "blue") return "#2563eb";
  if (lower === "orange") return "#ea580c";
  if (lower === "purple") return "#9333ea";
  if (lower === "teal") return "#0d9488";
  if (lower === "gray" || lower === "grey") return "#64748b";
  if (lower === "yellow") return "#eab308";
  if (lower === "cyan") return "#06b6d4";
  if (lower === "magenta") return "#d946ef";
  if (lower === "pink") return "#ec4899";
  if (lower === "indigo") return "#4f46e5";
  if (lower === "navy") return "#1e3a8a";
  if (lower === "amber") return "#f59e0b";
  if (lower === "emerald") return "#10b981";
  return null;
}

// Validate a CSS color string strictly as #rgb, #rrggbb, #rrggbbaa, or a known safe name.
function __validateColor(raw: string): string throws ChartError {
  const s = raw.trim();
  if (s.startsWith("#")) {
    const n = s.length as i64;
    if (n !== 4 && n !== 7 && n !== 9) {
      throw new ChartError("Invalid chart color: '" + raw + "'");
    }
    for (let i: i64 = 1; i < n; i++) {
      if (!__isHexDigit(s.charCodeAt(i as usize) as i64)) {
        throw new ChartError("Invalid chart color: '" + raw + "'");
      }
    }
    return s;
  }
  const named = __namedColorHex(s.toLowerCase());
  if (named !== null) return named;
  throw new ChartError(
    "Invalid chart color: '" +
      raw +
      "' (use #rgb, #rrggbb, #rrggbbaa, or a basic color name)",
  );
}

function __parseRgba(hex: string, alphaOverride: i64 = -1): u8[] {
  const s = hex.startsWith("#")
    ? hex
    : (__namedColorHex(hex.toLowerCase()) ?? "#000000");
  const n = s.length as i64;
  let r: i64 = 0;
  let g: i64 = 0;
  let b: i64 = 0;
  let a: i64 = 255;
  if (n === 4) {
    r = __hexVal(s.charCodeAt(1 as usize) as i64) * 17;
    g = __hexVal(s.charCodeAt(2 as usize) as i64) * 17;
    b = __hexVal(s.charCodeAt(3 as usize) as i64) * 17;
  } else if (n === 7 || n === 9) {
    r =
      (__hexVal(s.charCodeAt(1 as usize) as i64) << 4) |
      __hexVal(s.charCodeAt(2 as usize) as i64);
    g =
      (__hexVal(s.charCodeAt(3 as usize) as i64) << 4) |
      __hexVal(s.charCodeAt(4 as usize) as i64);
    b =
      (__hexVal(s.charCodeAt(5 as usize) as i64) << 4) |
      __hexVal(s.charCodeAt(6 as usize) as i64);
    if (n === 9) {
      a =
        (__hexVal(s.charCodeAt(7 as usize) as i64) << 4) |
        __hexVal(s.charCodeAt(8 as usize) as i64);
    }
  }
  if (alphaOverride >= 0) a = alphaOverride;
  return [r as u8, g as u8, b as u8, a as u8];
}

function __validateId(id: string): string throws ChartError {
  if (id.length === 0 || (id.length as i64) > 64) {
    throw new ChartError("Chart id must be 1 to 64 characters");
  }
  for (let i: i64 = 0; i < (id.length as i64); i++) {
    const c = id.charCodeAt(i as usize) as i64;
    const letter = (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
    const digit = c >= 48 && c <= 57;
    const extra = c === 45 || c === 95;
    if (i === 0 && !letter) {
      throw new ChartError("Chart id must start with an ASCII letter");
    }
    if (!letter && !digit && !extra) {
      throw new ChartError("Chart id contains invalid character");
    }
  }
  return id;
}

// Heckbert nice-number rounding to 1, 2, 5 * 10^n.
function __niceNum(range: f64, round: boolean): f64 {
  const exp = Math.floor(Math.log10(range));
  const pow10 = Math.pow(10.0, exp);
  const frac = range / pow10;
  let nice: f64;
  if (round) {
    if (frac < 1.5) nice = 1.0;
    else if (frac < 3.0) nice = 2.0;
    else if (frac < 7.0) nice = 5.0;
    else nice = 10.0;
  } else {
    if (frac <= 1.0) nice = 1.0;
    else if (frac <= 2.0) nice = 2.0;
    else if (frac <= 5.0) nice = 5.0;
    else nice = 10.0;
  }
  return nice * pow10;
}

type __AxisScale = {
  min: f64;
  max: f64;
  step: f64;
  ticks: f64[];
};

function __computeAxisScale(
  rawMin: f64,
  rawMax: f64,
  targetTicks: i64,
  lockMin: boolean,
  lockMax: boolean,
): __AxisScale {
  let lo = rawMin;
  let hi = rawMax;
  if (lo > hi) {
    const tmp = lo;
    lo = hi;
    hi = tmp;
  }
  const rawSpan = hi - lo;
  if (!Number.isFinite(rawSpan)) {
    const ticks: f64[] = lo < 0.0 && hi > 0.0 ? [lo, 0.0, hi] : [lo, hi];
    return { min: lo, max: hi, step: 1.0, ticks };
  }
  if (rawSpan < 1e-12) {
    if (Math.abs(lo) < 1e-12) {
      lo = 0.0;
      hi = 1.0;
    } else {
      const pad = Math.abs(lo) * 0.1;
      if (!lockMin && Number.isFinite(lo - pad)) lo = lo - pad;
      if (!lockMax && Number.isFinite(hi + pad)) hi = hi + pad;
      if (!Number.isFinite(hi - lo) || hi - lo < 1e-12) {
        if (Number.isFinite(lo + 1.0)) hi = lo + 1.0;
      }
    }
  }
  const span = hi - lo;
  if (!Number.isFinite(span) || span <= 0.0) {
    const ticks: f64[] = lo < 0.0 && hi > 0.0 ? [lo, 0.0, hi] : [lo, hi];
    return { min: lo, max: hi, step: 1.0, ticks };
  }
  const desired = targetTicks < 2 ? 2 : targetTicks;
  const niceRange = __niceNum(span, false);
  const step = __niceNum(niceRange / ((desired - 1) as f64), true);
  if (!Number.isFinite(step) || step <= 0.0) {
    const ticks: f64[] = lo < 0.0 && hi > 0.0 ? [lo, 0.0, hi] : [lo, hi];
    return { min: lo, max: hi, step: 1.0, ticks };
  }
  const candMin = lockMin ? lo : Math.floor(lo / step) * step;
  const candMax = lockMax ? hi : Math.ceil(hi / step) * step;
  const tickMin = Number.isFinite(candMin) ? candMin : lo;
  const tickMax = Number.isFinite(candMax) ? candMax : hi;

  let ticks: f64[] = [];
  const start = Math.ceil((tickMin - step * 1e-9) / step) * step;
  if (Number.isFinite(start)) {
    let cur = start;
    let guard: i64 = 0;
    while (Number.isFinite(cur) && cur <= tickMax + step * 1e-9 && guard < 32) {
      const val = Math.abs(cur) < step * 1e-9 ? 0.0 : cur;
      ticks.push(val);
      cur += step;
      guard += 1;
    }
  }
  if (ticks.length < 2) {
    ticks =
      tickMin < 0.0 && tickMax > 0.0
        ? [tickMin, 0.0, tickMax]
        : [tickMin, tickMax];
  }
  return { min: tickMin, max: tickMax, step, ticks };
}

function __formatNumber(v: f64, step: f64): string {
  if (!Number.isFinite(v)) return "0";
  const cleaned = Math.abs(v) < 1e-12 ? 0.0 : v;
  const absV = Math.abs(cleaned);
  if (absV >= 1e15) {
    return String(cleaned);
  }
  if (absV >= 1000000000.0) {
    return __formatFixed(cleaned / 1000000000.0, 2) + "B";
  }
  if (absV >= 1000000.0) {
    return __formatFixed(cleaned / 1000000.0, 2) + "M";
  }
  let decimals: i64 = 0;
  if (step > 0.0 && step < 1.0) {
    const d = Math.ceil(-Math.log10(step)) as i64;
    decimals = d < 0 ? 0 : d > 6 ? 6 : d;
  } else if (Math.abs(cleaned - Math.round(cleaned)) > 1e-9) {
    decimals = 2;
  }
  return __formatFixed(cleaned, decimals);
}

function __formatFixed(v: f64, maxDecimals: i64): string {
  if (!Number.isFinite(v)) return "0";
  const neg = v < 0.0;
  const absV = neg ? -v : v;
  if (maxDecimals <= 0) {
    if (absV >= 9e15) return String(v);
    const n = Math.round(absV) as i64;
    if (n === 0) return "0";
    return (neg ? "-" : "") + String(n);
  }
  const scale = Math.pow(10.0, maxDecimals as f64);
  if (!Number.isFinite(absV * scale) || absV * scale >= 9e15) {
    return String(v);
  }
  const rounded = Math.round(absV * scale) as i64;
  if (rounded === 0) return "0";
  const div = Math.round(scale) as i64;
  const intPart = rounded / div;
  let fracPart = rounded % div;
  if (fracPart === 0) {
    return (neg ? "-" : "") + String(intPart);
  }
  let fracStr = String(fracPart);
  while ((fracStr.length as i64) < maxDecimals) {
    fracStr = "0" + fracStr;
  }
  while (fracStr.endsWith("0")) {
    fracStr = fracStr.slice(0, (fracStr.length as i64) - 1);
  }
  return (neg ? "-" : "") + String(intPart) + "." + fracStr;
}

function __fmtCoord(v: f64): string {
  return __formatFixed(v, 2);
}

type __NormSeries = {
  name: string;
  xs: f64[];
  ys: f64[];
  customColor: string | null;
  minY: f64;
  maxY: f64;
};

type __ChartLayout = {
  kind: ChartKind;
  theme: ChartTheme;
  width: i64;
  height: i64;
  title: string;
  subtitle: string;
  xLabel: string;
  yLabel: string;
  description: string;
  id: string;
  showLegend: boolean;
  showGrid: boolean;
  showPoints: boolean;
  categoricalX: boolean;
  categories: string[];
  series: __NormSeries[];
  xScale: __AxisScale;
  yScale: __AxisScale;
  plotX: f64;
  plotY: f64;
  plotW: f64;
  plotH: f64;
  titleY: f64;
  subtitleY: f64;
  legendY: f64;
};

function __kindLabel(kind: ChartKind): string {
  if (kind === "line") return "Line chart";
  if (kind === "bar") return "Bar chart";
  if (kind === "area") return "Area chart";
  return "Scatter chart";
}

function __computeLayout(
  spec: Ref<ChartSpec>,
): __ChartLayout throws ChartError {
  const kind = spec.kind;
  if (
    kind !== "line" &&
    kind !== "bar" &&
    kind !== "area" &&
    kind !== "scatter"
  ) {
    throw new ChartError("Unsupported chart kind");
  }
  const width = spec.width ?? 640;
  const height = spec.height ?? 400;
  if (width < 60 || width > 8192 || height < 60 || height > 8192) {
    throw new ChartError(
      "Chart dimensions must be between 60 and 8192 pixels, got " +
        String(width) +
        "x" +
        String(height),
    );
  }
  if (spec.series.length === 0) {
    throw new ChartError("Chart must contain at least one series");
  }
  const theme: ChartTheme = spec.theme ?? "light";
  if (theme !== "light" && theme !== "dark" && theme !== "auto") {
    throw new ChartError("Invalid chart theme");
  }
  let chartId = "";
  if (spec.id !== null) {
    chartId = __validateId(spec.id);
  }
  if (spec.yMin !== null && !Number.isFinite(spec.yMin)) {
    throw new ChartError("Chart yMin must be a finite number");
  }
  if (spec.yMax !== null && !Number.isFinite(spec.yMax)) {
    throw new ChartError("Chart yMax must be a finite number");
  }
  if (spec.xMin !== null && !Number.isFinite(spec.xMin)) {
    throw new ChartError("Chart xMin must be a finite number");
  }
  if (spec.xMax !== null && !Number.isFinite(spec.xMax)) {
    throw new ChartError("Chart xMax must be a finite number");
  }
  if (spec.yMin !== null && spec.yMax !== null && spec.yMin >= spec.yMax) {
    throw new ChartError("Chart yMin must be less than yMax");
  }
  if (spec.xMin !== null && spec.xMax !== null && spec.xMin >= spec.xMax) {
    throw new ChartError("Chart xMin must be less than xMax");
  }

  let normSeries: __NormSeries[] = [];
  let hasExplicitPoints = false;
  let hasData = false;
  let maxLen: i64 = 0;
  let dataMinX: f64 = 0.0;
  let dataMaxX: f64 = 0.0;
  let dataMinY: f64 = 0.0;
  let dataMaxY: f64 = 0.0;

  for (let si: i64 = 0; si < (spec.series.length as i64); si++) {
    const s: Ref<ChartSeries> = spec.series[si as usize]!;
    let customColor: string | null = null;
    if (s.color !== null) {
      customColor = __validateColor(s.color);
    }
    let xs: f64[] = [];
    let ys: f64[] = [];
    let hasSeriesData = false;
    let sMinY: f64 = 0.0;
    let sMaxY: f64 = 0.0;

    if (s.points !== null) {
      hasExplicitPoints = true;
      const pts: Ref<ChartPoint[]> = s.points;
      if (pts.length === 0) {
        throw new ChartError(
          "Series '" + s.name + "' must contain at least one data point",
        );
      }
      for (let i: i64 = 0; i < (pts.length as i64); i++) {
        const p: Ref<ChartPoint> = pts[i as usize]!;
        if (!Number.isFinite(p.x) || !Number.isFinite(p.y)) {
          throw new ChartError(
            "Series '" + s.name + "' contains a non-finite coordinate",
          );
        }
        xs.push(p.x);
        ys.push(p.y);
        if (!hasData) {
          dataMinX = p.x;
          dataMaxX = p.x;
          dataMinY = p.y;
          dataMaxY = p.y;
          hasData = true;
        } else {
          if (p.x < dataMinX) dataMinX = p.x;
          if (p.x > dataMaxX) dataMaxX = p.x;
          if (p.y < dataMinY) dataMinY = p.y;
          if (p.y > dataMaxY) dataMaxY = p.y;
        }
        if (!hasSeriesData) {
          sMinY = p.y;
          sMaxY = p.y;
          hasSeriesData = true;
        } else {
          if (p.y < sMinY) sMinY = p.y;
          if (p.y > sMaxY) sMaxY = p.y;
        }
      }
    } else if (s.values !== null) {
      const vals: Ref<f64[]> = s.values;
      if (vals.length === 0) {
        throw new ChartError(
          "Series '" + s.name + "' must contain at least one value",
        );
      }
      for (let i: i64 = 0; i < (vals.length as i64); i++) {
        const y = vals[i as usize]!;
        if (!Number.isFinite(y)) {
          throw new ChartError(
            "Series '" + s.name + "' contains a non-finite value",
          );
        }
        const x = i as f64;
        xs.push(x);
        ys.push(y);
        if (!hasData) {
          dataMinX = x;
          dataMaxX = x;
          dataMinY = y;
          dataMaxY = y;
          hasData = true;
        } else {
          if (x < dataMinX) dataMinX = x;
          if (x > dataMaxX) dataMaxX = x;
          if (y < dataMinY) dataMinY = y;
          if (y > dataMaxY) dataMaxY = y;
        }
        if (!hasSeriesData) {
          sMinY = y;
          sMaxY = y;
          hasSeriesData = true;
        } else {
          if (y < sMinY) sMinY = y;
          if (y > sMaxY) sMaxY = y;
        }
      }
    } else {
      throw new ChartError(
        "Series '" + s.name + "' must provide either values or points",
      );
    }

    if ((ys.length as i64) > maxLen) maxLen = ys.length as i64;
    normSeries.push({
      name: s.name.clone(),
      xs,
      ys,
      customColor,
      minY: sMinY,
      maxY: sMaxY,
    });
  }

  const categoricalX =
    kind === "bar" || (kind !== "scatter" && !hasExplicitPoints);
  let categories: string[] = [];
  if (categoricalX) {
    for (let i: i64 = 0; i < maxLen; i++) {
      if (spec.labels !== null && i < (spec.labels.length as i64)) {
        categories.push(spec.labels[i as usize]!.clone());
      } else {
        categories.push(String(i + 1));
      }
    }
  }

  // Bar charts include 0 on the Y axis by default so bar heights stay proportional.
  let yLo = dataMinY;
  let yHi = dataMaxY;
  if (kind === "bar" || kind === "area") {
    if (yLo > 0.0) yLo = 0.0;
    if (yHi < 0.0) yHi = 0.0;
  }
  const lockYMin = spec.yMin !== null;
  const lockYMax = spec.yMax !== null;
  if (spec.yMin !== null) yLo = spec.yMin;
  if (spec.yMax !== null) yHi = spec.yMax;
  const yScale = __computeAxisScale(yLo, yHi, 5, lockYMin, lockYMax);

  let xLo = dataMinX;
  let xHi = dataMaxX;
  const lockXMin = spec.xMin !== null;
  const lockXMax = spec.xMax !== null;
  if (spec.xMin !== null) xLo = spec.xMin;
  if (spec.xMax !== null) xHi = spec.xMax;
  const emptyTicks: f64[] = [];
  const xScale: __AxisScale = categoricalX
    ? {
        min: 0.0,
        max: maxLen > 1 ? ((maxLen - 1) as f64) : 1.0,
        step: 1.0,
        ticks: emptyTicks,
      }
    : __computeAxisScale(xLo, xHi, 6, lockXMin, lockXMax);

  const title = spec.title ?? "";
  const subtitle = spec.subtitle ?? "";
  const xLabel = spec.xLabel ?? "";
  const yLabel = spec.yLabel ?? "";
  const showLegend = spec.showLegend ?? normSeries.length > 1;
  const showGrid = spec.showGrid ?? true;
  const showPoints = spec.showPoints ?? (kind === "scatter" || kind === "line");

  let maxYTickChars: i64 = 1;
  for (let i: i64 = 0; i < (yScale.ticks.length as i64); i++) {
    const lbl = __formatNumber(yScale.ticks[i as usize]!, yScale.step);
    if ((lbl.length as i64) > maxYTickChars) maxYTickChars = lbl.length as i64;
  }

  let padTop: f64 = 20.0;
  let titleY: f64 = 0.0;
  let subtitleY: f64 = 0.0;
  if (title.length > 0) {
    titleY = 26.0;
    padTop = 44.0;
  }
  if (subtitle.length > 0) {
    subtitleY = title.length > 0 ? 44.0 : 24.0;
    padTop = subtitleY + 18.0;
  }
  let padBottom: f64 = 32.0;
  if (xLabel.length > 0) padBottom += 22.0;
  let legendY: f64 = 0.0;
  if (showLegend) {
    padBottom += 26.0;
    legendY = (height as f64) - 14.0;
  }
  let padLeft: f64 = 20.0 + (maxYTickChars as f64) * 7.2;
  if (padLeft < 48.0) padLeft = 48.0;
  if (yLabel.length > 0) padLeft += 20.0;
  let padRight: f64 = 24.0;

  // Clamp margins gracefully for compact chart sizes.
  const wf = width as f64;
  const hf = height as f64;
  if (padLeft + padRight > wf - 20.0) {
    const avail = wf - 20.0;
    const scale = avail > 0.0 ? avail / (padLeft + padRight) : 0.0;
    padLeft *= scale;
    padRight *= scale;
  }
  if (padTop + padBottom > hf - 20.0) {
    const avail = hf - 20.0;
    const scale = avail > 0.0 ? avail / (padTop + padBottom) : 0.0;
    padTop *= scale;
    padBottom *= scale;
  }

  const plotX = padLeft;
  const plotY = padTop;
  const plotW = wf - padLeft - padRight;
  const plotH = hf - padTop - padBottom;

  let description: string;
  if (spec.description !== null && spec.description.length > 0) {
    description = spec.description.clone();
  } else {
    let parts: string[] = [];
    const kindName = __kindLabel(kind);
    if (title.length > 0) {
      parts.push(kindName + " titled " + title + ".");
    } else {
      parts.push(kindName + ".");
    }
    if (xLabel.length > 0) parts.push("X-axis: " + xLabel + ".");
    const yAxisName = yLabel.length > 0 ? yLabel : "Values";
    parts.push(
      "Y-axis: " +
        yAxisName +
        " (" +
        __formatNumber(yScale.min, yScale.step) +
        " to " +
        __formatNumber(yScale.max, yScale.step) +
        ").",
    );
    let seriesDesc: string[] = [];
    for (let i: i64 = 0; i < (normSeries.length as i64); i++) {
      const ns: Ref<__NormSeries> = normSeries[i as usize]!;
      const count = ns.ys.length as i64;
      seriesDesc.push(
        ns.name +
          " (" +
          String(count) +
          (count === 1 ? " point, value " : " points, range ") +
          (count === 1
            ? __formatNumber(ns.minY, yScale.step)
            : __formatNumber(ns.minY, yScale.step) +
              " to " +
              __formatNumber(ns.maxY, yScale.step)) +
          ")",
      );
    }
    parts.push(
      String(normSeries.length) + " series: " + seriesDesc.join(", ") + ".",
    );
    description = parts.join(" ");
  }

  return {
    kind,
    theme,
    width,
    height,
    title,
    subtitle,
    xLabel,
    yLabel,
    description,
    id: chartId,
    showLegend,
    showGrid,
    showPoints,
    categoricalX,
    categories,
    series: normSeries,
    xScale,
    yScale,
    plotX,
    plotY,
    plotW,
    plotH,
    titleY,
    subtitleY,
    legendY,
  };
}

function __mapY(layout: Ref<__ChartLayout>, y: f64): f64 {
  const span = layout.yScale.max - layout.yScale.min;
  let frac = 0.0;
  if (Number.isFinite(span)) {
    frac = span > 0.0 ? (y - layout.yScale.min) / span : 0.0;
  } else {
    const halfSpan = layout.yScale.max * 0.5 - layout.yScale.min * 0.5;
    if (Number.isFinite(halfSpan) && halfSpan > 0.0) {
      frac = (y * 0.5 - layout.yScale.min * 0.5) / halfSpan;
    }
  }
  return layout.plotY + layout.plotH - frac * layout.plotH;
}

function __mapNumericX(layout: Ref<__ChartLayout>, x: f64): f64 {
  const span = layout.xScale.max - layout.xScale.min;
  let frac = 0.5;
  if (Number.isFinite(span)) {
    frac = span > 0.0 ? (x - layout.xScale.min) / span : 0.5;
  } else {
    const halfSpan = layout.xScale.max * 0.5 - layout.xScale.min * 0.5;
    if (Number.isFinite(halfSpan) && halfSpan > 0.0) {
      frac = (x * 0.5 - layout.xScale.min * 0.5) / halfSpan;
    }
  }
  return layout.plotX + frac * layout.plotW;
}

function __mapCategoryX(layout: Ref<__ChartLayout>, idx: i64, count: i64): f64 {
  if (layout.kind === "bar") {
    const slotW = layout.plotW / (count as f64);
    return layout.plotX + ((idx as f64) + 0.5) * slotW;
  }
  if (count <= 1) return layout.plotX + layout.plotW * 0.5;
  return layout.plotX + ((idx as f64) / ((count - 1) as f64)) * layout.plotW;
}

function __seriesSvgColor(
  theme: ChartTheme,
  index: i64,
  custom: Ref<string | null>,
): string {
  if (custom !== null) return custom.clone();
  const slot = index % 8;
  if (theme === "auto") return "var(--fc-s" + String(slot) + ")";
  if (theme === "dark") return __DARK_PALETTE[slot as usize]!.clone();
  return __LIGHT_PALETTE[slot as usize]!.clone();
}

function __seriesHexColor(
  dark: boolean,
  index: i64,
  custom: Ref<string | null>,
): string {
  if (custom !== null) return custom.clone();
  const slot = index % 8;
  return dark
    ? __DARK_PALETTE[slot as usize]!.clone()
    : __LIGHT_PALETTE[slot as usize]!.clone();
}

// Render a chart specification to a self-contained, accessible SVG string.
function __renderChartSvgRef(spec: Ref<ChartSpec>): string throws ChartError {
  const layout = __computeLayout(spec);
  const isAuto = layout.theme === "auto";
  const isDark = layout.theme === "dark";
  const light = __themeColors(false);
  const dark = __themeColors(true);

  const bg = isAuto ? "var(--fc-bg)" : isDark ? dark.bg : light.bg;
  const plotBg = isAuto
    ? "var(--fc-plot)"
    : isDark
      ? dark.plotBg
      : light.plotBg;
  const fg = isAuto ? "var(--fc-fg)" : isDark ? dark.fg : light.fg;
  const muted = isAuto ? "var(--fc-muted)" : isDark ? dark.muted : light.muted;
  const grid = isAuto ? "var(--fc-grid)" : isDark ? dark.grid : light.grid;
  const axis = isAuto ? "var(--fc-axis)" : isDark ? dark.axis : light.axis;

  const accessibleTitle =
    layout.title.length > 0 ? layout.title : __kindLabel(layout.kind);

  let out: string[] = [];
  let svgOpen =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' +
    String(layout.width) +
    " " +
    String(layout.height) +
    '" width="' +
    String(layout.width) +
    '" height="' +
    String(layout.height) +
    '" role="img" aria-label="' +
    __escapeXml(accessibleTitle) +
    '"';
  if (layout.id.length > 0) {
    svgOpen +=
      ' id="' +
      layout.id +
      '" aria-labelledby="' +
      layout.id +
      "-title " +
      layout.id +
      '-desc"';
  }
  if (isAuto) {
    svgOpen += ' class="fish-chart"';
  }
  svgOpen += ">";
  out.push(svgOpen);

  // Accessibility: <title> and <desc> as first children of <svg>.
  const titleIdAttr =
    layout.id.length > 0 ? ' id="' + layout.id + '-title"' : "";
  const descIdAttr = layout.id.length > 0 ? ' id="' + layout.id + '-desc"' : "";
  out.push(
    "<title" + titleIdAttr + ">" + __escapeXml(accessibleTitle) + "</title>",
  );
  out.push(
    "<desc" + descIdAttr + ">" + __escapeXml(layout.description) + "</desc>",
  );

  // Auto theme CSS custom properties with prefers-color-scheme: dark support.
  if (isAuto) {
    let css =
      ".fish-chart{--fc-bg:" +
      light.bg +
      ";--fc-plot:" +
      light.plotBg +
      ";--fc-fg:" +
      light.fg +
      ";--fc-muted:" +
      light.muted +
      ";--fc-grid:" +
      light.grid +
      ";--fc-axis:" +
      light.axis;
    for (let i: i64 = 0; i < 8; i++) {
      css += ";--fc-s" + String(i) + ":" + __LIGHT_PALETTE[i as usize]!;
    }
    css +=
      "}@media (prefers-color-scheme: dark){.fish-chart{--fc-bg:" +
      dark.bg +
      ";--fc-plot:" +
      dark.plotBg +
      ";--fc-fg:" +
      dark.fg +
      ";--fc-muted:" +
      dark.muted +
      ";--fc-grid:" +
      dark.grid +
      ";--fc-axis:" +
      dark.axis;
    for (let i: i64 = 0; i < 8; i++) {
      css += ";--fc-s" + String(i) + ":" + __DARK_PALETTE[i as usize]!;
    }
    css += "}}";
    out.push("<style>" + css + "</style>");
  }

  // Background and plot area backdrop.
  out.push('<rect width="100%" height="100%" fill="' + bg + '"/>');
  out.push(
    '<rect x="' +
      __fmtCoord(layout.plotX) +
      '" y="' +
      __fmtCoord(layout.plotY) +
      '" width="' +
      __fmtCoord(layout.plotW) +
      '" height="' +
      __fmtCoord(layout.plotH) +
      '" fill="' +
      plotBg +
      '"/>',
  );

  const fontFamily =
    "system-ui,-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif";

  // Title and subtitle.
  if (layout.title.length > 0) {
    out.push(
      '<text x="' +
        __fmtCoord((layout.width as f64) * 0.5) +
        '" y="' +
        __fmtCoord(layout.titleY) +
        '" text-anchor="middle" font-family="' +
        fontFamily +
        '" font-size="15" font-weight="600" fill="' +
        fg +
        '">' +
        __escapeXml(layout.title) +
        "</text>",
    );
  }
  if (layout.subtitle.length > 0) {
    out.push(
      '<text x="' +
        __fmtCoord((layout.width as f64) * 0.5) +
        '" y="' +
        __fmtCoord(layout.subtitleY) +
        '" text-anchor="middle" font-family="' +
        fontFamily +
        '" font-size="12" fill="' +
        muted +
        '">' +
        __escapeXml(layout.subtitle) +
        "</text>",
    );
  }

  // Horizontal gridlines and Y-axis ticks.
  for (let i: i64 = 0; i < (layout.yScale.ticks.length as i64); i++) {
    const val = layout.yScale.ticks[i as usize]!;
    const py = __mapY(layout, val);
    if (layout.showGrid) {
      out.push(
        '<line x1="' +
          __fmtCoord(layout.plotX) +
          '" y1="' +
          __fmtCoord(py) +
          '" x2="' +
          __fmtCoord(layout.plotX + layout.plotW) +
          '" y2="' +
          __fmtCoord(py) +
          '" stroke="' +
          grid +
          '" stroke-width="1"/>',
      );
    }
    out.push(
      '<line x1="' +
        __fmtCoord(layout.plotX - 4.0) +
        '" y1="' +
        __fmtCoord(py) +
        '" x2="' +
        __fmtCoord(layout.plotX) +
        '" y2="' +
        __fmtCoord(py) +
        '" stroke="' +
        axis +
        '" stroke-width="1"/>',
    );
    out.push(
      '<text x="' +
        __fmtCoord(layout.plotX - 8.0) +
        '" y="' +
        __fmtCoord(py + 4.0) +
        '" text-anchor="end" font-family="' +
        fontFamily +
        '" font-size="11" fill="' +
        muted +
        '">' +
        __escapeXml(__formatNumber(val, layout.yScale.step)) +
        "</text>",
    );
  }

  // X-axis ticks (categorical or numeric).
  const axisBottomY = layout.plotY + layout.plotH;
  if (layout.categoricalX) {
    const n = layout.categories.length as i64;
    const maxLabels = (layout.plotW / 44.0) as i64;
    const step =
      maxLabels > 0 && n > maxLabels ? (n + maxLabels - 1) / maxLabels : 1;
    for (let i: i64 = 0; i < n; i += step) {
      const px = __mapCategoryX(layout, i, n);
      out.push(
        '<line x1="' +
          __fmtCoord(px) +
          '" y1="' +
          __fmtCoord(axisBottomY) +
          '" x2="' +
          __fmtCoord(px) +
          '" y2="' +
          __fmtCoord(axisBottomY + 4.0) +
          '" stroke="' +
          axis +
          '" stroke-width="1"/>',
      );
      out.push(
        '<text x="' +
          __fmtCoord(px) +
          '" y="' +
          __fmtCoord(axisBottomY + 18.0) +
          '" text-anchor="middle" font-family="' +
          fontFamily +
          '" font-size="11" fill="' +
          muted +
          '">' +
          __escapeXml(layout.categories[i as usize]!) +
          "</text>",
      );
    }
  } else {
    for (let i: i64 = 0; i < (layout.xScale.ticks.length as i64); i++) {
      const val = layout.xScale.ticks[i as usize]!;
      const px = __mapNumericX(layout, val);
      if (layout.showGrid && layout.kind === "scatter") {
        out.push(
          '<line x1="' +
            __fmtCoord(px) +
            '" y1="' +
            __fmtCoord(layout.plotY) +
            '" x2="' +
            __fmtCoord(px) +
            '" y2="' +
            __fmtCoord(axisBottomY) +
            '" stroke="' +
            grid +
            '" stroke-width="1"/>',
        );
      }
      out.push(
        '<line x1="' +
          __fmtCoord(px) +
          '" y1="' +
          __fmtCoord(axisBottomY) +
          '" x2="' +
          __fmtCoord(px) +
          '" y2="' +
          __fmtCoord(axisBottomY + 4.0) +
          '" stroke="' +
          axis +
          '" stroke-width="1"/>',
      );
      out.push(
        '<text x="' +
          __fmtCoord(px) +
          '" y="' +
          __fmtCoord(axisBottomY + 18.0) +
          '" text-anchor="middle" font-family="' +
          fontFamily +
          '" font-size="11" fill="' +
          muted +
          '">' +
          __escapeXml(__formatNumber(val, layout.xScale.step)) +
          "</text>",
      );
    }
  }

  // Axis lines.
  out.push(
    '<line x1="' +
      __fmtCoord(layout.plotX) +
      '" y1="' +
      __fmtCoord(layout.plotY) +
      '" x2="' +
      __fmtCoord(layout.plotX) +
      '" y2="' +
      __fmtCoord(axisBottomY) +
      '" stroke="' +
      axis +
      '" stroke-width="1.2"/>',
  );
  out.push(
    '<line x1="' +
      __fmtCoord(layout.plotX) +
      '" y1="' +
      __fmtCoord(axisBottomY) +
      '" x2="' +
      __fmtCoord(layout.plotX + layout.plotW) +
      '" y2="' +
      __fmtCoord(axisBottomY) +
      '" stroke="' +
      axis +
      '" stroke-width="1.2"/>',
  );

  // Data rendering for each of the 4 chart kinds.
  const numSeries = layout.series.length as i64;
  const baselineVal =
    layout.yScale.min > 0.0
      ? layout.yScale.min
      : layout.yScale.max < 0.0
        ? layout.yScale.max
        : 0.0;
  const baselineY = __mapY(layout, baselineVal);

  if (layout.kind === "bar") {
    const nCats = layout.categories.length as i64;
    const slotW = layout.plotW / (nCats as f64);
    const groupW = slotW * 0.74;
    const innerGap = numSeries > 1 ? 2.0 : 0.0;
    const barW =
      (groupW - innerGap * ((numSeries - 1) as f64)) / (numSeries as f64);
    const safeBarW = barW > 1.0 ? barW : 1.0;

    for (let si: i64 = 0; si < numSeries; si++) {
      const s: Ref<__NormSeries> = layout.series[si as usize]!;
      const col = __seriesSvgColor(layout.theme, si, s.customColor);
      out.push('<g data-series="' + __escapeXml(s.name) + '">');
      for (let i: i64 = 0; i < (s.ys.length as i64); i++) {
        const val = s.ys[i as usize]!;
        const slotLeft =
          layout.plotX + (i as f64) * slotW + (slotW - groupW) * 0.5;
        const bx = slotLeft + (si as f64) * (safeBarW + innerGap);
        const vy = __mapY(layout, val);
        const top = vy < baselineY ? vy : baselineY;
        const bh = Math.abs(baselineY - vy);
        out.push(
          '<rect x="' +
            __fmtCoord(bx) +
            '" y="' +
            __fmtCoord(top) +
            '" width="' +
            __fmtCoord(safeBarW) +
            '" height="' +
            __fmtCoord(bh) +
            '" fill="' +
            col +
            '" rx="2"/>',
        );
      }
      out.push("</g>");
    }
  } else if (layout.kind === "area" || layout.kind === "line") {
    const nCats = layout.categories.length as i64;
    for (let si: i64 = 0; si < numSeries; si++) {
      const s: Ref<__NormSeries> = layout.series[si as usize]!;
      const col = __seriesSvgColor(layout.theme, si, s.customColor);
      let ptsStr: string[] = [];
      let pxs: f64[] = [];
      let pys: f64[] = [];
      for (let i: i64 = 0; i < (s.ys.length as i64); i++) {
        const px = layout.categoricalX
          ? __mapCategoryX(layout, i, nCats)
          : __mapNumericX(layout, s.xs[i as usize]!);
        const py = __mapY(layout, s.ys[i as usize]!);
        pxs.push(px);
        pys.push(py);
        ptsStr.push(__fmtCoord(px) + "," + __fmtCoord(py));
      }
      out.push('<g data-series="' + __escapeXml(s.name) + '">');
      if (layout.kind === "area" && pxs.length >= 2) {
        const firstX = pxs[0]!;
        const lastX = pxs[pxs.length - 1]!;
        let poly =
          __fmtCoord(firstX) +
          "," +
          __fmtCoord(baselineY) +
          " " +
          ptsStr.join(" ") +
          " " +
          __fmtCoord(lastX) +
          "," +
          __fmtCoord(baselineY);
        out.push(
          '<polygon points="' +
            poly +
            '" fill="' +
            col +
            '" fill-opacity="0.22"/>',
        );
      }
      if (ptsStr.length >= 2) {
        out.push(
          '<polyline fill="none" stroke="' +
            col +
            '" stroke-width="2.2" stroke-linejoin="round" stroke-linecap="round" points="' +
            ptsStr.join(" ") +
            '"/>',
        );
      }
      if (layout.showPoints || pxs.length === 1) {
        for (let i: i64 = 0; i < (pxs.length as i64); i++) {
          out.push(
            '<circle cx="' +
              __fmtCoord(pxs[i as usize]!) +
              '" cy="' +
              __fmtCoord(pys[i as usize]!) +
              '" r="3.5" fill="' +
              col +
              '" stroke="' +
              bg +
              '" stroke-width="1.2"/>',
          );
        }
      }
      out.push("</g>");
    }
  } else {
    // scatter
    for (let si: i64 = 0; si < numSeries; si++) {
      const s: Ref<__NormSeries> = layout.series[si as usize]!;
      const col = __seriesSvgColor(layout.theme, si, s.customColor);
      out.push('<g data-series="' + __escapeXml(s.name) + '">');
      for (let i: i64 = 0; i < (s.ys.length as i64); i++) {
        const px = __mapNumericX(layout, s.xs[i as usize]!);
        const py = __mapY(layout, s.ys[i as usize]!);
        out.push(
          '<circle cx="' +
            __fmtCoord(px) +
            '" cy="' +
            __fmtCoord(py) +
            '" r="4.2" fill="' +
            col +
            '" fill-opacity="0.85" stroke="' +
            bg +
            '" stroke-width="1"/>',
        );
      }
      out.push("</g>");
    }
  }

  // Axis labels.
  if (layout.xLabel.length > 0) {
    const xLabelY = axisBottomY + 36.0;
    out.push(
      '<text x="' +
        __fmtCoord(layout.plotX + layout.plotW * 0.5) +
        '" y="' +
        __fmtCoord(xLabelY) +
        '" text-anchor="middle" font-family="' +
        fontFamily +
        '" font-size="12" font-weight="500" fill="' +
        fg +
        '">' +
        __escapeXml(layout.xLabel) +
        "</text>",
    );
  }
  if (layout.yLabel.length > 0) {
    const yLabelX: f64 = 16.0;
    const yLabelY = layout.plotY + layout.plotH * 0.5;
    out.push(
      '<text x="' +
        __fmtCoord(yLabelX) +
        '" y="' +
        __fmtCoord(yLabelY) +
        '" text-anchor="middle" font-family="' +
        fontFamily +
        '" font-size="12" font-weight="500" fill="' +
        fg +
        '" transform="rotate(-90 ' +
        __fmtCoord(yLabelX) +
        " " +
        __fmtCoord(yLabelY) +
        ')">' +
        __escapeXml(layout.yLabel) +
        "</text>",
    );
  }

  // Legend.
  if (layout.showLegend) {
    let totalW: f64 = 0.0;
    let itemWidths: f64[] = [];
    for (let si: i64 = 0; si < numSeries; si++) {
      const name = layout.series[si as usize]!.name;
      const iw = 18.0 + (name.length as f64) * 6.8 + 16.0;
      itemWidths.push(iw);
      totalW += iw;
    }
    let lx = ((layout.width as f64) - totalW) * 0.5;
    if (lx < 12.0) lx = 12.0;
    out.push('<g class="fish-chart-legend">');
    for (let si: i64 = 0; si < numSeries; si++) {
      const s: Ref<__NormSeries> = layout.series[si as usize]!;
      const col = __seriesSvgColor(layout.theme, si, s.customColor);
      out.push(
        '<rect x="' +
          __fmtCoord(lx) +
          '" y="' +
          __fmtCoord(layout.legendY - 9.0) +
          '" width="10" height="10" rx="2" fill="' +
          col +
          '"/>',
      );
      out.push(
        '<text x="' +
          __fmtCoord(lx + 15.0) +
          '" y="' +
          __fmtCoord(layout.legendY) +
          '" font-family="' +
          fontFamily +
          '" font-size="11" fill="' +
          fg +
          '">' +
          __escapeXml(s.name) +
          "</text>",
      );
      lx += itemWidths[si as usize]!;
    }
    out.push("</g>");
  }

  out.push("</svg>");
  return out.join("");
}

export function renderChartSvg(spec: ChartSpec): string throws ChartError {
  return __renderChartSvgRef(spec);
}

// Render a chart specification as a trusted Html value for server-side JSX and Jupyter display.
export function renderChartHtml(spec: ChartSpec): Html throws ChartError {
  return Html.raw(__renderChartSvgRef(spec));
}

// ---------------------------------------------------------------------------
// Software RGBA rasterizer + PNG encoder via std:image for email (cid:) and Jupyter.
// ---------------------------------------------------------------------------

function __blendPixel(
  pixels: Mut<u8[]>,
  w: i64,
  h: i64,
  x: i64,
  y: i64,
  rgba: Ref<u8[]>,
): void {
  if (x < 0 || x >= w || y < 0 || y >= h) return;
  const off = ((y * w + x) * 4) as usize;
  const sa = rgba[3]! as i64;
  if (sa === 0) return;
  if (sa === 255) {
    pixels[off] = rgba[0]!;
    pixels[off + 1] = rgba[1]!;
    pixels[off + 2] = rgba[2]!;
    pixels[off + 3] = 255 as u8;
    return;
  }
  const inv = 255 - sa;
  const dr = pixels[off]! as i64;
  const dg = pixels[off + 1]! as i64;
  const db = pixels[off + 2]! as i64;
  pixels[off] = (((rgba[0]! as i64) * sa + dr * inv) / 255) as u8;
  pixels[off + 1] = (((rgba[1]! as i64) * sa + dg * inv) / 255) as u8;
  pixels[off + 2] = (((rgba[2]! as i64) * sa + db * inv) / 255) as u8;
  pixels[off + 3] = 255 as u8;
}

function __fillRect(
  pixels: Mut<u8[]>,
  w: i64,
  h: i64,
  x0: i64,
  y0: i64,
  rw: i64,
  rh: i64,
  rgba: Ref<u8[]>,
): void {
  const xStart = x0 < 0 ? 0 : x0;
  const yStart = y0 < 0 ? 0 : y0;
  const xEnd = x0 + rw > w ? w : x0 + rw;
  const yEnd = y0 + rh > h ? h : y0 + rh;
  for (let y = yStart; y < yEnd; y++) {
    for (let x = xStart; x < xEnd; x++) {
      __blendPixel(pixels, w, h, x, y, rgba);
    }
  }
}

function __fillCircle(
  pixels: Mut<u8[]>,
  w: i64,
  h: i64,
  cx: i64,
  cy: i64,
  r: i64,
  rgba: Ref<u8[]>,
): void {
  const r2 = r * r;
  for (let dy = -r; dy <= r; dy++) {
    for (let dx = -r; dx <= r; dx++) {
      if (dx * dx + dy * dy <= r2) {
        __blendPixel(pixels, w, h, cx + dx, cy + dy, rgba);
      }
    }
  }
}

function __drawLine(
  pixels: Mut<u8[]>,
  w: i64,
  h: i64,
  x0: i64,
  y0: i64,
  x1: i64,
  y1: i64,
  radius: i64,
  rgba: Ref<u8[]>,
): void {
  let x = x0;
  let y = y0;
  const dx = x1 >= x0 ? x1 - x0 : x0 - x1;
  const dy = y1 >= y0 ? y1 - y0 : y0 - y1;
  const sx: i64 = x0 < x1 ? 1 : -1;
  const sy: i64 = y0 < y1 ? 1 : -1;
  let err = dx - dy;
  let steps: i64 = 0;
  const limit = (dx + dy + 2) * 2;
  while (steps <= limit) {
    if (radius <= 0) {
      __blendPixel(pixels, w, h, x, y, rgba);
    } else {
      __fillCircle(pixels, w, h, x, y, radius, rgba);
    }
    if (x === x1 && y === y1) break;
    const e2 = err * 2;
    if (e2 > -dy) {
      err -= dy;
      x += sx;
    }
    if (e2 < dx) {
      err += dx;
      y += sy;
    }
    steps += 1;
  }
}

// Clip line segment to [-radius, w - 1 + radius] x [-radius, h - 1 + radius] in f64
// (Liang-Barsky) before rounding to i64 and rasterizing.
function __drawLineClipped(
  pixels: Mut<u8[]>,
  w: i64,
  h: i64,
  x0: f64,
  y0: f64,
  x1: f64,
  y1: f64,
  radius: i64,
  rgba: Ref<u8[]>,
): void {
  if (
    !Number.isFinite(x0) ||
    !Number.isFinite(y0) ||
    !Number.isFinite(x1) ||
    !Number.isFinite(y1)
  ) {
    return;
  }
  const radF = (radius > 0 ? radius : 0) as f64;
  const minX = -radF;
  const maxX = ((w - 1) as f64) + radF;
  const minY = -radF;
  const maxY = ((h - 1) as f64) + radF;
  const dx = x1 - x0;
  const dy = y1 - y0;
  if (!Number.isFinite(dx) || !Number.isFinite(dy)) return;
  let t0 = 0.0;
  let t1 = 1.0;
  const ps: f64[] = [-dx, dx, -dy, dy];
  const qs: f64[] = [x0 - minX, maxX - x0, y0 - minY, maxY - y0];
  for (let i: usize = 0; i < 4; i++) {
    const p = ps[i]!;
    const q = qs[i]!;
    if (p === 0.0) {
      if (q < 0.0) return;
    } else {
      const r = q / p;
      if (p < 0.0) {
        if (r > t1) return;
        if (r > t0) t0 = r;
      } else {
        if (r < t0) return;
        if (r < t1) t1 = r;
      }
    }
  }
  let cx0 = x0 + t0 * dx;
  let cy0 = y0 + t0 * dy;
  let cx1 = x0 + t1 * dx;
  let cy1 = y0 + t1 * dy;
  if (
    !Number.isFinite(cx0) ||
    !Number.isFinite(cy0) ||
    !Number.isFinite(cx1) ||
    !Number.isFinite(cy1)
  ) {
    return;
  }
  if (cx0 < minX) cx0 = minX;
  if (cx0 > maxX) cx0 = maxX;
  if (cx1 < minX) cx1 = minX;
  if (cx1 > maxX) cx1 = maxX;
  if (cy0 < minY) cy0 = minY;
  if (cy0 > maxY) cy0 = maxY;
  if (cy1 < minY) cy1 = minY;
  if (cy1 > maxY) cy1 = maxY;
  __drawLine(
    pixels,
    w,
    h,
    Math.round(cx0) as i64,
    Math.round(cy0) as i64,
    Math.round(cx1) as i64,
    Math.round(cy1) as i64,
    radius,
    rgba,
  );
}

function __fillAreaSegment(
  pixels: Mut<u8[]>,
  w: i64,
  h: i64,
  x0: f64,
  y0: f64,
  x1: f64,
  y1: f64,
  baseY: f64,
  rgba: Ref<u8[]>,
): void {
  if (
    !Number.isFinite(x0) ||
    !Number.isFinite(y0) ||
    !Number.isFinite(x1) ||
    !Number.isFinite(y1) ||
    !Number.isFinite(baseY)
  ) {
    return;
  }
  let ax = x0;
  let ay = y0;
  let bx = x1;
  let by = y1;
  if (ax > bx) {
    const tx = ax;
    const ty = ay;
    ax = bx;
    ay = by;
    bx = tx;
    by = ty;
  }
  const maxXf = (w - 1) as f64;
  const maxYf = (h - 1) as f64;
  if (bx < 0.0 || ax > maxXf) return;
  const xStartF = ax < 0.0 ? 0.0 : ax;
  const xEndF = bx > maxXf ? maxXf : bx;
  const ix0 = Math.round(xStartF) as i64;
  const ix1 = Math.round(xEndF) as i64;
  const span = bx - ax;
  for (let x = ix0; x <= ix1; x++) {
    const t = span > 1e-6 ? ((x as f64) - ax) / span : 0.0;
    const tc = t < 0.0 ? 0.0 : t > 1.0 ? 1.0 : t;
    const yf = ay + (by - ay) * tc;
    let topF = yf < baseY ? yf : baseY;
    let botF = yf > baseY ? yf : baseY;
    if (botF < 0.0 || topF > maxYf) continue;
    if (topF < 0.0) topF = 0.0;
    if (botF > maxYf) botF = maxYf;
    const top = Math.round(topF) as i64;
    const bot = Math.round(botF) as i64;
    for (let y = top; y <= bot; y++) {
      __blendPixel(pixels, w, h, x, y, rgba);
    }
  }
}

// Compact 5x7 bitmap font for printable ASCII 32..126 (7 rows of 5-bit patterns).
function __glyphRows(code: i64): i64[] {
  if (code === 32) return [0, 0, 0, 0, 0, 0, 0];
  if (code === 33) return [4, 4, 4, 4, 4, 0, 4];
  if (code === 37) return [25, 25, 2, 4, 8, 19, 19];
  if (code === 40) return [2, 4, 8, 8, 8, 4, 2];
  if (code === 41) return [8, 4, 2, 2, 2, 4, 8];
  if (code === 43) return [0, 4, 4, 31, 4, 4, 0];
  if (code === 44) return [0, 0, 0, 0, 4, 4, 8];
  if (code === 45) return [0, 0, 0, 31, 0, 0, 0];
  if (code === 46) return [0, 0, 0, 0, 0, 12, 12];
  if (code === 47) return [1, 2, 2, 4, 8, 8, 16];
  if (code === 48) return [14, 17, 19, 21, 25, 17, 14];
  if (code === 49) return [4, 12, 4, 4, 4, 4, 14];
  if (code === 50) return [14, 17, 1, 2, 4, 8, 31];
  if (code === 51) return [30, 1, 1, 14, 1, 1, 30];
  if (code === 52) return [2, 6, 10, 18, 31, 2, 2];
  if (code === 53) return [31, 16, 30, 1, 1, 17, 14];
  if (code === 54) return [6, 8, 16, 30, 17, 17, 14];
  if (code === 55) return [31, 1, 2, 4, 8, 8, 8];
  if (code === 56) return [14, 17, 17, 14, 17, 17, 14];
  if (code === 57) return [14, 17, 17, 15, 1, 2, 12];
  if (code === 58) return [0, 4, 4, 0, 4, 4, 0];
  // Uppercase A-Z (also used as fallback for lowercase if needed).
  const u = code >= 97 && code <= 122 ? code - 32 : code;
  if (u === 65) return [14, 17, 17, 31, 17, 17, 17];
  if (u === 66) return [30, 17, 17, 30, 17, 17, 30];
  if (u === 67) return [14, 17, 16, 16, 16, 17, 14];
  if (u === 68) return [30, 17, 17, 17, 17, 17, 30];
  if (u === 69) return [31, 16, 16, 30, 16, 16, 31];
  if (u === 70) return [31, 16, 16, 30, 16, 16, 16];
  if (u === 71) return [14, 17, 16, 23, 17, 17, 15];
  if (u === 72) return [17, 17, 17, 31, 17, 17, 17];
  if (u === 73) return [14, 4, 4, 4, 4, 4, 14];
  if (u === 74) return [7, 2, 2, 2, 2, 18, 12];
  if (u === 75) return [17, 18, 20, 24, 20, 18, 17];
  if (u === 76) return [16, 16, 16, 16, 16, 16, 31];
  if (u === 77) return [17, 27, 21, 21, 17, 17, 17];
  if (u === 78) return [17, 25, 21, 19, 17, 17, 17];
  if (u === 79) return [14, 17, 17, 17, 17, 17, 14];
  if (u === 80) return [30, 17, 17, 30, 16, 16, 16];
  if (u === 81) return [14, 17, 17, 17, 21, 18, 13];
  if (u === 82) return [30, 17, 17, 30, 20, 18, 17];
  if (u === 83) return [15, 16, 16, 14, 1, 1, 30];
  if (u === 84) return [31, 4, 4, 4, 4, 4, 4];
  if (u === 85) return [17, 17, 17, 17, 17, 17, 14];
  if (u === 86) return [17, 17, 17, 17, 17, 10, 4];
  if (u === 87) return [17, 17, 17, 21, 21, 27, 17];
  if (u === 88) return [17, 17, 10, 4, 10, 17, 17];
  if (u === 89) return [17, 17, 10, 4, 4, 4, 4];
  if (u === 90) return [31, 1, 2, 4, 8, 16, 31];
  return [0, 0, 0, 0, 0, 0, 0];
}

// align: 0 = left, 1 = center, 2 = right.
function __drawText(
  pixels: Mut<u8[]>,
  w: i64,
  h: i64,
  text: string,
  x: i64,
  y: i64,
  scale: i64,
  align: i64,
  rgba: Ref<u8[]>,
): void {
  const n = text.length as i64;
  if (n === 0) return;
  const charStep = 6 * scale;
  const totalW = n * charStep - scale;
  let startX = x;
  if (align === 1) startX = x - totalW / 2;
  else if (align === 2) startX = x - totalW;

  for (let i: i64 = 0; i < n; i++) {
    const rows = __glyphRows(text.charCodeAt(i as usize) as i64);
    const gx = startX + i * charStep;
    for (let ry: i64 = 0; ry < 7; ry++) {
      const bits = rows[ry as usize]!;
      for (let rx: i64 = 0; rx < 5; rx++) {
        if (((bits >> (4 - rx)) & 1) !== 0) {
          __fillRect(
            pixels,
            w,
            h,
            gx + rx * scale,
            y + ry * scale,
            scale,
            scale,
            rgba,
          );
        }
      }
    }
  }
}

function __renderChartPngRef(
  spec: Ref<ChartSpec>,
): u8[] throws ChartError | ImageError {
  const layout = __computeLayout(spec);
  const w = layout.width;
  const h = layout.height;
  const isDark = layout.theme === "dark";
  const colors = __themeColors(isDark);

  const bgRgba = __parseRgba(colors.bg);
  const plotRgba = __parseRgba(colors.plotBg);
  const fgRgba = __parseRgba(colors.fg);
  const mutedRgba = __parseRgba(colors.muted);
  const gridRgba = __parseRgba(colors.grid);
  const axisRgba = __parseRgba(colors.axis);

  let pixels: u8[] = new Array(w * h * 4).fill(0 as u8);
  __fillRect(pixels, w, h, 0, 0, w, h, bgRgba);
  __fillRect(
    pixels,
    w,
    h,
    Math.round(layout.plotX) as i64,
    Math.round(layout.plotY) as i64,
    Math.round(layout.plotW) as i64,
    Math.round(layout.plotH) as i64,
    plotRgba,
  );

  // Horizontal gridlines and Y-axis ticks.
  const plotXi = Math.round(layout.plotX) as i64;
  const plotYi = Math.round(layout.plotY) as i64;
  const plotRight = Math.round(layout.plotX + layout.plotW) as i64;
  const plotBottom = Math.round(layout.plotY + layout.plotH) as i64;

  for (let i: i64 = 0; i < (layout.yScale.ticks.length as i64); i++) {
    const val = layout.yScale.ticks[i as usize]!;
    const py = Math.round(__mapY(layout, val)) as i64;
    if (layout.showGrid) {
      __drawLine(pixels, w, h, plotXi, py, plotRight, py, 0, gridRgba);
    }
    __drawLine(pixels, w, h, plotXi - 4, py, plotXi, py, 0, axisRgba);
    __drawText(
      pixels,
      w,
      h,
      __formatNumber(val, layout.yScale.step),
      plotXi - 8,
      py - 3,
      1,
      2,
      mutedRgba,
    );
  }

  // X-axis ticks.
  if (layout.categoricalX) {
    const n = layout.categories.length as i64;
    const maxLabels = (layout.plotW / 44.0) as i64;
    const step =
      maxLabels > 0 && n > maxLabels ? (n + maxLabels - 1) / maxLabels : 1;
    for (let i: i64 = 0; i < n; i += step) {
      const px = Math.round(__mapCategoryX(layout, i, n)) as i64;
      __drawLine(pixels, w, h, px, plotBottom, px, plotBottom + 4, 0, axisRgba);
      __drawText(
        pixels,
        w,
        h,
        layout.categories[i as usize]!,
        px,
        plotBottom + 8,
        1,
        1,
        mutedRgba,
      );
    }
  } else {
    for (let i: i64 = 0; i < (layout.xScale.ticks.length as i64); i++) {
      const val = layout.xScale.ticks[i as usize]!;
      const px = Math.round(__mapNumericX(layout, val)) as i64;
      if (layout.showGrid && layout.kind === "scatter") {
        __drawLine(pixels, w, h, px, plotYi, px, plotBottom, 0, gridRgba);
      }
      __drawLine(pixels, w, h, px, plotBottom, px, plotBottom + 4, 0, axisRgba);
      __drawText(
        pixels,
        w,
        h,
        __formatNumber(val, layout.xScale.step),
        px,
        plotBottom + 8,
        1,
        1,
        mutedRgba,
      );
    }
  }

  // Data series.
  const numSeries = layout.series.length as i64;
  const baselineVal =
    layout.yScale.min > 0.0
      ? layout.yScale.min
      : layout.yScale.max < 0.0
        ? layout.yScale.max
        : 0.0;
  const baselineY = __mapY(layout, baselineVal);

  if (layout.kind === "bar") {
    const nCats = layout.categories.length as i64;
    const slotW = layout.plotW / (nCats as f64);
    const groupW = slotW * 0.74;
    const innerGap = numSeries > 1 ? 2.0 : 0.0;
    const barW =
      (groupW - innerGap * ((numSeries - 1) as f64)) / (numSeries as f64);
    const safeBarW = barW > 1.0 ? barW : 1.0;

    for (let si: i64 = 0; si < numSeries; si++) {
      const s: Ref<__NormSeries> = layout.series[si as usize]!;
      const rgba = __parseRgba(__seriesHexColor(isDark, si, s.customColor));
      for (let i: i64 = 0; i < (s.ys.length as i64); i++) {
        const slotLeft =
          layout.plotX + (i as f64) * slotW + (slotW - groupW) * 0.5;
        const bx = Math.round(
          slotLeft + (si as f64) * (safeBarW + innerGap),
        ) as i64;
        const vy = __mapY(layout, s.ys[i as usize]!);
        const hf = h as f64;
        let topF = vy < baselineY ? vy : baselineY;
        let botF = vy > baselineY ? vy : baselineY;
        if (botF < 0.0 || topF > hf) continue;
        if (topF < 0.0) topF = 0.0;
        if (botF > hf) botF = hf;
        const top = Math.round(topF) as i64;
        const bot = Math.round(botF) as i64;
        const bh = bot - top;
        __fillRect(
          pixels,
          w,
          h,
          bx,
          top,
          Math.round(safeBarW) as i64,
          bh > 0 ? bh : 1,
          rgba,
        );
      }
    }
  } else if (layout.kind === "area" || layout.kind === "line") {
    const nCats = layout.categories.length as i64;
    for (let si: i64 = 0; si < numSeries; si++) {
      const s: Ref<__NormSeries> = layout.series[si as usize]!;
      const hex = __seriesHexColor(isDark, si, s.customColor);
      const lineRgba = __parseRgba(hex);
      const fillRgba = __parseRgba(hex, 56);
      let pxs: f64[] = [];
      let pys: f64[] = [];
      for (let i: i64 = 0; i < (s.ys.length as i64); i++) {
        pxs.push(
          layout.categoricalX
            ? __mapCategoryX(layout, i, nCats)
            : __mapNumericX(layout, s.xs[i as usize]!),
        );
        pys.push(__mapY(layout, s.ys[i as usize]!));
      }
      if (layout.kind === "area") {
        for (let i: i64 = 0; i + 1 < (pxs.length as i64); i++) {
          __fillAreaSegment(
            pixels,
            w,
            h,
            pxs[i as usize]!,
            pys[i as usize]!,
            pxs[(i + 1) as usize]!,
            pys[(i + 1) as usize]!,
            baselineY,
            fillRgba,
          );
        }
      }
      for (let i: i64 = 0; i + 1 < (pxs.length as i64); i++) {
        __drawLineClipped(
          pixels,
          w,
          h,
          pxs[i as usize]!,
          pys[i as usize]!,
          pxs[(i + 1) as usize]!,
          pys[(i + 1) as usize]!,
          1,
          lineRgba,
        );
      }
      if (layout.showPoints || pxs.length === 1) {
        const wf = (w - 1 + 3) as f64;
        const hf = (h - 1 + 3) as f64;
        for (let i: i64 = 0; i < (pxs.length as i64); i++) {
          const pxF = pxs[i as usize]!;
          const pyF = pys[i as usize]!;
          if (pxF < -3.0 || pxF > wf || pyF < -3.0 || pyF > hf) continue;
          __fillCircle(
            pixels,
            w,
            h,
            Math.round(pxF) as i64,
            Math.round(pyF) as i64,
            3,
            lineRgba,
          );
        }
      }
    }
  } else {
    // scatter
    const wf = (w - 1 + 4) as f64;
    const hf = (h - 1 + 4) as f64;
    for (let si: i64 = 0; si < numSeries; si++) {
      const s: Ref<__NormSeries> = layout.series[si as usize]!;
      const rgba = __parseRgba(
        __seriesHexColor(isDark, si, s.customColor),
        220,
      );
      for (let i: i64 = 0; i < (s.ys.length as i64); i++) {
        const pxF = __mapNumericX(layout, s.xs[i as usize]!);
        const pyF = __mapY(layout, s.ys[i as usize]!);
        if (pxF < -4.0 || pxF > wf || pyF < -4.0 || pyF > hf) continue;
        __fillCircle(
          pixels,
          w,
          h,
          Math.round(pxF) as i64,
          Math.round(pyF) as i64,
          4,
          rgba,
        );
      }
    }
  }

  // Axes on top of data.
  __drawLine(pixels, w, h, plotXi, plotYi, plotXi, plotBottom, 0, axisRgba);
  __drawLine(
    pixels,
    w,
    h,
    plotXi,
    plotBottom,
    plotRight,
    plotBottom,
    0,
    axisRgba,
  );

  // Title, subtitle, X label.
  if (layout.title.length > 0) {
    __drawText(
      pixels,
      w,
      h,
      layout.title,
      w / 2,
      (Math.round(layout.titleY) as i64) - 12,
      2,
      1,
      fgRgba,
    );
  }
  if (layout.subtitle.length > 0) {
    __drawText(
      pixels,
      w,
      h,
      layout.subtitle,
      w / 2,
      (Math.round(layout.subtitleY) as i64) - 7,
      1,
      1,
      mutedRgba,
    );
  }
  if (layout.xLabel.length > 0) {
    __drawText(
      pixels,
      w,
      h,
      layout.xLabel,
      Math.round(layout.plotX + layout.plotW * 0.5) as i64,
      plotBottom + 24,
      1,
      1,
      fgRgba,
    );
  }

  // Legend.
  if (layout.showLegend) {
    let totalW: i64 = 0;
    let itemWidths: i64[] = [];
    for (let si: i64 = 0; si < numSeries; si++) {
      const iw = 16 + (layout.series[si as usize]!.name.length as i64) * 6 + 14;
      itemWidths.push(iw);
      totalW += iw;
    }
    let lx = (w - totalW) / 2;
    if (lx < 12) lx = 12;
    const ly = (Math.round(layout.legendY) as i64) - 8;
    for (let si: i64 = 0; si < numSeries; si++) {
      const s: Ref<__NormSeries> = layout.series[si as usize]!;
      const rgba = __parseRgba(__seriesHexColor(isDark, si, s.customColor));
      __fillRect(pixels, w, h, lx, ly, 10, 10, rgba);
      __drawText(pixels, w, h, s.name, lx + 14, ly + 1, 1, 0, fgRgba);
      lx += itemWidths[si as usize]!;
    }
  }

  const img = new Image(w, h, pixels);
  return img.encode("png");
}

// Render a chart specification to PNG bytes (Uint8Array / u8[]) for email attachments and Jupyter.
export function renderChartPng(
  spec: ChartSpec,
): u8[] throws ChartError | ImageError {
  return __renderChartPngRef(spec);
}

// A validated chart handle supporting SVG, Html (JSX), PNG (email), and Jupyter rich display.
export class Chart {
  readonly spec: ChartSpec;
  readonly kind: ChartKind;
  readonly width: i64;
  readonly height: i64;

  constructor(spec: ChartSpec) throws ChartError {
    // Validate eagerly so invalid specs fail at construction.
    const layout = __computeLayout(spec);
    this.kind = layout.kind;
    this.width = layout.width;
    this.height = layout.height;
    this.spec = spec;
  }

  toSvg(this: Ref<this>): string throws ChartError {
    return __renderChartSvgRef(this.spec);
  }

  toHtml(this: Ref<this>): Html throws ChartError {
    return Html.raw(__renderChartSvgRef(this.spec));
  }

  toPng(this: Ref<this>): u8[] throws ChartError | ImageError {
    return __renderChartPngRef(this.spec);
  }
}

export function chart(spec: ChartSpec): Chart throws ChartError {
  return new Chart(spec);
}
