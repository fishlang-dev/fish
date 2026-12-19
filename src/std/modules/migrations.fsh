import { readdir, readFileText } from "fs/promises";

// One migration: the name of its file, which starts with its version number, as 001_users.sql
// is version 1, and its SQL, which may hold many statements.
export type Migration = { name: string; sql: string };

// A list of migrations that can't be applied: a name with no version number in front, two
// migrations of one version, or a name holding a backslash.
export class MigrationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "MigrationError";
  }
}

// Every .sql file in dir, as migrations in version order.
export async function readMigrations(
  dir: string,
): Promise<Migration[]> throws IoError | MigrationError {
  let out: Migration[] = [];
  for (const name of await readdir(dir)) {
    if (!name.endsWith(".sql")) continue;
    const sql = await readFileText(dir + "/" + name);
    out.push({ name: name.clone(), sql: sql });
  }
  let migrations: Migration[] = [];
  for (const p of __migrationOrder(out))
    migrations.push({ name: p.name.clone(), sql: p.sql.clone() });
  return migrations;
}

// A migration with its version, as the databases' migrate methods apply it.
export type VersionedMigration = { version: i64; name: string; sql: string };

// The migrations in version order, each with its version. A name given as a path counts from
// its last '/'.
export function __migrationOrder(
  migrations: Ref<Migration[]>,
): VersionedMigration[] throws MigrationError {
  let out: VersionedMigration[] = [];
  for (const m of migrations) {
    const name = m.name.slice(m.name.lastIndexOf("/") + 1);
    let end: i64 = 0;
    while (
      end < (name.length as i64) &&
      name.charAt(end) >= "0" &&
      name.charAt(end) <= "9"
    )
      end++;
    const version = end === 0 ? null : parseInt(name.slice(0, end));
    if (version === null)
      throw new MigrationError(
        "the migration '" +
          name +
          "' has no version: name it with a number in front, as 001_create_users.sql",
      );
    // The name is recorded as a quoted literal, which a backslash could end on a Postgres that
    // reads escapes in one.
    if (name.includes("\\"))
      throw new MigrationError(
        "the migration '" +
          name +
          "' has a backslash in its name; rename it without one",
      );
    for (const o of out)
      if (o.version === version)
        throw new MigrationError(
          "the migrations '" +
            o.name +
            "' and '" +
            name +
            "' are both version " +
            String(version) +
            "; give each its own number",
        );
    out.push({ version: version, name: name, sql: m.sql.clone() });
  }
  out.sort((a, b) => a.version - b.version);
  return out;
}

// The script applying one migration in a transaction begun with begin: the record first, so a
// second process applying it at once waits on the record and then conflicts, then the
// migration. A line break comes before each ';', which a migration ending in a comment would
// otherwise swallow.
export function __migrationScript(
  begin: string,
  m: Ref<VersionedMigration>,
): string {
  const record =
    "INSERT INTO fish_migrations (version, name) VALUES (" +
    String(m.version) +
    ", '" +
    m.name.replaceAll("'", "''") +
    "')";
  return begin + ";\n" + record + ";\n" + m.sql + "\n;\nCOMMIT";
}
