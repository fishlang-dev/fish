import { readText } from "std:comptime";
import { Database, RowError, SqliteError } from "std:sqlite";
import { type Migration, type MigrationError } from "std:migrations";

// Read into the binary while compiling, so a deployed binary needs no migrations directory. A new
// migration is a file in migrations/ numbered after the last, and a line here.
const MIGRATIONS: Migration[] = [
  { name: "001_users.sql", sql: readText("migrations/001_users.sql") },
];

// The database at path, ":memory:" for one that lives as long as the process, with every
// migration applied.
export async function openDatabase(
  path: string,
): Promise<Database> throws SqliteError | RowError | MigrationError {
  const db = await Database.open(path);
  await db.migrate(MIGRATIONS);
  return db;
}
