// `fishc port --skeleton` porting Express middleware: `express.json()` + `req.body` as typed
// `req.json<T>()`, `next(e)` and 4-arg error middleware, `app.use`, prefix and per-route
// middleware, sub-router mounts, and typed request-attached properties such as `req.user`.
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { formatPort, skeleton } from "../../src/port.fsh";
import { fishc, removed, root, scratch } from "./support.fsh";

const EXPRESS_JSON_BODY = `import express, { Request, Response } from "express";

type CreateItem = {
  name: string;
  price: number;
};

const app = express();
app.use(express.json());

app.post("/items", (req: Request, res: Response) => {
  const body = req.body as CreateItem;
  res.status(201).json({ created: body.name, price: body.price });
});

app.post("/quick", (req: Request, res: Response) => {
  const { title, tag } = req.body;
  res.status(201).json({ title, tag });
});

app.post("/fields", (req: Request, res: Response) => {
  const a = req.body.first;
  const b = req.body.second;
  res.json({ a, b });
});

app.post("/generic", (req: Request<{}, {}, CreateItem>, res: Response) => {
  const item = req.body;
  res.status(201).json({ name: item.name });
});

app.listen(3000);
`;

const EXPRESS_ERROR_HANDLING = `import express, { Request, Response, NextFunction } from "express";

const app = express();
app.use(express.json());

app.get("/items/:id", (req: Request, res: Response, next: NextFunction) => {
  if (req.params.id === "0") {
    return next(new Error("item not found"));
  }
  res.json({ id: req.params.id });
});

app.use((err: Error, req: Request, res: Response, next: NextFunction) => {
  res.status(500).json({ error: err.message, path: req.path });
});

app.listen(3001);
`;

const EXPRESS_NAMED_ERROR_HANDLER = `import express, { Request, Response, NextFunction } from "express";

function errorHandler(
  err: Error,
  req: Request,
  res: Response,
  next: NextFunction,
) {
  res.status(500).json({ error: err.message });
}

const app = express();

app.get("/fail", (req: Request, res: Response, next: NextFunction) => {
  next(new Error("boom"));
});

app.use(errorHandler);
app.listen(3002);
`;

const EXPRESS_MIDDLEWARE_AND_MOUNTS = `import express, { Request, Response, NextFunction } from "express";

function requireAdmin(req: Request, res: Response, next: NextFunction) {
  if (req.get("x-admin") === null) {
    res.status(403).json({ error: "forbidden" });
    return;
  }
  next();
}

const api = express.Router();
api.use((req: Request, res: Response, next: NextFunction) => {
  res.setHeader("x-api", "v1");
  next();
});
api.get("/ping", (req: Request, res: Response) => {
  res.json({ pong: true });
});

const app = express();
app.use((req: Request, res: Response, next: NextFunction) => {
  console.log(req.method, req.path);
  next();
});
app.use("/admin", requireAdmin);
app.get("/secret", requireAdmin, (req: Request, res: Response) => {
  res.json({ secret: "ok" });
});
app.use("/api", api);

app.listen(3003);
`;

const EXPRESS_REQ_USER_AND_PROPS = `import express, { Request, Response, NextFunction } from "express";

type User = {
  id: string;
  role: string;
};

interface AuthedRequest extends Request {
  user?: User;
  requestId?: string;
}

function attachRequestId(req: AuthedRequest, res: Response, next: NextFunction) {
  req.requestId = "req-42";
  next();
}

function requireAuth(req: AuthedRequest, res: Response, next: NextFunction) {
  const header = req.get("authorization");
  if (header === null) {
    res.status(401).json({ error: "unauthorized" });
    return;
  }
  const user: User = { id: "u-1", role: "admin" };
  req.user = user;
  next();
}

const app = express();
app.use(attachRequestId);

app.get("/me", requireAuth, (req: AuthedRequest, res: Response) => {
  res.json({ id: req.user.id, role: req.user.role, trace: req.requestId });
});

app.listen(3004);
`;

test("express.json() and req.body port to typed await req.json<T>()", () => {
  const dir = scratch("port-express-json-");
  try {
    writeFileSync(join(dir, "server.ts"), EXPRESS_JSON_BODY);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "server.fsh"), "utf8");
    assert(!out.includes("express.json"), out);
    assert(!out.includes("todo()"), out);
    assert(out.includes("await req.json<CreateItem>()"), out);
    assert(out.includes("await req.json<{ title: Json; tag: Json }>()"), out);
    assert(
      out.includes(
        "const __body = await req.json<{ first: Json; second: Json }>();",
      ),
      out,
    );
    const checked = fishc(root(), ["check", join(dir, "server.fsh")]);
    assert(checked.code === 0, checked.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("next(err) and 4-arg error middleware port to throwing handlers and error handler", () => {
  const dir = scratch("port-express-err-");
  try {
    writeFileSync(join(dir, "inline.ts"), EXPRESS_ERROR_HANDLING);
    writeFileSync(join(dir, "named.ts"), EXPRESS_NAMED_ERROR_HANDLER);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 2, report);
    for (const s of p.skeletons)
      assert(
        s.unchecked === undefined && s.stubbed.length === 0,
        `${s.file}: ${report}`,
      );
    const inlineOut = readFileSync(join(dir, "inline.fsh"), "utf8");
    assert(!inlineOut.includes("todo()"), inlineOut);
    assert(inlineOut.includes(`throw new Error("item not found")`), inlineOut);
    assert(inlineOut.includes("async function __onError"), inlineOut);
    assert(inlineOut.includes("return await __onError(__err, req)"), inlineOut);
    const checkInline = fishc(root(), ["check", join(dir, "inline.fsh")]);
    assert(checkInline.code === 0, checkInline.err);

    const namedOut = readFileSync(join(dir, "named.fsh"), "utf8");
    assert(!namedOut.includes("todo()"), namedOut);
    assert(namedOut.includes(`throw new Error("boom")`), namedOut);
    assert(namedOut.includes("async function errorHandler"), namedOut);
    assert(
      namedOut.includes("return await errorHandler(__err, req)"),
      namedOut,
    );
    const checkNamed = fishc(root(), ["check", join(dir, "named.fsh")]);
    assert(checkNamed.code === 0, checkNamed.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("app.use, prefix middleware, per-route middleware, and Router mounts port cleanly", () => {
  const dir = scratch("port-express-mw-");
  try {
    writeFileSync(join(dir, "app.ts"), EXPRESS_MIDDLEWARE_AND_MOUNTS);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "app.fsh"), "utf8");
    assert(!out.includes("todo()"), out);
    assert(
      out.includes(
        "async function requireAdmin(req: Request, next: (req: Request) => Promise<Response>): Promise<Response>",
      ),
      out,
    );
    assert(out.includes("app.use(async (req, next) =>"), out);
    assert(
      out.includes(`req.path !== "/admin" && !req.path.startsWith("/admin/")`),
      out,
    );
    assert(
      out.includes(`app.get("/secret", async (req) => await requireAdmin(req,`),
      out,
    );
    assert(out.includes(`app.route("/api", api())`), out);
    assert(out.includes(`__res.headers.set("x-api", "v1")`), out);
    const checked = fishc(root(), ["check", join(dir, "app.fsh")]);
    assert(checked.code === 0, checked.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("req.user and custom request properties port to typed setUser/user<T>() and headers", () => {
  const dir = scratch("port-express-user-");
  try {
    writeFileSync(join(dir, "auth.ts"), EXPRESS_REQ_USER_AND_PROPS);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "auth.fsh"), "utf8");
    assert(!out.includes("todo()"), out);
    assert(out.includes("type AuthedRequest = Request;"), out);
    assert(out.includes("req.setUser(user)"), out);
    assert(out.includes("req.user<User>()!.id"), out);
    assert(out.includes("req.user<User>()!.role"), out);
    assert(out.includes(`req.headers.delete("x-req-request-id")`), out);
    assert(out.includes(`req.headers.set("x-req-request-id", "req-42")`), out);
    assert(out.includes(`req.headers.get("x-req-request-id")`), out);
    const checked = fishc(root(), ["check", join(dir, "auth.fsh")]);
    assert(checked.code === 0, checked.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});

const EXPRESS_REGRESSIONS = `import express, { Request, Response, NextFunction } from "express";

type User = { id: string };

interface CustomReq extends Request {
  user?: User;
  tenant?: string;
}

function namedGuard(req: CustomReq, res: Response, next: NextFunction) {
  if (req.get("x-token") === null) {
    return next(new Error("missing token"));
  }
  req.tenant = "acme";
  next();
}

const sub = express.Router();
sub.get("/info", (req: CustomReq, res: Response) => {
  res.setHeader("x-branch", "yes");
  if (req.query.fast === "1") {
    res.json({ fast: true, tenant: req.tenant });
    return;
  }
  res.json({ fast: false, tenant: req.tenant });
});

const app = express();
app.use(namedGuard);
app.post("/mutate-throw", (req: CustomReq, res: Response, next: NextFunction) => {
  req.user = { id: "u-9" };
  if (req.body.bad === "1") {
    return next(new Error("bad payload"));
  }
  res.json({ id: req.user.id });
});
app.use("/sub", sub);
app.use((err: Error, req: Request, res: Response, next: NextFunction) => {
  res.status(500).json({ error: err.message, path: req.path });
});

app.listen(3005);
`;

test("strips spoofable x-req-* headers on root app, scopes __onError and let req before try, and keeps res.setHeader across branches", () => {
  const dir = scratch("port-express-regressions-");
  try {
    writeFileSync(join(dir, "reg.ts"), EXPRESS_REGRESSIONS);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.unchecked === undefined &&
        p.skeletons[0]!.stubbed.length === 0,
      report,
    );
    const out = readFileSync(join(dir, "reg.fsh"), "utf8");
    assert(!out.includes("todo()"), out);
    // 1. Root app strips x-req-tenant before running namedGuard, and sub-router does not strip.
    const stripAt = out.indexOf(`req.headers.delete("x-req-tenant")`);
    const guardAt = out.indexOf("app.use(namedGuard)");
    assert(stripAt >= 0 && guardAt > stripAt, out);
    assert(
      out.indexOf(`req.headers.delete("x-req-tenant")`, stripAt + 1) < 0,
      out,
    );
    // 2. let req = __req is declared before try so catch can pass req to __onError.
    const mutStart = out.indexOf(`app.post("/mutate-throw"`);
    const letReqAt = out.indexOf("let req = __req;", mutStart);
    const tryAt = out.indexOf("try {", mutStart);
    assert(mutStart >= 0 && letReqAt > mutStart && tryAt > letReqAt, out);
    // 3. Inline __onError is emitted at top-level before function app(): Router.
    const onErrAt = out.indexOf("async function __onError");
    const appFnAt = out.indexOf("function app(): Router");
    assert(onErrAt >= 0 && appFnAt > onErrAt, out);
    assert(
      out.includes('return await __onError(new Error("missing token"), req)'),
      out,
    );
    // 4. res.setHeader("x-branch", "yes") is applied to both direct responses inside and after if.
    const hdr1 = out.indexOf(`__res.headers.set("x-branch", "yes")`);
    const hdr2 = out.indexOf(`__res.headers.set("x-branch", "yes")`, hdr1 + 1);
    assert(hdr1 >= 0 && hdr2 > hdr1, out);
    const checked = fishc(root(), ["check", join(dir, "reg.fsh")]);
    assert(checked.code === 0, checked.err);
  } catch (e) {
    assert(false, `port throws ${e.message}`);
  } finally {
    removed(dir);
  }
});
