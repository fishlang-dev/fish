// `fishc build --sbom`: the CycloneDX bill a build writes beside its binary, and its parts.
import { spawnSync } from "std:child_process";
import { mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import {
  cycloneDx,
  npmPurl,
  timestampOf,
  withNpm,
  type Part,
} from "../../src/sbom.fsh";
import { checksumOf } from "../../src/dependencies.fsh";
import { VERSION } from "../../src/commands.fsh";
import { fishcPath, removed, same, scratch, text } from "./support.fsh";

// A package's checksum, its read failures failing the test.
function sum(dir: string, local: boolean): string {
  try {
    return checksumOf(dir, local);
  } catch (e) {
    assert(false, `the checksum of ${dir}: ${e.message}`);
    return "";
  }
}

function write(path: string, contents: string): void {
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function readTextFile(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    assert(false, `can't read ${path}: ${e.message}`);
    return "";
  }
}

test("a bill names the application, then each library, with hashes, sources and dependencies", () => {
  const parts: Part[] = [
    {
      ref: "app@0.1.0",
      name: "app",
      version: "0.1.0",
      sha256: "aa",
      source: "path+.",
      dependsOn: ["lib@1.0.0"],
    },
    {
      ref: "lib@1.0.0",
      name: "lib",
      version: "1.0.0",
      sha256: "bb",
      source: "git+https://example.com/lib#abc",
      dependsOn: [],
    },
  ];
  same(
    cycloneDx(parts, undefined),
    `{"bomFormat":"CycloneDX","specVersion":"1.6","version":1,"metadata":{"tools":{"components":[{"type":"application","name":"fishc","version":"${VERSION}"}]},"component":{"type":"application","bom-ref":"app@0.1.0","name":"app","version":"0.1.0","hashes":[{"alg":"SHA-256","content":"aa"}],"properties":[{"name":"fish:source","value":"path+."}]}},"components":[{"type":"library","bom-ref":"lib@1.0.0","name":"lib","version":"1.0.0","hashes":[{"alg":"SHA-256","content":"bb"}],"properties":[{"name":"fish:source","value":"git+https://example.com/lib#abc"}]}],"dependencies":[{"ref":"app@0.1.0","dependsOn":["lib@1.0.0"]},{"ref":"lib@1.0.0","dependsOn":[]}]}`,
    "the bill",
  );
  assert(
    cycloneDx(parts, "2020-01-01T00:00:00.000Z").includes(
      `"metadata":{"timestamp":"2020-01-01T00:00:00.000Z","tools"`,
    ),
    "the timestamp",
  );
});

test("npm packages a bundle kept are libraries with package URLs, the direct ones the application's", () => {
  same(
    npmPurl("@scope/dep", "1.0.3"),
    "pkg:npm/%40scope/dep@1.0.3",
    "a scoped purl",
  );
  let parts: Part[] = [
    {
      ref: "app",
      name: "app",
      version: undefined,
      sha256: "aa",
      source: undefined,
      dependsOn: [],
    },
  ];
  withNpm(parts, [
    {
      name: "@scope/dep",
      version: "1.0.3",
      sha256: "cc",
      direct: false,
      dependsOn: [],
    },
    {
      name: "lib",
      version: "2.1.0",
      sha256: "dd",
      direct: true,
      dependsOn: ["@scope/dep@1.0.3"],
    },
  ]);
  const bill = cycloneDx(parts, undefined);
  assert(
    bill.includes(
      `{"type":"library","bom-ref":"pkg:npm/lib@2.1.0","name":"lib","version":"2.1.0","purl":"pkg:npm/lib@2.1.0","hashes":[{"alg":"SHA-256","content":"dd"}],"properties":[{"name":"fish:source","value":"npm"}]}`,
    ),
    `the library: ${bill}`,
  );
  assert(
    bill.includes(`{"ref":"app","dependsOn":["pkg:npm/lib@2.1.0"]}`),
    `the application's dependencies: ${bill}`,
  );
  assert(
    bill.includes(
      `{"ref":"pkg:npm/lib@2.1.0","dependsOn":["pkg:npm/%40scope/dep@1.0.3"]}`,
    ),
    `the package's dependencies: ${bill}`,
  );
});

test("SOURCE_DATE_EPOCH stamps the bill, and a value that isn't seconds is refused", () => {
  assert(timestampOf(undefined) === undefined, "unset");
  assert(timestampOf("") === undefined, "empty");
  same(timestampOf("0") ?? "", "1970-01-01T00:00:00.000Z", "zero");
  same(timestampOf("1577836800") ?? "", "2020-01-01T00:00:00.000Z", "2020");
  let refused = "";
  try {
    timestampOf("yesterday");
  } catch (e) {
    refused = e.message;
  }
  assert(
    refused.includes(
      "SOURCE_DATE_EPOCH is a count of seconds since 1970, not 'yesterday'",
    ),
    `refused with: ${refused}`,
  );
});

test("a local package's checksum leaves out its build output, hidden files and nested packages", () => {
  const root = scratch("fish-sbom-");
  write(
    join(root, "p", "fish.toml"),
    `[package]\nname = "p"\nversion = "0.1.0"\n`,
  );
  write(join(root, "p", "src", "main.fsh"), "function main() {}\n");
  const before = sum(join(root, "p"), true);
  write(join(root, "p", "target", "debug", "p"), "binary");
  write(join(root, "p", ".git", "HEAD"), "ref");
  write(
    join(root, "p", "inner", "fish.toml"),
    `[package]\nname = "inner"\nversion = "0.1.0"\n`,
  );
  same(sum(join(root, "p"), true), before, "the local checksum");
  assert(
    sum(join(root, "p"), false) !== before,
    "a fetched package's checksum reads every file",
  );
  write(
    join(root, "p", "src", "main.fsh"),
    "function main() { console.log(1); }\n",
  );
  assert(sum(join(root, "p"), true) !== before, "a source change changes it");
  removed(root);
});

test(
  "fishc build --sbom writes the bill beside the binary, the same on every build",
  () => {
    const root = scratch("fish-sbom-");
    write(
      join(root, "lib", "fish.toml"),
      `[package]\nname = "lib"\nversion = "1.2.0"\n`,
    );
    write(
      join(root, "lib", "src", "lib.fsh"),
      "export function two(): i64 { return 2; }\n",
    );
    const app = join(root, "app");
    write(
      join(app, "fish.toml"),
      `[package]\nname = "app"\nversion = "0.1.0"\n[dependencies]\nlib = { path = "../lib" }\n`,
    );
    write(
      join(app, "src", "main.fsh"),
      `import { two } from "lib";\nfunction main() { console.log(two()); }\n`,
    );
    const build = () =>
      spawnSync(
        "env",
        ["SOURCE_DATE_EPOCH=1577836800", fishcPath(), "build", "--sbom"],
        { cwd: app },
      );
    const first = build();
    same(text(first.stderr), "", "the build's stderr");
    const bill = readTextFile(join(app, "target", "debug", "app.cdx.json"));
    assert(bill.includes(`"specVersion": "1.6"`), `no spec version: ${bill}`);
    assert(
      bill.includes(`"timestamp": "2020-01-01T00:00:00.000Z"`),
      "no timestamp",
    );
    assert(
      bill.includes(`"bom-ref": "lib@1.2.0"`) &&
        bill.includes(`"value": "path+../lib"`),
      `no lib: ${bill}`,
    );
    assert(
      bill.includes(`"content": "${sum(join(root, "lib"), true)}"`),
      "the lib's hash",
    );
    assert(
      bill.includes(
        `"ref": "app@0.1.0",\n      "dependsOn": [\n        "lib@1.2.0"\n      ]`,
      ),
      `app's dependencies: ${bill}`,
    );
    build();
    same(
      readTextFile(join(app, "target", "debug", "app.cdx.json")),
      bill,
      "the second build's bill",
    );
    const refused = spawnSync(fishcPath(), ["build", "--sbom", "--emit-llvm"], {
      cwd: app,
    });
    assert(
      text(refused.stderr).includes("'--sbom' writes a bill of materials"),
      `--emit-llvm: ${text(refused.stderr)}`,
    );
    removed(root);
  },
  { timeout: 60_000 },
);
