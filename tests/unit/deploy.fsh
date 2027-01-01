// `fishc deploy`: infrastructure derived from ports, config types, migrations and routes,
// emitting deterministic Kubernetes YAML and Terraform HCL.
import { existsSync, mkdirSync, readFileSync } from "std:fs";
import { join, resolve } from "std:path";
import { commandNamed, flagsOf, helpOf } from "../../src/commands.fsh";
import {
  newCompilation,
  newSession,
  type RouteRow,
} from "../../src/compilation.fsh";
import {
  emitDeployTarget,
  emitK8s,
  emitTerraform,
  extractDeployPlan,
  formatDeployStdout,
  hclString,
  isSecretEnvVar,
  parseDeployTarget,
  sanitizeDnsLabel,
  tfIdent,
  validDnsLabel,
  validEnvVarName,
  validImageRef,
  writeDeployFiles,
  yamlString,
  type DeployFile,
  type DeployOptions,
  type DeployPlan,
} from "../../src/deploy.fsh";
import { load } from "../../src/modules.fsh";
import { removed, same, scratch, write } from "./support.fsh";

function setupProject(
  files: [string, string][],
  entryName: string = "src/main.fsh",
  routeTable: RouteRow[] = [],
  options: DeployOptions = {},
): { dir: string; plan?: DeployPlan; error?: string } {
  const dir = scratch("fish-deploy-");
  for (const [name, content] of files) {
    const full = join(dir, name);
    const slash = name.lastIndexOf("/");
    if (slash > 0) {
      try {
        mkdirSync(join(dir, name.slice(0, slash)), { recursive: true });
      } catch (e) {
        assert(false, `can't mkdir: ${e.message}`);
      }
    }
    write(full, content);
  }
  const entryPath = resolve(join(dir, entryName));
  let compilation = newCompilation(newSession());
  try {
    const loaded = load(compilation, entryPath);
    const res = extractDeployPlan(loaded, routeTable, dir, options);
    return { dir, plan: res.plan, error: res.error };
  } catch (e) {
    removed(dir);
    assert(false, `load failed: ${(e as { message: string }).message}`);
    return { dir };
  }
}

function fileNamed(files: Ref<DeployFile[]>, name: string): string | undefined {
  for (const f of files) {
    if (f.path === name) return f.content;
  }
  return undefined;
}

test("commands.fsh registers fishc deploy with emit, out, name, image, namespace and replicas", () => {
  const cmd = commandNamed("deploy");
  assert(cmd !== undefined, "deploy command should be registered");
  const help = helpOf("deploy")!;
  assert(
    help.includes("fishc deploy"),
    `help should mention fishc deploy: ${help}`,
  );
  const flags = flagsOf("deploy");
  assert(flags.includes("--emit"), "flags include --emit");
  assert(flags.includes("--out"), "flags include --out");
  assert(flags.includes("-o"), "flags include -o");
  assert(flags.includes("--name"), "flags include --name");
  assert(flags.includes("--image"), "flags include --image");
  assert(flags.includes("--namespace"), "flags include --namespace");
  assert(flags.includes("--replicas"), "flags include --replicas");
});

test("parseDeployTarget accepts k8s and terraform and rejects invalid targets", () => {
  same(parseDeployTarget("k8s").target ?? "", "k8s", "k8s target");
  same(
    parseDeployTarget("terraform").target ?? "",
    "terraform",
    "terraform target",
  );
  assert(
    parseDeployTarget(undefined).error !== undefined,
    "missing emit should error",
  );
  assert(
    parseDeployTarget("pulumi").error !== undefined,
    "unknown emit should error",
  );
  assert(parseDeployTarget("").error !== undefined, "empty emit should error");
});

test("RFC 1123 DNS label, image validation and YAML/HCL escaping prevent injection", () => {
  assert(validDnsLabel("my-app-1"), "valid lowercase dns label");
  assert(validDnsLabel("a"), "single char dns label");
  assert(!validDnsLabel(""), "empty label rejected");
  assert(!validDnsLabel("MyApp"), "uppercase rejected");
  assert(!validDnsLabel("-leading"), "leading dash rejected");
  assert(!validDnsLabel("trailing-"), "trailing dash rejected");
  assert(!validDnsLabel("bad_name"), "underscore rejected");
  assert(!validDnsLabel("bad\nname"), "newline rejected");
  same(sanitizeDnsLabel("My_Cool_App!"), "my-cool-app", "sanitized label");
  same(sanitizeDnsLabel("---"), "app", "fallback label");

  assert(validImageRef("ghcr.io/org/app:1.2.3"), "valid image ref");
  assert(!validImageRef(""), "empty image rejected");
  assert(!validImageRef("app:latest\n  evil: true"), "newline image rejected");
  assert(!validImageRef("app:latest extra"), "whitespace image rejected");

  assert(isSecretEnvVar("DATABASE_URL", "string"), "DATABASE_URL is secret");
  assert(isSecretEnvVar("JWT_SECRET", "string"), "JWT_SECRET is secret");
  assert(isSecretEnvVar("API_KEY", "string"), "API_KEY is secret");
  assert(isSecretEnvVar("DB_PASSWORD", "string"), "DB_PASSWORD is secret");
  assert(
    isSecretEnvVar("CUSTOM_VAL", "Secret<string>"),
    "Secret<T> type is secret",
  );
  assert(!isSecretEnvVar("PORT", "u16"), "PORT is not secret");
  assert(!isSecretEnvVar("LOG_LEVEL", "string"), "LOG_LEVEL is not secret");

  same(
    yamlString('a"b\nc: d'),
    '"a\\"b\\nc: d"',
    "yamlString escapes quotes and newlines",
  );
  same(
    hclString("hello ${var.x} %{if true}"),
    '"hello $${var.x} %%{if true}"',
    "hclString escapes HCL interpolation and directives",
  );
  same(tfIdent("DATABASE_URL"), "database_url", "tfIdent normalizes env name");
  same(tfIdent("123-abc"), "v_123_abc", "tfIdent prefixes leading digits");
});

test("extractDeployPlan derives app name, ports, probes, routes, env vars and migrations", () => {
  const res = setupProject([
    [
      "fish.toml",
      `[package]
name = "billing-api"
version = "0.1.0"
entry = "src/main.fsh"
`,
    ],
    [
      "migrations/001_init.sql",
      "CREATE TABLE invoices (id INTEGER PRIMARY KEY);",
    ],
    [
      "src/main.fsh",
      `import { loadEnv } from "std:env";
import { health } from "std:health";

type Config = {
  /** HTTP port. @default 3000 */
  PORT?: u16;
  /** Log level. @default info */
  LOG_LEVEL?: string;
  /** Postgres connection string. */
  DATABASE_URL: string;
  /** Signing secret. */
  JWT_SECRET: string;
};

async function main(): Promise<void> {
  const cfg = loadEnv<Config>();
  let app = new Router();
  health(app, []);
  app.get("/api/invoices", async (_req) => new Response("ok"));
  app.get("/api/invoices/:id", async (_req) => new Response("ok"));
  await serve({ port: 3000 }, app.fetch);
}
`,
    ],
  ]);

  assert(res.error === undefined, `unexpected error: ${res.error ?? ""}`);
  const plan = res.plan!;
  same(plan.appName, "billing-api", "appName from fish.toml");
  same(plan.image, "billing-api:latest", "default image");
  same(plan.namespace, "default", "default namespace");
  assert(plan.replicas === 2, "default replicas is 2");
  assert(plan.ports.length === 1 && plan.ports[0]!.port === 3000, "port 3000");
  assert(
    plan.livenessProbe !== undefined && plan.livenessProbe!.path === "/healthz",
    "liveness probe /healthz",
  );
  assert(
    plan.readinessProbe !== undefined &&
      plan.readinessProbe!.path === "/readyz",
    "readiness probe /readyz",
  );
  assert(plan.migrations.enabled, "migrations enabled");
  assert(
    plan.migrations.files.length === 1 &&
      plan.migrations.files[0]! === "001_init.sql",
    "migration file detected",
  );
  assert(
    plan.envVars.length === 4,
    `expected 4 env vars, got ${plan.envVars.length}`,
  );

  let dbSecret = false;
  let jwtSecret = false;
  let logPlain = false;
  for (const v of plan.envVars) {
    if (v.name === "DATABASE_URL" && v.secret && v.required) dbSecret = true;
    if (v.name === "JWT_SECRET" && v.secret && v.required) jwtSecret = true;
    if (v.name === "LOG_LEVEL" && !v.secret && v.defaultValue === "info")
      logPlain = true;
  }
  assert(dbSecret, "DATABASE_URL is required secret");
  assert(jwtSecret, "JWT_SECRET is required secret");
  assert(logPlain, "LOG_LEVEL is plain config with default");

  removed(res.dir);
});

test("emitK8s generates valid deterministic manifests with security context, probes, ingress and migration job", () => {
  const res = setupProject(
    [
      [
        "fish.toml",
        `[package]
name = "orders-svc"
version = "0.1.0"
entry = "src/main.fsh"
`,
      ],
      ["migrations/001_orders.sql", "CREATE TABLE orders (id INT);"],
      [
        "src/main.fsh",
        `import { loadEnv } from "std:env";
import { health } from "std:health";

type Config = {
  /** @default info */
  LOG_LEVEL?: string;
  DATABASE_URL: string;
};

async function main(): Promise<void> {
  const cfg = loadEnv<Config>();
  let app = new Router();
  health(app, []);
  app.get("/orders", async (_req) => new Response("ok"));
  app.get("/orders/:id", async (_req) => new Response("ok"));
  await serve({ port: 4000 }, app.fetch);
}
`,
      ],
    ],
    "src/main.fsh",
    [],
    {
      namespace: "prod",
      image: "ghcr.io/acme/orders:v1",
      replicas: 3,
    },
  );

  assert(res.error === undefined, `unexpected error: ${res.error ?? ""}`);
  const plan = res.plan!;
  const files1 = emitK8s(plan);
  const files2 = emitDeployTarget(plan, "k8s");
  same(
    formatDeployStdout(files1, "k8s"),
    formatDeployStdout(files2, "k8s"),
    "k8s output is deterministic",
  );

  const cm = fileNamed(files1, "configmap.yaml")!;
  const dep = fileNamed(files1, "deployment.yaml")!;
  const svc = fileNamed(files1, "service.yaml")!;
  const ing = fileNamed(files1, "ingress.yaml")!;
  const job = fileNamed(files1, "migration-job.yaml")!;

  assert(cm.includes("kind: ConfigMap"), "configmap kind");
  assert(cm.includes('"LOG_LEVEL": "info"'), "plain env var in ConfigMap");
  assert(!cm.includes("DATABASE_URL"), "secret must not appear in ConfigMap");

  assert(dep.includes("kind: Deployment"), "deployment kind");
  assert(dep.includes("replicas: 3"), "custom replicas");
  assert(dep.includes('namespace: "prod"'), "custom namespace");
  assert(dep.includes('image: "ghcr.io/acme/orders:v1"'), "custom image");
  assert(dep.includes("runAsNonRoot: true"), "runAsNonRoot enabled");
  assert(
    dep.includes("allowPrivilegeEscalation: false"),
    "allowPrivilegeEscalation disabled",
  );
  assert(
    dep.includes("readOnlyRootFilesystem: true"),
    "readOnlyRootFilesystem enabled",
  );
  assert(dep.includes("containerPort: 4000"), "port 4000");
  assert(dep.includes("secretKeyRef:"), "secret ref in deployment");
  assert(dep.includes('key: "DATABASE_URL"'), "DATABASE_URL secret key");
  assert(dep.includes("livenessProbe:"), "liveness probe");
  assert(dep.includes('path: "/healthz"'), "liveness path");
  assert(dep.includes("readinessProbe:"), "readiness probe");
  assert(dep.includes('path: "/readyz"'), "readiness path");

  assert(svc.includes("kind: Service"), "service kind");
  assert(svc.includes("port: 4000"), "service port 4000");

  assert(ing.includes("kind: Ingress"), "ingress kind");
  assert(ing.includes('path: "/orders"'), "normalized ingress path");
  assert(!ing.includes(":id"), "route params stripped from ingress prefix");

  assert(job.includes("kind: Job"), "migration job kind");
  assert(job.includes("pre-install,pre-upgrade"), "pre-deploy hook annotation");
  assert(job.includes("restartPolicy: OnFailure"), "job restartPolicy");

  const multiDoc = formatDeployStdout(files1, "k8s");
  assert(multiDoc.includes("\n---\n"), "multi-doc YAML separator");

  removed(res.dir);
});

test("emitTerraform generates variables.tf, main.tf and outputs.tf with sensitive secrets", () => {
  const res = setupProject(
    [
      [
        "fish.toml",
        `[package]
name = "worker-api"
version = "0.1.0"
entry = "src/main.fsh"
`,
      ],
      ["migrations/001_init.sql", "CREATE TABLE jobs (id INT);"],
      [
        "src/main.fsh",
        `import { loadEnv } from "std:env";

type Config = {
  /** @default warn */
  LOG_LEVEL?: string;
  API_KEY: string;
};

async function main(): Promise<void> {
  const cfg = loadEnv<Config>();
  let app = new Router();
  app.get("/health", async (_req) => new Response("ok"));
  app.get("/jobs", async (_req) => new Response("ok"));
  await serve({ port: 8081 }, app.fetch);
}
`,
      ],
    ],
    "src/main.fsh",
  );

  assert(res.error === undefined, `unexpected error: ${res.error ?? ""}`);
  const files = emitTerraform(res.plan!);
  const varsTf = fileNamed(files, "variables.tf")!;
  const mainTf = fileNamed(files, "main.tf")!;
  const outTf = fileNamed(files, "outputs.tf")!;

  assert(varsTf.includes('variable "secret_api_key"'), "secret variable name");
  assert(varsTf.includes("sensitive   = true"), "secret marked sensitive");
  assert(varsTf.includes('variable "env_log_level"'), "plain env variable");
  assert(
    varsTf.includes('default     = "warn"'),
    "default value in variables.tf",
  );

  assert(
    mainTf.includes('resource "kubernetes_config_map_v1" "config"'),
    "config map resource",
  );
  assert(
    mainTf.includes('resource "kubernetes_secret_v1" "secrets"'),
    "secret resource",
  );
  assert(
    mainTf.includes('resource "kubernetes_deployment_v1" "app"'),
    "deployment resource",
  );
  assert(
    mainTf.includes('resource "kubernetes_service_v1" "app"'),
    "service resource",
  );
  assert(
    mainTf.includes('resource "kubernetes_ingress_v1" "app"'),
    "ingress resource",
  );
  assert(
    mainTf.includes('resource "kubernetes_job_v1" "migrate"'),
    "migration job resource",
  );
  assert(mainTf.includes("run_as_non_root = true"), "tf security context");
  assert(
    mainTf.includes("read_only_root_filesystem  = true"),
    "tf read_only_root_filesystem",
  );
  assert(mainTf.includes("container_port = 8081"), "tf container port");

  assert(outTf.includes('output "service_name"'), "output service_name");
  assert(outTf.includes('output "ingress_name"'), "output ingress_name");
  assert(
    outTf.includes('output "migration_job_name"'),
    "output migration_job_name",
  );

  // Test --out directory writing.
  const outDir = join(res.dir, "infra");
  const written = writeDeployFiles(outDir, files);
  assert(written.length === 3, "wrote 3 terraform files");
  assert(existsSync(join(outDir, "main.tf")), "main.tf written");
  assert(existsSync(join(outDir, "variables.tf")), "variables.tf written");
  assert(existsSync(join(outDir, "outputs.tf")), "outputs.tf written");
  same(
    readFileSync(join(outDir, "outputs.tf"), "utf8"),
    outTf,
    "written outputs.tf matches content",
  );

  removed(res.dir);
});

test("minimal app without routes or migrations defaults to port 8080 and omits ingress and job", () => {
  const res = setupProject([
    [
      "src/main.fsh",
      `function main(): void {
  console.log("hello");
}
`,
    ],
  ]);

  assert(res.error === undefined, `unexpected error: ${res.error ?? ""}`);
  const plan = res.plan!;
  assert(
    plan.ports.length === 1 && plan.ports[0]!.port === 8080,
    "default 8080",
  );
  assert(plan.routes.length === 0, "no routes");
  assert(!plan.migrations.enabled, "no migrations");

  const k8s = emitK8s(plan);
  assert(fileNamed(k8s, "deployment.yaml") !== undefined, "deployment emitted");
  assert(fileNamed(k8s, "service.yaml") !== undefined, "service emitted");
  assert(fileNamed(k8s, "configmap.yaml") !== undefined, "configmap emitted");
  assert(fileNamed(k8s, "ingress.yaml") === undefined, "ingress omitted");
  assert(
    fileNamed(k8s, "migration-job.yaml") === undefined,
    "migration-job omitted",
  );

  removed(res.dir);
});

test("extractDeployPlan rejects invalid --name, --namespace, --replicas and --image", () => {
  const baseFiles: [string, string][] = [
    ["src/main.fsh", 'function main(): void { console.log("ok"); }\n'],
  ];

  const badName = setupProject(baseFiles, "src/main.fsh", [], {
    name: "Invalid_Name",
  });
  assert(badName.error !== undefined, "invalid --name rejected");
  removed(badName.dir);

  const badNs = setupProject(baseFiles, "src/main.fsh", [], {
    namespace: "BAD-NS",
  });
  assert(badNs.error !== undefined, "invalid --namespace rejected");
  removed(badNs.dir);

  const badReplicas = setupProject(baseFiles, "src/main.fsh", [], {
    replicas: 0,
  });
  assert(badReplicas.error !== undefined, "0 replicas rejected");
  removed(badReplicas.dir);

  const badImage = setupProject(baseFiles, "src/main.fsh", [], {
    image: "img:latest\nmalicious: true",
  });
  assert(badImage.error !== undefined, "image with newline rejected");
  removed(badImage.dir);
});

test("validEnvVarName and extractDeployPlan reject invalid environment variable names", () => {
  assert(validEnvVarName("DATABASE_URL"), "valid env var name");
  assert(validEnvVarName("_PRIVATE_1"), "leading underscore valid");
  assert(!validEnvVarName(""), "empty env var name rejected");
  assert(!validEnvVarName("1BAD"), "leading digit rejected");
  assert(!validEnvVarName("BAD NAME"), "space rejected");
  assert(!validEnvVarName("bad/key"), "slash rejected");
  assert(!validEnvVarName("bad-key"), "dash rejected");

  const badEnv = setupProject([
    [
      "src/main.fsh",
      `function main(): void {
  const x = process.env["BAD NAME"];
  console.log(x ?? "");
}
`,
    ],
  ]);
  assert(
    badEnv.error !== undefined,
    "invalid process.env key should fail extractDeployPlan",
  );
  removed(badEnv.dir);
});

test("writeDeployFiles rejects empty outDir and path traversal attempts", () => {
  const dir = scratch("fish-deploy-guard-");
  const outDir = join(dir, "out");

  let threwEmpty = false;
  try {
    writeDeployFiles("", [{ path: "deployment.yaml", content: "ok\n" }]);
  } catch (_e) {
    threwEmpty = true;
  }
  assert(threwEmpty, "empty outDir should throw");

  let threwParent = false;
  try {
    writeDeployFiles(outDir, [{ path: "../escape.yaml", content: "bad\n" }]);
  } catch (_e) {
    threwParent = true;
  }
  assert(threwParent, "../escape.yaml should throw");
  assert(!existsSync(join(dir, "escape.yaml")), "escaped file not written");

  let threwAbs = false;
  try {
    writeDeployFiles(outDir, [{ path: "/tmp/escape.yaml", content: "bad\n" }]);
  } catch (_e) {
    threwAbs = true;
  }
  assert(threwAbs, "/tmp/escape.yaml should throw");

  let threwBackslash = false;
  try {
    writeDeployFiles(outDir, [{ path: "..\\escape.yaml", content: "bad\n" }]);
  } catch (_e) {
    threwBackslash = true;
  }
  assert(threwBackslash, "backslash path should throw");

  removed(dir);
});
