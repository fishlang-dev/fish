import {
  hashPassword,
  signJwt,
  verifyJwt,
  verifyPassword,
  JwtError,
  PasswordError,
} from "std:auth";
import { Database, RowError, SqliteError } from "std:sqlite";

export type Claims = { sub: i64 };

// A failure a handler answers with its own status, as JSON.
export class ApiError extends Error implements IntoResponse {
  status: i64;
  constructor(status: i64, message: string) {
    super(message);
    this.status = status;
  }
  intoResponse(): Response {
    return Response.json({ error: this.message }, { status: this.status });
  }
}

export async function register(
  db: Ref<Database>,
  email: string,
  password: string,
): Promise<i64> throws ApiError | PasswordError | SqliteError | RowError {
  if (!email.includes("@") || password.length < 8)
    throw new ApiError(
      400,
      "an email and a password of at least 8 characters are needed",
    );
  const taken = await db.queryOne<{ id: i64 }>(
    "SELECT id FROM users WHERE email = ?",
    [email],
  );
  if (taken !== null)
    throw new ApiError(409, "that email is already registered");
  const hash = await hashPassword(password);
  const made = await db.run(
    "INSERT INTO users (email, password_hash) VALUES (?, ?)",
    [email, hash],
  );
  return made.lastInsertRowid;
}

// A token for the user with this email and password, valid for a day.
export async function login(
  db: Ref<Database>,
  secret: string,
  email: string,
  password: string,
): Promise<string> throws
  ApiError | PasswordError | JwtError | SqliteError | RowError {
  const user = await db.queryOne<{ id: i64; password_hash: string }>(
    "SELECT id, password_hash FROM users WHERE email = ?",
    [email],
  );
  if (user === null) throw new ApiError(401, "wrong email or password");
  const matches = await verifyPassword(password, user.password_hash);
  if (!matches) throw new ApiError(401, "wrong email or password");
  return signJwt<Claims>({ sub: user.id }, secret, { expiresIn: 86_400 });
}

// The id of the user whose bearer token the request carries.
export function userOf(req: Ref<Request>, secret: string): i64 throws ApiError {
  const header = req.headers.get("authorization") ?? "";
  if (!header.startsWith("Bearer ")) throw new ApiError(401, "sign in first");
  try {
    return verifyJwt<Claims>(header.slice(7), secret, { algorithms: ["HS256"] })
      .sub;
  } catch (_e) {
    throw new ApiError(401, "sign in again");
  }
}
