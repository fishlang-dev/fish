import { host } from "config";

export function url(): string {
  return `postgres://${host}/app`;
}
