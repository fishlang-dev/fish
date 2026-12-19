// Error reports to a Sentry-compatible endpoint, as @sentry/node sends them: init({ dsn }), or
// SENTRY_DSN, turns them on, and then serve reports each handler's panic and each error a route's
// handler throws that none caught, beside what captureException and captureMessage send.
export type SentryOptions = {
  dsn?: string;
  environment?: string;
  release?: string;
};
export type SeverityLevel = "fatal" | "error" | "warning" | "info" | "debug";

// Sets where reports go, in place of SENTRY_DSN, SENTRY_ENVIRONMENT and SENTRY_RELEASE; a dsn of
// "" turns them off.
export function init(options: SentryOptions): void {
  __errorsConfigure(options.dsn, options.environment, options.release);
}

// Sends an error as an exception event, its name as the type, and gives the event's id, or "" when
// reporting is off or the endpoint didn't take it.
export async function captureException<
  E extends { name: string; message: string },
>(err: E): Promise<string> {
  return await __errorsCapture(
    "error",
    err.name.clone(),
    err.message.clone(),
    "",
    "",
  );
}

// Sends a message as an event at level.
export async function captureMessage(
  message: string,
  level: SeverityLevel = "info",
): Promise<string> {
  return await __errorsCapture(level, "", message, "", "");
}
