// The package templates `fishc new --template <name>` and `fishc init --template <name>` write,
// read into fishc while compiling from src/templates/.
import { readText } from "std:comptime";
import { type PackageTemplate } from "./manifest.fsh";

type TemplateFile = { path: string; text: string };

const API: TemplateFile[] = [
  { path: "README.md", text: readText("src/templates/api/README.md") },
  { path: ".env.example", text: readText("src/templates/api/env.example") },
  {
    path: "migrations/001_users.sql",
    text: readText("src/templates/api/migrations/001_users.sql"),
  },
  { path: "src/main.fsh", text: readText("src/templates/api/src/main.fsh") },
  {
    path: "src/config.fsh",
    text: readText("src/templates/api/src/config.fsh"),
  },
  {
    path: "src/routes.fsh",
    text: readText("src/templates/api/src/routes.fsh"),
  },
  { path: "src/auth.fsh", text: readText("src/templates/api/src/auth.fsh") },
  { path: "src/db.fsh", text: readText("src/templates/api/src/db.fsh") },
  { path: "src/jobs.fsh", text: readText("src/templates/api/src/jobs.fsh") },
  { path: "tests/api.fsh", text: readText("src/templates/api/tests/api.fsh") },
];

const CLI: TemplateFile[] = [
  { path: "README.md", text: readText("src/templates/cli/README.md") },
  { path: "src/main.fsh", text: readText("src/templates/cli/src/main.fsh") },
  {
    path: "src/format.fsh",
    text: readText("src/templates/cli/src/format.fsh"),
  },
  { path: "tests/cli.fsh", text: readText("src/templates/cli/tests/cli.fsh") },
];

const WORKER: TemplateFile[] = [
  { path: "README.md", text: readText("src/templates/worker/README.md") },
  { path: "src/main.fsh", text: readText("src/templates/worker/src/main.fsh") },
  { path: "src/job.fsh", text: readText("src/templates/worker/src/job.fsh") },
  {
    path: "tests/worker.fsh",
    text: readText("src/templates/worker/tests/worker.fsh"),
  },
];

const LIB: TemplateFile[] = [
  { path: "README.md", text: readText("src/templates/lib/README.md") },
  { path: "src/lib.fsh", text: readText("src/templates/lib/src/lib.fsh") },
  { path: "tests/lib.fsh", text: readText("src/templates/lib/tests/lib.fsh") },
  {
    path: "benches/lib.fsh",
    text: readText("src/templates/lib/benches/lib.fsh"),
  },
];

export const TEMPLATES = ["api", "cli", "worker", "lib"];

function fill(source: Ref<TemplateFile[]>, name: string): TemplateFile[] {
  let files: TemplateFile[] = [];
  for (const f of source)
    files.push({
      path: f.path.clone(),
      text: f.text.split("{{name}}").join(name),
    });
  return files;
}

// The template for a package named `name`, `{{name}}` in its files made that name, or undefined
// for a template there is none of.
export function templateFor(
  template: string,
  name: string,
): PackageTemplate | undefined {
  if (template === "api")
    return {
      files: fill(API, name),
      manifest: `\n[comptime]\nreads = ["migrations/*.sql"]\n`,
      ignore: "/target\n.env\n*.db\n",
    };
  if (template === "cli")
    return {
      files: fill(CLI, name),
      manifest: "",
      ignore: "/target\n",
    };
  if (template === "worker")
    return {
      files: fill(WORKER, name),
      manifest: "",
      ignore: "/target\n",
    };
  if (template === "lib")
    return {
      files: fill(LIB, name),
      manifest: "",
      ignore: "/target\n",
      lib: true,
    };
  return undefined;
}
