// Gives back `value` unchanged, marked as checked by the program, so request data may reach the
// text of an SQL query, a shell command or 'Html.raw' through it, as a value matched against an
// allowlist or a pattern may. `reason` says why it is safe, for whoever reads the code next.
function trusted<T>(value: T, reason: string): T {
  return value;
}
