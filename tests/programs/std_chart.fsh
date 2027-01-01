// case: std_chart_svg_all_kinds
// Exercises all four std:chart kinds (line, bar, area, scatter), axes, gridlines, legend,
// accessibility (<title>, <desc>, role="img"), light/dark/auto themes, JSX Html compatibility,
// XSS escaping, input validation, and PNG rasterization via std:image.
// expect: line:ok
// expect: bar:ok
// expect: area:ok
// expect: scatter:ok
// expect: jsx:ok
// expect: xss:ok
// expect: validation:7
// expect: png:line:480x300 bar:400x260 area:360x240 scatter:320x240
// expect: png:themes:light=255,255,255 dark=15,23,42
// expect: edge:ok
// expect: email:ok
import {
  chart,
  ChartError,
  renderChartHtml,
  renderChartPng,
  renderChartSvg,
  type ChartSpec,
} from "std:chart";
import { Body, Container, Email, Img, renderEmail } from "std:email";
import { formatOf, Image } from "std:image";

function hasPngHeader(bytes: Ref<u8[]>): boolean {
  const sig: u8[] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
  if (bytes.length < 8) return false;
  for (let i: usize = 0; i < 8; i++) {
    if (bytes[i] !== sig[i]) return false;
  }
  return true;
}

function hasNonBgPixel(img: Ref<Image>): boolean {
  const r0 = img.pixels[0]!;
  const g0 = img.pixels[1]!;
  const b0 = img.pixels[2]!;
  for (let i: usize = 4; i + 3 < img.pixels.length; i += 4) {
    if (
      img.pixels[i]! !== r0 ||
      img.pixels[i + 1]! !== g0 ||
      img.pixels[i + 2]! !== b0
    ) {
      return true;
    }
  }
  return false;
}

function main() {
  try {
    // 1. Line chart (light theme, multi-series, legend, axes, accessibility).
    const lineSpec: ChartSpec = {
      kind: "line",
      title: "Monthly Revenue",
      subtitle: "2025 Actuals",
      xLabel: "Month",
      yLabel: "USD",
      id: "rev-chart",
      width: 480,
      height: 300,
      labels: ["Jan", "Feb", "Mar", "Apr"],
      series: [
        { name: "North", values: [120.0, 185.0, 160.0, 240.0] },
        { name: "South", values: [90.0, 110.0, 150.0, 195.0] },
      ],
    };
    const lineSvg = renderChartSvg(lineSpec.clone());
    assert(lineSvg.startsWith("<svg "), "line svg root");
    assert(lineSvg.endsWith("</svg>"), "line svg closing");
    assert(lineSvg.includes('role="img"'), "line role=img");
    assert(
      lineSvg.includes('aria-labelledby="rev-chart-title rev-chart-desc"'),
      "line aria-labelledby",
    );
    assert(
      lineSvg.includes('<title id="rev-chart-title">Monthly Revenue</title>'),
      "line title element",
    );
    assert(
      lineSvg.includes(
        '<desc id="rev-chart-desc">Line chart titled Monthly Revenue.',
      ),
      "line desc summary",
    );
    assert(
      lineSvg.includes("North (4 points, range 120 to 240)"),
      "line desc range",
    );
    assert(lineSvg.includes("<polyline "), "line polyline");
    assert(lineSvg.includes("<circle "), "line points");
    assert(lineSvg.includes('class="fish-chart-legend"'), "line legend");
    assert(lineSvg.includes("#0072B2"), "line colorblind palette 0");
    assert(lineSvg.includes("#D55E00"), "line colorblind palette 1");
    assert(lineSvg.includes(">Month</text>"), "line xLabel");
    assert(lineSvg.includes(">USD</text>"), "line yLabel");
    console.log("line:ok");

    // 2. Bar chart (grouped bars, positive and negative values, 0 baseline).
    const barSpec: ChartSpec = {
      kind: "bar",
      title: "Net Margin",
      width: 400,
      height: 260,
      labels: ["Q1", "Q2", "Q3"],
      series: [
        { name: "Core", values: [40.0, -15.0, 65.0] },
        { name: "Cloud", values: [25.0, 50.0, 80.0] },
      ],
    };
    const barSvg = renderChartSvg(barSpec.clone());
    assert(barSvg.includes("<title>Net Margin</title>"), "bar title");
    assert(barSvg.includes('data-series="Core"'), "bar series 1");
    assert(barSvg.includes('data-series="Cloud"'), "bar series 2");
    assert(barSvg.includes('rx="2"'), "bar rects");
    assert(
      barSvg.includes(">Q1</text>") && barSvg.includes(">Q3</text>"),
      "bar x labels",
    );
    assert(barSvg.includes(">0</text>"), "bar zero tick");
    console.log("bar:ok");

    // 3. Area chart (dark theme).
    const areaSpec: ChartSpec = {
      kind: "area",
      title: "CPU Load",
      theme: "dark",
      width: 360,
      height: 240,
      labels: ["00:00", "06:00", "12:00", "18:00"],
      series: [{ name: "Cluster A", values: [22.0, 48.0, 76.0, 55.0] }],
    };
    const areaSvg = renderChartSvg(areaSpec.clone());
    assert(areaSvg.includes('fill="#0f172a"'), "area dark bg");
    assert(areaSvg.includes("#56B4E9"), "area dark palette 0");
    assert(
      areaSvg.includes("<polygon ") && areaSvg.includes('fill-opacity="0.22"'),
      "area polygon",
    );
    assert(areaSvg.includes("<polyline "), "area top stroke");
    console.log("area:ok");

    // 4. Scatter chart (auto theme with prefers-color-scheme, numeric X/Y points).
    const scatterSpec: ChartSpec = {
      kind: "scatter",
      title: "Latency vs Throughput",
      xLabel: "RPS",
      yLabel: "ms",
      theme: "auto",
      width: 320,
      height: 240,
      series: [
        {
          name: "v1",
          points: [
            { x: 100.0, y: 12.5 },
            { x: 250.0, y: 18.0 },
            { x: 500.0, y: 42.5 },
          ],
        },
        {
          name: "v2",
          points: [
            { x: 100.0, y: 8.0 },
            { x: 250.0, y: 11.2 },
            { x: 500.0, y: 21.0 },
          ],
        },
      ],
    };
    const scatterSvg = renderChartSvg(scatterSpec.clone());
    assert(
      scatterSvg.includes("@media (prefers-color-scheme: dark)"),
      "scatter auto theme media",
    );
    assert(scatterSvg.includes("var(--fc-bg)"), "scatter css vars");
    assert(scatterSvg.includes("var(--fc-s0)"), "scatter series var 0");
    assert(scatterSvg.includes("var(--fc-s1)"), "scatter series var 1");
    assert(scatterSvg.includes("<circle "), "scatter circles");
    console.log("scatter:ok");

    // 5. Server-side JSX Html compatibility and Chart handle.
    const handle = chart(lineSpec.clone());
    const htmlFromFn = renderChartHtml(lineSpec);
    const htmlFromHandle = handle.toHtml();
    assert(htmlFromFn.toString() === lineSvg, "renderChartHtml matches SVG");
    assert(htmlFromHandle.toString() === lineSvg, "Chart.toHtml matches SVG");
    const wrapped = Html.raw("<figure>" + htmlFromFn.toString() + "</figure>");
    assert(wrapped.toString().includes("<svg "), "wrapped Html includes svg");
    console.log("jsx:ok");

    // 6. Strict XML/HTML escaping (XSS prevention).
    const xssPayload = `<script>alert("xss")</script> & 'q'`;
    const xssSvg = renderChartSvg({
      kind: "bar",
      title: xssPayload,
      subtitle: "<b>sub</b>",
      xLabel: "<x>",
      yLabel: "<y>",
      labels: ["<img src=x onerror=alert(1)>", "Safe & Sound"],
      series: [{ name: xssPayload, values: [10.0, 20.0] }],
    });
    assert(!xssSvg.includes("<script>"), "no raw script tag");
    assert(!xssSvg.includes("<img "), "no raw img tag");
    assert(!xssSvg.includes("<b>sub</b>"), "no raw b tag");
    assert(
      xssSvg.includes(
        "&lt;script&gt;alert(&quot;xss&quot;)&lt;/script&gt; &amp; &#39;q&#39;",
      ),
      "escaped title and series",
    );
    assert(
      xssSvg.includes("&lt;img src=x onerror=alert(1)&gt;"),
      "escaped category label",
    );
    console.log("xss:ok");

    // 7. Validation errors.
    let errCount: i64 = 0;
    try {
      renderChartSvg({ kind: "line", series: [] });
    } catch (e) {
      if (e instanceof ChartError) errCount += 1;
    }
    try {
      renderChartSvg({ kind: "bar", series: [{ name: "Empty", values: [] }] });
    } catch (e) {
      if (e instanceof ChartError) errCount += 1;
    }
    try {
      renderChartSvg({
        kind: "line",
        series: [{ name: "Bad", values: [1.0, 0.0 / 0.0, 3.0] }],
      });
    } catch (e) {
      if (e instanceof ChartError) errCount += 1;
    }
    try {
      renderChartSvg({
        kind: "scatter",
        series: [{ name: "Inf", points: [{ x: 1.0 / 0.0, y: 1.0 }] }],
      });
    } catch (e) {
      if (e instanceof ChartError) errCount += 1;
    }
    try {
      renderChartSvg({
        kind: "bar",
        width: 0,
        height: 200,
        series: [{ name: "S", values: [1.0] }],
      });
    } catch (e) {
      if (e instanceof ChartError) errCount += 1;
    }
    try {
      renderChartSvg({
        kind: "bar",
        series: [{ name: "S", values: [1.0], color: '#000" onload="alert(1)' }],
      });
    } catch (e) {
      if (e instanceof ChartError) errCount += 1;
    }
    try {
      renderChartSvg({
        kind: "bar",
        id: "1-bad-id",
        series: [{ name: "S", values: [1.0] }],
      });
    } catch (e) {
      if (e instanceof ChartError) errCount += 1;
    }
    console.log("validation:" + String(errCount));

    // 8. PNG rasterization for all 4 chart kinds + decode verification.
    const linePng = handle.toPng();
    const barPng = renderChartPng(barSpec);
    const areaPng = renderChartPng(areaSpec);
    const scatterPng = renderChartPng(scatterSpec);
    assert(
      hasPngHeader(linePng) && formatOf(linePng) === "png",
      "line png header",
    );
    assert(
      hasPngHeader(barPng) && formatOf(barPng) === "png",
      "bar png header",
    );
    assert(
      hasPngHeader(areaPng) && formatOf(areaPng) === "png",
      "area png header",
    );
    assert(
      hasPngHeader(scatterPng) && formatOf(scatterPng) === "png",
      "scatter png header",
    );

    const lineImg = Image.decode(linePng);
    const barImg = Image.decode(barPng);
    const areaImg = Image.decode(areaPng);
    const scatterImg = Image.decode(scatterPng);
    assert(hasNonBgPixel(lineImg), "line png drew pixels");
    assert(hasNonBgPixel(barImg), "bar png drew pixels");
    assert(hasNonBgPixel(areaImg), "area png drew pixels");
    assert(hasNonBgPixel(scatterImg), "scatter png drew pixels");
    console.log(
      "png:line:" +
        String(lineImg.width) +
        "x" +
        String(lineImg.height) +
        " bar:" +
        String(barImg.width) +
        "x" +
        String(barImg.height) +
        " area:" +
        String(areaImg.width) +
        "x" +
        String(areaImg.height) +
        " scatter:" +
        String(scatterImg.width) +
        "x" +
        String(scatterImg.height),
    );
    console.log(
      "png:themes:light=" +
        String(lineImg.pixels[0]!) +
        "," +
        String(lineImg.pixels[1]!) +
        "," +
        String(lineImg.pixels[2]!) +
        " dark=" +
        String(areaImg.pixels[0]!) +
        "," +
        String(areaImg.pixels[1]!) +
        "," +
        String(areaImg.pixels[2]!),
    );

    // 9. Edge cases: identical y-values, single point, huge/extreme values, and
    // out-of-bounds points with explicit yMin/yMax in PNG rasterization.
    const flatSvg = renderChartSvg({
      kind: "line",
      series: [{ name: "Flat", values: [42.0, 42.0, 42.0] }],
    });
    assert(
      flatSvg.startsWith("<svg ") &&
        !flatSvg.includes("NaN") &&
        !flatSvg.includes("Infinity"),
      "flat values svg",
    );

    const singleSvg = renderChartSvg({
      kind: "line",
      series: [{ name: "One", values: [7.5] }],
    });
    assert(
      singleSvg.includes("<circle ") && !singleSvg.includes("NaN"),
      "single point svg",
    );

    const hugeSvg = renderChartSvg({
      kind: "line",
      series: [{ name: "Huge", values: [1e26, 2e26, 3e26] }],
    });
    assert(
      hugeSvg.startsWith("<svg ") &&
        !hugeSvg.includes("NaN") &&
        !hugeSvg.includes("Infinity"),
      "1e26 values svg",
    );

    const extremeSvg = renderChartSvg({
      kind: "line",
      series: [{ name: "Extreme", values: [-1e308, 0.0, 1e308] }],
    });
    assert(
      extremeSvg.startsWith("<svg ") &&
        !extremeSvg.includes("NaN") &&
        !extremeSvg.includes("Infinity"),
      "-1e308..1e308 values svg",
    );

    const oobLinePng = renderChartPng({
      kind: "line",
      width: 240,
      height: 160,
      yMin: 0.0,
      yMax: 100.0,
      series: [{ name: "OOB", values: [-1e12, 50.0, 1e12] }],
    });
    const oobAreaPng = renderChartPng({
      kind: "area",
      width: 240,
      height: 160,
      yMin: 0.0,
      yMax: 100.0,
      series: [{ name: "OOB", values: [-1e12, 50.0, 1e12] }],
    });
    const oobBarPng = renderChartPng({
      kind: "bar",
      width: 240,
      height: 160,
      yMin: 0.0,
      yMax: 100.0,
      series: [{ name: "OOB", values: [-1e12, 50.0, 1e12] }],
    });
    const oobScatterPng = renderChartPng({
      kind: "scatter",
      width: 240,
      height: 160,
      xMin: 0.0,
      xMax: 10.0,
      yMin: 0.0,
      yMax: 100.0,
      series: [
        {
          name: "OOB",
          points: [
            { x: -1e9, y: -1e12 },
            { x: 5.0, y: 50.0 },
            { x: 1e9, y: 1e12 },
          ],
        },
      ],
    });
    assert(
      hasPngHeader(oobLinePng) &&
        hasPngHeader(oobAreaPng) &&
        hasPngHeader(oobBarPng) &&
        hasPngHeader(oobScatterPng),
      "out-of-bounds PNGs valid",
    );
    const oobImg = Image.decode(oobLinePng);
    assert(oobImg.width === 240 && oobImg.height === 160, "oob png dims");
    console.log("edge:ok");

    // 10. Email cid: attachment pattern with std:email.
    const mail = renderEmail(
      Email({
        children: Body({
          children: Container({
            children: Img({
              cid: "revenue-chart",
              alt: "Monthly Revenue",
              width: 480,
              height: 300,
            }),
          }),
        }),
      }),
    );
    assert(mail.html.includes('src="cid:revenue-chart"'), "email cid img");
    console.log("email:ok");
  } catch (e) {
    console.log("ERR:" + e.message);
  }
}
