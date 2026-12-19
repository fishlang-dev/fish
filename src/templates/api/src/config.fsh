// The app's settings, each read by std:env's loadEnv from the environment variable of its name,
// then from .env in the working directory.
export type Config = {
  PORT: u16;
  DATABASE_PATH: string;
  JWT_SECRET: string;
};
