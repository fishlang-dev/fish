// JSX classes checked while compiling: a stylesheet read into rules and classes, shaken to the
// classes a program uses, and packages whose fish.toml names one built and run.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { definedClasses, readStylesheet, shaken } from "../../src/css.fsh";
import { readManifest } from "../../src/manifest.fsh";
import { built, fishc, removed, same, scratch, text } from "./support.fsh";

const SHEET = `/* the app's styles */
body { margin: 0; }
.card, .panel > .title { padding: 1rem; }
.card.big { font-size: 2em; }
a[href$=".pdf"]::after { content: "{pdf}"; }
.md\\:flex { display: flex; }
@media (min-width: 40em) {
  .card { padding: 2rem; }
  .unused { color: red; }
}
@media print { .unused { display: none; } }
@font-face { font-family: X; src: url(x.woff); }
`;

test("a stylesheet's selectors define its classes, escapes and nested rules included", () => {
  try {
    let names = [
      ...definedClasses(
        readStylesheet(SHEET, "styles.css", { start: 0, end: 1 }),
      ),
    ];
    names.sort();
    same(names.join(" "), "big card md:flex panel title unused", "the classes");
  } catch (e) {
    assert(false, `the stylesheet was refused: ${e.message}`);
  }
});

test("shaking keeps a selector whose classes are all used, and rules with no class", () => {
  try {
    const rules = readStylesheet(SHEET, "styles.css", { start: 0, end: 1 });
    same(
      shaken(rules, new Set(["card", "md:flex"])),
      `body { margin: 0; }
.card { padding: 1rem; }
a[href$=".pdf"]::after { content: "{pdf}"; }
.md\\:flex { display: flex; }
@media (min-width: 40em) {
.card { padding: 2rem; }
}
@font-face { font-family: X; src: url(x.woff); }`,
      "the shaken sheet",
    );
  } catch (e) {
    assert(false, `the stylesheet was refused: ${e.message}`);
  }
});

test("a stylesheet with a block or comment left open is refused with its line", () => {
  const cases: [string, string][] = [
    [".a { color: red;", "has a block on line 1 that isn't closed"],
    ["\n/* open", "has a comment on line 2 that isn't closed"],
    [".a { } }", "closes a block it never opened, on line 1"],
  ];
  for (const [bad, said] of cases) {
    let message = "";
    try {
      readStylesheet(bad, "styles.css", { start: 0, end: 1 });
    } catch (e) {
      message = e.message;
    }
    assert(message.includes(said), `${bad}: ${message}`);
  }
});

test("fish.toml's [jsx] stylesheet names a file inside the package", () => {
  let named = "";
  try {
    const m = readManifest(
      '[package]\nname = "a"\nversion = "0.1.0"\n\n[jsx]\nstylesheet = "web/styles.css"\n',
      "/pkg",
    );
    if (m.stylesheet !== undefined) named = m.stylesheet!;
  } catch (e) {
    assert(false, `the manifest was refused: ${e.message}`);
  }
  same(named, "web/styles.css", "the stylesheet's path");
  let message = "";
  try {
    readManifest(
      '[package]\nname = "a"\nversion = "0.1.0"\n\n[jsx]\nstylesheet = "../x.css"\n',
      "/pkg",
    );
  } catch (e) {
    message = e.message;
  }
  assert(
    message.includes(
      "isn't a file inside the package; name the stylesheet relative",
    ),
    message,
  );
});

const MANIFEST = `[package]
name = "app"
version = "0.1.0"
entry = "main.fsh"

[jsx]
stylesheet = "styles.css"
`;

function pkg(): string {
  const dir = scratch("fish-css-");
  try {
    writeFileSync(join(dir, "fish.toml"), MANIFEST);
    writeFileSync(
      join(dir, "styles.css"),
      ".card { padding: 1rem; }\n.card-title { font-weight: bold; }\n.unused { color: red; }\n.on { color: green; }\n",
    );
  } catch (e) {
    assert(false, `can't write the package: ${e.message}`);
  }
  return dir;
}

test("Html.stylesheet() keeps the rules the program's JSX classes reach", () => {
  const dir = pkg();
  const binary = built(
    dir,
    "main",
    `function main() {
  const on = true;
  const page = <div class="card"><h2 class={["card-title", on ? "on" : null]}>Hi</h2></div>;
  console.log(page.toString());
  console.log(Html.stylesheet());
}
`,
  );
  const run = spawnSync(binary, []);
  same(
    text(run.stdout),
    '<div class="card"><h2 class="card-title on">Hi</h2></div>\n.card { padding: 1rem; }\n.card-title { font-weight: bold; }\n',
    "the program's output",
  );
  removed(dir);
});

test("a JSX class the stylesheet doesn't define fails the build at the name", () => {
  const dir = pkg();
  try {
    writeFileSync(
      join(dir, "main.fsh"),
      `function main() {\n  console.log(<p class="card carrd">x</p>.toString());\n}\n`,
    );
  } catch (e) {
    assert(false, `can't write main.fsh: ${e.message}`);
  }
  const run = fishc(dir, ["build", "main.fsh"]);
  assert(
    run.code === 1 &&
      run.err.includes("main.fsh:2:30:") &&
      run.err.includes(
        "'carrd' isn't a class the stylesheet 'styles.css' that fish.toml names under [jsx] defines; did you mean 'card'?",
      ),
    `stderr:\n${run.err}`,
  );
  removed(dir);
});
