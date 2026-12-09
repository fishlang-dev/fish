
type JsonValue = null | boolean | number | string | JsonValue[] | Map<string, JsonValue>;
// What `JSON.rawJSON` makes: JSON text `JSON.stringify` writes as it is. As ES2025 has it, the
// text is one number, string, boolean or null with no space around it.
@derive(Json)
class RawJSON {
  readonly rawJSON: string;
  constructor(text: string) throws JsonError {
    if (text === "" || text.startsWith("{") || text.startsWith("[") || text.trim() !== text) throw new JsonError("Invalid value for JSON.rawJSON");
    JSON.parse(text);
    this.rawJSON = text;
  }
}
function __jsonRawJson(text: string): RawJSON throws JsonError { return new RawJSON(text); }
