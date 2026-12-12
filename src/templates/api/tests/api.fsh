import { openDatabase } from "../src/db.fsh";
import { App, routes } from "../src/routes.fsh";

// The app's routes over a fresh database in memory, answering as they would under serve.
async function app(): Promise<StateRouter<App>> throws Error {
  try {
    const db = await openDatabase(":memory:");
    return routes(new App(db, "a secret for tests"));
  } catch (e) {
    throw new Error(`can't open the database: ${e.message}`);
  }
}

async function send(
  app: Ref<StateRouter<App>>,
  method: string,
  path: string,
  body: string,
  token: string = "",
): Promise<Response> {
  let headers = new Headers();
  if (token !== "") headers.set("authorization", "Bearer " + token);
  const res = await app.handle(
    new Request("http://localhost" + path, { method, headers, body }),
  );
  return res;
}

async function read<T>(res: Response): Promise<T> throws Error {
  try {
    const value = await res.json<T>();
    return value;
  } catch (e) {
    throw new Error(`the response isn't the JSON expected: ${e.message}`);
  }
}

test("the health check answers", async () => {
  const api = await app();
  const res = await send(api, "GET", "/health", "");
  assert(res.status === 200, `status ${res.status}`);
});

test("a registered user signs in and reads their own account", async () => {
  const api = await app();
  const credentials = JSON.stringify({
    email: "ann@example.com",
    password: "correct horse",
  });
  const made = await send(api, "POST", "/users", credentials);
  assert(made.status === 201, `register: ${made.status}`);
  const signedIn = await send(api, "POST", "/sessions", credentials);
  assert(signedIn.status === 200, `sign in: ${signedIn.status}`);
  const { token } = await read<{ token: string }>(signedIn);
  const me = await send(api, "GET", "/me", "", token);
  const user = await read<{ email: string }>(me);
  assert(user.email === "ann@example.com", `me: ${user.email}`);
});

test("a wrong password and a missing token are refused", async () => {
  const api = await app();
  await send(
    api,
    "POST",
    "/users",
    JSON.stringify({ email: "bob@example.com", password: "correct horse" }),
  );
  const wrong = await send(
    api,
    "POST",
    "/sessions",
    JSON.stringify({ email: "bob@example.com", password: "wrong horse" }),
  );
  assert(wrong.status === 401, `wrong password: ${wrong.status}`);
  const anonymous = await send(api, "GET", "/me", "");
  assert(anonymous.status === 401, `no token: ${anonymous.status}`);
});
