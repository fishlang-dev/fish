import { existsSync, lstatSync, readdirSync, readFileSync } from "std:fs";
import { dirname, join, resolve } from "std:path";
import { globMatches } from "./reads.fsh";

// The dependencies a project's package.json names, sorted by what a port to Fish does with them:
// replace them with Fish's std, wait for a planned feature that replaces them, give up on native
// addons, or bring pure JavaScript and TypeScript across. Only the installed copies are read. An
// npm workspace root's members, found from its `workspaces` globs, add their own dependencies.

export type Group = "std" | "planned" | "native" | "pure" | "unknown";
export type Dependency = {
  name: string;
  version: string;
  dev: boolean;
  group: Group;
  kind: "native" | "pure" | "unknown";
  equivalent?: { name: string; planned: boolean };
};
export type Dependencies = {
  counts: Record<Group, usize>;
  list: Dependency[];
  problem?: string;
  workspaces?: usize;
};

// What replaces a package: Fish's std, or a planned feature named by its title.
export type Equivalent = { name: string; planned: boolean };
const IN_STD = (name: string): Equivalent => ({ name, planned: false });
const PLANNED = (title: string): Equivalent => ({ name: title, planned: true });
const EQUIVALENTS = equivalents();

export function packageEquivalents(): [string, Equivalent][] {
  let out: [string, Equivalent][] = [];
  for (const [pkg, eq] of EQUIVALENTS) {
    out.push([pkg, { name: eq.name, planned: eq.planned }]);
  }
  return out;
}

function equivalents(): Map<string, Equivalent> {
  let m = new Map<string, Equivalent>();
  add(
    m,
    [
      "express",
      "hono",
      "fastify",
      "koa",
      "polka",
      "restify",
      "@hono/node-server",
    ],
    IN_STD("serve and Router"),
  );
  // async-mutex holds its lock across `await`, which a Semaphore's permit can and a Lock can't.
  m.set("async-mutex", IN_STD("Semaphore"));
  m.set("p-limit", IN_STD("Semaphore"));
  // p-all runs a list of tasks and rejects with the first to fail.
  m.set(
    "p-all",
    IN_STD("taskGroup, with { maxConcurrent: n } for a concurrency limit"),
  );
  m.set("p-map", IN_STD("std:async's mapConcurrent"));
  add(
    m,
    ["streaming-iterables", "it-batch", "it-parallel-batch"],
    IN_STD("std:async's buffered, mapStream and batched"),
  );
  add(
    m,
    ["lodash.debounce", "debounce", "just-debounce-it"],
    IN_STD("std:async's debounce"),
  );
  add(
    m,
    ["lodash.throttle", "throttle-debounce"],
    IN_STD("std:async's throttle and debounce"),
  );
  m.set("dataloader", IN_STD("std:async's DataLoader"));
  m.set("abort-controller", IN_STD("AbortController"));
  add(
    m,
    ["url-parse", "whatwg-url", "query-string", "querystringify"],
    IN_STD("URL and URLSearchParams"),
  );
  m.set(
    "urlpattern-polyfill",
    IN_STD("URLPattern, for pathnames and hostnames"),
  );
  add(
    m,
    ["node-fetch", "axios", "undici", "got", "cross-fetch", "superagent", "ky"],
    IN_STD("fetch"),
  );
  add(
    m,
    ["tough-cookie", "fetch-cookie"],
    IN_STD("CookieJar, given to fetch as cookieJar"),
  );
  add(
    m,
    ["https-proxy-agent", "http-proxy-agent", "proxy-agent", "global-agent"],
    IN_STD("fetch, which reads HTTP_PROXY, HTTPS_PROXY and NO_PROXY"),
  );
  add(
    m,
    ["agentkeepalive", "follow-redirects"],
    IN_STD("fetch, which keeps connections alive and follows redirects"),
  );
  add(
    m,
    ["commander", "yargs", "minimist", "mri", "meow", "cac"],
    IN_STD("std:util's parseArgs<T>"),
  );
  add(
    m,
    ["chalk", "picocolors", "kleur", "colorette", "ansi-colors"],
    IN_STD("std:util's styleText"),
  );
  add(
    m,
    ["strip-ansi", "ansi-regex"],
    IN_STD("std:util's stripVTControlCharacters"),
  );
  m.set("debug", IN_STD("std:util's debuglog"));
  add(
    m,
    ["dotenv", "env-var", "envalid", "@t3-oss/env-core"],
    IN_STD("std:env's loadEnv<T>(), reading process.env and .env into a type"),
  );
  add(
    m,
    ["ws", "express-ws", "@hono/node-ws"],
    IN_STD("Router.ws for a server, and the WebSocket global for a client"),
  );
  m.set(
    "reconnecting-websocket",
    IN_STD("the WebSocket global, with its reconnect option"),
  );
  add(
    m,
    ["eventsource", "@microsoft/fetch-event-source"],
    IN_STD("the EventSource global"),
  );
  add(
    m,
    ["ipaddr.js", "ip-address", "ip-cidr", "is-ip", "cidr-tools"],
    IN_STD("std:net's IpAddr, SocketAddr, CidrRange and isIP"),
  );
  add(
    m,
    ["json-rpc-2.0", "jayson"],
    IN_STD("std:jsonrpc's RpcServer and RpcClient"),
  );
  add(
    m,
    ["@modelcontextprotocol/sdk", "fastmcp"],
    IN_STD("std:mcp's McpServer, its tools' schemas written from their types"),
  );
  add(
    m,
    [
      "openai",
      "@anthropic-ai/sdk",
      "ai",
      "@ai-sdk/openai",
      "@ai-sdk/anthropic",
    ],
    IN_STD(
      "std:llm's LlmClient, with OpenAI-compatible and Anthropic providers, structured output, streaming and typed tools",
    ),
  );
  add(
    m,
    ["simple-oauth2", "arctic"],
    IN_STD("std:oauth's OAuthClient, with PKCE and GitHub and Google presets"),
  );
  m.set(
    "openid-client",
    IN_STD("std:oauth's discover and verifyIdToken, over its OAuthClient"),
  );
  add(
    m,
    ["@simplewebauthn/server", "fido2-lib"],
    IN_STD(
      "std:webauthn's registrationOptions, verifyRegistration and verifyAuthentication, with 'none' attestation",
    ),
  );
  m.set(
    "uuid",
    IN_STD("crypto.randomUUID and crypto.randomUUIDv7, for v4 and v7"),
  );
  m.set("ulid", IN_STD("std:ulid's ulid and decodeTime"));
  m.set("nanoid", IN_STD("crypto.getRandomValues, to build IDs from"));
  add(
    m,
    ["dayjs", "date-fns", "moment", "luxon"],
    IN_STD(
      "Date.parse for ISO 8601 and HTTP dates, and std:date's format, addDays, startOfDay and differenceInDays",
    ),
  );
  add(m, ["pino", "winston", "bunyan"], IN_STD("std:log"));
  add(
    m,
    ["prom-client", "express-prom-bundle"],
    IN_STD("std:metrics, with request metrics recorded by serve"),
  );
  add(
    m,
    ["@godaddy/terminus", "lightship"],
    IN_STD(
      "std:health's health, serving /healthz and /readyz with readiness failing while serve drains",
    ),
  );
  add(
    m,
    ["@sentry/node", "@sentry/bun"],
    IN_STD(
      "std:sentry's init, captureException and captureMessage, with handler panics reported by serve",
    ),
  );
  add(
    m,
    [
      "@opentelemetry/api",
      "@opentelemetry/sdk-node",
      "@opentelemetry/sdk-trace-node",
      "@opentelemetry/sdk-trace-base",
      "@opentelemetry/exporter-trace-otlp-http",
      "@opentelemetry/instrumentation-http",
      "@opentelemetry/instrumentation-undici",
      "@opentelemetry/instrumentation-pg",
    ],
    IN_STD("the std:trace module"),
  );
  add(m, ["pg", "postgres"], IN_STD("the postgres module's Pool"));
  add(m, ["mysql", "mysql2"], IN_STD("std:mysql's Pool"));
  add(m, ["better-sqlite3", "sqlite3"], IN_STD("std:sqlite's Database"));
  add(
    m,
    ["lmdb", "node-lmdb", "level", "classic-level", "leveldown"],
    IN_STD("std:kv's KvStore"),
  );
  add(
    m,
    ["minisearch", "lunr", "flexsearch", "elasticlunr"],
    IN_STD("std:search's SearchIndex"),
  );
  add(
    m,
    ["make-plural", "plurals-cldr", "@formatjs/intl-pluralrules"],
    IN_STD(
      "Intl.PluralRules and std:intl's pluralCategory and ordinalCategory",
    ),
  );
  add(
    m,
    ["graphemer", "grapheme-splitter", "@formatjs/intl-segmenter"],
    IN_STD("Intl.Segmenter and string.graphemes()"),
  );
  add(
    m,
    [
      "intl-messageformat",
      "@formatjs/intl",
      "messageformat",
      "@messageformat/core",
    ],
    IN_STD(
      "std:i18n's typed Messages catalog, made from the locale files fish.toml names under [i18n]",
    ),
  );
  add(
    m,
    ["node-pg-migrate", "umzug", "postgres-migrations", "db-migrate"],
    IN_STD("std:migrations, applied by Pool.migrate and Database.migrate"),
  );
  add(
    m,
    ["pg-boss", "graphile-worker"],
    IN_STD(
      "std:postgres's PostgresQueue and std:sqlite's SqliteQueue, from std:jobs",
    ),
  );
  m.set(
    "pg-listen",
    IN_STD(
      "std:postgres's Pool.listen and Pool.notify, listening again after a reconnect",
    ),
  );
  m.set(
    "pg-copy-streams",
    IN_STD(
      "std:postgres's Pool.copyFrom and Pool.copyTo, COPY in the text format",
    ),
  );
  m.set(
    "pg-logical-replication",
    IN_STD(
      "std:postgres's Replication, committed row changes from a logical replication slot",
    ),
  );
  m.set(
    "kysely",
    IN_STD(
      "std:query's Kysely, compiling to SQL for std:postgres and std:sqlite",
    ),
  );
  m.set(
    "kysely-codegen",
    IN_STD(
      "fishc db pull, writing a DB type from a live Postgres or SQLite schema",
    ),
  );
  m.set(
    "drizzle-kit",
    IN_STD("fishc db diff, writing SQL migrations from changed table types"),
  );
  add(m, ["tar", "tar-stream", "tar-fs"], IN_STD("the std:tar module"));
  add(
    m,
    ["adm-zip", "jszip", "yauzl", "yazl", "unzipper", "extract-zip"],
    IN_STD("the std:zip module"),
  );
  m.set("archiver", IN_STD("the std:zip and std:tar modules"));
  add(m, ["ioredis", "redis"], IN_STD("std:redis's createClient"));
  m.set(
    "kafkajs",
    IN_STD(
      "std:kafka's Kafka, with consumers read through for await rather than run({ eachMessage })",
    ),
  );
  add(
    m,
    ["nats", "@nats-io/transport-node"],
    IN_STD(
      "std:nats's connect, with subscriptions read through for await over messages()",
    ),
  );
  add(
    m,
    ["mqtt", "async-mqtt"],
    IN_STD(
      "std:mqtt's connectAsync, with messages read through for await over messages()",
    ),
  );
  m.set("mongodb", IN_STD("std:mongodb's MongoClient"));
  m.set(
    "mongoose",
    IN_STD(
      "std:mongodb's MongoClient, its collections typed as Fish types rather than through schemas",
    ),
  );
  m.set("amqplib", IN_STD("std:amqp's connect"));
  add(
    m,
    ["glob", "fast-glob", "globby"],
    IN_STD("fs.glob, fs.globSync and Bun.Glob"),
  );
  m.set(
    "fs-extra",
    IN_STD(
      "std:fs's mkdirSync, rmSync and cpSync, and std:fs/promises's mkdir, rm and cp",
    ),
  );
  m.set("chokidar", IN_STD("std:fs/promises's watch"));
  m.set(
    "tmp",
    IN_STD(
      "std:fs's tempFile, mkdtempSync and mkdtempDisposableSync, and std:fs/promises's mkdtemp and mkdtempDisposable",
    ),
  );
  m.set(
    "write-file-atomic",
    IN_STD(
      "std:fs's writeFileAtomicSync and std:fs/promises's writeFileAtomic",
    ),
  );
  m.set(
    "proper-lockfile",
    IN_STD("std:fs's lockFileSync and std:fs/promises's lockFile"),
  );
  add(
    m,
    ["execa", "cross-spawn"],
    IN_STD("std:child_process's spawn, exec and execFile"),
  );
  m.set("node-pty", IN_STD("std:pty's openPty"));
  add(
    m,
    ["simple-git", "isomorphic-git"],
    IN_STD("std:git's GitRepo and openRepo"),
  );
  add(
    m,
    ["node-cron", "cron"],
    IN_STD("schedule, with five-field cron expressions"),
  );
  add(
    m,
    ["accepts", "negotiator"],
    IN_STD("req.accepts and req.acceptsLanguages"),
  );
  m.set("vhost", IN_STD("Router.host"));
  add(
    m,
    ["http-problem-details", "problem-json"],
    IN_STD("std:problem's Problem"),
  );
  add(
    m,
    ["express-sslify", "express-force-https"],
    IN_STD("httpsRedirect, served on port 80 beside the HTTPS server"),
  );
  m.set("cors", IN_STD("std:cors's cors"));
  m.set("morgan", IN_STD("std:logger's logger"));
  m.set("body-parser", IN_STD("req.json, req.text and req.formData"));
  m.set(
    "server-timing",
    IN_STD("res.timing, which serve sends unless NODE_ENV is production"),
  );
  m.set("compression", IN_STD("std:compress's compress"));
  m.set("express-idempotency", IN_STD("std:idempotency's idempotency"));
  m.set("etag", IN_STD("std:etag's etagOf"));
  add(m, ["apicache", "@fastify/caching"], IN_STD("std:httpcache's cache"));
  m.set(
    "zod",
    IN_STD(
      "zod's schemas lowered to Fish types while compiling, read by parse, safeParse and safeParseAsync",
    ),
  );
  add(
    m,
    ["@pollyjs/core", "nock-record"],
    IN_STD("std:cassette's cassette, fetch recorded once and replayed offline"),
  );
  add(
    m,
    ["k6", "@types/k6", "autocannon", "artillery"],
    IN_STD("fishc load, running a k6-style scenario with std:load's check"),
  );
  add(
    m,
    ["express-rate-limit", "hono-rate-limiter"],
    IN_STD("std:ratelimit's rateLimit"),
  );
  add(m, ["lru-cache", "quick-lru", "node-cache"], IN_STD("std:cache's Cache"));
  add(m, ["generic-pool", "tarn"], IN_STD("std:pool's Pool"));
  add(m, ["n-readlines", "line-reader"], IN_STD("std:io's BufReader"));
  m.set("connect-timeout", IN_STD("std:timeout's timeout"));
  m.set("p-timeout", IN_STD("std:async's withTimeout"));
  add(
    m,
    ["@octokit/webhooks-methods", "svix", "standardwebhooks"],
    IN_STD("std:webhook's verifyWebhook and webhook"),
  );
  add(
    m,
    ["@octokit/app", "@octokit/rest", "octokit"],
    IN_STD("std:github's GitHubApp"),
  );
  add(
    m,
    ["express-session", "connect-redis", "hono-sessions"],
    IN_STD("std:session's session and req.session"),
  );
  add(
    m,
    ["csurf", "csrf-csrf", "@fastify/csrf-protection"],
    IN_STD("std:csrf's csrf and csrfToken"),
  );
  add(
    m,
    ["helmet", "@fastify/helmet", "koa-helmet"],
    IN_STD("std:security's securityHeaders"),
  );
  add(m, ["cookie", "cookie-parser"], IN_STD("req.cookies and res.cookies"));
  add(
    m,
    ["serve-static", "@fastify/static", "koa-static", "sirv"],
    IN_STD("Router.static"),
  );
  add(
    m,
    [
      "swagger-jsdoc",
      "@fastify/swagger",
      "@hono/zod-openapi",
      "hono-openapi",
      "@asteasolutions/zod-to-openapi",
      "tsoa",
    ],
    IN_STD(
      "fishc openapi and Router.openapi, from Router handlers that say their types",
    ),
  );
  add(
    m,
    [
      "swagger-ui-express",
      "swagger-ui-dist",
      "@fastify/swagger-ui",
      "@hono/swagger-ui",
      "redoc",
      "@scalar/api-reference",
    ],
    IN_STD(
      "Router.docs, an HTML page of the routes rendered from their OpenAPI document",
    ),
  );
  add(
    m,
    ["marked", "markdown-it", "commonmark"],
    IN_STD("std:markdown's markdownToHtml"),
  );
  add(m, ["sanitize-html", "dompurify"], IN_STD("std:sanitize's sanitizeHtml"));
  add(
    m,
    ["decimal.js", "big.js", "bignumber.js"],
    IN_STD("std:decimal's Decimal"),
  );
  add(
    m,
    ["sharp", "jimp", "pngjs", "jpeg-js"],
    IN_STD(
      "std:image's Image: decode, resize, crop and encode JPEG, PNG and WebP",
    ),
  );
  add(
    m,
    ["@extism/extism"],
    IN_STD(
      "std:wasm's Plugin: core WebAssembly plugins called with numbers under memory and fuel limits",
    ),
  );
  add(
    m,
    ["seedrandom", "random-seed", "pure-rand"],
    IN_STD("std:random's Random, seeded and repeatable"),
  );
  add(
    m,
    ["csv-parse", "csv-stringify", "papaparse"],
    IN_STD("std:csv's parseCsv<Row>, toCsv and CsvReader"),
  );
  add(
    m,
    ["peggy", "pegjs"],
    IN_STD("std:peg's @grammar, typed from labels rather than actions"),
  );
  add(
    m,
    ["fast-xml-parser", "sax", "saxes", "xml2js", "xmlbuilder", "xmlbuilder2"],
    IN_STD("std:xml's XmlParser, parseXml and XmlBuilder"),
  );
  add(
    m,
    ["xlsx", "exceljs", "read-excel-file", "write-excel-file", "node-xlsx"],
    IN_STD("std:xlsx's readXlsx, writeXlsx, parseXlsx and toXlsx"),
  );
  add(
    m,
    ["chart.js", "recharts", "echarts", "chartjs-node-canvas"],
    IN_STD(
      "std:chart's renderChartSvg, renderChartHtml, renderChartPng and chart",
    ),
  );
  add(
    m,
    ["smol-toml", "@iarna/toml", "toml", "@ltd/j-toml"],
    IN_STD("std:toml's parseToml<T>"),
  );
  add(
    m,
    ["js-yaml", "yaml", "yamljs"],
    IN_STD("std:yaml's parse<T>, parseAll<T> and stringify"),
  );
  add(
    m,
    ["@msgpack/msgpack", "msgpackr", "msgpack-lite", "msgpack5"],
    IN_STD("@derive(MessagePack), with toMessagePack and fromMessagePack"),
  );
  add(
    m,
    ["cbor", "cbor-x", "cborg", "cbor-js"],
    IN_STD("@derive(Cbor), with toCbor and fromCbor"),
  );
  add(
    m,
    ["testcontainers", "@testcontainers/postgresql", "@testcontainers/redis"],
    IN_STD(
      "std:services's postgres, redis and container, torn down with the test",
    ),
  );
  add(
    m,
    ["supertest", "light-my-request"],
    IN_STD(
      "std:testclient's testClient, sending requests to a Router in process",
    ),
  );
  add(
    m,
    [
      "http-proxy",
      "http-proxy-middleware",
      "express-http-proxy",
      "@fastify/http-proxy",
    ],
    IN_STD(
      "std:proxy's proxyTo, forwarding a Router's other requests to a service",
    ),
  );
  m.set(
    "nodemailer",
    IN_STD("std:smtp's createTransport and SmtpTransport.sendMail"),
  );
  add(
    m,
    [
      "@react-email/components",
      "@react-email/render",
      "react-email",
      "html-to-text",
    ],
    IN_STD("std:email's renderEmail, plainText and Email components"),
  );
  add(
    m,
    ["sd-notify", "systemd-socket", "socket-activation"],
    IN_STD(
      "std:systemd's ready and watchdog, and listeners taken from LISTEN_FDS by bind",
    ),
  );
  m.set(
    "eventemitter3",
    IN_STD(
      "std:events's EventEmitter, with on, once, emit, emitAsync, listenerCount and removeAllListeners",
    ),
  );
  add(m, ["open", "opn", "open-cli"], IN_STD("std:cli's openExternal"));
  add(
    m,
    ["inquirer", "prompts", "@inquirer/prompts", "enquirer"],
    IN_STD("std:cli's confirm, input, password and select"),
  );
  add(
    m,
    ["string-width", "text-table", "cli-table3", "columnify"],
    IN_STD("std:cli's displayWidth, formatTable and printTable"),
  );
  add(
    m,
    ["env-paths", "xdg-basedir", "appdirsjs", "platform-folders"],
    IN_STD("std:cli's appDirs"),
  );
  add(m, ["ora", "nanospinner", "yocto-spinner"], IN_STD("std:cli's Spinner"));
  add(m, ["cli-progress", "progress"], IN_STD("std:cli's ProgressBar"));
  add(
    m,
    ["diff", "fast-diff"],
    IN_STD("std:diff's diffLines, diffHunks and unifiedDiff"),
  );
  add(
    m,
    [
      "@openfeature/server-sdk",
      "launchdarkly-node-server-sdk",
      "unleash-client",
    ],
    IN_STD("std:flags's FlagStore, Flags and loadFlags"),
  );
  add(
    m,
    ["qrcode", "qrcode-terminal"],
    IN_STD("std:qr's encode, toSvg, toPng and toTerminal"),
  );
  add(
    m,
    ["yjs", "automerge", "@automerge/automerge"],
    IN_STD("std:crdt's GCounter, PNCounter, LWWMap and Text"),
  );
  add(
    m,
    ["jest", "vitest", "mocha"],
    IN_STD(
      "describe, it and test blocks run by fishc test, with std:test's expect",
    ),
  );
  m.set(
    "@grpc/grpc-js",
    IN_STD(
      "std:grpc, with messages and services as @message classes and @service interfaces",
    ),
  );
  add(
    m,
    [
      "graphql",
      "graphql-yoga",
      "@apollo/server",
      "apollo-server",
      "apollo-server-express",
      "type-graphql",
      "@graphql-tools/schema",
      "express-graphql",
      "graphql-http",
      "graphql-ws",
      "graphql-subscriptions",
    ],
    IN_STD(
      "std:graphql, with @objectType, @inputType and @interfaceType declarations, enums and unions as the schema, DataLoader batching, Schema.handler serving it and Schema.ws serving subscriptions over graphql-ws",
    ),
  );
  add(
    m,
    ["@aws-sdk/client-s3", "@aws-sdk/s3-request-presigner"],
    IN_STD("std:s3's S3Client, as Bun's"),
  );
  add(
    m,
    [
      "passport-http-bearer",
      "passport-http",
      "passport-headerapikey",
      "express-basic-auth",
    ],
    IN_STD(
      "std:auth's bearerAuth, basicAuth and apiKeyAuth, with req.user<User>()",
    ),
  );
  add(
    m,
    ["accesscontrol", "@casl/ability", "express-jwt-permissions"],
    IN_STD(
      "std:auth's requireRole and Permissions, over typed role and action unions",
    ),
  );
  add(
    m,
    ["argon2", "jsonwebtoken", "jose"],
    IN_STD(
      "std:auth's signJwt, verifyJwt, hashPassword and verifyPassword (and their Sync forms)",
    ),
  );
  add(
    m,
    ["numeral", "format-number", "number-format.js"],
    IN_STD("std:math's formatNumber"),
  );
  add(
    m,
    ["simple-statistics", "stats-lite"],
    IN_STD("std:math's mean, median, percentile and stddev"),
  );
  add(m, ["denque", "double-ended-queue"], IN_STD("std:collections's Deque"));
  add(
    m,
    [
      "heap-js",
      "tinyqueue",
      "js-priority-queue",
      "fastpriorityqueue",
      "@datastructures-js/priority-queue",
    ],
    IN_STD("std:collections's PriorityQueue"),
  );
  add(
    m,
    [
      "sorted-btree",
      "bintrees",
      "functional-red-black-tree",
      "@js-sdsl/ordered-map",
      "@js-sdsl/ordered-set",
    ],
    IN_STD("std:collections's SortedMap and SortedSet"),
  );
  add(
    m,
    ["bitset", "fastbitset", "typedfastbitset", "bitset.js"],
    IN_STD("std:collections's BitSet"),
  );
  add(
    m,
    ["immutable", "mori", "hamt_plus", "@collectable/core"],
    IN_STD("std:collections's PersistentList and PersistentMap"),
  );
  m.set(
    "cookie-signature",
    IN_STD(
      "std:auth's signToken and verifyToken, which also expire and carry a purpose",
    ),
  );
  add(
    m,
    ["otplib", "speakeasy", "otpauth", "node-2fa"],
    IN_STD("std:auth's totp, verifyTotp, totpSecret and totpUri"),
  );
  add(
    m,
    ["hi-base32", "base32-encode", "base32-decode", "rfc4648", "base32.js"],
    IN_STD("std:encoding's toBase32 and fromBase32"),
  );
  add(
    m,
    ["bs58", "base-x", "base58-js"],
    IN_STD("std:encoding's toBase58 and fromBase58"),
  );
  add(
    m,
    ["punycode", "tr46", "idna-uts46-hx"],
    IN_STD("std:text's domainToASCII and domainToUnicode, and URL hosts"),
  );
  add(
    m,
    ["slugify", "@sindresorhus/slugify", "slug", "url-slug"],
    IN_STD("std:text's slugify"),
  );
  add(
    m,
    [
      "escape-html",
      "he",
      "html-entities",
      "entities",
      "html-escaper",
      "lodash.escape",
      "lodash.unescape",
    ],
    IN_STD("std:text's escapeHtml and unescapeHtml"),
  );
  add(
    m,
    [
      "leven",
      "fastest-levenshtein",
      "fast-levenshtein",
      "js-levenshtein",
      "damerau-levenshtein",
      "didyoumean",
      "closest-match",
    ],
    IN_STD("std:text's levenshtein, damerauLevenshtein and closest"),
  );
  add(
    m,
    ["word-wrap", "wordwrap", "dedent", "ts-dedent", "split-lines"],
    IN_STD("std:text's wrap, dedent, displayWidth and splitLines"),
  );
  add(
    m,
    [
      "change-case",
      "camelcase",
      "decamelize",
      "snake-case",
      "param-case",
      "pascal-case",
      "constant-case",
      "lodash.camelcase",
      "lodash.snakecase",
      "lodash.kebabcase",
    ],
    IN_STD(
      "std:text's toCamelCase, toSnakeCase, toKebabCase, toPascalCase and toConstantCase, also while compiling",
    ),
  );
  add(
    m,
    ["bcryptjs", "bcrypt"],
    IN_STD("Bun.password (argon2id and bcrypt) and std:auth's hashPassword"),
  );
  m.set(
    "@noble/ciphers",
    IN_STD("crypto.encrypt and decrypt, with AES-256-GCM or ChaCha20-Poly1305"),
  );
  add(
    m,
    ["pbkdf2", "futoin-hkdf", "@panva/hkdf"],
    IN_STD("crypto.pbkdf2Sync and hkdfSync, and their awaited pbkdf2 and hkdf"),
  );
  m.set(
    "@noble/ed25519",
    IN_STD(
      "crypto.sign and verify, with Ed25519 keys from generateKeyPairSync, createPrivateKey and createPublicKey",
    ),
  );
  return m;
}

// The npm package name an import specifier refers to, or undefined for relative, absolute or
// protocol specifiers (`std:`, `node:`, `bun:`, `http:`, `https:`).
export function packageNameOf(specifier: string): string | undefined {
  if (
    specifier === "" ||
    specifier.startsWith(".") ||
    specifier.startsWith("/") ||
    specifier.includes(":")
  )
    return undefined;
  if (specifier.startsWith("@")) {
    const first = specifier.indexOf("/");
    if (first < 0) return undefined;
    const second = specifier.indexOf("/", first + 1);
    return second < 0 ? specifier : specifier.slice(0, second);
  }
  const slash = specifier.indexOf("/");
  return slash < 0 ? specifier : specifier.slice(0, slash);
}

// What in Fish's std replaces the package `specifier` imports, or undefined when std doesn't
// replace it (including planned features not in std yet).
export function stdReplacement(specifier: string): string | undefined {
  const pkg = packageNameOf(specifier);
  if (pkg === undefined) return undefined;
  const e = EQUIVALENTS.get(pkg!);
  return e !== undefined && !e.planned ? e.name : undefined;
}

// What a file importing the package waits on before it ports: the planned feature replacing it,
// nothing when std does, or the package itself when nothing is mapped.
export function waitOf(name: string): string | undefined {
  const e = EQUIVALENTS.get(name);
  if (e === undefined) return `package ${name}`;
  return e.planned ? e.name : undefined;
}

function add(
  m: Mut<Map<string, Equivalent>>,
  names: Ref<string[]>,
  e: Ref<Equivalent>,
) {
  for (const p of names) m.set(p, { name: e.name, planned: e.planned });
}

// Packages a native addon builds or loads its compiled code through.
const NATIVE_HELPERS = new Set([
  "node-gyp-build",
  "bindings",
  "node-addon-api",
  "prebuild",
  "prebuild-install",
  "nan",
  "node-pre-gyp",
  "@mapbox/node-pre-gyp",
]);
// A prebuilt binary's package names its platform and then its processor, as in
// `@esbuild/darwin-arm64`, `sharp-linux-x64` or `turbo-darwin-64`.
const PLATFORMS =
  /(^|[-/@])(darwin|linux|win32|freebsd|android)-(x64|arm64|ia32|arm|64|universal|x86|ppc64|s390x|riscv64|loong64|mips64el)([-.]|$)/;

// A dependency list's versions as written: one that isn't a string, as in `"odd": 1`, is passed
// over where the list is read, rather than failing the whole parse.
export type Versions = { [name: string]: string | f64 | boolean | null };

// The fields of a package.json read here. Fish checks them as it parses; TypeScript doesn't, so
// each is still checked where it is read.
export type PackageFields = {
  dependencies?: Versions;
  devDependencies?: Versions;
  optionalDependencies?: Versions;
  gypfile?: boolean;
};

const isObject = (v: Ref<unknown>): boolean =>
  typeof v === "object" && v !== null && !Array.isArray(v);

// What a failed read or parse says, or `otherwise` for what isn't an Error, as Fish's JsonError
// and IoError aren't.
function messageOf(e: Ref<unknown>, otherwise: string): string {
  return e instanceof Error ? e.message : otherwise;
}

// A package.json's fields, or why it can't be read. A file whose fields have other types than
// these reads as having none of them.
/** @throws {IoError} */
export function readPackage(path: string): PackageFields | string {
  const text = readFileSync(path, "utf8").replace(/^\uFEFF/, "");
  try {
    const v: unknown = JSON.parse(text);
    if (!isObject(v)) return "it isn't an object";
  } catch (e) {
    return messageOf(e, "it isn't JSON");
  }
  try {
    return JSON.parse<PackageFields>(text);
  } catch (_e) {
    return {};
  }
}

// The project's dependencies, or nothing when it has no package.json.
export function dependencies(dir: string): Dependencies | undefined {
  const path = join(dir, "package.json");
  if (!existsSync(path)) return undefined;
  let counts: Record<Group, usize> = {
    std: 0,
    planned: 0,
    native: 0,
    pure: 0,
    unknown: 0,
  };
  let manifest: PackageFields = {};
  try {
    const read = readPackage(path);
    if (typeof read === "string")
      return {
        counts,
        list: [],
        problem: `package.json can't be read: ${read}`,
      };
    manifest = read;
  } catch (e) {
    return {
      counts,
      list: [],
      problem: `package.json can't be read: ${messageOf(e, "it can't be opened")}`,
    };
  }
  let runtime = named(manifest.dependencies, false, dir);
  let devs = named(manifest.devDependencies, true, dir);
  const members = workspaceDirs(dir, workspaceGlobs(path));
  let local = new Set<string>();
  for (const m of members) {
    const name = packageName(join(m, "package.json"));
    if (name !== undefined) local.add(name);
  }
  for (const m of members) {
    let fields: PackageFields = {};
    try {
      const read = readPackage(join(m, "package.json"));
      if (typeof read !== "string") fields = read;
    } catch (_e) {
      continue;
    }
    for (const n of named(fields.dependencies, false, m)) {
      if (!local.has(n.name) && !runtime.some((r) => r.name === n.name))
        runtime.push(n.clone());
    }
    for (const n of named(fields.devDependencies, true, m)) {
      if (!local.has(n.name)) devs.push(n.clone());
    }
  }
  // A package in both lists counts once, as the dependency it is at run time, and a package
  // several workspaces list counts once.
  let devOnly: Named[] = [];
  while (devs.length > 0) {
    const d = devs.shift()!;
    if (
      !runtime.some((r) => r.name === d.name) &&
      !devOnly.some((o) => o.name === d.name)
    )
      devOnly.push(d);
  }
  let list: Dependency[] = [];
  for (const { name, version, dev, from } of [...runtime, ...devOnly]) {
    const kind = kindOf(installed(from, name));
    const equivalent = EQUIVALENTS.get(name);
    let group: Group = kind;
    if (equivalent !== undefined)
      group = equivalent.planned ? "planned" : "std";
    bump(counts, group);
    let d: Dependency = { name, version, dev, group, kind };
    if (equivalent !== undefined) d.equivalent = equivalent;
    list.push(d);
  }
  // Yarn's Plug'n'Play keeps packages in zip archives, with no node_modules to read.
  const pnp =
    existsSync(join(dir, ".pnp.cjs")) && !existsSync(join(dir, "node_modules"));
  let result: Dependencies = { counts, list };
  if (members.length > 0) result.workspaces = members.length;
  if (pnp)
    result.problem =
      "this project installs with Yarn Plug'n'Play, whose packages Fish can't read, so they show as not installed";
  return result;
}

// A dependency as a manifest names it, with the directory of that manifest, where its installed
// copy is looked for first.
type Named = { name: string; version: string; dev: boolean; from: string };

function named(
  deps: Ref<Versions | undefined>,
  dev: boolean,
  from: string,
): Named[] {
  let out: Named[] = [];
  if (deps === undefined || !isObject(deps)) return out;
  for (const [name, version] of Object.entries(deps)) {
    if (typeof version === "string") out.push({ name, version, dev, from });
  }
  return out;
}

// A root's `workspaces` as npm writes them, a list of globs, or as Yarn also allows, an object
// whose `packages` holds them. Anything else names none.
function workspaceGlobs(path: string): string[] {
  try {
    const text = readFileSync(path, "utf8").replace(/^\uFEFF/, "");
    try {
      const listed = JSON.parse<{ workspaces?: string[] }>(text).workspaces;
      if (listed !== undefined) return listed;
    } catch (_e) {
      const packages = JSON.parse<{ workspaces?: { packages?: string[] } }>(
        text,
      ).workspaces?.packages;
      if (packages !== undefined) return packages;
    }
  } catch (_e) {
    return [];
  }
  return [];
}

function packageName(path: string): string | undefined {
  try {
    return JSON.parse<{ name?: string }>(
      readFileSync(path, "utf8").replace(/^\uFEFF/, ""),
    ).name;
  } catch (_e) {
    return undefined;
  }
}

// The directories below the root holding a package.json whose path matches one of the globs and
// none of the `!` ones, in sorted order. Hidden directories, node_modules
// and links are passed over; a glob without `**` is followed no deeper than its own segments.
function workspaceDirs(root: string, globs: Ref<string[]>): string[] {
  let include: string[] = [];
  let exclude: string[] = [];
  let depth: usize = 0;
  for (const g of globs) {
    const negated = g.startsWith("!");
    const p = (negated ? g.slice(1) : g)
      .replace(/^(\.\/)+/, "")
      .replace(/\/+$/, "");
    if (p === "" || p === ".") continue;
    if (negated) {
      exclude.push(p);
      continue;
    }
    include.push(p);
    const segments = p.split("/");
    const most: usize = segments.includes("**")
      ? WORKSPACE_DEPTH
      : segments.length;
    if (most > depth) depth = most;
  }
  let out: string[] = [];
  if (include.length > 0)
    findWorkspaces(root, "", include, exclude, depth, out);
  return out;
}

// ponytail: how far a `**` glob is followed, deep enough for any monorepo's layout.
const WORKSPACE_DEPTH: usize = 6;

function findWorkspaces(
  root: string,
  rel: string,
  include: Ref<string[]>,
  exclude: Ref<string[]>,
  depth: usize,
  out: Mut<string[]>,
): void {
  if (depth === 0) return;
  let names: string[] = [];
  try {
    names = readdirSync(rel === "" ? root : join(root, rel));
  } catch (_e) {
    return;
  }
  names.sort();
  for (const name of names) {
    if (name === "node_modules" || name.startsWith(".")) continue;
    const r = rel === "" ? name : `${rel}/${name}`;
    const path = join(root, r);
    let directory = false;
    try {
      directory = lstatSync(path).isDirectory();
    } catch (_e) {
      continue;
    }
    if (!directory) continue;
    if (
      existsSync(join(path, "package.json")) &&
      include.some((g) => globMatches(g, r)) &&
      !exclude.some((g) => globMatches(g, r))
    )
      out.push(path);
    findWorkspaces(root, r, include, exclude, depth - 1, out);
  }
}

function bump(counts: Mut<Record<Group, usize>>, g: Group) {
  switch (g) {
    case "std":
      counts.std++;
      break;
    case "planned":
      counts.planned++;
      break;
    case "native":
      counts.native++;
      break;
    case "pure":
      counts.pure++;
      break;
    case "unknown":
      counts.unknown++;
      break;
  }
}

export function countOf(counts: Ref<Record<Group, usize>>, g: Group): usize {
  if (g === "std") return counts.std;
  if (g === "planned") return counts.planned;
  if (g === "native") return counts.native;
  if (g === "pure") return counts.pure;
  return counts.unknown;
}

// Where a package is installed, found as Node finds it: in the project's node_modules or that of
// any directory above it, where package managers hoist shared dependencies.
function installed(dir: string, name: string): string {
  for (let at = resolve(dir); ; at = dirname(at)) {
    const path = join(at, "node_modules", name);
    if (existsSync(join(path, "package.json")) || dirname(at) === at)
      return path;
  }
}

function keysOf(deps: Ref<Versions | undefined>): string[] {
  if (deps === undefined || !isObject(deps)) return [];
  return Object.keys(deps);
}

// Whether an installed package is a native addon, plain JavaScript, or not installed.
function kindOf(dir: string): "native" | "pure" | "unknown" {
  let pkg: PackageFields = {};
  try {
    const read = readPackage(join(dir, "package.json"));
    if (typeof read === "string") {
      // A package.json that isn't an object still parsed, and reads as one with no fields.
      if (read !== "it isn't an object") return "unknown";
    } else {
      pkg = read;
    }
  } catch (_e) {
    return "unknown";
  }
  if (pkg.gypfile === true || existsSync(join(dir, "binding.gyp")))
    return "native";
  // Only what installs with it counts: an installed package's dev dependencies never do.
  const optional = keysOf(pkg.optionalDependencies);
  if (
    [...keysOf(pkg.dependencies), ...optional].some((d) =>
      NATIVE_HELPERS.has(d),
    )
  )
    return "native";
  // Prebuilt N-API packages list one package per platform as optional dependencies.
  if (optional.some((d) => PLATFORMS.test(d))) return "native";
  return hasAddon(dir, 2) ? "native" : "pure";
}

// Whether a compiled `.node` file sits in a directory or the levels below it. Entries are read
// with lstat, as a directory listing's entry types are, so a symlink is neither.
function hasAddon(dir: string, depth: usize): boolean {
  let names: string[] = [];
  try {
    names = readdirSync(dir);
  } catch (_e) {
    return false;
  }
  for (const name of names) {
    let file = false;
    let directory = false;
    try {
      const st = lstatSync(join(dir, name));
      file = st.isFile();
      directory = st.isDirectory();
    } catch (_e) {
      continue;
    }
    if (file && name.endsWith(".node")) return true;
    if (
      directory &&
      depth > 0 &&
      name !== "node_modules" &&
      hasAddon(join(dir, name), depth - 1)
    )
      return true;
  }
  return false;
}

export const GROUPS: Group[] = ["std", "planned", "native", "pure", "unknown"];

export function groupTitle(g: Group): string {
  if (g === "std") return "in std";
  if (g === "unknown") return "not installed";
  return g;
}

// A group's first ten packages, each with what replaces it, and how many more there are.
export function groupNames(d: Ref<Dependencies>, g: Group): string {
  const members = d.list.filter((x) => x.group === g);
  let names: string[] = [];
  for (const x of members.slice(0, 10)) {
    const e: Ref<Equivalent | undefined> = x.equivalent;
    names.push(e !== undefined ? `${x.name} (${e.name})` : x.name);
  }
  return `${names.join(", ")}${members.length > 10 ? `, and ${members.length - 10} more` : ""}`;
}

export function formatDependencies(d: Ref<Dependencies>): string[] {
  const problem = d.problem;
  if (problem !== undefined && problem !== "" && d.list.length === 0)
    return ["", "dependencies", `  ${problem}`];
  const dev = d.list.filter((x) => x.dev).length;
  let lines = ["", `dependencies (${dependencyCounts(d)})`];
  if (problem !== undefined && problem !== "") lines.push(`  ${problem}`);
  for (const g of GROUPS) {
    const count = countOf(d.counts, g);
    if (count === 0) continue;
    lines.push(
      `  ${`${groupTitle(g)}:`.padEnd(15)}${String(count).padStart(4)}  ${groupNames(d, g)}`,
    );
  }
  return lines;
}

// A package.json's `name`, its npm scope dropped, and its `version`, each left out where it isn't
// a string or the file can't be read.
export function packageIdentity(path: string): {
  name?: string;
  version?: string;
} {
  try {
    let read = JSON.parse<{ name?: string; version?: string }>(
      readFileSync(path, "utf8").replace(/^\uFEFF/, ""),
    );
    const name = read.name;
    if (name !== undefined && name.startsWith("@") && name.includes("/"))
      read.name = name.slice(name.indexOf("/") + 1);
    return read;
  } catch (_e) {
    return {};
  }
}

// What `fishc init` notes under a new fish.toml's [dependencies] for a package.json's
// dependencies: Fish has no packages by npm's names, so each is a comment saying what replaces it,
// and `missing` names those nothing in Fish replaces, rather than guessing one.
export function dependencyNotes(d: Ref<Dependencies>): {
  lines: string[];
  missing: string[];
} {
  let lines: string[] = [];
  let missing: string[] = [];
  if (d.list.length > 0)
    lines.push("# From package.json, as `fishc survey` sorts them:");
  for (const x of d.list) {
    const e: Ref<Equivalent | undefined> = x.equivalent;
    const dev = x.dev ? " (dev)" : "";
    let what = "";
    if (e !== undefined)
      what = e.planned ? `planned, ${e.name}` : `in std, ${e.name}`;
    else {
      what = `no Fish counterpart, ${groupTitle(x.group)}`;
      missing.push(x.name);
    }
    lines.push(
      `# ${x.name} ${x.version}${dev}: ${what}`.replace(/[\r\n]/g, " "),
    );
  }
  return { lines, missing };
}

// A dependency list's size, its dev dependencies and the workspaces it was read from, as in
// `12, 3 dev, 4 workspaces`.
export function dependencyCounts(d: Ref<Dependencies>): string {
  const dev = d.list.filter((x) => x.dev).length;
  const workspaces = d.workspaces ?? 0;
  return `${d.list.length}${dev > 0 ? `, ${dev} dev` : ""}${workspaces > 0 ? `, ${workspaces} workspace${workspaces === 1 ? "" : "s"}` : ""}`;
}
