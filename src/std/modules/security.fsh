// Which headers are sent, with helmet's defaults: HSTS for maxAge seconds, a year, with
// includeSubDomains; nosniff; Referrer-Policy no-referrer; X-Frame-Options SAMEORIGIN. A
// referrerPolicy or frameOptions of "" sends none. No Content-Security-Policy is sent unless one is
// given, DEFAULT_CSP being helmet's.
export type SecurityHeadersOptions = {
  hsts?: boolean;
  maxAge?: i64;
  includeSubDomains?: boolean;
  preload?: boolean;
  noSniff?: boolean;
  referrerPolicy?: string;
  frameOptions?: string;
  contentSecurityPolicy?: string;
};

export type SecurityHeader = { name: string; value: string };

// helmet's default Content-Security-Policy.
export const DEFAULT_CSP =
  "default-src 'self';base-uri 'self';font-src 'self' https: data:;form-action 'self';frame-ancestors 'self';img-src 'self' data:;object-src 'none';script-src 'self';script-src-attr 'none';style-src 'self' https: 'unsafe-inline';upgrade-insecure-requests";

// The headers options ask for, in the order they are sent.
export function securityHeaderList(
  options: SecurityHeadersOptions = {},
): SecurityHeader[] {
  let out: SecurityHeader[] = [];
  if (options.hsts ?? true) {
    let hsts = "max-age=" + (options.maxAge ?? 31536000).toString();
    if (options.includeSubDomains ?? true) hsts = hsts + "; includeSubDomains";
    if (options.preload ?? false) hsts = hsts + "; preload";
    out.push({ name: "strict-transport-security", value: hsts });
  }
  if (options.noSniff ?? true)
    out.push({ name: "x-content-type-options", value: "nosniff" });
  const referrer = options.referrerPolicy ?? "no-referrer";
  if (referrer !== "") out.push({ name: "referrer-policy", value: referrer });
  const frame = options.frameOptions ?? "SAMEORIGIN";
  if (frame !== "") out.push({ name: "x-frame-options", value: frame });
  const csp = options.contentSecurityPolicy;
  if (csp !== undefined)
    out.push({ name: "content-security-policy", value: csp.clone() });
  return out;
}

// A Router middleware adding the security headers to every response, the router's 404 and 405
// included, as helmet does. A header the route set itself is kept, as helmet's are, set before the
// route runs.
export function securityHeaders(
  options: SecurityHeadersOptions = {},
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  const headers = securityHeaderList(options);
  return async (req, next) => {
    let res = await next(req);
    for (const h of headers) {
      if (!res.headers.has(h.name))
        res.headers.set(h.name.clone(), h.value.clone());
    }
    return res;
  };
}
