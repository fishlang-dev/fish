import { randomBytes } from "crypto";

// Where a request carries its token: a header, X-CSRF-Token by default, or a field of a URL-encoded
// or multipart form, _csrf by default.
export type CsrfOptions = { header?: string; field?: string };

// The session's CSRF token, made on first use, for a form's hidden field or a script's header. A
// regenerated session has none, so it gets a new one.
export function csrfToken(req: Ref<Request>): string {
  const had = req.session.get("csrf");
  if (had !== null) return had;
  const token = randomBytes(32).toBase64({
    alphabet: "base64url",
    omitPadding: true,
  });
  req.session.set("csrf", token.clone());
  return token;
}

// A Router middleware answering 403 to a request that isn't GET, HEAD or OPTIONS unless it carries
// the session's token, as csurf does over express-session. It reads req.session, so it goes after
// std:session's session(). A request with a bearer token is let through: a browser never attaches
// an Authorization header on its own, so such a request is an API client's, not a forged form's.
export function csrf(
  options: CsrfOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const header = options.header ?? "x-csrf-token";
  const field = options.field ?? "_csrf";
  return async (req, next) => {
    if (
      req.method === "GET" ||
      req.method === "HEAD" ||
      req.method === "OPTIONS" ||
      bearer(req.headers.get("authorization"))
    )
      return await next(req);
    const expected = req.session.get("csrf");
    let given = req.headers.get(header);
    if (given === null) {
      // A body that isn't a form, or is a malformed one, carries no token, so it is refused below.
      try {
        const copy = req.clone();
        const form = await copy.formData();
        const value = form.get(field);
        if (typeof value === "string") given = value;
      } catch (e) {}
    }
    if (expected === null || given === null || !same(given, expected))
      return new Response("Forbidden: invalid CSRF token", { status: 403 });
    return await next(req);
  };
}

function bearer(auth: string | null): boolean {
  return (
    auth !== null &&
    auth.length > 7 &&
    auth.slice(0, 7).toLowerCase() === "bearer "
  );
}

// Whether two strings are equal, taking the same time wherever they differ.
function same(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  let diff: u8 = 0;
  for (let i: usize = 0; i < x.length; i++) diff = diff | (x[i] ^ y[i]);
  return diff === 0;
}
