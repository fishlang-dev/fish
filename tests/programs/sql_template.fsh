// std:query's sql templates, checked against the schema fish.toml names under [sql]. A package
// with a schema is built by tests/unit/sql.fsh; the repository's own fish.toml names none.
// case: sql_no_schema
// error: a sql template is checked against the tables in the file fish.toml names under [sql], and this package names none
import { sql } from "std:query";
type User = { id: i64 };
function main() {
  const q = sql<User>`select id from users`;
  console.log(q.sql);
}
// case: sql_direct_call
// error: std:query's 'sql' is written as a tagged template
import { sql } from "std:query";
function main() {
  const q = sql(["select 1"]);
  console.log(q.sql);
}
// case: sql_own_tag
// expect: select $1
// A program's own tag named sql is its own, and isn't checked against a schema.
function sql(comptime strings: TemplateStringsArray, ...values: string[]): string {
  return strings[0] + "$1";
}
function main() {
  console.log(sql`select ${"x"}`);
}
