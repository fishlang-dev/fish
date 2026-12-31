// A Router middleware giving each request req.session, as express-session does: the ID travels in
// a signed, HttpOnly, SameSite=Lax cookie and the values stay in the store. A session is stored,
// and its cookie sent, only once a handler changes it; regenerate() moves it to a new ID and
// destroy() removes it and its cookie. A store that fails answers 500.
export function session(
  options: SessionOptions,
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const state = resolveSessionConfig(options);
  return async (req, next) => {
    const loaded = await loadSessionRequest(state, req);
    if (loaded instanceof Error) {
      return new Response("Internal Server Error", { status: 500 });
    }
    const handle = Session.__open(
      loaded.initialId,
      loaded.values,
      loaded.spareId,
    );
    req.session = handle.clone();
    const res = await next(req);
    const end = handle.__close();
    const committed = await commitSessionResponse(
      state,
      loaded.signed,
      loaded.id,
      end,
      res,
    );
    if (committed instanceof Error) {
      return new Response("Internal Server Error", { status: 500 });
    }
    return committed;
  };
}
