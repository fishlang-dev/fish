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

export const TEMPLATES = ["api"];

// The template for a package named `name`, `{{name}}` in its files made that name, or undefined
// for a template there is none of.
export function templateFor(
  template: string,
  name: string,
): PackageTemplate | undefined {
  if (template !== "api") return undefined;
  let files: TemplateFile[] = [];
  for (const f of API)
    files.push({
      path: f.path.clone(),
      text: f.text.split("{{name}}").join(name),
    });
  return {
    files,
    manifest: `\n[comptime]\nreads = ["migrations/*.sql"]\n`,
    ignore: "/target\n.env\n*.db\n",
  };
}
