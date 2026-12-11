function __metricsStart(): f64 {
  return 0;
}

function __metricsServed(
  _method: string,
  _status: i64,
  _began: f64,
  _cost: Ref<i64[]>,
): void {}

function __metricsOtlp(_start: i64, _now: i64): string {
  return "";
}
