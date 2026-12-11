import { loadEnv } from "std:env";
import { type MigrationError } from "std:migrations";
import { RowError, SqliteError } from "std:sqlite";
import { type Config } from "./config.fsh";
import { openDatabase } from "./db.fsh";
import { work } from "./jobs.fsh";
import { App, routes } from "./routes.fsh";

async function main(): Promise<void> throws
  IoError | MigrationError | RowError | SqliteError {
  const config = loadEnv<Config>();
  const db = await openDatabase(config.DATABASE_PATH);
  spawn(work(db.clone()));
  const app = routes(new App(db, config.JWT_SECRET));
  const server = await serve(
    {
      port: config.PORT as i64,
      onListen: (info: ServeInfo) => {
        console.log(`listening on http://localhost:${info.port}`);
      },
    },
    app.handler(),
  );
  await server.finished;
}
