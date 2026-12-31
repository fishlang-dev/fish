import { error, info } from "std:log";
import { logger } from "std:logger";
import { Database, SqliteQueue } from "std:sqlite";
import { ApiError, login, register, userOf } from "./auth.fsh";
import { WELCOME } from "./jobs.fsh";

// What every handler is given: a clone of it per request.
export class App {
  db: Database;
  secret: string;
  constructor(db: Database, secret: string) {
    this.db = db;
    this.secret = secret;
  }
  clone(): App {
    return new App(this.db.clone(), this.secret.clone());
  }
}

type Credentials = { email: string; password: string };

// A handler throwing only ApiError answers with its status; any other error is logged here and
// answered as a 500 that says nothing of it.
export function routes(state: App): StateRouter<App> {
  let router = new Router();
  router.use(logger((line) => info(line)));
  let app = router.state(state);
  app.get("/health", async (_req, _state) => Response.json({ ok: true }));
  app.post("/users", async (_req, state, body: Credentials) => {
    try {
      const id = await register(state.db, body.email, body.password);
      const queue = await SqliteQueue.open(state.db.clone());
      await queue.enqueue(WELCOME, body.email);
      return Response.json({ id }, { status: 201 });
    } catch (e) {
      if (e instanceof ApiError) throw e;
      error("request failed", {
        method: "POST",
        path: "/users",
        error: e.message,
      });
      throw new ApiError(500, "Internal Server Error");
    }
  });
  app.post("/sessions", async (_req, state, body: Credentials) => {
    try {
      const token = await login(
        state.db,
        state.secret,
        body.email,
        body.password,
      );
      return Response.json({ token });
    } catch (e) {
      if (e instanceof ApiError) throw e;
      error("request failed", {
        method: "POST",
        path: "/sessions",
        error: e.message,
      });
      throw new ApiError(500, "Internal Server Error");
    }
  });
  app.get("/me", async (req, state) => {
    try {
      const id = userOf(req, state.secret);
      const user = await state.db.queryOne<{ id: i64; email: string }>(
        "SELECT id, email FROM users WHERE id = ?",
        [id],
      );
      if (user === null) throw new ApiError(404, "no such user");
      return Response.json(user);
    } catch (e) {
      if (e instanceof ApiError) throw e;
      error("request failed", {
        method: "GET",
        path: "/me",
        error: e.message,
      });
      throw new ApiError(500, "Internal Server Error");
    }
  });
  return app;
}
