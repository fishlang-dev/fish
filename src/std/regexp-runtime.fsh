// Runtime RegExp compilation helper, loaded lazily when a program constructs `new RegExp`
// with arguments not known at compile time.
type __RegexpCompiled = {
  source: string;
  flags: string;
  code: u32[];
};

function __regexpCompile(
  pattern: string,
  flags: string,
): __RegexpCompiled throws SyntaxError {
  let tables: RegexTables = {
    properties: new Map<string, Ranges>(),
    folds: new Map<string, u32[][]>(),
  };
  try {
    const parsed = parsePattern(pattern, flags, tables);
    const code = compile(parsed, tables);
    const sortedFlags = [..."dgimsuvy"]
      .filter((f) => flags.includes(f))
      .join("");
    return {
      source: shownSource(pattern),
      flags: sortedFlags,
      code,
    };
  } catch (err) {
    throw new SyntaxError((err as RegexSyntaxError).message);
  }
}
