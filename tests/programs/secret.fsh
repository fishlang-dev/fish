// case: secret_prints_redacted
// expect: [redacted]
// expect: key=[redacted]
// expect: [redacted] [redacted]
// expect: { name: 'db', password: [redacted] }
// expect: [ [redacted] ]
// expect: { a: { b: { c: [redacted] } } }
// expect: [redacted]
// expect: hunter2 7
// Printing, a template, `+`, String(), nested values at any depth and util.inspect all show
// [redacted]; only expose() reads the value.
import { Secret } from "std:secret";
import { inspect } from "std:util";
function main() {
  const s = new Secret<string>("hunter2");
  console.log(s);
  console.log("key=" + s);
  console.log(`${s}`, String(s));
  const config = { name: "db", password: new Secret<string>("p4ss") };
  console.log(config);
  console.log([new Secret<string>("x")]);
  const deep = { a: { b: { c: new Secret<i64>(42) } } };
  console.log(deep);
  console.log(inspect(s));
  console.log(s.expose(), s.expose().length);
}
// case: secret_json_refused
// error: values of type 'Secret<string>' can't be written as JSON: a Secret never is; write its '.expose()' value where it is meant to go
import { Secret } from "std:secret";
function main() {
  const s = new Secret<string>("hunter2");
  console.log(JSON.stringify(s));
}
// case: secret_in_derived_class_refused
// error: values of type 'Secret<string>' can't be written as JSON: a Secret never is
import { Secret } from "std:secret";
@derive(Json)
class Login {
  user: string;
  token: Secret<string>;
  constructor(user: string, token: string) {
    this.user = user;
    this.token = new Secret<string>(token);
  }
}
function main() {
  console.log(JSON.stringify(new Login("ada", "t0k3n")));
}
// case: secret_json_parse_refused
// error: values of type 'Secret<string>' can't be read from JSON: a Secret never is
import { Secret } from "std:secret";
function main(): void throws JsonError {
  const s = JSON.parse<Secret<string>>('"x"');
  console.log(s);
}
