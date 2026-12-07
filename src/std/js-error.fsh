
class JsError extends Error {
  value: JsValue;
  constructor(message: string, value: JsValue) {
    super(message);
    this.name = "JsError";
    this.value = value;
  }
}
